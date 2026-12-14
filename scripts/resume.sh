#!/bin/bash
set -eux
# Resume build.sh after patches are applied (Parallax helper).
# ungoogled's own scripts live in the submodule and reach the build through
# its build -> ../build link.
. "$(dirname "$0")/lib.sh"
setup_env || exit 1
_root_dir="$ungoogled"
_src_dir="$src"
_arch=${1:-arm64}
# Xcode 27's SDK uses an arm64e.x1 target that Chromium's bundled linker can't read.
_sdk_path="$SDKROOT"
args="$_src_dir/out/Default/args.gn"
sed -i '' '/^mac_sdk_path/d' "$args"
mkdir -p "$_src_dir/out/Default/sdk"
ln -sfn "$_sdk_path" "$_src_dir/out/Default/sdk/selected_macos_sdk"
echo 'mac_sdk_path = "//out/Default/sdk/selected_macos_sdk"' >> "$args"
"$_root_dir/retrieve_and_unpack_resource.py" -p $_arch

cd "$_src_dir"

# Fix ESBuild
_esbuild_version="$(/opt/homebrew/bin/esbuild --version)"
_esbuild_module="$build/esbuild-node/node_modules/esbuild"
if [[ ! -f "$_esbuild_module/package.json" ]] || \
    [[ "$(node -p 'require(process.argv[1]).version' "$_esbuild_module/package.json")" != "$_esbuild_version" ]]; then
  npm install --prefix "$build/esbuild-node" --no-save --package-lock=false --no-bin-links --ignore-scripts --omit=optional --no-audit --no-fund "esbuild@$_esbuild_version"
fi
rm -rf third_party/devtools-frontend/src/node_modules/esbuild
ln -s "$_esbuild_module" third_party/devtools-frontend/src/node_modules/esbuild

./tools/gn/bootstrap/bootstrap.py -o out/Default/gn --skip-generate-buildfiles
./tools/rust/build_bindgen.py --skip-test
"$_root_dir/build_crubit.sh"

./out/Default/gn gen out/Default --fail-on-unused-args

ninja -C out/Default -j"$(default_jobs)" chrome

CHROMIUM_SRC_DIR="$_src_dir" "$_root_dir/sign_and_package_app.sh"
