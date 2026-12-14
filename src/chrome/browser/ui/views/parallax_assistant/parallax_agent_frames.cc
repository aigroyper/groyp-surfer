// Copyright 2026 The Parallax Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "chrome/browser/ui/views/parallax_assistant/parallax_agent_frames.h"

#include <algorithm>
#include <map>
#include <memory>
#include <utility>

#include "base/containers/circular_deque.h"
#include "base/functional/bind.h"
#include "base/memory/ref_counted.h"
#include "base/memory/weak_ptr.h"
#include "base/no_destructor.h"
#include "base/strings/string_number_conversions.h"
#include "base/strings/string_util.h"
#include "content/public/browser/render_frame_host.h"
#include "content/public/browser/web_contents.h"
#include "content/public/browser/web_contents_user_data.h"
#include "third_party/re2/src/re2/re2.h"
#include "url/gurl.h"
#include "url/origin.h"
#include "url/url_constants.h"

namespace parallax_agent_frames {

namespace {

constexpr size_t kMaxFrames = 24;
constexpr int kMaxDepth = 4;

base::DictValue Error(std::string_view message) {
  base::DictValue error;
  error.Set("ok", false);
  error.Set("error", message);
  return error;
}

std::string Str(const base::DictValue& dict, std::string_view key) {
  const std::string* value = dict.FindString(key);
  return value ? *value : std::string();
}

// Frame keys, stable for as long as the tab lives: ref_f3_12 still means the
// same frame after another read.
class FrameKeys : public content::WebContentsUserData<FrameKeys> {
 public:
  ~FrameKeys() override = default;

  int KeyFor(content::RenderFrameHost* frame) {
    const int id = frame->GetFrameTreeNodeId().value();
    auto it = keys_.find(id);
    if (it != keys_.end()) {
      return it->second;
    }
    const int key = next_++;
    keys_[id] = key;
    return key;
  }

  content::RenderFrameHost* FrameFor(int key) {
    for (const auto& [id, k] : keys_) {
      if (k == key) {
        return GetWebContents().UnsafeFindFrameByFrameTreeNodeId(
            content::FrameTreeNodeId(id));
      }
    }
    return nullptr;
  }

 private:
  friend class content::WebContentsUserData<FrameKeys>;
  explicit FrameKeys(content::WebContents* contents)
      : content::WebContentsUserData<FrameKeys>(*contents) {}

  std::map<int, int> keys_;
  int next_ = 1;
  WEB_CONTENTS_USER_DATA_KEY_DECL();
};

WEB_CONTENTS_USER_DATA_KEY_IMPL(FrameKeys);

FrameKeys* KeysOf(content::WebContents* contents) {
  FrameKeys::CreateForWebContents(contents);
  return FrameKeys::FromWebContents(contents);
}

// The direct child frames of `parent`, in the frame tree's order (the order
// of window.frames). Fenced frames and inner pages are left out.
std::vector<content::RenderFrameHost*> ChildrenOf(
    content::RenderFrameHost* parent) {
  std::vector<content::RenderFrameHost*> kids;
  parent->ForEachRenderFrameHostWithAction(
      [&](content::RenderFrameHost* frame) {
        if (frame == parent) {
          return content::RenderFrameHost::FrameIterationAction::kContinue;
        }
        if (frame->GetParent() == parent && frame->IsRenderFrameLive()) {
          kids.push_back(frame);
        }
        return content::RenderFrameHost::FrameIterationAction::kSkipChildren;
      });
  return kids;
}

std::string UrlHost(const std::string& spec) {
  GURL url(spec);
  return url.has_host() ? base::ToLowerASCII(url.host()) : std::string();
}

struct Slot {
  std::string ref, shown, src, hidden;
  int index = -1;
  double x = 0, y = 0;
};

// Which <iframe> each child frame belongs to. window.frames[i] is the i-th
// child when no iframe sits in a shadow root (those aren't in window.frames);
// otherwise match by address.
std::vector<std::optional<Slot>> Align(const std::vector<std::string>& children,
                                       int frames_count,
                                       const std::vector<Slot>& slots) {
  std::vector<std::optional<Slot>> placed(children.size());
  if (frames_count == static_cast<int>(children.size())) {
    for (const Slot& slot : slots) {
      if (slot.index >= 0 && slot.index < static_cast<int>(children.size())) {
        placed[slot.index] = slot;
      }
    }
    return placed;
  }
  for (const Slot& slot : slots) {
    std::optional<size_t> pick;
    for (size_t i = 0; i < children.size() && !pick; ++i) {
      if (!placed[i] && children[i] == slot.src) {
        pick = i;
      }
    }
    const std::string host = UrlHost(slot.src);
    for (size_t i = 0; i < children.size() && !pick && !host.empty(); ++i) {
      if (!placed[i] && UrlHost(children[i]) == host) {
        pick = i;
      }
    }
    if (pick) {
      placed[*pick] = slot;
    }
  }
  return placed;
}

void MergeHidden(base::DictValue& hidden,
                 const base::DictValue* raw,
                 const std::string& from) {
  if (!raw) {
    return;
  }
  base::ListValue* list = hidden.EnsureList("parts");
  int count = hidden.FindInt("count").value_or(0);
  if (const base::ListValue* parts = raw->FindList("parts")) {
    for (const base::Value& value : *parts) {
      const base::DictValue* part = value.GetIfDict();
      if (!part) {
        continue;
      }
      base::DictValue copy = part->Clone();
      if (!from.empty()) {
        std::string how = Str(*part, "how");
        copy.Set("how", (how.empty() ? std::string("hidden") : how) +
                            " (in a frame from " + from + ")");
      }
      list->Append(std::move(copy));
    }
  }
  count += raw->FindInt("count").value_or(0);
  hidden.Set("count", count);
}

std::string FromName(const Frame& frame) {
  return frame.host.empty() ? std::string("another page") : frame.host;
}

// Shared pieces of the jobs below: the page, the runner, the frame list.
class Job : public base::RefCounted<Job> {
 public:
  Job(content::WebContents* contents, Runner run, std::vector<std::string> blocked)
      : contents_(contents->GetWeakPtr()),
        run_(std::move(run)),
        blocked_(std::move(blocked)) {}

