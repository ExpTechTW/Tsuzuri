// An ITfEditSession that runs a function: TSF grants document access only inside edit sessions.
#pragma once

#include <functional>
#include <new>

#include "compat.h"
#include "globals.h"

namespace tsz::win {

class EditSession final : public ITfEditSession {
public:
    using Fn = std::function<HRESULT(TfEditCookie)>;
    explicit EditSession(Fn fn) : fn_(std::move(fn)) { objectCreated(); }

    STDMETHODIMP QueryInterface(REFIID riid, void** ppv) override {
        if (!ppv) return E_INVALIDARG;
        if (riid == __uuidof(IUnknown) || riid == __uuidof(ITfEditSession)) {
            *ppv = static_cast<ITfEditSession*>(this);
            AddRef();
            return S_OK;
        }
        *ppv = nullptr;
        return E_NOINTERFACE;
    }
    STDMETHODIMP_(ULONG) AddRef() override { return static_cast<ULONG>(InterlockedIncrement(&ref_)); }
    STDMETHODIMP_(ULONG) Release() override {
        LONG r = InterlockedDecrement(&ref_);
        if (r == 0) delete this;
        return static_cast<ULONG>(r);
    }
    STDMETHODIMP DoEditSession(TfEditCookie ec) override { return fn_(ec); }

private:
    ~EditSession() { objectDestroyed(); }
    Fn fn_;
    LONG ref_ = 1;
};

// Runs `fn` in a read-write edit session: by default synchronously when TSF allows it (it does inside
// OnKeyDown), otherwise queued; with TF_ES_SYNC it fails (TF_E_SYNCHRONOUS) rather than queue. The function
// must capture what it needs by value.
inline HRESULT runEditSession(ITfContext* ctx, TfClientId client, EditSession::Fn fn,
                              DWORD mode = TF_ES_ASYNCDONTCARE) {
    if (!ctx) return E_INVALIDARG;
    auto* s = new (std::nothrow) EditSession(std::move(fn));
    if (!s) return E_OUTOFMEMORY;
    HRESULT result = E_FAIL;
    HRESULT hr = ctx->RequestEditSession(client, s, mode | TF_ES_READWRITE, &result);
    s->Release();
    return FAILED(hr) ? hr : result;
}

}  // namespace tsz::win
