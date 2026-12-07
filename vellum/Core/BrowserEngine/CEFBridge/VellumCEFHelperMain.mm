#include <functional>
#include <string>
#include <unordered_map>
#include <vector>

#include "include/cef_app.h"
#include "include/cef_browser.h"
#include "include/cef_frame.h"
#include "include/cef_process_message.h"
#include "include/cef_render_process_handler.h"
#include "include/cef_v8.h"
#include "include/wrapper/cef_library_loader.h"

namespace {

struct UserScriptSpec {
    std::string name;
    std::string source;
    bool atDocumentStart;
    bool forMainFrameOnly;
};

struct BrowserScriptBundle {
    std::vector<UserScriptSpec> docStart;
    std::vector<UserScriptSpec> docEnd;
};

BrowserScriptBundle ParseScriptBundle(CefRefPtr<CefDictionaryValue> dict) {
    BrowserScriptBundle bundle;
    if (!dict || !dict->HasKey("scripts")) {
        return bundle;
    }
    CefRefPtr<CefListValue> list = dict->GetList("scripts");
    if (!list) {
        return bundle;
    }
    const size_t count = list->GetSize();
    for (size_t i = 0; i < count; ++i) {
        CefRefPtr<CefDictionaryValue> entry = list->GetDictionary(i);
        if (!entry) continue;
        UserScriptSpec spec;
        spec.name = entry->GetString("name").ToString();
        spec.source = entry->GetString("source").ToString();
        spec.atDocumentStart = entry->GetBool("atDocumentStart");
        spec.forMainFrameOnly = entry->GetBool("forMainFrameOnly");
        if (spec.source.empty()) continue;
        if (spec.atDocumentStart) {
            bundle.docStart.push_back(std::move(spec));
        } else {
            bundle.docEnd.push_back(std::move(spec));
        }
    }
    return bundle;
}

class VellumBridgeV8Handler : public CefV8Handler {
public:
    using DocEndRunner = std::function<void(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame>)>;

    explicit VellumBridgeV8Handler(DocEndRunner docEndRunner)
        : doc_end_runner_(std::move(docEndRunner)) {}

    bool Execute(const CefString &name,
                 CefRefPtr<CefV8Value> object,
                 const CefV8ValueList &arguments,
                 CefRefPtr<CefV8Value> &retval,
                 CefString &exception) override {
        CefRefPtr<CefV8Context> ctx = CefV8Context::GetCurrentContext();
        if (!ctx) return false;
        CefRefPtr<CefBrowser> browser = ctx->GetBrowser();
        CefRefPtr<CefFrame> frame = ctx->GetFrame();
        if (!browser || !frame || !frame->IsValid()) return false;

        const std::string fnName = name.ToString();
        if (fnName == "__vellumNativePost") {
            if (arguments.size() < 1 || !arguments[0]->IsString()) {
                return true;
            }
            CefRefPtr<CefProcessMessage> msg = CefProcessMessage::Create("vellum.bridgePost");
            CefRefPtr<CefListValue> args = msg->GetArgumentList();
            args->SetString(0, arguments[0]->GetStringValue());
            args->SetString(1, frame->GetIdentifier());
            args->SetString(2, frame->GetURL());
            frame->SendProcessMessage(PID_BROWSER, msg);
            return true;
        }

        if (fnName == "__vellumNotifyDOMReady") {
            if (doc_end_runner_) {
                doc_end_runner_(browser, frame);
            }
            if (frame->IsMain()) {
                CefRefPtr<CefProcessMessage> msg = CefProcessMessage::Create("vellum.domReady");
                CefRefPtr<CefListValue> args = msg->GetArgumentList();
                args->SetString(0, frame->GetURL());
                frame->SendProcessMessage(PID_BROWSER, msg);
            }
            return true;
        }

        return false;
    }

private:
    DocEndRunner doc_end_runner_;
    IMPLEMENT_REFCOUNTING(VellumBridgeV8Handler);
};

class VellumRenderApp : public CefApp, public CefRenderProcessHandler {
public:
    VellumRenderApp() {
        v8_handler_ = new VellumBridgeV8Handler([this](CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame) {
            RunDocEndScripts(browser, frame);
        });
    }

    CefRefPtr<CefRenderProcessHandler> GetRenderProcessHandler() override {
        return this;
    }

    void OnBrowserCreated(CefRefPtr<CefBrowser> browser,
                          CefRefPtr<CefDictionaryValue> extra_info) override {
        if (!browser) return;
        const int browserID = browser->GetIdentifier();
        BrowserScriptEntry entry;
        entry.browser = browser.get();
        if (extra_info) {
            entry.bundle = ParseScriptBundle(extra_info);
        }
        scripts_by_browser_[browserID] = std::move(entry);
    }

    void OnBrowserDestroyed(CefRefPtr<CefBrowser> browser) override {
        if (!browser) return;
        // During cross-origin navigation, CEF calls OnBrowserCreated(newBrowser) BEFORE
        // OnBrowserDestroyed(oldBrowser) with the same identifier. Only erase if this entry
        // still belongs to the destroyed CefBrowser instance.
        auto it = scripts_by_browser_.find(browser->GetIdentifier());
        if (it != scripts_by_browser_.end() && it->second.browser == browser.get()) {
            scripts_by_browser_.erase(it);
        }
    }

