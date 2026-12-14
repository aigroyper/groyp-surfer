// Copyright 2026 The Parallax Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "chrome/browser/ui/views/parallax_notes/parallax_notes_ui.h"

#include <map>
#include <memory>
#include <optional>
#include <string>
#include <utility>
#include <variant>
#include <vector>

#include "base/base64.h"
#include "base/files/file.h"
#include "base/files/file_enumerator.h"
#include "base/files/file_path.h"
#include "base/files/file_path_watcher.h"
#include "base/files/file_util.h"
#include "base/files/important_file_writer.h"
#include "base/functional/bind.h"
#include "base/functional/callback_helpers.h"
#include "base/memory/raw_ptr.h"
#include "base/memory/ref_counted_memory.h"
#include "base/memory/weak_ptr.h"
#include "base/no_destructor.h"
#include "base/strings/escape.h"
#include "base/strings/string_number_conversions.h"
#include "base/strings/string_util.h"
#include "base/strings/utf_string_conversions.h"
#include "base/task/bind_post_task.h"
#include "base/task/sequenced_task_runner.h"
#include "base/task/thread_pool.h"
#include "base/threading/sequence_bound.h"
#include "base/time/time.h"
#include "base/timer/timer.h"
#include "base/values.h"
#include "chrome/browser/download/download_prefs.h"
#include "chrome/browser/platform_util.h"
#include "chrome/browser/profiles/profile.h"
#include "chrome/browser/ui/browser_window/public/browser_window_interface.h"
#include "chrome/browser/ui/navigator/browser_navigator.h"
#include "chrome/browser/ui/navigator/browser_navigator_params.h"
#include "chrome/browser/ui/select_file_policy/chrome_select_file_policy.h"
#include "chrome/browser/ui/side_panel/side_panel_entry.h"
#include "chrome/browser/ui/side_panel/side_panel_entry_id.h"
#include "chrome/browser/ui/side_panel/side_panel_entry_key.h"
#include "chrome/browser/ui/side_panel/side_panel_entry_scope.h"
#include "chrome/browser/ui/side_panel/side_panel_enums.h"
#include "chrome/browser/ui/side_panel/side_panel_registry.h"
#include "chrome/browser/ui/side_panel/side_panel_ui.h"
#include "chrome/browser/ui/views/parallax_assistant/parallax_assistant_bridge.h"
#include "chrome/browser/ui/views/parallax_notes/parallax_notes_trash.h"
#include "chrome/browser/ui/webui/theme_source.h"
#include "components/prefs/pref_service.h"
#include "components/tabs/public/tab_interface.h"
#include "content/public/browser/browser_thread.h"
#include "content/public/browser/render_frame_host.h"
#include "content/public/browser/url_data_source.h"
#include "content/public/browser/web_contents.h"
#include "content/public/browser/web_contents_user_data.h"
#include "content/public/browser/web_ui.h"
#include "content/public/browser/web_ui_data_source.h"
#include "content/public/browser/web_ui_message_handler.h"
#include "content/public/common/url_constants.h"
#include "printing/buildflags/buildflags.h"
#include "services/network/public/mojom/content_security_policy.mojom.h"
#include "ui/base/base_window.h"
#include "ui/base/page_transition_types.h"
#include "ui/base/window_open_disposition.h"
#include "ui/shell_dialogs/select_file_dialog.h"
#include "ui/shell_dialogs/selected_file_info.h"
#include "ui/views/controls/webview/webview.h"
#include "url/gurl.h"

#if BUILDFLAG(ENABLE_PRINTING)
#include "chrome/browser/printing/printing_init.h"
#include "components/printing/browser/print_to_pdf/pdf_print_result.h"
#include "components/printing/browser/print_to_pdf/pdf_print_utils.h"
#include "components/printing/common/print.mojom.h"
#if BUILDFLAG(ENABLE_PRINT_PREVIEW)
#include "chrome/browser/printing/print_view_manager.h"
using NotesPrintManager = printing::PrintViewManager;
#else
#include "chrome/browser/printing/print_view_manager_basic.h"
using NotesPrintManager = printing::PrintViewManagerBasic;
#endif
#endif  // BUILDFLAG(ENABLE_PRINTING)

namespace {

constexpr char kHost[] = "parallax-notes";
constexpr char kPageURL[] = "chrome://parallax-notes/";
constexpr char kPanelURL[] = "chrome://parallax-notes/?panel=1";
constexpr char kPrintURL[] = "chrome://parallax-notes/print.html";
constexpr char kDirPref[] = "parallax.notes_dir";
constexpr char kLastPref[] = "parallax.notes_last";
constexpr char kAttachments[] = "Attachments";
// Never registered in Parallax: Google's search companion is gone.
constexpr SidePanelEntryId kEntryId = SidePanelEntryId::kSearchCompanion;
constexpr int kPanelWidth = 420;

constexpr size_t kMaxNoteBytes = 16 * 1024 * 1024;
constexpr size_t kMaxImageBytes = 25 * 1024 * 1024;
constexpr size_t kMaxTreeEntries = 5000;
constexpr int kMaxTreeDepth = 8;

// Which window a Notes page works in. Set by the side panel.
class NotesWindow : public content::WebContentsUserData<NotesWindow> {
 public:
  ~NotesWindow() override = default;
  BrowserWindowInterface* browser() const { return browser_; }

 private:
  friend class content::WebContentsUserData<NotesWindow>;
  NotesWindow(content::WebContents* contents, BrowserWindowInterface* browser)
      : content::WebContentsUserData<NotesWindow>(*contents),
        browser_(browser) {}

