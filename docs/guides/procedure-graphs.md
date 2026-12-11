# Reading a procedure graph

To read a procedure, ask which statement runs next. Follow an execution wire to the next statement. At that statement, trace each value input backwards to see where its operands come from. You can use this reading order on both a graph you authored and a graph Odviser built from source. [First walkthrough](../code/README.md)

## Follow a branch that changes a local

Open `branch_assignments` in the [assignment examples](../../tests/fixtures/assignments/main.odin). It accepts a path, substitutes `"."` if the path is empty, calls `consume_path`, and returns the path. Follow the execution wires through the diagram.

```mermaid
flowchart LR
    Entry["Inputs"] --> Init["Declare data_root from input"]
    Init --> Check{"Is data_root empty?"}
    Check -->|True| Set["Assign a dot to data_root"]
    Check -->|False| Use["Call consume_path"]
    Set --> Use
    Use --> Done["Return data_root"]
```

Trace it twice. With `"cache"`, the False wire goes straight to the call. With `""`, the True arm updates the local before reaching the same call. The call is the **join**, the first statement shared by both continuing paths. The Branch stores that node's ID. When generating an authored branch of this shape, `emit_scope` emits the arm up to its join, then emits the call once in the parent scope. An arm that returns ends there. The engine tests compile both paths and check the value received by the shared call. [Branch model](../../src/engine/branches.odin) · [Code generation](../../src/engine/generate.odin) · [Join tests](../../tests/branch_joins.odin)

## Know which value a wire carries

| On the canvas | Meaning at the consuming statement |
| --- | --- |
| **Inputs** | A value output refers to the named procedure parameter. The engine checks that a later local with the same name hasn't hidden it. |
| **Call result** | The result of a specific call. The generator gives it a temporary, so two downstream consumers can use the result of one execution. |
| **Store** | A declaration or assignment writes a value when execution reaches it. Reading its value output later yields the variable's value at that later point. |
| **Read / Declare** | Read refers to an existing binding. Declare introduces typed, zero-initialized storage. An address Read of an addressable local supplies a pointer for a call such as `mutate(&local)`. |
| **Literal / Operator** | A value computed where it is needed. A linked operand takes precedence over its saved inline default. Removing the wire reveals the default again. |

A **binding** is the particular declaration a name refers to. In the [dataflow example](../../tests/fixtures/dataflow/main.odin), `main` declares `selected_path`, then declares another variable with the same name inside an `if`. The inner call to `consume` sees `"fallback"`. The following call outside the branch uses the original binding. Branch arms and loop bodies have their own scopes. For a range loop the index belongs to the body. [Binding resolution](../../src/engine/variables.odin) · [Parameter wires](../../src/engine/parameter_inputs.odin) · [Address Reads](../../src/engine/read_nodes.odin)

## Follow a memory lifetime

In **Source**, turn on **Memory** and click inside a procedure. In **Visual Code**, open a procedure body and click **Memory** in the graph header. In both views, the **Memory lifetimes** tab opens in the bottom pane. You can switch to **Source**, **Diagnostics**, or **Output** and return to the same step while memory highlighting stays active. Choose **Exit memory** beside the **Memory mode** banner to return to normal browsing.

The timeline shows one bordered row per tracked storage location and one column per step. The highlighted column and summary show what happens at the selected step. Solid teal spans show a traced lifetime, lavender marks storage already present when first observed, and dashed amber spans indicate uncertainty. A filled square marks the start, an outlined square marks a reference, and a coral cap marks an end such as release or scope exit. A chevron means the analysis traced no end on that path. Coral and amber exclamation marks distinguish traced and possible uses after the lifetime ends. Storage names and step headings stay visible as you scroll. The arrow buttons move the selection through the trace.

In **Visual Code**, click a lane at a statement to select its graph node. The Inspector shows the storage state and known references **after** that statement, together with the source excerpt. **Pin lifetime for comparison** keeps the row at the top while you select a second one. You can also select a node and click **Follow memory**, or click a value socket while Memory is open. Both actions select the **Memory lifetimes** tab. **Events on nodes** shows operation labels on the canvas.

