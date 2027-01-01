// The input session: typed keys, the conversion shown as preedit, the candidate list, commit and cancel.
// Platform-independent, so it is tested without fcitx5 (test/test_core.cpp); engine.cpp adapts fcitx5 to it.
//
// Behaviour follows the macOS prototype (platform/macos/Sources/InputController.swift):
//   - every key press converts the keys typed so far and shows the result as preedit;
//   - with nothing typed, only the layout's own keys are taken: Tab, Enter, Escape, Backspace and the arrows go
//     to the application untouched (Discord and other Electron apps use them for their own completion);
//   - Enter commits, Escape cancels, Backspace removes the last character's keys (a zhuyin syllable, a romaji
//     kana, else one key press: the engine's tsz_unit_start; Options::backspaceByUnit off, one key press);
//   - Space with nothing typed passes through; while typing it is the tone-1 key;
//   - Ctrl, Alt and Super shortcuts, Caps Lock, Tab, and keys the model does not read commit first and pass
//     through;
//   - the engine converts clause by clause and says when the open clause nears its length limit
//     (Converter::hint): at a boundary the preedit is committed before the next typing key, except the last
//     three characters' keys, which stay composing with the committed text as context (a word or compound can
//     run across the cut); a clause that ran out of room has its last character's keys (a whole syllable, a
//     kana, else one press) taken back, the rest committed and the keys typed again; near the engine's key
//     limit the row is committed before the next key as well, but for the keys of an unfinished syllable;
//   - Shift punctuation is full-width when Options::fullWidthPunct is on, but half-width after English
//     (halfWidth()); a half-width key commits what is typed and passes through, so the application types it;
//   - Down opens the candidates; while they are shown, Up/Down and Left/Right move, 1-9 pick, Enter or Tab pick
//     the highlighted one, Escape or Backspace close the list and keep the preedit (a second Escape cancels). A
//     pick replaces the preedit and stays as a choice for the keys typed so far: later keys are converted after
//     it (Converter::convertChosen); Backspace into its keys takes its last character off (the engine's unit
//     rule). Down right after a pick lists the same candidates again. The keys as typed (unconverted) are always
//     the last candidate (rawIndex(), shown with an "as typed" comment), unless a candidate equals them.
//   - the context is the text before the cursor; an empty field gives none (not the text committed elsewhere);
//     clients without surrounding text get what this session committed.
#pragma once

#include <cstddef>
#include <optional>
#include <string>
#include <vector>

#include "keymap.h"