  raw_ptr<BrowserWindowInterface> browser_;
  WEB_CONTENTS_USER_DATA_KEY_DECL();
};

WEB_CONTENTS_USER_DATA_KEY_IMPL(NotesWindow);

BrowserWindowInterface* WindowFor(content::WebContents* contents) {
  if (NotesWindow* data = NotesWindow::FromWebContents(contents)) {
    return data->browser();
  }
  if (tabs::TabInterface* tab =
          tabs::TabInterface::MaybeGetFromContents(contents)) {
    return tab->GetBrowserWindowInterface();
  }
  return nullptr;
}

// --- Files (all blocking: ThreadPool, MayBlock) ---

base::FilePath NotesRoot(Profile* profile) {
  const std::string dir = profile->GetPrefs()->GetString(kDirPref);
  if (!dir.empty()) {
    base::FilePath path = base::FilePath::FromUTF8Unsafe(dir);
    if (path.IsAbsolute()) {
      return path;
    }
  }
  return base::GetHomeDir().Append("Documents").Append("Parallax");
}

// `rel` as a path inside `root`, or nullopt when it is absolute, climbs out
// (..), names a hidden file or is empty. Symlinks are checked by Inside().
std::optional<base::FilePath> Resolve(const base::FilePath& root,
                                      const std::string& rel,
                                      bool allow_root = false) {
  if (rel.empty()) {
    return allow_root ? std::optional<base::FilePath>(root) : std::nullopt;
  }
  if (rel.find('\0') != std::string::npos || rel.front() == '/' ||
      rel.find('\\') != std::string::npos) {
    return std::nullopt;
  }
  const base::FilePath rel_path = base::FilePath::FromUTF8Unsafe(rel);
  if (rel_path.IsAbsolute() || rel_path.ReferencesParent()) {
    return std::nullopt;
  }
  for (const auto& part : rel_path.GetComponents()) {
    if (part.empty() || part == "." || part.front() == '.') {
      return std::nullopt;
    }
  }
  return root.Append(rel_path);
}

// True if `path` (resolving symlinks in the part that exists) is `root` or
// inside it.
bool Inside(const base::FilePath& root, const base::FilePath& path) {
  const base::FilePath real_root = base::MakeAbsoluteFilePath(root);
  if (real_root.empty()) {
    return false;
  }
  base::FilePath existing = path;
  std::vector<base::FilePath::StringType> rest;
  while (!base::PathExists(existing)) {
    if (existing.DirName() == existing) {
      return false;
    }
    rest.push_back(existing.BaseName().value());
    existing = existing.DirName();
  }
  base::FilePath real = base::MakeAbsoluteFilePath(existing);
  if (real.empty()) {
    return false;
  }
  return real == real_root || real_root.IsParent(real);
}

std::string Rel(const base::FilePath& root, const base::FilePath& path) {
  base::FilePath rel;
  if (!root.AppendRelativePath(path, &rel)) {
    return std::string();
  }
  return rel.AsUTF8Unsafe();
}

double MTime(const base::FilePath& path) {
  base::File::Info info;
  if (!base::GetFileInfo(path, &info)) {
    return 0;
  }
  return info.last_modified.InMillisecondsFSinceUnixEpoch();
}

bool IsNote(const base::FilePath& path) {
  return base::ToLowerASCII(path.FinalExtension()) == ".md" ||
         base::ToLowerASCII(path.FinalExtension()) == ".markdown";
}

base::DictValue Error(const std::string& message) {
  base::DictValue result;
  result.Set("ok", false);
  result.Set("error", message);
  return result;
}

base::DictValue Ok() {
  base::DictValue result;
  result.Set("ok", true);
  return result;
}

// A file name that's safe on macOS: no slashes, colons or control
// characters, no leading dot, not empty.
std::string CleanName(std::string name) {
  std::string out;
  for (char c : name) {
    if (static_cast<unsigned char>(c) < 0x20 || c == '/' || c == '\\' ||
        c == ':') {
      out.push_back(' ');
    } else {
      out.push_back(c);
    }
  }
  base::TrimWhitespaceASCII(out, base::TRIM_ALL, &out);
  while (!out.empty() && out.front() == '.') {
    out.erase(0, 1);
  }
  if (out.size() > 200) {
    out.resize(200);
  }
  return out;
}

// `dir/name` if free, else `dir/stem 2.ext`, `dir/stem 3.ext`...
base::FilePath FreeName(const base::FilePath& dir, const std::string& name) {
  base::FilePath path = dir.AppendASCII(name);
  if (!base::PathExists(path)) {
    return path;
  }
  const base::FilePath base_name = base::FilePath::FromUTF8Unsafe(name);
  const std::string ext = base_name.Extension();
  const std::string stem = base_name.RemoveExtension().AsUTF8Unsafe();
  for (int i = 2; i < 1000; ++i) {
    path = dir.Append(base::FilePath::FromUTF8Unsafe(
        stem + " " + base::NumberToString(i) + ext));
    if (!base::PathExists(path)) {
      return path;
    }
  }
  return base::FilePath();
}

base::DictValue ListTree(base::FilePath root) {
  if (!base::DirectoryExists(root) && !base::CreateDirectory(root)) {
    return Error("Couldn't create " + root.AsUTF8Unsafe());
  }
  base::ListValue entries;
  // Breadth-first, so a huge folder fills the top levels first.
  std::vector<std::pair<base::FilePath, int>> dirs = {{root, 0}};
  bool truncated = false;
  for (size_t d = 0; d < dirs.size(); ++d) {
    const auto [dir, depth] = dirs[d];
    base::FileEnumerator e(dir, false,
                           base::FileEnumerator::FILES |
                               base::FileEnumerator::DIRECTORIES);
    for (base::FilePath path = e.Next(); !path.empty(); path = e.Next()) {
      const std::string name = path.BaseName().AsUTF8Unsafe();
      if (name.empty() || name.front() == '.') {
        continue;
      }
      const bool is_dir = e.GetInfo().IsDirectory();
      if (is_dir && depth == 0 && name == kAttachments) {
        continue;
      }
      if (!is_dir && !IsNote(path)) {
        continue;
      }
      if (entries.size() >= kMaxTreeEntries) {
        truncated = true;
        break;
      }
      base::DictValue entry;
      entry.Set("path", Rel(root, path));
      entry.Set("dir", is_dir);
      entry.Set("mtime",
                e.GetInfo().GetLastModifiedTime().InMillisecondsFSinceUnixEpoch());
      entries.Append(std::move(entry));
      if (is_dir && depth + 1 < kMaxTreeDepth &&
          !base::IsLink(path)) {
        dirs.emplace_back(path, depth + 1);
      }
    }
  }
  base::DictValue result = Ok();
  result.Set("root", root.AsUTF8Unsafe());
  result.Set("entries", std::move(entries));
  result.Set("truncated", truncated);
  return result;
}

base::DictValue ReadNote(base::FilePath root, std::string rel) {
  std::optional<base::FilePath> path = Resolve(root, rel);
  if (!path || !Inside(root, *path)) {
    return Error("Not in the notes folder.");
  }
  std::string text;
  if (!base::ReadFileToStringWithMaxSize(*path, &text, kMaxNoteBytes)) {
    return Error(base::PathExists(*path) ? "Couldn't read the note."
                                         : "missing");
  }
  base::DictValue result = Ok();
  result.Set("path", rel);
  result.Set("text", std::move(text));
  result.Set("mtime", MTime(*path));
  return result;
}

base::DictValue WriteNote(base::FilePath root,
                          std::string rel,
                          std::string text,
                          double base_mtime,
                          bool force) {
  std::optional<base::FilePath> path = Resolve(root, rel);
  if (!path || !IsNote(*path) || !Inside(root, *path)) {
    return Error("Not a note in the notes folder.");
  }
  if (!force && base::PathExists(*path)) {
    const double now = MTime(*path);
    if (base_mtime > 0 && now != base_mtime) {
      base::DictValue result = Error("conflict");
      result.Set("conflict", true);
      result.Set("mtime", now);
      return result;
    }
  }
  if (!base::CreateDirectory(path->DirName()) ||
      !base::ImportantFileWriter::WriteFileAtomically(*path, text)) {
    return Error("Couldn't save the note.");
  }
  base::DictValue result = Ok();
  result.Set("path", rel);
  result.Set("mtime", MTime(*path));
  return result;
}

base::DictValue CreateEntry(base::FilePath root,
                            std::string folder_rel,
                            std::string name,
                            bool is_dir,
                            std::string text) {
  std::optional<base::FilePath> folder =
      Resolve(root, folder_rel, /*allow_root=*/true);
  if (!folder || !Inside(root, *folder)) {
    return Error("Not in the notes folder.");
  }
  name = CleanName(name);
  if (name.empty()) {
    name = is_dir ? "New Folder" : "Untitled";
  }
  if (!is_dir && !IsNote(base::FilePath::FromUTF8Unsafe(name))) {
    name += ".md";
  }
  if (!base::CreateDirectory(*folder)) {
    return Error("Couldn't create the folder.");
  }
  const base::FilePath path = FreeName(*folder, name);
  if (path.empty()) {
    return Error("Too many files with that name.");
  }
  const bool ok = is_dir ? base::CreateDirectory(path)
                         : base::ImportantFileWriter::WriteFileAtomically(
                               path, text);
  if (!ok) {
    return Error("Couldn't create " + path.BaseName().AsUTF8Unsafe() + ".");
  }
  base::DictValue result = Ok();
  result.Set("path", Rel(root, path));
  result.Set("mtime", MTime(path));
  return result;
}

// Renames or moves `from` to `to` (both relative). Never replaces a file.
base::DictValue MoveEntry(base::FilePath root, std::string from, std::string to) {
  std::optional<base::FilePath> src = Resolve(root, from);
  std::optional<base::FilePath> dst = Resolve(root, to);
  if (!src || !dst || !Inside(root, *src) || !Inside(root, *dst)) {
    return Error("Not in the notes folder.");
  }
  if (!base::PathExists(*src)) {
    return Error("It's gone: was it moved or deleted in Finder?");
  }
  if (*src == *dst) {
    return Ok();
  }
  if (src->IsParent(*dst)) {
    return Error("A folder can't go inside itself.");
  }
  // Renaming a note keeps it a note.
  if (!base::DirectoryExists(*src) && IsNote(*src) && !IsNote(*dst)) {
    dst = dst->AddExtensionASCII("md");
  }
  // Case-only renames are the same file on macOS's usual file system.
  const bool case_only =
      base::ToLowerASCII(src->AsUTF8Unsafe()) ==
      base::ToLowerASCII(dst->AsUTF8Unsafe());
  if (!case_only && base::PathExists(*dst)) {
    return Error(dst->BaseName().AsUTF8Unsafe() + " already exists there.");
  }
  if (!base::CreateDirectory(dst->DirName()) || !base::Move(*src, *dst)) {
    return Error("Couldn't move it.");
  }
  base::DictValue result = Ok();
  result.Set("path", Rel(root, *dst));
  return result;
}

base::DictValue TrashEntry(base::FilePath root, std::string rel) {
  std::optional<base::FilePath> path = Resolve(root, rel);
  if (!path || !Inside(root, *path)) {
    return Error("Not in the notes folder.");
  }
  if (!ParallaxNotesMoveToTrash(*path)) {
    return Error("Couldn't move it to the Trash.");
  }
  return Ok();
}

base::DictValue SaveImage(base::FilePath root,
                          std::string name,
                          std::string base64) {
  std::optional<std::vector<uint8_t>> bytes = base::Base64Decode(base64);
  if (!bytes || bytes->empty() || bytes->size() > kMaxImageBytes) {
    return Error("That image is empty or too big.");
  }
  name = CleanName(name);
  if (name.empty()) {
    name = "image.png";
  }
  const base::FilePath dir = root.Append(kAttachments);
  if (!base::CreateDirectory(dir)) {
    return Error("Couldn't create the Attachments folder.");
  }
  const base::FilePath path = FreeName(dir, name);
  if (path.empty() || !base::WriteFile(path, *bytes)) {
    return Error("Couldn't save the image.");
  }
  base::DictValue result = Ok();
  result.Set("path", Rel(root, path));
  return result;
}

std::string ImageMime(const base::FilePath& path) {
  const std::string ext = base::ToLowerASCII(path.FinalExtension());
  if (ext == ".png") return "image/png";
  if (ext == ".jpg" || ext == ".jpeg") return "image/jpeg";
  if (ext == ".gif") return "image/gif";
  if (ext == ".webp") return "image/webp";
  if (ext == ".avif") return "image/avif";
  if (ext == ".heic") return "image/heic";
  if (ext == ".bmp") return "image/bmp";
  if (ext == ".svg") return "image/svg+xml";
  return std::string();
}

// An image in the notes folder as a data: URL. Images are never served from
// chrome://parallax-notes itself: a file under this origin could script the
// page's chrome.send.
base::DictValue ReadImage(base::FilePath root, std::string rel) {
  std::optional<base::FilePath> path = Resolve(root, rel);
  if (!path || !Inside(root, *path)) {
    return Error("Not in the notes folder.");
  }
  const std::string mime = ImageMime(*path);
  if (mime.empty()) {
    return Error("Not an image.");
  }
  std::string data;
  if (!base::ReadFileToStringWithMaxSize(*path, &data, kMaxImageBytes)) {
    return Error("Couldn't read the image.");
  }
  base::DictValue result = Ok();
  result.Set("url", "data:" + mime + ";base64," + base::Base64Encode(data));
  return result;
}

base::DictValue WriteExport(base::FilePath path, std::string data) {
  if (!base::ImportantFileWriter::WriteFileAtomically(path, data)) {
    return Error("Couldn't write " + path.BaseName().AsUTF8Unsafe() + ".");
  }
  base::DictValue result = Ok();
  result.Set("file", path.AsUTF8Unsafe());
  return result;
}

// Watches the notes folder (and below) on a ThreadPool sequence. FSEvents
// reports the watched folder, not the file, so the page re-lists and
// re-checks the open note on each change.
class FolderWatcher {
 public:
  FolderWatcher(base::FilePath root, base::RepeatingClosure on_change)
      : on_change_(std::move(on_change)) {
    watcher_.Watch(root, base::FilePathWatcher::Type::kRecursive,
                   base::BindRepeating(&FolderWatcher::OnChange,
                                       base::Unretained(this)));
  }

