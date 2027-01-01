#include "candidate_window.h"

#include <d2d1.h>
#include <dwrite.h>

#include <algorithm>
#include <cmath>

#include "globals.h"
#include "theme.h"

namespace tsz::win {
namespace {

const wchar_t kClassName[] = L"TsuzuriCandidateWindow";

template <class T>
void release(T*& p) {
    if (p) {
        p->Release();
        p = nullptr;
    }
}

D2D1_COLOR_F d2dColor(Color c) { return D2D1_COLOR_F{c.r, c.g, c.b, c.a}; }

D2D1_ROUNDED_RECT d2dRound(const RoundRect& r, float inset = 0) {
    D2D1_ROUNDED_RECT rr;
    rr.rect = D2D1_RECT_F{r.box.x + inset, r.box.y + inset, r.box.x + r.box.w - inset, r.box.y + r.box.h - inset};
    rr.radiusX = rr.radiusY = std::max(0.0f, r.radius - inset);
    return rr;
}

// GetDpiForWindow exists from Windows 10 1607; older systems use the system DPI.
UINT windowDpi(HWND hwnd) {
    using Fn = UINT(WINAPI*)(HWND);
    static Fn fn = reinterpret_cast<Fn>(
        reinterpret_cast<void*>(GetProcAddress(GetModuleHandleW(L"user32.dll"), "GetDpiForWindow")));
    if (fn && hwnd) {
        UINT d = fn(hwnd);
        if (d) return d;
    }
    HDC dc = GetDC(nullptr);
    UINT d = static_cast<UINT>(GetDeviceCaps(dc, LOGPIXELSY));
    ReleaseDC(nullptr, dc);
    return d ? d : 96;
}

}  // namespace

CandidateWindow::CandidateWindow(PickFn onPick) : onPick_(std::move(onPick)) {}

CandidateWindow::~CandidateWindow() {
    if (hwnd_) DestroyWindow(hwnd_);
    releaseFormats();
    release(dwrite_);
    release(d2d_);
}

bool CandidateWindow::ensureWindow() {
    if (hwnd_) return true;
    WNDCLASSEXW wc{};
    wc.cbSize = sizeof wc;
    wc.lpfnWndProc = wndProc;
    wc.hInstance = g_module;
    wc.hCursor = LoadCursorW(nullptr, reinterpret_cast<LPCWSTR>(IDC_ARROW));
    wc.lpszClassName = kClassName;
    RegisterClassExW(&wc);  // fails harmlessly when another instance in this process registered it
    hwnd_ = CreateWindowExW(WS_EX_LAYERED | WS_EX_TOOLWINDOW | WS_EX_TOPMOST | WS_EX_NOACTIVATE, kClassName, L"",
                            WS_POPUP, 0, 0, 1, 1, nullptr, nullptr, g_module, this);
    return hwnd_ != nullptr;
}

bool CandidateWindow::ensureFactories() {
    if (!d2d_ && FAILED(D2D1CreateFactory(D2D1_FACTORY_TYPE_SINGLE_THREADED, __uuidof(ID2D1Factory), nullptr,
                                          reinterpret_cast<void**>(&d2d_))))
        return false;
    if (!dwrite_ && FAILED(DWriteCreateFactory(DWRITE_FACTORY_TYPE_SHARED, __uuidof(IDWriteFactory),
                                               reinterpret_cast<IUnknown**>(&dwrite_))))
        return false;
    return true;
}

void CandidateWindow::releaseFormats() {
    for (auto& f : formats_) release(f);
}

IDWriteTextFormat* CandidateWindow::format(FontRole role) {
    int i = static_cast<int>(role);
    if (!formats_[i]) {
        const wchar_t* family = role == FontRole::Candidate ? L"Microsoft JhengHei UI" : L"Segoe UI";
        float size = role == FontRole::Candidate ? metrics_.candidateSize
                     : role == FontRole::Index   ? metrics_.indexSize
                     : role == FontRole::Tag     ? metrics_.tagSize
                                                 : metrics_.footerSize;
        DWRITE_FONT_WEIGHT weight = role == FontRole::Candidate ? DWRITE_FONT_WEIGHT_NORMAL : DWRITE_FONT_WEIGHT_MEDIUM;
        if (FAILED(dwrite_->CreateTextFormat(family, nullptr, weight, DWRITE_FONT_STYLE_NORMAL,
                                             DWRITE_FONT_STRETCH_NORMAL, size, L"zh-TW", &formats_[i])))
            return nullptr;
        formats_[i]->SetParagraphAlignment(DWRITE_PARAGRAPH_ALIGNMENT_CENTER);
        formats_[i]->SetWordWrapping(DWRITE_WORD_WRAPPING_NO_WRAP);
    }
    return formats_[i];
}

float CandidateWindow::measure(const std::string& text, FontRole role) {
    IDWriteTextFormat* f = format(role);
    if (!f) return 0;
    std::wstring w = toUtf16(text);
    IDWriteTextLayout* layout = nullptr;
    float width = 0;
    if (SUCCEEDED(dwrite_->CreateTextLayout(w.c_str(), static_cast<UINT32>(w.size()), f, 10000.0f, 100.0f, &layout))) {
        DWRITE_TEXT_METRICS m{};
        if (SUCCEEDED(layout->GetMetrics(&m))) width = m.widthIncludingTrailingWhitespace;
        layout->Release();
    }
    return width;
}

void CandidateWindow::show(const std::vector<std::string>& page, size_t selectedInPage, size_t pageIndex,
                           size_t pageCount, const RECT& anchor, size_t taggedInPage, const std::string& tag) {
    if (page.empty() || !ensureWindow() || !ensureFactories()) {
        hide();
        return;
    }
    page_ = page;
    selected_ = selectedInPage;
    pageIndex_ = pageIndex;
    pageCount_ = pageCount;
    tagged_ = taggedInPage;
    tag_ = tag;
    render(anchor);
}

void CandidateWindow::hide() {
    if (hwnd_ && visible_) ShowWindow(hwnd_, SW_HIDE);
    visible_ = false;
}

void CandidateWindow::render(const RECT& anchor) {
    scale_ = static_cast<float>(windowDpi(hwnd_)) / 96.0f;
    Theme theme = systemTheme();
    layout_ = layoutCandidates(page_, selected_, pageIndex_, pageCount_, theme,
                               [this](const std::string& s, FontRole r) { return measure(s, r); }, metrics_, tagged_, tag_);
    int w = static_cast<int>(std::ceil(layout_.width * scale_));
    int h = static_cast<int>(std::ceil(layout_.height * scale_));

    // place: candidate text under the composition's first character, flipped above if it does not fit
    float textX = layout_.card.x + metrics_.padding + metrics_.rowInset + metrics_.indexWidth + metrics_.gap;
    int x = anchor.left - static_cast<int>(textX * scale_);
    int y = anchor.bottom + static_cast<int>(4 * scale_) - static_cast<int>(layout_.card.y * scale_);
    MONITORINFO mi{};
    mi.cbSize = sizeof mi;
    if (GetMonitorInfoW(MonitorFromRect(&anchor, MONITOR_DEFAULTTONEAREST), &mi)) {
        const RECT& wa = mi.rcWork;
        int cardBottom = y + static_cast<int>((layout_.card.y + layout_.card.h) * scale_);
        if (cardBottom > wa.bottom)
            y = anchor.top - static_cast<int>(4 * scale_) - static_cast<int>((layout_.card.y + layout_.card.h) * scale_);
        x = std::max(static_cast<int>(wa.left - layout_.card.x * scale_),
                     std::min(x, static_cast<int>(wa.right - (layout_.card.x + layout_.card.w) * scale_)));
    }

    // draw into a premultiplied 32-bit DIB, then hand it to the layered window
    BITMAPINFO bi{};
    bi.bmiHeader.biSize = sizeof bi.bmiHeader;
    bi.bmiHeader.biWidth = w;
    bi.bmiHeader.biHeight = -h;  // top-down
    bi.bmiHeader.biPlanes = 1;
    bi.bmiHeader.biBitCount = 32;
    bi.bmiHeader.biCompression = BI_RGB;
    HDC screen = GetDC(nullptr);
    HDC mem = CreateCompatibleDC(screen);
    void* bits = nullptr;
    HBITMAP bmp = CreateDIBSection(screen, &bi, DIB_RGB_COLORS, &bits, nullptr, 0);
    HGDIOBJ old = SelectObject(mem, bmp);

    D2D1_RENDER_TARGET_PROPERTIES props{};
    props.type = D2D1_RENDER_TARGET_TYPE_DEFAULT;
    props.pixelFormat = D2D1_PIXEL_FORMAT{DXGI_FORMAT_B8G8R8A8_UNORM, D2D1_ALPHA_MODE_PREMULTIPLIED};
    props.dpiX = props.dpiY = 96.0f * scale_;  // draw in DIPs
    props.usage = D2D1_RENDER_TARGET_USAGE_GDI_COMPATIBLE;
    props.minLevel = D2D1_FEATURE_LEVEL_DEFAULT;
    ID2D1DCRenderTarget* rt = nullptr;
    if (bmp && SUCCEEDED(d2d_->CreateDCRenderTarget(&props, &rt))) {
        RECT bounds{0, 0, w, h};
        rt->BindDC(mem, &bounds);
        rt->BeginDraw();
        rt->Clear(D2D1_COLOR_F{0, 0, 0, 0});
        rt->SetTextAntialiasMode(D2D1_TEXT_ANTIALIAS_MODE_GRAYSCALE);  // no ClearType on a transparent surface
        ID2D1SolidColorBrush* brush = nullptr;
        rt->CreateSolidColorBrush(D2D1_COLOR_F{0, 0, 0, 1}, &brush);
        if (brush) {
            for (const auto& r : layout_.shadow) {
                brush->SetColor(d2dColor(r.fill));
                rt->FillRoundedRectangle(d2dRound(r), brush);
            }
            for (const auto& r : layout_.rects) {
                brush->SetColor(d2dColor(r.fill));
                rt->FillRoundedRectangle(d2dRound(r), brush);
                if (r.strokeWidth > 0) {
                    brush->SetColor(d2dColor(r.stroke));
                    rt->DrawRoundedRectangle(d2dRound(r, r.strokeWidth / 2), brush, r.strokeWidth);
                }
            }
            for (const auto& t : layout_.texts) {
                IDWriteTextFormat* f = format(t.role);
                if (!f) continue;
                f->SetTextAlignment(t.alignRight ? DWRITE_TEXT_ALIGNMENT_TRAILING : DWRITE_TEXT_ALIGNMENT_LEADING);
                brush->SetColor(d2dColor(t.color));
                std::wstring s = toUtf16(t.text);
                D2D1_RECT_F box{t.box.x, t.box.y, t.box.x + t.box.w, t.box.y + t.box.h};
                rt->DrawText(s.c_str(), static_cast<UINT32>(s.size()), f, box, brush,
                             D2D1_DRAW_TEXT_OPTIONS_CLIP, DWRITE_MEASURING_MODE_NATURAL);
            }
            brush->Release();
        }
        if (rt->EndDraw() == static_cast<HRESULT>(D2DERR_RECREATE_TARGET)) release(d2d_);
        rt->Release();

        POINT dst{x, y};
        SIZE size{w, h};
        POINT src{0, 0};
        BLENDFUNCTION blend{AC_SRC_OVER, 0, 255, AC_SRC_ALPHA};
        UpdateLayeredWindow(hwnd_, screen, &dst, &size, mem, &src, 0, &blend, ULW_ALPHA);
        SetWindowPos(hwnd_, HWND_TOPMOST, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE | SWP_SHOWWINDOW);
        visible_ = true;
    }
    SelectObject(mem, old);
    if (bmp) DeleteObject(bmp);
    DeleteDC(mem);
    ReleaseDC(nullptr, screen);
}

void CandidateWindow::onClick(int x, int y) {
    float fx = static_cast<float>(x) / scale_, fy = static_cast<float>(y) / scale_;
    float top = layout_.card.y + metrics_.padding;
    if (fx < layout_.card.x || fx > layout_.card.x + layout_.card.w || fy < top) return;
    size_t row = static_cast<size_t>((fy - top) / metrics_.rowHeight);
    if (row < page_.size() && onPick_) onPick_(row);
}

LRESULT CALLBACK CandidateWindow::wndProc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp) {
    if (msg == WM_NCCREATE) {
        auto* cs = reinterpret_cast<CREATESTRUCTW*>(lp);
        SetWindowLongPtrW(hwnd, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(cs->lpCreateParams));
    }
    auto* self = reinterpret_cast<CandidateWindow*>(GetWindowLongPtrW(hwnd, GWLP_USERDATA));
    switch (msg) {
        case WM_MOUSEACTIVATE:
            return MA_NOACTIVATE;
        case WM_LBUTTONUP:
            if (self) self->onClick(static_cast<short>(LOWORD(lp)), static_cast<short>(HIWORD(lp)));
            return 0;
        case WM_NCDESTROY:
            if (self) self->hwnd_ = nullptr;
            break;
        default:
            break;
    }
    return DefWindowProcW(hwnd, msg, wp, lp);
}

}  // namespace tsz::win
