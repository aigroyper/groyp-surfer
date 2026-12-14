// Copyright 2026 The Parallax Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "third_party/blink/renderer/core/frame/parallax_farbling.h"

#include <algorithm>
#include <atomic>
#include <cstring>

#include "base/hash/hash.h"
#include "third_party/blink/public/web/web_parallax_farbling.h"
#include "third_party/blink/renderer/core/execution_context/execution_context.h"
#include "third_party/blink/renderer/core/frame/frame.h"
#include "third_party/blink/renderer/core/frame/local_dom_window.h"
#include "third_party/blink/renderer/core/frame/local_frame.h"
#include "third_party/blink/renderer/core/workers/worker_global_scope.h"
#include "third_party/blink/renderer/platform/graphics/static_bitmap_image.h"
#include "third_party/blink/renderer/platform/graphics/unaccelerated_static_bitmap_image.h"
#include "third_party/blink/renderer/platform/weborigin/security_origin.h"
#include "third_party/skia/include/core/SkBitmap.h"
#include "third_party/skia/include/core/SkImage.h"
#include "third_party/skia/include/core/SkPixmap.h"

namespace blink {

namespace {

std::atomic<WebParallaxFarblingProvider> g_provider{nullptr};

// SplitMix64: small, fast and good enough to pick pixels.
class Prng {
 public:
  explicit Prng(uint64_t seed) : state_(seed) {}
  uint64_t Next() {
    uint64_t z = (state_ += 0x9E3779B97F4A7C15ull);
    z = (z ^ (z >> 30)) * 0xBF58476D1CE4E5B9ull;
    z = (z ^ (z >> 27)) * 0x94D049BB133111EBull;
    return z ^ (z >> 31);
  }
  // In [0, bound).
  uint64_t Below(uint64_t bound) { return bound ? Next() % bound : 0; }