Try `set_status` in [memory.odin](../../src/app/memory.odin). Select the release of `a.status_owned` and compare its row with the allocation named `next`. At Exit, the local name has gone out of scope and both editor fields refer to the new text. The previous value of `a.status` depends on the caller.

Select a **Branch** or **Switch** column and choose an arm in the Inspector. A **Loop** column offers feasible visit counts, including **Skip loop** when the body can be skipped. Steps and storage lanes identify the visit that created each allocation. A label such as **iteration 3+** represents all visits from the third onward. The drawer reports when that grouping or a complex condition makes the exact path uncertain. Opening a loop outcome from the overview selects its visit on the graph. Deferred operations, including temp guards, appear at the scope exit that executes them.

The drawer uses the project overview’s allocation sites, call outcomes, release effects and scoped reset evidence. The Inspector shows the allocator and the caller for the selected instance. Opening a graph from an overview outcome keeps that instance selected. Changing arms shows what happens to it along the chosen path. A callback handoff can lead to a release in the callback, with uncertain timing in the registering procedure. Authored graphs use the same analysis on their in-memory generated source. Stack cells and local names follow lexical scope.

## See where a project's memory lives

Opening a project starts loading **Memory overview** in the background. The top toolbar shows indexing, cache loading, and allocation analysis as they run. Click **Memory overview** at any time to open or return to the tab. To load it on demand, clear **Edit → Settings → Load Memory overview when a project opens**.

To choose which sources Odviser analyzes, right-click a file or folder in **Source Explorer** and choose **Exclude from analysis**. The row turns grey and shows **(excluded)**. An excluded folder represents its whole subtree. Choose **Include in analysis** on that row to restore it. Exclusions you previously set on individual files still apply when you restore their parent folder.

For scattered test files, enable **Source Explorer → Filters → Exclude test files from analysis**. Odviser recognizes Odin’s `#+test` file tag and test filenames such as `foo_test.odin` and `foo_test_windows.odin`. It also treats project packages under `test`, `tests`, or `fixtures` as test code unless an active production file imports them, directly or transitively. An imported package's own test files still follow the test setting. The **Test files** display checkbox lets you see the grey test rows. Change scope to rebuild the catalog and recalculate an open Memory overview. The same scope applies to declaration search, relationship and procedure graphs, and the read-only `--index` command for that workspace. Odin compiler builds still use the project's normal sources.

The first analysis saves the static findings and their evidence graph in the background. Reopening the tab or restarting Odviser reuses them after checking the indexed sources and build configuration. Editing, adding, or removing an indexed Odin file triggers a fresh analysis. Changing the target or defines does too. The **Include tests** setting has its own snapshot for each choice.

The project’s `.odviser/cache` holds the snapshot. Odviser rebuilds a missing or damaged snapshot on the next open.

### Follow ownership through a channel

Open **Memory overview → Handoffs** and use **Choose channel** to select the queue. Follow the top row from sender through queue to consumer. The lower branches show sender cleanup after failure, queue shutdown, and consumer discard or cleanup. **Same worker** switches between channels connected through a resolved worker routine.

Select a stage, then a transition. The Inspector opens the statement in Source or Visual Code. When a conclusion uses two statements, the supporting link opens the other one, such as the clear after a move, the allocation inside a copy helper, or the release inside a cleanup helper.

A send copies the Odin value into the channel. Its fields can still point to different kinds of storage. **Borrowed scratch** follows the originating allocator's lifetime. **Independent copy** identifies the particular storage copied. **Transfer existing storage** shows an assignment and the clearing of the previous holder. The view also distinguishes freeing buffered payloads from closing or destroying the channel.

Routes group uses of a declared channel field across possible runtime instances. A dashed branch has no traced transition. **Unresolved** rows identify where evidence ends, including a missing receiver, untraced shutdown cleanup, or cleanup retained by the sender.

The [parcel depot fixture](../../tests/fixtures/memory_handoff) demonstrates these transitions.

### Choose a memory scope

Both views cover the whole project until you choose a scope. Click **Scope** on **Map** or **Overview** to open the **Memory scope** dialog. **Showing now** names the scope in effect. Choose what to limit the results to:

