# tapir:perf_cpu

Report what kept the UI isolate busy, when and for how long, from the VM's own CPU samples. Frame timings cannot say it: work outside frames (a database read in a timer or a response callback) makes the next frame late and shows in no frame's build time.

- [Synopsis](#synopsis)
- [Windows](#windows)
- [How it reads the samples](#how-it-reads-the-samples)
- [Returns](#returns)
- [Limits](#limits)
- [Related Documentation](#related-documentation)

<a name="synopsis"></a>
## Synopsis

```
dart run tapir tapir:perf_cpu [--duration=<seconds> | --from-start | --input=<file>]
    [--out=<file>] [--budget-ms=16.7] [--limit=10] [--json]
```

It calls the VM Service's `getCpuSamples` on the app's main isolate; the app needs nothing from tapir. Measure a profile build: a debug build's JIT numbers mislead, and the report warns about it. The MCP tool `tapir_perf_cpu` takes the same options.

---

<a name="windows"></a>
## Windows

| Option | Window |
|:---|:---|
| `--duration=<seconds>` (default 5) | Empties the VM's sample buffer (`clearCpuSamples`), waits, then reads it. Drive the app meanwhile. |
| `--from-start` | Everything still in the buffer since the process started, for cold-start work. |
| `--input=<file>` | A profile saved with `--out`, or a raw `getCpuSamples` answer. Needs no running app. |

A `--duration` run empties the buffer, so read `--from-start` first. A start that the buffer has already dropped is reported as a warning: the engine tags the isolate `AppStartUp` until the first frame, and no sample with that tag is left.

---

<a name="how-it-reads-the-samples"></a>
## How it reads the samples

- **Blocks.** Samples with a stack are sorted by time. A run with no gap over 3 ms is one busy block, and a block longer than `--budget-ms` is reported. Each lists the package frames under most of its samples.
- **Owners.** A sample belongs to its innermost frame that is not the Flutter framework, `dart:*` or native code. Those without one count as `framework` when any Dart frame is on the stack, else as `engine or native`. Each package also lists its functions by inclusive time.
- **The VM service is left out.** It answers tools on the UI isolate (one `getCpuSamples` answer took 1.3 s on a phone), and can interrupt app code to do it. A sample that reaches a tool's request (`dart::Service::InvokeMethod` or `dart::Service::HandleIsolateMessage`) before any package frame, reading from the innermost, counts in no block, owner or busy share. The last line says how much time that was.
- **Busy** is the sampled time over the window less the time left out, at most 100%.
- **Packages** come from each function's source path: `package:`, a pub cache directory, or the `name:` of the pubspec beside the `lib/` directory (the directory name when the pubspec is not on this machine).

---

<a name="returns"></a>
## Returns

```
perf_cpu: 535 samples at 1000 us over 7871.6 ms, busy 6.8%
blocks over 16.7 ms: 2, 211.0 ms in total, worst 140.3 ms
  start ms length ms  package frames (share of the block's samples)
   +7628.8     140.3  shop:ProductList.rank 97% | store:Database.select 91%
   +4899.9      70.7  shop:Favourites.reload 96%
owners (innermost package frame; share of busy samples, functions by inclusive time)
  37.4%    200.0 ms  store
           37.2%    199.0 ms  Database.select
```

`--json` returns `{samplePeriodUs, windowMs, samples, busyPct, budgetMs, blockCount, blockSumMs, worstBlockMs, blocks, owners}`; `blocks` holds `{startMs, lengthMs, frames: [{package, function, pct}]}` and `owners` holds `{package, ms, pct, functions: [{function, ms, pct}]}`. `vmServiceMs`, `packagesOmitted`, `warnings` and `out` appear only when there is something to say. The list is bounded: the `--limit` longest blocks (all are counted in `blockCount` and `blockSumMs`), five frames per block, eight packages with five functions each.

| Exit code | Meaning |
|:-----------|:---------|
| `0` | The samples were analysed. |
| `1` | No samples (profiler off, empty buffer, idle window, or a web session), a VM that refused the call, no running app, or a bad option or file. Zeros are never printed. |

---

<a name="limits"></a>
## Limits

- The semantics tree tapir holds costs CPU while the window runs, so it is part of the samples.
- Only the main isolate is sampled.
- The VM service is recognised by the engine's symbol names, which an Android build may not carry. There its time can appear as a `(framework or native only)` block.
- A `--duration` window long enough to overflow the buffer keeps only its latest samples, and nothing says so.
- Block starts count from the first sample of the window.

---

<a name="related-documentation"></a>
## Related Documentation

- [tapir:perf_begin](tapir-perf-begin.md) and [tapir:perf_end](tapir-perf-end.md): frame timings and builds around one interaction.
