#!/bin/bash
# Build Parallax from this checkout and install it into /Applications.
#
#   scripts/install.sh               build, install, (re)launch, and set up the in-app updater hook
#   scripts/install.sh --hooks-only  rewrite the Application Scripts hooks and exit
#   scripts/install.sh --from-app P  used by Parallax ▸ Update from Source…: build, then wait for
#                                    process P (the running app) to quit before swapping the bundle
#
# The app is sandboxed, so it can't run xcodebuild itself. Instead this script installs a small
# hook in ~/Library/Application Scripts/<bundle id>/, the one place macOS lets a sandboxed app run
# user-installed scripts from (via NSUserUnixTask), outside the sandbox.
set -euo pipefail

REPO="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="Parallax"
BUNDLE_ID="local.personal.parallax"
DEST="/Applications/$APP_NAME.app"
DERIVED="$REPO/build/dd"
BUILT="$DERIVED/Build/Products/Release/$APP_NAME.app"
HOOK_DIR="$HOME/Library/Application Scripts/$BUNDLE_ID"
HOOK="$HOOK_DIR/update-from-source"
TUNNEL_HOOK="$HOOK_DIR/start-grok-tunnel"
PANEL_HOOK="$HOOK_DIR/start-panel-bridge"
LOG="$REPO/build/last-update.log"

FROM_APP_PID=""
HOOKS_ONLY=0
if [[ "${1:-}" == "--hooks-only" ]]; then
    HOOKS_ONLY=1
elif [[ "${1:-}" == "--from-app" ]]; then
    FROM_APP_PID="${2:?missing pid}"
fi

# Hooks run outside the sandbox. They start one helper and remember its pid.
# `stop` kills that pid and every child (a panel CLI). The helper also exits
# on its own when the Parallax process disappears. The old tunnel hook is
# stopped and removed. Parallax does not publish a public connector.
install_hook() {
    mkdir -p "$HOOK_DIR"
    cat >"$HOOK" <<EOF
#!/bin/bash
# Installed by $REPO/scripts/install.sh. Run by Parallax ▸ Update from Source…
exec "$REPO/scripts/install.sh" --from-app "\$1"
EOF
    chmod 755 "$HOOK"
    if [[ -x "$TUNNEL_HOOK" ]]; then
        "$TUNNEL_HOOK" stop || true
        rm -f "$TUNNEL_HOOK"
    fi
    write_service_hook "$PANEL_HOOK" "$REPO/build/panel.pid" \
        "\$HOME/Library/Containers/local.personal.parallax/Data/Library/Application Support/Parallax/restart-panel" \
        "$REPO/scripts/parallax-panel.py" "$REPO/build/panel.log"
}

write_service_hook() {
    local dest="$1" pidfile="$2" restart="$3" script="$4" log="$5"
    cat >"$dest" <<EOF
#!/bin/bash
# Installed by $REPO/scripts/install.sh. Parallax runs this outside the sandbox.
# The helper stays up while Parallax is open and is killed on quit.
PIDFILE="$pidfile"
RESTART="$restart"
SCRIPT="$script"
LOG="$log"
LOCKDIR="\${PIDFILE}.lock"

collect() {
  local pid="\$1" child kids
  kids="\$(pgrep -P "\$pid" 2>/dev/null || true)"
  for child in \$kids; do
    collect "\$child"
  done
  echo "\$pid"
}

stop_pid() {
  local pid="\$1" list p
  [[ -n "\$pid" ]] || return 0
  list="\$(collect "\$pid")"
  for p in \$list; do kill -15 "\$p" 2>/dev/null || true; done
  sleep 0.3
  for p in \$list; do
    if kill -0 "\$p" 2>/dev/null; then kill -9 "\$p" 2>/dev/null || true; fi
  done
}

stop_workers() {
  if [[ -f "\$PIDFILE" ]]; then
    local pid
    pid="\$(cat "\$PIDFILE" 2>/dev/null || true)"
    rm -f "\$PIDFILE"
    if [[ -n "\$pid" ]] && kill -0 "\$pid" 2>/dev/null; then
      stop_pid "\$pid"
    fi
  fi
  rmdir "\$LOCKDIR" 2>/dev/null || true
}

if [[ "\${1:-}" == "stop" ]]; then
  stop_workers
  exit 0
fi

if [[ -f "\$RESTART" ]]; then
  rm -f "\$RESTART"
  stop_workers
fi

if [[ -f "\$PIDFILE" ]] && kill -0 "\$(cat "\$PIDFILE" 2>/dev/null)" 2>/dev/null; then
  exit 0
fi

if ! mkdir "\$LOCKDIR" 2>/dev/null; then
  for _ in 1 2 3 4 5 6 7 8 9 10; do
    if [[ -f "\$PIDFILE" ]] && kill -0 "\$(cat "\$PIDFILE" 2>/dev/null)" 2>/dev/null; then
      exit 0
    fi
    sleep 0.1
  done
  rmdir "\$LOCKDIR" 2>/dev/null || true
  mkdir "\$LOCKDIR" 2>/dev/null || exit 0
fi

mkdir -p "$REPO/build"
/usr/bin/nohup /usr/bin/python3 "\$SCRIPT" >>"\$LOG" 2>&1 &
echo \$! >"\$PIDFILE"
rmdir "\$LOCKDIR" 2>/dev/null || true
exit 0
EOF
    chmod 755 "$dest"
}

