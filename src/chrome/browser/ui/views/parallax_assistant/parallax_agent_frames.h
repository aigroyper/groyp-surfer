// Copyright 2026 The Parallax Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef CHROME_BROWSER_UI_VIEWS_PARALLAX_ASSISTANT_PARALLAX_AGENT_FRAMES_H_
#define CHROME_BROWSER_UI_VIEWS_PARALLAX_ASSISTANT_PARALLAX_AGENT_FRAMES_H_

#include <optional>
#include <string>
#include <utility>
#include <vector>

#include "base/functional/callback.h"
#include "base/values.h"
#include "content/public/browser/global_routing_id.h"
#include "ui/gfx/geometry/vector2d_f.h"

namespace content {
class RenderFrameHost;
class WebContents;
}  // namespace content

// Parallax: embedded frames (iframes) for the assistant's page tools, as in
// Parallax WebKit's AgentFrames.swift.
//
// A page script reads a same-origin iframe through contentDocument, but not a
// cross-origin one (payment boxes, checkout widgets, embedded forms). The
// browser can run the page tools in any frame, so Parallax lists the frames,
// runs the page reader in each one, and gives the parent what each child read.
// Refs inside frame 3 read ref_f3_12; RouteRef sends them back there.
//
// Frames a person can't see (display none, faded, 1px) are never shown to the
// model: their text goes to the hidden-text list the prompt-injection scan
// reads. Frames from blocked sites are neither read nor acted on.
namespace parallax_agent_frames {

using Result = base::OnceCallback<void(base::DictValue)>;
// Runs TOOLS[fn](args) from tools.js in `frame` (see ParallaxAgentTools).
using Runner = base::RepeatingCallback<void(content::RenderFrameHost* frame,
                                            const std::string& fn,
                                            base::DictValue args,
                                            Result done)>;

struct Frame {
  // 0 is the top frame.
  int key = 0;
  content::GlobalRenderFrameHostId id;
  int parent_key = -1;
  // The <iframe>'s ref in its parent frame ("ref_7"), and as the model sees
  // it ("ref_f2_7").
  std::string element_ref;
  std::string shown_ref;
  // Why a person can't see it, or "".
  std::string hidden;
  std::string host;
  bool blocked = false;
  // Top-left of its viewport in the top frame's CSS pixels.
  gfx::Vector2dF offset;

  std::string prefix() const;
  bool readable() const { return hidden.empty() && !blocked; }
};

// "ref_f3_12" -> (3, "ref_12"). Nothing for a top-frame ref.
std::optional<std::pair<int, std::string>> SplitRef(const std::string& raw);

// The site key a frame comes from (host without www.).
std::string HostOf(content::RenderFrameHost* frame);

// True when `host` is on `blocked` or under one of its entries.
bool IsBlocked(const std::string& host, const std::vector<std::string>& blocked);

// Whether the assistant may read or act in `frame` at all: a web page
// (http, https) or a local file. Never the browser's own pages (chrome://,
// chrome-untrusted://, devtools://, the assistant's settings), extension
// pages, view-source:, error and warning pages, or a top-level data:, blob:,
// javascript: or about: document other than a blank tab. An embedded
// about:blank, srcdoc, data: or blob: frame counts as the web page that made
// it.
bool IsWebFrame(content::RenderFrameHost* frame);

// Where a ref lives: the frame to run in and the ref that frame knows. A
// top-frame ref answers the main frame and the ref unchanged. `error` is set
// when the frame is gone or comes from a blocked site.
content::RenderFrameHost* RouteRef(content::WebContents* contents,
                                   const std::string& ref,
                                   const std::vector<std::string>& blocked,
                                   std::string* local_ref,
                                   std::string* error);

// The frames of the page with where each sits and whether a person can see
// it, top frame first. Only the top frame when the page has no child frames.
void Collect(content::WebContents* contents,
             Runner run,
             std::vector<std::string> blocked,
             base::OnceCallback<void(std::vector<Frame>)> done);

// The accessibility tree with every readable frame's content under its
// iframe line. `args` are tools.js tree() args (filter, maxChars, ref).
void Tree(content::WebContents* contents,
          Runner run,
          std::vector<std::string> blocked,
          base::DictValue args,
          Result done);

// The page's text, then each readable frame's text under a heading naming
// where it comes from. `args` are markdown() args (maxChars, ref, all, links).
void Markdown(content::WebContents* contents,
              Runner run,
              std::vector<std::string> blocked,
              base::DictValue args,
              Result done);

// Lines that mention a query, in the page and in each readable frame.
void Find(content::WebContents* contents,
          Runner run,
          std::vector<std::string> blocked,
          base::DictValue args,
          Result done);

// On-screen ref boxes in top-frame CSS pixels, frames included. Answers
// {boxes, width}.
void Boxes(content::WebContents* contents,
           Runner run,
           std::vector<std::string> blocked,
           Result done);

}  // namespace parallax_agent_frames

#endif  // CHROME_BROWSER_UI_VIEWS_PARALLAX_ASSISTANT_PARALLAX_AGENT_FRAMES_H_
