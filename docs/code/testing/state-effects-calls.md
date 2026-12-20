# State parameter effects, phase 3

**Branch `codex/state-explorer` · Implementation `5999b57` · [Plan](../state-parameter-effects-plan.md) · [Previous results](state-effects-aliases.md)**

On the frozen Odviser sources, call propagation found **616 indirect writers** and increased the number of inferred read-only inputs from **278 to 393**. The field and global queries still match [phase 0](state-effects-baseline.md) byte for byte. Parameter results are available through the engine and [benchmark driver](../../../tools/state_bench/README.md#inspect-parameter-effects). Desktop labels are planned for phase 4.

## Following a write

Run the following after building the [driver](../../../tools/state_bench/README.md).

```sh
./build/state-query tests/fixtures/state_query '--parameter-trace:state_query.wake_sleepers[0]'
```

The call to `m.wake(task)` at [calls.odin, line 8](../../../tests/fixtures/state_query/calls.odin) reaches the assignment to `task.state` at [model.odin, line 5](../../../tests/fixtures/state_query/model/model.odin). The caller has an indirect write through its first parameter. The direct query for `Task.state` still has three writers and one reader.

The [call analysis](../../../src/engine/state_calls.odin) matches actual arguments to formal positions during the existing walk. It follows alias origins and links uses after all included bodies have been indexed. This allows forward calls and recursion. A callback, foreign procedure, unsupported builtin or excluded body can leave a `Call` gap. An unrelated argument keeps its own result.

For each input, the solver distinguishes writes to the first referenced storage, writes through another reference inside it and unresolved effects. For example, after `q := p^`, passing `&q` to a procedure that assigns `q.value` changes a local copy. If that procedure also writes `q.data[0]` through a copied slice, the second write reaches the caller. The [fixture](../../../tests/fixtures/state_calls/main.odin) also checks a view into a fixed array. Slicing an inline array after copying the record still leaves writes confined to the copy.

Each new fact enters a queue once. The solver follows the reverse argument links to callers and checks for cancellation. It keeps a shortest witness for each fact, preferring earlier source positions for ties. The reverse graph and queue are released after indexing. `state_parameter_explain` follows the retained links iteratively. It supports a row limit and marks incomplete pages and truncated field paths separately. A known write survives a path display limit. The default path bound is 16 steps.

## Correctness

All **288 acceptance, 342 desktop and 13 benchmark tests** passed.

- The original [22 cases](../../../tests/state_effects.odin) now match all the planned labels, including 10 direct, 2 indirect, 8 read-only and 2 unknown. The [43 new inputs](../../../tests/state_calls.odin) cover named, reordered and default arguments, conditional and deferred calls, addresses, copied values, aliases, recursive groups, diamonds, opaque targets and mixed evidence. Runtime checks observe fields and backing elements in the caller.
- Across four fixtures, 136 labeled inputs retained their expected results. Twenty declaration shuffles per fixture with two builds each preserved labels, paths, flags, reasons, call targets, distances and relative source locations. No known write or unresolved case was classified read-only in this corpus.
- Six fixture packages passed Odin checks for Linux and Windows amd64. All 12 comparisons between cold phase 0 and cached phase 3 direct captures matched. The tests also cover dependency and test filters, build defines, forced path limits, stale and cancelled results.
- The [graph tests](../../../tools/state_bench/test_bench.py) compare small graphs with exhaustive path search. At size 100, ordered and shuffled chains, diamonds, cycles and fan-out graphs with both types of leaf gave 1,210 read-only, 1,202 indirect and eight direct inputs. Every label, destination and distance matched the generated expectations. A longest writing trace in each writing graph reached the leaf.
- On frozen Odviser, direct captures matched across both revisions and syntax modes. They contain 68,971 sites, 5,270 queried targets, 87,905 occurrences and 1,882 gaps. The independent coverage walk resolved 7,134 of 7,392 selector destinations. The direct capture SHA-256 is `42017e7f55658e5921e92fe87f0f48de037c183e1162fc0c388719e74394bcb6`.

## Results on frozen Odviser

| Headline | Phase 2 | Phase 3 | Change |
| --- | ---: | ---: | ---: |
| Direct | 1,054 | 1,054 | 0 |
| Indirect | 0 | 616 | +616 |
| Inferred read-only | 278 | 393 | +115 |
| Unknown | 2,493 | 1,762 | −731 |

Of the previously unknown inputs, 616 now have a reachable store and 116 qualify as read-only. One formerly read-only input became unknown. In `memory_site_identity`, `fmt.tprintf` receives a slice of `c.entries[].file.src`. Tracking that argument exposes a call outside the selected scope. There is no independent oracle for all 3,825 project inputs.

The headline prioritizes direct writes, then indirect writes, then uncertainty. Of the direct writers, 630 also have indirect evidence. Of the indirect writers, 597 also have unresolved effects. The driver can show a trace for each kind of evidence. Inference concerns writes through the selected input in the active scope. Another argument or a global can still alias the same object. Odin does not enforce the result.

The walk recorded 40,553 uses, 4,447 stores and 3,108 addresses. It resolved 15,042 argument links and left 4,136 local call gaps. These counts include each possible input origin. The 7,707 unresolved uses comprise those call gaps, 1,595 ranges, 873 stores, 408 other unsupported uses, 328 aliases, 196 returns, 148 unresolved selectors, 12 incomplete subtrees and 11 limit hits. Of the 11 affected inputs, five retained direct writes, two retained indirect writes and four remained unknown.

## Performance

All builds used Linux amd64 and Odin `dev-2026-12:709b1cf51` with `-o:speed`. The project was the frozen `src` at `72554f4`, with 373 files, 84,419 lines and fingerprint `14beb38e8be7`. The scope included active project files with default defines and collections, excluding tests and dependency bodies.

Each pair ran the executables in fresh processes on the same source, alternating execution order. Two warm-up pairs per workload were excluded. Tables show separate medians and the median of the within-pair changes with inclusive quartiles. A positive time change means slower. Query measurements summarize each process's p95 over 200 selections. The phase 2 comparison used `14bc1a8` and the cumulative comparison used `6844356`.

### Engine

| Metric | Phase 2 → 3 | Change [Q1, Q3] | Phase 0 → 3 | Change [Q1, Q3] |
| --- | ---: | ---: | ---: | ---: |
| Odviser catalog, ms | 320.62 → 323.08 | +0.74 [-5.01, +11.54] | 318.42 → 316.05 | -0.33 [-17.82, +2.92] |
| Odviser State build, ms | 163.56 → 171.59 | +5.80 [+0.76, +12.05] | 135.62 → 164.12 | +33.14 [+26.86, +37.69] |
| Odviser retained, MiB | 21.39 → 21.83 | +0.44 [+0.44, +0.44] | 16.97 → 21.83 | +4.85 [+4.85, +4.85] |
| Odviser peak, MiB | 504.74 → 507.38 | +2.61 [+2.38, +2.76] | 489.74 → 507.31 | +17.58 [+17.45, +17.67] |
| Odviser CPU, ms | 1,064.75 → 1,088.88 | +22.97 [-6.49, +58.99] | 1,027.66 → 1,045.12 | +42.49 [+2.11, +51.94] |
| Odviser raw lookup p95, µs | 4.68 → 4.74 | -0.04 [-0.23, +0.31] | 4.21 → 4.71 | +0.68 [-0.60, +0.84] |
| Odviser grouped p95, µs | 71.69 → 79.62 | +5.53 [-7.14, +25.16] | 68.42 → 65.87 | -2.10 [-12.41, +0.88] |
| Odviser largest list p95, µs | 36.50 → 34.64 | +0.73 [-12.28, +6.90] | 33.49 → 32.61 | -1.43 [-7.88, +3.42] |
| 10k catalog, ms | 14.14 → 13.99 | +0.08 [-0.85, +0.61] | 13.10 → 12.71 | -0.11 [-0.51, +0.18] |
| 10k State build, ms | 22.29 → 23.86 | +1.26 [+0.23, +2.32] | 19.92 → 20.72 | +0.68 [-0.06, +1.13] |
| 10k retained, MiB | 4.25 → 4.25 | 0.00 [0.00, 0.00] | 4.25 → 4.25 | 0.00 [0.00, 0.00] |
| 10k peak, MiB | 41.16 → 41.15 | -0.02 [-0.13, +0.08] | 40.70 → 41.11 | +0.30 [+0.21, +0.53] |
| 10k grouped p95, µs | 3.98 → 3.84 | -0.09 [-0.51, +0.28] | 4.05 → 3.95 | -0.44 [-0.89, +0.30] |
| 100k catalog, ms | 144.84 → 134.01 | -9.13 [-19.39, +2.70] | 118.96 → 119.25 | -0.90 [-7.39, +4.38] |
| 100k State build, ms | 282.40 → 296.44 | +1.44 [-22.72, +36.48] | 220.30 → 218.41 | +0.05 [-12.50, +3.01] |
| 100k retained, MiB | 38.56 → 38.56 | 0.00 [0.00, 0.00] | 38.56 → 38.56 | 0.00 [0.00, 0.00] |
| 100k peak, MiB | 344.90 → 344.98 | 0.00 [-0.12, +0.13] | 341.86 → 344.91 | +2.96 [+2.81, +3.08] |
| 100k grouped p95, µs | 5.88 → 5.37 | -0.24 [-1.58, +0.38] | 4.29 → 4.37 | -0.24 [-0.45, +0.52] |

The engine comparisons used 20 measured pairs against phase 2 and 10 against phase 0. Coverage, grouped queries and parameter instrumentation ran separately from the indexing and peak memory samples. The 10k and 100k record controls had no supported inputs, so parameter timings are unavailable for those controls.

On Odviser the solver processed 5,722 queue entries for 5,722 facts. Median call linking and propagation took **2.64 ms** in the instrumented runs. Collection took 56.29 ms, local alias solving 3.04 ms and publication 3.17 ms. These timers include tracking and clock overhead. Retained parameter storage was 5,090,776 bytes, about 1,331 bytes per input. Median p95 was **0.74 µs** for parameter lookup and **1.15 µs** for the first 32 rows of the headline explanation, including read-only results with no rows.

The [engine budgets](../state-parameter-effects-plan.md#proposed-budgets-for-the-frozen-odviser-workload) held. The median paired increase in State build time was **5.80 ms** against phase 2, with the middle half of differences spanning +0.76 to +12.05 ms. Relative to phase 0 the increase was **33.14 ms** and the median total build took **164.12 ms**. Process peak grew by 17.58 MiB, within the 32 MiB allowance. Grouped queries and summary lookups were both below 1 ms p95.

Retained State memory is the tightest constraint. Phase 3 added **460,536 bytes** over phase 2, bringing the cumulative increase to **4.85 MiB**. Only **152,104 bytes** remain under the 5 MiB budget on this snapshot. Phase 4 should request explanations on demand and avoid duplicating the call graph in the desktop index.

The second project was Odin's `core:strings` package, with 6,005 lines in six files. Over ten measured pairs against phase 2, the median build change was +0.444 ms [−0.291, +0.972] and retained storage grew by 4,368 bytes. Direct captures matched. The 78 inputs included 18 direct writers, eight indirect writers, three read-only and 49 unknown. No input hit a limit.

### Generated calls

The [driver](../../../tools/state_bench/calls.py) compared phase 2 and phase 3 over ten measured pairs for each graph, with declaration order shuffled using seed 42. Each wrapper introduces a local alias. The fan-out graph has one root calling every arm and one leaf shared by all arms. The driver checked all inputs and expanded one longest writing explanation in full before timing.

| Shape, size and leaf | State build, ms | Change [Q1, Q3] | Edges | Visits | Propagation, ms | Explanation p95, µs |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Chain 100 read | 0.27 → 0.30 | +0.03 [-0.04, +0.05] | 100 | 0 | 0.006 | 0.547 |
| Chain 100 write | 0.29 → 0.29 | 0.00 [-0.02, +0.05] | 100 | 101 | 0.009 | 0.952 |
| Chain 1,000 read | 5.33 → 5.16 | -0.09 [-0.85, +1.04] | 1,000 | 0 | 0.105 | 0.835 |
| Chain 1,000 write | 5.36 → 4.90 | -0.03 [-0.88, +0.38] | 1,000 | 1,001 | 0.107 | 1.636 |
| Chain 10,000 read | 49.36 → 57.13 | +10.30 [+2.93, +11.20] | 10,000 | 0 | 1.767 | 0.954 |
| Chain 10,000 write | 44.02 → 58.17 | +8.19 [+1.39, +13.41] | 10,000 | 10,001 | 1.841 | 5.336 |
| Fanout 100 read | 0.29 → 0.34 | +0.04 [+0.03, +0.05] | 200 | 0 | 0.006 | 0.568 |
| Fanout 100 write | 0.29 → 0.34 | +0.05 [+0.04, +0.06] | 200 | 102 | 0.012 | 0.649 |
| Fanout 1,000 read | 4.09 → 4.73 | +0.57 [+0.22, +1.00] | 2,000 | 0 | 0.113 | 0.672 |
| Fanout 1,000 write | 4.14 → 4.23 | +0.14 [-0.39, +0.34] | 2,000 | 1,002 | 0.210 | 0.872 |
| Fanout 10,000 read | 44.79 → 47.74 | +5.11 [-0.78, +5.75] | 20,000 | 0 | 1.565 | 0.667 |
| Fanout 10,000 write | 42.58 → 48.44 | +6.21 [+1.57, +9.02] | 20,000 | 10,002 | 2.954 | 1.155 |

With a writing leaf, all 10,000 wrappers in the largest chain inherited the write. The longest explanation reached the store after 10,000 calls. Propagation took **1.84 ms** and the first page took **5.34 µs** at p95. In the largest fan-out graph, the root inherited a single write fact despite 10,000 paths to the leaf. All read-only graphs had zero queued facts. Each writing graph processed exactly one fact per input. The 10,000-step chain retained 2,924,632 bytes for parameters with either kind of leaf. These checks found no repeated propagation per possible path.

### Desktop

| Metric | Phase 2 → 3 | Change [Q1, Q3] | Phase 0 → 3 | Change [Q1, Q3] |
| --- | ---: | ---: | ---: | ---: |
| Attached, first display, ms | 216.67 → 216.70 | +0.03 [+0.01, +16.67] | 200.00 → 233.39 | +33.38 [+25.00, +58.34] |
| Attached, second tab, ms | 33.34 → 33.34 | 0.00 [0.00, 0.00] | 33.34 → 33.34 | 0.00 [0.00, 0.00] |
| Attached, idle Source CPU p95, ms | 1.81 → 1.81 | 0.00 [-0.30, +0.27] | 1.86 → 1.85 | -0.01 [-0.14, +0.24] |
| Attached, idle result CPU p95, ms | 1.11 → 1.11 | -0.10 [-0.29, -0.02] | 1.15 → 1.16 | -0.01 [-0.02, +0.05] |
| Awaiting syntax, first display, ms | 431.21 → 484.78 | +16.91 [+5.42, +23.98] | 400.10 → 453.04 | +48.65 [+14.86, +77.30] |
| Awaiting syntax, second tab, ms | 33.34 → 33.34 | 0.00 [-0.29, 0.00] | 33.34 → 33.34 | 0.00 [0.00, 0.00] |
| Awaiting syntax, idle Source CPU p95, ms | 1.88 → 1.92 | +0.01 [-0.14, +0.12] | 2.04 → 1.96 | -0.07 [-0.12, +0.02] |
| Awaiting syntax, idle result CPU p95, ms | 1.18 → 1.16 | -0.13 [-0.28, +0.11] | 1.23 → 1.25 | 0.00 [-0.05, +0.04] |
| Memory preload, first display, ms | 334.60 → 341.18 | +16.66 [+13.75, +22.94] | 250.25 → 333.42 | +64.62 [+53.10, +91.83] |
| Memory preload, second tab, ms | 33.34 → 33.34 | 0.00 [0.00, +0.01] | 33.34 → 33.34 | 0.00 [0.00, 0.00] |
| Memory preload, idle Source CPU p95, ms | 2.02 → 2.21 | +0.18 [-0.01, +0.38] | 1.98 → 2.00 | +0.05 [+0.02, +0.08] |
| Memory preload, idle result CPU p95, ms | 1.69 → 1.56 | -0.02 [-0.27, +0.04] | 1.36 → 1.28 | -0.06 [-0.08, -0.03] |

Seven measured pairs per mode used SDL dummy video and software rendering at 1440 × 920 with the 60 Hz cap. The measurement ends at the first presented result for `engine.Job.exit_code` with all six stores. It excludes physical GPU presentation. Every process waited for an explicit request, shared one State build across two tabs and issued exactly two queries. Twenty idle frames added no builds or queries. Memory was still pending at first display in all 28 measured preload processes across the two comparisons.

Compared with phase 0 the largest median first-display increase was **64.62 ms** during concurrent Memory preload. The largest change for a reused tab was **0.001 ms**. Both are within budget. The desktop still uses direct queries. Timing the first parameter label and navigating a trace in the UI belong to phase 4.

The phase 2 comparison showed a +0.184 ms median change in Source frame CPU p95 in the preload mode. The [desktop test](../../../src/app/state_bench_test.odin) measures Source frames before either Memory preload or State starts. Across the 14 attached-syntax pairs with this same startup sequence, the median change was +0.099 ms against phase 2 and +0.043 ms against phase 0. Both fall inside the phase 0 self-comparison's middle half [−0.080, +0.118] for these two modes. The largest cumulative increase in idle result CPU p95 was 0.001 ms.

## Reproduction

Use the [build instructions](../../../tools/state_bench/README.md#prepare-artifacts-on-linux) to prepare optimized engine and desktop executables for each revision. Keep the original source directory fixed. From the repository root run the following commands.

```sh
base=build/state-bench/effects-0
two=build/state-bench/effects-2
out=build/state-bench/effects-3/final
rev=5999b57
python3 tools/state_bench/run.py --project "$base/src" \
  --compare "$two/engine" "$out/engine" --revisions 14bc1a8 "$rev" --repeat 20 --coverage --queries --parameters
python3 tools/state_bench/run.py --project "$base/src" \
  --compare "$base/engine" "$out/engine" --revisions 6844356 "$rev" --repeat 10 --coverage --queries
python3 tools/state_bench/desktop.py --project "$base/src" \
  --compare "$two/desktop" "$out/desktop" --revisions 14bc1a8 "$rev" --repeat 7
python3 tools/state_bench/desktop.py --project "$base/src" \
  --compare "$base/desktop" "$out/desktop" --revisions 6844356 "$rev" --repeat 7
python3 tools/state_bench/calls.py \
  --compare "$two/engine" "$out/engine" --revisions 14bc1a8 "$rev" --repeat 10
```

For the second project, use the first engine command with `--project "$(odin root)/core/strings"` and `--repeat 10`. The recorded run used the same runner's `compare` function directly to skip the extra record controls.

The raw JSONL files under `build/state-bench/` contain executable hashes, environment details, full source fingerprints and individual samples. These logs and the saved direct captures are local, ignored artifacts.

- `call-pairs-1797732751530896873.jsonl`
- `desktop-pairs-1797732602272634891.jsonl`
- `desktop-pairs-1797732677932101204.jsonl`
- `engine-pairs-1797732396438882836.jsonl`
- `engine-pairs-1797732537673206832.jsonl`
- `strings-pairs-1797732803482466933.jsonl`
