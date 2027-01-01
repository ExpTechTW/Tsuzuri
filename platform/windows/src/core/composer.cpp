#include "composer.h"

#include <algorithm>
#include <cstdint>
#include <optional>

#include "utf8.h"

namespace tsz {
namespace {

bool isDigitPick(const KeyEvent& e) {
    char b = baseKey(e);
    return !e.shift && b >= '1' && b <= '9';
}

// A modifier or lock key pressed alone: never ours, and it must not commit (Shift starts a capital).
bool isModifier(uint32_t v) {
    switch (v) {
        case vk::Shift:
        case vk::Control:
        case vk::Menu:
        case vk::LWin:
        case vk::RWin:
        case vk::Capital:
        case vk::LShift:
        case vk::RShift:
        case vk::LControl:
        case vk::RControl:
        case vk::LMenu:
        case vk::RMenu:
            return true;
        default:
            return false;
    }
}

// Keys that edit or leave the composition: they keep working with Caps Lock on (only typing keys pass then).
bool isEditing(uint32_t v) {
    switch (v) {
        case vk::Return:
        case vk::Back:
        case vk::Escape:
        case vk::Down:
            return true;
        default:
            return false;
    }
}

bool isNavigation(uint32_t v) {
    switch (v) {
        case vk::Tab:
        case vk::Left:
        case vk::Right:
        case vk::Up:
        case vk::Home:
        case vk::End:
        case vk::Prior:
        case vk::Next:
        case vk::Delete:
            return true;
        default:
            return false;
    }
}

}  // namespace

bool englishBefore(const std::string& text) {
    size_t end = text.size();
    for (size_t n = 0; end > 0 && n < 32; ++n) {
        size_t start = end - 1;
        while (start > 0 && (static_cast<unsigned char>(text[start]) & 0xC0) == 0x80) --start;
        auto c = static_cast<unsigned char>(text[start]);
        size_t len = end - start;
        uint32_t cp = len == 1 ? c : len == 2 ? (c & 0x1fu) : len == 3 ? (c & 0x0fu) : (c & 0x07u);
        for (size_t j = 1; j < len; ++j) cp = (cp << 6) | (static_cast<unsigned char>(text[start + j]) & 0x3fu);
        end = start;
        if (cp == '\n' || cp == '\r' || cp >= 0x2e80) return false;  // CJK, kana, full-width forms, emoji: it ends
        if (westernLetter(cp)) return true;
    }
    return false;
}

bool westernLetter(uint32_t cp) {
    return (cp >= 'a' && cp <= 'z') || (cp >= 'A' && cp <= 'Z') || (cp >= 0xc0 && cp <= 0x24f && cp != 0xd7 && cp != 0xf7) ||
           (cp >= 0x391 && cp <= 0x3c9) || (cp >= 0x400 && cp <= 0x4ff);
}

namespace {

bool asciiAlnum(char c) { return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9'); }

// For a closing bracket key: whether the bracket it closes in `text` is half-width; nullopt for other keys or when
// none is open on the line.
std::optional<bool> halfWidthBracket(char base, const std::string& text) {
    const char *halfOpen, *halfClose, *fullOpen, *fullClose;
    if (base == '0') {
        halfOpen = "(", halfClose = ")", fullOpen = "\xEF\xBC\x88", fullClose = "\xEF\xBC\x89";  // （ ）
    } else if (base == ']') {
        halfOpen = "{", halfClose = "}", fullOpen = "\xE3\x80\x8C", fullClose = "\xE3\x80\x8D";  // 「 」
    } else {
        return std::nullopt;
    }
    int depth = 0;
    size_t end = text.size();
    while (end > 0) {
        size_t start = end - 1;
        while (start > 0 && (static_cast<unsigned char>(text[start]) & 0xC0) == 0x80) --start;
        std::string ch = text.substr(start, end - start);
        end = start;
        if (ch == "\n") return std::nullopt;
        if (ch == halfClose || ch == fullClose) {
            ++depth;
        } else if (ch == halfOpen || ch == fullOpen) {
            if (depth == 0) return ch == halfOpen;
            --depth;
        }
    }
    return std::nullopt;
}

}  // namespace

bool halfWidthPunct(char base, const std::string& before) {
    if (auto closing = halfWidthBracket(base, before)) return *closing;
    char last = before.empty() ? '\0' : before.back();
    if (base == '9' || base == '[') return asciiAlnum(last);
    if (base == ';' && last >= '0' && last <= '9') return true;
    return englishBefore(before);
}

bool Composer::halfWidth(const KeyEvent& e, const std::string& before) const {
    if (!e.shift || !isPunctKey(baseKey(e))) return false;
    return options_.terminal || halfWidthPunct(baseKey(e), before);
}

std::optional<KeyToken> Composer::token(const KeyEvent& e, const std::string& before) const {
    return keyToken(e, options_.fullWidthPunct && !halfWidth(e, before));
}

std::string Composer::keys() const {
    std::string s;
    for (const auto& t : typed_) s += t.token;
    return s;
}

std::string Composer::raw() const {
    std::string s;
    for (const auto& t : typed_) s += t.raw;
    return s;
}

std::string Composer::currentText() const { return shown_.empty() ? raw() : shown_; }

bool Composer::mustCommitBefore() const {
    size_t tokens = 0;
    for (const auto& t : typed_) tokens += t.token.rfind("<S>", 0) == 0 ? 2 : 1;
    size_t maxKeys = backend_.maxKeys();
    return maxKeys != 0 && tokens + 2 > maxKeys;
}

Disposition Composer::classify(const KeyEvent& e) const {
    bool composing = !typed_.empty();
    auto passOrCommit = [&] { return composing ? Disposition::CommitThenPass : Disposition::PassThrough; };
    if (!(e.vk == vk::Back && e.repeat)) eatRepeatBack_ = false;
    if (isModifier(e.vk)) return Disposition::PassThrough;
    if (e.ctrl || e.alt || e.win) return passOrCommit();
    // Caps Lock on: typing keys go to the application as they are; Return, Escape, Backspace and the arrows still
    // act on the composition
    if (e.capsLock && !isEditing(e.vk) && !isNavigation(e.vk) && !(candidatesOpen_ && isDigitPick(e))) return passOrCommit();
    if (candidatesOpen_) {
        switch (e.vk) {
            case vk::Up:
            case vk::Down:
            case vk::Left:
            case vk::Right:
            case vk::Prior:
            case vk::Next:
            case vk::Return:
            case vk::Tab:
            case vk::Escape:
            case vk::Back:
            case vk::Home:
            case vk::End:
                return Disposition::Eat;
            default:
                break;
        }
        if (isDigitPick(e)) return Disposition::Eat;
    }
    switch (e.vk) {
        case vk::Back:
            // held down: once the composition is gone, the repeats do not go on to delete text already written
            return composing || (e.repeat && eatRepeatBack_) ? Disposition::Eat : Disposition::PassThrough;
        case vk::Return:
        case vk::Escape:
        case vk::Down:
            return composing ? Disposition::Eat : Disposition::PassThrough;
        default:
            break;
    }
    if (isNavigation(e.vk)) return passOrCommit();
    // half-width punctuation while composing: what is composed goes first, then the application types the key
    if (composing && options_.fullWidthPunct && halfWidth(e, context_ + currentText())) return Disposition::CommitThenPass;
    // (whether a key is ours does not depend on its width; with nothing composed it is decided in handle, with the
    // application's text)
    auto key = token(e, committedTail_);
    if (!key) return passOrCommit();
    // a space with nothing composed, or nothing left composing after a commit first, is the application's
    if (key->token == " " && (!composing || (commitFirst() && keepFrom() >= typed_.size()))) return passOrCommit();
    return Disposition::Eat;
}

Effect Composer::handle(const KeyEvent& e, const std::function<std::optional<std::string>()>& readContext) {
    Disposition d = classify(e);
    if (d == Disposition::PassThrough) return {};
    if (d == Disposition::CommitThenPass) return commit();

    if (candidatesOpen_) {
        size_t n = candidates_.size();
        Effect fx;
        fx.candidatesChanged = true;
        switch (e.vk) {
            case vk::Up:
            case vk::Left:
                selected_ = selected_ == 0 ? n - 1 : selected_ - 1;
                return fx;
            case vk::Down:
            case vk::Right:
                selected_ = (selected_ + 1) % n;
                return fx;
            case vk::Prior:
                selected_ = selected_ >= kPageSize ? selected_ - kPageSize : 0;
                return fx;
            case vk::Next:
                selected_ = selected_ + kPageSize < n ? selected_ + kPageSize : n - 1;
                return fx;
            case vk::Return:
            case vk::Tab:  // apply the highlighted one
                return pick(selected_);
            case vk::Escape:
            case vk::Back:
            case vk::Home:  // (there is no cursor in the composition to move)
            case vk::End:
                closeCandidates();  // back to the composition as it was
                return fx;
            default:
                break;
        }
        if (isDigitPick(e)) {
            size_t i = pageStart() + static_cast<size_t>(baseKey(e) - '1');
            return i < n ? pick(i) : fx;  // a digit past the page's end does nothing
        }
        closeCandidates();  // a typing key: back to composing, then handled below
    }

    switch (e.vk) {
        case vk::Back: {
            if (typed_.empty()) return {};  // a repeat after the composition is gone
            std::string before = keys();
            backspace();
            if (typed_.size() < choicePresses_) shrinkChoice(before);
            if (typed_.empty()) {
                eatRepeatBack_ = true;
                clear();
                Effect fx;
                fx.cancel = true;
                fx.candidatesChanged = true;
                return fx;
            }
            return reconvert();
        }
        case vk::Return:
            return commit();
        case vk::Escape: {
            clear();
            Effect fx;
            fx.cancel = true;
            fx.candidatesChanged = true;
            return fx;
        }
        case vk::Down: {
            // right after a pick, the list it was picked from again (the pick covers every key typed)
            const Choice& base = reopen_ && typed_.size() == choicePresses_ ? listChoice_ : choice_;
            auto list = backend_.candidatesChosen(context_, keys(), base, kMaxCandidates);
            // what the composition shows is always in the list (the greedy row may be missing from the beam)
            std::string current = currentText();
            bool found = false;
            for (const auto& c : list) found = found || c == current;
            if (!found) list.insert(list.begin(), current);
            if (list.size() > kMaxCandidates) list.resize(kMaxCandidates);
            // the keys as typed come last, unconverted (English the model converted, a misspelt romaji word)
            // (also when the engine listed them itself; the highlight follows what the composition shows)
            std::string typed = raw();
            list.erase(std::remove(list.begin(), list.end(), typed), list.end());
            rawIndex_ = kNone;
            if (!typed.empty()) {
                if (list.size() >= kMaxCandidates) {
                    list.back() = typed;
                } else {
                    list.push_back(typed);
                }
                rawIndex_ = list.size() - 1;
            }
            candidates_ = std::move(list);
            selected_ = 0;
            for (size_t i = 0; i < candidates_.size(); ++i) {
                if (candidates_[i] == current) {
                    selected_ = i;
                    break;
                }
            }
            candidatesOpen_ = true;
            Effect fx;
            fx.candidatesChanged = true;
            return fx;
        }
        default:
            break;
    }

    Effect fx;
    bool carried = false;
    if (commitFirst()) {
        commitBefore(keepFrom(), fx);
        carried = true;
    }
    if (typed_.empty() && !carried) {
        // an empty field gives no context; an application that cannot give its text gets what was committed
        std::optional<std::string> read = readContext ? readContext() : std::nullopt;
        std::string ctx = read ? *read : committedTail_;
        ctx.erase(std::remove(ctx.begin(), ctx.end(), '\0'), ctx.end());  // a C string would end at a NUL
        context_ = utf8Suffix(ctx, kContextChars);
    }
    auto key = token(e, context_ + currentText());
    if (typed_.empty() && isPunctKey(baseKey(e)) && key->token.rfind("<S>", 0) == 0) {
        // half-width punctuation with nothing composed: written at once, as the key would type it
        fx.commit = true;
        fx.commitText += key->raw;
        committedTail_ = utf8Suffix(committedTail_ + key->raw, kContextChars);
        return fx;
    }
    typed_.push_back({key->token, key->raw});
    Effect r = reconvert();
    if (hint_ == Hint::Overflow && typed_.size() > 1) {
        // the open clause ran out of room: commit what came before the last character's keys (a whole syllable, a
        // kana, else one press), then type them again
        size_t from = lastUnitsStart(1);
        commitBefore(from < typed_.size() ? from : typed_.size() - 1, fx);
        r = reconvert();
    }
    fx.updatePreedit = true;
    fx.preedit = r.preedit;
    fx.candidatesChanged = fx.candidatesChanged || r.candidatesChanged;
    return fx;
}

size_t Composer::lastUnitsStart(size_t n) const {
    std::vector<size_t> offsets{0};
    for (const auto& t : typed_) offsets.push_back(offsets.back() + t.token.size());
    const std::string all = keys();
    std::string text = currentText();
    size_t presses = typed_.size();
    const size_t floor = std::max<size_t>(choicePresses_, 1);
    for (size_t i = 0; i < n && presses > floor && !text.empty(); ++i) {
        size_t keep = backend_.unitStart(all.substr(0, offsets[presses]), text);
        if (keep == std::string::npos) break;
        size_t p = 0;
        while (p < presses && offsets[p] < keep) ++p;
        if (p == 0 || p >= presses || p < floor) break;
        presses = p;
        size_t cut = text.size() - 1;
        while (cut > 0 && (static_cast<unsigned char>(text[cut]) & 0xC0) == 0x80) --cut;
        text.resize(cut);
    }
    return presses;
}

size_t Composer::openSyllableStart() const {
    size_t n = 0;
    while (n < 3 && n + 1 < typed_.size()) {
        const std::string& t = typed_[typed_.size() - 1 - n].token;
        if (t.size() != 1 || std::string(" 3467").find(t[0]) != std::string::npos) break;
        ++n;
    }
    return n > 0 && typed_.size() - n >= choicePresses_ ? typed_.size() - n : typed_.size();
}

void Composer::commitBefore(size_t from, Effect& fx) {
    std::vector<Typed> keep(typed_.begin() + static_cast<std::ptrdiff_t>(from), typed_.end());
    if (!keep.empty()) {
        typed_.resize(from);
        reconvert();
    }
    // the old context and the committed text: the application may not show the committed text yet
    std::string next = utf8Suffix(context_ + currentText(), kContextChars);
    Effect c = commit();
    fx.commit = fx.commit || c.commit;
    fx.commitText += c.commitText;
    fx.candidatesChanged = fx.candidatesChanged || c.candidatesChanged;
    context_ = next;
    typed_ = std::move(keep);
}

// Backspace into the keys of the pick: it loses its last character and that character's keys (the engine's unit
// rule), and the keys left after them are converted after it. Without the rule the pick is dropped.
void Composer::shrinkChoice(const std::string& before) {
    size_t u = std::string::npos;
    if (choice_.keys <= before.size()) {
        u = backend_.unitStart(before.substr(0, choice_.keys), choice_.text);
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

void Composer::backspace() {
    if (typed_.empty()) return;
    size_t keep = options_.backspaceByUnit ? backend_.unitStart(keys(), currentText()) : std::string::npos;
    size_t n = keys().size();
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

Effect Composer::reconvert() {
    reopen_ = false;
    shown_ = backend_.convertChosen(context_, keys(), choice_);
    hint_ = backend_.hint();
    preedit_ = currentText();
    Effect fx;
    fx.updatePreedit = true;
    fx.preedit = preedit_;
    return fx;
}

Effect Composer::pick(size_t index) {
    Effect fx;
    if (index >= candidates_.size()) return fx;
    if (!reopen_ || typed_.size() != choicePresses_) listChoice_ = choice_;
    reopen_ = true;
    shown_ = candidates_[index];
    preedit_ = shown_;
    choice_ = {shown_, keys().size()};
    choicePresses_ = typed_.size();
    closeCandidates();
    fx.updatePreedit = true;
    fx.preedit = preedit_;
    fx.candidatesChanged = true;
    return fx;
}

Effect Composer::commit() {
    Effect fx;
    if (typed_.empty()) return fx;
    fx.commit = true;
    fx.commitText = currentText();
    fx.candidatesChanged = candidatesOpen_;
    committedTail_ = utf8Suffix(committedTail_ + fx.commitText, kContextChars);
    clear();
    return fx;
}

void Composer::terminated() {
    if (!typed_.empty()) committedTail_ = utf8Suffix(committedTail_ + preedit_, kContextChars);
    clear();
}

void Composer::closeCandidates() {
    candidatesOpen_ = false;
    candidates_.clear();
    rawIndex_ = kNone;
    selected_ = 0;
}

void Composer::clear() {
    typed_.clear();
    shown_.clear();
    preedit_.clear();
    choice_ = {};
    choicePresses_ = 0;
    listChoice_ = {};
    reopen_ = false;
    hint_ = Hint::None;
    closeCandidates();
}

}  // namespace tsz