 private:
  uint64_t state_;
};

const SecurityOrigin* TopOrigin(ExecutionContext* context) {
  if (auto* window = DynamicTo<LocalDOMWindow>(context)) {
    LocalFrame* frame = window->GetFrame();
    if (frame) {
      return frame->Tree().Top().GetSecurityContext()->GetSecurityOrigin();
    }
    return window->GetSecurityOrigin();
  }
  if (auto* worker = DynamicTo<WorkerGlobalScope>(context)) {
    if (const SecurityOrigin* top = worker->top_level_frame_security_origin()) {
      return top;
    }
  }
  return context->GetSecurityOrigin();
}

// Hash of the image's size and (up to) its first 64 KB, so the same picture
// gets the same change, and different pictures different ones.
uint64_t ContentSeed(uint64_t seed,
                     int width,
                     int height,
                     base::span<const uint8_t> bytes) {
  base::span<const uint8_t> sample =
      bytes.first(std::min<size_t>(bytes.size(), 64 * 1024));
  return base::HashInts64(
      base::HashInts64(seed, base::FastHash(sample)),
      (static_cast<uint64_t>(width) << 32) | static_cast<uint32_t>(height));
}

size_t PixelsToChange(int width, int height) {
  size_t pixels = static_cast<size_t>(width) * height;
  return std::clamp<size_t>(pixels / 200, std::min<size_t>(pixels, 10), 2000);
}

}  // namespace

void SetParallaxFarblingProvider(WebParallaxFarblingProvider provider) {
  g_provider.store(provider);
}

ParallaxFarbling GetParallaxFarbling(ExecutionContext* context) {
  ParallaxFarbling farbling;
  WebParallaxFarblingProvider provider = g_provider.load();
  if (!context || !provider) {
    return farbling;
  }
  const SecurityOrigin* origin = TopOrigin(context);
  if (!origin) {
    return farbling;
  }
  if (origin->IsOpaque()) {
    origin = origin->GetOriginOrPrecursorOriginIfOpaque();
  }
  String site = origin->RegistrableDomain();
  if (site.empty()) {
    site = origin->Host();
  }
  if (site.empty()) {
    // file:, data: and internal pages.
    return farbling;
  }
  provider(site.Utf8(), &farbling.mode, &farbling.seed);
  return farbling;
}

void ParallaxFarblePixmap(const ParallaxFarbling& farbling,
                          const SkPixmap& pixmap) {
  if (farbling.off() || !pixmap.addr() || pixmap.width() <= 0 ||
      pixmap.height() <= 0) {
    return;
  }
  const SkColorType type = pixmap.colorType();
  if (type != kRGBA_8888_SkColorType && type != kBGRA_8888_SkColorType) {
    return;
  }
  uint8_t* base = static_cast<uint8_t*>(pixmap.writable_addr());
  const size_t row_bytes = pixmap.rowBytes();
  const int width = pixmap.width();
  const int height = pixmap.height();
  // SAFETY: Skia guarantees rowBytes * height bytes behind addr().
  base::span<uint8_t> bytes =
      UNSAFE_BUFFERS(base::span<uint8_t>(base, row_bytes * height));
  if (farbling.strict()) {
    std::ranges::fill(bytes, 0);
    return;
  }
  const bool premultiplied = pixmap.alphaType() == kPremul_SkAlphaType;
  Prng prng(ContentSeed(farbling.seed, width, height, bytes));
  size_t changes = PixelsToChange(width, height);
  // A few tries per change: fully transparent pixels are skipped.
  for (size_t attempt = 0; changes > 0 && attempt < changes * 4; ++attempt) {
    size_t x = prng.Below(width);
    size_t y = prng.Below(height);
    uint8_t* pixel = &bytes[y * row_bytes + x * 4];
    uint8_t alpha = pixel[3];
    if (alpha == 0) {
      continue;
    }
    size_t channel = prng.Below(3);
    uint8_t value = pixel[channel] ^ 1;
    if (premultiplied && value > alpha) {
      value = pixel[channel] > 0 ? pixel[channel] - 1 : 0;
    }
    pixel[channel] = value;
    --changes;
  }
}

void ParallaxFarbleRGBA(const ParallaxFarbling& farbling,
                        base::span<uint8_t> bytes) {
  if (farbling.off() || bytes.size() < 4) {
    return;
  }
  if (farbling.strict()) {
    std::ranges::fill(bytes, 0);
    return;
  }
  const size_t pixels = bytes.size() / 4;
  Prng prng(ContentSeed(farbling.seed, static_cast<int>(pixels), 1, bytes));
  size_t changes = std::clamp<size_t>(pixels / 200, std::min<size_t>(pixels, 10),
                                      2000);
  for (size_t attempt = 0; changes > 0 && attempt < changes * 4; ++attempt) {
    uint8_t* pixel = &bytes[prng.Below(pixels) * 4];
    if (pixel[3] == 0) {
      continue;
    }
    pixel[prng.Below(3)] ^= 1;
    --changes;
  }
}

scoped_refptr<StaticBitmapImage> ParallaxFarbleSnapshot(
    ExecutionContext* context,
    scoped_refptr<StaticBitmapImage> image) {
  if (!image) {
    return image;
  }
  ParallaxFarbling farbling = GetParallaxFarbling(context);
  if (farbling.off()) {
    return image;
  }
  sk_sp<SkImage> source = image->PaintImageForCurrentFrame().GetSwSkImage();
  if (!source) {
    return image;
  }
  SkBitmap bitmap;
  if (!bitmap.tryAllocPixels(SkImageInfo::MakeN32Premul(
          source->width(), source->height(), source->refColorSpace()))) {
    return image;
  }
  if (!source->readPixels(bitmap.pixmap(), 0, 0)) {
    return image;
  }
  ParallaxFarblePixmap(farbling, bitmap.pixmap());
  bitmap.setImmutable();
  return UnacceleratedStaticBitmapImage::Create(bitmap.asImage(),
                                                image->Orientation());
}

void ParallaxFarbleAudio(const ParallaxFarbling& farbling,
                         base::span<float> samples) {
  if (farbling.off() || samples.empty()) {
    return;
  }
  Prng prng(farbling.seed ^ 0xA0D10ull);
  if (farbling.strict()) {
    for (float& sample : samples) {
      sample = (static_cast<float>(prng.Below(2001)) - 1000.0f) * 1e-7f;
    }
    return;
  }
  // Brave's approach: one factor per site, between 0.99 and 1.
  const float factor =
      0.99f + 0.01f * static_cast<float>(prng.Below(1000000)) / 1000000.0f;
  for (float& sample : samples) {
    sample *= factor;
  }
}

void ParallaxFarbleAudioBytes(const ParallaxFarbling& farbling,
                              base::span<uint8_t> samples) {
  if (farbling.off() || samples.empty()) {
    return;
  }
  Prng prng(farbling.seed ^ 0xA0D1Bull);
  if (farbling.strict()) {
    std::ranges::fill(samples, 128);
    return;
  }
  const float factor =
      0.99f + 0.01f * static_cast<float>(prng.Below(1000000)) / 1000000.0f;
  for (uint8_t& sample : samples) {
    sample = static_cast<uint8_t>(static_cast<float>(sample) * factor);
  }
}

unsigned ParallaxFarbleHardwareConcurrency(const ParallaxFarbling& farbling,
                                           unsigned real) {
  if (farbling.off() || real <= 2) {
    return real;
  }
  if (farbling.strict()) {
    return 2;
  }
  Prng prng(farbling.seed ^ 0xC0E5ull);
  return 2 + static_cast<unsigned>(prng.Below(real - 1));
}

}  // namespace blink
