// Copyright 2026 The Parallax Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef CHROME_BROWSER_UI_VIEWS_PARALLAX_ASSISTANT_PARALLAX_ASSISTANT_BRIDGE_H_
#define CHROME_BROWSER_UI_VIEWS_PARALLAX_ASSISTANT_PARALLAX_ASSISTANT_BRIDGE_H_

#include <map>
#include <string>
#include <vector>

#include "base/files/file_path.h"
#include "base/files/scoped_file.h"
#include "base/memory/raw_ptr.h"
#include "base/memory/scoped_refptr.h"
#include "base/no_destructor.h"
#include "base/observer_list_types.h"
#include "base/process/process.h"
#include "base/task/sequenced_task_runner.h"
#include "base/threading/sequence_bound.h"
#include "base/values.h"

// Parallax: the assistant column's link to the command-line assistants
// (Claude Code, Grok, Codex, Cursor), ported from Parallax WebKit.
//
// One bridge process for the whole browser: assistant/bridge/parallax-panel.py
// from Parallax.app/Contents/Resources/ParallaxAssistant, run with
// /usr/bin/python3 --stdio. Its stdin/stdout carry newline-delimited JSON (the
// protocol is described at the top of that script). It starts the CLIs, and
// the MCP wrapper each CLI starts sends page tool calls back through it, which
// arrive here as "tool_call" and go to the column that started the turn.
//
// The bridge stops when the browser closes the pipe (quit or crash), and
// starts again on the next message after it exits.
class ParallaxAssistantBridge {
 public:
  // A column page (one per window, see ParallaxAssistantHandler).
  class Client : public base::CheckedObserver {
   public:
    // A message for this column: a turn's text, tool lines, done, error,
    // sign-in answers, command output. Broadcasts (id "") go to every column.
    virtual void OnBridgeMessage(const base::DictValue& message) = 0;
    // The assistant called a Parallax tool during one of this column's turns.
    // Answer with SendToolResult(call id, result).
    virtual void OnBridgeToolCall(const base::DictValue& call) = 0;
  };

  static ParallaxAssistantBridge& Get();

  ParallaxAssistantBridge(const ParallaxAssistantBridge&) = delete;
  ParallaxAssistantBridge& operator=(const ParallaxAssistantBridge&) = delete;

  // Folder holding bridge/, agent/ and ui/: the app bundle's
  // Resources/ParallaxAssistant, or <parallax.source_dir>/assistant when the
  // bundle has none (a build run from out/Default).
  // Blocking: call on a MayBlock thread. `fallback` is SourceFallbackDir(),
  // read on the UI thread (it reads a pref).
  static base::FilePath ResolveResourcesDir(const base::FilePath& fallback);
  static base::FilePath SourceFallbackDir();

  void AddClient(Client* client);
  void RemoveClient(Client* client);

  // Sends `message` (it needs a "type") and routes answers carrying its "id"
  // back to `from`. Starts the bridge if it isn't running.
  void Send(Client* from, base::DictValue message);
  void SendToolResult(const std::string& call_id, base::DictValue result);

  bool running() const { return state_ == State::kRunning; }

 private:
  friend class base::NoDestructor<ParallaxAssistantBridge>;
  class Reader;
  enum class State { kStopped, kStarting, kRunning };

  // The write end of the bridge's stdin. It lives on `write_runner_` only:
  // writes and the close run in order on that one sequence, so a write can
  // never reach a descriptor number the system has since reused for another
  // file.
  class StdinWriter {
   public:
    explicit StdinWriter(base::ScopedFD fd);
    StdinWriter(const StdinWriter&) = delete;
    StdinWriter& operator=(const StdinWriter&) = delete;
    ~StdinWriter();

    void Write(const std::string& data);

   private:
    base::ScopedFD fd_;
  };

  ParallaxAssistantBridge();
  ~ParallaxAssistantBridge();

  struct Launched;
  static Launched LaunchBridge(base::FilePath fallback, base::FilePath home);

  void Start();
  void OnStarted(Launched launched);
  void Write(base::DictValue message);
  void OnLine(int generation, std::string line);
  void OnExited(int generation);
  Client* RouteFor(const std::string& id);
  // Whether `client` is still a live column (added and not yet removed).
  bool HasClient(Client* client) const;

  State state_ = State::kStopped;
  base::Process process_;
  int generation_ = 0;
  scoped_refptr<base::SequencedTaskRunner> write_runner_;
  // Empty while the bridge isn't running.
  base::SequenceBound<StdinWriter> stdin_;

  std::vector<raw_ptr<Client>> clients_;
  // Turn, request and sign-in ids, to the column that sent them.
  std::map<std::string, raw_ptr<Client>> routes_;
  // The column that started a turn most recently: tool calls that name no
  // turn go there.
  raw_ptr<Client> last_turn_client_ = nullptr;
  // Messages sent while the bridge starts, with the column that sent each.
  std::vector<std::pair<raw_ptr<Client>, base::DictValue>> queued_;
};

#endif  // CHROME_BROWSER_UI_VIEWS_PARALLAX_ASSISTANT_PARALLAX_ASSISTANT_BRIDGE_H_
