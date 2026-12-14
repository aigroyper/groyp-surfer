// Copyright 2026 The Parallax Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef CHROME_BROWSER_PARALLAX_TOR_TOR_LAUNCHER_H_
#define CHROME_BROWSER_PARALLAX_TOR_TOR_LAUNCHER_H_

#include <string>

#include "base/files/file_path.h"
#include "base/functional/callback.h"
#include "base/memory/weak_ptr.h"
#include "base/no_destructor.h"
#include "base/observer_list.h"
#include "base/observer_list_types.h"
#include "base/process/process.h"

class PrefRegistrySimple;

namespace parallax::tor {

// Local State prefs (Settings > Privacy > Private windows with Tor).
inline constexpr char kEnabledPref[] = "parallax.tor.enabled";
inline constexpr char kOnionRedirectPref[] = "parallax.tor.onion_redirect";
// "none", "obfs4", "snowflake", "meek" or "custom".
inline constexpr char kBridgesPref[] = "parallax.tor.bridges";
// Bridge lines for "custom", one per line, as BridgeDB gives them.
inline constexpr char kCustomBridgesPref[] = "parallax.tor.custom_bridges";

void RegisterLocalStatePrefs(PrefRegistrySimple* registry);

// Runs the Tor that ships inside Parallax.app (Contents/Resources/ParallaxTor,
// from the Tor Project's expert bundle) for Private windows with Tor, as
// Brave does. One tor process for the whole browser, started on first use,
// with its own data folder and a SOCKS port it picks itself. It ends when
// Parallax quits (tor watches Parallax's process).
struct Launched;

class TorLauncher {
 public:
  enum class State { kStopped, kStarting, kReady, kFailed };

  class Observer : public base::CheckedObserver {
   public:
    virtual void OnTorStateChanged() = 0;
  };

  static TorLauncher* Get();

  TorLauncher(const TorLauncher&) = delete;
  TorLauncher& operator=(const TorLauncher&) = delete;

  // Starts tor if it isn't running.
  void Start();
  // Stops tor (for example after a bridge change) and starts it again.
  void Restart();

  State state() const { return state_; }
  // 0-100, from tor's "Bootstrapped NN%" lines.
  int progress() const { return progress_; }
  // The last thing tor said about its progress, or why it failed.
  const std::string& status() const { return status_; }
  // The SOCKS port once tor opened it, else 0.
  int socks_port() const { return socks_port_; }

  // Whether this copy of Parallax has Tor in it (checked off the main
  // thread shortly after first use; true until then).
  static bool IsAvailable();

  void AddObserver(Observer* observer);
  void RemoveObserver(Observer* observer);

 private:
  friend class base::NoDestructor<TorLauncher>;
  TorLauncher();
  ~TorLauncher();

  void OnLaunched(int generation, Launched launched);
  void OnLine(int generation, std::string line);
  void OnExited(int generation);
  void SetState(State state, std::string status);

  base::Process process_;
  // Bumped on every start, so lines from an old tor are ignored.
  int generation_ = 0;
  State state_ = State::kStopped;
  bool available_ = true;
  int progress_ = 0;
  int socks_port_ = 0;
  std::string status_;
  base::ObserverList<Observer> observers_;
  base::WeakPtrFactory<TorLauncher> weak_factory_{this};
};

}  // namespace parallax::tor

#endif  // CHROME_BROWSER_PARALLAX_TOR_TOR_LAUNCHER_H_
