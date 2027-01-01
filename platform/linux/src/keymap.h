// Physical keys -> the model's key tokens (same table as platform/macos/Sources/KeyMap.swift).
//
// Dachen zhuyin is a position layout on the US keyboard, so keys are read by their XKB keycode (evdev + 8),
// whatever layout the user has selected; the keysym is only a fallback for frontends that send no keycode.
// Tokens are the model's key vocabulary: a-z, 0-9, space (tone 1) and
// ` - = [ ] ; ' , . / as themselves; a shifted key is "<S>" then its base key (capitals, shifted symbols);
// Shift with , . / ; ' 1 [ ] 9 0 types full-width punctuation, which the model reads as one token "<，>".
#pragma once

#include <cstdint>
#include <optional>
#include <string>

namespace tsuzuri {

/// One key press as the model sees it, and the text to insert if it is committed unconverted.
struct KeyPress {
    std::string token;
    std::string raw;
};

/// Base key (unshifted US character) of an XKB keycode, or nothing for keys the model does not read.
std::optional<char> baseForKeycode(uint32_t keycode);

/// Fallback when no keycode is known: the base key of an ASCII keysym on a US layout, and whether the
/// keysym implies Shift (capitals, shifted symbols).
std::optional<std::pair<char, bool>> baseForKeysym(uint32_t keysym);

/// The token of a base key with or without Shift. `fullWidthPunct` off types the ASCII symbol instead
/// ("<S>," for Shift+,).
std::optional<KeyPress> keyPress(char base, bool shift, bool fullWidthPunct = true);

/// Shift with this base key types full-width punctuation (when that is on).
bool isPunctKey(char base);

/// A zhuyin syllable ends at a tone key (space is tone 1).
bool isToneKey(const KeyPress &k);

/// Key tokens the engine counts for this press ("<S>a" is two).
int tokenCount(const KeyPress &k);

} // namespace tsuzuri
