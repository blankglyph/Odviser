# State parameter effects, Phase 9

**Branch `codex/state-explorer` · Implementation `4be087d` · [Plan](../state-parameter-effects-plan.md) · [Phase 8](state-effects-models.md)**

On a field tab, **Through calls** now finds several ways that an input can reach the selected field. Selecting a row opens that exact chain, even if the procedure also has a direct write or its shortest call path ends at another field.

## Example

In the [fixture](../../../tests/fixtures/state_witnesses/main.odin), `root(p)` writes `p.flag` and calls `flag(p)` before it calls `leaf(p)` and `select_slot(p)`. Both of its default mutation explanations lead to `flag`. The field search for `Row.value` now shows four examples from `root.p`.

| First call | Route to the store | Terminal line |
| --- | --- | ---: |
| `leaf(p)` | `store(q)` adds three | 11 |
| `leaf(p)` | `store(q)` doubles the resulting value | 12 |
| `leaf(p)` | `pass(&q.value)` calls `put` | 14 |
| `select_slot(p)` | `slot(p)` returns the address passed to `pass` and then `put` | 14 |

Across all inputs, the field has **16 examples from seven inputs**. The direct query still reports **two writers**. The expression `put(&other.value)` for a different record type contributes no examples to `Row.value`.

## How the search works

The [engine query](../../../src/engine/state_witnesses.odin) uses the published parameter uses and resolved arguments. The first request builds a temporary list of callers for each callee. It also marks arguments that can receive the selected field's address. This keeps unrelated stores such as `n^ = 1` from consuming the search limits. In an early run those unrelated paths triggered a limit on every one of the 200 sampled fields.

Starting at possible writes, the search walks toward callers in order of increasing call count. It applies the [existing projection and path rules](../../../src/engine/state_calls.odin) at each call. A store to an inline copy stops there. A write through a pointer inside the copy can reach the caller. Only complete paths ending at the selected field declaration produce rows. Assigning a whole parent record or writing an element in a slice has a different destination.

- A route can contain up to 31 calls and a terminal write. It never uses the same argument edge twice. A recursive procedure can still show a call to its own write. The default path limit is 16 steps.
- Each input can supply eight examples for one field. Up to eight intermediate paths per input can await an address from a caller. A query allows 2,048 displayed examples, 65,536 initial stores and 65,536 reverse edge visits. The initial scan scales with the index.
- **Partial** warns when the search hits a limit. An omitted path, an unresolved call or an empty result provides no evidence of read-only access. The parameter's **Unknown** explanation remains available separately.
- The [field tab](../../../src/app/state_inputs.odin) caches only the selected routes. Opening one copies its hops into the new tab. Both borrow the shared index until invalidation. A refresh discards the routes and rebinds the parameter by declaration. A restored parameter tab shows its default evidence.

## Correctness

All **301 acceptance, 350 app and 26 benchmark tests** passed.

- The [field tests](../../../tests/state_witnesses.odin) check each call line, terminal store and composed path on cold and reattached Linux and Windows amd64 catalogs. They cover promoted fields, returned addresses, aliases, copies, modeled writes and invalid or stale generations. Runtime controls distinguish a local copy from its shared pointer. [Scope tests](../../../tests/state_calls.odin) exercise all four combinations of test and dependency filters.
- The [graph tests](../../../tools/state_bench/test_bench.py) enumerate every route through three diamonds independently, shuffle declarations, check a cycle and test both sides of the 32-hop bound. A 20-arm graph exercises the per-input cap. A 2,050-arm graph stops at 2,048 results.
- The [desktop tests](../../../src/app/state_explorer_test.odin) open a second store by keyboard, close the field tab, switch between direct and indirect evidence and change scope. The [render test](../../../src/app/state_bench_test.odin) checks every hop of the selected route and verifies reuse across idle frames.
- All 11 fixtures passed compiler checks for both targets. Cold and reattached direct snapshots matched Phase 0. Across nine parameter fixtures, 320 inputs preserved effects, locations relative to their procedures, paths and gap reasons over 20 declaration shuffles with two builds per seed. The new fixture also preserved the routes for four field selections.

### Existing analysis

The complete parameter and use listings matched Phase 8 on all three inputs after excluding the timing header. The [read-only audit](../../../tools/state_bench/parameters.odin) found zero contradictions. There were no classification changes to review.

| Input | Direct | Indirect | Read-only | Unknown | Inputs at alias limit | Direct sites |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Original Odviser | 1,280 | 661 | 596 | 1,288 | 16 | 68,971 |
| Phase 8 Odviser | 1,368 | 713 | 629 | 1,355 | 21 | 71,843 |
| Odin core | 16,569 | 1,880 | 1,675 | 5,171 | 109 | 524,104 |

On the Phase 8 source, unresolved calls affected 575 unknown inputs, stores affected 217 and unsupported operations affected 205. These groups overlap. Another 410 inputs inherited uncertainty only through calls. All 53,323 uses and 6,318 call facts were preserved. Direct snapshots also matched across revisions and cache modes, including 512,988 grouped occurrences on core.

