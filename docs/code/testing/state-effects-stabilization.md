# State parameter effects, Phase 6

**Branch `codex/state-explorer` · Exit handling `a6537a0` · Engine `cbe2fcd` · Desktop `5e4b9da` · [Plan](../state-parameter-effects-plan.md) · [Phase 5](state-effects-coverage.md)**

On the 89,129-line Odviser snapshot, the median State build fell from **217.48 to 187.09 ms** and retained storage fell from **22.62 to 18.44 MiB**. On the original frozen workload, State cost 6.12 ms and 0.62 MiB more than the direct-only baseline. The comparison excludes catalog creation.

## Correctness

The [loop fixtures](../../../tests/fixtures/state_aliases/main.odin) expose two false read-only conclusions in Phase 5. The following example writes to `p.value` when `ok` is false. Replacing `or_break` with `or_continue` has the same effect on the last iteration.

```odin
local: Node
q := &local
for _ in 0..<1 {
    q = p
    ok or_break
    q = &local
}
q.value += 1
```

The [alias walk](../../../src/engine/state_aliases.odin) now sends current bindings to the appropriate exit and keeps them on the success path. An unconditional branch still ends the current path. The [runtime controls](../../../tests/state_aliases.odin) exercise both outcomes, a write after a successful check, and a definite reassignment after the loop. Both former false read-only cases now report a direct write through the alias.

All **294 acceptance, 347 app and 17 benchmark tests** passed. The opt-in desktop test also passed on a copy of Odin core. All eight fixture packages passed Odin checks for Linux and Windows amd64. Cold and reattached direct captures matched Phase 0 on both targets. Across the six labeled packages, 202 inputs retained the expected effects, relative use locations, paths and reasons over 20 declaration shuffles and two builds per seed. The [publication regression](../../../tests/state_parameters.odin) checks both sharing across procedures and distinct prefixes ending in the same field.

### Audit of inferred read-only results

The [audit](../../../tools/state_bench/parameters.odin) checks parameter-rooted sites, uses, proofs and calls. A callee may overwrite the caller's local copy without writing to the original input. The audit requires that such a call has only a slot write, with no shared write or unresolved effect.

| Active project | Direct | Indirect | Read-only | Unknown | Alias limits |
| --- | ---: | ---: | ---: | ---: | ---: |
| Original Odviser | 1,215 | 676 | 527 | 1,407 | 15 |
| Odviser at Phase 5 | 1,296 | 718 | 547 | 1,480 | 20 |
| Odin core | 3,294 | 2,554 | 1,451 | 17,996 | 103 |

| Read-only audit | Inputs | Unused | Uses | Resolved calls | Calls writing only to local copies | Contradictions |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Odviser at Phase 5 | 547 | 11 | 1,828 | 255 | 0 | 0 |
| Odin core | 1,451 | 80 | 3,354 | 814 | 1 | 0 |

The detailed parameter reports below the counters matched Phase 5 byte for byte on all three inputs. Core gained 50 alias edges without changing any published use. Spot checks included the range loops in `memory_cache_key` and `index_call_edges`, the Linux arm of `begin_source_guard`, and the options alias in the MIPS printer. The audit can find contradictions in captured evidence. A missing edge can escape that check, as illustrated by the short-circuit fixtures. A read-only label is an inference about this input in the active scope. Other references may change the same storage.

## Where the time and storage went

The [stage profiler](../../../tools/state_bench/main.odin) reads the clock only at build boundaries when requested. These ten separate pairs used Phase 5 plus the same timers and the Phase 6 engine on the 89,129-line input. They ran during a desktop compile, so use the uninstrumented repeat below for the overall cost.

| Stage, ms | Phase 5 | Phase 6 | Paired change |
| --- | ---: | ---: | ---: |
| Prepare declarations | 6.83 | 8.33 | +0.63 |
| Walk syntax and solve local aliases | 165.03 | 148.79 | −19.88 |
| Sort sites | 33.12 | 25.19 | −7.65 |
| Publish the direct index | 23.77 | 30.62 | +5.85 |
| Publish parameters | 7.68 | 9.35 | +1.42 |
| Propagate calls | 3.92 | 5.10 | +0.52 |

- Local lookup copies a binding only on a match. Procedures reuse the capacity of an empty local list. Single-name declarations use a temporary array on the stack.
- The [index builder](../../../src/engine/state_index.odin) sorts pointers and copies each site into final storage once. It grows access lists in scratch memory and packs the IDs into one array per lookup table. This adds a copy during publication and frees the superseded capacities when the build ends.
- The [parameter publisher](../../../src/engine/state_parameters.odin) keeps the last immutable path ending in each step as a reuse candidate. It checks the full sequence, including field identities and reference crossings. Only the candidate table lives in scratch. On the Phase 5 source directory the parameter allocations fell from 5,173,192 to 4,349,608 bytes. Publication order can change the number of matches. The runner's disposable copy retained 4,347,144 parameter bytes.

### Engine comparisons