  content::WebContents* contents() const { return contents_.get(); }
  const Runner& run() const { return run_; }
  const std::vector<std::string>& blocked() const { return blocked_; }

  content::RenderFrameHost* FrameOf(const Frame& frame) const {
    return content::RenderFrameHost::FromID(frame.id);
  }

  // Runs fn in `frame`; a frame that is gone answers {}.
  void RunIn(const Frame& frame,
             const std::string& fn,
             base::DictValue args,
             Result done) {
    content::RenderFrameHost* host = FrameOf(frame);
    if (!contents_ || !host || !host->IsRenderFrameLive()) {
      std::move(done).Run(base::DictValue());
      return;
    }
    run_.Run(host, fn, std::move(args), std::move(done));
  }

  // A frame a person can't see: its text is hidden text, for the injection
  // scan only.
  void NoteHiddenFrame(const Frame& frame,
                       base::DictValue* hidden,
                       base::OnceClosure then) {
    base::DictValue args;
    args.Set("maxChars", 3000);
    args.Set("all", true);
    std::string how = frame.hidden;
    std::string from = FromName(frame);
    RunIn(frame, "markdown", std::move(args),
          base::BindOnce(
              [](base::DictValue* hidden, std::string how, std::string from,
                 base::OnceClosure then, base::DictValue read) {
                std::string body(base::TrimWhitespaceASCII(
                    Str(read, "body"), base::TRIM_ALL));
                base::DictValue own;
                if (!body.empty()) {
                  base::DictValue part;
                  part.Set("how", "hidden frame (" + how + ")");
                  part.Set("text", body.substr(0, 1500));
                  own.EnsureList("parts")->Append(std::move(part));
                  own.Set("count", 1);
                }
                MergeHidden(*hidden, &own, "");
                MergeHidden(*hidden, read.FindDict("hidden"), from);
                std::move(then).Run();
              },
              hidden, std::move(how), std::move(from), std::move(then)));
  }

 protected:
  friend class base::RefCounted<Job>;
  virtual ~Job() = default;

 private:
  base::WeakPtr<content::WebContents> contents_;
  Runner run_;
  std::vector<std::string> blocked_;
};

class CollectJob : public base::RefCounted<CollectJob> {
 public:
  CollectJob(scoped_refptr<Job> job,
             base::OnceCallback<void(std::vector<Frame>)> done)
      : job_(std::move(job)), done_(std::move(done)) {}

