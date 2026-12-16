#!/bin/bash
# Build Groyp Surfer from this checkout and install it into /Applications.
#
#   scripts/install.sh               build, install, (re)launch, and set up the in-app updater hook
#   scripts/install.sh --hooks-only  rewrite the Application Scripts hooks and exit
#   scripts/install.sh --from-app P  used by Groyp Surfer ▸ Update from Source…: build, then wait for
#                                    process P (the running app) to quit before swapping the bundle
#
# The app is sandboxed, so it can't run xcodebuild itself. Instead this script installs a small
# hook in ~/Library/Application Scripts/<bundle id>/, the one place macOS lets a sandboxed app run
# user-installed scripts from (via NSUserUnixTask), outside the sandbox.
#
# The app at /Applications/Groyp Surfer.app is replaced only if it is this browser (same bundle id).
# Another app there, such as the Chromium build of Groyp Surfer, stops the install untouched.
#
# Signing: with Config/Signing.local.xcconfig (git-ignored; copy Config/Signing.local.example) the
# build is signed with your Apple Development certificate, so its identity stays the same from one
# build to the next and the keychain doesn't ask again after each update. Without it the build is
# signed ad hoc, as the project is set up.
set -euo pipefail

REPO="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="Groyp Surfer"
PROJECT="$REPO/GroypSurfer.xcodeproj"
SCHEME="GroypSurfer"
# Still "parallax": the sandbox container (tabs, history, settings…) and the hooks below belong to
# this id. It is set in the project's build settings; see the comment there.
BUNDLE_ID="local.personal.parallax"
DEST="/Applications/$APP_NAME.app"
# Where earlier versions were installed. After a good install these go to the Trash, but only if they
# are this browser (same bundle id).
OLD_APPS=("/Applications/Parallax WebKit.app" "/Applications/Parallax.app")
DERIVED="$REPO/build/dd"
BUILT="$DERIVED/Build/Products/Release/$APP_NAME.app"
STAGE="$REPO/build/staged/$APP_NAME.app"
HOOK_DIR="$HOME/Library/Application Scripts/$BUNDLE_ID"
HOOK="$HOOK_DIR/update-from-source"
STATUS_HOOK="$HOOK_DIR/source-status"
TUNNEL_HOOK="$HOOK_DIR/start-grok-tunnel"
PANEL_HOOK="$HOOK_DIR/start-panel-bridge"
LOG="$REPO/build/last-update.log"
SIGNING_FILE="$REPO/Config/Signing.local.xcconfig"

FROM_APP_PID=""
FINISH_PID=""
HOOKS_ONLY=0
if [[ "${1:-}" == "--hooks-only" ]]; then
    HOOKS_ONLY=1
elif [[ "${1:-}" == "--from-app" ]]; then
    FROM_APP_PID="${2:?missing pid}"
elif [[ "${1:-}" == "--finish-from-app" ]]; then
    # Internal: the detached second half of --from-app (see below).
    FINISH_PID="${2:?missing pid}"
fi

bundle_id_of() {
    /usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$1/Contents/Info.plist" 2>/dev/null || true
}

# Stops (exit 1) when DEST holds an app that isn't this browser. Nothing is changed.
check_dest() {
    [[ -e "$DEST" ]] || return 0
    local id
    id="$(bundle_id_of "$DEST")"
    if [[ "$id" != "$BUNDLE_ID" ]]; then
        echo "$DEST is a different app (bundle id: ${id:-unknown}), not this browser ($BUNDLE_ID)." >&2
        echo "Nothing was installed or changed. Rename or remove that app first (for example, rename it" >&2
        echo "to \"Groyp Surfer Chromium.app\" or move it to the Trash), then run this again." >&2
        exit 1
    fi
}

# Whether a copy of this browser is running, under any name or path (by bundle id).
app_running() {
    [[ -n "$(/usr/bin/lsappinfo find "bundleid=$BUNDLE_ID" 2>/dev/null)" ]]
}

