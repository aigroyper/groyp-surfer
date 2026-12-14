// Copyright 2026 The Parallax Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef THIRD_PARTY_BLINK_PUBLIC_WEB_WEB_PARALLAX_FARBLING_H_
#define THIRD_PARTY_BLINK_PUBLIC_WEB_WEB_PARALLAX_FARBLING_H_

#include <cstdint>
#include <string>

#include "third_party/blink/public/platform/web_common.h"

namespace blink {

// Parallax Shields fingerprinting protection ("farbling", after Brave).
// The embedder tells Blink, for the site a page or worker belongs to (its
// top-level registrable domain), the protection level and a per-session seed.
// |mode|: 0 off, 1 standard (stable per-site noise), 2 strict (blank).
// Must be callable on any thread.
using WebParallaxFarblingProvider = void (*)(const std::string& site,
                                             int* mode,
                                             uint64_t* seed);

BLINK_EXPORT void SetParallaxFarblingProvider(
    WebParallaxFarblingProvider provider);

}  // namespace blink

#endif  // THIRD_PARTY_BLINK_PUBLIC_WEB_WEB_PARALLAX_FARBLING_H_