  void Start() {
    content::WebContents* contents = job_->contents();
    content::RenderFrameHost* main =
        contents ? contents->GetPrimaryMainFrame() : nullptr;
    if (!main) {
      Finish();
      return;
    }
    Frame top;
    top.key = 0;
    top.id = main->GetGlobalId();
    top.host = HostOf(main);
    frames_.push_back(std::move(top));
    queue_.push_back({main->GetGlobalId(), 0, 0});
    Next();
  }

 private:
  friend class base::RefCounted<CollectJob>;
  ~CollectJob() = default;

  struct Item {
    content::GlobalRenderFrameHostId id;
    size_t index;
    int depth;
  };

  void Next() {
    while (!queue_.empty() && frames_.size() < kMaxFrames) {
      Item item = queue_.front();
      queue_.pop_front();
      content::RenderFrameHost* parent =
          content::RenderFrameHost::FromID(item.id);
      if (!parent || !job_->contents()) {
        continue;
      }
      std::vector<content::RenderFrameHost*> kids = ChildrenOf(parent);
      if (kids.empty()) {
        continue;
      }
      std::vector<content::GlobalRenderFrameHostId> ids;
      std::vector<std::string> urls;
      for (content::RenderFrameHost* kid : kids) {
        ids.push_back(kid->GetGlobalId());
        urls.push_back(kid->GetLastCommittedURL().spec());
      }
      job_->run().Run(parent, "frameSlots", base::DictValue(),
                      base::BindOnce(&CollectJob::OnSlots, this, item,
                                     std::move(ids), std::move(urls)));
      return;
    }
    Finish();
  }

  void OnSlots(Item item,
               std::vector<content::GlobalRenderFrameHostId> ids,
               std::vector<std::string> urls,
               base::DictValue result) {
    content::WebContents* contents = job_->contents();
    if (!contents) {
      Finish();
      return;
    }
    std::vector<Slot> slots;
    if (const base::ListValue* list = result.FindList("slots")) {
      for (const base::Value& value : *list) {
        const base::DictValue* raw = value.GetIfDict();
        if (!raw) {
          continue;
        }
        Slot slot;
        slot.ref = Str(*raw, "ref");
        slot.shown = Str(*raw, "shown");
        slot.src = Str(*raw, "src");
        slot.hidden = Str(*raw, "hidden");
        slot.index = raw->FindInt("index").value_or(-1);
        slot.x = raw->FindDouble("x").value_or(0);
        slot.y = raw->FindDouble("y").value_or(0);
        slots.push_back(std::move(slot));
      }
    }
    const int count = result.FindInt("count").value_or(-1);
    std::vector<std::optional<Slot>> placed = Align(urls, count, slots);
    const Frame parent = frames_[item.index];
    FrameKeys* keys = KeysOf(contents);
    for (size_t i = 0; i < ids.size() && frames_.size() < kMaxFrames; ++i) {
      content::RenderFrameHost* kid = content::RenderFrameHost::FromID(ids[i]);
      // A frame with no <iframe> we can find (inside a closed shadow root)
      // has no place to show.
      if (!kid || !placed[i]) {
        continue;
      }
      Frame frame;
      frame.key = keys->KeyFor(kid);
      frame.id = ids[i];
      frame.parent_key = parent.key;
      frame.element_ref = placed[i]->ref;
      frame.shown_ref = placed[i]->shown;
      frame.hidden = placed[i]->hidden;
      frame.host = HostOf(kid);
      // Browser and extension pages (a password manager's box, the PDF
      // viewer) are off limits like a blocked site.
      frame.blocked =
          IsBlocked(frame.host, job_->blocked()) || !IsWebFrame(kid);
      frame.offset = parent.offset + gfx::Vector2dF(placed[i]->x, placed[i]->y);
      const bool readable = frame.readable();
      frames_.push_back(std::move(frame));
      if (readable && item.depth + 1 < kMaxDepth) {
        queue_.push_back({ids[i], frames_.size() - 1, item.depth + 1});
      }
    }
    Next();
  }

  void Finish() {
    if (done_) {
      std::move(done_).Run(std::move(frames_));
    }
  }

