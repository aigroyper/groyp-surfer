#!/bin/bash
# Incremental build; prints only errors and the last line.
# ninja's full output goes to build/rebuild.log (About > Update from Source
# reads its progress from there).
. "$(dirname "$0")/lib.sh"
setup_env || exit 1
cd "$src" || exit 1
log="$build/rebuild.log"
ninja -C out/Default -j"$(default_jobs)" -k 0 chrome > "$log" 2>&1
status=$?
grep -E "error:|^FAILED" -A3 "$log" | grep -v "llvm-build/Release" | grep -v "^--$" | head -60
tail -1 "$log"
echo "exit $status"
exit $status
