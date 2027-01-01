#include "text_service.h"

#include <inputscope.h>

#include <algorithm>
#include <cwctype>
#include <new>

#include "display_attribute.h"
#include "edit_session.h"
#include "globals.h"
#include "guids.h"
#include "../core/strings.h"

namespace tsz::win {

TextService::TextService() { objectCreated(); }
TextService::~TextService() { objectDestroyed(); }

// --- IUnknown -------------------------------------------------------------------------------------------

STDMETHODIMP TextService::QueryInterface(REFIID riid, void** ppv) {
    if (!ppv) return E_INVALIDARG;
    *ppv = nullptr;
    if (riid == __uuidof(IUnknown) || riid == __uuidof(ITfTextInputProcessor) ||
        riid == __uuidof(ITfTextInputProcessorEx))
        *ppv = static_cast<ITfTextInputProcessorEx*>(this);
    else if (riid == __uuidof(ITfKeyEventSink))
        *ppv = static_cast<ITfKeyEventSink*>(this);
    else if (riid == __uuidof(ITfCompositionSink))
        *ppv = static_cast<ITfCompositionSink*>(this);
    else if (riid == __uuidof(ITfThreadMgrEventSink))
        *ppv = static_cast<ITfThreadMgrEventSink*>(this);
    else if (riid == __uuidof(ITfDisplayAttributeProvider))
        *ppv = static_cast<ITfDisplayAttributeProvider*>(this);
    if (!*ppv) return E_NOINTERFACE;
    AddRef();
    return S_OK;
}

STDMETHODIMP_(ULONG) TextService::AddRef() { return static_cast<ULONG>(InterlockedIncrement(&ref_)); }

STDMETHODIMP_(ULONG) TextService::Release() {
    LONG r = InterlockedDecrement(&ref_);
    if (r == 0) delete this;
    return static_cast<ULONG>(r);
}

// --- activation -----------------------------------------------------------------------------------------

STDMETHODIMP TextService::Activate(ITfThreadMgr* threadMgr, TfClientId client) {
    return ActivateEx(threadMgr, client, 0);
}

STDMETHODIMP TextService::ActivateEx(ITfThreadMgr* threadMgr, TfClientId client, DWORD) {
    threadMgr_ = threadMgr;
    client_ = client;
    ComPtr<ITfKeystrokeMgr> keys;
    if (SUCCEEDED(threadMgr_.as(keys)))
        keySinkAdvised_ = SUCCEEDED(keys->AdviseKeyEventSink(client_, static_cast<ITfKeyEventSink*>(this), TRUE));
    ComPtr<ITfSource> source;
    if (SUCCEEDED(threadMgr_.as(source)))
        source->AdviseSink(__uuidof(ITfThreadMgrEventSink), static_cast<ITfThreadMgrEventSink*>(this),
                           &threadMgrCookie_);
    ComPtr<ITfCategoryMgr> cats;
    if (SUCCEEDED(CoCreateInstance(kClsidCategoryMgr, nullptr, CLSCTX_INPROC_SERVER, __uuidof(ITfCategoryMgr),
                                   cats.putVoid())))
        cats->RegisterGUID(kGuidDisplayAttrInput, &attrAtom_);
    candidates_ = std::make_unique<CandidateWindow>([this](size_t i) { onPick(i); });
    // HKCU\Software\Tsuzuri: BackspaceByUnit, FullWidthPunctuation (DWORD, 0 = off; both default on)
    Options o;
    auto flag = [](const wchar_t* name, bool fallback) {
        DWORD v = fallback ? 1 : 0, size = sizeof v;
        RegGetValueW(HKEY_CURRENT_USER, L"Software\\Tsuzuri", name, RRF_RT_REG_DWORD, nullptr, &v, &size);
        return v != 0;
    };
    o.backspaceByUnit = flag(L"BackspaceByUnit", true);
    o.fullWidthPunct = flag(L"FullWidthPunctuation", true);
    // terminals get half-width punctuation (the text service runs inside the application's process)
    wchar_t exe[MAX_PATH];
    DWORD len = GetModuleFileNameW(nullptr, exe, MAX_PATH);
    std::wstring name(exe, len < MAX_PATH ? len : 0);
    name = name.substr(name.find_last_of(L"\\/") + 1);
    for (auto& ch : name) ch = static_cast<wchar_t>(std::towlower(ch));
    for (const wchar_t* t : {L"windowsterminal.exe", L"openconsole.exe", L"conhost.exe", L"cmd.exe", L"powershell.exe",
                             L"pwsh.exe", L"wezterm-gui.exe", L"alacritty.exe", L"mintty.exe", L"putty.exe"})
        o.terminal = o.terminal || name == t;
    composer_.setOptions(o);
    return keySinkAdvised_ ? S_OK : E_FAIL;
}

STDMETHODIMP TextService::Deactivate() {
    // commit now or not at all: a queued session would run after this object let go of the composition
    if (composer_.composing() && !(compositionContext_ && commitNow(compositionContext_.get(), TF_ES_SYNC)))
        composer_.terminated();
    candidates_.reset();
    if (threadMgr_) {
        ComPtr<ITfKeystrokeMgr> keys;
        if (keySinkAdvised_ && SUCCEEDED(threadMgr_.as(keys))) keys->UnadviseKeyEventSink(client_);
        ComPtr<ITfSource> source;
        if (threadMgrCookie_ != TF_INVALID_COOKIE && SUCCEEDED(threadMgr_.as(source)))
            source->UnadviseSink(threadMgrCookie_);
    }
    keySinkAdvised_ = false;
    threadMgrCookie_ = TF_INVALID_COOKIE;
    composition_.reset();
    compositionContext_.reset();
    threadMgr_.reset();
    client_ = TF_CLIENTID_NULL;
    return S_OK;
}

// --- keys -----------------------------------------------------------------------------------------------

KeyEvent TextService::makeEvent(WPARAM wp, LPARAM lp) const {
    KeyEvent e;
    e.vk = static_cast<uint32_t>(wp);
    e.scan = static_cast<uint32_t>((lp >> 16) & 0xFF);
    e.extended = ((lp >> 24) & 1) != 0;
    e.shift = (GetKeyState(VK_SHIFT) & 0x8000) != 0;
    e.ctrl = (GetKeyState(VK_CONTROL) & 0x8000) != 0;
    e.alt = (GetKeyState(VK_MENU) & 0x8000) != 0;
    e.win = ((GetKeyState(VK_LWIN) | GetKeyState(VK_RWIN)) & 0x8000) != 0;
    e.capsLock = (GetKeyState(VK_CAPITAL) & 1) != 0;
    e.repeat = ((lp >> 30) & 1) != 0;
    return e;
}

STDMETHODIMP TextService::OnSetFocus(BOOL foreground) {
    if (!foreground && candidates_) candidates_->hide();
    return S_OK;
}

// Keyboard disabled or an empty context (compartments the application sets), or the password field found
// when a composition was about to start: the keys are not ours.
bool TextService::offLimits(ITfContext* ctx) const {
    if (!ctx) return true;
    if (passwordContext_ && passwordContext_.get() == ctx) return true;
    ComPtr<ITfCompartmentMgr> mgr;
    if (FAILED(ctx->QueryInterface(__uuidof(ITfCompartmentMgr), mgr.putVoid())) || !mgr) return false;
    for (const GUID* g : {&kGuidCompartmentKeyboardDisabled, &kGuidCompartmentEmptyContext}) {
        ComPtr<ITfCompartment> c;
        VARIANT v;
        VariantInit(&v);
        if (SUCCEEDED(mgr->GetCompartment(*g, c.put())) && c && SUCCEEDED(c->GetValue(&v))) {
            bool on = v.vt == VT_I4 && v.lVal != 0;
            VariantClear(&v);
            if (on) return true;
        }
    }
    return false;
}

STDMETHODIMP TextService::OnTestKeyDown(ITfContext* ctx, WPARAM wp, LPARAM lp, BOOL* eaten) {
    if (!eaten) return E_INVALIDARG;
    *eaten = FALSE;
    if (offLimits(ctx)) return S_OK;
    Disposition d = composer_.classify(makeEvent(wp, lp));
    if (d == Disposition::CommitThenPass && commitNow(ctx, TF_ES_SYNC)) {
        // committed here: the key is not claimed, so every host delivers it to the application as usual
        return S_OK;
    }
    // Otherwise CommitThenPass is "eaten" by the test so that OnKeyDown runs (TSF calls it only for keys the test
    // claims); OnKeyDown commits and then declines the key, which goes on to the application after the commit.
    *eaten = d != Disposition::PassThrough;
    return S_OK;
}

STDMETHODIMP TextService::OnKeyDown(ITfContext* ctx, WPARAM wp, LPARAM lp, BOOL* eaten) {
    if (!eaten) return E_INVALIDARG;
    *eaten = FALSE;
    if (offLimits(ctx)) return S_OK;
    KeyEvent e = makeEvent(wp, lp);
    switch (composer_.classify(e)) {
        case Disposition::Eat:
            handleKey(ctx, e);
            lastEatenKey_ = wp;
            *eaten = TRUE;
            break;
        case Disposition::CommitThenPass:
            commitNow(ctx);
            break;
        case Disposition::PassThrough:
            break;
    }
    return S_OK;
}

STDMETHODIMP TextService::OnTestKeyUp(ITfContext*, WPARAM wp, LPARAM, BOOL* eaten) {
    if (!eaten) return E_INVALIDARG;
    *eaten = lastEatenKey_ != 0 && wp == lastEatenKey_;
    return S_OK;
}

STDMETHODIMP TextService::OnKeyUp(ITfContext*, WPARAM wp, LPARAM, BOOL* eaten) {
    if (!eaten) return E_INVALIDARG;
    *eaten = lastEatenKey_ != 0 && wp == lastEatenKey_;
    if (*eaten) lastEatenKey_ = 0;
    return S_OK;
}

STDMETHODIMP TextService::OnPreservedKey(ITfContext*, REFGUID, BOOL* eaten) {
    if (eaten) *eaten = FALSE;
    return S_OK;
}

void TextService::handleKey(ITfContext* ctx, const KeyEvent& e) {
    ComPtr<ITfContext> c(ctx);
    ComPtr<ITfKeyEventSink> keep(static_cast<ITfKeyEventSink*>(this));  // alive until the session ran
    runEditSession(ctx, client_, [this, c, keep, e](TfEditCookie ec) {
        if (!composer_.composing() && isPassword(ec, c.get())) {
            // a password field: type the key itself, never a composition, and leave its later keys alone
            passwordContext_ = c;
            auto key = keyToken(e, false);
            return key ? endComposition(ec, c.get(), toUtf16(key->raw)) : S_OK;
        }
        Effect fx = composer_.handle(e, [&] { return readContext(ec, c.get()); });
        return apply(ec, c.get(), fx);
    });
}

// The input scope at the selection says IS_PASSWORD.
bool TextService::isPassword(TfEditCookie ec, ITfContext* ctx) {
    ComPtr<ITfReadOnlyProperty> prop;
    if (!ctx || FAILED(ctx->GetAppProperty(kGuidPropInputScope, prop.put())) || !prop) return false;
    TF_SELECTION sel{};
    ULONG n = 0;
    if (FAILED(ctx->GetSelection(ec, TF_DEFAULT_SELECTION, 1, &sel, &n)) || n == 0 || !sel.range) return false;
    VARIANT v;
    VariantInit(&v);
    HRESULT hr = prop->GetValue(ec, sel.range, &v);
    sel.range->Release();
    bool password = false;
    if (SUCCEEDED(hr) && v.vt == VT_UNKNOWN && v.punkVal) {
        ComPtr<ITfInputScope> scope;
        if (SUCCEEDED(v.punkVal->QueryInterface(__uuidof(ITfInputScope), scope.putVoid())) && scope) {
            InputScope* scopes = nullptr;
            UINT count = 0;
            if (SUCCEEDED(scope->GetInputScopes(&scopes, &count)) && scopes) {
                for (UINT i = 0; i < count; ++i) password = password || scopes[i] == IS_PASSWORD;
                CoTaskMemFree(scopes);
            }
        }
    }
    VariantClear(&v);
    return password;
}

bool TextService::commitNow(ITfContext* ctx, DWORD mode) {
    if (!composer_.composing()) return true;
    ComPtr<ITfContext> c(compositionContext_ ? compositionContext_.get() : ctx);
    if (!c) return false;
    ComPtr<ITfKeyEventSink> keep(static_cast<ITfKeyEventSink*>(this));
    HRESULT hr = runEditSession(
        c.get(), client_, [this, c, keep](TfEditCookie ec) { return apply(ec, c.get(), composer_.commit()); }, mode);
    return SUCCEEDED(hr);
}

void TextService::onPick(size_t indexInPage) {
    if (!compositionContext_) return;
    ComPtr<ITfContext> c(compositionContext_);
    ComPtr<ITfKeyEventSink> keep(static_cast<ITfKeyEventSink*>(this));
    size_t index = composer_.pageStart() + indexInPage;
    runEditSession(c.get(), client_,
                   [this, c, keep, index](TfEditCookie ec) { return apply(ec, c.get(), composer_.pick(index)); });
}

// --- edit session work ----------------------------------------------------------------------------------

HRESULT TextService::apply(TfEditCookie ec, ITfContext* ctx, const Effect& fx) {
    ITfContext* target = compositionContext_ ? compositionContext_.get() : ctx;
    if (fx.commit) endComposition(ec, target, toUtf16(fx.commitText));
    if (fx.cancel) endComposition(ec, target, L"");
    if (fx.updatePreedit) setComposition(ec, compositionContext_ ? compositionContext_.get() : ctx, toUtf16(fx.preedit));
    updateCandidates(ec, compositionContext_ ? compositionContext_.get() : ctx);
    return S_OK;
}

// nullopt: the application gives no text (the composer then uses what it committed).
std::optional<std::string> TextService::readContext(TfEditCookie ec, ITfContext* ctx) {
    TF_SELECTION sel{};
    ULONG n = 0;
    if (FAILED(ctx->GetSelection(ec, TF_DEFAULT_SELECTION, 1, &sel, &n)) || n == 0 || !sel.range) return std::nullopt;
    ComPtr<ITfRange> r;
    sel.range->Clone(r.put());
    sel.range->Release();
    if (!r) return std::nullopt;
    r->Collapse(ec, TF_ANCHOR_START);
    LONG moved = 0;
    // UTF-16 units: twice the characters the composer keeps, for surrogate pairs
    r->ShiftStart(ec, -static_cast<LONG>(2 * Composer::kContextChars), &moved, nullptr);
    WCHAR buf[2 * Composer::kContextChars + 1];
    ULONG got = 0;
    if (FAILED(r->GetText(ec, 0, buf, 2 * Composer::kContextChars, &got))) return std::nullopt;
    const WCHAR* p = buf;
    if (got > 0 && buf[0] >= 0xDC00 && buf[0] <= 0xDFFF) ++p, --got;  // the shift split a surrogate pair
    return toUtf8(p, got);
}

static void moveCaretToEnd(TfEditCookie ec, ITfContext* ctx, ITfRange* range) {
    ComPtr<ITfRange> caret;
    if (FAILED(range->Clone(caret.put()))) return;
    caret->Collapse(ec, TF_ANCHOR_END);
    TF_SELECTION sel{};
    sel.range = caret.get();
    sel.style.ase = TF_AE_NONE;
    sel.style.fInterimChar = FALSE;
    ctx->SetSelection(ec, 1, &sel);
}

HRESULT TextService::setComposition(TfEditCookie ec, ITfContext* ctx, const std::wstring& text) {
    if (!ctx) return E_INVALIDARG;
    if (!composition_) {
        ComPtr<ITfInsertAtSelection> insert;
        ComPtr<ITfContextComposition> contextComposition;
        if (FAILED(ctx->QueryInterface(__uuidof(ITfInsertAtSelection), insert.putVoid())) ||
            FAILED(ctx->QueryInterface(__uuidof(ITfContextComposition), contextComposition.putVoid())))
            return E_FAIL;
        ComPtr<ITfRange> at;
        HRESULT hr = insert->InsertTextAtSelection(ec, TF_IAS_QUERYONLY, nullptr, 0, at.put());
        if (FAILED(hr)) return hr;
        hr = contextComposition->StartComposition(ec, at.get(), static_cast<ITfCompositionSink*>(this),
                                                  composition_.put());
        if (FAILED(hr) || !composition_) {
            composition_.reset();
            return FAILED(hr) ? hr : E_FAIL;
        }
        compositionContext_ = ctx;
    }
    ComPtr<ITfRange> range;
    if (FAILED(composition_->GetRange(range.put())) || !range) return E_FAIL;
    HRESULT hr = range->SetText(ec, 0, text.c_str(), static_cast<LONG>(text.size()));
    if (FAILED(hr)) return hr;
    if (attrAtom_ != TF_INVALID_GUIDATOM) {
        ComPtr<ITfProperty> prop;
        if (SUCCEEDED(ctx->GetProperty(kGuidPropAttribute, prop.put()))) {
            VARIANT v;
            VariantInit(&v);
            v.vt = VT_I4;
            v.lVal = static_cast<LONG>(attrAtom_);
            prop->SetValue(ec, range.get(), &v);
        }
    }
    moveCaretToEnd(ec, ctx, range.get());
    return S_OK;
}

HRESULT TextService::endComposition(TfEditCookie ec, ITfContext* ctx, const std::wstring& text) {
    if (!ctx) return E_INVALIDARG;
    if (composition_) {
        ComPtr<ITfRange> range;
        if (SUCCEEDED(composition_->GetRange(range.put())) && range) {
            range->SetText(ec, 0, text.c_str(), static_cast<LONG>(text.size()));
            ComPtr<ITfProperty> prop;
            if (SUCCEEDED(ctx->GetProperty(kGuidPropAttribute, prop.put()))) prop->Clear(ec, range.get());
            moveCaretToEnd(ec, ctx, range.get());
        }
        composition_->EndComposition(ec);
        composition_.reset();
        compositionContext_.reset();
    } else if (!text.empty()) {
        ComPtr<ITfInsertAtSelection> insert;
        if (FAILED(ctx->QueryInterface(__uuidof(ITfInsertAtSelection), insert.putVoid()))) return E_FAIL;
        ComPtr<ITfRange> range;
        HRESULT hr = insert->InsertTextAtSelection(ec, 0, text.c_str(), static_cast<LONG>(text.size()), range.put());
        if (FAILED(hr)) return hr;
        if (range) moveCaretToEnd(ec, ctx, range.get());
    }
    return S_OK;
}

bool TextService::compositionRect(TfEditCookie ec, ITfContext* ctx, RECT& rc) {
    if (ctx && composition_) {
        ComPtr<ITfContextView> view;
        ComPtr<ITfRange> range;
        BOOL clipped = FALSE;
        if (SUCCEEDED(ctx->GetActiveView(view.put())) && SUCCEEDED(composition_->GetRange(range.put())) &&
            SUCCEEDED(view->GetTextExt(ec, range.get(), &rc, &clipped)) && rc.bottom > rc.top)
            return true;
    }
    // no layout from the application: the system caret, else the mouse
    GUITHREADINFO gti{};
    gti.cbSize = sizeof gti;
    if (GetGUIThreadInfo(GetCurrentThreadId(), &gti) && gti.hwndCaret) {
        rc = gti.rcCaret;
        MapWindowPoints(gti.hwndCaret, nullptr, reinterpret_cast<POINT*>(&rc), 2);
        return true;
    }
    POINT p{};
    GetCursorPos(&p);
    rc = RECT{p.x, p.y, p.x + 1, p.y + 20};
    return true;
}

void TextService::updateCandidates(TfEditCookie ec, ITfContext* ctx) {
    if (!candidates_) return;
    if (!composer_.candidatesOpen()) {
        candidates_->hide();
        return;
    }
    RECT rc{};
    compositionRect(ec, ctx, rc);
    const auto& all = composer_.candidates();
    size_t start = composer_.pageStart();
    size_t end = std::min(all.size(), start + Composer::kPageSize);
    std::vector<std::string> page(all.begin() + static_cast<std::ptrdiff_t>(start),
                                  all.begin() + static_cast<std::ptrdiff_t>(end));
    size_t raw = composer_.rawIndex();
    size_t tagged = raw != Composer::kNone && raw >= start && raw < end ? raw - start : kNoTag;
    candidates_->show(page, composer_.selected() - start, start / Composer::kPageSize, composer_.pageCount(), rc, tagged,
                      rawTag(uiLanguageFromLangId(GetUserDefaultUILanguage())));
}

// --- composition and focus --------------------------------------------------------------------------------

STDMETHODIMP TextService::OnCompositionTerminated(TfEditCookie ec, ITfComposition*) {
    // the application ended the composition (a click elsewhere, a save): its text stays as it is
    if (composition_ && compositionContext_) {
        ComPtr<ITfRange> range;
        ComPtr<ITfProperty> prop;
        if (SUCCEEDED(composition_->GetRange(range.put())) && range &&
            SUCCEEDED(compositionContext_->GetProperty(kGuidPropAttribute, prop.put())))
            prop->Clear(ec, range.get());
    }
    composer_.terminated();
    composition_.reset();
    compositionContext_.reset();
    if (candidates_) candidates_->hide();
    return S_OK;
}

STDMETHODIMP TextService::OnInitDocumentMgr(ITfDocumentMgr*) { return S_OK; }
STDMETHODIMP TextService::OnUninitDocumentMgr(ITfDocumentMgr*) { return S_OK; }
STDMETHODIMP TextService::OnPushContext(ITfContext*) { return S_OK; }
STDMETHODIMP TextService::OnPopContext(ITfContext*) { return S_OK; }

STDMETHODIMP TextService::OnSetFocus(ITfDocumentMgr*, ITfDocumentMgr*) {
    passwordContext_.reset();
    if (composer_.composing() && compositionContext_) commitNow(compositionContext_.get());
    if (candidates_) candidates_->hide();
    return S_OK;
}

// --- display attributes -----------------------------------------------------------------------------------

STDMETHODIMP TextService::EnumDisplayAttributeInfo(IEnumTfDisplayAttributeInfo** out) {
    if (!out) return E_INVALIDARG;
    *out = new (std::nothrow) tsz::win::EnumDisplayAttributeInfo();
    return *out ? S_OK : E_OUTOFMEMORY;
}

STDMETHODIMP TextService::GetDisplayAttributeInfo(REFGUID guid, ITfDisplayAttributeInfo** out) {
    if (!out) return E_INVALIDARG;
    *out = nullptr;
    if (guid != kGuidDisplayAttrInput) return E_INVALIDARG;
    *out = new (std::nothrow) DisplayAttributeInfo();
    return *out ? S_OK : E_OUTOFMEMORY;
}

}  // namespace tsz::win
