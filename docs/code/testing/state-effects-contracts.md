# Phase 10 · Read-only parameter contracts

Implementation `428b2fc` and parser recovery fix `858567b` on `codex/state-explorer`. [Plan](../state-parameter-effects-plan.md) · [Using contracts](../../../tools/state_bench/README.md#check-read-only-contracts) · [Phase 9](state-effects-witnesses.md)

## What the check means

Add `// odviser:readonly a, b` directly above a procedure. In the [fixture](../../../tests/fixtures/state_contracts/main.odin), `pair` reads `a` and assigns to `b.value`. The same comment produces a **Verified** result for `a` and a **Violated** result for `b`. For `indirect(r)` the evidence follows two calls and a local alias to the write in `store`.

The [checker](../../../src/engine/state_contracts.odin) reads line comments attached to active declarations and resolves names to input positions. It checks the results **after** aliases, returned references and call effects have stabilized. A known possible write violates the promise even if another path is uncertain. A gap without a known write, an unavailable body or an unresolved declaration condition leaves the promise **Unverified**. A bad target or malformed declaration produces an **Invalid** row. A duplicate adds an issue while preserving the first result.

The result covers access through that named input during the call in the current scope. A verified procedure can return an alias or mutate through another input. Callers still see actual effects and returned aliases. Odin treats the directive as a comment. Changing a comment cannot suppress evidence or force the solver to trust an external call.

The index stores a source-ordered array for recognized contracts. Each tracked input has a one-based reference in its existing storage, with zero for unmarked inputs. The [desktop review](../../../src/app/state_input_controls.odin) uses the same lazy index as direct queries. Filtering rebuilds the list of row indices. Selecting a violation opens its parameter explanation. A refreshed or restored view never reuses evidence from the previous catalog.

## Correctness

All **306 acceptance, 352 app and 29 benchmark tests** passed. The engine, desktop app and query driver also passed `odin check` for Windows amd64.

- [Engine tests](../../../tests/state_contracts.odin) assert exact inputs, comment positions, labels, mutation effects and return aliases on cold and reattached syntax. Linux amd64 gives 4 verified, 5 violated and 1 unverified. Windows amd64 activates a guarded write and gives 3 verified, 6 violated and 1 unverified. Runtime checks exercise the grouped parameters, transitive write and returned field pointer.
- Additional cases cover disabled tests and dependencies, active `when` branches, alias depth limits, cancellation, stale and pending syntax, duplicate and missing names, unsupported inputs, a foreign body and comment placement. A caller of a falsely annotated writer remains an indirect writer. A caller of an unresolved callback remains unknown.
- [Desktop tests](../../../src/app/state_contracts_test.odin) check the list, issue filter, source links, badges, write and gap navigation, paused workspace restore and callee edits in both directions. A separate SDL run on Odin core also exercised the existing input workflow.
- [CLI tests](../../../tools/state_bench/test_bench.py) check target selection, traces, syntax errors, individual failure statuses and clean project contents. The app and benchmark commands produced byte-identical reports on a single verified contract (exit 0) and the mixed fixture (exit 1). A valid unannotated project succeeds with a zero count. Detached or misspelled directives can go unrecognized. Run `odin check` separately.
- All 12 State fixture packages passed `odin check` for Linux and Windows amd64. Cold and reattached direct snapshots matched Phase 0 on both targets. On ten parameter fixtures, 335 inputs retained their Phase 9 labels and uses. For each fixture, 20 seeded declaration orders and two builds per order preserved relative use locations. The checks also compared field routes and contract outcomes for their respective fixtures.

### Annotating real procedures

A disposable Phase 9 source copy received contracts for 3,861 inputs, grouped by declaration. The check selected tracked inputs where the binding and a top-level named procedure start on the same line. The annotated app passed `odin check`. Both commands reported all 3,861 input names at the expected comment locations, with identical output and exit 1.

| Verified | Violated | Unverified | Invalid |
| ---: | ---: | ---: | ---: |
| 565 | 1,981 | 1,314 | 1 |

Of 609 inputs originally inferred read-only, one was the blank identifier `_`, which is invalid in a contract. Another 43 were in six files where Odin's tooling parser reported errors even before the comments were inserted. These remained unverified. The remaining 1,271 unverified inputs were already unknown.

**Parser limitation.** The tooling parser can return success after recovering within a declaration. In a separate malformed example, an unclosed struct swallowed an annotated writer. The initial checker reported zero contracts and exited successfully. The fix flags recovery in active files containing the marker, even if the declaration disappeared. Affected files can require review even when the compiler accepts them. Cold, reattached, target-specific and test-only cases cover this behavior. The CLI returns 1 and the desktop marks the list partial.

### Existing analysis

After removing the timing and counter header, the full parameter listings matched Phase 9 byte for byte. The read-only audit found zero contradictions across the three trees. The audit checks internal consistency and cannot establish soundness for arbitrary Odin programs.

| Source | Inputs | Direct | Indirect | Read-only | Unknown | Alias limit |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Phase 9 Odviser | 4,077 | 1,371 | 713 | 636 | 1,357 | 21 |
| Original Odviser | 3,825 | 1,280 | 661 | 596 | 1,288 | 16 |
| Odin core | 25,295 | 16,569 | 1,880 | 1,675 | 5,171 | 109 |

On Phase 9 Odviser, 575 unknown inputs involved calls, 218 stores, 206 unsupported operations, 88 aliases, 74 returns, 53 ranges, 20 unresolved references, 6 limits and 5 incomplete bodies. These sets overlap. Another 410 inputs inherited uncertainty solely from callees.

The direct snapshots agreed between each baseline and candidate on cold and reattached syntax. Phase 9 Odviser had 71,987 sites, 5,538 targets, 91,469 occurrences and 2,164 gaps. The original source had 68,971 sites, 5,270 targets, 87,905 occurrences and 1,882 gaps. Core had 524,104 sites, 9,710 targets, 512,988 occurrences and 57,892 gaps.

## Indexing and existing queries

The [cumulative thresholds](../state-parameter-effects-plan.md#proposed-budgets-for-the-frozen-odviser-workload) apply to the original 84,419-line project. State took **194.45 ms** after syntax was ready, with **+25.85 ms** paired against Phase 0 and **+1.60 MiB** retained. The paired process peak changed by **−6.78 MiB**. These results are within budget.

Each row shows the two medians and the median of the within-pair changes with its inclusive quartiles. Process peak includes the catalog. Retained memory covers the full State index.

| Input and baseline | State ms before → after | Paired ms [Q1, Q3] | Retained MiB before → after | Paired peak MiB |
| --- | ---: | ---: | ---: | ---: |
| Phase 9 source vs Phase 9 | 219.47 → 208.78 | −0.11 [−24.91, +24.39] | 19.62 → 19.62 | +0.12 |
| Original vs Phase 0 | 163.81 → 194.45 | +25.85 [+17.37, +46.17] | 16.97 → 18.58 | −6.78 |
| 10k generated lines vs Phase 9 | 22.88 → 24.53 | +1.05 [−1.01, +3.83] | 2.89 → 2.89 | +0.12 |
| 100k generated lines vs Phase 9 | 264.18 → 266.19 | −9.51 [−25.17, +7.14] | 25.29 → 25.29 | +0.09 |

A separate 20-pair repeat on the Phase 9 tree measured 196.54 → 200.23 ms, paired −7.26 ms [−23.99, +19.70]. Both runs showed enough variation to obscure small changes. Neither showed a consistent build-time increase.

The unannotated Phase 9 tree retained exactly 20,568,648 bytes in both builds. The generated record controls have no tracked inputs.

| Input and baseline | Catalog ms before → after | Process CPU ms before → after | Grouped p95 µs before → after | Summary / explanation p95 µs after |
| --- | ---: | ---: | ---: | ---: |
| Phase 9 source vs Phase 9 | 414.96 → 401.02 | 1,321.29 → 1,309.12 | 79.78 → 81.53 | 0.80 / 1.95 |
| Original vs Phase 0 | 370.83 → 370.89 | 1,183.20 → 1,213.34 | 77.63 → 107.60 | 0.92 / 1.33 |

Queries used separate 200-selection batches. Repeating the largest direct list took 47.28 µs p95 on the original tree. Both builds resolved 7,134 of 7,392 selector destinations on that input and 7,472 of 7,766 on the Phase 9 source.

## Cost of declared contracts

The dense control puts a directive on **10,000 procedures** in a single file. Both versions saw identical source. The control passed `odin check` on Linux and Windows amd64. The contract check produced the expected 2,500 verified reads, 5,000 violations split equally between local and transitive writes, 2,500 unverified callbacks and zero invalid contracts. The direct snapshots retained 5,001 sites and zero gaps.

| Metric | Phase 9 → Phase 10 | Paired change [Q1, Q3] |
| --- | ---: | ---: |
| Catalog ms | 128.90 → 134.40 | +3.70 [+1.78, +8.21] |
| State ms | 33.67 → 47.14 | +12.41 [+9.47, +14.96] |
| CPU ms | 197.96 → 215.54 | +15.82 [+12.57, +20.26] |
| Retained MiB | 3.55 → 4.54 | +0.99 [+0.99, +0.99] |
| Peak MiB | 99.86 → 106.86 | +6.91 [+6.81, +7.12] |

The additional retained storage was 1,040,064 bytes, about 104 bytes per contract in this run. The process peak includes temporary indexing data. This deliberately dense workload measures annotation cost separately from ordinary unannotated projects.

Ten independent `state-query DIR --check-readonly` process runs after two warm-ups took **213.02 ms** median [209.05, 218.73] including startup, catalog, State and formatting with output redirected to `/dev/null`. The checker exited 1 as expected.

## Desktop performance

The SDL software renderer ran at 1440 × 920 with a 60 Hz presentation cap. Each direct comparison opened `Job.exit_code`, checked six stores and reused the same index for the next tab. Idle frames triggered no additional builds or queries. Reuse took 33.34 ms at the median on every build and mode. Paired first display increases over Phase 0 stayed below the 100 ms threshold.

| Mode and baseline | First display ms before → after | Paired ms [Q1, Q3] | Idle source / result p95 change ms |
| --- | ---: | ---: | ---: |
| Attached vs Phase 9 | 266.79 → 266.71 | +16.49 [−16.97, +33.57] | +0.07 / +0.04 |
| Cached vs Phase 9 | 417.00 → 401.34 | −20.46 [−42.41, +34.18] | +0.04 / +0.04 |
| Memory preload vs Phase 9 | 266.89 → 283.29 | 0.00 [−24.90, +24.87] | −0.01 / −0.06 |
| Attached vs Phase 0 | 266.67 → 283.95 | +32.92 [+16.39, +33.61] | −0.07 / +0.02 |
| Cached vs Phase 0 | 425.12 → 453.10 | +27.98 [+20.41, +41.96] | +0.05 / +0.04 |
| Memory preload vs Phase 0 | 267.00 → 301.56 | +35.20 [+33.55, +51.21] | −0.08 / +0.16 |

The largest change in idle results CPU time was +0.16 ms p95 during Memory preload against Phase 0, with paired quartiles of −0.11 and +0.63 ms. The equivalent change against Phase 9 was −0.06 ms.

The separate input runs showed the first label at 250.01 ms with attached syntax, 366.92 ms with cached syntax and 267.35 ms during Memory preload. On a 10,000-call chain the first label took 83.36 ms. In every mode a second input took 33.34 ms and a fresh explanation took 16.67 ms. For `Node.inputs` the first field search, cached display and opening the selected route each took 16.67 ms at the median in all three project modes.

### Contract review

The [desktop test](../../../tools/state_bench/README.md#desktop-contract-review) ran against a disposable copy of the ten-contract fixture. In both attached and cached modes, opening the list took **33.34 ms**, filtering to the six issues **16.67 ms** and opening the two-call violation **33.34 ms**. Each figure is the median of seven fresh processes after two warm-ups. Each interquartile range was below 0.02 ms at the frame cap. The test observed one build and two queries, with no explanations computed before selecting the violation. These are small-fixture display times.

## Reproduce

Tests ran on Void Linux amd64 with Odin `dev-2026-12:709b1cf51`. Timed binaries used `-o:speed` on the host target, active project sources, tests and dependencies off, and no extra project defines or collections. The paired runner alternated fresh processes, discarded two warm-up pairs and measured ten engine pairs or seven desktop pairs per mode. The repeat used 20 measured pairs.

| Input | Files | Lines | Dataset SHA-256 |
| --- | ---: | ---: | --- |
| Original Odviser `72554f4` | 373 | 84,419 | `14beb38e8be72583bc24cfc11317bc2ad7f2878c3f79e7a37aa507799ce147fd` |
| Phase 9 Odviser `39a52e7` | 400 | 90,017 | `bf58cdc224e4c198248af4efe3ec8b193bf19d3dd672bdb88d89540dc9ce7aa6` |
| Installed Odin core | 1,568 | 686,723 | `c0f74a7a1625db88845a63810c7a4ce8e1e08f25e42e17c3f689c88a36229a74` |

The paired comparisons used `428b2fc`. The recovery fix changes error reporting and the partial-list check. The dedicated contract measurements and fixture checks were repeated with `858567b`. Follow the [build instructions](../../../tools/state_bench/README.md#prepare-artifacts-on-linux) for the paired revisions. Build `858567b` separately under `effects-10/final` for the dedicated contract checks. Keep the Phase 0 input at `effects-0/src`. From the repository root run the following commands.

```sh
base=build/state-bench/effects-0
nine=build/state-bench/effects-9
out=build/state-bench/effects-10
git archive 39a52e7 src | tar -x -C "$out"
odin test tests
odin test src/app
python3 tools/state_bench/test_bench.py
"$out/engine" "$out/src" --audit-read-only
python3 tools/state_bench/run.py --project "$out/src" --repeat 10 --queries --coverage --parameters \
  --compare "$nine/engine" "$out/engine" --revisions 39a52e7 428b2fc
python3 tools/state_bench/run.py --project "$out/src" --project-only --repeat 20 \
  --compare "$nine/engine" "$out/engine" --revisions 39a52e7 428b2fc
python3 tools/state_bench/run.py --project "$base/src" --project-only --repeat 10 --queries --coverage --parameters \
  --compare "$base/engine" "$out/engine" --revisions 6844356 428b2fc
python3 tools/state_bench/desktop.py --project "$base/src" --repeat 7 --parameters \
  --compare "$nine/desktop" "$out/desktop" --revisions 39a52e7 428b2fc
python3 tools/state_bench/desktop.py --project "$base/src" --repeat 7 \
  --compare "$base/desktop" "$out/desktop" --revisions 6844356 428b2fc
```

To reproduce the annotated workload, keep the same variables and run the following. Both versions read the same comments.

```sh
mkdir -p "$out/stress"
python3 - <<'PY' > "$out/stress/main.odin"
print('package stress')
print('Row :: struct { value:int }')
print('set :: proc(p:^Row) { p.value=1 }')
for i in range(10000):
    body = ('_=p.value', 'p.value=1', 'set(p)', 'f(p)')[i%4]
    print('// odviser:readonly p')
    print(f'probe_{i} :: proc(p:^Row,f:proc(^Row)) {{ {body} }}')
PY
odin check "$out/stress" -no-entry-point
python3 tools/state_bench/run.py --project "$out/stress" --project-only --repeat 10 \
  --compare "$nine/engine" "$out/engine" --revisions 39a52e7 428b2fc
# Expected exit 1
"$out/final/engine" "$out/stress" --check-readonly > "$out/stress-result.log"
tail -1 "$out/stress-result.log"
```

Local samples under ignored `build/state-bench/` record the binary hashes, input fingerprints and raw paired measurements.

- `engine-pairs-1797743488288004912.jsonl` covers Phase 9 and both generated record controls. `engine-pairs-1797743875982179452.jsonl` contains the 20-pair repeat. `engine-pairs-1797743583687864280.jsonl` covers Phase 0.
- `engine-pairs-1797743855853280778.jsonl` covers the 20,003-line stress input with dataset SHA-256 `7a8368bf99502227870df76016615049bd856700af63afe2d49d3a3344decc7d`.
- `desktop-pairs-1797743631780270125.jsonl` covers Phase 9 and parameter actions. `desktop-pairs-1797743775777721822.jsonl` covers Phase 0. `effects-10/final/contracts.jsonl` contains the dedicated desktop and CLI samples.
- `effects-10/final/fixtures.log` records the fixture checks. `effects-10/core.txt.gz` contains the core snapshot. `effects-10/real-result.log` contains the annotated Odviser check.
