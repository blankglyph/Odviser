# Interactive performance

## Odin controls and the SDL3 renderer

The pre-refactor raylib/MicroUI build and the SDL3/Odin build ran on the same Windows machine, both compiled with `-o:speed`. Each run warmed up for 30 frames after indexing, then sampled 120 frames. Times below measure CPU work per frame up to presentation, excluding the 60 Hz pacing wait.

| Workload | Before mean (ms) | After mean (ms) | Before p95 (ms) | After p95 (ms) |
| --- | ---: | ---: | ---: | ---: |
| Idle Explorer | 2.09 | 0.66 | 3.51 | 1.22 |
| Open procedure body | 5.76 | 3.06 | 7.11 | 3.90 |
| Pan the procedure graph | 6.37 | 3.26 | 9.76 | 7.09 |
| Scroll source code | 0.83 | 0.49 | 1.20 | 0.72 |
| Drag a graph wire | 1.53 | 0.31 | 2.34 | 0.45 |

The Explorer, procedure, pan and scroll runs used the same source snapshot with 405 indexed files and 16,605 declarations. The wire run used fresh copies of the authored demo. For the three active workloads, a driver replayed the same pointer path in each build and checked that the camera moved, the source scrolled, or a wire was being dragged. The native runs wrote their input snapshots, driver sources, screenshots and raw JSON under `build/ui-refactor`. The paired reports are named `before-<workload>.json` and `verified-<workload>.json`.

The release passed 144 automated tests. All 18 native Windows interaction scenarios passed on both builds, including graph editing, compilation and execution, and read-only source navigation. The larger exploration fixture contained 498 indexed files, 19,776 declarations and 50,922 relationships. Linux x86-64 and macOS arm64 were checked with the Odin compiler. Native rendering and timings were verified on Windows.

## Earlier Explorer and graph optimizations

The Windows build script previously produced an unoptimized debug executable by default. In addition, every Explorer frame recomputed declaration matches, rebuilt directory/file nodes, sorted children, and flattened the tree. Drawing procedure graphs repeatedly scanned nodes and links for socket connections and folded Store ownership. An executable launched with `build` as its working directory also treated that directory as its project, indexing generated test fixtures.

The default executable is now optimized (`-o:speed`). Explorer matches, sorted hierarchy, and visible rows are cached until their inputs change. Expansion reuses the hierarchy; filtering, refresh, and project switching invalidate it. Canvas drawing and node controls use temporary graph indexes. Launching without a project restores the last selected project from `build/last-project.json`, falling back to `examples/demo`. Automated runs do not replace this choice.

## Indexing and relationship projection

Measured on Windows with a 12-thread CPU and `-o:speed`, on a frozen copy of Odviser's own source: 591 files (5.4 MB, about two thirds from `core:` imports), 20,268 declarations, and 63,664 relationships. Before and after each change, a fingerprint of every declaration, relationship, diagnostic, file, and projected node and link was compared; all were identical. Times vary by roughly ±20% between runs.

| Work | Before | After |
| --- | ---: | ---: |
| `build_catalog` | 640–770 ms | 255–280 ms |
| Parse waves (read + parse) | 290–450 ms on one thread | about 120 ms on 8 workers |
| Overview with dependencies (19,579 nodes, 40,404 links) | 1.41 s | 80–90 ms |
| Overview focused on `main`, depth 3 | 255 ms | about 47 ms |
| Project overview (1,662 nodes) | 107 ms | about 24 ms |

Parsing stops improving at about four workers. The remaining time is mostly allocation and memory traffic, sequential declaration indexing (about 36 ms), and the directory walk (about 20 ms). The projection gains come from indexing nodes by slot instead of searching by id per link, memoizing per-file test classification, and deduplicating links by node slots instead of formatted keys. Stopping an index job now takes effect between files and declaration batches.

With an index cache from the previous session and no source changes, the background index job publishes the catalog (Explorer, Relationships, inspector) after 130–140 ms instead of 255–280 ms, measured from job start. That phase reads and hashes every file (about 13 ms), loads the 9.7 MB cache (about 18 ms), walks directories (about 20 ms), and rebuilds entries, symbol tables, and relations from the records (about 55 ms). In that build, the remaining syntax trees were parsed afterwards in the background (about 145 ms) and attached for Visual Code. The cached and uncached catalogs had identical fingerprints, including attached syntax.

