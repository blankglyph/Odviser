# State parameter effects, phase 4

**Branch `codex/state-explorer` · Engine `fd04c87` · Desktop `c4d0dce` · [Plan](../state-parameter-effects-plan.md) · [Phase 3](state-effects-calls.md)**

## Inspect an input

In **Visual Code**, select a procedure card or the **Inputs** node in its body. In **Inspector → Parameter effects**, click **Analyze parameter**. The same action is available by right-clicking a named pointer or slice parameter in Source. Each search opens a State tab. Browsing alone does not request analysis.

The initial page follows the strongest evidence. **Uses** lists the declaration and local uses. **Direct write**, **Through calls** and **Unknown** each show a separate example if available. The same input can have a known write and an unresolved call. An unused input with a complete body qualifies as **Inferred read-only**. This conclusion applies to the selected input and build scope. A different argument or global can still write the same data, and the compiler does not enforce the result.

For example, analyzing `wake_sleepers.task` in [the Task fixture](../../../tests/fixtures/state_query/calls.odin) shows a call to `model.wake` followed by the store to `task.state`. Use **↑ / ↓** and **Enter** to preview each step, or **Ctrl+Enter** to open a Source tab. An alias row points to the transfer into a local on the demonstrated path. Select **Show next steps** to continue a long explanation.

## What is retained

- The [State worker](../../../src/app/state_explorer.odin) builds once on demand for the active catalog, target, defines, tests and dependencies. Pending, cancelled and stale generations cannot supply read-only badges. The last State tab releases the shared index when closed. A restored search waits for an explicit request. It identifies the declaration by file and procedure, then checks both parameter name and position.
- The [Inspector and graph](../../../src/app/state_input_controls.odin) reuse lookups for the displayed procedure. A [parameter tab](../../../src/app/state_inputs.odin) borrows the summary and caches the examples it opens. The [engine](../../../src/engine/state_calls.odin) resumes from the selected callee fact in batches of at most 32 hops. It preserves the field path and address projection, including across a page boundary. The alias source offset fits in existing space in each recorded use.
- In Phase 4 a field tab's **Through calls** filter checked one indirect example per input. [Phase 9](state-effects-witnesses.md) expands this to several examples per input. It requires a complete trace within 32 hops and an exact final field identity. It omits truncated paths, including any exceeding the default 16 path steps. This is a sample of reachable stores. Other paths may exist. Direct writer counts and global binding queries stay unchanged.

## Correctness

All **288 acceptance, 346 desktop and 14 Python tests** passed. The [desktop tests](../../../src/app/state_explorer_test.odin) check all four labels, alias → call → store keyboard navigation, unknown reasons, and a same-named field on another type. They exercise test and dependency filters, pending syntax, tab switching during a build, last-tab cancellation, project switching, and restoring a paused workspace. Editing a callee from reading to writing and back clears the old labels immediately and updates its caller after each rebuild. Moving the parameter prevents silent rebinding.

The [pagination test](../../../tests/state_calls.odin) checks a forced path limit, stale catalogs, an attempted continuation against a different index, and agreement with the full explanation. The four labeled fixtures kept all 136 results through 20 declaration shuffles with two builds each. Six packages passed Odin checks on both Linux and Windows amd64 targets. All 12 cold phase 0 and cached phase 4 direct capture comparisons matched.

On frozen Odviser, direct captures matched across both syntax modes and both comparison revisions. The SHA-256 remained `42017e7f55658e5921e92fe87f0f48de037c183e1162fc0c388719e74394bcb6` for 68,971 sites, 5,270 queried targets, 87,905 occurrences and 1,882 gaps. The independent coverage audit resolved 7,134 of 7,392 selector destinations.

All parameter report lines below the timing header matched phase 3 byte for byte. The 3,825 inputs comprise 1,054 direct writers, 616 indirect writers, 393 inferred read-only and 1,762 unknown. The 7,707 unresolved uses include 4,136 call arguments, 1,595 ranges, 873 stores, 408 unsupported operations, 328 aliases, 196 returns, 148 selectors, 12 incomplete subtrees and 11 limited inputs. The alias limit left four inputs unknown, five with direct writes and two with indirect writes. The project has no independent labels for every input.

