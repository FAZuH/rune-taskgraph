# Task graph — plugin manual

The live subagent hierarchy of the session on screen, as a tree or a card graph.

- [What it does](#what-it-does)
- [Install](#install) · [Uninstall](#uninstall)
- [Compatibility](#compatibility)
- [Commands and settings](#commands-and-settings)
- [How it reads a session](#how-it-reads-a-session)
- [Modules](#modules)
- [Data and privacy](#data-and-privacy)
- [Troubleshooting](#troubleshooting)
- [Changelog](CHANGELOG.md)

## What it does

![The Tasks panel](docs/images/panel.png)

A session that spawns subagents is a tree the transcript does not show. The plugin reads the routed session from the
OpenCode server and draws that tree in a **Tasks** panel:

- **Nodes.** The main session and every subagent under it, with the agent, the model name, the task and the elapsed time.
- **States.** Running, waiting on a tool, done and failed, taken from the session's own messages and parts.
- **Two views.** Tree for the shape of the work, cards for the content of each task.
- **Follow.** New tasks can be brought into view, completed branches can fold, and the panel can open itself when a
  subagent starts.

It is a read-only view: it never starts, stops or edits a session.

## Install

1. Copy `taskgraph/` into `%APPDATA%\rune-opencode\plugins\taskgraph`, or pass the parent folder with `--plugin-dir`
   for a development check. Never both at the same time.
2. Restart Rune if the panel does not appear, then **Settings › Extensions › Plugins › Task graph** and enable it.
3. Open a session with subagents. The panel is in the side region; **Open task graph** in the palette opens it.

### Uninstall

Disable it in **Settings › Extensions › Plugins**, or delete the `taskgraph` folder. It keeps no data outside the
plugin store; disabling it leaves that store untouched.

## Compatibility

| Build | What loads | Notes |
| --- | --- | --- |
| Rune dev-1391 and later | `init.js` and the `.js` modules | The plugin runtime is JavaScript (Psychoscript, CommonJS) |
| Rune 1.13 | `init.luau` and the `.luau` modules | Contract `1.13`; the same UI, one warning about the newer contract |

Windows is the supported platform. The plugin uses official host APIs only: `Sessions`, `Models`, the Store and
`ui.*`.

## Commands and settings

| Item | Id | What it does |
| --- | --- | --- |
| Open task graph | `taskgraph.open` | Opens the panel in the side region (`Ctrl+Alt+Shift+T`) |
| Task graph settings | `taskgraph.settings` | Jumps to **Settings › Task graph** |
| Tasks panel | `taskgraph.tasks` | The graph itself, no launcher |
| Detail popover | `taskgraph.detail` | One node: agent, model, prompt, state and timing |

Settings:

- **Default view** — `tree` or `cards`.
- **Fold completed** — collapse branches whose subagents ended.
- **Follow new tasks** — keep the newest node in view.
- **Open Tasks when a subagent starts** — open the panel on the first child.
- **Don't open on narrow windows** — skip the automatic open when the window is small.

## How it reads a session

The plugin asks the OpenCode server for the routed session and its children, then groups messages and parts per
session. A child is a session whose parent is another session's id; an agent comes from the message that
spawned it. The model name comes from the session's own model reference, resolved through Rune's model catalog;
a model missing from the catalog shows its id. States come from the last message and its parts:

- a unfinished part, or a running tool, is **waiting**;
- a turn that is still producing messages is **running**;
- a final assistant message is **done**;
- an error part or a session marked as failed is **failed**.

Nothing is inferred from the name of a task or from its text.

## Modules

| File | Role |
| --- | --- |
| `init.js` / `init.luau` | Window half: panel, page, commands, settings, popover |
| `family.js` / `family.luau` | Reads the session tree and its messages |
| `hierarchy.js` / `hierarchy.luau` | Nodes, order and fold state |
| `graph.js` / `graph.luau` | Layout for the card graph |
| `view.js` / `view.luau` | The two renderings |
| `activity.js` / `activity.luau` | Activity and timing per node |
| `model.js` / `model.luau` | Records and normalisation |
| `text.js` / `text.luau` | Text helpers (titles, previews, byte cuts) |

## Data and privacy

The graph is built from the session the app already has open. The plugin stores only its own settings (view, fold,
follow, auto-open) in Rune's plugin store. It writes no files, keeps no history and sends nothing anywhere.

## Troubleshooting

- **The panel is empty.** The session has no subagents yet, or the tab shows a draft. Open a session whose agent called
  `task` and the nodes appear as they start.
- **It does not open by itself.** Check **Open Tasks when a subagent starts** and, on a small window,
  **Don't open on narrow windows**.
- **Old state after an update.** A plugin is loaded at startup: **Reload** it in Settings › Extensions › Plugins.
- **Errors.** Open the plugin menu (⋯) › **Inspect** to see its log and heap, as with any Rune plugin.

## License

MIT. See [`../LICENSE`](../LICENSE).
