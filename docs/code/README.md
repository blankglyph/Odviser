# How Odviser works

[All documentation](../README.md) · [Hands-on tutorials](../tutorials/README.md) · [Memory analysis testing](testing/README.md)

## Find your way through the code

Odviser is a desktop editor for Odin programs. You can build a procedure by wiring nodes together, or open an existing Odin project to see how its procedures, types, and packages fit together. Both workflows use the same canvas. An authored procedure lives in the saved project. A graph of an existing procedure is a view derived from its Odin source files. That distinction determines what a canvas edit can change.

```mermaid
flowchart LR
    Project["Saved project (.odviser/project.json)"] --> Authored["Editable procedure graph"]
    Authored -->|Generate| Odin["Odin source files"]
    Odin -->|Check or Build| Compiler["Odin compiler"]
    Odin -->|Parse and index| Catalog["Catalog of declarations and references"]
    Catalog -->|Project a view| Derived["Procedure body or relationship graph"]
    Authored --> Canvas["Node canvas"]
    Derived --> Canvas
```

Start with the bundled demo below. It follows one value from a wire on the canvas to a line in the program. Then choose the guide that matches what you're trying to understand.

| If you want to understand… | Read |
| --- | --- |
| Why a branch runs, which value a wire carries, or why a connection broke | [Reading a procedure graph](../guides/procedure-graphs.md) |
| How State Explorer follows parameter writes through aliases and calls | [Parameter mutation implementation and test plan](state-parameter-effects-plan.md) · [Desktop checks](testing/state-effects-desktop.md) · [Range and dynamic-array coverage](testing/state-effects-coverage.md) · [Read-only audit and performance](testing/state-effects-stabilization.md) · [Returned aliases](testing/state-effects-returns.md) · [Builtin and library calls](testing/state-effects-models.md) · [Field call paths](testing/state-effects-witnesses.md) · [Read-only contracts](testing/state-effects-contracts.md) · [Saved expectations](testing/state-effects-expectations.md) · [Deferred writes](testing/state-effects-deferred.md) |
| Who owns an allocation, what can retire it, and where the evidence ends | [Using the Memory overview](../guides/procedure-graphs.md#see-where-a-projects-memory-lives) · [Verified cases and current limits](testing/memory-verification.md) · [How the overview is generated](memory-overview-internals.md) |
| Which Memory workloads were verified and where analysis remains limited | [Tested scope and known limits](testing/memory-verification.md#tested-scope-and-known-limits) |
| How Odviser finds callers, resolves names, and connects a card to its source | [Following a name from source to the canvas](../tutorials/exploring-source.md) |
| How to follow a foreign procedure to its implementation | [NASM assembly](foreign-asm-plan.md) · [Local C sources](foreign-c-plan.md) |
| How to find a program entry point, section or linker symbol | [Browse linker scripts](linker-scripts.md) |
| What Save, Generate, Check, and Run do to a project | [Project files, source edits, and compiler jobs](../guides/project-files.md) |
| Where to change a gesture, a widget, or an operator, and how to test it | [Following an editor change through the code](editor-and-tests.md) |

## Follow a program through the code

The minimum compiler version for building Odviser is Odin `dev-2026-10`. Support for this version will be removed in a future Odviser release. Start at the repository root with a supported `odin` on your PATH and the platform tools it needs to compile a program. The Windows build copies SDL3 and SDL_ttf from the Odin installation. On Linux the desktop app needs those shared libraries and a display. [Build scripts and platform setup](../../README.md#build-and-launch)

On Windows, build the editor and open the bundled demo.

```powershell
./build.ps1
./build/Odviser.exe examples/demo
```

On Linux, use `sh build.sh` and `./build/Odviser examples/demo`. The demo computes **42**. Odviser currently browses projects read-only. You can follow along by reading the [checked-in demo](../../examples/demo).

1. **Find the two procedures.** In `demo_project`, `create_graph` creates `double_value` and `main`. Inside `double_value`, the parameter `x` and a literal `2` feed a Multiply node. Its output feeds Return. A separate execution wire leads from the scope entry directly to Return. [Demo construction](../../src/engine/demo.odin)
2. **Read the wires in `main`.** Execution starts at Entry, calls `double_value`, then calls `print_value`. The value wires supply `21` to the first call and carry its result to the second. Moving either card on the screen changes its saved position. Rewiring it changes the program.
3. **Compare the output to the graph.** The generator follows the execution wire to decide which statement to emit next. When a statement needs a value, it follows the value wire back to its producer. That turns Multiply into `return (x * i32(2))`. In `main`, the generator assigns the first call's result to a temporary so the next call can use it. The handwritten `print_value` shares the generated file's Odin package and passes the result to `fmt.println`. [Generated procedures](../../examples/demo/odviser_generated.odin) · [Handwritten helper](../../examples/demo/helpers.odin)
4. **Trace one line back to the canvas.** In the demo's `main`, select the call to `print_value` and compare its graph with the corresponding line in Source. During authoring, the generator produces a source map that associates this call with graph `21`, node `32`. The compiler worker uses that mapping to attach errors to cards. [Compiler diagnostic decoding](../../src/engine/jobs.odin)

## Where the code lives

Each source directory under `src` is an Odin package. Files within it share declarations, so a call such as `ui_frame(a)` can resolve to a sibling file. In the app, `e` imports the engine and `gfx` imports the desktop backend. `^Graph` means a pointer to a graph, and `:: proc` introduces a procedure.

| Package | Responsibility | Read first |
| --- | --- | --- |
| `src/app` | Owns the editor session. Turns user actions into model edits, view changes, saves, and jobs. | [Entry point and Editor](../../src/app/main.odin), [frame and panels](../../src/app/ui.odin), [canvas gestures and drawing](../../src/app/canvas.odin) |
| `src/engine` | Defines graphs, analyzes Odin source, validates and emits programs, saves projects, and launches compiler jobs. The CLI and the desktop app use this package. | [Graph model](../../src/engine/model.odin), [source catalog](../../src/engine/catalog.odin), [generator](../../src/engine/generate.odin) |
| `src/ui` | Implements controls, focus, text input, layout, and a list of drawing commands. A panel describes its controls each frame, while the UI context retains interaction state between frames. | [UI context](../../src/ui/context.odin), [widgets](../../src/ui/widgets.odin) |
| `src/desktop` | Translates SDL events into keyboard and pointer state, draws shapes and text, and presents the frame. | [Window and events](../../src/desktop/window.odin), [drawing](../../src/desktop/drawing.odin), [fonts](../../src/desktop/font.odin) |

## What happens when the editor opens

`main` first offers its arguments to `cli`. Commands such as `--index` and `--run` can finish there without opening a window. For a desktop session, it creates an `Editor` and chooses the project folder. An explicit path wins. With no path, it restores a valid selection from `recent-projects.json` in the OS user settings folder for Odviser or falls back to the bundled demo when available. [Startup](../../src/app/main.odin) · [Project selection](../../src/app/startup_project.odin)

`prepare_editor_project` uses the opened source directory for indexing and its `.odviser` folder for metadata. Project access comes from the project setting and the app-wide authoring suspension. [Project opening](../../src/app/exploration_workspace.odin) · [Project access](../guides/project-files.md)

After loading the project, the app opens the window and calls `refresh_index` to start an indexing job. Each pass through `gfx.poll()` collects SDL events. Then `ui_frame` picks up completed jobs, handles input, builds the panels, draws the canvas and UI controls, and presents the frame. For example, pressing **F5** calls `start_compiler` with the build-and-run option. The worker captures process output while the UI keeps accepting input. [Frame loop](../../src/app/main.odin) · [Input dispatch and rendering](../../src/app/ui.odin) · [Job worker](../../src/engine/jobs.odin)

## How a graph represents a procedure

A saved `Project` owns its authored graphs, type declarations, compiler settings, annotations, layouts, and generated-file records. Each procedure `Graph` owns its signature and collections of scopes, nodes, and links. A `Scope` identifies a lexical region and its entry node. A `Node` describes an operation and owns input and output sockets. A `Link` identifies the node and socket at each end by ID. `Project.next_id` gives new objects stable identities across save, reopen, and undo. [Types and constructors](../../src/engine/model.odin)

| Wire | Question it answers | Example |
| --- | --- | --- |
| Execution | Which statement runs next? | In `main`, the first call must run before the second can print its result. |
| Value | What supplies this input? | In `double_value`, Return requests the product of the parameter and the literal. |

`connect` checks the socket kinds, types, scope boundaries, and cycles when a wire is added. Generation also checks whether a value is available at the point of use. For instance, a call and its consumer can have matching types even when the call would run too late. Store puts a declaration or assignment at a particular execution step. Read refers to a binding visible at that step. A branch owns its arm scopes. Paths that continue can meet at a shared join, which the generator emits once. Loops own a nested body, so a range index is available inside that body. [Connection rules](../../src/engine/model.odin) · [Branch scopes and joins](../../src/engine/branches.odin) · [Statement and expression emission](../../src/engine/generate.odin)

### From a graph edit to a compiler result

```mermaid
sequenceDiagram
    actor Developer
    participant App as Editor
    participant Engine as Generator and storage
    participant Job as Compiler worker
    participant Odin as Odin toolchain
    Developer->>App: Press F5
    App->>Engine: Generate code and line mappings
    alt Graph diagnostics or output conflict
        Engine-->>App: Return diagnostic or file error
        App-->>Developer: Show the problem
    else Generated files written
        App->>Job: Start build with a copy of the mappings
        Job->>Odin: Build entry package with JSON diagnostics
        Odin-->>Job: Exit code and compiler output
        opt Successful build and no stop request
            Job->>Job: Run the executable and capture output
        end
        App->>Job: Poll for completion
        App-->>Developer: Show output or mapped diagnostics
    end
```

Graph edits take an undo checkpoint of the project. Undo and redo restore these snapshots while keeping the latest generated-file hashes, so undoing a wire edit still permits a conflict check against the last file written. [Snapshot history](../../src/engine/model.odin) · [Editor undo handling](../../src/app/ui.odin)

**Save** writes the project model to `.odviser/project.json`. **Generate** groups authored procedures by package and destination, emits Odin plus a `.map.json` sidecar, and saves the updated project. By default the destination is `odviser_generated.odin`. A procedure created from an Explorer file can instead have a `source_file`. Odviser replaces a marked section of that file and preserves the handwritten prefix and suffix. Before writing any generated output, storage checks all destinations against their recorded hashes or, for a first merge, the original text. A conflict stops generation before the compiler starts. A successful build puts the executable in the program's `.odviser/build` directory. [Output selection](../../src/engine/generate.odin) · [File checks and writes](../../src/engine/storage.odin) · [Compiler commands](../../src/engine/jobs.odin)

## How existing source becomes a view

To follow the reverse journey, open the demo, select the handwritten `example_source` in `helpers.odin`, and choose **Visual Code**. The procedure opens directly to its body. Press **Tab** to see its signature card. The multiplication and return appear as operations, the `if` has an arm, and **Defer** opens the action that runs when the block exits. Select it and switch to **Source** to read the original statement. [Example input](../../examples/demo/helpers.odin) · [Procedure root](../../src/engine/procedure_root_projection.odin) · [Body projection](../../src/engine/body_projection.odin)

1. **Index the source.** `build_catalog` walks the project and configured library roots. It skips directories such as `.git`, `.odviser`, and `build`. The Odin tooling parser builds an abstract syntax tree (AST) for each parsed file. The catalog records declarations, source locations, and imports, then walks declaration trees to find calls, type uses, and data references. Conditional and unresolved references carry flags. Direct imports of explicitly indexed packages can be loaded, and the user can request additional packages. [Catalog construction](../../src/engine/catalog.odin)
2. **Choose what a wire means.** **Relationships** projects catalog references into a graph. In the demo a Calls edge from `main` to `print_value` means the source contains a call. **Visual Code** can expand a procedure into statements, typed values, and bindings. Within a projected body, unknown types display as `?` and unsupported syntax keeps its original source span. These source graphs are read-only. **Source** uses the selected file or span and can show generated text for authored code. [Relationship views](../../src/app/exploration.odin) · [Mode selection](../../src/app/view_modes.odin) · [Source content](../../src/app/source_content.odin)
3. **Keep navigation separate from analysis.** The app stores the derived graph in `Editor.view`. For an authored procedure, `current_graph` instead looks up `active_graph` in `project.graphs`. Going into a callee saves the caller's identity, scope, selection, and camera so Back can restore them. The layout code places nodes using their dependencies. Users can save a different arrangement for each view. [Graph selection](../../src/app/main.odin) · [Procedure navigation](../../src/app/procedure_navigation.odin) · [Flow layout](../../src/engine/flow_layout.odin)

When a whole file is open in **Source**, its outline is built from the exact text on display. Selecting a symbol scrolls to its source line. Definition links use the indexed declarations and lexical scope to resolve identifiers. [Source outline](../../src/app/source_outline.odin) · [Definition lookup](../../src/app/source_definitions.odin)

A source edit has its own path. For example, applying an import alias change in a writable local file validates the draft and updates the relevant source references. The Explorer and type/import editors perform targeted source edits and refresh the index. A stale-file check protects edits made between indexing and applying the change. [Explorer authoring](../../src/app/explorer_authoring.odin) · [Import editor](../../src/app/import_view.odin) · [Source editing](../../src/engine/type_source_editing.odin)

## Where to investigate a change

| If you see this | Start here | Check it against |
| --- | --- | --- |
| A wire is refused, or generated statements run in the wrong order | `connection_error` in [model.odin](../../src/engine/model.odin), then `emit_scope` and `expression` in [generate.odin](../../src/engine/generate.odin) | [Execution order, diagnostics, and compiled demo tests](../../tests/acceptance.odin) |
| A declaration is missing, or a Calls edge points to the wrong place | Compare `--index DIRECTORY` with the source. Check catalog entries, active-file rules, and the view filters. | [Relationship fixtures and tests](../../tests/catalog_relationships.odin) |
| A statement appears as the wrong kind of card in an existing procedure | Follow `body_statement` or `body_expression` in [body_projection.odin](../../src/engine/body_projection.odin). For spacing, continue to [flow_layout.odin](../../src/engine/flow_layout.odin). | [Source fixtures](../../tests/fixtures), [layout tests](../../tests/horizontal_layout.odin) |
| A change disappears on view switch, refresh, or reopen | Check whether the state belongs to the project or to a temporary view. The index job owns catalog entries and ASTs. A view arena (memory freed as a group) holds the current projection. Regenerating also replaces preview text and maps. Navigation stores identities and source locations so it can find objects again. | [Project switching](../../src/app/project_open.odin), [view selection](../../src/app/view_selection.odin), [workspace persistence tests](../../tests/exploration_workspace.odin) |
| A click or keystroke reaches the wrong control | Follow the event from the [desktop backend](../../src/desktop/window.odin) into [frame dispatch](../../src/app/ui.odin), then the [widget](../../src/ui/widgets.odin) or [canvas](../../src/app/canvas.odin). | [Widget tests](../../src/ui/controls_test.odin), [desktop input tests](../../src/desktop/input_test.odin), [native interaction smoke](../../src/app/smoke.odin) |

Use `./build.ps1 -Test` or `sh build.sh test` to build the editor and run the acceptance, app, UI, and desktop test packages. The acceptance test `demo_compile_and_run` constructs the same example as this walkthrough and checks the compiled program's output. For deeper reading, see the [architecture reference](../../ARCHITECTURE.md), [operator implementation notes](operator-nodes.md), and [editor profiling commands](testing/memory-benchmarks.md#profile-the-editor).
