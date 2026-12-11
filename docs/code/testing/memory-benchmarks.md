# Memory benchmark protocol

Use the benchmark runner to measure how long Memory overview takes to open, how much memory it retains and what changes on a cached reopen. Compare runs on the same input and check graph sizes, warnings and search limits alongside timing.

New runs write to the ignored `build/` directory. The [four recorded JSONL fixtures](../../../tools/memory_bench/fixtures/) let the [benchmark tests](../../../tools/memory_bench/test_bench.py) check the reader, workload counts and cache expectations against real samples.

## Corpus design

Except for the persistent-store shape, generated files have a package line and 27 blocks of 37 lines. Each block contains an allocation, use, deferred release and arithmetic. The size ladder uses independent procedures, which is useful for measuring syntax, basic indexing and storage. It has no cross-procedure ownership and is deliberately easy for the solver. All generated code is input to static analysis only.

| Shape | Work added to the independent blocks |
| --- | --- |
| connected | Up to 24 earlier callees per procedure receive a borrowed pointer. |
| deep | Chains of up to 135 procedures pass a pointer to the next call. |
| shared | One caller per file fans the same allocator into 26 allocating helpers. |
| records | A named record per block has 64 pointer members, with writes and reads on 14 members. |
| recursive | A conditional self-call borrows the current allocation. |
| aliases | 24 successive calls through a pointer identity procedure per block. |
| stores | Each 1,000-line file contains 99 allocating procedures, one shared source and distinct persistent destinations. Releases alternate between definite and conditional. Verify owner, store and release counts. |

The generator is deterministic and uses LF. The runner checks expected allocation and release counts plus lower bounds on field or edge counts for stress cases. Failure means review the workload and analyzer together. A line count alone does not establish that the solver exercised a particular path.

## Reproduction

Use Python 3.10+ and the normal Odviser build prerequisites from the repository root. The desktop needs SDL and an interactive display. No Python packages are required. Run one command at a time.

```sh
python tools/memory_bench/test_bench.py
python tools/memory_bench/run.py --odviser --mode engine desktop --repeat 3 --warm
python tools/memory_bench/run.py --project example=tests/fixtures/memory_baseline --repeat 3
python tools/memory_bench/run.py --sizes 10000 50000 100000 250000 500000 1000000 --repeat 3
python tools/memory_bench/run.py --shapes connected deep shared records recursive aliases --shape-lines 10000 --repeat 3
python tools/memory_bench/run.py --shapes stores --shape-lines 1000 --repeat 3
```

Use `--all` for Odviser, the size ladder and all shapes. Add any number of `--project NAME=PATH` inputs. The default mode is engine. The runner builds each requested executable once with `-o:speed -define:ODVISER_MEMORY_BENCH=true` and records its SHA-256. Use `--skip-build` only after verifying those binaries match the checkout. Each command prints the path to its new JSONL file in ignored `build/memory-bench`. Set `--output` for a different new file. Run `python tools/memory_bench/report.py LOG [LOG ...]` for a table or add `--json` for median, minimum and maximum per counter and timer. The report separates dataset hashes, modes, cache states, binaries and machines. Inspect structural drift, excluded rows and sample counts before comparing medians.

Each repetition gets a new temporary copy of the same snapshot. Only Odin files are copied, preserving relative paths and bytes. The snapshot excludes links, build trees, Git data and Odviser metadata. Pick self-contained roots. Project preferences, custom collections outside the root and non-Odin assets are outside this workload. Compiler libraries are resolved normally and identified by compiler version. Input SHA-256 covers sorted UTF-8 relative names, a zero byte and each file's binary SHA-256 digest. Reported input LOC includes tests. Catalog totals can include imported packages and analysis uses normal test exclusion.

