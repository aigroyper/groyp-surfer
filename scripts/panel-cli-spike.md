# Assistant column CLI spike

Checked against the installed binaries on this Mac. The user's `~/.grok/config.toml` server named `parallax` was not rewritten. Its sha256 stayed `b740cf8ada68a377fa50c9dd97815279700e2aa110032ea8f606e14ce8caffff`.

`grok mcp list` under the column's private `GROK_HOME` showed only `parallax-panel`, launched as `/usr/bin/python3` plus `scripts/parallax-panel-mcp.py`.

## Grok 1.0.77

Grok has no per-invocation MCP flag. `GROK_CONFIG` cannot add an MCP server. The column process gets its own `GROK_HOME` (`~/Library/Application Support/Parallax/panel-cli/grok-home`). That directory's `config.toml` names only `parallax-panel`. `auth.json` is a symlink to `~/.grok/auth.json`, so the existing login is used. Sessions live in that home, which is what `--resume` reads.

```
grok -p <prompt> --verbatim --output-format streaming-json \
  --disallowed-tools run_terminal_cmd,run_terminal_command,write,search_replace,StrReplace,EditNotebook,Delete,read_file,hashline_read,grep,hashline_grep,list_dir,web_search,web_fetch,task,spawn_subagent,Agent \
  --permission-mode bypassPermissions --always-approve --no-subagents \
  --cwd <panel cwd> [--resume <sessionId>]
```

Environment: `GROK_HOME=<panel grok-home>`.

`--permission-mode bypassPermissions` lets the MCP call leave the CLI. Parallax's sheet is the confirmation. Built-in shell and file tools are removed, so the page text cannot make that process edit the disk.

A live turn called `use_tool` → `parallax-panel__list_tabs`. The wrapper's stamp file was written, and Parallax returned the open tab. `end.sessionId` was `01a1b97a-1fab-75c2-8162-309e5b760a6d`. A second turn with `--resume` and that id answered `1`, the count from the first turn.

The wrapper sets `PARALLAX_VIA=panel`. `parallax-mcp.py` sends `X-Parallax-Via: panel`. `AgentCaller.fromViaHeader` maps that to `.panel`. The running app was still the previous build, so this live call was not labeled `.panel` inside that process. The header is covered by `scripts/test_parallax_panel.py`.

## Claude Code 2.1.319

```
claude -p <prompt> --verbose --output-format stream-json --include-partial-messages \
  --mcp-config <panel claude/mcp.json> --strict-mcp-config \
  --disallowedTools Bash,PowerShell,Edit,Write,NotebookEdit,MultiEdit,Read,Glob,Grep \
  --permission-mode bypassPermissions [--resume <session_id>]
```

`--verbose` is required: without it, `--output-format=stream-json` exits with "requires --verbose". `--strict-mcp-config` keeps the user's other MCP servers out. The process working directory is the panel cwd. Claude has no `--cwd` flag.

The mcp config's only server is `parallax-panel` → `parallax-panel-mcp.py`. A live start connected that server (`mcp_servers: parallax-panel connected`) and the wrapper stamp was written. The model turn did not run: Claude Code reported that the subscription can't be used because a payment is past due. There was no tool call and no second turn.
