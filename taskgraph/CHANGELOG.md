# Changelog

## Unreleased

- **Title first, then model and agent on their own lines.** Graph cards lead with the task title, then
  the model, then the agent that ran the node (`Build`, `Plan`, `General`, ...), read from the session
  instead of a fixed "Main agent" and never sharing a line that cuts them off.
- **The model on every node.** Tree rows, graph cards and the node detail popover show the model's name from Rune's
  model catalog, with its id as a fallback while the catalog loads.

## 0.3.0 - 2026-12-10

- **Evolve reviewers are not subagents.** Sessions marked `metadata.evolve.reviewer` (the Evolve plugin's hidden
  review forks) are left out of the tree and no longer open the Tasks panel on their own. The mark arrives right
  after the fork is created, so auto-open reads the session once more before revealing the panel.
- **Tokens and elapsed time on every node.** Cards and tree rows now show each session's compact token total and
  duration (previously only inside the detail popover), so a stuck subagent is visible at a glance.
- **JS only.** The retired Luau tree is removed; the plugin ships the JavaScript modules only.

## 0.2.0 - 2026-12-03

- **Open a child or a side chat in the Side chat panel.** With the Side chat plugin loaded, a node opens its session
  in the Side chat panel (cross-plugin panels, contract 1.15). Below 1.15 the button stays disabled with a note.
- **A camera of its own.** Drag the background or turn the wheel to pan, Shift + wheel pans sideways, Alt + wheel
  zooms around the pointer (the host keeps Ctrl + wheel). Zoom buttons zoom around the centre and Fit recentres.
- **The graph stays in the panel.** In the Luau tree, panning, zooming or resizing keeps at least 72 points of the
  graph in view. The JavaScript tree does not clamp yet.
- Targets official OpenCode Rune only; the README no longer mentions a fork.

## 0.1.0 - 2026-12-03

First public release.

- Live subagent hierarchy of the routed session, as a tree or a card graph.
- Model, task, state and time per node, read from the session's own messages and tool calls.
- Ships the JavaScript modules that Rune dev-1391 and later load, next to the Luau tree that 1.13 builds load.
