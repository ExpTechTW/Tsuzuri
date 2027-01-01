// Physical keys -> the model's key tokens, independent of Windows headers (so it is unit-tested anywhere).
//
// Dachen zhuyin is a position layout on the US keyboard, so keys are read by scan code (the key's position),
// whatever keyboard layout the user has selected; the virtual-key code is the fallback for synthesized input
// that carries no scan code. Tokens follow the model's key vocabulary, as in platform/macos/Sources/KeyMap.swift:
// a-z, 0-9, space (tone 1) and ` - = [ ] ; ' , . / as themselves; a shifted key is "<S>" then its base key;
// Shift with , . / ; ' 1 [ ] 9 0 types full-width punctuation, read by the model as one token such as "<，>".
#pragma once

#include <cstdint>
#include <optional>
#include <string>

namespace tsz {

// Windows virtual-key codes the composer looks at (values from WinUser.h).
namespace vk {
constexpr uint32_t Back = 0x08, Tab = 0x09, Return = 0x0D, Shift = 0x10, Control = 0x11, Menu = 0x12,
                   Capital = 0x14, Escape = 0x1B, Space = 0x20, Prior = 0x21, Next = 0x22, End = 0x23,
                   Home = 0x24, Left = 0x25, Up = 0x26, Right = 0x27, Down = 0x28, Delete = 0x2E,
                   LWin = 0x5B, RWin = 0x5C, LShift = 0xA0, RShift = 0xA1, LControl = 0xA2,
                   RControl = 0xA3, LMenu = 0xA4, RMenu = 0xA5;
}  // namespace vk

struct KeyEvent {
    uint32_t vk = 0;
    uint32_t scan = 0;      // set-1 scan code (lParam bits 16-23); 0 when unknown
    bool extended = false;  // lParam bit 24: navigation block, numpad Enter and /
    bool shift = false;
    bool ctrl = false;
    bool alt = false;
    bool win = false;
    bool capsLock = false;  // toggled on
    bool repeat = false;    // lParam bit 30: the key was already down (auto-repeat)
};

struct KeyToken {
    std::string token;  // what the model reads, e.g. "a", " ", "<S>a", "<，>"
    std::string raw;    // what to insert if the key is committed unconverted, e.g. "a", "A", "，"
};

// The US-keyboard character at the key's position ('a'..'z', '0'..'9', punctuation, ' '), or 0 when the key
// is not one the model reads (function keys, numpad, backslash, extended keys).
char baseKey(const KeyEvent& e);

// The key token of a key press (Shift applied; Ctrl/Alt/Win are the caller's business), or nothing.
// `fullWidthPunct` off: Shift with , . / ; ' 1 [ ] 9 0 is "<S>" and the key, the ASCII symbol.
std::optional<KeyToken> keyToken(const KeyEvent& e, bool fullWidthPunct = true);

// Shift with this base key types full-width punctuation (when that is on).
bool isPunctKey(char base);

// Tone keys end a zhuyin syllable: space (tone 1), 3, 4, 6, 7.
bool isToneKey(const std::string& token);

}  // namespace tsz
