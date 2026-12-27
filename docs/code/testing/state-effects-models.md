# State parameter effects, Phase 8

**Branch `codex/state-explorer` · Implementation `447d22b` · [Plan](../state-parameter-effects-plan.md) · [Phase 7](state-effects-returns.md)**

On the Phase 7 Odviser source, rules for selected Odin builtins and core library calls resolved **55 of 1,409 unknown inputs**. The analyzer found 14 direct mutations, 18 indirect mutations and 23 read-only inputs. The 20-pair comparison measured a median change of **+5.76 ms** with substantial timing variation and **+7,536 bytes** of retained State storage.

## Reading a result

```odin
transfer :: proc(dst, src: []int) {
    copy(dst, src)
}
```

`transfer.dst` has **Direct mutation** at `copy` with path `[]`. The **Uses** tab for `transfer.src` shows **Read · builtin.copy**. The inference applies separately to each input, even when their storage overlaps. A caller forwarding a destination to `transfer` gets **Indirect mutation**. Field and global writer counts still reflect textual assignments.

With `[]^Box` instead of `[]int`, writing the destination can expose the source's pointers. The source remains **Unknown**. The [runtime test](../../../tests/state_models.odin) copies a pointer, writes through the destination and observes the changed field through the source.

## Supported operations

The [models](../../../src/engine/state_models.odin) cover 62 operation names, including five dynamic-array builtins carried over from Phase 5. They apply to individual arguments. Inputs passed to unsupported operands, such as a pointer stored by `fill`, retain ordinary call gaps.

| Family | Operations | Modeled access |
| --- | --- | --- |
| Builtin array updates | `append`, `append_elem`, `append_elems`, `append_elem_string`, `append_string`, `clear`, `ordered_remove`, `unordered_remove`, `remove_range`, `reserve`, `non_zero_reserve`, `resize`, `non_zero_resize` | Read and write the dynamic-array header. Operations that can overwrite or reallocate storage also mark shared backing elements. Clearing a copied header stays local. |
| Builtin copies | `copy`, `copy_slice`, `copy_from_string`, `copy_from_string16` | Write destination elements. A slice source with known scalar elements is read. String arguments follow the usual scalar rules. |
| `core:slice` updates | `zero`, `fill`, `reverse`, `sort`, `swap`, `rotate_left`, `rotate_right`, `swap_between`, `swap_with_slice` | Write elements for zero and fill. Read and write elements for reordering, including both operands of a two-slice swap. |
| `core:slice` reads | `equal`, `simple_equal`, `prefix_length`, `suffix_length`, `contains`, `count`, `linear_search`, `linear_search_reverse`, `is_sorted`, `clone`, `clone_to_dynamic` | Read the compared slices or searched slice. Cloning requires known scalar elements for a read-only conclusion. |
| `core:bytes` and `core:mem` | `bytes.compare`, `contains`, `equal`, `equal_fold`, `has_prefix`, `has_suffix`, `index`, `last_index`, `count`, `index_byte`, `last_index_byte`, `rune_count`, `clone` and `mem.compare` | Read byte slices. Raw memory operations remain uncertain. |
| `core:sync` | `atomic_load`, `atomic_store`, `atomic_add`, `atomic_sub` and their `_explicit` forms, plus `mutex_lock`, `mutex_try_lock`, `mutex_unlock` | Loads read, stores write and arithmetic updates read and write a scalar pointee. Mutex operations can modify the lock. |

The call walker resolves an active declaration by its package path under the configured Odin root. An import alias works. A project package with the same name has its own behavior. Builtins require an unshadowed identifier. The resolver checks named operands against formal positions or the builtin's signature. It leaves unsupported destination shapes, callback variants such as `sort_by`, pointer-valued atomic loads and possible shallow reference escapes uncertain. The rules assume the installed standard library follows the reviewed signatures and behavior.

The walker evaluates operands once and records the modeled access at the operation token. Local aliases and returned aliases use the same projection rules as ordinary writes. The [published use](../../../src/engine/state_parameters.odin) stores its package tag and address projection in one byte. Storing a separate tag initially added 440,912 bytes to parameter allocations on the Phase 7 tree. Packing reduced that increase to 14,672 bytes with identical use reports. Those figures cover parameter allocations before arena rounding. The paired retained measurement covers the entire State arena.

## Correctness

