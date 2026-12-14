// Copyright 2026 The Parallax Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "chrome/browser/ui/views/tabs/parallax_hidden_tabs.h"

#include <algorithm>
#include <string>
#include <utility>

#include "base/functional/bind.h"
#include "base/memory/ptr_util.h"
#include "base/memory/weak_ptr.h"
#include "base/strings/string_number_conversions.h"
#include "base/strings/utf_string_conversions.h"
#include "base/scoped_observation.h"
#include "base/task/sequenced_task_runner.h"
#include "base/time/time.h"
#include "base/timer/timer.h"
#include "cc/paint/paint_flags.h"
#include "chrome/app/chrome_command_ids.h"
#include "chrome/browser/profiles/profile.h"
#include "chrome/browser/sessions/session_service.h"
#include "chrome/browser/sessions/session_service_factory.h"
#include "chrome/browser/sessions/tab_restore_service_factory.h"
#include "chrome/browser/ui/browser_commands.h"
#include "chrome/browser/ui/browser_tabstrip.h"
#include "chrome/browser/ui/browser_window/public/browser_window_interface.h"
#include "chrome/browser/ui/browser_window/public/browser_window_interface_iterator.h"
#include "chrome/browser/ui/tabs/tab_enums.h"
#include "chrome/browser/ui/tabs/tab_model.h"
#include "chrome/browser/ui/tabs/parallax_tab_strip_hooks.h"
#include "chrome/browser/ui/tabs/tab_muted_utils.h"
#include "chrome/browser/ui/tabs/tab_strip_model.h"
#include "chrome/browser/ui/tabs/tab_strip_model_delegate.h"
#include "chrome/browser/ui/views/controls/hover_button.h"
#include "chrome/browser/ui/views/tabs/tab_strip_control_button.h"
#include "components/favicon/content/content_favicon_driver.h"
#include "components/sessions/content/content_live_tab.h"
#include "components/sessions/content/session_tab_helper.h"
#include "components/sessions/core/tab_restore_service.h"
#include "content/public/browser/web_contents.h"
#include "content/public/browser/web_contents_observer.h"
#include "third_party/skia/include/core/SkColor.h"
#include "ui/base/metadata/metadata_header_macros.h"
#include "ui/base/metadata/metadata_impl_macros.h"
#include "ui/base/models/image_model.h"
#include "ui/base/mojom/dialog_button.mojom.h"
#include "ui/color/color_id.h"
#include "ui/color/color_provider.h"
#include "ui/compositor/paint_recorder.h"
#include "ui/events/event.h"
#include "ui/gfx/canvas.h"
#include "ui/gfx/font_list.h"
#include "ui/gfx/geometry/insets.h"
#include "ui/gfx/geometry/point.h"
#include "ui/gfx/geometry/rect.h"
#include "ui/gfx/parallax_lucide_icons.h"
#include "ui/gfx/text_constants.h"
#include "ui/views/accessibility/view_accessibility.h"
#include "ui/views/bubble/bubble_border.h"
#include "ui/views/bubble/bubble_dialog_delegate_view.h"
#include "ui/views/controls/button/image_button.h"
#include "ui/views/controls/button/image_button_factory.h"
#include "ui/views/controls/button/label_button.h"
#include "ui/views/controls/image_view.h"
#include "ui/views/controls/label.h"
#include "ui/views/controls/separator.h"
#include "ui/views/layout/box_layout.h"
#include "ui/views/layout/parallax_shape.h"
#include "ui/views/paint_info.h"
#include "ui/views/style/typography.h"
#include "ui/views/view_class_properties.h"
#include "ui/views/widget/widget.h"
#include "ui/views/widget/widget_delegate.h"
#include "ui/views/widget/widget_observer.h"

namespace {

constexpr int kIconSize = 16;
constexpr int kRowButtonIconSize = 12;
constexpr int kListWidth = 300;
constexpr int kPeekWidth = 260;
constexpr size_t kPeekMaxRows = 8;
constexpr base::TimeDelta kPeekDelay = base::Milliseconds(250);
// Slack around the button for a dragged tab, as in Parallax WebKit.
constexpr int kDropSlack = 6;

// Tells the list when a hidden tab starts or stops playing or is muted, so
// the button's speaker mark and the open list follow it.
class AudioWatcher : public content::WebContentsObserver {
 public:
  AudioWatcher(content::WebContents* contents, base::RepeatingClosure changed)
      : content::WebContentsObserver(contents), changed_(std::move(changed)) {}

  void OnAudioStateChanged(bool audible) override { changed_.Run(); }
  void DidUpdateAudioMutingState(bool muted) override { changed_.Run(); }

