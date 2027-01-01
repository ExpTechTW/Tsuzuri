// The Rust engine (crates/tsuzuri-ffi, linked statically) as the composer's Backend.
//
// One engine per process, opened on first use and kept until the process ends (the model is a read-only file
// mapping, so it costs address space and clean pages, not private memory). The model is looked for next to
// the DLL, one directory up (the installer puts x64\ and x86\ DLLs under one folder with the model), then in
// %ProgramW6432%\Tsuzuri and %ProgramFiles%\Tsuzuri. Without a model, conversions are empty and the composer
// shows the keys as typed.
#pragma once

#include <string>
#include <vector>

#include "../core/composer.h"

namespace tsz::win {

class EngineBackend final : public Backend {
public:
    std::string convert(const std::string& context, const std::string& keys) override;
    // tsz_convert_at: the choice's keys stay as picked, later keys become new clauses after it.
    std::string convertChosen(const std::string& context, const std::string& keys, const Choice& choice) override;
    std::vector<std::string> candidates(const std::string& context, const std::string& keys, size_t n) override;
    std::vector<std::string> candidatesChosen(const std::string& context, const std::string& keys, const Choice& choice,
                                              size_t n) override;
    Hint hint() const override;
    size_t maxKeys() const override;
    size_t unitStart(const std::string& keys, const std::string& output) override;
};

// Where the model was found ("" if nowhere).
std::wstring modelPath();

// Closes the engine (the DLL is being unloaded by FreeLibrary; not at process exit).
void closeEngine();

}  // namespace tsz::win
