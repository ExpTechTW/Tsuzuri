// Minimal test helpers (no test framework dependency).
#pragma once

#include <cstdio>
#include <cstdlib>
#include <string>

inline int g_failures = 0;

#define CHECK(cond)                                                                        \
    do {                                                                                   \
        if (!(cond)) {                                                                     \
            std::fprintf(stderr, "%s:%d: CHECK failed: %s\n", __FILE__, __LINE__, #cond);  \
            ++g_failures;                                                                  \
        }                                                                                  \
    } while (0)

#define CHECK_EQ(a, b)                                                                                  \
    do {                                                                                                \
        const auto &va_ = (a);                                                                          \
        const auto &vb_ = (b);                                                                          \
        if (!(va_ == vb_)) {                                                                            \
            std::fprintf(stderr, "%s:%d: CHECK_EQ failed: %s == %s\n  left:  %s\n  right: %s\n", __FILE__, \
                         __LINE__, #a, #b, std::string(va_).c_str(), std::string(vb_).c_str());         \
            ++g_failures;                                                                               \
        }                                                                                               \
    } while (0)

inline int finish(const char *name) {
    if (g_failures == 0) {
        std::printf("%s: ok\n", name);
        return 0;
    }
    std::printf("%s: %d failure(s)\n", name, g_failures);
    return 1;
}