 private:
  base::RepeatingClosure changed_;
};

bool IsPlaying(content::WebContents* contents) {
  return contents->IsCurrentlyAudible() && !contents->IsAudioMuted();
}

bool ShowsSpeaker(content::WebContents* contents) {
  return contents->IsCurrentlyAudible() || contents->IsAudioMuted();
}

std::u16string TitleFor(content::WebContents* contents) {
  std::u16string title = contents->GetTitle();
  if (title.empty()) {
    title = base::UTF8ToUTF16(contents->GetVisibleURL().spec());
  }
  return title;
}

ui::ImageModel LucideImage(std::string_view name,
                           int size = kIconSize,
                           ui::ColorId color = ui::kColorMenuIcon) {
  return ui::ImageModel::FromVectorIcon(gfx::ParallaxLucideIcon(name), color,
                                        size);
}

ui::ImageModel FaviconFor(content::WebContents* contents) {
  if (auto* const favicons =
          favicon::ContentFaviconDriver::FromWebContents(contents)) {
    const gfx::Image image = favicons->GetFavicon();
    if (!image.IsEmpty()) {
      return ui::ImageModel::FromImage(image);
    }
  }
  return LucideImage("app-window");
}

}  // namespace

struct ParallaxHiddenTabs::Entry {
  std::unique_ptr<tabs::TabModel> tab;
  bool pinned = false;
  std::unique_ptr<AudioWatcher> audio;
};

DEFINE_USER_DATA(ParallaxHiddenTabs);

ParallaxHiddenTabs::ParallaxHiddenTabs(BrowserWindowInterface* browser)
    : browser_(browser),
      scoped_unowned_user_data_(browser->GetUnownedUserDataHost(), *this) {
  SetParallaxKeepWindowOpenHook(&ParallaxHiddenTabs::ShouldKeepWindowOpen);
}

ParallaxHiddenTabs::~ParallaxHiddenTabs() {
  // The window is closing: its hidden tabs go with it. They stay in the
  // session, which records the window's close (or keeps it, on quit).
  for (Entry& entry : hidden_) {
    entry.audio.reset();
  }
  hidden_.clear();
}

// static
ParallaxHiddenTabs* ParallaxHiddenTabs::From(BrowserWindowInterface* browser) {
  return browser ? Get(browser->GetUnownedUserDataHost()) : nullptr;
}

// static
void ParallaxHiddenTabs::MaybeHideRestoredTab(
    content::WebContents* contents,
    const std::map<std::string, std::string>& extra_data) {
  const auto it = extra_data.find(kSessionKey);
  if (!contents || it == extra_data.end() || it->second != "1") {
    return;
  }
  tabs::TabInterface* const tab = tabs::TabInterface::MaybeGetFromContents(
      contents);
  if (!tab) {
    return;
  }
  // After the restore: the rest of the window's tabs go in first.
  base::SequencedTaskRunner::GetCurrentDefault()->PostTask(
      FROM_HERE, base::BindOnce(
                     [](tabs::TabHandle handle) {
                       tabs::TabInterface* const tab = handle.Get();
                       if (!tab) {
                         return;
                       }
                       if (auto* const hidden = ParallaxHiddenTabs::From(
                               tab->GetBrowserWindowInterface())) {
                         hidden->Hide(tab);
                       }
                     },
                     tab->GetHandle()));
}

// static
ParallaxHiddenTabs* ParallaxHiddenTabs::FindOwner(
    const tabs::TabInterface* tab,
    size_t* index) {
  ParallaxHiddenTabs* owner = nullptr;
  if (!tab) {
    return nullptr;
  }
  ForEachCurrentBrowserWindowInterfaceOrderedByActivation(
      [&](BrowserWindowInterface* browser) {
        ParallaxHiddenTabs* const hidden = From(browser);
        if (!hidden) {
          return true;
        }
        for (size_t i = 0; i < hidden->hidden_.size(); ++i) {
          if (hidden->hidden_[i].tab.get() == tab) {
            owner = hidden;
            if (index) {
              *index = i;
            }
            return false;
          }
        }
        return true;
      });
  return owner;
}

// static
bool ParallaxHiddenTabs::ShouldKeepWindowOpen(
    TabStripModelDelegate* delegate) {
  ParallaxHiddenTabs* const hidden =
      delegate ? From(delegate->GetBrowserWindowInterface()) : nullptr;
  return hidden && hidden->count() > 0;
}

bool ParallaxHiddenTabs::CanHide(tabs::TabInterface* tab) const {
  if (!tab || tab->IsSplit()) {
    return false;
  }
  const TabStripModel* const model = browser_->GetTabStripModel();
  return model && model->GetIndexOfTab(tab) != TabStripModel::kNoTab;
}

