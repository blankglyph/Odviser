# Project files, source edits, and compiler jobs

Odviser stores the project's access preference in `.odviser/access.json`. A missing or invalid setting defaults to read-only. A project can carry `{"writable":true}`, but authoring is currently suspended for every project. Hover over **File → Project mode** to see why. [Access setting](../../src/app/project_access.odin)

Projects use their own `.odviser` folder for browsing state and analysis data, including read-only projects and bundled demos. [Project opening](../../src/app/exploration_workspace.odin)

## What lives where

A folder picked in the editor or passed on the command line opens at the selected path.

| Relative to | File | What to look for |
| --- | --- | --- |
| Project | `.odviser/access.json` | The optional `writable` preference. It travels with the project. |
| Authored project | `.odviser/project.json` | The graph and socket IDs, wires, settings, annotations, view layouts, and hashes of generated files. Odviser creates this file when you save an authored project. |
| Authored Odin package | `odviser_generated.odin`, or a selected `.odin` file | A whole generated file by default. A procedure created in an Explorer file goes into a marked section of that file. |
| Generated source | Adjacent `.map.json` file | Which graph and node produced a given line. The compiler job receives a copy of the current mappings in memory. |
| Authored project | `.odviser/build/program` (or `program.exe`) | The program compiled from this project. The Odviser editor executable itself lives in the repository's top-level `build` folder. |
| Explored project | `.odviser/project.json` or `.odviser/layout.json` | Exploration metadata includes arrangements and notes. A sidecar preserves an authored project or an older absolute-path primary. |
| Project save lock | `.odviser/project.lock` | Coordinates project document, workspace and tracking snapshot writers. Leave it in place while Odviser is running. The operating system releases the lock on close. |
| Explored project | `.odviser/catalog.json` | **Save** exports a [source catalog for inspection](#catalog-export). |
| Project | `.odviser/workspace.json` or `.odviser/exploration-workspace.json` | **Save**, closing Odviser, and switching projects record open tabs and their active views, filters, and positions, along with Explorer and panel settings. Tabs reopen from the current source index. |
| Project | `.odviser/cache/` | `index.bin` holds the base index. Edits update `index.bin.changes` and write changed file records under `index.bin.records/`. Unchanged reopens write nothing. Deleting the cache directory makes the next index rebuild it. [Base format](../../src/engine/index_cache.odin) · [Incremental saves](../../src/engine/index_changes.odin) |
| Project | `.odviser/analysis-exclusions.json` | File, directory and test exclusions, plus the option to include Git-ignored files. Changes save immediately. |
| Project | `.odviser/cache/memory.bin` or `memory-tests.bin` | Rebuildable Memory Overview snapshots. |
| Project | `.odviser/memory-reviews/`, `memory-*.json`, `memory-*.md`, `tracking-snapshot.json` | Finding decisions, exported reports, and the imported tracking snapshot. |
| Project | `.odviser/readonly.json` | [Read-only expectations](../../tools/state_bench/README.md#saved-expectations) for procedure inputs. The editor saves each change immediately. |
| OS user settings folder for Odviser | `window.json`, `memory-preload.txt`, `memory-investigation-view.txt` | App-wide window and memory preferences. |
| OS user settings folder for Odviser | `recent-projects.json` | The ten most recently opened project paths. The newest entry is the default at launch. |

## Saving from more than one window

Odviser checks the contents or absence of each file under the project lock before publishing its replacement. This works across windows and processes. Each replacement is atomic. A Save can complete the document before a workspace or report fails. The error identifies what still needs attention.

- **Notes, tags, favorites and graph arrangements** belong to the project document. An edit in another window can block saving this document. Copy any unsaved work you need before discarding it and reopening.
- **Workspace preferences** include panel sizes, catalog filters, relationship controls and Memory filter settings. The authored and exploration workspaces have separate revisions. A stale window cannot replace a newer workspace, even on exit. Manual edits stay unsaved on failure. Restore permissions and retry Save, or reopen the folder to load the other window's changes after confirming any discard.
- **Memory Overview** keeps its grouping, confidence, evidence and intentional-only filters, analysis limits display and panel split in the project workspace even when the tab is closed. Closing it leaves it closed at startup. Opening a new Memory tab starts on Map. **Return to overview** restores the investigation’s search and row while keeping the current filters. Analysis results, finding selections and unfinished review reasons are excluded from workspace files.
- **Inspect intentional finding** and **Resume review** keep the current search and filters. A selected finding outside the results appears separately above the list and stays available in the details panel. It remains excluded from filtered counts and exports.
- **Visibility** applies across tabs. Dependencies, Test files and Inactive control Explorer and relationship projections. Test files also changes the scope of Memory analysis. These controls use the existing index. The separate analysis exclusions setting can require a new index.
- **Relationship controls** belong to each tab. Grouping, depth and edge filters stay with that tab through mode changes, Back and Refresh. You can change these controls while Refresh rebuilds a neighborhood. The replacement map uses the latest settings. If the focus is missing or ambiguous, Odviser opens the project map with the tab's filters.
- **Relationship layouts** are shared by tabs showing the same projection. Grouped and ungrouped maps have separate arrangements. Saved layouts associate card positions and collapse state with declaration keys so inserting a neighbor does not give it another card's layout. Navigation remembers the destination, camera and primary selection. Additional selections may be dropped when the projection changes.
- **Navigation** including the active tab, search text, scroll position and expanded folders is saved when possible. Navigation alone does not prevent switching projects or closing a read-only session.
- **Saving during startup** records preferences immediately. If the first tab is still waiting for its initial graph, the workspace records that pending choice. When the index is available, Odviser uses the normal startup selection for the current project. A user-created blank tab stays blank. An unavailable source bookmark never requests default navigation.
- **Imported observations** use a single saved snapshot per project. A conflicting import leaves the displayed run and the chosen input path available. Use **Reload saved observations** to inspect the current run, then import again if you intend to replace it.
- **Caches and reports** are replaceable outputs. A late cache write can cause another rebuild, but the source and settings checks still apply when using it. Report exports publish complete files. They do not merge edits or protect custom changes to earlier exports.

## Diagnostic outputs

For `--profile-output` and `--screenshot`, choose a path such as `.odviser/profiles/navigation.json` or `.odviser/screenshots/overview.png` within the explored project, or a file outside the source tree. Relative paths start at the command's working directory.

Odviser reserves the project documents, settings, catalog and Memory report names in the table above, along with their locks, temporary metadata files and the entire `cache`, `memory-reviews` and `build` directories under each `.odviser` folder. Program-wide settings and their locks are also reserved. Use the corresponding Save or export command to update those files.

The app checks requested paths at startup and again before writing. Choose a regular file without symbolic links, junctions or multiple hard links. A rejected output leaves the previous file intact.

## Moving or copying a workspace

Copy `.odviser/memory-reviews/` and `.odviser/tracking-snapshot.json` with the project to keep review reasons and the active run. Decisions apply only when the finding evidence, build target, defines, test mode and equivalent finding count still match. Changed findings remain in review history. Reopening a finding in one copy leaves the other copy unchanged.

Memory analyzes indexed source. Changing the compiler command or its installation path alone keeps reviews when the evidence is identical. Collection roots, package selection and exclusions can change which declarations participate in a finding. Odviser checks the resulting evidence and equivalent finding count instead of tying a decision to those paths.

Each project window keeps one unfinished Memory review in memory. **Close review** hides the editor. Selecting another row, changing scope, refreshing the index and saving the workspace all leave the draft intact. Use **Mark intentional** to publish the reason, or **Discard draft** to cancel the edit. Finish or discard the edit before starting another review or reopening the finding. Switching projects or quitting asks before discarding a pending draft.

Under **Review and export**, choose **Resume review** when the evidence and number of equivalent findings still match. Otherwise restore the original source and settings or copy the text. **Edit → Copy review draft** also works while analysis is unavailable. Drafts are excluded from saved documents and reports and cannot survive a crash.

When two windows edit the same finding, the first save wins. Choose **Reload latest review and keep draft** to see the saved decision alongside your draft, then decide whether to submit it. Refreshing the index does not accept a newer revision on your behalf. A change to a different finding does not invalidate your edit.

Each save compares the exact version 2 record that the editor loaded, including reopened findings, and writes a fresh revision token. Odviser holds a project-local `memory-reviews/reviews.lock` from comparison through atomic publication. Leave this file in place while Odviser is running. The operating system releases the lock on close. External tools that ignore the lock can still race a save.

Notes, tags, favorites, and saved graph positions follow project-local declarations when the folder moves. Odviser stores relative paths in declaration keys and in both ends of a saved call path. External declarations keep their own paths. These associations still depend on the file and declaration names, and some views also use source offsets.

Local compiler paths, entry packages, working directories and exclusions travel with the project. External paths still refer to their original locations. A bare compiler command such as `odin` still uses the system search path.

**Source Explorer → Filters → Include Git-ignored files** defaults to off, including for existing projects. Odviser asks the installed Git to identify ignored, untracked paths under the project root. Git applies nested `.gitignore` files, exceptions and its standard excludes. A standalone folder with a root `.gitignore` also works without creating a repository in the folder.

If Git is unavailable or the query fails, Odviser continues with the other exclusions. **Filters** shows a warning in the editor. The `--index`, `--index-c` and `--check-readonly` commands warn on standard error. Ignored sources can then appear in the catalog or change the contract check result.

Turning this option on sets `include_git_ignored` to `true` and restarts indexing. This also affects `--index` and automatic C discovery. Built-in directory skips and explicit exclusions still apply. Use **Refresh** to pick up edits to ignore rules while Odviser stays focused.

Until the first exclusion edit, Odviser uses the rules in the project document. Each edit, including a change to **Include Git-ignored files** or **Exclude test files from analysis**, saves the complete rule set in `.odviser/analysis-exclusions.json`. This file takes precedence when reopening the project. Project documents, exclusion settings and Memory report configurations store local rules relative to the project root (for example, `./archive`). Absolute external rules stay absolute.

Save the workspace before copying the project, and include its `.odviser` folder. Version 2 of both workspace files stores project-local source bookmarks relative to the opened folder. Active tabs, unopened tabs, and saved navigation resolve those bookmarks against the new location. A missing local file stays unavailable even if the original project still exists.

Odviser skips unsafe source bookmarks and reports the problem while restoring the rest of the workspace. A local bookmark cannot traverse a parent directory, symbolic link or Windows junction. An absolute bookmark must match a source in the current catalog, such as an indexed library dependency. Odviser checks paths again when reading source from disk, including when you activate a previously unopened tab. Source history and indexed excerpts can still show their previously loaded text until you refresh.

On Windows, a project path can contain short directory names such as `RUNNER~1`. Odviser expands those names when comparing the requested path with the opened file. A different destination still prevents the file from opening.

Close the project before moving or renaming its folder. While it is open, Odviser retains a directory handle for that session. If the folder disappears or another folder takes its place, Odviser refuses to save into the old location, even if the replacement contains identical documents. Restore the original folder at its original location and retry Save to keep unsaved changes. Reopening the replacement starts a new session and can require discarding unsaved edits.

The handle is never serialized. Each copy gets its own identity when opened. Removing the cache or recreating `.odviser` leaves the project folder identity intact. Existing document revision checks still protect files removed or changed after opening.

Saved read-only expectations travel with the project folder. Include `.odviser/readonly.json` when making a copy for another machine or a CI run. Odviser checks the relative path, package, procedure, input position and parameter name. If a declaration moves within the file, the expectation follows it. After a rename or a move to another file, review the invalid entry under **View → Read-only contracts**, choose **Remove saved**, then mark the new input.

## Upgrading during alpha

Back up `.odviser` before upgrading. Cross-version migration is unsupported. Opening a project does not scan other locations for old files.

- Current exploration documents use `exploration_source` set to `"."`. Odviser skips absolute owners and never merges notes or layouts across documents. It preserves an older primary and uses `layout.json` for new saves. Saving can replace an old absolute-owner layout. Unreadable, malformed, conflicting or unsupported project documents block replacement.
- Exploration saves stage the new document, then hold the project lock while comparing both files against their SHA-256 digests or absence at open or last successful save. Odviser publishes the replacement atomically only if both still match. On conflict, keep a copy of unsaved edits before reopening. External tools that ignore the lock can still race the final comparison and replacement.
- Odviser checks workspace settings and bookmarks before displaying any tabs. Invalid preferences return to defaults and an unsafe tab opens as a blank Source tab. Malformed JSON, unsupported versions and documents that cannot be decoded start with a default workspace. Odviser shows a notice and checks the original file revision before the next workspace save, including on close or project switch.
- Workspace limits guard against excessive allocations from compact JSON. A workspace can contain up to 1,024 tabs and 100,000 array separators across all arrays. Files over 64 MiB and unreadable files are protected from replacement. A save that would exceed these limits reports an error.
- Only `v2-*.json` reviews and `tracking-snapshot.json` restore automatically. Older files remain in place. You can [import a supported tracking snapshot](tracking-snapshot.md) manually.
- Incompatible binary caches rebuild as needed. Odviser leaves obsolete files outside its current cache paths alone.

## Resetting the caches

Close Odviser and delete only **`.odviser/cache/` inside the affected project**. Keep the rest of `.odviser` to preserve notes, layouts, workspace state, exclusions, reviews, reports, and imported observations. No cache migration is required. Either cache writer can create the directory and its local `.gitignore`.

- **Source index** rebuilds on open or refresh. Odviser checks source contents even when timestamps match. It rechecks references when definitions change. A different project root, parser, cache format, or indexing configuration can require a full rebuild. The `--index` command can read the cache but never saves it.
- **Memory Overview** rebuilds during background preload or when requested if preload is off. It verifies the source and checks the snapshot against the catalog, build settings, and test mode. Missing or invalid snapshots trigger fresh analysis. The two test modes have separate files.
- **Session data** such as parsed syntax trees, canvas lookups, and the Explorer tree stays in RAM. Switching projects retires the previous project's analysis jobs. The saved `catalog.json` is an export for inspection. Odviser does not use it to rebuild the index.

Both disk caches save automatically, independently of **Save**. A failed cache write leaves the analysis usable in memory. Neither writer redirects data to a shared cache.

### When analysis is checked

Odviser checks the active project and resolved analysis settings before accepting an index preview, completing indexing, attaching a background syntax batch or installing Memory results. Applying analysis settings starts a new index. A change to the project's exclusion file also triggers a settings check when the filesystem reports it. If the effective settings change, Odviser retires the previous catalog and its Memory readers together.

Windows directory notifications and Linux inotify flag possible edits between source discovery and result installation. A notification holds the new result for a background comparison of filenames and content hashes, including imported packages. Odviser checks again for changes during that comparison. Changes to unrelated files can cause a comparison, but only a changed input requires a new index. A cache write already underway may finish for the earlier snapshot. Future loads still validate the source hashes and analysis keys.

Regaining window focus checks the exclusions and starts a background content comparison even if timestamps and sizes look unchanged. Confirmed changes automatically refresh the index and invalidate Memory. **Refresh index** also starts a fresh comparison and rebuild on demand.

These checks do not provide a transactional snapshot of a changing filesystem. With incomplete notification coverage, Odviser requests an extra background comparison at handoff. On an unmonitored path an edit after the last read can remain undetected until the next validation. An already displayed view can also remain unchanged while the window stays focused. Use **Refresh index** after editing externally if you want to force an immediate refresh.

## Catalog export

In an explored project, **Save** writes notes, layouts and workspace state immediately. Repeated saves share one pending catalog export. Switching projects or closing Odviser waits for that export when necessary. Ordinary autosaves leave `catalog.json` alone.

Odviser prepares the report in a temporary file under `.odviser`. It compares the source inventory and content hashes in the background, checks the active project and settings again, and replaces `catalog.json` only after validation succeeds. Changed inputs trigger a refresh. On filesystems with incomplete change notifications the final comparison can briefly delay publication. If changes continue through three retries, Odviser reports a failure and keeps the previous report. Changes after the final check require another **Save**.

**Deferred alpha hardening (persistence audit issue 7).** The audit reproduced an external process changing the temporary report after the worker finished. Odviser published the substituted bytes as `catalog.json` and reported success. Revisit this when changing staged publication, supporting shared or untrusted project directories, or preparing to leave alpha. Test both in-place edits and file replacement. On detection, preserve the previous export, report the failure and avoid deleting another process's file.

If indexing is cancelled, the index is incomplete, or the export fails, Odviser reports the error and leaves the previous export intact. A failure while switching keeps the outgoing project open. Correct the problem, refresh the index if needed, and choose **Save** to retry.

The report is a snapshot of the published index, including dependencies and inactive declarations regardless of Explorer filters. Odviser never reads it to select a source directory, restore a workspace, or populate a cache. Deleting it has no effect on those operations. The `--index` command prints a summary and leaves the report alone.

### Version 2 fields

| Field | Meaning |
| --- | --- |
| `format_version` | Integer `2`. This version belongs only to the catalog export. |
| `source_root` | Absolute directory of the indexed source tree at export time. |
| `analysis`, `file_count` | Description of the analysis limits and number of indexed files. |
| `declarations` | Array of declarations with a key, name, package, kind, signature, members, documentation, restrictions, source location and flags. `project_source` distinguishes project declarations from external dependencies. |
| `relationships` | Array of edges with `from_key`, `to_key`, `label`, `kind` (Import, Call, Type or Data), `source` and the boolean flags `unresolved`, `conditional` and `nested_procedure`. An unresolved endpoint may have no matching declaration. |
| `diagnostics` | Array of messages with a source location, warning flag and numeric graph and node IDs. |

`source_root`, declaration `package_path` and nonempty `source.file` values use absolute paths with forward slashes. A location also has `line`, `column`, `offset` and `end_offset`. An empty file or zero line indicates unavailable location information. External paths can lie outside the project. Treat declaration and relationship keys as opaque references within this report. They can contain paths and can change across exports. Review paths and source excerpts before sharing the file.

Moving or copying a project leaves the previous report unchanged until the next **Save**. Open the new directory and save to regenerate paths and keys from its index. The old directory need not exist.

### Compatibility policy

Readers should check `format_version`, ignore unknown optional fields within a supported version, and report unsupported versions. Adding optional fields can retain the version. Removing or renaming a field, adding a required field, or changing a field's type, meaning or path convention requires a new integer version and corresponding tests and documentation. Project documents, workspace state, Memory reports and binary caches have independent formats.

Odviser has written two version 1 variants. The earlier one included `workspace_root` for the export destination and the later one omitted it. Readers supporting either variant should use `source_root` for source ownership and treat `workspace_root` as optional historical information. Version 2 omits `workspace_root`. Use the report's actual file location if you need its destination. [Exporter](../../src/app/catalog_export.odin) · [Schema and relocation tests](../../src/app/catalog_export_test.odin)

## App-wide settings

The user settings folder is `%LOCALAPPDATA%\Odviser` on Windows, `$XDG_CONFIG_HOME/Odviser` (default `~/.config/Odviser`) on Linux, and `~/Library/Application Support/Odviser` on macOS. Odviser remembers a project when it opens, saves window placement on exit, and saves the two Memory preferences when changed. Startup tries recent folders in order, then falls back to the bundled demo or the application folder. There is no app-wide analysis cache.

## Project format

The project format is currently version 2. Loading checks the version and normalizes `next_id` so a later edit cannot reuse an existing object's ID. **Undo** restores serialized project snapshots. The editor keeps the latest generated-file hashes across undo so the next Generate can still recognize what it last wrote. Undo history ends when you switch projects. [Bundled demo walkthrough](../code/README.md#follow-a-program-through-the-code) · [Format and history](../../src/engine/model.odin) · [Load-time normalization](../../src/engine/store_nodes.odin)

## Which action writes which file?

In the current build, **Save** records notes, layouts, and browsing state. The authoring behavior below is documented for development reference.

On close or switch, Odviser saves dirty project state and the current workspace, skipping an empty tab set or a workspace still being restored. If notes or layouts cannot be saved, choose **Stay** to retry or **Discard changes** to leave. A pending [catalog export](#catalog-export) finishes before the outgoing index is retired. Metadata files are written to temporary files beside their destinations and replaced individually, so a later failure can leave earlier files saved.

- **Save** records the current project, including incomplete graph edits. This lets you close a project with an invalid draft and come back to fix it. **Generate** validates the authored graphs, writes source and line maps, and saves the updated project. [Editor commands](../../src/app/main.odin) · [Generated output](../../src/engine/generate.odin)
- **Create procedure** on an Explorer file creates a graph, associates it with that file, and gives it an initial Return. For a procedure with results, the editor also creates declarations to supply zero values. The creation dialog generates that destination immediately. Later Generate actions replace its managed section while preserving its handwritten prefix and suffix. [Explorer procedure creation](../../src/app/explorer_authoring.odin) · [Marked sections and source preservation tests](../../tests/source_authoring.odin)
- **Apply** on a writable type or import card edits the corresponding Odin declaration. For an import alias change, the editor identifies references in that file that use the old alias. A local that happens to have the same name keeps its meaning. The editor parses the candidate text and checks that the file on disk still matches the original before replacing it and rebuilding the view. [Import alias handling](../../src/engine/import_definitions.odin) · [Source replacement](../../src/engine/type_source_editing.odin) · [Type editor](../../src/app/type_view.odin)

**If Generate reports a file conflict**, inspect the named file and its diff. The stored hash covers the entire file, including handwritten text around a managed section. Preserve any edits you need before reconciling the file with the last generated version. The writer checks every target before it starts replacing files. Each Odin file is replaced separately, so an I/O failure during a multi-file write can leave earlier files updated. [Write sequence](../../src/engine/storage.odin)

## From Check or Run to a diagnostic

**Check**, **Build**, and **Run** all generate first. The compiler worker resolves the entry package and working directory from the project config. It passes configured collections, defines, and target to the compiler. **Check** asks Odin to check the package. **Build** requests an executable. **Run** builds and then launches it with the configured run arguments if the build succeeds. The worker collects standard output and standard error while the editor polls for completion. [Settings model](../../src/engine/model.odin) · [Compiler command and process worker](../../src/engine/jobs.odin)

| Symptom | Where to look |
| --- | --- |
| Generate identifies an invalid card | Its diagnostic already contains a graph and, when available, a node ID. Start at that card's inputs, scope, and execution order. |
| Odin reports a compile error on a generated line | The worker matches the reported path and line against the current source map. A match can select the responsible node or procedure. A diagnostic in handwritten code opens its source location. |
| A successful build prints an unexpected value | Compare the generated Odin and the captured output. For a wrong relative file path at runtime, inspect `working_directory` and `run_arguments` in the project settings. |
| Check, Build, and Run are unavailable | Authoring is suspended for all projects. |

The acceptance tests include a compiler error mapped to a call, a signature error mapped to its procedure, a stopped executable, and generated-file conflicts. [Compiler and persistence tests](../../tests/acceptance.odin) · [Read-only workspace tests](../../tests/exploration_workspace.odin)
