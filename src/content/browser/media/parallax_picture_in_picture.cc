// Copyright 2026 The Parallax Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "content/public/browser/parallax_picture_in_picture.h"

#include "content/browser/media/media_web_contents_observer.h"
#include "content/browser/web_contents/web_contents_impl.h"
#include "content/public/browser/media_player_id.h"
#include "third_party/blink/public/common/media/parallax_auto_pip.h"

namespace content {

bool ParallaxRequestAutoPictureInPicture(WebContents* web_contents,
                                         const MediaPlayerId& player) {
  if (!web_contents) {
    return false;
  }
  MediaWebContentsObserver* observer =
      static_cast<WebContentsImpl*>(web_contents)->media_web_contents_observer();
  if (!observer || !observer->IsMediaPlayerRemoteAvailable(player)) {
    return false;
  }
  observer->GetMediaPlayerRemote(player)->RequestEnterPictureInPicture(
      blink::kParallaxAutoPictureInPictureRequest);
  return true;
}

}  // namespace content
