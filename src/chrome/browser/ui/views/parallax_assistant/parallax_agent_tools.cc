// Copyright 2026 The Parallax Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "chrome/browser/ui/views/parallax_assistant/parallax_agent_tools.h"

#include <algorithm>
#include <utility>
#include <vector>

#include "base/base64.h"
#include "cc/paint/paint_flags.h"
#include "components/keyed_service/core/service_access_type.h"
#include "ui/events/event_constants.h"
#include "ui/gfx/geometry/rect_f.h"
#include "base/files/file_util.h"
#include "base/functional/bind.h"
#include "base/functional/callback_helpers.h"
#include "base/json/json_reader.h"
#include "base/json/json_writer.h"
#include "base/memory/ref_counted.h"
#include "base/no_destructor.h"
#include "base/strings/string_number_conversions.h"
#include "base/strings/string_split.h"
#include "base/strings/string_util.h"
#include "base/strings/utf_string_conversions.h"
#include "base/task/sequenced_task_runner.h"
#include "base/task/thread_pool.h"
#include "base/time/time.h"
#include "chrome/browser/history/history_service_factory.h"
#include "chrome/browser/profiles/profile.h"
#include "chrome/browser/ui/browser_window/public/browser_window_interface.h"
#include "chrome/browser/ui/navigator/browser_navigator.h"
#include "chrome/browser/ui/navigator/browser_navigator_params.h"
#include "chrome/browser/ui/tabs/tab_enums.h"
#include "chrome/browser/ui/tabs/tab_strip_model.h"
#include "chrome/browser/ui/views/parallax_assistant/parallax_agent_frames.h"
#include "chrome/browser/ui/views/parallax_assistant/parallax_assistant_bridge.h"
#include "chrome/common/chrome_isolated_world_ids.h"
#include "chrome/common/webui_url_constants.h"
#include "components/download/public/common/download_item.h"
#include "components/javascript_dialogs/tab_modal_dialog_manager.h"
#include "components/tab_groups/tab_group_color.h"
#include "components/tab_groups/tab_group_id.h"
#include "components/tab_groups/tab_group_visual_data.h"
#include "content/public/browser/download_item_utils.h"
#include "content/public/browser/download_manager.h"
#include "content/public/browser/host_zoom_map.h"
#include "content/public/browser/javascript_dialog_manager.h"
#include "content/public/browser/web_contents_observer.h"
#include "content/public/browser/web_contents_user_data.h"
#include "third_party/blink/public/common/page/page_zoom.h"
#include "components/history/core/browser/history_service.h"
#include "components/history/core/browser/history_types.h"
#include "components/input/native_web_keyboard_event.h"
#include "components/viz/common/frame_sinks/copy_output_result.h"
#include "content/public/browser/navigation_controller.h"
#include "content/public/browser/navigation_entry.h"
#include "content/public/browser/render_frame_host.h"
#include "content/public/browser/render_widget_host.h"
#include "content/public/browser/render_widget_host_view.h"
#include "content/public/browser/web_contents.h"
#include "content/public/common/url_constants.h"
#include "third_party/blink/public/common/input/web_input_event.h"
#include "third_party/blink/public/common/input/web_mouse_event.h"
#include "third_party/skia/include/core/SkBitmap.h"
#include "ui/base/base_window.h"
#include "ui/base/page_transition_types.h"
#include "ui/base/window_open_disposition.h"
#include "ui/events/keycodes/dom/dom_code.h"
#include "ui/events/keycodes/dom/dom_key.h"
#include "ui/events/keycodes/dom/keycode_converter.h"
#include "ui/events/keycodes/keyboard_code_conversion.h"
#include "ui/events/keycodes/keyboard_codes.h"
#include "ui/gfx/canvas.h"
#include "ui/gfx/codec/png_codec.h"
#include "ui/gfx/color_palette.h"
#include "ui/gfx/font_list.h"
#include "ui/gfx/geometry/point_f.h"
#include "ui/gfx/geometry/rect.h"
#include "ui/gfx/image/image_skia.h"
#include "url/gurl.h"

namespace {

using ResultCallback = ParallaxAgentTools::ResultCallback;

// Characters a page view may use, as in Parallax WebKit.
constexpr int kViewLimit = 12000;
constexpr base::TimeDelta kScriptTimeout = base::Seconds(20);
constexpr base::TimeDelta kLoadTimeout = base::Seconds(12);

base::DictValue Error(std::string_view message) {
  base::DictValue error;
  error.Set("ok", false);
  error.Set("error", message);
  return error;
}

base::DictValue Ok() {
  base::DictValue ok;
  ok.Set("ok", true);
  return ok;
}

std::string Str(const base::DictValue& args, std::string_view key) {
  const std::string* value = args.FindString(key);
  return value ? *value : std::string();
}

std::optional<double> Num(const base::DictValue& args, std::string_view key) {
  return args.FindDouble(key);  // FindDouble also reads ints.
}

int Limit(const base::DictValue& args) {
  int value = static_cast<int>(Num(args, "max_chars").value_or(kViewLimit));
  return std::clamp(value, 1000, 40000);
}

bool Flag(const base::DictValue& args, std::string_view key, bool fallback) {
  return args.FindBool(key).value_or(fallback);
}

// The site a tool touches, as the always-allow list keys it: host without
// www., "new-tab" for pages without one, "local-files" for file:.
std::string GrantHost(const GURL& url) {
  if (url.SchemeIsFile()) {
    return "local-files";
  }
  std::string host = url.has_host() ? base::ToLowerASCII(url.host()) : "";
  if (base::StartsWith(host, "www.")) {
    host = host.substr(4);
  }
  if (host.empty() || !url.SchemeIsHTTPOrHTTPS()) {
    return "new-tab";
  }
  return host;
}

// Tools that read or act inside a tab's page. They run only on web pages and
// local files (parallax_agent_frames::IsWebFrame), never on the browser's own
// pages, where a prompt-injected model could change settings, extensions or
// the assistant's own guard and allow lists. Tab tools (select_tab,
// close_tab, navigate, back, forward, reload, stop) still work from any tab,
// so the assistant can leave a New Tab page.
bool NeedsWebPage(const std::string& name) {
  static constexpr const char* kPageTools[] = {
      "read_page", "get_page_text", "find",        "wait",
      "screenshot", "scroll",       "click",       "type_text",
      "select_option", "batch",     "press_key",   "hover",
      "drag",      "upload_file",   "handle_dialog", "watch_tab"};
  for (const char* tool : kPageTools) {
    if (name == tool) {
      return true;
    }
  }
  return false;
}

bool IsWebPage(content::WebContents* contents) {
  return contents &&
         parallax_agent_frames::IsWebFrame(contents->GetPrimaryMainFrame());
}

constexpr char kNotWebPage[] =
    "This tab isn't showing a web page (it's a New Tab page or one of the "
    "browser's own pages), so the assistant can't read or act in it. Open a "
    "web page with navigate or new_tab first.";

// Where back and forward may take a tab: web pages, local files, a blank
// page or the New Tab page. Not into the browser's own pages.
bool MayGoBackTo(const GURL& url) {
  if (url.SchemeIsHTTPOrHTTPS() || url.SchemeIsFile() || url.IsAboutBlank()) {
    return true;
  }
  return url.SchemeIs(content::kChromeUIScheme) &&
         (url.host() == chrome::kChromeUINewTabHost ||
          url.host() == chrome::kChromeUINewTabPageHost ||
          url.host() == chrome::kChromeUINewTabPageThirdPartyHost);
}

// Every piece of text in a tool result, one per line, so the prompt-injection
// guard sees all of it: tab titles, history entries, download names, pop-up
// text, element labels and errors as well as page views. Screenshots are
// pictures and stay out.
void CollectText(const base::DictValue& dict, std::string* out);

void CollectText(const base::Value& value, std::string* out) {
  if (const std::string* text = value.GetIfString()) {
    if (!text->empty()) {
      *out += *text;
      *out += '\n';
    }
  } else if (const base::DictValue* dict = value.GetIfDict()) {
    CollectText(*dict, out);
  } else if (const base::ListValue* list = value.GetIfList()) {
    for (const base::Value& item : *list) {
      CollectText(item, out);
    }
  }
}

void CollectText(const base::DictValue& dict, std::string* out) {
  for (const auto [key, item] : dict) {
    // The view goes first, on its own (see ParallaxAgentTools::Screen).
    if (key != "image_png_base64" && key != "view") {
      CollectText(item, out);
    }
  }
}

std::optional<GURL> HttpURL(const std::string& raw) {
  std::string text(base::TrimWhitespaceASCII(raw, base::TRIM_ALL));
  if (text.empty()) {
    return std::nullopt;
  }
  if (text.find("://") == std::string::npos) {
    text = "https://" + text;
  }
  GURL url(text);
  if (!url.is_valid() || !url.SchemeIsHTTPOrHTTPS()) {
    return std::nullopt;
  }
  return url;
}

// assistant/agent/*.js, read once.
struct AgentScripts {
  bool loaded = false;
  std::string snapshot;
  std::string prelude;
  std::string tools;
};

AgentScripts& Scripts() {
  static base::NoDestructor<AgentScripts> scripts;
  return *scripts;
}

AgentScripts LoadScripts(base::FilePath fallback) {
  const base::FilePath dir =
      ParallaxAssistantBridge::ResolveResourcesDir(fallback).Append("agent");
  AgentScripts out;
  base::ReadFileToString(dir.Append("page_snapshot.js"), &out.snapshot);
  base::ReadFileToString(dir.Append("prelude.js"), &out.prelude);
  base::ReadFileToString(dir.Append("tools.js"), &out.tools);
  out.loaded = !out.tools.empty() && !out.prelude.empty();
  return out;
}

void EnsureScripts(base::OnceClosure then) {
  if (Scripts().loaded) {
    std::move(then).Run();
    return;
  }
  base::ThreadPool::PostTaskAndReplyWithResult(
      FROM_HERE, {base::MayBlock(), base::TaskPriority::USER_BLOCKING},
      base::BindOnce(&LoadScripts,
                     ParallaxAssistantBridge::SourceFallbackDir()),
      base::BindOnce(
          [](base::OnceClosure then, AgentScripts scripts) {
            if (scripts.loaded) {
              Scripts() = std::move(scripts);
            }
            std::move(then).Run();
          },
          std::move(then)));
}

using SharedResult = base::RefCountedData<ResultCallback>;

void Answer(scoped_refptr<SharedResult> shared, base::DictValue value) {
  if (shared->data) {
    std::move(shared->data).Run(std::move(value));
  }
}

// Waits until the tab stops loading (or 12 s), then a moment for paint.
void WaitForLoad(base::WeakPtr<content::WebContents> contents,
                 base::TimeTicks deadline,
                 base::OnceClosure done) {
  if (!contents || !contents->IsLoading() ||
      base::TimeTicks::Now() >= deadline) {
    base::SequencedTaskRunner::GetCurrentDefault()->PostDelayedTask(
        FROM_HERE, std::move(done), base::Milliseconds(150));
    return;
  }
  base::SequencedTaskRunner::GetCurrentDefault()->PostDelayedTask(
      FROM_HERE,
      base::BindOnce(&WaitForLoad, contents, deadline, std::move(done)),
      base::Milliseconds(150));
}

int ModifierFlags(const std::string& joined) {
  int flags = 0;
  for (const std::string& part : base::SplitString(
           base::ToLowerASCII(joined), "+", base::TRIM_WHITESPACE,
           base::SPLIT_WANT_NONEMPTY)) {
    if (part == "cmd" || part == "command" || part == "meta") {
      flags |= blink::WebInputEvent::kMetaKey;
    } else if (part == "ctrl" || part == "control") {
      flags |= blink::WebInputEvent::kControlKey;
    } else if (part == "alt" || part == "option" || part == "opt") {
      flags |= blink::WebInputEvent::kAltKey;
    } else if (part == "shift") {
      flags |= blink::WebInputEvent::kShiftKey;
    }
  }
  return flags;
}

// The tab's widget for real input events. Nothing when the tab no longer
// shows a web page: it may have moved since the tool was approved, and input
// must never reach a browser page.
content::RenderWidgetHost* WidgetOf(content::WebContents* contents) {
  if (!IsWebPage(contents)) {
    return nullptr;
  }
  content::RenderWidgetHostView* view = contents->GetRenderWidgetHostView();
  return view ? view->GetRenderWidgetHost() : nullptr;
}

void SendMouse(content::RenderWidgetHost* widget,
               blink::WebInputEvent::Type type,
               const gfx::PointF& point,
               blink::WebMouseEvent::Button button,
               int click_count,
               int modifiers) {
  if (type == blink::WebInputEvent::Type::kMouseDown) {
    modifiers |= button == blink::WebMouseEvent::Button::kRight
                     ? blink::WebInputEvent::kRightButtonDown
                     : blink::WebInputEvent::kLeftButtonDown;
  }
  gfx::PointF screen = point;
  if (content::RenderWidgetHostView* view = widget->GetView()) {
    screen += view->GetViewBounds().OffsetFromOrigin();
  }
  blink::WebMouseEvent event(type, point, screen, button, click_count,
                             modifiers, base::TimeTicks::Now());
  widget->ForwardMouseEvent(event);
}

struct KeySpec {
  ui::DomKey key;
  ui::DomCode code = ui::DomCode::NONE;
  ui::KeyboardCode vkey = ui::VKEY_UNKNOWN;
  char16_t text = 0;
};

// "Enter", "PageDown", "a", "cmd+z" (the last part). Nothing for keys
// Parallax doesn't know.
std::optional<KeySpec> KeyFor(const std::string& raw, int flags) {
  static const struct {
    const char* name;
    const char* code;
  } kNamed[] = {
      {"enter", "Enter"},         {"return", "Enter"},
      {"tab", "Tab"},             {"escape", "Escape"},
      {"esc", "Escape"},          {"backspace", "Backspace"},
      {"delete", "Delete"},       {"arrowdown", "ArrowDown"},
      {"down", "ArrowDown"},      {"arrowup", "ArrowUp"},
      {"up", "ArrowUp"},          {"arrowleft", "ArrowLeft"},
      {"left", "ArrowLeft"},      {"arrowright", "ArrowRight"},
      {"right", "ArrowRight"},    {"home", "Home"},
      {"end", "End"},             {"pageup", "PageUp"},
      {"page up", "PageUp"},      {"pagedown", "PageDown"},
      {"page down", "PageDown"},  {"space", "Space"},
      {" ", "Space"},
  };
  const std::string lower = base::ToLowerASCII(raw);
  for (const auto& named : kNamed) {
    if (lower == named.name) {
      KeySpec spec;
      spec.code = ui::KeycodeConverter::CodeStringToDomCode(named.code);
      int ui_flags = (flags & blink::WebInputEvent::kShiftKey)
                         ? ui::EF_SHIFT_DOWN
                         : ui::EF_NONE;
      if (!ui::DomCodeToUsLayoutDomKey(spec.code, ui_flags, &spec.key,
                                       &spec.vkey)) {
        return std::nullopt;
      }
      if (spec.code == ui::DomCode::ENTER) {
        spec.text = '\r';
      } else if (spec.code == ui::DomCode::SPACE) {
        spec.text = ' ';
      } else if (spec.code == ui::DomCode::TAB) {
        spec.text = '\t';
      }
      return spec;
    }
  }
  std::u16string text = base::UTF8ToUTF16(raw);
  if (text.size() != 1) {
    return std::nullopt;
  }
  KeySpec spec;
  char16_t c = text[0];
  spec.key = ui::DomKey::FromCharacter(c);
  spec.text = c;
  if (base::IsAsciiAlpha(c)) {
    spec.vkey = static_cast<ui::KeyboardCode>(ui::VKEY_A +
                                              (base::ToLowerASCII(c) - 'a'));
  } else if (base::IsAsciiDigit(c)) {
    spec.vkey = static_cast<ui::KeyboardCode>(ui::VKEY_0 + (c - '0'));
  }
  if (spec.vkey != ui::VKEY_UNKNOWN) {
    spec.code = ui::UsLayoutKeyboardCodeToDomCode(spec.vkey);
  }
  return spec;
}

void SendKey(content::RenderWidgetHost* widget,
             const KeySpec& spec,
             int modifiers) {
  auto make = [&](blink::WebInputEvent::Type type) {
    input::NativeWebKeyboardEvent event(type, modifiers,
                                        base::TimeTicks::Now());
    event.dom_key = spec.key;
    event.dom_code = static_cast<int>(spec.code);
    event.native_key_code = ui::KeycodeConverter::DomCodeToNativeKeycode(
        spec.code);
    event.windows_key_code = spec.vkey;
    // Keeps the key inside the page: with this set, RenderWidgetHostImpl
    // neither pre-handles it as a browser shortcut nor passes it to the
    // browser when the page leaves it unhandled, so cmd+L, cmd+, cmd+W,
    // cmd+Q and the like never reach the window. Don't remove it.
    event.skip_if_unhandled = true;
    if (spec.text && type != blink::WebInputEvent::Type::kKeyUp) {
      event.text[0] = spec.text;
      event.unmodified_text[0] = spec.text;
    }
    return event;
  };
  widget->ForwardKeyboardEvent(make(blink::WebInputEvent::Type::kRawKeyDown));
  // Text only for plain keys: cmd/ctrl combos are commands, not typing.
  const bool command = modifiers & (blink::WebInputEvent::kMetaKey |
                                    blink::WebInputEvent::kControlKey);
  if (spec.text && !command) {
    widget->ForwardKeyboardEvent(make(blink::WebInputEvent::Type::kChar));
  }
  widget->ForwardKeyboardEvent(make(blink::WebInputEvent::Type::kKeyUp));
}

std::string PngBase64(const SkBitmap& bitmap) {
  std::optional<std::vector<uint8_t>> png =
      gfx::PNGCodec::EncodeBGRASkBitmap(bitmap, /*discard_transparency=*/true);
  return png ? base::Base64Encode(*png) : std::string();
}

// Draws each ref's box with its number (12 for ref_12), as WebKit's marked
// screenshot does. Boxes come in CSS pixels; `scale` turns them into the
// bitmap's pixels.
SkBitmap MarkBoxes(const SkBitmap& source,
                   const base::ListValue& boxes,
                   float scale) {
  gfx::Canvas canvas(gfx::Size(source.width(), source.height()), 1.0f,
                     /*is_opaque=*/true);
  canvas.DrawImageInt(gfx::ImageSkia::CreateFrom1xBitmap(source), 0, 0);
  const SkColor color = SkColorSetRGB(0xE8, 0x33, 0x6D);
  const gfx::FontList font = gfx::FontList().DeriveWithSizeDelta(-1);
  for (const base::Value& value : boxes) {
    const base::DictValue* box = value.GetIfDict();
    if (!box) {
      continue;
    }
    gfx::Rect rect(static_cast<int>(box->FindDouble("x").value_or(0) * scale),
                   static_cast<int>(box->FindDouble("y").value_or(0) * scale),
                   static_cast<int>(box->FindDouble("w").value_or(0) * scale),
                   static_cast<int>(box->FindDouble("h").value_or(0) * scale));
    if (rect.width() < 2 || rect.height() < 2) {
      continue;
    }
    cc::PaintFlags stroke;
    stroke.setStyle(cc::PaintFlags::kStroke_Style);
    stroke.setStrokeWidth(2);
    stroke.setColor(color);
    canvas.DrawRect(gfx::RectF(rect), stroke);
    const std::string* ref = box->FindString("ref");
    if (!ref) {
      continue;
    }
    std::u16string number = base::UTF8ToUTF16(
        base::StartsWith(*ref, "ref_") ? ref->substr(4) : *ref);
    gfx::Rect label(rect.x(), std::max(0, rect.y() - 14),
                    static_cast<int>(number.size()) * 7 + 6, 14);
    canvas.FillRect(label, color);
    canvas.DrawStringRect(number, font, SK_ColorWHITE,
                          gfx::Rect(label.x() + 3, label.y(), label.width(),
                                    label.height()));
  }
  return canvas.GetBitmap();
}

// A number for a tab's WebContents that is never reused. AgentDialogs keys
// its state by it, not by the WebContents address, so state left from a
// closed tab can never attach to a new one that lands at the same address.
// The state goes when the WebContents does (see ~AgentDialogKey).
class AgentDialogKey : public content::WebContentsUserData<AgentDialogKey> {
 public:
  ~AgentDialogKey() override;

