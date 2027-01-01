// Key map and session behaviour with a fake converter and client (no model, no fcitx5).

#include <map>
#include <optional>
#include <string>
#include <vector>

#include "check.h"
#include "keymap.h"
#include "session.h"

using namespace tsuzuri;

namespace {

/// Converts to "[context|keys]" so that tests see exactly what the session asked for.
class FakeConverter : public Converter {
public:
    std::string convert(const std::string &context, const std::string &keys) override {
        ++calls;
        lastKeys = keys;
        auto it = outputs.find(keys);
        return it != outputs.end() ? it->second : "[" + context + "|" + keys + "]";
    }
    Hint hint() const override {
        auto it = hints.find(lastKeys);
        return it == hints.end() ? Hint::None : it->second;
    }
    std::map<std::string, Hint> hints; // by the keys of the last conversion
    std::map<std::string, std::string> outputs; // a fixed output for these keys, for text that is not ASCII
    std::string lastKeys;
    std::vector<std::string> candidates(const std::string &context, const std::string &keys, size_t n) override {
        std::vector<std::string> out{convert(context, keys), "alt1", "alt2"};
        out.resize(std::min(n, out.size()));
        return out;
    }
    size_t maxKeys() const override { return limit; }
    /// Backspace by unit: a unit is the last syllable up to a tone key (space or 3), else one key press.
    size_t unitStart(const std::string &keys, const std::string &output) override {
        lastOutput = output;
        if (!units || keys.empty()) {
            return std::string::npos;
        }
        size_t end = keys.size();
        bool tone = keys[end - 1] == ' ' || keys[end - 1] == '3';
        size_t i = end - 1;
        if (!tone) {
            return i;
        }
        while (i > 0 && keys[i - 1] != ' ' && keys[i - 1] != '3') {
            --i;
        }
        return i;
    }
    size_t limit = 164;
    int calls = 0;
    bool units = false; // off: like a converter without tsz_unit_start
    std::string lastOutput;
};

class FakeClient : public Client {
public:
    void commit(const std::string &text) override { commits.push_back(text); }
    void setPreedit(const std::string &text) override { preedit = text; }
    void setCandidates(const std::vector<std::string> &c, int cur) override {
        candidates = c;
        cursor = cur;
    }
    std::optional<std::string> textBeforeCursor() override { return before; }
    std::vector<std::string> commits;
    std::string preedit;
    std::vector<std::string> candidates;
    int cursor = -1;
    std::optional<std::string> before;
};

KeyInput ch(char base, bool shift = false) {
    KeyInput k;
    k.kind = KeyInput::Kind::Char;
    k.base = base;
    k.shift = shift;
    return k;
}

KeyInput special(KeyInput::Kind kind) {
    KeyInput k;
    k.kind = kind;
    return k;
}

void typeAll(Session &s, Client &c, const std::string &keys) {
    for (char b : keys) {
        s.key(ch(b), c);
    }
}

void keymap() {
    CHECK(baseForKeycode(38) == 'a');
    CHECK(baseForKeycode(65) == ' ');
    CHECK(baseForKeycode(19) == '0');
    CHECK(baseForKeycode(61) == '/');
    CHECK(!baseForKeycode(51)); // backslash: no key token
    CHECK(!baseForKeycode(87)); // keypad 1
    CHECK(!baseForKeycode(36)); // Return

    CHECK(baseForKeysym('a') == std::make_pair('a', false));
    CHECK(baseForKeysym('A') == std::make_pair('a', true));
    CHECK(baseForKeysym('?') == std::make_pair('/', true));
    CHECK(baseForKeysym('"') == std::make_pair('\'', true));
    CHECK(baseForKeysym(' ') == std::make_pair(' ', false));
    CHECK(!baseForKeysym('\\'));
    CHECK(!baseForKeysym('|'));
    CHECK(!baseForKeysym(0xff0d)); // Return

    CHECK_EQ(keyPress('a', false)->token, "a");
    CHECK_EQ(keyPress('a', true)->token, "<S>a");
    CHECK_EQ(keyPress('a', true)->raw, "A");
    CHECK_EQ(keyPress(',', true)->token, "<，>");
    CHECK_EQ(keyPress(',', true)->raw, "，");
    CHECK_EQ(keyPress(',', true, false)->token, "<S>,");
    CHECK_EQ(keyPress(',', true, false)->raw, "<");
    CHECK_EQ(keyPress('1', true)->token, "<！>");
    CHECK_EQ(keyPress('2', true)->token, "<S>2");
    CHECK_EQ(keyPress('2', true)->raw, "@");
    CHECK_EQ(keyPress('0', true)->token, "<）>");
    CHECK_EQ(keyPress(' ', true)->token, " ");
    CHECK(!keyPress('\\', false));
    CHECK(isToneKey(*keyPress(' ', false)));
    CHECK(isToneKey(*keyPress('3', false)));
    CHECK(!isToneKey(*keyPress('1', false)));
    CHECK(tokenCount(*keyPress('a', true)) == 2);
    CHECK(tokenCount(*keyPress(',', true)) == 1);
}

void utf8() {
    CHECK_EQ(lastChars("今天天氣很好", 2), "很好");
    CHECK_EQ(lastChars("ab今天", 3), "b今天");
    CHECK_EQ(lastChars("abc", 10), "abc");
    CHECK_EQ(lastChars("abc", 0), "");
    CHECK_EQ(firstChars("今天天氣", 2), "今天");
    CHECK_EQ(firstChars("a今b", 2), "a今");
    CHECK_EQ(firstChars("ab", 5), "ab");
}

void typingEnterEscape() {
    FakeConverter conv;
    Options opt;
    Session s(&conv, &opt);
    FakeClient c;
    CHECK(!s.key(ch(' '), c)); // space with nothing typed passes through
    CHECK(s.key(ch('r'), c));
    CHECK_EQ(c.preedit, "[|r]");
    typeAll(s, c, "up ");
    CHECK_EQ(c.preedit, "[|rup ]");
    CHECK(s.key(special(KeyInput::Kind::Backspace), c));
    CHECK_EQ(c.preedit, "[|rup]");
    CHECK(s.key(special(KeyInput::Kind::Enter), c));
    CHECK(c.commits.size() == 1 && c.commits[0] == "[|rup]");
    CHECK_EQ(c.preedit, "");
    CHECK(!s.composing());
    CHECK(!s.key(special(KeyInput::Kind::Enter), c)); // nothing typed: Enter passes through
    CHECK(!s.key(special(KeyInput::Kind::Backspace), c));

    // the committed text becomes the context of the next row when the client gives none
    s.key(ch('a'), c);
    CHECK_EQ(c.preedit, "[[|rup]|a]");
    CHECK(s.key(special(KeyInput::Kind::Escape), c));
    CHECK_EQ(c.preedit, "");
    CHECK(c.commits.size() == 1);

    // backspace over the only key cancels
    s.key(ch('x'), c);
    s.key(special(KeyInput::Kind::Backspace), c);
    CHECK(!s.composing());
    CHECK_EQ(c.preedit, "");
}

void shortcutsAndCapsLock() {
    FakeConverter conv;
    Options opt;
    Session s(&conv, &opt);
    FakeClient c;
    s.key(ch('a'), c);
    KeyInput ctrlC = ch('c');
    ctrlC.ctrl = true;
    CHECK(!s.key(ctrlC, c)); // commits, then passes through
    CHECK(c.commits.size() == 1 && c.commits[0] == "[|a]");
    KeyInput caps = ch('b');
    caps.capsLock = true;
    CHECK(!s.key(caps, c));
    CHECK(!s.composing());
    CHECK(!s.key(special(KeyInput::Kind::Modifier), c));
    s.key(ch('a'), c);
    CHECK(!s.key(special(KeyInput::Kind::Other), c)); // Tab, arrows, ...: commit and pass through
    CHECK(c.commits.size() == 2);
    KeyInput backslash = ch('\\');
    s.key(ch('a'), c);
    CHECK(!s.key(backslash, c));
    CHECK(c.commits.size() == 3);
    // Caps Lock on: Esc, Enter and Backspace still act on the preedit
    auto withCaps = [](KeyInput k) {
        k.capsLock = true;
        return k;
    };
    typeAll(s, c, "ab");
    CHECK(s.key(withCaps(special(KeyInput::Kind::Backspace)), c) && s.keys() == "a");
    CHECK(s.key(withCaps(special(KeyInput::Kind::Escape)), c) && !s.composing() && c.commits.size() == 3);
    s.key(ch('a'), c);
    CHECK(s.key(withCaps(special(KeyInput::Kind::Enter)), c) && c.commits.size() == 4);
    // Backspace held down: after the preedit is gone its repeats are eaten; a new press is the application's
    auto held = [](KeyInput k) {
        k.repeat = true;
        return k;
    };
    CHECK(!s.key(held(special(KeyInput::Kind::Backspace)), c));
    s.key(ch('a'), c);
    CHECK(s.key(special(KeyInput::Kind::Backspace), c) && !s.composing());
    CHECK(s.key(held(special(KeyInput::Kind::Backspace)), c));
    CHECK(s.key(held(special(KeyInput::Kind::Backspace)), c));
    CHECK(!s.key(special(KeyInput::Kind::Backspace), c));
    CHECK(!s.key(held(special(KeyInput::Kind::Backspace)), c));
}

void shiftAndPunctuation() {
    FakeConverter conv;
    Options opt;
    Session s(&conv, &opt);
    FakeClient c;
    c.before = "中文";
    conv.outputs["<S>hi"] = "嗨"; // shown as Chinese: the punctuation is full-width
    s.key(ch('h', true), c);
    s.key(ch('i'), c);
    s.key(ch(',', true), c);
    CHECK_EQ(s.keys(), "<S>hi<，>");
    CHECK_EQ(s.raw(), "Hi，");
    s.cancel(c);
    conv.outputs.clear(); // shown as English ("[中文|<S>hi]"): committed, and the key goes to the application
    s.key(ch('h', true), c);
    s.key(ch('i'), c);
    CHECK(!s.key(ch(',', true), c));
    CHECK(!s.composing());
    opt.fullWidthPunct = false;
    s.key(ch(',', true), c);
    CHECK_EQ(s.keys(), "<S>,");
}

void contextFromClient() {
    FakeConverter conv;
    Options opt;
    opt.contextChars = 3;
    Session s(&conv, &opt);
    FakeClient c;
    c.before = std::string("今天天氣很");
    s.key(ch('a'), c);
    CHECK_EQ(c.preedit, "[天氣很|a]");
    s.cancel(c);
    opt.useContext = false;
    s.key(ch('a'), c);
    CHECK_EQ(c.preedit, "[|a]");
}

void candidates() {
    FakeConverter conv;
    Options opt;
    opt.candidates = 4;
    Session s(&conv, &opt);
    FakeClient c;
    CHECK(!s.key(special(KeyInput::Kind::Down), c)); // nothing typed
    typeAll(s, c, "ab");
    CHECK(s.key(special(KeyInput::Kind::Down), c));
    // best, alt1, alt2, then the keys as typed
    CHECK(c.candidates.size() == 4);
    CHECK_EQ(c.candidates[0], "[|ab]");
    CHECK_EQ(c.candidates[3], "ab");
    CHECK(c.cursor == 0);
    s.key(special(KeyInput::Kind::Down), c);
    CHECK(c.cursor == 1);
    s.key(special(KeyInput::Kind::Up), c);
    s.key(special(KeyInput::Kind::Up), c);
    CHECK(c.cursor == 3); // wraps
    CHECK(s.key(ch('3'), c)); // picks alt2
    CHECK(c.candidates.empty());
    CHECK_EQ(c.preedit, "alt2");
    CHECK(s.key(special(KeyInput::Kind::Enter), c));
    CHECK(c.commits.size() == 1 && c.commits[0] == "alt2");

    // Enter picks the highlighted one; Escape only closes the list
    typeAll(s, c, "ab");
    s.key(special(KeyInput::Kind::Down), c);
    s.key(special(KeyInput::Kind::Down), c);
    CHECK(s.key(special(KeyInput::Kind::Enter), c));
    CHECK_EQ(c.preedit, "alt1");
    CHECK(c.commits.size() == 1);
    s.key(special(KeyInput::Kind::Down), c);
    CHECK(s.key(special(KeyInput::Kind::Escape), c));
    CHECK(c.candidates.empty());
    CHECK(s.composing());
    // a digit past the list is ignored; a letter closes the list and goes on typing
    s.key(special(KeyInput::Kind::Down), c);
    CHECK(s.key(ch('9'), c));
    CHECK(s.candidatesShown());
    CHECK(s.key(ch('c'), c));
    CHECK(!s.candidatesShown());
    CHECK_EQ(s.keys(), "abc");
    // pick from a click: the earlier pick (alt1 for "ab") stays, and the list for "c" follows it
    s.key(special(KeyInput::Kind::Down), c);
    s.pick(2, c);
    CHECK_EQ(c.preedit, "alt1alt2");
}

void tabAndTheKeysAsTyped() {
    FakeConverter conv;
    Options opt;
    opt.candidates = 4;
    Session s(&conv, &opt);
    FakeClient c;
    // nothing typed: Tab, Escape, Enter and the arrows are the application's
    CHECK(!s.key(special(KeyInput::Kind::Tab), c));
    CHECK(!s.key(special(KeyInput::Kind::Escape), c));
    CHECK(!s.key(special(KeyInput::Kind::Up), c));
    CHECK(c.commits.empty());
    // typing, no list: Tab commits and passes through
    typeAll(s, c, "ab");
    CHECK(!s.key(special(KeyInput::Kind::Tab), c));
    CHECK(c.commits.size() == 1 && c.commits[0] == "[|ab]");
    // list open: Tab applies the highlighted candidate and keeps composing
    typeAll(s, c, "ab");
    s.key(special(KeyInput::Kind::Down), c);
    CHECK(s.rawIndex() == 3);
    s.key(special(KeyInput::Kind::Up), c); // wraps to the keys as typed
    CHECK(c.cursor == 3);
    CHECK(s.key(special(KeyInput::Kind::Tab), c));
    CHECK(c.candidates.empty());
    CHECK(s.rawIndex() == std::string::npos);
    CHECK_EQ(c.preedit, "ab");
    CHECK(s.composing());
    CHECK(s.key(special(KeyInput::Kind::Enter), c));
    CHECK(c.commits.size() == 2 && c.commits[1] == "ab");
    // Escape closes the list, a second Escape cancels
    typeAll(s, c, "ab");
    s.key(special(KeyInput::Kind::Down), c);
    CHECK(s.key(special(KeyInput::Kind::Escape), c));
    CHECK(s.composing());
    CHECK(s.key(special(KeyInput::Kind::Escape), c));
    CHECK(!s.composing());
    CHECK(c.commits.size() == 2);
    // a full list gives its last place to the keys as typed; one equal to them moves there
    opt.candidates = 2;
    typeAll(s, c, "ab");
    s.key(special(KeyInput::Kind::Down), c);
    CHECK(c.candidates.size() == 2);
    CHECK_EQ(c.candidates[1], "ab");
    CHECK(s.rawIndex() == 1);
    s.cancel(c);
    opt.candidates = 4;
    typeAll(s, c, "alt1");
    s.key(special(KeyInput::Kind::Down), c);
    CHECK(c.candidates.size() == 3);
    CHECK_EQ(c.candidates[2], "alt1");
    CHECK(s.rawIndex() == 2);
}

void backspaceByUnit() {
    FakeConverter conv;
    conv.units = true;
    Options opt;
    Session s(&conv, &opt);
    FakeClient c;
    typeAll(s, c, "su3cl3");
    CHECK(s.key(special(KeyInput::Kind::Backspace), c));
    CHECK_EQ(s.keys(), "su3");
    CHECK_EQ(conv.lastOutput, "[|su3cl3]"); // the converter sees what is shown
    typeAll(s, c, "cl");                    // an unfinished syllable is one unit as well (fake: one key)
    s.key(special(KeyInput::Kind::Backspace), c);
    CHECK_EQ(s.keys(), "su3c");
    // a shifted key is one press of two tokens: it goes whole
    s.key(ch('a', true), c);
    CHECK_EQ(s.keys(), "su3c<S>a");
    s.key(special(KeyInput::Kind::Backspace), c);
    CHECK_EQ(s.keys(), "su3c");
    // off: one key press at a time
    opt.backspaceByUnit = false;
    typeAll(s, c, "l3");
    s.key(special(KeyInput::Kind::Backspace), c);
    CHECK_EQ(s.keys(), "su3cl");
    // a converter without units (npos) falls back to one key press
    opt.backspaceByUnit = true;
    conv.units = false;
    typeAll(s, c, "3");
    s.key(special(KeyInput::Kind::Backspace), c);
    CHECK_EQ(s.keys(), "su3cl");
    // the last unit gone cancels
    conv.units = true;
    s.cancel(c);
    typeAll(s, c, "su3");
    s.key(special(KeyInput::Kind::Backspace), c);
    CHECK(!s.composing());
    CHECK_EQ(c.preedit, "");
    // Backspace into a pick takes its last character and that character's keys; the rest of the pick stays
    typeAll(s, c, "su3cl3");
    s.key(special(KeyInput::Kind::Down), c);
    s.pick(1, c); // "alt1"
    s.key(special(KeyInput::Kind::Backspace), c);
    CHECK_EQ(s.keys(), "su3");
    CHECK_EQ(c.preedit, "alt");
    typeAll(s, c, "ji3");
    CHECK_EQ(c.preedit, "alt[alt|ji3]");
    s.cancel(c);
}

void commitsBeforeTheRowIsTooLong() {
    FakeConverter conv;
    Options opt;
    Session s(&conv, &opt);
    FakeClient c;
    // near the limit at a boundary: committed before the next key, which starts over with it as context
    conv.hints["a3b4"] = Hint::CommitBeforeNext;
    typeAll(s, c, "a3b4");
    CHECK(c.commits.empty());
    s.key(ch('c'), c);
    CHECK(c.commits.size() == 1 && c.commits[0] == "[|a3b4]");
    CHECK_EQ(s.keys(), "c");
    CHECK_EQ(c.preedit, "[[|a3b4]|c]");
    s.cancel(c);
    // a space then is not typed on its own
    conv.hints["d3"] = Hint::CommitBeforeNext;
    typeAll(s, c, "d3");
    CHECK(!s.key(ch(' '), c));
    CHECK(c.commits.size() == 2 && !s.composing());
    // a clause that ran out of room: the press goes back, the rest is committed, the press starts over
    conv.hints["xyz"] = Hint::Overflow;
    c.before = ""; // an empty field: no context
    typeAll(s, c, "xyz");
    CHECK(c.commits.size() == 3 && c.commits[2] == "[|xy]");
    CHECK_EQ(s.keys(), "z");
    CHECK_EQ(c.preedit, "[[|xy]|z]");
    s.cancel(c);
    c.before.reset();

    // the engine's key limit: the keys of an unfinished syllable stay composing
    conv.limit = 4;
    typeAll(s, c, "ab3");
    CHECK_EQ(s.keys(), "ab3");
    s.key(ch('d'), c);
    CHECK(c.commits.size() == 4);
    CHECK_EQ(s.keys(), "d");
    s.cancel(c);
    typeAll(s, c, "a3c");
    s.key(ch('d'), c);
    CHECK(c.commits.size() == 5);
    CHECK_EQ(s.keys(), "cd");
    s.cancel(c);

    // with the engine's unit rule: the last characters' keys stay composing at the commit, and a full clause
    // gives back a whole syllable
    conv.limit = 164;
    conv.units = true;
    conv.hints["ab3cd3ef3"] = Hint::CommitBeforeNext;
    typeAll(s, c, "ab3cd3ef3");
    s.key(ch('g'), c);
    CHECK(c.commits.size() == 6);
    CHECK_EQ(s.keys(), "cd3ef3g"); // the first press stays to be committed: two units kept
    s.cancel(c);
    conv.hints["x3y3z3w3"] = Hint::CommitBeforeNext;
    typeAll(s, c, "x3y3z3w3");
    s.key(ch('v'), c);
    CHECK(c.commits.size() == 7);
    CHECK_EQ(s.keys(), "y3z3w3v");
    s.cancel(c);
    conv.hints["p3q3"] = Hint::Overflow;
    typeAll(s, c, "p3q3");
    CHECK(c.commits.size() == 8);
    CHECK_EQ(s.keys(), "q3");
    s.cancel(c);
    conv.units = false;
}

void aPickStaysForLaterKeys() {
    FakeConverter conv;
    Options opt;
    Session s(&conv, &opt);
    FakeClient c;
    typeAll(s, c, "ab");
    s.key(special(KeyInput::Kind::Down), c);
    s.key(special(KeyInput::Kind::Right), c); // Left/Right move the highlight and keep the list
    s.key(special(KeyInput::Kind::Right), c);
    s.key(special(KeyInput::Kind::Left), c);
    CHECK(s.candidatesShown());
    s.key(special(KeyInput::Kind::Enter), c); // alt1, the highlighted one
    CHECK_EQ(c.preedit, "alt1");
    CHECK(c.commits.empty());
    // Down right after the pick lists the same candidates again
    s.key(special(KeyInput::Kind::Down), c);
    CHECK(c.candidates.size() >= 3 && c.candidates[1] == "alt1");
    s.key(ch('3'), c); // alt2
    CHECK_EQ(c.preedit, "alt2");
    s.key(special(KeyInput::Kind::Down), c);
    s.key(ch('2'), c); // alt1 again
    CHECK_EQ(c.preedit, "alt1");
    typeAll(s, c, "cd");
    CHECK_EQ(c.preedit, "alt1[alt1|cd]"); // the later keys come after the pick, as their own text
    s.key(special(KeyInput::Kind::Down), c);
    CHECK(!c.candidates.empty() && c.candidates[0] == "alt1[alt1|cd]");
    // Home and End close the list and keep the preedit
    CHECK(s.key(special(KeyInput::Kind::Home), c));
    CHECK(c.candidates.empty() && s.composing() && c.preedit == "alt1[alt1|cd]");
    s.key(special(KeyInput::Kind::Down), c);
    CHECK(s.key(special(KeyInput::Kind::End), c));
    CHECK(c.candidates.empty() && s.composing());
    // Backspace into the pick's keys drops it
    s.key(special(KeyInput::Kind::Backspace), c);
    s.key(special(KeyInput::Kind::Backspace), c);
    CHECK_EQ(c.preedit, "alt1");
    s.key(special(KeyInput::Kind::Backspace), c);
    CHECK_EQ(c.preedit, "[|a]");
    s.cancel(c);
}

void halfWidthAfterEnglish() {
    FakeConverter conv;
    Options opt;
    Session s(&conv, &opt);
    FakeClient c;
    CHECK(englishBefore("are you ok") && englishBefore("line\nprintf") && englishBefore("我買了iPhone"));
    CHECK(englishBefore("這是 func") && englishBefore("😀 are you ok") && englishBefore("iPhone 15 "));
    CHECK(!englishBefore("") && !englishBefore("你好\n") && !englishBefore("  ") && !englishBefore("1"));
    CHECK(!englishBefore("你好 123") && !englishBefore("hello\n"));
    CHECK(englishBefore("café") && englishBefore("I said “ok”") && englishBefore("abc…") && englishBefore("Привет "));
    CHECK(!englishBefore("你好 “") && !englishBefore("12") && !englishBefore("中文 ×"));
    CHECK(halfWidth('0', "hello (你好") && !halfWidth('0', "hello （你好") && halfWidth(']', "a 「b」 {c"));
    CHECK(halfWidth('9', "func") && !halfWidth('9', "hello ") && halfWidth('[', "foo") && !halfWidth('[', "hi "));
    CHECK(halfWidth(';', "12") && !halfWidth('\'', "1") && halfWidth('/', "are you ok") && !halfWidth('/', "你"));
    // nothing typed after English: the key goes to the application (it types "?" itself)
    c.before = std::string("are you ok");
    CHECK(!s.key(ch('/', true), c));
    CHECK(!s.composing());
    // while typing English: what is typed is committed and the key goes to the application
    typeAll(s, c, "hello");
    CHECK(!s.key(ch('1', true), c));
    CHECK(!s.composing() && !c.commits.empty());
    // shown as CJK: full-width
    c.before = std::string("我");
    conv.outputs["ab"] = "阿伯";
    typeAll(s, c, "ab");
    s.key(ch('1', true), c);
    CHECK_EQ(s.keys(), "ab<！>");
    s.cancel(c);
    conv.outputs.clear();
    // an empty field gives no context, not text committed elsewhere
    typeAll(s, c, "q");
    s.commit(c);
    c.before = std::string();
    s.key(ch('a'), c);
    CHECK_EQ(c.preedit, "[|a]");
    // drop forgets without touching the client
    s.drop();
    CHECK(!s.composing() && c.preedit == "[|a]");
}

} // namespace

int main() {
    keymap();
    utf8();
    typingEnterEscape();
    shortcutsAndCapsLock();
    shiftAndPunctuation();
    contextFromClient();
    candidates();
    tabAndTheKeysAsTyped();
    backspaceByUnit();
    commitsBeforeTheRowIsTooLong();
    aPickStaysForLaterKeys();
    halfWidthAfterEnglish();
    return finish("test_core");
}