All values are medians. The change column gives the median of within-pair differences and their interquartile range. Individual medians can move in a different direction when system load varies. Memory columns use MiB. Retained storage includes the complete State arena. Peak is the process peak including the catalog.

| Workload and baseline | State ms before → after | Paired ms [Q1, Q3] | Retained before → after | Peak change |
| --- | ---: | ---: | ---: | ---: |
| Original Odviser vs Phase 0 | 136.67 → 142.42 | +6.12 [2.93, 10.02] | 16.97 → 17.59 | −13.80 |
| Phase 5 source vs Phase 0 | 176.59 → 169.41 | +9.46 [2.31, 22.49] | 17.69 → 18.44 | −12.78 |
| Phase 5 source vs Phase 5 | 217.48 → 187.09 | −43.55 [−51.77, −28.28] | 22.62 → 18.44 | −32.13 |
| Odin core vs Phase 5 | 799.57 → 749.75 | −133.17 [−181.40, −48.97] | 138.37 → 118.79 | −110.68 |
| 10k generated lines vs Phase 5 | 22.05 → 22.37 | −1.77 [−3.03, 2.68] | 4.25 → 2.89 | −2.12 |
| 100k generated lines vs Phase 5 | 232.91 → 223.66 | −12.10 [−19.61, −7.35] | 38.56 → 25.29 | −15.73 |

The Phase 5 comparison on its own source used 20 fresh pairs after compilation finished. Four baseline samples and zero candidate samples exceeded 250 ms in this repeat. The first ten pairs during compilation measured 186.80 → 145.88 ms with a paired change of −41.98 ms. The other comparisons used ten measured pairs. Some overlapped desktop compilation. Host load affects absolute times. The 250 ms threshold applies to the median on frozen Odviser. One Phase 6 sample on the newer input reached 253.8 ms during the cumulative run.

| Workload | Catalog ms before → after | Process CPU ms before → after | Grouped p95 µs before → after | Summary / explanation p95 µs after |
| --- | ---: | ---: | ---: | ---: |
| Original Odviser vs Phase 0 | 326.07 → 324.16 | 1,045.88 → 1,060.48 | 76.88 → 70.85 | 0.74 / 1.97 |
| Phase 5 source vs Phase 5 | 377.22 → 388.54 | 1,270.21 → 1,237.22 | 71.83 → 75.25 | 0.71 / 1.10 |
| Odin core vs Phase 5 | 1,309.98 → 1,345.55 | 4,136.49 → 4,094.87 | 875.51 → 868.25 | 1.12 / 1.69 |

Query timings come from separate batches of 200 selections. The Odviser rows use the median of ten batches. The core row uses one diagnostic batch per binary. Both versions rejected the same five sampled selections of the blank padding field `_` of `rexcode_ppc.Decode_Index`. Both returned 712,324 grouped occurrences. Repeating the largest target, its 13,931-site `start` field, measured 997.00 → 1,047.56 µs p95. This stress case warrants further monitoring. Core exceeds the Odviser build budget and contains large generated tables.

Cold and cached direct results matched byte for byte, including identities, order, whole-record replacements, gaps and groups. The original snapshot had 68,971 sites, the Phase 5 source had 71,477 and core had 524,104. The Phase 5 source resolved 7,428 of 7,709 explicit selector assignments, with the same 281 unresolved. The generated record controls had no tracked inputs.

## Desktop

The [desktop test](../../../src/app/state_bench_test.odin) used SDL dummy video and software rendering at 1440 × 920 with a 60 Hz cap. The original Odviser input ran for seven measured pairs per mode and baseline. The first display includes presentation. Idle CPU samples exclude presentation. Hardware GPU latency was unavailable.

| Mode and baseline | First display ms before → after | Paired ms [Q1, Q3] | Tab reuse change ms | Idle Source / results CPU p95 change ms |
| --- | ---: | ---: | ---: | ---: |
| Attached vs Phase 0 | 233.82 → 267.92 | +32.71 [-0.09, 35.06] | 0.00 | +0.06 / +0.03 |
| Awaiting syntax vs Phase 0 | 283.34 → 300.01 | +16.67 [6.07, 33.23] | 0.00 | -0.03 / -0.09 |
| Memory preload vs Phase 0 | 199.93 → 199.97 | +16.66 [0.02, 16.69] | 0.00 | 0.00 / +0.08 |
| Attached vs Phase 5 | 233.34 → 200.00 | -33.34 [-33.34, -16.68] | 0.00 | -0.03 / -0.09 |
| Awaiting syntax vs Phase 5 | 389.94 → 306.23 | -36.15 [-65.41, -21.92] | 0.00 | +0.01 / -0.04 |
| Memory preload vs Phase 5 | 299.95 → 266.71 | -16.77 [-41.57, -16.06] | 0.00 | -0.03 / -0.02 |

The parameter samples ran separately from the direct pairs. Each row gives the median and interquartile range over seven runs. They show the scale of the first-label delay. Differences between batches cannot establish a precise one-frame bound.

