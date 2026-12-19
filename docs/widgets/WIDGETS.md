# Configure Widga in Ting

Use the widget and micro-app folders and the checker path in the prompt.
Read existing YAML first. Keep each block in its own UTF-8 .yaml file.
Use two spaces per indentation level, kebab-case IDs and quoted hex colors.
Preserve existing layout membership, comments and settings.

Each block requires format, id, description, source and view. Put positions
only in layout.yaml. A block can specify size and its view can contain nested
views. Block IDs must be unique across the folder.

## Choosing a data source

Before writing code, briefly explain the source, dependencies, update method,
permissions and any persistent process. Proceed unless a trade-off needs a
decision. Inspect existing blocks and micro-apps in the active profile.

1. Prefer a supported built-in source (clock or Dock badges).
2. Reuse an existing micro-app when its data and update mechanism fit.
   One stream can supply multiple blocks. Keep styling and thresholds in YAML.
3. For changes that should appear immediately, prefer a reliable event
   subscription or an existing stream. Choose the simplest available tool
   that meets the latency and resource requirements. A Swift step is useful
   when a native API avoids polling or extra dependencies.
4. Poll only when reliable notifications are unavailable or too costly.
   Pick an interval appropriate to the data. Add a fallback timer only for
   a specific failure mode and explain why it is needed.

For example, to show the keyboard input source, use an existing suitable
stream or subscribe to macOS input source changes in a `mode: stream` micro-app.
Register the observer before reading the initial state to avoid missing a
switch. Emit the initial value immediately, then flush a new line only when
the value changes. A one-second timer can leave the label a second behind.

## Working clock example

Save this as clock.yaml in the widget folder.

```yaml
format: ting.widga.block/1
id: clock
description: Local time
source:
  system: clock
size:
  width: 90
  height: 26
view:
  text: "{time}"
  fontSize: 13
  fontWeight: medium
  foreground: "#FFFFFF"
  background: "#252935EB"
  radius: 8
  padding: 5
```

In an empty folder, save this as layout.yaml alongside clock.yaml.

```yaml
format: ting.widga.layer/1
widgets:
  - id: middle
    relativeTo: screen:top
    anchor: top
    level: statusBar
    offset: [0, 29]
    content: [clock]
```

Check the folder. The checker should report clock as placed. A clock needs
no micro-app, approval or Accessibility access. Tell the user to enable
Use Widga in Settings → Widga if it is off.

## Visibility in Selecta and Launcha

To let Launcha toggle a widget, add `launcha: true` to that widget in
`layout.yaml` (for example, under `- id: middle` above). It defaults to
`false`. Search by widget ID, `widga` or `widget`. This works for roots
and children independently. Disabled widgets and their descendants are
excluded. Hidden widgets remain searchable. Toggling a child under a
hidden parent changes its own switch and takes effect when the parent returns.

Launcha uses the same visibility switch as Selecta. It does not launch a
micro-app or grant approval. Keep source-only micro-apps out of search with
`hidden: true` in their own YAML. Review locked sources in Settings → Micro-apps.

When requested, add a Selecta binding in Settings → Bindings → Toggle Widget
or add an item such as {"key":"m","label":"Middle","widget":"middle"}
to an existing group in config.json. Check the key is free in that group.
Use the widget ID from layout.yaml. A block ID is not a target.
The binding hides or restores that widget and its descendants. Use
{"key":"w","label":"All widgets","widget":"widga"} for a global toggle.
There are no wildcards. Hiding keeps sources running, preserves individual
choices under hidden parents and never enables a disabled widget.
Ting remembers visibility until it quits, including across resident restarts.

For a micro-app launched from Ting, use the `widga` step in `FORMAT.md`.
It takes a literal `widget` ID or `widga` and an `action` of `show`, `hide`,
`toggle` or `status`. Showing a child leaves hidden parents hidden.
Keep control steps out of background sources. Use `hidden: true` on
source-only micro-apps to omit them from Launcha. This flag has no effect
on widget visibility or scheduling.

In **Drag Widgets**, hold **⌥ Option** to reveal hidden blocks. A crossed-out
eye marks each temporary reveal. Selecta-hidden widgets show their data.
Blocks collapsed by a hidden style show their ID because they skip binding.
A tree that cannot fit beside the notch gets a temporary drag target below
it. Disabled widgets stay off. Releasing Option restores normal visibility
after any drag in progress. Holding Option alone never edits the layout.

## Background checks and a dashboard on demand

