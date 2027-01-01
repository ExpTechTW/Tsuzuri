#include "display_attribute.h"

#include <new>

#include "globals.h"
#include "guids.h"

namespace tsz::win {
namespace {

TF_DISPLAYATTRIBUTE inputAttribute() {
    TF_DISPLAYATTRIBUTE a{};
    a.crText.type = TF_CT_NONE;
    a.crBk.type = TF_CT_NONE;
    a.lsStyle = TF_LS_SOLID;
    a.fBoldLine = FALSE;
    a.crLine.type = TF_CT_NONE;
    a.bAttr = TF_ATTR_INPUT;
    return a;
}

}  // namespace

DisplayAttributeInfo::DisplayAttributeInfo() { objectCreated(); }
DisplayAttributeInfo::~DisplayAttributeInfo() { objectDestroyed(); }

STDMETHODIMP DisplayAttributeInfo::QueryInterface(REFIID riid, void** ppv) {
    if (!ppv) return E_INVALIDARG;
    if (riid == __uuidof(IUnknown) || riid == __uuidof(ITfDisplayAttributeInfo)) {
        *ppv = static_cast<ITfDisplayAttributeInfo*>(this);
        AddRef();
        return S_OK;
    }
    *ppv = nullptr;
    return E_NOINTERFACE;
}
STDMETHODIMP_(ULONG) DisplayAttributeInfo::AddRef() { return static_cast<ULONG>(InterlockedIncrement(&ref_)); }
STDMETHODIMP_(ULONG) DisplayAttributeInfo::Release() {
    LONG r = InterlockedDecrement(&ref_);
    if (r == 0) delete this;
    return static_cast<ULONG>(r);
}
STDMETHODIMP DisplayAttributeInfo::GetGUID(GUID* guid) {
    if (!guid) return E_INVALIDARG;
    *guid = kGuidDisplayAttrInput;
    return S_OK;
}
STDMETHODIMP DisplayAttributeInfo::GetDescription(BSTR* desc) {
    if (!desc) return E_INVALIDARG;
    *desc = SysAllocString(L"Tsuzuri composition");
    return *desc ? S_OK : E_OUTOFMEMORY;
}
STDMETHODIMP DisplayAttributeInfo::GetAttributeInfo(TF_DISPLAYATTRIBUTE* attr) {
    if (!attr) return E_INVALIDARG;
    *attr = inputAttribute();
    return S_OK;
}
STDMETHODIMP DisplayAttributeInfo::SetAttributeInfo(const TF_DISPLAYATTRIBUTE*) { return E_NOTIMPL; }
STDMETHODIMP DisplayAttributeInfo::Reset() { return S_OK; }

EnumDisplayAttributeInfo::EnumDisplayAttributeInfo() { objectCreated(); }
EnumDisplayAttributeInfo::~EnumDisplayAttributeInfo() { objectDestroyed(); }

STDMETHODIMP EnumDisplayAttributeInfo::QueryInterface(REFIID riid, void** ppv) {
    if (!ppv) return E_INVALIDARG;
    if (riid == __uuidof(IUnknown) || riid == __uuidof(IEnumTfDisplayAttributeInfo)) {
        *ppv = static_cast<IEnumTfDisplayAttributeInfo*>(this);
        AddRef();
        return S_OK;
    }
    *ppv = nullptr;
    return E_NOINTERFACE;
}
STDMETHODIMP_(ULONG) EnumDisplayAttributeInfo::AddRef() { return static_cast<ULONG>(InterlockedIncrement(&ref_)); }
STDMETHODIMP_(ULONG) EnumDisplayAttributeInfo::Release() {
    LONG r = InterlockedDecrement(&ref_);
    if (r == 0) delete this;
    return static_cast<ULONG>(r);
}
STDMETHODIMP EnumDisplayAttributeInfo::Clone(IEnumTfDisplayAttributeInfo** out) {
    if (!out) return E_INVALIDARG;
    auto* e = new (std::nothrow) EnumDisplayAttributeInfo();
    if (!e) return E_OUTOFMEMORY;
    e->index_ = index_;
    *out = e;
    return S_OK;
}
STDMETHODIMP EnumDisplayAttributeInfo::Next(ULONG count, ITfDisplayAttributeInfo** info, ULONG* fetched) {
    if (!info) return E_INVALIDARG;
    ULONG n = 0;
    while (n < count && index_ < 1) {  // one attribute: the composition
        info[n] = new (std::nothrow) DisplayAttributeInfo();
        if (!info[n]) break;
        ++n;
        ++index_;
    }
    if (fetched) *fetched = n;
    return n == count ? S_OK : S_FALSE;
}
STDMETHODIMP EnumDisplayAttributeInfo::Reset() {
    index_ = 0;
    return S_OK;
}
STDMETHODIMP EnumDisplayAttributeInfo::Skip(ULONG count) {
    index_ += count;
    return index_ <= 1 ? S_OK : S_FALSE;
}

}  // namespace tsz::win
