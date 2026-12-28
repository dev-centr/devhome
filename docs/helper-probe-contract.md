# DevCentr Helper Probe & Verification Contract (`v1.0`)

This specification defines how DevCentr **Helpers** (hooks, daemons, watchers, guards, and system fixes) publish decoupled compatibility and behavioral verification probes to the shared monitor daemon (`helpersd`) and DevCentr's `Helpers` UI.

---

## 1. Core Architectural Rules

### 1.1 Separate **System Conditions (Flaws)** from **Helper Operational Status**
- A **System Condition** (`SystemCondition`) describes an observed OS/environment defect or threshold (for example, `windows-path-cliff`: Machine + User `PATH` approaching or exceeding 4,094 chars).
- A **Helper** (`HelperEntry`) describes the operational health, compatibility, and verification state of an installable tool/hook/daemon (for example, `explorer-path-fix`).
- **Rule:** A healthy, uninstalled, or incompatible Helper MUST NOT conflate its own operational badge with the severity of an OS defect. Even if a fix Helper is `incompatible` on a future OS release, the System Condition still alerts cleanly and surfaces non-hook fallback guidance (e.g., FreeCLI CLI Shims).

### 1.2 Four-Tier Evidence Model (Never Rely Solely on OS Version Numbers)
Version ranges alone create both false negatives (blocking a working Helper on Windows 12) and false positives (stale registry keys surviving an upgrade while the OS ignores them). Probes declare their epistemic strength explicitly:

| Tier | Name (`evidenceTier`) | What it proves | Blocking policy |
| :--- | :--- | :--- | :--- |
| **Tier 1** | `version_advisory` | Static manifest OS/arch/tested-build range | Coarse pre-install filter only. **Never** hard-blocks newer OS versions on its own (`untested_build` warns but allows trying). |
| **Tier 2** | `structural` | Live binary/API surface contract (PE architecture match, exported symbols, actual on-disk import sites — never stale leftover registry settings) | Hard-blocks install/apply (`exit 3`) if the structural surface is missing or arch mismatches (`--force` overrides). |
| **Tier 3** | `behavioral` | Executes the fix in an isolated/disposable worker (or observes real post-fix behavior live) and verifies the actual effect | Persisted as an OS-build-bound attestation (`attestations.json`). Automatically flips to `needs_recheck` if OS `CurrentBuild.UBR` changes. |
| **Tier 4** | `human_visual` | Structured human confirmation for visual/UX behaviors that cannot be parsed as text (compositor chrome, frame-stutter alignment, taskbar interaction) | Prompted in DevCentr Case Reviewer or `helpersd attest <id> pass|fail`. Bound to OS `CurrentBuild.UBR` and automatically flips to `needs_recheck` after OS updates. |

---

## 2. Unified Delegate vs. Built-In Probes

Callers (`DevCentr`, `PlayTime`, users, scripts) ALWAYS invoke one uniform delegate interface:

```text
helpersd check-compat <helper-id> [--json]
helpersd verify <helper-id> [--json]
helpersd attest <helper-id> <pass|fail> [--note "..."]
helpersd report-url <helper-id>
```

Underneath the delegate, a Helper author may implement probes in whichever way fits the Helper best:
1. **Built-in CLI verbs (`<helper> compat --json` / `<helper> verify --json`)** — Recommended for compiled/native Helpers (`explorer-path-fix`, `rulesd`, etc.) because the Helper's own `apply`/`install` path MUST call the same structural gate directly so non-DevCentr callers cannot crash the host OS.
2. **External PlayTime / script probe** — Recommended for thin wrappers, config-only Helpers, or pre-install checks before a binary exists on disk.
3. **Human Visual Attestation (`verificationKind: "human_visual"`)** — For visual/UX Helpers where automated text parsing cannot verify the real user-visible result.

---

## 3. Standardized Probe JSON & Exit Codes

### Exit Codes
| Code | Meaning |
| :---: | :--- |
| `0` | `compatible`, `untested_build` (structural hooks matched; allowed to try), or `verified` |
| `1` | Probe runtime error or behavioral self-test `failed` |
| `2` | Invalid arguments or `needs_recheck` (human visual verification required) |
| `3` | Hard `incompatible` (blocking structural failure — arch mismatch, missing symbol/import site, unsupported OS) |

### Tier-2 `compat --json` Schema
```json
{
  "schemaVersion": "1.0.0",
  "probeType": "compat",
  "evidenceTier": "structural",
  "verdict": "compatible | untested_build | incompatible",
  "osBuildSignature": "26300.10075",
  "summary": "Human-readable one-line summary",
  "checks": [
    { "id": "arch-match", "passed": true, "blocking": true, "detail": "Host arch (x64) matches hook DLL (x64)." }
  ]
}
```

### Tier-3 `verify --json` Schema
```json
{
  "schemaVersion": "1.0.0",
  "probeType": "verify",
  "evidenceTier": "behavioral",
  "verdict": "verified | failed | incompatible",
  "osBuildSignature": "26300.10075",
  "summary": "Disposable child loaded hook DLL, expanded Path (20 -> 3837 chars), and unloaded cleanly.",
  "checks": [
    { "id": "isolated-dll-roundtrip", "passed": true, "blocking": true, "detail": "..." }
  ]
}
```

---

## 4. Shared Storage Schema & Surface-Filtered Manager Views

FreeCLI and DevCentr share one canonical Helper registry & verification state store (`%LOCALAPPDATA%\DevCentr\helpers\`: `live-status.json`, `attestations.json`, `compat-log.jsonl`) so neither ecosystem duplicates probes or state.

Each helper entry in `live-status.json` carries a `surfaces` array (defaulting to `["devcentr"]` when omitted):

* **DevCentr (`DevHome`)** displays the full workstation catalog (git hooks, hive watch, install coordinator, frame watch, and cross-surface shell helpers).
* **FreeCLI managers** (future standalone GUI or TUI inside `plush`) filter to entries whose `surfaces` includes `"freecli"`.

Currently registered cross-surface (`["devcentr", "freecli"]`) Helpers:

* **`explorer-path-fix`** — mitigates the Windows Explorer 4,094-char `PATH` cliff (`compat --json`, `verify --json`).
* **`env-reload`** — FreeCLI `reload` / `env reload` bundled with DevHome (`compat --json`, `verify --json`, `status --json`).

---

## 5. OS Update Invalidation, Local Case Reviewer & Opt-In GitHub Reporting

- **OS Update Watch:** `helpersd run` watches `HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion` via `RegNotifyChangeKeyValue` (0% idle CPU). Whenever Windows Update increments `CurrentBuildNumber` or `UBR`, `helpersd` re-sweeps all Helpers and flips OS-bound behavioral/visual attestations to `needs_recheck`.
- **Zero-Telemetry Local Case Log:** Every `check-compat`, `verify`, and `attest` execution appends one structured JSONL record (zero secrets, zero PII) to `%LOCALAPPDATA%\DevCentr\helpers\compat-log.jsonl`.
- **Case Reviewer & GitHub Issue Pre-Fill:** Opening **Case Reviewer** on any Helper card in DevCentr displays its audit trail and recent `compat-log.jsonl` history, lets the user run probes or record visual attestations on the spot, and provides a one-click **Report on GitHub** button that opens a pre-filled GitHub New Issue URL on the Helper's repository (`issues/new?labels=compatibility&title=...&body=...`).