Keep the widget enabled and hide it with Selecta. Its approved sources keep
running while Ting and Widga are active. Show it again to see the latest
results without waiting for the next check. Disabling the last widget using
a block releases its subscription. Selecta visibility resets when Ting quits.

For example, a micro-app can read job states from a service with an HTTP GET
and return `{"backup":"ok","sync":"running"}`. Set `interval: 5m` on the
block's source. To display both states in one row, use the following view.

```yaml
view:
  text: "Backup {backup} · Sync {sync}"
  rules:
    - when:
        backup: failed
      style: critical
    - when:
        sync: failed
      style: critical
```

For an exception-only display, add this rule to the same list. Leave the
widget visible in Selecta so problems can appear automatically.

```yaml
    - when:
        backup: ok
        sync: ok
      style: hidden
```

A job reporting `failed` is a valid result. If the check itself fails, Widga
uses its normal error markings. Include a timestamp in the source data if
freshness matters. The dashboard shows the latest snapshot, with no run history.

Use intervals only for the finite steps listed under **Data and rendering**.
The first check is due on subscription. The next interval starts when the
previous run finishes. Failed runs double the delay up to eight times the
interval. A successful run restores the normal delay. There is no wall-clock
schedule or replay of missed runs. A command, Python or Swift program can run once, at an
interval or as a stream. Only a stream manages its own timing. Never add a hidden background task without explaining what
will keep running and how to stop it.

## Linked widgets

The following example assumes clock, job and weather already exist.
Merge changes into the existing widgets list. Keep IDs unique and omit
entries for absent blocks. Each block may appear once per widget.

```yaml
format: ting.widga.layer/1
notch:
  gap: 8
  tieBreakDirection: right
widgets:
  - id: middle
    relativeTo: screen:top
    anchor: top
    level: statusBar
    offset: [0, 29]
    content: [clock]
  - id: jobs
    relativeTo: widget:middle:left
    anchor: right
    offset: [-5, 0]
    content: [job]
  - id: details
    relativeTo: widget:jobs:job:bottom:left
    anchor: top:left
    axis: vertical
    offset: [0, 5]
    content: [weather]
```

Every widget requires a unique kebab-case id, relativeTo, anchor and a
nonempty content list of block IDs. A widget is only as large as its contents. Use
screen:POINT for the primary display or visibleFrame:POINT for its usable
area. Use widget:WIDGET:POINT for the whole widget and
widget:WIDGET:BLOCK:POINT for a block within it. For example,
widget:middle:left:center targets the left edge of middle, while
widget:middle:clock:center targets the center of its clock.
Widget IDs, block IDs and custom style names share these reserved words
— widga, widget, block, screen, visibleFrame, top, bottom, left, right,
center and hidden. Only exact matches are reserved. Names such as left-clock
are valid. Micro-app IDs are independent.

Each instance has its own window and moves with its own tree. Settings
lists widgets beneath their anchors. A widget switch disables its entire
branch and preserves the children's switch values. A repeated block shares
one subscription and one Errors setting across all enabled copies.
Edit Content changes one widget's ordered list. Keep any block that another
widget references until you change that reference.
Forward references work. Cycles are errors.

Ting matches the widget's own anchor to the target point and adds
offset [dx, dy] in points, positive right and down. Both points accept
center, top, bottom, left, right or a vertical and horizontal pair in
either order. For example top and center:top are equivalent. To put a row
left of a clock, match the row's right anchor to the clock's left point.
Use offset [-5, 0] for five points between them. Never subtract half the
display width to center a row.

Blocks run in visual order from left to right (axis: horizontal, default)
or top to bottom (axis: vertical). The nonnegative gap applies only between
visible blocks. Defaults are gap 0 and offset [0, 0]. Hidden blocks collapse
along the axis and retain their declared cross dimension or the row or
column's cross dimension. A root stays within its reference area when it
fits. Descendants can extend outside it. Levels normal, floating and
statusBar are inherited, defaulting to floating. The optional top-level notch map above shows the defaults for all widgets.
Omitting it keeps automatic avoidance enabled. On a display without a
cutout, positions are unchanged.

A widget entering the cutout or its horizontal gap (8 points by default)
moves as a unit to the nearest side where it fits horizontally. A dependent
widget also avoids overlapping its immediate parent when moving, even
when anchored to a block. Only equal distances use tieBreakDirection
(left or right). Children follow the adjusted position. If neither side
fits, that widget and its descendants stay hidden while sources keep
running. Automatic shifts never change the saved offsets.