All **298 acceptance, 349 app and 24 benchmark tests** passed. The [operation tests](../../../tools/state_bench/test_bench.py) generate compiler-checked callers for all 62 names and verify 80 operand effects on both Linux and Windows amd64. A separate project defines its own `slice` package and `copy` procedure to check that matching names alone cannot apply a model.

- The [fixture](../../../tests/fixtures/state_models/main.odin) has 46 inputs across 36 procedures, with 22 direct, two indirect, 13 read-only and nine unknown inputs. [Acceptance tests](../../../tests/state_models.odin) verify paths, operations, aliases, nested calls, deferred effects and scope with dependencies enabled and disabled. Runtime cases check overlapping copies, inline and shared storage, array growth, sorting operations, atomics and mutexes.
- All ten fixture packages passed Linux and Windows amd64 compiler checks. Cold and reattached direct snapshots matched Phase 0 on both targets. Across eight labeled packages, 304 inputs retained the same effects, relative evidence locations, paths and reasons over 20 declaration shuffles with two builds per seed. Existing fixtures retained their Phase 7 results after excluding the new model annotations.
- The [desktop navigation test](../../../src/app/state_explorer_test.odin) checks source navigation, operation labels and index reuse. The [Odin core smoke test](../../../src/app/state_bench_test.odin) followed `bytes.buffer_write_slice` to the write to `.last_read` in `buffer_write`. The `copy` into the buffer no longer leaves a gap. The byte source showed **Read · builtin.copy**. The first label took 833 ms in this single render check on a disposable copy of core.

| Active project | Direct | Indirect | Read-only | Unknown | Inputs reaching limits | Modeled reads / writes |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Original Odviser | 1,280 | 661 | 596 | 1,288 | 16 | 76 / 1,219 |
| Phase 7 Odviser | 1,368 | 713 | 628 | 1,354 | 21 | 97 / 1,312 |
| Odin core | 16,569 | 1,880 | 1,675 | 5,171 | 109 | 656 / 28,052 |

On the Phase 7 tree, 11 previously indirect inputs also gained direct write evidence. Of the 23 new read-only inputs, nine have local evidence from `slice.equal`, `slice.contains`, `slice.clone`, `sync.atomic_load` or builtin `copy`. The other 14 call procedures with newly resolved reads. On the original Odviser tree, 48 unknowns became 14 direct, 12 indirect and 22 read-only inputs.

Core resolved 12,779 unknowns into 12,493 direct, 96 indirect and 190 read-only inputs. The gain is concentrated in generated code. Of the new direct results, 12,307 involved `append_elem` and 12,160 occurred in generated mnemonic builders. Another 776 indirect inputs gained direct evidence. Of the new read-only inputs, 127 have a local model and 63 inherit resolved effects through calls. No known mutation became read-only on any tree.

The [read-only audit](../../../tools/state_bench/parameters.odin) found zero contradictions across 596 original Odviser, 628 Phase 7 Odviser and 1,675 core inputs. It checked 2,243 uses and 304 outgoing calls on the Phase 7 source and 4,165 uses and 955 calls on core. The audit checks published evidence. Runtime controls help catch omissions. Unsupported calls remain the largest local reason for uncertainty on the Phase 7 tree, affecting 575 unknown inputs. Stores affect 217 and unsupported operations 204. These counts overlap. Another 411 unknowns have only propagated gaps.

Direct captures matched byte for byte across both revisions and cold and reattached builds. Original Odviser had 68,971 sites and 7,134 of 7,392 explicit selector destinations resolved. The Phase 7 tree had 71,766 sites and 7,461 of 7,750 resolved. Core preserved 524,104 sites and 512,988 occurrences.

## Engine performance

