// The display attribute of the composition (a solid underline in the text colour), and its enumerator.
#pragma once

#include "compat.h"

namespace tsz::win {

class DisplayAttributeInfo final : public ITfDisplayAttributeInfo {
public:
    DisplayAttributeInfo();
    STDMETHODIMP QueryInterface(REFIID riid, void** ppv) override;
    STDMETHODIMP_(ULONG) AddRef() override;
    STDMETHODIMP_(ULONG) Release() override;
    STDMETHODIMP GetGUID(GUID* guid) override;
    STDMETHODIMP GetDescription(BSTR* desc) override;
    STDMETHODIMP GetAttributeInfo(TF_DISPLAYATTRIBUTE* attr) override;
    STDMETHODIMP SetAttributeInfo(const TF_DISPLAYATTRIBUTE* attr) override;
    STDMETHODIMP Reset() override;

private:
    ~DisplayAttributeInfo();
    LONG ref_ = 1;
};

class EnumDisplayAttributeInfo final : public IEnumTfDisplayAttributeInfo {
public:
    EnumDisplayAttributeInfo();
    STDMETHODIMP QueryInterface(REFIID riid, void** ppv) override;
    STDMETHODIMP_(ULONG) AddRef() override;
    STDMETHODIMP_(ULONG) Release() override;
    STDMETHODIMP Clone(IEnumTfDisplayAttributeInfo** out) override;
    STDMETHODIMP Next(ULONG count, ITfDisplayAttributeInfo** info, ULONG* fetched) override;
    STDMETHODIMP Reset() override;
    STDMETHODIMP Skip(ULONG count) override;

private:
    ~EnumDisplayAttributeInfo();
    LONG ref_ = 1;
    ULONG index_ = 0;
};

}  // namespace tsz::win
