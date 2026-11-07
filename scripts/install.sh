#!/bin/bash
# Build Parallax from this checkout and install it into /Applications.
#
#   scripts/install.sh               build, install, (re)launch, and set up the in-app updater hook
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
LOG="$REPO/build/last-update.log"

FROM_APP_PID=""
if [[ "${1:-}" == "--from-app" ]]; then FROM_APP_PID="${2:?missing pid}"; fi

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

install_hook() {
    mkdir -p "$HOOK_DIR"
    cat >"$HOOK" <<EOF
#!/bin/bash
# Installed by $REPO/scripts/install.sh. Run by Parallax ▸ Update from Source…
exec "$REPO/scripts/install.sh" --from-app "\$1"
EOF
    chmod 755 "$HOOK"
    cat >"$TUNNEL_HOOK" <<EOF
#!/bin/bash
# Installed by $REPO/scripts/install.sh. Parallax runs this outside the sandbox.
PIDFILE="$REPO/build/tunnel.pid"
RESTART="\$HOME/Library/Containers/local.personal.parallax/Data/Library/Application Support/Parallax/restart-tunnel"
if [[ -f "\$RESTART" ]]; then
  rm -f "\$RESTART"
  if [[ -f "\$PIDFILE" ]]; then kill "\$(cat "\$PIDFILE")" 2>/dev/null || true; rm -f "\$PIDFILE"; sleep 0.3; fi
fi
if [[ -f "\$PIDFILE" ]] && kill -0 "\$(cat "\$PIDFILE")" 2>/dev/null; then exit 0; fi
mkdir -p "$REPO/build"
/usr/bin/nohup /usr/bin/python3 "$REPO/scripts/parallax-tunnel.py" >>"$REPO/build/tunnel.log" 2>&1 &
echo \$! >"\$PIDFILE"
exit 0
EOF
    chmod 755 "$TUNNEL_HOOK"
}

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
        /usr/bin/open "$DEST"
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