  scoped_refptr<Job> job_;
  base::OnceCallback<void(std::vector<Frame>)> done_;
  std::vector<Frame> frames_;
  base::circular_deque<Item> queue_;
};

void CollectWith(scoped_refptr<Job> job,
                 base::OnceCallback<void(std::vector<Frame>)> done) {
  base::MakeRefCounted<CollectJob>(std::move(job), std::move(done))->Start();
}

// read_page across frames.
class TreeJob : public base::RefCounted<TreeJob> {
 public:
  TreeJob(scoped_refptr<Job> job, base::DictValue args, Result done)
      : job_(std::move(job)), args_(std::move(args)), done_(std::move(done)) {}

  void Start(std::vector<Frame> frames) {
    frames_ = std::move(frames);
    if (frames_.size() <= 1) {
      Main();
      return;
    }
    // Deepest first, so each frame's children are read before it.
    index_ = frames_.size() - 1;
    Step();
  }

 private:
  friend class base::RefCounted<TreeJob>;
  ~TreeJob() = default;

  void Step() {
    if (index_ == 0) {
      Main();
      return;
    }
    const Frame& frame = frames_[index_];
    base::DictValue entry;
    entry.Set("host", frame.host);
    if (frame.blocked) {
      entry.Set("blocked", true);
      Place(frame, std::move(entry));
      return;
    }
    if (!frame.hidden.empty()) {
      entry.Set("hidden", true);
      job_->NoteHiddenFrame(
          frame, &hidden_,
          base::BindOnce(&TreeJob::Place, this, frame, std::move(entry)));
      return;
    }
    base::DictValue args;
    args.Set("filter", Str(args_, "filter"));
    args.Set("maxChars",
             std::min(args_.FindInt("maxChars").value_or(12000), 8000));
    args.Set("prefix", frame.prefix());
    base::DictValue* kids = entries_.FindDict(base::NumberToString(frame.key));
    args.Set("frames", kids ? kids->Clone() : base::DictValue());
    args.Set("raw", true);
    job_->RunIn(frame, "tree", std::move(args),
                base::BindOnce(&TreeJob::OnFrameRead, this, frame,
                               std::move(entry)));
  }

  void OnFrameRead(Frame frame, base::DictValue entry, base::DictValue read) {
    if (base::ListValue* nodes = read.FindList("nodes")) {
      entry.Set("nodes", std::move(*nodes));
    } else {
      entry.Set("nodes", base::ListValue());
    }
    if (read.FindBool("trimmed").value_or(false)) {
      entry.Set("trimmed", true);
    }
    MergeHidden(hidden_, read.FindDict("hidden"), FromName(frame));
    Place(frame, std::move(entry));
  }

  void Place(Frame frame, base::DictValue entry) {
    entries_.EnsureDict(base::NumberToString(frame.parent_key))
        ->Set(frame.element_ref, std::move(entry));
    --index_;
    Step();
  }

  void Main() {
    base::DictValue args = args_.Clone();
    base::DictValue* top = entries_.FindDict("0");
    if (top) {
      args.Set("frames", top->Clone());
    }
    content::WebContents* contents = job_->contents();
    content::RenderFrameHost* main =
        contents ? contents->GetPrimaryMainFrame() : nullptr;
    if (!main) {
      std::move(done_).Run(Error("The tab closed."));
      return;
    }
    job_->run().Run(main, "tree", std::move(args),
                    base::BindOnce(&TreeJob::OnMain, this));
  }

  void OnMain(base::DictValue result) {
    if (result.FindBool("ok") == true && frames_.size() > 1) {
      base::DictValue all;
      MergeHidden(all, result.FindDict("hidden"), "");
      MergeHidden(all, &hidden_, "");
      result.Set("hidden", std::move(all));
      result.Set("frames", static_cast<int>(frames_.size()) - 1);
    }
    std::move(done_).Run(std::move(result));
  }

  scoped_refptr<Job> job_;
  base::DictValue args_;
  Result done_;
  std::vector<Frame> frames_;
  size_t index_ = 0;
  // Parent frame key -> {iframe ref -> what that frame read}.
  base::DictValue entries_;
  base::DictValue hidden_;
};

// get_page_text and find across frames: the page first, then each frame.
class TextJob : public base::RefCounted<TextJob> {
 public:
  TextJob(scoped_refptr<Job> job, bool find, base::DictValue args, Result done)
      : job_(std::move(job)),
        find_(find),
        args_(std::move(args)),
        done_(std::move(done)) {}

