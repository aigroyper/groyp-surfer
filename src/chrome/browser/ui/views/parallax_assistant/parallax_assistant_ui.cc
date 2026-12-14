// Copyright 2026 The Parallax Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "chrome/browser/ui/views/parallax_assistant/parallax_assistant_ui.h"

#include <map>
#include <optional>
#include <set>
#include <vector>
#include <memory>
#include <string>
#include <utility>

#include "base/files/file_util.h"
#include "base/functional/bind.h"
#include "base/memory/raw_ptr.h"
#include "base/memory/ref_counted_memory.h"
#include "base/memory/weak_ptr.h"
#include "base/strings/string_util.h"
#include "base/task/thread_pool.h"
#include "base/functional/callback_helpers.h"
#include "base/strings/string_number_conversions.h"
#include "base/strings/utf_string_conversions.h"
#include "base/values.h"
#include "chrome/browser/download/download_prefs.h"
#include "chrome/browser/notifications/notification_display_service.h"
#include "chrome/browser/notifications/notification_display_service_factory.h"
#include "chrome/browser/notifications/notification_handler.h"
#include "chrome/browser/platform_util.h"
#include "chrome/browser/profiles/profile.h"
#include "chrome/browser/ui/navigator/browser_navigator.h"
#include "chrome/browser/ui/navigator/browser_navigator_params.h"
#include "chrome/browser/ui/select_file_policy/chrome_select_file_policy.h"
#include "chrome/browser/ui/browser_window/public/browser_window_interface.h"
#include "chrome/browser/ui/views/parallax_assistant/parallax_agent_tools.h"
#include "chrome/browser/ui/views/parallax_assistant/parallax_assistant_bridge.h"
#include "chrome/browser/ui/webui/theme_source.h"
#include "components/tabs/public/tab_interface.h"
#include "content/public/browser/url_data_source.h"
#include "content/public/browser/web_contents.h"
#include "content/public/browser/web_contents_user_data.h"
#include "content/public/browser/web_ui.h"
#include "content/public/browser/web_ui_data_source.h"
#include "content/public/browser/web_ui_message_handler.h"
#include "content/public/common/url_constants.h"
#include "services/network/public/mojom/content_security_policy.mojom.h"
#include "ui/base/base_window.h"
#include "ui/base/models/image_model.h"
#include "ui/base/page_transition_types.h"
#include "ui/base/window_open_disposition.h"
#include "ui/message_center/public/cpp/notification.h"
#include "ui/message_center/public/cpp/notification_delegate.h"
#include "ui/message_center/public/cpp/notifier_id.h"
#include "ui/shell_dialogs/select_file_dialog.h"
#include "ui/shell_dialogs/selected_file_info.h"
#include "url/gurl.h"

