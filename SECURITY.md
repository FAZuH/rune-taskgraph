# Security

Task graph is local code. It runs inside OpenCode Rune with the privileges of the user who launched the app.

It reads the sessions and models the OpenCode server already exposes to the window, and stores its own settings (view,
fold, follow, auto-open) in Rune's plugin store. It writes no files, starts no processes, opens no network connections
of its own and edits no session.

Review the source before you install it. Do not install it into the application directory, and do not enable it both
from the profile and from `--plugin-dir`.

## Reporting a vulnerability

Report vulnerabilities privately with a GitHub Security Advisory on this repository. Please do not file a public issue
for a problem that is still unfixed. We will acknowledge a report within 7 days.

In the report, include the plugin version, the Rune version and a minimal way to reproduce the issue. Do not include
real session transcripts, credentials or personal paths.
