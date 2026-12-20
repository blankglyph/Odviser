# Phase 2 results for local parameter aliases

[Implementation plan](../state-parameter-effects-plan.md) · [Phase 0 baseline](state-effects-baseline.md) · [Phase 1 results](state-effects-direct.md) · [Inspect a parameter](../../../tools/state_bench/README.md#inspect-parameter-effects)

The [State walk](../../../src/engine/state_walk.odin) now attributes writes through local aliases to their possible pointer or slice inputs. In the [fixture](../../../tests/fixtures/state_aliases/main.odin), `copy_inline` changes a field and an array on a copy. Both belong to the local. In `copy_slice`, the copied slice still points at the caller's backing array, so `s[0] += 1` produces a direct write at `data[:][]`.

## What the query follows

- A local binding gets a new value on definite assignment. Tuple right sides use the old bindings, so swaps preserve both origins. Branches merge the possible values. A loop feeds values back into its header until no new origin or path reaches a value. A `continue` includes the loop post statement and a `break` bypasses it.
- An origin identifies one input and a structured path. The [alias analysis](../../../src/engine/state_aliases.odin) distinguishes copying a slot from following a pointer or indexing shared storage. Taking an address alone records a use. Dereferencing an address such as `&p.value` recovers the original field.
- The walk records edges once. A work queue propagates origins without repeating the syntax walk or duplicating the existing field and global sites. The temporary arena resets after each procedure. Only the resulting parameter evidence survives in the index. The `via_alias` flag identifies a local use and its path relative to the input. Full explanations and desktop labels are still planned for phase 4.
- The default bounds are 16 distinct origins per local value and 16 path steps during propagation. Override them with `State_Options.alias_limit` and `alias_depth`. Saturated sets keep their known paths and mark every affected input with `Limit`. A known write keeps priority. With no such write, a limit yields `Unknown`.
- Evidence is conservative. An address of a local or a deferred statement can observe several bindings. Calls, escaping references, unmodeled containers and unsupported control flow can still yield `Unknown`. A read-only result concerns access through that input in the selected scope. A different reference to the same object could still mutate it.

## Correctness

All **284 acceptance, 342 desktop and 12 benchmark tests** passed. The [original cases](../../../tests/state_parameters.odin) now have ten direct writers, five read-only inputs and seven unknowns. The [alias tests](../../../tests/state_aliases.odin) cover 42 more inputs, including reassignment, branch exits, swaps, loops, shadowing, pointers in copied records, slices, local arrays, deferred writes and escapes. They check store locations, paths, reasons, flags and cold versus reattached syntax. Runtime controls inspect the caller's fields and backing elements. Bounds of one exercise both overflow paths.

A regression test covers a local whose address is taken on one branch and whose pointer is replaced on the other. A later address use must include the joined origins. A separate control pins `&q.value` before reassigning `q`. Only the original pointee is written.

- All 93 labeled inputs across the three fixtures matched the phase-specific expectations. No known mutation or ambiguous case received a read-only label. Shuffling each fixture with seeds 0 through 19 and building twice preserved labels, paths, flags, reasons and relative source locations.
- Five fixture packages passed Odin checks on Linux and Windows amd64 targets. Their cold phase 0 captures matched the new cached captures on both targets.
- Chains, diamonds, cycles and fan-out at size 100, both ordered and shuffled, had eight direct and eight read-only leaves. All 2,404 wrappers reached the call and reported `Call` for each forwarded argument. Call propagation belongs to phase 3.
- The frozen Odviser direct capture retained 68,971 sites, 5,270 queried targets, 87,905 occurrences and 1,882 gaps. Cold and cached results matched across revisions. The direct capture hash still begins `42017e7f5565`.

## Coverage on frozen Odviser

| Label | Phase 1 | Phase 2 | Change |
| --- | ---: | ---: | ---: |
| Direct | 880 | 1,054 | +174 |
| Inferred read-only | 241 | 278 | +37 |
| Unknown | 2,704 | 2,493 | −211 |

Of 3,825 supported inputs, 174 moved from unknown to direct and 38 from unknown to read-only. Every phase 1 direct writer remained direct. One input moved from read-only to unknown. In `memory_leaf_valid`, the local `body` takes a substring of `e.file.src` and passes it to six calls. The analyzer currently treats this slice conservatively as a shared reference. The project has no independent label for every input.

The walk recorded 40,553 uses including 4,447 stores and 3,108 addresses. Of the stores, 1,353 were reached through aliases. A single store can contribute evidence to more than one input. The 22,744 unresolved uses include 19,173 call arguments, 1,595 ranges, 873 stores, 328 unmodeled aliases, 196 returns, 148 unresolved selectors, 408 other unsupported uses, 12 incomplete subtrees and 11 limited inputs. More unresolved uses can coexist with fewer unknown inputs because the walk follows aliases to their consumers.

## Performance

The paired runner used Linux amd64 and Odin `dev-2026-12:709b1cf51` with `-o:speed`. The frozen snapshot contains 373 files and 84,419 lines from `72554f4` with fingerprint `14beb38e8be7`. The scope includes active project files and excludes tests and dependency bodies, with default collections and defines. Each fresh process used identical source for both binaries. Runs alternated order and excluded two warm-up pairs per workload.

The engine comparisons use the branch immediately before this change (`065d90e`, phase 1 plus intervening merges) and the stored phase 0 engine (`6844356`). The desktop comparisons use the saved phase 1 (`30562c4`) and phase 0 executables. Desktop deltas can include unrelated editor changes since phase 1. The candidate for both is `14bc1a8`. Tables show per-build medians and within-pair changes with the middle 50% in brackets. Separate runs can have different phase 2 medians.

### Engine

| Metric | Phase 1 → 2 | Change [Q1, Q3] | Phase 0 → 2 | Change [Q1, Q3] |
| --- | ---: | ---: | ---: | ---: |
| Odviser catalog, ms | 315.61 → 312.57 | -3.13 [-8.48, +3.16] | 310.04 → 317.60 | +4.37 [-4.02, +19.26] |
| Odviser State build, ms | 140.26 → 160.08 | +20.36 [+10.90, +25.06] | 131.61 → 155.76 | +24.15 [+21.17, +29.60] |
| Odviser retained, MiB | 19.99 → 21.39 | +1.40 [+1.40, +1.40] | 16.97 → 21.39 | +4.42 [+4.42, +4.42] |
| Odviser peak, MiB | 499.84 → 504.71 | +4.85 [+4.71, +4.99] | 489.66 → 504.81 | +15.13 [+15.01, +15.35] |
| Odviser CPU, ms | 1,018.43 → 1,026.06 | +12.73 [-9.30, +34.36] | 987.30 → 1,039.89 | +36.29 [+2.73, +89.10] |
| Odviser raw lookup p95, µs | 4.40 → 4.67 | +0.24 [-0.46, +1.07] | 4.14 → 4.76 | +0.48 [+0.28, +0.73] |
| Odviser grouped p95, µs | 64.11 → 67.73 | +1.65 [-1.01, +10.56] | 68.22 → 59.22 | -3.48 [-12.29, -0.96] |
| Odviser largest list p95, µs | 31.38 → 32.70 | +2.90 [+0.24, +6.67] | 32.39 → 28.41 | -2.27 [-8.17, +5.04] |
| 10k catalog, ms | 13.19 → 13.33 | +0.31 [+0.09, +0.65] | 12.54 → 12.56 | +0.10 [-0.30, +0.43] |
| 10k State build, ms | 20.28 → 20.69 | +0.80 [-0.22, +1.66] | 19.31 → 19.82 | +0.39 [+0.16, +0.81] |
| 10k retained, MiB | 4.25 → 4.25 | 0.00 [0.00, 0.00] | 4.25 → 4.25 | 0.00 [0.00, 0.00] |
| 10k peak, MiB | 41.10 → 41.13 | +0.09 [-0.16, +0.18] | 40.79 → 41.16 | +0.47 [+0.32, +0.55] |
| 10k grouped p95, µs | 3.71 → 3.73 | +0.06 [-0.28, +0.48] | 3.65 → 3.72 | +0.09 [-0.13, +0.55] |
| 100k catalog, ms | 120.09 → 122.83 | +0.53 [-3.80, +9.09] | 115.82 → 114.39 | -1.32 [-5.64, +0.38] |
| 100k State build, ms | 215.42 → 216.78 | +0.54 [-2.13, +5.43] | 200.37 → 205.81 | +4.91 [-0.37, +5.78] |
| 100k retained, MiB | 38.56 → 38.56 | 0.00 [0.00, 0.00] | 38.56 → 38.56 | 0.00 [0.00, 0.00] |
| 100k peak, MiB | 344.42 → 344.94 | +0.53 [+0.33, +0.73] | 341.92 → 344.95 | +3.06 [+2.94, +3.11] |
| 100k grouped p95, µs | 4.28 → 4.17 | -0.12 [-0.83, +0.15] | 4.06 → 4.00 | -0.06 [-0.20, +0.05] |

The comparison with phase 1 used 20 measured pairs per workload. The cumulative comparison used 10. The 10k and 100k record controls contain no supported inputs. They produced no alias edges, used no alias arena blocks and kept their original retained storage. Parameter lookup latency is unavailable for these two controls.

On Odviser, the graph had 50,321 edges, including connections between local values that never received a parameter origin. There were 16,774 merges and at most 16 origins per value. Five of the 11 limited inputs retained a direct write. The other six remained unknown.

The separate instrumented runs measured 1,083,392 bytes (1.03 MiB) of peak alias arena storage and 4,630,240 bytes (1,211 per input) of retained parameter storage. The median propagation time was 2.66 ms. The binding, path and use timers summed to 55.89 ms, and publication took 3.15 ms. These timers include clock and tracker overhead. Use the paired uninstrumented build delta for total cost. The median lookup p95 was 0.62 µs across batches of 200 source-ordered inputs.

The [engine thresholds](../state-parameter-effects-plan.md#proposed-budgets-for-the-frozen-odviser-workload) held. Compared with phase 0 the median paired cost was **+24.15 ms**, **+4.42 MiB retained** and **+15.13 MiB process peak**. Against the immediate predecessor the paired cost was **+20.36 ms** and **+1.40 MiB retained**. Both comparisons put the total median build near 160 ms. Retained memory leaves just 0.58 MiB under the cumulative 5 MiB allowance. Measure the space for phase 3 call evidence before committing to a retained call graph.

As a second real workload, Odin's `core:strings` package supplied 6,005 lines across six files. Over ten phase 1 and phase 2 pairs, the median build change was +0.015 ms [−0.219, +0.054] and retained storage decreased by 1,520 bytes. Direct captures matched. Of 78 inputs, 18 were direct, three read-only and 57 unknown. No input hit a limit.

### Scaling local aliases

| Workload | Local control, ms | Control change [Q1, Q3] | Alias, ms | Alias change [Q1, Q3] | Edges / merges | Largest set | Limited | Peak KiB |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Chain 10 | 0.21 → 0.21 | -0.01 [-0.04, +0.02] | 0.17 → 0.15 | +0.03 [-0.04, +0.06] | 10 / 0 | 1 | 0 | 16.1 |
| Chain 100 | 0.21 → 0.28 | -0.01 [-0.04, +0.05] | 0.26 → 0.19 | +0.01 [-0.05, +0.05] | 100 / 0 | 1 | 0 | 16.1 |
| Chain 1,000 | 0.82 → 1.03 | +0.08 [-0.16, +0.55] | 0.86 → 0.95 | +0.22 [-0.09, +0.77] | 1,000 / 0 | 1 | 0 | 160.2 |
| Chain 10,000 | 3.79 → 4.58 | +0.69 [+0.26, +1.18] | 3.57 → 5.32 | +1.75 [+1.38, +2.07] | 10,000 / 0 | 1 | 0 | 1,570.0 |
| Width 2 | 0.10 → 0.31 | +0.14 [+0.13, +0.16] | 0.18 → 0.25 | +0.12 [-0.01, +0.15] | 4 / 1 | 2 | 0 | 16.1 |
| Width 8 | 0.14 → 0.21 | +0.10 [+0.07, +0.13] | 0.09 → 0.17 | +0.09 [+0.03, +0.15] | 22 / 7 | 8 | 0 | 16.1 |
| Width 16 | 0.08 → 0.09 | +0.01 [-0.02, +0.04] | 0.11 → 0.16 | +0.06 [+0.03, +0.14] | 46 / 15 | 16 | 0 | 16.1 |
| Width 32 | 0.09 → 0.11 | +0.04 [+0.01, +0.08] | 0.34 → 0.51 | +0.25 [+0.13, +0.26] | 94 / 31 | 16 | 32 | 48.1 |
| Width 128 | 0.36 → 0.89 | +0.52 [+0.30, +0.70] | 0.75 → 1.79 | +1.22 [+0.22, +1.89] | 382 / 127 | 16 | 128 | 304.5 |

The [scaling driver](../../../tools/state_bench/aliases.py) used ten measured pairs at each size. The control and alias versions have the same number of assignments. In the control all pointers originate in a local cell. In the other version the first assignment in a chain, or each alternative in a branch, originates in an input. Both columns compare the phase 1 engine with phase 2 on identical source. Edges, merges, largest set, inputs meeting a limit and peak arena size describe phase 2 on the alias version.

The 10,000-link chain took 5.32 ms to index in phase 2. Propagation alone took 0.55 ms and the temporary arena peaked at 1.53 MiB. Every chain kept one origin and reported the terminal write. All controls had zero parameter origins and no parameter writes. The branch controls still allocate snapshots of local values, reaching 144 KiB at width 128.

Through width 16 every possible input received the write. At widths 32 and 128, all inputs received a limit marker. The 16 represented origins retained write evidence and the other 16 or 112 remained unknown. No overflow produced a read-only answer.

### Desktop

| Metric | Phase 1 → 2 | Change [Q1, Q3] | Phase 0 → 2 | Change [Q1, Q3] |
| --- | ---: | ---: | ---: | ---: |
| Attached, first display, ms | 200.00 → 200.01 | 0.00 [-8.33, +16.69] | 183.33 → 200.01 | +33.29 [+8.35, +33.34] |
| Attached, second tab, ms | 33.33 → 33.34 | 0.00 [0.00, 0.00] | 33.34 → 33.33 | 0.00 [0.00, 0.00] |
| Attached, idle Source CPU p95, ms | 1.19 → 1.35 | -0.09 [-0.22, +0.25] | 1.80 → 1.62 | -0.17 [-0.25, -0.11] |
| Attached, idle result CPU p95, ms | 1.12 → 1.13 | 0.00 [-0.19, +0.15] | 1.27 → 1.08 | -0.18 [-0.22, +0.07] |
| Awaiting syntax, first display, ms | 283.57 → 283.36 | +0.01 [-8.34, +24.99] | 266.68 → 316.67 | +33.76 [+33.33, +50.00] |
| Awaiting syntax, second tab, ms | 33.34 → 33.34 | 0.00 [0.00, 0.00] | 33.33 → 33.34 | 0.00 [0.00, 0.00] |
| Awaiting syntax, idle Source CPU p95, ms | 1.76 → 1.65 | -0.12 [-0.35, +0.33] | 1.22 → 1.44 | +0.02 [-0.19, +0.55] |
| Awaiting syntax, idle result CPU p95, ms | 1.04 → 1.10 | +0.01 [-0.20, +0.14] | 0.96 → 1.30 | +0.22 [-0.15, +0.61] |
| Memory preload, first display, ms | 199.96 → 216.62 | +16.69 [+0.01, +33.34] | 183.29 → 199.96 | +16.69 [+16.68, +33.34] |
| Memory preload, second tab, ms | 33.34 → 33.34 | 0.00 [0.00, 0.00] | 33.34 → 33.34 | 0.00 [0.00, 0.00] |
| Memory preload, idle Source CPU p95, ms | 1.71 → 1.51 | -0.37 [-0.54, +0.52] | 1.46 → 1.69 | -0.02 [-0.37, +0.40] |
| Memory preload, idle result CPU p95, ms | 1.12 → 1.07 | 0.00 [-0.24, +0.05] | 1.18 → 1.00 | -0.04 [-0.27, +0.02] |

Seven measured pairs per mode used SDL dummy video, software rendering and the 60 Hz presentation cap. These measurements exclude physical GPU presentation. Compared with phase 0 the largest paired median first-display change was +33.76 ms. Reuse stayed within 0.002 ms of the baseline. Both met the thresholds. Every process waited for the first request, shared one build across two tabs, issued two queries and added no builds or queries during 20 idle frames. Memory was still pending at first display in every measured preload process.

The first cached comparison with phase 0 showed a +0.221 ms paired increase in idle result CPU p95, with wide variation. I repeated just the cached mode for 20 measured pairs after priming the cache with both executables. The median paired change was **+0.002 ms** [−0.150, +0.252]. First display changed by +33.19 ms [+16.67, +33.48] and reuse by 0.000 ms [−0.001, 0.000]. The larger idle increase did not recur.

## Reproduce

Follow the [build steps](../../../tools/state_bench/README.md#prepare-artifacts-on-linux) at each revision. Use the phase 0 source snapshot for all comparisons. The example assumes the pre-change build is under `effects-2/pre`. To repeat the supplementary source comparison, substitute `"$(odin root)/core/strings"` as the project in the first command and use ten pairs.

```sh
base=build/state-bench/effects-0
one=build/state-bench/effects-1
out=build/state-bench/effects-2
previous="$out/pre"
python3 tools/state_bench/run.py --project "$base/src" --repeat 20 --coverage --queries --parameters \
  --compare "$previous/engine" "$out/engine" --revisions 065d90e 14bc1a8
python3 tools/state_bench/run.py --project "$base/src" --repeat 10 --coverage --queries \
  --compare "$base/engine" "$out/engine" --revisions 6844356 14bc1a8
python3 tools/state_bench/aliases.py --repeat 10 \
  --compare "$previous/engine" "$out/engine" --revisions 065d90e 14bc1a8
python3 tools/state_bench/desktop.py --project "$base/src" --repeat 7 \
  --compare "$one/desktop" "$out/desktop" --revisions 30562c4 14bc1a8
python3 tools/state_bench/desktop.py --project "$base/src" --repeat 7 \
  --compare "$base/desktop" "$out/desktop" --revisions 6844356 14bc1a8
```

The raw JSONL files under `build/state-bench/` contain executable hashes, environment details, full source fingerprints and individual samples. These logs and the saved direct captures are local, ignored artifacts.

- `alias-pairs-1797730796790326755.jsonl`
- `cached-repeat-1797730849601003788.jsonl`
- `desktop-pairs-1797730665629565709.jsonl`
- `desktop-pairs-1797730731471710309.jsonl`
- `engine-pairs-1797730478403334463.jsonl`
- `engine-pairs-1797730604399214615.jsonl`
- `strings-pairs-1797730817732902172.jsonl`