  static int For(content::WebContents* contents) {
    CreateForWebContents(contents);
    return FromWebContents(contents)->id_;
  }

 private:
  friend class content::WebContentsUserData<AgentDialogKey>;
  explicit AgentDialogKey(content::WebContents* contents)
      : content::WebContentsUserData<AgentDialogKey>(*contents),
        id_(++next_id_) {}

  static inline int next_id_ = 0;
  const int id_;
  WEB_CONTENTS_USER_DATA_KEY_DECL();
};

WEB_CONTENTS_USER_DATA_KEY_IMPL(AgentDialogKey);

// Page pop-ups (alert, confirm, prompt, "Leave this page?") on a tab the
// assistant is acting on, as in Parallax WebKit's AgentDialogs.swift. While a
// pop-up is open the page's script is paused, so every page tool would hang
// until someone answered it. Parallax holds the pop-up instead of showing it:
// the tool that opened it returns at once with the pop-up's text, other page
// tools on that tab are refused, and the assistant answers with
// handle_dialog. If it doesn't (its turn ends, or two minutes pass), the
// person gets the normal dialog, so a page is never left waiting.
class AgentDialogs {
 public:
  // A pop-up after a real click (events arrive later) still belongs to the
  // assistant for this long.
  static constexpr base::TimeDelta kGrace = base::Milliseconds(1500);
  static constexpr base::TimeDelta kHandOverAfter = base::Seconds(120);

  struct Pending {
    std::string kind;  // alert, confirm, prompt, beforeunload
    std::u16string message;
    std::u16string default_text;
    std::string site;
    content::GlobalRenderFrameHostId frame;
    std::optional<content::JavaScriptDialogType> type;
    bool is_reload = false;
    content::JavaScriptDialogManager::DialogClosedCallback callback;
    int serial = 0;

    base::DictValue Json() const {
      base::DictValue body;
      body.Set("type", kind);
      body.Set("message", base::UTF16ToUTF8(message).substr(0, 1000));
      body.Set("site", site);
      if (kind == "prompt") {
        body.Set("default", default_text);
      }
      return body;
    }

    // One line for the model.
    std::string Line() const {
      std::string what = kind == "alert"     ? "an alert"
                         : kind == "confirm" ? "a confirm box (OK / Cancel)"
                         : kind == "prompt"  ? "a prompt asking for text"
                                             : "“Leave this page? Changes you "
                                               "made may not be saved.” "
                                               "(Leave / Stay)";
      std::string text = base::UTF16ToUTF8(message).substr(0, 300);
      return site + " opened " + what +
             (text.empty() ? std::string() : ": “" + text + "”") +
             ". The page is paused until it is answered. Answer with "
             "handle_dialog (accept true or false). Ask the person first if "
             "accepting would buy, delete, send or leave unsaved work.";
    }
  };

  static AgentDialogs& Get() {
    static base::NoDestructor<AgentDialogs> dialogs;
    return *dialogs;
  }

  void BeginAction(content::WebContents* contents) {
    Install();
    ++acting_[AgentDialogKey::For(contents)];
  }

  void EndAction(content::WebContents* contents) {
    const int key = AgentDialogKey::For(contents);
    auto it = acting_.find(key);
    if (it != acting_.end() && --it->second <= 0) {
      acting_.erase(it);
    }
    last_[key] = base::TimeTicks::Now();
  }

  const Pending* PendingFor(content::WebContents* contents) const {
    auto it = held_.find(AgentDialogKey::For(contents));
    return it == held_.end() ? nullptr : &it->second->pending;
  }

  int SerialFor(content::WebContents* contents) const {
    const Pending* pending = PendingFor(contents);
    return pending ? pending->serial : 0;
  }

  // The tab's WebContents is going away: everything kept for it goes too.
  void ForgetAll(int key) {
    held_.erase(key);
    acting_.erase(key);
    last_.erase(key);
  }

  // Answers the page. Nothing when no pop-up is held on `contents`.
  std::optional<Pending> Answer(content::WebContents* contents,
                                bool accept,
                                const std::string* text) {
    std::unique_ptr<Holder> holder = Take(contents);
    if (!holder) {
      return std::nullopt;
    }
    Pending pending = std::move(holder->pending);
    std::u16string input =
        text ? base::UTF8ToUTF16(*text) : pending.default_text;
    std::move(pending.callback).Run(accept, accept ? input : std::u16string());
    return pending;
  }

  // Shows a held pop-up to the person, as it would have shown.
  void HandOver(content::WebContents* contents) {
    std::unique_ptr<Holder> holder = Take(contents);
    if (!holder) {
      return;
    }
    Pending& pending = holder->pending;
    auto* manager =
        javascript_dialogs::TabModalDialogManager::FromWebContents(contents);
    content::RenderFrameHost* frame =
        content::RenderFrameHost::FromID(pending.frame);
    if (!manager || !frame) {
      std::move(pending.callback).Run(false, std::u16string());
      return;
    }
    // Exactly one of the two runs: the dialog's, or ours when it was
    // suppressed (a background tab's confirm).
    auto [shown, fallback] = base::SplitOnceCallback(std::move(pending.callback));
    handing_over_ = true;
    bool suppressed = false;
    if (pending.type) {
      manager->RunJavaScriptDialog(contents, frame, *pending.type,
                                   pending.message, pending.default_text,
                                   std::move(shown), &suppressed);
    } else {
      manager->RunBeforeUnloadDialog(contents, frame, pending.is_reload,
                                     std::move(shown));
    }
    handing_over_ = false;
    if (suppressed) {
      std::move(fallback).Run(false, std::u16string());
    }
  }

 private:
  friend class base::NoDestructor<AgentDialogs>;

  // Keeps a held pop-up's answer safe if the page or tab goes away first.
  class Holder : public content::WebContentsObserver {
   public:
    Holder(content::WebContents* contents, Pending pending)
        : content::WebContentsObserver(contents),
          pending(std::move(pending)) {}

    using content::WebContentsObserver::Observe;
    ~Holder() override {
      if (pending.callback) {
        std::move(pending.callback).Run(false, std::u16string());
      }
    }

    void RenderFrameDeleted(content::RenderFrameHost* frame) override {
      if (frame->GetGlobalId() == pending.frame) {
        Drop();
      }
    }
    void WebContentsDestroyed() override { Drop(); }

    Pending pending;

   private:
    void Drop() {
      const int key = AgentDialogKey::For(web_contents());
      if (pending.callback) {
        std::move(pending.callback).Run(false, std::u16string());
      }
      Observe(nullptr);
      // Not now: this holder is still in held_.
      base::SequencedTaskRunner::GetCurrentDefault()->PostTask(
          FROM_HERE, base::BindOnce(
                         [](int key, int serial) {
                           AgentDialogs::Get().Forget(key, serial);
                         },
                         key, pending.serial));
    }
  };

  AgentDialogs() = default;

  void Install() {
    if (installed_) {
      return;
    }
    installed_ = true;
    javascript_dialogs::TabModalDialogManager::SetParallaxHold(
        base::BindRepeating(&AgentDialogs::Hold, base::Unretained(this)));
  }

  bool Holding(content::WebContents* contents) const {
    const int key = AgentDialogKey::For(contents);
    if (acting_.contains(key)) {
      return true;
    }
    auto it = last_.find(key);
    return it != last_.end() &&
           base::TimeTicks::Now() - it->second < kGrace;
  }

  bool Hold(content::WebContents* contents,
            content::RenderFrameHost* frame,
            std::optional<content::JavaScriptDialogType> type,
            const std::u16string& message,
            const std::u16string& default_text,
            bool is_reload,
            content::JavaScriptDialogManager::DialogClosedCallback& callback) {
    const int key = AgentDialogKey::For(contents);
    if (handing_over_ || !Holding(contents) || held_.contains(key)) {
      return false;
    }
    Pending pending;
    pending.kind = !type ? "beforeunload"
                   : *type == content::JAVASCRIPT_DIALOG_TYPE_ALERT ? "alert"
                   : *type == content::JAVASCRIPT_DIALOG_TYPE_CONFIRM
                       ? "confirm"
                       : "prompt";
    pending.message = message;
    pending.default_text = default_text;
    pending.site = parallax_agent_frames::HostOf(frame);
    if (pending.site.empty()) {
      pending.site = "The page";
    }
    pending.frame = frame->GetGlobalId();
    pending.type = type;
    pending.is_reload = is_reload;
    pending.callback = std::move(callback);
    pending.serial = ++serial_;
    const int serial = pending.serial;
    held_[key] = std::make_unique<Holder>(contents, std::move(pending));
    base::SequencedTaskRunner::GetCurrentDefault()->PostDelayedTask(
        FROM_HERE,
        base::BindOnce(
            [](base::WeakPtr<content::WebContents> contents, int serial) {
              AgentDialogs& dialogs = AgentDialogs::Get();
              if (contents && dialogs.SerialFor(contents.get()) == serial) {
                dialogs.HandOver(contents.get());
              }
            },
            contents->GetWeakPtr(), serial),
        kHandOverAfter);
    return true;
  }

