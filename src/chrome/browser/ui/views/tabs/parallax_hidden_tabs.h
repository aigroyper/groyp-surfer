// Copyright 2026 The Parallax Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef CHROME_BROWSER_UI_VIEWS_TABS_PARALLAX_HIDDEN_TABS_H_
#define CHROME_BROWSER_UI_VIEWS_TABS_PARALLAX_HIDDEN_TABS_H_

#include <map>
#include <memory>
#include <string>
#include <vector>

#include "base/callback_list.h"
#include "base/functional/callback.h"
#include "base/memory/raw_ptr.h"
#include "ui/base/unowned_user_data/scoped_unowned_user_data.h"

class BrowserWindowInterface;
class TabStripModelDelegate;

namespace content {
class WebContents;
}  // namespace content

namespace gfx {
class Point;
}  // namespace gfx

namespace tabs {
class TabInterface;
class TabModel;
}  // namespace tabs

namespace views {
class View;
}  // namespace views

// Parallax: hidden tabs, as in Parallax WebKit. A hidden tab is taken off the
// tab strip but keeps running (music, a video, a call), and never sleeps. The
// archive button at the right end of the tab strip lists them (resting on it
// peeks at the list); picking one puts it back on the strip and selects it.
// Right-click a tab > Hide Tab, drag a tab onto the button, or use the app
// menu's Tabs > Hidden Tabs.
//
// Hidden tabs are detached TabModels owned here, one list per window. They
// stay in the session (marked with kSessionKey), so session restore brings
// them back hidden. Closing the last tab on the strip keeps the window, with
// a new tab, while hidden tabs are running. Closing the window closes them.
class ParallaxHiddenTabs {
 public:
  DECLARE_USER_DATA(ParallaxHiddenTabs);

  // Tab extra data in the session: "1" while the tab is hidden.
  static constexpr char kSessionKey[] = "parallax.hidden";

  explicit ParallaxHiddenTabs(BrowserWindowInterface* browser);
  ParallaxHiddenTabs(const ParallaxHiddenTabs&) = delete;
  ParallaxHiddenTabs& operator=(const ParallaxHiddenTabs&) = delete;
  ~ParallaxHiddenTabs();

  // Null for windows that have no hidden tabs support (apps, popups).
  static ParallaxHiddenTabs* From(BrowserWindowInterface* browser);

  // Called by session restore for each restored tab: hides it again, after
  // the restore, if the session marked it hidden.
  static void MaybeHideRestoredTab(
      content::WebContents* contents,
      const std::map<std::string, std::string>& extra_data);

  // The hidden tabs list holding `tab`, and its index there, if any window
  // has it hidden.
  static ParallaxHiddenTabs* FindOwner(const tabs::TabInterface* tab,
                                       size_t* index);

  // Whether closing every tab on the strip of `delegate`'s window should
  // leave a new tab instead, because hidden tabs are still running.
  static bool ShouldKeepWindowOpen(TabStripModelDelegate* delegate);

  // Whether `tab` (in this window's tab strip) can be hidden. Split tabs
  // can't.
  bool CanHide(tabs::TabInterface* tab) const;

  // Takes `tab` off the strip. The last tab on the strip leaves a new tab
  // behind, so the window stays open.
  void Hide(tabs::TabInterface* tab);

  // Puts the hidden tab at `index` back on the strip and selects it.
  void Show(size_t index);
  // Puts every hidden tab back on the strip. The selection stays put.
  void ShowAll();
  // Closes the hidden tab at `index`. It can be reopened like any closed tab
  // (Reopen Closed Tab).
  void Close(size_t index);
  // Closes every hidden tab.
  void CloseAll();
  // Mutes or unmutes the hidden tab at `index`.
  void ToggleMuted(size_t index);

  size_t count() const;
  content::WebContents* GetContentsAt(size_t index) const;
  tabs::TabInterface* GetTabAt(size_t index) const;
  BrowserWindowInterface* browser() const { return browser_; }
  bool IsPinnedAt(size_t index) const;
  // Whether any hidden tab is playing sound.
  bool IsAnyAudible() const;

  // Runs when the list changes, a hidden tab starts or stops playing, or a
  // dragged tab moves on or off the button.
  base::CallbackListSubscription RegisterChanged(
      base::RepeatingClosure callback);

  // Opens the list under the button (the app menu's Hidden Tabs).
  void ShowList();

  // A dragged tab at `point_in_screen`: lights the button up while it is over
  // it. Returns whether it is. Null clears it (the drag ended).
  bool UpdateDragOver(const gfx::Point* point_in_screen);
  bool drop_targeted() const { return drop_targeted_; }

  // The button registers itself here (null when it goes), with how to open
  // its list.
  void SetButton(views::View* button, base::RepeatingClosure show_list);

  // The archive button for the right end of the tab strip.
  static std::unique_ptr<views::View> CreateButton(
      BrowserWindowInterface* browser);

 private:
  struct Entry;

  void Insert(Entry entry, bool activate);
  void Destroy(Entry entry, bool remember);
  void MarkInSession(content::WebContents* contents, bool hidden);
  void NotifyChanged();

  const raw_ptr<BrowserWindowInterface> browser_;
  std::vector<Entry> hidden_;
  base::RepeatingClosureList changed_;
  raw_ptr<views::View> button_ = nullptr;
  base::RepeatingClosure show_list_;
  bool drop_targeted_ = false;
  ui::ScopedUnownedUserData<ParallaxHiddenTabs> scoped_unowned_user_data_;
};

#endif  // CHROME_BROWSER_UI_VIEWS_TABS_PARALLAX_HIDDEN_TABS_H_
