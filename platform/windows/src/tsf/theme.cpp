#include "theme.h"

#include <windows.h>

namespace tsz::win {
namespace {

const wchar_t kPersonalize[] = L"Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize";
const wchar_t kAccent[] = L"Software\\Microsoft\\Windows\\CurrentVersion\\Explorer\\Accent";
const wchar_t kDwm[] = L"Software\\Microsoft\\Windows\\DWM";

bool readDword(const wchar_t* key, const wchar_t* name, DWORD& out) {
    DWORD size = sizeof out;
    return RegGetValueW(HKEY_CURRENT_USER, key, name, RRF_RT_REG_DWORD, nullptr, &out, &size) == ERROR_SUCCESS;
}

}  // namespace

Theme systemTheme() {
    DWORD light = 1;
    readDword(kPersonalize, L"AppsUseLightTheme", light);
    bool dark = light == 0;

    // AccentPalette: 8 RGBA shades from lightest to darkest; Windows 11 fills selections with "dark 1" (index 4)
    // in light mode and "light 2" (index 1) in dark mode.
    Color accent = dark ? rgb(0x4CC2FF) : rgb(0x005FB8);  // Windows 11 defaults
    BYTE palette[32];
    DWORD size = sizeof palette;
    if (RegGetValueW(HKEY_CURRENT_USER, kAccent, L"AccentPalette", RRF_RT_REG_BINARY, nullptr, palette, &size) ==
            ERROR_SUCCESS &&
        size >= 32) {
        const BYTE* c = palette + 4 * (dark ? 1 : 4);
        accent = Color{c[0] / 255.0f, c[1] / 255.0f, c[2] / 255.0f, 1.0f};
    } else {
        DWORD abgr = 0;
        if (readDword(kDwm, L"AccentColor", abgr))
            accent = Color{(abgr & 0xFF) / 255.0f, ((abgr >> 8) & 0xFF) / 255.0f, ((abgr >> 16) & 0xFF) / 255.0f, 1.0f};
    }
    return dark ? Theme::darkTheme(accent) : Theme::light(accent);
}

}  // namespace tsz::win