- **Entry procedure** includes the selected procedure and the calls reachable from it.
- **Package** includes procedures declared in the selected package.
- **Call subtree** starts at a particular call site and follows its callees. Use the file, line and column to distinguish calls to the same procedure.

Entry procedures begin with **Starting points**, which no other project code calls, ordered by how many procedures they include. The rest are grouped by package, and calls are grouped by the procedure that makes them. Each row shows how many procedures the scope includes and how many allocation source sites those procedures contain. Search by name or source location.

Select a row to preview it, then click **Show this scope** to apply it to both views. Double-clicking a row applies it directly. In the search field, Enter selects the first match and a second Enter applies it. A large project can take several seconds to filter. The dialog shows the progress, and **Cancel** or another selection stops it. **Show whole project** restores all indexed results.

Counts, percentages, detail rows and exports use outcomes for the selected scope. A value can cross the boundary. Its origin, transfers and cleanup can appear as **Outside scope** evidence without adding unrelated work from those procedures. In the [scope fixture](../../tests/fixtures/memory_scope/roots.odin), selecting `app` shows one released result. Selecting `benchmark` shows one result with no traced release. Selecting the shared `create` procedure shows both outcomes for the same allocation.

**Uncertain reach** lists indirect calls with incomplete target information. Select one to inspect its source. Known targets are included. **Partial scope** means the search for related values reached its limit.

### Read the memory map

The overview opens on **Map**. **How to read the counts** explains the units. A source site is an allocation expression, a modeled instance is an analyzed visit to it, and an outcome is one recorded result for that instance. Different callers, allocators or alternative paths can produce several results. A stop reason explains where the evidence trail ends. Runtime allocation frequency and byte totals require measurements.

- **Allocators** sit between outcomes and owners. Each card counts its distinct source sites, modeled instances and outcome records. Smaller allocators share a card. A site or instance can appear under several allocators and counts once within a group.
- **Allocation outcomes** on the left show each fate's count and share of all outcomes. **Largest contributor** names the procedure containing the allocation expressions that contributed the most records to that fate. Its denominator is the number of outcomes with that fate. Ties are labeled. The two allocator-managed cards count matching resets on the selected caller/allocator path. **Reset traced** includes a matching destruction or scoped region end. **Conditional reset** means the allocation can exist while that reset is skipped. **No matching reset** means the search finished without finding one on that path. **Search stopped early** gives the reason, such as shared storage or a search limit. Select a card or weighted edge, expand an evidence group, and select an outcome to see its source in Lifecycle. JSON and Markdown exports include the same classification and link to the reset operation when traced.
- **Fields and globals receiving stores** on the right counts indexed writes to each owner. A fixed-width dashed link shows writes where the analysis traced the stored value back to the connected allocator or allocator group. A write can appear on several links if several allocators reach it. Selecting the owner counts that write once.

Solid lines connect allocators to outcomes. Their width scales with the number of matching outcome records. Hover a link for the evidence connecting its endpoints, or click it to inspect one row per matching record. Grouped cards and their links show only their members. Select a row to see its **Lifecycle** and open it in a graph. **Return to overview** comes back to the map with the same selection. Individual allocator and owner cards also link to their full **Overview** details.

Choose a section according to the question you want to answer.

- **Warnings**, most serious first:
  - a use of memory after it is released
  - memory released twice
  - a release with a different allocator than the one that allocated it
  - temp memory stored in a field, global, or container that outlives the frame
  - an allocation for which the selected path has no traced release
  - a field or global holding context allocator memory that no `delete` or `free` releases
