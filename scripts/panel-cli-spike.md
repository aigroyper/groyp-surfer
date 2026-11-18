# Assistant column CLI spike

Checked against the installed binaries on this Mac. The user's `~/.grok/config.toml` server named `parallax` was not rewritten. Its sha256 stayed `b740cf8ada68a377fa50c9dd97815279700e2aa110032ea8f606e14ce8caffff`.

`grok mcp list` under the column's private `GROK_HOME` showed only `parallax-panel`, launched as `/usr/bin/python3` plus `scripts/parallax-panel-mcp.py`.

## Grok 1.0.77

Grok has no per-invocation MCP flag. `GROK_CONFIG` cannot add an MCP server. The column process gets its own `GROK_HOME` (`~/Library/Application Support/Parallax/panel-cli/grok-home`). That directory's `config.toml` names only `parallax-panel`. `auth.json` is a symlink to `~/.grok/auth.json`, so the existing login is used. Sessions live in that home, which is what `--resume` reads.

```
grok -p <prompt> --verbatim --output-format streaming-json \
  --tools use_tool,search_tool --disable-web-search \
  --permission-mode bypassPermissions --always-approve --no-subagents \
  --cwd <panel cwd> [--resume <sessionId>]
```

Environment: `GROK_HOME=<panel grok-home>`.

`--permission-mode bypassPermissions` lets the MCP call leave the CLI. Parallax's sheet is the confirmation. Only `use_tool` and `search_tool` are available, which is how Grok reaches MCP servers. The startup `available_commands` event lists exactly those two. `--tools ""` and `--tools <unknown name>` both fall back to the full built-in set, shell and `write` included, so the list must name real tools. The bridge stops the turn if the manifest lists anything else. The allow-list replaced a deny-list that still left `workflow`, `monitor`, `image_gen` and similar tools.

A live turn called `use_tool` → `parallax-panel__list_tabs`. The wrapper's stamp file was written, and Parallax returned the open tab. `end.sessionId` was `01a1b97a-1fab-75c2-8162-309e5b760a6d`. A second turn with `--resume` and that id answered `1`, the count from the first turn.

`parallax-panel-mcp.py` asks the panel bridge to run each tool. The app performs it and the bridge returns the result. A via header is not a credential.

## Claude Code 2.1.319

```
claude -p <prompt> --verbose --output-format stream-json --include-partial-messages \
  --mcp-config <panel claude/mcp.json> --strict-mcp-config \
  --tools "" --allowedTools mcp__parallax-panel \
  --permission-mode dontAsk --permission-prompts none \
  --setting-sources "" --disable-slash-commands [--resume <session_id>]
```

`--verbose` is required: without it, `--output-format=stream-json` exits with "requires --verbose". `--strict-mcp-config` keeps the user's other MCP servers out. `--tools ""` removes every built-in tool. `dontAsk` denies anything that `mcp__parallax-panel` does not cover. `--setting-sources ""` and `--disable-slash-commands` drop the user's settings hooks, plugins and skills. The init event lists only the 21 `mcp__parallax-panel__*` tools, and a live turn called `status` with no permission denial. Under the old deny-list, the init event also listed Task, WebSearch, Skill, Workflow, Artifact, SendMessage and others. A separate `CLAUDE_CONFIG_DIR` was not used, because it reports "Not logged in": the OAuth credential is tied to the default config home. The process working directory is the panel cwd. Claude has no `--cwd` flag.

The mcp config's only server is `parallax-panel` → `parallax-panel-mcp.py`. A live start connected that server (`mcp_servers: parallax-panel connected`) and the wrapper stamp was written. The model turn did not run: Claude Code reported that the subscription can't be used because a payment is past due. There was no tool call and no second turn.

## Codex 0.169.1 and Cursor CLI 2026.11.13 (flags checked, no live turn yet)

Both were installed but not signed in, so no model turn ran. Checked against the binaries' `--help`, `codex features list`, and `cursor-agent mcp list`.

```
codex exec --json --skip-git-repo-check --sandbox read-only --cd <panel cwd> \
  -c approval_policy="never" [--model <id>] [-c model_reasoning_effort="<effort>"] \
  [resume <thread_id>] [--image=<jpg> …] -- <prompt>
```

Environment: `CODEX_HOME=<panel-cli/codex-home>` (config.toml names only `parallax-panel` and turns off shell_tool, apps, browser_use, computer_use, plugins, hooks and similar features; `auth.json` is a symlink to `~/.codex/auth.json`), `HOME=<panel-cli/home>`. `codex mcp list` there shows only `parallax-panel`. `unified_exec` stays on even with `features.unified_exec=false`, so the bridge stops a turn at any item other than a reply, reasoning, a plan, or a `parallax-panel` MCP call. Models and their efforts come from `models_cache.json`.

```
cursor-agent -p --output-format stream-json --stream-partial-output \
  --approve-mcps --trust --workspace <panel-cli/cursor-cwd> [--model <id>] [--resume <chatId>] <prompt>
```

With the real HOME, `cursor-agent mcp list` in the workspace showed the terminal server `parallax: ready` next to `parallax-panel`. With an empty HOME it showed only `parallax-panel`. Whether the Cursor sign-in survives an empty HOME is not checked yet, so the bridge keeps the real HOME, denies `Mcp(parallax:*)`, Shell, Read, Write and WebFetch in the workspace `.cursor/cli.json`, and stops a turn on any tool call that is not a `parallax-panel` MCP call. Still to do once signed in: a live turn with each, a resumed turn, Stop, and a check that the allow-list stops a shell call.
