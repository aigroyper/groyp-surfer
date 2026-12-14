// Copyright 2026 The Parallax Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "chrome/browser/ui/views/toolbar/parallax_shields_button.h"

#include <memory>
#include <string>
#include <utility>
#include <vector>

#include "base/functional/bind.h"
#include "base/strings/string_number_conversions.h"
#include "base/strings/utf_string_conversions.h"
#include "chrome/browser/content_settings/host_content_settings_map_factory.h"
#include "chrome/browser/parallax/shields/shields_settings.h"
#include "chrome/browser/profiles/profile.h"
#include "chrome/browser/ui/browser_window/public/browser_window_interface.h"
#include "chrome/browser/ui/navigator/browser_navigator.h"
#include "chrome/browser/ui/navigator/browser_navigator_params.h"
#include "chrome/browser/ui/tabs/tab_strip_model.h"
#include "components/content_settings/core/browser/host_content_settings_map.h"
#include "components/content_settings/core/common/content_settings_pattern.h"
#include "components/prefs/pref_service.h"
#include "content/public/browser/navigation_controller.h"
#include "content/public/browser/reload_type.h"
#include "content/public/browser/web_contents.h"
#include "ui/base/metadata/metadata_impl_macros.h"
#include "ui/base/models/combobox_model.h"
#include "ui/base/page_transition_types.h"
#include "ui/base/window_open_disposition.h"
#include "ui/gfx/font.h"
#include "ui/gfx/font_list.h"
#include "ui/gfx/parallax_lucide_icons.h"
#include "ui/views/accessibility/view_accessibility.h"
#include "ui/views/bubble/bubble_dialog_delegate_view.h"
#include "ui/views/widget/widget.h"
#include "ui/views/widget/widget_observer.h"
#include "base/memory/ptr_util.h"
#include "base/memory/raw_ptr.h"
#include "base/scoped_observation.h"
#include "ui/views/controls/button/label_button.h"
#include "ui/views/controls/button/toggle_button.h"
#include "ui/views/controls/combobox/combobox.h"
#include "ui/views/controls/label.h"
#include "ui/views/controls/separator.h"
#include "ui/views/layout/box_layout.h"
#include "ui/views/layout/box_layout_view.h"
#include "ui/views/layout/flex_layout_view.h"
#include "ui/views/view_class_properties.h"
#include "url/gurl.h"

namespace {

using parallax::shields::AdsMode;
using parallax::shields::FingerprintMode;

class ChoiceModel : public ui::ComboboxModel {
 public:
  explicit ChoiceModel(std::vector<std::u16string> items)
      : items_(std::move(items)) {}
  size_t GetItemCount() const override { return items_.size(); }
  std::u16string GetItemAt(size_t index) const override {
    return items_[index];
  }

 private:
  std::vector<std::u16string> items_;
};

// The button owns the bubble's delegate and keeps it after the bubble closes
// (until the next press). A BubbleDialogDelegate observes its anchor's widget
// for as long as it has an anchor, and forwards theme changes to its own
// widget, which is gone once the bubble closed: a macOS appearance change
// then crashed in AnchorWidgetObserver::OnWidgetThemeChanged. So drop the
// anchor as soon as the bubble widget is destroyed. Deletes itself.
class ReleaseAnchorWhenClosed : public views::WidgetObserver {
 public:
  static void Attach(views::Widget* widget,
                     views::BubbleDialogDelegate* delegate) {
    new ReleaseAnchorWhenClosed(widget, delegate);
  }

  void OnWidgetDestroying(views::Widget* widget) override {
    observation_.Reset();
    // The owner destroys the widget before the delegate, so it is alive here.
    delegate_->SetAnchorView(nullptr);
    delete this;
  }

 private:
  ReleaseAnchorWhenClosed(views::Widget* widget,
                          views::BubbleDialogDelegate* delegate)
      : delegate_(delegate) {
    observation_.Observe(widget);
  }
  ~ReleaseAnchorWhenClosed() override = default;

