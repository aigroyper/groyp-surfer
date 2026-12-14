#!/bin/bash
# Shim for Parallax builds made before the repo layout change: their
# Update from Source runs <source_dir>/parallax/update-from-source.sh.
# New builds call scripts/update-from-source.sh directly.
exec "$(dirname "$0")/../scripts/update-from-source.sh" "$@"
