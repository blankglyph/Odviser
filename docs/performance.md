# Interactive performance

## Odin controls and the SDL3 renderer

The previous and current renderers ran the bundled authored demo on the same Windows machine with both builds compiled at `-o:speed`. Each run warmed up for 30 frames after indexing and sampled 120 frames. The timings measure CPU work before presentation and exclude the 60 Hz frame wait.

| Workload | Before mean (ms) | After mean (ms) | Before p95 (ms) | After p95 (ms) |
| --- | ---: | ---: | ---: | ---: |
| Drag a graph wire | 1.53 | 0.31 | 2.34 | 0.45 |

## Earlier Explorer and graph optimizations

The Windows build script previously produced an unoptimized debug executable by default. In addition, every Explorer frame recomputed declaration matches, rebuilt directory/file nodes, sorted children, and flattened the tree. Drawing procedure graphs repeatedly scanned nodes and links for socket connections and folded Store ownership. An executable launched with `build` as its working directory also treated that directory as its project, indexing generated test fixtures.

The default executable is now optimized (`-o:speed`). Explorer matches, sorted hierarchy, and visible rows are cached until their inputs change. Expansion reuses the hierarchy; filtering, refresh, and project switching invalidate it. Canvas drawing and node controls use temporary graph indexes. Launching without a project restores the last selected project from `recent-projects.json` in the OS user settings folder for Odviser, falling back to `examples/demo`. Automated runs do not replace this choice.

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

The editor publishes declarations, relationships, and procedure signatures as soon as they are ready. A first-time save can finish in the background. On cached opens, Visual Code can request individual files while the Memory overview preload loads whole-project syntax. With preloading off, whole-project syntax waits for a view that needs it. Explorer builds declaration rows when their containing branch is expanded.

## Reproduce

Build the release and run the engine, app, UI and desktop regression tests.

```powershell
./build.ps1 -Test
```

Profile the Explorer, keeping the external source read-only:

```powershell
./build/Odviser.exe --explore tests/fixtures/dataflow --profile-frames 120 --profile-output tests/fixtures/dataflow/.odviser/explorer-profile.json
```