- **Allocators** lists concrete arenas, thread-local temp storage, the context allocator, and caller-supplied allocator parameters. When the index has no caller for a parameter, its row names the procedure, parameter, and declared default. An indexed call that supplies or omits the argument establishes the allocator for that call. A worker’s default temp row identifies its launch site.
- **Owners** groups stores by field or global. Each release listed in Details can reach an allocation held by that owner through compatible calls. When a delete covers only part of the stored context allocator memory, the row shows a partial release and the warning identifies the affected stores.
- **Procedures**: what each procedure allocates and releases, which parameters it frees, and whether it returns allocated memory, takes an allocator, or uses temp memory.
- **Notes** explains unsupported or uncertain individual frees and identifies procedures that return context-allocated memory without taking an allocator parameter.
- **Borrows** shows where a pointer, slice, string or container element gets its backing storage, what may invalidate it, and which access uses it. Search all three source locations or group by **Backing allocation**, **Invalidating event**, or **Use site**.
- **Types** lists fields with lifecycle evidence. Select a field to inspect construction, storage, ownership flags, allocator and cleanup sites. Follow individual instances when a type has several valid lifecycles. An embedded record can have unresolved ownership even when another field has a traced destructor.

Select **What becomes invalid here?** on a release, reset, scope exit, or possible move. You can also choose a source operation directly on the **Invalidation** tab. The diagram connects each traced reference to its first later access on a compatible path. A reference with no later access still appears when its binding was traced at the event. Select a card or evidence row to inspect its source. A line above the diagram says how many references point into the retired storage and names the first one used afterwards. When the operation only runs under a condition, the line before it names the test, such as **This operation runs only when count > 10.**

An independently cloned string or slice has its own backing allocation. The view links the clone to its own observed access and release, and identifies a clone covered by the same allocator reset. Copying a slice descriptor or storing it in a field keeps the address, without extending the backing allocation’s lifetime. A resize can move the backing on success. An in-place resize preserves the address.

Search within a section by symbol, file or displayed finding. Outside Borrows, use **Package** or **File** to group results. Warnings also group by **Finding kind**, with the most severe kinds first. The counter uses the same unit as the section tab. Warnings and Notes count findings, for example **491 / 491 findings · 77 rows**, because one row can hold several findings at a statement. Other sections count rows. Returning from a graph restores the search and selection.

A finding repeated at one statement, such as on each visit of a loop, is one row with a count, for example **3 loop visits**. Selecting it opens the first occurrence. When the repeats reach the statement differently, for example through two callers or at two places on the line, the row counts them as paths, for example **4 paths**. Its details list them under **Paths**, each named by its column and the calls closest to the finding. Choose one to see its own Lifecycle and review it. When two rows share a title and a line, each row names the release it follows.

**Evidence** filters warnings by how far their evidence path reaches. **Reaches its end** keeps findings whose path ends at a traced release, reset or inferred drop. **Trace incomplete** keeps findings whose path stopped early, and each row names why, for example *search limit reached* or *opaque call*. The first use traces every warning once. When some warnings are confirmed, **Hazards** also filters by **Confirmed** or **Possible**. When all of them are possible, that control is hidden and a note says so.

**Confirmed hazard** means Odviser traced the invalid operation on the selected path under its model. **Possible hazard** includes conditional releases, possible overlap with a worker and inferred drops after the last supported reference. **Informational note** describes behavior such as a rejected individual free. Under its title, a warning says what goes wrong in terms of the code, for example *State.title keeps a pointer into temp memory. The deferred free_all(context.temp_allocator) at frame.odin:10 retires it when frame returns, and State.title then points to freed storage.* Select **Partial analysis · show limits** for project-level limits. On the graph, read the stop reason on the final step. An opaque call, shared storage or a work limit can leave the rest of a lifetime open.

Select a row to list its source sites below. Drag the divider above the details to resize them. Each page keeps its own position. List pages start split evenly, and the Map keeps most of the height. Double-click the divider to restore the default. Select a site to see its source in the Inspector. A reset site also offers **Review this reset**, which opens it on the **Arena resets** page.

When the selection belongs to an allocation, the Inspector also shows **Outcomes at this site**. One source line can run many times. Each analyzed run is an *instance*, for example one per loop visit. What happens to an instance for one caller and allocator is an *outcome*. The table has a row per caller, written `procedure:line`, or **At the site** when the allocating procedure decides the outcome itself. It has a column per allocator. Each cell has one chip per instance, colored and named by its outcome, such as **Released**, **Conditional reset** or **No release**. The current outcome's row and column come first and its chip is outlined. Then come the callers whose memory fares worst. Click a chip to follow that outcome: the details below show its **Lifecycle**. Large sites list twelve callers until you choose **Show all callers**.