Malformed layouts stop the resident until repaired. Update related references at
once and preserve unrelated membership and comments.

## Data and rendering

The native clock supplies local HH:mm:ss in {time}. To use an existing
ting.microapp/2 program, replace the entire source mapping with the following
example and bind the view to the fields in its result.

```yaml
source:
  micro: weather-sample
  interval: 15m
  decode: json
```

A finite micro-app runs once unless interval specifies a positive whole
number of seconds, minutes or hours such as 30s, 15m or 1h. Use input: none.
Every parameter must have required: false and a default in the micro-app.
Omit params and onError in block files. Finite pipelines accept `command`,
`python`, `swift`, `text`, `json`, `call` and bodyless HTTP GET or HEAD.
These rules also apply inside libraries. Omit explicit `tools`, interactive
steps, clipboard and application output, context and Keychain references.
Use only input, step and parameter variables in Ting templates. The user
reviews the full program and its libraries in Settings → Micro-apps.

## Choosing between a finite run and a stream

For an occasional independent reading, use a program that prints one result
and exits. With `interval`, Widga starts it again after the previous run
finishes and the interval elapses. There is no waiting program between runs.
Omit `interval` to run once per subscription. Use `mode: stream` instead for
event subscriptions, persistent connections or measurements that need the
previous sample. Never combine `interval` with `mode: stream`.

For example, save this as `uptime-minutes.yaml` in the micro-app folder.

```yaml
format: ting.microapp/2
id: uptime-minutes
description: Read system uptime in whole minutes and exit
input: none
steps:
  - swift: |
      import Foundation
      print(Int(ProcessInfo.processInfo.systemUptime / 60))
```

Use this source and view in a block and place the block in `layout.yaml`.

```yaml
format: ting.widga.block/1
id: uptime
description: System uptime
source:
  micro: uptime-minutes
  interval: 1m
  decode: text
view:
  text: "Up {value} min"
```

The final output of a finite pipeline is one snapshot, even if it spans
multiple lines. Include compilation time when choosing a Swift timeout.
A missing interpreter, missing developer tools or Swift build error pauses
automatic retries for all pending blocks using that micro-app, even with
different intervals. Fix the issue and use Reload. A new subscription to
the same micro-app also retries it and updates the paused blocks.
Completed one-shot blocks stay idle. A program that never exits
will hit the timeout, even if it prints several lines.

Approved code runs with the user's permissions. An enabled block can run it
repeatedly even while hidden. Explain side effects before adding a schedule.
Do not start a second timer or leave a child running in a finite program.

## Binding the output

Use decode: text for {value}, json for paths such as {city} and {items.0.name},
or auto for JSON objects and arrays with a plain text fallback. Use {.} for
the entire result. Missing fields are binding errors. Null renders as empty
text. Double braces escape literal braces.

Each view has one of text, icon (SF Symbol), spacer: true or layout
(horizontal or vertical with children and optional gap). Nest at most 32
levels. A spacer yields to text. Use size.width and size.height for the
outer box including padding. Each dimension accepts auto or positive points.
Optional bounds are minWidth, maxWidth, minHeight and maxHeight. Use the
same height across a row. Explicit auto clears a fixed preset dimension.

## Continuous updates

For a long-lived program use this source, omitting interval.

```yaml
source:
  micro: sample-job
  mode: stream
  decode: json
```

Use one ting.microapp/2 command, python or swift step with input: none. Omit
parameters, env, stdin, step timeouts and pipeline stream flags. The flag
stream: true connects micro-app steps and does not enable Widga streams. Each
nonempty UTF-8 stdout line is a complete new snapshot up to 1 MiB.
Flush records and keep diagnostics off stdout. Bind {label} to a line
like {"label":"Running"}. Share the same micro ID across widgets to reuse
one process. The last disabled subscriber stops it. A quiet source stays
alive. An exited source retries with delays from one to thirty seconds.

A swift step takes one literal Swift source file. The first run requires
Xcode or Command Line Tools. Ting caches the optimized executable. Use
FileHandle.standardOutput.write with newline-terminated Data or call
fflush(stdout) after print. If Apple's developer tools are missing, use Install… in Settings → Widga.
After installation, click Reload. A missing interpreter or a failed build
pauses the shared stream until Reload, a source change or disabling and
re-enabling all subscribers. Adding another block to a paused stream
shows the same error. A compiler timeout also pauses scheduled runs so
earlier steps do not repeat. A timeout after launch follows normal retry rules.