  void Start() {
    content::WebContents* contents = job_->contents();
    content::RenderFrameHost* main =
        contents ? contents->GetPrimaryMainFrame() : nullptr;
    if (!main) {
      std::move(done_).Run(Error("The tab closed."));
      return;
    }
    job_->run().Run(main, find_ ? "find" : "markdown", args_.Clone(),
                    base::BindOnce(&TextJob::OnMain, this));
  }

 private:
  friend class base::RefCounted<TextJob>;
  ~TextJob() = default;

  void OnMain(base::DictValue result) {
    result_ = std::move(result);
    if (result_.FindBool("ok") != true ||
        (!find_ && !Str(args_, "ref").empty())) {
      std::move(done_).Run(std::move(result_));
      return;
    }
    MergeHidden(hidden_, result_.FindDict("hidden"), "");
    view_ = Str(result_, "view");
    matches_ = result_.FindInt("matches").value_or(0);
    std::string body = Str(result_, "body");
    if (find_ && !body.empty()) {
      bodies_.push_back(body);
    }
    main_has_body_ = !body.empty();
    CollectWith(job_, base::BindOnce(&TextJob::OnFrames, this));
  }

  void OnFrames(std::vector<Frame> frames) {
    frames_ = std::move(frames);
    index_ = 1;
    Step();
  }

  void Step() {
    if (index_ >= frames_.size()) {
      Finish();
      return;
    }
    const Frame& frame = frames_[index_];
    if (frame.blocked) {
      if (!find_) {
        view_ += "\n\n## Frame from " + frame.host +
                 " (blocked site, not read)";
      }
      ++index_;
      Step();
      return;
    }
    if (!frame.hidden.empty()) {
      job_->NoteHiddenFrame(frame, &hidden_,
                            base::BindOnce(&TextJob::Advance, this));
      return;
    }
    base::DictValue args;
    if (find_) {
      args.Set("query", Str(args_, "query"));
      args.Set("maxChars", args_.FindInt("maxChars").value_or(4000) / 2);
      args.Set("prefix", frame.prefix());
    } else {
      args.Set("maxChars",
               std::min(args_.FindInt("maxChars").value_or(12000), 6000));
      args.Set("all", true);
      args.Set("links", args_.FindBool("links").value_or(false));
    }
    job_->RunIn(frame, find_ ? "find" : "markdown", std::move(args),
                base::BindOnce(&TextJob::OnFrameRead, this, frame));
  }

  void OnFrameRead(Frame frame, base::DictValue read) {
    MergeHidden(hidden_, read.FindDict("hidden"), FromName(frame));
    std::string body(
        base::TrimWhitespaceASCII(Str(read, "body"), base::TRIM_ALL));
    const std::string where =
        frame.host.empty() ? std::string("this page") : frame.host;
    if (find_) {
      int hits = read.FindInt("matches").value_or(0);
      if (hits > 0 && !body.empty()) {
        matches_ += hits;
        bodies_.push_back("In the frame from " + where + " (iframe " +
                          frame.shown_ref + "):\n" + body);
      }
    } else if (!body.empty()) {
      view_ += "\n\n## Frame from " + where + " (iframe " + frame.shown_ref +
               ")\n\n" + body;
    }
    Advance();
  }

  void Advance() {
    ++index_;
    Step();
  }

  void Finish() {
    result_.Set("hidden", std::move(hidden_));
    if (find_) {
      result_.Set("matches", matches_);
      if (bodies_.size() > (main_has_body_ ? 1u : 0u)) {
        result_.Set("view", Str(result_, "head") + "\n" +
                                base::NumberToString(matches_) +
                                " matches for \"" + Str(args_, "query") +
                                "\":\n" +
                                base::JoinString(bodies_, "\n  …\n"));
      }
    } else {
      result_.Set("chars", static_cast<int>(view_.size()));
      result_.Set("view", view_);
    }
    std::move(done_).Run(std::move(result_));
  }

  scoped_refptr<Job> job_;
  const bool find_;
  base::DictValue args_;
  Result done_;
  base::DictValue result_;
  base::DictValue hidden_;
  std::string view_;
  int matches_ = 0;
  bool main_has_body_ = false;
  std::vector<std::string> bodies_;
  std::vector<Frame> frames_;
  size_t index_ = 1;
};

class BoxesJob : public base::RefCounted<BoxesJob> {
 public:
  BoxesJob(scoped_refptr<Job> job, Result done)
      : job_(std::move(job)), done_(std::move(done)) {}

  void Start() {
    CollectWith(job_, base::BindOnce(&BoxesJob::OnFrames, this));
  }

