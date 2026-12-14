// Copyright 2026 The Parallax Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "chrome/browser/ui/views/parallax_assistant/parallax_assistant_bridge.h"

#include <fcntl.h>
#include <unistd.h>

#include <algorithm>
#include <utility>

#include "base/apple/bundle_locations.h"
#include "base/command_line.h"
#include "base/files/file_util.h"
#include "base/functional/bind.h"
#include "base/json/json_reader.h"
#include "base/json/json_writer.h"
#include "base/logging.h"
#include "base/path_service.h"
#include "base/posix/eintr_wrapper.h"
#include "base/process/launch.h"
#include "base/process/process_handle.h"
#include "base/strings/string_number_conversions.h"
#include "base/strings/string_util.h"
#include "base/task/single_thread_task_runner.h"
#include "base/task/thread_pool.h"
#include "base/threading/platform_thread.h"
#include "chrome/browser/browser_process.h"
#include "chrome/common/chrome_paths.h"
#include "components/prefs/pref_service.h"
#include "content/public/browser/browser_thread.h"

namespace {

constexpr char kPython[] = "/usr/bin/python3";
constexpr char kSourceDirPref[] = "parallax.source_dir";

base::FilePath SourceDir() {
  PrefService* local_state = g_browser_process->local_state();
  if (!local_state || !local_state->FindPreference(kSourceDirPref)) {
    return base::FilePath();
  }
  std::string dir = local_state->GetString(kSourceDirPref);
  if (base::StartsWith(dir, "~/")) {
    base::FilePath home;
    base::PathService::Get(base::DIR_HOME, &home);
    return home.Append(dir.substr(2));
  }
  return base::FilePath(dir);
}

// The bridge's folder: panel.json, the CLI homes, bridge.log.
base::FilePath AssistantHome() {
  base::FilePath user_data;
  base::PathService::Get(chrome::DIR_USER_DATA, &user_data);
  return user_data.Append("Assistant");
}

bool IsTerminal(const std::string& type) {
  // Not "limits" or "usage": a turn sends those before its "done".
  return type == "done" || type == "error" || type == "signin" ||
         type == "info" || type == "probe" || type == "judge";
}

}  // namespace

// Reads the bridge's stdout on a plain thread of its own (blocking reads) and
// posts each line to the UI thread. Deletes itself when the pipe closes.
class ParallaxAssistantBridge::Reader : public base::PlatformThread::Delegate {
 public:
  Reader(int fd,
         int generation,
         scoped_refptr<base::SingleThreadTaskRunner> ui)
      : fd_(fd), generation_(generation), ui_(std::move(ui)) {}

  void ThreadMain() override {
    base::PlatformThread::SetName("ParallaxAssistantBridge");
    std::string buffer;
    char chunk[64 * 1024];
    while (true) {
      ssize_t n = HANDLE_EINTR(read(fd_, chunk, sizeof(chunk)));
      if (n <= 0) {
        break;
      }
      buffer.append(chunk, static_cast<size_t>(n));
      size_t start = 0;
      size_t newline;
      while ((newline = buffer.find('\n', start)) != std::string::npos) {
        std::string line = buffer.substr(start, newline - start);
        start = newline + 1;
        if (!line.empty()) {
          ui_->PostTask(
              FROM_HERE,
              base::BindOnce(&ParallaxAssistantBridge::OnLine,
                             base::Unretained(&ParallaxAssistantBridge::Get()),
                             generation_, std::move(line)));
        }
      }
      buffer.erase(0, start);
    }
    close(fd_);
    ui_->PostTask(FROM_HERE,
                  base::BindOnce(&ParallaxAssistantBridge::OnExited,
                                 base::Unretained(&ParallaxAssistantBridge::Get()),
                                 generation_));
    delete this;
  }

 private:
  const int fd_;
  const int generation_;
  scoped_refptr<base::SingleThreadTaskRunner> ui_;
};

// static
ParallaxAssistantBridge& ParallaxAssistantBridge::Get() {
  static base::NoDestructor<ParallaxAssistantBridge> instance;
  return *instance;
}

// static
base::FilePath ParallaxAssistantBridge::SourceFallbackDir() {
  base::FilePath source = SourceDir();
  return source.empty() ? source : source.Append("assistant");
}

// static
base::FilePath ParallaxAssistantBridge::ResolveResourcesDir(
    const base::FilePath& fallback) {
  base::FilePath bundled = base::apple::OuterBundlePath()
                               .Append("Contents")
                               .Append("Resources")
                               .Append("ParallaxAssistant");
  if (base::DirectoryExists(bundled) || fallback.empty()) {
    return bundled;
  }
  return fallback;
}

ParallaxAssistantBridge::ParallaxAssistantBridge()
    : write_runner_(base::ThreadPool::CreateSequencedTaskRunner(
          {base::MayBlock(), base::TaskShutdownBehavior::SKIP_ON_SHUTDOWN})) {}

ParallaxAssistantBridge::~ParallaxAssistantBridge() = default;

