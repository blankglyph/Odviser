# State parameter effects, Phase 5

**Branch `codex/state-explorer` · Ranges `c5bb414` · Array operations `de8168f` · Escape correction `ea2246f` · [Plan](../state-parameter-effects-plan.md) · [Phase 4](state-effects-desktop.md)**

## Coverage decision

Phase 5 resolved **355 of 1,762 unknown inputs** on frozen Odviser (20.1%). Of those inputs, 117 now show direct mutation, 104 indirect mutation and 134 inferred read-only. Another 44 indirect writers gained direct evidence. In Odin's `core/strings`, 26 of 49 unknown inputs gained a classification (53.1%).

The [ranking tool](../../../tools/state_bench/unknowns.py) counts distinct inputs whose headline is unknown. Repeated uses with one reason count once. A parameter can have several local reasons. The last row counts inputs with no local gap that inherit uncertainty through a callee.

| Local reason | Odviser, Phase 4 | After ranges | Final | Strings, Phase 4 | Final |
| --- | ---: | ---: | ---: | ---: | ---: |
| Call | 595 | 659 | 537 | 20 | 13 |
| Range | 489 | 55 | 52 | 7 | 1 |
| Store | 191 | 209 | 197 | 1 | 1 |
| Unsupported | 150 | 204 | 195 | 1 | 1 |
| Return | 106 | 131 | 127 | 2 | 2 |
| Alias | 86 | 91 | 81 | 0 | 0 |
| Unresolved | 21 | 22 | 16 | 0 | 0 |
| Incomplete | 8 | 6 | 5 | 0 | 0 |
| Limit | 4 | 6 | 6 | 0 | 0 |
| Propagated only | 514 | 512 | 480 | 19 | 6 |

Calls spanned many unrelated operations. Ranges were the sole local gap for 325 inputs, so the first extension followed range elements. Doing so exposed additional calls and escapes inside loop bodies. The second extension models five operations with known destination semantics in the installed Odin runtime. Other opaque calls retain their gaps.

| Project and stage | Direct | Indirect | Read-only | Unknown | Fewer unknowns than preceding stage |
| --- | ---: | ---: | ---: | ---: | ---: |
| Odviser, Phase 4 | 1,054 | 616 | 393 | 1,762 | — |
| Odviser, ranges | 1,096 | 639 | 527 | 1,563 | 199 |
| Odviser, final | 1,215 | 676 | 527 | 1,407 | 156 |
| Strings, Phase 4 | 18 | 8 | 3 | 49 | — |
| Strings, ranges | 18 | 8 | 9 | 43 | 6 |
| Strings, final | 25 | 21 | 9 | 23 | 20 |

## What the analyzer follows

- The [range walk](../../../src/engine/state_walk.odin) captures an array or slice before entering the loop. A by-value element copies inline fields but keeps references to shared data. An `&item` binding names the element itself. Assigning to it can replace the entire element. The [alias solver](../../../src/engine/state_aliases.odin) tracks the element through branches, further aliases, calls, returns and storage. Fixed-array views observe later replacement of the owner. A loop over an untracked collection can still expose an input by storing it into an element.
- The [builtin model](../../../src/engine/state_calls.odin) matches the first positional or named `array` destination of unshadowed `append`, `clear`, `ordered_remove`, `unordered_remove` and `remove_range`. The destination must resolve to a pointer to a dynamic or fixed-capacity dynamic array. A matching operation is a direct read and write at the builtin token. A wrapper can inherit that write through a call. The field and global indexes keep the original read or address site.
- Clearing a dynamic array changes the header. Appending or removing can also overwrite backing elements shared through a copied header. A fixed-capacity array keeps its data inline. The solver retains separate facts for these cases. A header write wins ties for the same token, so the field witness remains navigable.
- Maps, compound iterable choices, opaque callbacks, unsupported destinations and references passed as stored values can still be unknown. Returned aliases, general storage in aggregates, polymorphic specializations and sets of procedure targets remain open. The inference covers only the selected input in the current scope. Odin does not enforce it.

## Correctness