namespace tsuzuri {

/// What the engine needs from the text field.
class Client {
public:
    virtual ~Client() = default;
    virtual void commit(const std::string &text) = 0;
    /// Shows `text` as preedit; "" hides it.
    virtual void setPreedit(const std::string &text) = 0;
    /// Shows the candidates with `cursor` highlighted; an empty list hides them.
    virtual void setCandidates(const std::vector<std::string> &candidates, int cursor) = 0;
    /// Text left of the cursor, if the client provides it.
    virtual std::optional<std::string> textBeforeCursor() = 0;
};

/// A whole candidate picked for the first `keys` bytes of the keys: those keys stay as picked.
struct Choice {
    std::string text;
    size_t keys = 0;
    bool empty() const { return text.empty() || keys == 0; }
};

/// What to do after a conversion (tsz_hint).
enum class Hint { None = 0, CommitBeforeNext = 1, Overflow = 2 };

/// The conversion model (the Rust engine through its C ABI in production, a fake in tests).
class Converter {
public:
    virtual ~Converter() = default;
    virtual std::string convert(const std::string &context, const std::string &keys) = 0;
    /// `keys` with `choice` at the start: the keys after it are converted after its text. The default converts
    /// them separately with the choice as context.
    virtual std::string convertChosen(const std::string &context, const std::string &keys, const Choice &choice) {
        if (choice.empty() || choice.keys > keys.size()) {
            return convert(context, keys);
        }
        return choice.text + (choice.keys < keys.size() ? convert(context + choice.text, keys.substr(choice.keys)) : "");
    }
    /// Up to `n` candidates, best first.
    virtual std::vector<std::string> candidates(const std::string &context, const std::string &keys, size_t n) = 0;
    /// Candidates that keep `choice`.
    virtual std::vector<std::string> candidatesChosen(const std::string &context, const std::string &keys,
                                                      const Choice &choice, size_t n) {
        if (choice.empty() || choice.keys >= keys.size()) {
            return choice.empty() ? candidates(context, keys, n) : std::vector<std::string>{choice.text};
        }
        auto out = candidates(context + choice.text, keys.substr(choice.keys), n);
        for (auto &c : out) {
            c = choice.text + c;
        }
        return out;
    }
    /// What to do after the last conversion.
    virtual Hint hint() const { return Hint::None; }
    virtual size_t maxKeys() const = 0;
    /// Backspace by unit: bytes of `keys` to keep so that the keys of `output`'s last character go (the engine's
    /// tsz_unit_start); npos: no rule, one key press goes.
    virtual size_t unitStart(const std::string & /*keys*/, const std::string & /*output*/) { return std::string::npos; }
};

struct Options {
    size_t candidates = 5;
    bool fullWidthPunct = true;
    bool useContext = true;
    size_t contextChars = 32;
    bool backspaceByUnit = true;
};

/// A key event reduced to what the session needs.
struct KeyInput {
    enum class Kind { Char, Backspace, Enter, Escape, Tab, Up, Down, Left, Right, Home, End, PageUp, PageDown, Modifier, Other };
    Kind kind = Kind::Other;
    char base = 0; // Kind::Char: the unshifted US character
    bool shift = false;
    bool ctrl = false;
    bool alt = false;
    bool super = false;
    bool capsLock = false;
    bool repeat = false; // the key is held down (auto-repeat)
};

/// Last `n` UTF-8 characters of `text`.
std::string lastChars(const std::string &text, size_t n);
/// First `n` UTF-8 characters of `text`.
std::string firstChars(const std::string &text, size_t n);
/// English before the insertion point: the text back to the last CJK, kana, full-width character, emoji or line
/// break (at most 32 characters) has a letter of Latin (accents included), Greek or Cyrillic script. `我喜歡Python`,
/// `這是 func`, `café` and `“ok”` are English; `1` and `你好 123` are not.
bool englishBefore(const std::string &text);
/// Whether shifted `base` types half-width punctuation after `before`: a closing bracket (Shift+0, Shift+]) takes
/// the width of the one it closes; an opening bracket right after a letter or digit is code (`f(x)`), after a
/// space it opens Chinese text (`hello 「你好」`); a colon right after a digit is a time (`12:30`); else
/// englishBefore().
bool halfWidth(char base, const std::string &before);

class Session {
public:
    Session(Converter *converter, const Options *options) : converter_(converter), options_(options) {}

    /// Handles one key press; returns true when the key is consumed (not passed to the application).
    bool key(const KeyInput &in, Client &client);
    /// Commits what is being typed, if anything (focus out, switching input methods).
    void commit(Client &client);
    /// Drops what is being typed.
    void cancel(Client &client);
    /// Forgets what is being typed without telling the client (it committed the preedit itself).
    void drop();
    /// Picks a candidate (from a key or a click on the list).
    void pick(size_t index, Client &client);

    bool composing() const { return !typed_.empty(); }
    bool candidatesShown() const { return !candidates_.empty(); }
    /// Index of the keys-as-typed entry in the shown candidates, or npos.
    size_t rawIndex() const { return rawIndex_; }
    const std::string &shown() const { return shown_; }
    std::string keys() const;
    /// Text inserted when the conversion is empty: the keys as typed.
    std::string raw() const;

private:
    bool mustCommitBefore() const;
    /// Commits and returns the context for the next composition (the old context and the committed text).
    std::string commitCarry(Client &client);
    std::string contextFrom(Client &client);
    bool halfWidthHere(Client &client, char base);
    /// Takes back the keys of the last `n` characters shown (at least one press stays) and returns them.
    std::vector<KeyPress> takeLastUnits(size_t n, Client &client);
    /// Takes back the keys typed since the last tone, space or punctuation (up to three) and returns them.
    std::vector<KeyPress> takeOpenSyllable(Client &client);
    void update(Client &client);
    void showPreedit(Client &client);
    void openCandidates(Client &client);
    void closeCandidates(Client &client);
    bool candidateKey(const KeyInput &in, Client &client);
    void backspace();
    void shrinkChoice(const std::string &before);

    Converter *converter_;
    const Options *options_;
    std::vector<KeyPress> typed_;
    std::string shown_;
    std::string context_;
    std::string committedTail_;
    std::vector<std::string> candidates_;
    size_t rawIndex_ = std::string::npos;
    int cursor_ = 0;
    Choice choice_;
    /// Key presses typed when `choice_` was picked.
    size_t choicePresses_ = 0;
    /// The choice the list of the last pick was made with: Down right after the pick lists it again.
    Choice listChoice_;
    bool reopen_ = false;
    bool eatRepeatBack_ = false; // Backspace emptied the preedit: its repeats are eaten
    Hint hint_ = Hint::None;
};

} // namespace tsuzuri
