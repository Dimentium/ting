# Configuring Ting with a coding agent

This document tells a coding agent such as Claude Code, Codex or pi how to
change bindings, settings, micro-apps and Widga widgets. It ships inside
the app as `Ting.app/Contents/Resources/CONFIGURING.md`; the micro-app format is
in `FORMAT.md` next to it. Read the adjacent `WIDGETS.md` for Widga changes,
including changes to a micro-app used by a block.

The person asks in plain words, for example:

> Write a new micro-app: Leader `t` `a` should translate the clipboard into German.

> Bind Leader `w` `j` to https://jira.example.com.

> Open Ghostty with Leader `space`.

## Active profile

Use the paths and commands supplied by the running Ting installation. The
table below shows defaults. Inspect the active folders and existing references
before editing. An explicit `TING_CONFIG` selects isolated folders even if it
points at the usual config.json. Never set it just because you know that path.
If paths disagree, resolve the discrepancy before writing files. Preserve
unrelated IDs, comments, switches, error settings and layout entries.

Before implementing a data source, tell the user how it will update, what
dependencies and permissions it needs and whether a process stays running.
Continue unless the user needs to decide between meaningful alternatives.

## Files

| What | Where |
|---|---|
| Settings and bindings | `~/.config/ting/config.json` |
| Widgets | `~/.config/ting/widgets/*.yaml` |
| Micro-apps | `~/.config/ting/micro/*.yaml` |
| Libraries of micro-apps | `~/.config/ting/micro/libs/*.yaml` |
| Problems of micro-app files | `~/.config/ting/micro-errors.log` |
| Console tool | `/Applications/Ting.app/Contents/MacOS/ting-micro` |
| Widga checker | `/Applications/Ting.app/Contents/MacOS/ting-widgets` |
| Widga guide | `/Applications/Ting.app/Contents/Resources/WIDGETS.md` |
| Micro-app format | `/Applications/Ting.app/Contents/Resources/FORMAT.md` |

With `TING_CONFIG=/path/x.json` set, the config is that file, the micro-apps are
in `/path/x.json.micro/`, widgets are in `/path/x.json.widgets/` and the log is `/path/x.json.micro-errors.log`.

Ting reloads `config.json` and the micro-apps folder by itself when they change;
nothing needs a restart. **Never** write the approvals and remembered values in
`~/Library/Application Support/Ting/`, and never change `Ting.app`.

## Required final checks

Use the commands from the prompt with the active profile. Replace placeholders
with quoted paths. Check new micro-apps in a temporary directory first, install
them in the active micro-app folder, then repeat the checks on installed files.

| Changed files | Run every applicable check |
|---|---|
| Configuration or bindings | `ting-micro check-config` |
| Micro-app | `ting-micro check --libs "$MICRO_DIR/libs" "$FILE"` |
| Widga block, layout, styles or a micro-app used by Widga | `ting-widgets check --folder "$WIDGET_DIR" --micro-dir "$MICRO_DIR" --max-timeout "$LIMIT"` |

Use the profile's `microApps.maxTimeout` or omit the option for the default.
Omit `--micro-dir` only for an absent folder with exclusively built-in sources.
Never combine catalogs or substitute a staging folder for the final check.
If a referenced micro-app is missing, verify its ID and installed location.

Require exit code zero and verify requested placements in the actual layout.
Report any failures, missing tools or outstanding user actions. Static checks
do not establish approval, live data quality or update latency. Leave execution
and approval to the user.

## `config.json`

```json
{
  "version": 1,
  "leader": "home",
  "alternateLeader": "f13",
  "items": [
    { "key": "space", "label": "WezTerm", "app": "com.github.wez.wezterm" },
    { "key": "t", "label": "Translate", "items": [
      { "key": "u", "label": "Translate to Ukrainian", "micro": "translate-ukrainian" }
    ]},
    { "key": "w", "label": "Windows", "items": [
      { "key": "h", "label": "Left Half", "window": "left-half" },
      { "key": "l", "label": "Right Half", "window": "right-half" }
    ]},
    { "key": "g", "label": "GitHub", "url": "https://github.com" }
  ]
}
```

- `items` is a tree. A key sequence such as Leader `t` `a` is the item with
  `"key": "a"` inside the group with `"key": "t"`.
