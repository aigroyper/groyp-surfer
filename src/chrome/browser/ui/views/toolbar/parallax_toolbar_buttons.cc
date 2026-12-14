// Copyright 2026 Parallax. Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

#include "chrome/browser/ui/views/toolbar/parallax_toolbar_buttons.h"

#include <memory>
#include <utility>

#include "base/functional/bind.h"
#include "base/functional/callback_helpers.h"
#include "chrome/browser/ui/navigator/browser_navigator.h"
#include "chrome/browser/ui/navigator/browser_navigator_params.h"
#include "chrome/browser/ui/browser_window/public/browser_window_interface.h"
#include "ui/base/metadata/metadata_impl_macros.h"
#include "ui/base/page_transition_types.h"
#include "ui/base/window_open_disposition.h"
#include "ui/gfx/font.h"
#include "ui/gfx/font_list.h"
#include "ui/gfx/parallax_lucide_icons.h"
#include "ui/views/accessibility/view_accessibility.h"
#include "ui/views/controls/label.h"
#include "url/gurl.h"
#include "base/memory/raw_ptr.h"
#include "chrome/browser/profiles/profile.h"
#include "chrome/browser/chrome_content_browser_client_navigation_throttles.h"
#include "chrome/browser/ui/browser_tabstrip.h"
#include "chrome/browser/ui/side_panel/side_panel_entry.h"
#include "chrome/browser/ui/side_panel/side_panel_entry_id.h"
#include "chrome/browser/ui/side_panel/side_panel_entry_key.h"
#include "chrome/browser/ui/side_panel/side_panel_entry_scope.h"
#include "chrome/browser/ui/side_panel/side_panel_enums.h"
#include "chrome/browser/ui/side_panel/side_panel_registry.h"
#include "chrome/browser/ui/side_panel/side_panel_ui.h"
#include "chrome/browser/ui/views/frame/browser_view.h"
#include "chrome/browser/ui/views/parallax_assistant/parallax_assistant_ui.h"
#include "chrome/browser/ui/views/toolbar/toolbar_view.h"
#include "content/public/browser/navigation_controller.h"
#include "content/public/browser/web_contents.h"
#include "content/public/browser/web_contents_delegate.h"
#include "content/public/browser/web_contents_observer.h"
#include "base/memory/weak_ptr.h"
#include "base/task/sequenced_task_runner.h"
#include "base/time/time.h"
#include "third_party/blink/public/mojom/window_features/window_features.mojom.h"
#include "ui/views/controls/webview/webview.h"
#include "ui/views/layout/fill_layout.h"

ParallaxLabeledToolbarButton::ParallaxLabeledToolbarButton(
    PressedCallback callback,
    const gfx::VectorIcon& icon,
    std::u16string_view text,
    std::u16string_view tooltip)
    : ToolbarButton(std::move(callback)), icon_(icon) {
  SetText(text);
  SetTooltipText(std::u16string(tooltip));
  GetViewAccessibility().SetName(std::u16string(text.empty() ? tooltip : text));
  label()->SetFontList(
      label()->font_list().DeriveWithWeight(gfx::Font::Weight::MEDIUM));
  SetImageLabelSpacing(6);
  SetLabelSideSpacing(4);
  // Comet: the icon comes before the word ("[bubble] Assistant").
  SetHorizontalAlignment(gfx::ALIGN_LEFT);
  // An icon-only button (Grok) is a plain square toolbar button.
  if (text.empty()) {
    SetLabelSideSpacing(0);
  }
}

ParallaxLabeledToolbarButton::~ParallaxLabeledToolbarButton() = default;

void ParallaxLabeledToolbarButton::SetOpen(bool open) {
  if (open_ == open) {
    return;
  }
  open_ = open;
  UpdateIcon();
}

void ParallaxLabeledToolbarButton::UpdateIcon() {
  UpdateIconsWithStandardColors(open_ ? gfx::ParallaxLucideIcon("x") : *icon_);
}

