// Copyright 2026 The Parallax Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "chrome/browser/ui/views/parallax_notes/parallax_notes_trash.h"

#import <Foundation/Foundation.h>

#include "base/apple/foundation_util.h"

bool ParallaxNotesMoveToTrash(const base::FilePath& path) {
  NSURL* url = base::apple::FilePathToNSURL(path);
  if (!url) {
    return false;
  }
  NSError* error = nil;
  return [NSFileManager.defaultManager trashItemAtURL:url
                                     resultingItemURL:nil
                                                error:&error];
}
