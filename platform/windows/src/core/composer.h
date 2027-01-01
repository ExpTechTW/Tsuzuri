// The input session: typed keys, the conversion shown as the composition, the candidate list, committing.
// Pure C++ (no Windows headers): the TSF text service feeds it key events and applies the returned Effect,
// and tests drive it with a fake backend. Behaviour follows platform/macos/Sources/InputController.swift:
//
// - every key press reconverts the typed keys and shows the result as the composition (underlined);
// - with nothing typed, only the layout's own keys are taken: Tab, Enter, Escape, Backspace, the arrows and the
//   navigation keys go to the application untouched (Discord and other Electron apps use them);
// - Enter commits, Escape cancels, Backspace removes the last character's keys (a zhuyin syllable, a romaji
//   kana, else one key press: the engine's tsz_unit_start; Options::backspaceByUnit off, one key press);
//   Space with nothing typed passes through, while typing it is the tone-1 key; Caps Lock passes keys through;
// - Ctrl / Alt / Win shortcuts, Tab, arrows and the navigation keys commit first and then pass through;
// - the engine converts clause by clause and says when the open clause nears its 25 characters
//   (Backend::hint): at a boundary the composition is committed before the next typing key, which starts a new
//   one with the committed text as context; a clause that ran out of room has its last key press taken back,
//   the rest committed and the press typed again; near the engine's key limit the composition is committed too;
// - Shift punctuation is full-width (Options::fullWidthPunct) but half-width in terminals (Options::terminal)
//   and after English (the text before it on the line has letters or digits and nothing CJK);
// - the candidate window: Down opens it while composing; Up/Down move, PageUp/PageDown page, 1-9 pick from the
//   page (the digits are Dachen keys otherwise), Enter or Tab pick the highlighted one, Escape or Backspace close
//   it and keep the composition (a second Escape cancels). The list ends with the keys as typed, unconverted
//   (rawIndex(), drawn with a 「原字」 tag), unless a candidate equals them; a full list gives its last place to
//   it (platform/linux has the same rule). A pick replaces the composition and stays as a choice for the keys
//   typed so far: later keys are converted after it (Backend::convertChosen); Backspace into its keys drops it.
// - the context is the text before the cursor; an empty field gives none, not what was committed elsewhere.
#pragma once

#include <cstddef>
#include <functional>
#include <optional>
#include <string>
#include <vector>

#include "keymap.h"

namespace tsz {

// A whole candidate picked for the first `keys` bytes of the keys: those keys stay as picked.
struct Choice {
    std::string text;
    size_t keys = 0;
    bool empty() const { return text.empty() || keys == 0; }
};

// What to do after a conversion (tsz_hint).
enum class Hint { None = 0, CommitBeforeNext = 1, Overflow = 2 };

// The conversion engine as the composer sees it (the Rust engine through tsuzuri.h in the DLL).
class Backend {
public:
    virtual ~Backend() = default;
    virtual std::string convert(const std::string& context, const std::string& keys) = 0;
    // `keys` with `choice` at the start: the keys after it are converted after its text. The default converts
    // them separately with the choice as context.
    virtual std::string convertChosen(const std::string& context, const std::string& keys, const Choice& choice) {
        if (choice.empty() || choice.keys > keys.size()) return convert(context, keys);
        return choice.text + (choice.keys < keys.size() ? convert(context + choice.text, keys.substr(choice.keys)) : "");
    }
    // Up to `n` whole-row candidates, best first. May return just the conversion.
    virtual std::vector<std::string> candidates(const std::string& context, const std::string& keys, size_t n) = 0;
    // Candidates that keep `choice`.
    virtual std::vector<std::string> candidatesChosen(const std::string& context, const std::string& keys,
                                                      const Choice& choice, size_t n) {
        if (choice.empty()) return candidates(context, keys, n);
        if (choice.keys >= keys.size()) return {choice.text};
        auto out = candidates(context + choice.text, keys.substr(choice.keys), n);
        for (auto& c : out) c = choice.text + c;
        return out;
    }
    // What to do after the last conversion.
    virtual Hint hint() const { return Hint::None; }
    // Longest key sequence one conversion takes (0: unknown, no limit from the engine).
    virtual size_t maxKeys() const = 0;
    // Backspace by unit: bytes of `keys` to keep so that the keys of `output`'s last character go (the engine's
    // tsz_unit_start); npos: no rule, one key press goes.
    virtual size_t unitStart(const std::string& /*keys*/, const std::string& /*output*/) { return std::string::npos; }
};

struct Options {
    bool backspaceByUnit = true;  // Backspace takes back the last character's keys, not one key press
    bool fullWidthPunct = true;   // Shift punctuation is full-width (，。？) outside English and terminals
    bool terminal = false;        // the application is a terminal: punctuation is always half-width
};

// The text before the insertion point ends in English: the stretch back to the last CJK, kana, full-width character,
// emoji or line break (at most 32 characters) holds a letter (westernLetter). "這是 func", "iPhone 15 ", "café",
// "“ok”": yes; "你好 123", "": no.
bool englishBefore(const std::string& text);

// A letter of Latin (accents included), Greek or Cyrillic script: text in these is written with half-width
// punctuation.
bool westernLetter(uint32_t cp);

// Whether the shifted key `base` types half-width punctuation after `before` (outside terminals): a closing bracket
// takes the width of the one it closes; an opening bracket right after a letter or digit is code (`f(x)`, `foo{`),
// after a space it opens Chinese text; a colon right after a digit is a time or a ratio (`12:30`); else
// englishBefore.
bool halfWidthPunct(char base, const std::string& before);

enum class Disposition {
    PassThrough,     // not ours: the application gets the key
    CommitThenPass,  // commit the composition, then the application gets the key
    Eat,             // handled here
};

// What the text service does after a handled key, in this order: commit or cancel, then update the
// composition (starting a new one if none), then show or hide the candidate window.
struct Effect {
    bool commit = false;  // insert commitText in place of the composition and end it
    std::string commitText;
    bool cancel = false;  // remove the composition text and end it
    bool updatePreedit = false;
    std::string preedit;
    bool candidatesChanged = false;  // the window must be shown, moved, redrawn or hidden
};

class Composer {
public:
    static constexpr size_t kPageSize = 9;
    static constexpr size_t kMaxCandidates = 27;
    static constexpr size_t kContextChars = 32;

