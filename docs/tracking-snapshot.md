# Odin tracking allocator snapshots

In **Memory overview → Runtime observations**, enter the path to a snapshot and choose **Import snapshot**. Select a site to inspect its individual records or open the highlighted procedure graph node. The graph marks matched nodes with the observed count. The inspector gives the run, tracker, checkpoint and static comparison. A warning can show observations at its underlying allocation site even when that site serves several callers.

Odviser keeps the active run in the project's `.odviser/tracking-snapshot.json`. Importing another snapshot switches runs. An invalid replacement leaves the previous run available. Opening a procedure after restarting Odviser restores the snapshot and checks its source against the current catalog. The whole-overview Markdown report includes unmatched records. Filtered and selected reports include records at the source sites in that selection. A separate runtime section identifies the checkpoint and its observations.

If the current file is absent, Odviser looks for the old snapshot named for the current folder. After a move, it can also restore a single older `tracking-<hash>.json` file. If several remain and none matches the folder, choose the desired file in **Runtime observations**. An explicit import saves the chosen run under the new name and leaves the older files intact.

Markdown and JSON both export the active snapshot. In JSON, `runtime_observations.total_records` counts the whole run. Its `observations` list contains the records included in this report. A selected path can have zero matches from a nonempty run. Static-only JSON omits `runtime_observations`. [Verification](memory-verification.md)

## What Odin records

At a checkpoint, `Tracking_Allocator.allocation_map` contains the blocks this tracker still records, keyed by pointer. Each entry carries its size, requested alignment, allocator operation, error and `Source_Code_Location`. A resize can replace the recorded location. An outstanding block is a leak candidate whose interpretation depends on the checkpoint. Cleanup may still be pending.

For a non-nil pointer missing from its map, the tracker intercepts `Free` before calling the backing allocator. Its default bad-free callback panics. Configure `mem.tracking_allocator_bad_free_callback_add_to_array` to collect attempted frees in `bad_free_array`. Each entry contains the pointer and attempted-free location. The cause, earlier free, original allocation, thread, call stack and execution coverage are unavailable from that record.

Capture before clearing or destroying the tracker. A clear or reset discards records. A successful bulk free can also clear the allocation map depending on `clear_on_free_all`. The capture helper holds the tracker mutex while copying both collections. Supply an independent output allocator that can allocate while that mutex is held. A caller-owned arena lets the producer release all copied fields after serializing them. [Odin capture helper](../src/tracking/snapshot.odin) · [Fixture with build-time source hashes](../tests/fixtures/memory_runtime/session.odin)

## Interchange format

Version 1 is a UTF-8 JSON object. Odviser accepts files up to 32 MiB. This example is an explicitly empty snapshot.

```json
{
  "format": "odviser.tracking/1",
  "run": "integration-42",
  "tracker": "translation results",
  "checkpoint": "after cleanup",
  "target": "windows_amd64",
  "defines": [],
  "sources": {},
  "records": []
}
```

| Field | Meaning |
| --- | --- |
| `run`, `tracker`, `checkpoint` | Identify one execution, one allocator instance and the point at which its map was inspected. |
| `target`, `defines` | The producer’s Odin target and project build defines, using the same spelling as the Odviser build configuration. Define ordering is immaterial. |
| `sources` | Map from exact, project-relative paths using `/` to lowercase SHA-256 of the **compiled source bytes**, including line endings. The fixture uses Odin’s `#load` at build time. Include files that supply allocator behavior and callers when available. |
| `records` | One object per non-nil map entry or bad-free callback entry. Preserve repeated records. Their one-based positions identify them within this snapshot. Map traversal order has no chronological meaning. |

Each record has `kind` (`outstanding` or `bad_free`), `file`, one-based `line` and `column`, `procedure`, and a printable `pointer` string. A producer can omit the pointer to redact addresses. Address reuse makes it unsuitable as a cross-run or lifetime identifier. For an outstanding block, copy `size` in bytes, `alignment`, `mode` and `err` from the allocator entry. These fields have no meaning on a bad-free record.

The importer looks up the exact file in the catalog and verifies its digest before attaching anything. An outstanding block can match an indexed allocation or resize. A bad free can match a release. A supplied procedure and column must agree with the source. A zero column permits a line-only match when the remaining evidence identifies one operation. Ambiguous coordinates, unknown files, missing hashes, changed bytes and incompatible build settings remain visible as unmatched records. If the operation’s file matches but another manifest file changed or is unavailable, the graph can still show the observation at that site and the comparison explains the revision difference. Files omitted from the build manifest cannot be verified.

The tracker supplies observations at physical source sites. Odviser preserves the separate static outcomes for different callers, allocator instances and branches. Both a balanced allocation and a branch that never ran can leave zero records at a checkpoint.

## Reproduce the sample

Run from Odviser with the Odin compiler on `PATH`. Open `tests/fixtures/memory_runtime` as the source project and import the generated `build/tracking-sample.json`. The sample frees its remaining payloads after the checkpoint. Its rejected free supplies a live pointer from a different allocator to the recording tracker. The backing heap receives that pointer only through its actual owner.

```powershell
$env:TEMP = (New-Item -ItemType Directory -Force build/temp).FullName
$env:TMP = $env:TEMP
$env:TMPDIR = $env:TEMP
odin build tools/tracking_sample -out:build/tracking-sample.exe
./build/tracking-sample.exe | Set-Content -Encoding utf8 build/tracking-sample.json
odin test src/app -out:build/tracking-import-check.exe -define:ODVISER_TRACKING_SAMPLE=build/tracking-sample.json -define:ODIN_TEST_NAMES=main.tracking_real_snapshot_preserves_findings_and_opens_graph
```

The test imports the standalone executable’s JSON, opens both allocation nodes and the attempted-free node, and checks the static findings before and after import. Without the optional define, the ordinary suite runs the fixture directly. [Workload](../tests/fixtures/memory_runtime/workload.odin) · [App and graph regressions](../src/app/tracking_test.odin)