  std::unique_ptr<Holder> Take(content::WebContents* contents) {
    auto it = held_.find(AgentDialogKey::For(contents));
    if (it == held_.end()) {
      return nullptr;
    }
    std::unique_ptr<Holder> holder = std::move(it->second);
    held_.erase(it);
    holder->Observe(nullptr);
    return holder;
  }

  void Forget(int key, int serial) {
    auto it = held_.find(key);
    if (it != held_.end() && it->second->pending.serial == serial) {
      held_.erase(it);
    }
    acting_.erase(key);
    last_.erase(key);
  }

  bool installed_ = false;
  bool handing_over_ = false;
  int serial_ = 0;
  // By AgentDialogKey.
  std::map<int, int> acting_;
  std::map<int, base::TimeTicks> last_;
  std::map<int, std::unique_ptr<Holder>> held_;
};

AgentDialogKey::~AgentDialogKey() {
  AgentDialogs::Get().ForgetAll(id_);
}

// After a page action: the pop-up the page opened during it, if any, goes
// into the result (the script's own reply never came).
void FinishAction(base::WeakPtr<content::WebContents> contents,
                  int serial_before,
                  ParallaxAgentTools::ResultCallback done,
                  base::DictValue result) {
  if (contents) {
    AgentDialogs& dialogs = AgentDialogs::Get();
    dialogs.EndAction(contents.get());
    const AgentDialogs::Pending* open = dialogs.PendingFor(contents.get());
    if (open && open->serial != serial_before) {
      if (!result.Find("steps") &&
          (result.FindBool("ok") != true ||
           result.FindBool("interrupted").value_or(false))) {
        base::DictValue kept;
        kept.Set("ok", true);
        for (const char* key : {"target", "ref", "tab", "url"}) {
          if (const base::Value* value = result.Find(key)) {
            kept.Set(key, value->Clone());
          }
        }
        result = std::move(kept);
      }
      result.Remove("interrupted");
      result.Set("dialog", open->Json());
      result.Set("note", open->Line());
      if (const std::string* view = result.FindString("view")) {
        result.Set("view", "(Groyp Surfer: " + open->Line() + ")\n\n" + *view);
      }
    }
  }
  std::move(done).Run(std::move(result));
}

// Tools that need the page's script or a repaint, which a pop-up holds up.
bool PausedByDialog(const std::string& name) {
  if (name == "handle_dialog") {
    return false;
  }
  static constexpr const char* kPaused[] = {
      "navigate", "back",   "forward",       "reload",    "stop",
      "read_page", "get_page_text", "find",  "wait",      "screenshot",
      "scroll",   "click",  "type_text",     "select_option", "batch",
      "press_key", "hover", "drag",          "upload_file", "watch_tab"};
  for (const char* paused : kPaused) {
    if (name == paused) {
      return true;
    }
  }
  return false;
}

}  // namespace

// static
std::string ParallaxAgentTools::AccessOf(const std::string& name) {
  static const struct {
    const char* name;
    const char* access;
  } kTools[] = {
      {"status", "info"},          {"list_tabs", "listing"},
      {"search_history", "listing"}, {"select_tab", "info"},
      {"stop", "info"},            {"new_tab", "act"},
      {"close_tab", "act"},        {"navigate", "act"},
      {"back", "act"},             {"forward", "act"},
      {"reload", "act"},           {"read_page", "read"},
      {"get_page_text", "read"},   {"find", "read"},
      {"wait", "read"},            {"screenshot", "read"},
      {"scroll", "act"},           {"click", "act"},
      {"type_text", "act"},        {"select_option", "act"},
      {"batch", "act"},            {"press_key", "act"},
      {"hover", "act"},            {"drag", "act"},
      {"group_tabs", "act"},       {"downloads", "listing"},
      {"upload_file", "act"},      {"handle_dialog", "act"},
      {"watch_tab", "read"},       {"list_watches", "info"},
      {"stop_watch", "info"},
  };
  for (const auto& tool : kTools) {
    if (name == tool.name) {
      return tool.access;
    }
  }
  return "";
}

ParallaxAgentTools::ParallaxAgentTools(BrowserWindowInterface* browser,
                                       Delegate* delegate)
    : browser_(browser), delegate_(delegate) {}

ParallaxAgentTools::~ParallaxAgentTools() = default;

tabs::TabInterface* ParallaxAgentTools::ActiveTab() {
  return browser_->GetActiveTabInterface();
}

void ParallaxAgentTools::SetBlockedSites(std::vector<std::string> sites) {
  blocked_ = std::move(sites);
}

ParallaxAgentTools::Turn* ParallaxAgentTools::TurnFor(const std::string& turn) {
  auto it = turns_.find(turn);
  return it == turns_.end() ? nullptr : &it->second;
}

std::string ParallaxAgentTools::TurnOf(const base::DictValue& args) const {
  const std::string* turn = args.FindString("__turn");
  return turn ? *turn : last_turn_;
}

void ParallaxAgentTools::BeginTurn(const std::string& turn) {
  Turn& state = turns_[turn];
  state.opened.clear();
  last_turn_ = turn;
  tabs::TabInterface* active = ActiveTab();
  // Another task already drives the tab on screen: this one gets a
  // background tab of its own.
  bool claimed = false;
  for (const auto& [id, other] : turns_) {
    if (id != turn && other.working && other.working.get() == active) {
      claimed = true;
    }
  }
  if (active && !claimed) {
    state.working = active->GetWeakPtr();
    return;
  }
  NavigateParams params(browser_, GURL("chrome://newtab/"),
                        ui::PAGE_TRANSITION_TYPED);
  params.disposition = WindowOpenDisposition::NEW_BACKGROUND_TAB;
  ::Navigate(&params);
  tabs::TabInterface* tab =
      params.navigated_or_inserted_contents
          ? tabs::TabInterface::MaybeGetFromContents(
                params.navigated_or_inserted_contents)
          : nullptr;
  state.working = tab ? tab->GetWeakPtr() : nullptr;
  if (tab) {
    state.opened.insert(tab->GetHandle());
  }
}

void ParallaxAgentTools::EndTurn(const std::string& turn) {
  auto it = turns_.find(turn);
  if (it == turns_.end()) {
    return;
  }
  Turn state = std::move(it->second);
  turns_.erase(it);
  if (last_turn_ == turn) {
    last_turn_ = turns_.empty() ? std::string() : turns_.rbegin()->first;
  }
  // A pop-up the assistant left unanswered shows to the person.
  if (state.working && state.working->GetContents()) {
    AgentDialogs::Get().HandOver(state.working->GetContents());
  }
  TabStripModel* strip = browser_->GetTabStripModel();
  if (!strip) {
    return;
  }
  // Research tabs close. The tab it finished in stays, and so does any tab
  // the person is looking at or another task works in.
  for (const tabs::TabHandle& handle : state.opened) {
    tabs::TabInterface* tab = handle.Get();
    if (!tab || tab == state.working.get() || tab->IsActivated()) {
      continue;
    }
    bool in_use = false;
    for (const auto& [id, other] : turns_) {
      in_use |= other.working.get() == tab;
    }
    if (in_use) {
      continue;
    }
    if (tab->GetContents()) {
      AgentDialogs::Get().HandOver(tab->GetContents());
    }
    int index = strip->GetIndexOfTab(tab);
    if (index != TabStripModel::kNoTab && strip->count() > 1) {
      strip->CloseWebContentsAt(index, TabCloseTypes::CLOSE_NONE);
    }
  }
}

void ParallaxAgentTools::SelectedText(
    base::OnceCallback<void(std::string)> done) {
  tabs::TabInterface* tab = ActiveTab();
  const GURL url = tab ? tab->GetURL() : GURL();
  if (!tab || !tab->GetContents() ||
      !(url.SchemeIsHTTPOrHTTPS() || url.SchemeIsFile())) {
    std::move(done).Run(std::string());
    return;
  }
  EnsureScripts(base::BindOnce(
      [](base::WeakPtr<ParallaxAgentTools> self,
         base::WeakPtr<tabs::TabInterface> tab,
         base::OnceCallback<void(std::string)> done) {
        if (!self || !tab || !tab->GetContents()) {
          std::move(done).Run(std::string());
          return;
        }
        content::WebContents* contents = tab->GetContents();
        content::RenderFrameHost* focused = contents->GetFocusedFrame();
        self->RunScriptIn(
            focused ? focused : contents->GetPrimaryMainFrame(), "selection",
            base::DictValue(),
            base::BindOnce(
                [](base::OnceCallback<void(std::string)> done,
                   base::DictValue result) {
                  std::string text;
                  if (const std::string* raw = result.FindString("text")) {
                    text = base::CollapseWhitespaceASCII(*raw, true);
                  }
                  std::move(done).Run(text.substr(0, 2000));
                },
                std::move(done)));
      },
      weak_factory_.GetWeakPtr(), tab->GetWeakPtr(), std::move(done)));
}

tabs::TabInterface* ParallaxAgentTools::FindTab(const std::string& id) {
  TabStripModel* strip = browser_->GetTabStripModel();
  for (int i = 0; strip && i < strip->count(); ++i) {
    if (TabId(strip->GetTabAtIndex(i)) == id) {
      return strip->GetTabAtIndex(i);
    }
  }
  return nullptr;
}

bool ParallaxAgentTools::HasTab(const std::string& tab_id) {
  return FindTab(tab_id) != nullptr;
}

bool ParallaxAgentTools::RevealTab(const std::string& tab_id) {
  tabs::TabInterface* tab = FindTab(tab_id);
  TabStripModel* strip = browser_->GetTabStripModel();
  if (!tab || !strip) {
    return false;
  }
  strip->ActivateTabAt(strip->GetIndexOfTab(tab));
  if (tab->GetContents()) {
    tab->GetContents()->Focus();
  }
  return true;
}

void ParallaxAgentTools::WatchRead(const std::string& tab_id,
                                   ResultCallback done) {
  tabs::TabInterface* tab = FindTab(tab_id);
  if (!tab || !tab->GetContents()) {
    std::move(done).Run(Error("The tab was closed"));
    return;
  }
  const GURL url = tab->GetURL();
  if (!IsWebPage(tab->GetContents())) {
    std::move(done).Run(Error("The tab no longer shows a web page."));
    return;
  }
  if (parallax_agent_frames::IsBlocked(GrantHost(url), blocked_)) {
    std::move(done).Run(
        Error("Paused: the assistant may not read " + GrantHost(url)));
    return;
  }
  content::WebContents* contents = tab->GetContents();
  // Nothing the person is watching or listening to restarts.
  const bool in_front = tab->IsActivated() &&
                        browser_->GetWindow() &&
                        browser_->GetWindow()->IsActive();
  const bool playing = contents->IsCurrentlyAudible();
  const bool reload = !in_front && !playing && !contents->IsLoading();
  if (reload) {
    contents->GetController().Reload(content::ReloadType::NORMAL, false);
  }
  auto read = base::BindOnce(
      [](base::WeakPtr<ParallaxAgentTools> self,
         base::WeakPtr<tabs::TabInterface> tab, ResultCallback done) {
        if (!self || !tab || !tab->GetContents()) {
          std::move(done).Run(Error("The tab was closed"));
          return;
        }
        // A background tab doesn't lay out fully while hidden: keep it awake
        // while it is read.
        content::WebContents* contents = tab->GetContents();
        auto awake = std::make_unique<base::ScopedClosureRunner>(
            contents->IncrementCapturerCount(gfx::Size(), /*stay_hidden=*/true,
                                             /*stay_awake=*/true,
                                             /*is_activity=*/false));
        base::DictValue args;
        args.Set("maxChars", 20000);
        args.Set("all", true);
        args.Set("links", false);
        parallax_agent_frames::Markdown(
            contents, self->Runner(), self->blocked_, std::move(args),
            base::BindOnce(
                [](base::WeakPtr<tabs::TabInterface> tab,
                   std::unique_ptr<base::ScopedClosureRunner> awake,
                   ResultCallback done, base::DictValue result) {
                  awake.reset();
                  result.Remove("hidden");
                  if (tab) {
                    result.Set("title", tab->GetTitle());
                    result.Set("url", tab->GetURL().spec());
                    result.Set("host", GrantHost(tab->GetURL()));
                  }
                  std::move(done).Run(std::move(result));
                },
                tab, std::move(awake), std::move(done)));
      },
      weak_factory_.GetWeakPtr(), tab->GetWeakPtr(), std::move(done));
  if (!reload) {
    EnsureScripts(std::move(read));
    return;
  }
  // Pages that fill in after load (a live badge, a feed) need a moment.
  EnsureScripts(base::BindOnce(
      [](base::WeakPtr<content::WebContents> contents, base::OnceClosure read) {
        base::SequencedTaskRunner::GetCurrentDefault()->PostDelayedTask(
            FROM_HERE,
            base::BindOnce(
                [](base::WeakPtr<content::WebContents> contents,
                   base::OnceClosure read) {
                  WaitForLoad(contents,
                              base::TimeTicks::Now() + base::Seconds(20),
                              base::BindOnce(
                                  [](base::OnceClosure read) {
                                    base::SequencedTaskRunner::
                                        GetCurrentDefault()
                                            ->PostDelayedTask(
                                                FROM_HERE, std::move(read),
                                                base::Milliseconds(2500));
                                  },
                                  std::move(read)));
                },
                contents, std::move(read)),
            base::Milliseconds(300));
      },
      contents->GetWeakPtr(), std::move(read)));
}