All **292 acceptance, 346 desktop and 16 Python tests** passed. Eight packages passed Odin checks for Linux and Windows amd64. The 16 fixture comparisons matched Phase 0 with cold and reattached syntax. All 198 labeled inputs kept their classifications, paths, locations relative to the procedure and reasons across 20 declaration shuffles with two builds per seed. The original 136 inputs kept their Phase 4 results. The new cases cover alias limits, shadowing, conditional origins, reordered arguments, unknown calls and writes followed by restoration.

| New fixture | Inputs | Direct | Indirect | Read-only | Unknown | Mismatches |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| [Ranges](../../../tests/state_ranges.odin) | 37 | 21 | 3 | 6 | 7 | 0 |
| [Array operations](../../../tests/state_mutators.odin) | 25 | 13 | 3 | 4 | 5 | 0 |

All six unknown-to-read-only changes in the labeled corpus were reviewed against source and executable controls.

| Input | Why the caller's storage is unchanged |
| --- | --- |
| `sum.rows` | The loop reads a value and index into a local accumulator. |
| `local.rows` | The callee receives the address of a separate row copy. |
| `copied.t` | Each assignment targets the inline fixed array in a local copy of the table. |
| `via_copy.t` | The slice passed through the loop views the local copy's fixed array. |
| `copy_header.b` | Clearing the copied dynamic-array header sets its own length. |
| `copy_fixed.b` | The append targets a fixed-capacity array inside the copy. |

The tests also corrected four earlier read-only labels on the new corpus. In `late_fixed` and `late_view`, replacing the owner during the loop lets a write reach the incoming pointer. Runtime checks observe both changes. In `replace_ptr` and `publish`, a pointer stored through an element escapes, so its input is unknown. No false read-only or other misclassification was observed on the labeled corpus. Neither real project has exhaustive ground truth. On Odviser, 107 newly read-only inputs had only value ranges among their local range gaps, nine had reference bindings and 18 inherited a resolved result.

The frozen Odviser direct capture retained SHA-256 `42017e7f55658e5921e92fe87f0f48de037c183e1162fc0c388719e74394bcb6` for 68,971 sites, 5,270 targets, 87,905 occurrences and 1,882 project gaps. The coverage audit resolved 7,134 of 7,392 selector destinations. The strings capture retained 256 sites and 23 targets. All 32 selector destinations resolved there.

Odviser recorded 44,324 uses including 5,630 write facts, 15,443 resolved arguments and 6,854 unresolved uses. A single builtin can supply two write facts. Local gaps comprised 4,240 calls, 1,017 stores, 587 unsupported operations, 362 aliases, 234 returns, 214 ranges, 173 unresolved selectors, 15 limits and 12 incomplete subtrees. The 15 limited inputs included seven direct writers, two indirect writers and six unknowns. None received a read-only label.

## Performance

Benchmarks used Odin `dev-2026-12:709b1cf51` with `-o:speed` on Linux amd64. Odviser at `72554f4` had 373 files and 84,419 lines (fingerprint `14beb38e8be7`). The second project was the compiler's `core/strings`, six files and 6,005 lines (`95693cfef6f0`). OdinOs was unavailable. Tests and dependency bodies were excluded, with default defines and collections. Each run alternated fresh processes and excluded two warm-up pairs. Tables show medians and within-pair changes with inclusive quartiles. Positive time changes mean slower.

### Storage and build time by extension

The first range prototype retained 5,549,496 parameter bytes, over the 5 MiB cumulative limit. The [publisher](../../../src/engine/state_parameters.odin) now reuses an identical path among the preceding four uses of the same parameter. It checks field identity, step kind and reference crossings. The prototype and compacted build produced identical parameter reports below the timing line. The range extension retained 4,842,872 bytes after sharing. The final implementation retains **4,931,616 bytes (4.70 MiB)**, 159,160 bytes less than Phase 4.

