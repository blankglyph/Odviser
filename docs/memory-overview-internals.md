# How the Memory overview is generated

This document follows the code that produces the **Memory overview** tab, from the click on the toolbar button to the numbers, rows and warnings on screen. It names the files, procedures and data structures involved and explains the algorithms in the order they run. You can read it top to bottom, or jump to the [file index](#file-index) at the end.

For how to *use* the overview, see [Using the Memory overview](procedure-graphs.md#see-where-a-projects-memory-lives). For verified cases and known limits, see [Memory overview verification](memory-verification.md).

Line numbers are links into the source as of this writing. If a link has drifted, search the file for the procedure name instead.

---

## Contents

1. [The pipeline at a glance](#1-the-pipeline-at-a-glance)
2. [Opening the tab and starting the background job](#2-opening-the-tab-and-starting-the-background-job)
3. [Stage 1: the cleanup index (`build_cleanup_index`)](#3-stage-1-the-cleanup-index)
4. [The search engine: facts, layers and `cleanup_flow`](#4-the-search-engine-facts-layers-and-cleanup_flow)
5. [Stage 2: the overview (`memory_overview`), step by step](#5-stage-2-the-overview-step-by-step)
6. [The `Memory_Overview` data model](#6-the-memory_overview-data-model)
7. [Stage 3: the Map model (`build_memory_map`)](#7-stage-3-the-map-model)
8. [Stage 4: from results to rows on screen](#8-stage-4-from-results-to-rows-on-screen)
9. [A worked example](#9-a-worked-example)
10. [Limits and "partial" results](#10-limits-and-partial-results)
11. [File index](#file-index)

---

## 1. The pipeline at a glance

The overview is a static analysis of the indexed Odin project. It runs on a background thread, in four stages.

```mermaid
flowchart TD
    Click["Toolbar / View menu: Memory overview"] --> Tab["Editor tab with map_kind = .MemoryOverview"]
    Preload["service_memory_preload (every frame)"] --> Prepare
    Tab --> UI["cleanup_review_ui (every frame)"] --> Prepare["prepare_cleanup_review"]
    Prepare -->|starts thread| Worker["cleanup_review_worker"]
    Worker --> Cache{"Verified cache hit?"}
    Cache -->|yes| Map
    Cache -->|no| Index["Stage 1: build_cleanup_index<br/>Catalog AST → Cleanup_Index"]
    Index -->|when verified| Sites["Allocation sites and Source navigation"]
    Index --> Overview["Stage 2: memory_overview<br/>Cleanup_Index → Memory_Overview"]
    Overview --> Map["Stage 3: build_memory_map<br/>Memory_Overview → Memory_Map"]
    Map --> Save["Verify sources and save on a writable miss"]
    Save --> Publish["prepare_cleanup_review publishes<br/>index, overview, map into Cleanup_Review_View"]
    Publish --> Draw["Stage 4: panels draw rows, counts, details"]
```

| Stage | Input | Output | Main procedure | File |
| --- | --- | --- | --- | --- |
| 1. Index | `Catalog` (parsed project: declarations, ASTs, call relations) | `Cleanup_Index`: every allocation, release, store, read and reset site, plus a value‑flow graph | `build_cleanup_index` | [src/engine/cleanup_review.odin](../src/engine/cleanup_review.odin#L2834) |
| 2. Overview | `Cleanup_Index`, `Catalog` | `Memory_Overview`: allocators, owners, per‑allocation outcomes, procedures, warnings | `memory_overview` | [src/engine/memory_overview.odin](../src/engine/memory_overview.odin#L394) |
| 3. Map | `Cleanup_Index`, `Memory_Overview` | `Memory_Map`: the counts and cards on the **Map** page | `build_memory_map` | [src/app/memory_map.odin](../src/app/memory_map.odin#L112) |
| 4. Present | everything above | rows, section counts, detail groups, inspector | `cleanup_review_ui` and friends | [src/app/cleanup_review.odin](../src/app/cleanup_review.odin#L1150) |

Stages 1 to 3 run in the engine package (`src/engine`) except the map, which lives in the app (`src/app`) but still runs on the worker thread. Stage 4 runs on the UI thread every frame.

---

## 2. Opening the tab and starting the background job

### 2.1 Entry points

There are three ways to request the tab. All of them set `a.tabs.request={kind=.MemoryOverview}`:

| Where | Code |
| --- | --- |
| Toolbar button **Memory overview** | [src/app/menu_bar.odin:226](../src/app/menu_bar.odin#L226) runs `main_menu_run(a,.MemoryOverview)` |
| **View → Memory overview** menu item | [src/app/menu_bar.odin:119](../src/app/menu_bar.odin#L119) |
| **Memory overview** button shown when the project root is selected in the Explorer | [src/app/ui.odin:293](../src/app/ui.odin#L293) |

The button is enabled by `memory_overview_available` ([src/app/cleanup_review.odin:128](../src/app/cleanup_review.odin#L128)): a catalog is loaded, or the first index job is still running.

The request is handled in [src/app/editor_tabs.odin:468](../src/app/editor_tabs.odin#L468). It reuses an existing Memory overview tab if there is one, otherwise it creates a tab with `map_kind=.MemoryOverview`, opens it on the **Map** page and sets the status line.

### 2.2 The frame loop

Two calls in the main frame procedure in [src/app/ui.odin](../src/app/ui.odin) drive the overview:

* `service_memory_preload(a)` ([ui.odin:1165](../src/app/ui.odin#L1165), defined in [background_memory.odin:47](../src/app/background_memory.odin#L47)) runs every frame. Unless the user cleared **Edit → Settings → Load Memory overview when a project opens**, it calls `prepare_cleanup_review(a,preload=true)`. That is why the analysis usually starts as soon as a project opens. The setting is stored as `on`/`off` in `memory-preload.txt` by `set_memory_preload`.
* `cleanup_review_ui(a,w,h)` ([ui.odin:1199](../src/app/ui.odin#L1199), defined in [cleanup_review.odin:1150](../src/app/cleanup_review.odin#L1150)) runs while the Memory overview tab is active. It also calls `prepare_cleanup_review(a)` first, then draws.

### 2.3 `prepare_cleanup_review`: start, poll, publish

[src/app/cleanup_review.odin:194](../src/app/cleanup_review.odin#L194). It is called every frame and moves the job through these states:

1. **Wait for syntax.** `request_project_syntax(a)` must succeed: the catalog needs procedure bodies (ASTs).
2. **Keep or discard existing results.** Results are kept if `v.ready` and the catalog and the *include tests* flag have not changed. A running job for a different catalog is asked to stop (`job.stop=true`).
3. **Start a job.** It allocates a `Cleanup_Review_Build` ([cleanup_review.odin:65](../src/app/cleanup_review.odin#L65)), points `job.arena` at `v.index_arena` (all results are allocated there), fills in the cache path from `editor_memory_cache_path(a)` and starts a thread named "Memory overview" running `cleanup_review_worker`.
4. **Poll.** While `thread.is_done(job.worker)` is false, it returns. The progress bar reads `job.progress` (see [2.5](#25-progress-stages)).
5. **Validate.** When the worker finishes, it checks that sources did not change during the analysis (`job.stale`, `guard_changed`). If they did, it re-indexes (`refresh_index`) or starts a verification thread (`verify_cleanup_sources`).
6. **Publish.** It copies `job.index`, `job.overview` and `job.map_model` into the `Cleanup_Review_View` (`a.cleanup_review`), sets `v.ready=true`, and calls `memory_section_counts(v)` to compute the tab-strip counts.

`Cleanup_Review_View` ([cleanup_review.odin:15](../src/app/cleanup_review.odin#L15)) is the UI's single home for everything the overview shows: `index`, `overview`, `map_model`, the current `page` and `overview_section`, list state, selection, scope, and evidence caches.

### 2.4 `cleanup_review_worker`: the background thread

[Background worker](../src/app/cleanup_review.odin#L112) and [early site checks](../src/app/memory_sites.odin).

```text
context.allocator = job.arena                      // all results live in v.index_arena
key = memory_cache_key(catalog, tests)
if load_memory_cache(...) or memory_prepare_increment(...): cache_hit = true
else:
    index    = build_cleanup_index(..., increment=increment)          // Stage 1
    if offer_sites: publish_memory_sites(job)     // verifies sources first
    if stale or stopping: return
    overview = memory_overview(&index, catalog, progress)             // Stage 2
map_model = build_memory_map(&index, &overview)                       // Stage 3
if verify_sources: verify_cleanup_sources()        // sets job.stale if files changed
if writable && !cache_hit && !stale && !stopping: save_memory_cache(...)
```

**Persistent Memory cache**

* [The key and wire format](../src/engine/memory_cache.odin) bind a generation to the compiler, settings, root, platform, scope, dependencies, source contents and ordered declaration identities. Bump `MEMORY_CACHE_REVISION` for wire or analyzer changes.
* [Publication and restore](../src/engine/memory_partitions.odin) use `memory.bin` or `memory-tests.bin` as a manifest. The sibling `.bin.parts` directory stores bounded index, forward graph, backward graph and overview records. Each graph group covers up to 128 pages. The writer publishes the manifest last and then reclaims superseded records.
* On a miss the worker reconstructs the graph, reusing supported inputs only after dependency validation. It recomputes unsupported or damaged data. A complete hit restores the index and overview and rebuilds the map. Read-only projects skip writes.

Every long loop in stages 1 and 2 checks `cleanup_stopping(idx)` (which reads the `stop` flag) so a superseded job can exit early.

### 2.5 Progress stages

`Memory_Progress` ([src/engine/memory_progress.odin](../src/engine/memory_progress.odin)) is a mutex-protected `{stage, completed, total}` snapshot. The worker calls `memory_progress_begin` at each stage and `memory_progress_advance` per unit of work. `memory_progress_label` ([src/app/memory_progress.odin:8](../src/app/memory_progress.odin#L8)) maps stages to the text you see while it loads:

| `Memory_Stage` | Label | Set in |
| --- | --- | --- |
| `Checking` | Checking project sources… | `verify_cleanup_sources` |
| `Loading` | Loading the saved Memory overview… | worker, before `load_memory_cache` |
| `Indexing` | Preparing the memory index… | `build_cleanup_index` start |
| `Procedures` | Indexing memory operations by procedure… | per procedure body walk |
| `Linking` | Linking calls and storage… | after all bodies are walked |
| `Preparing_Analysis` | Preparing allocation analysis… | `memory_overview` start |
| `Allocators` | Tracing allocators… | allocator reach searches (2 units per group) |
| `Resolving_Releases` | Resolving releases… | release effects |
| `Allocations` | Analyzing allocation lifetimes… | one unit per allocation |
| `Hazards` | Checking ownership and lifetime hazards… | owners and hazard passes |
| `Summarizing` | Preparing Memory overview results… | procedure summaries |
| `Saving` | Saving the Memory overview… | `save_memory_cache` |
| `Preparing_Map` | Preparing the memory map… | `build_memory_map` |

While `v.ready` is false, `memory_overview_progress` can offer verified allocation locations for the current project, settings and source generation. Warnings and lifetimes stay pending until the complete view replaces the list. Without a current verified list, only progress is available.

---

## 3. Stage 1: the cleanup index

`build_cleanup_index(c:^Catalog, include_tests, …) -> Cleanup_Index` ([src/engine/cleanup_review.odin:2834](../src/engine/cleanup_review.odin#L2834)) walks the AST of every active project procedure and records **memory operations** as sites and **data flow** as a graph. Everything later is computed from this index; the overview never re-reads source.

### 3.1 Core vocabulary

| Concept | Type / field | Meaning |
| --- | --- | --- |
| **Value id** | `int`, minted by `cleanup_id` ([L367](../src/engine/cleanup_review.odin#L367)) | A node in the flow graph: a local binding version, a parameter, a result, a field slot, an allocator object. `idx.next` is the highest id. |
| **Named value** | `cleanup_named(idx,key)` | A value shared across procedures: globals, fields, `context.temp_allocator`, `base:runtime.heap_allocator`. Marked in `idx.shared`. |
| **Site** | `Cleanup_Site` ([L14](../src/engine/cleanup_review.odin#L14)) | Where an operation happens: catalog `entry` (procedure index), `source` location, `text`, display `label`, `order` (sequence number within the procedure), branch `path`, `guard` (the condition under which it runs), `deferred`. |
| **Path** | `idx.paths[]` of `Cleanup_Path` | A branch arm tree. `cleanup_compatible(a,b)` says two sites can run on the same execution; `cleanup_dominates` says one arm contains another. |
| **Guard / predicate** | `Cleanup_Predicate`, stored in `idx.conditions` | A boolean formula over branch decisions. `GUARD_TRUE`, `GUARD_FALSE`, `GUARD_UNKNOWN`; combined with `cleanup_and`, `cleanup_or`, negation `-g`. |

### 3.2 What gets recorded

The procedure body walk is `cleanup_statement` → `cleanup_expr` → `cleanup_call` ([L1499](../src/engine/cleanup_review.odin#L1499)). Calls are classified by fully-qualified name with small lookup procedures:

| Recorded as | Index array | Element type | Recognized by (examples) |
| --- | --- | --- | --- |
| **Allocation** | `idx.allocations` | `Cleanup_Allocation{site, arena, value, owns_allocator, grows_existing}` ([L107](../src/engine/cleanup_review.odin#L107)) | `cleanup_named_alloc` ([L1358](../src/engine/cleanup_review.odin#L1358)): `make`, `new`, `new_clone`, `strings.clone/concatenate/join/repeat`, `fmt.aprintf…`, `slice.clone`; temp: `fmt.tprintf…`. `cleanup_growth` ([L1349](../src/engine/cleanup_review.odin#L1349)): `append`, `resize`, `reserve`, `inject_at`… on a zero container. Library and foreign contracts (`memory_boundaries.odin`, `allocator_interfaces.odin`). |
| **Release** | `idx.releases` | `Cleanup_Release{site, value, slot, allocator, through, guard, evidence, …}` ([L113](../src/engine/cleanup_review.odin#L113)) | `cleanup_release_call` ([L1366](../src/engine/cleanup_review.odin#L1366)): `free`, `delete`, `mem.free*`, `delete_*`, `strings.builder_destroy`. Also *summary releases*: a call to a project procedure that frees its parameter (`through` = callee + 1), built in `cleanup_release_summaries`. |
| **Reset** | `idx.resets` | `Cleanup_Reset{site, arena, scoped, since, …}` ([L53](../src/engine/cleanup_review.odin#L53)) | `cleanup_reset_call` ([L1328](../src/engine/cleanup_review.odin#L1328)): `free_all`, `arena_free_all`, `dynamic_arena_reset/destroy`, `virtual.arena_destroy`… Scoped resets from `cleanup_temp_call` ([L1339](../src/engine/cleanup_review.odin#L1339)): `arena_temp_begin/end`, `DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD`. |
| **Allocator object** | `idx.arena_values`, `idx.arena_sites`, `idx.individual_free` | value id → site / free mode | `cleanup_factory` ([L1318](../src/engine/cleanup_review.odin#L1318)): `mem.arena_allocator`, `dynamic_arena_allocator`, `scratch_allocator`, `stack_allocator`, `buddy_allocator`, `virtual.arena_allocator`, `runtime.default_temp_allocator`… |
| **Store** | `idx.stores` | `Cleanup_Access{site, value, slot, …}` ([L124](../src/engine/cleanup_review.odin#L124)) | Assignment into a *persistent* slot: a global, or a field reached through a pointer/receiver. (`cleanup_assign`, `cleanup_store_element`.) |
| **Read** | `idx.reads` | `Cleanup_Access{…, unknown, kind}` | Uses of a value. `unknown=true` when the value is passed to code whose effect is not known (an escape). `kind` is `Value`, `Descriptor` or `Backing`. |
| **Result** | `idx.results` | value id → procedure entry | One value per declared result of each procedure. |
| **Allocator parameter** | `idx.allocator_parameters` | value id → site, default text | Parameters of type `runtime.Allocator`. |
| **Call site** | `idx.call_sites`, `idx.call_targets`, `idx.entry_calls` | call id → site / targets | Every resolved call. Indirect calls go to `idx.indirect`. |
| **Allocator interface** | `idx.interfaces` | value id → `^Allocator_Interface` | Custom `Allocator` procedures, tracking allocators, wrappers ([allocator_interfaces.odin](../src/engine/allocator_interfaces.odin)). |
| **Library/foreign boundary** | `idx.boundaries`, `idx.boundary_domains` | | External APIs that acquire or take ownership of memory ([memory_boundaries.odin](../src/engine/memory_boundaries.odin)). |

Each procedure gets synthetic values for its parameters, results, its incoming `context.allocator` (`ambient`) and `context.temp_allocator` (`temp`): see `Cleanup_Proc` and the loop around [L2952](../src/engine/cleanup_review.odin#L2952). An allocation with no explicit `allocator=` argument uses the procedure's `ambient` (or `temp` for `tprintf`) as its `arena`.

### 3.3 The value-flow graph

Every time a value moves (assignment, argument, return, field write, container insertion) the walker calls `cleanup_link(idx,from,to,call,path,kind,evidence)` ([L384](../src/engine/cleanup_review.odin#L384)). It inserts an arc into **two** adjacency maps: `idx.forward` (from → to) and `idx.backward` (to → from, with the call sign flipped).

`Cleanup_Edge{to, call, path, kind, evidence}` ([L130](../src/engine/cleanup_review.odin#L130)):

* `call == 0`: an ordinary edge inside one procedure.
* `call > 0`: entering a callee at call site `call` (actual argument → formal parameter).
* `call < 0`: returning from a callee to call site `-call` (result → receiving variable, or out-parameter write → caller argument).
* `kind` (`Cleanup_Edge_Kind`, [L129](../src/engine/cleanup_review.odin#L129)): `Flow` (plain copy), `Contains` / `Contains_Key` (put into a container as an element / key), `Extract` / `Extract_Key` (read an element / key out), `Record_Member`, `Backing` and `Contents` (slice or pointer to its backing storage).

### 3.4 Linking

After all bodies are walked (stage `Linking`, [L3130](../src/engine/cleanup_review.odin#L3130) onward), cross-procedure facts are resolved. The ones the overview depends on most:

| Procedure | What it adds |
| --- | --- |
| [`cleanup_solve_fields`](../src/engine/cleanup_review.odin) and field version scheduling | A points-to fixpoint that links each field access `x.f` to the slot of every object `x` may refer to, falling back to a type-level slot `T.f` for unknown receivers. Bounded by `CLEANUP_POINTS_LIMIT`; hitting it sets `idx.points_limited`. |
| `allocator_resolve_interfaces` | Resolves custom allocator procedures and what they dispatch to. |
| `cleanup_filter_resets` ([L3209](../src/engine/cleanup_review.odin#L3209)) | Drops `free_all(x)` sites that no arena can actually reach; sorts resets by file and offset. Sets `idx.reset_flow_limited` if its search hit the limit. |
| `cleanup_index_retirements` ([L3167](../src/engine/cleanup_review.odin#L3167)) | `idx.retirements[entry]`: the resets in each procedure, plus full resets projected onto the caller when a callee resets an allocator it was passed. |
| `cleanup_release_summaries`, `cleanup_released_results` | Release summaries through calls, and `idx.return_sources` for `free(f())`. |
| `ownership_finish`, `handoff_build`, `memory_type_release_index` | Field ownership rows, channel handoffs, and the type-level index (`idx.type_memory`) behind the **Types** section. |

---

## 4. The search engine: facts, layers and `cleanup_flow`

Almost every number in the overview is the answer to a reachability question over the value-flow graph: "Which allocations does this allocator produce?", "Which allocations can reach this release?", "Can this allocation reach a global?". They all go through one procedure.

### 4.1 Facts and layers

A search does not track bare values but **facts**: a value paired with a *layer* that says what role the memory plays in that value ([src/engine/cleanup_findings.odin:78](../src/engine/cleanup_findings.odin#L78)).

```odin
CLEANUP_VALUE_LAYERS :: 8
CLEANUP_LAYERS       :: 2*CLEANUP_VALUE_LAYERS          // 16
cleanup_fact(value, layer) = value*CLEANUP_LAYERS + layer
```

* **Layer 0**: the value *is an allocator*.
* **Layer 1**: the value *is the allocated memory* itself. Only layer 1 can be freed.
* **Layers 2..7**: the memory sits *inside* a container, as an element (even layers) or a map key (odd), with up to two levels of nesting remembered.
* **Layers 8..15**: the same roles, for allocator references stored in containers.

`cleanup_layers_after(kind,layer,backward)` ([L92](../src/engine/cleanup_findings.odin#L92)) moves a fact across an edge: `Flow` keeps the layer, `Contains` goes one level deeper, `Extract` one level shallower, and following an edge backward undoes it. An allocator search seeds `cleanup_fact(allocator,0)`. When it reaches an allocator value at layer 0, `options.allocates[allocator]` lets it jump to `cleanup_fact(allocation_value,1)`. That jump is how "allocator → its allocations → where their memory goes" becomes one search.

`cleanup_reached(r,value)` asks "reached as memory at any layer 1..7"; `cleanup_reached_at(r,value,layer)` asks for one layer.

### 4.2 `cleanup_flow`: matched call/return reachability

`cleanup_flow(s, edges, seeds, options, work_limit) -> Cleanup_Reached` ([L193](../src/engine/cleanup_findings.odin#L193)) is a worklist search in the style of Reps, Horwitz and Sagiv (the comment above it says so). The key idea is that a value returned from a callee only flows back to the call site that passed the input in.

* A **path edge** is a pair `(entry, fact)`: "`fact` is reachable within one invocation that began at `entry`". `entry` is itself a fact (the callee's entry fact).
* **Entry 0** is the *open context*: a seed, or shared storage (globals/fields, which outlive any invocation). From entry 0 a return can reach *any* caller.
* On a **call edge** (`call > 0`), the search records the caller in `f.callers[target]` and starts the callee from `target`. If that callee has already been explored from that entry, its recorded exits (`f.returns`) are reused as a **summary**.
* On a **return edge** (`call < 0`) from a non-zero entry, the exit is recorded in `f.returns[entry]` and propagated only to callers waiting at that same call site.
* Reaching a **shared value** from inside an invocation re-seeds it at entry 0.

The result `Cleanup_Reached` maps each fact to a bit set: `Reached`, and `Unmatched` when it was reached from entry 0 (outside any entered call).

**Options that shape a search** (`Cleanup_Flow_Options`, [L22](../src/engine/cleanup_findings.odin#L22)):

| Option | Effect |
| --- | --- |
| `backward` | Run over `idx.backward`, undoing containment. Used for "which allocations reach X". |
| `allocates` | allocator value → values it allocates (the layer 0 → 1 jump). |
| `relevant` | A precomputed graph slice. The search skips values outside it. |
| `observations` | Only record `reached` for values the caller will look at. |
| `roles` | Per-value bit mask of possible layers (`memory_allocation_roles`). Prunes impossible nesting in backward searches. |
| `origins` | Instead of a reached set, collect `Cleanup_Origins`: for each allocation fact reached, the **frames** (caller entries) in which it was reached and the **parent** graph of those frames. |
| `definite_receivers` | Skip field versions that only *may* refer to a receiver. |
| `reset`, `retired_calls`, `window`, `path` | Used by reset and evidence queries (not by the overview's main passes). |

**Origins and frames.** `Cleanup_Origins{frames, parents, limited}` ([L40](../src/engine/cleanup_findings.odin#L40)) is the compact output of a backward search. `frames[allocation]` lists the caller frames from which that allocation can reach the seed. Frame 0 means "from any caller". `parents[frame]` lists `{entry, call}` pairs identifying which caller entered this frame through which call. `cleanup_collect_origins` builds it from the work queue. [Section 5.8](#memory_trace_outcomes-walking-up-the-call-stack) walks these frames up the call stack.

**Safety limit.** `CLEANUP_FLOW_LIMIT :: 8_000_000` path edges. Reaching it sets `s.limited=true`; the overview then reports partial results (see [section 10](#10-limits-and-partial-results)).

### 4.3 Helpers built on `cleanup_flow`

| Procedure | File | What it does |
| --- | --- | --- |
| `memory_graph_slice(edges,seeds,highest)` | [memory_overview.odin:188](../src/engine/memory_overview.odin#L188) | Plain BFS, ignoring call matching. Marks every value that can lie on a path to the seeds. Cheap; used as `relevant` to prune the expensive matched search. |
| `memory_allocation_roles(idx,roots)` | [memory_overview.odin:208](../src/engine/memory_overview.odin#L208) | Forward BFS from allocation values. Records which layers (roles) each value can hold memory in. Used as `roles`. |
| `memory_value_seeds(&seeds,value)` | [memory_overview.odin:179](../src/engine/memory_overview.odin#L179) | Seeds a value at layers 1..7 (all memory roles). |
| `memory_origins(s,seeds,facts,…)` | [memory_fates.odin:82](../src/engine/memory_fates.odin#L82) | Runs one backward origins search and returns `Cleanup_Origins` keyed by allocation index (`facts` maps `cleanup_fact(alloc.value,1)` → allocation index). With `allocator_inputs` it runs forward instead, keyed by allocator value. |
| `memory_release_origins(s,effects,facts,roles)` | [memory_fates.odin:91](../src/engine/memory_fates.odin#L91) | Two origins searches: **definite** (allocations an effective, unconditional release frees on every path) and **possible** (conditional or possibly-effective releases). Expands `return_sources`, resize results, container sources and loop choices first. |
| `memory_run_searches(inputs,tasks,…)` | [memory_parallel_searches.odin:57](../src/engine/memory_parallel_searches.odin#L57) | Runs independent searches on up to `memory_search_worker_count()` threads (cores − 1, clamped to 1..3). Results are applied in task order, so output is identical to a serial run. Query kinds: `Reach`, `Strict`, `Values`, `Store`. |

---

## 5. Stage 2: the overview, step by step

`memory_overview(idx, c, order_budget, progress) -> Memory_Overview` ([src/engine/memory_overview.odin:394](../src/engine/memory_overview.odin#L394)). It is one long procedure. This section follows it in order. Steps A to M below map to line ranges.

```mermaid
flowchart TD
    A["A. Setup"] --> B["B. Build allocator groups"]
    B --> C["C. Allocation facts and graph slices"]
    C --> D["D. Allocator reach searches (parallel)"]
    D --> E["E. Keep, sort and link allocators"]
    E --> F["F. Release effects and release origins"]
    F --> G["G. Store / escape / discard origins"]
    G --> H["H. Per-allocation outcomes and fates"]
    H --> I["I. Owners"]
    I --> J["J. Same-procedure use-after-free / double free"]
    J --> K["K. Ordered, async and borrow hazards"]
    K --> L["L. Procedure summaries and Context_Result"]
    L --> M["M. Sort warnings, count sites, set limited"]
```

### 5.1 A. Setup ([L395–L407](../src/engine/memory_overview.odin#L395))

* Results are allocated with the caller's allocator (`out`, which is `v.index_arena`). Temporary data goes into a `scratch` dynamic arena that is destroyed at return.
* `o.allocations` is created **parallel to `idx.allocations`**: `o.allocations[i]` describes `idx.allocations[i]`.
* `names` inverts `idx.names` (value id → qualified key) for labels.
* `s:=Cleanup_Search{index=idx, first_state=…}` is the shared search state.

### 5.2 B. Allocator groups ([L409–L528](../src/engine/memory_overview.odin#L409))

A **group** (`Memory_Release_Group`, [cleanup_free.odin:15](../src/engine/cleanup_free.odin#L15)) is a candidate row in the **Allocators** section. Each has a `Memory_Allocator` (kind, label, identity value), a list of **seeds** (layer‑0 facts for the allocator value), and a **free mode** (`Cleanup_Free_Mode`: `Bulk_Only`, `Individual`, `Order_Dependent`, `Unspecified`) that says whether an individual `free` can retire memory from it.

Groups are created in this order:

| # | Kind | Label | Seeded from | Free mode |
| --- | --- | --- | --- | --- |
| 1 | `Temp` | `context.temp_allocator` | `idx.temp_allocator` | (temp) |
| 2 | `Temp` | `"<x> temp (started by P, line N)"` | each `idx.thread_temps` entry (a thread's own temp arena) | (temp) |
| 3 | `Arena` | the field name (`memory_slot_label`) or constructor expression | each `idx.arena_values` id that is **not derived** from another arena (a backward `cleanup_flow` per arena checks this, so an arena passed to helpers stays one row) | `idx.individual_free[id]`, from `cleanup_free_mode(factory)`: buddy / rollback / small-stack → `Individual`; stack / scratch → `Order_Dependent`; others → `Bulk_Only` |
| 4 | `External` | the boundary domain label (for example "SQLite statements") | `idx.boundary_domains` | `Individual` |
| 5 | `Context` | `context.allocator` | `idx.heap_allocator`, plus every procedure `ambient` with no incoming edge (procedures nobody in the project calls) | `Individual` |
| 6 | `Caller`/`Context`/`Temp`/`Arena` | `"<kind> · P.site"` | each custom allocator in `idx.interfaces`; the kind follows its storage | from the interface's `.Free` capability |
| 7 | `Caller` | `Caller’s context.allocator (heap by default)` | only if an interface references `idx.external_backing_context` | `Unspecified` |
| 8 | `Caller` | `Caller-supplied allocator · P.param [· defaults to …]` | each `idx.allocator_parameters` value whose procedure has **no indexed caller** and that reaches a site | `Unspecified` |

### 5.3 C. Allocation facts and graph slices ([L483–L529](../src/engine/memory_overview.odin#L483))

For every allocation `i`:

* `allocator_facts[cleanup_fact(alloc.arena,0)] = alloc.arena` and `allocation_facts[cleanup_fact(alloc.value,1)] = i`. These map search facts back to allocators and allocation indices.
* `allocates[arena]` gets `alloc.value` (and `strict_allocates[arena]` too, unless the allocation is a container that records its own allocator, `owns_allocator`).

Then four slices are precomputed with `memory_graph_slice` over `idx.backward`:

| Slice | Seeds | Used to |
| --- | --- | --- |
| `to_site` | every observed value: allocation arenas, interface backings, reset arenas, store values, release values and allocators, results | prune allocator searches to values that can matter |
| `to_result` | procedure results | find memory leaving through a result |
| `to_release` | release values | decide whether a strict search is needed |
| `strict_relevant` | release values + arenas of allocations that reach a release | prune strict searches |

`callers := memory_callers(idx)` ([memory_fates.odin:163](../src/engine/memory_fates.odin#L163)) maps each procedure entry to the sorted call sites that target it. `from_allocation := memory_allocation_roles(idx, origins)` gives the roles mask for backward searches.

### 5.4 D. Allocator reach searches ([L530–L606](../src/engine/memory_overview.odin#L530))

One `Reach` task per group runs through `memory_run_searches`. Each `Reach` task does two searches ([memory_parallel_searches.odin](../src/engine/memory_parallel_searches.odin#L94)):

1. `memory_origins(... allocator_inputs=to_site)`: a forward origins search keyed by allocator value. Result `g.origins`: for each allocator value this group reaches, the caller frames in which it does. This is what lets "helper(arenaA)" and "helper(arenaB)" stay apart later.
2. `cleanup_flow(idx.forward, seeds, {allocates, relevant=to_site, observations})`: the group's **reach set**: everything its allocator, its allocations and their memory reach.

Results are then applied **in group order**. For each group `g` and its reach set:

* **Allocations**: every allocation whose `arena` is reached at layer 0. If the project uses dispatchers (`idx.target_selection`) the allocation is double-checked with `memory_trace_outcomes(…, require_allocator=true)` and excluded (`g.excluded[i]`) if no call path really supplies this allocator. Kept allocations are appended to `g.allocator.allocations` and `o.allocations[i].allocators += {kind}`.
* **Resets**: every reset whose arena is reached at layer 0 (temp-only resets only for temp groups), or whose interface storage matches.
* **Stores**: every store whose value is reached as memory (`cleanup_reached`).
* **Releases**: every release whose value is reached at **layer 1** goes to `g.allocator.releases` (this release frees memory from this allocator). If the release's *allocator argument* is reached at layer 0, `g.uses[i]=true` (this release passes this allocator).
* **Strict releases**: `g.strict[i]` is set for releases reached when allocations that record their own allocator are left out. A `Strict` search runs only when it would differ (`strict_differs`).
* **Context values**: for the plain `context.allocator` group, a forward search from its own allocations (`relevant=to_result`) gives `context_values`, used in step L to find procedures that return context memory.

If any search hit the work limit (`s.limited`), the remaining strict/values searches are deferred and run together afterwards (`deferred`, then a second `memory_run_searches`).

### 5.5 E. Keep, sort and link allocators ([L608–L653](../src/engine/memory_overview.odin#L608))

* A group becomes an entry in **`o.allocators`** only if it has allocations or resets, is referenced as backing by an interface, or is itself an interface. Empty groups are dropped.
* `caps` (operation capabilities: `Alloc`, `Free`, `Free_All`, `Resize`, …) come from `allocator_native_caps` or the interface.
* Arenas with a site get a `qualified_label`: `"name · pkg.proc (file:line:col)"`.
* **Sort order**: by kind (`Temp, Arena, Context, Caller, External`), then label, then source offset. Each group records its final `g.index`.
* Interfaces are linked to their `backing_allocator` and `internals_allocator` indices (shown as "Backing allocator · …" in the details).
* **Other origins.** An allocation reachable from more than one group (`memberships[i] > 1`, for example a helper called with both the heap and an arena) needs the nearest caller that distinguishes them. For such groups, `g.other_origins` is an origins search from *all other groups' seeds*. Step H uses it so the outcome is reported at that distinguishing call, not at `main`.

### 5.6 F. Release effects ([L654–L694](../src/engine/memory_overview.odin#L654))

Not every `free` really frees. `memory_release_effects(idx, groups, &o)` ([cleanup_free.odin:34](../src/engine/cleanup_free.odin#L34)) decides an effect per release (`Memory_Release_Effect`):

| Effect | Meaning |
| --- | --- |
| `Effective` | The free retires the memory. |
| `Possible` | It may, depending on the allocator, allocation order, an unbound allocator parameter, or a condition. |
| `Rejected` | The allocator ignores individual frees (`Bulk_Only`), or the release is on an impossible path. |
| `Mismatch` | The memory came from one allocator but the free passes a different one. |

The algorithm: for each release, collect the free modes of the groups whose memory reaches it (`origins`), the modes of groups whose allocator it *passes* (`used`), and the modes where both agree or no allocator is needed (`accepted`). Then:

```text
if guard is FALSE                                   -> Rejected
if no accepted mode but both origins and used exist -> Mismatch
if Unspecified in origins or used                   -> Possible
else if no information                               -> Possible
else if modes == {Bulk_Only}                         -> Rejected
else if Order_Dependent or Bulk_Only in modes,
        or a strict/extra-allocator ambiguity        -> Possible
else                                                 -> Effective
```

`allocator_release_route` ([allocator_interfaces.odin:601](../src/engine/allocator_interfaces.odin#L601)) then refines releases that go through tracking allocators (`Wrong_Handle`, `Bypassed`, `Forgotten`, …), stored in `o.release_routes`.

**This is where three warning kinds are produced** (only for direct releases, not summaries):

| Effect / route | Warning kind |
| --- | --- |
| route not `Normal`/`Resize_Result`, or `Mismatch` (unless the value is shared/fallback) | `Allocator_Mismatch` |
| `Rejected` | `Arena_Release` |
| `Possible` | `Possible_Release` |

After that, `allocator_bookkeeping` records tracker capacity funding (`o.bookkeeping`). Back in `memory_overview`:

* `effects` is a copy where an `Effective` release with a non-`TRUE` guard becomes `Possible`.
* `released, possible := memory_release_origins(...)` give the project-wide **definite** and **possible** release origins.
* Each group then gets its own per-release effect (`g.effects`) and, if any differ from the global one, its own `g.released`/`g.possible`. A `Bulk_Only` group rejects everything; an `Individual` group upgrades a `Possible` release to `Effective` when the allocator match is unambiguous. `a.releases` (the "Releases" detail group) keeps only effective releases with evidence.

### 5.7 G. Store, escape and discard origins ([L696–L726](../src/engine/memory_overview.odin#L696))

Three more backward origins searches answer, for every allocation at once, "can its memory reach…":

| Origins | Seeds | Meaning |
| --- | --- | --- |
| `stored` | values of `idx.stores` (minus stores whose container entry is provably removed later, `idx.container_removals`) | a persistent field or global |
| `escapes` | reads with `unknown=true`, reads handed to a library boundary (`idx.boundary_handoffs`), and results that **no project caller receives** | code outside the analysis |
| `discarded` | `idx.discarded_results` (results assigned to `_`) | an ignored result (used to name the receiving call) |

`o.limited` starts as `s.limited || idx.points_limited || idx.reset_flow_limited || idx.allocator_limited`.

### 5.8 H. Per-allocation outcomes: the fate algorithm ([L734–L805](../src/engine/memory_overview.odin#L734))

This loop produces `o.allocations[i].outcomes` and `o.allocations[i].fate`, which drive the **Map**, the "Allocations: …" detail groups and the `Unreleased` warnings.

**For each allocation `i`, for each group `g` that reached it**, it builds two parallel arrays indexed by `Memory_Fate_Trace` (`Allocator, Other_Allocator, Owner, Release, Possible, Store, Escape, Discard`, [memory_fates.odin:9](../src/engine/memory_fates.odin#L9)):

* `graphs[trace]`: the `Cleanup_Origins` for that question (`g.origins`, `g.other_origins`, `g.released`, `g.possible`, `stored`, `escapes`, `discarded`).
* `frames[trace]`: the frames in which allocation `i` (or its arena, for `Allocator`) appears in that graph. `Owner` starts as the open frame `{0}`.

The allocation loop indexes groups by their allocator origin keys, preserving group order and exclusions. It calls **`memory_trace_outcomes`** ([memory_fates.odin](../src/engine/memory_fates.odin)) for each candidate. If an allocation is reached by no group at all, it runs once with `allocator=-1` and turns `Unreleased` into `Unresolved`.

#### `memory_trace_outcomes`: walking up the call stack

It is a BFS over **states** `{entry, call, parent, discard, frames, selection}`, starting at the allocation's own procedure with `call=0`.

```text
queue = [ {entry = allocation's procedure, call = 0, frames = initial} ]
for each state:
    if no Allocator frames or no Owner frames: drop (this stack can't happen)
    fate, terminal = memory_terminal_fate(frames, kind, individual)
    if terminal and the allocator is open here (frame 0)
       and (if mixed allocators) no other allocator is open here:
        emit Outcome{allocator=g, call=state.call, fate}
        (Unreleased becomes Unresolved if any graph was limited)
        continue
    otherwise go up one level:
    for each call site that calls state.entry:
        narrow the branch selection through that call (boolean args, dispatch targets)
        next[trace] = memory_frames_at_call(frames[trace], graphs[trace], call)
        enqueue {entry = caller's procedure, call, frames = next}
```

Each trace indexes nonterminal states by entry, selected predicate, discarded call and a fingerprint of the role vectors. It checks every vector for equality on a hash collision. Queue offsets link colliding states and preserve the first witness. See the indexing and sharing rules.

`memory_frames_at_call` ([transition indexes](../src/engine/memory_transitions.odin)) keeps only the parent frames entered through that specific call. If any frame is open (0), the result is the open frame. So at each level, all eight questions are answered **for the same concrete call stack**.

`memory_terminal_fate` ([L191](../src/engine/memory_fates.odin#L191)) picks the fate by priority. "Terminal" means the deciding graph contains frame 0, so the answer holds for every remaining caller:

```text
if kind == Temp                         -> Temp        (always terminal)
if individual frees are allowed:
    Release frames non-empty            -> Released
    Possible frames non-empty           -> Possibly_Released
if kind == Arena                        -> Arena       (always terminal)
Store frames non-empty                  -> Stored
Escape frames non-empty                 -> Handed_Off
if kind == Caller                       -> Unresolved  (the caller decides)
otherwise                               -> Unreleased
```

Each emitted outcome is a `Memory_Outcome{allocator, call, fate, result, path, limited, lifetime, …}`. `call == 0` means the fate is decided at the allocation site itself. A non-zero `call` names the call site in a caller that decides it (for example, `x := make_thing()` where one caller frees `x` and another stores it). `path` is the chain of calls (up to `MEMORY_EVIDENCE_CALL_DEPTH`).

#### After tracing

* **No outcome**: append `Memory_Outcome{fate=.Unresolved}` for that group.
* **Loop drops** (`loop_drop_sites`, [cleanup_loops.odin:378](../src/engine/cleanup_loops.odin#L378)): if a loop overwrites the only local reference to the previous iteration's allocation (`p = new(T)` each iteration without freeing), a context/external outcome becomes `Unreleased` with `replacement` set to that assignment.
* **Boundary splits** (`boundary_split_outcomes`, [memory_boundaries.odin:266](../src/engine/memory_boundaries.odin#L266)): a single `Handed_Off` outcome passed to an external API is split per API alternative. An ownership transfer becomes `Transferred`.
* **Sort** outcomes by allocator, fate, call, boundary.
* **Summary fate**: `memory.fate` is the common fate of all outcomes, or `Mixed` if they differ, or `Unresolved` if there are none.
* **Name results** for `Mixed` allocations using `memory_name_results`. A limited 4,096-step probe with missing results queues a [full retry](../src/engine/memory_name_slices.odin). Up to 64 requests share a plain backward traversal. Each uses its own slice and matched search to choose a receiving variable. Warnings follow naming in allocation order.
* **`Unreleased` warnings**: for each `Unreleased` outcome under a `Context` or `External` allocator, append a `Memory_Warning{kind=.Unreleased}`. For a non-mixed allocation only the first one is reported, at the allocation site. For a `Mixed` allocation each is reported at its call site (`memory_outcome_site`). The warning is marked `possible` when another outcome at the same call has a different fate, or the site is inside an optional loop visit.

### 5.9 I. Owners ([L807–L847](../src/engine/memory_overview.odin#L807))

An **owner** is one persistent slot (a global or a field slot) that holds allocated memory. It is the inverse of an allocator's `stores` list.

1. **Build** (`by_slot`): for every allocator and each of its stores, resolve the store's slot with `cleanup_inventory_slot`, find or create a `Memory_Owner` (label from the qualified name via `memory_slot_label`, else the site label), and add the store and the allocator.
2. **Historical stores**: stores whose container entry was later removed are added back to `stored` so owners still show them.
3. **Releases** – `memory_owner_releases` ([L239](../src/engine/memory_overview.odin#L239)):
   * For each effective or possible release that can carry stored memory, a backward origins search from the release finds which stored allocations it frees (`by_allocation[alloc] = [release…]`).
   * For each owner store, a backward search from the store's value finds which allocations reach it. Once enough store searches have run (`CLEANUP_STORE_TRIGGER_WORK`, 8+ stores), it switches to a shared summary (`cleanup_index_store_frames`) or prepared parallel searches (`memory_prepare_store_searches`) so large projects don't repeat the same traversal.
   * For each (store, allocation, release) combination, `memory_trace_outcomes` is run again with the release as the `Release`/`Possible` graph. A `Released` outcome adds the release to `owner.releases`; `Possibly_Released` adds it to `owner.possible_releases`.
   * For context/external memory, if the allocation can still end up `Stored` with no release, the store goes into `owner.unreleased_stores`.
4. **Status** – `memory_owner_status` ([L1001](../src/engine/memory_overview.odin#L1001)) and `memory_stored_release_status` ([L232](../src/engine/memory_overview.odin#L232)):

   ```text
   if some stores lack a release and some release exists -> Partial_Release
   else if any possible release                          -> Possibly_Released
   else if any release                                   -> Released
   else if it holds context/external memory              -> No_Release
   else                                                  -> Arena
   Arena with caller-supplied memory                     -> Caller
   holds any temp memory                                 -> Temp_Escape (overrides all)
   ```

5. **Sort** owners by status (most serious first), then label.
6. **Warnings**: `Temp_Escape` for each store of temp memory into a `Temp_Escape` owner; `No_Release` (once per owner) when `unreleased_stores` is non-empty.

### 5.10 J. Same-procedure use-after-free and double free ([L849–L905](../src/engine/memory_overview.odin#L849))

Values are *bindings*: `free(p); p = nil` gives `p` a new value, so the later `p` is not a use of the freed one. For each procedure, every **effective** release is compared with every read and every other release in the same procedure:

* **Same target?** `memory_target_guard` ([L172](../src/engine/memory_overview.odin#L172)) returns the condition under which both refer to the same storage: the same value (`memory_same_target`), or, for loop or backing choices, `memory_backing_match` ([L149](../src/engine/memory_overview.odin#L149)), which ORs the guards of all matching alternatives.
* **Ordered?** `memory_runs_after(idx, release.site, use.site)` ([L112](../src/engine/memory_overview.odin#L112)): same procedure, later `order`, compatible branch arms, and no arm containing the release has already returned (or broken out of a loop that still contains the use). If not ordered, `loop_prior_release` checks whether the release on an *earlier loop iteration* reaches the use (`prior_iteration`).
* **Feasible?** `active = use.guard AND guard` must not be `GUARD_FALSE`.
* **Possible vs confirmed**: `possible` if it depends on a prior iteration, an optional loop visit, or there is a path where the use runs without the release.

Results are de-duplicated per (loop-normalized site, kind) by the local `report` helper, keeping the confirmed version over a possible one. Kinds produced: `Use_After_Free` and `Double_Free`. Descriptor reads and pointer-only transfers are skipped.

### 5.11 K. Ordered, async and borrow hazards ([L908–L911](../src/engine/memory_overview.odin#L908))

Three more passes append to `o.warnings` (and their own arrays):

| Procedure | File | Produces |
| --- | --- | --- |
| `memory_order_hazards(idx,&o,out,order_budget,from_allocation)` | [memory_order.odin:422](../src/engine/memory_order.odin#L422) | Use-after-free / double free **across calls**: starts at each allocation in one invocation, follows it through synchronous calls in execution order, and replays with the discovered caller on its "spine". Sets `ordered_steps` on warnings, `order_limited` on allocations, and `o.order_limited`. Bounded by `MEMORY_ORDER_WORK_LIMIT`. |
| `memory_async_lifetimes(idx,&o,out)` | [memory_async.odin:590](../src/engine/memory_async.odin#L590) | `o.async_lifetimes` rows for memory handed to threads / callbacks, and `Async_Lifetime` warnings (for example freed before the worker is joined). |
| `memory_borrow_lifetimes(idx,&o,out)` | [memory_borrows.odin:300](../src/engine/memory_borrows.odin#L300) | `o.borrows` rows (slices / pointers into storage that can move or be freed) for the **Borrows** section, linked to `Use_After_Free` warnings via `borrow_row`. |

### 5.12 L. Procedure summaries ([L913–L978](../src/engine/memory_overview.odin#L913))

* **Returns memory**: a procedure returns context memory if `context_values` reaches one of its result facts as `Unmatched` (outside any entered call).
* `idx.boundary_warnings` (`Boundary_Cleanup`) are appended.
* **Procedures** (`o.procedures`, one `Memory_Procedure` per procedure that appears in anything below, created on demand by the local `procedure` helper):
  * `async_rows`: async lifetimes whose steps touch it. `o.async_limited` counts launches with partial evidence.
  * `memory_collect_allocator_lifetimes` ([memory_evidence.odin:1094](../src/engine/memory_evidence.odin#L1094)) fills `outcome.lifetime` for every `Temp`/`Arena` outcome: it reconstructs the evidence path (`memory_evidence`) and keeps only the end state (`Traced`, `Conditional`, `No_Match`, `Incomplete`) and the matching reset.
  * `allocations`: allocations sited in it; `uses_temp` if any is temp.
  * `call_results`: for `Mixed` allocations, each outcome with a non-zero call is attached to the **receiving** procedure.
  * `releases` / `possible_releases`: by effect. `frees`: parameter names it releases (`idx.release_params`).
  * `indirect`, `boundaries`, `returns_memory`, `takes_allocator`.
  * Sorted by catalog entry.
* **`Context_Result` warnings**: a procedure that returns context memory but takes no allocator parameter.

### 5.13 M. Final ordering and counts ([L979–L998](../src/engine/memory_overview.odin#L979))

* **Warnings** are sorted by kind (the enum order is "most actionable first": `Use_After_Free, Double_Free, Allocator_Mismatch, Temp_Escape, Arena_Release, Possible_Release, Unreleased, No_Release, Context_Result, Async_Lifetime, Boundary_Cleanup`), then file, offset, order, ordered call, allocation.
* `site_count` for each allocator and procedure: the number of distinct source locations among its allocations. It differs from `len(allocations)` when loops or callers produce several *analyzed instances* of one expression ("N analyzed instances at M sites").
* `o.summarized_loops`: loops whose body was summarized or widened.
* `o.limited |= idx.conditions.limited`.

---

## 6. The `Memory_Overview` data model

Defined in [src/engine/memory_overview.odin:82](../src/engine/memory_overview.odin#L82). Most fields hold **indices** into `Cleanup_Index` arrays rather than copies, so the UI always pairs the overview with its index.

| Field | Element | Produced in | Shown as |
| --- | --- | --- | --- |
| `allocators` | `Memory_Allocator{kind, label, site, allocations, resets, stores, releases, site_count, effects, free_mode, caps, interface, backing_allocator, …}` | B, D, E, F | **Allocators** rows and details; Map source cards |
| `owners` | `Memory_Owner{slot, label, status, stores, releases, possible_releases, unreleased_stores, allocators, …}` | I | **Owners** rows; Map owner cards |
| `allocations` | `Memory_Allocation{allocators, fate, outcomes, order_limited}`, parallel to `idx.allocations` | D, H, K | "Allocations: <fate>" groups; Map edges and fate cards |
| `procedures` | `Memory_Procedure{entry, site_count, allocations, releases, call_results, frees, returns_memory, takes_allocator, uses_temp, …}` | L | **Procedures** rows |
| `warnings` | `Memory_Warning{kind, site, related, possible, owner, allocator, allocation, outcome, …}` | F, H, I, J, K, L | **Warnings** and **Notes** rows |
| `borrows` | `Memory_Borrow` | K | **Borrows** rows |
| `async_lifetimes` | `Memory_Async_Lifetime` | K | Async groups in Procedures and Warnings |
| `bookkeeping` | `Allocator_Bookkeeping` | F | Allocator contract details |
| `release_routes`, `release_effects` | per release | F | Allocator mismatch wording |
| `limited`, `summarized_loops`, `async_limited`, `order_limited` | flags / counts | throughout | "Partial results" notices ([section 10](#10-limits-and-partial-results)) |

### Enum reference

**`Memory_Allocator_Kind`**: `Temp` (thread-local temp arena), `Arena` (a concrete arena object), `Context` (`context.allocator`, the heap unless a caller overrides it), `Caller` (supplied by an unindexed caller), `External` (owned by a library domain).

**`Memory_Fate`** (title text from `memory_fate_title`, [cleanup_review.odin:585](../src/app/cleanup_review.odin#L585)):

| Fate | Title | When |
| --- | --- | --- |
| `Temp` | Temp-managed | allocated from a temp allocator |
| `Arena` | Arena-managed | allocated from an arena with no effective individual free |
| `Released` | Released | an effective, unconditional release frees it on this stack |
| `Possibly_Released` | Possibly released | only a conditional or possible release frees it |
| `Stored` | Stored in a field or global | reaches a persistent store and no release |
| `Handed_Off` | Passed to code outside the analysis | reaches an unknown call, a library boundary, or an unreceived result |
| `Transferred` | Cleanup transferred to external code | a library API takes ownership |
| `Unreleased` | No release traced | context/external memory with none of the above |
| `Mixed` | Different outcomes across paths | summary only: outcomes disagree |
| `Unresolved` | Unresolved | caller-supplied allocator, no outcome, or a search limit |

**`Memory_Warning_Kind`** → section, level and title. The section comes from `memory_warning_section` ([cleanup_review.odin:482](../src/app/cleanup_review.odin#L482)), the level from `memory_finding_level` ([memory_filters.odin:69](../src/app/memory_filters.odin#L69)), the title from `memory_warning_title` ([cleanup_review.odin:488](../src/app/cleanup_review.odin#L488)):

| Kind | Produced in | Section | Level |
| --- | --- | --- | --- |
| `Use_After_Free` | J, K | Warnings | Confirmed, or Possible if `possible`/`prior_iteration`/`backing_move` |
| `Double_Free` | J, K | Warnings | same rule |
| `Allocator_Mismatch` | F | Warnings | Confirmed; Possible for `Resize_Uncertain`/`Possibly_Forgotten` routes |
| `Temp_Escape` | I | Warnings | Possible |
| `Unreleased` | H | Warnings | Possible |
| `No_Release` | I | Warnings | Possible |
| `Async_Lifetime` | K | Warnings | Confirmed; Possible for an `Overlap` state |
| `Boundary_Cleanup` | L (from the index) | Warnings | Confirmed, or Possible if `possible` |
| `Arena_Release` | F | Notes | Information |
| `Possible_Release` | F | Notes | Information |
| `Context_Result` | L | Notes | Information |

"A missing release or an escape is a lifetime concern. Neither alone establishes a later invalid access or a runtime leak", which is why `Unreleased`, `No_Release` and `Temp_Escape` are never "Confirmed".

**`Memory_Owner_Status`** text comes from `memory_owner_status` in [cleanup_review.odin:626](../src/app/cleanup_review.odin#L626).

---

## 7. Stage 3: the Map model

The **Map** page (the default page) is a three-column Sankey-like diagram: allocator cards → fate cards → owner cards. Its numbers come from `build_memory_map(index, o) -> Memory_Map` ([src/app/memory_map.odin:112](../src/app/memory_map.odin#L112)), run on the worker thread right after the overview (and again whenever a scope is applied).

**Algorithm:**

1. **Rank allocators** by the number of outcomes they own (`weights[x.allocator]++` over every outcome). Allocators with no outcomes but with stores are kept too. Ties break by index.
2. **Assign cards.** The top `MAP_SOURCE_LIMIT` (10) allocators get their own card. If there are more than 11, the rest share one "N other allocators" card (`other=true`). Outcomes with `allocator == -1` go to an "Allocator not resolved" card.
3. **Count outcomes.** For each allocation with outcomes (a **modeled instance**), for each outcome:
   * add a `Memory_Outcome_Ref{allocation, outcome}` to `source.refs[fate]` (each solid edge is one such list),
   * `source.outcomes++`, `m.fates[fate]++`, `m.total++`,
   * count distinct instances and source sites per card,
   * `m.lifetimes[fate][lifetime.state]++` for temp/arena reset evidence,
   * `tops[{fate, procedure}]++` to find each fate's **largest contributor** (ties tracked).
4. **Owners.** Owners with stores, sorted by store count. The first `MAP_OWNER_LIMIT` (6) get cards; the rest are summed into `more_stores`.
5. **Store links** (dashed lines): for each owner store and each allocator that reaches it, one `Memory_Map_Store` under key `{card, owner bucket}`, counted once per card per store.

`memory_map_summary` ([L203](../src/app/memory_map.odin#L203)) produces the header line: *"N allocation source sites · N modeled instances · N static outcomes · N identified allocators · N fields and globals"* and the four largest outcome groups with shares (`memory_map_share`, rounded to 0.1%). `memory_map_layout` ([L241](../src/app/memory_map.odin#L241)) sizes cards by count and edges by width; `memory_map_panel` ([L436](../src/app/memory_map.odin#L436)) draws and handles clicks (`memory_map_pick`), and `memory_map_details` lists the outcome records behind a selected card or edge.

**Units**, as the in-app guide says: a *source site* is an allocation expression; a *modeled instance* is one analyzed visit to it (`idx.allocations` entry; loops and callers can create several); an *outcome* is one recorded result for an instance. These are static counts, not runtime frequencies or bytes.

---

## 8. Stage 4: from results to rows on screen

### 8.1 Layout and pages

`cleanup_review_ui` ([cleanup_review.odin:1150](../src/app/cleanup_review.odin#L1150)) splits the tab into an upper panel, a lower details panel and the right-hand inspector. The split share per page is `MEMORY_DETAILS_SHARE` (Map 0.3, others 0.5), overridable by dragging (`a.memory_details_share`). In a small window, the default split on Overview gives the details less height so about three rows stay visible, down to the details panel's minimum height. A dragged divider is not adjusted.

`Memory_Page` ([L132](../src/app/cleanup_review.odin#L132)) and its panels (tab strip drawn by `memory_page_tabs`, [L445](../src/app/cleanup_review.odin#L445)):

| Page | Upper panel | Lower panel | Data |
| --- | --- | --- | --- |
| Map | `memory_map_panel` | `memory_details_panel` | `v.map_model` |
| Overview | `memory_overview_panel` | `memory_details_panel` | `v.overview` |
| Handoffs | `memory_handoff_panel` | `memory_handoff_details` | `idx.handoffs` |
| Arena resets | `cleanup_result_panel` | `cleanup_reset_list` | `idx.resets`, `cleanup_findings` |
| Invalidation | `memory_invalidation_panel` | `memory_invalidation_details` | invalidation index |

This document covers Map and Overview, the pages built from `Memory_Overview`.

### 8.2 Section tabs and their counts

`memory_overview_panel` ([L671](../src/app/cleanup_review.odin#L671)) draws the section tab strip: `Warnings (n) · Allocators (n) · Owners (n) · Procedures (n) · Notes (n) · Borrows (n) · Types (n)` (`Overview_Section`, [L133](../src/app/cleanup_review.odin#L133)). When the tabs would need more than two rows, a dropdown with the same labels replaces them. The counts are computed once per publish by `memory_section_counts` ([memory_scope.odin:59](../src/app/memory_scope.odin#L59)):

| Section | Count (whole project) |
| --- | --- |
| Warnings | warnings whose `memory_warning_section` is `.Warnings` |
| Notes | warnings in `.Notes` (`Context_Result`, `Arena_Release`, `Possible_Release`) |
| Allocators | `len(o.allocators)` |
| Owners | `len(o.owners)` |
| Procedures | `len(o.procedures)` |
| Borrows | `len(o.borrows)` |
| Types | `len(idx.type_memory.records)` |

Under a scope (see [8.6](#86-scope-projection)), allocators and borrows count only visible ones, and owners/types count only those with stores/fields in scope.

### 8.3 List rows: `memory_list_prepare`

Rows are built lazily, once per section, by `memory_list_prepare` ([memory_filters.odin:111](../src/app/memory_filters.odin#L111)). Each row is a `Memory_List_Row{item, title, detail, search, places, level, members, …}`. `item` is the index into the overview array; `search` is a lower-cased string used by the filter box.

| Section | One row per | Title | Detail |
| --- | --- | --- | --- |
| Warnings / Notes | finding, **merged** by (kind, procedure, file, line, related site, title) | `memory_warning_title` | `"<level> · <kind> · <place>"`, plus `"N paths"` / `"N loop visits"` / `"N occurrences"` for merged rows (`memory_row_paths`) |
| Allocators | `o.allocators[i]` | `memory_allocator_title` | site place + `memory_allocator_counts`: *"N allocation sites · N resets · N stores into fields or globals · N releases"* |
| Owners | `o.owners[i]` | owner label | `memory_owner_detail`: status text + allocator names |
| Procedures | `o.procedures[i]` | `pkg.proc` | file + `memory_procedure_detail`: allocations (and how many without a traced release / mixed), indirect calls, call outcomes, releases, `frees x`, "returns allocated memory", "takes an allocator", "uses temp memory" |
| Borrows | `o.borrows[i]` | use label + borrow state | site place |
| Types | `idx.type_memory.records[i]` | `pkg.Type` | *"N fields to review · file"* |

`memory_filter_panel` ([L690](../src/app/memory_filters.odin#L690)) applies the filter text, **grouping** (`Memory_Group`: list, package, file, kind, …), **level** (`Memory_Level`: all, confirmed, possible, information), **trace completeness** and **intentional-only** (reviewed findings from `memory_disposition`), then draws the rows. Selecting a row calls `memory_overview_select` / `memory_list_choose`, which sets `v.item`.

### 8.4 The details panel

`memory_detail_sites` ([cleanup_review.odin:1001](../src/app/cleanup_review.odin#L1001)) lists the source sites behind the selected row as headed groups (`memory_detail_group`). What each section shows:

| Section | Detail groups (in order) |
| --- | --- |
| Warnings / Notes | level heading, title, consequence sentence (`memory_warning_consequence`), distinct paths, review editor; then per kind: *Released here / Used again here*, *Release* + the allocator's allocations, *Allocation* + *Call where no release was traced*, *Stores with no release…*, *Procedure* + *Allocations in this procedure*, etc. |
| Allocators | counts line; allocator contract (`memory_allocator_contract`: backing, capabilities per `Allocator_Op`, resizes, tracker bookkeeping); *Resets*; *Stores into fields or globals*; *Releases*; then for each fate *Allocations: <fate>* and *Calls: <fate>* (`memory_allocations_by_fate`) |
| Owners | status line; *Field ownership*; *Stores*; *Context memory stored without a release*; *Releases*; *Possible releases* |
| Procedures | detail line; async lifetimes; indirect calls; library/foreign API effects; field ownership; *Allocations: <fate>*; *Calls: <fate>* (from `call_results`); *Releases*; *Possible releases* |
| Borrows | the borrow's steps |
| Types | `memory_type_details` |

At the end, `memory_subject_resets` shows **Matching resets** / **Possible resets** for the selected allocation, store or release. Those are computed on demand by `memory_reset_evidence` ([cleanup_findings.odin:621](../src/engine/cleanup_findings.odin#L621)) and cached in `v.evidence` per subject.

### 8.5 The inspector and lifecycle

Clicking a site sets `v.site` and possibly `v.path_choice`. The right-hand inspector (`cleanup_evidence_inspector`, [L390](../src/app/cleanup_review.odin#L390)) shows the source, buttons to open Source/Visual Code, and the outcome table. When a path is chosen, `memory_lifecycle_band` draws the evidence path, which is reconstructed on demand by `memory_evidence` ([memory_evidence.odin:1037](../src/engine/memory_evidence.odin#L1037)) from the same index and overview. The overview itself only stores the end state of that path (`outcome.lifetime`).

### 8.6 Scope projection

**Scope** (Map and Overview pages) restricts results to an entry procedure, a package or a call subtree. `memory_scope_build` ([memory_scope.odin:83](../src/app/memory_scope.odin#L83)) runs on a worker:

1. Computes `reach := memory_reach(idx, catalog, graph, choice)`: the procedures and calls in scope.
2. Builds a filtered overview from the full one with `memory_project_scope` ([src/engine/memory_scope.odin:144](../src/engine/memory_scope.odin#L144)). It searches backward for outside allocations whose values enter the scope, then traces the evidence path of each candidate outcome.
3. Rebuilds the map with `build_memory_map`.

`service_memory_scope` ([memory_scope.odin:161](../src/app/memory_scope.odin#L161)) runs once per frame. It starts the requested build, publishes a finished one into `v.overview` and recomputes the section counts. The full results stay in `v.scope.full` / `full_map`. Each build writes its own arena, so the window keeps showing the previous scope until then. Dismissing the dialog or choosing something else cancels the build.

An evidence path does not depend on the scope. `memory_scope_trace` ([memory_scope_traces.odin](../src/engine/memory_scope_traces.odin)) traces missing paths on several threads and keeps only their sites and calls in `v.scope.traces`, where later scopes reuse them.

The dialog ([memory_scope_picker.odin](../src/app/memory_scope_picker.odin)) previews a choice with `memory_scope_size`, which runs only step 1 and counts the allocation sites of the procedures it reaches.

The analysis is **not** re-run. Scope only filters what was computed for the whole project. Sites outside the scope are labeled "Outside scope" in `memory_site_place`.

---

## 9. A worked example

Consider this small project. Each line is annotated with what the stages above produce for it.

```odin
package example

import "core:fmt"
import "core:strings"

Config :: struct { name: string }
config: Config                                  // global → a shared value; config.name is a persistent slot

remember :: proc(name: string) {
    config.name = strings.clone(name)           // allocation A (arena = remember's ambient context.allocator)
}                                               // + store into config.name

frame :: proc() {
    label := fmt.tprintf("frame %d", 1)         // allocation B (arena = temp)
    buf := make([]u8, 64)                       // allocation C (arena = ambient)
    defer delete(buf)                           // release of C (deferred, runs at return)
    _ = label
    free_all(context.temp_allocator)            // reset of the temp arena
}

leak :: proc() {
    p := new(int)                               // allocation D
    p^ = 1
}

make_title :: proc() -> string {
    return strings.clone("title")               // allocation E, flows to the result
}

main :: proc() {
    remember("odviser")
    frame()
    leak()
    t := make_title()                           // E's memory arrives in t; nothing frees it
    _ = t
}
```

**Stage 1** records allocations A–E, one release (`delete(buf)`), one reset (`free_all`), one store (`config.name`), and edges such as `strings.clone result → config.name`, `make_title result → t` (a `call < 0` edge at the call in `main`).

**Stage 2:**

* **Groups and allocators** (step B, E): `context.temp_allocator` (Temp) reaches B and the reset; `context.allocator` (Context) reaches A, C, D, E, the store and the release. `main` has no callers, so its ambient seeds the Context group, and that ambient flows into every callee's ambient. Sorted: Temp first, then Context.
* **Release effect** (step F): the Context group has `Individual` free mode and `delete(buf)` frees C's memory with the matching allocator, so the effect is `Effective`.
* **Fates** (step H), using `memory_terminal_fate`:
  * B: group kind `Temp` → `Temp`. In step L, `memory_collect_allocator_lifetimes` records in `outcome.lifetime` whether the `free_all` reset was witnessed on its path.
  * C: the `Release` frames contain C → `Released`.
  * A: no release, but the `Store` frames contain A → `Stored`.
  * D: no release, store or escape → `Unreleased` → an **`Unreleased` warning** at `new(int)`.
  * E: no release, store or escape. Its value only travels to `t` in `main`, a caller the search can follow. Walking up from `make_title` to `main` decides nothing new, so the outcome is `Unreleased` and there is a second `Unreleased` warning.
* **Owners** (step I): one owner for the `config.name` slot, holding Context memory with no release → status `No_Release` → a **`No_Release` warning**.
* **Procedure summaries** (step L): `make_title` returns context memory and takes no allocator parameter → a **`Context_Result` note**. `frame` gets `uses temp memory` and one release.

**Stage 3** would show two allocator cards (Context with 4 outcomes, Temp with 1), fate cards *No release traced 2/5*, *Released 1/5*, *Stored 1/5*, *Temp-managed 1/5*, and one owner card linked by a dashed line from the Context card.

**Stage 4** tab counts: *Warnings (3)* (two `Unreleased`, one `No_Release`, all "Possible hazard"), *Notes (1)*, *Allocators (2)*, *Owners (1)*, *Procedures (4)* (`remember`, `frame`, `leak` and `make_title`; `main` allocates and releases nothing itself).

This is a hand trace of the rules in this document, not captured output. The checked-in tests in [tests/memory_overview.odin](../tests/memory_overview.odin) and [src/app/memory_overview_test.odin](../src/app/memory_overview_test.odin) pin down real behavior on fixture projects.

---

## 10. Limits and "partial" results

The analysis is bounded so it always finishes. Each bound sets a flag that the UI reports instead of silently dropping data.

| Flag | Set when | Effect |
| --- | --- | --- |
| `Cleanup_Search.limited` → `o.limited` | any `cleanup_flow` reaches `CLEANUP_FLOW_LIMIT` (8,000,000 path edges) | outcomes that would be `Unreleased` become `Unresolved` with `limited=true` |
| `idx.points_limited` | field points-to solving reaches `CLEANUP_POINTS_LIMIT` (6,000,000) | `o.limited` |
| `idx.reset_flow_limited` | candidate resets could not be filtered | `o.limited` |
| `idx.allocator_limited` | allocator interface resolution was bounded | `o.limited` |
| `idx.conditions.limited` | guard formulas grew too large | `o.limited` |
| `o.order_limited`, `allocation.order_limited` | `memory_order_hazards` exceeded its budget | "partial call ordering" on rows |
| `o.async_limited` | launch records with partial lifetime evidence | count shown in limits |
| `o.summarized_loops` | loops summarized or widened instead of unrolled | "N loops summarized. Later iterations can have mixed outcomes." |
| `idx.summarized_containers` | procedures whose container membership was approximated | "Approximate container membership in N procedures." |

`memory_list_limits` ([memory_filters.odin:490](../src/app/memory_filters.odin#L490)) shows a **Partial analysis · show limits** button above the list whenever any of these is set, and lists them when expanded.

---

## File index

### Engine (`src/engine`)

| File | Role in the overview |
| --- | --- |
| [cleanup_review.odin](../src/engine/cleanup_review.odin) | `Cleanup_Index` and related types; `build_cleanup_index`; AST walk (`cleanup_statement`, `cleanup_expr`, `cleanup_call`); call classifiers; `cleanup_link`; linking passes |
| [cleanup_findings.odin](../src/engine/cleanup_findings.odin) | Facts and layers, `cleanup_flow`, `Cleanup_Origins`, path compatibility, `memory_reset_evidence` |
| [memory_overview.odin](../src/engine/memory_overview.odin) | `Memory_Overview` and its types; `memory_overview`; owners; same-procedure hazards |
| [memory_fates.odin](../src/engine/memory_fates.odin) | `memory_origins`, `memory_release_origins`, `memory_callers`, `memory_trace_outcomes`, `memory_terminal_fate`, `memory_name_results` |
| [cleanup_free.odin](../src/engine/cleanup_free.odin) | Free modes, `Memory_Release_Group`, `memory_release_effects` |
| [memory_parallel_searches.odin](../src/engine/memory_parallel_searches.odin) | `memory_run_searches` worker pool |
| [allocator_interfaces.odin](../src/engine/allocator_interfaces.odin) | Custom/tracking allocators, release routes, bookkeeping |
| [memory_boundaries.odin](../src/engine/memory_boundaries.odin) | Library/foreign API ownership, `boundary_split_outcomes` |
| [cleanup_loops.odin](../src/engine/cleanup_loops.odin) | Loop visits, `loop_drop_sites`, `loop_prior_release`, `loop_optional_site` |
| [memory_order.odin](../src/engine/memory_order.odin) | Cross-call ordered hazards |
| [memory_async.odin](../src/engine/memory_async.odin) | Asynchronous lifetimes |
| [memory_borrows.odin](../src/engine/memory_borrows.odin) | Borrow lifetimes |
| [memory_evidence.odin](../src/engine/memory_evidence.odin) | Evidence paths, `memory_collect_allocator_lifetimes` |
| [memory_scope.odin](../src/engine/memory_scope.odin) | Scope reach and projection |
| [memory_scope_traces.odin](../src/engine/memory_scope_traces.odin) | Evidence paths shared by every scope, traced in parallel |
| [memory_cache.odin](../src/engine/memory_cache.odin) | Cache key, save/load |
| [memory_progress.odin](../src/engine/memory_progress.odin) | Progress stages |

### App (`src/app`)

| File | Role in the overview |
| --- | --- |
| [cleanup_review.odin](../src/app/cleanup_review.odin) | `Cleanup_Review_View`, job lifecycle (`prepare_cleanup_review`, `cleanup_review_worker`), text helpers (titles, counts, details), panels, `cleanup_review_ui` |
| [memory_filters.odin](../src/app/memory_filters.odin) | List rows (`memory_list_prepare`), finding levels and kinds, filters |
| [memory_map.odin](../src/app/memory_map.odin) | `build_memory_map`, Map layout, drawing and details |
| [memory_scope.odin](../src/app/memory_scope.odin) | Section counts, scope toolbar, background scope builds |
| [memory_scope_picker.odin](../src/app/memory_scope_picker.odin) | The **Memory scope** dialog: rows, search, preview |
| [memory_progress.odin](../src/app/memory_progress.odin) | Progress labels and the loading panel |
| [background_memory.odin](../src/app/background_memory.odin) | Preload setting and `service_memory_preload` |
| [editor_tabs.odin](../src/app/editor_tabs.odin), [menu_bar.odin](../src/app/menu_bar.odin), [ui.odin](../src/app/ui.odin) | Entry points and frame wiring |

### Tests

| File | What it checks |
| --- | --- |
| [tests/memory_overview.odin](../tests/memory_overview.odin) and the other `tests/memory_*.odin` | Engine behavior on fixture projects (allocators, fates, owners, warnings) |
| [src/app/memory_overview_test.odin](../src/app/memory_overview_test.odin) | UI rows, labels and selection |
| [src/app/background_memory_test.odin](../src/app/background_memory_test.odin) | Preload and job lifecycle |
| [docs/memory-baseline.md](memory-baseline.md) | Running and comparing analyzer baselines |