    void OnContextCreated(CefRefPtr<CefBrowser> browser,
                          CefRefPtr<CefFrame> frame,
                          CefRefPtr<CefV8Context> context) override {
        if (!browser || !frame || !frame->IsValid() || !context) return;

        // Do not inject browser scripts or bridge globals into extension or DevTools contexts.
        const std::string frameURL = frame->GetURL().ToString();
        if (frameURL.rfind("chrome-extension://", 0) == 0 ||
            frameURL.rfind("devtools://", 0) == 0 ||
            frameURL.rfind("chrome://", 0) == 0) {
            return;
        }

        CefRefPtr<CefV8Value> global = context->GetGlobal();
        if (!global) return;

        // 1. Install non-enumerable native bridge function (avoids Object.keys(window) detection)
        CefRefPtr<CefV8Value> postFn = CefV8Value::CreateFunction("__vellumNativePost", v8_handler_);
        global->SetValue(
            "__vellumNativePost",
            postFn,
            static_cast<CefV8Value::PropertyAttribute>(V8_PROPERTY_ATTRIBUTE_DONTENUM | V8_PROPERTY_ATTRIBUTE_READONLY)
        );

        if (frame->IsMain()) {
            CefRefPtr<CefV8Value> domReadyFn = CefV8Value::CreateFunction("__vellumNotifyDOMReady", v8_handler_);
            global->SetValue(
                "__vellumNotifyDOMReady",
                domReadyFn,
                static_cast<CefV8Value::PropertyAttribute>(V8_PROPERTY_ATTRIBUTE_DONTENUM | V8_PROPERTY_ATTRIBUTE_READONLY)
            );
        }

        // 2. Synchronously execute atDocumentStart user scripts before any page script runs
        auto it = scripts_by_browser_.find(browser->GetIdentifier());
        if (it != scripts_by_browser_.end()) {
            const bool isMain = frame->IsMain();
            for (const auto &spec : it->second.bundle.docStart) {
                if (spec.forMainFrameOnly && !isMain) continue;
                frame->ExecuteJavaScript(spec.source, "", 0);
            }
        }

        // 3. Hook DOMContentLoaded on the main frame to execute atDocumentEnd scripts & notify Browser process
        if (frame->IsMain()) {
            static const char kDomReadyBootstrap[] =
                "(function(){"
                "if(window.__vellumDomReadyHooked)return;"
                "try{Object.defineProperty(window,'__vellumDomReadyHooked',{value:true,enumerable:false,configurable:true});}catch(_){}"
                "var fired=false;"
                "var fire=function(){"
                "  if(fired)return;"
                "  if(location.href==='about:blank'&&(!document.body||!document.body.childNodes.length))return;"
                "  fired=true;"
                "  try{window.__vellumNotifyDOMReady&&window.__vellumNotifyDOMReady();}catch(_){}"
                "};"
                "if(document.readyState==='interactive'||document.readyState==='complete'){"
                "  queueMicrotask(fire);"
                "}else{"
                "  document.addEventListener('DOMContentLoaded',fire,{once:true});"
                "}"
                "})();";
            frame->ExecuteJavaScript(kDomReadyBootstrap, "", 0);
        }
    }

    bool OnProcessMessageReceived(CefRefPtr<CefBrowser> browser,
                                  CefRefPtr<CefFrame> frame,
                                  CefProcessId source_process,
                                  CefRefPtr<CefProcessMessage> message) override {
        if (!browser || !message) return false;
        const std::string name = message->GetName().ToString();
        if (name == "vellum.updateScripts") {
            CefRefPtr<CefListValue> args = message->GetArgumentList();
            if (args && args->GetSize() >= 1) {
                CefRefPtr<CefDictionaryValue> dict = args->GetDictionary(0);
                if (dict) {
                    BrowserScriptEntry entry;
                    entry.browser = browser.get();
                    entry.bundle = ParseScriptBundle(dict);
                    scripts_by_browser_[browser->GetIdentifier()] = std::move(entry);
                }
            }
            return true;
        }
        if (name == "vellum.evalInFrame") {
            CefRefPtr<CefListValue> args = message->GetArgumentList();
            if (args && args->GetSize() >= 2) {
                CefString targetFrameID = args->GetString(0);
                CefString script = args->GetString(1);
                CefRefPtr<CefFrame> targetFrame = targetFrameID.empty()
                    ? browser->GetMainFrame()
                    : browser->GetFrameByIdentifier(targetFrameID);
                // Never fall back to GetMainFrame() when an explicit subframe ID is gone;
                // doing so could inject a subframe payload into a different-origin main frame.
                if (targetFrame && targetFrame->IsValid() && !script.empty()) {
                    targetFrame->ExecuteJavaScript(script, "", 0);
                }
            }
            return true;
        }
        return false;
    }

private:
    struct BrowserScriptEntry {
        CefBrowser *browser = nullptr;
        BrowserScriptBundle bundle;
    };

    void RunDocEndScripts(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame) {
        if (!browser || !frame || !frame->IsValid()) return;
        auto it = scripts_by_browser_.find(browser->GetIdentifier());
        if (it == scripts_by_browser_.end()) return;
        const bool isMain = frame->IsMain();
        for (const auto &spec : it->second.bundle.docEnd) {
            if (spec.forMainFrameOnly && !isMain) continue;
            frame->ExecuteJavaScript(spec.source, "", 0);
        }
    }

    std::unordered_map<int, BrowserScriptEntry> scripts_by_browser_;
    CefRefPtr<VellumBridgeV8Handler> v8_handler_;
    IMPLEMENT_REFCOUNTING(VellumRenderApp);
};

} // namespace

int main(int argc, char *argv[]) {
    CefScopedLibraryLoader library_loader;
    if (!library_loader.LoadInHelper()) {
        return 1;
    }

    CefMainArgs main_args(argc, argv);
    CefRefPtr<VellumRenderApp> app = new VellumRenderApp();
    return CefExecuteProcess(main_args, app.get(), nullptr);
}