Selecting a warning, an owner's store, or a specific allocation outcome draws its **Lifecycle** next to the source sites, or above them in a narrow panel. Each lane is one procedure. Each node is one step on the path, in execution order: allocation, call argument, return, call result, store, release, use, or inferred drop. A colored stripe marks steps that start the memory (green), end it (red), reference it (violet), or leave it uncertain (amber). An **if** badge marks a conditional step. The last node states how the path ends, for example **Individual release traced**, **Store traced**, **No release traced**, or **Opaque call**, together with the outcome. When a path starts with a chain of calls that only carry the value down from an entry point, the chain folds into one **Called from …** node. Click it or **Show call chain** to see every call. Click a node to show that step in the Inspector. Double-click it to open the exact site. In **Edit → Settings**, **Open memory sites in** defaults to **Source** and remembers your choice if you switch it to **Visual Code**. Scroll the wheel to move along a long path.

**Last supported step** opens the exact file, line and column where the evidence ends. The reason distinguishes an unresolved target, unknown foreign effects, an ambiguous receiver, uncertain asynchronous ordering and a search limit. A procedure drawer can run out of background search budget while a selected Lifecycle still reaches its endpoint. Open the individual outcome to inspect its own trace.

Each endpoint describes one path. For example, in the [branch fixture](../../tests/fixtures/memory_stops/cases.odin), a free when `success` is false says nothing about the other arm. Expand **Compare paths for this caller and allocator** to see the store when `success` is true. An unavailable comparison leaves that alternative unresolved.

When a release is possible, Lifecycle names the reason the selected witness supports. A branch can skip cleanup, the allocator can make an individual free depend on allocation order, or the release operand can point to a different object. **Summarized loop visits** identifies an iteration that also represents later visits.

Expand **Compare paths for this caller and allocator** to compare endpoints for the same modeled allocation. For a guarded release, Lifecycle can follow the opposite arm and show the first differing condition, its source line, and the result on either side. **Follow other path** opens that witness. A stored value, an inferred drop, an opaque handoff, and an incomplete search have distinct endpoints. Existing alternatives from the same caller and allocator are also available, including success and failure outcomes supplied by an API contract. The map continues to count the original outcome records.

To follow one allocation across procedures, select a warning, an owner's store, or a specific allocation outcome and open its code from the Inspector. **Open source** highlights the recorded line. **Open procedure in Visual Code** centers the graph on the node for that source span. Use **Previous step** and **Next step** in the Inspector to follow the same value into a callee, back to the receiving call, or through a callback. The Inspector identifies the caller and allocator. At an uncertain endpoint it shows what prevented the trace from continuing. Under **Lifecycle**, the Inspector lists every step of the path grouped by procedure. Click a step to jump to it.

The graph marks the path inside the procedure. Each node that holds a step gets a numbered badge in the step's color, for example **9, 16–17** when one call passes the value in and later receives it back. The current step's node has a ring. Consecutive steps are joined by emphasizing the graph's own link, or by a separate wire when no link connects them. A note in the corner says how many of the path's steps are in this procedure. In the **Memory lifetimes** tab, the path's own storage comes first and reads **On the selected path**, even inside a collapsed arena group, and branches follow the arms the path takes.

Each path tab remembers its step. **Return to overview** restores the originating row and the current position on the path. Reopening the path resumes there. Selecting a different outcome opens its own path, even when it uses the same procedure or allocation expression.

Select an allocation or store to see which resets can retire its memory. Temp-escape warnings and unsupported-free notes open this evidence for the affected value. **Matching resets** identifies a reset traced to the same allocation in execution order. **Possible resets** covers cases where a condition, call order, or allocator identity leaves the outcome uncertain. The allocator row itself lists the allocator’s full reset inventory.

An allocation site can have different fates across calls. The allocator details show the outcomes for that allocator. Procedure details group the site under each observed fate and identify the calls that distinguish them. A caller-specific warning links the call and the allocation expression. For example, if a caller invokes a string-cloning helper twice and deletes only the first result, the second call shows the unreleased string. A field that receives both temp and heap storage can have both a temp-escape warning and a missing heap release.