| Mode | First label ms | Second tab ms | Fresh explanation ms |
| --- | ---: | ---: | ---: |
| Attached | 200.011 [200.011, 200.012] | 33.335 [33.335, 33.336] | 16.668 [16.668, 16.669] |
| Awaiting syntax | 300.018 [291.685, 300.024] | 33.335 [33.335, 33.335] | 16.668 [16.668, 16.669] |
| Memory preload | 200.001 [199.968, 216.620] | 33.335 [33.335, 33.335] | 16.668 [16.668, 16.668] |
| 10,000 calls | 83.338 [75.011, 83.340] | 33.335 [33.335, 33.336] | 16.669 [16.668, 16.669] |

The original workload met the cumulative budgets for build time, storage, peak memory, queries, first display and tab reuse. Both tabs shared one build. Idle frames added no requests. Each fresh explanation appeared within one frame, including the 10,000-call control. That control also verified continuation from 32 to 64 hops.

On a disposable core snapshot, the desktop showed an indirect write to `b.last_read` in `bytes.buffer_write_slice` and marked the result **Partial**. Opening **Unknown** showed the unresolved `copy` call while preserving the known write. The `buffer_length` input showed the scoped read-only inference. The final smoke run took 900 ms for the first label. This single render check used a copy of core and also indexed imported packages from the installed library. Its catalog differs from the engine stress test.

## Reproduce

Use the [build and comparison instructions](../../../tools/state_bench/README.md#prepare-artifacts-on-linux) and the [external desktop test](../../../tools/state_bench/README.md#desktop-smoke-test-on-odin-core). The run used Linux amd64 on Void, Odin `dev-2026-12:709b1cf51`, `-o:speed`, the host target, no extra defines or collections, and active project bodies with tests and dependencies off. Each comparison discarded two warm-up pairs and alternated order in fresh processes. The Phase 5 binaries were built at `ea2246f`. Its source matches the documentation commit `aa8078b`.

| Input | Files | Lines | SHA-256 of Odin dataset |
| --- | ---: | ---: | --- |
| Original Odviser `72554f4` | 373 | 84,419 | `14beb38e8be72583bc24cfc11317bc2ad7f2878c3f79e7a37aa507799ce147fd` |
| Phase 5 Odviser `aa8078b` | 397 | 89,129 | `a3d6bd2e7d9c77038d3c1fb41b96efbe75e9cbf0ec09664cf4d795600c6fe35c` |
| Installed Odin core | 1,568 | 686,723 | `c0f74a7a1625db88845a63810c7a4ce8e1e08f25e42e17c3f689c88a36229a74` |

The example assumes separate Phase 0 and Phase 5 binaries and a fresh candidate directory. Use the original snapshot in `$base/src` for the original budget checks. For the desktop comparisons substitute the optimized desktop test executables and pass `--repeat 7` to `desktop.py`.

```sh
base=build/state-bench/effects-0
five=build/state-bench/effects-5/verified
out=$(mktemp -d "$PWD/build/state-bench/phase6.XXXXXXXX")
git archive aa8078b src | tar -x -C "$out"
odin build tools/state_bench -o:speed -out:"$out/engine"
"$out/engine" "$out/src" --profile
"$out/engine" "$out/src" --audit-read-only
"$out/engine" "$(odin root)/core" --audit-read-only
python3 tools/state_bench/run.py --project "$out/src" --repeat 10 --queries --coverage --parameters \
  --compare "$five/engine" "$out/engine" --revisions aa8078b cbe2fcd
python3 tools/state_bench/run.py --project "$base/src" --project-only --repeat 10 --queries --coverage --parameters \
  --compare "$base/engine" "$out/engine" --revisions 6844356 cbe2fcd
```

For core, use the installed directory directly so `core:` imports and project packages share identities. The stress run used [the same sampling functions](../../../tools/state_bench/run.py) with a private working directory, a dataset fingerprint check before and after, and a separate [paired timing loop](../../../tools/state_bench/pairs.py). A normal `--queries` comparison rejects any failed selection, including the five padding samples. The diagnostic batch preserved and reported those rejections separately.

### Local samples

The JSONL files under ignored `build/state-bench/` contain the binary hashes, host, ordering and raw timings. The direct captures use the same filename prefix.

- `engine-pairs-1797736869872638893.jsonl` covers Phase 5, coverage, query batches and both generated controls.
- `engine-pairs-1797737154153706683.jsonl` is the 20-pair repeat.
- `engine-pairs-1797737013921108064.jsonl` and `engine-pairs-1797737054773443965.jsonl` compare Phase 0 on the original and newer source respectively.
- `effects-6/stages.jsonl`, `effects-6/core-pairs.jsonl` and `effects-6/core.txt.gz` cover stage timings, the larger workload and its reference capture.
- `desktop-pairs-1797737190285411080.jsonl` and `desktop-pairs-1797737312784275952.jsonl` cover Phase 0 and Phase 5 respectively. The first file also contains the input samples.
