// Writes the candidate window layout as SVG (light and dark, one and several pages), drawing exactly the
// primitives the Direct2D window draws. Text widths are estimated (CJK 1 em, Latin 0.56 em), fonts are
// substituted by what the viewer has. Usage: layout_preview <out dir>
#include <cstdio>
#include <string>
#include <vector>

#include "../src/core/candidate_layout.h"

using namespace tsz;

static float estimate(const std::string& s, FontRole role) {
    float em = role == FontRole::Candidate ? CandidateMetrics{}.candidateSize
               : role == FontRole::Index   ? CandidateMetrics{}.indexSize
               : role == FontRole::Tag     ? CandidateMetrics{}.tagSize
                                           : CandidateMetrics{}.footerSize;
    float w = 0;
    for (size_t i = 0; i < s.size();) {
        unsigned char c = static_cast<unsigned char>(s[i]);
        size_t n = c < 0x80 ? 1 : c < 0xE0 ? 2 : c < 0xF0 ? 3 : 4;
        w += n == 1 ? 0.56f * em : em;
        i += n;
    }
    return w;
}

static std::string css(Color c) {
    char buf[64];
    std::snprintf(buf, sizeof buf, "rgba(%d,%d,%d,%.3f)", int(c.r * 255 + 0.5f), int(c.g * 255 + 0.5f),
                  int(c.b * 255 + 0.5f), c.a);
    return buf;
}

static std::string escape(const std::string& s) {
    std::string o;
    for (char c : s) {
        if (c == '<') o += "&lt;";
        else if (c == '>') o += "&gt;";
        else if (c == '&') o += "&amp;";
        else o += c;
    }
    return o;
}

static void rect(FILE* f, const RoundRect& r) {
    std::fprintf(f, "<rect x='%.2f' y='%.2f' width='%.2f' height='%.2f' rx='%.2f' fill='%s'", r.box.x, r.box.y,
                 r.box.w, r.box.h, r.radius, css(r.fill).c_str());
    if (r.strokeWidth > 0)
        std::fprintf(f, " stroke='%s' stroke-width='%.2f'", css(r.stroke).c_str(), r.strokeWidth);
    std::fputs("/>\n", f);
}

static void write(const std::string& path, const std::vector<std::string>& page, size_t sel, size_t pageIndex,
                  size_t pages, const Theme& t, size_t tagged = kNoTag, const std::string& tag = "") {
    CandidateLayout L = layoutCandidates(page, sel, pageIndex, pages, t, estimate, {}, tagged, tag);
    const float scale = 2.0f;  // a 192-dpi render, like a 200% display
    const float pad = 24;
    FILE* f = std::fopen(path.c_str(), "w");
    if (!f) return;
    float W = L.width + 2 * pad, H = L.height + 2 * pad;
    std::fprintf(f, "<svg xmlns='http://www.w3.org/2000/svg' width='%.0f' height='%.0f' viewBox='0 0 %.0f %.0f'>\n",
                 W * scale, H * scale, W, H);
    // a desktop-like backdrop so the shadow shows
    std::fprintf(f, "<rect width='100%%' height='100%%' fill='%s'/>\n", t.dark ? "#1c1c1c" : "#e9eef3");
    std::fprintf(f, "<g transform='translate(%.0f,%.0f)'>\n", pad, pad);
    for (const auto& r : L.shadow) rect(f, r);
    for (const auto& r : L.rects) rect(f, r);
    for (const auto& x : L.texts) {
        float size = x.role == FontRole::Candidate ? CandidateMetrics{}.candidateSize
                     : x.role == FontRole::Index   ? CandidateMetrics{}.indexSize
                     : x.role == FontRole::Tag     ? CandidateMetrics{}.tagSize
                                                   : CandidateMetrics{}.footerSize;
        const char* family = x.role == FontRole::Candidate
                                 ? "Microsoft JhengHei UI, PingFang TC, sans-serif"
                                 : "Segoe UI, SF Pro Text, Helvetica Neue, sans-serif";
        float tx = x.alignRight ? x.box.x + x.box.w : x.box.x;
        std::fprintf(f,
                     "<text x='%.2f' y='%.2f' font-family='%s' font-size='%.2f' fill='%s' "
                     "dominant-baseline='central' text-anchor='%s'%s>%s</text>\n",
                     tx, x.box.y + x.box.h / 2, family, size, css(x.color).c_str(), x.alignRight ? "end" : "start",
                     x.role == FontRole::Candidate ? "" : " font-weight='500'", escape(x.text).c_str());
    }
    std::fputs("</g></svg>\n", f);
    std::fclose(f);
    std::printf("wrote %s\n", path.c_str());
}

int main(int argc, char** argv) {
    std::string dir = argc > 1 ? argv[1] : ".";
    Color accent = rgb(0x0067C0);  // Windows 11 default accent
    // the last entry is the keys as typed, tagged
    std::vector<std::string> page = {"今天天氣很好", "今天天氣好", "金天天氣很好", "今天添起很好", "rup wu0 wu0 fu4cp3cl3"};
    write(dir + "/candidates-light.svg", page, 0, 0, 1, Theme::light(accent), 4, "原字");
    write(dir + "/candidates-dark.svg", page, 4, 0, 1, Theme::darkTheme(rgb(0x4CC2FF)), 4, "原字");
    std::vector<std::string> full = {"ありがとう", "有難う", "アリガトウ", "ありがと", "arigatou", "蟻が10",
                                     "ありがとー", "有り難う", "アリガト"};
    write(dir + "/candidates-pages-light.svg", full, 4, 0, 3, Theme::light(accent));
    return 0;
}