ParallaxAssistantBridge::StdinWriter::StdinWriter(base::ScopedFD fd)
    : fd_(std::move(fd)) {}

ParallaxAssistantBridge::StdinWriter::~StdinWriter() = default;

void ParallaxAssistantBridge::StdinWriter::Write(const std::string& data) {
  // A failed write means the bridge went away; its reader thread reports
  // that. Stop writing to the dead pipe.
  if (fd_.is_valid() && !base::WriteFileDescriptor(fd_.get(), data)) {
    fd_.reset();
  }
}

void ParallaxAssistantBridge::AddClient(Client* client) {
  if (!HasClient(client)) {
    clients_.push_back(client);
  }
}

void ParallaxAssistantBridge::RemoveClient(Client* client) {
  std::erase(clients_, client);
  std::erase_if(routes_, [client](const auto& entry) {
    return entry.second == client;
  });
  if (last_turn_client_ == client) {
    last_turn_client_ = nullptr;
  }
  // Messages it sent while the bridge was starting go too: nobody is left to
  // show their answers, and OnStarted must never call a freed column.
  std::erase_if(queued_,
                [client](const auto& entry) { return entry.first == client; });
}

bool ParallaxAssistantBridge::HasClient(Client* client) const {
  return client && std::find(clients_.begin(), clients_.end(), client) !=
                       clients_.end();
}

struct ParallaxAssistantBridge::Launched {
  base::Process process;
  base::ScopedFD stdin_fd;
  base::ScopedFD stdout_fd;
};

// static. Runs on a blocking pool thread: file checks and the launch.
ParallaxAssistantBridge::Launched ParallaxAssistantBridge::LaunchBridge(
    base::FilePath fallback,
    base::FilePath home) {
  Launched out;
  const base::FilePath script = ResolveResourcesDir(fallback)
                                    .Append("bridge")
                                    .Append("parallax-panel.py");
  if (!base::PathExists(script)) {
    LOG(ERROR) << "Parallax assistant bridge missing: " << script;
    return out;
  }
  base::CreateDirectory(home);
  int in_pipe[2];
  int out_pipe[2];
  if (pipe(in_pipe) != 0) {
    return out;
  }
  if (pipe(out_pipe) != 0) {
    close(in_pipe[0]);
    close(in_pipe[1]);
    return out;
  }
  const std::string log_path = home.Append("bridge.log").value();
  int log_fd = HANDLE_EINTR(
      open(log_path.c_str(), O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0600));

  base::LaunchOptions options;
  options.fds_to_remap.emplace_back(in_pipe[0], STDIN_FILENO);
  options.fds_to_remap.emplace_back(out_pipe[1], STDOUT_FILENO);
  if (log_fd >= 0) {
    options.fds_to_remap.emplace_back(log_fd, STDERR_FILENO);
  }
  options.new_process_group = true;
  options.environment["PARALLAX_ASSISTANT_HOME"] = home.value();
  options.environment["PARALLAX_WATCH_PID"] =
      base::NumberToString(base::GetCurrentProcId());
  options.current_directory = home;

  base::CommandLine command{base::FilePath(kPython)};
  command.AppendArg("-I");
  command.AppendArg("-u");
  command.AppendArgPath(script);
  command.AppendArg("--stdio");
  out.process = base::LaunchProcess(command, options);

  close(in_pipe[0]);
  close(out_pipe[1]);
  if (log_fd >= 0) {
    close(log_fd);
  }
  if (!out.process.IsValid()) {
    close(in_pipe[1]);
    close(out_pipe[0]);
    LOG(ERROR) << "Parallax assistant bridge did not start";
    return out;
  }
  fcntl(in_pipe[1], F_SETFD, FD_CLOEXEC);
  fcntl(out_pipe[0], F_SETFD, FD_CLOEXEC);
  out.stdin_fd.reset(in_pipe[1]);
  out.stdout_fd.reset(out_pipe[0]);
  return out;
}

void ParallaxAssistantBridge::Start() {
  DCHECK_CURRENTLY_ON(content::BrowserThread::UI);
  if (state_ != State::kStopped) {
    return;
  }
  state_ = State::kStarting;
  base::ThreadPool::PostTaskAndReplyWithResult(
      FROM_HERE, {base::MayBlock(), base::TaskPriority::USER_BLOCKING},
      base::BindOnce(&LaunchBridge,
                     SourceFallbackDir(),
                     AssistantHome()),
      base::BindOnce(&ParallaxAssistantBridge::OnStarted,
                     base::Unretained(this)));
}