Cold means no Odviser caches. OS file pages may already be warm. A warm launch reuses exactly the preceding workspace in a new process. The runner rejects unexpected Memory hits or misses and catalog errors. It holds a checkout-wide lock across builds and samples. Avoid competing loads, power changes and concurrent builds. Ctrl+C terminates and reaps the child. A hard stop can leave a disposable folder in the system temp directory. Samples are flushed individually. Failures have a status and yield a nonzero runner exit. A size hitting a guard stops larger sizes in that mode. The runner still fingerprints those inputs.

The default deadline is 600 seconds per process. The RSS guard takes the smaller of 8192 MiB and 55% of available memory at launch. It also checks for at least 1536 MiB free during the run and 2 GiB free disk at launch. Change these via `--timeout`, `--max-mib`, `--available-percent` (1–75, default 55), and `--reserve-mib`. The percentage can only adjust the launch cap. The absolute cap and live reserve still apply. The monitor samples every 25 ms, so a spike can overshoot. Use an OS job or cgroup for a hard ceiling. Windows uses process times and working set counters. Linux samples procfs, checks the root cgroup v2 memory limit when visible and collects final CPU and peak RSS with wait4. Killed samples can have partial counters. External guards stop the process without changing solver budgets.

## Profile the editor

To measure what a user sees in the desktop app, build the optimized editor and run these commands from the repository root on Windows. The first profiles the Explorer after indexing and warmup. The second opens Memory overview and includes the wait for its first ready presentation.

```powershell
./build.ps1
./build/Odviser.exe --explore tests/fixtures/dataflow --profile-frames 120 --profile-output tests/fixtures/dataflow/.odviser/explorer-profile.json
./build/Odviser.exe --explore tests/fixtures/memory_baseline --profile-memory --profile-frames 120 --profile-output tests/fixtures/memory_baseline/.odviser/memory-profile.json
```

