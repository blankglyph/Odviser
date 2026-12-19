# State Explorer parameter analysis baseline

[Implementation plan](../state-parameter-effects-plan.md) · [Reproduction commands](../../../tools/state_bench/README.md#parameter-analysis-baseline-and-paired-comparisons) · [Frozen fixture results](../../../tools/state_bench/fixtures/state_effects.txt)

Phase 0 preserves the direct analysis at `72554f4`. No production source changed. The timings compare each optimized executable with itself to measure variation. Parameter classification, propagation and explanation timing begin in later phases.

## Correctness

The [fixture](../../../tests/fixtures/state_effects/main.odin) has 22 independently [labeled parameter cases](../../../tests/state_effects.odin). The tests check declarations, zero-based positions, unique source expressions, direct writes and observable effects. The expected labels include indirect writes, read-only inputs and unresolved uses for future queries. For example, `copy_value` changes a local field while `shared` writes through a copied slice. The test for `restore` checks that a write remains visible even when the final value is unchanged.

The benchmark compares four captures per workload, one cold and one reattached catalog on each side. The following counts matched exactly, including site identity, diagnostic associations, whole-value replacements and procedure groups. Query targets include unused project fields.

| Workload | Sites | Queried targets | Occurrences | Project gaps |
| --- | ---: | ---: | ---: | ---: |
| Odviser | 68,971 | 5,270 | 87,905 | 1,882 |
| 10k generated lines | 12,420 | 17,280 | 7,560 | 0 |
| 100k generated lines | 124,200 | 172,800 | 75,600 | 0 |

The independent assignment walk resolved 7,134 of 7,392 explicit selector destinations. The remaining 258 unresolved selectors and 1,866 indirect stores are separate counters. None of these counts establishes that a parameter is read-only. The [graph generator](../../../tools/state_bench/effects.py) supplies writing and read-only versions of chains, diamonds, cycles and high fan-out graphs.

The verification run passed 270 acceptance tests, 338 desktop tests and 10 benchmark tests. The benchmark suite checks valid fixtures for Linux and Windows targets and keeps partial inputs in temporary directories. A separate 10,000-hop chain passed Odin checking and produced one direct writer. Its expected answers record 10,000 indirect mutations for phase 3.

## Measurement conditions

The frozen input is the 373 Odin files in `src` at `72554f4`, totaling 84,419 lines. Target and scope were Linux amd64, active project sources, tests and dependency bodies excluded, default collections and no extra defines. Both executables used Odin `dev-2026-12:709b1cf51` with `-o:speed` on an Intel Core i7-8700K. The State benchmark includes the capture commands added in phase 0. All capture and coverage checks ran in separate processes from timing.

| Artifact | SHA-256 |
| --- | --- |
| Source fingerprint | `14beb38e8be72583bc24cfc11317bc2ad7f2878c3f79e7a37aa507799ce147fd` |
| State driver | `93d8eab1f2ad7a66547e781eb3575e267fa4329916dfbd564c59859dd99a0e70` |
| Desktop test | `c59cfa0cc09fda2370ccbd7454aa6c1244d138054fd1a9b245077f98b628fb64` |
| Uncompressed Odviser capture | `42017e7f55658e5921e92fe87f0f48de037c183e1162fc0c388719e74394bcb6` |

Two warm-up pairs per workload were excluded. Execution order alternated. A and B are medians of separate groups of fresh processes running the same binary. The delta is the median of B minus A within each pair. Brackets give the middle 50% of those paired differences.

## Engine

The initial ten pairs showed substantial timing variation. The reported run uses 20 measured pairs per workload and streams the untimed captures from disk to avoid inflating child peak memory. Catalog construction is separate from State indexing. Peak RSS and CPU cover the process. Query p95 values come from batches of 200 selections.

| Odviser metric | A | B | Paired delta [Q1, Q3] |
| --- | ---: | ---: | ---: |
| Catalog, ms | 415.28 | 437.64 | +8.19 [−17.04, +34.52] |
| State build, ms | 195.86 | 199.09 | +1.73 [−14.28, +12.36] |
| Retained State, MiB | 16.97 | 16.97 | 0 [0, 0] |
| Process peak, MiB | 489.55 | 489.64 | +0.05 [−0.16, +0.24] |
| Process CPU, ms | 1,268.42 | 1,278.70 | +10.87 [−27.85, +40.07] |
| Raw query p95, µs | 6.36 | 6.00 | −0.03 [−1.08, +0.96] |
| Grouped query p95, µs | 98.80 | 89.79 | +0.72 [−30.07, +16.10] |
| Largest list p95, µs | 47.67 | 49.88 | +1.38 [−6.53, +10.58] |

| Generated lines | State build A / B, ms | Paired delta [Q1, Q3], ms | Retained, MiB | Process peak A / B, MiB | Grouped p95 A / B, µs |
| --- | ---: | ---: | ---: | ---: | ---: |
| 10,000 | 27.16 / 27.03 | +1.54 [-2.99, +5.92] | 4.25 | 40.77 / 40.90 | 5.67 / 5.46 |
| 100,000 | 303.52 / 297.69 | -9.10 [-22.34, +13.47] | 38.56 | 341.81 / 342.02 | 5.62 / 5.58 |

## Desktop

Seven measured pairs per mode used SDL dummy video and software rendering at 1440 × 920 with the 60 Hz presentation limit. First display starts at the Outline action for `engine.Job.exit_code` and ends at the first presented result containing all six stores. Idle frame CPU excludes presentation.

| Mode | First display A / B, ms | Paired delta [Q1, Q3], ms | Second tab A / B, ms | Idle result p95 A / B, ms |
| --- | ---: | ---: | ---: | ---: |
| Attached | 233.87 / 233.34 | −16.66 [−25.39, +19.99] | 33.34 / 33.34 | 1.21 / 1.22 |
| Cached, awaiting syntax | 353.78 / 367.57 | −18.49 [−38.98, +32.29] | 33.34 / 33.34 | 1.23 / 1.22 |
| Memory preload | 249.95 / 233.54 | −0.12 [−16.55, +8.34] | 33.34 / 33.34 | 1.36 / 1.38 |

Each process shared one build across two tabs and ran exactly two queries. Idle frames added no builds or queries. Memory preload was still pending at first display in all 14 measured preload processes. The benchmark does not measure physical GPU presentation.

## How to judge subsequent phases

Use the [planned budgets](../state-parameter-effects-plan.md#proposed-budgets-for-the-frozen-odviser-workload) and compare both revisions on the same machine. The 250 ms absolute State build threshold leaves about 50 ms on this run, tighter than the 100 ms incremental allowance. Use at least ten engine and seven desktop pairs per mode. Repeat with 20 pairs if timing variation obscures a decision. A false read-only result or a changed direct capture requires investigation regardless of speed.

The original machine retains the frozen source and executables under `build/state-bench/effects-0/`. The raw logs are `engine-pairs-1797720680820462703.jsonl` and `desktop-pairs-1797720563991460764.jsonl` in `build/state-bench/`. These local artifacts are ignored by Git. Use the reproduction commands above to create fresh samples elsewhere.