## Performance

Optimized builds used Odin `dev-2026-12:709b1cf51` with `-o:speed` on Linux amd64. The frozen `src` at `72554f4` contains 373 files and 84,419 lines with fingerprint `14beb38e8be7`. The active project used default collections and defines with tests and dependency bodies excluded. Previous and cumulative comparisons used `5999b57` and `6844356` respectively. The desktop commit contains the same engine code as `fd04c87`.

Two warm-ups per workload were excluded. Each pair used fresh processes in alternating order on the same input. Tables show each revision's median and the median within-pair change with inclusive quartiles. Positive time changes mean slower. Each engine lookup sample represents a batch p95 over 200 selections. Coverage, grouped queries and detailed profiling ran separately from peak memory sampling.

### Desktop

The [desktop benchmark](../../../src/app/state_bench_test.odin) used SDL dummy video, software rendering at 1440 × 920, a 60 Hz frame cap and seven measured pairs per mode. It checks that `engine.Job.exit_code` still has six stores under one writer. First display includes presentation. Idle CPU excludes presentation. Physical GPU display latency was unavailable.

| Metric | Phase 3 → 4 | Change [Q1, Q3] | Phase 0 → 4 | Change [Q1, Q3] |
| --- | ---: | ---: | ---: | ---: |
| Attached, first display, ms | 216.67 → 216.67 | 0.00 [-8.34, 0.00] | 199.99 → 216.67 | +33.33 [+24.99, +41.69] |
| Attached, second tab, ms | 33.34 → 33.34 | 0.00 [0.00, 0.00] | 33.34 → 33.34 | 0.00 [0.00, 0.00] |
| Attached, idle Source CPU p95, ms | 1.83 → 1.80 | -0.01 [-0.16, +0.08] | 1.83 → 1.81 | -0.01 [-0.30, +0.08] |
| Attached, idle result CPU p95, ms | 1.10 → 1.14 | +0.11 [-0.05, +0.19] | 1.13 → 1.32 | +0.05 [-0.06, +0.26] |
| Awaiting syntax, first display, ms | 333.36 → 333.34 | -15.73 [-17.10, +16.65] | 300.01 → 318.20 | +33.39 [+18.11, +50.00] |
| Awaiting syntax, second tab, ms | 33.34 → 33.34 | 0.00 [0.00, 0.00] | 33.34 → 33.34 | 0.00 [0.00, 0.00] |
| Awaiting syntax, idle Source CPU p95, ms | 1.82 → 1.82 | -0.02 [-0.06, +0.07] | 1.84 → 1.54 | -0.29 [-0.50, -0.12] |
| Awaiting syntax, idle result CPU p95, ms | 1.13 → 1.15 | -0.05 [-0.08, +0.04] | 1.15 → 1.15 | -0.02 [-0.15, +0.06] |
| Memory preload, first display, ms | 233.28 → 249.93 | +16.65 [+0.01, +16.67] | 199.95 → 216.65 | +33.31 [+8.30, +41.67] |
| Memory preload, second tab, ms | 33.34 → 33.34 | 0.00 [0.00, 0.00] | 33.34 → 33.34 | 0.00 [0.00, 0.00] |
| Memory preload, idle Source CPU p95, ms | 1.66 → 1.64 | -0.01 [-0.09, +0.17] | 1.48 → 1.79 | +0.29 [+0.11, +0.61] |
| Memory preload, idle result CPU p95, ms | 1.16 → 1.14 | 0.00 [-0.02, +0.01] | 1.19 → 1.13 | -0.02 [-0.17, +0.05] |

The largest cumulative median first-display increase was **33.39 ms**. Second-tab changes were at most 0.001 ms across both comparisons. These measurements met the +100 ms and one-frame limits. All processes shared one State build across two tabs and made exactly two queries. Memory was still pending at first display in all 28 measured preload processes. No idle frames requested new builds or queries.

In the comparison with phase 0, idle Source CPU p95 changed by +0.293 ms in the preload mode. The [test](../../../src/app/state_bench_test.odin) measures these frames before State or Memory starts. Across the 14 attached-syntax pairs with that same startup sequence, the median change was +0.101 ms, within the middle half of the [phase 0 self-comparison](state-effects-baseline.md) [−0.080, +0.118]. Across all 21 pairs the change was −0.008 ms.