- **Temp-managed** and **Arena-managed** identify the allocator lifetime. Select an outcome to see its reset evidence.
- **Released** means a reachable individual release uses an allocator that supports it. This includes buddy allocations. A dynamic arena rejects an individual free, so the allocation stays in its arena and a subsequent read or write remains valid until reset.
- **Possibly released** means a branch condition, the supplied allocator, or allocation order can determine whether the free takes effect. Odviser lists possible releases in the procedure details.
- **Stored in a field or global**: listed under its owner instead.
- **Passed to code outside the analysis**: given to a call with unknown effects, or returned out of the project.
- **No release traced** identifies the last supported reference to an allocation. The graph can end at **Inferred drop**.
- **Unresolved** means Odviser could not establish an outcome. For example, an unused allocation from an unidentified allocator has no known release contract.

In a variadic call such as `fmt.aprintf("%v %v", a, b, allocator=pool)`, the result uses `pool`. Omitting the named argument uses the declared default. A record literal passed to a procedure takes its declared parameter type, so a callback stored in a provider field can carry the caller’s allocator into the implementation.

A deferred cleanup uses the values on the exit that executes it. For example, `defer if !committed { rollback() }` can run on an early return before the commit. The overview retains that path alongside a successful return that skips rollback.

For a map, `delete(m)` asks the map’s recorded allocator to free its backing storage. Keys and values have their own lifetimes. In `for k, v in m`, deleting `k` targets the key’s storage, while deleting `v` or `m[k]` targets the value’s storage. Each release depends on the allocator for that storage. `delete_key` removes an entry and returns its key and value. On replacement Odin retains the existing key. A separately allocated but equal key keeps its own lifetime. When equality is unknown, the overview can show several possible entries. Clearing or removing an entry changes membership. Release of the removed value or anything it owns requires separate evidence.

Odviser follows a free inside a helper back to the argument and allocator at the call site. For example, `item_destroy(item)` counts as a release of `item` when the allocator accepts the free. Deleting a `[dynamic]string` targets the array’s backing storage. To release its strings individually, range over the array and delete each owned string with its allocator. Use-after-release and double-release checks follow the value through field aliases, record copies and synchronous calls. A release in one helper can reach a later read in a sibling call on the same receiver. Code after a `return`, or after `break` or `continue` in the rest of a loop body, does not follow a release made before it on that branch.

Open the [memory overview fixture](../../tests/fixtures/memory_overview/frame.odin) as a source project for a worked example. `frame` stores a `fmt.tprintf` result in `state.title`, appends a temp string to `state.names`, and uses one as a key in `state.lookup`. All three are listed as temp escapes. `state.label` holds `aprintf` memory that no procedure frees. `build_label` is listed under **Notes**, but `identity` is not, because it only returns the memory it was given. The [release fixture](../../tests/fixtures/memory_release/release.odin) shows each release warning, and the constructor and destroy pairs that produce none.

In the [conditional release fixture](../../tests/fixtures/memory_conditions/review.odin), `release_if(p, false)` leaves the caller’s allocation live. Passing `true` releases it. Passing an unknown flag produces a possible release, and a later read on that path can produce a possible use-after-free warning. The review selects `when` arms using the catalog’s target and build defines. An unresolved compile-time condition leaves both arms eligible.

For a pointer to a dynamic array, `delete(array^)` passes the descriptor by value and frees its backing storage if the allocator accepts the free. The caller still owns the descriptor. Writing `array^ = nil` clears it, including for anyone holding another pointer to that descriptor. A copied array, a saved slice, and a pointer to an element retain the old backing address. Accessing an element through them can produce a warning linked to the delete. A separately heap-allocated descriptor has its own lifetime and release site. The [descriptor fixture](../../tests/fixtures/memory_descriptors/arrays.odin) shows each case.

### Compare a prediction with a run or record a review

A toolbar below the **Map** and **Overview** tabs holds **Scope** and **Uncertain reach** when applicable. **Overview** also includes **Runtime observations** and **Review and export**. The buttons start at the left and wrap as the window narrows. The Overview actions use shorter labels when space is limited, and the section tabs can become a dropdown.