void ParallaxLabeledToolbarButton::OnThemeChanged() {
  ToolbarButton::OnThemeChanged();
  // The word takes the icon's colors.
  for (auto state : {STATE_NORMAL, STATE_HOVERED, STATE_PRESSED}) {
    SetTextColor(state, GetForegroundColor(state));
  }
  UpdateIcon();
}

BEGIN_METADATA(ParallaxLabeledToolbarButton)
END_METADATA

namespace {

// Grok's docked panel reuses Chromium's (unused) Assistant side panel entry.
constexpr SidePanelEntryId kGrokEntryId = SidePanelEntryId::kAssistant;
constexpr char kGrokURL[] = "https://grok.com/";
constexpr int kGrokPanelWidth = 420;

base::WeakPtr<ParallaxLabeledToolbarButton> GetGrokButton(
    BrowserWindowInterface* browser) {
  BrowserView* const browser_view =
      BrowserView::GetBrowserViewForBrowser(browser);
  if (browser_view && browser_view->toolbar() &&
      browser_view->toolbar()->parallax_grok_button()) {
    return browser_view->toolbar()->parallax_grok_button()->GetWeakPtr();
  }
  return nullptr;
}

// Links and pop-ups from grok.com (sign-in windows, shared links) open in the
// browser window's tabs.
class GrokContentsDelegate : public content::WebContentsDelegate {
 public:
  explicit GrokContentsDelegate(BrowserWindowInterface* browser)
      : browser_(browser) {}

  content::WebContents* OpenURLFromTab(
      content::WebContents* source,
      const content::OpenURLParams& params,
      base::OnceCallback<void(content::NavigationHandle&)>
          navigation_handle_callback) override {
    if (params.disposition == WindowOpenDisposition::CURRENT_TAB) {
      source->GetController().LoadURLWithParams(
          content::NavigationController::LoadURLParams(params));
      return source;
    }
    NavigateParams nav(browser_, params.url, params.transition);
    nav.disposition = WindowOpenDisposition::NEW_FOREGROUND_TAB;
    nav.referrer = params.referrer;
    Navigate(&nav);
    return nav.navigated_or_inserted_contents;
  }

  content::WebContents* AddNewContents(
      content::WebContents* source,
      std::unique_ptr<content::WebContents> new_contents,
      const GURL& target_url,
      WindowOpenDisposition disposition,
      const blink::mojom::WindowFeatures& window_features,
      bool user_gesture,
      bool* was_blocked) override {
    return chrome::AddWebContents(
        browser_, source, std::move(new_contents), target_url,
        disposition == WindowOpenDisposition::NEW_POPUP
            ? WindowOpenDisposition::NEW_POPUP
            : WindowOpenDisposition::NEW_FOREGROUND_TAB,
        window_features);
  }

 private:
  const raw_ptr<BrowserWindowInterface> browser_;
};

// The panel's view. Tells the Grok button when it shows and hides.
class GrokPanelView : public views::View {
 public:
  explicit GrokPanelView(base::WeakPtr<ParallaxLabeledToolbarButton> button)
      : button_(std::move(button)) {
    SetLayoutManager(std::make_unique<views::FillLayout>());
  }

  void AddedToWidget() override { SetButtonOpen(true); }
  void RemovedFromWidget() override { SetButtonOpen(false); }

 private:
  void SetButtonOpen(bool open) {
    if (button_) {
      button_->SetOpen(open);
    }
  }

  base::WeakPtr<ParallaxLabeledToolbarButton> button_;
};

// A side panel has no "Aw, Snap!" page: when its renderer dies, the panel is
// just empty. Load the panel's home page again. If that dies again right
// away, wait until the panel is next opened, so a page that always crashes
// doesn't loop.
class PanelCrashRecovery : public content::WebContentsObserver {
 public:
  PanelCrashRecovery(content::WebContents* contents, GURL home)
      : content::WebContentsObserver(contents), home_(std::move(home)) {}

  // Called each time the panel opens.
  void ReloadIfCrashed() {
    if (web_contents() && web_contents()->IsCrashed()) {
      Load();
    }
  }