install_hook
if [[ "$HOOKS_ONLY" == 1 ]]; then
    echo "Hooks installed in $HOOK_DIR"
    exit 0
fi

mkdir -p "$REPO/build"
cd "$REPO"

# Build number = commit count, so About Parallax shows which build you're on.
BUILD_NUMBER="$(git rev-list --count HEAD 2>/dev/null || echo 1)"
if ! git diff --quiet HEAD 2>/dev/null; then BUILD_NUMBER="$BUILD_NUMBER.1"; fi  # uncommitted changes

echo "Building $APP_NAME (build ${BUILD_NUMBER})…"
if ! /usr/bin/xcodebuild -project "$APP_NAME.xcodeproj" -scheme "$APP_NAME" -configuration Release \
        -derivedDataPath "$DERIVED" CURRENT_PROJECT_VERSION="$BUILD_NUMBER" build >"$LOG" 2>&1; then
    echo "Build failed. Last lines of $LOG:" >&2
    grep -E "error:|BUILD FAILED" "$LOG" | tail -20 >&2 || tail -20 "$LOG" >&2
    exit 1
fi
echo "Build succeeded."

# Stage a copy so a later build can't change the bundle mid-install.
STAGE="$REPO/build/staged/$APP_NAME.app"
rm -rf "$STAGE"; mkdir -p "$(dirname "$STAGE")"
/usr/bin/ditto "$BUILT" "$STAGE"

swap_and_launch() {
    rm -rf "$DEST.new"
    /usr/bin/ditto "$STAGE" "$DEST.new"
    rm -rf "$DEST"
    mv "$DEST.new" "$DEST"
    /usr/bin/open "$DEST"
}

install_hook

if [[ -n "$FROM_APP_PID" ]]; then
    # The app quits itself once this script exits 0. Wait for that in a detached process,
    # then swap the bundle and relaunch.
    export DEST STAGE FROM_APP_PID
    /usr/bin/nohup /bin/bash -c '
        for _ in $(seq 1 300); do kill -0 "$FROM_APP_PID" 2>/dev/null || break; sleep 0.2; done
        rm -rf "$DEST.new" && /usr/bin/ditto "$STAGE" "$DEST.new" && rm -rf "$DEST" && mv "$DEST.new" "$DEST"
        # Right after the swap LaunchServices can refuse the launch (-600), so retry for a bit.
        for _ in 1 2 3 4 5 6 7 8 9 10; do /usr/bin/open "$DEST" && break; sleep 1; done
    ' </dev/null >>"$LOG" 2>&1 &
    disown
    exit 0
fi

# Run from a terminal: quit the running copy politely (so the session is saved), then swap.
if pgrep -x "$APP_NAME" >/dev/null; then
    echo "Quitting running ${APP_NAME}…"
    /usr/bin/osascript -e "tell application id \"$BUNDLE_ID\" to quit" || true
    for _ in $(seq 1 50); do pgrep -x "$APP_NAME" >/dev/null || break; sleep 0.2; done
fi
swap_and_launch
echo "Installed $DEST (build $BUILD_NUMBER) and relaunched it."
echo "From now on you can use Parallax ▸ Update from Source… inside the app."
