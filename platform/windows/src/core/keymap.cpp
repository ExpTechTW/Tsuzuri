#include "keymap.h"

#include <cstring>

namespace tsz {
namespace {

char fromScan(uint32_t scan) {
    switch (scan) {
        case 0x02: return '1';
        case 0x03: return '2';
        case 0x04: return '3';
        case 0x05: return '4';
        case 0x06: return '5';
        case 0x07: return '6';
        case 0x08: return '7';
        case 0x09: return '8';
        case 0x0A: return '9';
        case 0x0B: return '0';
        case 0x0C: return '-';
        case 0x0D: return '=';
        case 0x10: return 'q';
        case 0x11: return 'w';
        case 0x12: return 'e';
        case 0x13: return 'r';
        case 0x14: return 't';
        case 0x15: return 'y';
        case 0x16: return 'u';
        case 0x17: return 'i';
        case 0x18: return 'o';
        case 0x19: return 'p';
        case 0x1A: return '[';
        case 0x1B: return ']';
        case 0x1E: return 'a';
        case 0x1F: return 's';
        case 0x20: return 'd';
        case 0x21: return 'f';
        case 0x22: return 'g';
        case 0x23: return 'h';
        case 0x24: return 'j';
        case 0x25: return 'k';
        case 0x26: return 'l';
        case 0x27: return ';';
        case 0x28: return '\'';
        case 0x29: return '`';
        case 0x2C: return 'z';
        case 0x2D: return 'x';
        case 0x2E: return 'c';
        case 0x2F: return 'v';
        case 0x30: return 'b';
        case 0x31: return 'n';
        case 0x32: return 'm';
        case 0x33: return ',';
        case 0x34: return '.';
        case 0x35: return '/';
        case 0x39: return ' ';
        default: return 0;  // 0x2B backslash has no key token in the model
    }
}

char fromVk(uint32_t v) {
    if (v >= 'A' && v <= 'Z') return static_cast<char>(v - 'A' + 'a');
    if (v >= '0' && v <= '9') return static_cast<char>(v);
    switch (v) {
        case vk::Space: return ' ';
        case 0xBA: return ';';   // VK_OEM_1 (US layout)
        case 0xBB: return '=';   // VK_OEM_PLUS
        case 0xBC: return ',';   // VK_OEM_COMMA
        case 0xBD: return '-';   // VK_OEM_MINUS
        case 0xBE: return '.';   // VK_OEM_PERIOD
        case 0xBF: return '/';   // VK_OEM_2
        case 0xC0: return '`';   // VK_OEM_3
        case 0xDB: return '[';   // VK_OEM_4
        case 0xDD: return ']';   // VK_OEM_6
        case 0xDE: return '\'';  // VK_OEM_7
        default: return 0;
    }
}

const char* shiftedPunct(char b) {
    switch (b) {
        case ',': return "，";
        case '.': return "。";
        case '/': return "？";
        case ';': return "：";
        case '\'': return "、";
        case '1': return "！";
        case '[': return "「";
        case ']': return "」";
        case '9': return "（";
        case '0': return "）";
        default: return nullptr;
    }
}

char usShifted(char b) {
    static const char base[] = "`1234567890-=[];',./";
    static const char shifted[] = "~!@#$%^&*()_+{}:\"<>?";
    if (b >= 'a' && b <= 'z') return static_cast<char>(b - 'a' + 'A');
    const char* p = std::strchr(base, b);
    return p ? shifted[p - base] : b;
}

}  // namespace

char baseKey(const KeyEvent& e) {
    if (e.extended) return 0;
    if (e.scan != 0) return fromScan(e.scan);
    return fromVk(e.vk);
}

bool isPunctKey(char b) { return shiftedPunct(b) != nullptr; }

std::optional<KeyToken> keyToken(const KeyEvent& e, bool fullWidthPunct) {
    char b = baseKey(e);
    if (b == 0) return std::nullopt;
    std::string s(1, b);
    if (!e.shift || b == ' ') return KeyToken{s, s};
    if (const char* p = shiftedPunct(b); p && fullWidthPunct) return KeyToken{std::string("<") + p + ">", p};
    return KeyToken{"<S>" + s, std::string(1, usShifted(b))};
}

bool isToneKey(const std::string& token) {
    return token.size() == 1 && std::strchr(" 3467", token[0]) != nullptr;
}

}  // namespace tsz
