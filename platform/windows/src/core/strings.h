// Interface strings in 繁體中文, 日本語 and English, picked from the Windows display language
// (GetUserDefaultUILanguage in the text service). Pure C++, so the choice is unit-tested anywhere; the same
// wording as platform/macos/Resources/<language>.lproj/Localizable.strings.
#pragma once

#include <cstdint>

namespace tsz {

enum class UiLanguage { TraditionalChinese, Japanese, English };

// From a Windows LANGID: Chinese (any variety) and Japanese by their primary language, English otherwise.
constexpr UiLanguage uiLanguageFromLangId(uint16_t langId) {
    switch (langId & 0x3FF) {  // PRIMARYLANGID
        case 0x04: return UiLanguage::TraditionalChinese;  // LANG_CHINESE
        case 0x11: return UiLanguage::Japanese;             // LANG_JAPANESE
        default: return UiLanguage::English;
    }
}

// The tag on the candidate that is the keys as typed (UTF-8).
constexpr const char* rawTag(UiLanguage l) {
    switch (l) {
        case UiLanguage::TraditionalChinese: return "原字";
        case UiLanguage::Japanese: return "原文";
        default: return "as typed";
    }
}

}  // namespace tsz
