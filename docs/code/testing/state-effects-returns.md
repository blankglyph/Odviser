# State parameter effects, Phase 7

**Branch `codex/state-explorer` · Implementation `cf69385` · Desktop benchmark `67f465d` · [Plan](../state-parameter-effects-plan.md) · [Phase 6](state-effects-stabilization.md)**

State Explorer now follows pointers and slices that a procedure returns to its caller. On Odviser's Phase 6 source, this resolved **74 of 1,478 unknown inputs**. Of these, 15 have direct writes, nine have indirect writes and 50 are read-only within the analyzed scope.

## Reading a result

```odin
identity :: proc(p: ^Node) -> ^Node { return p }
observe  :: proc(p: ^Node) -> int   { q := identity(p); return q.value }
modify   :: proc(p: ^Node)          { q := identity(p); q.value += 1 }
```

`identity.p` is **Inferred read-only** and **Returns alias**. Returning the pointer permits a later write. The procedure itself performs none. `observe.p` is read-only and `modify.p` has a direct mutation. Passing the result to a writer produces indirect evidence. A helper can also write or have an unresolved effect before it returns. That evidence propagates even when the caller ignores the result.

On the original Odviser source, open `engine.body_input` and analyze `b`. The **Through calls** tab shows the local binding, `return &n` in `node_by_id`, the call to `add_socket` and its `append` to `.graph.nodes[].inputs`. The earlier analysis showed the later call to `body_link` on the same line. Both calls can write. Select **Unknown** to inspect the independent gap through `new_id`.

### Scope and limits

The [return solver](../../../src/engine/state_returns.odin) connects a formal's returned paths to the actual arguments at each call site, separately for each result position. It keeps only the parts of a procedure's alias graph reachable from call results after the local analysis. A work queue handles paths learned through wrappers, branches and recursion. It runs before call effects are propagated. Publication retains compact links to the caller's argument and the helper's return use. A trace shows one representative producing return per use. It can omit intermediate wrappers.

Supported results include explicit typed pointer and slice returns, field and element addresses, subslices, tuple assignment and forwarding. References escaping into globals or aggregates, opaque calls, excluded bodies and unsupported returns still produce gaps. A named result accessed by a deferred statement can observe the returned value and stays uncertain. The default limits are 16 origins per value, 16 distinct return paths per input and result, and 16 path steps. A limit records uncertainty alongside any known writes. The inference describes access through the selected input in the active scope. It imposes no restriction on callers or other references.

## Correctness

All **296 acceptance, 348 app and 21 benchmark tests** passed. The [new fixture](../../../tests/fixtures/state_returns/main.odin) covers 56 inputs across 47 procedures. The [acceptance checks](../../../tests/state_returns.odin) expect 19 direct, two indirect, 26 read-only and nine unknown inputs. They check result slots, declaration identities, paths, gaps and forced limits. Executable controls check caller-visible changes, including a copy with inline fields and a copy sharing backing storage.

- All nine fixture packages passed `odin check` for Linux and Windows amd64. All 18 cold and reattached direct captures matched Phase 0. The seven labeled packages preserved effects, relative use locations, paths and reasons for 258 inputs across 20 declaration shuffles and two builds per seed.
- [Driver tests](../../../tools/state_bench/test_bench.py) exercise 1,000 nested wrappers in both declaration orders, a scalar followed by two pointer results and a choice between two fields of the same input. The latter initially reversed the order of write evidence. Seeding the work queue in stable declaration-name order fixed it. Tests also cover shadowed callees, test and dependency filters, recursion, swapped results, repeated calls and ignored slots.
- The [desktop test](../../../src/app/state_explorer_test.odin) navigates from the alias to the producing return and the write. The [opt-in benchmark](../../../src/app/state_bench_test.odin) checks the return through `node_by_id` and the path to the socket write.

| Input tree | Direct | Indirect | Read-only | Unknown | Inputs reaching limits | Return uses | Argument and return matches |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Original Odviser | 1,255 | 660 | 574 | 1,336 | 16 | 146 | 1,772 |
| Phase 6 Odviser | 1,336 | 702 | 599 | 1,404 | 21 | 168 | 1,917 |
| Odin core | 3,300 | 2,560 | 1,485 | 17,950 | 109 | 192 | 583 |

On the Phase 6 tree, 24 formerly indirect inputs now have direct evidence. Of the 50 new read-only inputs, 41 return aliases and nine consume results without a write, including lookups such as `variable_binding_is_local`. Core resolved 46 unknowns into five direct, seven indirect and 34 read-only inputs. Of the latter, 33 return aliases and one consumes the result. One indirect input became direct. No known mutation became read-only. Limits rose from 20 to 21 inputs on the Phase 6 tree and from 103 to 109 on core.