std::string ParallaxAgentTools::TabId(tabs::TabInterface* tab) const {
  return base::NumberToString(tab->GetHandle().raw_value());
}

base::DictValue ParallaxAgentTools::TabJson(tabs::TabInterface* tab,
                                            int index) {
  base::DictValue json;
  json.Set("index", index + 1);
  json.Set("id", TabId(tab));
  json.Set("title", tab->GetTitle());
  json.Set("url", tab->GetURL().spec());
  json.Set("loading", tab->GetContents() && tab->GetContents()->IsLoading());
  json.Set("selected", tab->IsActivated());
  bool working = false;
  for (const auto& [id, turn] : turns_) {
    working |= turn.working.get() == tab;
  }
  json.Set("working", working);
  return json;
}

tabs::TabInterface* ParallaxAgentTools::Resolve(const base::DictValue& args,
                                                std::string* error) {
  TabStripModel* strip = browser_->GetTabStripModel();
  if (!strip) {
    *error = "No tabs";
    return nullptr;
  }
  if (std::optional<double> index = Num(args, "index")) {
    int i = static_cast<int>(*index) - 1;
    if (i < 0 || i >= strip->count()) {
      *error = "No tab at that index. list_tabs shows them.";
      return nullptr;
    }
    return strip->GetTabAtIndex(i);
  }
  const std::string id = Str(args, "tab");
  if (!id.empty()) {
    tabs::TabInterface* found = nullptr;
    for (int i = 0; i < strip->count(); ++i) {
      if (TabId(strip->GetTabAtIndex(i)) == id) {
        return strip->GetTabAtIndex(i);
      }
    }
    for (int i = 0; i < strip->count(); ++i) {
      tabs::TabInterface* tab = strip->GetTabAtIndex(i);
      if (base::StartsWith(TabId(tab), id)) {
        if (found) {
          *error =
              "That tab id matches more than one tab. Use more of the id, or "
              "the index.";
          return nullptr;
        }
        found = tab;
      }
    }
    if (!found) {
      *error = "No tab with that id. list_tabs shows them.";
    }
    return found;
  }
  Turn* turn = TurnFor(TurnOf(args));
  if (turn && turn->working &&
      strip->GetIndexOfTab(turn->working.get()) != TabStripModel::kNoTab) {
    return turn->working.get();
  }
  tabs::TabInterface* active = ActiveTab();
  if (!active) {
    *error = "No tab";
  }
  return active;
}

std::string ParallaxAgentTools::HostFor(const std::string& name,
                                        const base::DictValue& args) {
  const std::string access = AccessOf(name);
  if (access != "read" && access != "act") {
    return "";
  }
  if (name == "navigate" || name == "new_tab") {
    if (std::optional<GURL> url = HttpURL(Str(args, "url"))) {
      return GrantHost(*url);
    }
    if (name == "new_tab") {
      return "new-tab";
    }
  }
  std::string error;
  tabs::TabInterface* tab = Resolve(args, &error);
  return tab ? GrantHost(tab->GetURL()) : "";
}

std::string ParallaxAgentTools::Detail(const std::string& name,
                                       const base::DictValue& args,
                                       const std::string& host) {
  const std::string site = host.empty() || host == "new-tab"
                               ? std::string("this tab")
                               : host;
  if (name == "read_page" || name == "get_page_text") {
    return "Read " + site;
  }
  if (name == "find") {
    return "Search " + site + " for “" + Str(args, "query") + "”";
  }
  if (name == "screenshot") {
    return "Take a screenshot of " + site;
  }
  if (name == "wait") {
    return "Wait on " + site;
  }
  if (name == "navigate") {
    return "Go to " + Str(args, "url");
  }
  if (name == "new_tab") {
    return Str(args, "url").empty() ? "Open a new tab"
                                    : "Open a tab to " + Str(args, "url");
  }
  if (name == "close_tab") {
    return "Close the tab on " + site;
  }
  if (name == "back") {
    return "Go back on " + site;
  }
  if (name == "forward") {
    return "Go forward on " + site;
  }
  if (name == "reload") {
    return "Reload " + site;
  }
  if (name == "click") {
    std::string what = Str(args, "ref");
    if (what.empty()) {
      what = Str(args, "text");
    }
    return "Click " + (what.empty() ? std::string("on the page") : what) +
           " on " + site;
  }
  if (name == "type_text") {
    return "Type into " + site;
  }
  if (name == "select_option") {
    return "Choose " + Str(args, "value") + " on " + site;
  }
  if (name == "press_key") {
    return "Press " + Str(args, "key") + " on " + site;
  }
  if (name == "scroll") {
    return "Scroll " + site;
  }
  if (name == "hover") {
    return "Point at " + Str(args, "ref") + " on " + site;
  }
  if (name == "drag") {
    return "Drag on " + site;
  }
  if (name == "upload_file") {
    std::string reason = Str(args, "reason");
    return "Upload a file to " + site +
           (reason.empty() ? std::string() : " (" + reason + ")") +
           ". You pick the file.";
  }
  if (name == "handle_dialog") {
    return std::string(Flag(args, "accept", false) ? "Press OK" : "Press Cancel") +
           " on the pop-up from " + site;
  }
  if (name == "group_tabs") {
    std::string title = Str(args, "title");
    return "Put tabs in a group" +
           (title.empty() ? std::string() : " named “" + title + "”");
  }
  if (name == "watch_tab") {
    return "Watch " + site + " and tell you when " +
           Str(args, "condition");
  }
  if (name == "downloads") {
    return "See this window's recent downloads";
  }
  if (name == "batch") {
    const base::ListValue* actions = args.FindList("actions");
    return "Do " +
           base::NumberToString(actions ? actions->size() : 0) +
           " steps on " + site;
  }
  if (name == "list_tabs") {
    return "See the title and address of every tab in this window";
  }
  if (name == "search_history") {
    return "Search your browsing history for “" + Str(args, "query") +
           "”";
  }
  return name;
}

void ParallaxAgentTools::Run(const std::string& name,
                             base::DictValue args,
                             const std::string& turn,
                             ResultCallback done) {
  if (Str(args, "target") == "grok") {
    std::move(done).Run(Error("The assistant column is not a web page."));
    return;
  }
  const std::string access = AccessOf(name);
  if (access.empty()) {
    std::move(done).Run(Error(
        name + " isn't in Groyp Surfer. Do without it, or "
               "tell the person."));
    return;
  }
  // The turn this call belongs to rides along in the arguments, so every
  // step (batch included) works in that turn's tab.
  args.Remove("__turn");
  args.Set("__turn", turn.empty() || !TurnFor(turn) ? last_turn_ : turn);
  std::string unused;
  tabs::TabInterface* tab = Resolve(args, &unused);
  // Never the browser's own pages, whatever was allowed: refused before the
  // person is asked, so an "always on New Tab pages" grant or auto mode can't
  // reach chrome:// settings, extensions or the assistant's own settings.
  // Perform checks again for batch steps and for a tab that moved since.
  if (NeedsWebPage(name) && tab && !IsWebPage(tab->GetContents())) {
    std::move(done).Run(Error(kNotWebPage));
    return;
  }
  // Every result passes the prompt-injection guard on its way to the model,
  // not only page views: tab titles, history, download names, pop-up text
  // and element labels are web text too.
  done = base::BindOnce(
      [](base::WeakPtr<ParallaxAgentTools> self, std::string tool,
         std::string turn, base::WeakPtr<tabs::TabInterface> tab,
         ResultCallback done, base::DictValue result) {
        if (!self) {
          std::move(done).Run(Error("The window closed."));
          return;
        }
        self->Screen(std::move(tool), std::move(turn), std::move(tab),
                     std::move(done), std::move(result));
      },
      weak_factory_.GetWeakPtr(), name, Str(args, "__turn"),
      tab ? tab->GetWeakPtr() : base::WeakPtr<tabs::TabInterface>(),
      std::move(done));
  if (access == "info") {
    if (name == "list_watches" || name == "stop_watch") {
      args.Remove("__turn");
      delegate_->AskPage(name, std::move(args), turn, std::move(done));
      return;
    }
    Perform(name, std::move(args), std::move(done));
    return;
  }
  const std::string host = HostFor(name, args);
  // A hard line: blocked sites are off limits whatever was allowed, and
  // nothing offers to lift it.
  if ((access == "read" || access == "act") && host != "new-tab" &&
      parallax_agent_frames::IsBlocked(host, blocked_)) {
    std::move(done).Run(Error(
        "Groyp Surfer keeps the assistant off " + host +
        ". The person blocked it in the assistant's settings; tell them, and "
        "don't try another way in."));
    return;
  }
  base::DictValue ask;
  ask.Set("tool", name);
  ask.Set("access", access);
  ask.Set("host", host);
  ask.Set("detail", Detail(name, args, host));
  ask.Set("turn", Str(args, "__turn"));
  if (name == "navigate" || name == "new_tab") {
    if (std::optional<GURL> url = HttpURL(Str(args, "url"))) {
      ask.Set("url", url->spec());
    }
  }
  delegate_->RequestApproval(
      std::move(ask),
      base::BindOnce(&ParallaxAgentTools::Approved, weak_factory_.GetWeakPtr(),
                     name, std::move(args), std::move(done)));
}

void ParallaxAgentTools::Approved(std::string name,
                                  base::DictValue args,
                                  ResultCallback done,
                                  std::string denied) {
  if (!denied.empty()) {
    std::move(done).Run(Error(denied));
    return;
  }
  EnsureScripts(base::BindOnce(
      [](base::WeakPtr<ParallaxAgentTools> self, std::string name,
         base::DictValue args, ResultCallback done) {
        if (!self) {
          std::move(done).Run(Error("The window closed."));
          return;
        }
        self->Perform(name, std::move(args), std::move(done));
      },
      weak_factory_.GetWeakPtr(), std::move(name), std::move(args),
      std::move(done)));
}

void ParallaxAgentTools::Perform(const std::string& name,
                                 base::DictValue args,
                                 ResultCallback done) {
  TabStripModel* strip = browser_->GetTabStripModel();
  if (name == "status") {
    base::DictValue status = Ok();
    status.Set("tabs", strip ? strip->count() : 0);
    status.Set("assistant_column", true);
    std::move(done).Run(std::move(status));
    return;
  }
  if (name == "list_tabs") {
    base::ListValue tabs;
    for (int i = 0; strip && i < strip->count(); ++i) {
      tabs.Append(TabJson(strip->GetTabAtIndex(i), i));
    }
    base::DictValue result = Ok();
    result.Set("tabs", std::move(tabs));
    std::move(done).Run(std::move(result));
    return;
  }
  if (name == "search_history") {
    SearchHistory(std::move(args), std::move(done));
    return;
  }
  if (name == "new_tab") {
    NewTab(std::move(args), std::move(done));
    return;
  }
  if (name == "group_tabs") {
    GroupTabs(std::move(args), std::move(done));
    return;
  }
  if (name == "downloads") {
    Downloads(std::move(args), std::move(done));
    return;
  }

  std::string error;
  tabs::TabInterface* tab = Resolve(args, &error);
  if (!tab) {
    std::move(done).Run(Error(error));
    return;
  }
  content::WebContents* contents = tab->GetContents();
  if (!contents) {
    std::move(done).Run(Error("That tab has no page."));
    return;
  }
  // Page tools work only on web pages and local files (see NeedsWebPage).
  // Checked here as well as in Run: batch steps come straight here, and the
  // tab may have moved while the person was asked.
  if (NeedsWebPage(name) && !IsWebPage(contents)) {
    std::move(done).Run(Error(kNotWebPage));
    return;
  }
  // While a pop-up is open the page is paused: page tools are refused until
  // handle_dialog answers it.
  AgentDialogs& dialogs = AgentDialogs::Get();
  if (const AgentDialogs::Pending* open = dialogs.PendingFor(contents);
      open && PausedByDialog(name)) {
    base::DictValue paused = Error(
        "A pop-up is open on this tab, so the page is paused. " + open->Line());
    paused.Set("dialog", open->Json());
    std::move(done).Run(std::move(paused));
    return;
  }
  if (name == "handle_dialog") {
    HandleDialog(tab, std::move(args), std::move(done));
    return;
  }
  if (PausedByDialog(name) && name != "batch") {
    // A pop-up the page opens during this action waits for the assistant.
    dialogs.BeginAction(contents);
    done = base::BindOnce(&FinishAction, contents->GetWeakPtr(),
                          dialogs.SerialFor(contents), std::move(done));
  }
  if (name == "select_tab") {
    if (Turn* turn = TurnFor(TurnOf(args))) {
      turn->working = tab->GetWeakPtr();
    }
    base::DictValue result = Ok();
    result.Set("tab", TabJson(tab, strip->GetIndexOfTab(tab)));
    std::move(done).Run(std::move(result));
    return;
  }
  if (name == "close_tab") {
    int index = strip->GetIndexOfTab(tab);
    if (index == TabStripModel::kNoTab) {
      std::move(done).Run(Error("No tab"));
      return;
    }
    std::string id = TabId(tab);
    strip->CloseWebContentsAt(index, TabCloseTypes::CLOSE_USER_GESTURE);
    base::DictValue result = Ok();
    result.Set("closed", id);
    std::move(done).Run(std::move(result));
    return;
  }
  if (name == "navigate") {
    std::optional<GURL> url = HttpURL(Str(args, "url"));
    if (!url) {
      std::move(done).Run(Error("navigate takes an http(s) URL"));
      return;
    }
    Navigate(tab, *url, std::move(done));
    return;
  }
  if (name == "back" || name == "forward" || name == "reload" ||
      name == "stop") {
    content::NavigationController& controller = contents->GetController();
    if (name == "back" || name == "forward") {
      // History may hold a browser page (Settings, Extensions): the
      // assistant doesn't take a tab there.
      content::NavigationEntry* to =
          controller.GetEntryAtOffset(name == "back" ? -1 : 1);
      if (to && !MayGoBackTo(to->GetURL())) {
        std::move(done).Run(Error(
            "That would open one of the browser's own pages, which the "
            "assistant doesn't use. Use navigate with a web address."));
        return;
      }
    }
    if (name == "back") {
      if (!controller.CanGoBack()) {
        std::move(done).Run(Error("Nothing to go back to"));
        return;
      }
      controller.GoBack();
    } else if (name == "forward") {
      if (!controller.CanGoForward()) {
        std::move(done).Run(Error("Nothing to go forward to"));
        return;
      }
      controller.GoForward();
    } else if (name == "reload") {
      controller.Reload(content::ReloadType::NORMAL, true);
    } else {
      contents->Stop();
      std::move(done).Run(Ok());
      return;
    }
    WaitForLoad(
        contents->GetWeakPtr(), base::TimeTicks::Now() + kLoadTimeout,
        base::BindOnce(
            [](base::WeakPtr<tabs::TabInterface> tab, ResultCallback done) {
              base::DictValue result = Ok();
              if (tab) {
                result.Set("url", tab->GetURL().spec());
                result.Set("title", tab->GetTitle());
              }
              std::move(done).Run(std::move(result));
            },
            tab->GetWeakPtr(), std::move(done)));
    return;
  }
  if (name == "read_page") {
    std::string filter = base::ToLowerASCII(Str(args, "filter"));
    if (filter.empty()) {
      filter = "all";
    }
    if (filter != "all" && filter != "interactive") {
      std::move(done).Run(Error("filter must be all or interactive"));
      return;
    }
    base::DictValue script;
    script.Set("filter", filter);
    script.Set("maxChars", Limit(args));
    script.Set("ref", Str(args, "ref"));
    script.Set("__turn", TurnOf(args));
    Read(tab, "tree", std::move(script), std::move(done));
    return;
  }
  if (name == "get_page_text") {
    base::DictValue script;
    script.Set("maxChars", Limit(args));
    script.Set("ref", Str(args, "ref"));
    script.Set("all", Flag(args, "all", false));
    script.Set("links", Flag(args, "links", false));
    script.Set("__turn", TurnOf(args));
    Read(tab, "markdown", std::move(script), std::move(done));
    return;
  }
  if (name == "find") {
    std::string query = Str(args, "query");
    if (query.empty()) {
      query = Str(args, "text");
    }
    if (query.empty()) {
      std::move(done).Run(Error("Need query"));
      return;
    }
    base::DictValue script;
    script.Set("query", query);
    script.Set("maxChars",
               std::clamp(static_cast<int>(
                              Num(args, "max_chars").value_or(4000)),
                          500, 20000));
    script.Set("__turn", TurnOf(args));
    Read(tab, "find", std::move(script), std::move(done));
    return;
  }
  if (name == "upload_file") {
    Upload(tab, std::move(args), std::move(done));
    return;
  }
  if (name == "watch_tab") {
    WatchTab(tab, std::move(args), std::move(done));
    return;
  }
  if (name == "scroll") {
    base::DictValue script;
    script.Set("direction", Str(args, "direction"));
    script.Set("amount", Str(args, "amount"));
    if (std::optional<double> pixels = Num(args, "pixels")) {
      script.Set("pixels", *pixels);
    }
    script.Set("ref", Str(args, "ref"));
    script.Set("to", Str(args, "to"));
    RunRouted(contents, "scroll", std::move(script), std::move(done));
    return;
  }
  if (name == "click") {
    Click(tab, std::move(args), std::move(done));
    return;
  }
  if (name == "type_text") {
    base::DictValue script;
    script.Set("ref", Str(args, "ref"));
    script.Set("selector", Str(args, "selector"));
    script.Set("text", Str(args, "text"));
    script.Set("submit", Flag(args, "submit", false));
    script.Set("clear", Flag(args, "clear", true));
    RunRouted(contents, "type", std::move(script), std::move(done));
    return;
  }
  if (name == "select_option") {
    base::DictValue script;
    script.Set("ref", Str(args, "ref"));
    script.Set("value", Str(args, "value"));
    RunRouted(contents, "select", std::move(script), std::move(done));
    return;
  }
  if (name == "press_key") {
    PressKey(tab, std::move(args), std::move(done));
    return;
  }
  if (name == "hover") {
    Hover(tab, std::move(args), std::move(done));
    return;
  }
  if (name == "drag") {
    Drag(tab, std::move(args), std::move(done));
    return;
  }
  if (name == "wait") {
    Wait(tab, std::move(args), std::move(done));
    return;
  }
  if (name == "screenshot") {
    Screenshot(tab, std::move(args), std::move(done));
    return;
  }
  if (name == "batch") {
    Batch(tab, std::move(args), std::move(done));
    return;
  }
  std::move(done).Run(Error("Unknown tool " + name));
}