The [cumulative budgets](../state-parameter-effects-plan.md#proposed-budgets-for-the-frozen-odviser-workload) apply to the original 84,419-line snapshot. State indexing after syntax took **202.91 ms** at the median. Relative to the direct-only baseline, the median within-pair increase was 6.89 ms and 1.60 MiB retained. Process peak decreased by 7.04 MiB.

The first ten pairs on the Phase 7 tree measured 197.09 → 196.89 ms with a paired change of −8.19 ms [−10.15, 23.21]. The 20-pair repeat below had a positive median change. Both interquartile ranges include zero, so the runs do not establish a consistent speedup or slowdown.

All other engine comparisons used ten pairs. Changes are medians of within-pair differences with the middle half in brackets. Retained storage covers the complete State arena. Peak includes the catalog.

| Workload and baseline | State ms before → after | Paired ms [Q1, Q3] | Retained MiB before → after | Paired peak MiB |
| --- | ---: | ---: | ---: | ---: |
| Phase 7 source vs Phase 7 | 184.12 → 199.27 | +5.76 [−11.75, 26.69] | 19.50 → 19.51 | +0.03 |
| Original source vs Phase 0 | 192.20 → 202.91 | +6.89 [−4.89, 30.06] | 16.97 → 18.58 | −7.04 |
| Odin core vs Phase 7 | 741.42 → 737.09 | +8.24 [−49.64, 31.11] | 119.53 → 120.86 | +2.70 |
| 10k generated lines vs Phase 7 | 23.43 → 22.75 | −1.07 [−2.33, 1.86] | 2.89 → 2.89 | −0.02 |
| 100k generated lines vs Phase 7 | 326.19 → 325.62 | +3.04 [−5.34, 17.85] | 25.29 → 25.29 | −0.04 |

The generated controls contain no supported parameters. Their retained byte counts were unchanged. The 100k control exceeds the Odviser time target on both builds.

| Workload | Catalog ms before → after | Process CPU ms before → after | Grouped p95 µs before → after | Summary / explanation p95 µs after |
| --- | ---: | ---: | ---: | ---: |
| Phase 7 source vs Phase 7 | 375.75 → 374.20 | 1,270.90 → 1,268.92 | 72.05 → 75.99 | 0.83 / 1.18 |
| Original source vs Phase 0 | 377.52 → 392.24 | 1,221.12 → 1,249.56 | 102.78 → 94.19 | 0.87 / 1.34 |

Query times are medians of ten separate batches of 200 selections. Repeating the largest direct list on the original tree took 45.83 µs p95 after the change. The Phase 7 source produced 53,280 parameter uses. The solver processed all 6,317 call facts.

Core is a separate stress workload. Its median catalog time was 1,432.83 → 1,422.45 ms and process CPU was 4,349.86 → 4,303.33 ms. The model for generated append operations accounts for much of the extra evidence. The index published 109,434 parameter uses, up from 82,900. One diagnostic query batch per build returned 712,324 grouped occurrences with five rejected selections on both builds, consistent with the [earlier padding-field limitation](state-effects-stabilization.md#engine-comparisons). Grouped p95 measured 1.44 → 0.78 ms. The largest list had 13,931 sites and measured 0.98 → 1.38 ms p95. These single batches show the scale of the largest queries and cannot establish a timing trend.

## Desktop performance

The [desktop runner](../../../tools/state_bench/desktop.py) used the original Odviser snapshot and SDL dummy video with software rendering at 1440 × 920 and a 60 Hz cap. Each mode used seven measured pairs. First display includes presentation. Idle frame CPU excludes presentation. Both selections shared a single build. Idle frames added no queries. Hardware GPU latency was not measured.

| Mode and baseline | First display ms before → after | Paired ms [Q1, Q3] | Reuse change ms | Idle Source / results CPU p95 change ms |
| --- | ---: | ---: | ---: | ---: |
| Attached vs Phase 7 | 250.00 → 250.01 | 0.00 [−25.10, 25.14] | 0.00 | −0.04 / +0.01 |
| Awaiting syntax vs Phase 7 | 385.33 → 400.22 | +5.38 [−22.13, 15.25] | 0.00 | −0.09 / 0.00 |
| Memory preload vs Phase 7 | 216.61 → 216.61 | 0.00 [−8.34, 0.01] | 0.00 | −0.01 / +0.08 |
| Attached vs Phase 0 | 233.34 → 250.00 | +16.67 [0.00, 25.03] | 0.00 | −0.06 / −0.02 |
| Awaiting syntax vs Phase 0 | 367.68 → 383.67 | +42.19 [−25.14, 46.44] | 0.00 | −0.06 / −0.02 |
| Memory preload vs Phase 0 | 250.03 → 283.33 | +37.94 [33.32, 49.92] | 0.00 | −0.06 / −0.01 |

All three modes met the cumulative targets of at most 100 ms added for first display and one frame added on reuse. Reuse stayed near 33.34 ms. The separate parameter samples below measured first display, opening a second input tab and selecting a fresh explanation on a ready index. Times are medians in milliseconds.

| Mode | First label [Q1, Q3] | Second tab | Explanation |
| --- | ---: | ---: | ---: |
| Attached | 200.01 [200.01, 200.06] | 33.34 | 16.67 |
| Awaiting syntax | 316.69 [300.02, 376.15] | 33.34 | 16.67 |
| Memory preload | 249.95 [224.97, 266.66] | 33.34 | 16.67 |
| 10,000 calls | 83.34 [83.34, 83.48] | 33.34 | 16.67 |

Fresh explanations met the two-frame goal. The long chain check also verified extending a trace from 32 to 64 hops.

The initial unpaired preload samples showed a first label 33.34 ms later than the first field result in the Phase 7 comparison. A focused repeat alternated both requests on the same Phase 8 executable for 20 pairs, after two warm-up pairs. Median first display was 216.64 ms for the field and 233.29 ms for the parameter. The median within-pair difference was **+0.04 ms [−16.62, 17.27]**. Eight of 20 differences exceeded one 60 Hz frame, with a maximum of 50.04 ms. The one-frame goal held at the median and was inconsistent across individual runs. The two requests start in different views, so this timing includes the respective UI work.

## Reproduce

Use the [build instructions](../../../tools/state_bench/README.md#prepare-artifacts-on-linux) to prepare each version separately. The runs used Linux amd64 on Void, Odin `dev-2026-12:709b1cf51`, `-o:speed`, host target, no extra project defines or collections and active project bodies with tests and dependencies off. Each paired comparison alternated order in fresh processes and discarded two warm-up pairs.

| Input | Files | Lines | SHA-256 of Odin dataset |
| --- | ---: | ---: | --- |
| Original Odviser `72554f4` | 373 | 84,419 | `14beb38e8be72583bc24cfc11317bc2ad7f2878c3f79e7a37aa507799ce147fd` |
| Phase 7 Odviser `d681ddc` | 398 | 89,553 | `6c2cbb6ff768d0eb53c073937eadea965fb0239fcc47d5b0a93585ccebb9a9f4` |
| Installed Odin core | 1,568 | 686,723 | `c0f74a7a1625db88845a63810c7a4ce8e1e08f25e42e17c3f689c88a36229a74` |

```sh
base=build/state-bench/effects-0
seven=build/state-bench/effects-7
out=$(mktemp -d "$PWD/build/state-bench/phase8.XXXXXXXX")
git archive d681ddc src | tar -x -C "$out"
odin build tools/state_bench -o:speed -out:"$out/engine"
"$out/engine" "$out/src" --audit-read-only
"$out/engine" "$(odin root)/core" --audit-read-only
python3 tools/state_bench/run.py --project "$out/src" --repeat 10 --queries --coverage --parameters \
  --compare "$seven/engine" "$out/engine" --revisions d681ddc 447d22b
python3 tools/state_bench/run.py --project "$out/src" --project-only --repeat 20 \
  --compare "$seven/engine" "$out/engine" --revisions d681ddc 447d22b
python3 tools/state_bench/run.py --project "$base/src" --project-only --repeat 10 --queries --coverage --parameters \
  --compare "$base/engine" "$out/engine" --revisions 6844356 447d22b
```

For the desktop, run `desktop.py --project "$base/src" --repeat 7` with the corresponding optimized desktop executables and revision labels. Add `--parameters` to one comparison. The core checks use the installed directory directly for engine measurements and a disposable copy for the [desktop check](../../../tools/state_bench/README.md#desktop-smoke-test-on-odin-core).

Local JSONL files under ignored `build/state-bench/` include executable hashes, ordering and samples. The engine captures use the same filename prefixes.

- `engine-pairs-1797739751119417627.jsonl` covers Phase 7 and the generated controls. `engine-pairs-1797739898376730642.jsonl` is the 20-pair repeat.
- `engine-pairs-1797739848815011868.jsonl` covers Phase 0. `effects-8/core.txt.gz` and `effects-8/core-pairs.jsonl` contain the core reference capture, engine samples and diagnostic queries.
- `desktop-pairs-1797739933806819121.jsonl` covers Phase 7 and the parameter samples. `desktop-pairs-1797740058822425145.jsonl` covers Phase 0.
- `effects-8/preload.jsonl` records the focused comparison. It used `desktop.measure_desktop` in preload mode with an empty input selector for field requests and `project` for parameter requests. The [paired runner](../../../tools/state_bench/pairs.py) compared `first_paint_ms` with `first_label_ms`.