  void PrimaryMainFrameRenderProcessGone(
      base::TerminationStatus status) override {
    const base::TimeTicks now = base::TimeTicks::Now();
    if (!last_auto_load_.is_null() &&
        now - last_auto_load_ < base::Seconds(10)) {
      return;
    }
    last_auto_load_ = now;
    base::SequencedTaskRunner::GetCurrentDefault()->PostTask(
        FROM_HERE, base::BindOnce(&PanelCrashRecovery::Load,
                                  weak_factory_.GetWeakPtr()));
  }

 private:
  void Load() {
    if (!web_contents()) {
      return;
    }
    web_contents()->GetController().LoadURL(
        home_, content::Referrer(), ui::PAGE_TRANSITION_AUTO_TOPLEVEL,
        std::string());
  }

  const GURL home_;
  base::TimeTicks last_auto_load_;
  base::WeakPtrFactory<PanelCrashRecovery> weak_factory_{this};
};

// One per window, owned by its side panel entry. Keeps grok.com loaded while
// the panel is closed, so it opens where it was.
class GrokPanel {
 public:
  explicit GrokPanel(BrowserWindowInterface* browser)
      : browser_(browser), delegate_(browser) {}

  ~GrokPanel() {
    if (contents_) {
      contents_->SetDelegate(nullptr);
    }
  }

  std::unique_ptr<views::View> CreateView(SidePanelEntryScope& scope) {
    Profile* const profile = browser_->GetProfile();
    if (!contents_) {
      contents_ = content::WebContents::Create(
          content::WebContents::CreateParams(profile));
      contents_->SetDelegate(&delegate_);
      MarkParallaxGrokPanel(contents_.get());
      // Back to grok.com, not the page that crashed: X's sign-in pages are
      // the ones that have been taking the renderer down.
      crash_recovery_ = std::make_unique<PanelCrashRecovery>(contents_.get(),
                                                             GURL(kGrokURL));
      contents_->GetController().LoadURL(GURL(kGrokURL), content::Referrer(),
                                         ui::PAGE_TRANSITION_AUTO_TOPLEVEL,
                                         std::string());
    } else {
      crash_recovery_->ReloadIfCrashed();
    }
    auto view = std::make_unique<GrokPanelView>(GetGrokButton(browser_));
    auto* const web_view =
        view->AddChildView(std::make_unique<views::WebView>(profile));
    web_view->SetWebContents(contents_.get());
    return view;
  }

 private:
  const raw_ptr<BrowserWindowInterface> browser_;
  GrokContentsDelegate delegate_;
  std::unique_ptr<content::WebContents> contents_;
  // Declared after contents_ so it stops observing before contents_ goes.
  std::unique_ptr<PanelCrashRecovery> crash_recovery_;
};

void ToggleGrokPanel(BrowserWindowInterface* browser) {
  SidePanelRegistry* const registry = SidePanelRegistry::From(browser);
  SidePanelUI* const side_panel_ui = SidePanelUI::From(browser);
  if (!registry || !side_panel_ui) {
    return;
  }
  const SidePanelEntryKey key(kGrokEntryId);
  if (!registry->GetEntryForKey(key)) {
    auto entry = std::make_unique<SidePanelEntry>(
        SidePanelType::kToolbar, key,
        base::BindRepeating(&GrokPanel::CreateView,
                            base::Owned(std::make_unique<GrokPanel>(browser))),
        base::BindRepeating([] { return kGrokPanelWidth; }));
    entry->set_should_show_header(false);
    entry->set_should_show_ephemerally_in_toolbar(false);
    registry->Register(std::move(entry));
  }
  side_panel_ui->Toggle(key, SidePanelOpenTrigger::kToolbarButton);
}

// The assistant column (chrome://parallax-assistant), docked like Grok. It
// talks to the command-line assistants through ParallaxAssistantBridge.
constexpr SidePanelEntryId kAssistantEntryId = SidePanelEntryId::kSideSearch;
constexpr char kAssistantURL[] = "chrome://parallax-assistant/";
constexpr int kAssistantPanelWidth = 400;

// One per window, owned by its side panel entry. Keeps the chat (and any
// running turn) alive while the panel is closed.
class AssistantPanel {
 public:
  AssistantPanel(BrowserWindowInterface* browser,
                 base::WeakPtr<ParallaxLabeledToolbarButton> button)
      : browser_(browser), button_(std::move(button)), delegate_(browser) {}

