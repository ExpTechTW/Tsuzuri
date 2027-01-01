// The candidate window: a per-pixel-alpha layered popup drawn with Direct2D and DirectWrite from the layout in
// core/candidate_layout (rounded card, soft shadow, accent highlight, light/dark from the system). It never
// takes focus; a click picks a candidate.
#pragma once

#include <windows.h>

#include <functional>
#include <string>
#include <vector>

#include "../core/candidate_layout.h"

struct ID2D1Factory;
struct IDWriteFactory;
struct IDWriteTextFormat;

namespace tsz::win {

class CandidateWindow {
public:
    using PickFn = std::function<void(size_t indexInPage)>;

    explicit CandidateWindow(PickFn onPick);
    ~CandidateWindow();
    CandidateWindow(const CandidateWindow&) = delete;
    CandidateWindow& operator=(const CandidateWindow&) = delete;

    // `anchor` is the composition's bounding box in screen coordinates; the window goes below it (above when
    // there is no room), with the candidate text lined up with the composition's left edge. Row `taggedInPage`
    // (kNoTag for none) gets `tag` after its text: the keys as typed.
    void show(const std::vector<std::string>& page, size_t selectedInPage, size_t pageIndex, size_t pageCount,
              const RECT& anchor, size_t taggedInPage = kNoTag, const std::string& tag = "");
    void hide();
    bool visible() const { return visible_; }

private:
    static LRESULT CALLBACK wndProc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp);
    bool ensureWindow();
    bool ensureFactories();
    void releaseFormats();
    IDWriteTextFormat* format(FontRole role);
    float measure(const std::string& text, FontRole role);
    void render(const RECT& anchor);
    void onClick(int x, int y);

    PickFn onPick_;
    HWND hwnd_ = nullptr;
    bool visible_ = false;
    ID2D1Factory* d2d_ = nullptr;
    IDWriteFactory* dwrite_ = nullptr;
    IDWriteTextFormat* formats_[4] = {nullptr, nullptr, nullptr, nullptr};
    std::vector<std::string> page_;
    size_t selected_ = 0, pageIndex_ = 0, pageCount_ = 1, tagged_ = kNoTag;
    std::string tag_;
    CandidateLayout layout_;
    CandidateMetrics metrics_;
    float scale_ = 1.0f;
};

}  // namespace tsz::win
