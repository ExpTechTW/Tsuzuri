// Module-wide state: the DLL instance and the count of live COM objects (for DllCanUnloadNow), plus string
// conversions.
#pragma once

#include <windows.h>

#include <string>

namespace tsz::win {

extern HINSTANCE g_module;
extern LONG g_objects;

inline void objectCreated() { InterlockedIncrement(&g_objects); }
inline void objectDestroyed() { InterlockedDecrement(&g_objects); }

std::string toUtf8(const wchar_t* s, size_t n);
inline std::string toUtf8(const std::wstring& s) { return toUtf8(s.data(), s.size()); }
std::wstring toUtf16(const std::string& s);

// This DLL's full path.
std::wstring modulePath();

}  // namespace tsz::win