move_to_trash() {
    if [[ -x /usr/bin/trash ]] && /usr/bin/trash "$1"; then return 0; fi
    local target="$HOME/.Trash/$(basename "$1")"
    if [[ -e "$target" ]]; then target="$HOME/.Trash/$(basename "$1" .app) $(date +%Y%m%d-%H%M%S).app"; fi
    mv "$1" "$target"
}

# The app under an earlier name goes to the Trash once the new one is installed, if it is this browser.
trash_old_apps() {
    local old id
    for old in "${OLD_APPS[@]}"; do
        [[ -e "$old" ]] || continue
        id="$(bundle_id_of "$old")"
        if [[ "$id" == "$BUNDLE_ID" ]]; then
            if move_to_trash "$old"; then echo "Moved $old to the Trash."; else echo "Couldn't move $old to the Trash." >&2; fi
        else
            echo "Left $old alone: its bundle id is ${id:-unknown}, not $BUNDLE_ID."
        fi
    done
}

swap_and_launch() {
    check_dest
    rm -rf "$DEST.new"
    /usr/bin/ditto "$STAGE" "$DEST.new"
    rm -rf "$DEST"
    mv "$DEST.new" "$DEST"
    # Right after the swap LaunchServices can refuse the launch (-600), so retry for a bit.
    for _ in 1 2 3 4 5 6 7 8 9 10; do /usr/bin/open "$DEST" && break; sleep 1; done
    trash_old_apps
}

if [[ -n "$FINISH_PID" ]]; then
    # The app quits itself once the --from-app run exits 0. Wait for that, then swap and relaunch.
    for _ in $(seq 1 300); do kill -0 "$FINISH_PID" 2>/dev/null || break; sleep 0.2; done
    swap_and_launch
    exit 0
fi

# Hooks run outside the sandbox. They start one helper and remember its pid.
# `stop` kills that pid and every child (a panel CLI). The helper also exits
# on its own when the Groyp Surfer process disappears. The old tunnel hook is
# stopped and removed. Groyp Surfer does not publish a public connector.
install_hook() {
    mkdir -p "$HOOK_DIR"
    cat >"$HOOK" <<EOF
#!/bin/bash
# Installed by $REPO/scripts/install.sh. Run by Groyp Surfer ▸ Update from Source…
exec "$REPO/scripts/install.sh" --from-app "\$1"
EOF
    chmod 755 "$HOOK"
    # Settings ▸ About runs this to compare the installed build with the source folder:
    # it prints the folder, then the build number a build would get now (see BUILD_NUMBER below).
    cat >"$STATUS_HOOK" <<EOF
#!/bin/bash
# Installed by $REPO/scripts/install.sh. Run by Groyp Surfer's About page.
cd "$REPO" || exit 1
count="\$(/usr/bin/git rev-list --count HEAD 2>/dev/null)" || exit 1
/usr/bin/git diff --quiet HEAD 2>/dev/null || count="\$count.1"
echo "$REPO"
echo "\$count"
EOF
    chmod 755 "$STATUS_HOOK"
    if [[ -x "$TUNNEL_HOOK" ]]; then
        "$TUNNEL_HOOK" stop || true
        rm -f "$TUNNEL_HOOK"
    fi
    write_service_hook "$PANEL_HOOK" "$REPO/build/panel.pid" \
        "\$HOME/Library/Containers/local.personal.parallax/Data/Library/Application Support/Parallax/restart-panel" \
        "$REPO/scripts/groyp-panel.py" "$REPO/build/panel.log"
}

