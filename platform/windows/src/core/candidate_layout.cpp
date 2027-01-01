#include "candidate_layout.h"

#include <algorithm>
#include <cmath>

namespace tsz {

Color rgb(unsigned hex, float alpha) {
    return Color{((hex >> 16) & 0xFF) / 255.0f, ((hex >> 8) & 0xFF) / 255.0f, (hex & 0xFF) / 255.0f, alpha};
}

namespace {

// Text on the accent pill: dark on light accents (Windows 11 uses light accents in dark mode), white otherwise.
void accentInk(Theme& t) {
    auto lin = [](float c) { return c <= 0.04045f ? c / 12.92f : std::pow((c + 0.055f) / 1.055f, 2.4f); };
    float y = 0.2126f * lin(t.accent.r) + 0.7152f * lin(t.accent.g) + 0.0722f * lin(t.accent.b);
    bool lightAccent = y > 0.36f;
    t.accentText = lightAccent ? rgb(0x000000, 0.90f) : rgb(0xFFFFFF);
    t.accentSecondary = lightAccent ? rgb(0x000000, 0.62f) : rgb(0xFFFFFF, 0.78f);
}

}  // namespace

Theme Theme::light(Color accent) {
    Theme t;
    t.dark = false;
    t.background = rgb(0xFBFBFB);
    t.border = rgb(0x000000, 0.09f);
    t.text = rgb(0x1B1B1B);
    t.secondary = rgb(0x767676);
    t.accent = accent;
    t.shadow = rgb(0x000000, 0.16f);
    accentInk(t);
    return t;
}

Theme Theme::darkTheme(Color accent) {
    Theme t;
    t.dark = true;
    t.background = rgb(0x2B2B2B);
    t.border = rgb(0xFFFFFF, 0.10f);
    t.text = rgb(0xF3F3F3);
    t.secondary = rgb(0x9D9D9D);
    t.accent = accent;
    t.shadow = rgb(0x000000, 0.42f);
    accentInk(t);
    return t;
}

CandidateLayout layoutCandidates(const std::vector<std::string>& page, size_t selectedInPage, size_t pageIndex,
                                 size_t pageCount, const Theme& t, const MeasureText& measure,
                                 const CandidateMetrics& m, size_t taggedInPage, const std::string& tag) {
    CandidateLayout L;
    bool tagged = taggedInPage < page.size() && !tag.empty();
    float tagW = tagged ? std::ceil(measure(tag, FontRole::Tag)) + 2 * m.tagPadding : 0.0f;
    float textWidth = 0;
    for (size_t i = 0; i < page.size(); ++i) {
        float w = measure(page[i], FontRole::Candidate);
        if (tagged && i == taggedInPage) w += m.tagGap + tagW;
        textWidth = std::max(textWidth, w);
    }
    float rowWidth = m.rowInset + m.indexWidth + m.gap + textWidth + m.rowInset + 6.0f;
    float cardW = std::max(m.minCardWidth, std::ceil(rowWidth + 2 * m.padding));
    bool footer = pageCount > 1;
    float cardH = 2 * m.padding + m.rowHeight * static_cast<float>(page.size()) + (footer ? m.footerHeight : 0.0f);

    L.card = RectF{m.shadowMargin, m.shadowMargin - m.shadowOffsetY / 2, cardW, cardH};
    L.width = cardW + 2 * m.shadowMargin;
    L.height = cardH + 2 * m.shadowMargin;

    // soft shadow: concentric rounded rects, alpha falling off with a smooth curve (no blur effect needed)
    const int steps = 12;
    for (int i = steps; i >= 1; --i) {
        float grow = m.shadowMargin * 0.85f * static_cast<float>(i) / steps;
        float k = 1.0f - static_cast<float>(i) / (steps + 1);
        Color c = t.shadow;
        c.a = t.shadow.a * k * k / steps * 2.2f;
        RoundRect r;
        r.box = RectF{L.card.x - grow, L.card.y - grow + m.shadowOffsetY, cardW + 2 * grow, cardH + 2 * grow};
        r.radius = m.radius + grow;
        r.fill = c;
        L.shadow.push_back(r);
    }

    RoundRect card;
    card.box = L.card;
    card.radius = m.radius;
    card.fill = t.background;
    card.stroke = t.border;
    card.strokeWidth = 1.0f;
    L.rects.push_back(card);

    float x0 = L.card.x + m.padding;
    float y = L.card.y + m.padding;
    float rowW = cardW - 2 * m.padding;
    for (size_t i = 0; i < page.size(); ++i) {
        bool sel = i == selectedInPage;
        if (sel) {
            RoundRect pill;
            pill.box = RectF{x0, y + 1.0f, rowW, m.rowHeight - 2.0f};
            pill.radius = m.rowRadius;
            pill.fill = t.accent;
            L.rects.push_back(pill);
        }
        TextItem idx;
        idx.box = RectF{x0 + m.rowInset, y, m.indexWidth, m.rowHeight};
        idx.text = std::to_string(i + 1);
        idx.role = FontRole::Index;
        idx.color = sel ? t.accentSecondary : t.secondary;
        idx.alignRight = false;
        L.texts.push_back(idx);

        TextItem cand;
        float cx = x0 + m.rowInset + m.indexWidth + m.gap;
        cand.box = RectF{cx, y, x0 + rowW - cx - m.rowInset, m.rowHeight};
        cand.text = page[i];
        cand.role = FontRole::Candidate;
        cand.color = sel ? t.accentText : t.text;
        L.texts.push_back(cand);
        if (tagged && i == taggedInPage) {
            // an outlined capsule after the text, in the secondary colour (light on the highlight)
            float tx = cx + std::ceil(measure(page[i], FontRole::Candidate)) + m.tagGap;
            RoundRect outline;
            outline.box = RectF{tx, y + (m.rowHeight - m.tagHeight) / 2, tagW, m.tagHeight};
            outline.radius = m.tagHeight / 2;
            outline.fill = Color{0, 0, 0, 0};
            outline.stroke = sel ? t.accentSecondary : t.secondary;
            outline.strokeWidth = 1.0f;
            L.rects.push_back(outline);
            TextItem label;
            label.box = RectF{tx + m.tagPadding, y, tagW - 2 * m.tagPadding, m.rowHeight};
            label.text = tag;
            label.role = FontRole::Tag;
            label.color = sel ? t.accentSecondary : t.secondary;
            L.texts.push_back(label);
        }
        y += m.rowHeight;
    }
    if (footer) {
        TextItem f;
        f.box = RectF{x0, y, rowW - m.rowInset, m.footerHeight};
        f.text = std::to_string(pageIndex + 1) + " / " + std::to_string(pageCount);
        f.role = FontRole::Footer;
        f.color = t.secondary;
        f.alignRight = true;
        L.texts.push_back(f);
    }
    return L;
}

}  // namespace tsz