namespace {

constexpr char kHost[] = "parallax-assistant";

// Which window a column page works in. Set by the side panel.
class AssistantWindow
    : public content::WebContentsUserData<AssistantWindow> {
 public:
  ~AssistantWindow() override = default;
  BrowserWindowInterface* browser() const { return browser_; }

 private:
  friend class content::WebContentsUserData<AssistantWindow>;
  AssistantWindow(content::WebContents* contents,
                  BrowserWindowInterface* browser)
      : content::WebContentsUserData<AssistantWindow>(*contents),
        browser_(browser) {}

  raw_ptr<BrowserWindowInterface> browser_;
  WEB_CONTENTS_USER_DATA_KEY_DECL();
};

WEB_CONTENTS_USER_DATA_KEY_IMPL(AssistantWindow);

BrowserWindowInterface* WindowFor(content::WebContents* contents) {
  if (AssistantWindow* data = AssistantWindow::FromWebContents(contents)) {
    return data->browser();
  }
  if (tabs::TabInterface* tab =
          tabs::TabInterface::MaybeGetFromContents(contents)) {
    return tab->GetBrowserWindowInterface();
  }
  return nullptr;
}

// Serves assistant/ui/* from disk.
bool ShouldServe(const std::string& path) {
  return true;
}

void Serve(const std::string& raw_path,
           content::WebUIDataSource::GotDataCallback callback) {
  std::string path = raw_path.substr(0, raw_path.find_first_of("?#"));
  if (path.empty()) {
    path = "index.html";
  }
  if (path.find("..") != std::string::npos || path.front() == '/') {
    std::move(callback).Run(nullptr);
    return;
  }
  base::ThreadPool::PostTaskAndReplyWithResult(
      FROM_HERE, {base::MayBlock(), base::TaskPriority::USER_VISIBLE},
      base::BindOnce(
          [](base::FilePath fallback,
             std::string path) -> scoped_refptr<base::RefCountedMemory> {
            base::FilePath file =
                ParallaxAssistantBridge::ResolveResourcesDir(fallback)
                    .Append("ui")
                    .AppendASCII(path);
            std::string data;
            if (!base::ReadFileToString(file, &data)) {
              return nullptr;
            }
            return base::MakeRefCounted<base::RefCountedString>(
                std::move(data));
          },
          ParallaxAssistantBridge::SourceFallbackDir(), path),
      std::move(callback));
}

// create_file: what the assistant may hand the person.
constexpr size_t kMaxFileBytes = 1000000;
constexpr size_t kMaxUndoBytes = 5000000;

// Types that run when opened from Finder. The assistant may not hand the
// person one of these.
bool BlockedExtension(const std::string& ext) {
  static constexpr const char* kBlocked[] = {
      "app",     "command", "tool",     "sh",          "zsh",      "bash",
      "csh",     "ksh",     "fish",     "terminal",    "scpt",     "scptd",
      "applescript", "workflow", "action", "pkg",      "mpkg",     "dmg",
      "exe",     "msi",     "bat",      "cmd",         "com",      "jar",
      "dylib",   "so",      "kext",     "plugin",      "bundle",   "prefpane",
      "saver",   "webloc",  "inetloc",  "fileloc",     "mobileconfig", "url",
      "lnk",     "desktop", "osax"};
  for (const char* blocked : kBlocked) {
    if (ext == blocked) {
      return true;
    }
  }
  return false;
}

// A safe file name: no folders, no leading dot, no control characters, at
// most 120 characters, ".txt" when it has no extension.
std::string CleanFileName(const std::string& raw) {
  std::string name = raw;
  size_t slash = name.find_last_of("/\\");
  if (slash != std::string::npos) {
    name = name.substr(slash + 1);
  }
  std::string kept;
  for (char c : name) {
    if (static_cast<unsigned char>(c) >= 0x20 && c != ':' && c != 0x7f) {
      kept += c;
    }
  }
  name = std::string(base::TrimWhitespaceASCII(kept, base::TRIM_ALL));
  while (!name.empty() && name.front() == '.') {
    name.erase(0, 1);
  }
  if (name.empty()) {
    return "Untitled.txt";
  }
  if (base::FilePath::FromUTF8Unsafe(name).Extension().empty()) {
    name += ".txt";
  }
  if (name.size() > 120) {
    std::string ext = base::FilePath::FromUTF8Unsafe(name).FinalExtension();
    name = name.substr(0, 120 - ext.size()) + ext;
  }
  return name;
}

// A path in `folder` that doesn't exist yet: "notes.md", "notes 2.md", ...
base::FilePath FreePath(const base::FilePath& folder, const std::string& name) {
  base::FilePath path = folder.AppendASCII(name);
  for (int i = 2; base::PathExists(path) && i < 1000; ++i) {
    base::FilePath plain = base::FilePath::FromUTF8Unsafe(name);
    path = folder.Append(plain.RemoveFinalExtension().value() + " " +
                         base::NumberToString(i) + plain.FinalExtension());
  }
  return path;
}

struct SavedFile {
  std::string error;
  base::FilePath path;
  size_t bytes = 0;
  bool replaced = false;
  // What it held before, when it replaced a file of up to 5 MB.
  std::optional<std::string> previous;
};

SavedFile WriteFile(base::FilePath path, std::string content) {
  SavedFile saved;
  saved.path = path;
  saved.bytes = content.size();
  saved.replaced = base::PathExists(path);
  if (saved.replaced) {
    std::optional<int64_t> size = base::GetFileSize(path);
    std::string previous;
    if (size && *size <= static_cast<int64_t>(kMaxUndoBytes) &&
        base::ReadFileToString(path, &previous)) {
      saved.previous = std::move(previous);
    }
  }
  if (!base::WriteFile(path, content)) {
    saved.error = "Couldn't save the file.";
  }
  return saved;
}

// Undo: a new file goes to the Trash; a replaced one gets its old contents.
std::string UndoFile(base::FilePath path, std::optional<std::string> previous) {
  if (previous) {
    return base::WriteFile(path, *previous) ? std::string()
                                            : "Couldn't put the old contents "
                                              "back.";
  }
  if (!base::PathExists(path)) {
    return std::string();
  }
  base::FilePath trash = base::GetHomeDir().Append(".Trash");
  base::CreateDirectory(trash);
  base::FilePath to = FreePath(trash, path.BaseName().AsUTF8Unsafe());
  return base::Move(path, to) ? std::string()
                              : "Couldn't move the file to the Trash.";
}

// The column page's link to the bridge and the page tools.
//
// Page to browser (chrome.send):
//   ready()                     the page loaded; messages may flow.
//   bridge(message)             pass a message to the bridge ("turn", "stop",
//                               "signin", "info", "limits", "judge", ...). A
//                               turn starts its working tab.
//   approval(id, denied)        answer to an "approve" ("" = go ahead).
//   screen(id, verdict)         answer to a "screen" ({proceed, note, error}).
//   toolAnswer(call, result)    answer to a "tool_ask".
//   saveFile(call, name, content, auto)
//                               create_file: the person pressed Save (a save
//                               panel opens) or auto mode saves to Downloads.
//                               Answers the tool and pushes "file_saved".
//   undoFile(undo)              puts a saved file back as it was
//                               ("file_undone").
//   revealFile(path)            shows a saved file in Finder.
//   context(id)                 the tab on screen and its highlighted text.
//   setBlocked(list)            sites the assistant may not touch.
//   watchRead(id, tab)          one tab-watch check ("watch_read").
//   revealTab(tab)              brings a tab forward.
//   notify(id, title, body, tab)
//                               a system notification; clicking it shows the
//                               tab.
//   keepAwake(on)               keeps this page's timers running while the
//                               column is closed (for watches).
//   openTab(fragment)           opens chrome://parallax-assistant/#fragment
//                               in a new tab (the settings page).
// Browser to page: window.pxReceive(message) with every bridge message, plus
//   approve {approval, tool, access, host, detail, turn, url}
//   screen {screen, tool, turn, host, url, view, hidden}
//   tool_ask {call, name, arguments, turn}
//   context {id, title, url, start_page, selection}
class ParallaxAssistantHandler : public content::WebUIMessageHandler,
                                 public ParallaxAssistantBridge::Client,
                                 public ParallaxAgentTools::Delegate,
                                 public ui::SelectFileDialog::Listener {
 public:
  ParallaxAssistantHandler() = default;
  ParallaxAssistantHandler(const ParallaxAssistantHandler&) = delete;
  ParallaxAssistantHandler& operator=(const ParallaxAssistantHandler&) =
      delete;
  ~ParallaxAssistantHandler() override {
    ParallaxAssistantBridge::Get().RemoveClient(this);
    if (select_dialog_) {
      select_dialog_->ListenerDestroyed();
    }
  }

  // content::WebUIMessageHandler:
  void RegisterMessages() override {
    auto on = [this](const char* name,
                     void (ParallaxAssistantHandler::*method)(
                         const base::ListValue&)) {
      web_ui()->RegisterMessageCallback(
          name, base::BindRepeating(method, base::Unretained(this)));
    };
    on("ready", &ParallaxAssistantHandler::HandleReady);
    on("bridge", &ParallaxAssistantHandler::HandleBridge);
    on("approval", &ParallaxAssistantHandler::HandleApproval);
    on("screen", &ParallaxAssistantHandler::HandleScreen);
    on("toolAnswer", &ParallaxAssistantHandler::HandleToolAnswer);
    on("saveFile", &ParallaxAssistantHandler::HandleSaveFile);
    on("undoFile", &ParallaxAssistantHandler::HandleUndoFile);
    on("revealFile", &ParallaxAssistantHandler::HandleRevealFile);
    on("context", &ParallaxAssistantHandler::HandleContext);
    on("setBlocked", &ParallaxAssistantHandler::HandleSetBlocked);
    on("watchRead", &ParallaxAssistantHandler::HandleWatchRead);
    on("revealTab", &ParallaxAssistantHandler::HandleRevealTab);
    on("notify", &ParallaxAssistantHandler::HandleNotify);
    on("keepAwake", &ParallaxAssistantHandler::HandleKeepAwake);
    on("openTab", &ParallaxAssistantHandler::HandleOpenTab);
  }

  void OnJavascriptAllowed() override {
    ParallaxAssistantBridge::Get().AddClient(this);
  }

  void OnJavascriptDisallowed() override {
    ParallaxAssistantBridge::Get().RemoveClient(this);
    // A reload or navigation: nobody is left to answer.
    std::map<int, base::OnceCallback<void(std::string)>> pending =
        std::move(approvals_);
    approvals_.clear();
    for (auto& [id, callback] : pending) {
      std::move(callback).Run("Nobody answered, so Groyp Surfer denied this action");
    }
    std::map<int, base::OnceCallback<void(base::DictValue)>> screens =
        std::move(screens_);
    screens_.clear();
    for (auto& [id, callback] : screens) {
      base::DictValue stop;
      stop.Set("proceed", false);
      stop.Set("error", "The assistant column closed.");
      std::move(callback).Run(std::move(stop));
    }
    std::map<std::string, ParallaxAgentTools::ResultCallback> asks =
        std::move(asks_);
    asks_.clear();
    for (auto& [call, callback] : asks) {
      base::DictValue error;
      error.Set("ok", false);
      error.Set("error", "The assistant column closed.");
      std::move(callback).Run(std::move(error));
    }
    if (tools_) {
      for (const std::string& turn : turns_) {
        tools_->EndTurn(turn);
      }
    }
    turns_.clear();
  }

  // ParallaxAssistantBridge::Client:
  void OnBridgeMessage(const base::DictValue& message) override {
    const std::string* type = message.FindString("type");
    const std::string* id = message.FindString("id");
    if (type && id && turns_.contains(*id) &&
        (*type == "done" || *type == "error")) {
      turns_.erase(*id);
      if (tools_) {
        tools_->EndTurn(*id);
      }
    }
    Push(message.Clone());
  }

  void OnBridgeToolCall(const base::DictValue& call) override {
    const std::string call_id =
        call.FindString("id") ? *call.FindString("id") : "";
    const std::string name =
        call.FindString("name") ? *call.FindString("name") : "";
    const std::string turn =
        call.FindString("turn") ? *call.FindString("turn") : "";
    const base::DictValue* arguments = call.FindDict("arguments");
    base::DictValue args = arguments ? arguments->Clone() : base::DictValue();
    auto reply = base::BindOnce(
        [](std::string call_id, base::DictValue result) {
          ParallaxAssistantBridge::Get().SendToolResult(call_id,
                                                        std::move(result));
        },
        call_id);
    if (name == "run_command" || name == "create_file") {
      // The column shows these as cards; the person answers there.
      Ask(call_id, name, std::move(args), turn, std::move(reply));
      return;
    }
    if (!Tools()) {
      base::DictValue error;
      error.Set("ok", false);
      error.Set("error", "The assistant column isn't in a browser window.");
      std::move(reply).Run(std::move(error));
      return;
    }
    Tools()->Run(name, std::move(args), turn, std::move(reply));
  }

  // ParallaxAgentTools::Delegate:
  void RequestApproval(base::DictValue ask,
                       base::OnceCallback<void(std::string)> done) override {
    if (!IsJavascriptAllowed()) {
      std::move(done).Run("The assistant column closed.");
      return;
    }
    const int id = ++next_id_;
    approvals_[id] = std::move(done);
    ask.Set("type", "approve");
    ask.Set("approval", id);
    Push(std::move(ask));
  }

  void ScreenPage(base::DictValue page,
                  base::OnceCallback<void(base::DictValue)> done) override {
    if (!IsJavascriptAllowed()) {
      base::DictValue stop;
      stop.Set("proceed", false);
      stop.Set("error", "The assistant column closed.");
      std::move(done).Run(std::move(stop));
      return;
    }
    const int id = ++next_id_;
    screens_[id] = std::move(done);
    page.Set("type", "screen");
    page.Set("screen", id);
    Push(std::move(page));
  }

  void AskPage(const std::string& name,
               base::DictValue args,
               const std::string& turn,
               ParallaxAgentTools::ResultCallback done) override {
    Ask("ask-" + base::NumberToString(++next_id_), name, std::move(args), turn,
        std::move(done));
  }

  // ui::SelectFileDialog::Listener:
  void FileSelected(const ui::SelectedFileInfo& file, int index) override {
    select_dialog_ = nullptr;
    PendingSave save = std::move(pending_save_);
    pending_save_ = PendingSave();
    Write(std::move(save), file.path());
  }

  void FileSelectionCanceled() override {
    select_dialog_ = nullptr;
    PendingSave save = std::move(pending_save_);
    pending_save_ = PendingSave();
    AnswerAsk(save.call, Failure("You denied this action"));
  }

 private:
  struct PendingSave {
    std::string call;
    std::string name;
    std::string content;
  };

  static base::DictValue Failure(std::string_view text) {
    base::DictValue error;
    error.Set("ok", false);
    error.Set("error", text);
    return error;
  }

  ParallaxAgentTools* Tools() {
    if (!tools_) {
      BrowserWindowInterface* browser =
          WindowFor(web_ui()->GetWebContents());
      if (browser) {
        tools_ = std::make_unique<ParallaxAgentTools>(browser, this);
        tools_->SetBlockedSites(blocked_);
      }
    }
    return tools_.get();
  }

  void Push(base::DictValue message) {
    if (IsJavascriptAllowed()) {
      CallJavascriptFunction("pxReceive", base::Value(std::move(message)));
    }
  }

  // A tool the column answers (cards, watches).
  void Ask(const std::string& call,
           const std::string& name,
           base::DictValue args,
           const std::string& turn,
           ParallaxAgentTools::ResultCallback done) {
    if (!IsJavascriptAllowed()) {
      std::move(done).Run(Failure("The assistant column closed."));
      return;
    }
    asks_[call] = std::move(done);
    base::DictValue ask;
    ask.Set("type", "tool_ask");
    ask.Set("call", call);
    ask.Set("name", name);
    ask.Set("arguments", std::move(args));
    ask.Set("turn", turn);
    Push(std::move(ask));
  }

  void AnswerAsk(const std::string& call, base::DictValue result) {
    auto it = asks_.find(call);
    if (it == asks_.end()) {
      return;
    }
    ParallaxAgentTools::ResultCallback done = std::move(it->second);
    asks_.erase(it);
    std::move(done).Run(std::move(result));
  }

  void HandleReady(const base::ListValue& args) { AllowJavascript(); }

  void HandleBridge(const base::ListValue& args) {
    if (args.empty() || !args[0].is_dict()) {
      return;
    }
    AllowJavascript();
    base::DictValue message = args[0].GetDict().Clone();
    const std::string* type = message.FindString("type");
    if (!type) {
      return;
    }
    // The page may only start turns and ask questions; tool results go
    // through toolAnswer and approval.
    static constexpr const char* kAllowed[] = {
        "turn",  "stop",  "attach", "signin",     "info",
        "limits", "probe", "judge", "start_local"};
    if (std::find(std::begin(kAllowed), std::end(kAllowed), *type) ==
        std::end(kAllowed)) {
      return;
    }
    if (*type == "turn") {
      const std::string* id = message.FindString("id");
      if (id && !id->empty()) {
        turns_.insert(*id);
        if (Tools()) {
          tools_->BeginTurn(*id);
        }
      }
    } else if (*type == "stop") {
      const std::string* id = message.FindString("id");
      if (id && turns_.erase(*id) && tools_) {
        tools_->EndTurn(*id);
      }
    }
    ParallaxAssistantBridge::Get().Send(this, std::move(message));
  }

  void HandleApproval(const base::ListValue& args) {
    if (args.size() < 2 || !args[0].is_int() || !args[1].is_string()) {
      return;
    }
    auto it = approvals_.find(args[0].GetInt());
    if (it == approvals_.end()) {
      return;
    }
    base::OnceCallback<void(std::string)> done = std::move(it->second);
    approvals_.erase(it);
    std::move(done).Run(args[1].GetString());
  }

  void HandleScreen(const base::ListValue& args) {
    if (args.size() < 2 || !args[0].is_int() || !args[1].is_dict()) {
      return;
    }
    auto it = screens_.find(args[0].GetInt());
    if (it == screens_.end()) {
      return;
    }
    base::OnceCallback<void(base::DictValue)> done = std::move(it->second);
    screens_.erase(it);
    std::move(done).Run(args[1].GetDict().Clone());
  }

  void HandleToolAnswer(const base::ListValue& args) {
    if (args.size() < 2 || !args[0].is_string() || !args[1].is_dict()) {
      return;
    }
    AnswerAsk(args[0].GetString(), args[1].GetDict().Clone());
  }

  // create_file, after the person pressed Save on the column's card (or
  // auto mode).
  void HandleSaveFile(const base::ListValue& args) {
    if (args.size() < 4 || !args[0].is_string() || !args[1].is_string() ||
        !args[2].is_string() || !args[3].is_bool()) {
      return;
    }
    const std::string call = args[0].GetString();
    if (!asks_.contains(call)) {
      return;
    }
    const std::string& content = args[2].GetString();
    if (content.empty()) {
      AnswerAsk(call, Failure("Need content for the file"));
      return;
    }
    if (content.size() > kMaxFileBytes) {
      AnswerAsk(call, Failure("That file is over 1 MB. Make it smaller."));
      return;
    }
    const std::string name = CleanFileName(args[1].GetString());
    std::string ext = base::ToLowerASCII(
        base::FilePath::FromUTF8Unsafe(name).FinalExtension());
    if (!ext.empty() && ext.front() == '.') {
      ext.erase(0, 1);
    }
    if (BlockedExtension(ext)) {
      AnswerAsk(call, Failure("Groyp Surfer won't create ." + ext +
                              " files: they can run code when opened."));
      return;
    }
    Profile* profile = Profile::FromWebUI(web_ui());
    const base::FilePath downloads =
        DownloadPrefs::FromBrowserContext(profile)->DownloadPath();
    PendingSave save{call, name, content};
    if (args[3].GetBool()) {
      // Auto mode: Downloads, under its own name, never over a file.
      base::ThreadPool::PostTaskAndReplyWithResult(
          FROM_HERE, {base::MayBlock(), base::TaskPriority::USER_VISIBLE},
          base::BindOnce(&FreePath, downloads, name),
          base::BindOnce(&ParallaxAssistantHandler::Write,
                         weak_factory_.GetWeakPtr(), std::move(save)));
      return;
    }
    if (select_dialog_) {
      AnswerAsk(call, Failure("Another save panel is open. Try again after "
                              "the person answers it."));
      return;
    }
    BrowserWindowInterface* browser = WindowFor(web_ui()->GetWebContents());
    gfx::NativeWindow window = browser && browser->GetWindow()
                                   ? browser->GetWindow()->GetNativeWindow()
                                   : gfx::NativeWindow();
    pending_save_ = std::move(save);
    select_dialog_ = ui::SelectFileDialog::Create(
        this, std::make_unique<ChromeSelectFilePolicy>(
                  web_ui()->GetWebContents()));
    select_dialog_->SelectFile(
        ui::SelectFileDialog::SELECT_SAVEAS_FILE,
        u"Save File from Assistant", downloads.AppendASCII(name),
        /*file_types=*/nullptr, 0, base::FilePath::StringType(), window);
  }

  void Write(PendingSave save, base::FilePath path) {
    base::ThreadPool::PostTaskAndReplyWithResult(
        FROM_HERE, {base::MayBlock(), base::TaskPriority::USER_VISIBLE},
        base::BindOnce(&WriteFile, path, std::move(save.content)),
        base::BindOnce(&ParallaxAssistantHandler::Wrote,
                       weak_factory_.GetWeakPtr(), save.call));
  }

  void Wrote(std::string call, SavedFile saved) {
    if (!saved.error.empty()) {
      AnswerAsk(call, Failure(saved.error));
      return;
    }
    saved_paths_.insert(saved.path);
    const std::string undo = "file-" + base::NumberToString(++next_id_);
    // A replaced file too big to keep a copy of can't be undone.
    const bool can_undo = !saved.replaced || saved.previous.has_value();
    if (can_undo) {
      undo_[undo] = {saved.path, std::move(saved.previous)};
    }
    base::DictValue result;
    result.Set("ok", true);
    result.Set("path", saved.path.AsUTF8Unsafe());
    result.Set("name", saved.path.BaseName().AsUTF8Unsafe());
    result.Set("bytes", static_cast<int>(saved.bytes));
    base::DictValue note = result.Clone();
    note.Set("type", "file_saved");
    note.Set("call", call);
    note.Set("undo", can_undo ? undo : std::string());
    note.Set("replaced", saved.replaced);
    note.Set("folder", saved.path.DirName().AsUTF8Unsafe());
    AnswerAsk(call, std::move(result));
    Push(std::move(note));
  }

  void HandleUndoFile(const base::ListValue& args) {
    if (args.empty() || !args[0].is_string()) {
      return;
    }
    const std::string undo = args[0].GetString();
    auto it = undo_.find(undo);
    if (it == undo_.end()) {
      return;
    }
    auto [path, previous] = std::move(it->second);
    undo_.erase(it);
    base::ThreadPool::PostTaskAndReplyWithResult(
        FROM_HERE, {base::MayBlock(), base::TaskPriority::USER_VISIBLE},
        base::BindOnce(&UndoFile, path, std::move(previous)),
        base::BindOnce(
            [](base::WeakPtr<ParallaxAssistantHandler> self, std::string undo,
               std::string error) {
              if (!self) {
                return;
              }
              base::DictValue note;
              note.Set("type", "file_undone");
              note.Set("undo", undo);
              note.Set("ok", error.empty());
              note.Set("error", error);
              self->Push(std::move(note));
            },
            weak_factory_.GetWeakPtr(), undo));
  }

  void HandleRevealFile(const base::ListValue& args) {
    if (args.empty() || !args[0].is_string()) {
      return;
    }
    // Only files this column saved.
    base::FilePath path = base::FilePath::FromUTF8Unsafe(args[0].GetString());
    bool ours = false;
    for (const auto& [id, entry] : undo_) {
      ours |= entry.first == path;
    }
    if (ours || saved_paths_.contains(path)) {
      platform_util::ShowItemInFolder(Profile::FromWebUI(web_ui()), path);
    }
  }

  void HandleContext(const base::ListValue& args) {
    AllowJavascript();
    const std::string id =
        args.empty() || !args[0].is_string() ? "" : args[0].GetString();
    tabs::TabInterface* tab = Tools() ? tools_->ActiveTab() : nullptr;
    const GURL url = tab ? tab->GetURL() : GURL();
    base::DictValue context;
    context.Set("type", "context");
    context.Set("id", id);
    context.Set("title", tab ? tab->GetTitle() : std::u16string());
    context.Set("url", url.SchemeIsHTTPOrHTTPS() || url.SchemeIsFile()
                           ? url.spec()
                           : std::string());
    context.Set("start_page", !url.SchemeIsHTTPOrHTTPS() &&
                                  !url.SchemeIsFile());
    if (!tools_) {
      context.Set("selection", "");
      Push(std::move(context));
      return;
    }
    tools_->SelectedText(base::BindOnce(
        [](base::WeakPtr<ParallaxAssistantHandler> self,
           base::DictValue context, std::string selection) {
          if (!self) {
            return;
          }
          context.Set("selection", selection);
          self->Push(std::move(context));
        },
        weak_factory_.GetWeakPtr(), std::move(context)));
  }

  void HandleSetBlocked(const base::ListValue& args) {
    if (args.empty() || !args[0].is_list()) {
      return;
    }
    blocked_.clear();
    for (const base::Value& value : args[0].GetList()) {
      if (value.is_string() && !value.GetString().empty()) {
        blocked_.push_back(base::ToLowerASCII(value.GetString()));
      }
    }
    if (tools_) {
      tools_->SetBlockedSites(blocked_);
    }
  }

  void HandleWatchRead(const base::ListValue& args) {
    if (args.size() < 2 || !args[0].is_string() || !args[1].is_string()) {
      return;
    }
    const std::string id = args[0].GetString();
    if (!Tools()) {
      return;
    }
    tools_->WatchRead(
        args[1].GetString(),
        base::BindOnce(
            [](base::WeakPtr<ParallaxAssistantHandler> self, std::string id,
               base::DictValue result) {
              if (!self) {
                return;
              }
              result.Set("type", "watch_read");
              result.Set("id", id);
              self->Push(std::move(result));
            },
            weak_factory_.GetWeakPtr(), id));
  }

  void HandleRevealTab(const base::ListValue& args) {
    if (args.empty() || !args[0].is_string() || !Tools()) {
      return;
    }
    if (tools_->RevealTab(args[0].GetString())) {
      BrowserWindowInterface* browser = WindowFor(web_ui()->GetWebContents());
      if (browser && browser->GetWindow()) {
        browser->GetWindow()->Activate();
      }
    }
  }

  void HandleNotify(const base::ListValue& args) {
    if (args.size() < 4 || !args[0].is_string() || !args[1].is_string() ||
        !args[2].is_string() || !args[3].is_string()) {
      return;
    }
    Profile* profile = Profile::FromWebUI(web_ui());
    auto click = base::BindRepeating(
        [](base::WeakPtr<ParallaxAssistantHandler> self, std::string tab,
           std::optional<int> button) {
          if (!self) {
            return;
          }
          base::ListValue list;
          list.Append(tab);
          self->HandleRevealTab(list);
        },
        weak_factory_.GetWeakPtr(), args[3].GetString());
    message_center::Notification notification(
        message_center::NOTIFICATION_TYPE_SIMPLE,
        "parallax-watch-" + args[0].GetString(),
        base::UTF8ToUTF16(args[1].GetString().substr(0, 120)),
        base::UTF8ToUTF16(args[2].GetString().substr(0, 240)),
        ui::ImageModel(), u"Groyp Surfer", GURL(),
        message_center::NotifierId(
            message_center::NotifierType::SYSTEM_COMPONENT,
            "parallax_tab_watch"),
        message_center::RichNotificationData(),
        base::MakeRefCounted<message_center::HandleNotificationClickDelegate>(
            std::move(click)));
    NotificationDisplayServiceFactory::GetForProfile(profile)->Display(
        NotificationHandler::Type::TRANSIENT, notification, nullptr);
  }

  void HandleKeepAwake(const base::ListValue& args) {
    const bool on = !args.empty() && args[0].is_bool() && args[0].GetBool();
    if (on && !keep_awake_) {
      keep_awake_ = std::make_unique<base::ScopedClosureRunner>(
          web_ui()->GetWebContents()->IncrementCapturerCount(
              gfx::Size(), /*stay_hidden=*/true, /*stay_awake=*/true,
              /*is_activity=*/false));
    } else if (!on) {
      keep_awake_.reset();
    }
  }

  void HandleOpenTab(const base::ListValue& args) {
    std::string fragment =
        !args.empty() && args[0].is_string() ? args[0].GetString() : "";
    std::string clean;
    for (char c : fragment) {
      if (base::IsAsciiAlphaNumeric(c) || c == '-' || c == '_') {
        clean += c;
      }
    }
    BrowserWindowInterface* browser = WindowFor(web_ui()->GetWebContents());
    if (!browser) {
      return;
    }
    NavigateParams params(
        browser,
        GURL(std::string("chrome://") + kHost + "/" +
             (clean.empty() ? std::string() : "#" + clean)),
        ui::PAGE_TRANSITION_AUTO_TOPLEVEL);
    params.disposition = WindowOpenDisposition::NEW_FOREGROUND_TAB;
    Navigate(&params);
  }

  std::unique_ptr<ParallaxAgentTools> tools_;
  std::set<std::string> turns_;
  std::vector<std::string> blocked_;
  int next_id_ = 0;
  std::map<int, base::OnceCallback<void(std::string)>> approvals_;
  std::map<int, base::OnceCallback<void(base::DictValue)>> screens_;
  std::map<std::string, ParallaxAgentTools::ResultCallback> asks_;
  scoped_refptr<ui::SelectFileDialog> select_dialog_;
  PendingSave pending_save_;
  // Saved files that can be undone: path and what it held before (nothing
  // for a new file).
  std::map<std::string,
           std::pair<base::FilePath, std::optional<std::string>>>
      undo_;
  std::set<base::FilePath> saved_paths_;
  std::unique_ptr<base::ScopedClosureRunner> keep_awake_;
  base::WeakPtrFactory<ParallaxAssistantHandler> weak_factory_{this};
};

}  // namespace

