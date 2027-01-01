// The Rust engine through the C ABI on the packed model: conversions and limits. Exit 77 (skip) without it.

#include <unistd.h>

#include <chrono>
#include <cstdio>
#include <string>

#include "check.h"
#include "ffi_converter.h"

using namespace tsuzuri;

int main(int argc, char **argv) {
    const char *path = argc > 1 ? argv[1] : "";
    if (access(path, R_OK) != 0) {
        std::printf("test_ffi: skipped, no model at '%s'\n", path);
        return 77;
    }
    CHECK(!FfiConverter("/nonexistent/model.tsz").ok());
    FfiConverter conv(path);
    CHECK(conv.ok());
    CHECK(conv.maxKeys() > 100);
    auto t0 = std::chrono::steady_clock::now();
    CHECK_EQ(conv.convert("", "rup wu0 wu0 fu4cp3cl3"), "今天天氣很好");
    auto ms = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count();
    CHECK_EQ(conv.convert("今天", "fu4cp3cl3"), "氣很好");
    CHECK_EQ(conv.convert("", "<S>i <S>love <S>tokyo"), "I Love Tokyo");
    CHECK_EQ(conv.convert("", "watashiha"), "わたしは");
    CHECK_EQ(conv.convert("", ""), "");
    // clauses after full-width punctuation, a pick kept for later keys, the commit hint
    CHECK_EQ(conv.convert("", "su3cl3<，>rup wu0 wu0 fu4cp3cl3<。>"), "你好，今天天氣很好。");
    CHECK_EQ(conv.convertChosen("", "rup wu0 wu0 fu4cp3cl3", Choice{"今天天", 12}), "今天天氣很好");
    conv.convert("", "this is a test of the input method and ");
    CHECK(conv.hint() != Hint::None);
    auto c = conv.candidates("", "rup wu0 wu0 fu4cp3cl3", 5);
    CHECK(!c.empty() && c[0] == "今天天氣很好");
#ifdef TSUZURI_HAVE_CANDIDATES
    CHECK(c.size() > 1 && c.size() <= 5);
    for (size_t i = 0; i < c.size(); ++i) {
        std::printf("  candidate %zu: %s\n", i + 1, c[i].c_str());
        for (size_t j = 0; j < i; ++j) {
            CHECK(c[i] != c[j]);
        }
    }
#endif
#ifdef TSUZURI_HAVE_UNIT_START
    // Backspace by unit: the last syllable, the last kana, one press otherwise
    CHECK(conv.unitStart("rup wu0 wu0 fu4cp3cl3", "今天天氣很好") == 18);
    CHECK(conv.unitStart("arigatou", "ありがとう") == 7);
    CHECK(conv.unitStart("su3<S>a", "su3A") == 3);
#else
    CHECK(conv.unitStart("su3cl3", "你好") == std::string::npos);
#endif
    std::printf("test_ffi: first conversion %.1f ms\n", ms);
    return finish("test_ffi");
}
