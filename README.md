# Task graph for OpenCode Rune

**See what the agent is doing.** Task graph draws the subagent hierarchy of the session on screen, live, as a tree or as a card graph.

## What it does

- **Live hierarchy.** The main session and every subagent it spawns, with the model, the task and the time each one takes.
- **Two views.** A tree for reading the shape, a card graph for reading the work; switch without losing the state.
- **Follows the session.** It reads the session in the tab you are looking at, so a second window shows its own graph.
- **Activity, not guesses.** States come from the session's own messages and tool calls; nothing is inferred from names.

## Install

1. Copy this folder into the Rune plugins folder:
   - Windows: `%APPDATA%\rune-opencode\plugins\taskgraph`
2. Open **Settings › Extensions › Plugins** and enable **Task graph**.
3. Reload the app if the panel does not appear.

Requires OpenCode Rune 1.13 or later. The plugin ships the `.js` modules that Rune dev-1391 and later load, next to the `.luau` tree that older builds load.

## Privacy

The graph is built from the session the app already has open. Nothing is sent anywhere and the plugin stores no data of its own.

## License

MIT. See [LICENSE](LICENSE).