ParallaxAssistantUIConfig::ParallaxAssistantUIConfig()
    : DefaultWebUIConfig(content::kChromeUIScheme, kHost) {}

ParallaxAssistantUI::ParallaxAssistantUI(content::WebUI* web_ui)
    : content::WebUIController(web_ui) {
  Profile* profile = Profile::FromWebUI(web_ui);
  content::WebUIDataSource* source =
      content::WebUIDataSource::CreateAndAdd(profile, kHost);
  source->SetRequestFilter(base::BindRepeating(&ShouldServe),
                           base::BindRepeating(&Serve));
  source->DisableTrustedTypesCSP();
  source->OverrideContentSecurityPolicy(
      network::mojom::CSPDirectiveName::ScriptSrc, "script-src 'self';");
  source->OverrideContentSecurityPolicy(
      network::mojom::CSPDirectiveName::StyleSrc,
      "style-src 'self' 'unsafe-inline' chrome://theme;");
  source->OverrideContentSecurityPolicy(
      network::mojom::CSPDirectiveName::ImgSrc,
      "img-src 'self' data: blob: chrome://theme chrome://favicon2;");
  // chrome://theme/colors.css: the window's theme colors as CSS variables.
  content::URLDataSource::Add(profile, std::make_unique<ThemeSource>(profile));
  web_ui->AddMessageHandler(std::make_unique<ParallaxAssistantHandler>());
}

ParallaxAssistantUI::~ParallaxAssistantUI() = default;

WEB_UI_CONTROLLER_TYPE_IMPL(ParallaxAssistantUI)

void SetParallaxAssistantWindow(content::WebContents* contents,
                                BrowserWindowInterface* browser) {
  AssistantWindow::CreateForWebContents(contents, browser);
}