  ~AssistantPanel() {
    if (contents_) {
      contents_->SetDelegate(nullptr);
    }
  }

  std::unique_ptr<views::View> CreateView(SidePanelEntryScope& scope) {
    Profile* const profile = browser_->GetProfile();
    if (!contents_) {
      contents_ = content::WebContents::Create(
          content::WebContents::CreateParams(profile));
      contents_->SetDelegate(&delegate_);
      SetParallaxAssistantWindow(contents_.get(), browser_);
      crash_recovery_ = std::make_unique<PanelCrashRecovery>(
          contents_.get(), GURL(kAssistantURL));
      contents_->GetController().LoadURL(
          GURL(kAssistantURL), content::Referrer(),
          ui::PAGE_TRANSITION_AUTO_TOPLEVEL, std::string());
    } else {
      crash_recovery_->ReloadIfCrashed();
    }
    auto view = std::make_unique<GrokPanelView>(button_);
    auto* const web_view =
        view->AddChildView(std::make_unique<views::WebView>(profile));
    web_view->SetWebContents(contents_.get());
    return view;
  }

 private:
  const raw_ptr<BrowserWindowInterface> browser_;
  base::WeakPtr<ParallaxLabeledToolbarButton> button_;
  GrokContentsDelegate delegate_;
  std::unique_ptr<content::WebContents> contents_;
  // Declared after contents_ so it stops observing before contents_ goes.
  std::unique_ptr<PanelCrashRecovery> crash_recovery_;
};

void ToggleAssistantPanel(BrowserWindowInterface* browser,
                          base::WeakPtr<ParallaxLabeledToolbarButton> button) {
  SidePanelRegistry* const registry = SidePanelRegistry::From(browser);
  SidePanelUI* const side_panel_ui = SidePanelUI::From(browser);
  if (!registry || !side_panel_ui) {
    return;
  }
  const SidePanelEntryKey key(kAssistantEntryId);
  if (!registry->GetEntryForKey(key)) {
    auto entry = std::make_unique<SidePanelEntry>(
        SidePanelType::kToolbar, key,
        base::BindRepeating(
            &AssistantPanel::CreateView,
            base::Owned(std::make_unique<AssistantPanel>(browser, button))),
        base::BindRepeating([] { return kAssistantPanelWidth; }));
    entry->set_should_show_header(false);
    entry->set_should_show_ephemerally_in_toolbar(false);
    registry->Register(std::move(entry));
  }
  side_panel_ui->Toggle(key, SidePanelOpenTrigger::kToolbarButton);
}

}  // namespace

std::unique_ptr<ParallaxLabeledToolbarButton> CreateParallaxGrokButton(
    BrowserWindowInterface* browser) {
  return std::make_unique<ParallaxLabeledToolbarButton>(
      base::BindRepeating(&ToggleGrokPanel, browser),
      // A generic Lucide icon, not xAI's logo; the tooltip names Grok.
      gfx::ParallaxLucideIcon("sparkles"), u"", u"Grok");
}

std::unique_ptr<ParallaxLabeledToolbarButton> CreateParallaxAssistantButton(
    BrowserWindowInterface* browser) {
  auto button = std::make_unique<ParallaxLabeledToolbarButton>(
      views::Button::PressedCallback(),
      gfx::ParallaxLucideIcon("message-square-more"), u"Assistant",
      u"Assistant");
  button->SetCallback(base::BindRepeating(&ToggleAssistantPanel, browser,
                                          button->GetWeakPtr()));
  return button;
}
