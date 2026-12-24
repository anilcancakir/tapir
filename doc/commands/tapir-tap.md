# tapir:tap

Synthesise a tap at the widget named by a label, a key or a ref token.

`tapir:tap` is the primary action command: name the control with `--find=<label>` or `--find-key=<key>` and tap it in one call, or pass an `eN` ref from `tapir:snap` when you had to discover what is on screen. The handler routes through the actionability gate (defunct, enabled, zero rect, off-viewport, stable, receives events) before the pointer event leaves the VM. A gate failure throws `TapirActionabilityException` and surfaces as a structured error; the agent re-snaps or re-finds rather than silently retrying.

- [Synopsis](#synopsis)
- [Arguments](#arguments)
- [Returns](#returns)
- [Waiting for the result](#waiting-for-the-result)
- [Actionability gate](#actionability-gate)
- [Examples](#examples)
- [Related Documentation](#related-documentation)

<a name="synopsis"></a>
## Synopsis

```
dart run tapir tapir:tap (--find=<label> | --find-key=<key> | --ref=<eN|qN>)
                                   [--includeSnapshot]
                                   [--snapshot=full|diff|none]
                                   [--[no-]checkStable]
                                   [--[no-]checkReceivesEvents]
                                   [--[no-]retarget]
                                   [--until=<text>]
                                   [--untilTimeoutMs=<n>]
```

`tapir:tap` requires a running Flutter session (`CommandBoot.connected`). It dials the VM Service URI, calls `ext.tapir.tap`, and prints a one-line summary, or the JSON response with `--json` or `--includeSnapshot` (with `--until`, `--includeSnapshot` prints the summary and then the tree).

The pointer is dispatched at the target's LIVE centre: the handler re-resolves the element's current bounding rect immediately after the actionability gate passes (falling back to the cached snapshot rect only for slivers / detached render objects), so a tap still lands on a button whose host rebuilt it into a shifted slot between `tapir:snap` and `tapir:tap`.

---

<a name="arguments"></a>
## Arguments

| Option | Type | Default | Required | Description |
|:--------|:------|:---------|:----------|:-------------|
| `--ref` | string | (none) | one target | Snapshot ref token (e.g. `e1` from a prior `tapir:snap`, or `q1` from a prior `tapir:find`). An empty value counts as not given. |
| `--find` | string | (none) | one target | Label of the widget, matched exactly; sent as `ref: "text=<label>"`. An empty value is an error. |
| `--find-key` | string | (none) | one target | `Key` of the widget; sent as `ref: "key=<value>"`. An empty value is an error. |
| `--includeSnapshot` | flag | `false` | no | Embed the post-tap snapshot YAML in the response. Useful when the tap is expected to trigger a navigation or modal and the next agent step needs the fresh tree. |
| `--snapshot` | `full`, `diff` or `none` | (none) | no | Print the post-tap snapshot after the one-line summary and override `--includeSnapshot`. `full` is the whole tree; `diff` is only the lines the tap changed since your last unfiltered snapshot (a `tapir:snap` or an earlier action), as `- old` then `+ new` per changed row, `+ ` for an added row, `- ` for a removed one, and a `(K of N lines changed)` footer; `none` prints nothing. With no baseline yet, `diff` returns the full text. Over MCP this is the `snapshot` enum on `tapir_tap`. |
| `--checkStable` | flag | `true` | no | Run the Stable (2-frame rect-unchanged) actionability gate. Disable when targeting an animating widget that intentionally rebuilds across frames. |
| `--checkReceivesEvents` | flag | `true` | no | Run the Receives-Events (front-most hit-test) actionability gate. Disable when targeting a widget that is intentionally occluded by an overlay you also want to interact with. |
| `--retarget` | flag | `true` | no | Send a tap on a merged boundary to its one labelled control. `--no-retarget` taps the boundary centre (see below). |
| `--until` | string | (none) | no | After the tap, wait for a `Text` whose data equals this value on the active route, and exit `1` when it does not appear (see [Waiting for the result](#waiting-for-the-result)). An empty value counts as not given. |
| `--untilTimeoutMs` | int | `3000` | no | Timeout in milliseconds for `--until`. Ignored when `--until` is not set. |

Give exactly one of `--ref`, `--find` and `--find-key`: none, or more than one, exits `1` before the VM Service call. How a selector matches is in [The `ref` parameter](../mcp/tool-reference.md#the-ref-parameter).

The two `check*` flags default to `true`. Disable them with the inverted form (`--no-checkStable`, `--no-checkReceivesEvents`) when the target genuinely should not be subject to that precondition.

---

<a name="returns"></a>
## Returns

`tapir:tap` returns an integer exit code via `Future<int>`:

| Exit code | Meaning |
|:-----------|:---------|
| `0` | Tap synthesised. The handler emits either `Tapped <ref>` (default) or the full JSON envelope when `--includeSnapshot` is set. |
| `1` | No target, more than one, or an empty `--find` / `--find-key` (CLI-side guard fires before the VM Service call); or the tap was sent and the `--until` text did not appear. |
| non-zero | VM Service handler returned `ServiceExtensionResponse.error`. Common causes: ref not found in the registry, actionability gate failure, no running app at the recorded URI. |

**Success envelope (default, `--includeSnapshot` off):**

```
✓ Tapped e2
```

When the `effect` block reports no change on the target, the one-line form says so
rather than claiming a plain success, and names a route change when there was one:

```
✓ Tapped e2 (target unchanged)
✓ Tapped e9 (route changed; run tapir:snap to see it)
```

**Success envelope (`--includeSnapshot` on):**

```json
{
  "snapshot": "- text \"Welcome\"\n- button \"Continue\" [ref=e2]\n...",
  "ref": "e2"
}
```

**The `effect` block, on every response:**

```json
{
  "ref": "e2",
  "effect": { "kind": "treeChanged", "changed": true }
}
```

`changed` is `true` when a measured field differed after the tap, `false` when none did. The measured fields are the label, value, enabled flag, checked flag and toggled flag of every node in the target's own semantics subtree, plus the name of its enclosing route; any other semantics property (a selected flag, say) is not compared, so a tap that changes only that reads `false`. The signal is deliberately scoped to the TARGET rather than the whole tree, so unrelated background churn does not read as "something happened", and a counter button whose own label increments does.

A dialog, bottom sheet, menu or pushed page is a new route over the target, so on its own it leaves `changed` at `false`. The block then carries `routeChanged: true`, set when the top route (pushed or popped) changed on the root navigator or on the navigator that holds the tapped widget, such as a go_router `ShellRoute` navigator; the key is absent otherwise. The two are independent: a tap that updates its own label and opens a dialog reports `changed: true` and `routeChanged: true`, and the summary names the route change whenever `routeChanged` is set:

```json
{ "ref": "e9", "effect": { "kind": "treeChanged", "changed": false, "routeChanged": true } }
```

`changed: false` without `routeChanged` means no measured change: none of the fields above moved, and neither did the top routes of the root navigator and of the one holding the target. It is not proof that the handler did not fire: a route pushed on a different nested navigator, a handler that updates state elsewhere on the screen, one that changes an unmeasured semantics property, or one that has no semantic effect also reads that way. Check the intended result with `tapir:snap` or `tapir:get_routes` before retrying, because a tap is not safe to repeat blindly.

<a name="waiting-for-the-result"></a>
### Waiting for the result

`--until=<text>` reads whether the text is on screen before the tap, taps, then polls for it. The search covers the active route(s) only: a route covered by another one and an `Offstage` subtree do not count, whereas `tapir:wait_for` searches the whole tree. The snapshot, when asked for, is taken after the wait. `tapir:fill`, `tapir:press_key` and `tapir:navigate` take the same two options. The response adds two keys, only when `until` was given:

| Key | Meaning |
|:-----|:---------|
| `untilMatched` | `true` when the text was found in time. |
| `alreadyPresent` | `true` when the text was on screen before the action, so a match proves nothing. |

| Outcome | Exit | stderr |
|:---------|:------|:--------|
| Found | `0` | nothing |
| Found, but it was there before | `0` | a warning that the match proves nothing |
| Not found in time | `1` | `tap done, but "Saved" did not appear; do not repeat the action, take a snapshot` |
| No `untilMatched` in the response | `1` | the same line, and one saying that the app runs an older tapir |

`--json` prints the response on stdout and keeps the exit code and the stderr line. A miss is a verdict, not a failed tap: the tap was sent, so sending it again can act twice.

### Other outcomes

**Stale `eN` refs.** When the widget behind an `eN` ref was rebuilt since the snapshot, the tap relocates it by the label and index the snapshot bound to the ref, provided the live tree has the same number of nodes with that label. The response then lists the ref: `"reresolved": ["e2"]`. With a different count the ref fails as `defunct (element no longer mounted)` and the agent re-snaps. The bound query has no role, so a node of another role with the same label in the same position could be matched.

**A merge boundary taps its own control (#60).** A `MergeSemantics` boundary (a player, a row or a card that merges a label and a button) taps at its own centre, which can belong to another handler (a full-frame stage that pauses on any tap) while the gate still reports `confirmed`. When exactly one labelled control owns the merged label (a `Semantics` whose label is part of it, with an `onTap` or `button`) and a hit test at its centre reaches it, the pointer goes there and the response carries `"retargeted": {"from": {"x", "y"}, "to": {"x", "y"}, "ownerRect": {"left", "top", "width", "height"}}`; the summary says `Tapped e7 on its control at (x, y), not the merged centre (x, y)`. When the centre had a tap handler of its own (a stage or a row that opens) the response adds `"centreHandled": true` inside `retargeted` and the summary names `--no-retarget`: pass `--no-retarget` to tap that handler instead of the control.

When that is not safe (several labelled candidates, or the control is covered by something else or lies outside the viewport) the tap stays at the centre and the response carries `"tapPointOutsideOwner": {"ownerRect": {...}, "point": {"x", "y"}}`, with one warning line on stderr naming both. Treat it as "this tap may have hit something else": check the result with `tapir:snap`, or target the control's own ref. The gate is unchanged. `tapir:snap` and `tapir:observe` show the control's rect before any tap (`tapOwner`). Only `tap` retargets; `hover`, `double_click`, `right_click`, `triple_click` and `drag` still use the centre.

**Hidden window.** A hidden or minimised desktop app is woken before the tap and the response carries `"framesForced": true`; a tap against a window that cannot be woken carries a `warnings` block instead. On a web session started with `--cdp-port`, the CLI sends CDP `Page.bringToFront` once when the answer carries a web `warnings` block (or the call fails and the tab reports `hidden`). A tap is never repeated, because its gesture may already have fired: a stderr notice tells you to run `tapir:snap` to see what it did. See [Frame production](../reference/frame-production.md).

**Error envelope (actionability gate failure):**

The message format is `Widget ref=<ref> is not actionable: <reason>` where `<reason>` is one of `defunct (...)`, `not enabled`, `zero rect`, `off-viewport (rect=..., viewport=...)`, `not stable (rect changed by Xpx)`, or `obscured by other widget (top=...)`. The agent branches by substring-matching on `<reason>`; the full vocabulary is documented under [Reference: Actionability gate](../reference/actionability-gate.md#failure-reason-substrings).

---

<a name="actionability-gate"></a>
## Actionability gate

The actionability gate runs six preconditions in order: defunct (Step 0, preflight: render-object still attached), enabled (Tristate.isFalse fails), zero-rect (zero width or height), off-viewport (auto-`showOnScreen` first when a Scrollable ancestor exists), stable (2-frame rect drift ≤ 0.5px; opt out via `--no-checkStable`), and receives-events (hit-test path includes the target or descendant; opt out via `--no-checkReceivesEvents`). The full reference lives at [Reference: Actionability gate](../reference/actionability-gate.md).

Two of the six run only while their CLI flags are enabled (both default to on):

- `checkStable`: the rect is unchanged across two consecutive frames.
- `checkReceivesEvents`: the hit-test at the rect centre resolves to the target widget (that is, no overlay is intercepting the tap).

See [Reference: Actionability gate](../reference/actionability-gate.md) for the full ordering rationale and how new preconditions can be appended without breaking pinned agent prompts.

---

<a name="examples"></a>
## Examples

### 1. Tap a button by its label

```bash
dart run tapir tapir:tap --find="Continue"
```

Expected output (illustrative):

```
✓ Tapped text=Continue
```

When the label is unknown or several controls share it, discover the ref first:

```bash
dart run tapir tapir:snap > /tmp/snap.yaml
# locate the button's eN in /tmp/snap.yaml
dart run tapir tapir:tap --ref=e2
```

Expected output (illustrative):

```
✓ Tapped e2
```

### 2. Tap and capture the post-tap tree in one round trip

```bash
dart run tapir tapir:tap --ref=e2 --includeSnapshot
```

Expected output (illustrative; abbreviated):

```json
{"snapshot":"- text \"Detail page\"\n...","ref":"e2"}
```

### 3. Tap an intentionally-animating widget

```bash
dart run tapir tapir:tap --ref=e5 --no-checkStable
```

Skips the 2-frame stable check for an animating loader / shimmer / spinner that the agent legitimately wants to interact with.

### 4. Read whether the tap had an observable effect

```bash
dart run tapir tapir:tap --ref=e2 --includeSnapshot
```

Expected output (illustrative):

```json
{"ref":"e2","effect":{"kind":"treeChanged","changed":true},"snapshot":"..."}
```

No flag is needed: the block is on every response. Use it as a post-condition assertion in agent-driven flows, and read it before concluding the app is broken.

### 5. Tap and wait for the expected text to appear

```bash
dart run tapir tapir:tap --ref=e2 --until="Welcome back"
```

Expected output (illustrative):

```
✓ Tapped e2 (route changed; run tapir:snap to see it)
```

Exit `0` means a `Text("Welcome back")` was found on the active route within 3000 ms. When it never shows, the summary is followed by the error and the exit code is `1`:

```
tap done, but "Welcome back" did not appear; do not repeat the action, take a snapshot
```

---

<a name="related-documentation"></a>
## Related Documentation

- [tapir:snap](tapir-snap.md): discover what is on screen and get `eN` refs.
- [tapir:find](tapir-find.md): mint a re-resolvable `qN` handle that survives rebuilds; pass it as `--ref=q1`.
- [tapir:observe](tapir-observe.md): structured candidate list when the agent needs more than the raw Semantics tree.
- [Reference: Actionability gate](../reference/actionability-gate.md): full ordering and message format the agent branches on.