 private:
  void OnChange(const base::FilePath& path, bool error) { on_change_.Run(); }

  base::FilePathWatcher watcher_;
  base::RepeatingClosure on_change_;
};

class NotesHandler;

// Hidden print pages waiting to say they've laid out the note.
std::map<int, base::WeakPtr<NotesHandler>>& PrintJobs() {
  static base::NoDestructor<std::map<int, base::WeakPtr<NotesHandler>>> jobs;
  return *jobs;
}

// Messages, from assistant/notes/app.js. Every call is [id, ...args] and is
// answered with pxNotes.reply(id, value). Pushes pxNotes.event(name, value):
//   changed {}         something in the notes folder changed
//   root {root}        the person picked another notes folder
class NotesHandler : public content::WebUIMessageHandler,
                     public ui::SelectFileDialog::Listener {
 public:
  NotesHandler() = default;
  NotesHandler(const NotesHandler&) = delete;
  NotesHandler& operator=(const NotesHandler&) = delete;
  ~NotesHandler() override {
    if (select_dialog_) {
      select_dialog_->ListenerDestroyed();
    }
    if (print_job_) {
      PrintJobs().erase(print_job_);
    }
  }

  // content::WebUIMessageHandler:
  void RegisterMessages() override {
    auto on = [this](const char* name,
                     void (NotesHandler::*method)(const base::ListValue&)) {
      web_ui()->RegisterMessageCallback(
          name, base::BindRepeating(method, base::Unretained(this)));
    };
    on("ready", &NotesHandler::HandleReady);
    on("list", &NotesHandler::HandleList);
    on("read", &NotesHandler::HandleRead);
    on("write", &NotesHandler::HandleWrite);
    on("create", &NotesHandler::HandleCreate);
    on("move", &NotesHandler::HandleMove);
    on("trash", &NotesHandler::HandleTrash);
    on("saveImage", &NotesHandler::HandleSaveImage);
    on("image", &NotesHandler::HandleImage);
    on("reveal", &NotesHandler::HandleReveal);
    on("chooseFolder", &NotesHandler::HandleChooseFolder);
    on("setLast", &NotesHandler::HandleSetLast);
    on("expand", &NotesHandler::HandleExpand);
    on("openLink", &NotesHandler::HandleOpenLink);
    on("saveAs", &NotesHandler::HandleSaveAs);
    on("exportPdf", &NotesHandler::HandleExportPdf);
    on("revealExport", &NotesHandler::HandleRevealExport);
    on("printReady", &NotesHandler::HandlePrintReady);
    on("close", &NotesHandler::HandleClose);
  }

  void OnJavascriptAllowed() override { Watch(); }

  void OnJavascriptDisallowed() override {
    watcher_.Reset();
    change_timer_.Stop();
    weak_factory_.InvalidateWeakPtrs();
  }

  // The hidden print page has laid out the note: print it to PDF.
  void OnPrintReady(int job) {
#if BUILDFLAG(ENABLE_PRINTING)
    if (job != print_job_ || !print_contents_) {
      return;
    }
    print_timeout_.Stop();
    content::WebContents* contents = print_contents_.get();
    auto params = print_to_pdf::GetPrintPagesParams(
        contents->GetPrimaryMainFrame()->GetLastCommittedURL(),
        /*landscape=*/false, /*display_header_footer=*/false,
        /*print_background=*/true, /*scale=*/1.0,
        /*paper_width=*/std::nullopt, /*paper_height=*/std::nullopt,
        /*margin_top=*/0.7, /*margin_bottom=*/0.7, /*margin_left=*/0.75,
        /*margin_right=*/0.75, /*header_template=*/std::nullopt,
        /*footer_template=*/std::nullopt, /*prefer_css_page_size=*/true,
        /*generate_tagged_pdf=*/true, /*generate_document_outline=*/true);
    auto* manager = NotesPrintManager::FromWebContents(contents);
    if (!std::holds_alternative<printing::mojom::PrintPagesParamsPtr>(
            params) ||
        !manager) {
      FinishPdf(Error("Couldn't set up printing."));
      return;
    }
    manager->PrintToPdf(
        contents->GetPrimaryMainFrame(), std::string(),
        std::move(std::get<printing::mojom::PrintPagesParamsPtr>(params)),
        base::BindOnce(&NotesHandler::OnPdf, weak_factory_.GetWeakPtr()));
#endif
  }

 private:
  enum class Picking { kNone, kFolder, kSave, kPdf };

  Profile* GetProfile() { return Profile::FromWebUI(web_ui()); }
  base::FilePath Root() { return NotesRoot(GetProfile()); }
  BrowserWindowInterface* Browser() {
    return WindowFor(web_ui()->GetWebContents());
  }

  void Reply(int id, base::Value value) {
    if (IsJavascriptAllowed()) {
      CallJavascriptFunction("pxNotes.reply", base::Value(id), value);
    }
  }

  void Event(const std::string& name, base::Value value) {
    if (IsJavascriptAllowed()) {
      CallJavascriptFunction("pxNotes.event", base::Value(name), value);
    }
  }

  // Runs `task` on a MayBlock thread and replies with its result.
  void RunAndReply(int id, base::OnceCallback<base::DictValue()> task) {
    base::ThreadPool::PostTaskAndReplyWithResult(
        FROM_HERE, {base::MayBlock(), base::TaskPriority::USER_VISIBLE},
        std::move(task),
        base::BindOnce(
            [](base::WeakPtr<NotesHandler> self, int id,
               base::DictValue result) {
              if (self) {
                self->Reply(id, base::Value(std::move(result)));
              }
            },
            weak_factory_.GetWeakPtr(), id));
  }

  // Reads [id, string...] into `id` and `out`. False if they don't match.
  static bool Args(const base::ListValue& args,
                   size_t strings,
                   int* id,
                   std::vector<std::string>* out) {
    if (args.size() < strings + 1 || !args[0].is_int()) {
      return false;
    }
    *id = args[0].GetInt();
    for (size_t i = 1; i <= strings; ++i) {
      if (!args[i].is_string()) {
        return false;
      }
      out->push_back(args[i].GetString());
    }
    return true;
  }

  void Watch() {
    watcher_.Reset();
    // Not the hidden print page: it only reads one note.
    if (GURL(web_ui()->GetWebContents()->GetLastCommittedURL()).path() ==
        "/print.html") {
      return;
    }
    auto on_change = base::BindPostTask(
        content::GetUIThreadTaskRunner({}),
        base::BindRepeating(&NotesHandler::OnFolderChanged,
                            weak_factory_.GetWeakPtr()));
    watcher_ = base::SequenceBound<FolderWatcher>(
        base::ThreadPool::CreateSequencedTaskRunner(
            {base::MayBlock(), base::TaskPriority::USER_VISIBLE}),
        Root(), std::move(on_change));
  }

  void OnFolderChanged() {
    // Saves and Finder copies come in bursts.
    change_timer_.Start(FROM_HERE, base::Milliseconds(300),
                        base::BindOnce(&NotesHandler::Event,
                                       base::Unretained(this), "changed",
                                       base::Value(base::DictValue())));
  }

  void HandleReady(const base::ListValue& args) {
    AllowJavascript();
    int id;
    std::vector<std::string> s;
    if (!Args(args, 0, &id, &s)) {
      return;
    }
    const std::string last = GetProfile()->GetPrefs()->GetString(kLastPref);
    base::ThreadPool::PostTaskAndReplyWithResult(
        FROM_HERE, {base::MayBlock(), base::TaskPriority::USER_VISIBLE},
        base::BindOnce(&ListTree, Root()),
        base::BindOnce(
            [](base::WeakPtr<NotesHandler> self, int id, std::string last,
               base::DictValue result) {
              if (!self) {
                return;
              }
              result.Set("last", last);
              result.Set("inPanel", self->InPanel());
              self->Reply(id, base::Value(std::move(result)));
            },
            weak_factory_.GetWeakPtr(), id, last));
  }

  bool InPanel() {
    return NotesWindow::FromWebContents(web_ui()->GetWebContents()) !=
           nullptr;
  }

  void HandleList(const base::ListValue& args) {
    int id;
    std::vector<std::string> s;
    if (Args(args, 0, &id, &s)) {
      RunAndReply(id, base::BindOnce(&ListTree, Root()));
    }
  }

  void HandleRead(const base::ListValue& args) {
    int id;
    std::vector<std::string> s;
    if (Args(args, 1, &id, &s)) {
      RunAndReply(id, base::BindOnce(&ReadNote, Root(), s[0]));
    }
  }

  // [id, rel, text, baseMtime, force]
  void HandleWrite(const base::ListValue& args) {
    int id;
    std::vector<std::string> s;
    if (!Args(args, 2, &id, &s) || args.size() < 5 ||
        !(args[3].is_double() || args[3].is_int())) {
      return;
    }
    const double base_mtime = args[3].GetDouble();
    const bool force = args[4].is_bool() && args[4].GetBool();
    RunAndReply(id, base::BindOnce(&WriteNote, Root(), s[0], s[1], base_mtime,
                                   force));
  }

  // [id, folderRel, name, isDir, text]
  void HandleCreate(const base::ListValue& args) {
    int id;
    std::vector<std::string> s;
    if (!Args(args, 2, &id, &s) || args.size() < 5 || !args[3].is_bool() ||
        !args[4].is_string()) {
      return;
    }
    RunAndReply(id, base::BindOnce(&CreateEntry, Root(), s[0], s[1],
                                   args[3].GetBool(), args[4].GetString()));
  }

  void HandleMove(const base::ListValue& args) {
    int id;
    std::vector<std::string> s;
    if (Args(args, 2, &id, &s)) {
      RunAndReply(id, base::BindOnce(&MoveEntry, Root(), s[0], s[1]));
    }
  }

  void HandleTrash(const base::ListValue& args) {
    int id;
    std::vector<std::string> s;
    if (Args(args, 1, &id, &s)) {
      RunAndReply(id, base::BindOnce(&TrashEntry, Root(), s[0]));
    }
  }

  void HandleSaveImage(const base::ListValue& args) {
    int id;
    std::vector<std::string> s;
    if (Args(args, 2, &id, &s)) {
      RunAndReply(id, base::BindOnce(&SaveImage, Root(), s[0], s[1]));
    }
  }

  void HandleImage(const base::ListValue& args) {
    int id;
    std::vector<std::string> s;
    if (Args(args, 1, &id, &s)) {
      RunAndReply(id, base::BindOnce(&ReadImage, Root(), s[0]));
    }
  }

  void HandleReveal(const base::ListValue& args) {
    int id;
    std::vector<std::string> s;
    if (!Args(args, 1, &id, &s)) {
      return;
    }
    std::optional<base::FilePath> path =
        Resolve(Root(), s[0], /*allow_root=*/true);
    if (path) {
      platform_util::ShowItemInFolder(GetProfile(), *path);
    }
    Reply(id, base::Value(Ok()));
  }

  void HandleSetLast(const base::ListValue& args) {
    int id;
    std::vector<std::string> s;
    if (Args(args, 1, &id, &s) && (s[0].empty() || Resolve(Root(), s[0]))) {
      GetProfile()->GetPrefs()->SetString(kLastPref, s[0]);
    }
  }

  // Opens the note in a tab (from the panel), then closes the panel.
  void HandleExpand(const base::ListValue& args) {
    int id;
    std::vector<std::string> s;
    BrowserWindowInterface* browser = Browser();
    if (!Args(args, 1, &id, &s) || !browser) {
      return;
    }
    GURL url(std::string(kPageURL) + "#" +
             base::EscapeUrlEncodedData(s[0], /*use_plus=*/false));
    NavigateParams params(browser, url, ui::PAGE_TRANSITION_AUTO_BOOKMARK);
    params.disposition = WindowOpenDisposition::NEW_FOREGROUND_TAB;
    Navigate(&params);
    ClosePanel();
  }

  // Links in a note: http(s) and mailto open in a new tab.
  void HandleOpenLink(const base::ListValue& args) {
    int id;
    std::vector<std::string> s;
    BrowserWindowInterface* browser = Browser();
    if (!Args(args, 1, &id, &s) || !browser) {
      return;
    }
    const GURL url(s[0]);
    if (!url.is_valid() ||
        !(url.SchemeIsHTTPOrHTTPS() || url.SchemeIs("mailto"))) {
      return;
    }
    NavigateParams params(browser, url, ui::PAGE_TRANSITION_LINK);
    params.disposition = WindowOpenDisposition::NEW_FOREGROUND_TAB;
    Navigate(&params);
  }

  void HandleClose(const base::ListValue& args) { ClosePanel(); }

  void ClosePanel() {
    BrowserWindowInterface* browser = Browser();
    SidePanelUI* side_panel_ui = browser ? SidePanelUI::From(browser) : nullptr;
    if (InPanel() && side_panel_ui &&
        side_panel_ui->IsSidePanelEntryShowing(SidePanelEntryKey(kEntryId))) {
      side_panel_ui->Close();
    }
  }

  // --- Save panels ---

  bool ShowDialog(int id,
                  Picking picking,
                  ui::SelectFileDialog::Type type,
                  const std::u16string& title,
                  const base::FilePath& suggested,
                  const base::FilePath::StringType& ext) {
    if (select_dialog_) {
      Reply(id, base::Value(Error("Another file panel is open.")));
      return false;
    }
    BrowserWindowInterface* browser = Browser();
    gfx::NativeWindow window = browser && browser->GetWindow()
                                   ? browser->GetWindow()->GetNativeWindow()
                                   : gfx::NativeWindow();
    picking_ = picking;
    picking_id_ = id;
    select_dialog_ = ui::SelectFileDialog::Create(
        this, std::make_unique<ChromeSelectFilePolicy>(
                  web_ui()->GetWebContents()));
    ui::SelectFileDialog::FileTypeInfo types;
    if (!ext.empty()) {
      types.extensions = {{ext}};
    }
    select_dialog_->SelectFile(type, title, suggested,
                               ext.empty() ? nullptr : &types, ext.empty() ? 0 : 1,
                               ext, window);
    return true;
  }

  base::FilePath ExportDir() {
    return DownloadPrefs::FromBrowserContext(GetProfile())->DownloadPath();
  }

  void HandleChooseFolder(const base::ListValue& args) {
    int id;
    std::vector<std::string> s;
    if (Args(args, 0, &id, &s)) {
      ShowDialog(id, Picking::kFolder, ui::SelectFileDialog::SELECT_FOLDER,
                 u"Notes Folder", Root(), base::FilePath::StringType());
    }
  }

  // [id, suggestedName, content]: Export Markdown / HTML.
  void HandleSaveAs(const base::ListValue& args) {
    int id;
    std::vector<std::string> s;
    if (!Args(args, 2, &id, &s)) {
      return;
    }
    const std::string name = CleanName(s[0]);
    if (name.empty()) {
      Reply(id, base::Value(Error("No file name.")));
      return;
    }
    const base::FilePath suggested =
        ExportDir().Append(base::FilePath::FromUTF8Unsafe(name));
    std::string ext = suggested.FinalExtension();
    if (!ext.empty()) {
      ext.erase(0, 1);
    }
    pending_content_ = s[1];
    if (!ShowDialog(id, Picking::kSave,
                    ui::SelectFileDialog::SELECT_SAVEAS_FILE, u"Export Note",
                    suggested, ext)) {
      pending_content_.clear();
    }
  }

  // [id, rel, suggestedName]: lays the saved note out in a hidden page with
  // the print stylesheet and prints it to PDF.
  void HandleExportPdf(const base::ListValue& args) {
#if BUILDFLAG(ENABLE_PRINTING)
    int id;
    std::vector<std::string> s;
    if (!Args(args, 2, &id, &s)) {
      return;
    }
    if (print_contents_) {
      Reply(id, base::Value(Error("Already exporting a PDF.")));
      return;
    }
    if (!Resolve(Root(), s[0])) {
      Reply(id, base::Value(Error("Not in the notes folder.")));
      return;
    }
    pending_rel_ = s[0];
    std::string name = CleanName(s[1]);
    if (name.empty()) {
      name = "Note";
    }
    ShowDialog(id, Picking::kPdf, ui::SelectFileDialog::SELECT_SAVEAS_FILE,
               u"Export as PDF",
               ExportDir().Append(base::FilePath::FromUTF8Unsafe(name))
                   .ReplaceExtension("pdf"),
               "pdf");
#else
    int id;
    std::vector<std::string> s;
    if (Args(args, 0, &id, &s)) {
      Reply(id, base::Value(Error("Printing isn't part of this build.")));
    }
#endif
  }

  void HandlePrintReady(const base::ListValue& args) {
    if (args.empty() || !args[0].is_int()) {
      return;
    }
    auto it = PrintJobs().find(args[0].GetInt());
    if (it == PrintJobs().end()) {
      return;
    }
    base::WeakPtr<NotesHandler> owner = it->second;
    if (owner) {
      // Not synchronously: the owner may delete this page when it's done.
      content::GetUIThreadTaskRunner({})->PostTask(
          FROM_HERE,
          base::BindOnce(&NotesHandler::OnPrintReady, owner, it->first));
    }
  }

  // ui::SelectFileDialog::Listener:
  void FileSelected(const ui::SelectedFileInfo& file, int index) override {
    select_dialog_ = nullptr;
    const Picking picking = std::exchange(picking_, Picking::kNone);
    const int id = picking_id_;
    switch (picking) {
      case Picking::kFolder:
        GetProfile()->GetPrefs()->SetString(kDirPref,
                                            file.path().AsUTF8Unsafe());
        GetProfile()->GetPrefs()->SetString(kLastPref, std::string());
        Watch();
        Reply(id, base::Value(Ok()));
        Event("root", base::Value(file.path().AsUTF8Unsafe()));
        break;
      case Picking::kSave:
        base::ThreadPool::PostTaskAndReplyWithResult(
            FROM_HERE, {base::MayBlock(), base::TaskPriority::USER_VISIBLE},
            base::BindOnce(&WriteExport, file.path(),
                           std::exchange(pending_content_, {})),
            base::BindOnce(&NotesHandler::Exported,
                           weak_factory_.GetWeakPtr(), id, file.path()));
        break;
      case Picking::kPdf:
        StartPdf(id, file.path());
        break;
      case Picking::kNone:
        break;
    }
  }

  void FileSelectionCanceled() override {
    select_dialog_ = nullptr;
    picking_ = Picking::kNone;
    pending_content_.clear();
    base::DictValue result = Error("canceled");
    result.Set("canceled", true);
    Reply(picking_id_, base::Value(std::move(result)));
  }

  void Exported(int id, base::FilePath path, base::DictValue result) {
    if (result.FindBool("ok").value_or(false)) {
      last_export_ = path;
    }
    Reply(id, base::Value(std::move(result)));
  }

  // Shows the file just exported in Finder. Only that file: the page can't
  // ask Finder about anything else outside the notes folder.
  void HandleRevealExport(const base::ListValue& args) {
    if (!last_export_.empty()) {
      platform_util::ShowItemInFolder(GetProfile(), last_export_);
    }
  }

  // --- PDF ---

  void StartPdf(int id, base::FilePath pdf_path) {
#if BUILDFLAG(ENABLE_PRINTING)
    static int next_job = 0;
    print_job_ = ++next_job;
    pdf_id_ = id;
    pdf_path_ = std::move(pdf_path);
    PrintJobs()[print_job_] = weak_factory_.GetWeakPtr();
    print_contents_ = content::WebContents::Create(
        content::WebContents::CreateParams(GetProfile()));
    printing::InitializePrintingForWebContents(print_contents_.get());
    const GURL url(std::string(kPrintURL) + "?job=" +
                   base::NumberToString(print_job_) + "#" +
                   base::EscapeUrlEncodedData(pending_rel_, false));
    print_contents_->GetController().LoadURL(
        url, content::Referrer(), ui::PAGE_TRANSITION_AUTO_TOPLEVEL,
        std::string());
    print_timeout_.Start(
        FROM_HERE, base::Seconds(30),
        base::BindOnce(&NotesHandler::FinishPdf, base::Unretained(this),
                       Error("The note took too long to lay out.")));
#endif
  }

#if BUILDFLAG(ENABLE_PRINTING)
  void OnPdf(print_to_pdf::PdfPrintResult result,
             scoped_refptr<base::RefCountedMemory> data) {
    if (result != print_to_pdf::PdfPrintResult::kPrintSuccess || !data) {
      FinishPdf(Error("Printing failed: " +
                      print_to_pdf::PdfPrintResultToString(result)));
      return;
    }
    base::ThreadPool::PostTaskAndReplyWithResult(
        FROM_HERE, {base::MayBlock(), base::TaskPriority::USER_VISIBLE},
        base::BindOnce(
            [](base::FilePath path, scoped_refptr<base::RefCountedMemory> data) {
              return WriteExport(path, std::string(base::as_string_view(*data)));
            },
            pdf_path_, data),
        base::BindOnce(&NotesHandler::FinishPdf, weak_factory_.GetWeakPtr()));
  }
#endif

  void FinishPdf(base::DictValue result) {
    print_timeout_.Stop();
    if (print_job_) {
      PrintJobs().erase(print_job_);
      print_job_ = 0;
    }
    // Deleted later: this may run inside the print page's own call stack.
    if (print_contents_) {
      content::GetUIThreadTaskRunner({})->DeleteSoon(
          FROM_HERE, std::move(print_contents_));
    }
    Exported(pdf_id_, pdf_path_, std::move(result));
  }

  base::SequenceBound<FolderWatcher> watcher_;
  base::OneShotTimer change_timer_;

  scoped_refptr<ui::SelectFileDialog> select_dialog_;
  Picking picking_ = Picking::kNone;
  int picking_id_ = 0;
  std::string pending_content_;
  std::string pending_rel_;
  base::FilePath last_export_;

  int print_job_ = 0;
  int pdf_id_ = 0;
  base::FilePath pdf_path_;
  std::unique_ptr<content::WebContents> print_contents_;
  base::OneShotTimer print_timeout_;

  base::WeakPtrFactory<NotesHandler> weak_factory_{this};
};

// Serves assistant/notes/* from disk.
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
                    .Append("notes")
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

// One per window, owned by its side panel entry. Keeps the page (and the
// open note) while the panel is closed.
class NotesPanel {
 public:
  explicit NotesPanel(BrowserWindowInterface* browser) : browser_(browser) {}