void ParallaxHiddenTabs::Hide(tabs::TabInterface* tab) {
  if (!CanHide(tab)) {
    return;
  }
  TabStripModel* const model = browser_->GetTabStripModel();
  // An empty strip closes the window, and the hidden tab with it.
  if (model->count() == 1) {
    chrome::AddTabAt(browser_, GURL(), -1, /*foreground=*/true);
  }
  const int index = model->GetIndexOfTab(tab);
  if (index == TabStripModel::kNoTab) {
    return;
  }
  Entry entry;
  entry.pinned = model->IsTabPinned(index);
  entry.tab = model->DetachTabAtForInsertion(index);
  if (!entry.tab) {
    return;
  }
  content::WebContents* const contents = entry.tab->GetContents();
  entry.audio = std::make_unique<AudioWatcher>(
      contents, base::BindRepeating(&ParallaxHiddenTabs::NotifyChanged,
                                    base::Unretained(this)));
  hidden_.push_back(std::move(entry));
  // The session keeps the tab (detaching doesn't close it there), marked
  // hidden so restore hides it again.
  MarkInSession(contents, true);
  NotifyChanged();
  // A playing video floats, as when switching away from the tab.
  RunParallaxTabHiddenHook(contents, true);
}

void ParallaxHiddenTabs::MarkInSession(content::WebContents* contents,
                                       bool hidden) {
  SessionService* const session =
      SessionServiceFactory::GetForProfileIfExisting(browser_->GetProfile());
  if (!session || !contents) {
    return;
  }
  session->AddTabExtraData(browser_->GetSessionID(),
                           sessions::SessionTabHelper::IdForTab(contents),
                           kSessionKey, hidden ? "1" : "0");
}

void ParallaxHiddenTabs::Insert(Entry entry, bool activate) {
  TabStripModel* const model = browser_->GetTabStripModel();
  entry.audio.reset();
  content::WebContents* const contents = entry.tab->GetContents();
  int add_types = activate ? AddTabTypes::ADD_ACTIVE : AddTabTypes::ADD_NONE;
  int index = model->count();
  if (entry.pinned) {
    add_types |= AddTabTypes::ADD_PINNED;
    index = model->IndexOfFirstNonPinnedTab();
  }
  model->InsertDetachedTabAt(index, std::move(entry.tab), add_types);
  MarkInSession(contents, false);
}

void ParallaxHiddenTabs::Destroy(Entry entry, bool remember) {
  entry.audio.reset();
  content::WebContents* const contents = entry.tab->GetContents();
  Profile* const profile = browser_->GetProfile();
  if (remember) {
    if (sessions::TabRestoreService* const restore =
            TabRestoreServiceFactory::GetForProfile(profile)) {
      restore->CreateHistoricalTab(
          sessions::ContentLiveTab::GetOrCreateForWebContents(contents), -1);
    }
  }
  if (SessionService* const session =
          SessionServiceFactory::GetForProfileIfExisting(profile)) {
    session->TabClosing(contents);
  }
  entry.tab.reset();
}

void ParallaxHiddenTabs::Show(size_t index) {
  if (index >= hidden_.size()) {
    return;
  }
  Entry entry = std::move(hidden_[index]);
  hidden_.erase(hidden_.begin() + index);
  content::WebContents* const contents = entry.tab->GetContents();
  Insert(std::move(entry), /*activate=*/true);
  NotifyChanged();
  // Back on the strip and selected: a video floated by Hide goes back in.
  RunParallaxTabHiddenHook(contents, false);
}

void ParallaxHiddenTabs::ShowAll() {
  std::vector<Entry> entries = std::move(hidden_);
  hidden_.clear();
  for (Entry& entry : entries) {
    Insert(std::move(entry), /*activate=*/false);
  }
  NotifyChanged();
}

void ParallaxHiddenTabs::Close(size_t index) {
  if (index >= hidden_.size()) {
    return;
  }
  Entry entry = std::move(hidden_[index]);
  hidden_.erase(hidden_.begin() + index);
  Destroy(std::move(entry), /*remember=*/true);
  NotifyChanged();
}

void ParallaxHiddenTabs::CloseAll() {
  std::vector<Entry> entries = std::move(hidden_);
  hidden_.clear();
  for (Entry& entry : entries) {
    Destroy(std::move(entry), /*remember=*/true);
  }
  NotifyChanged();
}

void ParallaxHiddenTabs::ToggleMuted(size_t index) {
  content::WebContents* const contents = GetContentsAt(index);
  if (!contents) {
    return;
  }
  SetTabAudioMuted(contents, !contents->IsAudioMuted(),
                   TabMutedReason::kAudioIndicator, std::string());
  NotifyChanged();
}

size_t ParallaxHiddenTabs::count() const {
  return hidden_.size();
}

content::WebContents* ParallaxHiddenTabs::GetContentsAt(size_t index) const {
  return index < hidden_.size() ? hidden_[index].tab->GetContents() : nullptr;
}

