# Building Groyp Surfer

Groyp Surfer is a patched build of ungoogled-chromium. Chromium itself is not
in this repository. A script downloads it, ungoogled-chromium's patches are
applied, then Groyp Surfer's patches go on top.

The first build needs about 18 GB for the source download and roughly 80 GB
free for the compile. On an Apple Silicon laptop the first compile takes
many hours. Later builds, after you change something, are incremental.

Only Apple Silicon is supported.

## Prerequisites

Install the Xcode Command Line Tools (`xcode-select --install`) and
[Homebrew](https://brew.sh), then:

```bash
brew install python@3.13 ninja coreutils readline node esbuild typescript go
brew unlink binutils || true
python3 -m pip install PySocks httplib2
xcodebuild -downloadComponent MetalToolchain
```

Chromium 157's bundled linker cannot read the `arm64e.x1` targets in the
Xcode 27 SDK (the link fails with "unknown target"). You need a macOS SDK
15 or newer that does not use those targets, such as the Command Line Tools
for Xcode 26.x from https://developer.apple.com/download/all/ . That install
puts the SDK at `/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk`.
`scripts/lib.sh` picks the newest usable SDK, or you can set `PARALLAX_SDK`
to a specific SDK folder in the environment or in `build/local.conf`.

Open the Xcode app once before the first build so its license is accepted.

## Get the source

```bash
git clone --recurse-submodules https://github.com/aigroyper/groyp-surfer.git
cd groyp-surfer
scripts/prepare.sh
```

`prepare.sh` links `chromium/build` at this repo's `build/` directory (that
folder is gitignored) and applies `chromium.patch`. The patch turns off
expensive DCHECKs. Without it, a non-official build aborts the renderer on
some pages, including grok.com.

## First build

From the repository root, pick the SDK and compile. `MACOS_AD_HOC_SIGNING=1`
lets ungoogled-chromium's own packaging step finish without an Apple
Developer ID. That intermediate disk image is an unbranded Chromium build.
Groyp Surfer's own disk image is made later by `scripts/release.sh`.

```bash
sdk="$(. scripts/lib.sh && find_sdk)"
cd chromium
MACOS_AD_HOC_SIGNING=1 ./build.sh -s "$sdk" arm64
cd ..
scripts/apply-patches.sh
scripts/build.sh
```

`apply-patches.sh` refuses to run when `build/src` has edits that are not
saved in `patches/`, `src/` or `files/`. Save those with
`scripts/update-patches.sh` first, or pass `--force` to throw them away.

If the link step runs out of memory, apply the optional low-memory patch
and start the compile again:

```bash
git -C chromium apply ../chromium.low-memory.patch
```

That patch turns off official-build ThinLTO and caps the compile at 4 jobs.
Use it to get a browser running. A downloadable release should be an
official build, made on a machine that can link one, without this patch.

If the download fails, delete `build/downloads_cache` and run `./build.sh`
again. If preparation of the Chromium tree fails, delete `build/src` and
run `./build.sh` again. If the compile itself fails after the patches have
been applied, fix the error and run `scripts/resume.sh` or `scripts/build.sh`
instead of `./build.sh`, which would download and patch from scratch.

## Run it, and make a release disk image

Install into `/Applications` (quit Groyp Surfer first):

```bash
scripts/install.sh
```

`install.sh` signs with an Apple Development certificate when one is in the
keychain, so your local rebuilds keep using the same Keychain item. A
public download must not be signed that way.

Package the ad-hoc signed disk image:

```bash
scripts/release.sh
```

The `.dmg` and its SHA-256 are written under `build/release/`, which is
gitignored. The signature is ad-hoc. Gatekeeper will warn on first open.
See the README for what to tell people to do.

## Settings that stay off the repository

`build/local.conf` is a bash file sourced by the scripts. It is gitignored
with the rest of `build/`. Useful variables:

| Variable | What it does |
|---|---|
| `PARALLAX_SDK` | macOS SDK directory |
| `PARALLAX_JOBS` | compile jobs (default is about one per 2 GB of RAM) |
| `PARALLAX_SIGN_IDENTITY` | codesign identity for `install.sh` only |
| `PARALLAX_GN_ARGS` | extra gn args, if you add them yourself |

## Day to day

Edit Chromium files under `build/src`, not under `patches/` or `src/`.
Before the first edit to a file, run `scripts/edit-start.sh <path>` so a
clean copy is kept. When the change is ready, `scripts/update-patches.sh`
rewrites `patches/`, `src/` and `files/` from the build tree. Commit those.

`scripts/build.sh` is the incremental compile. It prints errors and writes
the full log to `build/rebuild.log`.
