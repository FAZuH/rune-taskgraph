<div align="center">

# Task Graph

**See what the agent is doing: the live subagent hierarchy of the session on screen, as a tree or a card graph.**

[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
[![Release](https://img.shields.io/github/v/release/anak1n-twelf/rune-taskgraph?label=release)](https://github.com/anak1n-twelf/rune-taskgraph/releases/latest)
[![OpenCode Rune](https://img.shields.io/badge/OpenCode%20Rune-1.13%2B-6f42c1)](https://github.com/anomalyco/opencode-rune)
[![Platform](https://img.shields.io/badge/platform-Windows-2ea44f)](taskgraph/README.md#compatibility)

[Feature tour](#feature-tour) · [Install](#install) · [Install with an agent](#install-with-an-agent) · [Updating](#updating) · [Repository](#repository-layout) · [Docs](#project-docs) · [Español](taskgraph/README.es.md)

</div>

A session that spawns subagents becomes a tree you cannot see: the main agent hands work to two or three others, they
hand it on, and the transcript only shows the calls. Task graph draws that tree, live, from the session the tab is
already showing.

It is a view, not a second runtime: no task queue, no extra agent, no database. The graph is built from the messages and
tool calls the OpenCode server already has, so what you see is what happened.

- **Live.** Nodes appear when a subagent starts, change state while it works and settle when it ends.
- **Two readings.** A tree for the shape of the work; a card graph for the content of each task.
- **Nothing to configure.** It follows the session in front of you, including a second window with its own session.

## Feature tour

<img src="taskgraph/docs/images/panel.png" alt="The Tasks panel, with the graph of one session" width="470" align="right">

### The hierarchy, live

The panel lists the main session and every subagent under it, with the model that ran each one, the task it was given
and the time it has taken. Parent and child are read from the session data, not guessed from names.

### Two views, one state

**Tree** is for reading who delegates to whom; **cards** show each task with its model, its prompt preview and its
state. Switching view keeps the selection, the scroll position and the fold state. The default view is a setting.

### States that come from the session

A node is **running** while its messages are still arriving, **waiting** while it holds a tool call, **done** when the
last message is a final answer and **failed** when the turn ended with an error. Nothing is inferred from the text of a
task. Each node also shows its token usage and elapsed time, so a stuck subagent is visible at a glance.

### Follows the session, and the window

The plugin reads the routed session, so a second window shows its own graph. **Follow new tasks** keeps the newest node
in view; **Fold completed** collapses finished branches so a long run stays readable. On a narrow window it does not open
by itself, and it can open **Tasks** when a subagent starts if you want to watch from the first second.

## Install

1. Copy `taskgraph/` into your Rune plugins folder, **or** start Rune with `--plugin-dir` pointing at the folder that
   contains it. Never both.
   - Plugins folder: `%APPDATA%\rune-opencode\plugins\taskgraph`.
   - Or the folder you passed to `--plugin-dir`.
2. Restart Rune and open **Settings › Extensions › Plugins** to enable **Task graph**.
3. Open a session with subagents and run **Open task graph** from the palette (`Ctrl+Alt+Shift+T`), or let it open
   itself with **Open Tasks when a subagent starts**.

Requirements: **Windows**, **OpenCode Rune 1.13+**. Full guide, module table and troubleshooting in
[`taskgraph/README.md`](taskgraph/README.md).

## Install with an agent

Copy this prompt into OpenCode (or any agent with shell access) on the Windows machine.

```text
Install the Task graph plugin for OpenCode Rune on this Windows machine.

Source: https://github.com/anak1n-twelf/rune-taskgraph (latest release)
Target: %APPDATA%\rune-opencode\plugins\taskgraph

1. Read the latest release with the GitHub API. Pick the asset named taskgraph-*.zip and download it to a temp folder.
2. Check that the zip contains taskgraph/plugin.toml and taskgraph/init.luau, and read the version from plugin.toml.
3. If the target exists and is a junction or reparse point, stop and tell me: that is a development checkout and I
   should update it with git pull instead. Do not replace it.
4. If the target exists as a normal folder, copy it to %APPDATA%\rune-opencode\plugin-backups\taskgraph-<timestamp> first.
5. Replace the target with the taskgraph/ folder from the zip.
6. Do not touch %USERPROFILE%\.config\opencode. Do not start, restart or reconfigure Rune.
7. Report the installed version and tell me to reload: Settings > Extensions > Plugins > Task graph > Reload (or restart Rune).

If anything fails, stop and show me the error. Do not delete anything outside the target and the backup folder.
```

The agent needs PowerShell and network access; no admin rights.

## Updating

Rune updates the app, not its plugins: a plugin is a folder the host reads at startup. A new release is installed by
replacing the `taskgraph` folder and reloading (**Settings › Extensions › Plugins › Task graph › Reload**). From a
checkout:

```powershell
powershell -ExecutionPolicy Bypass -File dev/update.ps1 -Check
powershell -ExecutionPolicy Bypass -File dev/update.ps1
```

It downloads the latest release, backs up the installed folder, replaces it and prints the reload step. It refuses to
replace a junction (the development setup). This repository is private: set `GITHUB_TOKEN` (or pass `-Token`) so the
script can read the release, or download the zip by hand from the Releases page.

## Repository layout

| Path | What it is |
| --- | --- |
| `taskgraph/` | The plugin: `plugin.toml`, the JavaScript and Luau trees, locales, README (EN/ES), CHANGELOG |
| `taskgraph/init.js` · `init.luau` | Window half: panel, page, commands, settings, popover |
| `taskgraph/family.js` | Reads the session tree: parent links, agents, models and states |
| `taskgraph/hierarchy.js` | Turns the session list into nodes, order and fold state |
| `taskgraph/graph.js` · `view.js` | The two renderings: tree and card graph |
| `taskgraph/activity.js` · `model.js` · `text.js` | Activity, records and text helpers |
| `dev/check.ps1` | Loads the plugin in an isolated Rune instance and prints what the host logs |
| `dev/update.ps1` | Downloads the latest release, backs up and replaces the installed plugin |
| `plugin.schema.json` | Schema for `plugin.toml` (editor hint) |
| `.github/` | Issue and PR templates |

## Project docs

- [Plugin manual](taskgraph/README.md) — features, compatibility, modules, troubleshooting.
- [Security](SECURITY.md) — what the plugin reads and how to report a vulnerability.
- [Contributing](CONTRIBUTING.md) — license of contributions, locales and the test plan.
- [Code of conduct](CODE_OF_CONDUCT.md).
- [Changelog](taskgraph/CHANGELOG.md).

## Development

```powershell
powershell -ExecutionPolicy Bypass -File dev/check.ps1 -Only taskgraph -Root "$env:TEMP\rune-taskgraph-check"
```

Use a different `-Root` per run. Add `-Exe D:/path/to/opencode-desktop.exe` for the daily build. The isolated instance
replaces the OpenCode background service while it runs, so do not run it from inside the app you are using.

There are no automated UI tests: load the plugin and look at the app. Every module ships twice, `.js` for Rune dev-1391
and later and `.luau` for 1.13 builds; a change goes in both, and every user-facing string goes in both locales.

## License

MIT. See [`LICENSE`](LICENSE).
