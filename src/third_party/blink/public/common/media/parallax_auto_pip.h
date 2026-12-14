// Copyright 2026 The Parallax Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef THIRD_PARTY_BLINK_PUBLIC_COMMON_MEDIA_PARALLAX_AUTO_PIP_H_
#define THIRD_PARTY_BLINK_PUBLIC_COMMON_MEDIA_PARALLAX_AUTO_PIP_H_

#include "ui/gfx/geometry/size.h"

namespace blink {

// Parallax: sent as `min_size` with MediaPlayer.RequestEnterPictureInPicture
// to mean "float this document's best playing video" rather than a size
// limit (no real limit has zero height). See
// HTMLVideoElement::RequestEnterPictureInPicture.
inline constexpr gfx::Size kParallaxAutoPictureInPictureRequest(1, 0);

}  // namespace blink

#endif  // THIRD_PARTY_BLINK_PUBLIC_COMMON_MEDIA_PARALLAX_AUTO_PIP_H_
