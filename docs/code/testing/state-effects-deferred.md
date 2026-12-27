# Phase 12 · Deferred writes through local aliases

The [implementation](../../../src/engine/state_access.odin) now observes a local receiver before resolving a field introduced by `using`. For example, the following procedure changes the caller's field to 52. Previously the source contract and the saved expectation both verified.

```odin
Node :: struct { value: int }

// odviser:readonly p
later :: proc(p: ^Node) {
    local: Node
    using q := &local
    defer value = 52
    q = p
}
```

The write now appears at `value` with the alias and deferred markers. The procedure reports **Direct**, a forwarding caller reports **Indirect** and both contracts report **Violated**. The CLI exits with status 1. A block that finishes before `q = p` leaves the caller unchanged and verifies.

## What the analysis tracks

- [Alias watches](../../../src/engine/state_aliases.odin) collect possible assignments to the receiver until the enclosing block exits. A deferred block and a compile-time `when` arm use the enclosing scope. An inner runtime block can finish while an outer defer still observes the same local.
- Each assignment feeds one watch per live receiver and scope. New watches forward later assignments to earlier defers. A later defer cannot inherit a binding that had already been replaced before it was registered.
- A saved address can outlive the block in which it was taken. An address of a field reached through a pointer pins that target. An address of an inline field keeps its path if the containing local is subsequently assigned.
- Analysis is conservative. It can include intermediate bindings that a subsequent reassignment replaces before exit. It does not execute every possible path or simulate the exact order of all deferred statements.

## Check it in the desktop app

Open a copy of [the alias fixture](../../../tests/fixtures/state_aliases/main.odin) as a project. In Visual Code, inspect the parameter `p` in each procedure and select **Analyze parameter**. Use **Expect read-only** to try the contract results without editing source.

| Procedure | Expected result | Evidence |
| --- | --- | --- |
| `late_using` | Direct, violated | Deferred write to `value` after rebinding |
| `late_caller` | Indirect, violated | Call to `late_using` and its write |
| `late_call` | Indirect, violated | Deferred call to `chain` through `next` |
| `late_copy` | Direct, violated | Shared `next.value` and `data[0]` change, the inline field is local |
| `late_restore` | Direct, violated | Two writes, even though the final value is unchanged |
| `late_scoped` | Read-only, verified | Both deferred writes finish before the reassignment |
| `using_pin` | Read-only, verified | The saved address still points into a local record |

## Correctness checks

The [acceptance tests](../../../tests/state_aliases.odin) run the procedures and check caller-visible values. They also check the labels, paths, deferred markers and call evidence on cold and reattached syntax for Linux and Windows amd64. The [CLI tests](../../../tools/state_bench/test_bench.py) exercise both sources of read-only expectations.

- All 12 fixture packages passed `odin check` on both targets. Direct snapshots matched Phase 0 in both syntax modes. Twenty seeded declaration orders and two builds per order preserved the effects and relative evidence on 348 fixture inputs. The 13 new inputs cover seven direct, two indirect and four read-only cases.
- The release app and the query driver matched on a copy of Phase 11 with 3,941 saved expectations. Of those, 576 verified, 2,010 were violated and 1,355 were unverified, including 44 inputs guarded by file-level parser errors. They also agreed on a generated project with 10,000 expectations and on the three-input regression example. The saved metadata was unchanged.
- All 33,218 pre-existing parameter listings below matched Phase 11 after removing the counter header. The read-only audit reported zero contradictions. The executable controls are important because an audit based on recorded evidence alone did not detect the original missing write.

| Source | Direct | Indirect | Read-only | Unknown | Alias limit |
| --- | ---: | ---: | ---: | ---: | ---: |
| Phase 11 Odviser | 1,378 | 714 | 641 | 1,365 | 21 |
| Original Odviser | 1,280 | 661 | 596 | 1,288 | 16 |
| Odin core | 16,569 | 1,880 | 1,675 | 5,171 | 109 |