void ParallaxAgentTools::RunScript(content::WebContents* contents,
                                   const std::string& fn,
                                   base::DictValue args,
                                   ResultCallback done) {
  RunScriptIn(contents->GetPrimaryMainFrame(), fn, std::move(args),
              std::move(done));
}

void ParallaxAgentTools::RunScriptIn(content::RenderFrameHost* frame,
                                     const std::string& fn,
                                     base::DictValue args,
                                     ResultCallback done) {
  const AgentScripts& scripts = Scripts();
  if (!scripts.loaded) {
    std::move(done).Run(Error(
        "The page tool scripts are missing from this build of Groyp Surfer."));
    return;
  }
  if (!frame || !frame->IsRenderFrameLive()) {
    std::move(done).Run(Error("Page had no document yet"));
    return;
  }
  // The one door every page script goes through: never a browser page, an
  // extension page or an error page, even when the tab moved there after the
  // tool was allowed.
  if (!parallax_agent_frames::IsWebFrame(frame)) {
    std::move(done).Run(Error(kNotWebPage));
    return;
  }
  std::string source = scripts.snapshot;
  source += "\n;(() => {\n";
  source += scripts.prelude;
  source += "\n";
  source += scripts.tools;
  source += "\nconst __pxArgs = ";
  source += base::WriteJson(args).value_or("{}");
  source += ";\ntry { return JSON.stringify(TOOLS[";
  source += base::WriteJson(base::Value(fn)).value_or("\"\"");
  source +=
      "](__pxArgs)); } catch (e) { return JSON.stringify({ok: false, error: "
      "String((e && e.message) || e)}); }\n})()";

  auto shared = base::MakeRefCounted<SharedResult>(std::move(done));
  base::SequencedTaskRunner::GetCurrentDefault()->PostDelayedTask(
      FROM_HERE,
      base::BindOnce(&Answer, shared,
                     Error("The page didn't answer in time. It may be busy or "
                           "showing a pop-up.")),
      kScriptTimeout);
  // A pop-up the page opens pauses the script: stop waiting for it.
  content::WebContents* contents =
      content::WebContents::FromRenderFrameHost(frame);
  struct DialogWatch {
    static void Check(scoped_refptr<SharedResult> shared,
                      base::WeakPtr<content::WebContents> contents,
                      int serial) {
      if (!shared->data || !contents) {
        return;
      }
      if (AgentDialogs::Get().SerialFor(contents.get()) != serial) {
        base::DictValue interrupted = Error("A pop-up opened on the page.");
        interrupted.Set("interrupted", true);
        Answer(shared, std::move(interrupted));
        return;
      }
      base::SequencedTaskRunner::GetCurrentDefault()->PostDelayedTask(
          FROM_HERE, base::BindOnce(&Check, shared, contents, serial),
          base::Milliseconds(250));
    }
  };
  if (contents) {
    DialogWatch::Check(shared, contents->GetWeakPtr(),
                       AgentDialogs::Get().SerialFor(contents));
  }
  frame->ExecuteJavaScriptInIsolatedWorld(
      base::UTF8ToUTF16(source),
      base::BindOnce(
          [](scoped_refptr<SharedResult> shared, base::Value value) {
            if (!value.is_string()) {
              Answer(shared, Error("The page didn't answer."));
              return;
            }
            std::optional<base::DictValue> dict = base::JSONReader::ReadDict(
                value.GetString(), base::JSON_PARSE_RFC);
            Answer(shared, dict ? std::move(*dict)
                                : Error("The page's answer wasn't readable."));
          },
          shared),
      ISOLATED_WORLD_ID_CHROME_INTERNAL);
}

void ParallaxAgentTools::RunRouted(content::WebContents* contents,
                                   const std::string& fn,
                                   base::DictValue args,
                                   ResultCallback done) {
  const std::string ref = Str(args, "ref");
  if (ref.empty()) {
    // Typing and keys without a ref go to the frame with focus.
    content::RenderFrameHost* focused = contents->GetFocusedFrame();
    RunScriptIn(
        (fn == "type" || fn == "focus") && focused
            ? focused
            : contents->GetPrimaryMainFrame(),
        fn, std::move(args), std::move(done));
    return;
  }
  std::string local, error;
  content::RenderFrameHost* frame =
      parallax_agent_frames::RouteRef(contents, ref, blocked_, &local, &error);
  if (!frame) {
    std::move(done).Run(Error(error));
    return;
  }
  const bool moved = local != ref;
  args.Set("ref", local);
  RunScriptIn(frame, fn, std::move(args),
              base::BindOnce(
                  [](bool moved, std::string ref, ResultCallback done,
                     base::DictValue result) {
                    // Answer with the ref the model knows.
                    if (moved && result.FindString("ref")) {
                      result.Set("ref", ref);
                    }
                    std::move(done).Run(std::move(result));
                  },
                  moved, ref, std::move(done)));
}

base::RepeatingCallback<void(content::RenderFrameHost*,
                             const std::string&,
                             base::DictValue,
                             ParallaxAgentTools::ResultCallback)>
ParallaxAgentTools::Runner() {
  return base::BindRepeating(
      [](base::WeakPtr<ParallaxAgentTools> self,
         content::RenderFrameHost* frame, const std::string& fn,
         base::DictValue args, ResultCallback done) {
        if (!self) {
          std::move(done).Run(Error("The window closed."));
          return;
        }
        self->RunScriptIn(frame, fn, std::move(args), std::move(done));
      },
      weak_factory_.GetWeakPtr());
}

void ParallaxAgentTools::Read(tabs::TabInterface* tab,
                              const std::string& fn,
                              base::DictValue script_args,
                              ResultCallback done) {
  content::WebContents* contents = tab->GetContents();
  script_args.Remove("__turn");
  // Let a loading page settle first, so the view isn't of a blank document.
  WaitForLoad(
      contents->GetWeakPtr(), base::TimeTicks::Now() + kLoadTimeout,
      base::BindOnce(
          [](base::WeakPtr<ParallaxAgentTools> self,
             base::WeakPtr<tabs::TabInterface> tab, std::string fn,
             base::DictValue script_args, ResultCallback done) {
            if (!self || !tab || !tab->GetContents()) {
              std::move(done).Run(Error("The tab closed."));
              return;
            }
            // The view keeps its "hidden" part: Screen, on the way out of
            // Run, takes it out and hands it to the guard.
            ResultCallback tidied = base::BindOnce(
                [](std::string tab_id, ResultCallback done,
                   base::DictValue result) {
                  if (result.FindBool("ok") != true) {
                    result.Set("ok", false);
                    if (!result.FindString("error")) {
                      result.Set("error", "Page had no document yet");
                    }
                  }
                  result.Set("tab", tab_id);
                  std::move(done).Run(std::move(result));
                },
                self->TabId(tab.get()), std::move(done));
            content::WebContents* contents = tab->GetContents();
            if (fn == "tree") {
              parallax_agent_frames::Tree(contents, self->Runner(),
                                          self->blocked_,
                                          std::move(script_args),
                                          std::move(tidied));
            } else if (fn == "markdown") {
              parallax_agent_frames::Markdown(contents, self->Runner(),
                                              self->blocked_,
                                              std::move(script_args),
                                              std::move(tidied));
            } else {
              parallax_agent_frames::Find(contents, self->Runner(),
                                          self->blocked_,
                                          std::move(script_args),
                                          std::move(tidied));
            }
          },
          weak_factory_.GetWeakPtr(), tab->GetWeakPtr(), fn,
          std::move(script_args), std::move(done)));
}

void ParallaxAgentTools::Screen(std::string tool,
                                std::string turn,
                                base::WeakPtr<tabs::TabInterface> tab,
                                ResultCallback done,
                                base::DictValue result) {
  // Text a person can't see never reaches the model; the column scans it.
  std::optional<base::Value> hidden = result.Extract("hidden");
  const bool has_hidden = hidden && hidden->is_dict() &&
                          !hidden->GetDict().empty();
  // Everything else in the result is what the model reads: the view first,
  // then every other piece of text (titles, addresses, pop-up text, labels,
  // errors).
  std::string text;
  if (const std::string* view = result.FindString("view")) {
    text = *view + "\n";
  }
  CollectText(result, &text);
  if (text.empty() && !has_hidden) {
    std::move(done).Run(std::move(result));
    return;
  }
  // Where the text comes from. Lists across tabs name what they are; a
  // single-tab result names the tab's site (the tab it opened or moved to,
  // when it says so).
  std::string host;
  std::string url;
  if (tool == "list_tabs") {
    host = "Tab titles";
  } else if (tool == "search_history") {
    host = "Browsing history";
  } else if (tool == "downloads") {
    host = "Downloads";
  } else if (tool == "list_watches" || tool == "stop_watch") {
    host = "Tab watches";
  } else {
    if (const std::string* id = result.FindString("tab")) {
      if (tabs::TabInterface* named = FindTab(*id)) {
        tab = named->GetWeakPtr();
      }
    }
    const std::string* result_url = result.FindString("url");
    url = result_url ? *result_url
          : tab      ? tab->GetURL().spec()
                     : std::string();
    host = tab ? GrantHost(tab->GetURL()) : std::string();
  }
  base::DictValue page;
  page.Set("tool", tool);
  page.Set("turn", turn);
  page.Set("host", host);
  page.Set("url", url);
  page.Set("view", text);
  page.Set("hidden", has_hidden ? std::move(*hidden)
                                 : base::Value(base::DictValue()));
  delegate_->ScreenPage(
      std::move(page),
      base::BindOnce(
          [](base::DictValue result, ResultCallback done,
             base::DictValue verdict) {
            if (verdict.FindBool("proceed") != true) {
              const std::string* error = verdict.FindString("error");
              std::move(done).Run(Error(
                  error ? *error
                        : std::string("Stopped: the person kept this page "
                                      "from the assistant.")));
              return;
            }
            if (const std::string* note = verdict.FindString("note");
                note && !note->empty()) {
              // The bridge shows the model a view on its own, and any other
              // result as JSON: the warning goes where the model reads it.
              if (const std::string* view = result.FindString("view")) {
                result.Set("view", *note + *view);
              } else {
                result.Set("warning", *note);
              }
            }
            std::move(done).Run(std::move(result));
          },
          std::move(result), std::move(done)));
}

