// The Tsuzuri TSF text service: key events in, a composition (underlined, inline in the application) and
// the candidate window out. The decisions are made by core/Composer; this class only talks to TSF.
#pragma once

#include <memory>

#include "../core/composer.h"
#include "candidate_window.h"
#include "com.h"
#include "compat.h"
#include "engine_bridge.h"

namespace tsz::win {

class TextService final : public ITfTextInputProcessorEx,
                          public ITfKeyEventSink,
                          public ITfCompositionSink,
                          public ITfThreadMgrEventSink,
                          public ITfDisplayAttributeProvider {
public:
    TextService();

    // IUnknown
    STDMETHODIMP QueryInterface(REFIID riid, void** ppv) override;
    STDMETHODIMP_(ULONG) AddRef() override;
    STDMETHODIMP_(ULONG) Release() override;

    // ITfTextInputProcessor(Ex)
    STDMETHODIMP Activate(ITfThreadMgr* threadMgr, TfClientId client) override;
    STDMETHODIMP ActivateEx(ITfThreadMgr* threadMgr, TfClientId client, DWORD flags) override;
    STDMETHODIMP Deactivate() override;

    // ITfKeyEventSink
    STDMETHODIMP OnSetFocus(BOOL foreground) override;
    STDMETHODIMP OnTestKeyDown(ITfContext* ctx, WPARAM wp, LPARAM lp, BOOL* eaten) override;
    STDMETHODIMP OnKeyDown(ITfContext* ctx, WPARAM wp, LPARAM lp, BOOL* eaten) override;
    STDMETHODIMP OnTestKeyUp(ITfContext* ctx, WPARAM wp, LPARAM lp, BOOL* eaten) override;
    STDMETHODIMP OnKeyUp(ITfContext* ctx, WPARAM wp, LPARAM lp, BOOL* eaten) override;
    STDMETHODIMP OnPreservedKey(ITfContext* ctx, REFGUID guid, BOOL* eaten) override;

    // ITfCompositionSink
    STDMETHODIMP OnCompositionTerminated(TfEditCookie ec, ITfComposition* composition) override;

    // ITfThreadMgrEventSink
    STDMETHODIMP OnInitDocumentMgr(ITfDocumentMgr* doc) override;
    STDMETHODIMP OnUninitDocumentMgr(ITfDocumentMgr* doc) override;
    STDMETHODIMP OnSetFocus(ITfDocumentMgr* focus, ITfDocumentMgr* previous) override;
    STDMETHODIMP OnPushContext(ITfContext* ctx) override;
    STDMETHODIMP OnPopContext(ITfContext* ctx) override;

    // ITfDisplayAttributeProvider
    STDMETHODIMP EnumDisplayAttributeInfo(IEnumTfDisplayAttributeInfo** out) override;
    STDMETHODIMP GetDisplayAttributeInfo(REFGUID guid, ITfDisplayAttributeInfo** out) override;

private:
    ~TextService();

    KeyEvent makeEvent(WPARAM wp, LPARAM lp) const;
    // The context takes no input method: keyboard disabled, an empty context, or a password field seen before.
    bool offLimits(ITfContext* ctx) const;
    void handleKey(ITfContext* ctx, const KeyEvent& e);
    // Commits what is composed; false if TSF would not run the edit session (only with TF_ES_SYNC).
    bool commitNow(ITfContext* ctx, DWORD mode = TF_ES_ASYNCDONTCARE);
    void onPick(size_t indexInPage);

    // inside edit sessions
    HRESULT apply(TfEditCookie ec, ITfContext* ctx, const Effect& fx);
    bool isPassword(TfEditCookie ec, ITfContext* ctx);
    std::optional<std::string> readContext(TfEditCookie ec, ITfContext* ctx);
    HRESULT setComposition(TfEditCookie ec, ITfContext* ctx, const std::wstring& text);
    HRESULT endComposition(TfEditCookie ec, ITfContext* ctx, const std::wstring& text);
    void updateCandidates(TfEditCookie ec, ITfContext* ctx);
    bool compositionRect(TfEditCookie ec, ITfContext* ctx, RECT& rc);

    LONG ref_ = 1;
    ComPtr<ITfThreadMgr> threadMgr_;
    TfClientId client_ = TF_CLIENTID_NULL;
    DWORD threadMgrCookie_ = TF_INVALID_COOKIE;
    bool keySinkAdvised_ = false;
    TfGuidAtom attrAtom_ = TF_INVALID_GUIDATOM;
    ComPtr<ITfComposition> composition_;
    ComPtr<ITfContext> compositionContext_;
    WPARAM lastEatenKey_ = 0;
    // A password field (input scope IS_PASSWORD): its keys go to the application untouched.
    ComPtr<ITfContext> passwordContext_;

    EngineBackend backend_;
    Composer composer_{backend_};
    std::unique_ptr<CandidateWindow> candidates_;
};

}  // namespace tsz::win