tabs::TabInterface* ParallaxHiddenTabs::GetTabAt(size_t index) const {
  return index < hidden_.size() ? hidden_[index].tab.get() : nullptr;
}

bool ParallaxHiddenTabs::IsPinnedAt(size_t index) const {
  return index < hidden_.size() && hidden_[index].pinned;
}

bool ParallaxHiddenTabs::IsAnyAudible() const {
  for (const Entry& entry : hidden_) {
    content::WebContents* const contents = entry.tab->GetContents();
    if (contents && IsPlaying(contents)) {
      return true;
    }
  }
  return false;
}

base::CallbackListSubscription ParallaxHiddenTabs::RegisterChanged(
    base::RepeatingClosure callback) {
  return changed_.Add(std::move(callback));
}

void ParallaxHiddenTabs::NotifyChanged() {
  changed_.Notify();
}

void ParallaxHiddenTabs::ShowList() {
  if (show_list_) {
    // After whatever menu asked for it has closed.
    base::SequencedTaskRunner::GetCurrentDefault()->PostTask(FROM_HERE,
                                                             show_list_);
  }
}

bool ParallaxHiddenTabs::UpdateDragOver(const gfx::Point* point_in_screen) {
  bool over = false;
  if (point_in_screen && button_ && button_->GetWidget() &&
      button_->GetVisible()) {
    gfx::Rect bounds = button_->GetBoundsInScreen();
    bounds.Outset(kDropSlack);
    over = bounds.Contains(*point_in_screen);
  }
  if (over != drop_targeted_) {
    drop_targeted_ = over;
    NotifyChanged();
  }
  return over;
}

void ParallaxHiddenTabs::SetButton(views::View* button,
                                   base::RepeatingClosure show_list) {
  button_ = button;
  show_list_ = std::move(show_list);
  if (!button_ && drop_targeted_) {
    drop_targeted_ = false;
  }
}

// ---------------------------------------------------------------------------
// The list under the button, and the peek shown while resting on it.

namespace {

class HiddenTabsListView : public views::View {
  METADATA_HEADER(HiddenTabsListView, views::View)

 public:
  enum class Mode { kList, kPeek };

  HiddenTabsListView(BrowserWindowInterface* browser, Mode mode)
      : browser_(browser), mode_(mode) {
    SetLayoutManager(std::make_unique<views::BoxLayout>(
        views::BoxLayout::Orientation::kVertical,
        mode_ == Mode::kPeek ? gfx::Insets::VH(10, 12) : gfx::Insets::VH(6, 6)));
    if (ParallaxHiddenTabs* const list = ParallaxHiddenTabs::From(browser_)) {
      subscription_ = list->RegisterChanged(base::BindRepeating(
          &HiddenTabsListView::ScheduleRebuild, base::Unretained(this)));
    }
    Rebuild();
  }

  ~HiddenTabsListView() override = default;

  gfx::Size CalculatePreferredSize(
      const views::SizeBounds& available_size) const override {
    const int width = mode_ == Mode::kPeek ? kPeekWidth : kListWidth;
    return gfx::Size(width, GetLayoutManager()->GetPreferredHeightForWidth(
                                this, width));
  }

 private:
  ParallaxHiddenTabs* list() const {
    return ParallaxHiddenTabs::From(browser_);
  }

  // Changes can come from a button in this view (close, mute): rebuild once
  // its press has unwound.
  void ScheduleRebuild() {
    if (rebuild_pending_) {
      return;
    }
    rebuild_pending_ = true;
    base::SequencedTaskRunner::GetCurrentDefault()->PostTask(
        FROM_HERE, base::BindOnce(&HiddenTabsListView::Rebuild,
                                  weak_factory_.GetWeakPtr()));
  }

  void Rebuild() {
    rebuild_pending_ = false;
    // Showing a tab closes the list first, then the change notification
    // posts a rebuild: a closed bubble has no delegate left to size.
    if (views::Widget* const widget = GetWidget();
        widget && (widget->IsClosed() || !widget->widget_delegate())) {
      return;
    }
    RemoveAllChildViews();
    ParallaxHiddenTabs* const list = this->list();
    const size_t count = list ? list->count() : 0;
    if (mode_ == Mode::kPeek) {
      BuildPeek(list, count);
    } else {
      BuildList(list, count);
    }
    PreferredSizeChanged();
    if (views::Widget* const widget = GetWidget();
        widget && widget->widget_delegate()) {
      if (auto* const bubble =
              widget->widget_delegate()->AsBubbleDialogDelegate()) {
        bubble->SizeToContents();
      }
    }
  }