void ParallaxAgentTools::Navigate(tabs::TabInterface* tab,
                                  const GURL& url,
                                  ResultCallback done) {
  content::WebContents* contents = tab->GetContents();
  content::NavigationController::LoadURLParams params(url);
  params.transition_type = ui::PAGE_TRANSITION_TYPED;
  contents->GetController().LoadURLWithParams(params);
  WaitForLoad(
      contents->GetWeakPtr(), base::TimeTicks::Now() + kLoadTimeout,
      base::BindOnce(
          [](base::WeakPtr<ParallaxAgentTools> self,
             base::WeakPtr<tabs::TabInterface> tab, ResultCallback done) {
            if (!self || !tab) {
              std::move(done).Run(Error("The tab closed."));
              return;
            }
            base::DictValue result = Ok();
            result.Set("tab", self->TabId(tab.get()));
            result.Set("url", tab->GetURL().spec());
            result.Set("title", tab->GetTitle());
            content::NavigationEntry* entry =
                tab->GetContents()
                    ? tab->GetContents()->GetController().GetLastCommittedEntry()
                    : nullptr;
            if (entry && entry->GetPageType() == content::PAGE_TYPE_ERROR) {
              result.Set("ok", false);
              result.Set("error",
                         "The page didn't load (network error or no such "
                         "site).");
            }
            std::move(done).Run(std::move(result));
          },
          weak_factory_.GetWeakPtr(), tab->GetWeakPtr(), std::move(done)));
}

void ParallaxAgentTools::NewTab(base::DictValue args, ResultCallback done) {
  const std::string raw = Str(args, "url");
  GURL url("chrome://newtab/");
  if (!raw.empty()) {
    std::optional<GURL> http = HttpURL(raw);
    if (!http) {
      std::move(done).Run(Error("new_tab takes an http(s) URL"));
      return;
    }
    url = *http;
  }
  // In the background: the person keeps reading their own tab.
  NavigateParams params(browser_, url, ui::PAGE_TRANSITION_TYPED);
  params.disposition = WindowOpenDisposition::NEW_BACKGROUND_TAB;
  ::Navigate(&params);
  content::WebContents* contents = params.navigated_or_inserted_contents;
  tabs::TabInterface* tab =
      contents ? tabs::TabInterface::MaybeGetFromContents(contents) : nullptr;
  if (!tab) {
    std::move(done).Run(Error("Couldn't open a tab"));
    return;
  }
  Turn* turn = TurnFor(TurnOf(args));
  if (turn) {
    turn->working = tab->GetWeakPtr();
    turn->opened.insert(tab->GetHandle());
  }
  if (raw.empty()) {
    base::DictValue result = Ok();
    result.Set("tab", TabId(tab));
    std::move(done).Run(std::move(result));
    return;
  }
  WaitForLoad(
      contents->GetWeakPtr(), base::TimeTicks::Now() + kLoadTimeout,
      base::BindOnce(
          [](base::WeakPtr<ParallaxAgentTools> self,
             base::WeakPtr<tabs::TabInterface> tab, ResultCallback done) {
            if (!self || !tab) {
              std::move(done).Run(Error("The tab closed."));
              return;
            }
            base::DictValue result = Ok();
            result.Set("tab", self->TabId(tab.get()));
            result.Set("url", tab->GetURL().spec());
            result.Set("title", tab->GetTitle());
            std::move(done).Run(std::move(result));
          },
          weak_factory_.GetWeakPtr(), tab->GetWeakPtr(), std::move(done)));
}

void ParallaxAgentTools::PointFor(tabs::TabInterface* tab,
                                  const base::DictValue& args,
                                  const char* ref_key,
                                  const char* coordinate_key,
                                  ResultCallback done,
                                  const std::string& fn) {
  content::WebContents* contents = tab->GetContents();
  content::RenderWidgetHostView* view = contents->GetRenderWidgetHostView();
  if (!view) {
    std::move(done).Run(Error("That tab isn't showing a page."));
    return;
  }
  const float view_width = view->GetViewBounds().width();
  if (const base::ListValue* coordinate = args.FindList(coordinate_key);
      coordinate && coordinate->size() == 2) {
    // Screenshot pixels are the view's DIPs (see Screenshot).
    base::DictValue point = Ok();
    point.Set("x", (*coordinate)[0].GetIfDouble().value_or(0));
    point.Set("y", (*coordinate)[1].GetIfDouble().value_or(0));
    point.Set("target", "a point");
    std::move(done).Run(std::move(point));
    return;
  }
  const std::string ref = Str(args, ref_key);
  if (ref.empty()) {
    std::move(done).Run(Error(std::string("Pass ") + ref_key + " or " +
                              coordinate_key));
    return;
  }
  std::string local, error;
  content::RenderFrameHost* frame =
      parallax_agent_frames::RouteRef(contents, ref, blocked_, &local, &error);
  if (!frame) {
    std::move(done).Run(Error(error));
    return;
  }
  const bool child = frame != contents->GetPrimaryMainFrame();
  const double zoom = blink::ZoomLevelToZoomFactor(
      content::HostZoomMap::GetZoomLevel(contents));
  base::DictValue script;
  script.Set("ref", local);
  RunScriptIn(
      frame, fn, std::move(script),
      base::BindOnce(
          [](float view_width, bool child, double zoom,
             content::GlobalRenderFrameHostId frame_id, std::string ref,
             ResultCallback done, base::DictValue point) {
            if (point.FindBool("ok") != true) {
              std::move(done).Run(std::move(point));
              return;
            }
            point.Set("ref", ref);
            if (!child) {
              // CSS pixels to the widget's DIPs (page zoom).
              double vw = point.FindDouble("vw").value_or(0);
              double scale = vw > 0 ? view_width / vw : 1.0;
              point.Set("x", point.FindDouble("x").value_or(0) * scale);
              point.Set("y", point.FindDouble("y").value_or(0) * scale);
              std::move(done).Run(std::move(point));
              return;
            }
            // A child frame: up to its local root by the iframes the script
            // could see, then through the browser to the tab's own view.
            content::RenderFrameHost* frame =
                content::RenderFrameHost::FromID(frame_id);
            content::RenderWidgetHostView* frame_view =
                frame ? frame->GetView() : nullptr;
            if (!frame_view) {
              std::move(done).Run(Error("The frame closed."));
              return;
            }
            gfx::PointF at(
                (point.FindDouble("x").value_or(0) +
                 point.FindDouble("rootX").value_or(0)) *
                    zoom,
                (point.FindDouble("y").value_or(0) +
                 point.FindDouble("rootY").value_or(0)) *
                    zoom);
            gfx::PointF root = frame_view->TransformPointToRootCoordSpaceF(at);
            point.Set("x", root.x());
            point.Set("y", root.y());
            std::move(done).Run(std::move(point));
          },
          view_width, child, zoom, frame->GetGlobalId(), ref,
          std::move(done)));
}

void ParallaxAgentTools::Click(tabs::TabInterface* tab,
                               base::DictValue args,
                               ResultCallback done) {
  const int clicks = static_cast<int>(Num(args, "clicks").value_or(1));
  const bool real = clicks > 1 || Str(args, "button") == "right" ||
                    !Str(args, "modifiers").empty() ||
                    args.FindList("coordinate");
  const std::string mode = Str(args, "mode");
  if (real && (mode.empty() || mode == "activate")) {
    RealClick(tab, std::move(args), std::move(done));
    return;
  }
  base::DictValue script;
  script.Set("ref", Str(args, "ref"));
  script.Set("selector", Str(args, "selector"));
  script.Set("text", Str(args, "text"));
  script.Set("mode", mode.empty() ? "activate" : mode);
  RunRouted(tab->GetContents(), "click", std::move(script), std::move(done));
}

void ParallaxAgentTools::RealClick(tabs::TabInterface* tab,
                                   base::DictValue args,
                                   ResultCallback done) {
  const int clicks =
      std::clamp(static_cast<int>(Num(args, "clicks").value_or(1)), 1, 3);
  const bool right = Str(args, "button") == "right";
  const int modifiers = ModifierFlags(Str(args, "modifiers"));
  const std::string ref = Str(args, "ref");
  PointFor(
      tab, args, "ref", "coordinate",
      base::BindOnce(
          [](base::WeakPtr<tabs::TabInterface> tab, int clicks, bool right,
             int modifiers, std::string ref, ResultCallback done,
             base::DictValue point) {
            if (point.FindBool("ok") != true) {
              std::move(done).Run(std::move(point));
              return;
            }
            content::RenderWidgetHost* widget =
                tab && tab->GetContents() ? WidgetOf(tab->GetContents())
                                          : nullptr;
            if (!widget) {
              std::move(done).Run(Error("The tab closed."));
              return;
            }
            gfx::PointF at(point.FindDouble("x").value_or(0),
                           point.FindDouble("y").value_or(0));
            auto button = right ? blink::WebMouseEvent::Button::kRight
                                : blink::WebMouseEvent::Button::kLeft;
            SendMouse(widget, blink::WebInputEvent::Type::kMouseMove, at,
                      blink::WebMouseEvent::Button::kNoButton, 0, modifiers);
            for (int i = 1; i <= clicks; ++i) {
              SendMouse(widget, blink::WebInputEvent::Type::kMouseDown, at,
                        button, i, modifiers);
              SendMouse(widget, blink::WebInputEvent::Type::kMouseUp, at,
                        button, i, modifiers);
            }
            base::DictValue result = Ok();
            result.Set("ref", ref);
            if (const std::string* target = point.FindString("target")) {
              result.Set("target", *target);
            }
            result.Set("clicks", clicks);
            if (right) {
              result.Set("button", "right");
            }
            // A moment for the page to react before the next read.
            base::SequencedTaskRunner::GetCurrentDefault()->PostDelayedTask(
                FROM_HERE, base::BindOnce(std::move(done), std::move(result)),
                base::Milliseconds(250));
          },
          tab->GetWeakPtr(), clicks, right, modifiers, ref, std::move(done)));
}

void ParallaxAgentTools::Hover(tabs::TabInterface* tab,
                               base::DictValue args,
                               ResultCallback done) {
  const int dwell = std::clamp(
      static_cast<int>(Num(args, "dwell_ms").value_or(400)), 0, 5000);
  PointFor(
      tab, args, "ref", "coordinate",
      base::BindOnce(
          [](base::WeakPtr<tabs::TabInterface> tab, int dwell,
             ResultCallback done, base::DictValue point) {
            if (point.FindBool("ok") != true) {
              std::move(done).Run(std::move(point));
              return;
            }
            content::RenderWidgetHost* widget =
                tab && tab->GetContents() ? WidgetOf(tab->GetContents())
                                          : nullptr;
            if (!widget) {
              std::move(done).Run(Error("The tab closed."));
              return;
            }
            gfx::PointF at(point.FindDouble("x").value_or(0),
                           point.FindDouble("y").value_or(0));
            SendMouse(widget, blink::WebInputEvent::Type::kMouseMove, at,
                      blink::WebMouseEvent::Button::kNoButton, 0, 0);
            base::DictValue result = Ok();
            if (const std::string* target = point.FindString("target")) {
              result.Set("target", *target);
            }
            base::SequencedTaskRunner::GetCurrentDefault()->PostDelayedTask(
                FROM_HERE, base::BindOnce(std::move(done), std::move(result)),
                base::Milliseconds(dwell));
          },
          tab->GetWeakPtr(), dwell, std::move(done)));
}

void ParallaxAgentTools::Drag(tabs::TabInterface* tab,
                              base::DictValue args,
                              ResultCallback done) {
  // The start point first, then the end (a ref, a coordinate, or dx/dy).
  base::DictValue end_args = args.Clone();
  PointFor(
      tab, args, "from_ref", "start_coordinate",
      base::BindOnce(
          [](base::WeakPtr<ParallaxAgentTools> self,
             base::WeakPtr<tabs::TabInterface> tab, base::DictValue args,
             ResultCallback done, base::DictValue start) {
            if (start.FindBool("ok") != true) {
              std::move(done).Run(std::move(start));
              return;
            }
            if (!self || !tab) {
              std::move(done).Run(Error("The tab closed."));
              return;
            }
            gfx::PointF from(start.FindDouble("x").value_or(0),
                             start.FindDouble("y").value_or(0));
            auto finish = base::BindOnce(
                [](base::WeakPtr<tabs::TabInterface> tab, gfx::PointF from,
                   int steps, ResultCallback done, base::DictValue end) {
                  if (end.FindBool("ok") != true) {
                    std::move(done).Run(std::move(end));
                    return;
                  }
                  content::RenderWidgetHost* widget =
                      tab && tab->GetContents() ? WidgetOf(tab->GetContents())
                                                : nullptr;
                  if (!widget) {
                    std::move(done).Run(Error("The tab closed."));
                    return;
                  }
                  gfx::PointF to(end.FindDouble("x").value_or(0),
                                 end.FindDouble("y").value_or(0));
                  auto left = blink::WebMouseEvent::Button::kLeft;
                  SendMouse(widget, blink::WebInputEvent::Type::kMouseMove,
                            from, blink::WebMouseEvent::Button::kNoButton, 0,
                            0);
                  SendMouse(widget, blink::WebInputEvent::Type::kMouseDown,
                            from, left, 1, 0);
                  for (int i = 1; i <= steps; ++i) {
                    float t = static_cast<float>(i) / steps;
                    gfx::PointF p(from.x() + (to.x() - from.x()) * t,
                                  from.y() + (to.y() - from.y()) * t);
                    SendMouse(widget, blink::WebInputEvent::Type::kMouseMove,
                              p, left, 0,
                              blink::WebInputEvent::kLeftButtonDown);
                  }
                  SendMouse(widget, blink::WebInputEvent::Type::kMouseUp, to,
                            left, 1, 0);
                  base::DictValue result = Ok();
                  result.Set("from", from.ToString());
                  result.Set("to", to.ToString());
                  base::SequencedTaskRunner::GetCurrentDefault()
                      ->PostDelayedTask(
                          FROM_HERE,
                          base::BindOnce(std::move(done), std::move(result)),
                          base::Milliseconds(250));
                },
                tab, from,
                std::clamp(static_cast<int>(Num(args, "steps").value_or(12)),
                           1, 60),
                std::move(done));
            std::optional<double> dx = Num(args, "dx");
            std::optional<double> dy = Num(args, "dy");
            if (!args.FindString("to_ref") && !args.FindList("coordinate") &&
                (dx || dy)) {
              base::DictValue end = Ok();
              end.Set("x", from.x() + dx.value_or(0));
              end.Set("y", from.y() + dy.value_or(0));
              std::move(finish).Run(std::move(end));
              return;
            }
            self->PointFor(tab.get(), args, "to_ref", "coordinate",
                           std::move(finish));
          },
          weak_factory_.GetWeakPtr(), tab->GetWeakPtr(), std::move(end_args),
          std::move(done)));
}