  raw_ptr<views::BubbleDialogDelegate> delegate_;
  base::ScopedObservation<views::Widget, views::WidgetObserver> observation_{
      this};
};

// Combobox rows list choices strongest first, like Settings > Shields.
size_t ModeToIndex(int mode) {
  return mode == 2 ? 0 : mode == 1 ? 1 : 2;
}
int IndexToMode(size_t index) {
  return index == 0 ? 2 : index == 1 ? 1 : 0;
}

// The panel's contents; the button hosts it in a bubble.
class ShieldsBubble : public views::View {
 public:
  ShieldsBubble(BrowserWindowInterface* browser,
                content::WebContents* web_contents)
      : browser_(browser),
        web_contents_(web_contents->GetWeakPtr()),
        url_(web_contents->GetLastCommittedURL()),
        profile_(Profile::FromBrowserContext(
            web_contents->GetBrowserContext())) {
    Build();
  }

 private:
  PrefService* prefs() { return profile_->GetPrefs(); }

  void Build() {
    auto* layout = SetLayoutManager(std::make_unique<views::BoxLayout>(
        views::BoxLayout::Orientation::kVertical, gfx::Insets(), 10));
    layout->set_cross_axis_alignment(
        views::BoxLayout::CrossAxisAlignment::kStretch);

    const std::string site = parallax::shields::SiteKey(url_);
    if (site.empty()) {
      AddChildView(std::make_unique<views::Label>(
          u"Shields work on web pages. This page isn't one."));
      return;
    }

    // Header: the site and the master switch.
    auto* header = AddChildView(std::make_unique<views::BoxLayoutView>());
    header->SetOrientation(views::BoxLayout::Orientation::kHorizontal);
    header->SetCrossAxisAlignment(views::BoxLayout::CrossAxisAlignment::kCenter);
    auto* titles = header->AddChildView(std::make_unique<views::BoxLayoutView>());
    titles->SetOrientation(views::BoxLayout::Orientation::kVertical);
    header->SetFlexForView(titles, 1);
    auto* host = titles->AddChildView(
        std::make_unique<views::Label>(base::UTF8ToUTF16(site)));
    host->SetHorizontalAlignment(gfx::ALIGN_LEFT);
    host->SetFontList(host->font_list().DeriveWithWeight(gfx::Font::Weight::SEMIBOLD)
                          .DeriveWithSizeDelta(2));
    const bool up = parallax::shields::AreShieldsUp(prefs(), url_);
    status_ = titles->AddChildView(std::make_unique<views::Label>(
        up ? u"Shields are up" : u"Shields are down for this site"));
    status_->SetHorizontalAlignment(gfx::ALIGN_LEFT);
    status_->SetEnabledColor(ui::kColorLabelForegroundSecondary);
    auto* master = header->AddChildView(std::make_unique<views::ToggleButton>(
        base::BindRepeating(&ShieldsBubble::OnMasterToggled,
                            base::Unretained(this))));
    master->SetIsOn(up);
    master->GetViewAccessibility().SetName(u"Shields for this site");
    master_ = master;

    // Count.
    int count = 0;
    if (web_contents_) {
      if (auto* helper = parallax::shields::ShieldsTabHelper::FromWebContents(
              web_contents_.get())) {
        count = helper->blocked_count();
      }
    }
    auto* blocked = AddChildView(std::make_unique<views::Label>(
        up ? base::NumberToString16(count) +
                 (count == 1 ? u" ad or tracker blocked on this page"
                             : u" ads and trackers blocked on this page")
           : u"Nothing is blocked on this site."));
    blocked->SetHorizontalAlignment(gfx::ALIGN_LEFT);

    AddChildView(std::make_unique<views::Separator>());

    // The site's own settings.
    AddCombobox(u"Trackers & ads",
                {u"Aggressive", u"Standard", u"Allow all"},
                ModeToIndex(static_cast<int>(
                    parallax::shields::GetAdsMode(prefs(), url_))),
                &ShieldsBubble::OnAdsChanged, up);
    AddCombobox(u"Fingerprinting", {u"Strict", u"Standard", u"Allow all"},
                ModeToIndex(static_cast<int>(
                    parallax::shields::GetFingerprintMode(prefs(), url_))),
                &ShieldsBubble::OnFingerprintingChanged, up);
    AddCombobox(u"Cookies",
                {u"Block all", u"Block cross-site", u"Allow all"},
                ModeToIndex(CookieChoice()), &ShieldsBubble::OnCookiesChanged,
                true);
    AddToggle(u"Block scripts", ScriptsBlocked(),
              &ShieldsBubble::OnScriptsToggled);
    AddToggle(u"Forget me when I close this site",
              parallax::shields::ShouldForgetSite(prefs(), url_),
              &ShieldsBubble::OnForgetToggled);

    AddChildView(std::make_unique<views::Separator>());
    auto* settings = AddChildView(std::make_unique<views::LabelButton>(
        base::BindRepeating(&ShieldsBubble::OnSettingsPressed,
                            base::Unretained(this)),
        u"Shields settings"));
    settings->SetHorizontalAlignment(gfx::ALIGN_LEFT);
  }

