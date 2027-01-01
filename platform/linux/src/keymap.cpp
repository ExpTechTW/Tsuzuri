#include "keymap.h"

#include <cstring>

namespace tsuzuri {

namespace {

struct Code {
    uint32_t keycode;
    char base;
};

// XKB keycodes (evdev + 8) of the US (pc105) layout.
constexpr Code kCodes[] = {
    {10, '1'}, {11, '2'}, {12, '3'}, {13, '4'}, {14, '5'}, {15, '6'}, {16, '7'}, {17, '8'}, {18, '9'},
    {19, '0'}, {20, '-'}, {21, '='}, {24, 'q'}, {25, 'w'}, {26, 'e'}, {27, 'r'}, {28, 't'}, {29, 'y'},
    {30, 'u'}, {31, 'i'}, {32, 'o'}, {33, 'p'}, {34, '['}, {35, ']'}, {38, 'a'}, {39, 's'}, {40, 'd'},
    {41, 'f'}, {42, 'g'}, {43, 'h'}, {44, 'j'}, {45, 'k'}, {46, 'l'}, {47, ';'}, {48, '\''}, {49, '`'},
    {52, 'z'}, {53, 'x'}, {54, 'c'}, {55, 'v'}, {56, 'b'}, {57, 'n'}, {58, 'm'}, {59, ','}, {60, '.'},
    {61, '/'}, {65, ' '},
};

// US layout: base key -> shifted character.
constexpr const char *kBase = "`1234567890-=[];',./";
constexpr const char *kShifted = "~!@#$%^&*()_+{}:\"<>?";

struct Punct {
    char base;
    const char *fullWidth;
};

constexpr Punct kPunct[] = {
    {',', "，"}, {'.', "。"}, {'/', "？"}, {';', "："}, {'\'', "、"},
    {'1', "！"}, {'[', "「"}, {']', "」"}, {'9', "（"}, {'0', "）"},
};

bool readable(char c) {
    return (c >= 'a' && c <= 'z') || c == ' ' || std::strchr(kBase, c) != nullptr;
}

} // namespace

std::optional<char> baseForKeycode(uint32_t keycode) {
    for (const auto &c : kCodes) {
        if (c.keycode == keycode) {
            return c.base;
        }
    }
    return std::nullopt;
}

std::optional<std::pair<char, bool>> baseForKeysym(uint32_t keysym) {
    if (keysym > 0x7e || keysym < 0x20) {
        return std::nullopt;
    }
    char c = static_cast<char>(keysym);
    if (c >= 'A' && c <= 'Z') {
        return std::make_pair(static_cast<char>(c - 'A' + 'a'), true);
    }
    if (const char *p = std::strchr(kShifted, c); p != nullptr && c != '\0') {
        return std::make_pair(kBase[p - kShifted], true);
    }
    if (readable(c)) {
        return std::make_pair(c, false);
    }
    return std::nullopt; // backslash and | have no key token in the model
}

std::optional<KeyPress> keyPress(char base, bool shift, bool fullWidthPunct) {
    if (!readable(base)) {
        return std::nullopt;
    }
    std::string b(1, base);
    if (!shift || base == ' ') {
        return KeyPress{b, b};
    }
    if (fullWidthPunct) {
        for (const auto &p : kPunct) {
            if (p.base == base) {
                return KeyPress{std::string("<") + p.fullWidth + ">", p.fullWidth};
            }
        }
    }
    char shifted = base;
    if (base >= 'a' && base <= 'z') {
        shifted = static_cast<char>(base - 'a' + 'A');
    } else if (const char *p = std::strchr(kBase, base)) {
        shifted = kShifted[p - kBase];
    }
    return KeyPress{"<S>" + b, std::string(1, shifted)};
}

bool isPunctKey(char base) {
    for (const auto &p : kPunct) {
        if (p.base == base) {
            return true;
        }
    }
    return false;
}

bool isToneKey(const KeyPress &k) {
    return k.token.size() == 1 && std::strchr(" 3467", k.token[0]) != nullptr;
}

int tokenCount(const KeyPress &k) {
    return k.token.rfind("<S>", 0) == 0 ? 2 : 1;
}

} // namespace tsuzuri