void ParallaxAgentTools::PressKey(tabs::TabInterface* tab,
                                  base::DictValue args,
                                  ResultCallback done) {
  const std::string raw = Str(args, "key");
  std::vector<std::string> parts = base::SplitString(
      raw, "+", base::KEEP_WHITESPACE, base::SPLIT_WANT_NONEMPTY);
  if (raw == "+" || base::EndsWith(raw, "++")) {
    parts.push_back("+");
  }
  if (parts.empty()) {
    std::move(done).Run(Error("Need a key"));
    return;
  }
  const std::string key_name = parts.back();
  parts.pop_back();
  const int modifiers = ModifierFlags(base::JoinString(parts, "+"));
  const std::string lower = base::ToLowerASCII(key_name);
  const bool command = modifiers & blink::WebInputEvent::kMetaKey;
  if (command && (lower == "c" || lower == "x" || lower == "v")) {
    std::move(done).Run(Error(
        "Clipboard keys are off for the assistant. Use type_text to enter "
        "text."));
    return;
  }
  std::optional<KeySpec> spec = KeyFor(key_name, modifiers);
  if (!spec) {
    std::move(done).Run(Error("Groyp Surfer doesn't know the key " + key_name));
    return;
  }
  const int repeat =
      std::clamp(static_cast<int>(Num(args, "repeat").value_or(1)), 1, 20);
  std::string target = Str(args, "target");
  const std::string ref = Str(args, "ref");
  if (target.empty()) {
    target = ref.empty() ? "focused" : "ref";
  }
  base::DictValue focus;
  focus.Set("ref", ref);
  focus.Set("blur", target == "page");
  RunRouted(
      tab->GetContents(), "focus", std::move(focus),
      base::BindOnce(
          [](base::WeakPtr<ParallaxAgentTools> self,
             base::WeakPtr<tabs::TabInterface> tab, KeySpec spec,
             int modifiers, int repeat, std::string key, std::string ref,
             std::string target, ResultCallback done, base::DictValue focus) {
            if (focus.FindBool("ok") != true) {
              std::move(done).Run(std::move(focus));
              return;
            }
            if (!self || !tab || !tab->GetContents()) {
              std::move(done).Run(Error("The tab closed."));
              return;
            }
            content::WebContents* contents = tab->GetContents();
            if (!IsWebPage(contents)) {
              std::move(done).Run(Error(kNotWebPage));
              return;
            }
            const bool meta = modifiers & blink::WebInputEvent::kMetaKey;
            const bool shift = modifiers & blink::WebInputEvent::kShiftKey;
            // Mac editing shortcuts come from the menu, not the page: run
            // them as the commands they are.
            const std::string lower = base::ToLowerASCII(key);
            bool handled = false;
            for (int i = 0; meta && i < repeat; ++i) {
              if (lower == "a") {
                contents->SelectAll();
                handled = true;
              } else if (lower == "z") {
                shift ? contents->Redo() : contents->Undo();
                handled = true;
              }
            }
            if (!handled) {
              content::RenderFrameHost* focused = contents->GetFocusedFrame();
              // Keys go only to web content, never into a focused extension
              // frame (a password manager's box) inside a web page.
              content::RenderWidgetHost* widget =
                  focused ? (parallax_agent_frames::IsWebFrame(focused)
                                 ? focused->GetRenderWidgetHost()
                                 : nullptr)
                          : WidgetOf(contents);
              if (!widget) {
                std::move(done).Run(Error("That tab isn't showing a page."));
                return;
              }
              for (int i = 0; i < repeat; ++i) {
                SendKey(widget, spec, modifiers);
              }
            }
            base::DictValue result = Ok();
            result.Set("key", key);
            result.Set("target", target);
            result.Set("repeat", repeat);
            if (const std::string* on = focus.FindString("target")) {
              result.Set("focused", *on);
            }
            const bool editing = focus.FindBool("editing").value_or(false);
            if (target != "page" && editing) {
              std::move(done).Run(std::move(result));
              return;
            }
            // Nothing being typed into: PageDown, Space, Home, End and the
            // arrows scroll the feed, as in Parallax WebKit.
            base::DictValue scroll;
            scroll.Set("key", key);
            scroll.Set("ref", ref);
            self->RunScript(
                contents, "scrollForKey", std::move(scroll),
                base::BindOnce(
                    [](base::DictValue result, ResultCallback done,
                       base::DictValue moved) {
                      for (const char* field :
                           {"before", "after", "atTop", "atBottom",
                            "scroller"}) {
                        if (const base::Value* value = moved.Find(field)) {
                          result.Set(field, value->Clone());
                        }
                      }
                      std::move(done).Run(std::move(result));
                    },
                    std::move(result), std::move(done)));
          },
          weak_factory_.GetWeakPtr(), tab->GetWeakPtr(), *spec, modifiers,
          repeat, key_name, ref, target, std::move(done)));
}

void ParallaxAgentTools::Wait(tabs::TabInterface* tab,
                              base::DictValue args,
                              ResultCallback done) {
  std::string kind = Str(args, "for");
  if (kind.empty()) {
    kind = args.FindString("text")  ? "text"
           : args.FindString("ref") ? "ref"
           : args.FindString("url") ? "url"
           : Num(args, "seconds")   ? "time"
                                    : "ready";
  }
  if (kind == "time") {
    double seconds = std::clamp(Num(args, "seconds").value_or(1), 0.0, 10.0);
    base::DictValue result = Ok();
    result.Set("waited", seconds);
    base::SequencedTaskRunner::GetCurrentDefault()->PostDelayedTask(
        FROM_HERE, base::BindOnce(std::move(done), std::move(result)),
        base::Seconds(seconds));
    return;
  }
  const int timeout_ms = std::clamp(
      static_cast<int>(Num(args, "timeoutMs").value_or(10000)), 250, 20000);
  base::DictValue probe;
  probe.Set("kind", kind);
  probe.Set("text", Str(args, "text"));
  probe.Set("ref", Str(args, "ref"));
  probe.Set("url", Str(args, "url"));

  struct Poller {
    static void Check(base::WeakPtr<ParallaxAgentTools> self,
                      base::WeakPtr<tabs::TabInterface> tab,
                      base::DictValue probe,
                      base::TimeTicks deadline,
                      ResultCallback done) {
      if (!self || !tab || !tab->GetContents()) {
        std::move(done).Run(Error("The tab closed."));
        return;
      }
      base::DictValue copy = probe.Clone();
      self->RunScript(
          tab->GetContents(), "waitProbe", std::move(copy),
          base::BindOnce(
              [](base::WeakPtr<ParallaxAgentTools> self,
                 base::WeakPtr<tabs::TabInterface> tab, base::DictValue probe,
                 base::TimeTicks deadline, ResultCallback done,
                 base::DictValue answer) {
                if (answer.FindBool("yes").value_or(false)) {
                  base::DictValue result = Ok();
                  result.Set("met", true);
                  std::move(done).Run(std::move(result));
                  return;
                }
                if (base::TimeTicks::Now() >= deadline) {
                  base::DictValue result = Error("Timed out waiting");
                  result.Set("met", false);
                  std::move(done).Run(std::move(result));
                  return;
                }
                base::SequencedTaskRunner::GetCurrentDefault()
                    ->PostDelayedTask(
                        FROM_HERE,
                        base::BindOnce(&Poller::Check, self, tab,
                                       std::move(probe), deadline,
                                       std::move(done)),
                        base::Milliseconds(250));
              },
              self, tab, std::move(probe), deadline, std::move(done)));
    }
  };
  Poller::Check(weak_factory_.GetWeakPtr(), tab->GetWeakPtr(),
                std::move(probe),
                base::TimeTicks::Now() + base::Milliseconds(timeout_ms),
                std::move(done));
}

void ParallaxAgentTools::Screenshot(tabs::TabInterface* tab,
                                    base::DictValue args,
                                    ResultCallback done) {
  content::WebContents* contents = tab->GetContents();
  content::RenderWidgetHostView* view = contents->GetRenderWidgetHostView();
  if (!view) {
    std::move(done).Run(Error("That tab isn't showing a page."));
    return;
  }
  const gfx::Size size = view->GetViewBounds().size();
  if (size.IsEmpty()) {
    std::move(done).Run(Error("That tab has no size on screen."));
    return;
  }
  const bool marks = Flag(args, "marks", false);
  // A background tab doesn't paint: keep it painting while the copy is made.
  auto capture = std::make_unique<base::ScopedClosureRunner>(
      contents->IncrementCapturerCount(size, /*stay_hidden=*/true,
                                       /*stay_awake=*/true,
                                       /*is_activity=*/false));
  const base::TimeDelta settle =
      tab->IsActivated() ? base::TimeDelta() : base::Milliseconds(400);

  auto copy = base::BindOnce(
      [](base::WeakPtr<ParallaxAgentTools> self,
         base::WeakPtr<tabs::TabInterface> tab, gfx::Size size, bool marks,
         std::unique_ptr<base::ScopedClosureRunner> capture,
         ResultCallback done) {
        content::RenderWidgetHostView* view =
            tab && tab->GetContents()
                ? tab->GetContents()->GetRenderWidgetHostView()
                : nullptr;
        if (!self || !view) {
          std::move(done).Run(Error("The tab closed."));
          return;
        }
        // It may have moved to a browser page while it settled.
        if (!IsWebPage(tab->GetContents())) {
          std::move(done).Run(Error(kNotWebPage));
          return;
        }
        view->CopyFromSurface(
            gfx::Rect(), size, base::Seconds(5),
            base::BindOnce(
                [](base::WeakPtr<ParallaxAgentTools> self,
                   base::WeakPtr<tabs::TabInterface> tab, bool marks,
                   std::unique_ptr<base::ScopedClosureRunner> capture,
                   ResultCallback done,
                   const content::CopyFromSurfaceResult& result) {
                  capture.reset();
                  if (!result.has_value() || result->bitmap.drawsNothing()) {
                    std::move(done).Run(Error(
                        "Couldn't take the screenshot. Try again once the "
                        "page shows."));
                    return;
                  }
                  SkBitmap bitmap = result->bitmap;
                  auto finish = base::BindOnce(
                      [](SkBitmap bitmap, ResultCallback done,
                         base::DictValue boxes) {
                        if (const base::ListValue* list =
                                boxes.FindList("boxes")) {
                          double vw = boxes.FindDouble("width").value_or(0);
                          float scale =
                              vw > 0 ? bitmap.width() / vw : 1.0f;
                          bitmap = MarkBoxes(bitmap, *list, scale);
                        }
                        base::DictValue shot = Ok();
                        shot.Set("width", bitmap.width());
                        shot.Set("height", bitmap.height());
                        shot.Set("image_png_base64", PngBase64(bitmap));
                        std::move(done).Run(std::move(shot));
                      },
                      bitmap, std::move(done));
                  if (!marks || !self || !tab || !tab->GetContents()) {
                    std::move(finish).Run(base::DictValue());
                    return;
                  }
                  parallax_agent_frames::Boxes(tab->GetContents(),
                                               self->Runner(), self->blocked_,
                                               std::move(finish));
                },
                self, tab, marks, std::move(capture), std::move(done)));
      },
      weak_factory_.GetWeakPtr(), tab->GetWeakPtr(), size, marks,
      std::move(capture), std::move(done));
  base::SequencedTaskRunner::GetCurrentDefault()->PostDelayedTask(
      FROM_HERE, std::move(copy), settle);
}

void ParallaxAgentTools::Batch(tabs::TabInterface* tab,
                               base::DictValue args,
                               ResultCallback done) {
  base::ListValue* actions = args.FindList("actions");
  if (!actions || actions->empty()) {
    std::move(done).Run(Error("Need actions"));
    return;
  }
  if (actions->size() > 10) {
    std::move(done).Run(Error("At most 10 actions in one batch"));
    return;
  }
  BatchStep(tab->GetWeakPtr(), std::move(*actions), 0, base::ListValue(),
            Limit(args), TurnOf(args), std::move(done));
}