  views::Label* AddCaption(views::View* parent, const std::u16string& text) {
    auto* const label = parent->AddChildView(std::make_unique<views::Label>(
        text, views::style::CONTEXT_LABEL, views::style::STYLE_SECONDARY));
    label->SetHorizontalAlignment(gfx::ALIGN_LEFT);
    label->SetFontList(label->font_list().DeriveWithSizeDelta(-2).DeriveWithWeight(
        gfx::Font::Weight::SEMIBOLD));
    return label;
  }

  views::Label* AddHint(const std::u16string& text, const gfx::Insets& margins) {
    auto* const hint = AddChildView(std::make_unique<views::Label>(
        text, views::style::CONTEXT_LABEL, views::style::STYLE_SECONDARY));
    hint->SetMultiLine(true);
    hint->SetHorizontalAlignment(gfx::ALIGN_LEFT);
    hint->SetProperty(views::kMarginsKey, margins);
    return hint;
  }

  void BuildPeek(ParallaxHiddenTabs* list, size_t count) {
    AddCaption(this, count == 0 ? u"No Hidden Tabs" : u"Hidden Tabs")
        ->SetProperty(views::kMarginsKey,
                      gfx::Insets::TLBR(0, 0, count == 0 ? 0 : 4, 0));
    if (count == 0) {
      AddHint(u"Right-click a tab ▸ Hide Tab, or drag a tab here.",
              gfx::Insets::TLBR(4, 0, 0, 0));
      return;
    }
    for (size_t i = 0; i < std::min(count, kPeekMaxRows); ++i) {
      content::WebContents* const contents = list->GetContentsAt(i);
      auto* const row = AddChildView(std::make_unique<views::View>());
      auto* const layout =
          row->SetLayoutManager(std::make_unique<views::BoxLayout>(
              views::BoxLayout::Orientation::kHorizontal, gfx::Insets(), 8));
      layout->set_cross_axis_alignment(
          views::BoxLayout::CrossAxisAlignment::kCenter);
      row->SetPreferredSize(gfx::Size(kPeekWidth - 24, 24));
      auto* const icon = row->AddChildView(
          std::make_unique<views::ImageView>(FaviconFor(contents)));
      icon->SetImageSize(gfx::Size(kIconSize, kIconSize));
      auto* const title = row->AddChildView(std::make_unique<views::Label>(
          TitleFor(contents), views::style::CONTEXT_LABEL,
          views::style::STYLE_PRIMARY));
      title->SetHorizontalAlignment(gfx::ALIGN_LEFT);
      title->SetElideBehavior(gfx::ELIDE_TAIL);
      layout->SetFlexForView(title, 1);
      if (ShowsSpeaker(contents)) {
        row->AddChildView(std::make_unique<views::ImageView>(LucideImage(
            contents->IsAudioMuted() ? "volume-x" : "volume-2", 11,
            ui::kColorIconSecondary)));
      }
    }
    if (count > kPeekMaxRows) {
      AddHint(base::NumberToString16(count - kPeekMaxRows) + u" more",
              gfx::Insets::TLBR(2, 0, 0, 0));
    }
  }

  void BuildList(ParallaxHiddenTabs* list, size_t count) {
    // Header: the caption, and Show All when there is something to show.
    auto* const header = AddChildView(std::make_unique<views::View>());
    auto* const header_layout =
        header->SetLayoutManager(std::make_unique<views::BoxLayout>(
            views::BoxLayout::Orientation::kHorizontal,
            gfx::Insets::TLBR(4, 8, 6, 4)));
    header_layout->set_cross_axis_alignment(
        views::BoxLayout::CrossAxisAlignment::kCenter);
    header_layout->SetFlexForView(AddCaption(header, u"Hidden Tabs"), 1);
    if (count > 0) {
      auto* const show_all =
          header->AddChildView(std::make_unique<views::LabelButton>(
              base::BindRepeating(&HiddenTabsListView::OnShowAll,
                                  base::Unretained(this)),
              u"Show All"));
      show_all->SetTooltipText(u"Put every hidden tab back on the strip");
    }

    if (count == 0) {
      AddHint(u"Right-click a tab and choose Hide Tab, or drag a tab here. "
              u"It keeps running, so music keeps playing.",
              gfx::Insets::TLBR(0, 8, 8, 8));
    }
    for (size_t i = 0; i < count; ++i) {
      AddTabRow(list->GetContentsAt(i), i);
    }

    AddChildView(std::make_unique<views::Separator>())
        ->SetProperty(views::kMarginsKey, gfx::Insets::VH(6, 0));
    auto* const search = AddChildView(std::make_unique<HoverButton>(
        base::BindRepeating(&HiddenTabsListView::OnSearchTabs,
                            base::Unretained(this)),
        LucideImage("search"), u"Search Tabs"));
    search->SetTooltipText(u"Search Tabs");
  }

