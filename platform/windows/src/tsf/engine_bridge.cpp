#include "engine_bridge.h"

#include <windows.h>

#include "globals.h"
#include "tsuzuri.h"

namespace tsz::win {
namespace {

INIT_ONCE g_once = INIT_ONCE_STATIC_INIT;
TszEngine* g_engine = nullptr;
std::wstring g_modelPath;

bool exists(const std::wstring& p) {
    DWORD a = GetFileAttributesW(p.c_str());
    return a != INVALID_FILE_ATTRIBUTES && !(a & FILE_ATTRIBUTE_DIRECTORY);
}

std::wstring parentDir(const std::wstring& p) {
    size_t i = p.find_last_of(L"\\/");
    return i == std::wstring::npos ? std::wstring() : p.substr(0, i);
}

std::wstring env(const wchar_t* name) {
    wchar_t buf[MAX_PATH];
    DWORD n = GetEnvironmentVariableW(name, buf, MAX_PATH);
    return n > 0 && n < MAX_PATH ? std::wstring(buf, n) : std::wstring();
}

std::wstring findModel() {
    std::wstring dir = parentDir(modulePath());
    std::wstring candidates[] = {dir, parentDir(dir), env(L"ProgramW6432") + L"\\Tsuzuri",
                                 env(L"ProgramFiles") + L"\\Tsuzuri"};
    for (const auto& d : candidates) {
        if (d.empty() || d[0] == L'\\') continue;
        std::wstring p = d + L"\\model.tsz";
        if (exists(p)) return p;
    }
    return {};
}

BOOL CALLBACK openOnce(PINIT_ONCE, PVOID, PVOID*) {
    g_modelPath = findModel();
    if (!g_modelPath.empty()) g_engine = tsz_open(toUtf8(g_modelPath).c_str());
    return TRUE;
}

TszEngine* engine() {
    InitOnceExecuteOnce(&g_once, openOnce, nullptr, nullptr);
    return g_engine;
}

}  // namespace

void closeEngine() {
    if (g_engine) tsz_close(g_engine);
    g_engine = nullptr;
}

std::wstring modelPath() {
    engine();
    return g_modelPath;
}

std::string EngineBackend::convert(const std::string& context, const std::string& keys) {
    return convertChosen(context, keys, Choice{});
}

std::string EngineBackend::convertChosen(const std::string& context, const std::string& keys, const Choice& choice) {
    TszEngine* e = engine();
    if (!e) return {};
    char buf[TSZ_OUT_BYTES];
    bool chosen = !choice.empty();
    int32_t n = tsz_convert_at(e, context.c_str(), keys.c_str(), chosen ? choice.text.c_str() : "",
                               chosen ? static_cast<uint32_t>(choice.keys) : 0,
                               chosen ? static_cast<uint32_t>(choice.text.size()) : 0, buf, sizeof buf);
    return n > 0 ? std::string(buf, static_cast<size_t>(n)) : std::string();
}

Hint EngineBackend::hint() const {
    TszEngine* e = engine();
    switch (e ? tsz_hint(e) : 0) {
        case TSZ_HINT_COMMIT_BEFORE_NEXT: return Hint::CommitBeforeNext;
        case TSZ_HINT_OVERFLOW: return Hint::Overflow;
        default: return Hint::None;
    }
}

std::vector<std::string> EngineBackend::candidates(const std::string& context, const std::string& keys, size_t n) {
    return candidatesChosen(context, keys, Choice{}, n);
}

std::vector<std::string> EngineBackend::candidatesChosen(const std::string& context, const std::string& keys,
                                                         const Choice& choice, size_t n) {
    // Whole-row n-best from the engine's beam search (TSZ_MODE_SENTENCE), best first.
    TszEngine* e = engine();
    if (!e || n == 0) return {};
    uint32_t want = static_cast<uint32_t>(n);
    if (want > tsz_max_candidates()) want = tsz_max_candidates();
    std::string buf(TSZ_CANDIDATES_BYTES, '\0');  // 10 KiB: not on the host application's stack
    bool chosen = !choice.empty();
    int32_t got = tsz_candidates_at(e, context.c_str(), keys.c_str(), chosen ? choice.text.c_str() : "",
                                    chosen ? static_cast<uint32_t>(choice.keys) : 0,
                                    chosen ? static_cast<uint32_t>(choice.text.size()) : 0, TSZ_MODE_SENTENCE, want,
                                    buf.data(), buf.size());
    std::vector<std::string> out;
    const char* p = buf.data();
    for (int32_t i = 0; i < got && *p; ++i) {
        std::string c(p);
        p += c.size() + 1;
        out.push_back(std::move(c));
    }
    return out;
}

size_t EngineBackend::maxKeys() const {
    TszEngine* e = engine();
    return e ? tsz_max_keys(e) : 0;
}

size_t EngineBackend::unitStart(const std::string& keys, const std::string& output) {
    // the rule needs no engine (and no model)
    return tsz_unit_start(keys.c_str(), output.c_str());
}

}  // namespace tsz::win