write_service_hook() {
    local dest="$1" pidfile="$2" restart="$3" script="$4" log="$5"
    cat >"$dest" <<EOF
#!/bin/bash
# Installed by $REPO/scripts/install.sh. Groyp Surfer runs this outside the sandbox.
# The helper stays up while Groyp Surfer is open and is killed on quit.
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

# A setting from the local signing file: `NAME = value` (xcconfig syntax, `//` comments).
signing_setting() {
    sed -n -E "s|^[[:space:]]*$1[[:space:]]*=[[:space:]]*([^/]*[^/[:space:]])[[:space:]]*(//.*)?\$|\1|p" "$SIGNING_FILE" | tail -1
}

# Fills SIGN_ARGS with the identity and team from the local signing file, if there is one.
# A file that is there but unusable stops the install: falling back to ad hoc would bring back the
# keychain prompts without saying why.
SIGN_IDENTITY=""
SIGN_TEAM=""
SIGN_ARGS=()
load_signing() {
    [[ -f "$SIGNING_FILE" ]] || return 0
    SIGN_IDENTITY="$(signing_setting CODE_SIGN_IDENTITY)"
    SIGN_TEAM="$(signing_setting DEVELOPMENT_TEAM)"
    if [[ -z "$SIGN_IDENTITY" || -z "$SIGN_TEAM" || "$SIGN_IDENTITY" == *"<"* || "$SIGN_TEAM" == *"<"* \
          || "$SIGN_IDENTITY" == "-" ]]; then
        echo "$SIGNING_FILE needs CODE_SIGN_IDENTITY and DEVELOPMENT_TEAM (see Config/Signing.local.example)." >&2
        echo "Fix it, or delete it to install with ad-hoc signing." >&2
        exit 1
    fi
    if ! /usr/bin/security find-identity -v -p codesigning | grep -iFq -- "$SIGN_IDENTITY"; then
        echo "The signing identity in $SIGNING_FILE isn't a valid code-signing identity in your keychain" >&2
        echo "(expired, revoked or not installed). Check: security find-identity -v -p codesigning" >&2
        echo "Fix it, or delete the file to install with ad-hoc signing." >&2
        exit 1
    fi
    SIGN_ARGS=(CODE_SIGN_IDENTITY="$SIGN_IDENTITY" DEVELOPMENT_TEAM="$SIGN_TEAM" CODE_SIGN_STYLE=Manual)
}

# The team id a piece of code is signed with ("not set" when ad hoc).
team_of() {
    /usr/bin/codesign -dv "$1" 2>&1 | sed -n 's/^TeamIdentifier=//p'
}

# Stops (exit 1) unless the staged app's signature is valid and, when a certificate was used, the app
# and its Tor helpers carry the team and a designated requirement that isn't tied to this one build.
verify_stage() {
    local out req exe
    if ! out="$(/usr/bin/codesign --verify --deep --strict "$STAGE" 2>&1)"; then
        echo "The built app's signature doesn't verify; not installing it:" >&2
        echo "$out" >&2
        exit 1
    fi
    [[ -n "$SIGN_IDENTITY" ]] || return 0
    # An ad-hoc requirement is only `cdhash H"…"`, which no later build can meet. A certificate's
    # names the bundle id and the certificate, which every build signed with it meets.
    req="$(/usr/bin/codesign -d -r- "$STAGE" 2>&1 | sed -n -E 's/^(# )?designated => //p')"
    if [[ -z "$req" || "$req" == cdhash* || "$req" != *"anchor apple generic"* || "$req" != *"certificate leaf"* ]]; then
        echo "The built app's designated requirement isn't tied to your certificate; not installing it." >&2
        echo "Requirement: ${req:-none}" >&2
        exit 1
    fi
    local team
    team="$(team_of "$STAGE")"
    if [[ "$team" != "$SIGN_TEAM" ]]; then
        echo "The built app is signed with team ${team:-none}, but $SIGNING_FILE says $SIGN_TEAM; not installing it." >&2
        echo "DEVELOPMENT_TEAM is the certificate's OU (Organizational Unit); see Config/Signing.local.example." >&2
        exit 1
    fi
    for exe in "$STAGE/Contents/Resources/GroypSurferTor/tor" \
               "$STAGE/Contents/Resources/GroypSurferTor/libevent-2.1.7.dylib" \
               "$STAGE/Contents/Resources/GroypSurferTor/pluggable_transports/lyrebird" \
               "$STAGE/Contents/Resources/GroypSurferTor/pluggable_transports/conjure-client"; do
        [[ -e "$exe" ]] || continue
        if [[ "$(team_of "$exe")" != "$SIGN_TEAM" ]]; then
            echo "$(basename "$exe") in the built app isn't signed with team $SIGN_TEAM; not installing it." >&2
            exit 1
        fi
    done
}

# Before building: never overwrite another app that happens to be called Groyp Surfer.
check_dest
load_signing

mkdir -p "$REPO/build"
cd "$REPO"

# Build number = commit count, so About Groyp Surfer shows which build you're on.
BUILD_NUMBER="$(git rev-list --count HEAD 2>/dev/null || echo 1)"
if ! git diff --quiet HEAD 2>/dev/null; then BUILD_NUMBER="$BUILD_NUMBER.1"; fi  # uncommitted changes

if [[ -n "$SIGN_IDENTITY" ]]; then
    echo "Building $APP_NAME (build ${BUILD_NUMBER}), signed with your certificate from Config/Signing.local.xcconfig…"
else
    echo "Building $APP_NAME (build ${BUILD_NUMBER}), signed ad hoc…"
fi
# `${SIGN_ARGS[@]+…}`: an empty array is fine under `set -u` on macOS's bash 3.2 too.
build_app() {
    /usr/bin/xcodebuild -project "$PROJECT" -scheme "$SCHEME" -configuration Release \
        -derivedDataPath "$DERIVED" CURRENT_PROJECT_VERSION="$BUILD_NUMBER" ${SIGN_ARGS[@]+"${SIGN_ARGS[@]}"} \
        build
}

# For Settings ▸ About: a "STEP …" line on stdout for each Swift file compiled, then linking and
# signing. Every line still goes to the log.
report_steps() {
    local line name
    while IFS= read -r line; do
        printf '%s\n' "$line" >>"$LOG"
        case "$line" in
            SwiftCompile\ *.swift*|CompileSwift\ *.swift*)
                name="${line%%.swift*}"; name="${name##*/}"; name="${name##* }"
                echo "STEP Compiling $name.swift" ;;
            Ld\ *) echo "STEP Linking" ;;
            CodeSign\ *) echo "STEP Signing" ;;
        esac
    done
}