  views::View* AddRow(const std::u16string& label) {
    auto* row = AddChildView(std::make_unique<views::BoxLayoutView>());
    row->SetOrientation(views::BoxLayout::Orientation::kHorizontal);
    row->SetCrossAxisAlignment(views::BoxLayout::CrossAxisAlignment::kCenter);
    auto* text = row->AddChildView(std::make_unique<views::Label>(label));
    text->SetHorizontalAlignment(gfx::ALIGN_LEFT);
    row->SetFlexForView(text, 1);
    return row;
  }

  void AddCombobox(const std::u16string& label,
                   std::vector<std::u16string> items,
                   size_t selected,
                   void (ShieldsBubble::*handler)(size_t),
                   bool enabled) {
    views::View* row = AddRow(label);
    auto* combobox = row->AddChildView(std::make_unique<views::Combobox>(
        std::make_unique<ChoiceModel>(std::move(items))));
    combobox->SetSelectedIndex(selected);
    combobox->SetEnabled(enabled);
    combobox->GetViewAccessibility().SetName(label);
    combobox->SetCallback(base::BindRepeating(
        [](ShieldsBubble* self, views::Combobox* box,
           void (ShieldsBubble::*handler)(size_t)) {
          if (box->GetSelectedIndex()) {
            (self->*handler)(*box->GetSelectedIndex());
          }
        },
        base::Unretained(this), base::Unretained(combobox), handler));
  }

  void AddToggle(const std::u16string& label,
                 bool on,
                 void (ShieldsBubble::*handler)(bool)) {
    views::View* row = AddRow(label);
    auto* toggle = row->AddChildView(std::make_unique<views::ToggleButton>());
    toggle->SetIsOn(on);
    toggle->GetViewAccessibility().SetName(label);
    toggle->SetCallback(base::BindRepeating(
        [](ShieldsBubble* self, views::ToggleButton* button,
           void (ShieldsBubble::*handler)(bool)) {
          (self->*handler)(button->GetIsOn());
        },
        base::Unretained(this), base::Unretained(toggle), handler));
  }

  HostContentSettingsMap* content_settings() {
    return HostContentSettingsMapFactory::GetForProfile(profile_);
  }

  bool ScriptsBlocked() {
    return content_settings()->GetContentSetting(
               url_, url_, ContentSettingsType::JAVASCRIPT) ==
           CONTENT_SETTING_BLOCK;
  }

  int CookieChoice() {
    if (const base::DictValue* site =
            parallax::shields::GetSiteOverrides(prefs(), url_)) {
      if (std::optional<int> choice =
              site->FindInt(parallax::shields::kSiteCookies)) {
        return *choice;
      }
    }
    return content_settings()->GetContentSetting(
               url_, url_, ContentSettingsType::COOKIES) ==
                   CONTENT_SETTING_BLOCK
               ? 2
               : 1;
  }

  // Brave reloads the page after each change, so it shows at once.
  void Reload() {
    if (web_contents_) {
      web_contents_->GetController().Reload(content::ReloadType::NORMAL, true);
    }
  }

