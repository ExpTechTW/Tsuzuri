// Unit tests of the platform-independent part of the Windows front end (key map, composer, candidate layout).
// Built with any C++17 compiler: tests/run-tests.sh (macOS / Linux clang or gcc), or the CMake target
// `composer_test` on Windows (ctest).
#include <cstdio>
#include <cstdlib>
#include <map>
#include <optional>
#include <string>
#include <vector>

#include "../src/core/candidate_layout.h"
#include "../src/core/composer.h"
#include "../src/core/keymap.h"
#include "../src/core/strings.h"
#include "../src/core/utf8.h"

using namespace tsz;

static int failures = 0;
#define CHECK(cond)                                                          \
    do {                                                                     \
        if (!(cond)) {                                                       \
            std::fprintf(stderr, "%s:%d: CHECK failed: %s\n", __FILE__, __LINE__, #cond); \
            ++failures;                                                      \
        }                                                                    \
    } while (0)
#define CHECK_EQ(a, b)                                                       \
    do {                                                                     \
        auto va = (a);                                                       \
        auto vb = (b);                                                       \
        if (!(va == vb)) {                                                   \
            std::fprintf(stderr, "%s:%d: CHECK_EQ failed: %s == %s\n", __FILE__, __LINE__, #a, #b); \
            ++failures;                                                      \
        }                                                                    \
    } while (0)

// Scan codes of the keys the tests press (set 1, US positions).
static const std::map<char, uint32_t> kScan = {
    {'1', 0x02}, {'2', 0x03}, {'3', 0x04}, {'4', 0x05}, {'5', 0x06}, {'6', 0x07}, {'7', 0x08}, {'8', 0x09},
    {'9', 0x0A}, {'0', 0x0B}, {'-', 0x0C}, {'q', 0x10}, {'w', 0x11}, {'e', 0x12}, {'r', 0x13}, {'t', 0x14},
    {'y', 0x15}, {'u', 0x16}, {'i', 0x17}, {'o', 0x18}, {'p', 0x19}, {'a', 0x1E}, {'s', 0x1F}, {'d', 0x20}, {'f', 0x21},
    {'g', 0x22}, {'h', 0x23}, {'j', 0x24}, {'k', 0x25}, {'l', 0x26}, {';', 0x27}, {'\'', 0x28}, {'z', 0x2C},
    {'x', 0x2D}, {'c', 0x2E}, {'v', 0x2F}, {'b', 0x30}, {'n', 0x31}, {'m', 0x32}, {',', 0x33}, {'.', 0x34},
    {'/', 0x35}, {' ', 0x39}, {'\\', 0x2B}, {'[', 0x1A}, {']', 0x1B}};

static KeyEvent key(char c, bool shift = false) {
    KeyEvent e;
    e.scan = kScan.at(c);
    e.vk = (c >= 'a' && c <= 'z') ? static_cast<uint32_t>(c - 'a' + 'A') : (c == ' ' ? vk::Space : static_cast<uint32_t>(c));
    e.shift = shift;
    return e;
}

static KeyEvent special(uint32_t v) {
    KeyEvent e;
    e.vk = v;
    return e;
}

// Converts by upper-casing the keys (so tests can see exactly what reached the backend) and offers
// three candidates: the conversion and two variants.
struct FakeBackend : Backend {
    std::vector<std::pair<std::string, std::string>> calls;  // (context, keys)
    size_t limit = 0;
    std::string convert(const std::string& context, const std::string& keys) override {
        calls.emplace_back(context, keys);
        std::string s;
        for (char c : keys) s += static_cast<char>(c >= 'a' && c <= 'z' ? c - 32 : c);
        return s;
    }
    std::vector<std::string> candidates(const std::string& context, const std::string& keys, size_t) override {
        std::string c = convert(context, keys);
        return {c, c + "!", c + "?"};
    }
    size_t maxKeys() const override { return limit; }
};

// `ctx`: what the application has left of the cursor (nullopt: it gives no text).
static Effect type(Composer& c, const KeyEvent& e, std::optional<std::string> ctx = std::nullopt) {
    return c.handle(e, [&] { return ctx; });
}

// A backend that reports a hint for chosen key sequences.
struct HintBackend : FakeBackend {
    std::string last;
    std::map<std::string, Hint> hints;
    std::string convert(const std::string& context, const std::string& keys) override {
        last = keys;
        return FakeBackend::convert(context, keys);
    }
    Hint hint() const override {
        auto it = hints.find(last);
        return it == hints.end() ? Hint::None : it->second;
    }
};

static void testKeymap() {
    auto t = keyToken(key('a'));
    CHECK(t && t->token == "a" && t->raw == "a");
    t = keyToken(key('a', true));
    CHECK(t && t->token == "<S>a" && t->raw == "A");
    t = keyToken(key(',', true));
    CHECK(t && t->token == "<，>" && t->raw == "，");
    t = keyToken(key('2', true));
    CHECK(t && t->token == "<S>2" && t->raw == "@");
    t = keyToken(key(' ', true));
    CHECK(t && t->token == " ");
    CHECK(!keyToken(key('\\')));  // no key token for backslash
    // position, not layout: the scan code wins over the virtual key
    KeyEvent e = key('a');
    e.vk = 'Q';  // AZERTY would report Q at this position
    CHECK(keyToken(e)->token == "a");
    // synthesized input without a scan code falls back to the virtual key (US)
    KeyEvent s;
    s.vk = 0xBC;  // VK_OEM_COMMA
    CHECK(keyToken(s)->token == ",");
    // numpad and extended keys are not typing keys
    KeyEvent num;
    num.vk = 0x61;  // VK_NUMPAD1
    num.scan = 0x4F;
    CHECK(!keyToken(num));
    KeyEvent slash = key('/');
    slash.extended = true;  // numpad divide
    CHECK(!keyToken(slash));
    CHECK(isToneKey(" ") && isToneKey("3") && isToneKey("7") && !isToneKey("5") && !isToneKey("<S>3"));
}

static void testTypingAndCommit() {
    FakeBackend b;
    Composer c(b);
    CHECK(c.classify(key(' ')) == Disposition::PassThrough);  // space with nothing typed
    CHECK(c.classify(special(vk::Back)) == Disposition::PassThrough);
    Effect fx = type(c, key('r'), "hello");
    CHECK(fx.updatePreedit && fx.preedit == "R");
    CHECK_EQ(b.calls.back().first, std::string("hello"));  // context read when the composition starts
    type(c, key('u'));
    fx = type(c, key('p'));
    CHECK(fx.preedit == "RUP");
    CHECK(c.classify(key(' ')) == Disposition::Eat);  // tone 1 while typing
    type(c, key(' '));
    CHECK_EQ(c.keys(), std::string("rup "));
    fx = type(c, special(vk::Back));
    CHECK(fx.updatePreedit && fx.preedit == "RUP");
    fx = type(c, special(vk::Return));
    CHECK(fx.commit && fx.commitText == "RUP" && !c.composing());
    CHECK_EQ(c.committedTail(), std::string("RUP"));
    // next composition: an application that gives no text gets what was committed; an empty field gets nothing
    type(c, key('a'));
    CHECK_EQ(b.calls.back().first, std::string("RUP"));
    fx = type(c, special(vk::Escape));
    CHECK(fx.cancel && !c.composing());
    type(c, key('a'), std::string());
    CHECK_EQ(b.calls.back().first, std::string());
    c.commit();
    // a NUL in the context would end it early in the C ABI: it is left out
    type(c, key('a'), std::string("ab\0cd", 5));
    CHECK_EQ(b.calls.back().first, std::string("abcd"));
}

static void testShortcutsCommitThenPass() {
    FakeBackend b;
    Composer c(b);
    KeyEvent ctrlC = key('c');
    ctrlC.ctrl = true;
    CHECK(c.classify(ctrlC) == Disposition::PassThrough);
    type(c, key('a'));
    CHECK(c.classify(ctrlC) == Disposition::CommitThenPass);
    CHECK(c.classify(special(vk::Left)) == Disposition::CommitThenPass);
    CHECK(c.classify(special(vk::Tab)) == Disposition::CommitThenPass);
    KeyEvent caps = key('b');
    caps.capsLock = true;
    CHECK(c.classify(caps) == Disposition::CommitThenPass);
    KeyEvent shiftAlone = special(vk::Shift);
    shiftAlone.scan = 0x2A;
    shiftAlone.shift = true;
    CHECK(c.classify(shiftAlone) == Disposition::PassThrough);  // Shift alone must not commit
    KeyEvent ctrlAlone = special(vk::LControl);
    ctrlAlone.ctrl = true;
    CHECK(c.classify(ctrlAlone) == Disposition::PassThrough);
    Effect fx = type(c, ctrlC);
    CHECK(fx.commit && fx.commitText == "A");
    CHECK(c.classify(caps) == Disposition::PassThrough);
}

static void testUnconvertedFallback() {
    struct Empty : FakeBackend {
        std::string convert(const std::string&, const std::string&) override { return ""; }
    } b;
    Composer c(b);
    type(c, key(',', true), std::string("中文"));  // (after Chinese: full-width punctuation)
    Effect fx = type(c, key('a', true));
    CHECK(fx.preedit == "，A");  // raw text when the engine has no model
    fx = c.commit();
    CHECK(fx.commitText == "，A");
}

static void testLimits() {
    // the engine asks for a commit before the next key (the open clause is near the model's output length): the
    // next typing key commits, and the new composition's context is the old context and the committed text
    HintBackend b;
    b.hints["ab"] = Hint::CommitBeforeNext;
    Composer c(b);
    type(c, key('a'), std::string("ctx"));
    type(c, key('b'));
    CHECK(c.classify(key(' ')) == Disposition::CommitThenPass);  // a space after the commit is the application's
    Effect fx = type(c, key('c'));
    CHECK(fx.commit && fx.commitText == "AB" && fx.updatePreedit && fx.preedit == "C" && c.keys() == "c");
    CHECK_EQ(b.calls.back().first, std::string("ctxAB"));
    // overflow: the press that did not fit is taken back, the rest committed, and the press typed again
    b.hints["cd"] = Hint::Overflow;
    fx = type(c, key('d'));
    CHECK(fx.commit && fx.commitText == "C" && fx.preedit == "D" && c.keys() == "d");
    CHECK_EQ(b.calls.back().first, std::string("ctxABC"));
    // no syllable count: 30 syllables stay in one composition while the engine does not ask
    HintBackend quiet;
    Composer q(quiet);
    for (int i = 0; i < 30; ++i) {
        CHECK(!type(q, key('a')).commit);
        CHECK(!type(q, key(' ')).commit);
    }
    CHECK_EQ(q.keys().size(), size_t(60));
    // engine key limit: <S> counts as two tokens
    FakeBackend small;
    small.limit = 6;
    Composer d(small);
    type(d, key('a'));
    type(d, key('b'));
    type(d, key('c'));
    fx = type(d, key('d', true));  // 3 tokens + 2 > 6? no: 3 + 2 = 5, fits
    CHECK(!fx.commit);
    fx = type(d, key('e'));  // 5 tokens + 2 > 6: commit first
    CHECK(fx.commit && fx.commitText == "ABC<S>D" && d.keys() == "e");
}

// A backend with the unit rule of syllables that end in a tone key (space or 3), else one press.
struct UnitBackend : HintBackend {
    size_t unitStart(const std::string& keys, const std::string&) override {
        if (keys.empty()) return std::string::npos;
        size_t i = keys.size() - 1;
        if (keys[i] != ' ' && keys[i] != '3') return i;
        while (i > 0 && keys[i - 1] != ' ' && keys[i - 1] != '3') --i;
        return i;
    }
};

static void testKeptAtCommit() {
    // near the length limit the last three characters' keys stay composing, after the committed text
    UnitBackend b;
    b.hints["ab3cd3ef3"] = Hint::CommitBeforeNext;
    Composer c(b);
    type(c, key('a'), std::string("ctx"));
    for (char k : std::string("b3cd3ef3")) type(c, key(k));
    Effect fx = type(c, key('g'));
    CHECK(fx.commit && fx.commitText == "AB3" && c.keys() == "cd3ef3g" && fx.preedit == "CD3EF3G");
    CHECK_EQ(b.calls.back().first, std::string("ctxAB3"));
    // a space then is a tone key of the kept keys, not the application's
    UnitBackend s;
    s.hints["ab3cd3"] = Hint::CommitBeforeNext;
    Composer d(s);
    for (char k : std::string("ab3cd3")) type(d, key(k));
    CHECK(d.classify(key(' ')) == Disposition::Eat);
    fx = type(d, key(' '));
    CHECK(fx.commit && fx.commitText == "AB3" && d.keys() == "cd3 ");
    // at the key limit an unfinished syllable's keys stay; a finished one commits whole
    UnitBackend small;
    small.limit = 4;
    Composer e(small);
    for (char k : std::string("a3c")) type(e, key(k));
    fx = type(e, key('d'));
    CHECK(fx.commit && fx.commitText == "A3" && e.keys() == "cd");
    Composer f(small);
    for (char k : std::string("ab3")) type(f, key(k));
    fx = type(f, key('d'));
    CHECK(fx.commit && fx.commitText == "AB3" && f.keys() == "d");
    // overflow gives back the last character's keys whole
    UnitBackend o;
    o.hints["p3q3"] = Hint::Overflow;
    Composer g(o);
    for (char k : std::string("p3q3")) type(g, key(k));
    CHECK_EQ(g.keys(), std::string("q3"));
    CHECK_EQ(g.committedTail(), std::string("P3"));
}

static void testCandidates() {
    FakeBackend b;
    Composer c(b);
    CHECK(c.classify(special(vk::Down)) == Disposition::PassThrough);
    type(c, key('a'));
    type(c, key('b'));
    Effect fx = type(c, special(vk::Down));
    CHECK(fx.candidatesChanged && c.candidatesOpen());
    // the conversion, two variants, then the keys as typed
    CHECK(c.candidates().size() == 4 && c.selected() == 0 && c.candidates()[3] == "ab");
    CHECK(c.classify(key('2')) == Disposition::Eat);
    type(c, special(vk::Down));
    CHECK(c.selected() == 1);
    type(c, special(vk::Up));
    type(c, special(vk::Up));
    CHECK(c.selected() == 3);  // wraps
    type(c, special(vk::Up));
    fx = type(c, special(vk::Return));
    CHECK(fx.updatePreedit && fx.preedit == "AB?" && !c.candidatesOpen());
    fx = type(c, special(vk::Return));
    CHECK(fx.commit && fx.commitText == "AB?");
    // digits pick from the page
    type(c, key('x'));
    type(c, special(vk::Down));
    fx = type(c, key('2'));
    CHECK(fx.preedit == "X!");
    // a digit past the list does nothing; Escape closes; Backspace closes without deleting a key
    type(c, special(vk::Down));
    fx = type(c, key('9'));
    CHECK(c.candidatesOpen() && !fx.updatePreedit);
    type(c, special(vk::Escape));
    CHECK(!c.candidatesOpen() && c.composing());
    type(c, special(vk::Down));
    type(c, special(vk::Back));
    CHECK(!c.candidatesOpen() && c.keys() == "x");
    // typing a key closes the window and continues the composition: the pick stays, the key follows it
    type(c, special(vk::Down));
    fx = type(c, key('y'));
    CHECK(!c.candidatesOpen() && fx.preedit == "X!Y");
    CHECK_EQ(b.calls.back().first, std::string("AB?X!"));  // converted after the pick
    // the list keeps the pick too
    type(c, special(vk::Down));
    CHECK(c.candidates().size() >= 3 && c.candidates()[0] == "X!Y" && c.candidates()[1] == "X!Y!");
    // mouse pick
    fx = c.pick(1);
    CHECK(fx.preedit == "X!Y!");
    // Backspace into the keys of a pick drops it
    type(c, key('z'));
    CHECK_EQ(c.preedit(), std::string("X!Y!Z"));
    type(c, special(vk::Back));
    type(c, special(vk::Back));
    CHECK_EQ(c.preedit(), std::string("X"));
    type(c, key('y'));
    // app terminated the composition: keep its text as context
    c.terminated();
    CHECK(!c.composing() && c.committedTail() == "AB?XY");
}

static KeyEvent caps(KeyEvent e) {
    e.capsLock = true;
    return e;
}

static KeyEvent repeated(KeyEvent e) {
    e.repeat = true;
    return e;
}

static void testCapsLockAndRepeat() {
    // Caps Lock on: a typing key commits and goes to the application; Esc, Return and Backspace still edit
    struct Units : FakeBackend {
        size_t unitStart(const std::string& keys, const std::string&) override { return keys.size() - 1; }
    } b;
    Composer c(b);
    type(c, key('a'));
    type(c, key('b'));
    CHECK(c.classify(caps(key('c'))) == Disposition::CommitThenPass);
    CHECK(c.classify(caps(special(vk::Back))) == Disposition::Eat);
    type(c, caps(special(vk::Back)));
    CHECK(c.keys() == "a");
    Effect fx = type(c, caps(special(vk::Escape)));
    CHECK(fx.cancel && !fx.commit && !c.composing());
    type(c, key('a'));
    CHECK(c.classify(caps(special(vk::Return))) == Disposition::Eat);
    fx = type(c, caps(special(vk::Return)));
    CHECK(fx.commit && fx.commitText == "A");
    // the list still takes its keys
    type(c, key('a'));
    type(c, special(vk::Down));
    fx = type(c, caps(key('2')));
    CHECK(fx.preedit == "A!");
    c.commit();
    // Backspace held down: after the composition is gone its repeats are eaten, a new press is the application's
    CHECK(c.classify(repeated(special(vk::Back))) == Disposition::PassThrough);
    type(c, key('a'));
    fx = type(c, special(vk::Back));
    CHECK(fx.cancel && !c.composing());
    CHECK(c.classify(repeated(special(vk::Back))) == Disposition::Eat);
    fx = type(c, repeated(special(vk::Back)));
    CHECK(!fx.commit && !fx.cancel && !fx.updatePreedit);
    CHECK(c.classify(special(vk::Back)) == Disposition::PassThrough);
    CHECK(c.classify(repeated(special(vk::Back))) == Disposition::PassThrough);
}

static void testListAfterPick() {
    // Left and Right move in the list like Up and Down; right after a pick Down lists what it was picked from
    FakeBackend b;
    Composer c(b);
    type(c, key('a'));
    type(c, key('b'));
    type(c, special(vk::Down));
    CHECK(c.classify(special(vk::Right)) == Disposition::Eat);
    type(c, special(vk::Right));
    type(c, special(vk::Right));
    type(c, special(vk::Left));
    CHECK(c.selected() == 1);
    Effect fx = type(c, special(vk::Return));
    CHECK(fx.preedit == "AB!");
    type(c, special(vk::Down));
    CHECK(c.candidates().size() == 4 && c.candidates()[1] == "AB!" && c.selected() == 1);
    fx = type(c, key('3'));
    CHECK(fx.preedit == "AB?");
    type(c, special(vk::Down));
    CHECK(c.candidates().size() == 4 && c.selected() == 2);
    // Home and End close the list and keep the composition
    type(c, special(vk::Home));
    CHECK(!c.candidatesOpen() && c.composing() && c.preedit() == "AB?");
    type(c, special(vk::Down));
    type(c, special(vk::End));
    CHECK(!c.candidatesOpen() && c.composing());
    // a key typed after the pick ends that: the list keeps the pick
    type(c, key('c'));
    type(c, special(vk::Down));
    CHECK(c.candidates()[0] == "AB?C" && c.selected() == 0);
}

static void testHalfWidth() {
    FakeBackend b;
    KeyEvent comma = key(',', true);
    // after English (or in a terminal) Shift punctuation is half-width; with nothing composed it is written at once
    Composer c(b);
    Effect fx = type(c, comma, std::string("see you"));
    CHECK(fx.commit && fx.commitText == "<" && !c.composing());
    // while composing English: what is composed is committed, then the application types the key
    fx = type(c, key('a'), std::string("hello"));
    CHECK(c.classify(key('1', true)) == Disposition::CommitThenPass);
    fx = type(c, key('1', true));
    CHECK(fx.commit && fx.commitText == "A" && !c.composing());
    // after Chinese, full-width: it composes
    fx = type(c, comma, std::string("你好"));
    CHECK(!fx.commit && fx.preedit == "<，>" && c.keys() == "<，>");
    c.commit();
    // typed Chinese in the composition counts too
    struct Zh : FakeBackend {
        std::string convert(const std::string&, const std::string& keys) override { return keys == "a" ? "我" : keys; }
    } zh;
    Composer z(zh);
    type(z, key('a'), std::string("hello "));
    fx = type(z, comma);
    CHECK_EQ(z.keys(), std::string("a<，>"));
    // a terminal: always half-width
    Options term;
    term.terminal = true;
    Composer t(b, term);
    fx = type(t, comma, std::string("你好"));
    CHECK(fx.commit && fx.commitText == "<");
    // full-width off: half-width everywhere
    Options off;
    off.fullWidthPunct = false;
    Composer o(b, off);
    fx = type(o, comma, std::string("你好"));
    CHECK(fx.commit && fx.commitText == "<");
    CHECK(englishBefore("abc") && englishBefore("line\nok 42") && englishBefore("中文abc") && englishBefore("中文\nabc"));
    CHECK(englishBefore("這是 func") && englishBefore("😀 are you ok") && englishBefore("iPhone 15 "));
    CHECK(!englishBefore("") && !englishBefore("...") && !englishBefore("你好\n") && !englishBefore("1"));
    CHECK(!englishBefore("你好 123") && !englishBefore("hello\n"));
    CHECK(englishBefore("café") && englishBefore("I said “ok”") && englishBefore("abc…") && englishBefore("Привет "));
    CHECK(!englishBefore("你好 “") && !englishBefore("12") && !englishBefore("中文 ×"));
    // brackets, code and times
    CHECK(halfWidthPunct('0', "hello (你好") && !halfWidthPunct('0', "hello （你好") && halfWidthPunct(']', "a 「b」 {c"));
    CHECK(halfWidthPunct('9', "func") && !halfWidthPunct('9', "hello ") && halfWidthPunct('[', "foo") &&
          !halfWidthPunct('[', "hi "));
    CHECK(halfWidthPunct(';', "12") && !halfWidthPunct('\'', "1") && halfWidthPunct('/', "are you ok") &&
          !halfWidthPunct('/', "你"));
    // an opening parenthesis after Chinese composes full-width, its closer after "（…" too
    fx = type(z, key('9', true));
    CHECK_EQ(z.keys(), std::string("a<，><（>"));
}

static void testBeamWithoutGreedy() {
    // the beam's list may lack the greedy row the composition shows: it is put first and selected
    struct Beam : FakeBackend {
        std::vector<std::string> candidates(const std::string&, const std::string&, size_t) override {
            return {"b1", "b2"};
        }
    } b;
    Composer c(b);
    type(c, key('a'));
    type(c, special(vk::Down));
    CHECK(c.candidates().size() == 4 && c.candidates()[0] == "A" && c.selected() == 0 && c.rawIndex() == 3);
    Effect fx = type(c, key('3'));
    CHECK(fx.preedit == "b2");
}

static void testRawLast() {
    FakeBackend b;
    Composer c(b);
    // the fake converts to upper case, so the keys as typed are not listed: they come last
    type(c, key('a'));
    type(c, key('b', true));
    type(c, special(vk::Down));
    CHECK(c.candidates().size() == 4 && c.candidates().back() == "aB" && c.rawIndex() == 3);
    Effect fx = type(c, key('4'));
    CHECK(fx.preedit == "aB" && c.rawIndex() == Composer::kNone);
    // keys the backend leaves as they are (English) are listed once, last, and highlighted as what is shown
    struct Same : FakeBackend {
        std::string convert(const std::string&, const std::string& keys) override { return keys; }
    } same;
    Composer d(same);
    type(d, key('h'));
    type(d, key('i'));
    type(d, special(vk::Down));
    CHECK(d.candidates().size() == 3 && d.rawIndex() == 2 && d.candidates()[2] == "hi" && d.selected() == 2);
    // a full list gives its last place to it
    struct Full : FakeBackend {
        std::vector<std::string> candidates(const std::string&, const std::string&, size_t n) override {
            std::vector<std::string> v;
            for (size_t i = 0; i < n; ++i) v.push_back("c" + std::to_string(i));
            v[0] = "X";
            return v;
        }
    } full;
    Composer e(full);
    type(e, key('x'));
    type(e, special(vk::Down));
    CHECK(e.candidates().size() == Composer::kMaxCandidates && e.candidates().back() == "x" &&
          e.rawIndex() == Composer::kMaxCandidates - 1);
}

static void testTabAndEscape() {
    FakeBackend b;
    Composer c(b);
    // nothing typed: Tab, Enter, Escape, Backspace and the arrows are the application's
    for (uint32_t v : {vk::Tab, vk::Return, vk::Escape, vk::Back, vk::Up, vk::Down, vk::Left, vk::Right, vk::Prior,
                       vk::Next, vk::Home, vk::End})
        CHECK(c.classify(special(v)) == Disposition::PassThrough);
    // typing without the window: Tab commits, then the application gets it
    type(c, key('a'));
    CHECK(c.classify(special(vk::Tab)) == Disposition::CommitThenPass);
    // with the window: Tab applies the highlighted candidate and keeps composing
    type(c, special(vk::Down));
    type(c, special(vk::Down));
    CHECK(c.classify(special(vk::Tab)) == Disposition::Eat);
    Effect fx = type(c, special(vk::Tab));
    CHECK(fx.preedit == "A!" && !c.candidatesOpen() && c.composing());
    // Escape closes the window and keeps the composition; a second Escape cancels it
    type(c, special(vk::Down));
    type(c, special(vk::Escape));
    CHECK(!c.candidatesOpen() && c.composing());
    fx = type(c, special(vk::Escape));
    CHECK(fx.cancel && !c.composing());
}

static void testBackspaceByUnit() {
    // the engine's rule is tested in Rust (crates/tsuzuri-engine/src/units.rs); here the composer takes back
    // whole key presses to the offset the backend gives
    struct Units : FakeBackend {
        size_t unitStart(const std::string& keys, const std::string&) override {
            return keys.size() >= 3 ? keys.size() - 3 : 0;  // "three bytes back"
        }
    } b;
    Composer c(b);
    for (char k : std::string("su3cl3")) type(c, key(k));
    Effect fx = type(c, special(vk::Back));
    CHECK(c.keys() == "su3" && fx.preedit == "SU3");
    // Backspace into a pick takes its last character and that character's keys; the rest of the pick stays
    for (char k : std::string("cl3")) type(c, key(k));
    type(c, special(vk::Down));
    c.pick(1);  // "SU3CL3!"
    fx = type(c, special(vk::Back));
    CHECK(c.keys() == "su3" && fx.preedit == "SU3CL3");
    for (char k : std::string("ji3")) type(c, key(k));
    CHECK_EQ(c.preedit(), std::string("SU3CL3JI3"));
    c.commit();
    // a shifted key is one press: "a<S>b" less three bytes stops at the press boundary before "<S>b"
    Composer d(b);
    type(d, key('a'));
    type(d, key('b', true));
    type(d, special(vk::Back));
    CHECK(d.keys() == "a");
    // off: one key press
    Composer e(b, Options{false});
    for (char k : std::string("su3cl3")) type(e, key(k));
    type(e, special(vk::Back));
    CHECK(e.keys() == "su3cl");
    // a backend without the rule: one key press
    FakeBackend plain;
    Composer f(plain);
    type(f, key('a'));
    type(f, key('b'));
    type(f, special(vk::Back));
    CHECK(f.keys() == "a");
}

static void testStrings() {
    CHECK(uiLanguageFromLangId(0x0404) == UiLanguage::TraditionalChinese);  // zh-TW
    CHECK(uiLanguageFromLangId(0x0C04) == UiLanguage::TraditionalChinese);  // zh-HK
    CHECK(uiLanguageFromLangId(0x0411) == UiLanguage::Japanese);
    CHECK(uiLanguageFromLangId(0x0409) == UiLanguage::English);
    CHECK(uiLanguageFromLangId(0x040C) == UiLanguage::English);  // French: English
    CHECK_EQ(std::string(rawTag(UiLanguage::TraditionalChinese)), std::string("原字"));
    CHECK_EQ(std::string(rawTag(UiLanguage::Japanese)), std::string("原文"));
    CHECK_EQ(std::string(rawTag(UiLanguage::English)), std::string("as typed"));
}

static void testUtf8() {
    CHECK_EQ(utf8Suffix("今天天氣很好", 2), std::string("很好"));
    CHECK_EQ(utf8Suffix("ab", 5), std::string("ab"));
    CHECK_EQ(utf8Length("今a天"), size_t(3));
}

static void testLayout() {
    auto measure = [](const std::string& s, FontRole role) {
        float em = role == FontRole::Candidate ? 19.0f : 12.5f;
        return static_cast<float>(utf8Length(s)) * em;
    };
    Theme t = Theme::light(rgb(0x0067C0));
    auto L = layoutCandidates({"今天天氣很好", "今天天氣好", "金天"}, 1, 0, 1, t, measure);
    CHECK(L.rects.size() == 2);  // card and the highlight
    CHECK(L.texts.size() == 6);  // number + text per row, no footer on a single page
    CHECK(L.width > L.card.w && L.height > L.card.h);
    CHECK(L.rects[1].box.y > L.rects[0].box.y);  // second row highlighted
    auto P = layoutCandidates({"a", "b"}, 0, 1, 3, t, measure);
    CHECK(P.texts.back().text == "2 / 3");
    CHECK(P.card.w >= CandidateMetrics{}.minCardWidth);
    // the raw entry's tag: an outline and a label after its text, and a card wide enough for both
    auto R = layoutCandidates({"今天", "rup wu0"}, 0, 0, 1, t, measure, {}, 1, "原字");
    CHECK(R.rects.size() == 3 && R.rects[2].strokeWidth > 0);
    CHECK(R.texts.size() == 5 && R.texts[4].text == "原字" && R.texts[4].role == FontRole::Tag);
    CHECK(R.texts[4].box.x > R.texts[3].box.x && R.rects[2].box.x + R.rects[2].box.w <= R.card.x + R.card.w);
    auto N = layoutCandidates({"今天", "rup wu0"}, 0, 0, 1, t, measure);
    CHECK(R.card.w > N.card.w);
}

int main() {
    testKeymap();
    testTypingAndCommit();
    testShortcutsCommitThenPass();
    testUnconvertedFallback();
    testLimits();
    testKeptAtCommit();
    testCandidates();
    testListAfterPick();
    testCapsLockAndRepeat();
    testHalfWidth();
    testBeamWithoutGreedy();
    testRawLast();
    testTabAndEscape();
    testBackspaceByUnit();
    testStrings();
    testUtf8();
    testLayout();
    if (failures) {
        std::fprintf(stderr, "%d check(s) failed\n", failures);
        return 1;
    }
    std::puts("composer_test: all checks passed");
    return 0;
}
