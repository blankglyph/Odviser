# Phase 11 · Saved read-only expectations

Implementation `f7401ea` on `codex/state-explorer`. [Using the feature](../../../tools/state_bench/README.md#saved-expectations) · [Plan](../state-parameter-effects-plan.md) · [Phase 10](state-effects-contracts.md)

## Workflow

Open a parameter tab and click **Expect read-only**. Change a callee from reading the input to writing through it and refresh the index. The same input now shows **Contract violated**. **View → Read-only contracts → Needs review only** leads to the call and the write. **Remove expectation** forgets the saved assertion. The procedure still shows its inferred mutation.

- [Project metadata](../../../src/engine/state_expectations.odin) holds only relative filenames, package and procedure names, parameter names and one-based positions. Each edit reloads under a lock and publishes the complete file atomically. The CLI reads the same file without creating it.
- The [desktop](../../../src/app/state_expectations.odin) loads expectations on the State worker and keeps the review separate from the immutable index. Saving or removing an expectation replaces only the review and updates open lists. No call edges, parameter proofs or source files change. A source contract and saved expectation on one input share a row. Removing the saved entry keeps the source contract.
- A changed name, position, package or missing procedure produces an invalid row. A declaration excluded by the selected build or test filter is counted outside scope. Invalid metadata fails the CLI check, marks the list partial and blocks replacement of the damaged file.
- Analysis remains on demand. Open State Explorer and refresh after source or external metadata changes. Results apply only to writes through the selected input in the analyzed scope. No background monitor or compiler enforcement is involved.

## Correctness

All **309 acceptance tests, 354 desktop tests and 31 benchmark tests** passed. The engine, desktop app and query driver also passed `odin check` for Windows amd64.

- [Engine tests](../../../tests/state_expectations.odin) exercise reads, writes through aliases and callees, an unknown callback, comment overlap, removal and source preservation. They check missing, reordered and renamed inputs, package identity, tests, target-specific files, `when` arms, cancellation and stale syntax on fresh and reattached catalogs. Malformed metadata survives attempted edits unchanged.
- [Desktop tests](../../../src/app/state_expectations_test.odin) mark an input, close and reopen the project, insert a line, change a callee and refresh. They check the warning, exact binding and write locations, shared proof lifetime, issue filter, protected project, stale entry removal and damaged file display.
- [CLI tests](../../../tools/state_bench/test_bench.py) check status, evidence, exit codes, saved input positions, duplicate metadata and the synthetic benchmark generator. The app and query driver produced identical reports and exit codes on a two-input project, a copy of Odviser and the 10,000-input control.
- The 12 fixture packages passed `odin check` for Linux and Windows amd64. Cold and reattached direct snapshots matched Phase 0 on both targets. Across ten parameter fixtures, all 335 inputs matched Phase 10. Twenty seeded declaration orders and two builds per order kept relative uses, field routes and contract results stable.

### Project-wide checks

A disposable copy of the Phase 10 tree had 4,088 analyzed inputs. The editor supports named inputs on top-level project procedures. Two blank identifiers and 155 nested procedure inputs were outside that set. A separate negative check supplied all 155 nested identities and reported them as invalid. Saving the remaining 3,931 expectations produced a 615,136-byte JSON file. All 3,931 matched their intended input.

| Inferred effect | Inputs | Saved result |
| --- | ---: | --- |
| Direct mutation | 1,315 | Violated |
| Indirect mutation | 692 | Violated |
| Unknown | 1,308 | Unverified |
| Inferred read-only | 616 | 572 verified, 44 unverified |

The 44 extra unverified cases came from files with tooling parser errors. The [Phase 10 safeguard](state-effects-contracts.md#annotating-real-procedures) also applies to saved expectations. No known write or unknown input verified.

### Existing analysis

The complete parameter listings after the counter header matched Phase 10 byte for byte. The read-only audit found zero internal contradictions across the three source trees. The audit checks consistency of recorded evidence and cannot prove soundness for all Odin code.

| Source | Inputs | Direct | Indirect | Read-only | Unknown | Alias limit |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Phase 10 Odviser | 4,088 | 1,374 | 715 | 637 | 1,362 | 21 |
| Original Odviser | 3,825 | 1,280 | 661 | 596 | 1,288 | 16 |
| Odin core | 25,295 | 16,569 | 1,880 | 1,675 | 5,171 | 109 |

Among the 1,362 unknowns on Phase 10 Odviser, 580 had call gaps, 219 stored references, 208 unsupported operations, 90 alias gaps, 74 return gaps, 53 range gaps, 20 unresolved references, 6 limits and 5 incomplete bodies. These categories can overlap. Another 410 inherited uncertainty only from callees.

Cold and reattached direct matches covered 72,303 sites, 5,552 targets, 91,840 occurrences and 2,170 gaps on Phase 10 Odviser. The original source had 68,971 sites, 5,270 targets, 87,905 occurrences and 1,882 gaps. Core had 524,104 sites, 9,710 targets, 512,988 occurrences and 57,892 gaps. Both record controls also matched.

## State indexing and existing queries

On the [original budget workload](../state-parameter-effects-plan.md#proposed-budgets-for-the-frozen-odviser-workload), State built in **218.54 ms** after syntax was ready. Paired differences from Phase 0 were **+31.19 ms**, **+1.60 MiB** retained and **−6.65 MiB** process peak. All three stayed within budget.

The table reports baseline and candidate medians, then the median of the within-pair changes and its inclusive quartiles. Process peak includes the catalog. The index measurements exclude loading and displaying a saved review.

| Input and baseline | State ms before → after | Paired ms [Q1, Q3] | Retained MiB before → after | Paired peak MiB |
| --- | ---: | ---: | ---: | ---: |
| Phase 10 source vs Phase 10 | 211.87 → 204.61 | −17.21 [−32.10, +1.54] | 19.68 → 19.68 | +0.09 |
| Original vs Phase 0 | 185.96 → 218.54 | +31.19 [+10.98, +47.34] | 16.97 → 18.58 | −6.65 |
| 10k generated lines vs Phase 10 | 33.07 → 31.52 | −1.65 [−5.22, +1.69] | 2.89 → 2.89 | +0.13 |
| 100k generated lines vs Phase 10 | 309.21 → 316.58 | −3.49 [−19.23, +17.41] | 25.29 → 25.29 | −0.12 |

The Phase 10 tree retained exactly 20,634,352 bytes in both indexes. The paired build-time ranges on all three Phase 10 comparisons included zero. The generated controls have no tracked parameters.

| Input and baseline | Catalog ms before → after | Process CPU ms before → after | Grouped p95 µs before → after | Summary / explanation p95 µs after |
| --- | ---: | ---: | ---: | ---: |
| Phase 10 source vs Phase 10 | 386.12 → 415.79 | 1,317.98 → 1,306.90 | 104.48 → 108.07 | 0.94 / 1.34 |
| Original vs Phase 0 | 389.89 → 393.18 | 1,216.26 → 1,249.29 | 69.02 → 93.06 | 0.87 / 1.21 |

Separate batches timed 200 selections per query class. The largest direct list on the original project took 40.19 µs p95. Both revisions resolved 7,134 of 7,392 selector destinations on the original source and 7,508 of 7,802 on the Phase 10 source.

## Desktop performance

The direct query opened `Job.exit_code` in a disposable copy of the original source tree at 1440 × 920 with SDL software rendering. Each run found six stores, shared one index between two tabs and issued no extra builds or queries during idle frames. Median reuse was 33.34 ms on the candidate in every mode. All paired first display changes from Phase 0 were below the 100 ms threshold.

| Mode and baseline | First display ms before → after | Paired ms [Q1, Q3] | Idle source / result p95 change ms |
| --- | ---: | ---: | ---: |
| Attached vs Phase 10 | 283.35 → 283.38 | +0.10 [−17.32, +0.68] | +0.05 / +0.05 |
| Cached vs Phase 10 | 482.95 → 471.74 | −11.22 [−28.00, +65.29] | −0.04 / −0.06 |
| Memory preload vs Phase 10 | 284.80 → 300.05 | +15.45 [−8.09, +16.67] | +0.13 / +0.24 |
| Attached vs Phase 0 | 250.60 → 283.62 | +33.35 [+32.00, +42.05] | +0.02 / −0.04 |
| Cached vs Phase 0 | 414.38 → 434.51 | +17.09 [−27.36, +33.57] | −0.03 / −0.02 |
| Memory preload vs Phase 0 | 285.94 → 318.86 | +20.23 [+11.83, +58.71] | −0.57 / −0.05 |

Separate parameter runs measured the first label at 283.35 ms with attached syntax, 525.75 ms with cached syntax and 284.23 ms during Memory preload. The 10,000-call chain showed the first label in 84.09 ms. The second tab took 33.34–33.35 ms and the first explanation took 16.67 ms. On `Node.inputs` the first field search took 16.67–17.04 ms, redisplay and opening a selected route each took 16.67 ms at the median.

### Follow-up measurements

The first seven pairs showed a +0.24 ms change in idle results p95 during Memory preload against Phase 10. A separate 20-pair repeat measured 1.31 → 1.26 ms, paired −0.02 ms [−0.16, +0.07]. The increase did not repeat.

The first cached label appeared 54.01 ms later than the first cached field result in separate batches. To isolate that difference, a second 20-pair run alternated the two operations on the same Phase 11 build. Each process began with a cached catalog awaiting syntax. Median times were 333.41 ms for the first field result and 333.37 ms for the label. The paired difference was +3.93 ms [−5.85, +16.84], within the one-frame target at the median.

## Cost of saved expectations

The [dedicated benchmark](../../../tools/state_bench/expectations.py) alternated ten measured CLI pairs on a single generated file. Both sides used the same Phase 11 executable. One checked the project with no metadata. The other loaded 10,000 expectations from a 1,318,892-byte JSON file and printed all results and evidence. The full run found **2,500 verified, 5,000 violated, 2,500 unverified and zero invalid**. Half the violations were transitive writes.

| Metric | Without → with 10,000 checks | Paired change [Q1, Q3] |
| --- | ---: | ---: |
| Process CPU ms | 188.66 → 245.54 | +59.79 [+23.87, +63.99] |
| Process peak MiB | 93.21 → 100.83 | +7.60 [+7.36, +7.75] |
| Elapsed ms | 181.34 → 232.83 | +52.23 [+25.97, +54.51] |

These figures include metadata parsing, matching, formatting and writing the report. The process monitor polls every 25 ms, so elapsed times are approximate. The 10,003-line source checked successfully for Linux and Windows amd64.

The same driver used a disposable copy of the original Odviser tree for ten measured desktop runs per mode. Each run marked `engine.body_input`, reviewed its violation, waited 20 idle frames and removed the expectation. Editing reused the open proof and list. Every run observed a single State build, two queries and one explanation.

| Mode | Save ms [Q1, Q3] | Open list ms [Q1, Q3] | Remove ms [Q1, Q3] |
| --- | ---: | ---: | ---: |
| Attached | 33.25 [33.24, 33.26] | 16.67 [16.67, 16.67] | 33.34 [33.34, 33.34] |
| Cached | 33.26 [33.25, 33.27] | 16.67 [16.67, 16.67] | 33.34 [33.34, 33.34] |

Each edit includes two presented frames and the list includes one. These figures show latency for editing one saved expectation at the 60 Hz frame cap. They do not measure editing a list of 10,000 entries.

## Reproduce

Measurements used Void Linux amd64, Odin `dev-2026-12:709b1cf51`, `-o:speed`, the host target and active project sources. Tests and dependencies were off with no extra project defines or collections. Each paired run alternated fresh processes and discarded two warm-up pairs. The main comparisons measured ten pairs per engine workload and seven pairs per desktop mode.

| Input | Files | Lines | Dataset SHA-256 |
| --- | ---: | ---: | --- |
| Original Odviser `72554f4` | 373 | 84,419 | `14beb38e8be72583bc24cfc11317bc2ad7f2878c3f79e7a37aa507799ce147fd` |
| Phase 10 Odviser `e541e15` | 402 | 90,453 | `68f9f791e300231d9d2a6bf878deb3b05900eec568585b464bd4abf497bc8a02` |
| Installed Odin core | 1,568 | 686,723 | `c0f74a7a1625db88845a63810c7a4ce8e1e08f25e42e17c3f689c88a36229a74` |

Prepare [optimized binaries](../../../tools/state_bench/README.md#prepare-artifacts-on-linux) for `6844356`, `e541e15` and `f7401ea`. Use `effects-10/final` for the Phase 10 binaries. The Phase 0 directory contains the original frozen source. Run the following commands from the repository root with the Phase 11 benchmark scripts.

```sh
base=build/state-bench/effects-0
ten=build/state-bench/effects-10/final
out=build/state-bench/effects-11
git archive e541e15 src | tar -x -C "$out"
odin test tests
odin test src/app
python3 tools/state_bench/test_bench.py
"$out/engine" "$out/src" --audit-read-only
python3 tools/state_bench/run.py --project "$out/src" --repeat 10 --queries --coverage --parameters \
  --compare "$ten/engine" "$out/engine" --revisions e541e15 f7401ea
python3 tools/state_bench/run.py --project "$base/src" --project-only --repeat 10 --queries --coverage --parameters \
  --compare "$base/engine" "$out/engine" --revisions 6844356 f7401ea
python3 tools/state_bench/desktop.py --project "$base/src" --repeat 7 --parameters \
  --compare "$ten/desktop" "$out/desktop" --revisions e541e15 f7401ea
python3 tools/state_bench/desktop.py --project "$base/src" --repeat 7 \
  --compare "$base/desktop" "$out/desktop" --revisions 6844356 f7401ea
python3 tools/state_bench/expectations.py --project "$base/src" --repeat 10 \
  --engine "$out/engine" --desktop "$out/desktop" --revision f7401ea
```

Local artifacts under ignored `build/state-bench/` include raw measurements and executable fingerprints.

- `engine-pairs-1797745244778294047.jsonl` covers Phase 10 and both generated record controls. `engine-pairs-1797745348945419888.jsonl` covers Phase 0.
- `desktop-pairs-1797745398473226949.jsonl` covers Phase 10 and the parameter and field actions. `desktop-pairs-1797745550425381274.jsonl` covers Phase 0.
- `effects-11/fixtures.log` contains the declaration checks. `effects-11/core.txt.gz` contains the Odin core snapshot. `effects-11/projects.py` and `effects-11/real-result.log` cover the real project experiment.
- `expectations-1797745629683676824.jsonl` contains the dense CLI and desktop edit runs. The generated source SHA-256 is `cb6a2a076af3c3b0d3bdee554d86c140872d437f765543d847ec6b1930a71fe4` and the metadata SHA-256 is `08fca718cfa600a965030479fe56c060ab4349b7e3f9205ae472b4d57a4b394c`.
- `effects-11/idle.jsonl` and `effects-11/labels.jsonl` hold the follow-up desktop comparisons.