- Each item has `key`, an optional `label` (shown in the menu) and exactly one
  action: `items` (a group), `app` (a bundle identifier, or the path of an app
  that has none, such as an AppleScript applet: `"~/Applications/Some App.app"`;
  a value that starts with `/` or `~` is a path), `url` (any URL,
  including schemes such as `raycast://`), `micro` (a micro-app id), `open`
  (a Ting window: `"launcha"`, `"clipbawd"`, `"schedule"`, `"chatta"`, `"emojja"` or `"windows"`,
  [Switch Window](#switch-window), or `"poppa"`, which fires [confetti](#poppa); an older Ting keeps a window it does not know and does not run it), `window`
  (a focused-window command such as `"left-half"`, see [Window management](#window-management)), `layout`
  (the name of a saved window layout, see [Window layouts](#window-layouts)) or `widget`
  (a widget ID or `widga` for all widgets).
- `key`: any key except Esc, Delete, Forward Delete and the arrows, which move
  through the menu: a lower-case Latin letter or digit, a sign of the Latin layout
  (`-`, `=`, `[`, `]`, `;`, `'`, `,`, `.`, `/`, `\`, `` ` ``), `space`, `return`, `tab`,
  `home`, `end`, `pageup`, `pagedown`, `help`, `keypadclear`, `f1`…`f20`, an
  [extended key](#extended-key-capture) (`stop`, `again`, `f21`…) or `key<N>` for a
  physical key with no name (the ISO § key is `key10`). Keys are Latin even when the
  person types with another layout; keypad digits and signs count as the same characters.
  `shift+` before any of these but an extended key is ⇧ with it, a key of its own:
  `"t"` and `"shift+t"` can open different things. `"T"` is the same as `"t"`. In a menu
  without a `shift+t` binding, ⇧T opens the binding of `t`.
- In one group a key is used once.
- `alternateLeader` is an optional second leader, recorded in Settings › Keys & Launch. Either key opens the same bindings. Two successive taps of either key open launcha when double tap is enabled. Omit the field or set it to `null` to clear it.
- Settings: `leader` (a key name with optional modifiers, such as `home`,
  `f13`, `option+shift+cmd+f`; `pause` is the Pause key of a PC keyboard, the same key as `f15`
  and saved as `f15`; never a modifier alone), `showDelay` (seconds,
  0–2, default 0 for immediate display), `unknownKey` (`shake` or `close`), `appearance` (`dark` or `light`),
  `launchAtLogin`, `showMenuBarIcon`, `showPanelHeader`, `playSound`, `extendedKeys` (booleans, see
  [Extended key capture](#extended-key-capture)),
  `textScale` (0.8–2.0 in steps of 0.1, default 1; the text size of selecta, launcha, Clipbawd and
  My Schedule; the selecta, launcha and Clipbawd panels widen with it, My Schedule only when it is narrower than 600 points times the scale; ⌘+, ⌘− and ⌘0 in those panels change it and save it here;
  Chatta has its own `chatta.textScale`),
  `sound` (a system sound name from `/System/Library/Sounds` without extension,
  default `Purr`; an unknown name plays `Purr`), `soundVolume` (0–1, default 0.5),
  `wakeSoundOutput` (default false; keeps the audio output awake while selecta or launcha is
  open, so the ting is on time on Bluetooth headphones, which take about 0.3 s to wake),
  `launcha` (`{"hotkey": null, "doubleTap": true, "doubleTapWindow": 0.3, "calculator": true,
  "converter": true, "appSwitching": false, "runningApps": "any", "ignore": [],
  "respectGitignore": false, "fileLayoutSwap": false, "systemSettings": false, "shortcuts": false,
  "windows": true}`; `calculator` shows the value of a query such as `2*(3+4)` first in
  launcha, `converter` that of `5 yd to m`, `255 to hex` or `now + 2 days`; `appSwitching` also ranks
  apps by how often you bring them to the front outside launcha, counted at most once per app every
  30 minutes; `runningApps` (`higher`, `lower` or `any`, used only with `appSwitching`) lists running
  apps first or last among equally good matches; `ignore` and `respectGitignore` (repository
  `.gitignore` files and your global gitignore) leave files out of file search, see
  [Ignored files](#ignored-files); `fileLayoutSwap` makes file search also find names typed on the
  other keyboard layout (Russian or Ukrainian ↔ US), as app search always does: `фдищь` finds
  `Albom.pdf`; each search takes about 40 ms longer per extra layout; `systemSettings` lists the basic System Settings panes,
  such as Wi-Fi, Sound or Keyboard, and opens them in System Settings; `shortcuts` lists the
  shortcuts of the Shortcuts app by name, with `shortcuts list` on every launcha open, and runs
  them with `shortcuts run`; `windows` lists up to 5 open windows whose title or app matches a typed
  query, below the apps, quicklinks and micro-apps and above files, and Return switches to the
  window. It needs Accessibility: without it launcha shows no windows and never asks for the
  permission. Window rows never go into the launch history),
  `clipbawd` (`{"hotkey": null, "enabled": true, "fetchLinks": false, "maxItems": 100,
  "persistent": false, "maxMegabytes": 50, "maxDays": 30,
  "excludedApps": [], "ignoredPrefixes": [], "pastePlainText": false}`; `enabled: false` turns clipbawd off: Ting never reads the clipboard,
  the hotkey is free and the window does not open; `pastePlainText: true` makes ↩ and ⌘↩ paste and copy
  only the text (no fonts, colors or links) and ⇧↩ paste the item whole;
  `fetchLinks` loads the title, icon or image of a copied link, `maxItems` is
  20–1000, `persistent` saves history between launches (off by default; turning it off deletes the archive),
  `maxMegabytes` is 1–4096 MiB (including all representations and disk archive metadata),
  `maxDays` is 0–3650 (0 means no age limit). The oldest external copies are dropped until all limits hold;
  age cleanup is hourly and on restore/config changes. Limits apply in memory too; reuse does not reset age.
  `excludedApps` lists bundle identifiers whose copies are never kept,
  `ignoredPrefixes` lists case-sensitive starts of text that is never kept),
  `microApps` (`{"maxTimeout": 300, "resultWidth": 580, "resultTextSize": 13, "runningPanelDelay": 0}`; `maxTimeout` is
  60–86400 seconds and caps the `timeout` a micro-app file may ask for, while each file still defaults
  to 60s and may set any smaller or larger value up to that limit; `resultWidth` is 480–1200 points
  for the result panel card; `resultTextSize` is 11–24 points for result panel body text;
  `runningPanelDelay` is 0–2000 milliseconds a run works before its "Running" panel shows, so a quick
  run goes straight to its question or result; `0` shows the panel at once),
  `schedule` (`{"calendars": null, "meetingHosts": [], "showInSelecta": false, "hideEventTitles": false, "selectaPosition": "bottom", "selectaCurrentPercent": 50, "openTarget": "ting", "openShortcut": "cmd+return", "joinShortcut": "return", "hotkey": null}`;
  `null` includes every current and future EventKit calendar, while an array is an explicit selection managed in
  **Settings › My Schedule**. `meetingHosts` lists optional custom or self-hosted server objects such as
  `{"host": "vc.company.com", "platform": "trueConf"}` or `{"host": "*.vc.company.com", "platform": "trueConf"}`
  (also manageable in **Settings › My Schedule › Meeting servers**): plain hosts match exact hostnames only,
  `*.` matches subdomains, and custom hosts require a non-empty meeting path. Joining a TrueConf `/c/<id>` link
  from My Schedule or Selecta opens the installed TrueConf app directly, falling back to the browser when the
  app is not installed or for `/webrtc/<id>` links. Turn on `showInSelecta` for selectable Now / Next rows at the root of the
  leader menu. `hideEventTitles` keeps timing and Join actions without showing names. `selectaPosition`
  is `top` or `bottom`. `selectaCurrentPercent` is `25`, `50`, `75` or `100` percent of the event duration.
  `openTarget` is `ting` (open the event in My Schedule) or `calendar` (open it in
  Calendar; a repeating event opens its series). `openShortcut` and `joinShortcut` are distinct local Selecta shortcuts: Return or Enter, or a key with ⌘ or ⌃, since Selecta reads other keys as binding keys; anything else falls back to the default. `hotkey` is a global hotkey that opens My Schedule, and a second press closes it),
  `chatta` (`{"hotkey": null, "agent": null, "model": null, "effort": null, "idleTimeoutMinutes": 15, "allowTools": false, "textScale": 1, "sendKey": "commandReturn"}`;
  `hotkey` opens the Chatta window; `agent` picks a built-in ACP preset id
  (`antigravity`, `codex`, `claude`, `pi`, `kimi`, `gemini`, `opencode`, or `null` to auto-detect);
  `model` and `effort` (`low`, `medium`, `high`, `xhigh`, `max`) set optional defaults shared by the
  Chatta window and `chatta:` micro-app steps; `idleTimeoutMinutes` (0–240, 0 disables) stops an idle
  agent subprocess after inactivity while keeping the transcript visible; `allowTools` is `false` by
  default and lets agents use built-in tools such as `web_search` in Chat mode inside the sandbox,
  prompting once on the first tool call when off to allow always, for this session, or decline;
  `textScale` (0.8–2.0) sizes the chat text, headings, code and message field, and ⌘+, ⌘− and ⌘0 in
  the Chatta window change and save it; `sendKey` is `commandReturn` (⌘↩ sends, ↩ adds a line) or
  `return` (↩ sends, ⇧↩ or ⌥↩ adds a line, an input method's ↩ still confirms its text).
  To chat directly with a model, choose **OpenAI-compatible API** under **Settings › Chatta › Chat
  provider**. Enter the base URL including the version path (for example
  `http://localhost:11434/v1` for Ollama), the model ID, and the API key if the endpoint
  requires one, then click **Save Connection**. This Mac, private and link-local network
  addresses (`10.x`, `172.16–31.x`, `192.168.x`, `169.254.x`, `fc00::/7`, `fe80::/10`) and
  Bonjour names such as `http://studio.local:11434/v1` can use HTTP; every other host needs
  HTTPS, and redirects are not followed. The key is stored in macOS Keychain for that endpoint
  only: saving another endpoint removes the old key, and a blank key field keeps the key the
  endpoint already has. The JSON settings are `"chatProvider": "openAICompatible"` and
  `"openAICompatible": {"baseURL": "http://localhost:11434/v1", "model": "your-model-id"}`.
  This provider sends the text conversation to the configured endpoint using Chat Completions.
  **Configure Ting** uses ACP by default. After saving an API connection on localhost or a private
  network address, you can choose **Local API model** in Configure Ting. The server and model must
  support Chat Completions tool calling; Ting reports a refusal only when the server's error says
  that it does not support tools. Ting lets the model read its configuration and list or read its
  micro-app files, and sends the full text of every file the model reads, together with the
  conversation, to that server. It validates one proposed file per turn and shows the diff for
  review; a later proposal that fails validation leaves the earlier one under review. Click
  **Apply Change** to save it. Apply refuses when the file changed on disk after the review, and
  Ting names any symlinked folder on the way to its files instead of following it (a symlinked
  `config.json` is written through its link, which stays in place). The `chatta:` micro-app steps
  use ACP),
  `emojja` (`{"hotkey": null, "skinTone": "none"}`; `hotkey` opens Emojja, the emoji and symbols
  picker (both are in **Settings › Emojja & Poppa**); `skinTone` is `none`, `light`, `medium-light`, `medium`, `medium-dark` or `dark` and applies
  to emoji that have skin tones, in Emojja and in Poppa's emoji sets),
  `poppa` (`hotkey`, unset by default, fires confetti; the other keys are its look, see [Poppa](#poppa)),
  `windowSwitch` (`{"hotkey": null}`; `hotkey` opens Switch Window, the list of open windows, see
  [Switch Window](#switch-window); it is in **Settings › Windows › Switch Window**),
  `windowManagement` (`{"gap": 0, "respectStageManager": false, "shortcuts": []}`; `gap` is 0–64 points
  at display edges and between adjacent tiles; each shortcut has a `command` and a `hotkey`, see
  [Window management](#window-management); `layouts` holds the saved window layouts and is written
  only when there is one, see [Window layouts](#window-layouts)). The Clipbawd, Chatta, Emojja, Poppa and Switch Window hotkeys cannot match either
  leader or another launcher hotkey. Clipbawd (while enabled), My Schedule, Chatta, Emojja and Poppa are also searchable by name in launcha. My Schedule uses up/down to select events and Return to open a recognized meeting link found in the EventKit URL, location or notes; raw notes and event contents are not stored. Drag any edge or corner of the My Schedule panel to resize it, as any window; Ting remembers the size. ⌘+, ⌘− and ⌘0 there change the text, as in Chatta; the panel widens only when it is narrower than 600 points times the text scale.
- Approved micro-app templates can read `${clipboard[-1]}` (newest history entry), `${clipboard[-2]}`, etc. The snapshot is fixed at run start. Pass history to shell through `env:`; never interpolate it into code. Disabled/unavailable history, images, videos and missing entries fail explicitly. Files yield newline-separated paths. The headless runner has no session history.

### Ignored files

launcha's file search already skips hidden folders, app bundles and `~/Library`. Settings › Keys &
Launch › Ignored files leaves out more, saved as `launcha.ignore` (one line each, kept as written)
and `launcha.respectGitignore`:

```json
"launcha": {
  "ignore": ["# dependencies", "node_modules", "__pycache__", "*.tmp", "**/[Cc]ache/**", "Projects/old/"],
  "respectGitignore": true
}
```

`ignore` uses the [gitignore syntax](https://git-scm.com/docs/gitignore#_pattern_format), read as a
`.gitignore` file in your home folder:

- A name without a slash (`node_modules`, `*.tmp`) matches a file or folder at any depth.
- A pattern with a slash matches from home: `Projects/old` (or `/Projects/old`) is `~/Projects/old`;
  `**/old` is any `old`; `tmp/**` is what is inside `tmp`.
- A trailing `/` matches folders only; `!` brings back a file that an earlier line left out, but not
  one inside an ignored folder; the last matching line wins.
- `*` is any text in a name, `?` one character, `[Cc]` one of the characters and `\` makes the next
  one literal. Upper and lower case do not differ, as with Git on a Mac.
- Empty lines and lines starting with `#` are skipped; a pattern with an unclosed `[` is shown in
  amber in Settings and skipped. A list from Raycast's file search settings can be pasted as is.

`respectGitignore` (off by default) also leaves out what Git ignores in a repository: its
`.gitignore` files, `.git/info/exclude` and your global gitignore: `core.excludesFile` from
`~/.gitconfig` or `~/.config/git/config`, or `~/.config/git/ignore` when it is not set (`include`
lines are not followed). The global gitignore applies inside repositories only, as in Git. Ting reads these files itself, without
running `git`, once each time launcha opens; on test paths it answered exactly as `git check-ignore`.

Both apply only to file search, not to apps. Measured on 9,000 Spotlight results, 19 patterns took
about 50 ms and `.gitignore` about 140 ms on the first search (75 ms after it); launcha stops at
50 shown files, so a search usually spends a few ms. launcha reads the newest 2,000 Spotlight results
a search; "Search incomplete" means there were more and the ones read did not fill the list, for
example because most were ignored. A longer query finds the rest.

### Emojja

Emojja is a grid of emoji and symbols (arrows, math, currency, Mac keys such as ⌘ ⌥ ⇧). Type to
search names and keywords, or a group such as `food`; a query typed on the wrong keyboard layout
works too. ←→↑↓ move, ⌘← and ⌘→ (or ⌘↑ and ⌘↓) jump between groups, ↩ or a click pastes into the app that was in
front and puts the clipboard back, ⌥↩ pastes and keeps Emojja open, ⌘↩ copies, ⇧⌘⌫ forgets a recently used one. The last 20 used are
listed first and kept in `~/Library/Application Support/Ting/emojja-recent.json`. The list ships with
Ting (`Scripts/build_emojja_data.py` regenerates it); emoji that this Mac's fonts cannot draw are
hidden, so an older macOS shows fewer.

### Poppa

Poppa fires two confetti cannons from the bottom corners of the screen, on every Space and over
full-screen apps. Clicks and keys go through to the app in front. Fire it from Ting's menu (**Fire
Poppa**), launcha (`poppa` or `confetti`), a **selecta** binding (`"open": "poppa"`) or the optional
`poppa.hotkey`. Firing again replaces the burst; it ends when every piece has fallen off the screen,
and a piece still in the air after a minute fades out.

**Settings › Emojja & Poppa** tunes it, and each change saves and fires a preview:

| Key | Default | Meaning |
|---|---|---|
| `hotkey` | `null` | Fires Poppa |
| `screens` | `"all"` | `all` screens, or `current`: only the one with the pointer |
| `pieces` | `300` | Pieces from each cannon, 50–1000 |
| `spread` | `46` | Each cannon's cone in degrees, 10–120 |
| `gravity` | `650` | Points per second squared, 100–2000; less floats longer |
| `size` | `1` | Piece size, 0.5–3 times the default |
| `shape` | `"mixed"` | `mixed`, `paper`, `dots`, `streamers`, `stars`, `hearts` or `emoji` |
| `emojiSet` | `"Party"` | The set `emoji` throws, by name |
| `emojiSets` | built-in holidays | `[{"name": "Party", "emoji": "🎉🥳🎈"}]`; written only once you change them |
| `palette` | `"Rainbow"` | The colors of the drawn shapes, by name |
| `palettes` | four built-in | `[{"name": "Brand", "colors": ["#0969DA", "#FFFFFF"]}]`; written only once you change them |

A number out of range takes the nearest bound, and a missing or unknown value the default.

People and hands in an emoji set (🎅, 👍) take the one skin tone of Ting, `emojja.skinTone`, picked
in **Settings › Emojja & Poppa › Emojja**. Poppa has no tone of its own: a `poppa.skinTone` key is
ignored and is not written back.

With **Reduce Motion** on (System Settings › Accessibility › Display), every burst, Preview included,
shows up to 12 still pieces on each screen, scattered at random, which fade out over half a second
after a short moment. Nothing flies, spins or flutters.

### Switch Window

Switch Window lists the open windows of every app, from Ting's menu (**Switch Window**), launcha
(`Switch Window`), a **selecta** binding (`"open": "windows"`) or the optional `windowSwitch.hotkey`.
It opens at once and fills in as apps answer; an app that does not answer within a second or two
is left out. The order is the windows of apps on screen, front to back (the window you were in
before is selected, so ↩ goes back to it), then windows of hidden apps, then minimized windows.
Type to filter by window title or app name, with launcha's fuzzy match (typos and the wrong
keyboard layout work); a title match comes before an app-name match. ↑↓ move, ↩ or a click raises
the window (a minimized one is restored) and activates its app, and Esc, ⌘W or a click elsewhere
close the list. ⌘+, ⌘− and ⌘0 change the text size, as in launcha.

It uses only public macOS APIs: Accessibility for the windows and their titles, and the window
list of macOS for the order of apps, read without window titles, so no Screen Recording permission.
Accessibility does not see windows on another Space or in full screen: an app whose windows are
all there is one row, "<App> — on another Space", and ↩ activates the app. With Desktop & Dock ›
"When switching to an application, switch to a Space with open windows" on, macOS then goes to
that Space. Without Accessibility the list explains it and opens Ting's Accessibility window; once
access is on, the open list loads. Window titles are read only while the list (or launcha with a
query) is open and are never stored.

### Settings and clipboard storage

Settings has a sidebar and search across all categories. Leader and launcha controls are in **Keys & Launch**,
window gaps, direct window hotkeys and the Switch Window hotkey in **Windows**, EventKit access and calendar selection in **My Schedule**,
permissions and micro-app diagnostics in **Micro-apps**, file/import/export actions in **Advanced**.
The **Tools** submenu holds config, reload and Copy Agent Prompt.
**Ting** holds About and updates.

Use **Settings → Widga** to enable widgets, inspect block status and edit
the layout. Define widgets in `layout.yaml` and shared presets in the optional
`styles.yaml`. Review or revoke programs in **Settings → Micro-apps**.
Approvals cover code and libraries across interactive and background runs.
Changing the interval or execution mode preserves approval.
Clock and Dock badge widgets need no micro-app. Dock badges require macOS
Accessibility access. See the [Widga guide](widgets/WIDGETS.md).

For a Launcha toggle, set `launcha: true` on the requested widget in
`layout.yaml`. Leave it omitted for widgets that should stay out of search.

In **Settings → Bindings**, choose **Toggle Widget** to add a Selecta binding.
For example, these two items toggle one widget tree and all widgets respectively.

```json
[
  { "key": "c", "label": "Calendar", "widget": "calendar" },
  { "key": "w", "label": "All widgets", "widget": "widga" }
]
```

For a simple shortcut, use the binding above. To control the same session
visibility from a micro-app launched in Ting, see the `widga` step in
`FORMAT.md`. Check the target against widget IDs in the active layout.
Hiding a widget keeps its sources running. Toggling all widgets preserves
individual choices. Visibility resets when Ting quits. Disabled widgets stay off.
For periodic background checks, see **Background checks and a dashboard on
demand** in `WIDGETS.md`. Explain which sources remain active while hidden.
For a command, Python or Swift program that prints a result and exits, use
`interval` for periodic runs or omit it for a single run per subscription.
Reserve `mode: stream` for programs that keep running and emit snapshots.

With **Show Now and Next in Selecta** enabled, an upcoming event appears 15 minutes
before it starts. **Keep current event visible for** sets how long it stays after it
starts: 25%, 50% (default), 75%, or 100% of its scheduled duration. At 50%, a
30-minute meeting stays for 15 minutes. At 100%, it stays until it ends.
Rows show time relative to the start, such as
`in 4 min`, `now` or `2 min ago`. A circle in the calendar’s color is outlined before
the start and filled after it. A checkmark means you accepted; a question mark
means you tentatively accepted. Declined, canceled and all-day events are omitted.

Calendar rows can appear above or below bindings. Selecta opens on the first binding
if one exists. Use **↑↓** to select a row. **⌘↑** jumps to the first row in the top
section and **⌘↓** to the first row in the bottom section. If that section is empty,
selection stays where it is.
By default **⌘↵** opens the selected event in My Schedule. Set **Open event in** to
**Calendar** to open it in Calendar instead. **↵** joins a recognized meeting
(camera icon) or opens the event’s explicit web URL (link icon) when no meeting
service is recognized. It never opens a link automatically. Hover over a row to
see its shortcuts. Both shortcuts can be recorded in **Settings › My Schedule**.
They act only while a calendar row is selected, must differ, and cannot replace
Selecta navigation, Settings, close or quit shortcuts or reuse a global Ting hotkey.
If your selected event drops out of Selecta, select another row before using either shortcut.
After Calendar reports a change, the old rows stay visible but neither shortcut works
until Ting finishes refreshing them.

For development, launch a debug build with `TING_MOCK_CALENDAR=1` and a temporary
`TING_CONFIG`. Choose **All** calendars and enable **Show Now and Next in Selecta**.
The mock shows overlapping events in **Preview Work** and **Preview Personal**,
with sample RSVPs. It never reads EventKit or opens a real link. Release builds
ignore this environment variable.

Persistent clipboard history is a local binary archive in `~/Library/Application Support/Ting/Clipbawd/history.plist`,
without additional encryption and excluded from backups. With `TING_CONFIG=/tmp/demo.json`, its isolated directory
is `/tmp/demo.json.clipbawd/`; development/tests must always use an override. Do not edit archives manually.
Turning Clipbawd off or Clear History deletes memory and disk data. Turning persistence off deletes disk data only.
New exclusions also remove matching retained entries. Generic files remain references; images and video bytes are retained.
Markdown source gets basic syntax coloring, never embedded-image loading. One MP4/MOV/M4V clip up to 30 seconds
and 32 MiB per copy is supported, with thumbnail/duration but no playback. Longer, unsupported or unreadable videos are skipped.
The size limit may reject a new capture; shrinking limits evicts oldest copies, even a single oversized remaining entry.

### lowkey sites

When lowkey is installed, Settings › Bindings › + › lowkey lists the saved sites
from `~/.config/lowkey/config.json`. Choose **Open** to show the site's existing
window (or create it), or **Toggle** to hide/show it without losing its profile.
These are regular URL bindings; there is no new config action:

```json
{ "key": "w", "label": "Work", "url": "lowkey://work/open" }
```

Use `lowkey://work/toggle` for toggle, replacing `work` with the actual saved-site
alias. Never invent aliases or change lowkey's settings just to create a Ting
binding. Launcha also lists saved sites, independently of bindings, by title,
alias and host; Return opens the site in its lowkey profile. Removed sites are
removed from search on refresh. Old bindings retain their alias and can be edited
or deleted normally. Ting never reads lowkey's cookies or website-data stores.

**Binding or micro-app?** For a single shortcut that shows or hides a site, keep
its URL binding. For a sequence such as “open the site, wait for a button, then
click it”, bind a micro-app and use native `lowkey` steps. Do not put shell code,
page scripts or a file path in a lowkey URL. The helper's argument order is
`lowkeyctl ALIAS COMMAND`, for example `lowkeyctl work inspect --json`.

Read the **lowkey steps** section of `FORMAT.md` in this app's `Contents/Resources`
(in the repository: [FORMAT.md](micro-apps/FORMAT.md#lowkey-steps)). Start with
`status` or `inspect`, not a click. Use a saved alias supplied by the person;
confirm the intended site and file before trying an upload. Validate the YAML
with `ting-micro check`; it does not run the steps.

### Direct application hotkeys

`appHotkeys` is an optional list, empty by default. In launcha, select an app
and press Command-Shift-K, or open its context menu and choose **Set Global
Shortcut…**. Press the shortcut, then Return or Save. Record Again captures
another key, Remove Global Shortcut clears the assignment, and Esc cancels.
The same editor sets the hotkey of a working micro-app (`microHotkeys`), Clipbawd
(`clipbawd.hotkey`), Chatta (`chatta.hotkey`), Emojja (`emojja.hotkey`), Poppa (`poppa.hotkey`), My Schedule (`schedule.hotkey`) and Switch Window (`windowSwitch.hotkey`); launcha shows each assigned key on
its row. A key that an app holds moves to the new owner; other Ting keys are refused.
Files, calculations, lowkey sites, and System Settings panes have no shortcut editor.

```json
"appHotkeys": [
  {
    "id": "app:com.apple.safari",
    "name": "Safari",
    "path": "/Applications/Safari.app",
    "hotkey": "cmd+f12"
  }
]
```

This fragment belongs at the top level of `config.json`. `id` is the stable
launcha/history identity, normally `app:` plus the lower-case bundle identifier;
keep the id produced by launcha for apps without a bundle identifier. `path`
is the absolute path of the indexed `.app` bundle, not an executable. Ting opens
that exact copy or brings it forward. With `appHotkeysToggle: true` (Settings ›
Keys & Launch › launcha, off by default), the shortcut hides the app when it is
already in front. `name` is its display name. `hotkey` uses
the same syntax as the leader: a non-modifier key, optionally with modifiers.

Each app has one shortcut and each shortcut belongs to one app. Saving in
launcha replaces both the app's old shortcut and any other app's assignment to
the new shortcut; the editor names the other app before Save. Both leaders, launcher hotkeys,
micro-app hotkeys and window-command hotkeys are reserved, even while recording suspends them. An
OS registration conflict or failed save keeps the old configuration.

In a hand-written file, invalid or duplicate entries produce validation
issues; only the first valid assignment for an app and key is registered.
An app shortcut that conflicts with either leader, a launcher hotkey, a micro-app hotkey or a
window-command hotkey is disabled, never the protected shortcut. Changing a protected key later can therefore disable
an app assignment without deleting it. Pausing Ting or recording a shortcut
suspends application hotkeys too. Holding an app shortcut launches only once
until release. Successful launches count toward launcha's ranking.

Find an app's bundle identifier with
`mdls -name kMDItemCFBundleIdentifier -r /Applications/Ghostty.app`.

### Direct micro-app hotkeys

`microHotkeys` is an optional list, empty by default. Each entry starts a
micro-app with one global shortcut, without the leader. In Settings › Micro-apps,
click a working micro-app's Hotkey cell and press the shortcut; ✕ removes it.
Or select the micro-app in launcha and press Command-Shift-K.
The editor keeps one hotkey per micro-app and refuses a key that a Ting hotkey,
an app or another micro-app already holds.

```json
"microHotkeys": [
  { "micro": "sort-selection", "hotkey": "ctrl+option+shift+cmd+x" }
]
```

This fragment belongs at the top level of `config.json`. `micro` is a micro-app
id, as in a `micro` binding; `hotkey` uses the same syntax as `appHotkeys`.

A start from the hotkey is the same as a start from the leader: the same
approval panel on first use, and the app in front is the app of `context` and
`output.to: [app]`. While that micro-app's panel is open, its hotkey closes it
and stops a running command; another micro-app's hotkey replaces it. A micro-app may have several hotkeys; each hotkey starts one
micro-app. Both leaders, `launcha.hotkey`, the enabled clipbawd hotkey, the
chatta, emojja, poppa and My Schedule hotkeys are reserved, and a micro-app hotkey wins over an `appHotkeys`
entry with the same key in a hand-written file, which is then disabled;
launcha's editor refuses such a key. Invalid, reserved or duplicate entries produce validation issues, and
`ting-micro check-config` also reports ids that do not load. Pausing Ting or
recording a shortcut suspends micro-app hotkeys too. Holding one starts the
micro-app only once until release.

### Quicklinks

`quicklinks` is an optional list, empty by default. Each entry is a named link
that launcha finds by its name or alias: a web URL, a deep link such as
`slack://open`, or the path of a file or folder (`/…` or `~/…`). Text without a
scheme that looks like a host, such as `github.com/bobuk-io`, opens as `https://`.
Edit them in Settings › Quicklinks: + adds one, and the table edits name, alias,
link, the app that opens it and its hotkey in place. In launcha, a quicklink shows
its hotkey, and Command-Shift-K on it sets or changes the hotkey.

```json
"quicklinks": [
  { "name": "Ting", "link": "https://github.com/bobuk-io/ting", "alias": "tr",
    "openWith": "com.google.Chrome", "hotkey": "ctrl+option+t" },
  { "name": "Downloads", "link": "~/Downloads" }
]
```

This fragment belongs at the top level of `config.json`. Only `link` is
required. `openWith` is a bundle identifier or the path of an app; without it the
link opens with its default app. `hotkey` uses the same syntax as `appHotkeys` and
opens the link without launcha. Both leaders and Ting's own hotkeys are reserved,
micro-app and window hotkeys win over a quicklink hotkey, and a quicklink hotkey
wins over an `appHotkeys` entry with the same key; the loser is disabled with a
validation issue.

### Micro-app icons

A micro-app shows a terminal symbol in the leader menu and launcha unless it has
an icon: one character (an emoji or a letter) or an SF Symbol name in lower case,
such as `globe`. The author sets it with the `icon` key of the micro-app file
(see FORMAT.md). To change the icon without touching the file, which would ask
for approval again, click the Icon cell in Settings › Micro-apps and pick a symbol
(or type an emoji, a letter or another symbol name), or add it to `microIcons` at the top level
of `config.json`, by micro-app id:

```json
"microIcons": { "sort-selection": "🔤", "dns-lookup": "globe" }
```

`microIcons` wins over the `icon` key; “Use the icon of the file” in the Icon
cell removes the entry.
`ting-micro check-config` reports a value that is not an icon and an id that the
micro-apps folder does not have.

### Window management

A binding can use one of these `window` values:

```text
left-half, right-half, top-half, bottom-half
top-left-quarter, top-right-quarter, bottom-left-quarter, bottom-right-quarter
first-third, center-third, last-third, cycle-thirds
first-two-thirds, center-two-thirds, last-two-thirds
smaller-width, larger-width, cycle-left-width, cycle-right-width
maximize, maximize-height, maximize-width, center, restore, previous-display, next-display
```

`maximize-height` fills the height of the display and keeps the window's width
and horizontal position. `maximize-width` fills the width and keeps the height
and vertical position.

`first-two-thirds` and `last-two-thirds` fill two thirds of the display from the
left or right edge. `center-two-thirds` has the same width, centered.

The same commands can have direct global shortcuts, recorded in **Settings › Windows**:

```json
"windowManagement": {
  "gap": 8,
  "respectStageManager": true,
  "shortcuts": [
    { "command": "left-half", "hotkey": "option+cmd+left" },
    { "command": "right-half", "hotkey": "option+cmd+right" }
  ]
}
```

Window commands act on the focused window and require Accessibility permission. `left-half` and
`right-half` always use half the usable width. **Respect Stage Manager** in **Settings › Windows › Layout**
is off by default. When enabled, Ting leaves room at the screen edge for recent apps if Stage Manager
is on and macOS is set to show them. That space is kept even when a window currently covers the
strip, so the next window command can uncover it. The window gap applies to the remaining area.
This setting does not change macOS preferences or affect `restore`.

If an app refuses to shrink to its tile, Ting shifts the resulting window to keep it within the
usable area when possible. If the window is too large even for that area, Ting keeps its left or
top edge reachable on the affected axis.

To cycle through 1/2, 2/3, and 1/3 widths anchored to one
edge, bind `cycle-left-width` or `cycle-right-width`. Neither cycle command is bound by default.
`center` keeps the current size. `restore` returns to the frame saved before Ting first moved that
window in this app session. Previous/next display preserves size when it fits and keeps the relative position. Spaces
are not controlled. A window hotkey cannot reuse a leader, launcher or micro-app hotkey, and an
`appHotkeys` entry with the same key is disabled. In a hand-written file, a micro-app hotkey wins over
a window hotkey with the same key, which is then disabled; both editors refuse such a key. Pausing Ting or recording a shortcut suspends window hotkeys too.

#### Window layouts

A layout is a named set of window places: which app, which of its windows, on which display and
where. **Settings › Windows › Layouts › Save Current Windows…** captures the windows that are open
now; each row there renames the layout in place, records its hotkey, **Update**s it with the
windows open now, or deletes it. Saving under a name that exists (in any case) asks first and
keeps the layout's hotkey. Layouts need Accessibility, as window commands do.

```json
"windowManagement": {
  "layouts": [
    {
      "name": "work-laptop",
      "hotkey": "ctrl+option+1",
      "windows": [
        {
          "app": "com.google.Chrome",
          "title": "Inbox",
          "index": 0,
          "display": { "uuid": "37D8832A-2D66-02CA-B9F7-8F30A301B230", "name": "Studio Display", "width": 2560, "height": 1440 },
          "frame": { "x": 0, "y": 0, "width": 0.5, "height": 1 }
        }
      ]
    }
  ]
}
```

- `name` is not empty and unique without regard to case. A second layout with the same name, or
  one without a name, is ignored and reported as a problem of the config.
- `hotkey` is optional. A layout hotkey cannot reuse a leader, launcher, micro-app or window
  command key; in a hand-written file a micro-app or a window command on the same key wins and the
  layout's hotkey is disabled with a warning. A layout key wins over a quicklink or an
  `appHotkeys` entry with the same key. The editors refuse a key that another of them holds:
  «This key already restores layout work-laptop». Pausing Ting or recording a shortcut suspends
  layout hotkeys too.
- Each window has `app` (bundle identifier), `title` (when saved; may be empty), `index` (its
  position among the app's standard windows in the Accessibility list), `display` (`uuid`, `name`
  and the `width` and `height` of the whole display in points) and `frame`: fractions 0…1 of that
  display's visible area (without the menu bar and the Dock), `y` measured from the top. A window
  partly off its display keeps fractions below 0 or above 1.

A leader binding restores a layout by name:

```json
{ "key": "1", "label": "Work laptop", "layout": "work-laptop" }
```

In **Settings › Bindings** it is **+ › Window › Layout**. A binding to a name that has no layout
does nothing and is reported at launch: `No layout named …`. Renaming a layout in Settings renames
it in its bindings too. An older Ting keeps a `layout` binding and does not run it.

What a restore does:

- **Capture** saves every standard window of every regular app, except Ting and hidden apps.
  Minimized and full-screen windows and windows on other Spaces are left out, and so is an app that
  does not answer within 2 seconds. A window belongs to the display it overlaps most.
- **Matching** is per app. First a saved window takes the open window with exactly its title
  (not empty); each open window is used once, and equal titles pair in index order. Then the
  saved windows left take the open windows left, both in ascending `index` order.
- **Display**: the display with the same `uuid`, else one with the same `name` and size, else the
  main display. The frame is the display's visible area times the fractions; the gap and Respect
  Stage Manager do not apply. When an app refuses the size, the window keeps its position and is
  moved inside the display.
- Matched windows are un-minimized and hidden apps unhidden. Ting does not change focus, does not
  activate apps and leaves windows that are not in the layout alone.
- **Launch wait**: apps that are not running start at once, all together, without coming to the
  front. Ting looks for their windows for up to 10 seconds from the start of the restore and places
  each one as it appears. Windows of apps that already run are placed at once.
- When something fails, one toast says all of it, for example `work-laptop: Xcode is not
  installed; Google Chrome opened 1 of 3 windows`. A full success shows nothing.

Out of scope: URLs, files and launch arguments, browser tabs, editing frames in Settings, other
Spaces and full-screen windows, creating windows that are missing and closing windows outside the
layout.

## Changing the config

1. Read `config.json` and find where the change goes. Keep every other item,
   setting and the order of the file.
2. Ask the person first when the change would replace or move something:
   - the sequence is already bound;
   - a shorter part of it is an app, URL or micro-app, not a group. For example,
     Leader `t` opens Terminal, and you need Leader `t` `a`.
3. Copy the file to a backup in a temporary folder, then edit it.
4. Check the result:

   ```sh
   /Applications/Ting.app/Contents/MacOS/ting-micro check-config
   ```

   It prints `<file>: ok`, or one line per problem: JSON and format errors,
   duplicate keys, empty targets, bad URLs and `micro` ids that do not load.
   Fix every problem. With a broken file Ting keeps its last good settings,
   shows the error in its menu and in Settings, and saves nothing over the file
   until it loads again, so a change in Settings never replaces your bindings
   with the defaults. A binding or window shortcut from a newer Ting (a window
   command, a Ting window or an action this Ting does not know) is not an
   error: it loads with a warning, does not run, and is saved back unchanged.
5. Tell the person what changed and the backup path.

## Adding a micro-app with a key

1. Read `FORMAT.md` and follow its workflow: look for a library to reuse, write
   and check the file in a temporary folder, then move it into
   `~/.config/ting/micro/`.
2. Bind it: add `{"key": "…", "label": "…", "micro": "<id>"}` at the sequence the
   person asked for, creating the groups on the way. For a direct shortcut
   without the leader, add a `microHotkeys` entry instead (see above).
3. Run `ting-micro check-config`. It also checks that the micro-app id loads.
4. Tell the person that the first start shows an approval panel and that `⌘↩`
   approves the file. Name any API key or keychain item the micro-app needs.

### Worked example

> Write a new micro-app: Leader `t` `a` should translate the clipboard into German.

1. `~/.config/ting/micro/libs/translate.yaml` exists and its step has
   `id: translate`. Inherit it instead of copying the prompt. Write
   `translate-german.yaml` in a temporary folder:

   ```yaml
   format: ting.microapp/2
   inherit: translate
   id: translate-german
   name: Translate to German
   description: Translate the clipboard text into German with OpenAI.

   steps:
     - id: translate
       params:
         language: German
   ```

   Without that library, write the micro-app with its own `ai` step, or first
   move the shared steps into a new library if other translate micro-apps
   exist.
2. Check the file against the person's libraries:

   ```sh
   MICRO=/Applications/Ting.app/Contents/MacOS/ting-micro
   "$MICRO" check --libs ~/.config/ting/micro/libs "$dir/translate-german.yaml"
   ```

   Then move it into `~/.config/ting/micro/` and read `micro-errors.log`.
3. In `config.json`, the group `t` exists (`"label": "Translate"`). Key `a` is
   free there, so add:

   ```json
   { "key": "a", "label": "Translate to German", "micro": "translate-german" }
   ```

   Without a group `t`, add `{"key": "t", "label": "Translate", "items": [ … ]}`.
   If `t` is bound to something else, ask first.
4. Run `"$MICRO" check-config` until it prints `ok`.
5. Report: "Leader t a runs Translate to German. Approve it with ⌘↩ at the first
   start. It uses OPENAI_API_KEY from your shell."

Do not run the micro-app yourself to test it when it calls a paid API or changes
files; ask first. `ting-micro run` runs it without the panels and the clipboard.

## A prompt for the person

The person can start an agent with this text and add the task at the end:

```text
Change my Ting setup. Read /Applications/Ting.app/Contents/Resources/CONFIGURING.md
and follow its active profile and final check instructions. Read FORMAT.md
for micro-apps and WIDGETS.md for Widga. Use ting-widgets check for Widga. Never put API keys into files and never touch
~/Library/Application Support/Ting/.

My task:
```

**Copy Agent Prompt** in the Ting menu copies a ready text with the paths of
this Mac.

## Extended key capture

macOS ignores some keys before any app sees them: Stop, Again, Undo, Cut, Copy, Paste,
Find, Execute, Menu and Select (found on some PC, Sun and programmable keyboards) and
F21–F24. With `"extendedKeys": true` (**Settings › Keys & Launch › Extended key capture
(HID)**, off by default) Ting reads these keys straight from the keyboards through HID.
They can then be the leader, the second leader, the launcha, Clipbawd and Chatta keys,
micro-app and window hotkeys, with or without modifiers, and keys inside the menu:

```json
{
  "extendedKeys": true,
  "leader": "stop",
  "items": [{ "key": "again", "label": "Apps", "items": [] }]
}
```

Names: `execute`, `menu`, `select`, `stop`, `again`, `undo`, `cut`, `copy`, `paste`,
`find`, `f21`, `f22`, `f23`, `f24`. Reading them needs Input Monitoring: Ting asks once
when you turn the option on, and Settings shows whether it is allowed. Ting looks only for
these keys and keeps nothing it reads; other keys still go through the standard macOS
hotkey API. The keys still reach the app in front, which ignores them. With the option off,
a hotkey on one of them shows why it does not work. With Karabiner-Elements, keys it does
not remap come through its virtual keyboard as usual.
