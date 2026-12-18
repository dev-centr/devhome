---
name: vibrato
description: >-
  Use when inspecting or driving DevCentr Vibrato from an agent: querying repos,
  detected developer tools, helpersd status/verification, managing the DevCentr
  Tasks list (`tasks.kdl` / dropin), or opening a repository in Vibrato GUI.
---

# DevCentr Vibrato CLI

Drive DevCentr Vibrato via its CLI (`vibrato` / `Vibrato.exe`) and sibling helpers (`helpersd`, `dropin` — no MCP server needed).

## Commands

```powershell
vibrato status --json
vibrato repos --filter dev-centr --json
vibrato tasks path --json
vibrato tasks list --json
vibrato tasks add --id task-1 --title "Verify release" --status open --owner agent --detail "Smoke check" --json
vibrato tasks set --id task-1 --status done --json
vibrato tasks clear --json
vibrato tools --json
vibrato helpers status --json
vibrato helpers check --json
vibrato open Z:\code\github.com\dev-centr\vibrato
```