  void AddTabRow(content::WebContents* contents, size_t index) {
    auto* const row = AddChildView(std::make_unique<views::View>());
    auto* const layout =
        row->SetLayoutManager(std::make_unique<views::BoxLayout>(
            views::BoxLayout::Orientation::kHorizontal,
            gfx::Insets::TLBR(0, 0, 0, 4), 2));
    layout->set_cross_axis_alignment(
        views::BoxLayout::CrossAxisAlignment::kCenter);

    const std::u16string title = TitleFor(contents);
    auto* const show = row->AddChildView(std::make_unique<HoverButton>(
        base::BindRepeating(&HiddenTabsListView::OnShow,
                            base::Unretained(this), index),
        FaviconFor(contents), title));
    show->SetTooltipText(
        base::UTF8ToUTF16(contents->GetVisibleURL().spec()));
    show->GetViewAccessibility().SetName(u"Show " + title);
    layout->SetFlexForView(show, 1);

    if (ShowsSpeaker(contents)) {
      const bool muted = contents->IsAudioMuted();
      auto* const mute = row->AddChildView(
          views::CreateVectorImageButtonWithNativeTheme(
              base::BindRepeating(&HiddenTabsListView::OnToggleMuted,
                                  base::Unretained(this), index),
              gfx::ParallaxLucideIcon(muted ? "volume-x" : "volume-2"),
              kRowButtonIconSize));
      mute->SetTooltipText(muted ? u"Unmute Site" : u"Mute Site");
      mute->SetPreferredSize(gfx::Size(22, 22));
    }
    auto* const close = row->AddChildView(
        views::CreateVectorImageButtonWithNativeTheme(
            base::BindRepeating(&HiddenTabsListView::OnClose,
                                base::Unretained(this), index),
            gfx::ParallaxLucideIcon("x"), kRowButtonIconSize));
    close->SetTooltipText(u"Close Tab");
    close->GetViewAccessibility().SetName(u"Close " + title);
    close->SetPreferredSize(gfx::Size(22, 22));
  }

  void CloseBubble() {
    if (views::Widget* const widget = GetWidget()) {
      widget->Close();
    }
  }

  void OnShow(size_t index) {
    ParallaxHiddenTabs* const list = this->list();
    CloseBubble();
    if (list) {
      list->Show(index);
    }
  }

  void OnShowAll() {
    ParallaxHiddenTabs* const list = this->list();
    CloseBubble();
    if (list) {
      list->ShowAll();
    }
  }

  void OnClose(size_t index) {
    ParallaxHiddenTabs* const list = this->list();
    if (!list) {
      return;
    }
    list->Close(index);
    // As in Parallax WebKit: the list goes away with the last hidden tab.
    if (list->count() == 0) {
      CloseBubble();
    }
  }

  void OnToggleMuted(size_t index) {
    if (ParallaxHiddenTabs* const list = this->list()) {
      list->ToggleMuted(index);
    }
  }

  void OnSearchTabs() {
    CloseBubble();
    BrowserWindowInterface* const browser = browser_;
    base::SequencedTaskRunner::GetCurrentDefault()->PostDelayedTask(
        FROM_HERE,
        base::BindOnce(
            [](base::WeakPtr<BrowserWindowInterface> browser) {
              if (browser) {
                chrome::ExecuteCommand(browser.get(), IDC_TAB_SEARCH);
              }
            },
            browser->GetWeakPtr()),
        base::Milliseconds(120));
  }

  const raw_ptr<BrowserWindowInterface> browser_;
  const Mode mode_;
  bool rebuild_pending_ = false;
  base::CallbackListSubscription subscription_;
  base::WeakPtrFactory<HiddenTabsListView> weak_factory_{this};
};

BEGIN_METADATA(HiddenTabsListView)
END_METADATA

// The list or the peek. The button owns both the widget and its delegate
// (CLIENT_OWNS_WIDGET); the widget goes first.
struct Popup {
  Popup() = default;
  Popup(Popup&&) = default;
  Popup& operator=(Popup&& other) {
    Reset();
    widget = std::move(other.widget);
    delegate = std::move(other.delegate);
    return *this;
  }
  ~Popup() { Reset(); }

  bool IsOpen() const { return widget && !widget->IsClosed(); }
  void Reset() {
    widget.reset();
    delegate.reset();
  }

  std::unique_ptr<views::Widget> widget;
  std::unique_ptr<views::BubbleDialogDelegate> delegate;
};

// A Popup keeps its delegate after the bubble closes (until the next Reset).
// A BubbleDialogDelegate observes its anchor's widget for as long as it has
// an anchor, and forwards theme changes to its own widget, which is gone once
// the bubble closed: a macOS appearance change then crashed in
// AnchorWidgetObserver::OnWidgetThemeChanged. So drop the anchor as soon as
// the bubble widget is destroyed. Deletes itself.
class ReleaseAnchorWhenClosed : public views::WidgetObserver {
 public:
  static void Attach(views::Widget* widget,
                     views::BubbleDialogDelegate* delegate) {
    new ReleaseAnchorWhenClosed(widget, delegate);
  }

