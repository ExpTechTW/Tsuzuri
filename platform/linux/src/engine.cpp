// The fcitx5 addon: fcitx5 key events and the input panel adapted to tsuzuri::Session (session.h), which holds
// the behaviour. The conversion runs in the Rust engine, linked statically (libtsuzuri_ffi.a). Interface strings
// are English here and translated through the gettext domain fcitx5-tsuzuri (po/zh_TW.po, po/ja.po).

#define FCITX_GETTEXT_DOMAIN "fcitx5-tsuzuri"

#include <unistd.h>

#include <cstdlib>
#include <memory>
#include <optional>
#include <string>
#include <vector>

#include <fcitx-config/configuration.h>
#include <fcitx-config/iniparser.h>
#include <fcitx-config/option.h>
#include <fcitx-utils/capabilityflags.h>
#include <fcitx-utils/i18n.h>
#include <fcitx-utils/key.h>
#include <fcitx-utils/keysym.h>
#include <fcitx-utils/log.h>
#include <fcitx/addonfactory.h>
#include <fcitx/addoninstance.h>
#include <fcitx/addonmanager.h>
#include <fcitx/candidatelist.h>
#include <fcitx/event.h>
#include <fcitx/inputcontext.h>
#include <fcitx/inputcontextmanager.h>
#include <fcitx/inputcontextproperty.h>
#include <fcitx/inputmethodengine.h>
#include <fcitx/inputpanel.h>
#include <fcitx/instance.h>
#include <fcitx/text.h>
#include <fcitx/userinterface.h>

#include "ffi_converter.h"
#include "keymap.h"
#include "session.h"

#ifndef TSUZURI_DATADIR
#define TSUZURI_DATADIR "/usr/share/tsuzuri"
#endif
#ifndef TSUZURI_LOCALEDIR
#define TSUZURI_LOCALEDIR "/usr/share/locale"
#endif

namespace {

FCITX_CONFIGURATION(
    TsuzuriConfig,
    fcitx::Option<int, fcitx::IntConstrain> candidates{this, "Candidates", _("Candidates"), 5, fcitx::IntConstrain(1, 9)};
    fcitx::Option<bool> backspaceByUnit{this, "BackspaceByUnit", _("Backspace deletes a whole character"), true};
    fcitx::Option<bool> fullWidthPunct{this, "FullWidthPunctuation",
                                       _("Full-width punctuation with Shift (，。？：、！「」（）)"), true};
    fcitx::Option<bool> useContext{this, "UseContext", _("Use the text before the cursor"), true};
    fcitx::Option<int, fcitx::IntConstrain> contextChars{this, "ContextChars", _("Characters of context"), 32,
                                                         fcitx::IntConstrain(1, 64)};);

constexpr char kConfPath[] = "conf/tsuzuri.conf";

/// Model file: $TSUZURI_MODEL, then $XDG_DATA_HOME/tsuzuri/model.tsz (~/.local/share), then the install directory.
std::string findModel() {
    std::vector<std::string> paths;
    if (const char *env = std::getenv("TSUZURI_MODEL"); env && *env) {
        paths.emplace_back(env);
    }
    if (const char *xdg = std::getenv("XDG_DATA_HOME"); xdg && *xdg) {
        paths.push_back(std::string(xdg) + "/tsuzuri/model.tsz");
    } else if (const char *home = std::getenv("HOME"); home && *home) {
        paths.push_back(std::string(home) + "/.local/share/tsuzuri/model.tsz");
    }
    paths.emplace_back(TSUZURI_DATADIR "/model.tsz");
    for (const auto &p : paths) {
        if (access(p.c_str(), R_OK) == 0) {
            return p;
        }
    }
    return {};
}

tsuzuri::KeyInput toInput(const fcitx::Key &key) {
    using K = tsuzuri::KeyInput::Kind;
    tsuzuri::KeyInput in;
    const auto states = key.states();
    in.shift = states.test(fcitx::KeyState::Shift);
    in.ctrl = states.test(fcitx::KeyState::Ctrl);
    in.alt = states.test(fcitx::KeyState::Alt);
    in.super = states.test(fcitx::KeyState::Super) || states.test(fcitx::KeyState::Super2) ||
               states.test(fcitx::KeyState::Hyper) || states.test(fcitx::KeyState::Meta);
    in.capsLock = states.test(fcitx::KeyState::CapsLock);
    in.repeat = states.test(fcitx::KeyState::Repeat);
    if (key.isModifier()) {
        in.kind = K::Modifier;
        return in;
    }
    switch (key.sym()) {
    case FcitxKey_BackSpace:
        in.kind = K::Backspace;
        return in;
    case FcitxKey_Return:
    case FcitxKey_KP_Enter:
        in.kind = K::Enter;
        return in;
    case FcitxKey_Escape:
        in.kind = K::Escape;
        return in;
    case FcitxKey_Tab:
    case FcitxKey_ISO_Left_Tab:
        in.kind = K::Tab;
        return in;
    case FcitxKey_Up:
        in.kind = K::Up;
        return in;
    case FcitxKey_Down:
        in.kind = K::Down;
        return in;
    case FcitxKey_Left:
        in.kind = K::Left;
        return in;
    case FcitxKey_Right:
        in.kind = K::Right;
        return in;
    case FcitxKey_Home:
    case FcitxKey_KP_Home:
        in.kind = K::Home;
        return in;
    case FcitxKey_End:
    case FcitxKey_KP_End:
        in.kind = K::End;
        return in;
    case FcitxKey_Page_Up:
        in.kind = K::PageUp;
        return in;
    case FcitxKey_Page_Down:
        in.kind = K::PageDown;
        return in;
    default:
        break;
    }
    if (key.code() > 0) {
        // by position: the keypad and keys outside the table are not typed into the model
        if (auto base = tsuzuri::baseForKeycode(static_cast<uint32_t>(key.code()))) {
            in.kind = K::Char;
            in.base = *base;
        }
        return in;
    }
    if (auto base = tsuzuri::baseForKeysym(static_cast<uint32_t>(key.sym()))) {
        in.kind = K::Char;
        in.base = base->first;
        in.shift = in.shift || base->second;
    }
    return in;
}

class TsuzuriEngine;

class TsuzuriState final : public fcitx::InputContextProperty, public tsuzuri::Client {
public:
    TsuzuriState(TsuzuriEngine *engine, fcitx::InputContext *ic);

