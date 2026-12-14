// Copyright 2026 The Parallax Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef CHROME_BROWSER_UI_VIEWS_PARALLAX_NOTES_PARALLAX_NOTES_TRASH_H_
#define CHROME_BROWSER_UI_VIEWS_PARALLAX_NOTES_PARALLAX_NOTES_TRASH_H_

#include "base/files/file_path.h"

// Moves `path` (a file or a folder) to the Trash, so a deleted note can be
// put back from Finder. Blocking: call on a MayBlock thread.
bool ParallaxNotesMoveToTrash(const base::FilePath& path);

#endif  // CHROME_BROWSER_UI_VIEWS_PARALLAX_NOTES_PARALLAX_NOTES_TRASH_H_