  void OnWidgetDestroying(views::Widget* widget) override {
    observation_.Reset();
    // Popup::Reset destroys the widget before the delegate, so it is alive.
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

// Opens the list or the peek under `anchor`.
Popup ShowPopup(views::View* anchor,
                BrowserWindowInterface* browser,
                HiddenTabsListView::Mode mode) {
  const bool peek = mode == HiddenTabsListView::Mode::kPeek;
  Popup popup;
  popup.delegate = std::make_unique<views::BubbleDialogDelegate>(
      anchor, views::BubbleBorder::TOP_RIGHT,
      views::BubbleBorder::DIALOG_SHADOW, /*autosize=*/true);
  views::BubbleDialogDelegate* const delegate = popup.delegate.get();
  delegate->set_margins(gfx::Insets());
  delegate->SetButtons(static_cast<int>(ui::mojom::DialogButton::kNone));
  delegate->SetShowCloseButton(false);
  delegate->set_highlight_button_when_shown(!peek);
  if (peek) {
    delegate->SetCanActivate(false);
    delegate->set_close_on_deactivate(false);
    delegate->set_focus_traversable_from_anchor_view(false);
  }
  delegate->SetContentsView(
      std::make_unique<HiddenTabsListView>(browser, mode));
  popup.widget = base::WrapUnique(
      views::BubbleDialogDelegate::CreateBubbleDeprecated(
          delegate, views::Widget::InitParams::CLIENT_OWNS_WIDGET));
  ReleaseAnchorWhenClosed::Attach(popup.widget.get(), delegate);
  if (peek) {
    popup.widget->ShowInactive();
  } else {
    popup.widget->Show();
  }
  return popup;
}

// ---------------------------------------------------------------------------
// The button.

class HiddenTabsButton : public TabStripControlButton,
                         public views::WidgetObserver {
  METADATA_HEADER(HiddenTabsButton, TabStripControlButton)

 public:
  // The list is looked up each time: it goes away before this button when
  // the window closes.
  HiddenTabsButton(BrowserWindowInterface* browser, ParallaxHiddenTabs* list)
      : TabStripControlButton(
            browser,
            base::BindRepeating(&HiddenTabsButton::ShowList,
                                base::Unretained(this)),
            gfx::ParallaxLucideIcon("archive")),
        browser_(browser) {
    subscription_ = list->RegisterChanged(base::BindRepeating(
        &HiddenTabsButton::OnListChanged, base::Unretained(this)));
    list->SetButton(this, base::BindRepeating(&HiddenTabsButton::ShowList,
                                              weak_factory_.GetWeakPtr()));
    UpdateTooltip();
  }

  ~HiddenTabsButton() override {
    if (ParallaxHiddenTabs* const list = ParallaxHiddenTabs::From(browser_)) {
      list->SetButton(nullptr, base::RepeatingClosure());
    }
    peek_timer_.Stop();
    peek_.Reset();
    list_observation_.Reset();
    list_.Reset();
  }

  // views::WidgetObserver (the list):
  void OnWidgetClosing(views::Widget* widget) override {
    list_closed_at_ = base::TimeTicks::Now();
  }
  void OnWidgetDestroying(views::Widget* widget) override {
    list_observation_.Reset();
  }

  // views::View:
  void OnMouseEntered(const ui::MouseEvent& event) override {
    TabStripControlButton::OnMouseEntered(event);
    if (!list_.IsOpen()) {
      peek_timer_.Start(FROM_HERE, kPeekDelay,
                        base::BindOnce(&HiddenTabsButton::ShowPeek,
                                       base::Unretained(this)));
    }
  }

  void OnMouseExited(const ui::MouseEvent& event) override {
    TabStripControlButton::OnMouseExited(event);
    ClosePeek();
  }

  void PaintChildren(const views::PaintInfo& info) override {
    TabStripControlButton::PaintChildren(info);
    ParallaxHiddenTabs* const list = ParallaxHiddenTabs::From(browser_);
    const ui::ColorProvider* const colors = GetColorProvider();
    if (!list || !colors) {
      return;
    }
    const size_t count = list->count();
    if (count == 0 && !list->drop_targeted()) {
      return;
    }
    ui::PaintRecorder recorder(info.context(), info.paint_recording_size(),
                               info.paint_recording_scale_x(),
                               info.paint_recording_scale_y(), nullptr);
    gfx::Canvas* const canvas = recorder.canvas();
    const SkColor fill = colors->GetColor(ui::kColorSysOnSurface);
    const SkColor ink = colors->GetColor(ui::kColorSysSurface);
    cc::PaintFlags flags;
    flags.setAntiAlias(true);

    if (list->drop_targeted()) {
      // A tab dragged over the button: the accent outline, as in WebKit.
      flags.setStyle(cc::PaintFlags::kStroke_Style);
      flags.setStrokeWidth(1.5f);
      flags.setColor(colors->GetColor(ui::kColorSysPrimary));
      gfx::RectF outline(GetLocalBounds());
      outline.Inset(0.75f);
      canvas->DrawRoundRect(
          outline, views::ParallaxRadius(views::ParallaxShape::kControl),
          flags);
      flags.setStyle(cc::PaintFlags::kFill_Style);
    }
    if (count == 0) {
      return;
    }

    // The count badge: text color, window color digits, like WebKit's.
    const std::u16string label =
        count > 9 ? u"9+" : base::NumberToString16(count);
    const gfx::FontList font = gfx::FontList().DeriveWithSizeDelta(-4).Derive(
        0, gfx::Font::NORMAL, gfx::Font::Weight::SEMIBOLD);
    const int text_width = gfx::Canvas::GetStringWidth(label, font);
    const int badge_height = 11;
    const int badge_width = std::max(badge_height, text_width + 5);
    const gfx::Rect badge(width() - badge_width, 0, badge_width, badge_height);
    flags.setColor(fill);
    const float radius = std::min<float>(
        badge_height / 2.f, views::ParallaxRadius(views::ParallaxShape::kBadge));
    canvas->DrawRoundRect(gfx::RectF(badge), radius, flags);
    canvas->DrawStringRectWithFlags(label, font, ink, badge,
                                    gfx::Canvas::TEXT_ALIGN_CENTER);

    if (list->IsAnyAudible()) {
      // The speaker at the bottom right while a hidden tab is playing.
      const gfx::ImageSkia speaker = ui::ImageModel::FromVectorIcon(
          gfx::ParallaxLucideIcon("volume-2"), ui::kColorSysOnSurface, 9)
          .Rasterize(colors);
      const gfx::Rect mark(width() - 11, height() - 11, 11, 11);
      flags.setColor(ink);
      canvas->DrawRoundRect(gfx::RectF(mark), 2.f, flags);
      canvas->DrawImageInt(speaker, mark.x() + 1, mark.y() + 1);
    }
  }

 private:
  void OnListChanged() {
    UpdateTooltip();
    SchedulePaint();
  }

  void UpdateTooltip() {
    ParallaxHiddenTabs* const list = ParallaxHiddenTabs::From(browser_);
    const size_t count = list ? list->count() : 0;
    const std::u16string name =
        count == 0 ? u"Hidden tabs"
                   : u"Hidden tabs, " + base::NumberToString16(count);
    // The peek takes the tooltip's place.
    SetTooltipText(std::u16string());
    GetViewAccessibility().SetName(name);
  }

  void ShowPeek() {
    if (list_.IsOpen() || peek_.IsOpen() || !GetWidget() ||
        !IsMouseHovered()) {
      return;
    }
    peek_ = ShowPopup(this, browser_, HiddenTabsListView::Mode::kPeek);
  }

  void ClosePeek() {
    peek_timer_.Stop();
    peek_.Reset();
  }

  // A click on the button toggles the list. Pressing the button while the
  // list is open deactivates (and so closes) the list before the click lands
  // here, so a list that closed a moment ago counts as open.
  void ShowList() {
    ClosePeek();
    const bool just_closed =
        list_.widget && list_.widget->IsClosed() &&
        base::TimeTicks::Now() - list_closed_at_ < kReopenGuard;
    if (list_.IsOpen() || just_closed) {
      list_observation_.Reset();
      list_.Reset();
      return;
    }
    if (!GetWidget()) {
      return;
    }
    list_observation_.Reset();
    list_ = ShowPopup(this, browser_, HiddenTabsListView::Mode::kList);
    list_observation_.Observe(list_.widget.get());
  }

  const raw_ptr<BrowserWindowInterface> browser_;
  base::CallbackListSubscription subscription_;
  base::OneShotTimer peek_timer_;
  static constexpr base::TimeDelta kReopenGuard = base::Milliseconds(300);

  Popup peek_;
  Popup list_;
  base::TimeTicks list_closed_at_;
  base::ScopedObservation<views::Widget, views::WidgetObserver>
      list_observation_{this};
  base::WeakPtrFactory<HiddenTabsButton> weak_factory_{this};
};

BEGIN_METADATA(HiddenTabsButton)
END_METADATA

}  // namespace

// static
std::unique_ptr<views::View> ParallaxHiddenTabs::CreateButton(
    BrowserWindowInterface* browser) {
  ParallaxHiddenTabs* const list = From(browser);
  if (!list) {
    return nullptr;
  }
  return std::make_unique<HiddenTabsButton>(browser, list);
}
