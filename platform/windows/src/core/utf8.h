// Small UTF-8 helpers for the composer (no locale, no Windows headers).
#pragma once

#include <string>

namespace tsz {

// The last `n` code points of a UTF-8 string.
inline std::string utf8Suffix(const std::string& s, size_t n) {
    size_t i = s.size();
    size_t count = 0;
    while (i > 0 && count < n) {
        --i;
        if ((static_cast<unsigned char>(s[i]) & 0xC0) != 0x80) ++count;  // not a continuation byte
    }
    return s.substr(i);
}

inline size_t utf8Length(const std::string& s) {
    size_t n = 0;
    for (unsigned char c : s) n += (c & 0xC0) != 0x80;
    return n;
}

}  // namespace tsz