    tsuzuri::Session &session() { return session_; }
    void pickFromList(size_t index) { session_.pick(index, *this); }

    void commit(const std::string &text) override { ic_->commitString(text); }
    void setPreedit(const std::string &text) override;
    void setCandidates(const std::vector<std::string> &candidates, int cursor) override;
    std::optional<std::string> textBeforeCursor() override;

private:
    fcitx::InputContext *ic_;
    tsuzuri::Session session_;
};

class Candidate final : public fcitx::CandidateWord {
public:
    /// `tag` marks the unconverted entry ("as typed"). fcitx5 5.1.9 and later show it as the candidate's comment
    /// in the panel's lighter style; older ones (Ubuntu 24.04 has 5.1.7) get it appended to the displayed text.
    /// Picking goes by index, so the tag is never committed.
    Candidate(TsuzuriState *state, const std::string &text, size_t index, const std::string &tag = {})
        : fcitx::CandidateWord(fcitx::Text(text)), state_(state), index_(index) {
        if (tag.empty()) {
            return;
        }
#ifdef TSUZURI_HAVE_CANDIDATE_COMMENT
        setComment(fcitx::Text(tag));
#else
        fcitx::Text shown(text);
        shown.append(" " + tag);
        setText(std::move(shown));
#endif
    }
    // The pick replaces the input panel (and this list): nothing is read after the call.
    void select(fcitx::InputContext *) const override { state_->pickFromList(index_); }

private:
    TsuzuriState *state_;
    size_t index_;
};

class TsuzuriEngine final : public fcitx::InputMethodEngineV2 {
public:
    explicit TsuzuriEngine(fcitx::Instance *instance);

    void keyEvent(const fcitx::InputMethodEntry &entry, fcitx::KeyEvent &event) override;
    void reset(const fcitx::InputMethodEntry &entry, fcitx::InputContextEvent &event) override;
    void deactivate(const fcitx::InputMethodEntry &entry, fcitx::InputContextEvent &event) override;

    const fcitx::Configuration *getConfig() const override { return &config_; }
    void setConfig(const fcitx::RawConfig &raw) override {
        config_.load(raw, true);
        fcitx::safeSaveAsIni(config_, kConfPath);
        apply();
    }
    void reloadConfig() override {
        fcitx::readAsIni(config_, kConfPath);
        apply();
    }

    tsuzuri::Converter *converter() const { return converter_.get(); }
    const tsuzuri::Options *options() const { return &options_; }

private:
    void apply();
    void commitComposition(fcitx::InputContextEvent &event);