void ParallaxAgentTools::BatchStep(base::WeakPtr<tabs::TabInterface> tab,
                                   base::ListValue actions,
                                   size_t index,
                                   base::ListValue steps,
                                   int max_chars,
                                   std::string turn,
                                   ResultCallback done) {
  if (!tab || !tab->GetContents()) {
    std::move(done).Run(Error("The tab closed."));
    return;
  }
  auto finish = [](base::WeakPtr<ParallaxAgentTools> self,
                   base::WeakPtr<tabs::TabInterface> tab,
                   base::ListValue steps, int max_chars, std::string turn,
                   bool failed, ResultCallback done) {
    if (!self || !tab) {
      std::move(done).Run(Error("The tab closed."));
      return;
    }
    base::DictValue tree;
    tree.Set("filter", "all");
    tree.Set("maxChars", max_chars);
    tree.Set("__turn", turn);
    self->Read(tab.get(), "tree", std::move(tree),
               base::BindOnce(
                   [](base::ListValue steps, bool failed, ResultCallback done,
                      base::DictValue view) {
                     view.Set("steps", std::move(steps));
                     if (failed) {
                       view.Set("ok", false);
                       view.Set("error",
                                "A step failed; the steps list says which. "
                                "The page below is how it is now.");
                     }
                     std::move(done).Run(std::move(view));
                   },
                   std::move(steps), failed, std::move(done)));
  };
  if (index >= actions.size()) {
    finish(weak_factory_.GetWeakPtr(), tab, std::move(steps), max_chars, turn,
           false, std::move(done));
    return;
  }
  const base::DictValue* action = actions[index].GetIfDict();
  if (!action) {
    std::move(done).Run(Error("Each action must be an object"));
    return;
  }
  const std::string kind = Str(*action, "action");
  base::DictValue step = action->Clone();
  step.Remove("action");
  step.Set("tab", TabId(tab.get()));
  step.Set("__turn", turn);
  std::string tool;
  if (kind == "click") {
    tool = "click";
  } else if (kind == "double_click") {
    tool = "click";
    step.Set("clicks", 2);
  } else if (kind == "right_click") {
    tool = "click";
    step.Set("button", "right");
  } else if (kind == "hover") {
    tool = "hover";
  } else if (kind == "drag") {
    tool = "drag";
  } else if (kind == "type") {
    tool = "type_text";
  } else if (kind == "select") {
    tool = "select_option";
  } else if (kind == "press") {
    tool = "press_key";
  } else if (kind == "scroll") {
    tool = "scroll";
  } else if (kind == "wait") {
    tool = "wait";
    if (step.FindString("text")) {
      step.Set("for", "text");
    }
  } else {
    std::move(done).Run(Error("Unknown batch action " + kind));
    return;
  }
  // The person approved the whole list: run the step without asking again.
  Perform(tool, std::move(step),
          base::BindOnce(
              [](base::WeakPtr<ParallaxAgentTools> self,
                 base::WeakPtr<tabs::TabInterface> tab,
                 base::ListValue actions, size_t index, base::ListValue steps,
                 int max_chars, std::string turn, std::string kind,
                 decltype(finish) finish, ResultCallback done,
                 base::DictValue result) {
                if (!self) {
                  std::move(done).Run(Error("The window closed."));
                  return;
                }
                base::DictValue line;
                line.Set("action", kind);
                const bool ok = result.FindBool("ok").value_or(false);
                line.Set("ok", ok);
                if (const std::string* error = result.FindString("error")) {
                  line.Set("error", *error);
                }
                if (const std::string* target = result.FindString("target")) {
                  line.Set("target", *target);
                }
                steps.Append(std::move(line));
                if (!ok) {
                  finish(self, tab, std::move(steps), max_chars, turn, true,
                         std::move(done));
                  return;
                }
                self->BatchStep(tab, std::move(actions), index + 1,
                                std::move(steps), max_chars, turn,
                                std::move(done));
              },
              weak_factory_.GetWeakPtr(), tab, std::move(actions), index,
              std::move(steps), max_chars, turn, kind, finish,
              std::move(done)));
}

void ParallaxAgentTools::SearchHistory(base::DictValue args,
                                       ResultCallback done) {
  Profile* profile = browser_->GetProfile();
  if (profile->IsOffTheRecord()) {
    std::move(done).Run(Error("Private windows have no history."));
    return;
  }
  history::HistoryService* history = HistoryServiceFactory::GetForProfile(
      profile, ServiceAccessType::EXPLICIT_ACCESS);
  if (!history) {
    std::move(done).Run(Error("History isn't available."));
    return;
  }
  history::QueryOptions options;
  options.max_count =
      std::clamp(static_cast<int>(Num(args, "limit").value_or(20)), 1, 100);
  history->QueryHistory(
      base::UTF8ToUTF16(Str(args, "query")), options,
      base::BindOnce(
          [](ResultCallback done, history::QueryResults results) {
            base::ListValue pages;
            for (const history::URLResult& page : results) {
              base::DictValue entry;
              entry.Set("title", page.title());
              entry.Set("url", page.url().spec());
              entry.Set("last_visit",
                        base::NumberToString(
                            page.last_visit().InMillisecondsSinceUnixEpoch()));
              entry.Set("visits", page.visit_count());
              pages.Append(std::move(entry));
            }
            base::DictValue result = Ok();
            result.Set("results", std::move(pages));
            std::move(done).Run(std::move(result));
          },
          std::move(done)),
      &history_tracker_);
}

void ParallaxAgentTools::GroupTabs(base::DictValue args, ResultCallback done) {
  TabStripModel* strip = browser_->GetTabStripModel();
  if (!strip || !strip->SupportsTabGroups()) {
    std::move(done).Run(Error("This window can't group tabs."));
    return;
  }
  const base::ListValue* list = args.FindList("tabs");
  if (!list || list->empty()) {
    std::move(done).Run(Error("Need tabs: a list of tab ids or indexes"));
    return;
  }
  std::set<int> indices;
  for (const base::Value& value : *list) {
    base::DictValue one;
    if (value.is_int()) {
      one.Set("index", value.GetInt());
    } else if (value.is_string()) {
      int number = 0;
      if (base::StringToInt(value.GetString(), &number) &&
          !FindTab(value.GetString())) {
        one.Set("index", number);
      } else {
        one.Set("tab", value.GetString());
      }
    } else {
      continue;
    }
    std::string error;
    tabs::TabInterface* tab = Resolve(one, &error);
    if (!tab) {
      std::move(done).Run(Error(error.empty() ? "No such tab" : error));
      return;
    }
    indices.insert(strip->GetIndexOfTab(tab));
  }
  indices.erase(TabStripModel::kNoTab);
  if (indices.empty()) {
    std::move(done).Run(Error("None of those tabs are in this window."));
    return;
  }
  std::vector<int> sorted(indices.begin(), indices.end());
  tab_groups::TabGroupId group = strip->AddToNewGroup(sorted);
  std::string title = Str(args, "title");
  if (title.empty()) {
    title = "Assistant";
  }
  strip->ChangeTabGroupVisuals(
      group, tab_groups::TabGroupVisualData(
                 base::UTF8ToUTF16(title.substr(0, 60)),
                 tab_groups::TabGroupColorId::kPurple));
  base::DictValue result = Ok();
  result.Set("grouped", static_cast<int>(sorted.size()));
  result.Set("title", title);
  std::move(done).Run(std::move(result));
}

void ParallaxAgentTools::Downloads(base::DictValue args, ResultCallback done) {
  content::DownloadManager* manager =
      browser_->GetProfile()->GetDownloadManager();
  if (!manager) {
    std::move(done).Run(Error("Downloads aren't available."));
    return;
  }
  const int limit =
      std::clamp(static_cast<int>(Num(args, "limit").value_or(10)), 1, 50);
  content::DownloadManager::DownloadVector items;
  manager->GetAllDownloads(&items);
  std::sort(items.begin(), items.end(), [](const auto& a, const auto& b) {
    return a->GetStartTime() > b->GetStartTime();
  });
  TabStripModel* strip = browser_->GetTabStripModel();
  base::ListValue list;
  for (const auto& item : items) {
    if (static_cast<int>(list.size()) >= limit) {
      break;
    }
    if (item->IsTemporary() || item->IsTransient()) {
      continue;
    }
    // This window's downloads, and ones whose tab is gone.
    content::WebContents* from =
        content::DownloadItemUtils::GetWebContents(item.get());
    if (from && strip && strip->GetIndexOfWebContents(from) ==
                             TabStripModel::kNoTab) {
      continue;
    }
    base::DictValue entry;
    entry.Set("name", item->GetFileNameToReportUser().AsUTF8Unsafe());
    GURL site = item->GetTabUrl().is_valid() ? item->GetTabUrl()
                                             : item->GetURL();
    entry.Set("site", GrantHost(site));
    std::string state;
    switch (item->GetState()) {
      case download::DownloadItem::IN_PROGRESS:
        if (item->GetTargetFilePath().empty()) {
          state = "waiting for the person to choose where to save";
        } else if (item->IsPaused()) {
          state = "paused";
        } else {
          int percent = item->PercentComplete();
          state = percent >= 0
                      ? "downloading, " + base::NumberToString(percent) + "%"
                      : "downloading";
        }
        break;
      case download::DownloadItem::COMPLETE:
        state = "done";
        break;
      case download::DownloadItem::CANCELLED:
        state = "cancelled";
        break;
      case download::DownloadItem::INTERRUPTED:
        state = "failed";
        break;
      default:
        state = "unknown";
    }
    entry.Set("state", state);
    entry.Set("bytes", static_cast<double>(item->GetTotalBytes()));
    list.Append(std::move(entry));
  }
  base::DictValue result = Ok();
  result.Set("downloads", std::move(list));
  std::move(done).Run(std::move(result));
}

void ParallaxAgentTools::Upload(tabs::TabInterface* tab,
                                base::DictValue args,
                                ResultCallback done) {
  if (Str(args, "ref").empty()) {
    std::move(done).Run(Error("Need ref: the file field or upload button"));
    return;
  }
  // The person picks the file, so they see the page asking for it.
  TabStripModel* strip = browser_->GetTabStripModel();
  if (strip && !tab->IsActivated()) {
    strip->ActivateTabAt(strip->GetIndexOfTab(tab));
  }
  std::string local, error;
  content::RenderFrameHost* frame = parallax_agent_frames::RouteRef(
      tab->GetContents(), Str(args, "ref"), blocked_, &local, &error);
  if (!frame) {
    std::move(done).Run(Error(error));
    return;
  }
  const content::GlobalRenderFrameHostId frame_id = frame->GetGlobalId();
  PointFor(
      tab, args, "ref", "",
      base::BindOnce(
          [](base::WeakPtr<ParallaxAgentTools> self,
             base::WeakPtr<tabs::TabInterface> tab,
             content::GlobalRenderFrameHostId frame_id, ResultCallback done,
             base::DictValue point) {
            if (point.FindBool("ok") != true) {
              std::move(done).Run(std::move(point));
              return;
            }
            content::RenderWidgetHost* widget =
                tab && tab->GetContents() ? WidgetOf(tab->GetContents())
                                          : nullptr;
            if (!self || !widget) {
              std::move(done).Run(Error("The tab closed."));
              return;
            }
            gfx::PointF at(point.FindDouble("x").value_or(0),
                           point.FindDouble("y").value_or(0));
            auto left = blink::WebMouseEvent::Button::kLeft;
            SendMouse(widget, blink::WebInputEvent::Type::kMouseMove, at,
                      blink::WebMouseEvent::Button::kNoButton, 0, 0);
            SendMouse(widget, blink::WebInputEvent::Type::kMouseDown, at,
                      left, 1, 0);
            SendMouse(widget, blink::WebInputEvent::Type::kMouseUp, at, left,
                      1, 0);
            // The person has the file panel now. Check until they choose or
            // cancel (nine minutes at most, inside the bridge's wait).
            struct Poll {
              static void Check(base::WeakPtr<ParallaxAgentTools> self,
                                content::GlobalRenderFrameHostId frame_id,
                                base::TimeTicks deadline,
                                ResultCallback done) {
                content::RenderFrameHost* frame =
                    content::RenderFrameHost::FromID(frame_id);
                if (!self || !frame) {
                  std::move(done).Run(Error("The page closed."));
                  return;
                }
                const bool last = base::TimeTicks::Now() >= deadline;
                base::DictValue args;
                args.Set("final", last);
                self->RunScriptIn(
                    frame, "fileResult", std::move(args),
                    base::BindOnce(
                        [](base::WeakPtr<ParallaxAgentTools> self,
                           content::GlobalRenderFrameHostId frame_id,
                           base::TimeTicks deadline, bool last,
                           ResultCallback done, base::DictValue result) {
                          if (result.FindBool("ok") != true) {
                            std::move(done).Run(std::move(result));
                            return;
                          }
                          if (!result.FindBool("done").value_or(false) &&
                              !last) {
                            base::SequencedTaskRunner::GetCurrentDefault()
                                ->PostDelayedTask(
                                    FROM_HERE,
                                    base::BindOnce(&Poll::Check, self,
                                                   frame_id, deadline,
                                                   std::move(done)),
                                    base::Milliseconds(500));
                            return;
                          }
                          const base::ListValue* files =
                              result.FindList("files");
                          if (!result.FindBool("changed").value_or(false) ||
                              !files || files->empty()) {
                            std::move(done).Run(Error(
                                last ? "Nobody chose a file in time, so "
                                       "Groyp Surfer denied this action"
                                     : "You denied this action: no file was "
                                       "chosen."));
                            return;
                          }
                          base::DictValue answer = Ok();
                          answer.Set("files", files->Clone());
                          answer.Set("bytes",
                                     result.FindDouble("bytes").value_or(0));
                          std::move(done).Run(std::move(answer));
                        },
                        self, frame_id, deadline, last, std::move(done)));
              }
            };
            Poll::Check(self, frame_id,
                        base::TimeTicks::Now() + base::Minutes(9),
                        std::move(done));
          },
          weak_factory_.GetWeakPtr(), tab->GetWeakPtr(), frame_id,
          std::move(done)),
      "fileTarget");
}

void ParallaxAgentTools::HandleDialog(tabs::TabInterface* tab,
                                      base::DictValue args,
                                      ResultCallback done) {
  std::optional<bool> accept = args.FindBool("accept");
  if (!accept) {
    std::move(done).Run(Error(
        "Need accept: true for OK / Leave, false for Cancel / Stay"));
    return;
  }
  content::WebContents* contents = tab->GetContents();
  std::optional<AgentDialogs::Pending> answered =
      AgentDialogs::Get().Answer(contents, *accept, args.FindString("text"));
  if (!answered) {
    std::move(done).Run(Error("No pop-up is open on that tab."));
    return;
  }
  const bool leave = answered->kind == "beforeunload";
  base::DictValue result = Ok();
  result.Set("type", answered->kind);
  result.Set("answered", *accept ? (leave ? "Leave" : "OK")
                                 : (leave ? "Stay" : "Cancel"));
  result.Set("message", base::UTF16ToUTF8(answered->message).substr(0, 300));
  WaitForLoad(contents->GetWeakPtr(), base::TimeTicks::Now() + kLoadTimeout,
              base::BindOnce(std::move(done), std::move(result)));
}

void ParallaxAgentTools::WatchTab(tabs::TabInterface* tab,
                                  base::DictValue args,
                                  ResultCallback done) {
  const GURL url = tab->GetURL();
  if (!url.SchemeIsHTTPOrHTTPS()) {
    std::move(done).Run(
        Error("Only web pages can be watched. Open the page first."));
    return;
  }
  const std::string turn = TurnOf(args);
  args.Remove("__turn");
  base::DictValue about;
  about.Set("id", TabId(tab));
  about.Set("url", url.spec());
  about.Set("title", tab->GetTitle());
  about.Set("host", GrantHost(url));
  args.Set("tab_info", std::move(about));
  delegate_->AskPage("watch_tab", std::move(args), turn, std::move(done));
}
