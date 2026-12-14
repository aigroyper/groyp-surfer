// Copyright 2026 The Parallax Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef THIRD_PARTY_BLINK_RENDERER_CORE_FRAME_PARALLAX_FARBLING_H_
#define THIRD_PARTY_BLINK_RENDERER_CORE_FRAME_PARALLAX_FARBLING_H_

#include <cstddef>
#include <cstdint>

#include "base/containers/span.h"
#include "base/memory/scoped_refptr.h"
#include "third_party/blink/renderer/core/core_export.h"

class SkPixmap;

namespace blink {

class ExecutionContext;
class StaticBitmapImage;

// Parallax Shields fingerprinting protection, modeled on Brave's farbling.
// Values that identify a device (canvas pixels, audio samples, the core
// count) are changed slightly, the same way every time for one site in one
// session and differently for every other site, so a tracker can't use them
// to recognize you across sites. Strict mode blanks them instead.
struct ParallaxFarbling {
  int mode = 0;  // 0 off, 1 standard, 2 strict.
  uint64_t seed = 0;

  bool off() const { return mode == 0; }
  bool strict() const { return mode == 2; }
};

// The setting for |context|'s top-level site.
CORE_EXPORT ParallaxFarbling GetParallaxFarbling(ExecutionContext* context);

// Changes the low bit of a few pixels, chosen from the seed and the image
// itself (8-bit RGBA or BGRA only), or clears the image in strict mode.
CORE_EXPORT void ParallaxFarblePixmap(const ParallaxFarbling& farbling,
                                      const SkPixmap& pixmap);
// The same for raw RGBA bytes (WebGL readPixels).
CORE_EXPORT void ParallaxFarbleRGBA(const ParallaxFarbling& farbling,
                                    base::span<uint8_t> bytes);

// A changed copy of |image| for toDataURL/toBlob/convertToBlob, or |image|
// itself when protection is off.
CORE_EXPORT scoped_refptr<StaticBitmapImage> ParallaxFarbleSnapshot(
    ExecutionContext* context,
    scoped_refptr<StaticBitmapImage> image);

// Scales audio samples by a per-site factor just under 1 (standard) or
// replaces them with faint noise (strict).
CORE_EXPORT void ParallaxFarbleAudio(const ParallaxFarbling& farbling,
                                     base::span<float> samples);
CORE_EXPORT void ParallaxFarbleAudioBytes(const ParallaxFarbling& farbling,
                                          base::span<uint8_t> samples);

// navigator.hardwareConcurrency: a per-site value from 2 to |real|.
CORE_EXPORT unsigned ParallaxFarbleHardwareConcurrency(
    const ParallaxFarbling& farbling,
    unsigned real);

}  // namespace blink

#endif  // THIRD_PARTY_BLINK_RENDERER_CORE_FRAME_PARALLAX_FARBLING_H_
