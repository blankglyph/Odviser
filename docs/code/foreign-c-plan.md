# Local C navigation and call analysis

Phases 1 and 2 are implemented in the engine and the read-only CLI. Phases 3 through 5 describe future desktop integration. The first two phases leave Odin graph projections and Memory analysis separate from C results.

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

By default, Odviser walks local C sources and follows their headers. A project-root `compile_commands.json` selects the listed C files instead. Use `--index-c DIRECTORY CONFIG.json` for extra options. The configuration filename is relative to the shell, while paths inside it are project-relative. Each field below is optional.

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

Run `odin test tests -define:ODVISER_REQUIRE_LIBCLANG=true -out:build/acceptance-tests` to require the live Clang checks. With the default settings, machines without libclang still run the catalog and simulated boundary checks.

## First acceptance case

Use a small project under `tests/fixtures/foreign_c` with an Odin package, a header and two C files. A developer should be able to do all of the following.

1. Follow `run(41)` in Odin to its existing foreign declaration. The block has `@(link_prefix="api_")`. Choose **Open C definition** to land on `api_run` in the implementation, or **Open C declaration** for the header.
2. In C, follow `step` to the file's own static helper. Follow a direct call to `odin_report` back to the Odin procedure `report`, declared with `@(export, link_name="odin_report")` and `proc "c"`.
3. Ask for callers of `report`. See `api_run` and open its exact C call site. Find a path from `main` to `report` with **two calls**. The binding explains how the first call resolves. It adds no extra call.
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

Keep C results in a separate immutable snapshot. Introduce a shared navigation target containing language, symbol identity, source location and display information. Keep Odin AST pointers private to Odin resolution. [Source links](../../src/app/source_definitions.odin) and [click handling](../../src/app/source_view.odin) currently rely on an Odin file pointer.

Show local C files, headers and functions in [Explorer](../../src/app/catalog_tree.odin) and search. Provide C token spans and a function outline. Add the two C actions to Odin bindings and **Show Odin bindings** on the C side. Reuse existing source history, tab opening and Explorer reveal. Check that displayed bytes match the indexed snapshot before enabling links. Preserve [workspace path checks](../../src/app/workspace_paths.odin) and project-relative bookmarks. Keep Visual Code restricted to supported Odin selections.

**Acceptance** — The example works in both directions through Source, including Back and opening in a new tab. Stale offsets cannot open an unrelated token.

### 4. Connect Relationships and Call Paths

Create a read-only graph view over Odin calls, C calls and resolved bindings. Use language-qualified IDs. Preserve the original Odin catalog for Odin analysis. Adapt [call path traversal](../../src/engine/call_paths.odin), [call site selection](../../src/app/call_paths.odin) and relationship projections to use the same resolved endpoints.

- Keep **binds to** distinct from **calls**. In call paths, resolve through the binding while preserving its identity and the original call site. A query starting at an Odin alias should retain that alias's callers. A query on the C implementation should include all resolved aliases and direct C callers.
- Support incoming, outgoing and between queries, including cycles and two calls on one line. Keep uncertainty visible. Passing an Odin callback into C is evidence of a reference. Proving when a function pointer invokes it requires separate analysis.

**Acceptance** — Verify path lengths, reverse callers and clickable source offsets in both languages. Existing Odin-only call paths and Memory results stay unchanged.

### 5. Verify refresh and distribution

Run C indexing as a cancellable background job tied to the project and index generation. Discard superseded results. Track C files, transitive headers, configuration and compiler version separately from Odin's file scan. Start with a full C refresh on changes and add per-unit caching only after measuring representative projects. Test changes to headers, flags, source additions and removals, exclusions, project switches and reopening a moved checkout.

Verify Linux and Windows builds with and without libclang, including library discovery and actionable setup diagnostics. Run the existing engine and app suites plus the mixed fixture and an interactive Source and Call Paths smoke test.

## Later work

Prioritize C structs, typedefs, enums, global references and binding signature comparisons. Add callback tracking for specific, provable registration patterns next. Keep existing reviewed foreign ownership contracts intact. Following a link into C does not establish allocation, release or lifetime behavior. C body graphs, editing, C++ and general ownership inference are outside this first release.