: >"$LOG"
built=1
if [[ -n "$FROM_APP_PID" ]]; then
    build_app 2>&1 | report_steps || built=0
else
    build_app >"$LOG" 2>&1 || built=0
fi
if [[ "$built" != 1 ]]; then
    echo "Build failed. Last lines of $LOG:" >&2
    grep -E "error:|BUILD FAILED" "$LOG" | tail -20 >&2 || tail -20 "$LOG" >&2
    exit 1
fi
echo "Build succeeded."

# Stage a copy so a later build can't change the bundle mid-install.
rm -rf "$STAGE"; mkdir -p "$(dirname "$STAGE")"
/usr/bin/ditto "$BUILT" "$STAGE"
if [[ "$(bundle_id_of "$STAGE")" != "$BUNDLE_ID" ]]; then
    echo "The build's bundle id isn't $BUNDLE_ID; not installing it." >&2
    exit 1
fi
verify_stage

install_hook

if [[ -n "$FROM_APP_PID" ]]; then
    # The app quits itself once this script exits 0. The swap happens in a detached process.
    /usr/bin/nohup "$REPO/scripts/install.sh" --finish-from-app "$FROM_APP_PID" </dev/null >>"$LOG" 2>&1 &
    disown
    exit 0
fi

# Run from a terminal: quit the running copy politely (so the session is saved), then swap.
# By bundle id, so the Chromium Groyp Surfer (a different app with the same name) is never quit.
if app_running; then
    echo "Quitting running ${APP_NAME}…"
    /usr/bin/osascript -e "tell application id \"$BUNDLE_ID\" to quit" || true
    for _ in $(seq 1 50); do app_running || break; sleep 0.2; done
fi
swap_and_launch
echo "Installed $DEST (build $BUILD_NUMBER) and relaunched it."
echo "From now on you can use Groyp Surfer ▸ Update from Source… inside the app."