  std::unique_ptr<views::View> CreateView(SidePanelEntryScope& scope) {
    Profile* const profile = browser_->GetProfile();
    if (!contents_) {
      contents_ = content::WebContents::Create(
          content::WebContents::CreateParams(profile));
      NotesWindow::CreateForWebContents(contents_.get(), browser_);
      Load();
    } else if (contents_->IsCrashed()) {
      Load();
    }
    auto web_view = std::make_unique<views::WebView>(profile);
    web_view->SetWebContents(contents_.get());
    return web_view;
  }

 private:
  void Load() {
    contents_->GetController().LoadURL(GURL(kPanelURL), content::Referrer(),
                                       ui::PAGE_TRANSITION_AUTO_TOPLEVEL,
                                       std::string());
  }

  const raw_ptr<BrowserWindowInterface> browser_;
  std::unique_ptr<content::WebContents> contents_;
};

}  // namespace

ParallaxNotesUIConfig::ParallaxNotesUIConfig()
    : DefaultWebUIConfig(content::kChromeUIScheme, kHost) {}

ParallaxNotesUI::ParallaxNotesUI(content::WebUI* web_ui)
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
  // Images in notes come in as data: URLs (see ReadImage); web images in a
  // note are shown too, like any Markdown viewer.
  source->OverrideContentSecurityPolicy(
      network::mojom::CSPDirectiveName::ImgSrc,
      "img-src 'self' data: blob: https: chrome://theme;");
  source->OverrideContentSecurityPolicy(
      network::mojom::CSPDirectiveName::FontSrc,
      "font-src 'self' chrome://theme;");
  // chrome://theme/colors.css: the window's theme colors as CSS variables.
  content::URLDataSource::Add(profile, std::make_unique<ThemeSource>(profile));
  web_ui->AddMessageHandler(std::make_unique<NotesHandler>());
}