With syntax attached, the initial seven-pair change in idle result CPU p95 was +0.049 ms against phase 0 and +0.106 ms against phase 3. Both interquartile ranges included zero. A repeat against phase 0 with **20 measured pairs** gave **−0.0065 ms** [−0.1755, +0.1823], with a +33.34 ms first-display change and no median reuse change. The idle increase did not recur. One interrupted repeat was discarded before restarting the full run.

### Parameter interactions

These operations are new in phase 4. The [runner](../../../tools/state_bench/desktop.py) records seven candidate samples after two warm-ups per mode. Values are medians in milliseconds with [Q1, Q3]. The first measurement starts with the click in the Inspector. The second opens another parameter tab from the ready label. To isolate explanation cost, the test returns to **Uses**, clears the second tab's example and clicks **Through calls**. The measurements include presentation.

| Mode | First input label | Second tab | Uncached explanation |
| --- | ---: | ---: | ---: |
| Attached | 233.343 [216.680, 233.346] | 33.336 [33.335, 33.336] | 16.668 [16.668, 16.669] |
| Awaiting syntax | 316.754 [316.702, 325.558] | 33.335 [33.335, 33.336] | 16.669 [16.668, 16.669] |
| Memory preload | 233.289 [224.957, 241.659] | 33.335 [33.335, 33.335] | 16.668 [16.668, 16.668] |
| 10,000 calls | 83.337 [83.336, 83.337] | 33.336 [33.335, 33.336] | 16.669 [16.669, 16.669] |

The first label and initial explanation appeared in the same frame as the ready parameter result. On Odviser this was within about one 60 Hz frame of the corresponding direct-result medians. These are different selections timed in separate processes. A fresh explanation on a ready index took **one frame** in all four modes, below the two-frame target.

The benchmark selected `engine.body_input(b)` on Odviser. For the shuffled 10,000-call chain it used `step_9999(p)`. The first page contained exactly 32 hops. Extending the second tab to 64 hops left the first tab at 32. Each process verified zero builds before the first request, one shared index, two parameter queries and stable query counts over idle frames in State and Visual Code.

### Engine and record controls

| Metric | Phase 3 → 4 | Change [Q1, Q3] | Phase 0 → 4 | Change [Q1, Q3] |
| --- | ---: | ---: | ---: | ---: |
| Odviser catalog, ms | 443.07 → 437.36 | +6.36 [-19.37, +30.79] | 451.08 → 451.39 | -9.25 [-31.02, +1.06] |
| Odviser State build, ms | 250.33 → 245.30 | -10.93 [-24.50, +8.90] | 200.75 → 251.92 | +53.95 [+44.20, +62.57] |
| Odviser retained, MiB | 21.83 → 21.83 | 0.00 [0.00, 0.00] | 16.97 → 21.83 | +4.85 [+4.85, +4.85] |
| Odviser peak, MiB | 507.36 → 507.35 | -0.11 [-0.45, +0.20] | 489.85 → 507.55 | +17.79 [+17.51, +18.05] |
| Odviser CPU, ms | 1,307.26 → 1,285.26 | -13.96 [-38.16, +1.58] | 1,251.37 → 1,316.07 | +71.53 [+44.60, +84.95] |
| Odviser raw lookup p95, µs | 7.09 → 6.69 | -0.25 [-1.22, +1.34] | 5.87 → 6.50 | +1.16 [-0.21, +1.59] |
| Odviser grouped p95, µs | 106.15 → 92.70 | -15.72 [-29.90, +15.21] | 116.59 → 123.85 | -0.57 [-29.80, +17.08] |
| Odviser largest list p95, µs | 48.48 → 46.13 | -5.89 [-10.77, +5.76] | 48.22 → 50.47 | +2.00 [-2.29, +4.77] |
| 10k catalog, ms | 19.11 → 20.40 | +0.46 [-2.64, +2.04] | 20.72 → 18.64 | -1.91 [-4.05, -0.10] |
| 10k State build, ms | 32.77 → 34.78 | +0.69 [-2.10, +3.47] | 33.05 → 34.74 | +0.70 [+0.27, +1.74] |
| 10k retained, MiB | 4.25 → 4.25 | 0.00 [0.00, 0.00] | 4.25 → 4.25 | 0.00 [0.00, 0.00] |
| 10k peak, MiB | 41.43 → 41.36 | -0.12 [-0.35, +0.11] | 40.91 → 41.28 | +0.34 [+0.22, +0.46] |
| 10k grouped p95, µs | 5.93 → 5.67 | -0.13 [-0.64, +0.44] | 6.88 → 6.02 | -0.91 [-1.11, +0.69] |
| 100k catalog, ms | 165.61 → 166.98 | +2.82 [-10.88, +7.48] | 176.85 → 170.66 | -10.37 [-14.20, -4.09] |
| 100k State build, ms | 343.68 → 344.14 | -4.71 [-22.97, +0.94] | 325.84 → 328.17 | +3.29 [-11.35, +22.45] |
| 100k retained, MiB | 38.56 → 38.56 | 0.00 [0.00, 0.00] | 38.56 → 38.56 | 0.00 [0.00, 0.00] |
| 100k peak, MiB | 344.90 → 345.05 | +0.11 [-0.06, +0.31] | 341.82 → 345.05 | +3.11 [+3.00, +3.38] |
| 100k grouped p95, µs | 6.44 → 6.31 | +0.13 [-0.53, +0.85] | 6.02 → 6.67 | +0.23 [-0.20, +1.18] |

