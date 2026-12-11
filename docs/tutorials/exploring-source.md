# Following a name from source to the canvas

The Explorer answers three different questions. **Relationships** shows which declarations refer to each other. **Visual Code** shows how a selected procedure uses its inputs and executes its statements. **Source** shows the Odin text behind a selection. Try all three on the same small project. [Documentation overview](../README.md)

## Trace a direct call and a callback

From the repository root, use the built editor with the checked-in exploration fixture. On Linux, use `./build/Odviser` in place of the Windows executable.

```powershell
./build/Odviser.exe --index tests/fixtures/explore
./build/Odviser.exe --explore tests/fixtures/explore
```

The first command lists declarations in the terminal. Look for `calculate` in package `explore` and `double` in package `math`. The second opens the same source read-only. In the Explorer, find `calculate` in `main.odin`. [Input file](../../tests/fixtures/explore/main.odin) · [Imported procedure](../../tests/fixtures/explore/lib/math.odin)

| Inspect | What explains the result |
| --- | --- |
| **Relationships → Calls** around `calculate` | The file imports `lib` under the name `math`, so the index can resolve `math.double(value)` to `double`. The call through the parameter `callback` is indirect. Its target depends on the value supplied at runtime, so the edge is marked unresolved. |
| **Visual Code** on the selected procedure | Select `calculate` in the Explorer to open its body. **Tab** takes you up to its signature card. Inside the body, the result of `math.double` is stored in `result` and passed to `callback`. Open **Defer** to see the assignment that runs when the block exits. |
| **Source** on the declaration, then select the whole file | The declaration shows its original excerpt. Selecting the file shows the import, other procedures, and the conditional declarations. In a whole file the Outline can jump to a declaration or member by its source position. |

## Follow a call from `main`

Open `tests/fixtures/call_paths` in the Explorer. Select `main`, choose **Call paths**, then **Find path to…** and select **left.finish**. The destination list includes the package, file, and declaration line so you can distinguish it from **right.finish**. You can start from any indexed procedure in Visual Code or Relationships. [Example source](../../tests/fixtures/call_paths/main.odin)

The graph shows `main → dispatch → step → left.finish`. Click either arrow between `dispatch` and `step`. Both show `step()` in the Source pane, with different columns on the same line. **Open in Source tab** opens that occurrence in the whole file. Closing the tab returns to the selected arrow. The `callback()` branch on `dispatch` also has a clickable call site. Its target depends on the procedure value supplied at runtime.

**Calls from** shows a procedure’s immediate callees. **Callers of** shows its immediate callers. Every arrow points from caller to callee in both views. **Find path to…** follows resolved calls and shows one shortest route under the current dependency, test, and inactive-code filters. Compile-time conditional calls are marked. If the destination is unreachable, the graph keeps the known paths to unresolved calls, so you can inspect where static tracing stopped.

### Follow allocator context

Turn on **Allocator context** in **Call paths**. Select an arrow in **Calls from** or **Callers of**, or use **Find path to…** to trace multiple calls. When two procedures have parallel arrows, choose the occurrence at each hop. The cards show both context fields at procedure entry. The Inspector links to the call, allocator origin, overrides, scope exits, arguments, allocations and cleanup.

Try [the allocator fixture](../../tests/fixtures/allocator_context/context.odin). Follow `outer` to `use_storage`. The first call to `relay` receives `second` as its context allocator and passes `scratch` explicitly. The next call receives `first` after the inner block exits. Check the growth of `data` to see which allocator the container retained. Follow `launch` to `worker` to see the separate worker temp allocator.

An incoming value at the root means the selected path starts after the caller supplied it. Choose an earlier caller to trace further. A matching reset or destruction identifies the same allocator in the displayed procedures. Conditional events may be skipped, and worker events can run concurrently with the caller.

## How the engine finds those edges

`build_catalog` first enumerates packages and parses Odin files into abstract syntax trees, or **ASTs**. An AST represents statements and expressions with their positions in the original text. A catalog entry combines a declaration's name, kind, signature, and location with the parsed data needed for later views. During this pass the index records import aliases per file. A later walk of the trees can then resolve references against declarations already discovered in other packages. [Parser and index passes](../../src/engine/catalog.odin)

Each relationship records its origin, target, kind, and location. The four kinds distinguish a package import, a call, a type use, and a data reference such as a use of a global. The walker tracks local scopes so a parameter with the same name as a global can hide that global. It retains uncertainty for indirect calls and conditional declarations. Several references can collapse into a single displayed edge between the same two nodes. **Save** records the layout and writes catalog entries and relationship locations to `.odviser/catalog.json` in the explored project. [Reference and projection tests](../../tests/catalog_relationships.odin) · [Report format and path semantics](../guides/project-files.md#catalog-export) · [Catalog exporter](../../src/app/catalog_export.odin)

If a declaration appears in `--index` but is absent from a map, check the relationship kind, dependency/test/inactive filters, focus, and depth. A focused view follows connections in both directions. Depth one gives immediate neighbors. The fixture includes platform-specific files, and each entry records whether it is active for the selected target. For an import outside the indexed packages, the Import card can load a resolved package for a subsequent scan. [Relationship projection](../../src/engine/catalog.odin) · [Loading an import](../../src/app/import_view.odin)

Finding a name and being able to add a Call for it are separate steps. In the fixture, `choose` is an overload group and `identity` accepts a type parameter. The Explorer can list both. To offer a callable procedure for authoring, the catalog checks for an active, unconditional, concrete signature it can represent. A handwritten wrapper with explicit parameter and result types can expose one such choice. [Fixture declarations](../../tests/fixtures/explore/main.odin) · [Catalog entry classification](../../src/engine/catalog.odin)

## How a body keeps its connection to source

`body_statement` walks statements in order. `body_expression` builds their inputs from literals, calls, operators, and variable reads. Each projected operation with source information carries a file and byte range. An unknown type displays as `?`. Those choices let you inspect a body even when the tooling parser cannot resolve everything the compiler could. **Back** from a callee restores the caller's scope, selection, and camera. [Body projection](../../src/engine/body_projection.odin) · [Procedure navigation](../../src/app/procedure_navigation.odin)

Source navigation uses two sources of information. The **Outline** parses the whole file text currently displayed. **Definition links** uses the indexed snapshot to resolve identifiers. Odviser checks that the displayed bytes still match that snapshot before offering a link. After a disk edit, the new outline can appear immediately while definition links wait for a refresh. Source Back/Forward retains reading positions, independently of the graph's caller stack. [Outline](../../src/app/source_outline.odin) · [Definition lookup](../../src/app/source_definitions.odin) · [Source history](../../src/app/source_history.odin)

To see how a writable local declaration goes from an edit back into the index, continue to [project files and source edits](../guides/project-files.md).