Choose **Runtime observations** to import a snapshot from one tracker at one checkpoint. Select an observation for its source match, pointer and static comparison. Two outstanding blocks can match the same graph node. A block can also be outstanding before its eventual release. A site with no matching record has unknown execution coverage. [Capture instructions and format](tracking-snapshot.md)

Select a finding, choose **Review finding**, enter a reason, then choose **Mark intentional**. The row keeps its hazard label. Use **Intentional only** or **Review and export → Saved intentional findings** to revisit the decision. A changed finding may require a new review.

Under **Review and export**, choose the filtered section, whole overview or selected evidence. Markdown and JSON exports are written to the configured workspace's `.odviser` directory. Both include the static path and source references. With a tracker imported, both also identify the run and checkpoint. A selected path with no matching observations still shows the total number of records in the run. [Verified workflows and open issues](../code/testing/memory-verification.md)

## Review an arena reset across the project

Open **Arena resets** on the Memory overview tab. The reset list at the bottom is searchable by arena expression, procedure, or file. Each row includes its source line so you can distinguish two resets of the same arena. Drag the divider between the site labels and the timeline to resize the columns. Double-click it to fit the longest displayed label or detail line while reserving room for the timeline. When a column overflows, use its horizontal scrollbar or hold **Shift** while scrolling over it. Odviser remembers the divider width in the project workspace.

Select a reset to see its lifetime as a timeline. A red cut line marks the reset, labeled with the operation and its line. The left edge is where this lifetime begins: the previous reset of the same arena in the same procedure, the start of a temp region, or an earlier reset or the allocator's creation. Each row is one source site; loop visits of the same statement share a row. Above the timeline, one sentence gives the verdict: nothing still points into the arena, references cross the reset but nothing reads through them, or later operations may use the retired memory. A reset that only runs under a condition names the test that decides it.

- **References in scope at reset** cross the cut as dangling lines: they still point into the arena after it is reset.
- **References stored in other procedures** cross the cut as red lines. A field can retain the old address after the reset retires its backing storage. A later access through that address can be invalid.
- **Possible reads after reset** and calls with unknown effects are marks to the right of the cut.
- **Allocation sites** are spans that end at the cut: memory this reset frees.

What crosses the cut is listed first. Within the reset's procedure, sites are in statement order; sites in other procedures follow. The tabs **All**, **Allocations**, **References** and **Later uses** filter the rows, and the counts refer to source sites. Click a row to see its source in the Inspector. Select an allocation and choose **Follow this allocation** to narrow the references and later uses. **Open source** jumps to the statement and **Open procedure** selects its enclosing graph node when available. Both open another tab so the review stays in place.

For an example in Odviser itself, filter for `cached_catalog_tree` and select `cache.arena`. A previous call can allocate `cache.nodes` after resetting the arena and leave that field on the cache. The overview lists the allocation and its stored reference under **earlier call**. For an example with local aliases and an indirect callback, open the [cleanup review fixture](../../tests/fixtures/cleanup_review/review.odin) as a source project and select the reset in `review`.

Resets include `free_all(context.temp_allocator)`, `core:mem` and `core:mem/virtual` arena resets and destroys, and the `free_all` of any allocator object built from an arena, scratch, stack, buddy, or rollback-stack allocator. A **Temp region end** can retire allocations made in that arena between the matching begin and end, including through calls within the region. Older allocations remain live for a later full reset. Odin evaluates the `ignore` argument of `runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD` at registration. Passing `true` skips the guard. An active guard unwinds alongside ordinary defers in reverse registration order.

The review uses active, indexed Odin procedures and follows the Explorer's **Test files** setting. It uses Odin source and known API contracts to identify returned storage. For example, `bufio.scanner_init` returns its caller's scanner and `strings.to_upper` produces a new string. When a result's origin is unresolved, a return type alone supplies no allocation evidence. An omitted allocator argument takes its declared default in the calling context.

An indexed dependency outside the project root can contribute evidence to a caller. For example, if a helper allocates a pointer, conditionally writes through it, and returns it, the caller’s trace includes the allocation in the helper and the caller’s release. When one branch returns the supplied storage and another allocates, the boundary records both possibilities. A call whose implementation and contract leave its effects unresolved appears as **Unknown**.

