// Copyright 2026 The Parallax Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef CHROME_BROWSER_UI_VIEWS_PARALLAX_ASSISTANT_PARALLAX_AGENT_TOOLS_H_
#define CHROME_BROWSER_UI_VIEWS_PARALLAX_ASSISTANT_PARALLAX_AGENT_TOOLS_H_

#include <map>
#include <set>
#include <string>
#include <vector>

#include "base/functional/callback.h"
#include "base/memory/raw_ptr.h"
#include "base/memory/weak_ptr.h"
#include "base/task/cancelable_task_tracker.h"
#include "base/values.h"
#include "components/tabs/public/tab_interface.h"

class BrowserWindowInterface;

class GURL;

namespace content {
class RenderFrameHost;
class WebContents;
}

// Parallax: the browser tools the assistant column's CLIs call (read_page,
// click, type_text, navigate, screenshot, ...), as in Parallax WebKit's
// AgentActions.swift. Page work runs assistant/agent/*.js in an isolated
// world, so the page's own scripts never see it; clicks with modifiers,
// double and right clicks, hover and drag, and key presses go through the
// browser as real input events.
//
// The assistant works in its own tab: at the start of a turn that is the tab
// the person is looking at, new_tab and select_tab move it, and tabs it opened
// for research close when the turn ends (the one it finished in stays).
// Several turns may run at once (the column's tasks), each in its own tab.
//
// Embedded frames are read and acted on through parallax_agent_frames. A
// page's pop-up (alert, confirm, prompt, "Leave this page?") on a tab the
// assistant is acting on waits for handle_dialog instead of showing, and
// shows to the person if the assistant leaves it.
class ParallaxAgentTools {
 public:
  using ResultCallback = base::OnceCallback<void(base::DictValue)>;

  class Delegate {
   public:
    // May a tool run? `ask` holds tool, access ("read", "act" or "listing"),
    // host (the site it touches, "" when none), detail (one line for the
    // person), turn, and url for navigate and new_tab. The column decides
    // from its mode, its always-allow list, or by asking. Answer with "" to
    // go ahead, or an error for the assistant.
    virtual void RequestApproval(
        base::DictValue ask,
        base::OnceCallback<void(std::string denied)> done) = 0;

    // A tool result is about to reach the model. `page` holds tool, turn,
    // host (the tab's site, or what a cross-tab list is, such as "Tab
    // titles"), url, view (all the text the model would read: the page view
    // and every title, address, pop-up text and label in the result) and
    // hidden ({count, parts: [{how, text}]}, text a person can't see, which
    // never reaches the model). The column scans it for prompt injection and,
    // on a hit, asks the person. Answer {proceed: true, note} to go on (note
    // goes ahead of the view, or into "warning" for a result without one) or
    // {proceed: false, error}.
    virtual void ScreenPage(base::DictValue page,
                            base::OnceCallback<void(base::DictValue)> done) = 0;

    // Tools the column itself carries out (watch_tab, list_watches,
    // stop_watch). `args` are the tool's arguments; watch_tab's also carry
    // the tab (id, url, title, host) the person approved.
    virtual void AskPage(const std::string& name,
                         base::DictValue args,
                         const std::string& turn,
                         ResultCallback done) = 0;

   protected:
    virtual ~Delegate() = default;
  };

  ParallaxAgentTools(BrowserWindowInterface* browser, Delegate* delegate);
  ParallaxAgentTools(const ParallaxAgentTools&) = delete;
  ParallaxAgentTools& operator=(const ParallaxAgentTools&) = delete;
  ~ParallaxAgentTools();

  // Runs a tool for the turn `turn` (the bridge's turn id; "" for a call
  // that names none, which goes to the latest turn).
  void Run(const std::string& name,
           base::DictValue args,
           const std::string& turn,
           ResultCallback done);

  // A turn started: it works in the tab on screen, unless another running
  // turn already works there; then it gets a background tab of its own, so
  // two tasks never drive one page.
  void BeginTurn(const std::string& turn);
  // The turn ended: research tabs it opened close, and a pop-up it left
  // unanswered shows to the person.
  void EndTurn(const std::string& turn);

  // Sites the assistant may not touch (Settings in the column), and their
  // subdomains. Frames from them are neither read nor acted on.
  void SetBlockedSites(std::vector<std::string> sites);

  // The tab on screen, for the first message's note.
  tabs::TabInterface* ActiveTab();
  // Highlighted text on the tab on screen (up to 2,000 characters).
  void SelectedText(base::OnceCallback<void(std::string)> done);

  // Tab watches (run by the column): one check of a tab by id. Reloads it
  // first unless the person is looking at it or it plays sound, then reads
  // its whole text. Answers {ok, view, title, url, host} or an error.
  void WatchRead(const std::string& tab_id, ResultCallback done);
  // Brings a tab forward in this window. False when it is gone.
  bool RevealTab(const std::string& tab_id);
  // Whether a tab by id is still in this window.
  bool HasTab(const std::string& tab_id);

  // Every tool the column knows, by name, to its access ("read", "act",
  // "listing", "info"), or "" for a tool Parallax doesn't have.
  static std::string AccessOf(const std::string& name);