The comparison against phase 3 used 20 measured pairs per workload. The initial cumulative comparison used ten. In the first runs, candidate State build medians were **245.30 ms** and **251.92 ms** respectively. The latter exceeded the [250 ms target](../state-parameter-effects-plan.md#proposed-budgets-for-the-frozen-odviser-workload) by 1.92 ms. The two sampling runs overlapped some development and test work.

I repeated indexing alone for **20 pairs** on the same snapshot with no other builds or tests running for this task. Median State build time was **138.38 → 170.13 ms**, with a paired change of **+34.04 ms** [+23.04, +45.80]. The catalog medians were 321.18 and 320.71 ms. Both binaries ran faster than in the initial comparison. The repeat met both the 250 ms total and +100 ms incremental targets. Retained bytes were identical to the earlier samples. Peak RSS increased by 17.74 MiB. The original overrun did not recur, so I kept the implementation and recorded both comparisons.

Retained State storage stayed at **21.83 MiB**, an increase of **4.85 MiB** since phase 0. The remaining allowance is 152,104 bytes on the frozen snapshot. The initial cumulative peak increase of 17.79 MiB was below the 32 MiB allowance. The index metric excludes tab-owned UI buffers. The paired median build change against phase 3 was −10.93 ms [−24.50, +8.90]. The spread includes zero. These measurements do not establish a speedup.

The separate instrumented runs reported 5,090,776 retained parameter bytes, 15,042 resolved argument links and one queue visit per fact (5,722). Median p95 was 0.895 µs for parameter lookup and 1.636 µs for the first page of a headline explanation. The 10k and 100k record controls have no supported inputs and no parameter lookup times.

As a second real project, Odin's `core:strings` package supplied 6,005 lines across six files. Ten pairs against phase 3 gave a median build change of +0.260 ms [−0.016, +0.596] and no retained storage change. Direct captures matched. The 78 inputs still included 18 direct, eight indirect, three inferred read-only and 49 unknown.

### Generated graphs

Ten measured pairs against phase 3 used declaration order seed 42. The [graph driver](../../../tools/state_bench/calls.py) checked labels, distances, call targets and the full longest writing example before timing. All 10,000 wrappers of the largest writing chain inherited the write. Each writing graph processed one fact per input and the read-only graphs processed none. At size 100 the ordered and shuffled chains, diamonds, cycles and fan-out controls gave 1,210 read-only, 1,202 indirect and eight direct results, matching their independent expectations.

| Shape, size and leaf | State build, ms | Change [Q1, Q3] | Edges | Visits | Propagation, ms | Explanation p95, µs |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Chain 100 read | 0.41 → 0.44 | -0.03 [-0.10, +0.02] | 100 | 0 | 0.009 | 0.897 |
| Chain 100 write | 0.45 → 0.48 | +0.04 [0.00, +0.07] | 100 | 101 | 0.011 | 1.376 |
| Chain 1,000 read | 4.13 → 4.26 | +0.01 [-0.21, +0.90] | 1,000 | 0 | 0.112 | 0.912 |
| Chain 1,000 write | 4.93 → 5.16 | +0.21 [-0.15, +0.77] | 1,000 | 1,001 | 0.140 | 2.103 |
| Chain 10,000 read | 53.07 → 51.88 | -2.22 [-6.04, +2.79] | 10,000 | 0 | 1.738 | 0.953 |
| Chain 10,000 write | 59.48 → 59.90 | -0.14 [-2.32, +2.91] | 10,000 | 10,001 | 3.840 | 9.494 |
| Fanout 100 read | 0.61 → 0.60 | -0.03 [-0.09, 0.00] | 200 | 0 | 0.009 | 0.780 |
| Fanout 100 write | 0.60 → 0.63 | +0.05 [-0.13, +0.21] | 200 | 102 | 0.024 | 1.177 |
| Fanout 1,000 read | 6.53 → 6.43 | -0.42 [-1.00, +1.01] | 2,000 | 0 | 0.151 | 0.760 |
| Fanout 1,000 write | 7.08 → 7.07 | -0.02 [-0.24, +0.46] | 2,000 | 1,002 | 0.314 | 1.236 |
| Fanout 10,000 read | 67.51 → 64.83 | -4.98 [-7.81, +9.57] | 20,000 | 0 | 2.072 | 0.861 |
| Fanout 10,000 write | 66.43 → 59.88 | -4.86 [-6.92, -0.72] | 20,000 | 10,002 | 3.900 | 2.127 |

## Reproduce

Follow the [artifact instructions](../../../tools/state_bench/README.md#prepare-artifacts-on-linux) at the listed revisions. Keep the phase 0 snapshot fixed. Run these commands from the repository root.

```sh
base=build/state-bench/effects-0
three=build/state-bench/effects-3/final
out=build/state-bench/effects-4
python3 tools/state_bench/run.py --project "$base/src" --repeat 20 --coverage --queries --parameters \
  --compare "$three/engine" "$out/engine" --revisions 5999b57 fd04c87
python3 tools/state_bench/run.py --project "$base/src" --repeat 10 --coverage --queries \
  --compare "$base/engine" "$out/engine" --revisions 6844356 fd04c87
python3 tools/state_bench/calls.py --repeat 10 \
  --compare "$three/engine" "$out/engine" --revisions 5999b57 fd04c87
python3 tools/state_bench/desktop.py --project "$base/src" --repeat 7 \
  --compare "$three/desktop" "$out/desktop" --revisions 5999b57 c4d0dce
python3 tools/state_bench/desktop.py --project "$base/src" --repeat 7 --parameters \
  --compare "$base/desktop" "$out/desktop" --revisions 6844356 c4d0dce
```

For the isolated repeat, use the second engine command with `--repeat 20` and omit `--coverage --queries`. For the second project, use the first command with `--project "$(odin root)/core/strings" --repeat 10`. The recorded runs called `run.compare` directly to omit the record controls in these two cases.

For the idle repeat, the desktop runner measured only the attached syntax mode (`ready`) with two warm-up pairs and 20 measured pairs against phase 0.

The raw JSONL files under `build/state-bench/` contain executable hashes, environment details, full source fingerprints and individual samples. These logs and the saved direct captures are local, ignored artifacts.

- `call-pairs-1797733411253521309.jsonl`
- `desktop-pairs-1797733851115915909.jsonl`
- `desktop-pairs-1797733919047613518.jsonl`
- `engine-pairs-1797733134294890280.jsonl`
- `engine-pairs-1797733316143193936.jsonl`
- `ready-repeat-1797734085807918254.jsonl`
- `repeat-pairs-1797733821520952538.jsonl`
- `strings-pairs-1797733474238986441.jsonl`