void ParallaxAssistantBridge::OnStarted(Launched launched) {
  std::vector<std::pair<raw_ptr<Client>, base::DictValue>> queued =
      std::move(queued_);
  queued_.clear();
  if (!launched.process.IsValid()) {
    state_ = State::kStopped;
    for (auto& [client, message] : queued) {
      const std::string* id = message.FindString("id");
      // RemoveClient drops a closed column's messages; checking again keeps
      // one closed by an earlier error in this loop from being called.
      if (!HasClient(client) || !id) {
        continue;
      }
      routes_.erase(*id);
      base::DictValue error;
      error.Set("type", "error");
      error.Set("id", *id);
      error.Set("text",
                "The assistant bridge couldn't start. Groyp Surfer needs "
                "/usr/bin/python3 (Xcode command line tools).");
      client->OnBridgeMessage(error);
    }
    return;
  }
  state_ = State::kRunning;
  process_ = std::move(launched.process);
  // From here the stdin pipe belongs to the write sequence.
  stdin_.emplace(write_runner_, std::move(launched.stdin_fd));
  ++generation_;
  base::PlatformThread::CreateNonJoinable(
      0, new Reader(launched.stdout_fd.release(), generation_,
                    content::GetUIThreadTaskRunner({})));
  for (auto& [client, message] : queued) {
    Write(std::move(message));
  }
}

void ParallaxAssistantBridge::Write(base::DictValue message) {
  std::optional<std::string> json = base::WriteJson(message);
  if (!json || !stdin_) {
    return;
  }
  json->push_back('\n');
  stdin_.AsyncCall(&StdinWriter::Write).WithArgs(std::move(*json));
}

void ParallaxAssistantBridge::Send(Client* from, base::DictValue message) {
  DCHECK_CURRENTLY_ON(content::BrowserThread::UI);
  const std::string* type = message.FindString("type");
  const std::string* id = message.FindString("id");
  if (from && id && !id->empty()) {
    routes_[*id] = from;
  }
  if (from && type && *type == "turn") {
    last_turn_client_ = from;
  }
  if (state_ != State::kRunning) {
    queued_.emplace_back(from, std::move(message));
    Start();
    return;
  }
  Write(std::move(message));
}

void ParallaxAssistantBridge::SendToolResult(const std::string& call_id,
                                             base::DictValue result) {
  base::DictValue message;
  message.Set("type", "tool_result");
  message.Set("id", call_id);
  message.Set("result", std::move(result));
  Write(std::move(message));
}

ParallaxAssistantBridge::Client* ParallaxAssistantBridge::RouteFor(
    const std::string& id) {
  auto it = routes_.find(id);
  return it == routes_.end() ? nullptr : it->second.get();
}

void ParallaxAssistantBridge::OnLine(int generation, std::string line) {
  if (generation != generation_) {
    return;
  }
  std::optional<base::DictValue> message =
      base::JSONReader::ReadDict(line, base::JSON_PARSE_RFC);
  if (!message) {
    return;
  }
  const std::string* type_ptr = message->FindString("type");
  if (!type_ptr) {
    return;
  }
  const std::string type = *type_ptr;
  if (type == "hello") {
    return;
  }
  if (type == "tool_call") {
    const std::string* turn = message->FindString("turn");
    // A call that names its turn goes to that turn's column or nowhere: a
    // turn whose column closed must not act in another window.
    Client* client = turn && !turn->empty() ? RouteFor(*turn)
                                            : last_turn_client_.get();
    const std::string* call_id = message->FindString("id");
    if (!client) {
      if (call_id) {
        base::DictValue error;
        error.Set("ok", false);
        error.Set("error", "The assistant column isn't open.");
        SendToolResult(*call_id, std::move(error));
      }
      return;
    }
    client->OnBridgeToolCall(*message);
    return;
  }
  const std::string* id = message->FindString("id");
  if (!id || id->empty()) {
    // A broadcast, such as the CLI list after the bridge finished looking.
    std::vector<raw_ptr<Client>> clients = clients_;
    for (Client* client : clients) {
      // One column's answer may close another.
      if (HasClient(client)) {
        client->OnBridgeMessage(*message);
      }
    }
    return;
  }
  Client* client = RouteFor(*id);
  if (!client) {
    return;
  }
  if (IsTerminal(type)) {
    routes_.erase(*id);
  }
  client->OnBridgeMessage(*message);
}

void ParallaxAssistantBridge::OnExited(int generation) {
  if (generation != generation_) {
    return;
  }
  // Closes the pipe on the write sequence, after any writes still queued.
  stdin_.Reset();
  state_ = State::kStopped;
  if (process_.IsValid()) {
    // Reap it off the UI thread (on the write sequence, so after the pipe
    // closed); with its pipe closed it exits right away.
    write_runner_->PostTask(FROM_HERE,
                            base::BindOnce(
                                [](base::Process process) {
                                  int code = 0;
                                  process.WaitForExitWithTimeout(
                                      base::Seconds(5), &code);
                                },
                                std::move(process_)));
    process_ = base::Process();
  }
  // Every running turn ends here; the next message starts a new bridge.
  std::map<std::string, raw_ptr<Client>> routes = std::move(routes_);
  routes_.clear();
  for (const auto& [id, client] : routes) {
    if (!HasClient(client)) {
      continue;
    }
    base::DictValue error;
    error.Set("type", "error");
    error.Set("id", id);
    error.Set("text", "The assistant bridge stopped. Send again to restart it.");
    client->OnBridgeMessage(error);
  }
}
