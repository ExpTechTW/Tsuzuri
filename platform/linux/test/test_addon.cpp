// End to end: fcitx5 loads the addon (with its test frontend and test UI), keys go in, commits come out.
// Needs the packed model (argv[1]); exit 77 (skip) without it.

#include <unistd.h>

#include <cstdio>
#include <cstdlib>
#include <string>

#include <fcitx-utils/eventdispatcher.h>
#include <fcitx-utils/key.h>
#include <fcitx-utils/log.h>
#include <fcitx-utils/testing.h>
#include <fcitx-config/rawconfig.h>
#include <fcitx/addonmanager.h>
#include <fcitx/inputcontextmanager.h>
#include <fcitx/inputmethodgroup.h>
#include <fcitx/inputmethodmanager.h>
#include <fcitx/inputpanel.h>
#include <fcitx/instance.h>

#include "testfrontend_public.h"

using namespace fcitx;

namespace {

void type(AddonInstance *frontend, ICUUID uuid, const std::string &keys) {
    for (char c : keys) {
        std::string name = c == ' ' ? "space" : std::string(1, c);
        frontend->call<ITestFrontend::keyEvent>(uuid, Key(name), false);
        frontend->call<ITestFrontend::keyEvent>(uuid, Key(name), true);
    }
}

void press(AddonInstance *frontend, ICUUID uuid, const char *key) {
    frontend->call<ITestFrontend::keyEvent>(uuid, Key(key), false);
    frontend->call<ITestFrontend::keyEvent>(uuid, Key(key), true);
}

void scheduleEvent(EventDispatcher *dispatcher, Instance *instance) {
    dispatcher->schedule([instance]() {
        auto *addon = instance->addonManager().addon("tsuzuri", true);
        FCITX_ASSERT(addon);
        auto group = instance->inputMethodManager().currentGroup();
        group.inputMethodList().clear();
        group.inputMethodList().push_back(InputMethodGroupItem("keyboard-us"));
        group.inputMethodList().push_back(InputMethodGroupItem("tsuzuri"));
        group.setDefaultInputMethod("");
        instance->inputMethodManager().setGroup(group);

        auto *frontend = instance->addonManager().addon("testfrontend");
        auto uuid = frontend->call<ITestFrontend::createInputContext>("testapp");
        auto *ic = instance->inputContextManager().findByUUID(uuid);
        FCITX_ASSERT(frontend->call<ITestFrontend::sendKeyEvent>(uuid, Key("Control+space"), false));
        FCITX_ASSERT(instance->inputMethod(ic) == "tsuzuri");

        // a zhuyin row, committed with Return
        frontend->call<ITestFrontend::pushCommitExpectation>("今天天氣很好");
        type(frontend, uuid, "rup wu0 wu0 fu4cp3cl3");
        press(frontend, uuid, "Return");

        // Escape drops what is typed (nothing is committed)
        type(frontend, uuid, "abc");
        press(frontend, uuid, "Escape");
        FCITX_ASSERT(ic->inputPanel().clientPreedit().toString().empty() &&
                     ic->inputPanel().preedit().toString().empty());

        // candidates: Down opens the list, 1 picks the first, Return commits it
        type(frontend, uuid, "watashiha");
        press(frontend, uuid, "Down");
        auto list = ic->inputPanel().candidateList();
        FCITX_ASSERT(list && list->size() >= 2);
        FCITX_ASSERT(list->candidate(0).text().toString() == "わたしは");
        // the keys as typed, last (fcitx5 before 5.1.9 shows the "as typed" tag in the text)
        FCITX_ASSERT(list->candidate(list->size() - 1).text().toString().rfind("watashiha", 0) == 0);
        press(frontend, uuid, "1");
        FCITX_ASSERT(!ic->inputPanel().candidateList());
        frontend->call<ITestFrontend::pushCommitExpectation>("わたしは");
        press(frontend, uuid, "Return");

        // the last candidate is the keys as typed
        type(frontend, uuid, "watashiha");
        press(frontend, uuid, "Down");
        list = ic->inputPanel().candidateList();
        FCITX_ASSERT(list);
        std::string last = std::to_string(list->size());
        press(frontend, uuid, last.c_str());
        frontend->call<ITestFrontend::pushCommitExpectation>("watashiha");
        press(frontend, uuid, "Return");

        // settings reach the session: two candidates (the best and the keys as typed)
        RawConfig raw;
        addon->getConfig()->save(raw);
        FCITX_ASSERT(raw.valueByPath("Candidates") && *raw.valueByPath("Candidates") == "5");
        FCITX_ASSERT(raw.valueByPath("FullWidthPunctuation") && raw.valueByPath("UseContext") &&
                     raw.valueByPath("ContextChars"));
        raw.setValueByPath("Candidates", "2");
        addon->setConfig(raw);
        type(frontend, uuid, "watashiha");
        press(frontend, uuid, "Down");
        FCITX_ASSERT(ic->inputPanel().candidateList() && ic->inputPanel().candidateList()->size() == 2);
        press(frontend, uuid, "Escape");
        press(frontend, uuid, "Escape");

        // space with nothing typed is not taken
        FCITX_ASSERT(!frontend->call<ITestFrontend::sendKeyEvent>(uuid, Key("space"), false));
        // switching away commits what is typed
        type(frontend, uuid, "rup");
        frontend->call<ITestFrontend::pushCommitExpectation>(ic->inputPanel().clientPreedit().toString().empty()
                                                               ? ic->inputPanel().preedit().toString()
                                                               : ic->inputPanel().clientPreedit().toString());
        FCITX_ASSERT(frontend->call<ITestFrontend::sendKeyEvent>(uuid, Key("Control+space"), false));
        FCITX_ASSERT(instance->inputMethod(ic) == "keyboard-us");

        std::printf("test_addon: ok\n");
        instance->exit();
    });
}

} // namespace

int main(int argc, char **argv) {
    const char *model = argc > 1 ? argv[1] : "";
    if (access(model, R_OK) != 0) {
        std::printf("test_addon: skipped, no model at '%s'\n", model);
        return 77;
    }
    setenv("TSUZURI_MODEL", model, 1);
    setupTestingEnvironment(TESTING_BINARY_DIR, {TESTING_ADDON_DIR}, {TESTING_DATA_DIR});
    char arg0[] = "test_addon";
    char arg1[] = "--disable=all";
    char arg2[] = "--enable=testim,testfrontend,testui,tsuzuri";
    char *args[] = {arg0, arg1, arg2};
    Instance instance(FCITX_ARRAY_SIZE(args), args);
    instance.addonManager().registerDefaultLoader(nullptr);
    EventDispatcher dispatcher;
    dispatcher.attach(&instance.eventLoop());
    scheduleEvent(&dispatcher, &instance);
    return instance.exec();
}
