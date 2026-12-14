// Copyright 2026 The Parallax Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "chrome/browser/picture_in_picture/parallax_window_hide_observer_mac.h"

#import <AppKit/AppKit.h>

struct ParallaxWindowHideObserverMac::ObjCStorage {
  NSMutableArray<id>* tokens = [NSMutableArray array];
};

ParallaxWindowHideObserverMac::ParallaxWindowHideObserverMac(
    base::RepeatingClosure on_change)
    : objc_storage_(std::make_unique<ObjCStorage>()) {
  NSNotificationCenter* center = NSNotificationCenter.defaultCenter;
  for (NSNotificationName name in @[
         NSApplicationDidHideNotification, NSApplicationDidUnhideNotification,
         NSWindowDidMiniaturizeNotification,
         NSWindowDidDeminiaturizeNotification
       ]) {
    id token = [center addObserverForName:name
                                   object:nil
                                    queue:nil
                               usingBlock:^(NSNotification*) {
                                 on_change.Run();
                               }];
    [objc_storage_->tokens addObject:token];
  }
}

ParallaxWindowHideObserverMac::~ParallaxWindowHideObserverMac() {
  for (id token in objc_storage_->tokens) {
    [NSNotificationCenter.defaultCenter removeObserver:token];
  }
}

// static
bool ParallaxWindowHideObserverMac::IsWindowHidden(gfx::NativeWindow window) {
  if (NSApp.hidden) {
    return true;
  }
  NSWindow* ns_window = window.GetNativeNSWindow();
  return ns_window && ns_window.miniaturized;
}