### Index discovery and cache saves

The Windows indexer enumerates directories once and takes file size and modification time from the listing. It hashes every Odin source file, including dependencies. An unchanged reopen restores resolved aliases and relationships directly and writes nothing to the cache.

The first index writes a base snapshot. After an edit, Odviser rechecks dependent lookups, writes records whose indexed content changed, and atomically publishes a manifest of differences from that base. An edit that only changes the source hash updates the manifest alone. Inserting or deleting a file uses one fingerprint for the new file order. Reverting the last change clears the manifest and reclaims the superseded records. Existing version 2 snapshots serve as bases in place.

The editor publishes declarations, relationships, and procedure signatures as soon as they are ready. A first-time save can finish in the background. On cached opens, Visual Code requests the selected file and any definitions its projection needs. Whole-project syntax is loaded on request. Explorer builds declaration rows when their containing branch is expanded.

## Reproduce

Build the release and run the engine, app, UI and desktop regression tests.

```powershell
./build.ps1 -Test
```

Profile the Explorer, keeping the external source read-only:

```powershell
./build/Odviser.exe --explore tests/fixtures/dataflow --workspace build/performance/explorer-workspace --profile-frames 120 --profile-output build/performance/explorer.json
```

Add `--profile-procedure main` to measure its open body. Profiles print per-stage mean and p95 times and save JSON when `--profile-output` is supplied. Output paths must stay within Odviser. `./build.ps1 -Debug` creates `build/Odviser-debug.exe` without replacing the optimized executable.

### Memory overview

The overview and source procedure drawer share a background analysis for the current catalog and test-file selection. The editor displays progress and continues handling input. Closing the overview during loading cancels that request. Reset details are computed when opened.

Automatic project discovery stops descending into a bundled Odin toolchain identified by its compiler, runtime source and core library. Imported packages and explicitly selected library roots remain available. Opening the toolchain itself as the project indexes it normally.

```powershell
./build/Odviser.exe --explore tests/fixtures/memory_baseline --workspace build/performance/memory-workspace --profile-memory --profile-frames 120 --profile-output build/performance/memory.json
```

The `memory` object records wall time from opening the overview until its results appear, the number of frames presented during that interval, and the 95th percentile and maximum frame interval. On Windows, `process_peak_working_set_bytes` records the OS high-water mark for the whole process through the end of profiling. The other frame statistics cover the selected number of frames after the results appear and the view has warmed up.

The analyzer now creates synthetic field copies for members that can carry a reference or whose layout it cannot establish. It keeps explicit field accesses. The value graph uses paged adjacency lists and stores ordinary links in two machine words. Annotated links retain their call direction, branch, container role and source evidence. The preliminary release-order search stores compact states and predecessor indices, then reconstructs full source steps on candidate paths.

### Cold Memory overview on a large project

The median time from opening Memory overview to seeing results fell from **38.46 s to 24.64 s** on a separate Odin application. The catalog contained 870 files and 25,520 declarations, including dependencies. With tests excluded, the overview reported 1,617 allocation instances, 197 owners and 1,281 findings.

| Windows release build | Three cold opens (s) | Median cached reopen (s) | Median cold peak working set (MiB) |
| --- | --- | ---: | ---: |
| Before, `81b3731` | 38.46, 34.44, 39.44 | 1.23 | 2,063 |
| After | 27.63, 23.29, 24.64 | 1.25 | 2,064 |

The original analyzer visited 36 million graph states across 381 queries tracing stored values back to allocations. Multiple stores entered the same callee with the same value. The optimized traversal computes which allocations, nested calls, shared values and return edges are reachable inside that invocation once. Each store still establishes its own callers and consumes only the exits matching its calls. Small analyses use the direct traversal. Larger analyses use the summaries only after a bounded search covers every remaining store. An incomplete preparation falls back to direct searches with their original work budget.