| Project and comparison | State build, ms | Change [Q1, Q3] | Retained change, bytes | Peak change, MiB [Q1, Q3] |
| --- | ---: | ---: | ---: | ---: |
| Odviser, 4 → ranges | 170.43 → 178.18 | +2.10 [-4.52, +21.41] | -247,904 | +0.35 [+0.31, +0.67] |
| Odviser, ranges → final | 170.45 → 169.86 | -1.32 [-10.89, +6.10] | +88,744 | +0.30 [+0.15, +0.35] |
| Odviser, 4 → final | 175.11 → 173.28 | +0.53 [-7.06, +15.05] | -159,160 | +0.78 [+0.53, +0.96] |
| Strings, 4 → ranges | 2.91 → 2.74 | +0.08 [-0.30, +0.54] | +0 | +0.01 [-0.11, +0.16] |
| Strings, ranges → mutators | 2.24 → 2.66 | +0.07 [-0.40, +0.50] | +600 | +0.02 [-0.13, +0.23] |
| Strings, 4 → final | 2.30 → 2.49 | -0.02 [-0.60, +0.27] | +600 | +0.10 [-0.04, +0.16] |

### Engine and direct queries

The final Odviser run used 20 measured pairs against Phase 4 and ten against Phase 0. The earlier comparison ran during desktop compilation, so the table uses the isolated repeat. All other engine comparisons used ten pairs. Small timing differences within those interquartile ranges do not establish a speedup or slowdown. The Phase 4 comparison's median within-pair change is **+0.53 ms** even though the two independent medians differ by −1.83 ms.

The cumulative build delta of **+42.27 ms**, 176.42 ms total median, retained delta of **+4.70 MiB** and peak delta of **+18.33 MiB** all fit the initial limits. Each query measurement uses the process p95 across 200 fixed selections. The parameter query p95 was **0.747 µs** and the first page of a headline explanation took **1.261 µs** p95. Detailed profiles, coverage and grouped queries ran separately from peak sampling.

| Metric | Phase 4 → 5 | Change [Q1, Q3] | Phase 0 → 5 | Change [Q1, Q3] |
| --- | ---: | ---: | ---: | ---: |
| Catalog, ms | 319.55 → 321.69 | -3.68 [-9.37, +8.67] | 316.80 → 315.46 | +1.86 [-11.78, +12.96] |
| State build, ms | 175.11 → 173.28 | +0.53 [-7.06, +15.05] | 133.68 → 176.42 | +42.27 [+37.84, +47.79] |
| Process CPU, ms | 1,066.27 → 1,062.29 | -10.11 [-30.06, +24.13] | 1,018.66 → 1,064.59 | +62.60 [+0.33, +79.97] |
| Retained, MiB | 21.83 → 21.68 | -0.15 [-0.15, -0.15] | 16.97 → 21.68 | +4.70 [+4.70, +4.70] |
| Process peak, MiB | 507.34 → 508.03 | +0.78 [+0.53, +0.96] | 489.62 → 507.98 | +18.33 [+18.20, +18.47] |
| Raw lookup p95, µs | 4.84 → 4.86 | -0.25 [-0.52, +0.98] | 4.88 → 4.64 | -0.19 [-0.34, -0.06] |
| Grouped p95, µs | 69.81 → 70.12 | -1.79 [-11.33, +9.46] | 72.94 → 68.32 | -3.96 [-5.70, +3.21] |
| Largest list p95, µs | 33.07 → 36.38 | +2.89 [-1.79, +7.61] | 34.41 → 35.59 | -0.11 [-4.28, +6.42] |

The instrumented final build took 61.96 ms for collection, 3.81 ms for the alias solve, 5.95 ms for publication and 3.25 ms for propagation. There were 52,269 alias edges, 16,701 merges, at most 16 origins per value and 1,116,160 bytes of peak alias scratch. Propagation processed all 6,003 queued facts.

The 10k and 100k generated record controls used Phase 4 and `de8168f`, before the final escape correction. They have no tracked parameters. Direct captures stayed identical. The correction only affects procedures with tracked inputs. The strings comparison between extensions also used `de8168f`. The complete per-input reports on both real projects matched the final engine below their timing and counter lines.