 private:
  friend class base::RefCounted<BoxesJob>;
  ~BoxesJob() = default;

  void OnFrames(std::vector<Frame> frames) {
    frames_ = std::move(frames);
    if (frames_.empty()) {
      std::move(done_).Run(base::DictValue());
      return;
    }
    index_ = 0;
    Step();
  }

  void Step() {
    while (index_ < frames_.size() && !frames_[index_].readable()) {
      ++index_;
    }
    if (index_ >= frames_.size()) {
      base::DictValue result;
      result.Set("ok", true);
      result.Set("boxes", std::move(boxes_));
      result.Set("width", width_);
      std::move(done_).Run(std::move(result));
      return;
    }
    job_->RunIn(frames_[index_], "boxes", base::DictValue(),
                base::BindOnce(&BoxesJob::OnBoxes, this, frames_[index_]));
  }

  void OnBoxes(Frame frame, base::DictValue found) {
    if (frame.key == 0) {
      width_ = found.FindDouble("width").value_or(0);
    }
    if (base::ListValue* list = found.FindList("boxes")) {
      for (base::Value& value : *list) {
        base::DictValue* box = value.GetIfDict();
        if (!box) {
          continue;
        }
        if (frame.key != 0) {
          std::string ref = Str(*box, "ref");
          base::ReplaceFirstSubstringAfterOffset(&ref, 0, "ref_",
                                                 "ref_" + frame.prefix());
          box->Set("ref", ref);
          box->Set("x", box->FindDouble("x").value_or(0) + frame.offset.x());
          box->Set("y", box->FindDouble("y").value_or(0) + frame.offset.y());
        }
        boxes_.Append(std::move(*box));
      }
    }
    ++index_;
    Step();
  }