ParallaxNotesUI::~ParallaxNotesUI() = default;

WEB_UI_CONTROLLER_TYPE_IMPL(ParallaxNotesUI)

void ToggleParallaxNotes(BrowserWindowInterface* browser) {
  SidePanelRegistry* const registry = SidePanelRegistry::From(browser);
  SidePanelUI* const side_panel_ui = SidePanelUI::From(browser);
  if (!registry || !side_panel_ui) {
    return;
  }
  const SidePanelEntryKey key(kEntryId);
  if (!registry->GetEntryForKey(key)) {
    auto entry = std::make_unique<SidePanelEntry>(
        SidePanelType::kToolbar, key,
        base::BindRepeating(
            &NotesPanel::CreateView,
            base::Owned(std::make_unique<NotesPanel>(browser))),
        base::BindRepeating([] { return kPanelWidth; }));
    entry->set_should_show_header(false);
    entry->set_should_show_ephemerally_in_toolbar(false);
    registry->Register(std::move(entry));
  }
  side_panel_ui->Toggle(key, SidePanelOpenTrigger::kAppMenu);
}

void OpenParallaxNotesTab(BrowserWindowInterface* browser) {
  NavigateParams params(browser, GURL(kPageURL),
                        ui::PAGE_TRANSITION_AUTO_BOOKMARK);
  params.disposition = WindowOpenDisposition::NEW_FOREGROUND_TAB;
  Navigate(&params);
}