| Generated lines | State build, ms | Change [Q1, Q3] | Grouped p95, µs | Change [Q1, Q3] |
| --- | ---: | ---: | ---: | ---: |
| 10,000 | 25.10 → 25.05 | −0.85 [−2.30, +4.23] | 5.42 → 5.56 | +0.78 [+0.37, +1.19] |
| 100,000 | 227.30 → 227.38 | −5.65 [−21.14, +1.42] | 4.55 → 4.32 | −0.12 [−0.53, +0.61] |

### Desktop

The [desktop benchmark](../../../src/app/state_bench_test.odin) used dummy SDL video and software rendering at 1440 × 920, with a 60 Hz cap and seven measured pairs per mode. It still requires six `Job.exit_code` stores under one writer. The new shortest trace from `body_input` reaches `append` in `body_link` at `.graph.links`. The benchmark checks both the destination and source token. Phase 4 needed three hops to reach a different write.

| Metric | Phase 4 → 5 | Change [Q1, Q3] | Phase 0 → 5 | Change [Q1, Q3] |
| --- | ---: | ---: | ---: | ---: |
| Attached, first display, ms | 250.00 → 250.00 | -0.02 [-33.33, +0.01] | 183.35 → 250.00 | +50.05 [+50.01, +83.34] |
| Attached, second tab, ms | 33.34 → 33.34 | 0.00 [0.00, 0.00] | 33.34 → 33.34 | 0.00 [0.00, 0.00] |
| Attached, idle Source CPU p95, ms | 1.80 → 1.71 | 0.00 [-0.06, +0.06] | 1.83 → 1.82 | +0.01 [-0.08, +0.06] |
| Attached, idle result CPU p95, ms | 1.13 → 1.14 | -0.01 [-0.11, +0.03] | 1.09 → 1.14 | +0.04 [-0.08, +0.11] |
| Awaiting syntax, first display, ms | 316.81 → 316.71 | +0.15 [-8.40, +20.90] | 283.36 → 333.42 | +50.08 [+25.12, +66.93] |
| Awaiting syntax, second tab, ms | 33.34 → 33.34 | 0.00 [0.00, 0.00] | 33.34 → 33.34 | 0.00 [0.00, 0.00] |
| Awaiting syntax, idle Source CPU p95, ms | 1.44 → 1.82 | +0.32 [+0.05, +0.60] | 1.51 → 1.80 | +0.26 [-0.08, +0.33] |
| Awaiting syntax, idle result CPU p95, ms | 1.14 → 1.15 | +0.01 [-0.07, +0.05] | 1.14 → 1.16 | +0.02 [-0.19, +0.04] |
| Memory preload, first display, ms | 233.30 → 233.29 | -0.01 [-8.33, +8.33] | 249.96 → 283.31 | +33.35 [+33.32, +57.97] |
| Memory preload, second tab, ms | 33.34 → 33.34 | 0.00 [0.00, 0.00] | 33.34 → 33.34 | 0.00 [0.00, 0.00] |
| Memory preload, idle Source CPU p95, ms | 1.79 → 1.81 | +0.03 [0.00, +0.12] | 1.80 → 1.88 | +0.06 [+0.05, +0.14] |
| Memory preload, idle result CPU p95, ms | 1.21 → 1.16 | -0.09 [-0.20, -0.01] | 1.25 → 1.23 | -0.01 [-0.05, +0.07] |

| Input mode | First label, ms [Q1, Q3] | Second tab, ms [Q1, Q3] | Fresh explanation, ms [Q1, Q3] |
| --- | ---: | ---: | ---: |
| Attached | 216.706 [216.691, 233.372] | 33.335 [33.335, 33.335] | 16.669 [16.668, 16.669] |
| Awaiting syntax | 350.025 [333.359, 358.373] | 33.335 [33.335, 33.335] | 16.669 [16.668, 16.669] |
| Memory preload | 249.995 [233.301, 266.617] | 33.335 [33.335, 33.335] | 16.668 [16.668, 16.668] |
| 10,000 calls | 83.338 [83.338, 83.338] | 33.335 [33.335, 33.335] | 16.669 [16.669, 16.669] |