  void OnMasterToggled() {
    const bool up = master_->GetIsOn();
    parallax::shields::SetSiteOverride(
        prefs(), url_, parallax::shields::kSiteShields,
        up ? base::Value() : base::Value(false));
    status_->SetText(up ? u"Shields are up" : u"Shields are down for this site");
    Reload();
    GetWidget()->Close();
  }

  void OnAdsChanged(size_t index) {
    parallax::shields::SetSiteOverride(prefs(), url_,
                                       parallax::shields::kSiteAds,
                                       base::Value(IndexToMode(index)));
    Reload();
  }

  void OnFingerprintingChanged(size_t index) {
    parallax::shields::SetSiteOverride(prefs(), url_,
                                       parallax::shields::kSiteFingerprinting,
                                       base::Value(IndexToMode(index)));
    Reload();
  }

  void OnCookiesChanged(size_t index) {
    const int choice = IndexToMode(index);
    HostContentSettingsMap* map = content_settings();
    // This site's own cookies.
    map->SetContentSettingDefaultScope(
        url_, GURL(), ContentSettingsType::COOKIES,
        choice == 2 ? CONTENT_SETTING_BLOCK : CONTENT_SETTING_DEFAULT);
    // Cookies of other sites embedded here (a third-party cookie exception).
    map->SetContentSettingCustomScope(
        ContentSettingsPattern::Wildcard(),
        ContentSettingsPattern::FromURLToSchemefulSitePattern(url_),
        ContentSettingsType::COOKIES,
        choice == 0 ? CONTENT_SETTING_ALLOW : CONTENT_SETTING_DEFAULT);
    parallax::shields::SetSiteOverride(
        prefs(), url_, parallax::shields::kSiteCookies,
        choice == 1 ? base::Value() : base::Value(choice));
    Reload();
  }

  void OnScriptsToggled(bool block) {
    content_settings()->SetContentSettingDefaultScope(
        url_, GURL(), ContentSettingsType::JAVASCRIPT,
        block ? CONTENT_SETTING_BLOCK : CONTENT_SETTING_ALLOW);
    Reload();
  }

  void OnForgetToggled(bool forget) {
    parallax::shields::SetSiteOverride(prefs(), url_,
                                       parallax::shields::kSiteForgetMe,
                                       base::Value(forget));
  }

  void OnSettingsPressed() {
    NavigateParams params(browser_, GURL("chrome://settings/shields"),
                          ui::PAGE_TRANSITION_LINK);
    params.disposition = WindowOpenDisposition::SINGLETON_TAB;
    Navigate(&params);
    GetWidget()->Close();
  }

  raw_ptr<BrowserWindowInterface> browser_;
  base::WeakPtr<content::WebContents> web_contents_;
  const GURL url_;
  raw_ptr<Profile> profile_;
  raw_ptr<views::ToggleButton> master_ = nullptr;
  raw_ptr<views::Label> status_ = nullptr;
};

}  // namespace

ParallaxShieldsButton::ParallaxShieldsButton(BrowserWindowInterface* browser)
    : ToolbarButton(base::BindRepeating(&ParallaxShieldsButton::OnPressed,
                                        base::Unretained(this))),
      browser_(browser) {
  SetTooltipText(u"Shields");
  GetViewAccessibility().SetName(u"Shields");
  label()->SetFontList(
      label()->font_list().DeriveWithWeight(gfx::Font::Weight::MEDIUM));
  SetImageLabelSpacing(4);
  SetHorizontalAlignment(gfx::ALIGN_LEFT);
  if (Profile* profile = browser_->GetProfile()) {
    registrar_.Init(profile->GetPrefs());
    for (const char* pref : {parallax::shields::kSitesPref,
                             parallax::shields::kShowCountPref,
                             parallax::shields::kAdsPref}) {
      registrar_.Add(pref, base::BindRepeating(&ParallaxShieldsButton::Refresh,
                                               base::Unretained(this)));
    }
  }
}

ParallaxShieldsButton::~ParallaxShieldsButton() = default;

