# Contributing to Groyp Surfer

Thanks for helping. Bug reports, fixes, features and documentation are all
welcome.

## Ground rules

- **The browser never contacts Google.** No Google sign-in, sync, Safe
  Browsing, metrics, crash reports, field trials, component updater, Google
  search defaults or Web Store. A change that adds any request the user didn't
  ask for must be cookieless, documented in [PRIVACY.md](PRIVACY.md), and
  justified in the pull request.
- Keep changes small and focused, and keep Chromium's style
  (https://chromium.googlesource.com/chromium/src/+/main/styleguide/styleguide.md).
- WebUI changes must pass Chromium's WebUI checks (lint, type checks).
- Security problems go through [SECURITY.md](SECURITY.md), not public issues.

## How the repository works

Chromium is not checked in. The repository holds only Groyp Surfer's changes;
the Chromium tree is a gitignored checkout under `build/src`, prepared by
ungoogled-chromium-macos. See [docs/BUILDING.md](docs/BUILDING.md) for setting
it up and building.

| Folder | What it holds |
|---|---|
| `patches/` | One patch per Chromium file Groyp Surfer changes, named after the path with `/` as `-` |
| `src/` | Files Groyp Surfer adds, at their Chromium paths |
| `files/` | Binary files (app icon, product logos) |
| `assistant/` | The assistant column, Notes and Site Map pages, and the Python CLI bridge, read at runtime |
| `icons/` | The app icon sources |
| `scripts/` | Build, patch and icon tools |

### Changing Chromium files

1. Before you edit a Chromium file (or add a new one), run
   `scripts/edit-start.sh <path>` from the repo root, for example
   `scripts/edit-start.sh chrome/browser/ui/toolbar/app_menu_model.cc`. It saves
   a clean copy of the file so a patch can be made later.
2. Edit the file under `build/src`.
3. Build and test (see docs/BUILDING.md).
4. Run `scripts/update-patches.sh`. It rewrites `patches/`, `src/` and `files/`
   from `build/src`; a file that no longer differs drops out.
5. Commit the changes in `patches/`, `src/` and `files/` together with any
   other changed files.

Don't edit files in `patches/` or `src/` by hand: they are generated, and
`update-patches.sh` will overwrite them.

Generated sources such as the Lucide icon file are made by
`scripts/gen-lucide.py` and `scripts/gen-settings-icons.py`; change the
script's icon list and regenerate rather than editing the output.

## Pull requests

- Describe what changed and why, and how you tested it (what you built, what
  you clicked, which sites).
- Note any new network request, new permission, or change to the assistant's
  tools or approvals.
- Screenshots help for UI changes.
- Check that no personal data, local paths, tokens or keys are in the diff.

## License

There is no CLA. By submitting a contribution you agree that it is licensed
under the project's [MIT license](LICENSE), the same license as the rest of
Groyp Surfer's own code. Changes to Chromium files stay under Chromium's BSD
license, as described in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md). Only
contribute work you have the right to license this way, and keep third-party
notices when you bring in outside code.

## Conduct

Be respectful. See [CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md).