The greatest paired median first-display increase was 0.15 ms against Phase 4 and 50.08 ms against Phase 0. Tab reuse stayed within one frame of both baselines. Each process made two queries with a shared build. Idle frames added no requests. Memory preload was pending at first display in all 28 measured preload processes across the two direct comparisons.

The first label with pending syntax took 350.03 ms. The corresponding first direct display took 333.42 ms in the cumulative run and 316.71 ms in the Phase 4 comparison. The gap therefore ranged from about one to two frames across separate runs. First-label samples were unpaired, so the one-frame goal for this mode remains sensitive to variation. The first page of a fresh explanation appeared in one frame in every mode. The deep test verified the initial 32 hops and continuation to 64. Physical GPU latency was unavailable.

The cached Source CPU p95 increased by 0.32 ms in the seven-pair Phase 4 comparison. These frames precede any State request. The 20-pair repeat against Phase 4 gave a median paired change of −0.016 ms [−0.088, +0.242] on Source and −0.029 ms [−0.076, +0.082] on results. The initial increase did not persist.

## Reproduce

Build the [optimized artifacts](../../../tools/state_bench/README.md#prepare-artifacts-on-linux) in separate directories. Reuse the frozen input. The following commands assume Phase 0 (`6844356`), Phase 4 (`ce8057d`), ranges (`c5bb414`) and final engine (`ea2246f`) binaries. The [ranking instructions](../../../tools/state_bench/README.md#rank-unknowns-and-review-new-read-only-inputs) show how to review changed labels.

```sh
base=build/state-bench/effects-0
four=build/state-bench/effects-4
out=build/state-bench/effects-5
v="$out/verified"
python3 tools/state_bench/run.py --project "$base/src" --project-only --repeat 10 \
  --compare "$four/engine" "$out/ranges-engine" --revisions ce8057d c5bb414
python3 tools/state_bench/run.py --project "$base/src" --project-only --repeat 10 \
  --compare "$out/ranges-engine" "$v/engine" --revisions c5bb414 ea2246f
python3 tools/state_bench/run.py --project "$base/src" --project-only --repeat 20 --coverage --queries --parameters \
  --compare "$four/engine" "$v/engine" --revisions ce8057d ea2246f
python3 tools/state_bench/run.py --project "$base/src" --project-only --repeat 10 --queries \
  --compare "$base/engine" "$v/engine" --revisions 6844356 ea2246f
python3 tools/state_bench/desktop.py --project "$base/src" --repeat 7 \
  --compare "$four/desktop" "$v/desktop" --revisions ce8057d ea2246f
python3 tools/state_bench/desktop.py --project "$base/src" --repeat 7 --parameters \
  --compare "$base/desktop" "$v/desktop" --revisions 6844356 ea2246f
```

For strings use `--project "$(odin root)/core/strings"` and ten engine pairs. Omit `--project-only` to include generated record controls. The first focused samples called `run.compare` directly before the flag was available. The cumulative desktop run completed all three direct comparisons before its process ended during input measurements. The input table uses a fresh, complete run of `desktop.measure_inputs` with the same two warm-ups and seven measured samples per mode. The idle repeat primed the cached catalog in ready mode before running 20 measured pairs in cached mode.

Raw JSONL, binary hashes and direct captures are local, ignored artifacts under `build/state-bench/`. The following logs supply the tables.

- `project-pairs-1797734589489415722.jsonl`
- `strings-pairs-1797734617635790491.jsonl`
- `strings-pairs-1797734895049746341.jsonl`
- `engine-pairs-1797734900330684081.jsonl`
- `engine-pairs-1797735165607706719.jsonl`
- `engine-pairs-1797735287256058227.jsonl`
- `engine-pairs-1797735359630959422.jsonl`
- `engine-pairs-1797735391770110445.jsonl`
- `desktop-pairs-1797735410816812139.jsonl`
- `desktop-pairs-1797735479461377298.jsonl`
- `input-pairs-1797735574021361841.jsonl`
- `cached-pairs-1797735650396714337.jsonl`
