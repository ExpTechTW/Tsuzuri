// tsuzuri::Converter backed by the Rust engine through its C ABI (crates/tsuzuri-ffi/include/tsuzuri.h).
#pragma once

#include <string>
#include <vector>

#include "session.h"
#include "tsuzuri.h"

namespace tsuzuri {

class FfiConverter final : public Converter {
public:
    /// Maps the model file; check ok() afterwards.
    explicit FfiConverter(const std::string &modelPath);
    ~FfiConverter() override;
    FfiConverter(const FfiConverter &) = delete;
    FfiConverter &operator=(const FfiConverter &) = delete;

    bool ok() const { return engine_ != nullptr; }
    std::string convert(const std::string &context, const std::string &keys) override;
    /// tsz_convert_at: the choice's keys stay as picked, later keys become new clauses after it.
    std::string convertChosen(const std::string &context, const std::string &keys, const Choice &choice) override;
    std::vector<std::string> candidatesChosen(const std::string &context, const std::string &keys, const Choice &choice,
                                              size_t n) override;
    Hint hint() const override;
    /// The engine's whole-sentence n-best (`tsz_candidates`, when the header has it: TSUZURI_HAVE_CANDIDATES);
    /// otherwise the best conversion only.
    std::vector<std::string> candidates(const std::string &context, const std::string &keys, size_t n) override;
    size_t maxKeys() const override;
    /// The engine's Backspace-by-unit rule (`tsz_unit_start`, when the header has it: TSUZURI_HAVE_UNIT_START).
    size_t unitStart(const std::string &keys, const std::string &output) override;

private:
    std::vector<std::string> list(const std::string &context, const std::string &keys, const Choice &choice, size_t n);
    TszEngine *engine_;
};

} // namespace tsuzuri
