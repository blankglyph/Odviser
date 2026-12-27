# Phase 1 results for direct parameter mutations

[Plan](../state-parameter-effects-plan.md) · [Phase 0 baseline](state-effects-baseline.md) · [Inspect a procedure](../../../tools/state_bench/README.md#inspect-parameter-effects)

The [engine](../../../src/engine/state_parameters.odin) now answers which typed pointer and slice parameters a procedure writes through directly. The [State walk](../../../src/engine/state_walk.odin) collects evidence while it visits the existing body. The benchmark driver exposes the results before the planned desktop integration.

## Reading the result

Query `state_parameter_query(&index, {entry, position})` with a procedure declaration from the same catalog and a zero-based input position. Count every input slot, including ordinary scalar arguments. A ready result borrows its binding, uses and structured paths from the index and attached syntax. Invalidate it with that generation. Missing or unsupported keys, pending syntax, cancelled builds and stale catalogs cannot yield a read-only result.

The binding offset differentiates parameters from shadowing locals. A field step retains its declaring type and member identity. Promoted fields include their embedding route. Explicit dereferences, indexing and slicing have distinct steps. A write can also be conditional, deferred, or both. A known write takes precedence over incomplete evidence, which remains in the use list.

For example, in the [test procedures](../../../tests/fixtures/state_parameters/main.odin), `take(p, dst)` assigns `dst.link = p`. The result for `dst` is **Direct** because the assignment writes a field. The result for `p` is **Unknown** because a pointer to that data escapes into other storage. In `address(p)`, discarding `&p.value` records an address use and leaves `p` **Read_Only**.

The result covers operations through that input. It cannot exclude a write through an independent global or another input referring to the same object. Local aliases, unmodeled calls and returns of references remain unresolved. A copied aggregate can contain a reference, so the walk conservatively treats forwarding that copy as unknown. Inline values and other unsupported formal types have no summary.

## Correctness

- All 274 acceptance tests, 338 desktop tests and 11 benchmark tests passed. The [parameter tests](../../../tests/state_parameters.odin) check the 22 original cases with phase-specific expectations and 29 inputs in a separate fixture. They verify source anchors, paths, declaration positions, shadowing, tuple assignments, selected compile-time arms, deferred writes, evidence priority and query lifetime. A forced nesting limit verifies uncertainty stays inside the affected procedure.
- For each fixture I shuffled the declarations with seeds 0 through 19 and built each order twice. All 51 inputs kept the same labels, evidence, flags and relative source locations.
- [Generated graphs](../../../tools/state_bench/README.md#generate-call-graphs) at size 100 covered chains, diamonds, cycles and fan-out in original order and shuffled with seed 42. All eight writing leaves and eight reading leaves matched the oracle. All 2,404 wrappers reported an unresolved alias, as expected before phases 2 and 3.
- Linux and Windows amd64 fixture checks passed. Direct snapshots for the access, query, effects and parameter fixtures matched between the old cold driver and the new driver after cache reattachment for both targets.
- The frozen project produced 68,971 sites, 5,270 queried targets, 87,905 occurrences and 1,882 project gaps. Both versions produced the same complete direct capture with cold and reattached syntax. Its SHA-256 still begins `42017e7f5565`. The independent assignment walk resolved 7,134 of 7,392 explicit selector destinations. These figures measure preservation of the existing direct analysis.
- In the original 22 cases, six inputs had direct writes, three were inferred read-only and 13 remained unknown. The first reported write for each of the six matched the expected source expression. No expected write or ambiguous case was classified read-only. The complete project has no independent label for every input.

## Coverage on Odviser

The frozen input contains 3,825 supported inputs with 28,699 recorded uses. The index identified 3,094 direct stores and 2,356 address uses. Of these inputs, **880** had direct writes, **241** were inferred read-only and **2,704** remained unknown.

| Why a use was unresolved | Uses |
| --- | ---: |
| Call argument | 13,631 |
| Local binding or copy | 1,889 |
| Range iteration | 1,128 |
| Assignment to storage | 360 |
| Other unsupported use | 264 |
| Return | 132 |
| Unresolved selector | 76 |
| Incomplete subtree | 12 |

These 17,492 uses include cases where a separate direct store already proves mutation. A single input may have many unresolved uses.

## Performance

The [paired runner](../../../tools/state_bench/README.md#parameter-analysis-baseline-and-paired-comparisons) compared phase 0 (`6844356`) with phase 1 (`30562c4`). The previous and cumulative comparisons coincide. Both used Odin `dev-2026-12:709b1cf51`, `-o:speed`, Linux amd64 and the same frozen 84,419 lines from `72554f4`. Tests and dependency bodies were excluded. Runs alternated order, with two warm-up pairs excluded per workload. Columns show separate medians and the median within-pair change with its middle 50% in brackets.

### Engine · 20 measured pairs per workload

| Metric | Phase 0 | Phase 1 | Change [Q1, Q3] |
| --- | ---: | ---: | ---: |
| Odviser catalog, ms | 452.11 | 458.49 | +6.35 [-15.83, +28.33] |
| Odviser State build, ms | 201.99 | 213.59 | +12.66 [+2.60, +18.99] |
| Retained State storage, MiB | 16.97 | 19.99 | +3.02 [+3.02, +3.02] |
| Process peak, MiB | 489.41 | 499.76 | +10.32 [+10.07, +10.56] |
| Process CPU, ms | 1,246.15 | 1,267.02 | +9.57 [-14.26, +29.66] |
| Raw lookup p95, µs | 6.72 | 6.69 | -0.25 [-1.37, +0.68] |
| Grouped query p95, µs | 105.27 | 101.43 | +3.77 [-14.52, +15.90] |
| Largest list p95, µs | 50.45 | 50.12 | -0.64 [-5.61, +4.29] |
| 10k catalog, ms | 17.30 | 18.01 | -0.13 [-2.52, +1.77] |
| 10k State build, ms | 31.24 | 32.25 | +0.70 [-5.30, +5.33] |
| 10k retained, MiB | 4.25 | 4.25 | +0.00 [+0.00, +0.00] |
| 10k peak, MiB | 40.90 | 41.25 | +0.32 [+0.15, +0.45] |
| 10k grouped query p95, µs | 5.61 | 6.42 | +0.53 [-0.24, +1.36] |
| 100k catalog, ms | 138.65 | 138.24 | -2.52 [-6.39, +8.14] |
| 100k State build, ms | 270.31 | 285.16 | +5.75 [-16.89, +53.01] |
| 100k retained, MiB | 38.56 | 38.56 | +0.00 [+0.00, +0.00] |
| 100k peak, MiB | 341.81 | 344.46 | +2.55 [+2.47, +2.81] |
| 100k grouped query p95, µs | 5.86 | 6.25 | +0.06 [-0.49, +0.73] |

The 10k and 100k record controls contain scalar formal parameters and many pointer fields on local records. They produced no parameter summaries, so lookup latency is unavailable. Their retained State bytes and direct captures matched phase 0. Peak RSS includes scratch storage. The absolute 250 ms review threshold applies to Odviser.

### Parameter measurements

The parameter arrays, paths and lookup map retained 3,162,600 bytes, or **827 bytes per supported input**. A separate instrumented run measured a median **55.18 ms** summed across registration, path construction and use recording, plus **3.24 ms** to publish summaries. These figures include per-operation clock reads and allocation tracking. Use the uninstrumented paired delta of **+12.66 ms** to estimate the overall indexing cost. The separate lookup batch took **0.95 µs at p95** across 200 source-ordered selections per process. This is the first measurement for that API.

Phase 1 stayed within the [engine review thresholds](../state-parameter-effects-plan.md#proposed-budgets-for-the-frozen-odviser-workload). On this run, about 36 ms remain under the total build threshold and about 2 MiB under the cumulative retained-memory allowance. Later phases should remeasure both before retaining additional paths.

### Desktop · Seven measured pairs per mode

| Metric, ms | Phase 0 | Phase 1 | Change [Q1, Q3] |
| --- | ---: | ---: | ---: |
| Attached, first display | 216.67 | 216.66 | +16.66 [-8.53, +16.68] |
| Attached, second tab | 33.34 | 33.34 | +0.00 [-0.00, +0.00] |
| Attached, idle Source CPU p95 | 1.97 | 1.95 | -0.02 [-0.22, +0.02] |
| Attached, idle result CPU p95 | 1.19 | 1.21 | +0.06 [-0.00, +0.17] |
| Awaiting syntax, first display | 333.85 | 334.20 | +2.72 [-43.65, +17.69] |
| Awaiting syntax, second tab | 33.34 | 33.34 | +0.00 [-0.00, +0.00] |
| Awaiting syntax, idle Source CPU p95 | 1.94 | 1.89 | -0.04 [-0.10, +0.04] |
| Awaiting syntax, idle result CPU p95 | 1.18 | 1.13 | -0.05 [-0.11, -0.01] |
| Memory preload, first display | 216.57 | 233.29 | +33.34 [+8.33, +42.68] |
| Memory preload, second tab | 33.34 | 33.34 | -0.00 [-0.00, +0.00] |
| Memory preload, idle Source CPU p95 | 1.95 | 1.86 | -0.02 [-0.14, +0.01] |
| Memory preload, idle result CPU p95 | 1.23 | 1.16 | -0.00 [-0.11, +0.06] |

The largest median increase for first display was **33.34 ms** with Memory preload. Preload was still pending in all 14 measured processes in that mode. Second-tab changes were within 0.002 ms. Both operations met the desktop thresholds. These runs used SDL dummy video and software rendering at 60 Hz, so physical GPU presentation remains unmeasured.

No State build started before the first request. Each process shared one build across both tabs and ran two queries in total. The 20 idle frames added no builds or queries. With syntax attached, median idle result CPU p95 rose by 0.055 ms. This exceeded the upper quartile of the Phase 0 self-comparison (+0.041 ms) but stayed within its observed range (−0.122 to +0.192 ms). The other two modes showed no increase. Phase 1 runs no parameter analysis on idle frames.

## Reproduce

Use the build steps in the [benchmark guide](../../../tools/state_bench/README.md#prepare-artifacts-on-linux) once per revision. Keep the phase 0 copy of `src` for both.

```sh
base=build/state-bench/effects-0
out=build/state-bench/effects-1
python3 tools/state_bench/run.py --project "$base/src" --repeat 20 --coverage --queries --parameters \
  --compare "$base/engine" "$out/engine" --revisions 6844356 30562c4
python3 tools/state_bench/desktop.py --project "$base/src" --repeat 7 \
  --compare "$base/desktop" "$out/desktop" --revisions 6844356 30562c4
```

The original machine retains the raw logs in `build/state-bench/engine-pairs-1797721994127636985.jsonl` and `build/state-bench/desktop-pairs-1797722461892611664.jsonl`. Their headers include the executable hashes and compiler version. The logs, capture files, frozen source and optimized binaries stay outside Git.
