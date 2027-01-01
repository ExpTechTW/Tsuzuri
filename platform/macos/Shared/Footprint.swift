// phys_footprint of this process (what Activity Monitor shows as Memory), for the self-test modes.

import Darwin

enum Footprint {
    /// Current and peak phys_footprint in bytes.
    static func now() -> (current: UInt64, peak: UInt64) {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return (0, 0) }
        return (info.phys_footprint, UInt64(info.ledger_phys_footprint_peak))
    }

    static func mib(_ b: UInt64) -> String {
        String(format: "%.1f", Double(b) / 1_048_576)
    }
}
