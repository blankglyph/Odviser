# Memory overview portability verification

All seven repair regressions passed on Windows AMD64. The original audit reproduced 42 passing source checks across its ten project views. The upstream pool control passed. The upstream priority queue and two independent-project sites exposed remaining gaps.

The final full suite passed 178 acceptance, 123 app, 11 UI and one desktop test. All eight Python verification tests passed. An earlier full-suite run failed the allocation-fate assertion after changing build settings and reopening the memory cache. The same test passed in 25 isolated reruns and in the final suite. The failing run did not log which configuration or fate it observed, so the cause remains unresolved. [Cache regression](../src/app/memory_cache_test.odin)

## Repair regressions

| Phase | Regression | Final evidence and reach |
| --- | --- | --- |
| 1. Builtin declarations | [Call declarations](../tests/memory_declarations.odin) | Both forms of the builtin allocation, reserve, and release operations are recognized. A same-named local procedure group does not count as a builtin release. |
| 2. Procedure groups | [Overload selection](../tests/memory_overloads.odin) | Direct and grouped `i64` calls both traced `reserve_wide → new(int) → cycle → free(p)`. The uncalled `int` member had no caller release. The imported/alias tests distinguished an observer and a releaser, retained both candidates for an ambiguous call, and checked concrete targets in Odin’s queue. |
| 3. Type and owner identity | [Allocator and ownership](../tests/memory_owned.odin), [displayed allocator](../src/app/memory_overview_test.odin) | Allocator parameters and owning fields are matched by declaration identity. Renames preserve the trace, while a destructor that only reads changes the outcome. |
| 4. Foreign contracts | [Linked symbols, ABI and cache](../tests/memory_boundaries.odin) | Compatible SQLite and SDL bindings resolve to the corresponding resource releases. Incompatible declarations remain unknown and project functions with similar names do not count as releases. |
| 5. Test-file classification | [Inventory, target and cache](../tests/memory_baseline.odin) | Both `model/store.odin` and `fixtures/store.odin` appeared once and each produced a definite leak with tests off and on. The tracked test also checks genuine test files, test-only imports, two targets and cached reopen. The independent roots used the default test filter. |
| 6. Dependency summaries | [Whole tree, narrow root and cache](../tests/memory_boundaries.odin) | Both views traced the allocation at `grain/store.odin:3` to `free(slab)` at `project/use.odin:5`. The narrow view indexed only the caller as project source. Borrowed/fresh and opaque controls retained alternatives and unknown effects respectively. |
| 7. Project selection | [Startup and picker](../src/app/startup_project.odin) | Direct selection and restored detached workspaces index the selected source. Missing directories are reported and an unrelated workspace cannot reopen the source. |

## Upstream controls

Both packages came from the installed Odin checkout at `84bc3fc2100b0f7880a3af37f71bccdcda41c6f9`, compiler `dev-2026-10:84bc3fc21`. In `core/container/priority_queue/priority_queue.odin:51`, the resolver selected `base/builtin::reserve` and classified it as growth. The receiver `pq.queue` is declared `[dynamic]T` on the polymorphic queue. At the call the analyzer had neither the dynamic-array nor map flag, and emitted zero allocation rows across 18 procedures. In `core/container/pool/pool.odin:76`, `get` produced an `Arena` allocation. Its witness ran from `virtual.arena_allocator(arena)` through `new(T, _pool_arena_allocator(&p.arena))` to allocator-managed lifetime.

## Repeat on another project

Run from Odviser with Python and Odin on the path.

```powershell
python -B tools/memory_baseline/verify.py PATH_TO_SOURCE PATH_TO_EXPECTATIONS.json
```

Use `--include-tests` to include active test procedures and `--revision LABEL` for a source snapshot or independently verified checkout. Each JSON case names a file relative to the root, an indexed procedure, a unique source-line substring and one or more checks. Each check selects a row collection and matches fields on that same row. Nested step lists must match in order within one outcome. An omitted count requires at least one match. An explicit count of zero requires a unique indexed anchor. A global search limit or a reported limit on that source line prevents the verifier from confirming absence.

The verifier builds the analyzer from current source and writes a review under `build/memory-portability-final` with observed rows, paths, compiler, fingerprints and reached limits. A failed case returns a nonzero exit. The original audit inputs and the checked expectations for each of its views are available locally under `build/memory-portability-audit` and `build/memory-portability-final/expectations`. The tracked Odin tests carry the repair regressions independently of those build directories.
