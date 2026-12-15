# Assembly source navigation

Phases 1–3 cover read-only navigation between Odin and local NASM-style x86-64 `.asm` sources. Odviser reads the source directly. It does not run NASM, build the project or require libclang for assembly.

## Follow a definition

Open the folder containing both the Odin packages and their assembly sources. Try the [sample project](../../tests/fixtures/foreign_asm/main.odin) in **Source** with **Definition links** enabled.

1. Click `port_in(42)` in `main` to visit its Odin declaration. Click the name there or choose **Open ASM definition** to select `port_in:` in [cpu.asm](../../tests/fixtures/foreign_asm/arch/cpu.asm). Clicking `port_in` on the `global` line also takes you to the label.
2. Follow `buffer` in `[rel buffer]` to the data section. Use **Back**, then follow `jmp .done`. Each routine has its own `.done`. Explorer shows the qualified names `port_in.done` and `halt.done`. Outline groups them under their respective labels.
3. **Ctrl+click** the operand in `call trap` to open the exported Odin procedure `handle` in another tab. Its explicit link name is `trap`.
4. Search Explorer for `api_run`, open the label, and choose **Show Odin bindings** in Outline or Inspector. Choose an alias to visit its Odin declaration. A single binding opens directly.

Use the package filter `ASM` to narrow a search. Code labels follow the procedure filter and data labels follow the global filter. **View → Refresh index** rescans assembly files. When a selected label moves, Odviser looks for a unique match by file, qualified name and kind. If the label disappeared or became ambiguous, the file opens with no stale selection.

## Implementation and limits

1. **Index labels.** The [catalog walk](../../src/engine/catalog.odin) discovers local files with the project's exclusions. The [scanner](../../src/engine/asm_index.odin) records original bytes, identifier spans, sections, colon labels, `global` and `extern` lists, and references. It recognizes the default code area and the text section. It skips generated names and flags files with unexpanded preprocessor directives. A literal jump inside a repetition can still link to a known label.
2. **Resolve foreign names.** The [resolver](../../src/engine/asm_resolution.odin) uses the [Odin link-name evaluator](../../src/engine/foreign_contracts.odin) for anonymous and named foreign blocks, prefixes, suffixes, explicit names and supported string constants. A procedure can link to an exported code label. A `proc "c"` calling convention alone does not identify the implementation language. [Source actions](../../src/app/source_foreign.odin) retain a compatible C declaration alongside an assembly definition. Competing assembly or C definitions require an explicit choice. A source match cannot verify the ABI or establish which object the linker used.
3. **Navigate.** [Source](../../src/app/source_asm.odin) uses the indexed tokens for coloring and links. [Explorer](../../src/app/catalog_tree_foreign.odin) displays language-specific symbols separately from the Odin catalog. Links require matching source bytes. Register-indirect transfers such as `jmp rcx` have no inferred target.

Automatic assembly change detection, other assembler dialects, include and macro expansion, instruction analysis, and graph or memory analysis of assembly remain outside this release.

## Verification

The [engine tests](../../tests/foreign_asm.odin) check label scope, byte positions, exclusions, duplicates and cached bindings. The [app tests](../../src/app/source_asm_test.odin) cover clicks, tabs, history, search, workspace restoration, stale files and competing definitions.

```sh
odin test tests -out:build/acceptance-tests
odin test src/app -out:build/app-tests
```

To run the optional OdinOs integration test, pass the path to an OdinOs checkout. The test copies only the source directories into a temporary project before opening the editor. It checks the 12 bindings in the reference project, direct calls to `kernel_main` and `trap`, and local code and data references.

```sh
odin test src/app -out:build/app-tests -define:ODVISER_ODINOS_SOURCE=/path/to/OdinOs -define:ODIN_TEST_NAMES=asm_odinos_navigation
```
