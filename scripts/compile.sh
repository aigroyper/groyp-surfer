#!/bin/bash
# Compile and package only; setup steps are already done (Parallax helper).
set -eux
# ungoogled's own scripts live in the submodule and reach the build through
# its build -> ../build link.
. "$(dirname "$0")/lib.sh"
setup_env || exit 1
_root_dir="$ungoogled"
_src_dir="$src"
cd "$_src_dir"
ninja -C out/Default -j"$(default_jobs)" chrome
CHROMIUM_SRC_DIR="$_src_dir" "$_root_dir/sign_and_package_app.sh"
