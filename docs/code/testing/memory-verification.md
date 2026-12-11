# Memory overview verification

Run the Windows build and the acceptance, app, UI, desktop and semantic tests with `./build.ps1 -Test`. On Linux or macOS, use `sh build.sh test`. The [independent semantic suite](memory-semantic-tests.md) explains the runtime controls, strict mode and known discrepancies printed as XFAIL. The [memory baseline](memory-baseline.md) adds source-reviewed comparisons against the bundled fixture.

| Area | Repository coverage |
| --- | --- |
| Calls, allocator identity, and ownership | [Call fates](../../../tests/memory_call_fates.odin), [allocator lifetimes](../../../tests/fixtures/memory_allocator_lifetimes), and [ownership](../../../tests/memory_owned.odin) |
| Memory map and evidence navigation | [Map tests](../../../src/app/memory_map_test.odin) and [procedure graph walkthrough](../../guides/procedure-graphs.md#read-the-memory-map) |
| Filtering, field lifecycles, and export | [Filter tests](../../../src/app/memory_filter_test.odin), [type view tests](../../../src/app/memory_type_test.odin), and [report tests](../../../src/app/memory_report_test.odin) |
| Runtime overlay | [Snapshot format](../../guides/tracking-snapshot.md) and [tracking tests](../../../src/app/tracking_test.odin) |
| Read-only workspace handling | [Workspace tests](../../../tests/exploration_workspace.odin) and [startup tests](../../../src/app/startup_project.odin) |

## Tested scope and known limits

The December 10, 2026 qualification used Windows x64. The build suite passed 596 tests, and all 22 semantic tests passed in a separate strict run. Linux amd64 received a compile check only. To repeat the strict check in your checkout, run `odin test tools/memory_semantics -define:ODVISER_SEMANTICS_STRICT=true`.

With default settings, revision `2c5b69f` completed a cold analysis, a cached reopen and an edit on the OdinOptics `optics` package and on generated workloads of 10,000, 100,000 and 500,000 lines containing independent procedures. Both the 76,718-line Odviser source tree and the one-million-line generated workload reached the benchmark’s memory guard before completing a cold analysis. Reopen and edit performance on those inputs remains unverified. To compare your own project, follow the [benchmark protocol](memory-benchmarks.md#reproduction).

When reading a finding, inspect where its evidence path stops. An ambiguous receiver can add a possible origin, an opaque foreign call can leave ownership unresolved, and a bounded search can stop before it finds a release. Matching totals across two runs can conceal a change to an individual path. To verify a particular allocation, compare its source site and ordered evidence steps. [Receiver cases](../../../tests/memory_receivers.odin) · [Check another source tree](memory-baseline.md#check-another-source-tree)