    fcitx::Instance *instance_;
    TsuzuriConfig config_;
    tsuzuri::Options options_;
    std::unique_ptr<tsuzuri::FfiConverter> converter_;
    // after converter_: the states (and their sessions) go first
    fcitx::FactoryFor<TsuzuriState> factory_{
        [this](fcitx::InputContext &ic) { return new TsuzuriState(this, &ic); }};
};

TsuzuriState::TsuzuriState(TsuzuriEngine *engine, fcitx::InputContext *ic)
    : ic_(ic), session_(engine->converter(), engine->options()) {}

void TsuzuriState::setPreedit(const std::string &text) {
    auto &panel = ic_->inputPanel();
    fcitx::Text preedit;
    if (!text.empty()) {
        preedit.append(text, fcitx::TextFormatFlag::Underline);
        preedit.setCursor(static_cast<int>(text.size()));
    }
    if (ic_->capabilityFlags().test(fcitx::CapabilityFlag::Preedit)) {
        panel.setClientPreedit(preedit);
        panel.setPreedit(fcitx::Text());
    } else {
        panel.setPreedit(preedit);
        panel.setClientPreedit(fcitx::Text());
    }
    ic_->updatePreedit();
    ic_->updateUserInterface(fcitx::UserInterfaceComponent::InputPanel);
}

void TsuzuriState::setCandidates(const std::vector<std::string> &candidates, int cursor) {
    auto &panel = ic_->inputPanel();
    if (candidates.empty()) {
        panel.setCandidateList(nullptr);
    } else {
        auto list = std::make_unique<fcitx::CommonCandidateList>();
        list->setPageSize(static_cast<int>(candidates.size())); // the session keeps every candidate on one page
        list->setSelectionKey(fcitx::Key::keyListFromString("1 2 3 4 5 6 7 8 9"));
        list->setCursorIncludeUnselected(false);
        for (size_t i = 0; i < candidates.size(); ++i) {
            list->append<Candidate>(this, candidates[i], i, i == session_.rawIndex() ? _("as typed") : std::string());
        }
        list->setGlobalCursorIndex(cursor);
        panel.setCandidateList(std::move(list));
    }
    ic_->updateUserInterface(fcitx::UserInterfaceComponent::InputPanel);
}

std::optional<std::string> TsuzuriState::textBeforeCursor() {
    if (!ic_->capabilityFlags().test(fcitx::CapabilityFlag::SurroundingText)) {
        return std::nullopt;
    }
    const auto &st = ic_->surroundingText();
    if (!st.isValid()) {
        return std::nullopt;
    }
    return tsuzuri::firstChars(st.text(), st.cursor());
}

TsuzuriEngine::TsuzuriEngine(fcitx::Instance *instance) : instance_(instance) {
    reloadConfig();
    if (auto path = findModel(); path.empty()) {
        FCITX_ERROR() << "Tsuzuri: no model.tsz ($TSUZURI_MODEL, $XDG_DATA_HOME/tsuzuri, " TSUZURI_DATADIR
                         "); keys pass through";
    } else {
        converter_ = std::make_unique<tsuzuri::FfiConverter>(path);
        if (converter_->ok()) {
            FCITX_INFO() << "Tsuzuri: model " << path;
        } else {
            FCITX_ERROR() << "Tsuzuri: cannot read the model " << path << "; keys pass through";
            converter_.reset();
        }
    }
    instance_->inputContextManager().registerProperty("tsuzuriState", &factory_);
}

void TsuzuriEngine::apply() {
    options_.candidates = static_cast<size_t>(*config_.candidates);
    options_.backspaceByUnit = *config_.backspaceByUnit;
    options_.fullWidthPunct = *config_.fullWidthPunct;
    options_.useContext = *config_.useContext;
    options_.contextChars = static_cast<size_t>(*config_.contextChars);
}

void TsuzuriEngine::keyEvent(const fcitx::InputMethodEntry &, fcitx::KeyEvent &event) {
    if (event.isRelease() || !converter_) {
        return;
    }
    auto *state = event.inputContext()->propertyFor(&factory_);
    if (state->session().key(toInput(event.key()), *state)) {
        event.filterAndAccept();
    }
}

void TsuzuriEngine::commitComposition(fcitx::InputContextEvent &event) {
    auto *ic = event.inputContext();
    auto *state = ic->propertyFor(&factory_);
    state->session().commit(*state);
    ic->inputPanel().reset();
    ic->updatePreedit();
    ic->updateUserInterface(fcitx::UserInterfaceComponent::InputPanel);
}

// Focus changes and client resets keep what was typed (as the macOS prototype does). A client that commits its
// preedit itself when it loses focus (ClientUnfocusCommit) would get it twice: there the state is only dropped.
void TsuzuriEngine::reset(const fcitx::InputMethodEntry &, fcitx::InputContextEvent &event) {
    auto *ic = event.inputContext();
    if (event.type() == fcitx::EventType::InputContextFocusOut &&
        ic->capabilityFlags().test(fcitx::CapabilityFlag::ClientUnfocusCommit)) {
        ic->propertyFor(&factory_)->session().drop();
        ic->inputPanel().reset();
        ic->updateUserInterface(fcitx::UserInterfaceComponent::InputPanel);
        return;
    }
    commitComposition(event);
}

void TsuzuriEngine::deactivate(const fcitx::InputMethodEntry &, fcitx::InputContextEvent &event) {
    commitComposition(event);
}

class TsuzuriEngineFactory final : public fcitx::AddonFactory {
    fcitx::AddonInstance *create(fcitx::AddonManager *manager) override {
        fcitx::registerDomain("fcitx5-tsuzuri", TSUZURI_LOCALEDIR);
        return new TsuzuriEngine(manager->instance());
    }
};

} // namespace

FCITX_ADDON_FACTORY(TsuzuriEngineFactory);