Add `--profile-procedure main` to measure its open body. Profiles print per-stage mean and p95 times and save JSON when `--profile-output` is supplied. Use a [dedicated diagnostic destination](project-files.md#diagnostic-outputs) inside the explored project's `.odviser` folder or outside its source tree. `./build.ps1 -Debug` creates `build/Odviser-debug.exe` without replacing the optimized executable.

### Memory overview

Opening a project starts the shared allocation analysis for Memory overview and the procedure memory drawer as soon as the catalog and syntax are available. The toolbar shows the current stage and its completed and total units when available. Closing the overview lets the preload finish. Opening it later checks the sources and reuses the findings and memory map held in memory. Reset details are computed when opened.

Clear **Edit → Settings → Load Memory overview when a project opens** to load on demand. The preference applies across projects. Turning it off cancels unused memory analysis and keeps work required by open memory views.

Automatic project discovery stops descending into a bundled Odin toolchain identified by its compiler, runtime source and core library. Imported packages and explicitly selected library roots remain available. Opening the toolchain itself as the project indexes it normally.

```powershell
./build/Odviser.exe --explore tests/fixtures/memory_baseline --profile-memory --profile-frames 120 --profile-output tests/fixtures/memory_baseline/.odviser/memory-profile.json
```

The `memory` object records wall time from opening the overview until its results appear, the number of frames presented during that interval, and the 95th percentile and maximum frame interval. On Windows, `process_peak_working_set_bytes` records the OS high-water mark for the whole process through the end of profiling. The other frame statistics cover the selected number of frames after the results appear and the view has warmed up.

The analyzer now creates synthetic field copies for members that can carry a reference or whose layout it cannot establish. It keeps explicit field accesses. The value graph uses paged adjacency lists and stores ordinary links in two machine words. Annotated links retain their call direction, branch, container role and source evidence. The preliminary release-order search stores compact states and predecessor indices, then reconstructs full source steps on candidate paths.

### Opening the tab after project preload

Preloading starts Memory analysis once the source catalog and syntax are available. If you open Memory before the worker starts checking sources, that upcoming check covers your visit. If checking has already started or results are ready, first access checks again because a file the worker already read could have changed.

Verification enumerates the source inventory and compares file contents even when sizes and timestamps match. For 32 or more files it uses the indexer's bounded parallel workers for independent reads. Source notifications and settings checks still guard installation. The regression tests cover visits on both sides of verification, edits with unchanged timestamps, and equivalent outcomes and evidence across cached and fresh analyses.

### Cold analysis

**Tracing allocators** runs one reach search per allocator. Once any search reaches its limit, each later allocator also runs a second search that excludes allocations recording their own allocator. These searches only read the index, so up to three workers run them for different allocators. The analyzer applies the results in allocator order, so the outcomes and limit reports match a sequential run. Each search records visited call frames and facts in a flat table of packed pairs instead of a general-purpose map.

Large searches track which values and container roles have already been reached outside a particular call. Such a path can take every return available to a specific caller. Skipping the narrower copies avoids repeating the same field traversal for thousands of callers. Searches within a reset window and shared preparation across independent stores keep their separate frames.

Repeated searches for the origins of stored values share a compact graph of reachable states. Each store starts from its own seeds and follows the returns that match its calls. Small batches use direct traversal. If preparation exceeds its budget, the analyzer looks for a shared field or global with many incoming edges. It traces the origins of that value once and follows matching calls forward to identify stores that can reuse the result. Each store still checks its remaining paths independently. An incomplete shared search is discarded.

Mixed allocation outcomes first check nearby named results with a short forward search. Unanswered queries fall back to the full search. Up to three workers compute allocator lifetime evidence using the same budget as the inspector. The overview applies their results after all readers finish.

For large batches, up to three workers check release and use order for different allocations. Each allocation keeps its own search budget. The analyzer merges the warnings and evidence in allocation order. The checked-in regressions cover multiple callers, recursion, shared storage, map keys and values, and searches that reach their limits. [Cleanup graph tests](../tests/cleanup_graph.odin) · [Release order tests](../tests/memory_order.odin)

### Reopening a saved Memory overview

Run the `--profile-memory` command above twice against the same workspace. The report's `memory.cache_hit` field identifies a restored overview. The worker stores the static outcomes, warnings and the query index together, including both traversal orders of the evidence graph. Reopening verifies the source inventory and content hashes, build configuration, test selection, and ordered catalog declaration identities. The snapshot has a format and analyzer revision and a payload checksum. The worker replaces the file atomically after a successful build.

### Switching from Memory overview to Source and Visual Code

The existing idle profiler starts sampling after warmup. Use the navigation workload to measure the switch itself and the first frame in the destination tab.

```powershell
./build/Odviser.exe --explore tests/fixtures/memory_baseline --profile-memory-navigation double_release --profile-frames 24 --profile-output tests/fixtures/memory_baseline/.odviser/double-release-profile.json
```

The profiler waits for Memory overview, selects the first indexed allocation with a recorded outcome in the named project procedure, and replays the same tab requests as the evidence buttons and tab strip. `--profile-frames` is the number of cycles in this mode. Each cycle opens Source, returns to Memory overview, switches to the existing Source tab, and closes it. It repeats the sequence for Open procedure. The profiler checks the selected source line, the highlighted graph node, and the restored overview selection.

The report contains individual samples for the eight actions in that order, numbered zero through seven. `dispatch_ms` covers tab activation and synchronous preparation. `first_frame_cpu_ms` covers editor and rendering work before presentation. Add the two for the total measured CPU work. `to_first_present_ms` covers dispatch through the end of the first destination frame, including SDL presentation and 60 Hz frame pacing. The `work_ms` entries identify costs inside those stages. Source opening already includes source measurement and outline building.

Source previously measured both the complete line and its individually drawn spans. It now derives the horizontal extent from the advances of the spans it draws. Definition links previously rebuilt project-wide name and import tables when a source tab became active. The catalog worker now builds the shared lookups before publishing the catalog. Procedure projection uses those lookups to find visible symbols, file-local imports, and resolved calls while preserving the graph's nodes, links, and saved layout behavior.
