# WVDebug

Temporary debug helper for screen-reader accessibility addons (WowVision and Sku). Captures WoW UI state into SavedVariables so it can be read out-of-game by tooling or AI agents.

Most commands are addon-agnostic (raw frames, Lua eval, dropdown menus). The addon-specific commands fall into two groups: WV's element/window tree (`/wdwindows` and the `/wdwatch*` toggles) and Sku's menu navigation state (`/wdsku`). The `/wdwatch*` watchers are WV-only — Sku has no equivalent window-manager hook.

## Principles

- **Output is for offline analysis.** Captures go to `WVDebugData` (latest single capture) and `WVDebugLog` (history). Both are SavedVariables, so a `/reload` or logout is required to flush them to disk.
- **Sessions auto-increment.** On load, the highest existing session number in `WVDebugLog` is found and bumped by one. Entries older than 3 sessions are pruned.
- **All inspection is wrapped in `pcall`.** UIParent contains protected/forbidden frames in combat; failures are silently skipped.
- **Tables are flattened to a fixed depth** (typically 2–3) so output is readable as text. Functions and userdata are reduced to their type names.
- **Known IDs are resolved.** `spellID`, `itemID`, `questID`, `activityID`, `resultID`, `activityIDs` get resolved to names/info via WoW's API where available.
- **Permanent watchers default OFF.** All `/wdwatch*` toggles start disabled to keep `WVDebugLog` clean until you opt in.

## Slash Commands

Two patterns:
- `/wd<thing>` — one-shot capture
- `/wdwatch<thing>` — toggle a continuous watcher

### One-shot dumps

| Command | What it does |
|---------|--------------|
| `/wdframes` | Walk a known list of Blizzard top-level frames plus visible unknown UIParent children, capture name/type/shown/text/regions/children up to depth 4. |
| `/wdframe <FrameName>` | Inspect a single named frame (same shape as `/wdframes` per-frame). |
| `/wdeval <expr>` | `loadstring("return " .. expr)` and dump the result. Tables are flattened depth 3. |
| `/wdwindows` | (WV only) Walk `WowVision.UIHost.windowManager.openWindows` and capture each window's element tree (typeKey, label, focusString, value, frame state, children). Optional depth arg (default 10). |
| `/wdsku` | (Sku only) Capture `SkuOptions.currentMenuPosition`: the focused item, the breadcrumb to root via `parent`, the sibling row via `prev`/`next`, and the focused item's `children`. The focused entry in the sibling list is flagged `focused = true`. |
| `/wdmenu` | Dump children of the currently open Blizzard dropdown menu (`Menu:GetManager():GetOpenMenu()`), including each child's regions/textures/atlas/text. |

### Continuous watchers (default OFF)

| Command | What it does |
|---------|--------------|
| `/wdwatchwindows` | Hooks `windowManager:notifyOpened`. On window open, waits 0.1s for first generator pass, then logs the WV element tree. |
| `/wdwatchtabs` | Per-frame, fingerprints the WV element tree (typeKey + label + child counts). When a fingerprint changes, logs the new tree. Catches tab switches and dynamic structural changes. |
| `/wdwatchfocus` | Per-frame, depth-first searches for the deepest `_focused` element. On change, logs its descriptor plus which Blizzard EditBoxes currently hold keyboard focus. |
| `/wdwatcherrors` | Hooks `UIErrorsFrame:AddMessage` and `:FlashFontString`, logs every call. Used to diagnose in-game error message announcements. |

Each watcher prints `WVDebug: <name> ON/OFF` when toggled. Hooks are installed lazily on first enable.

## Layout

- `WVDebug.toc` — declares `WVDebugData` and `WVDebugLog` SavedVariables.
- `WVDebug.lua` — single-file implementation. Top: session bookkeeping + helpers (`safeCall`, `flattenTable`, `resolveIDs`, `inspectExtra`, `inspectChildren`, `inspectFrame`). Middle: one-shot slash commands. Bottom: watcher state + hooks.

## SavedVariables location

```
C:\Program Files (x86)\World of Warcraft\_anniversary_\WTF\Account\1107979492#1\SavedVariables\WVDebug.lua
```

The file is named after the addon folder (`WVDebug.lua`), not after the SavedVariables it declares. It is account-level, not per-character. WoW only flushes this file on `/reload` or full client exit — until then, captures live in memory only.

Each `WVDebugLog` entry has: `index`, `session`, `time`, `command`, plus command-specific fields (`data`, `target`, `expression`, `window`, etc.).
