# Browse linker scripts

Open the project root containing your `.ld`, Odin, and assembly files. Odviser indexes local GNU-style linker scripts as read-only source. Search Explorer for the filename or symbol, or enter `LD` in the package filter. Use **View → Refresh index** after editing a script.

## Follow an entry point

With **Definition links** enabled, click the name inside `ENTRY(...)`. You can also select the entry in Outline and choose **Open entry point**. A single match opens the exported assembly code label, exported Odin procedure, or assignment in this script. If several programs export the same name, choose the matching file and line from the sidebar. **Ctrl+click** opens a separate tab. **Back** and **Forward** retrace the jumps.

For example, OdinOs uses `ENTRY(_start)` in its kernel script. That opens `_start:` in `arch/x86_64/cpu.asm`. The user program script uses `ENTRY(user_main)` for multiple programs, each with its own Odin definition.

## Follow sections and symbols

Try the [sample script](../../tests/fixtures/foreign_ld/link/layout.ld) with its [Odin declarations](../../tests/fixtures/foreign_ld/main.odin) and [assembly references](../../tests/fixtures/foreign_ld/early.asm).

- Click `boot_init` to reach the Odin procedure `entry`, which has an explicit link name.
- Click `.text` inside `ADDR(.text)` to visit the output section. Outline groups `__start` and `__end` under that section. Input patterns such as `*(.text .text.*)` remain plain source.
- Follow `>ROM` to the memory region and `:code` to the program header. These names resolve within the current script.
- Click `__end` in the expression for `total`, in the assembly `extern` list, or in a named assembly operand to reach `PROVIDE_HIDDEN(__end = .)`. Choose **Show Odin bindings** to visit its Odin foreign variable. **Open linker symbol** goes back to the script.

The scanner recognizes literal assignments, including `PROVIDE`, `PROVIDE_HIDDEN` and `HIDDEN`. It skips the location counter `.`, comments and quoted strings. Ambiguous external references stay unresolved or offer a choice. A matching source name cannot establish which files were linked. Odviser does not run a linker, expand includes, evaluate addresses or infer a memory layout.

## Code and verification

The [scanner](../../src/engine/ld_index.odin) stores source bytes, token spans and file-local names. The [resolver](../../src/engine/ld_resolution.odin) connects the script to indexed assembly exports and Odin link names. [Source](../../src/app/source_ld.odin) and [Explorer](../../src/app/catalog_tree_foreign.odin) use those snapshots and the same navigation and stale-file checks as other source languages.

[Engine tests](../../tests/foreign_ld.odin) and [desktop tests](../../src/app/source_ld_test.odin) run with the usual test suites. An optional integration test copies the OdinOs source directories to a temporary project and checks both linker scripts, the jump to assembly and onward to Odin, and selection of a user program.

```sh
odin test src/app -out:build/app-tests -define:ODVISER_ODINOS_SOURCE=/path/to/OdinOs -define:ODIN_TEST_NAMES=ld_odinos_navigation
```
