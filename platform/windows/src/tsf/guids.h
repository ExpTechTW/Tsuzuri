// Fixed identifiers of the Tsuzuri text service, and the TSF GUIDs it uses (defined here rather than taken
// from uuid.lib / libuuid, which differ between the Windows SDK and mingw-w64).
#pragma once

#include <windows.h>

namespace tsz::win {

// Tsuzuri's own (generated once; never change them, or installed profiles are orphaned).
extern const CLSID kClsidTextService;       // {2C18BB7C-B0AB-4F39-9293-0715A81CB5B5}
extern const GUID kGuidProfile;             // {3C73FBA1-5461-431B-BBD4-BC7ADA0A5433}
extern const GUID kGuidDisplayAttrInput;    // {4CF4FBA5-4CD4-4173-AC6F-265B59FD2BC8}

// Windows (msctf.h).
extern const CLSID kClsidInputProcessorProfiles;
extern const CLSID kClsidCategoryMgr;
extern const GUID kCatTipKeyboard;
extern const GUID kCatDisplayAttributeProvider;
extern const GUID kCatTipcapImmersiveSupport;
extern const GUID kCatTipcapSystraySupport;
extern const GUID kGuidPropAttribute;
extern const GUID kGuidCompartmentKeyboardDisabled;
extern const GUID kGuidCompartmentEmptyContext;
extern const GUID kGuidPropInputScope;

// Traditional Chinese (Taiwan).
constexpr LANGID kLangId = MAKELANGID(LANG_CHINESE, SUBLANG_CHINESE_TRADITIONAL);  // 0x0404

}  // namespace tsz::win
