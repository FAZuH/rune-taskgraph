# Contributing

Task graph is licensed under the MIT License in `LICENSE`. By submitting a contribution you agree that it may be
distributed under that license, and that you have the rights needed to submit it.

## Changes

- Keep the diff small.
- Every module ships twice: `.js` for Rune dev-1391 and later, `.luau` for 1.13 builds. A behaviour change goes in
  both, with the same names.
- Luau files use `--!strict`. JavaScript modules are CommonJS and stay parseable with `node --check`.
- Add every user-facing string to both `taskgraph/locales/en.json` and `taskgraph/locales/es.json`.
- There is no automated UI test. Load the plugin in Rune and look at the app.
- Do not commit credentials, session ids, real transcripts or personal absolute paths.

## Reports

Use the issue templates for bugs and features. Report vulnerabilities through GitHub Security Advisories, as described
in `SECURITY.md`.
