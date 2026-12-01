# Memory overview verification

Run the Windows build and the acceptance, app, UI, and desktop tests with `./build.ps1 -Test`. On Linux or macOS, use `sh build.sh test`. The [memory baseline](memory-baseline.md) adds source-reviewed comparisons against the bundled fixture.

| Area | Repository coverage |
| --- | --- |
| Calls, allocator identity, and ownership | [Call fates](../tests/memory_call_fates.odin), [allocator lifetimes](../tests/fixtures/memory_allocator_lifetimes), and [ownership](../tests/memory_owned.odin) |
| Memory map and evidence navigation | [Map tests](../src/app/memory_map_test.odin) and [procedure graph walkthrough](procedure-graphs.md#read-the-memory-map) |
| Filtering, field lifecycles, and export | [Filter tests](../src/app/memory_filter_test.odin), [type view tests](../src/app/memory_type_test.odin), and [report tests](../src/app/memory_report_test.odin) |
| Runtime overlay | [Snapshot format](tracking-snapshot.md) and [tracking tests](../src/app/tracking_test.odin) |
| Read-only workspace handling | [Workspace tests](../tests/exploration_workspace.odin) and [startup tests](../src/app/startup_project.odin) |

Review the recorded stop reasons when indirect calls, foreign code, shared storage, or search limits leave a path incomplete. The [portability checks](memory-portability-verification.md) describe additional fixture coverage and how to verify specific sites in a separate source tree.