## Field search cost

Each [timing batch](../../../tools/state_bench/queries.odin) selects 200 fields in source order with repetition. It starts each search with an empty result arena on an already built index. The Phase 8 executable for this comparison used the loop extracted from `state_through_calls` at `14624c8` with the same 32-hop limit. Phase 8 had no standalone field timing option. Both versions exclude formatting, rendering and result teardown.

| Source | Median search ms before → after | p95 ms before → after | Paired p95 change ms [Q1, Q3] | Examples before → after | Inputs before → after | Limited searches after |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Phase 8 Odviser | 0.220 → 0.398 | 0.308 → 0.937 | +0.634 [0.623, 0.688] | 169 → 34,480 | 169 → 5,639 | 57 / 200 |
| Original Odviser | 0.205 → 0.371 | 0.259 → 0.929 | +0.663 [0.639, 0.670] | 259 → 34,839 | 259 → 5,846 | 60 / 200 |

These are medians of ten measured pairs. Counts sum all selections in one batch, including repeated fields and routes sharing a store. They measure the amount of evidence returned. They cannot be used as unique writer counts or as a measure of recall. Individual Phase 9 batches on the Phase 8 tree ranged from 0.89 to 1.15 ms p95. The previous search sampled at most one path per input and had no way to flag other omitted examples.

### Coverage beyond the sample

A separate check queried each distinct field seen at the end of a parameter write, resolved argument or previous indirect explanation with an active owner. It validated the call edges, terminal writes and final declaration for every returned chain. It also compared each previous default indirect explanation with the new rows. This checks consistency with the published uses. The fixture tests give independent expected paths.

| Source | Fields checked | Fields with results | Limited searches | Previous field and input pairs | New field and input pairs | Examples |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Phase 8 Odviser | 1,883 | 1,350 | 828 | 1,262 | 69,149 | 421,663 |
| Original Odviser | 1,761 | 1,273 | 789 | 1,178 | 66,118 | 402,758 |
| Odin core | 2,411 | 1,550 | 647 | 2,637 | 25,679 | 118,018 |

All previously reported field and input pairs remained visible. When a search hit a limit, a different route could occupy the available rows. This happened for nine previous routes on each Odviser tree and 15 on core. The default indirect explanation remains available by opening the parameter directly. There were no missing previous routes in searches that finished within the limits.

On the Phase 8 tree the largest returned set of example records and hops used 369,696 bytes for `Syntax_Store.mutex`. The 720 examples for `Node.inputs` used 94,824 bytes. These figures exclude allocator overhead, temporary search storage and UI rows. The field tab releases those records on invalidation or close.

## Indexing and existing queries

