# How the Memory overview is generated

Memory overview follows storage through the indexed Odin project. It starts with an allocation expression, works out which allocator can supply it, and follows the value through assignments, fields and calls. One caller might release the result while another stores it in a global. The engine calls each alternative an **outcome** and records its **fate**, such as `Released` or `Stored`. Selecting an outcome takes you to the source evidence behind it.

Consider two lines from the `frame` procedure in the test fixture. [Source](../../tests/fixtures/memory_overview/frame.odin)

```odin
defer free_all(context.temp_allocator)
state.title = fmt.tprintf("frame %d", 1)
```

The same string answers three different questions. **Allocators** shows that the temp allocator supplied it. **Owners** shows that `State.title` holds it. **Arena resets** shows that the field still refers to it when the deferred reset runs. The warning at `state.title` is a *temp escape*. A use-after-free warning would also need evidence of a later access. The acceptance test checks both the escape and the reference at reset. [Fixture assertions](../../tests/memory_overview.odin#L24)

## From source to screen

| Step | Procedure | What the next step receives |
| --- | --- | --- |
| [Collect operations and link values](#1-record-what-the-source-does) | `build_cleanup_index` | A `Cleanup_Index` with source sites, value-flow edges, call targets and conditions. [Engine entry point](../../src/engine/cleanup_review.odin#L3047) |
| [Explain each allocation](#3-decide-what-happens-to-each-allocation) | `memory_overview` | A `Memory_Overview` with allocator groups, per-allocation outcomes, owners, procedure summaries and findings. [Overview builder](../../src/engine/memory_overview.odin#L498) |
| [Group outcomes for display](#5-read-the-map-rows-and-evidence) | `build_memory_map` | A `Memory_Map` with counts and references back to the outcomes and stores behind each card or link. [Map builder](../../src/app/memory_map.odin#L111) |
| [Show a row and its evidence](#how-a-selection-becomes-a-source-path) | `cleanup_review_ui`, `memory_list_prepare`, `memory_evidence` | A filtered list, the selected row's sites, and a source path with a reason for stopping. [Panels](../../src/app/cleanup_review.odin#L1258) · [List rows](../../src/app/memory_filters.odin#L111) · [Evidence query](../../src/engine/memory_evidence.odin#L1115) |

The first three steps run on a background worker on a fresh build. A saved analysis can supply the first two results. For the editor's startup, cache and publication rules, see [Loading and refreshing the overview](#loading-and-refreshing-the-overview). For controls and navigation, see [Using the Memory overview](../guides/procedure-graphs.md#see-where-a-projects-memory-lives).

## 1. Record what the source does

`build_cleanup_index` takes a `Catalog` and the test-inclusion setting. It prepares the active declarations for the project's target and defines, creates procedure inputs and results, then processes the bodies. `Cleanup_Builder` holds shared information such as declarations and field types. Each `Cleanup_Reader` tracks one procedure's current bindings, allocator context, execution order, branch path, guard and pending defers. [Index builder and body reader](../../src/engine/cleanup_review.odin)

`cleanup_statement` walks statements in execution order. `cleanup_expr` evaluates an expression into a `Cleanup_Value` carrying a graph ID and any known facts about its type, backing storage or allocator. `cleanup_call` uses the call target and arguments to recognize operations or link a project call. `Cleanup_Binding` pairs the current value with its assignment site. Reassigning a local can therefore give it a new value ID even though the spelling stays the same. [Call handling](../../src/engine/cleanup_review.odin#L1646)

### The records in `Cleanup_Index`

| Record | What it represents |
| --- | --- |
| `Cleanup_Site` | The containing catalog entry, source span, statement text and display label, plus execution order, branch path, guard and defer information. Several modeled visits can share a source span. |
| `Cleanup_Allocation` in `allocations` | `arena` is the value ID of the allocator used here. `value` is the ID of the allocated storage. `owns_allocator` marks a value such as a dynamic array or map that remembers its own allocator. |
| `Cleanup_Access` in `stores` and `reads` | A value observed at a site. A persistent store also identifies the destination slot. A read records whether it uses a value, descriptor or backing storage, and whether the effect is unknown. |
| `Cleanup_Release` in `releases` | The target value, allocator, guard and evidence value to trace. `through` is zero for a direct release or the callee's entry plus one for a release summarized at a call. |
| `Cleanup_Reset` in `resets` | The allocator being reset, the bindings visible there and any caller projections. A scoped reset also records the order at which its region began. |
| `Cleanup_Proc` during the build | Value IDs for parameters, results, output arguments and incoming allocator contexts. The index retains call sites and targets, allocator parameters and result-to-procedure mappings for later queries. |

In `frame`, `cleanup_named_alloc` recognizes `fmt.tprintf` as a temp allocation. The assignment records a store into `state.title`. `cleanup_reset_call` recognizes `free_all`, and the site's defer information places the reset at scope exit. Related classifiers handle allocator constructors (`cleanup_factory`), individual frees (`cleanup_release_call`), container growth (`cleanup_growth`) and scoped temp regions (`cleanup_temp_call`). [Record definitions](../../src/engine/cleanup_review.odin#L14) · [Operation classifiers](../../src/engine/cleanup_review.odin#L1419)

### Conditions, loops and fields

A branch has both a location in the `Cleanup_Path` tree and a `Cleanup_Predicate` describing when it executes. `cleanup_compatible` checks paths for conflicting arms of the same fork. `Cleanup_Conditions` stores an ordered decision diagram for predicates. `cleanup_decision` shares identical decision nodes, `cleanup_and` memoizes conjunctions and negation flips a predicate's sign. `cleanup_substitute_guard` binds a formal condition to the actual argument at a call. A helper that frees only when `owned` is true can thus have different effects at two callers. [Path checks](../../src/engine/cleanup_findings.odin) · [Guard operations](../../src/engine/cleanup_conditions.odin)

`cleanup_loop` models a bounded sequence of visits. A `Memory_Iteration` records the visit number and whether it is optional or summarized. At a summary visit the reader links loop-carried bindings through header values and widens changing conditions. These records explain how one `new(T)` expression can produce several indexed allocations, or how a later iteration can overwrite the last local reference. [Loop construction and drop detection](../../src/engine/cleanup_loops.odin)

Field access needs a linking pass because the reader may encounter `state.title` before it knows which `State` a caller supplied. `cleanup_solve_fields` first calls `cleanup_discover_fields`. A FIFO queue propagates newly discovered object identities through the graph until no new facts arrive or the search reaches its bound. Known receivers get object-specific field slots. When the receiver could also be an unidentified object, the analysis keeps the type-wide slot as another possibility. `cleanup_link_field_values` then links reads to the field versions that can reach them in execution order, including writes in callees. This distinction matters when a destructor frees one instance's field and another instance stays live. [Field solver](../../src/engine/cleanup_review.odin#L3922) · [Field versions](../../src/engine/cleanup_field_values.odin)

Other linking passes resolve allocator interfaces, filter candidate resets and project full resets onto synchronous callers. `cleanup_release_summaries` carries a callee's guarded parameter release back to its caller. `cleanup_released_results` records the value alternatives behind a release such as `free(f())`. `ownership_finish`, `memory_type_release_index` and `handoff_build` retain the field ownership, type and channel records used by their respective views. [Linking sequence](../../src/engine/cleanup_review.odin#L3440) · [Returned values](../../src/engine/memory_fates.odin#L19)

## 2. Follow a value through the graph

`cleanup_id` assigns consecutive integer IDs to values. `cleanup_named` also gives shared storage, such as a global, an ID that several procedures can refer to. `cleanup_link` records transfers in two directions. A search follows `idx.forward` to ask where a value goes and `idx.backward` to ask what could have supplied it. [ID and link construction](../../src/engine/cleanup_review.odin#L406)

A logical `Cleanup_Edge` has a destination, signed call ID, path, kind and evidence ID. In the forward direction, a positive call ID enters a callee, a negative one returns to that call site, and zero carries the value in the current call context. The backward graph reverses the sign. A `Flow` edge copies a value. `Contains` and `Extract` move it into and out of a container. Map keys have their own edge kinds, and `Backing` and `Contents` distinguish a container's storage from what it holds. [Edge definitions](../../src/engine/cleanup_review.odin#L146)

**How edges are stored.** Each `Cleanup_Graph` has pages of 1,024 `Cleanup_Adjacency` rows indexed by value ID. A row holds a buffer of `Cleanup_Arc` and a count. A plain flow arc fits its endpoint and call in two words. Annotated arcs point to a `Cleanup_Arc_Detail`. `cleanup_edges` returns the populated slice for one value. `cleanup_bound` decodes each arc and applies any ID shifts needed for a reused row. Both directions preserve insertion order. [Paged graph](../../src/engine/cleanup_graph.odin) · [Bound edge reader](../../src/engine/memory_identity.odin)

### Why calls and returns have to match

In the fixture, `setup` calls `make_copy` using its inherited allocator and stores the result in `state.cache`. `defaults_caller` calls the same helper after installing a dynamic arena as `context.allocator` and binds the result to `copied`. Both execute the same `strings.clone` expression. Matching each return to its call lets the reset query in `defaults_caller` trace the arena allocation to the later read of `copied`. [Both callers](../../tests/fixtures/memory_overview/state.odin) · [Reset assertion](../../tests/memory_overview.odin#L62)

`cleanup_flow` implements this matched-call reachability search. Its unit of work is a pair `(entry fact, current fact)`. A **fact** encodes a value ID and a layer as `value * CLEANUP_LAYERS + layer`. Layer 0 denotes an allocator, layer 1 the allocated storage itself. Other layers distinguish memory held as an element or a map key, keeping the outer two roles at deeper nesting. The encoding also has roles for allocator references held in containers. `cleanup_layers_after` updates the role when crossing an edge. This is how a search distinguishes deleting a map's backing from freeing a string used as one of its keys. [Facts and layer transitions](../../src/engine/cleanup_findings.odin#L81)

1. `cleanup_walk` puts the seed facts on a work queue. Entry zero is an open context. For an allocator query, reaching its handle at layer 0 can also seed the values it allocated at layer 1.
2. On a call edge, the search records the waiting caller and enters with the callee's input fact. On a return, it records the exit and resumes callers waiting for that specific call site. A later caller with the same input can reuse the recorded exits.
3. Shared storage can outlive an invocation. Reaching a shared value opens the context again. `cleanup_propagate` avoids duplicate states. `Cleanup_State_Set` packs frame/fact pairs into a hash table and uses a full-width map for pairs that do not fit.
4. A reach query returns `Cleanup_Reached`, a map from fact to flags. `Reached` means the search found the fact. `Unmatched` means it reached the fact in the open context. An origin query asks `cleanup_collect_origins` to retain the frames that reached selected facts and their parent calls in `Cleanup_Origins`. The outcome solver uses those frames to test several questions against the same caller.

`memory_graph_slice` first marks values reachable without call matching, and `memory_allocation_roles` marks the layers each value could carry. A matched search can skip values and layers outside the relevant sets. Each search still checks the calls, returns and roles needed for its own answer. [Search and origin collection](../../src/engine/cleanup_findings.odin#L202) · [Visited states](../../src/engine/cleanup_state_set.odin) · [Slices and roles](../../src/engine/memory_overview.odin#L189)

## 3. Decide what happens to each allocation

`memory_overview` builds `o.allocations` in the same order as `idx.allocations`. For an allocation index `i`, `idx.allocations[i]` tells you where the operation happened and which values represent the allocator and storage. `o.allocations[i]` tells you which allocators can supply it and what happens on each traced path. Temporary search tables live in scratch arenas. The returned arrays live in the caller's allocator. [Overview builder and result types](../../src/engine/memory_overview.odin#L498)

### Identify the allocator

The builder creates a `Memory_Release_Group` for each candidate origin, including temp allocators, concrete arenas, the incoming context allocator, caller-supplied allocator parameters, custom interfaces and external library domains. Each group carries seed facts and an individual-free mode. A backwards ancestry search keeps an arena passed through several helpers together. An allocator parameter with no indexed caller can remain caller-supplied even when its declaration has a default. [Group construction](../../src/engine/memory_overview.odin#L521)

For each group, `memory_run_searches` runs a `Reach` task. `memory_origins` records which callers can supply the handle, and `cleanup_flow` follows its allocations to observed resets, stores, releases and results. A `Strict` follow-up omits allocations that record their own allocator. That answers a narrower question needed for releases of raw storage. A `Values` search finds results carrying memory from the plain context allocator. Retained groups become `Memory_Allocator` rows. The builder sorts by kind, label and site, using identity to break ties, and links custom allocators to their backing and internal allocators. [Allocator searches](../../src/engine/memory_parallel_searches.odin) · [Group membership and publication](../../src/engine/memory_overview.odin#L655)

Independent searches can run concurrently. `Memory_Search_Task` holds the query kind, seeds and owner. Each `Memory_Search_Result` occupies the corresponding task slot, so the builder can apply the results in group order. `memory_worker_plan` bounds concurrency by core count, available memory, estimated scratch space and the number of tasks. Large repeated allocator searches can use a compact `Memory_Allocator_Plan` of row offsets and arcs. Calls and search budgets still belong to the individual query. [Worker selection](../../src/engine/memory_workers.odin) · [Allocator search plan](../../src/engine/memory_allocator_plan.odin)

### Decide whether a release can retire the storage

`memory_release_effects` compares the groups whose storage reaches a release with the groups whose handle is passed to it. It considers whether the value records its own allocator and whether the allocator supports individual frees. `allocator_release_route` refines the result for wrappers and tracking allocators. The overview keeps both `release_effects` and `release_routes`, indexed by release, plus effects for individual allocator groups. [Release matching](../../src/engine/cleanup_free.odin#L34) · [Allocator routes](../../src/engine/allocator_interfaces.odin#L622)

| `Memory_Release_Effect` | How it affects the analysis |
| --- | --- |
| `Effective` | The operation can retire this storage. Its execution guard still determines which paths it covers. |
| `Possible` | The allocator, order or route leaves retirement uncertain. The release can contribute possible evidence. |
| `Rejected` | The operation cannot retire the storage on this path. A bulk-only arena's individual free is one example. |
| `Mismatch` | The identified allocator used for the release is incompatible with the storage's origin. |

`memory_release_origins` then asks which allocations those operations cover. It expands alternatives for returned values, resizes, container contents and loop-carried values. For effective releases it combines guards on the same procedure and value. Coverage can be definite if it holds whenever the allocation exists. A backward search for definite origins requires a known receiver. A second search admits conditional releases and ambiguous receivers as possible origins. This is why a call spelled `delete(state.cache)` can yield only possible release evidence for a store through another `State` pointer. [Release origins](../../src/engine/memory_fates.odin#L158) · [Receiver example and assertions](../../tests/memory_overview.odin#L93)

### Combine the evidence for one caller at a time

Three more backward searches find allocations that reach surviving persistent stores, escapes to code outside the analysis, or discarded results. A container entry known to have been removed contributes to the owner's store history, while the fate calculation uses surviving stores. A result with no indexed receiving call can escape the project. [Store, escape and discard searches](../../src/engine/memory_overview.odin#L874)

`memory_trace_outcomes` combines these answers for each candidate allocator. It tracks eight sets of frames, one for each question in `Memory_Fate_Trace`. These cover the allocator, competing allocators, owner, definite release, possible release, store, escape and discard. A frame records the invocation in which the corresponding fact held. [Outcome solver](../../src/engine/memory_fates.odin#L295)

1. Start in the procedure containing the allocation. `memory_terminal_fate` checks the available evidence in priority order. Temp storage yields `Temp`. For allocators that allow individual frees, definite or possible release takes precedence. Next come arena management, a surviving store and an escape. Caller-supplied storage can remain `Unresolved`. A known context or external allocation with no traced disposition can yield `Unreleased`.
2. If the answer still depends on the caller, visit the call sites that can enter this procedure. `memory_frames_at_call` narrows **all eight sets to the same call**. The solver binds the branch predicate, checks the selected call target and skips infeasible alternatives. Its queue tracks previously visited combinations of procedure, predicate, discarded call and frame sets, including recursive calls.
3. Emit a `Memory_Outcome` when the fate and required caller distinctions are settled. It carries the allocator index, fate and deciding call. A zero call identifies the allocation site itself. A retained `Memory_Call_Path` lets the evidence query follow the same chain. A discarded result can name the receiving call and `_`. When a relevant origin search stopped early, a would-be `Unreleased` result becomes `Unresolved`.

`loop_drop_sites` can identify an assignment that loses the previous iteration's allocation. `boundary_split_outcomes` can distinguish a library taking ownership (`Transferred`) from passing storage to code with unknown effects (`Handed_Off`). `memory_discarded_field` handles a narrower case where a local field comes back through a known call and is assigned to `_`. The builder can retain a possible unreleased alternative alongside a possible release or handoff when the apparent escape depends on an ambiguous receiver. [Loop drops](../../src/engine/cleanup_loops.odin#L380) · [Boundary outcomes](../../src/engine/memory_boundaries.odin#L266) · [Discarded-field check](../../src/engine/memory_fates.odin#L116)

The builder sorts outcomes by allocator, fate, call and boundary. `Memory_Allocation.fate` is their common fate, or `Mixed` when they disagree. `memory_name_results` traces the receiving result of a mixed allocation so a warning can point to the relevant assignment. In `frame`, the allocation that supplies `state.title` is temp-managed. The store still matters to the owner analysis below. [Outcome assembly and naming](../../src/engine/memory_overview.odin#L940)

## 4. Turn outcomes into owners, findings and procedure summaries

### Owners answer a different question from fates

An allocation has one or more outcomes. An owner is a persistent **slot** that may receive many allocations. To build `Memory_Owner` rows, the engine inverts the allocator groups' store lists, groups by `cleanup_inventory_slot` and records each store once. `memory_owner_releases` traces from each relevant store and release back to candidate allocations. `memory_owner_fates` then tests whether the store, allocator and release can agree on a caller. This avoids treating a shared field name as proof that two operations act on the same object. [Owner construction](../../src/engine/memory_overview.odin#L1031) · [Release matching for owners](../../src/engine/memory_overview.odin#L281)

`memory_owner_status` combines the allocator kinds, definite releases, possible releases and stores lacking a traced release. The same owner can have both released and unreleased stores (`Partial_Release`). An owner holding temp memory gets `Temp_Escape`. In the fixture the allocator row identifies the temp string, the `State.title` owner row identifies the field, and a `Memory_Warning` points to the store that connected them. [Status rules](../../src/engine/memory_overview.odin#L1288) · [Fixture warnings](../../tests/memory_overview.odin#L97)

### Check ordering, handoffs and borrows

| Question | Procedure and algorithm |
| --- | --- |
| Does this procedure use or free storage after a release? | The local pass groups effective releases and relevant reads by procedure. `memory_target_guard` matches values or backing alternatives. `memory_runs_after` checks execution order, compatible branches and exits. The pass intersects the guards and also checks for a release on an earlier loop visit. It keeps the strongest finding per loop-normalized site and warning kind. [Local hazard pass](../../src/engine/memory_overview.odin#L1079) |
| Can the two events occur across synchronous calls? | `memory_order_hazards` narrows candidates to allocations that can reach a release. For each candidate it follows calls and replays the relevant invocation chain, checking aliases, guards and event order before retaining the witness steps. The budget applies per allocation. [Cross-call ordering](../../src/engine/memory_order.odin#L421) |
| What happens after a thread or callback receives storage? | `memory_async_lifetimes` relates the handoff and target activity to evidence of completion, cancellation or retirement. A `Memory_Async_Lifetime` can record an open handoff, completion, possible overlap or retirement before handoff. Its steps also identify the procedures involved. [Asynchronous lifetime analysis](../../src/engine/memory_async.odin#L592) |
| Is a slice or pointer still valid at the access? | `memory_borrow_lifetimes` follows the borrowed value back to its storage, then checks the access against compatible invalidating events, including a backing move, release or scope end. A `Memory_Borrow` keeps the use, owner and supporting steps. A warning can refer back to that row. [Borrow analysis](../../src/engine/memory_borrows.odin#L300) |

Finally, `memory_overview` groups operations by procedure into `Memory_Procedure`. Each row records local allocations, effective and possible releases, parameters freed, indirect calls, boundary effects and async rows. A caller can also have a `call_results` row for a mixed allocation created in a callee. If an unmatched result carries plain context memory out of a procedure with no allocator parameter, the builder emits a `Context_Result` note. It sorts the warnings, counts distinct allocation source locations and records incomplete searches. [Procedure summaries and final counts](../../src/engine/memory_overview.odin#L1191)

`Memory_Overview` holds the resulting `allocations`, `allocators`, `owners`, `procedures`, `warnings`, `borrows` and `async_lifetimes`, plus allocator bookkeeping and limit flags. A `Memory_Allocation` stores its allocator kinds in a `bit_set[Memory_Allocator_Kind]` and its outcomes in a dynamic array. Most relationships use integer indices. For example, `owner.stores` indexes **`Cleanup_Index.stores`**, while `owner.allocators` indexes **`Memory_Overview.allocators`**. Keep the index and overview from the same build. [Published types](../../src/engine/memory_overview.odin#L15)

## 5. Read the map, rows and evidence

The Map uses three counting units. A **source site** is a distinct allocation expression. A **modeled instance** is an indexed visit to that expression. An **outcome** is one recorded fate for that instance and its allocator or caller. For example, two calls to a helper can distinguish outcomes for the same indexed allocation. All three counts describe the source analysis. [Map aggregation](../../src/app/memory_map.odin#L111)

`build_memory_map` ranks allocators by outcome count and groups the remainder when there are more than eleven eligible allocators. For every outcome it appends a `Memory_Outcome_Ref{allocation, outcome}` to the source card's list for that fate. Those lists back the **solid links**. The builder separately inverts each allocator's store list and counts each matching store once per source card. Those records back the **dashed links** to owners. In `frame`, you can follow the temp allocator's outcome link to *Temp-managed* and its store link to `State.title`. They answer different questions about the same storage. [Map records and links](../../src/app/memory_map.odin)

On **Overview**, `memory_section_counts` counts findings and records in the active view. `memory_list_prepare` builds `Memory_List_Row` entries when a section is first displayed. Warnings on the same source line can merge when kind, procedure, related site and title agree. The row retains the member indices so its details can show individual caller paths and loop visits. That is why the Warnings tab count can exceed the number of visible rows even before filtering. [Section counts](../../src/app/memory_scope.odin#L61) · [Row construction](../../src/app/memory_filters.odin#L111)

| Section | What selecting a row reveals |
| --- | --- |
| Warnings and Notes | A `Memory_Warning` points to a primary site and, when available, a related site or outcome. The UI places ineffective releases, possible releases and missing allocator-parameter notes in **Notes**. `memory_finding_level` labels missing releases and temp escapes as possible hazards. |
| Allocators and Owners | An allocator lists its allocations, resets, stores, effective releases and capabilities. An owner lists the stores into one slot and their definite, possible or missing release evidence. |
| Procedures | Local allocations and releases, parameters freed, distinguished call results, indirect calls, async lifetimes and boundary operations. |
| Borrows and Types | A borrow row links a use to backing storage and any invalidation. The Types section uses `idx.type_memory`. Its `Memory_Type_Index` joins `Memory_Record` and `Memory_Type_Field` rows to concrete field writes and releases. |

`memory_detail_sites` resolves the selected indices into source sites for the lower panel. The inspector can open the source span or the corresponding procedure graph. [Detail rendering](../../src/app/cleanup_review.odin#L1093) · [Type records](../../src/engine/memory_types.odin) · [Graph navigation](../../src/app/memory_graph_path.odin)

### How a selection becomes a source path

`memory_evidence_index` organizes the index and overview for repeated queries, including observations by value, allocator membership, call targets and reset candidates. A `Memory_Evidence_Selection` supplies a kind and index, plus an outcome index where needed. `memory_evidence` dispatches to the query for that selection. For an allocation outcome, `evidence_for_outcome` binds its saved caller chain, looks backwards for the allocator, then follows the allocated value forward toward the selected fate. [Evidence types and lookup](../../src/engine/memory_evidence.odin) · [Outcome reconstruction](../../src/engine/memory_evidence.odin#L751)

The result is a `Memory_Evidence` with ordered `Memory_Evidence_Step` records. Each step names the operation, site and call. A stop reason explains how far the path went, for example `Complete`, `Shared_Storage`, `Opaque_Call` or `Search_Limit`. During the overview build, `memory_collect_allocator_lifetimes` runs this query for temp- and arena-managed outcomes and retains the `Memory_Lifetime_Evidence` endpoint. Its state distinguishes a traced reset, a conditional reset, no match and an incomplete search. The inspector reconstructs the full path when requested. [Lifetime collection](../../src/engine/memory_evidence.odin#L1183) · [Lifecycle display](../../src/app/memory_lifecycle.odin#L208)

### Reviewing a reset or changing scope

**Arena resets** starts at the other end of the example. Selecting the deferred `free_all` asks `cleanup_findings` for that reset's allocations, references still in scope and possible later uses. It runs `cleanup_query` for the reset and, where available, for projections at synchronous callers using their actual allocators and bindings. In `frame` the result includes an `At_Reset` finding for `state.title`. [Reset queries](../../src/engine/cleanup_findings.odin#L680) · [Fixture assertions](../../tests/memory_overview.odin#L34)

From an Overview detail, `memory_reset_evidence` starts with a particular allocation, store or release. It narrows the candidate resets by allocator membership and checks each for a confirmed or possible match. [Subject-specific evidence](../../src/engine/cleanup_findings.odin#L761)

Changing **Scope** projects the whole-project analysis onto a procedure, package or call subtree. `memory_scope_build` gets reachable procedures and calls from `memory_reach`. `memory_project_scope` keeps outcomes in scope and checks evidence for outside allocations whose values enter it. The scope worker builds a map for the projection, and `service_memory_scope` installs it when ready. The full results remain available when returning to project scope. The **Handoffs** and **Invalidation** pages have their own panels for inspecting transfers and invalidating events. [Scope worker](../../src/app/memory_scope.odin#L85) · [Projection algorithm](../../src/engine/memory_scope.odin#L153) · [Page dispatch](../../src/app/cleanup_review.odin#L1258)

## Loading and refreshing the overview

The toolbar, View menu and project Explorer can request a Memory overview tab. The editor reuses an existing tab or opens a new one on **Map**. With preload enabled, `service_memory_preload` also drives the build after a project opens. Both the frame service and the active tab call `prepare_cleanup_review`, which waits for syntax, checks the catalog and test setting, and starts or polls a `Cleanup_Review_Build`. The worker publishes stage and progress counts through a mutex-protected `Memory_Progress` snapshot. [Tab handling](../../src/app/editor_tabs.odin#L468) · [Preload](../../src/app/background_memory.odin#L47) · [Job lifecycle](../../src/app/cleanup_review.odin#L257)

| What `cleanup_review_worker` finds | What it does |
| --- | --- |
| A complete, matching disk cache | `memory_cache_key` covers the project, source contents, ordered declarations, target, settings, test mode and compiler identity. `load_memory_cache` checks the manifest and parts and restores the index and overview. The worker rebuilds the evidence lookup and map. |
| A previous generation with a different key | `memory_prepare_increment` reads compatible dependency records into a `Memory_Increment`. A verified change confined to trailing blank lines or ordinary whole-line comments can reuse the complete result. A semantic edit builds a current index. `memory_leaf_body` can replay an eligible procedure's effects, `memory_walk_restore` checks the inputs a saved search consulted, and `memory_procedure_lookup` checks a saved outcome query. Failed checks fall back to computation. |
| A fresh build | `build_cleanup_index` collects and links the facts. `memory_overview` derives the outcomes and prepares the evidence lookup. `build_memory_map` groups the published records for display. |

For a writable cache miss, `save_memory_cache` writes the index, forward graph, backward graph, overview and dependency records before publishing the `memory.bin` or `memory-tests.bin` manifest. A separate `Memory_Row_Image` can retain immutable graph rows across refreshes when the editor is built with `ODVISER_MEMORY_ROWS`. Resident row reuse is opt-in for a normal editor build. [Worker](../../src/app/cleanup_review.odin#L112) · [Disk format](../../src/engine/memory_partitions.odin) · [Incremental dependencies](../../src/engine/memory_incremental.odin) · [Resident rows](../../src/engine/memory_rows.odin)

On a guarded local build, `publish_memory_sites` can make allocation locations available as soon as linking finishes. It verifies the source snapshot, checks each span against its catalog file and keeps the first `Memory_Source_Site` per location. `current_memory_sites` rechecks the catalog, test setting and source guard before display or navigation. This lets the user open Source while outcomes and warnings are still being computed. [Early site publication](../../src/app/memory_sites.odin)

Before installing local results, the worker checks the sources again. A stale snapshot triggers a refresh, and a superseded job is stopped. `prepare_cleanup_review` transfers the completed index, overview, lookup and map to `Cleanup_Review_View`, rebinds the lookup's pointers to those installed values, restores a matching site selection and computes the section counts. [Source verification and publication](../../src/app/cleanup_review.odin#L257)

## What a partial result means

A fate describes the evidence found for a particular outcome. Completeness describes how much the search could check. A witnessed release can remain visible even if the ordering search for later uses exhausts its budget. Conversely, `Unreleased` means the analysis traced no release on that outcome. The UI presents it as a possible hazard. [Finding levels](../../src/app/memory_filters.odin#L69) · [Completeness by outcome](../../src/app/memory_assessment.odin)

| Where precision can end | How the result records it |
| --- | --- |
| Matched reachability or caller tracing | `cleanup_flow` normally processes up to 8,000,000 queued path states per search. A limited origins query marks its `Cleanup_Origins`. The caller trace can emit an `Unresolved` outcome with `limited=true`. |
| Receiver, guard or index construction | Uncertain receivers can retain a shared-field alternative. Exhausted condition budgets can produce `GUARD_UNKNOWN`. `memory_index_incomplete` gathers flags for receiver, allocator, reset, return, handoff and type resolution, conditions and cancellation. |
| Ordering, loops, containers, borrows or ownership | An allocation can carry `order_limited`. The overview counts allocations with partial ordering, launches with partial async evidence, partial borrow and ownership rows, and summarized loops. The index tracks container approximations per procedure. |
| An individual evidence path or scope | A witness can end with a stop reason or an incomplete lifetime endpoint. A scope projection has its own `incomplete` flag when it cannot check all candidate paths. |

**Partial analysis** in the Overview list shows the applicable limits for the current view. [Flow limit](../../src/engine/cleanup_findings.odin) · [Guard and receiver budgets](../../src/engine/cleanup_budgets.odin) · [Limits panel](../../src/app/memory_filters.odin#L495)

For additional worked cases, the verification guide links the allocator, release, ownership, borrow and async fixtures to the behavior each test checks. [Memory overview verification](testing/memory-verification.md) · [Running the analyzer baselines](testing/memory-baseline.md)