The [read-only audit](../../../tools/state_bench/parameters.odin) found zero contradictions on all three trees. On the Phase 6 source it checked 2,124 uses and 281 calls. On core it checked 3,521 uses and 825 calls. It checks consistency of published evidence and can miss an omitted use. The executable controls provide an independent check on representative cases.

Unresolved calls remain the largest local source of uncertainty. On the Phase 6 tree, 604 unknown inputs had a call gap, 219 a store, 203 an unsupported operation and 76 a return. These counts overlap. Another 439 inputs inherited uncertainty only through calls.

Cold and reattached direct captures agreed byte for byte across builds, including identities, replacements, grouping and gaps. The original source had 68,971 sites and 7,134 of 7,392 explicit selector destinations resolved. The Phase 6 source had 71,508 sites and 7,435 of 7,722 resolved. Core had 524,104 sites across 1,568 files and 686,723 lines. It served as a correctness and coverage check here.

## Engine performance

On the Phase 6 source, **the median paired increase was 9.16 ms and 1.00 MiB retained**. Against Phase 0 on the original source, the full parameter analysis added 14.12 ms and 1.53 MiB retained. Both the added time and total median are within the [original budgets](../state-parameter-effects-plan.md#proposed-budgets-for-the-frozen-odviser-workload).

Times exclude catalog creation. Each change is the median of within-pair differences, with the middle half of the differences in brackets. Retained storage covers the complete State arena. Peak covers the process including the catalog.

| Workload and baseline | State ms before → after | Paired ms [Q1, Q3] | Retained MiB before → after | Paired peak MiB |
| --- | ---: | ---: | ---: | ---: |
| Phase 6 source vs Phase 6 | 143.71 → 156.27 | +9.16 [6.82, 16.22] | 18.44 → 19.44 | +7.29 |
| Original source vs Phase 0 | 134.98 → 152.51 | +14.12 [4.81, 18.18] | 16.97 → 18.51 | −7.00 |
| 10k generated lines vs Phase 6 | 19.45 → 20.74 | +1.49 [0.05, 2.41] | 2.89 → 2.89 | +0.11 |
| 100k generated lines vs Phase 6 | 217.96 → 223.06 | +0.41 [−1.46, 6.21] | 25.29 → 25.29 | +0.19 |

The initial Phase 6 comparison measured 150.13 → 155.14 ms over ten pairs. Its paired change of +2.81 ms [−1.78, 8.90] overlapped zero. The table uses 20 fresh pairs after compilation finished. The other rows used ten pairs. Parts of the first batch overlapped desktop compilation. Neither generated record workload has supported parameters. Both preserved the direct results and retained bytes exactly.

| Workload | Catalog ms before → after | Process CPU ms before → after | Grouped p95 µs before → after | Summary / explanation p95 µs after |
| --- | ---: | ---: | ---: | ---: |
| Phase 6 source vs Phase 6 | 330.89 → 328.45 | 1,064.84 → 1,083.28 | 76.02 → 78.72 | 0.74 / 1.18 |
| Original source vs Phase 0 | 324.70 → 319.81 | 1,043.37 → 1,061.58 | 73.64 → 81.53 | 0.67 / 1.01 |

Query results are medians of ten separate batches of 200 selections. The largest direct list on the original source took 42.27 µs p95 to group. The instrumented run on the Phase 6 source published 52,957 uses and processed all 6,307 call facts. The scan stage includes the return solver. The local alias timer measures only local propagation.

## Desktop

The [desktop runner](../../../tools/state_bench/desktop.py) used the original frozen Odviser tree and SDL dummy video with software rendering at 1440 × 920 and a 60 Hz cap. The first display includes presentation. Idle frame CPU excludes presentation. Each mode used seven measured pairs following two warm-ups. The benchmark verifies one build, two selections and no extra queries during idle frames.

| Mode and baseline | First display ms before → after | Paired ms [Q1, Q3] | Reuse change ms | Idle Source / results CPU p95 change ms |
| --- | ---: | ---: | ---: | ---: |
| Attached vs Phase 6 | 183.34 → 200.00 | +16.67 [8.39, 16.67] | 0.00 | −0.10 / 0.00 |
| Awaiting syntax vs Phase 6 | 283.41 → 300.01 | +16.72 [−0.04, 33.33] | 0.00 | +0.06 / −0.02 |
| Memory preload vs Phase 6 | 199.96 → 216.63 | +16.65 [0.00, 25.01] | 0.00 | −0.01 / −0.01 |
| Attached vs Phase 0 | 183.34 → 216.67 | +16.67 [8.33, 33.34] | 0.00 | +0.10 / −0.07 |
| Awaiting syntax vs Phase 0 | 283.34 → 316.67 | +33.33 [16.76, 41.70] | 0.00 | −0.02 / −0.02 |
| Memory preload vs Phase 0 | 183.30 → 216.64 | +33.34 [33.24, 41.67] | 0.00 | −0.06 / +0.04 |

Compared with Phase 0, the first display added at most 33.34 ms by paired median. Reused tabs remained at about 33.34 ms. Both met the cumulative budgets.

Separate Phase 7 samples measured the first parameter label, a second input tab and a fresh explanation on a ready index. Medians are in milliseconds.

| Mode | First label [Q1, Q3] | Second tab | Explanation |
| --- | ---: | ---: | ---: |
| Attached | 216.68 [208.35, 216.70] | 33.34 | 16.67 |
| Awaiting syntax | 300.04 [300.03, 300.18] | 33.34 | 16.67 |
| Memory preload | 233.29 [216.59, 233.30] | 33.34 | 16.67 |
| 10,000 calls | 83.34 [83.34, 83.34] | 33.34 | 16.67 |

The first label was within about one frame of the corresponding direct result by median. These samples were unpaired, so they cannot confirm a strict one-frame bound. The explanation met the two-frame target. The long chain also verified that requesting the next page extends the trace from 32 to 64 hops. Hardware GPU latency was not measured.

The [desktop smoke test on Odin core](../../../tools/state_bench/README.md#desktop-smoke-test-on-odin-core) also passed. It checked the indirect write and independent gap in `bytes.buffer_write_slice`, then opened the read-only result for `buffer_length`. The first label took 850 ms in that single run on a disposable copy of core.

## Reproduce

Use the [artifact instructions](../../../tools/state_bench/README.md#prepare-artifacts-on-linux) to build separate executables. This run used Linux amd64 on Void, Odin `dev-2026-12:709b1cf51`, `-o:speed`, host target and active project bodies with tests and dependencies off. There were no extra defines or collections for the analyzed projects. Each comparison alternated order in fresh processes and discarded two warm-up pairs.

| Input | Files | Lines | SHA-256 of Odin dataset |
| --- | ---: | ---: | --- |
| Original Odviser `72554f4` | 373 | 84,419 | `14beb38e8be72583bc24cfc11317bc2ad7f2878c3f79e7a37aa507799ce147fd` |
| Phase 6 Odviser `1470f0e` | 397 | 89,221 | `4b2d3d93a84d0770e94b5069acdadb989e82b011c1a0c105eaa8089cda016e80` |
| Installed Odin core | 1,568 | 686,723 | `c0f74a7a1625db88845a63810c7a4ce8e1e08f25e42e17c3f689c88a36229a74` |

```sh
base=build/state-bench/effects-0
six=build/state-bench/effects-6
out=$(mktemp -d "$PWD/build/state-bench/phase7.XXXXXXXX")
git archive 1470f0e src | tar -x -C "$out"
odin build tools/state_bench -o:speed -out:"$out/engine"
"$out/engine" "$out/src" --audit-read-only
"$out/engine" "$(odin root)/core" --audit-read-only
python3 tools/state_bench/run.py --project "$out/src" --repeat 10 --queries --coverage --parameters \
  --compare "$six/engine" "$out/engine" --revisions 1470f0e cf69385
python3 tools/state_bench/run.py --project "$out/src" --project-only --repeat 20 \
  --compare "$six/engine" "$out/engine" --revisions 1470f0e cf69385
python3 tools/state_bench/run.py --project "$base/src" --project-only --repeat 10 --queries --coverage --parameters \
  --compare "$base/engine" "$out/engine" --revisions 6844356 cf69385
```

Run `desktop.py --project "$base/src" --repeat 7` with the corresponding desktop executables and revision labels. Add `--parameters` to one comparison to collect the separate input samples. For core use the installed directory directly with the [snapshot comparison](../../../tools/state_bench/run.py) so project and library paths share identities.

The following local files under ignored `build/state-bench/` retain binary hashes, ordering and samples. The direct captures share the engine filename prefixes.

- `engine-pairs-1797738655064147194.jsonl` covers Phase 6 and both generated controls. `engine-pairs-1797738833668463923.jsonl` is the 20-pair repeat.
- `engine-pairs-1797738735281903865.jsonl` covers Phase 0. `effects-7/core.txt.gz` contains the direct reference capture for core.
- `desktop-pairs-1797738863436878029.jsonl` covers Phase 6 and parameter samples. `desktop-pairs-1797738984010163301.jsonl` covers Phase 0.
