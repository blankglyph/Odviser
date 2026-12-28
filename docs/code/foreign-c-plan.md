# Local C navigation and call analysis

Phases 1 through 3 cover the engine, read-only CLI and desktop source navigation. Mixed-language graph queries and automatic C change detection are planned for phases 4 and 5.

## Browse C in the desktop app

Install libclang and its matching resource headers. Set `ODVISER_LIBCLANG` to the absolute path of the shared library or DLL to override library discovery. Open the directory containing the Odin and C files. Odviser scans local `.c` files and their included project headers during indexing. If libclang is unavailable, the Explorer reports the problem and Odin navigation remains available.

The desktop and CLI share [automatic header discovery](#automatic-header-discovery). The desktop also reads an optional `odviser-c.json` file at the project root. The [configuration example](#run-the-headless-indexer) shows how to select standalone headers, include paths, compiler settings and library roots. The CLI takes the same file as its optional second argument. Use **View → Refresh index** after changing C files, headers, the compilation database or this configuration.

Try the [mixed-language fixture](../../tests/fixtures/foreign_c/main.odin) in **Source** with **Definition links** enabled.

1. Click `run(41)` in `main` to see the Odin binding. Click its name or choose **Open C definition** to reach `api_run` in `a/unit.c`. **Open C declaration** opens `api.h` instead. Click the prototype there to reach the implementation.
2. In `api_run`, click `step` to open the local static helper or `odin_report` to open the Odin procedure `report`. Use **Back** and **Forward** to retrace these jumps. **Ctrl+click** opens a link or sidebar destination in a separate tab.
3. Search Explorer for `api_run`, open the C function and choose **Show Odin bindings** in Outline or Inspector. Select `demo.alternate` to see its explicit link name. A single matching alias opens directly.

C functions open in read-only Source. Visual Code, Relationships, Call Paths and Memory remain Odin-only. A compatible prototype without an implementation offers a declaration jump. Conflicting or incompatible targets have no automatic jump. Odviser checks displayed source against indexed bytes and verifies the destination before navigating. After a refresh or workspace reopen, Odviser looks for a unique function or binding with the saved name and kind in the file. If the symbol disappeared or became ambiguous, the tab shows the file without highlighting an old location.

## Automatic header discovery

Open the project as usual. Odviser reads existing build information in order of precedence.

1. An explicit `database` setting, then `compile_commands.json` at the project root, then `build/compile_commands.json`. The first database found selects the C files and supplies their individual arguments.
2. Without a database, Odviser walks the allowed local C sources. A root `compile_flags.txt` supplies one argument per line for all of them. An explicit C `include_dirs` list or `target` takes precedence over this file and disables inference.
3. Without those settings, libclang tries its normal search paths. On a missing header, Odviser looks for the requested relative name among project headers in the analysis scope. If no local header matches, it checks installed tools, SDKs, package metadata, Odin vendor packages, library folders and collections. Conventional directory searches run last.

Automatic C discovery shares the project’s `git ls-files` result and skips untracked ignored `.c` files by default. If a required header is missing from the visible project files, Odviser searches Git-ignored directories for headers before trying installed libraries. This lets a source include a generated header while keeping generated `.c` files out of the index. Manual exclusions still apply.

**Source Explorer → Filters → Include Git-ignored files** enables automatic discovery of ignored sources. Tracked files and new files outside ignore rules remain available. If Git is unavailable or the query fails, Odviser continues with the other exclusions and `--index-c` warns on standard error. Set `roots` or supply a compilation database to include ignored C sources explicitly.

The [search](../../src/engine/c_headers.odin) stops at the first level with a match. If multiple installed directories supply distinct headers, Odviser checks the root `Makefile` for a simple rule like this one.

```make
viewer: src/viewer.c
	$(CC) -o $@ $< $$(pkg-config --cflags --libs sdl2)
```

Odviser reads the literal first prerequisite and a single pkg-config module from the compiler line. It uses that module’s installed include paths only for the named source. It never executes Make or expands variables. If the choice is still ambiguous, Explorer reports it.

A unique match adds `-idirafter` or `-iframework` to that C file alone. Odviser retries up to eight times per file for nested includes. Inspect `units[].arguments` in the JSON report to see the effective paths. Refreshing the index discards the search results.

The [C indexer](../../src/engine/c_index.odin) parses up to six translation units concurrently, subject to CPU count and available memory. Each has its own Clang index and retry count. The indexing thread handles header searches and collects the final results in sorted file order. This keeps shared declarations, source navigation and diagnostics [consistent across runs](../../tests/foreign_c_parallel.odin). Cancellation waits for active Clang calls to finish before releasing their translation units.

When [reopening a C source file](../../src/app/main.odin), the editor uses the index's path spelling so the restored selection matches the outline even when the workspace uses native path separators. The [workspace tests](../../src/app/source_c_test.odin) cover this when a symbol moves between sessions.

On Windows, the [loader](../../src/engine/c_libclang.odin) keeps the first successfully loaded libclang DLL until process exit. This lets thread cleanup finish safely after a scan. Restart Odviser to switch DLLs. Other platforms unload the library after each scan.

### Installed tools and libraries

| Host | Sources of include paths |
|---|---|
| Linux | The [compiler's include search list](https://gcc.gnu.org/onlinedocs/cpp/Search-Path.html), pkg-config or pkgconf metadata, vcpkg and Homebrew installations |
| Windows | Clang or GCC, MSVC's selected toolset or [Visual Studio Installer](https://github.com/microsoft/vswhere/wiki/Find-VC), the Windows SDK environment or registry, MSYS2, vcpkg and pkg-config |
| macOS | The compiler, `SDKROOT` or [xcrun](https://manp.gs/mac/1/xcrun) for SDK headers and frameworks, [Homebrew](https://docs.brew.sh/Manpage) including active keg-only installations, pkg-config and vcpkg |

The [toolchain search](../../src/engine/c_toolchain.odin) can use an installed `cc`, `clang` or `gcc` selected by `CC`. It reads absolute directories from `CPATH`, `C_INCLUDE_PATH`, `INCLUDE` and include folders under `CMAKE_PREFIX_PATH`. [vcpkg](https://learn.microsoft.com/en-us/vcpkg/reference/installation-tree-layout) uses the selected triplet or the host default. The [pkg-config reader](../../src/engine/c_pkgconfig.odin) uses `PKG_CONFIG_PATH` followed by `PKG_CONFIG_LIBDIR` or the installed tool's metadata paths. It reads include directories from individual `.pc` records. It does not import package macros, plugins or linker options.

[Tool queries](../../src/engine/c_probe.odin) run on demand once per index with fixed arguments, empty input, output limits and timeouts. Odviser skips executables in the opened project. It never runs a project command, downloads packages or writes a configuration file. If a tool is missing or fails to answer, the remaining sources and conventional fallbacks are still available. These fallbacks include immediate subdirectories of known include roots, `/usr/include` and `/usr/local/include` on Unix, and `/opt/homebrew/include` on macOS.

External headers help Clang parse project code. Only allowed project files appear in Explorer and support navigation. Missing or ambiguous headers leave the affected file incomplete. A successful inferred parse cannot establish the library version, macros or target selected by a build. For those details a compilation database is the most reliable input.

## Run the headless indexer

From the repository root, run the [mixed-language fixture](../../tests/fixtures/foreign_c/main.odin) after building Odviser.

```sh
./build/Odviser --index-c tests/fixtures/foreign_c
```

Use `build/Odviser.exe` on Windows. Install libclang with its matching resource headers. To choose a specific installation, set `ODVISER_LIBCLANG` to the absolute path of the shared library or DLL. The scanner loads it only when it finds a C file or explicit header to parse. It never builds or links the input project.

In the JSON report, look for the `calls` row with `name` equal to `run`. The row's `binding_key` identifies the Odin declaration and `target.key` identifies the C function. Find rows with that key in `from_key` to see the calls to `step` and `odin_report`. For reverse lookup, filter calls by `target.key`. Each occurrence has its own original source span. Offsets are byte positions with an exclusive end. Line and column numbers start at one.

- `units` lists C files with effective arguments, target and local includes. `functions` has a row per declaration or definition, with `symbol` for grouping and `key` for the site. `references` includes references to functions used as values.
- `bindings` lists active Odin foreign procedures, library aliases, import paths, effective names and matching C declarations. `exports` lists active Odin export declarations. `calls` covers C calls and Odin calls to bindings. Ordinary Odin calls stay in the Odin catalog.
- Only `Resolved` rows have a destination key. Other statuses are `Declaration_Only`, `Indirect`, `Ambiguous`, `Incompatible` and `Unknown`. Check the reason and candidate locations. The checks cover selected target, calling convention, arity, scalar representations and pointer category. Pointee and aggregate layouts are unverified. A local match cannot establish which binary the linker used.
- Check `incomplete` and `diagnostics` before relying on coverage. Failures such as missing headers or unsupported commands produce partial JSON and exit code 1. Invalid project or configuration input may fail before producing a report.

Use `--index-c DIRECTORY CONFIG.json` for extra options. The configuration filename is relative to the shell. Paths inside it can be absolute or project-relative. Each field below is optional.

```json
{
  "roots": ["native", "include"],
  "headers": ["include/standalone.h"],
  "include_dirs": ["include"],
  "defines": ["FEATURE_X=1"],
  "standard": "c11",
  "target": "x86_64-unknown-linux-gnu",
  "database": "build/compile_commands.json",
  "library_roots": {"demo": "native/demo"}
}
```

Choose a Clang target matching the Odin build. Map a foreign library alias to a local subtree when multiple C libraries implement the same name. Prefer compilation database `arguments` arrays for complex quoting. [Input handling](../../src/engine/c_inputs.odin) reconstructs a limited set of parser flags. It skips unsupported commands and conflicting entries for one file. Only project-local, allowed source locations are navigable. Clang may read system and external include files while parsing.

[Engine entry point](../../src/engine/c_index.odin) · [Runtime library loading](../../src/engine/c_libclang.odin) · [Call resolution](../../src/engine/c_resolution.odin) · [Acceptance tests](../../tests/foreign_c.odin)

Run the engine and [desktop navigation tests](../../src/app/source_c_test.odin) with live Clang checks required.

```sh
odin test tests -define:ODVISER_REQUIRE_LIBCLANG=true -out:build/acceptance-tests
odin test src/app -define:ODVISER_REQUIRE_LIBCLANG=true -out:build/app-tests
```

The default test commands also work on machines without libclang. The desktop tests then check the diagnostic for a missing library.

## First acceptance case

Use a small project under `tests/fixtures/foreign_c` with an Odin package, a header and two C files. A developer should be able to do all of the following.

1. Follow `run(41)` in Odin to its existing foreign declaration. The block has `@(link_prefix="api_")`. Choose **Open C definition** to land on `api_run` in the implementation, or **Open C declaration** for the header.
2. In C, follow `step` to the file's own static helper. Follow a direct call to `odin_report` back to the Odin procedure `report`, declared with `@(export, link_name="odin_report")` and `proc "c"`.
3. In phase 4, ask for callers of `report`. See `api_run` and open its exact C call site. Find a path from `main` to `report` with **two calls**. The binding explains how the first call resolves. It adds no extra call.
4. Go Back, reopen a tab and refresh after editing a header. Keep the correct selection or report that the target is no longer available.

A temporary Linux example compiled and ran with Odin and Clang. It confirmed that `run(41)` reached C, called the exported Odin procedure with `41` and returned `42`. A separate libclang 21 probe gave both static helpers in `a/unit.c` and `b/unit.c` the same ID, `c:unit.c@F@step`. These checks establish the fixture and an identity pitfall. The regression fixture checks the engine results in both directions.

## Implementation sequence

### 1. Extract C functions and calls

Build a small, optional [libclang](https://clang.llvm.org/docs/LibClang.html) indexer behind an engine interface. Start with a headless test that checks the example above. Load the library on demand. A missing library or a failed parse must leave Odin exploration usable.

- Start with project-local `.c` files and their included headers, honoring analysis exclusions. Treat each C source file plus its build settings as one translation unit. Offer an explicit header entry point for standalone declarations. Do not require a compilation database for a simple local project.
- Support project-relative source roots, include directories, defines, C standard and target. Where available, read [compile_commands.json](https://clang.llvm.org/docs/JSONCompilationDatabase.html) for per-file settings. Interpret supported parsing options relative to each entry's directory. Never execute project commands or pass through plugin, response-file or output options. Report unsupported settings and ambiguous build variants.
- Copy out file identities, byte spans, function declarations and definitions, linkage, signatures, reference and call sites, included files and diagnostics. Release Clang objects after extraction. Index navigable results only within allowed roots. Surface incomplete coverage if a header is missing.
- Use [Clang symbol IDs](https://clang.llvm.org/doxygen/group__CINDEX__CURSOR__XREF.html) within a build configuration. Merge repeated header declarations by physical source site. Scope internal symbols to their translation unit and canonical source path. Keep conflicting external definitions as separate candidates.

**Acceptance** — Two different `unit.c` files with a static `step` each resolve locally. A shared prototype has one display location. A call through a function pointer remains indirect.

### 2. Resolve the Odin boundary

Extend [catalog.odin](../../src/engine/catalog.odin) to retain the foreign library alias and import details, and capture explicitly exported Odin procedures with a C calling convention. Distinguish library imports, procedure bindings and exports. Share constant link-name evaluation with [foreign_contracts.odin](../../src/engine/foreign_contracts.odin) so navigation works independently of Memory Overview. Cover prefixes, suffixes, explicit names and imported constants. Update [index_cache.odin](../../src/engine/index_cache.odin) and invalidate incompatible records.

Resolve each active binding by its effective link name against external functions for the selected target. Allow a library-to-source-root mapping when multiple libraries share names. Treat a unique local match as source evidence, without claiming to know which object the linker chose. Check supported signature details and flag conflicts. Keep declaration-only, ambiguous, incompatible and unknown cases distinct. Show candidates with reasons and omit speculative call edges. Apply the same checks to direct C calls to exported Odin procedures.

**Acceptance** — Several Odin aliases can reach one C function. A static function, a plain Odin procedure with the same name or an unresolved link expression never wins by name. A header alone offers a declaration. Cold and cached Odin indexes agree. In particular, replace the `entry.value != nil` test in `call_path_procedure` with cached declaration metadata so bindings are available before lazy syntax loading.

### 3. Make Source and Explorer work across languages

The editor index worker publishes an [immutable C snapshot](../../src/engine/c_navigation.odin) alongside the Odin catalog. [Source links](../../src/app/source_definitions.odin) carry language, symbol identity, source location and display information. The Odin resolver keeps syntax pointers private. [Click handling](../../src/app/source_view.odin) verifies the destination before replacing the current document or creating a tab.

[Explorer](../../src/app/catalog_tree_foreign.odin) indexes C files and functions separately from Odin declarations. [Source](../../src/app/source_c.odin) uses Clang token spans, function outlines and resolved link targets. Both languages share history, tabs, Explorer reveal, [workspace path checks](../../src/app/workspace_paths.odin) and project-relative bookmarks.

**Acceptance** — The example works in both directions through Source, including Back and opening in a new tab. Stale offsets cannot open an unrelated token.

### 4. Connect Relationships and Call Paths

Create a read-only graph view over Odin calls, C calls and resolved bindings. Use language-qualified IDs. Preserve the original Odin catalog for Odin analysis. Adapt [call path traversal](../../src/engine/call_paths.odin), [call site selection](../../src/app/call_paths.odin) and relationship projections to use the same resolved endpoints.

- Keep **binds to** distinct from **calls**. In call paths, resolve through the binding while preserving its identity and the original call site. A query starting at an Odin alias should retain that alias's callers. A query on the C implementation should include all resolved aliases and direct C callers.
- Support incoming, outgoing and between queries, including cycles and two calls on one line. Keep uncertainty visible. Passing an Odin callback into C is evidence of a reference. Proving when a function pointer invokes it requires separate analysis.

**Acceptance** — Verify path lengths, reverse callers and clickable source offsets in both languages. Existing Odin-only call paths and Memory results stay unchanged.

### 5. Verify refresh and distribution

The current background index job checks for cancellation between C files. Verify cancellation and replacement on project switches and rapid refreshes. Track C files, transitive headers, configuration and compiler version separately from Odin's file scan. Start with a full C refresh on changes and add per-unit caching only after measuring representative projects. Test changes to headers, flags, source additions and removals, exclusions, project switches and reopening a moved checkout.

Verify Linux and Windows builds with and without libclang, including library discovery and actionable setup diagnostics. Run the existing engine and app suites plus the mixed fixture and an interactive Source and Call Paths smoke test.

## Later work

Prioritize C structs, typedefs, enums, global references and binding signature comparisons. Add callback tracking for specific, provable registration patterns next. Keep existing reviewed foreign ownership contracts intact. Following a link into C does not establish allocation, release or lifetime behavior. C body graphs, editing, C++ and general ownership inference are outside this first release.
