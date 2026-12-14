// Copyright 2026 The Parallax Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "chrome/browser/parallax/tor/tor_launcher.h"

#include <fcntl.h>
#include <unistd.h>

#include <string_view>
#include <utility>
#include <vector>

#include "base/apple/bundle_locations.h"
#include "base/command_line.h"
#include "base/files/file_util.h"
#include "base/json/json_reader.h"
#include "base/logging.h"
#include "base/path_service.h"
#include "base/posix/eintr_wrapper.h"
#include "base/process/launch.h"
#include "base/process/process_handle.h"
#include "base/strings/string_number_conversions.h"
#include "base/strings/string_split.h"
#include "base/strings/string_util.h"
#include "base/strings/strcat.h"
#include "base/task/sequenced_task_runner.h"
#include "base/task/thread_pool.h"
#include "chrome/browser/browser_process.h"
#include "chrome/common/chrome_paths.h"
#include "components/prefs/pref_registry_simple.h"
#include "components/prefs/pref_service.h"

namespace parallax::tor {

namespace {

base::FilePath TorDir() {
  return base::apple::OuterBundlePath()
      .Append("Contents")
      .Append("Resources")
      .Append("ParallaxTor");
}

// Bridge lines for a built-in transport, from the bundle's pt_config.json
// (the Tor Project keeps them current there).
std::vector<std::string> BuiltInBridges(const std::string& transport) {
  std::string json;
  if (!base::ReadFileToString(
          TorDir().Append("pluggable_transports").Append("pt_config.json"),
          &json)) {
    return {};
  }
  std::optional<base::Value> value = base::JSONReader::Read(
      json, base::JSON_PARSE_CHROMIUM_EXTENSIONS);
  if (!value || !value->is_dict()) {
    return {};
  }
  const base::ListValue* lines =
      value->GetDict().FindListByDottedPath("bridges." + transport);
  std::vector<std::string> bridges;
  if (lines) {
    for (const base::Value& line : *lines) {
      if (line.is_string()) {
        bridges.push_back(line.GetString());
      }
    }
  }
  return bridges;
}

std::string TorrcFor(const base::FilePath& data_dir,
                     const std::string& bridges_mode,
                     const std::string& custom_bridges) {
  const base::FilePath dir = TorDir();
  const std::string pt = dir.Append("pluggable_transports").value();
  std::string torrc = base::StrCat({
      "DataDirectory ", data_dir.value(), "\n",
      "GeoIPFile ", dir.Append("geoip").value(), "\n",
      "GeoIPv6File ", dir.Append("geoip6").value(), "\n",
      // A port tor picks, announced in its log.
      "SocksPort 127.0.0.1:auto\n",
      "ClientOnly 1\n",
      "AvoidDiskWrites 1\n",
      "DormantCanceledByStartup 1\n",
      "Log notice stdout\n",
      // Quit when Parallax does, even if it crashes.
      "__OwningControllerProcess ",
      base::NumberToString(base::GetCurrentProcId()), "\n",
  });
  std::vector<std::string> bridges;
  if (bridges_mode == "custom") {
    for (std::string_view line : base::SplitStringPiece(
             custom_bridges, "\n", base::TRIM_WHITESPACE,
             base::SPLIT_WANT_NONEMPTY)) {
      // "Bridge obfs4 ..." or just "obfs4 ...".
      if (line.starts_with("Bridge ")) {
        line = line.substr(7);
      }
      bridges.emplace_back(line);
    }
  } else if (bridges_mode == "obfs4" || bridges_mode == "snowflake" ||
             bridges_mode == "meek") {
    bridges = BuiltInBridges(bridges_mode);
  }
  if (!bridges.empty()) {
    base::StrAppend(
        &torrc,
        {"UseBridges 1\n",
         "ClientTransportPlugin meek_lite,obfs2,obfs3,obfs4,scramblesuit,"
         "webtunnel exec ",
         pt, "/lyrebird\n", "ClientTransportPlugin snowflake exec ", pt,
         "/lyrebird\n", "ClientTransportPlugin conjure exec ", pt,
         "/conjure-client -registerURL "
         "https://registration.refraction.network/api\n"});
    for (const std::string& bridge : bridges) {
      // Keep one bridge per line; no line breaks inside.
      if (bridge.find('\n') == std::string::npos) {
        base::StrAppend(&torrc, {"Bridge ", bridge, "\n"});
      }
    }
  }
  return torrc;
}

// Reads tor's log a line at a time until it exits.
void ReadLines(int fd,
               scoped_refptr<base::SequencedTaskRunner> reply,
               base::RepeatingCallback<void(std::string)> on_line,
               base::OnceClosure on_exit) {
  std::string buffer;
  char chunk[4096];
  while (true) {
    ssize_t n = HANDLE_EINTR(read(fd, chunk, sizeof(chunk)));
    if (n <= 0) {
      break;
    }
    buffer.append(chunk, static_cast<size_t>(n));
    size_t newline;
    while ((newline = buffer.find('\n')) != std::string::npos) {
      reply->PostTask(FROM_HERE,
                      base::BindOnce(on_line, buffer.substr(0, newline)));
      buffer.erase(0, newline + 1);
    }
  }
  close(fd);
  reply->PostTask(FROM_HERE, std::move(on_exit));
}

}  // namespace

void RegisterLocalStatePrefs(PrefRegistrySimple* registry) {
  registry->RegisterBooleanPref(kEnabledPref, true);
  registry->RegisterBooleanPref(kOnionRedirectPref, true);
  registry->RegisterStringPref(kBridgesPref, "none");
  registry->RegisterStringPref(kCustomBridgesPref, std::string());
}

// static
TorLauncher* TorLauncher::Get() {
  static base::NoDestructor<TorLauncher> launcher;
  return launcher.get();
}

// static
bool TorLauncher::IsAvailable() {
  return Get()->available_;
}

TorLauncher::TorLauncher() {
  base::ThreadPool::PostTaskAndReplyWithResult(
      FROM_HERE, {base::MayBlock(), base::TaskPriority::USER_VISIBLE},
      base::BindOnce([] { return base::PathExists(TorDir().Append("tor")); }),
      base::BindOnce(
          [](base::WeakPtr<TorLauncher> self, bool available) {
            if (self && available != self->available_) {
              self->available_ = available;
              self->SetState(self->state_, self->status_);
            }
          },
          weak_factory_.GetWeakPtr()));
}
TorLauncher::~TorLauncher() = default;

// What LaunchTor hands back to the UI thread.
struct Launched {
  base::Process process;
  int read_fd = -1;
  std::string error;
};

namespace {

// Runs on a thread that may block: writes the torrc and starts tor.
Launched LaunchTor(std::string bridges_mode, std::string custom_bridges) {
  Launched result;
  if (!base::PathExists(TorDir().Append("tor"))) {
    result.error =
        "Tor isn't in this copy of Groyp Surfer. Reinstall it with "
        "scripts/install.sh.";
    return result;
  }
  base::FilePath user_data_dir;
  base::PathService::Get(chrome::DIR_USER_DATA, &user_data_dir);
  const base::FilePath data_dir = user_data_dir.Append("Parallax Tor");
  base::CreateDirectory(data_dir);
  // Tor refuses a data folder others can read.
  base::SetPosixFilePermissions(data_dir, 0700);
  const base::FilePath torrc = data_dir.Append("torrc");
  if (!base::WriteFile(torrc,
                       TorrcFor(data_dir, bridges_mode, custom_bridges))) {
    result.error = "Couldn't write Tor's settings.";
    return result;
  }

  int out_pipe[2];
  if (pipe(out_pipe) != 0) {
    result.error = "Couldn't start Tor.";
    return result;
  }
  base::LaunchOptions options;
  options.fds_to_remap.emplace_back(out_pipe[1], STDOUT_FILENO);
  options.fds_to_remap.emplace_back(out_pipe[1], STDERR_FILENO);
  options.new_process_group = true;
  options.current_directory = data_dir;
  // tor finds libevent next to itself.
  options.environment["DYLD_LIBRARY_PATH"] = TorDir().value();
  base::CommandLine command(TorDir().Append("tor"));
  command.AppendArg("-f");
  command.AppendArgPath(torrc);
  command.AppendArg("--defaults-torrc");
  command.AppendArg("/dev/null");
  result.process = base::LaunchProcess(command, options);
  close(out_pipe[1]);
  if (!result.process.IsValid()) {
    close(out_pipe[0]);
    result.error = "Couldn't start Tor.";
    return result;
  }
  fcntl(out_pipe[0], F_SETFD, FD_CLOEXEC);
  result.read_fd = out_pipe[0];
  return result;
}

}  // namespace

void TorLauncher::Start() {
  if (state_ == State::kStarting || state_ == State::kReady) {
    return;
  }
  const int generation = ++generation_;
  progress_ = 0;
  socks_port_ = 0;
  SetState(State::kStarting, "Starting Tor…");
  PrefService* local_state = g_browser_process->local_state();
  base::ThreadPool::PostTaskAndReplyWithResult(
      FROM_HERE,
      {base::MayBlock(), base::TaskPriority::USER_BLOCKING,
       base::TaskShutdownBehavior::SKIP_ON_SHUTDOWN},
      base::BindOnce(&LaunchTor, local_state->GetString(kBridgesPref),
                     local_state->GetString(kCustomBridgesPref)),
      base::BindOnce(&TorLauncher::OnLaunched, weak_factory_.GetWeakPtr(),
                     generation));
}

void TorLauncher::OnLaunched(int generation, Launched launched) {
  if (generation != generation_) {
    // Restarted meanwhile: this tor is stale.
    if (launched.process.IsValid()) {
      launched.process.Terminate(0, /*wait=*/false);
    }
    if (launched.read_fd >= 0) {
      close(launched.read_fd);
    }
    return;
  }
  if (!launched.error.empty()) {
    SetState(State::kFailed, launched.error);
    return;
  }
  process_ = std::move(launched.process);
  base::ThreadPool::PostTask(
      FROM_HERE,
      {base::MayBlock(), base::WithBaseSyncPrimitives(),
       base::TaskShutdownBehavior::CONTINUE_ON_SHUTDOWN},
      base::BindOnce(
          &ReadLines, launched.read_fd,
          base::SequencedTaskRunner::GetCurrentDefault(),
          base::BindRepeating(&TorLauncher::OnLine, weak_factory_.GetWeakPtr(),
                              generation),
          base::BindOnce(&TorLauncher::OnExited, weak_factory_.GetWeakPtr(),
                         generation)));
}

void TorLauncher::Restart() {
  if (process_.IsValid()) {
    process_.Terminate(0, /*wait=*/false);
    process_ = base::Process();
  }
  ++generation_;
  state_ = State::kStopped;
  Start();
}

void TorLauncher::OnLine(int generation, std::string line) {
  if (generation != generation_) {
    return;
  }
  VLOG(1) << "tor: " << line;
  // "Opened Socks listener connection (ready) on 127.0.0.1:43521"
  size_t socks = line.find("Opened Socks listener");
  if (socks != std::string::npos) {
    size_t colon = line.rfind(':');
    int port = 0;
    if (colon != std::string::npos &&
        base::StringToInt(
            base::TrimWhitespaceASCII(line.substr(colon + 1), base::TRIM_ALL),
            &port) &&
        port > 0 && port < 65536) {
      socks_port_ = port;
    }
  }
  // "Bootstrapped 45% (requesting_descriptors): Asking for relay descriptors"
  size_t boot = line.find("Bootstrapped ");
  if (boot != std::string::npos) {
    std::string_view rest = std::string_view(line).substr(boot + 13);
    size_t percent = rest.find('%');
    int value = 0;
    if (percent != std::string_view::npos &&
        base::StringToInt(rest.substr(0, percent), &value)) {
      progress_ = value;
    }
    size_t colon = rest.find("): ");
    std::string status = colon == std::string_view::npos
                             ? std::string(rest)
                             : std::string(rest.substr(colon + 3));
    if (progress_ >= 100 && socks_port_) {
      SetState(State::kReady, "Connected to Tor");
    } else {
      SetState(State::kStarting, status);
    }
    return;
  }
  if (line.find("[err]") != std::string::npos) {
    status_ = line.substr(line.find("[err]") + 6);
  }
}

void TorLauncher::OnExited(int generation) {
  if (generation != generation_) {
    return;
  }
  process_ = base::Process();
  socks_port_ = 0;
  SetState(State::kFailed, status_.empty() ? "Tor stopped." : status_);
}

void TorLauncher::SetState(State state, std::string status) {
  state_ = state;
  status_ = std::move(status);
  for (Observer& observer : observers_) {
    observer.OnTorStateChanged();
  }
}

void TorLauncher::AddObserver(Observer* observer) {
  observers_.AddObserver(observer);
}

void TorLauncher::RemoveObserver(Observer* observer) {
  observers_.RemoveObserver(observer);
}

}  // namespace parallax::tor