    static constexpr size_t kNone = static_cast<size_t>(-1);

    explicit Composer(Backend& backend, Options options = {}) : backend_(backend), options_(options) {}

    void setOptions(const Options& o) { options_ = o; }
    const Options& options() const { return options_; }

    // Pure: what would happen to this key now.
    Disposition classify(const KeyEvent& e) const;

    // Applies a key. `readContext` returns the text left of the cursor from the application (UTF-8; empty in an
    // empty field, nullopt when the application gives no text, and then what was committed here stands in); it is
    // called only when a composition starts.
    Effect handle(const KeyEvent& e, const std::function<std::optional<std::string>()>& readContext);

    // Commits what is composed (focus change, shortcut, deactivation). Empty effect when nothing is.
    Effect commit();

    // The application ended the composition itself: its text stays in the document as it is.
    void terminated();

    // A candidate clicked with the mouse (index into candidates()).
    Effect pick(size_t index);

    bool composing() const { return !typed_.empty(); }
    std::string keys() const;
    const std::string& preedit() const { return preedit_; }
    const std::string& committedTail() const { return committedTail_; }

    bool candidatesOpen() const { return candidatesOpen_; }
    const std::vector<std::string>& candidates() const { return candidates_; }
    // Index in candidates() of the keys as typed, or kNone when the list has no such entry.
    size_t rawIndex() const { return rawIndex_; }
    size_t selected() const { return selected_; }
    size_t pageStart() const { return selected_ / kPageSize * kPageSize; }
    size_t pageCount() const { return (candidates_.size() + kPageSize - 1) / kPageSize; }

private:
    struct Typed {
        std::string token;
        std::string raw;
    };

    bool mustCommitBefore() const;
    bool commitFirst() const { return !typed_.empty() && (hint_ == Hint::CommitBeforeNext || mustCommitBefore()); }
    // The first key press of the last `n` characters (a walk over the engine's units, no conversion); typed_.size()
    // when none can go. A pick is never split, and one press always stays before them.
    size_t lastUnitsStart(size_t n) const;
    // The first key press of an unfinished syllable at the end (up to three keys, no tone key); typed_.size() if none.
    size_t openSyllableStart() const;
    // What stays composing when the text before it is committed first: near the length limit the last three
    // characters' keys (a word can run across the cut), at the key limit an unfinished syllable's keys.
    size_t keepFrom() const { return hint_ == Hint::CommitBeforeNext ? lastUnitsStart(3) : openSyllableStart(); }
    // Commits the presses before `from` and keeps the rest composing, the committed text as their context.
    void commitBefore(size_t from, Effect& fx);
    // Shift punctuation is half-width after `before` (a terminal, or halfWidthPunct).
    bool halfWidth(const KeyEvent& e, const std::string& before) const;
    std::optional<KeyToken> token(const KeyEvent& e, const std::string& before) const;
    std::string raw() const;
    std::string currentText() const;
    Effect reconvert();
    void closeCandidates();
    void clear();

    void backspace();
    void shrinkChoice(const std::string& before);

    Backend& backend_;
    Options options_;
    std::vector<Typed> typed_;
    std::string context_;
    std::string shown_;    // the conversion (or the picked candidate)
    std::string preedit_;  // what the composition shows
    std::string committedTail_;
    bool candidatesOpen_ = false;
    std::vector<std::string> candidates_;
    size_t rawIndex_ = kNone;
    size_t selected_ = 0;
    Choice choice_;
    size_t choicePresses_ = 0;  // key presses typed when choice_ was picked
    Choice listChoice_;         // the choice the list of the last pick was made with
    bool reopen_ = false;       // nothing typed since the pick: Down lists what it was picked from again
    mutable bool eatRepeatBack_ = false;  // Backspace emptied the composition: its repeats are eaten (classify resets)
    Hint hint_ = Hint::None;
};

}  // namespace tsz