The cleanup index also reuses the result of substituting a Boolean ownership condition through the same caller frames within one ownership search.

| Engine work | Before | After |
| --- | ---: | ---: |
| Build the cleanup index | 3.92 s | 3.55 s |
| Ownership analysis within that index | 1.01 s | 0.71 s |
| Group allocators | 2.30 s | 2.56 s |
| Compute allocation fates | 0.28 s | 0.28 s |
| Match owner stores to releases | 18.19 s | 6.74 s |
| Compute the complete overview after indexing | 31.03 s | 19.64 s |

Separate engine runs timed the index three times and the full overview twice per build. The table gives medians. A follow-up isolated allocator grouping on the same saved index. Across six runs per build, its median was 2.20 s before and 2.22 s after. On a smaller package with 173 allocation instances, the median for the index and overview together was 148 ms before and 146 ms after across five runs per build.

Both binaries used Odin `dev-2026-10:84bc3fc21` with `-o:speed` on a Windows AMD64 machine with an i7-8700K. The runs used the app's `--profile-memory` workload, the SDL dummy video driver and 12 post-load frames. Each cold sample started in a new workspace. Each cached sample reopened that workspace in another process. The build order alternated across pairs. Peak working set covers the whole process. To repeat, use the memory profiler command above with the same source tree in both builds and a fresh workspace for each pair of cold and warm measurements.

All 15 fixture configurations produced matching reports, including ordered evidence steps. A comparison on the same saved large-project index matched every reported row and limit, including 26,559 ownership records and 523 asynchronous lifetimes. All 197 owner records also matched byte for byte when exported in display order. The optimized app reopened the original build's cache. A regression test exercises distinct callers, nested and recursive calls, shared storage, map keys and values, and a preparation that reaches its work budget. [Regression test](../tests/cleanup_graph.odin)

Independent cold indexes of the large application agreed on all allocation fates, allocators and warnings. They sometimes selected a different caller as evidence. All 55 differing proofs, including their stop reasons, also occurred in runs of the original binary. One field's mixed-receiver flag varied in both builds before ownership analysis began.

### Reopening a saved Memory overview

Run the `--profile-memory` command above twice against the same workspace. The report's `memory.cache_hit` field identifies a restored overview. The worker stores the static outcomes, warnings and the query index together, including both traversal orders of the evidence graph. Reopening verifies the source inventory and content hashes, build configuration, test selection, and ordered catalog declaration identities. The snapshot has a format and analyzer revision and a payload checksum. The worker replaces the file atomically after a successful build.

### Switching from Memory overview to Source and Visual Code

The existing idle profiler starts sampling after warmup. Use the navigation workload to measure the switch itself and the first frame in the destination tab.

```powershell
./build/Odviser.exe --explore tests/fixtures/memory_baseline --workspace build/performance/navigation/repro --profile-memory-navigation double_release --profile-frames 24 --profile-output build/performance/navigation/double-release.json
```

The profiler waits for Memory overview, selects the first indexed allocation with a recorded outcome in the named project procedure, and replays the same tab requests as the evidence buttons and tab strip. `--profile-frames` is the number of cycles in this mode. Each cycle opens Source, returns to Memory overview, switches to the existing Source tab, and closes it. It repeats the sequence for Open procedure. The profiler checks the selected source line, the highlighted graph node, and the restored overview selection.

The report contains individual samples for the eight actions in that order, numbered zero through seven. `dispatch_ms` covers tab activation and synchronous preparation. `first_frame_cpu_ms` covers editor and rendering work before presentation. Add the two for the total measured CPU work. `to_first_present_ms` covers dispatch through the end of the first destination frame, including SDL presentation and 60 Hz frame pacing. The `work_ms` entries identify costs inside those stages. Source opening already includes source measurement and outline building.

Source previously measured both the complete line and its individually drawn spans. It now derives the horizontal extent from the advances of the spans it draws. Definition links previously rebuilt project-wide name and import tables when a source tab became active. The catalog worker now builds the shared lookups before publishing the catalog. Procedure projection uses those lookups to find visible symbols, file-local imports, and resolved calls while preserving the graph's nodes, links, and saved layout behavior.