The first insertion into a zero map can allocate backing storage. Inserting a new owned key, replacing the value at an equal key, and deleting the map have different effects. On replacement the original key stays in the map. If equality is unknown, inspect the alternative outcomes. The map backing, retained key, and stored value each have their own evidence.

A known receiver has its own field slots. Assigning a record by value copies its fields, while a copied pointer can still refer to the original backing. A later write to a known receiver replaces that field. Conditional writes can leave several values feasible. Where receiver identity is open, the analysis can use a shared slot for the type. A write through that slot leaves uncertainty about which object changed.

Calls and results carry allocation evidence across procedures. A resolved procedure value can identify a named procedure or a source-visible literal. At callback boundaries the registration contract determines which value reaches the callback. Field and global matches can remain possible when execution order or receiver identity is uncertain. Deep call chains, loops, opaque allocators and summarized container elements can leave a trace incomplete. Inspect its endpoint for the last supported operation and the reason the search stopped.

Direct arena operations such as `mem.dynamic_arena_alloc_bytes` identify their backing arena even when the code never constructs an allocator interface. Calls to helpers such as `fmt.tprintf` and omitted `allocator := context.temp_allocator` arguments use the temp allocator active at the call site. A block can install a scratch arena for these allocations and the enclosing context resumes at block exit.

The `thread.run` and `thread.create_and_start` families pass their data to the worker. By default the worker starts with the heap and its own thread-local temp storage. An explicit `init_context` supplies both allocators. Odin rebinds the runtime’s default temp allocator to the worker thread and preserves a supplied custom temp arena. Calling `runtime.default_context()` inside a worker selects that worker’s defaults. The review groups repeated executions of the same launch site together. Procedures with no known caller can share the external thread’s default temp row.

A scoped reset follows the synchronous calls made inside its region, including calls through procedure values. For a dispatcher used inside and outside the region, the review checks which procedure arguments can reach the in-scope invocation. The allocator reset list uses the resolved call and field graph to decide which `free_all` sites receive arena allocators.

SDL3’s file and folder dialog APIs forward their `userdata` argument to the first callback parameter. Odviser follows this documented transfer, including named arguments. Dialog callbacks and thread workers have their own execution timing. Registering or spawning one inside a guard does not place its allocations in that guard’s results. For other foreign registrations, memory passed to the API appears as **Passed to code outside the analysis** unless Odviser finds separate release evidence.

## Read folded and grouped assignments

In `parallel_assignments`, `a, b := pair()` assigns two results from one call. Eligible Store nodes appear as attached rows on the call card. **Expand assignments** exposes their individual cards and wires. Folding is a drawing choice. A wire from the call still denotes its original result, even after a later Store changes the variable. [Folding logic](../../src/engine/store_folding.odin) · [Storage behavior tests](../../tests/store_dataflow.odin)

The next line, `a, b = b, a`, is a different case. Here the two Store rows form one statement through their shared `assignment_group`. Both right-hand values must be read before either write. Starting with `1, 2` produces `2, 1`. Emitting two independent writes in order would produce `2, 2`. Follow `emit_store_group` to see how the generator preserves that distinction. [Statement groups](../../src/engine/store_statements.odin) · [Source fixture](../../tests/fixtures/assignments/main.odin) · [Generator](../../src/engine/generate.odin)

## Diagnose a broken connection

If a drag immediately fails, start at `connection_error`. It checks the endpoint sockets, type compatibility, cycles, and which scopes the wire can cross. If a valid-looking wire fails during **Generate**, check execution order next. A call result may have the right type and still be unavailable because the producing call runs later. [Graph checks](../../src/engine/model.odin) · [Generation and acceptance tests](../../tests/acceptance.odin)

If a wire breaks after editing a procedure signature, start at `sync_signature`. It updates Inputs, Return, and calls to that authored procedure across the project. Matching socket names and types retain their IDs. A renamed or retyped socket can get a new ID, leaving its previous wire marked broken. That gives the editor enough information to show which caller needs attention. [Signature synchronization](../../src/engine/model.odin)