The user can choose Review… in Settings → Micro-apps. Approval is
shared across Ting. Enabled blocks can start approved programs automatically.
Unapproved blocks display a yellow lock. Revoke affects all blocks using
the micro-app and future interactive runs. Code and library changes require
review. Mode and interval changes keep approval.
Programs can run external tools with the user's account permissions.
Never edit the approval store or start programs to validate the layout.

## Dock badges

Use a bundle identifier to select a Dock item. No micro-app is required.
The default interval is five seconds. Widgets due together share one Dock
read. Ting uses its existing Accessibility permission. If needed, the user
can choose Allow… from the Accessibility row in Widga settings.

```yaml
format: ting.widga.block/1
id: mail
description: Mail Dock badge
source:
  system: badges
  bundleID: com.apple.mail
view:
  text: "Mail {label}"
  style: badge
  rules:
    - when:
        hasBadge: false
      style: hidden
```

Fields include bundleID, name, label, count and hasBadge. The label retains
symbols and suffixes such as 99+. The count extracts digits and defaults to
zero. Test hasBadge to preserve nonnumeric labels. If an installed app is
absent from a successful Dock scan, its label is empty. An unresolved bundle
ID, ambiguous match or failed label read reports an update error for that
widget. Missing Accessibility access affects every Dock widget.

## Presets and conditions

Define the badge preset in styles.yaml beside layout.yaml. Merge into any
existing styles map and preserve unrelated entries.

```yaml
format: ting.widget.styles/1
styles:
  badge:
    height: 26
    padding: [0, 9]
    radius: 8
    foreground: "#E2ECFF"
    background: "#243657"
  selected:
    border: "#72E5D1"
    borderWidth: 1.5
```

Built-ins include default, muted, accent, success, warning, critical and
hidden. The reserved names above apply to custom styles. The root receives default first. A named
style, inline properties and matching rules override it in order. Children
inherit typography and foreground. Set padding to a single number or
[vertical, horizontal]. Width and height are in points, from 1 to 8192. Root size overrides
the style, including explicit auto. A border is drawn inside the node.
Use font, fontSize (at least 1), fontWeight (regular, medium, semibold or
bold), foreground, background, opacity (0 to 1), radius, padding, width,
height, border and borderWidth (default 1). Colors accept #RRGGBB or
#RRGGBBAA. Quote them to preserve the leading #.

Each rule requires a nonempty when map and a named style or inline
properties. All top-level fields must match. A list accepts any listed
value. Quote numeric workspace IDs when the source emits strings.
For numeric JSON fields, use a map with one unquoted numeric bound.
`gte` means greater than or equal to the threshold. `lt` means strictly
less. Strings, booleans and missing fields never match numeric bounds.
Keep measurements in the source and thresholds in the block. For example,
show a warning from 50% and override it with critical styling from 85%.

```yaml
view:
  text: "CPU {cpu}%"
  rules:
    - when:
        cpu:
          gte: 50
      style: warning
    - when:
        cpu:
          gte: 85
      style: critical
```

Use a fixed width on each workspace to prevent movement on focus changes.

```yaml
view:
  layout: horizontal
  gap: 4
  children:
    - text: "1"
      width: 24
      height: 24
      rules:
        - when:
            active: "1"
          style: selected
```

A hidden node occupies no space. A hidden block continues receiving data.
On update failure, Widga marks the last visible result with orange hatching
or shows a red placeholder if the latest result was hidden or missing.
Missing Accessibility access uses red hatching. The next successful update
restores the normal rules, even for identical data. The per-block Errors
switch suppresses these marks while preserving the status in Settings.
The last disabled copy releases the subscription.

## Verify installed changes

Run `ting-micro check` with the active libraries for each changed micro-app.
After installation, run the complete `ting-widgets check --folder` command
from the prompt, including the actual `--micro-dir` and configured timeout.
Do this even if only a referenced micro-app changed. Never merge profiles for
validation. If the folder is absent and every source is built in, omit
`--micro-dir`. Also run `ting-micro check-config` if the config changed.

Require exit code zero and check that each block requested on screen says
`placed`. Confirm the target widget and order in `layout.yaml`. For example,
to add a block immediately right of `quota` in an existing horizontal row,
insert its ID immediately after `quota` in that row's `content`. Preserve the
other entries. A block can be placed in multiple widgets.

Report the checks and any remaining steps in Settings → Widga or Settings →
Micro-apps → Review. Static validation checks syntax and references. It
cannot confirm visibility, permissions, live results or latency.