 private:
  struct Turn {
    base::WeakPtr<tabs::TabInterface> working;
    std::set<tabs::TabInterface::Handle> opened;
  };

  Turn* TurnFor(const std::string& turn);
  std::string TurnOf(const base::DictValue& args) const;

  void Perform(const std::string& name,
               base::DictValue args,
               ResultCallback done);
  void Approved(std::string name,
                base::DictValue args,
                ResultCallback done,
                std::string denied);
  tabs::TabInterface* Resolve(const base::DictValue& args, std::string* error);
  tabs::TabInterface* FindTab(const std::string& id);
  std::string TabId(tabs::TabInterface* tab) const;
  base::DictValue TabJson(tabs::TabInterface* tab, int index);
  std::string HostFor(const std::string& name, const base::DictValue& args);
  std::string Detail(const std::string& name,
                     const base::DictValue& args,
                     const std::string& host);

  // Runs TOOLS[fn](args) from tools.js in the tab's main frame, or in one
  // frame of it.
  void RunScript(content::WebContents* contents,
                 const std::string& fn,
                 base::DictValue args,
                 ResultCallback done);
  void RunScriptIn(content::RenderFrameHost* frame,
                   const std::string& fn,
                   base::DictValue args,
                   ResultCallback done);
  // RunScript in the frame a ref points into (ref_f3_12), with the ref that
  // frame knows.
  void RunRouted(content::WebContents* contents,
                 const std::string& fn,
                 base::DictValue args,
                 ResultCallback done);
  // The runner the frame reader uses.
  base::RepeatingCallback<void(content::RenderFrameHost*,
                               const std::string&,
                               base::DictValue,
                               ResultCallback)>
  Runner();

  void Navigate(tabs::TabInterface* tab, const GURL& url, ResultCallback done);
  void NewTab(base::DictValue args, ResultCallback done);
  // read_page, get_page_text and find: across frames. The result keeps its
  // "hidden" part for Screen.
  void Read(tabs::TabInterface* tab,
            const std::string& fn,
            base::DictValue script_args,
            ResultCallback done);
  // Prompt-injection screen for every tool result on its way out of Run:
  // hidden text out, all of the result's text scanned, the column asked on a
  // hit. `tab` is the tab the call named (a result naming another tab wins).
  void Screen(std::string tool,
              std::string turn,
              base::WeakPtr<tabs::TabInterface> tab,
              ResultCallback done,
              base::DictValue result);
  void Click(tabs::TabInterface* tab, base::DictValue args, ResultCallback done);
  void RealClick(tabs::TabInterface* tab,
                 base::DictValue args,
                 ResultCallback done);
  void Hover(tabs::TabInterface* tab, base::DictValue args, ResultCallback done);
  void Drag(tabs::TabInterface* tab, base::DictValue args, ResultCallback done);
  void PressKey(tabs::TabInterface* tab,
                base::DictValue args,
                ResultCallback done);
  void Wait(tabs::TabInterface* tab, base::DictValue args, ResultCallback done);
  void Screenshot(tabs::TabInterface* tab,
                  base::DictValue args,
                  ResultCallback done);
  void Batch(tabs::TabInterface* tab, base::DictValue args, ResultCallback done);
  void BatchStep(base::WeakPtr<tabs::TabInterface> tab,
                 base::ListValue actions,
                 size_t index,
                 base::ListValue steps,
                 int max_chars,
                 std::string turn,
                 ResultCallback done);
  void SearchHistory(base::DictValue args, ResultCallback done);
  void GroupTabs(base::DictValue args, ResultCallback done);
  void Downloads(base::DictValue args, ResultCallback done);
  void Upload(tabs::TabInterface* tab, base::DictValue args, ResultCallback done);
  void HandleDialog(tabs::TabInterface* tab,
                    base::DictValue args,
                    ResultCallback done);
  void WatchTab(tabs::TabInterface* tab,
                base::DictValue args,
                ResultCallback done);

  // Point in the tab's widget for a ref ("ref" in args, in any frame) or a
  // screenshot coordinate ("coordinate" [x, y]). Answers ok/x/y/target or an
  // error. `fn` is the tools.js function that finds the point ("point", or
  // "fileTarget" for upload_file).
  void PointFor(tabs::TabInterface* tab,
                const base::DictValue& args,
                const char* ref_key,
                const char* coordinate_key,
                ResultCallback done,
                const std::string& fn = "point");

  const raw_ptr<BrowserWindowInterface> browser_;
  const raw_ptr<Delegate> delegate_;

  // Running turns by id, each with the tab it works in and the ones it
  // opened. `last_turn_` gets calls that name no turn.
  std::map<std::string, Turn> turns_;
  std::string last_turn_;
  std::vector<std::string> blocked_;

  base::CancelableTaskTracker history_tracker_;
  base::WeakPtrFactory<ParallaxAgentTools> weak_factory_{this};
};

#endif  // CHROME_BROWSER_UI_VIEWS_PARALLAX_ASSISTANT_PARALLAX_AGENT_TOOLS_H_
