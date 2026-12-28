# Following an editor change through the code

A wire drag touches four packages. The desktop backend reports pointer events, the app interprets the gesture, the engine decides whether the graph can accept the wire, and the app draws the result. Following one gesture makes it easier to find the right layer for a fix. [Package overview](README.md#where-the-code-lives)

## Trace a wire drag

1. **Press.** `gfx.poll()` collects SDL events and updates pointer position and button state. `ui_frame` gives dialogs and controls a chance to capture input. With a writable graph under the pointer, `update_canvas_motion` can start a drag by remembering the node ID, socket ID, and which end is an output. [SDL event handling](../../src/desktop/window.odin) · [Frame dispatch](../../src/app/ui.odin) · [Canvas input](../../src/app/canvas.odin)
2. **Move.** The canvas draws a provisional wire from the socket to the mouse. Hit testing and drawing share coordinate conversions so panning or zooming keeps the socket under the pointer. Compact mode scales horizontal positions and card widths together while retaining the saved graph coordinates. [Canvas geometry](../../src/app/canvas.odin) · [Compact view](../../src/app/compact_flow.odin)
3. **Release.** Dropping onto a socket of the opposite direction takes an undo checkpoint and calls `connect` with the output first. The engine checks the graph rules. On success it stores a link with IDs for both endpoints. On failure the app shows the engine's message. This is a useful breakpoint when a wire follows the pointer correctly and disappears on release. [Engine connection rules](../../src/engine/model.odin)
4. **Draw.** The app draws graph links and cards, then renders the UI package's list of clipped rectangles, text, and icons. SDL presents the frame. The UI context retains keyboard focus and the active control so a text edit can span frames. Losing window focus cancels an unfinished canvas gesture. [UI state and draw commands](../../src/ui/context.odin) · [Drawing backend](../../src/desktop/drawing.odin) · [Frame order](../../src/app/ui.odin)

## Know how long the data lasts

An **arena** is memory that can be released as a group. In Odviser, choosing where to store an object depends on what needs to survive the next frame, projection, or index refresh.

| Data | Owner and lifetime | Consequence for a change |
| --- | --- | --- |
| Authored nodes and links | The current `Project`. Undo can replace the model with a restored snapshot. | Keep an ID when an edit must find an object later. Look the object up again after restoring or replacing the graph. |
| Parsed source and catalog entries | A normal background index job owns its snapshot. Refresh and targeted source edits can replace the catalog. | For navigation, keep a declaration identity and file location. Resolve them in the current catalog. |
| Current source-derived graph | The app's view arena is reused when opening another projection. | Back navigation stores the caller's identity, layout, scope, and selection. It can rebuild the caller after visiting the callee. |
| Canvas lookup tables | Temporary indexes built for a drawing or node-controls pass. | Rebuild after a graph change. Cached node pointers only make sense for the graph they were built from. |
| Explorer hierarchy and rows | The tree cache spans frames. It tracks the catalog, filters, and expansion state. | Expanding a directory can reuse the hierarchy. A changed filter or a replaced catalog can require rebuilding it. |

These ownership rules also explain two common bugs. A stale selection after switching projects points toward the project-switch cleanup or view restoration code. A slow idle frame with a large Explorer points toward repeated tree construction. The profiler measures preparation, panels, canvas drawing, and presentation separately. [Project switching](../../src/app/project_open.odin) · [Navigation snapshots](../../src/app/procedure_navigation.odin) · [Canvas cache](../../src/app/canvas_cache.odin) · [Explorer cache](../../src/app/catalog_tree_cache.odin) · [Profiling commands](testing/memory-benchmarks.md#profile-the-editor)

## Follow a small feature end to end

String **Length** is small enough to read in one sitting. In `operators.odin`, look for the key `"length"`. The registry gives it one string input, `configure_operator` sets its output type to `int`, and `operator_expression` emits Odin's `len(...)`. This measures bytes. The source projection has a separate decision to make when it sees a call spelled `len`. A resolved user-defined procedure with that name must remain a call. The tests include both cases. [Registry and emitter](../../src/engine/operators.odin) · [Source recognition](../../src/engine/body_projection.odin) · [Literal and length tests](../../tests/literals.odin)

From the repository root, run the acceptance test that creates a temporary project, compiles its generated source and checks empty, ASCII and multibyte strings. It works while the editor's authoring commands are disabled.

```sh
odin test tests -define:ODIN_TEST_NAMES=acceptance.literals_demo_generates_compiles_runs_and_survives_save_reopen
```

The test checks for `lengths: unicode=14, ascii=3, empty=0` in the program output. To investigate a different feature, pick a test at the layer where its behavior is visible.

| Change | A test to start with |
| --- | --- |
| A graph rule or the program emitted from it | The [engine acceptance suite](../../tests/acceptance.odin) constructs graphs directly and checks results with the Odin compiler. |
| How source becomes a typed node | [Operator projection tests](../../tests/operator_source.odin) inspect the result of indexing and projecting a [small source fixture](../../tests/fixtures/operators/main.odin). |
| What a widget does with a click or typed text | [UI controls tests](../../src/ui/controls_test.odin) exercise focus, clipping, and text edits. [Desktop input tests](../../src/desktop/input_test.odin) exercise event translation. |
| Extended Mermaid previews | The [renderer tests](../../tools/mermaid/src/lib.rs) compare LF and CRLF checkouts of the [diagram examples](../../tools/mermaid/tests/diagrams.md) and check that all 37 produce nonempty images. |
| An interaction across the entire editor | The [exploration smoke test](../../README.md#exploration-smoke-test) navigates the catalog, saves and reloads a layout and refreshes the index. |

To run the regular test suites together, use `./build.ps1 -Test` on Windows or `sh build.sh test` on Linux. [Build script](../../build.ps1) · [Smoke scenarios](../../README.md#validation-and-current-boundaries)