The [cumulative review thresholds](../state-parameter-effects-plan.md#proposed-budgets-for-the-frozen-odviser-workload) apply to the original 84,419-line source. Median State build time after syntax was **149.15 ms**. The paired increase over Phase 0 was **16.95 ms** and **1.60 MiB** retained. All three metrics were within budget. Retained storage covers the whole index. Process peak includes the catalog.

| Input and baseline | State ms before → after | Paired ms [Q1, Q3] | Retained MiB before → after | Paired peak MiB |
| --- | ---: | ---: | ---: | ---: |
| Phase 8 source vs Phase 8 | 155.99 → 158.60 | −0.35 [−5.12, 7.64] | 19.52 → 19.52 | +0.03 |
| Original vs Phase 0 | 131.01 → 149.15 | +16.95 [15.65, 20.71] | 16.97 → 18.58 | −6.95 |
| 10k generated lines vs Phase 8 | 19.31 → 18.32 | −0.79 [−1.29, −0.46] | 2.89 → 2.89 | +0.05 |
| 100k generated lines vs Phase 8 | 220.94 → 212.06 | −9.22 [−11.64, 7.27] | 25.29 → 25.29 | −0.04 |

Paired changes use the median of within-pair differences. The Phase 8 comparison showed no consistent change in build time. The index retained exactly 20,470,984 bytes in both builds. The generated controls have no supported parameters.

| Input and baseline | Catalog ms before → after | CPU ms before → after | Grouped p95 µs before → after | Summary / explanation p95 µs after |
| --- | ---: | ---: | ---: | ---: |
| Phase 8 source vs Phase 8 | 329.42 → 331.19 | 1,073.98 → 1,087.89 | 66.39 → 57.70 | 0.69 / 1.00 |
| Original vs Phase 0 | 310.35 → 312.96 | 994.35 → 1,030.13 | 64.35 → 65.53 | 0.57 / 0.95 |

The existing query timings use separate 200-selection batches. On the original tree, repeating the largest direct list took 30.01 µs p95. Both original builds resolved 7,134 of 7,392 explicit selector destinations. The Phase 8 builds resolved 7,459 of 7,753.

## Desktop performance

Each paired run opened `Job.exit_code` with SDL software rendering at 1440 × 920, found all six stores and reused the same index for a second tab. The median reuse time was 33.34 ms on every build. The paired reuse change was within 0.01 ms in every mode. Idle frames issued no extra builds or queries.

| Mode and baseline | First display ms before → after | Paired ms [Q1, Q3] | Idle source / result p95 change ms |
| --- | ---: | ---: | ---: |
| Attached vs Phase 8 | 200.00 → 200.00 | +0.01 [0.00, 16.66] | −0.17 / +0.19 |
| Cached vs Phase 8 | 300.00 → 300.01 | +0.06 [0.00, 8.48] | −0.29 / +0.16 |
| Memory preload vs Phase 8 | 216.63 → 216.62 | −0.01 [−16.66, 8.32] | −0.01 / +0.07 |
| Attached vs Phase 0 | 183.34 → 200.00 | +16.66 [16.63, 25.00] | 0.00 / −0.22 |
| Cached vs Phase 0 | 283.36 → 300.02 | +16.65 [−0.04, 16.68] | −0.10 / +0.19 |
| Memory preload vs Phase 0 | 183.29 → 199.98 | +16.68 [8.33, 25.03] | −0.23 / −0.01 |

The first seven cached pairs showed a 0.16 ms increase in p95 idle result CPU time against Phase 8. A 20-pair repeat measured 1.14 → 1.11 ms with a paired difference of −0.04 ms [−0.46, +0.24]. It did not reproduce the increase. Median cached first display stayed at 300.01 → 300.02 ms.

The candidate's separate parameter runs measured a first label at 216.68 ms with syntax attached, 300.03 ms while awaiting syntax and 216.63 ms during Memory preload. They opened a second parameter tab in 33.34 ms and displayed a fresh explanation in 16.67 ms at the median. On a 10,000-call chain the first label took 83.34 ms and the test extended the first 32 hops to 64.

On the original source, all 21 measured project runs showed **720 examples from 168 inputs** on `Node.inputs`. The search hit a limit. The five direct writers remained separate. The median elapsed time for each of the first search, cached display and opening the selected route was **16.67 ms** in all three modes. These times include the 60 Hz presentation cap. The longest field action took 16.73 ms.

## Reproduce

Measurements used Linux amd64 on Void, Odin `dev-2026-12:709b1cf51`, `-o:speed`, host target, active project sources, tests and dependencies off and no extra project defines or collections. The paired runs alternated fresh processes, discarded two warm-up pairs and used ten measured pairs for the engine and seven per mode for the desktop.

| Input | Files | Lines | Dataset SHA-256 |
| --- | ---: | ---: | --- |
| Original Odviser `72554f4` | 373 | 84,419 | `14beb38e8be72583bc24cfc11317bc2ad7f2878c3f79e7a37aa507799ce147fd` |
| Phase 8 Odviser `14624c8` | 399 | 89,717 | `f21a9670dbfde6f0056b249aa00c05058a892b67d9e451db4d66612d565ac213` |
| Installed Odin core | 1,568 | 686,723 | `c0f74a7a1625db88845a63810c7a4ce8e1e08f25e42e17c3f689c88a36229a74` |

Use the [build instructions](../../../tools/state_bench/README.md#prepare-artifacts-on-linux) for each revision. Run the following from the repository root with the three pairs of optimized binaries prepared.

```sh
base=build/state-bench/effects-0
eight=build/state-bench/effects-8
out=build/state-bench/effects-9
git archive 14624c8 src | tar -x -C "$out"
"$out/engine" tests/fixtures/state_witnesses --field-examples:state_witnesses.Row.value
"$out/engine" "$out/src" --field-timing
"$out/engine" "$out/src" --audit-read-only
python3 tools/state_bench/run.py --project "$out/src" --repeat 10 --queries --coverage --parameters \
  --compare "$eight/engine" "$out/engine" --revisions 14624c8 4be087d
python3 tools/state_bench/run.py --project "$base/src" --project-only --repeat 10 --queries --coverage --parameters \
  --compare "$base/engine" "$out/engine" --revisions 6844356 4be087d
python3 tools/state_bench/desktop.py --project "$base/src" --repeat 7 --parameters \
  --compare "$eight/desktop" "$out/desktop" --revisions 14624c8 4be087d
python3 tools/state_bench/desktop.py --project "$base/src" --repeat 7 \
  --compare "$base/desktop" "$out/desktop" --revisions 6844356 4be087d
```

Local files under ignored `build/state-bench/` include executable hashes, run order and raw samples.

- `effects-9/field.jsonl` holds the dedicated field comparisons. `effects-9/legacy/` contains the Phase 8 source and timing adapter. The additional coverage check is in `effects-9/check/verify.odin` with results in `effects-9/verify-*.log`.
- `engine-pairs-1797741177705156185.jsonl` covers Phase 8 and both record controls. `engine-pairs-1797741256239775317.jsonl` covers Phase 0. `effects-9/core.txt.gz` contains the core capture.
- `desktop-pairs-1797741295694880843.jsonl` covers Phase 8, input labels and field actions. `desktop-pairs-1797741427669377784.jsonl` covers Phase 0. `effects-9/idle.jsonl` contains the cached repeat.