On Phase 11 Odviser, 580 unknown inputs had call gaps, 220 stores, 210 unsupported operations, 90 alias gaps, 75 returns, 54 range bindings, 20 unresolved references, six limits and five incomplete bodies. These counts overlap. Another 411 inputs inherited uncertainty only from callees.

## Engine performance

The cumulative State build on the original project was **214.39 ms** after syntax was available. The paired change was **+22.18 ms** and the index retained **1.60 MiB** more than Phase 0. These results meet the [cumulative budgets](../state-parameter-effects-plan.md#proposed-budgets-for-the-frozen-odviser-workload).

The first two columns of measurements give independent medians and the median change within each alternating pair, with inclusive quartiles. Peak process memory includes the catalog. Retained memory covers only the State index.

| Workload and comparison | Build ms before → after | Paired ms [Q1, Q3] | Retained change MiB | Peak change MiB |
| --- | ---: | ---: | ---: | ---: |
| Original vs Phase 0 | 189.70 → 214.39 | +22.18 [+7.59, +44.85] | +1.60 | −6.54 |
| Phase 11 project vs Phase 11 | 235.09 → 225.11 | +0.57 [−15.43, +14.47] | 0 | +0.25 |
| 10,000 generated lines vs Phase 11 | 33.45 → 31.64 | −1.66 [−2.91, +1.14] | 0 | +0.09 |
| 100,000 generated lines vs Phase 11 | 364.77 → 367.53 | +7.33 [−14.20, +15.47] | 0 | +0.02 |

On the Phase 11 project both indexes retained 20,555,672 bytes. The paired build-time ranges against Phase 11 all included zero. The generated record controls exercise direct queries and have no tracked parameters.

| Workload | Catalog ms | Grouped p95 µs | Large result p95 µs | Parameter p95 µs | Explanation p95 µs |
| --- | ---: | ---: | ---: | ---: | ---: |
| Original | 396.12 | 92.21 | 48.71 | 0.82 | 1.25 |
| Phase 11 project | 441.40 | 101.73 | 38.92 | 1.00 | 1.65 |

The repeated-defer regression uses 500 deferred field updates on one local followed by 500 assignments. The first implementation linked every assignment to every defer, producing 251,503 edges and 20,430,848 bytes of peak alias scratch. Sharing future assignments within the scope reduced this to **2,502 edges and 393,728 bytes**. All 500 writes were reported without hitting a limit. The test caps edge count relative to input size instead of timing a short process.

The 10,000-link alias chain retained its one direct write and took 6.76 ms to index. The paired change was +0.03 ms [−3.05, +0.86]. With 128 possible inputs the 16-origin limit yielded 16 direct writes, 112 unknowns and zero read-only results. Both workloads retained the same number of bytes as Phase 11.

## Desktop performance

The desktop comparisons used the original project. Each mode built the index once and issued two queries. All cumulative first-display changes were under 100 ms. The median change on reuse was less than 0.01 ms in every comparison.

| Mode | Paired first display vs Phase 0, ms [Q1, Q3] | Paired first display vs Phase 11, ms [Q1, Q3] |
| --- | ---: | ---: |
| Attached syntax | +16.72 [+15.20, +42.68] | +5.76 [−8.77, +23.30] |
| Cached syntax | +70.06 [+28.85, +98.89] | +24.35 [−48.91, +29.52] |
| Concurrent Memory preload | +44.54 [+14.97, +52.38] | +1.16 [−8.46, +9.06] |

Median time to the first parameter label was 302 ms with attached syntax, 453 ms with cached syntax and 296 ms during preload. Selecting the next input took 33 ms, and the first page of an explanation took 17 ms in all three modes. A 10,000-procedure chain returned the first 32 hops in the same 17 ms.

## Desktop verification

The Linux release build ran 310 acceptance, 355 app, 25 UI, five desktop and 22 Memory semantic tests, plus two renderer tests. All passed, along with 33 Python benchmark tests. The Windows amd64 app, engine, driver and fixtures passed target checks. Native Windows execution remains untested.

The exploration smoke initially failed on a project where the selected file was at row 93. The test used the previous frame’s collapsed tree height to calculate scrolling and clicked at y = 2,233 in a 900-pixel window. The [smoke driver](../../../src/app/catalog_tree_smoke.odin) now waits one layout pass after expansion before scrolling. It keeps the same collapse and reopen assertions. The release app passed with copies of the current source in the checkout and under `/tmp`. Each run covered 901 Odin files, 25,646 declarations and 105,119 relationships. The separate authoring smoke requires writable projects, which this branch disables.

## Reproduction

Use the [Linux build instructions](../../../tools/state_bench/README.md#prepare-artifacts-on-linux) for Phase 0 (`6844356`), Phase 11 (`497b9b7`) and Phase 12 (`e52aec4`). The separate smoke-test adjustment in `670b5a6` only changes the frame used to scroll a test tree. The performance binaries used the analysis revision. Measurements used Void Linux amd64, Odin `dev-2026-12:709b1cf51`, `-o:speed`, the host target, active project files, no extra collections or defines, and no tests or dependencies in the project scope.

| Input | Files | Lines | Dataset SHA-256 |
| --- | ---: | ---: | --- |
| Original Odviser `72554f4` | 373 | 84,419 | `14beb38e8be72583bc24cfc11317bc2ad7f2878c3f79e7a37aa507799ce147fd` |
| Phase 11 Odviser `497b9b7` | 405 | 90,882 | `efb29959ca88698ada4a7c8090b64c71fd513d803c277331a1076885913a8fb1` |
| Installed Odin core | 1,568 | 686,723 | `c0f74a7a1625db88845a63810c7a4ce8e1e08f25e42e17c3f689c88a36229a74` |

Each comparison alternates fresh processes and discards the first two warm-up pairs. Engine and alias runs use ten measured pairs per workload. Desktop runs use seven pairs per mode with SDL software rendering.

```sh
base=build/state-bench/effects-0
prev=build/state-bench/effects-11
out=build/state-bench/effects-12
git archive 497b9b7 src | tar -x -C "$out"
sh build.sh --release --test
python3 tools/state_bench/test_bench.py
"$out/engine" "$out/src" --audit-read-only
python3 tools/state_bench/run.py --project "$base/src" --project-only --repeat 10 --queries --coverage --parameters \
  --compare "$base/engine" "$out/engine" --revisions 6844356 e52aec4
python3 tools/state_bench/run.py --project "$out/src" --repeat 10 --queries --coverage --parameters \
  --compare "$prev/engine" "$out/engine" --revisions 497b9b7 e52aec4
python3 tools/state_bench/desktop.py --project "$base/src" --repeat 7 \
  --compare "$base/desktop" "$out/desktop" --revisions 6844356 e52aec4
python3 tools/state_bench/desktop.py --project "$base/src" --repeat 7 --parameters \
  --compare "$prev/desktop" "$out/desktop" --revisions 497b9b7 e52aec4
python3 tools/state_bench/aliases.py --repeat 10 \
  --compare "$prev/engine" "$out/engine" --revisions 497b9b7 e52aec4
project=$(mktemp -d)
cp -R src "$project/source"
SDL_VIDEODRIVER=dummy SDL_RENDER_DRIVER=software build/Odviser --explore "$project/source" --exploration-smoke
```

Raw measurements and executable fingerprints are in the ignored local directory `build/state-bench/`.

- `engine-pairs-1797748352604456910.jsonl` and `engine-pairs-1797748403888208462.jsonl` cover the Phase 0 and Phase 11 comparisons.
- `desktop-pairs-1797748615600727970.jsonl` and `desktop-pairs-1797748695896559990.jsonl` cover the desktop modes and parameter actions.
- `alias-pairs-1797748849790503874.jsonl` covers the chain and branch controls.
- `effects-12/fixtures.log`, `effects-12/core.txt.gz` and `effects-12/projects.log` contain the declaration-order checks, direct core snapshot and saved expectation results.
