//! Read-only file mapping without dependencies: `mmap` from the C library that std already links on Unix,
//! `CreateFileMappingW`/`MapViewOfFile` from kernel32 on Windows. Mapped model pages are clean file pages, so
//! they are not counted in the process's phys_footprint (macOS) or private bytes (Windows).

use std::fs::File;
use std::io;
use std::path::Path;

pub struct Mapping {
    ptr: *const u8,
    len: usize,
    /// Fallback storage (u64 words keep f32 tensors aligned); None when the file is mapped.
    owned: Option<Vec<u64>>,
}

// SAFETY: the mapping is read-only and never mutated after creation.
unsafe impl Send for Mapping {}
unsafe impl Sync for Mapping {}

#[cfg(unix)]
mod sys {
    use std::ffi::c_void;
    unsafe extern "C" {
        pub fn mmap(addr: *mut c_void, len: usize, prot: i32, flags: i32, fd: i32, offset: i64) -> *mut c_void;
        pub fn munmap(addr: *mut c_void, len: usize) -> i32;
    }
    pub const PROT_READ: i32 = 1;
    pub const MAP_PRIVATE: i32 = 2;
}

#[cfg(windows)]
mod sys {
    use std::ffi::c_void;
    pub type Handle = *mut c_void;
    #[link(name = "kernel32")]
    unsafe extern "system" {
        pub fn CreateFileMappingW(file: Handle, attributes: *mut c_void, protect: u32, size_high: u32, size_low: u32, name: *const u16) -> Handle;
        pub fn MapViewOfFile(mapping: Handle, access: u32, offset_high: u32, offset_low: u32, bytes: usize) -> *mut c_void;
        pub fn UnmapViewOfFile(base: *const c_void) -> i32;
        pub fn CloseHandle(handle: Handle) -> i32;
    }
    pub const PAGE_READONLY: u32 = 0x02;
    pub const FILE_MAP_READ: u32 = 0x04;
}

impl Mapping {
    pub fn open(path: &Path) -> io::Result<Self> {
        let file = File::open(path)?;
        let len = file.metadata()?.len() as usize;
        if len == 0 {
            return Err(io::Error::new(io::ErrorKind::InvalidData, "empty file"));
        }
        #[cfg(unix)]
        {
            use std::os::fd::AsRawFd;
            // SAFETY: a fresh private read-only mapping of the whole file; checked for MAP_FAILED.
            let p = unsafe { sys::mmap(std::ptr::null_mut(), len, sys::PROT_READ, sys::MAP_PRIVATE, file.as_raw_fd(), 0) };
            if p as isize == -1 {
                return Err(io::Error::last_os_error());
            }
            Ok(Self { ptr: p as *const u8, len, owned: None })
        }
        #[cfg(windows)]
        {
            use std::os::windows::io::AsRawHandle;
            // SAFETY: a read-only section over the whole file (std opens it shareable for reading); the view keeps
            // the section alive, so both handles can be closed once it is mapped. Checked for NULL.
            unsafe {
                let section = sys::CreateFileMappingW(file.as_raw_handle() as sys::Handle, std::ptr::null_mut(), sys::PAGE_READONLY, 0, 0, std::ptr::null());
                if section.is_null() {
                    return Err(io::Error::last_os_error());
                }
                let p = sys::MapViewOfFile(section, sys::FILE_MAP_READ, 0, 0, 0);
                let err = io::Error::last_os_error();
                sys::CloseHandle(section);
                if p.is_null() {
                    return Err(err);
                }
                Ok(Self { ptr: p as *const u8, len, owned: None })
            }
        }
        #[cfg(not(any(unix, windows)))]
        {
            let _ = file;
            Ok(Self::from_vec(std::fs::read(path)?))
        }
    }

    /// Bytes already in memory (tests, the packer's round trip), copied into u64-aligned storage.
    pub fn from_vec(bytes: Vec<u8>) -> Self {
        let mut words = vec![0u64; bytes.len().div_ceil(8)];
        // SAFETY: words has at least bytes.len() bytes.
        unsafe { std::ptr::copy_nonoverlapping(bytes.as_ptr(), words.as_mut_ptr() as *mut u8, bytes.len()) };
        Self { ptr: words.as_ptr() as *const u8, len: bytes.len(), owned: Some(words) }
    }

    pub fn bytes(&self) -> &[u8] {
        // SAFETY: ptr/len describe the live mapping or the owned vector.
        unsafe { std::slice::from_raw_parts(self.ptr, self.len) }
    }
}

impl Drop for Mapping {
    fn drop(&mut self) {
        #[cfg(unix)]
        if self.owned.is_none() {
            // SAFETY: unmapping exactly what open() mapped.
            unsafe { sys::munmap(self.ptr as *mut _, self.len) };
        }
        #[cfg(windows)]
        if self.owned.is_none() {
            // SAFETY: unmapping the view open() mapped.
            unsafe { sys::UnmapViewOfFile(self.ptr as *const _) };
        }
    }
}

#[cfg(test)]
mod tests {
    use super::Mapping;

    fn temp_path(tag: &str) -> std::path::PathBuf {
        let nanos = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_nanos()).unwrap_or(0);
        std::env::temp_dir().join(format!("tsuzuri-mmap-{tag}-{}-{nanos}", std::process::id()))
    }

    #[test]
    fn maps_a_file_and_unmaps_it() {
        let path = temp_path("rt");
        let data: Vec<u8> = (0..70_000u32).map(|i| (i.wrapping_mul(2_654_435_761) >> 13) as u8).collect();
        std::fs::write(&path, &data).unwrap();
        {
            let m = Mapping::open(&path).unwrap();
            assert!(m.owned.is_none() || cfg!(not(any(unix, windows))));
            assert_eq!(m.bytes(), &data[..]);
        }
        // the view is unmapped: the file can be removed
        std::fs::remove_file(&path).unwrap();
    }

    #[test]
    fn refuses_an_empty_file() {
        let path = temp_path("empty");
        std::fs::write(&path, b"").unwrap();
        assert!(Mapping::open(&path).is_err());
        std::fs::remove_file(&path).unwrap();
    }
}
