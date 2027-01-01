#include "session.h"

#include <algorithm>
#include <cstdint>

namespace tsuzuri {

namespace {

bool continuation(unsigned char c) {
    return (c & 0xc0) == 0x80;
}

} // namespace

std::string lastChars(const std::string &text, size_t n) {
    size_t i = text.size();
    size_t count = 0;
    while (i > 0 && count < n) {
        --i;
        while (i > 0 && continuation(static_cast<unsigned char>(text[i]))) {
            --i;
        }
        ++count;
    }
    return text.substr(i);
}

std::string firstChars(const std::string &text, size_t n) {
    size_t i = 0;
    size_t count = 0;
    while (i < text.size() && count < n) {
        ++i;
        while (i < text.size() && continuation(static_cast<unsigned char>(text[i]))) {
            ++i;
        }
        ++count;
    }
    return text.substr(0, i);
}

bool englishBefore(const std::string &text) {
    size_t end = text.size();
    for (size_t n = 0; end > 0 && n < 32; ++n) {
        size_t start = end - 1;
        while (start > 0 && continuation(static_cast<unsigned char>(text[start]))) {
            --start;
        }
        const auto c = static_cast<unsigned char>(text[start]);
        const size_t len = end - start;
        uint32_t cp = len == 1 ? c : len == 2 ? (c & 0x1Fu) : len == 3 ? (c & 0x0Fu) : (c & 0x07u);
        for (size_t j = 1; j < len; ++j) {
            cp = (cp << 6) | (static_cast<unsigned char>(text[start + j]) & 0x3Fu);
        }
        end = start;
        if (cp == '\n' || cp == '\r' || cp >= 0x2E80) {
            return false; // CJK, kana, full-width forms, emoji: the stretch ends
        }
        const bool letter = (cp >= 'a' && cp <= 'z') || (cp >= 'A' && cp <= 'Z') ||
                            (cp >= 0xC0 && cp <= 0x24F && cp != 0xD7 && cp != 0xF7) || (cp >= 0x391 && cp <= 0x3C9) ||
                            (cp >= 0x400 && cp <= 0x4FF);
        if (letter) {
            return true;
        }
    }
    return false;
}

namespace {

bool asciiAlnum(char c) {
    return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9');
}

// For a closing bracket key: whether the bracket it closes in `text` is half-width; nullopt for other keys or
// when none is open.
std::optional<bool> halfWidthBracket(char base, const std::string &text) {
    const char *halfOpen, *halfClose, *fullOpen, *fullClose;
    if (base == '0') {
        halfOpen = "(", halfClose = ")", fullOpen = "\xEF\xBC\x88", fullClose = "\xEF\xBC\x89"; // （ ）
    } else if (base == ']') {
        halfOpen = "{", halfClose = "}", fullOpen = "\xE3\x80\x8C", fullClose = "\xE3\x80\x8D"; // 「 」
    } else {
        return std::nullopt;
    }
    int depth = 0;
    size_t end = text.size();
    while (end > 0) {
        size_t start = end - 1;
        while (start > 0 && (static_cast<unsigned char>(text[start]) & 0xC0) == 0x80) {
            --start;
        }
        const std::string ch = text.substr(start, end - start);
        end = start;
        if (ch == "\n") {
            return std::nullopt;
        }
        if (ch == halfClose || ch == fullClose) {
            ++depth;
        } else if (ch == halfOpen || ch == fullOpen) {
            if (depth == 0) {
                return ch == halfOpen;
            }
            --depth;
        }
    }
    return std::nullopt;
}

} // namespace

bool halfWidth(char base, const std::string &before) {
    if (auto closing = halfWidthBracket(base, before)) {
        return *closing;
    }
    const char last = before.empty() ? '\0' : before.back();
    if (base == '9' || base == '[') {
        return asciiAlnum(last);
    }
    if (base == ';' && last >= '0' && last <= '9') {
        return true;
    }
    return englishBefore(before);
}

std::string Session::keys() const {
    std::string s;
    for (const auto &k : typed_) {
        s += k.token;
    }
    return s;
}

std::string Session::raw() const {
    std::string s;
    for (const auto &k : typed_) {
        s += k.raw;
    }
    return s;
}

bool Session::mustCommitBefore() const {
    int tokens = 0;
    for (const auto &k : typed_) {
        tokens += tokenCount(k);
    }
    return static_cast<size_t>(tokens) + 2 > converter_->maxKeys();
}

std::string Session::commitCarry(Client &client) {
    const std::string before = context_;
    const std::string text = shown_.empty() ? raw() : shown_;
    commit(client);
    if (!options_->useContext || options_->contextChars == 0) {
        return {};
    }
    return lastChars(before + text, options_->contextChars);
}

std::string Session::contextFrom(Client &client) {
    if (!options_->useContext || options_->contextChars == 0) {
        return {};
    }
    // an empty field gives no context; only clients without surrounding text get what was committed here
    auto before = client.textBeforeCursor();
    std::string s = before ? *before : committedTail_;
    s.erase(std::remove(s.begin(), s.end(), '\0'), s.end()); // a C string would end at a NUL
    return lastChars(s, options_->contextChars);
}

bool Session::halfWidthHere(Client &client, char base) {
    if (composing()) {
        return halfWidth(base, context_ + (shown_.empty() ? raw() : shown_));
    }
    auto before = client.textBeforeCursor();
    return halfWidth(base, lastChars(before ? *before : committedTail_, 32));
}

std::vector<KeyPress> Session::takeLastUnits(size_t n, Client &client) {
    // walk the units back from the end on the text shown: one conversion at the end
    std::vector<size_t> offsets{0};
    for (const auto &k : typed_) {
        offsets.push_back(offsets.back() + k.token.size());
    }
    const std::string all = keys();
    std::string text = shown_.empty() ? raw() : shown_;
    size_t presses = typed_.size();
    const size_t floor = std::max<size_t>(choicePresses_, 1);
    for (size_t i = 0; i < n && presses > floor && !text.empty(); ++i) {
        const size_t keep = converter_->unitStart(all.substr(0, offsets[presses]), text);
        if (keep == std::string::npos) {
            break;
        }
        size_t p = 0;
        while (p < presses && offsets[p] < keep) {
            ++p;
        }
        if (p == 0 || p >= presses || p < floor) {
            break;
        }
        presses = p;
        size_t cut = text.size() - 1;
        while (cut > 0 && (static_cast<unsigned char>(text[cut]) & 0xC0) == 0x80) {
            --cut;
        }
        text.resize(cut);
    }
    std::vector<KeyPress> back(typed_.begin() + static_cast<std::ptrdiff_t>(presses), typed_.end());
    if (!back.empty()) {
        typed_.resize(presses);
        update(client);
    }
    return back;
}

std::vector<KeyPress> Session::takeOpenSyllable(Client &client) {
    size_t n = 0;
    while (n < 3 && n + 1 < typed_.size()) {
        const KeyPress &k = typed_[typed_.size() - 1 - n];
        if (k.token.size() != 1 || isToneKey(k)) {
            break;
        }
        ++n;
    }
    std::vector<KeyPress> back(typed_.end() - static_cast<std::ptrdiff_t>(n), typed_.end());
    if (n > 0 && typed_.size() - n >= choicePresses_) {
        typed_.resize(typed_.size() - n);
        update(client);
        return back;
    }
    return {};
}

bool Session::key(const KeyInput &in, Client &client) {
    using K = KeyInput::Kind;
    if (in.kind == K::Modifier) {
        return false; // Shift alone and the like: nothing to do yet
    }
    const bool heldBack = in.kind == K::Backspace && in.repeat && eatRepeatBack_;
    eatRepeatBack_ = false;
    if (in.ctrl || in.alt || in.super) {
        commit(client);
        return false;
    }
    // Caps Lock on: typing keys go to the application as they are; the list's digits, Enter, Esc, Backspace and the
    // arrows still act on the preedit
    if (in.capsLock && in.kind == K::Char && !(candidatesShown() && !in.shift && in.base >= '1' && in.base <= '9')) {
        commit(client);
        return false;
    }
    if (candidatesShown() && candidateKey(in, client)) {
        return true;
    }
    const bool typing = composing();
    switch (in.kind) {
    case K::Backspace: {
        if (!typing) {
            eatRepeatBack_ = heldBack;
            return heldBack; // held down: once the preedit is gone, the repeats do not delete text already written
        }
        const std::string before = keys();
        backspace();
        if (typed_.size() < choicePresses_) {
            shrinkChoice(before);
        }
        eatRepeatBack_ = typed_.empty();
        update(client);
        return true;
    }
    case K::Enter:
        if (!typing) {
            return false;
        }
        commit(client);
        return true;
    case K::Escape:
        if (!typing) {
            return false;
        }
        cancel(client);
        return true;
    case K::Down:
        if (!typing) {
            return false;
        }
        openCandidates(client);
        return true;
    case K::Char:
        break;
    default:
        commit(client);
        return false;
    }
    const bool half = in.shift && options_->fullWidthPunct && isPunctKey(in.base) && halfWidthHere(client, in.base);
    if (half) {
        commit(client); // the application types the key's own character, after what was typed
        return false;
    }
    auto press = keyPress(in.base, in.shift, options_->fullWidthPunct);
    if (!press) {
        commit(client);
        return false;
    }
    if (!typing && press->token == " ") {
        return false; // a space with nothing typed: the application types it
    }
    std::optional<std::string> carried;
    if (typing && (hint_ == Hint::CommitBeforeNext || mustCommitBefore())) {
        // the last characters' keys stay composing: near the length limit the last three, at the key limit an
        // unfinished syllable's keys
        std::vector<KeyPress> keep = hint_ == Hint::CommitBeforeNext ? takeLastUnits(3, client) : takeOpenSyllable(client);
        carried = commitCarry(client);
        if (!keep.empty()) {
            context_ = carried ? *carried : std::string();
            typed_ = keep;
            update(client);
        }
        if (typed_.empty() && press->token == " ") {
            return false;
        }
    }
    if (typed_.empty()) {
        context_ = carried ? *carried : contextFrom(client);
    }
    typed_.push_back(*press);
    update(client);
    if (hint_ == Hint::Overflow && typed_.size() > 1) {
        // the open clause ran out of room: commit what came before the last character's keys (a whole syllable,
        // a kana, else one press), then type them again
        std::vector<KeyPress> unit = takeLastUnits(1, client);
        if (unit.empty()) {
            unit.push_back(typed_.back());
            typed_.pop_back();
            update(client);
        }
        context_ = commitCarry(client);
        typed_ = unit;
        update(client);
    }
    return true;
}

// Backspace into the keys of the pick: it loses its last character and that character's keys (the engine's unit
// rule), and the keys left after them are converted after it. Without the rule the pick is dropped.
void Session::shrinkChoice(const std::string &before) {
    size_t u = std::string::npos;
    if (choice_.keys <= before.size()) {
        u = converter_->unitStart(before.substr(0, choice_.keys), choice_.text);
    }
    std::string rest = choice_.text;
    size_t cut = rest.size();
    do {
        --cut;
    } while (cut > 0 && (static_cast<unsigned char>(rest[cut]) & 0xC0) == 0x80);
    rest.resize(cut);
    size_t bytes = 0;
    size_t presses = 0;
    while (u != std::string::npos && presses < typed_.size() && bytes < u) {
        bytes += typed_[presses].token.size();
        ++presses;
    }
    if (u != std::string::npos && u > 0 && !rest.empty() && bytes == u) {
        choice_ = {rest, u};
        choicePresses_ = presses;
    } else {
        choice_ = {};
        choicePresses_ = 0;
    }
}

void Session::backspace() {
    const std::string k = keys();
    size_t keep = options_->backspaceByUnit ? converter_->unitStart(k, shown_.empty() ? raw() : shown_) : std::string::npos;
    size_t n = k.size();
    if (keep == std::string::npos || keep >= n) {
        typed_.pop_back();
        return;
    }
    // whole key presses, back to the unit's start
    while (!typed_.empty() && n > keep) {
        n -= typed_.back().token.size();
        typed_.pop_back();
    }
}

void Session::drop() {
    typed_.clear();
    shown_.clear();
    candidates_.clear();
    rawIndex_ = std::string::npos;
    choice_ = {};
    choicePresses_ = 0;
    listChoice_ = {};
    reopen_ = false;
    hint_ = Hint::None;
}

bool Session::candidateKey(const KeyInput &in, Client &client) {
    using K = KeyInput::Kind;
    const int n = static_cast<int>(candidates_.size());
    switch (in.kind) {
    case K::Up:
    case K::Left:
        cursor_ = (cursor_ + n - 1) % n;
        client.setCandidates(candidates_, cursor_);
        return true;
    case K::Down:
    case K::Right:
        cursor_ = (cursor_ + 1) % n;
        client.setCandidates(candidates_, cursor_);
        return true;
    case K::PageUp:
    case K::PageDown:
        return true; // one page holds every candidate
    case K::Enter:
    case K::Tab: // apply the highlighted one
        pick(static_cast<size_t>(cursor_), client);
        return true;
    case K::Escape:
    case K::Backspace:
    case K::Home: // (there is no cursor in the preedit to move)
    case K::End:
        closeCandidates(client); // back to the preedit as it was
        return true;
    case K::Char:
        if (!in.shift && in.base >= '1' && in.base <= '9') {
            size_t i = static_cast<size_t>(in.base - '1');
            if (i < candidates_.size()) {
                pick(i, client);
            }
            return true; // a digit past the list is ignored, not typed
        }
        closeCandidates(client); // any other key goes on typing
        return false;
    default:
        closeCandidates(client);
        return false;
    }
}

void Session::update(Client &client) {
    closeCandidates(client);
    reopen_ = false;
    if (typed_.empty()) {
        cancel(client);
        return;
    }
    shown_ = converter_->convertChosen(context_, keys(), choice_);
    hint_ = converter_->hint();
    showPreedit(client);
}

void Session::showPreedit(Client &client) {
    client.setPreedit(shown_.empty() ? raw() : shown_);
}

void Session::openCandidates(Client &client) {
    // right after a pick, the list it was picked from again (the pick covers every key typed)
    const Choice &base = reopen_ && typed_.size() == choicePresses_ ? listChoice_ : choice_;
    candidates_ = converter_->candidatesChosen(context_, keys(), base, options_->candidates);
    // the keys as typed are always offered last (unconverted English, a misspelt romaji word), also when the
    // engine listed them itself; the highlight follows what the composition shows, wherever it is
    const std::string typed = raw();
    candidates_.erase(std::remove(candidates_.begin(), candidates_.end(), typed), candidates_.end());
    rawIndex_ = std::string::npos;
    if (!typed.empty() && options_->candidates > 0) {
        if (candidates_.size() >= options_->candidates) {
            candidates_.back() = typed;
        } else {
            candidates_.push_back(typed);
        }
        rawIndex_ = candidates_.size() - 1;
    }
    if (candidates_.empty()) {
        return;
    }
    cursor_ = 0;
    for (size_t i = 0; i < candidates_.size(); ++i) {
        if (candidates_[i] == shown_) {
            cursor_ = static_cast<int>(i);
        }
    }
    client.setCandidates(candidates_, cursor_);
}

void Session::closeCandidates(Client &client) {
    rawIndex_ = std::string::npos;
    if (!candidates_.empty()) {
        candidates_.clear();
        client.setCandidates({}, 0);
    }
}

void Session::pick(size_t index, Client &client) {
    if (index < candidates_.size()) {
        if (!reopen_ || typed_.size() != choicePresses_) {
            listChoice_ = choice_;
        }
        reopen_ = true;
        shown_ = candidates_[index];
        choice_ = {shown_, keys().size()};
        choicePresses_ = typed_.size();
    }
    closeCandidates(client);
    showPreedit(client);
}

void Session::commit(Client &client) {
    if (typed_.empty()) {
        return;
    }
    closeCandidates(client);
    std::string text = shown_.empty() ? raw() : shown_;
    client.setPreedit("");
    client.commit(text);
    committedTail_ = lastChars(committedTail_ + text, options_->contextChars > 0 ? options_->contextChars : 32);
    drop();
}

void Session::cancel(Client &client) {
    closeCandidates(client);
    drop();
    client.setPreedit("");
}

} // namespace tsuzuri
