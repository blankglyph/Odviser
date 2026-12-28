# Odviser

Odviser is a desktop tool for understanding how an Odin program fits together. It reads your local source files and maps the calls between procedures across files and packages. You can follow those connections to learn your way through an unfamiliar project or see how callers use a procedure before you change it.

All projects currently open read-only. **File → Project mode** shows the current mode and explains why authoring is disabled when you hover over it. Project access is stored in `.odviser/access.json` and moves with the project folder. Notes, layouts, and other browsing state can still be saved. [Project access and files](docs/guides/project-files.md)

## Who calls `dispatch`?

In the parcel-routing demo, three procedures across two files call `dispatch`. Here, the selected arrow from `if_else` leads to the call at `branches.odin:15`.

![Callers of dispatch grouped by file. The selected arrow runs from if_else to dispatch, and the Source panel shows dispatch() at branches.odin:15.](docs/screenshots/dispatch-callers.png)

Open that line to see why both van routes reach the same call. [Try the caller walkthrough](demos/control-flow/README.md#find-who-calls-dispatch).

## More tutorials

- [Explore relationships between declarations](docs/tutorials/relationship-views.md). Focus on a procedure, filter calls, types, data, and imports, and widen the map by depth.
- [Trace a call path across packages](docs/tutorials/exploring-source.md#follow-a-call-from-main). Follow `main → dispatch → step → left.finish` and inspect the call sites along the way.
- [Follow a definition across files](docs/tutorials/follow-a-definition.md). Use the source outline to find a procedure, follow a call inside it, and return to your place.
- [Follow ownership across a channel](docs/tutorials/channel-handoff.md). Compare who releases a parcel after a failed send and during queue shutdown.

The developer guide follows a runnable example through the editor, engine, and compiler. The documentation index also links to hands-on tutorials, editor reference, and testing guides. [Developer guide](docs/code/README.md) · [Documentation index](docs/README.md)

## Build and launch

Odviser draws its own Odin widgets and node canvas through SDL3. SDL_ttf measures and renders text. The node canvas, catalog, validation, generation, and persistence are implemented here. There is no interpreter, language server, database, or web runtime.

**The minimum compiler version for building Odviser is Odin `dev-2026-10`.** Support for this version will be removed in a future Odviser release. The build scripts warn when they detect it. [Odin `dev-2026-10`](https://github.com/odin-lang/Odin/releases/tag/dev-2026-10)

Odviser has also been tested with [Odin `dev-2026-11`](https://github.com/odin-lang/Odin/releases/tag/dev-2026-11), [Odin `dev-2026-11a`](https://github.com/odin-lang/Odin/releases/tag/dev-2026-11a), and [Odin `dev-2026-12`](https://github.com/odin-lang/Odin/releases/tag/dev-2026-12).

Use the matching `core`, `base`, and `vendor` collections. Put the chosen release's `odin` on `PATH` and run `odin version` to verify it before building. The compiler's normal platform prerequisites must also be installed. The Windows build copies SDL3 and SDL3_ttf from that installation into `build` alongside the executable.

For extended Mermaid diagrams, install Rust 1.95 or later with Cargo. The build scripts compile the pinned renderer in `tools/mermaid` and link it into the executable. The first build downloads crate sources and can take several extra minutes. The finished application works offline without Rust or a browser. With no Cargo on PATH the scripts warn and build the basic diagram reader. To choose that smaller build explicitly, use `./build.sh --basic-markdown` or `./build.ps1 -BasicMarkdown`.

Windows, from PowerShell:

```powershell
./build.ps1 -Test
./build/Odviser.exe --explore demos/control-flow
```

The normal build is optimized for interactive use. Use `./build.ps1 -Debug` for a separate debugging build. Odviser reopens the most recent available project or starts in the bundled demo.

**File → Open Recent** lists up to ten recent projects. Odviser removes missing folders at startup and when you open **File**. If you moved or renamed a project, press **Ctrl+O** to open it at its new location. If a folder disappears while the menu is open, choose **Locate folder…** in the **Folder not found** dialog.

`-Test` runs the engine, app, widget, and desktop backend tests. To measure frame times in the Explorer or an open procedure, follow the [editor profiling commands](docs/code/testing/memory-benchmarks.md#profile-the-editor).

`./build.ps1 -Package -Test` creates `build/Odviser-windows-x64.zip`. Extract it to a writable folder and open `Odviser.exe`. The bundled demo opens without an Odin installation.

Linux:

```sh
sh build.sh test
./build/Odviser --explore demos/control-flow
```

Linux and macOS need a display and the SDL3 and SDL3_ttf libraries matching the Odin bindings. SDL 3.4 or newer supplies PNG screenshot support. Native interaction and frame-time measurements for this backend were taken on Windows.

On Linux x64, `sh build.sh --package --test` creates `build/Odviser-linux-x64.tar.gz` with the shared SDL3 and SDL3_ttf libraries used by the build. Extract it to a writable folder and run `./Odviser` from the extracted folder. The bundled demo opens without an Odin installation.

Choose **File → Open project…** or press **Ctrl+O** to browse an existing source tree. Windows uses the native folder dialog. On Linux, SDL uses the desktop's XDG file chooser portal or Zenity. macOS uses an in-app folder browser with parent and home navigation. You can also pass a directory on the command line.

## Authoring reference

Odviser currently suspends source edits, generation, Check, Build, Run, and the authoring CLI commands. This section describes the authoring workflow for development reference.

The Explorer also works with an empty project directory. Right-click a directory to create an Odin file or a subdirectory. Click a directory’s name to see its contents. Double-click its name or click its arrow to expand or collapse it. The Explorer's **New file** and **New directory** buttons create under the selected directory, or under the project root when no directory is selected.

Right-click an Odin file to add imports, editable procedures, structs, enums, unions, type aliases, constants, globals, foreign imports, or a custom Odin declaration. The dialogs write to that selected file and retain its existing source. New procedures open as node graphs; their generated section stays in the selected file through Save/reopen and Generate. Other declarations remain ordinary Odin source. Invalid syntax and duplicate names are shown in the dialog.

Explorer context menus open next to the pointer on every right-click, including when another menu is already open. They use compact, left-aligned commands with hover highlights and separators. Click away or press Escape to dismiss; the dismissing click does not activate controls underneath. Up/Down cycles through commands, Home/End selects the first/last command, and Enter opens its form. Menus flip above or left of the pointer near window edges and scroll vertically in short windows. Unavailable creation commands are grayed out. Right-click a file or declaration and choose **Open in New Tab** (**Ctrl+Click**). Empty Explorer space offers folder creation actions.

The included demo defines `double_value(x: i32) -> i32`, calls it from `main`, and calls a handwritten concrete `print_value` wrapper. For an editable copy, run `./build/Odviser.exe --demo build/practice-demo` on Windows or `./build/Odviser --demo build/practice-demo` on Linux. Open `build/practice-demo` and click **Run** to see `42` in Output.

1. Choose **File → New procedure…**. Enter a name, destination directory, package name, and concrete inputs/results using `name:type, name:type`.
2. Use **Shift+A** or **F3** over the canvas to add literals, operations, locals, calls, control flow, or a Return. New procedures are immediately available as call nodes in search.
3. Drag between sockets. Square white sockets carry execution order; colored round sockets carry values. Value inputs accept one connection; a shared execution input can receive mutually exclusive branch paths. Calls must appear on the execution path before their results are used.
4. Select a node to edit its value, variable/field name, type, or comparison operator. Click **Apply node properties** to apply changes. Constructor fields use the same `name:type` format as procedure inputs. Enum literals use a qualified value such as `Mode.Active`.
5. Click **Generate** to validate and write readable Odin. **Check**, **Build**, and **Run** generate first. **Stop** terminates the active compiler or executable. **F5** builds and runs.

Create structs and enums from the procedure inspector's **Edit struct / enum types** dialog. The selected procedure determines their destination package. Procedure signature edits update existing authored call nodes; incompatible or removed sockets leave visibly broken links for repair.

Hover over the graph or its sidebar and press **N** to expand or collapse the sidebar immediately left of the Inspector. The small arrow at the graph's right edge also opens it; its arrow closes it when expanded. Select an **If / Else** node to see its branch options there. The Inspector stays separate. The sidebar is available in both view modes, with room for future tabs. Typing in a text field does not trigger the shortcut.

### Branches and loops

Open the [control-flow demos](demos/control-flow/README.md) to trace execution wires through if/else, else-if chains, early returns, ordinary and type switches, and loop exits. Start with `if_else` to see two loading paths rejoin at the same dispatch call.

In Visual Code, **Switch** and **Type Switch** have one labeled execution output per case clause. Grouped values share an output. Each wire leads directly to its case's first statement, and continuing paths rejoin at the statement after the switch. Empty cases bypass to that statement. A switch without a default has a **No match** output. Press **Enter** on the switch to inspect the order in which it tests case expressions.

**If / Else** nodes have bool condition inputs and separate square execution outputs for **True**, each **Else If**, and **Else**. Their node trees appear directly to the right in separate lanes. Conditions are tested in order; only the first matching tree runs. Each output connects directly to its first statement, and each continuing path reconnects to the same next statement. Empty arms bypass directly to that continuation. There is no unconditional **Then** output or separate If/Else entry card. Without an explicit Else, a **False** output supplies the bypass. A Return inside a branch exits the procedure. Collapsing an If / Else node hides its trees.

Select the node and press **N**, or click **Branch options (N sidebar)** in the Inspector. **Add else if** adds another bool condition and execution output; an unused condition can be typed as `true` or `false` on the node or in the sidebar. A connected bool wire takes priority over the typed value. **Remove else if** removes an empty clause and preserves the remaining socket identities and wires. Remove a clause's nodes first if you want to remove a populated clause. Save/reopen and Undo/Redo retain this structure. Source exploration displays the parsed if/else-if/else trees and keeps its modification controls disabled.

Use the sidebar's **Enter ... tree** buttons to focus a branch and add nodes within its scope. Dragging from a branch output creates a node in that arm's scope; a False bypass creates the shared continuation in the enclosing scope. **Enter** opens the If tree. **Shift+Enter** opens Else. **Tab**, **Parent**, or **Backspace** returns one level. Branch-local variables stay local to their tree.

In a source procedure, **Range** and **For / While** show the loop body on the same canvas. Follow **Body** to the first statement and **Exit** to the statement after the loop. **Break** jumps directly to that continuation. **Continue** and normal body completion lead back to **Repeat**, through the post step first when the loop has one. A bare `for {}` has no condition-false exit. Select the loop and press **Enter** to focus its body, or collapse it to hide its nested nodes.

Connect a procedure's typed **Inputs** outputs directly to nearby consumers; one output can feed several nodes. Use a parameter **Read** when its consumer is far from Inputs. To use an enclosing value inside a separate loop body, search for **Capture: node / socket**. This creates a typed reroute connected to that enclosing output. A Range's index can be captured into its body. A **Read** node accesses a previously declared local or parameter by name, with its declared type. **Store** introduces an initialized local; **Store (assign existing)** updates one. Their card titles are always **Store** or **Read**, with the variable name in a separate text field below the header. Edit that field directly in authored graphs, or use **Choose stored variable** on a Read/update node. Renaming a Store keeps its bound Reads and updates together. Invalid name drafts stay visible and saved and block generation until corrected. The Store's unused value input can hold a typed default, including raw string text. Source views show the existing name in a read-only field. Values and locals from a child body cannot escape that scope. Use explicit procedure result sockets for reusable procedure outputs.

Inputs wires refer to the original procedure parameter. An initializer such as `value := value` can use that wire. After a local shadows the parameter, generation rejects further original-Inputs uses with a diagnostic; store the original input under a distinct name before declaring the shadow if it is needed later.

Store nodes have **exec -> then** ports alongside their typed value sockets. Place `var := 0`, `var = 0`, and compound updates on the execution path; the input can use an inline default or a connected expression. Writes happen when execution reaches the Store. The card shows its assignment operator; an authored update can select a compound operator through **Assignment operator** in the Inspector. Consecutive Stores of direct results from the preceding call automatically appear as attached variable rows on that call. Its displayed **then** continues after the attached writes. The original call-result sockets remain available, and the Inspector's **Expand assignments** / **Collapse assignments** controls expose or fold the actual Store cards. Folding changes presentation, preserving every underlying node and wire. Store outputs read the variable at the consuming statement; use the original call output for the original returned value. Stores remain local to their branch or loop, and unavailable producers block generation.

Use **Declare** for a typed variable without an initializer, such as `count: int`. Its fixed title sits above separate variable-name and type fields. Connect its **exec → then** ports to place the declaration before its consumers. It creates the type's zero value and exposes a typed value output; **Read** can access the declared variable by value or address. Source views use this same node for declarations without an initializer, with the existing name and type filled in. Initialized variables and updates use execution-linked Store nodes. Name/type edits preserve bindings, sockets, and wires; invalid drafts remain visible and saved and block generation until corrected.

Each **Read** has an **Address (&)** checkbox on its card and in the inspector. Unchecked, it outputs `value: T`; checked, it outputs `address: ^T` and generates `&variable`, referring to the actual stored variable. Other Reads of that variable keep their own checkbox state. Toggling preserves the socket and wires, highlighting connections whose types no longer match; toggling back restores compatible connections. Save, undo/redo, and duplication preserve the state. Address mode requires a local with addressable storage; Odin procedure parameters and numeric loop indices must first be stored in a local. Source views show `&local_variable` as a checked Read connected directly to its consumer. A separate **&** node remains for addresses of fields, indexed elements, and other expressions.

Calls are always execution nodes. Arithmetic, comparisons, casts, literals, constructors, and field reads form expressions emitted where their values are consumed. This keeps side effects ordered; it does not perform live evaluation in the editor.

### Variable declarations and assignment statements

Select a **Store** or **Declare** and open the **N sidebar** to edit its complete statement. Choose **Infer (`:=`)**, **Typed (`: Type =`)**, **Assign (`=`)**, or **Zero (`: Type`)**. **Add assignment row** adds another target/value row to that statement. Each row retains its own node and sockets; their execution links preserve the statement's position. Connected values take priority over inline values. Inferred declarations use the concrete types of their value sockets, editable through **Value type**. Typed rows with the same type emit one declaration; rows with different explicit types emit separate declarations after capturing all initial values. Assignments can update targets of different types.

Multi-assignment evaluates every right-hand value before changing any target, so `a, b = b, a` swaps the variables. Declarations must introduce unique names in their scope; `:=` cannot redeclare an existing local. `=` requires a previously declared target. Invalid names, types, values, or connections block generation. Statement editing supports Save, Undo, and Redo; source exploration keeps these controls read-only.

Create and run the declaration/assignment demo from PowerShell:

```powershell
./build/Odviser.exe --variable-declarations-demo demos/variable-declarations
./build/Odviser.exe --run demos/variable-declarations
./build/Odviser.exe demos/variable-declarations
```

The demo contains two reusable tuple-return procedures, zero and initialized declarations, heterogeneous inferred variables, ordered updates, a simultaneous swap, and arithmetic using the updated values. Concrete helpers assert the intermediate and final results when the generated program runs. The directory contains its saved node project, generated source and source map, helpers, and a walkthrough. `demos/variable-declarations/` is ignored by Git for now; remove its dedicated `.gitignore` rule when the demo is ready to be committed. The demo constructor and automated tests remain regular repository source.

These forms follow the Odin overview's [variable declarations](https://odin-lang.org/docs/overview/#variable-declarations) and [assignment statements](https://odin-lang.org/docs/overview/#assignment-statements).

### Typed operators and input values

Add **Integer Math**, **Float Math**, **Boolean Logic**, or **String Operators** from Shift+A/F3. Each uses the same card layout: **A** and **B** type selectors, an **Operation** dropdown, typed inputs on the left, and a typed result on the right. Operation choices follow the input types. Integer nodes offer arithmetic, bit operations, shifts, and comparisons; float nodes also offer powers, trigonometry, rounding, and other math functions. Boolean nodes provide logic and comparisons; string nodes provide comparisons and byte length. Comparisons produce `bool`. Ordinary binary operations require matching concrete types; shifts accept an unsigned shift count. Use a Cast for explicit conversions.

Choosing an operation exposes one, two, or three inputs. Hidden inputs retain their values, socket IDs, and wires for restoration when you switch back. Changing A selects its family and matching B type; B can then be changed independently. Existing Add/Subtract/Multiply/Divide/Compare nodes remain compatible and gain the same controls.

An unconnected value input has a text field directly on its card when zoomed in. Enter numbers, `true`/`false`, or raw string text; typed composite values such as `[]string{"worker", "fallback"}`, struct literals, and qualified enum members are also accepted where applicable. A connected wire takes precedence and hides the field; removing it restores the entered value. **Require wire** in the inspector clears an input default. Invalid drafts remain visible and saved, with a red field border and diagnostics that block generation until corrected. Editing uses normal save and undo/redo.

Add **String** to create a reusable string value. Its title is always **String**, its text field normally holds the value without surrounding code quotes, and its right socket outputs `value: string`. An empty field outputs an empty string. Enable **Odin literal spelling** in the Inspector to enter a complete double-quoted or backtick literal instead. That mode preserves source spelling and decodes escapes once; invalid drafts remain visible and saved and block generation. Disable it to edit decoded text. Save, Undo/Redo, and duplication preserve both modes and exact bytes, including embedded NUL and non-UTF-8 byte escapes. Source views populate the same field from the original literal, decoding quotes and escapes. A literal fallback such as `or_else ""` is a String connected to the `fallback: string` input of `or_else`. Fallback expressions that execute code retain a lazy source block so they run only when needed.

Add **Character** for a single quoted character such as `'A'`, `'\n'`, or `'\u96ea'`. Its output is `rune`, and the editor rejects empty, multiple-character, malformed-escape, and invalid Unicode literals. Add **String Length (len)**, or choose **Length (len)** on a String Operators node, to produce an `int` containing the string's byte length. It is a pure expression; a constant literal input retains compile-time constness. Nearby procedure parameters connect directly from Inputs to Length.

The editable literals demo is in `demos/literals/`, temporarily gitignored until it is promoted to a committed fixture. It contains four generated procedures covering equivalent quoted/raw paths, every documented escape family, exact byte and character checks, empty/ASCII/Unicode lengths, a stored string, direct Inputs wiring, and multiple returns. Open the directory in Odviser and use **Run**, or run:

```powershell
./build/Odviser.exe --run demos/literals
```

Recreate it in a new directory with `--literals-demo DIR`. The builder refuses existing demo files. The generated source and node map are beside helpers.odin, which contains runtime assertions. See the [Odin literals reference](https://odin-lang.org/docs/overview/#string-and-character-literals).

These controls follow Blender's operation-selector and socket-default pattern, adapted to Odin's concrete types and compiler semantics. Source-body exploration uses the same standardized cards for resolved scalar operators and `abs`/`min`/`max`/`clamp`, while retaining its read-only behavior. See [operator design and research](docs/code/operator-nodes.md) for details and upstream sources.

### Controls

| Control | Action |
| --- | --- |
| MMB drag | Pan continuously. The pointer wraps across the edges of the node canvas while you hold the middle button. |
| Wheel | Zoom around the pointer, including over fields and checkboxes. Over a member list with a scrollbar, scroll the list. |
| Ctrl+MMB drag | Zoom around the pointer |
| Home / Numpad Period | Frame all / selected |
| Shift+A / F3 | Add / search nodes and procedures |
| Left click / Shift+click | Select / extend selection |
| A / B | Select all / box select |
| Drag / G | Move; Esc cancels movement |
| Shift+D | Duplicate selection, including nested bodies |
| X / Delete | Remove selected nodes and connected links |
| H | Collapse/expand selection |
| Tab / Backspace | Return one level in Visual Code |
| Enter / Shift+Enter | Open the selected procedure or scope / enter the Else scope |
| Backspace / Parent | Return to enclosing body or caller |
| Ctrl+RMB drag | Cut intersected links |
| Alt+RMB drag between nodes | Connect a unique compatible socket pair; choose if ambiguous |
| Shift+Alt+RMB drag | Always show the socket chooser |
| Shift+S | Replace a selected simple node, retaining compatible links |
| Shift+W | Connection/navigation helper menu |
| Ctrl+S / Ctrl+Z / Ctrl+Y | Save / undo / redo |
| Ctrl+O | Choose and open a project folder |
| Explorer right click | Create files/directories or declarations in the clicked container |
| F5 | Generate, build, run |

Dragging a socket to empty space opens search and offers a compatible connection after insertion. Frames are visual containers: edit `width,height` in their inspector, and moving a frame moves the nodes whose centers it contains. Reroutes organize value connections. Drag the divider beside the Explorer or Inspector, or above the bottom panel, to resize it. Each divider has a centered grip and lights up under the resize pointer. Arrow buttons scroll the procedure tabs; the catalog also lists authored procedures.

Node cards use compact widths: about 173 pixels for regular authored nodes, 213 for operators, 240 for source Visual Code cards, and 187 for relationship cards at 100% zoom. Dropdowns and input fields fit within these cards; Arrange L-R uses the same widths for spacing.

In editable fields, double-click a word to select it or drag from the second click to select more words. **Ctrl+Left/Right** moves by word, and adding **Shift** extends the selection. **Ctrl+W** or **Ctrl+Backspace** deletes the word to the left. **Ctrl+Delete** deletes to the right. Use **Ctrl+A/C/X/V** to select all, copy, cut, or paste. **Ctrl+Z** undoes the last text edit and **Ctrl+Y** or **Ctrl+Shift+Z** redoes it.

Close any dialog with the **X** in its top-right title bar or **Esc**. The title bar stays visible while the contents scroll, and dialogs fit within the editor when its window is resized.

## Explore existing code

Open the included control-flow examples with layouts and exports saved under `build`.

```powershell
./build/Odviser.exe --explore demos/control-flow
```

Every project, including bundled demos, stores browsing state and analysis caches in its own `.odviser` folder. **File → Save** or **Ctrl+S** saves the layout and source catalog. **Edit → Settings → Odviser metadata folder** shows the exact path.

During alpha, back up `.odviser` before upgrading. Odviser supports moving and copying [current projects](docs/guides/project-files.md#moving-or-copying-a-workspace) with their metadata. It skips older absolute-path exploration data and uses `layout.json` when the primary document belongs to an authored project or an older exploration. Conflicting current documents are left intact.

If Odviser cannot write to `.odviser`, the status bar shows **Session only**. Source, Visual Code, Relationships and Memory still work. Odviser can use readable caches and keeps new analysis in memory. It never moves project data elsewhere. Restore write access and use **Save** to retry. If notes or layouts cannot be saved when switching projects or closing, choose **Stay** to keep editing or **Discard changes** to leave. A cache warning alone does not prevent saving or leaving.



The **Source Explorer** shows folders, Odin files, declarations, indexed C sources and headers, assembly files, and linker scripts in a collapsible tree. Under a file, two connected nodes mark a procedure, a plus on that icon marks an overload group, and a cube marks a type. An inward arrow marks an import, an outward arrow marks a foreign declaration, a hash marks a constant, and braces mark a global. Click a disclosure arrow to expand or collapse its row. Click a folder to list its contents in the editor. Double-click the folder to also expand or collapse its branch. Double-click a file or declaration in the tree to open it.

The folder view follows the Explorer filters and shows subfolders first, followed by indexed files. Each row shows the item type and the number of items or symbols when space permits. Click a row to open it, or **Ctrl+click** to open it in another tab. Use **Up** for the parent folder and **Back** or **Forward** to revisit folders and files.

With the pointer over the tree or the tree focused via Tab, use **Up/Down** to select a row. **Right** expands a row or selects its first child. **Left** collapses a row or selects its parent. **Enter** opens the selected declaration. The mouse wheel and vertical scrollbar let you browse long trees.

A progress bar below **Source Explorer** appears whenever Odviser indexes a project, including cached opens and changes to analysis exclusions. The count shows completed work for the current stage, such as files read or declarations checked for references. While discovering files or accessing the cache, the bar animates until a count is available. After completion, the row briefly shows a full bar, then returns to the declaration and file counts.

While indexing runs, expand folders, search for files and folders by name, and double-click a file to read it. Right-click a source file or folder to **Exclude from analysis** or **Include in analysis**. Changes save immediately and restart indexing in the background. You can also change **Include Git-ignored files** and **Exclude test files from analysis** under **Filters**. If the current tab is waiting to restore a saved view, Explorer opens your selection in another tab.

By default, Odviser skips untracked files and folders ignored by Git, including those matched by nested `.gitignore` files. Tracked files stay visible. If a parent repository ignores the entire folder you open, Odviser uses the project's own ignore rules. To browse and index ignored sources, turn on **Source Explorer → Filters → Include Git-ignored files**. The setting is saved per project. Your manual exclusions and Odviser's built-in skips for folders such as `build`, `.git` and `.odviser` still apply.

When the index is ready, the tree gains declarations, dependency navigation, and the full catalog filters. Search then matches declarations and packages. The file you opened stays visible.

The catalog uses Odin's tooling parser/AST. It indexes packages, imports, procedures, overload groups, types, constants, globals, and foreign declarations. Check the declaration kinds you want to see. **All kinds** selects or clears the whole group. The checked kinds combine with case-insensitive fuzzy search and the package, tag, favorite, and inactive filters. The tree reveals the ancestors of matching declarations. Clearing the filters restores your normal folder expansion choices. **Dependencies** adds a separate branch for imported libraries. For local C sources, search for a filename or function name. The package filter `C` and the procedure checkbox apply to C functions. Favorites, tags, and notes live in the saved layout under `.odviser`.

Drag a concrete callable procedure from the catalog into an authored graph, or select it in node search. Relative imports and configured named collections are generated as needed. Polymorphic, variadic, and complex signatures remain visible; make a handwritten concrete wrapper to call them visually. An overload group remains a catalog item; select its concrete implementation for authoring.

The radio-style controls above the canvas choose **Relationships**, **Visual Code**, or **Source**. Switching views keeps the current selection. Each mode remembers its camera, node arrangement, and navigation for that selection within the session; a cached view of a different item cannot replace the current selection.

**Reset layout** returns the nodes in the current view to their original positions and reframes the canvas. Source and relationship graphs use their generated layout. Authored nodes return to their placement before the first move or rearrangement, including after saving and reopening. Press **Ctrl+Z** to undo a reset.

In **Visual Code**, check **Compact** beside **Reset layout** to narrow cards and bring their columns closer together. Inputs stay on the left and outputs on the right. Select a card to emphasize its wires, or hover over a socket to see its name and type. Clear **Compact** to return to the full cards and inline editors. The toggle applies across Visual Code graphs for the session.

**Source** shows the current selection as read-only, monospaced text. Select a filename in the Explorer to read the entire file; use its left arrow to expand or collapse the declaration list. Select a declaration to read only its complete definition, including a procedure's signature and body. Opening Source from a selected graph element shows that element's original code, including after visiting Relationships. The gutter always uses the original file's line numbers, and vertical and horizontal scrollbars reveal long source text. Returning to a graph restores its layout and camera when the selection is unchanged. Selecting another declaration in Source opens that declaration's graph instead of restoring a previously selected node.

Double-click a project `.md` or `.markdown` file in **Source Explorer** to open it in **Read** mode. Search by filename or set the package filter to `Markdown`. Use **Outline** to jump between headings, **Raw** to see line numbers, and **Reload** to read changes from disk. **Find** or **Ctrl+F** switches to Raw for text search.

Hover over a link or an image label to see its destination. Click a relative link to open another project document or indexed source file. **Ctrl+click** opens a new tab. Heading links such as `#build-and-launch` and source line links such as `main.odin#L12` also work. Images and external links stay as text. Odviser collects document paths during project discovery and reads their contents only when opened. Markdown files contribute no declarations, relationships, or Memory results.

To describe how a symbol works, right-click its declaration in **Source**, the **Source Explorer**, or the file's **Outline** and choose **Add documentation**. The **Documentation** tab opens in the bottom panel with the Markdown editor focused. Click **Read** to preview your draft, then **Edit** to return to the original Markdown. Use **Save** or **Ctrl+S** to save. Clear the text and save to remove it.

Read mode renders headings, bold and italic text, strikethrough, inline and fenced code, lists, checklists, block quotes, horizontal rules and pipe tables. For example, use `## Parameters` above a table and `## Example` above a fenced code block. The reader leaves HTML as text and never fetches external content.

For syntax highlighting, put a language identifier after the opening backticks or tildes, as in `~~~odin`. Read mode recognizes Odin (`odin`), NASM (`asm`, `nasm`), C (`c`, `h`), linker scripts (`ld`), Python (`python`, `py`), JSON (`json`), and shell (`bash`, `sh`). Identifiers are case-insensitive. Unknown identifiers leave the code in plain monospace.

Use a `mermaid` fence for diagrams in project files and symbol documentation. The basic reader draws simple flowcharts, sequence diagrams with participant notes, pie charts and single-series bar and line charts. It also recognizes untagged fences with familiar diagram headers. Use a `text` fence to show code verbatim.

The full build also renders state, class and entity relationship diagrams, flowcharts with loops or subgraphs, sequences with activations, multi-series charts, timelines, Gantt charts, mind maps, packet layouts and other [diagram examples](tools/mermaid/tests/diagrams.md). Extended previews appear as you scroll into view. Odviser keeps the source visible if a diagram is invalid, unsupported or over the rendering limits. Use **Raw** to inspect the original Markdown at any time.

```mermaid
flowchart TD
    Entry["Enter interrupt"] --> Check{"Which vector?"}
    Check -->|Timer| Timer["Check deadlines"]
    Check -->|Device| Device["Acknowledge device"]
    Timer --> Dispatch["Dispatch next task"]
    Device --> Dispatch
```

Leave **Documentation** open to read each symbol's description as you navigate. A procedure, type, constant, global, or import has the same description in its excerpt and in the full file. Select a field or enum member in **Outline** to give it its own description. Documentation stays in the project's local `.odviser` folder, separate from Inspector notes and source comments. It works in read-only exploration and never changes the source file.

In Source, **Definition links** is checked by default. Hover over a linked symbol to see its declaration, source location, and available documentation. Click it to open the original file at its definition. Uncheck **Definition links** to read the code without hover tooltips or click-through navigation. Enable **Inactive** in the Source Explorer to also follow symbols defined only for other build targets. When several variants share a name, the active definition takes priority. **Back** and **Forward** return to the file or excerpt you were reading and restore both scroll positions. Following a different link after going back starts a new forward history. The checkbox applies to whole files and declaration excerpts. Each tab remembers its setting as you browse.

To find which procedures write an Odin field or global, select it in **Source → Outline** and click **Find state writers**. You can also right-click a usage in Source or a struct member on a Visual Code type card. State Explorer opens a read-only tab and builds an index on the first request. Tabs share the index for the current catalog and Explorer test and dependency filters. Only active declarations are analyzed.

**Direct sites** shows writes by default. Check any combination of **Writes**, **Reads**, **Initializers** and **Address taken**. An operation that both reads and writes appears once. Expand a procedure to inspect its assignments and whole-value replacements. A procedure taking an address or calling a writer does not count as a writer on that evidence alone.

For a field, **All instances** includes accesses through local variables. Clear **Include locals** to hide those sites. **Global binding** tracks the global variable itself. Switch to **Diagnostics** to see unresolved destinations, other project gaps and exclusions. A matching field name is only a possible destination. Returning to **Direct sites** restores your filters and selection.

For an Odin procedure, select its card or its **Inputs** node in **Visual Code**. Under **Inspector → Parameter effects**, click **Analyze parameter** next to a named pointer or slice. You can also right-click the parameter in Source. Once analysis finishes, labels appear beside inputs. **Direct mutation** includes writes through local aliases, range elements and [supported builtin and library operations](tools/state_bench/README.md#builtin-and-library-calls). **Indirect mutation** follows calls. **Unknown** means a possible write remains unresolved. If the analyzer finds a write and also encounters an unresolved effect, the tab marks the result **Partial**. Select **Unknown** to see where analysis stopped. **Inferred read-only** applies only to access through this input in the selected scope. Other arguments and globals may still refer to the same object. Odin does not enforce the inference.

For `copy(dst, src)` on integer slices, **Direct write** on `dst` shows **Write · builtin.copy**. The **Uses** tab for `src` shows **Read · builtin.copy**. If the slices contain pointers, the destination can retain those pointers. The source stays uncertain in that case.

**Returns alias** means a procedure can return a pointer or slice into the input's storage. A helper that simply returns `p` can be read-only. A caller that runs `q := helper(p)` and writes `q.value = 1` has a direct mutation. Select the **Returns alias** row in the caller's explanation to see the helper's return statement.

In the parameter tab, choose **Uses**, **Direct write**, **Through calls** or **Unknown** to inspect the available evidence. The first page shows up to 32 steps. Select **Show next steps** to continue.

To catch a future write through a parameter, open its State tab and click **Expect read-only**. Odviser saves the expectation in `.odviser/readonly.json` and leaves the Odin file untouched. After changing code, use **Refresh** to recheck the input and its callees. Choose **Remove expectation** to stop checking it.

You can also declare a contract in the Odin file by listing named pointer or slice inputs in a line comment immediately above the procedure.

```odin
// odviser:readonly values
first :: proc(values: []int) -> int {
    if len(values) == 0 { return 0 }
    return values[0]
}
```

Open **View → Read-only contracts** and check **Needs review only** to hide verified contracts. A **Violated** row leads to a possible write. **Unverified** means the analysis could not rule out a write. **Invalid** flags problems such as a renamed input or an incorrect comment. Press **Ctrl+Enter** to open the parameter or comment in Source. A **Verified** result covers only access through the named input in the active scope. The [contract](tools/state_bench/README.md#check-read-only-contracts) leaves caller inference unchanged and has no effect on the Odin compiler.

On a field tab, **Through calls** shows [up to eight examples per input](tools/state_bench/README.md#follow-calls-to-a-field) that end at the selected field declaration. If a helper writes both `flag` and `value`, you can follow the calls to either field. Each row identifies the first call and the final write. Click it or press **Enter** to open that exact path in a parameter tab. **Partial** means the search reached a limit. The direct writer count stays unchanged.

Click a result or use **↑ / ↓** and **Enter** to preview its source. **Back** and **Forward** navigate the preview. **Ctrl+click** opens a separate Source tab. If a file changed, refresh the index before following the result. Saved tabs keep the project-relative declaration and member or parameter identity. Reopened searches wait for **Find state writers** or **Analyze parameter** before starting analysis.

For [NASM assembly](docs/code/foreign-asm-plan.md), open the project root containing both the Odin and `.asm` files. Follow a call to its Odin foreign declaration, then click the declaration name or choose **Open ASM definition**. In assembly, click a jump target, named operand, or call to an exported Odin procedure. **Show Odin bindings** lists aliases for an exported label. Search Explorer by filename or label, or use the package filter `ASM`. Use **View → Refresh index** after changing assembly files. No assembler or libclang installation is required.

Open a [linker script](docs/code/linker-scripts.md) in Source to browse entry points, output sections, memory regions, program headers and named assignments. Click a name inside `ENTRY(...)` to open its definition in assembly or Odin. If several programs share the same entry name, choose a file in the sidebar. The package filter `LD` narrows Explorer to linker scripts. Use **View → Refresh index** after changing `.ld` files.

With [libclang installed](docs/code/foreign-c-plan.md#browse-c-in-the-desktop-app), open a local C function in Explorer to see its complete file, syntax highlighting and function outline. Follow an Odin call to its foreign declaration, then choose **Open C definition** or **Open C declaration** in the sidebar. In C, click a direct call to follow it to a C function or an exported Odin procedure. Select a C function in Outline and choose **Show Odin bindings** to find its Odin aliases. **Ctrl+click** opens a destination in another tab. Use **View → Refresh index** after changing C sources, headers or compiler settings. Visual Code, Relationships, Call Paths and Memory still analyze Odin only.

Odviser [finds C include paths automatically](docs/code/foreign-c-plan.md#automatic-header-discovery). It prefers an existing compilation database or compiler flags file. When a header is missing from an unconfigured project, Odviser checks local sources, the installed compiler, SDKs and package metadata before trying conventional directories. Explorer reports ambiguous matches. Indexing never runs the project's build.

Middle-click and release in any scrollable panel, including the Explorer file tree, Source, Outline, Inspector, and Output. Move the pointer away from the marker to scroll faster, or back to it to pause. Scrolling stays in the panel where you clicked and follows either direction when the panel has both scrollbars. Click again or press **Esc** to stop.

Source syntax highlighting uses purple keywords, teal types, pale yellow procedure names, orange strings and characters, light green numbers, blue boolean/nil literals, and green comments. Odin directives use gold. Multiline strings and nested block comments retain their colors across lines. Highlighting is cached when the selection changes, so scrolling does not tokenize the code again.

In Source view, the right panel has **Outline** and **Inspector** tabs, with Outline shown initially. Selecting a file lists its symbols in source order with colored kind icons and original line numbers. Expandable symbols start collapsed when you open a file. Use **Expand all**, **Collapse all**, or a symbol's arrow. Click a symbol or member to scroll to and highlight its line while keeping the whole file and its Explorer selection open. Long outlines have their own scrollbar and mouse-wheel scrolling. Inspector shows the file and selected symbol's details. For a declaration excerpt, **Show entire file** opens the complete file and its outline. The outline follows the displayed source independently of Explorer filters and refreshes when the displayed file changes.

Read-only exploration starts in **Visual Code** with one procedure card, normally `main`, or a type definition card when the project has types and no procedures. An imports-only project starts with an Import card. Its procedure card has typed parameters on the left and typed results on the right. Selecting a procedure in the Explorer opens its body. Press **Tab** to see its signature card. Types, imports, and procedures without an indexed body open on their own cards. Types and imports keep **Visual Code** available and never automatically fall back to Relationships. Selecting a folder replaces the view controls with folder navigation. Opening a file shows its full text in **Source** and grays out both graph views. Selecting a global, constant, or other declaration with no Visual Code representation still allows **Relationships**. Your preferred mode is remembered within the session: selecting another procedure, type, or import returns to **Visual Code** if that was your preference. Clicking **Relationships** makes Relationships your preference for subsequent selections. Selecting a node inside an authored procedure or source body keeps **Visual Code** available. Double-click a procedure card or press **Enter** to inspect its implementation. **Tab**, **Back**, or **Backspace** returns one level, and **Procedure root** returns directly to the selected root procedure. Authored graphs also use Visual Code mode.

Type cards have a fixed kind title such as **Struct**, **Enum**, **Union**, or **Alias**, with a separate name field below it. Structs show member names and types in separate table cells. Enums show member names and assigned values; unions show variant types. Maps and other type forms expose the relevant types or definition expression. Long member tables have a vertical scrollbar. In local projects, edit the cells and click **Apply** to save the declaration, or **Revert** to discard drafts. Edits preserve surrounding source, comments, field tags, and type options; invalid names, duplicate members, invalid syntax, and source files changed since indexing are rejected. Generated struct/enum edits also update their project definitions so regeneration retains them. External projects and dependencies keep these cells read-only. Source and Relationships switches retain the selected type.

Package imports have a fixed **Import** title, separate **Alias** and **Import path** text fields, and a **Required (@require)** checkbox. Leave Alias empty to use the last path component, or enter `_` to import without a namespace. Paths can be relative to the source file or use configured collections such as `core:fmt` or `vendor:sdl3`. The card shows collection and resolution status; the Inspector shows the resolved directory. **Load package in Explorer** indexes the saved import's package without changing the selected Import card. Imports configure a file before procedures execute and have no execution/value sockets. These options follow [Odin's import semantics](https://odin-lang.org/docs/overview/#import-statement).

In local handwritten source, **Apply** saves the import while preserving surrounding bytes and attributes. Changing an alias also updates its unshadowed uses in that file and matching authored graphs in that destination file. Duplicate aliases, invalid paths/names, an alias that would capture an existing use, `_` with remaining named uses, and stale source are rejected. **Revert** restores the indexed fields. External source and generator-owned import declarations remain read-only; generated imports are controlled by their authored call nodes. Source and Relationships retain the same file-local import selection, including when other files use the same alias. Foreign library imports remain separate foreign declarations.

The tab strip above the central view keeps files, declarations, and graphs open side by side. **Ctrl+click** a file or declaration in the Explorer, or a definition link in Source, to open it in a new tab. A single click or the arrow keys select a row for browsing. Double-click it or press **Enter** to open it in the current tab. Purple marks the browsing selection, and teal highlights the active tab’s file or declaration. If it is inside a collapsed branch, click the teal bar to expand the full path and scroll to the active row. Switching tabs also reveals the active row. Your filters stay in place, with the active item and its path visible even when they fall outside the results. Use **+** for an empty tab, **Ctrl+Tab** or **Ctrl+Shift+Tab** to cycle, and **×** to close a tab. **Project packages** and **Project overview** in the top toolbar each open a dedicated tab and return to it on subsequent visits.

Click **Memory overview** in the top toolbar to see where the indexed project's memory lives. **Overview** lists each allocator with its allocation sites and resets, the fields and globals that hold allocated memory, and what each procedure allocates and frees. It also warns about uses after release, double releases, mismatched allocators, temp memory stored in persistent state, and allocations for which it could trace no release. **Arena resets** shows the allocations, references and possible later uses for one reset at a time. Each finding links to its source statement and procedure graph. [See where a project's memory lives](docs/guides/procedure-graphs.md#see-where-a-projects-memory-lives) · [Review an arena reset across the project](docs/guides/procedure-graphs.md#review-an-arena-reset-across-the-project)

In the parcel depot example, **Send failed** reveals the sender’s call to `retire(&leftover)` alongside the helper’s `delete(box.content)`. [Walk through the channel handoff](docs/tutorials/channel-handoff.md).

![The Dock.ready handoff with the failed-send path selected and both cleanup statements visible in Source evidence.](docs/screenshots/channel-handoff.png)

Memory overview loads in the background when you open a project. The top bar shows the current stage and its progress. To load the overview on demand, clear **Edit → Settings → Load Memory overview when a project opens**. This setting applies across projects.

The engine walkthrough follows a temp allocation from its Odin source to an owner row, a warning and reset evidence. The baseline guide explains how to run and compare the checked-in analyzer fixtures. [How Memory overview works](docs/code/memory-overview-internals.md) · [Memory overview baseline](docs/code/testing/memory-baseline.md)

Right-click a file or directory in **Source Explorer** and choose **Exclude from analysis** to remove it from the project index and Memory overview. Grey rows can be restored with **Include in analysis**. To exclude recognized tests across the project, use **Source Explorer → Filters → Exclude test files from analysis**.

Relationships arranges declarations in labeled file frames by default. **Project packages** displays package cards directly on the canvas. Use **Group by file** in declaration views to toggle the grouping. Drag a frame header to move its nodes together, or drag an individual card to resize its frame around it. Switching the checkbox restores the arrangement and camera for that layout.

In **Relationships**, **Calls**, **Types**, and **Data** show connections for the selected declaration at the chosen depth. Use **Project packages** for the project's package imports, or **Project overview** for a combined map of calls, type references, and data uses across the project. Select a declaration to inspect its neighbors.

**Project packages** opens in compact mode by default. Each card shows the package name, relative directory, file count, and one arrow per imported package. Double-click a package header to show or hide just that package’s files. The map remembers your choice and saves positions, pan, and zoom separately for each layout.

Check **Show files** to expand the map. Import arrows start at individual file rows. Double-click a package header in this layout to focus the package. Click **All packages** or press **Backspace** on the canvas to fit the full package map in the window. This keeps your card positions and **Show files** setting. Double-click a file to open it in a new **Source** tab. Hover over a file to preview its imports in light blue. Click a file to pin its imports in yellow. You can hover over another file to compare both sets of arrows. Hover over a package header to see which files import it, or click the header to pin incoming and outgoing arrows. Incoming package arrows stay blue, and unresolved imports keep red arrowheads. Click another row or header to change the highlight, or click empty canvas to clear it.

When Relationships is your chosen mode, Explorer selection, double-click, and **Tab** stay in Relationships and focus the selected declaration's neighborhood. The arrows beside **Depth** shrink or expand the neighborhood by one hop, from 1 to 8. Depth 1 shows each declaration directly connected to the focus. **Fit all** frames the displayed graph. Dense neighborhoods start at a readable zoom; hover any card to see its name even when zoomed out. Arrow colors distinguish relationship kinds; red edges indicate unresolved or conditional relationships. Relationship cards have no value sockets because these arrows describe static references.

Inside a procedure's read-only body, calls expose their parameter types on the left and result types on the right. Round sockets carry values; square sockets show statement order. Nearby parameter uses connect directly from **Inputs**. Distant uses and uses inside separate loop views retain local **Read** nodes; mutable locals and named results retain their own bindings. Calls, argument expressions, variable stores, and local variable reads remain separate graph nodes; immediate call-result Stores are folded into attached rows by default. For example, `first_nonempty_path` has a `paths: []string` input and a `string` result connected to a **Store** node whose name field shows `selected_path`. Later uses have local **Read** nodes with that same name in their fields, connected to their consumers. **Variables** lists the variables and parameters in the current scope; the inspector can jump to a store or its next use. Select Inputs to navigate each parameter's direct consumers and distant Reads with **Next use of ...**. Authored Read nodes can choose a stored variable from the same browser.

Double-click a resolved call to enter that procedure, or press **Enter** on a selected call, branch, or loop to enter it. Each scope opens with inputs on the left and results on the right. The statement sequence runs horizontally; argument expressions and local reads sit beside their consumers, with independent inputs in separate vertical lanes. **Arrange L-R** reapplies this layout to the current scope. **Tab**, **Backspace**, or **Back** returns to the caller with its selection, camera, and node arrangement restored. Selecting a source node displays its original text and location. **Defer** opens the action registered for block exit. **Slice** shows the collection and both bounds. Select **Continue** to find its loop or post step, or **Break** to find the statement it exits. **Context** supplies the implicit Odin runtime context. **Map Type** shows the key and value types and passes the resulting type to calls such as `make`. Open **Switch** or **Type Switch** to follow the case tests, or choose a case in the inspector to open its body. **Ternary If** opens the true and false expressions separately. **Type Assertion** exposes an `ok` output when the source consumes it. **Array Type**, **Slice Type**, and **Dynamic Array Type** show the element type and any length, index domain, or fixed capacity. Nested collection types connect to each other. Open a **Procedure Literal** to inspect its parameters, statements, and returns. Calls through an immutable local procedure also open its body. **Compile-time When** shows the condition and opens each alternative. The inspector lets you inspect the condition as its own graph. **or_else** selects the successful values or the fallback. Open a computed fallback to see what runs on failure. **Struct Type** shows local struct fields, nested types, and layout directives. An explicit `---` initializer appears as an **Uninitialized** node with the declared type. Unsupported syntax stays visible as a labeled source block. Unresolved types display `?`.

The project and configured library roots are scanned recursively, excluding Git metadata, build outputs, dependency downloads, and common caches/environments. Direct imported packages are loaded. Dependencies, tests, and inactive declarations are hidden by default and can be included using the catalog filters. Target filenames and parser build tags control active/inactive entries. Indirect calls, overload resolution, and compile-time conditions are treated conservatively. **Refresh** rebuilds the catalog in a background worker. Parsing never writes source files. **Save** exports a [version 2 inspection report](docs/guides/project-files.md#catalog-export) to `.odviser/catalog.json` in the indexed project. Its absolute source paths describe the tree at export time. After moving or copying a project, save again to refresh the report. The catalog indexes Odin files; the TypeScript service and native C++ worker implementations are outside its language scope.

## Files, configuration, and conflicts

`.odviser/project.json` is versioned JSON containing authored graphs, stable IDs, signatures, types, annotations, compiler configuration, generated-file hashes, explorer layouts, and panel dimensions. Derived catalogs/ASTs are rebuilt rather than persisted. Exploration layouts retain node positions/collapse states and camera settings; their node IDs are based on the projected source order, so substantial source edits may require rearranging a view.

Generated packages each contain `odviser_generated.odin` and a `.map.json` sidecar. Authored graphs are authoritative for those files. Generation checks the previous content hash before replacing an existing generated source file. External changes or an unrecognized generated file cause a conflict and preserve the file. Move the modified file somewhere safe, reconcile the changes in the graph or a handwritten file, then generate again. Handwritten source is not overwritten. Do not rename a handwritten file to the generated filename.

Source maps associate compiler JSON diagnostics with graph/node IDs; clicking a diagnostic opens and frames its node. Errors on a procedure signature open that procedure's signature inspector. Process output is captured with exit status and bounded to approximately 2 MiB. Check/build and parsing run outside the rendering loop; the launched program runs as a separate process.

Settings accept a compiler executable, entry package, working directory, build target, Odin root, library folders, named collections, defines, and run arguments. Relative paths are relative to the project. Lists use `;`; collections use `name=path`, and defines use `NAME=value`. Run arguments are separate entries, so an argument containing spaces remains one argument. `ODVISER_COMPILER` sets the compiler default for newly created projects and acceptance fixtures. Cross-target builds require a suitable compiler/toolchain; running a binary requires a compatible host.

The CLI supports `--index`, `--index-c`, `--check-readonly`, `--explore`, and `--help`. The authoring commands below are suspended.

Run `./build/Odviser --check-readonly DIRECTORY` to check saved expectations and source comments without opening the editor. The command prints source locations, evidence and counts. It exits successfully when analysis succeeds and every recognized contract in scope verifies. For CI, include `.odviser/readonly.json` if you use saved expectations. Check the count if you expect a particular number of contracts. A valid project with zero contracts also passes.

For a mixed Odin and C project, run `./build/Odviser --index-c tests/fixtures/foreign_c` to try the read-only JSON report. It follows direct calls through foreign bindings and back to exported Odin procedures. The CLI and desktop both load libclang on demand. [C index configuration and report fields](docs/code/foreign-c-plan.md#run-the-headless-indexer)

```text
Odviser --demo DIRECTORY       create a fresh sample without replacing an existing project
Odviser --variable-declarations-demo DIRECTORY  create the declaration/assignment node demo
Odviser --generate DIRECTORY   validate and generate
Odviser --check DIRECTORY      generate and check
Odviser --run DIRECTORY        generate, build, run
Odviser --index DIRECTORY      print a tab-separated source catalog
Odviser --check-readonly DIRECTORY   check read-only parameter contracts
Odviser --index-c DIRECTORY [CONFIG.json]   print C symbols, bindings and calls as JSON
Odviser --explore SOURCE                              explore using SOURCE/.odviser

Odviser --help
```

## Validation and current boundaries

The engine acceptance tests cover procedure reuse and output, ordered side effects, multiple returns, mutation, branches/range/while loops, structs/enums/casts, invalid types/cycles/scopes, signature migration, nested duplication, persistence/history/layouts, source preservation, generated-file conflicts, compiler node/signature mapping, process stopping, named imports, foreign declarations, build tags, overloads, unresolved calls, AST data/type references and shadowing, neighborhood filters/depth, and read-only workspace containment. Visual Code checks cover isolated procedure roots with typed parameter/result sockets, typed nested calls, slice arguments, result storage, local variable bindings and shadowing, parameters, returns, multiple-result argument unpacking, active declaration selection, and string/map iteration types. Layout checks cover left-to-right connections in every nested scope, input/output placement, local Read proximity, stable ordering, independent lanes, and tall cards without overlaps. Operator checks compile advertised choices, execute linked/default values, validate literal ranges and drafts, preserve hidden inputs/wires across operation changes and JSON/history, load legacy nodes, and standardize read-only source expressions, including contextual numeric literals without casting typed operands. Variable-name checks cover scoped renames, temporary name collisions, Read selection, invalid drafts, read-only protection, persistence/history, duplicate binding IDs, and execution before definition. Store checks cover execution-linked writes, folded direct call-result bindings, multi-result storage, default inputs, selected branches, repeated loop initialization and updates, ordered writes, atomic tuple swaps, unavailable producers, and JSON/history round trips with preserved value identities. String checks compare decoded quoted/raw/triple literals with the compiler, preserve lazy fallback calls, compile raw values as data, and verify empty values, Unicode, persistence, history, and read-only protection. Fixtures are under `tests/fixtures/explore`, `tests/fixtures/dataflow`, `tests/fixtures/operators`, and `tests/fixtures/strings`.

The exploration smoke test checks the source catalog, package and procedure navigation, Explorer controls, layout save and reload, and refresh. It also verifies that generation, build, and run are blocked during exploration. This example copies Odviser's own source to a disposable folder, so the smoke can save its outputs in that copy's `.odviser` folder.

```powershell
Copy-Item -LiteralPath src -Destination "$env:TEMP/odviser-exploration-smoke" -Recurse
./build/Odviser.exe --explore "$env:TEMP/odviser-exploration-smoke" --exploration-smoke
```

The interaction smoke test replays pointer, keyboard, and UTF-8 text events through the same widget and canvas input paths used by the desktop window. It uses a fresh project under a temporary project directory, exercises selection, movement cancellation, duplication, undo/redo, deletion, caller navigation, search, pan/zoom, node insertion, and the Run button. It also creates a procedure/signature through the UI, wires its Return, inserts the procedure into the main graph, and verifies both output lines are `42`. Dialog checks cover every popup's X with content scrolled in both directions, reopening, Escape, and a narrow window. Project-switch checks cover existing source folders, spaces/Unicode in paths, invalid projects, saving edits, clearing old previews/jobs, reopening a saved project, and folder browsing:

```powershell
./build/Odviser.exe --interaction-smoke --screenshot "$env:TEMP/odviser-interaction-windows.png"
```

```sh
./build/Odviser --interaction-smoke --screenshot "/tmp/odviser-interaction-linux.png"
```

`--smoke N --screenshot PATH` opens a supplied project for N frames and saves a window rendering. The SDL backend has been exercised on native Windows. The standardized-operator additions are validated on Windows. macOS remains source-checked only.

The native String smoke checks field editing, empty values, undo/redo, preserved wiring, save/reopen, compiled string output, and populated read-only source cards. It creates its fixture under a temporary project directory:

```powershell
./build/Odviser.exe --string-smoke
```

The native literals smoke checks the spelling checkbox, invalid escape drafts, Undo/Redo, raw-string and Character editing, Save/reopen with exact bytes and wiring, and compilation/execution of every demo assertion. Its fixture and screenshot stay under a temporary project directory:

```powershell
./build/Odviser.exe --literals-smoke
```

The native parameter Inputs smoke drags typed Inputs wires into both arithmetic operands and Return, exercises Undo/Redo and Save/reopen, and compiles/runs a two-result procedure with asserted results `19` and `9`. It also checks source projection without nearby parameter Reads, Next use navigation, and a retained distant Read. Its fixtures and screenshots stay under a temporary project directory:

```powershell
./build/Odviser.exe --parameter-inputs-smoke
```

The native Read address smoke clicks the checkbox, verifies pointer output and connection validation, exercises history and save/reopen, checks the read-only source state, and compiles a pointer consumer that changes its stored variable to 42:

```powershell
./build/Odviser.exe --read-address-smoke
```

The native declaration smoke edits both name and type fields, verifies bound Read types and preserved execution wires, checks history and invalid draft save/reopen, displays source declarations, and compiles a zeroed declaration followed by pointer mutation:

```powershell
./build/Odviser.exe --declaration-smoke
```

The native sidebar smoke checks N and the edge arrows, text-focus and popup protection, canvas input isolation, both view modes, and window resizing. Its fixtures and open/closed screenshots stay under a temporary project directory:

```powershell
./build/Odviser.exe --sidebar-smoke
```

The native view-preference smoke checks disabled Visual Code controls, automatic Relationships fallback, remembered Visual Code preference, explicit Relationships choices, and selection through Explorer rows, graph cards, and Inspector links. Its fixture and screenshots stay under a temporary project directory:

```powershell
./build/Odviser.exe --view-preference-smoke
```

The native Explorer authoring smoke starts with a completely empty project and checks compact pointer placement, repeated right-clicks, absorbed click-away dismissal, Escape, arrow/Enter navigation, inert separators, disabled read-only commands, and edge placement. It also creates inside the selected directory, checks arrow-only expansion, creates declarations and an editable file procedure, and verifies source preservation, collisions, read-only protection, and Save/reopen. Outputs go to the temporary project directory:

```powershell
./build/Odviser.exe --explorer-smoke --screenshot "$env:TEMP/odviser-explorer-authoring.png"
```

The native Source smoke checks rendered syntax colors, multiline strings and nested comments, file and declaration selection, independent disclosure arrows, exact source ranges and original line numbers, graph restoration, and source scrolling. It also checks Inspector/Outline tabs, distant symbol and member jumps within the full file, destination-line highlights, independent outline scrolling, type collapse/expand, and file changes. Procedure checks cover selecting another procedure without changing modes, entering its correct body, and preserving catalog drag-and-drop into editable graphs. Its fixture and screenshots stay under a temporary project directory:

```powershell
./build/Odviser.exe --source-view-smoke
```

The native type-view smoke checks Struct/Enum/Union/Alias cards, typing in name/member cells, Apply/Revert, member-table scrolling, selection across modes, invalid edits, read-only protection, and managed type regeneration. Its project and screenshots stay under a temporary project directory:

```powershell
./build/Odviser.exe --type-view-smoke
```

The native import-view smoke checks alias/path typing, Required, source-preserving saves and alias refactoring, automatic names, Explorer selection, all three views, loading without fallback, Revert, stale-file conflicts, and read-only fields. Its fresh fixtures and screenshots stay under a temporary project directory:

```powershell
./build/Odviser.exe --import-view-smoke
```

The native branch smoke checks the N sidebar, multiple else-if clauses, typed conditions, visible execution trees, Undo/Redo, save/reopen, branch navigation, read-only source branches, and compiled first-match execution followed by a shared continuation. Its fixture and screenshots stay under a temporary project directory:

```powershell
./build/Odviser.exe --branch-smoke
```

The native Store folding smoke checks attached multi-result rows, distinct original call outputs, variable editing and selection, continuation socket mapping, expansion/collapse, saved state, source reprojection, Undo/Redo, and compiled output. Its artifacts stay under a temporary project directory:

```powershell
./build/Odviser.exe --store-folding-smoke
```

The native Store sidebar smoke edits statement modes and tuple rows, preserves initializer sockets across zero mode, edits names/types/values, checks Undo/Redo and save/reopen, verifies read-only source controls, and compiles/runs a simultaneous swap. Its fixtures and screenshots stay under a temporary project directory:

```powershell
./build/Odviser.exe --store-sidebar-smoke
```

The variable-card smoke test checks fixed Store/Read titles, editable names and bound-use renames, Read selection, string initializer entry, undo/redo, preserved wires, invalid draft save/reopen, and compiled output. It creates its fixture under a temporary project directory:

```powershell
./build/Odviser.exe --variable-smoke
```

The native operator smoke uses a fresh project under a temporary project directory. It selects operations and input types, edits both operands, verifies text focus and undo/redo, connects and cuts a wire, changes socket arity, saves and reopens valid/invalid drafts, and builds/runs a result of 42:

```powershell
./build/Odviser.exe --operator-smoke --screenshot "$env:TEMP/odviser-operator-windows.png"
```

This is a first implementation with compiler-backed validation. Procedure-body exploration projects typed value flow from source while retaining unsupported expressions as source blocks; it remains read-only. Type aliases, indirect calls, ambiguous overloads, and complex compile-time selection may remain unresolved. Catalog refresh is explicit. Pointer/collection/union authoring, `defer`, advanced compile-time authoring, arbitrary selection extraction, live evaluation, unrestricted source round trips, and macOS release validation remain follow-up work.

See [ARCHITECTURE.md](ARCHITECTURE.md) for module boundaries and extension points.

Upstream interfaces: [Odin vendor packages](https://pkg.odin-lang.org/vendor/), [Odin parser](https://pkg.odin-lang.org/core/odin/parser/), [Blender node navigation](https://docs.blender.org/manual/en/3.6/interface/controls/nodes/introduction.html), [Blender sidebar keymap](https://github.com/blender/blender/blob/main/scripts/presets/keyconfig/keymap_data/blender_default.py), [Blender right-side region](https://github.com/blender/blender/blob/main/source/blender/editors/space_node/space_node.cc), and [SDL3](https://wiki.libsdl.org/SDL3/FrontPage).

## License

Odviser's code and documentation are available under the [MIT License](LICENSE). The bundled Noto Sans font is covered by the [SIL Open Font License 1.1](src/desktop/fonts/OFL.txt).
