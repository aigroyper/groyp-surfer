// Copyright 2026 The Chromium Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "chrome/browser/ui/webui/settings/parallax_update_handler.h"

#include <algorithm>
#include <cstddef>
#include <optional>
#include <string_view>
#include <utility>
#include <vector>

#include "base/containers/span.h"
#include "base/files/file.h"
#include "base/files/file_path.h"
#include "base/files/file_util.h"
#include "base/functional/bind.h"
#include "base/path_service.h"
#include "base/process/launch.h"
#include "base/process/process_handle.h"
#include "base/strings/string_number_conversions.h"
#include "base/strings/string_util.h"
#include "base/task/thread_pool.h"
#include "base/time/time.h"
#include "build/build_config.h"
#include "chrome/browser/browser_process.h"
#include "chrome/browser/lifetime/application_lifetime.h"
#include "components/prefs/pref_service.h"
#include "content/public/browser/web_ui.h"

#if BUILDFLAG(IS_MAC)
#include <CoreFoundation/CoreFoundation.h>

#include "base/apple/foundation_util.h"
#include "base/strings/sys_string_conversions.h"
#endif

namespace settings {

namespace {

constexpr char kSourceDirPref[] = "parallax.source_dir";

base::FilePath SourceDir() {
  std::string dir =
      g_browser_process->local_state()->GetString(kSourceDirPref);
  if (base::StartsWith(dir, "~/")) {
    base::FilePath home;
    base::PathService::Get(base::DIR_HOME, &home);
    return home.Append(dir.substr(2));
  }
  return base::FilePath(dir);
}

base::FilePath ScriptPath() {
  return SourceDir().Append("scripts").Append("update-from-source.sh");
}

base::FilePath BuildDir() {
  return SourceDir().Append("build");
}

// The launchd job that runs the build. The plist exists only while that job
// is queued or running; the status file stays empty until it exits.
bool UpdateInProgress(const base::FilePath& build_dir) {
  if (!base::PathExists(build_dir.Append("update-build.plist"))) {
    return false;
  }
  std::string status;
  if (!base::ReadFileToString(build_dir.Append("update-build.status"),
                              &status)) {
    return true;
  }
  return base::TrimWhitespaceASCII(status, base::TRIM_ALL).empty();
}

// `CXX obj/chrome/.../foo.o` -> `CXX foo.o`. Gn labels keep the name after
// the last slash or colon.
std::string ShortStep(std::string_view rest) {
  rest = base::TrimWhitespaceASCII(rest, base::TRIM_ALL);
  if (rest.empty()) {
    return std::string();
  }
  const size_t space = rest.find(' ');
  const std::string_view tool =
      space == std::string_view::npos ? rest : rest.substr(0, space);
  std::string_view target = space == std::string_view::npos
                                 ? std::string_view()
                                 : rest.substr(space + 1);
  const size_t slash = target.find_last_of('/');
  if (slash != std::string_view::npos) {
    target = target.substr(slash + 1);
  }
  const size_t colon = target.find_last_of(':');
  if (colon != std::string_view::npos && colon + 1 < target.size()) {
    target = target.substr(colon + 1);
  }
  if (target.empty()) {
    return std::string(tool);
  }
  return std::string(tool) + " " + std::string(target);
}

// The last complete `[done/total]` line in `text`. A line ninja has not
// finished writing yet does not match and is skipped.
bool NewestProgress(std::string_view text, int* done, int* total,
                    std::string* step) {
  size_t end = text.size();
  while (end > 0) {
    const size_t start = text.rfind('\n', end - 1);
    const size_t line_start = start == std::string_view::npos ? 0 : start + 1;
    std::string_view line = text.substr(line_start, end - line_start);
    if (!line.empty() && line.back() == '\r') {
      line.remove_suffix(1);
    }
    if (!line.empty() && line.front() == '[') {
      const size_t close = line.find(']');
      const size_t slash = line.find('/');
      int parsed_done = 0;
      int parsed_total = 0;
      if (close != std::string_view::npos && slash != std::string_view::npos &&
          slash < close &&
          base::StringToInt(line.substr(1, slash - 1), &parsed_done) &&
          base::StringToInt(line.substr(slash + 1, close - slash - 1),
                            &parsed_total) &&
          parsed_total > 0 && parsed_done >= 0) {
        *done = parsed_done;
        *total = parsed_total;
        std::string_view rest = line.substr(close + 1);
        *step = ShortStep(rest);
        return true;
      }
    }
    if (start == std::string_view::npos) {
      break;
    }
    end = start;
  }
  return false;
}

// Reads the tail of the ninja log. `not_before` drops a log that an earlier
// build left behind; pass a null Time to accept whatever is there.
struct ProgressSnapshot {
  int done = 0;
  int total = 0;
  std::string step;
};

ProgressSnapshot ReadBuildProgress(base::FilePath log, base::Time not_before) {
  ProgressSnapshot snapshot;
  base::File::Info info;
  if (!base::GetFileInfo(log, &info)) {
    return snapshot;
  }
  if (!not_before.is_null() && info.last_modified < not_before) {
    return snapshot;
  }
  base::File file(log, base::File::FLAG_OPEN | base::File::FLAG_READ);
  if (!file.IsValid()) {
    return snapshot;
  }
  const int64_t length = file.GetLength();
  constexpr int64_t kTailBytes = 64 * 1024;
  const int64_t offset = std::max<int64_t>(0, length - kTailBytes);
  const int to_read = static_cast<int>(length - offset);
  if (to_read <= 0) {
    return snapshot;
  }
  std::vector<uint8_t> buf(static_cast<size_t>(to_read));
  const std::optional<size_t> n =
      file.Read(offset, base::as_writable_byte_span(buf));
  if (!n || *n == 0) {
    return snapshot;
  }
  const std::string text(buf.begin(),
                         buf.begin() + static_cast<std::ptrdiff_t>(*n));
  NewestProgress(text, &snapshot.done, &snapshot.total, &snapshot.step);
  return snapshot;
}

// The repo's commit count when this copy was installed. install.sh writes it
// into Info.plist as ParallaxBuildNumber; 0 for a copy it didn't install.
int InstalledBuildNumber() {
#if BUILDFLAG(IS_MAC)
  CFStringRef value = base::apple::CFCast<CFStringRef>(
      CFBundleGetValueForInfoDictionaryKey(CFBundleGetMainBundle(),
                                           CFSTR("ParallaxBuildNumber")));
  int number = 0;
  if (value &&
      base::StringToInt(base::SysCFStringRefToUTF8(value), &number)) {
    return number;
  }
#endif
  return 0;
}

// The source repo's commit count now, the same count install.sh records.
int SourceBuildNumber(base::FilePath dir) {
  std::string output;
  int number = 0;
  const std::vector<std::string> argv = {"/usr/bin/git", "-C", dir.value(),
                                         "rev-list", "--count", "HEAD"};
  if (base::GetAppOutput(argv, &output) &&
      base::StringToInt(base::TrimWhitespaceASCII(output, base::TRIM_ALL),
                        &number)) {
    return number;
  }
  return 0;
}

struct UpdateSnapshot {
  int source_build_number = 0;
  bool updating = false;
  ProgressSnapshot progress;
};

struct ProgressTick {
  bool active = false;
  ProgressSnapshot progress;
};

UpdateSnapshot CollectUpdateInfo(base::FilePath dir) {
  UpdateSnapshot snapshot;
  snapshot.source_build_number = SourceBuildNumber(dir);
  const base::FilePath build_dir = dir.Append("build");
  snapshot.updating = UpdateInProgress(build_dir);
  if (snapshot.updating) {
    snapshot.progress = ReadBuildProgress(build_dir.Append("rebuild.log"),
                                          base::Time());
  }
  return snapshot;
}

std::pair<bool, std::string> RunUpdateScript(base::FilePath script) {
  if (!base::PathExists(script)) {
    return {false, "No update script at " + script.value() + "."};
  }
  std::vector<std::string> argv = {
      "/bin/bash", script.value(),
      base::NumberToString(base::GetCurrentProcId())};
  std::string output;
  // False when the script exits non-zero.
  const bool ok = base::GetAppOutputAndError(argv, &output);
  return {ok, std::string(base::TrimWhitespaceASCII(output, base::TRIM_ALL))};
}

}  // namespace

ParallaxUpdateHandler::ParallaxUpdateHandler() = default;
ParallaxUpdateHandler::~ParallaxUpdateHandler() = default;

void ParallaxUpdateHandler::RegisterMessages() {
  web_ui()->RegisterMessageCallback(
      "parallaxGetUpdateInfo",
      base::BindRepeating(&ParallaxUpdateHandler::HandleGetInfo,
                          base::Unretained(this)));
  web_ui()->RegisterMessageCallback(
      "parallaxUpdateFromSource",
      base::BindRepeating(&ParallaxUpdateHandler::HandleUpdate,
                          base::Unretained(this)));
}

void ParallaxUpdateHandler::OnJavascriptDisallowed() {
  progress_timer_.Stop();
}

void ParallaxUpdateHandler::HandleGetInfo(const base::ListValue& args) {
  AllowJavascript();
  base::ThreadPool::PostTaskAndReplyWithResult(
      FROM_HERE, {base::MayBlock(), base::TaskPriority::USER_VISIBLE},
      base::BindOnce(&CollectUpdateInfo, SourceDir()),
      base::BindOnce(
          [](base::WeakPtr<ParallaxUpdateHandler> self, std::string id,
             UpdateSnapshot snapshot) {
            if (!self) {
              return;
            }
            self->OnUpdateInfo(std::move(id), snapshot.source_build_number,
                               snapshot.updating, snapshot.progress.done,
                               snapshot.progress.total,
                               std::move(snapshot.progress.step));
          },
          weak_factory_.GetWeakPtr(), args[0].GetString()));
}

void ParallaxUpdateHandler::OnUpdateInfo(std::string callback_id,
                                         int source_build_number,
                                         bool updating,
                                         int done,
                                         int total,
                                         std::string step) {
  base::DictValue info;
  info.Set("sourceDir", SourceDir().value());
  info.Set("buildNumber", InstalledBuildNumber());
  info.Set("sourceBuildNumber", source_build_number);
  info.Set("updating", updating);
  info.Set("done", done);
  info.Set("total", total);
  info.Set("step", step);
  ResolveJavascriptCallback(base::Value(callback_id), info);
  // The page was opened while a build was already running.
  if (updating) {
    StartProgressWatch(base::Time());
  }
}

void ParallaxUpdateHandler::HandleUpdate(const base::ListValue& args) {
  AllowJavascript();
  std::string callback_id = args[0].GetString();
  // The script truncates rebuild.log as it starts. Ignore whatever the
  // previous build left there until that happens.
  last_done_ = -1;
  last_total_ = -1;
  last_step_.clear();
  saw_update_running_ = false;
  StartProgressWatch(base::Time::Now());
  base::ThreadPool::PostTaskAndReplyWithResult(
      FROM_HERE, {base::MayBlock(), base::TaskPriority::USER_VISIBLE},
      base::BindOnce(&RunUpdateScript, ScriptPath()),
      base::BindOnce(
          [](base::WeakPtr<ParallaxUpdateHandler> self, std::string id,
             std::pair<bool, std::string> result) {
            if (self) {
              self->progress_timer_.Stop();
            }
            if (result.first) {
              // The script installs and reopens Parallax once this process
              // has quit. Tabs come back through session restore. Quit even
              // if Settings has been closed: the build already succeeded.
              chrome::AttemptExit();
              return;
            }
            if (self) {
              self->OnUpdateFinished(id, false, result.second);
            }
          },
          weak_factory_.GetWeakPtr(), std::move(callback_id)));
}

void ParallaxUpdateHandler::StartProgressWatch(base::Time not_before) {
  if (progress_timer_.IsRunning()) {
    return;
  }
  progress_not_before_ = not_before;
  progress_timer_.Start(FROM_HERE, base::Seconds(1), this,
                         &ParallaxUpdateHandler::PollProgress);
  PollProgress();
}

void ParallaxUpdateHandler::PollProgress() {
  const base::FilePath build_dir = BuildDir();
  const base::Time not_before = progress_not_before_;
  base::ThreadPool::PostTaskAndReplyWithResult(
      FROM_HERE, {base::MayBlock(), base::TaskPriority::USER_VISIBLE},
      base::BindOnce(
          [](base::FilePath dir, base::Time since) {
            ProgressTick tick;
            tick.active = UpdateInProgress(dir);
            if (tick.active) {
              tick.progress =
                  ReadBuildProgress(dir.Append("rebuild.log"), since);
            }
            return tick;
          },
          build_dir, not_before),
      base::BindOnce(
          [](base::WeakPtr<ParallaxUpdateHandler> self, ProgressTick tick) {
            if (!self) {
              return;
            }
            self->OnProgress(tick.active, tick.progress.done,
                             tick.progress.total,
                             std::move(tick.progress.step));
          },
          weak_factory_.GetWeakPtr()));
}

void ParallaxUpdateHandler::OnProgress(bool active,
                                       int done,
                                       int total,
                                       std::string step) {
  if (!active) {
    // Update from Source writes the plist a moment after the click. Until
    // that exists, "not running" means "not started yet".
    if (saw_update_running_) {
      progress_timer_.Stop();
    }
    return;
  }
  saw_update_running_ = true;
  if (!IsJavascriptAllowed() ||
      (done == last_done_ && total == last_total_ && step == last_step_)) {
    return;
  }
  last_done_ = done;
  last_total_ = total;
  last_step_ = step;
  base::DictValue progress;
  progress.Set("active", true);
  progress.Set("done", done);
  progress.Set("total", total);
  progress.Set("step", step);
  FireWebUIListener("parallax-update-progress", progress);
}

void ParallaxUpdateHandler::OnUpdateFinished(std::string callback_id,
                                             bool ok,
                                             std::string output) {
  base::DictValue result;
  result.Set("ok", ok);
  result.Set("output", output);
  ResolveJavascriptCallback(base::Value(callback_id), result);
}

}  // namespace settings
