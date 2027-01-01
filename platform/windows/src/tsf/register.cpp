// regsvr32 registration: the COM class (HKCR\CLSID), the TSF input profile (Traditional Chinese) and the TSF
// categories (keyboard text service, display attribute provider, immersive apps, system tray).
#include <windows.h>

#include <string>

#include "com.h"
#include "compat.h"
#include "globals.h"
#include "guids.h"
#include "../../res/resource.h"

namespace tsz::win {
namespace {

const wchar_t kDescription[] = L"Tsuzuri \u7db4";  // 綴

std::wstring clsidKey() {
    wchar_t guid[64];
    StringFromGUID2(kClsidTextService, guid, 64);
    return std::wstring(L"CLSID\\") + guid;
}

LSTATUS setString(HKEY key, const wchar_t* name, const std::wstring& value) {
    return RegSetValueExW(key, name, 0, REG_SZ, reinterpret_cast<const BYTE*>(value.c_str()),
                          static_cast<DWORD>((value.size() + 1) * sizeof(wchar_t)));
}

HRESULT registerClass() {
    HKEY key = nullptr;
    if (RegCreateKeyExW(HKEY_CLASSES_ROOT, clsidKey().c_str(), 0, nullptr, 0, KEY_WRITE, nullptr, &key, nullptr) !=
        ERROR_SUCCESS)
        return E_ACCESSDENIED;  // regsvr32 must run elevated
    LSTATUS st = setString(key, nullptr, kDescription);
    HKEY inproc = nullptr;
    if (st == ERROR_SUCCESS)
        st = RegCreateKeyExW(key, L"InprocServer32", 0, nullptr, 0, KEY_WRITE, nullptr, &inproc, nullptr);
    if (st == ERROR_SUCCESS) {
        st = setString(inproc, nullptr, modulePath());
        if (st == ERROR_SUCCESS) st = setString(inproc, L"ThreadingModel", L"Apartment");
        RegCloseKey(inproc);
    }
    RegCloseKey(key);
    return st == ERROR_SUCCESS ? S_OK : HRESULT_FROM_WIN32(st);
}

// COM may not be initialised on the calling thread (regsvr32 does, installers may not).
struct ComScope {
    HRESULT hr = CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
    ~ComScope() {
        if (SUCCEEDED(hr)) CoUninitialize();
    }
};

const GUID* const kCategories[] = {&kCatTipKeyboard, &kCatDisplayAttributeProvider, &kCatTipcapImmersiveSupport,
                                   &kCatTipcapSystraySupport};

}  // namespace

HRESULT registerServer() {
    HRESULT hr = registerClass();
    if (FAILED(hr)) return hr;
    ComScope com;
    std::wstring path = modulePath();
    ComPtr<ITfInputProcessorProfileMgr> mgr;
    hr = CoCreateInstance(kClsidInputProcessorProfiles, nullptr, CLSCTX_INPROC_SERVER,
                          __uuidof(ITfInputProcessorProfileMgr), mgr.putVoid());
    if (FAILED(hr)) return hr;
    // A negative icon index is a resource id (ExtractIcon convention).
    hr = mgr->RegisterProfile(kClsidTextService, kLangId, kGuidProfile, kDescription,
                              static_cast<ULONG>(wcslen(kDescription)), path.c_str(),
                              static_cast<ULONG>(path.size()), static_cast<ULONG>(-IDI_TSUZURI), nullptr, 0, TRUE, 0);
    if (FAILED(hr)) return hr;
    ComPtr<ITfCategoryMgr> cats;
    hr = CoCreateInstance(kClsidCategoryMgr, nullptr, CLSCTX_INPROC_SERVER, __uuidof(ITfCategoryMgr), cats.putVoid());
    if (FAILED(hr)) return hr;
    for (const GUID* c : kCategories) {
        hr = cats->RegisterCategory(kClsidTextService, *c, kClsidTextService);
        if (FAILED(hr)) return hr;
    }
    return S_OK;
}

HRESULT unregisterServer() {
    {
        ComScope com;
        ComPtr<ITfCategoryMgr> cats;
        if (SUCCEEDED(CoCreateInstance(kClsidCategoryMgr, nullptr, CLSCTX_INPROC_SERVER, __uuidof(ITfCategoryMgr),
                                       cats.putVoid())))
            for (const GUID* c : kCategories) cats->UnregisterCategory(kClsidTextService, *c, kClsidTextService);
        ComPtr<ITfInputProcessorProfileMgr> mgr;
        if (SUCCEEDED(CoCreateInstance(kClsidInputProcessorProfiles, nullptr, CLSCTX_INPROC_SERVER,
                                       __uuidof(ITfInputProcessorProfileMgr), mgr.putVoid())))
            mgr->UnregisterProfile(kClsidTextService, kLangId, kGuidProfile, 0);
    }
    LSTATUS st = RegDeleteTreeW(HKEY_CLASSES_ROOT, clsidKey().c_str());
    return st == ERROR_SUCCESS || st == ERROR_FILE_NOT_FOUND ? S_OK : HRESULT_FROM_WIN32(st);
}

}  // namespace tsz::win
