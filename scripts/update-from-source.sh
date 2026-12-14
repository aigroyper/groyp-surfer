#!/bin/bash
# About Groyp Surfer > Update from Source.
# Builds Parallax from this folder while it keeps running. On success, waits
# for the running Parallax (pid $1) to quit, installs the new build into
# /Applications and reopens it. Errors go to stderr for Settings to show.
set -u
. "$(dirname "$0")/lib.sh"
root="$repo"
pid="${1:-}"
log="$build/update.log"
export PATH=/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin
label=com.parallax.update-build
domain="gui/$(id -u)"
if launchctl print "$domain/$label" > /dev/null 2>&1; then
  echo "An update is already building. Wait for it to finish." >&2
  exit 1
fi
: > "$log"
# Settings reads the newest `[done/total]` line from rebuild.log (ninja's
# log, not update.log) for the progress bar. Drop the previous build first.
: > "$build/rebuild.log"
# Parallax runs with LSFileQuarantineEnabled, so every file a child process
# writes gets com.apple.quarantine, and Gatekeeper then refuses to run the
# tools ninja builds and executes (v8_context_snapshot_generator, ...).
# Run the build as a launchd job instead: it starts outside Parallax's
# quarantine context. Also clear flags left by earlier quarantined builds.
status_file="$build/update-build.status"
plist="$build/update-build.plist"
rm -f "$status_file"
cat > "$plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>$label</string>
  <key>ProgramArguments</key><array>
    <string>/bin/bash</string><string>-c</string>
    <string>find "\$0/out" -xattrname com.apple.quarantine -exec xattr -d com.apple.quarantine {} + 2>/dev/null; "\$1" >> "\$2" 2>&amp;1; echo \$? > "\$3"</string>
    <string>$src</string><string>$root/scripts/build.sh</string><string>$log</string><string>$status_file</string>
  </array>
  <key>EnvironmentVariables</key><dict><key>PATH</key><string>$PATH</string></dict>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><false/>
  <key>ProcessType</key><string>Interactive</string>
</dict></plist>
EOF
# This plist is written by Parallax too, so it is quarantined, and launchd
# refuses to load a quarantined plist ("Bootstrap failed: 5").
xattr -d com.apple.quarantine "$plist" 2> /dev/null
if ! launchctl bootstrap "$domain" "$plist" 2>> "$log"; then
  echo "Could not start the build job. Full log: $log" >&2
  exit 1
fi
while [[ ! -s "$status_file" ]]; do sleep 5; done
launchctl bootout "$domain/$label" > /dev/null 2>&1
rm -f "$plist"
if [[ "$(cat "$status_file")" != 0 ]] || ! tail -1 "$log" | grep -q "exit 0"; then
  grep -E "error|FAILED" "$log" | head -8 >&2
  echo "Build failed. Full log: $log" >&2
  exit 1
fi
# Install after Groyp Surfer quits, outside this process so Settings gets its answer.
nohup /bin/bash -c '
  pid="$1"; root="$2"; log="$3"
  if [[ -n "$pid" ]]; then
    for i in $(seq 1 120); do kill -0 "$pid" 2>/dev/null || break; sleep 0.5; done
  fi
  for i in $(seq 1 40); do
    pgrep -f "/Applications/Groyp Surfer.app/Contents/MacOS/Groyp Surfer" >/dev/null ||
      pgrep -f "/Applications/Parallax.app/Contents/MacOS/Parallax" >/dev/null || break
    sleep 0.5
  done
  if "$root/scripts/install.sh" >> "$log" 2>&1; then
    open -a "/Applications/Groyp Surfer.app"
  else
    osascript -e "display notification \"Install failed. See $log\" with title \"Groyp Surfer update\""
  fi
' _ "$pid" "$root" "$log" > /dev/null 2>&1 &
echo "ok"
