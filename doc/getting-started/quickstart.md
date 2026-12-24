# Quickstart

A three-step walkthrough from zero to driving the bundled `example/` Flutter app with a snapshot, a tap and a screenshot through the tapir CLI.

Prerequisites: Flutter 3.47 or newer (Dart 3.13, the package and example floor) and a clone of the repository. The `example/` app already calls `TapirPlugin.install()` inside `!kReleaseMode` and resolves `tapir` from the parent directory. To drive your own app instead, follow [Installation](installation.md) first.

- [1. Start the example app and capture a snapshot](#1-start-the-example-app)
- [2. Tap a widget using its ref token](#2-tap-a-widget)
- [3. Capture a screenshot](#3-capture-a-screenshot)
- [Gotchas](#gotchas)
- [Related Documentation](#related-documentation)

---

<a name="1-start-the-example-app"></a>
## 1. Start the example app and capture a snapshot

Start the app through dowel, so the session (the VM Service URI every `tapir:*` command dials) is recorded. Start it on `flutter-tester`, the windowless device that ships with the Flutter SDK: no window, no browser, nothing else to download, debug builds only. It starts at 800 by 600 at ratio 3, so set a size first:

```bash
cd example
flutter pub get
dart run tapir start --device=flutter-tester
dart run tapir tapir:resize_viewport --width=375 --height=812 --dpr=2
```

Resize again for each other width you need. A test that can run on the tester runs only there, and what it could not show goes in your report as not covered. The app runs with `FLUTTER_TEST=true` and reads as android until `tapir:device_profile --preset=<name>` sets a platform; real `dart:io` network calls and asset fonts work.

Use Chrome instead only when you want it, or when the thing under test cannot run on the tester: URLs and deep links, browser Back, `kIsWeb` branches (false on the tester), web-only or native plugins, a profile build. A headless Chrome opens no window and steals no focus:

```bash
dart run tapir start --device=chrome --cdp-port=9222 --headless
```

`--headless` needs a dowel that lists it in `start --help`; leave it out otherwise. The other starts, pick one:

```bash
dart run tapir start --device=chrome --cdp-port=9222   # a window you can watch
dart run tapir start --device=chrome                   # a window where tapir_evaluate works
dart run tapir start --device=macos                    # the desktop app, without the two web flags
```

A `--cdp-port` session runs flutter on the `web-server` device, which cannot evaluate: `tapir_evaluate` and `dowel tinker` return an error there (dowel 1.0.4 and newer says why in one line). Leave `--cdp-port` out when you need to evaluate.

A dowel whose `start --help` lists `--sound` starts macOS and web apps muted; pass `--sound` to hear them. iOS simulators, Android emulators and web speech synthesis are not muted.

In Chrome, never open the app's URL in a second browser while tapir drives it: the debug service waits for every connected page, so `tapir:*` calls time out after about 11 s, or tapir drives the other browser.

Once the app is up, run `tapir:snap` in the same directory to walk the live Semantics tree. The example has many widgets, so narrow the walk with `--grep` to the counter button:

```bash
dart run tapir tapir:snap --grep=Counter
```

The command connects to the running app via the VM Service and prints the snapshot to stdout. An illustrative output (ancestor lines trimmed):

```yaml
- button "Counter: 0" [ref=e1]
```

Each interactive node carries a `[ref=eN]` token (here `e1`). Tokens are tied to the snapshot that issued them: a node that appears again in a later `tapir:snap` may keep its token, a node that was rebuilt gets a new one, so read the refs from the latest snapshot. They are what you pass to action commands in the next step.

---

<a name="2-tap-a-widget"></a>
## 2. Tap a widget using its ref token

Pass the ref token from the snapshot to `tapir:tap`:

```bash
dart run tapir tapir:tap --ref=e1
```

The extension looks up `e1` in the snapshot registry, runs the actionability gate (see [Reference: Actionability gate](../reference/actionability-gate.md): the widget must be enabled, have a non-zero rect, be on-viewport, stable, and receive pointer events), then synthesises a pointer-down and pointer-up pair at the widget's centre. The app responds as if a real user tapped the button.

A successful tap prints one line:

```
✓ Tapped e1
```

When no measured field of the tapped control changed (its label, value, enabled, checked and toggled flags, and its route name) and no route change was detected, the line reads `Tapped e1 (target unchanged)`; whenever the top route of the root navigator, or of the navigator that holds the control, changed (a dialog, sheet or page opened or closed there) it reads `Tapped e1 (route changed; run tapir:snap to see it)`; a route pushed on a different nested navigator is not seen, so take a `tapir:snap` before retrying a tap that reads `(target unchanged)`. Add `--json` for the full envelope, which carries the `effect` block.

If the widget fails the actionability gate, the command exits with an error message:

```
Widget ref=e1 is not actionable: not enabled
```

Re-snap after a tap to confirm the UI updated. The refreshed snapshot shows the button as `Counter: 1`; read its ref again, because it may or may not match the earlier one:

```bash
dart run tapir tapir:snap --grep=Counter
```

---

<a name="3-capture-a-screenshot"></a>
## 3. Capture a screenshot

Capture an image of the current viewport to verify the app state visually or to save a baseline:

```bash
dart run tapir tapir:screenshot --output=counter_after_tap.png
```

On `flutter-tester` and on a native target the command asks the app's `RepaintBoundary` for a frame, at two image pixels per logical pixel; on web with `--cdp-port` it captures through Chrome DevTools Protocol. The file lands relative to your current working directory, and the format follows the `--output` extension.

Expected output:

```
✓ Wrote 48213 bytes (47.1 KB, png) to counter_after_tap.png
```

Open the file to confirm the button reads `Counter: 1`. You now have the full snap, tap and screenshot loop working end to end. Stop the app with `dart run tapir stop`.

---

<a name="gotchas"></a>
## Gotchas

| Mistake | Fix |
|:--------|:----|
| Running `flutter run` by hand, then `tapir:snap` finds no app. | Start the app with `dart run tapir start`, which records the session the `tapir:*` commands dial. |
| `start --device=flutter-tester` exits 1 with `exited before announcing a VM Service URI`. | Read the `flutter-dev.log` it names. A `MissingPluginException` means `main()` awaits a native plugin, which has no implementation on the tester: use Chrome. A compile error fails on any device: fix it. |
| Tapping an `eN` ref from an earlier snapshot after the screen changed. | Re-snap and use the ref from that snapshot, or mint a `qN` handle with `tapir:find` that survives rebuilds. |
| The web screenshot hangs or returns an error. | Start with `--cdp-port=<port>` so the CLI captures through Chrome DevTools Protocol. |
| `tapir:*` calls time out after about 11 s on the web, or act on another window. | Close every other browser that has the app's URL open: the debug service waits for every connected page. |
| The tap printed `target unchanged`. | No measured change: the label, value, enabled, checked and toggled flags of the target's own subtree, its route name, and the top route of the root navigator or of the one holding the target all stayed the same; that does not prove the handler did not fire. Re-snap and check the intended result before retrying. |

<a name="related-documentation"></a>
## Related Documentation

- [Commands](../commands/index.md): every `tapir:*` command with its flags.
- [MCP setup](../mcp/setup.md): let Claude Code or Cursor call the tapir tools directly during a conversation.
- [Magic integration](../plugins/magic-integration.md) and [Wind integration](../plugins/wind-integration.md): enrich snapshots with framework-specific metadata (`MagicTapirIntegration.install()`, `Wind.installDebugResolver()`).
- [Reference: Actionability gate](../reference/actionability-gate.md): how tapir decides whether a widget is safe to interact with.
