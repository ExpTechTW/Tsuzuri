#include "ffi_converter.h"

#include <algorithm>

namespace tsuzuri {

FfiConverter::FfiConverter(const std::string &modelPath) : engine_(tsz_open(modelPath.c_str())) {}

FfiConverter::~FfiConverter() {
    tsz_close(engine_);
}

std::string FfiConverter::convert(const std::string &context, const std::string &keys) {
    return convertChosen(context, keys, Choice{});
}

std::string FfiConverter::convertChosen(const std::string &context, const std::string &keys, const Choice &choice) {
    if (!engine_) {
        return {};
    }
    char buf[TSZ_OUT_BYTES];
    const bool chosen = !choice.empty();
    const int32_t n = tsz_convert_at(engine_, context.c_str(), keys.c_str(), chosen ? choice.text.c_str() : "",
                                     chosen ? static_cast<uint32_t>(choice.keys) : 0,
                                     chosen ? static_cast<uint32_t>(choice.text.size()) : 0, buf, sizeof buf);
    return n > 0 ? std::string(buf, static_cast<size_t>(n)) : std::string();
}

Hint FfiConverter::hint() const {
    switch (engine_ ? tsz_hint(engine_) : 0) {
    case TSZ_HINT_COMMIT_BEFORE_NEXT:
        return Hint::CommitBeforeNext;
    case TSZ_HINT_OVERFLOW:
        return Hint::Overflow;
    default:
        return Hint::None;
    }
}

std::vector<std::string> FfiConverter::candidates(const std::string &context, const std::string &keys, size_t n) {
    return list(context, keys, Choice{}, n);
}

std::vector<std::string> FfiConverter::candidatesChosen(const std::string &context, const std::string &keys,
                                                        const Choice &choice, size_t n) {
    return list(context, keys, choice, n);
}

std::vector<std::string> FfiConverter::list(const std::string &context, const std::string &keys, const Choice &choice,
                                            size_t n) {
    std::vector<std::string> out;
    if (!engine_ || n == 0) {
        return out;
    }
#ifdef TSUZURI_HAVE_CANDIDATES
    // whole-sentence n-best (beam search), each candidate NUL-terminated, the list ends with one more NUL
    std::string buf(TSZ_CANDIDATES_BYTES, '\0');
    const uint32_t want = static_cast<uint32_t>(std::min<size_t>(n, tsz_max_candidates()));
    const bool chosen = !choice.empty();
    const int32_t got = tsz_candidates_at(engine_, context.c_str(), keys.c_str(), chosen ? choice.text.c_str() : "",
                                          chosen ? static_cast<uint32_t>(choice.keys) : 0,
                                          chosen ? static_cast<uint32_t>(choice.text.size()) : 0, TSZ_MODE_SENTENCE,
                                          want, buf.data(), buf.size());
    size_t at = 0;
    for (int32_t i = 0; i < got && at < buf.size(); ++i) {
        const size_t end = buf.find('\0', at);
        if (end == std::string::npos || end == at) {
            break;
        }
        out.push_back(buf.substr(at, end - at));
        at = end + 1;
    }
    if (!out.empty()) {
        return out;
    }
#endif
    // without the n-best API (or if it returned nothing): the best conversion only
    std::string best = convertChosen(context, keys, choice);
    if (!best.empty()) {
        out.push_back(best);
    }
    return out;
}

size_t FfiConverter::maxKeys() const {
    return engine_ ? tsz_max_keys(engine_) : 0;
}

size_t FfiConverter::unitStart(const std::string &keys, const std::string &output) {
#ifdef TSUZURI_HAVE_UNIT_START
    // the rule needs no engine (and no model)
    return tsz_unit_start(keys.c_str(), output.c_str());
#else
    (void)keys;
    (void)output;
    return std::string::npos;
#endif
}

} // namespace tsuzuri