Add `--profile-procedure main` to the Explorer command to measure an open procedure. Compare mean and p95 frame times per stage to find where the editor spends its time. Run the Memory command twice in the same workspace and check `memory.cache_hit` in the second JSON report before interpreting it as a cached reopen. [Diagnostic output paths](../../guides/project-files.md#diagnostic-outputs)

## Interpreting a row

- All timer and CPU fields use nanoseconds unless marked otherwise. `wall_ns` spans process launch through exit, including shutdown and polling latency. CPU covers all process threads. `peak_bytes` is the highest observed OS high-water mark. `retained_rss_bytes` is process residency with results live just before report construction. Neither is a leak measurement. Cache bytes count binary files after exit.
- Both internal clocks start in main. Engine `first_usable_ns` measures catalog readiness and `complete_ns` measures a source-verified overview before saving. On desktop these fields measure the first profiled catalog frame with Memory requested and the first ready presentation including map preparation, verification and any save. Early allocation browsing and Source navigation have separate timing boundaries. Desktop `ui` also records tab-to-ready milliseconds, frame intervals and loading frames. Process wall includes the additional 30 warmup and four profile frames.
- `times_ns` and `calls` are inclusive totals and invocation counts. Catalog includes discovery, parse waves and index I/O. The cleanup index includes declarations, procedures and linking. Linking includes points-to and field emission, with nested version and origin timers. Overview laps separate allocator searches and merges, release resolution, escape and store origins, outcomes, owner preparation and release, local hazards, order, async, borrows and summaries. Nested timers split release effects, named results, owner origins, common and batched store searches, individual queries, matching and allocator lifetime collection. Zero calls distinguish unused paths.
- `store_plan` measures planning within `store_batch`. The associated counters record row and edge counts, indexed states, index refusals, reuse of identical payload and release origins, and terminal owner decisions. `owner_group_checks` counts groups actually examined. `flow_edges` counts projected transitions on the indexed path, so compare state counts and ordered evidence separately. The `ODVISER_VERIFY_STORE_PLAN` build deliberately executes both walks and must be excluded from timings.
- Task timers sum elapsed worker intervals and can exceed wall time. Search and order busy fractions divide task time by the sum of batch duration times actual participating slots, including the caller. They measure occupancy including waits. CPU divided by process wall gives approximate cores consumed. Never add nested timers to their parents.
- Allocation counts cover analyzed sites plus retained arena block and out-of-band allocation counts. The engine arena includes catalog and results. The desktop arena covers the cleanup index, overview and map. These are scoped counts, not a complete malloc trace. Graph totals, point work, flow visits and outgoing edges, trace states, frame comparisons, owner candidate sets and local pair counts identify repeated work. Duplicate seed counts use a bounded 65,536-slot atomic fingerprint table keyed by the ordered seeds and selected flow options. Collisions, scheduling and different predicates can change counts. A match alone cannot justify reusing an answer.
- `limits` records published incompleteness and summarization. Flow limit counters include exploratory probes that may later succeed under the normal full budget. Condition rejections count attempts. Inspect cache hits, cached files, summary hits, warnings, outcomes and limits separately. The reporter checks structural totals across repetitions. Use the [equivalence suite](memory-equivalence.md) to compare individual paths and identities.
- The opt-in build supports one project per process. Normal builds compile out clock reads, atomic updates, fingerprinting and reporting. Enabled timers and counters add overhead, particularly in short calls. Use consistently instrumented binaries for attribution and normal release builds for subsequent independent validation.

### Allocation outcomes and caller tracing

Use `--shapes callers --shape-lines 10000` for 10 independent two-result factories with 166 callers each. The generated code alternates which result is freed or discarded. The runner checks that both allocations and enough distinct outcomes and releases survive lowering. This workload measures fan-out. It does not force a sliced retry.

`outcomes` includes warning emission and `named_results`. The latter includes initial mixed allocations and batches of delayed retries. Count probes using `calls.name_probe` and retries using `calls.name_flow`. The `name_slice` timer covers plain reachability, `name_project` selects one bit per value and `name_flow` follows matched edges. The `name_slice_values` counter counts distinct values per slice construction, once per batch for shared slices. Probe and retry state deltas assume serial execution during those operations. `trace_tasks` includes callers outside the outcome phase. `parent_edges` counts parent row lengths charged for scans and index passes, including the unexamined tail of a scan that returns early. `trace_groups` counts candidates before exclusions. `trace_paths` counts outcomes requesting evidence, including empty paths. Timers overlap.

### Points-to propagation and field construction

Use `--shapes records receivers --shape-lines 10000 --repeat 2` and repeat at 50000 and 100000 lines. Each 1,000-line receivers file has 166 callers of a shared pair of helpers. Each caller passes its own cell and conditionally modifies a separate sibling field. The workload check requires real allocations, releases, point facts, slots and field summaries. Generic scale inputs have no field accesses and serve as controls.

- `points_to` includes `point_setup`, FIFO `point_wave` and `point_fallback` between waves. Use `calls.point_wave` for the number of waves. Items include replays, pairs are unique facts, and pending counts queued items left after reaching the limit. The point edge and alias counters count outgoing row lengths at expansion. Later edge installation can also propagate facts immediately.
- `field_emit` includes preparation, versions and origins. Within versions, `field_closure` covers writable field summary setup and caller propagation. Receiver inference precedes scheduling and body replay. `field_flush` covers only the last partial edge batch. Full batches flush inside the emitting function. The read-only shortcut does not build summaries.
- `field_controls` counts shared control cursors per procedure replay. Field-specific calls and births scheduled separately are outside this count. Use `field_calls` and `field_targets` for actual call work. `field_facts` counts lengths of candidate receiver lists, and `field_scanned` counts facts inspected to scan short rows or build the long-row projections. `field_ids` measures value ID growth during version construction.

## Allocator searches

Run `--shapes allocators --shape-lines 1000 --repeat 2` for separate arena contexts calling a common factory with alternating explicit allocator arguments. Each file has 15 arenas, 450 calls, an array with its own allocator and an inherited-context allocation. The shape check rejects missing group or output coverage.

`allocator_groups`, `allocator_slices` and `allocator_roles` subdivide preparation. `allocator_plan`, `allocator_search`, `allocator_merge` and `allocator_followup` are consecutive wall intervals. The first includes worker input setup. `other_origins` and `release_seeds` are nested in release processing. `search_batch` also includes owner-store batches. Never sum overlapping intervals.

The first 4,096 profiled walks to finish appear under `engine.searches`. Check `omitted_searches` before aggregating. Query codes are 1 arena ancestors, 2 matched allocator origins, 3 reach, 4 strict, 5 escaping context values, 6 competing origins, 7 definite releases, 8 possible releases and 9 backward allocation origins. Owner is the pre-sort group ordinal, the arena value ID for ancestors or -1 for a batch. These are local identifiers. Compare aggregate work by query and use semantic snapshots for identity.

`elapsed_ns` measures one worker's walk including `collect_ns` for origin collection. Concurrent times overlap. `states` counts processed queue positions, `queued` includes pending states, `edges` counts inspected arcs before target filtering, and `matches` counts call/return candidates examined. `observations` counts reached fact keys and `frames` counts origin keys with frame lists. `limited` reports local walk exhaustion. Cancellation, split limits and unrelated incomplete analysis must also be checked separately.

## First-access and remaining stage profiles

Use `python tools/memory_bench/run.py --mode inspection --project sample=tests/fixtures/memory_allocator_lifetimes --warm --repeat 2` to exercise the application’s map and selection code without opening a window. The harness stages the app privately and substitutes the benchmark main. Engine, inspection and desktop ready times have different boundaries. Compare within one mode and one cache state.

- `first_lookup` covers obtaining the evidence lookup after publication. `lifetime_index` covers its construction on a fresh overview. A warm inspection builds it before ready. `first_outcome`, `first_warning` and `repeat_outcome` measure path selections. `first_reset` includes `reset_dispatch` and completion. `probe_steps`, `probe_findings` and `map_outcomes` are sanity signals, not full equivalence checks. A missing required probe or mismatched map outcome count fails the candidate sample.
- `local_reads` and `local_duplicates` are subintervals of local hazards. `order_slice`, `order_graph`, `order_arguments` and `order_batch` are within order. `store_collect` sums worker time inside store traversal. `summary_rows`, `warning_sort` and `summary_counts` are nested in summaries, as is `allocator_lifetimes`. Avoid adding inclusive and nested times.
- `lifetime_origins` includes reset matching, measured separately in `lifetime_resets`. `lifetime_paths` covers the forward search. Both sum overlapping workers and also include any instrumented post-ready outcome query. The headless probes do not measure frame time.

## Storage and generation lifetimes

The engine report's `storage` object contains region backing counts and byte totals, RSS samples, graph capacity, map payload and reservation, array spare bytes, string volume and wire capacity. Use cold saves to measure encoding. Region peaks overlap, and cumulative allocations can include superseded buffers. A warm hit bypasses construction and encoding. Compare a cold run and its warm result with `--warm`.

Run `python tools/memory_bench/lifetime.py --output build/memory-bench/lifetime.json` for a serial release probe alternating private generated projects. It reports process high water, RSS before and after analysis disposal, and analysis arena storage for refresh, cancellation and cached reopen.

## Partitioned cache measurements

Use `--mode inspection --warm` for fresh and restored evidence queries. Add `--raw-memory` in a separate invocation to measure the same format without compression. This changes the build, so rebuild normally before using `--skip-build` again. In new JSONL rows `cache_files` is keyed by workspace-relative path to retain the record namespace. Sum the Memory manifest and its parts for Memory-only storage. `cache_bytes` includes the catalog. Compare `memory_parts`, `memory_raw_bytes`, `memory_stored_bytes` and `memory_reused_parts` with the actual files. Logical repeated records can share one physical file. The save timer includes publication and collection, the encode timer includes streamed part writes, and the decode timer includes record reads. These intervals overlap.
