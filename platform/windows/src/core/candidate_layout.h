// Geometry and colours of the candidate window, as drawing primitives. Pure C++: the Direct2D window
// (src/tsf/candidate_window.cpp) draws these, and tests/layout_preview.cpp writes the same primitives as SVG
// so that the design can be looked at without Windows.
//
// Design: a card with rounded corners and a soft shadow; one row per candidate with its number in a secondary
// colour; the highlighted row is a rounded pill in the system accent colour; a small page indicator when the
// list has more than one page; the keys-as-typed entry carries a small outlined tag (「原字」). Light and dark
// variants follow the system theme.
#pragma once

#include <functional>
#include <string>
#include <vector>

namespace tsz {

struct Color {
    float r = 0, g = 0, b = 0, a = 1;  // 0..1, not premultiplied
};

Color rgb(unsigned hex, float alpha = 1.0f);

struct Theme {
    bool dark = false;
    Color background, border, text, secondary, accent, accentText, accentSecondary, shadow;
    static Theme light(Color accent);
    static Theme darkTheme(Color accent);
};

struct RectF {
    float x = 0, y = 0, w = 0, h = 0;
};

enum class FontRole { Candidate, Index, Footer, Tag };

struct RoundRect {
    RectF box;
    float radius = 0;
    Color fill;
    Color stroke;
    float strokeWidth = 0;  // 0: no outline
};

struct TextItem {
    RectF box;  // the text is vertically centred in the box
    std::string text;
    FontRole role = FontRole::Candidate;
    Color color;
    bool alignRight = false;
};

// Sizes in device-independent pixels (96 per inch); the window scales them by its DPI.
struct CandidateMetrics {
    float candidateSize = 19.0f;
    float indexSize = 12.5f;
    float footerSize = 11.0f;
    float tagSize = 11.0f;
    float tagHeight = 17.0f;
    float tagPadding = 5.0f;     // tag text to its outline
    float tagGap = 7.0f;         // candidate text to the tag
    float rowHeight = 34.0f;
    float padding = 5.0f;        // card edge to rows
    float radius = 10.0f;        // card corners
    float rowRadius = 6.0f;      // highlight pill
    float indexWidth = 18.0f;    // number column
    float gap = 10.0f;           // number to candidate
    float rowInset = 10.0f;      // pill edge to number
    float footerHeight = 22.0f;
    float minCardWidth = 132.0f;
    float shadowMargin = 16.0f;  // transparent border around the card for the shadow
    float shadowOffsetY = 3.0f;
};

struct CandidateLayout {
    float width = 0, height = 0;  // whole window, shadow margin included
    RectF card;                   // the card inside the window
    std::vector<RoundRect> shadow;  // drawn first, outermost first
    std::vector<RoundRect> rects;   // card, then highlight
    std::vector<TextItem> texts;
};

// Width in DIPs of `text` in the font of `role`.
using MeasureText = std::function<float(const std::string& text, FontRole role)>;

constexpr size_t kNoTag = static_cast<size_t>(-1);

// `taggedInPage` (kNoTag for none) is the row that gets `tag` after its text (the keys as typed).
CandidateLayout layoutCandidates(const std::vector<std::string>& page, size_t selectedInPage, size_t pageIndex,
                                 size_t pageCount, const Theme& theme, const MeasureText& measure,
                                 const CandidateMetrics& m = {}, size_t taggedInPage = kNoTag,
                                 const std::string& tag = "");

}  // namespace tsz
