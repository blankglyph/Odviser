# Explore relationships between declarations

Before you change `ship` in the parcel depot, what depends on it, and what does it depend on? The **Relationships** view answers that for any procedure, type, global, or constant. It maps the calls, type uses, data references, and imports that Odviser finds in the source. Each arrow points from the declaration that uses something to the thing it uses.

This tutorial uses the small [relationships demo](../../demos/relationships). It has two packages: `depot` in [main.odin](../../demos/relationships/main.odin) and `route` in [route/route.odin](../../demos/relationships/route/route.odin). The demo was built to include every kind of relationship.

## Open the depot

[Build Odviser](../../README.md#build-and-launch), then run this from the repository root. The depot opens read-only. Odviser saves browsing state in `demos/relationships/.odviser`. On Linux, use `./build/Odviser` with the same arguments.

```powershell
./build/Odviser.exe --explore demos/relationships
```

1. Choose **Relationships** above the workspace.
2. In **Source Explorer**, expand `main.odin` and double-click **ship**. The canvas shows **Neighbors of depot.ship**, and the editor tab is renamed to `ship`.

## Read a neighborhood

The focused declaration has a highlighted card labeled **Focus**. Every card shows the declaration's name, its kind and package, the start of its signature, and its line number. Hover over a card to see its file and line.

**Group by file** is checked at first, so cards are grouped by source file. `ship`, `main`, and the other `depot` declarations share the **main.odin** frame. `pick_van` and `load` are in **route.odin**. Clear the box to arrange cards by direction instead. The cards that use `ship` move to the left. Here, that is `main`. The declarations that `ship` uses move to the right.

![Neighbors of depot.ship grouped by file. main.odin holds ship, main, parcels_sent, accept, Parcel, and audit. route.odin holds pick_van and load. The Unresolved frame holds label.](../screenshots/relationship-neighbors.png)

The arrow color shows the kind of relationship. The legend in the bottom-left corner of the canvas uses the same colors.

| Color | Kind | Example in the depot |
| --- | --- | --- |
| Green | **Calls**: a procedure calls another procedure. | `ship` calls `accept`, `route.pick_van`, and `route.load`. |
| Purple | **Types**: a declaration names a type. | `ship` takes a `^Parcel`. The `Parcel` struct has a `route.Zone` field. |
| Yellow | **Data**: a declaration reads or writes a global or constant, or passes a procedure as a value. | `ship` increments `parcels_sent`. `accept` compares against `MAX_WEIGHT`. `main` passes `describe` to `ship`. |
| Blue | **Imports**: a package imports another package. | `depot` imports `route`. |
| Red | **Uncertain**: static analysis can't confirm whether the call runs or what it calls. | `ship` calls `audit` only inside `when ODIN_DEBUG`. `label(parcel)` calls whatever procedure was passed in. |

Unresolved targets have no declaration to point to. With **Group by file** checked, Odviser collects them in an **Unresolved** frame. `label` is a parameter of `ship`, so Odviser can't tell which procedure it calls. Check the call sites of `ship` to find out. In this demo, `main` passes `describe`.

To move to another declaration, double-click its card, or select it and press **Enter**. **Back** leaves the focused view for the project's package map.

## Narrow the map with filters

The checkboxes above the canvas show or hide the relationship kinds available in the current view. **All** turns those kinds on or off. When only some kinds are selected, **All** shows a dash.

Clear **Types** and **Data** to keep only **Calls** and **Uncertain**. Now you can see what `ship` does when it runs. It always calls `accept`, `pick_van`, and `load`. It might also call `audit` or `label`.

![The same neighborhood showing only Calls and Uncertain. Green arrows lead from ship to accept, pick_van, and load. Red arrows lead to audit and label.](../screenshots/relationship-filters.png)

The Inspector has shortcuts for common filters. Select a card first.

- **Calls / callers** shows only call arrows.
- **Type relations** shows only type uses.
- **Data uses** shows only data references.
- **All neighbors** shows calls, types, and data together.

Filters don't change the focus. If you select **Parcel** and click **Type relations**, its users appear on the left and `route.Zone` appears on the right.

## See further with Depth

**Depth** at the top right sets how many steps the map follows from the focused declaration. It starts at 1, which shows only direct neighbors. Click **›** to raise it to 2. The `ship` map now includes the neighbors of its neighbors, such as `route.Van` and the global `route.vans` used by `pick_van`. The maximum depth is 8.

Larger depths are useful for questions like "what eventually touches this global?" They also grow quickly in a real project. Use a filter to keep the map readable.

## Arrange the canvas

- **Group by file** puts cards in frames by source file. Drag a frame's header to move the whole file. Clear the box to arrange cards by direction, with users on the left and dependencies on the right.
- Drag a card to move it. Arrows can pass behind other cards. In the filtered map above, the arrows from `ship` to `pick_van` and `label` run behind `main` and `accept`. Move a card if an arrow is hard to follow.
- Press **H** to collapse the selected cards down to their titles.
- **Reset layout** returns the cards to their default positions.
- **Fit all** (or **Home**) brings every card into view. **Fit node** (or **.**) zooms to the selected card.
- Drag with the middle mouse button to pan. Use the wheel to zoom.
- **File → Save** (**Ctrl+S**) saves your arrangement and notes in the workspace. The source isn't changed.

## Use the Inspector

Selecting a card shows that declaration in the Inspector:

- Its kind, package, and full signature. Structs also list their members.
- **Show source file** opens the declaration in a Source tab.
- **Related declarations** lists the neighbors, one per row, such as **used by / Call / main** or **uses / Data / parcels_sent**. Click a row to move the focus there. A count of outgoing and incoming relationships follows the list. The list stops at 16 rows; **All neighbors** shows the rest on the canvas.
- **Favorite**, **Tags**, and **Notes** attach your own annotations to the declaration. **Save annotation** keeps them in the local workspace, even for a read-only project. In **Source Explorer → Filters**, **Favorites** and the **Tag filter** find annotated declarations again.

Right-click a card and choose **Open source in new tab** to read its source without leaving the map.

## Zoom out to the whole project

Open either map from the top toolbar beside **Memory overview** or from the **View** menu.

- **Project packages** opens in compact mode by default. Each card shows the package name, relative directory, file count, and one arrow per imported package. Hover over a card to read a shortened path. Double-click its header to expand or collapse that package in place. The tab remembers the mode, and each layout keeps its own card positions, pan, and zoom.
  - Check **Show files** to expand the map. Each card lists its indexed Odin files alphabetically, following the Explorer’s test and inactive-file filters. Double-click a package header in this layout to focus the package. Click **All packages** or press **Backspace** on the canvas to fit the full package map in the window. This keeps your card positions and **Show files** setting. Select a package and press **H** to collapse or expand its file list.
  - In an expanded card, each arrow starts at the file that imports the destination package. In the depot, the arrow runs from `main.odin` to `route`. Unresolved imports are red. Hover over a file to read its name and preview its imports in light blue. Click a file to pin its imports in yellow, then hover over another file to compare them. Moving the pointer away clears only the light-blue preview. Double-click it to open it in a new **Source** tab while keeping the package map open.
  - Hover over a package header to highlight incoming arrows and list importing files, including files in collapsed cards. Hold **Shift** and scroll over the header to read longer lists. Click a package header to pin its arrows. Yellow arrows show what the selection imports. Blue arrows show which files import the selected package. Red arrowheads mark unresolved imports. Click another header or file to switch the highlight, or click empty canvas to clear it.
- **Project overview** shows calls, type references, data uses, and uncertain declaration relationships. Use **Project packages** for imports. Double-click any card to focus on it.

Three options in **Source Explorer → Filters** change what every map includes:

- **Dependencies** adds packages outside the project, such as `core:fmt`.
- **Test files** adds declarations from test files.
- **Inactive** adds declarations excluded for the current platform, such as the code in a `_linux.odin` file when you're on Windows.

## Follow calls with Call paths

For procedures, **Call paths** turns the map into a call graph you can follow step by step. Select `ship` and click **Call paths**.

- **Calls from** shows the procedures `ship` calls directly.
- **Callers of** shows the procedures that call `ship`.
- **Find path to…** asks for a destination procedure. It then shows one shortest route of resolved calls. Choose `route.load` to see **ship → route.load · 1 call**. Known paths to unresolved calls stay visible, so you can see where static tracing stopped.

Click an arrow to see the exact call in the **Source** panel. In the Inspector, **Open in Source tab** opens that line in the whole file. Select another procedure and click **Start path here** to continue from it. **Back** returns you to the map you came from.

To try call sites on a project with more callers, see [Find who calls dispatch](../../demos/control-flow/README.md#find-who-calls-dispatch). To follow a route through several packages, see [Trace a call path across packages](exploring-source.md#follow-a-call-from-main).

## What the map shows and what it doesn't

Relationships come from reading the source, not from running the program. An arrow means the code contains a reference. It doesn't mean the reference runs every time. A call inside an `if` is still a green arrow. Only references inside `when` code and references Odviser can't resolve, such as calls through procedure values, are marked uncertain.

A pair of cards gets one arrow per kind, even if the reference appears several times. Use **Call paths** when you need each call site. For how the index finds and resolves these references, see [How the engine finds those edges](exploring-source.md#how-the-engine-finds-those-edges).

## Keyboard and mouse reference

| Action | In the Relationships view |
| --- | --- |
| Focus on a card | Double-click, or select and press **Enter** or **Tab** |
| Leave the focused view | **All packages** for packages, **Back** for declarations, or **Backspace** for either |
| Fit everything / fit the selection | **Home** / **.** |
| Select every card / box-select | **A** / drag across empty canvas |
| Collapse or expand selected cards | **H** |
| Pan / zoom | Middle-drag / mouse wheel |
| Open a card's source in a new tab | Right-click → **Open source in new tab** |
| Save the arrangement | **Ctrl+S** |