void ParallaxShieldsButton::SetWebContents(content::WebContents* web_contents) {
  if (web_contents_.get() != web_contents) {
    helper_observation_.Reset();
    web_contents_ = web_contents ? web_contents->GetWeakPtr() : nullptr;
    if (web_contents) {
      if (auto* helper =
              parallax::shields::ShieldsTabHelper::FromWebContents(
                  web_contents)) {
        helper_observation_.Observe(helper);
      }
    }
  }
  Refresh();
}

void ParallaxShieldsButton::OnShieldsCountChanged() {
  Refresh();
}

void ParallaxShieldsButton::OnShieldsTabHelperDestroying() {
  // The tab can go before the toolbar (window close, a hidden tab closing).
  helper_observation_.Reset();
}

void ParallaxShieldsButton::Refresh() {
  int count = 0;
  bool up = true;
  bool web = false;
  if (web_contents_) {
    const GURL url = web_contents_->GetLastCommittedURL();
    web = url.SchemeIsHTTPOrHTTPS();
    Profile* profile =
        Profile::FromBrowserContext(web_contents_->GetBrowserContext());
    up = !web || (parallax::shields::AreShieldsUp(profile->GetPrefs(), url) &&
                  parallax::shields::GetAdsMode(profile->GetPrefs(), url) !=
                      AdsMode::kOff);
    if (auto* helper = parallax::shields::ShieldsTabHelper::FromWebContents(
            web_contents_.get())) {
      count = helper->blocked_count();
    }
    if (!profile->GetPrefs()->GetBoolean(parallax::shields::kShowCountPref)) {
      count = 0;
    }
  }
  shields_up_ = up;
  SetText(web && up && count > 0 ? base::NumberToString16(count)
                                 : std::u16string());
  SetLabelSideSpacing(web && up && count > 0 ? 4 : 0);
  SetTooltipText(!web  ? u"Shields"
                 : up ? u"Shields are up"
                      : u"Shields are down for this site");
  UpdateIcon();
}

void ParallaxShieldsButton::UpdateIcon() {
  const gfx::VectorIcon& icon = gfx::ParallaxLucideIcon("shield");
  if (shields_up_ || !GetColorProvider()) {
    UpdateIconsWithStandardColors(icon);
    return;
  }
  // A site with Shields down shows a faded shield.
  const SkColor faded = SkColorSetA(GetForegroundColor(STATE_NORMAL), 0x70);
  UpdateIconsWithColors(icon, faded, faded, faded, faded);
}

void ParallaxShieldsButton::OnThemeChanged() {
  ToolbarButton::OnThemeChanged();
  for (auto state : {STATE_NORMAL, STATE_HOVERED, STATE_PRESSED}) {
    SetTextColor(state, GetForegroundColor(state));
  }
  UpdateIcon();
}

void ParallaxShieldsButton::OnPressed() {
  if (!web_contents_) {
    return;
  }
  if (bubble_widget_ && !bubble_widget_->IsClosed()) {
    bubble_widget_->Close();
    return;
  }
  bubble_widget_.reset();
  bubble_delegate_ = std::make_unique<views::BubbleDialogDelegate>(
      this, views::BubbleBorder::TOP_RIGHT,
      views::BubbleBorder::DIALOG_SHADOW, /*autosize=*/true);
  bubble_delegate_->SetButtons(
      static_cast<int>(ui::mojom::DialogButton::kNone));
  bubble_delegate_->SetShowCloseButton(false);
  bubble_delegate_->set_fixed_width(320);
  bubble_delegate_->set_margins(gfx::Insets::VH(14, 16));
  bubble_delegate_->SetContentsView(
      std::make_unique<ShieldsBubble>(browser_, web_contents_.get()));
  bubble_widget_ = base::WrapUnique(
      views::BubbleDialogDelegate::CreateBubbleDeprecated(
          bubble_delegate_.get(),
          views::Widget::InitParams::CLIENT_OWNS_WIDGET));
  ReleaseAnchorWhenClosed::Attach(bubble_widget_.get(),
                                  bubble_delegate_.get());
  bubble_widget_->Show();
}

BEGIN_METADATA(ParallaxShieldsButton)
END_METADATA