  scoped_refptr<Job> job_;
  Result done_;
  std::vector<Frame> frames_;
  size_t index_ = 0;
  base::ListValue boxes_;
  double width_ = 0;
};

// Runs a one-frame read in the frame a ref points into.
bool RunRouted(content::WebContents* contents,
               const Runner& run,
               const std::vector<std::string>& blocked,
               const std::string& fn,
               base::DictValue& args,
               Result& done) {
  const std::string ref = Str(args, "ref");
  std::optional<std::pair<int, std::string>> split = SplitRef(ref);
  if (!split) {
    return false;
  }
  std::string local, error;
  content::RenderFrameHost* frame =
      RouteRef(contents, ref, blocked, &local, &error);
  if (!frame) {
    std::move(done).Run(Error(error));
    return true;
  }
  base::DictValue copy = args.Clone();
  copy.Set("ref", local);
  if (fn == "tree") {
    copy.Set("prefix", "f" + base::NumberToString(split->first) + "_");
  }
  run.Run(frame, fn, std::move(copy), std::move(done));
  return true;
}

}  // namespace

std::string Frame::prefix() const {
  return key == 0 ? std::string() : "f" + base::NumberToString(key) + "_";
}

std::optional<std::pair<int, std::string>> SplitRef(const std::string& raw) {
  std::string text(base::TrimWhitespaceASCII(raw, base::TRIM_ALL));
  if (!text.empty() && text.front() == '[') {
    text = text.substr(1);
  }
  if (!text.empty() && text.back() == ']') {
    text.pop_back();
  }
  static const base::NoDestructor<re2::RE2> kPattern(
      "(?i)^(?:ref_?)?f(\\d+)_(?:ref_?)?(\\d+)$");
  int key = 0;
  std::string number;
  if (!re2::RE2::FullMatch(text, *kPattern, &key, &number) || key <= 0) {
    return std::nullopt;
  }
  return std::make_pair(key, "ref_" + number);
}

std::string HostOf(content::RenderFrameHost* frame) {
  GURL url = frame->GetLastCommittedURL();
  std::string host = url.has_host() ? std::string(url.host()) : std::string();
  if (host.empty()) {
    host = frame->GetLastCommittedOrigin().host();
  }
  host = base::ToLowerASCII(host);
  if (base::StartsWith(host, "www.")) {
    host = host.substr(4);
  }
  return host;
}

bool IsBlocked(const std::string& host,
               const std::vector<std::string>& blocked) {
  if (host.empty()) {
    return false;
  }
  for (const std::string& entry : blocked) {
    if (entry.empty()) {
      continue;
    }
    if (host == entry || base::EndsWith(host, "." + entry)) {
      return true;
    }
  }
  return false;
}

bool IsWebFrame(content::RenderFrameHost* frame) {
  // Error pages include the security interstitials ("Your connection is not
  // private", dangerous-site warnings), whose buttons must stay the
  // person's.
  if (!frame || frame->IsErrorDocument()) {
    return false;
  }
  const GURL& url = frame->GetLastCommittedURL();
  if (url.SchemeIsHTTPOrHTTPS() || url.SchemeIsFile()) {
    return true;
  }
  const url::SchemeHostPort& made_by =
      frame->GetLastCommittedOrigin().GetTupleOrPrecursorTupleIfOpaque();
  const bool web_origin = made_by.scheme() == url::kHttpScheme ||
                          made_by.scheme() == url::kHttpsScheme ||
                          made_by.scheme() == url::kFileScheme;
  if (!frame->GetParentOrOuterDocument()) {
    // A tab: only a blank page (a new window's empty document included), and
    // only when no browser page made it.
    return (url.is_empty() || url.IsAboutBlank()) &&
           (!made_by.IsValid() || web_origin);
  }
  return web_origin;
}

content::RenderFrameHost* RouteRef(content::WebContents* contents,
                                   const std::string& ref,
                                   const std::vector<std::string>& blocked,
                                   std::string* local_ref,
                                   std::string* error) {
  std::optional<std::pair<int, std::string>> split = SplitRef(ref);
  if (!split) {
    *local_ref = ref;
    return contents->GetPrimaryMainFrame();
  }
  content::RenderFrameHost* frame = KeysOf(contents)->FrameFor(split->first);
  if (!frame || !frame->IsRenderFrameLive()) {
    *error = "The frame holding " + ref +
             " is gone. Call read_page again for fresh refs.";
    return nullptr;
  }
  if (!IsWebFrame(frame)) {
    *error = "The frame holding " + ref +
             " isn't a web page (a browser or extension page), so Groyp "
             "Surfer keeps the assistant out of it.";
    return nullptr;
  }
  const std::string host = HostOf(frame);
  if (IsBlocked(host, blocked)) {
    *error = "Groyp Surfer keeps the assistant off " + host +
             ", which this frame comes from. The person blocked it in the "
             "assistant's settings.";
    return nullptr;
  }
  *local_ref = split->second;
  return frame;
}

void Collect(content::WebContents* contents,
             Runner run,
             std::vector<std::string> blocked,
             base::OnceCallback<void(std::vector<Frame>)> done) {
  CollectWith(base::MakeRefCounted<Job>(contents, std::move(run),
                                        std::move(blocked)),
              std::move(done));
}

void Tree(content::WebContents* contents,
          Runner run,
          std::vector<std::string> blocked,
          base::DictValue args,
          Result done) {
  if (RunRouted(contents, run, blocked, "tree", args, done)) {
    return;
  }
  auto job =
      base::MakeRefCounted<Job>(contents, std::move(run), std::move(blocked));
  auto tree =
      base::MakeRefCounted<TreeJob>(job, std::move(args), std::move(done));
  CollectWith(job, base::BindOnce(&TreeJob::Start, tree));
}

void Markdown(content::WebContents* contents,
              Runner run,
              std::vector<std::string> blocked,
              base::DictValue args,
              Result done) {
  if (RunRouted(contents, run, blocked, "markdown", args, done)) {
    return;
  }
  auto job =
      base::MakeRefCounted<Job>(contents, std::move(run), std::move(blocked));
  base::MakeRefCounted<TextJob>(job, /*find=*/false, std::move(args),
                                std::move(done))
      ->Start();
}

void Find(content::WebContents* contents,
          Runner run,
          std::vector<std::string> blocked,
          base::DictValue args,
          Result done) {
  auto job =
      base::MakeRefCounted<Job>(contents, std::move(run), std::move(blocked));
  base::MakeRefCounted<TextJob>(job, /*find=*/true, std::move(args),
                                std::move(done))
      ->Start();
}

void Boxes(content::WebContents* contents,
           Runner run,
           std::vector<std::string> blocked,
           Result done) {
  auto job =
      base::MakeRefCounted<Job>(contents, std::move(run), std::move(blocked));
  base::MakeRefCounted<BoxesJob>(job, std::move(done))->Start();
}

}  // namespace parallax_agent_frames
