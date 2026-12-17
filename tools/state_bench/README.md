# State access checks

Run from the repository root. The driver reads Odin source directly and does not open a project workspace or run Memory analysis.

```sh
mkdir -p build
odin build tools/state_bench -o:speed -out:build/state-query
./build/state-query tests/fixtures/state_access --coverage -target:windows_amd64 -define:PICK_LEFT=true
./build/state-query src engine.Job.exit_code
./build/state-query tests/fixtures/state_query state_query.State.mode
./build/state-query src --queries
./build/state-query src --gaps
```

Use the same target, defines and collections as the code under review. The host target is the default. Pass a separate `-define:NAME=VALUE` or `-collection:NAME=PATH` for each setting. Relative collection paths start at the source folder. For example, use `-collection:os=shared` for an OdinOs root containing `shared/abi`.

## Interpret the report

The first line measures catalog creation, State indexing, retained State arena bytes and a sample of 200 lookups. A lookup includes whole-record replacements for a field. Changes to the set of sites can change the sampled targets.

Named queries use the same `state_query` API available to the desktop. **All instances** includes local copies and every root of the declared field. **Global binding** shows operations on the variable itself. Mutating a field on a global does not reassign that variable.

- The writer and reader totals count distinct procedures. A compound assignment counts in both. A whole-value replacement covers inline fields. Initializers, address-taking and package initialization stay outside writer totals.
- Rows keep the source token, root and operation. A tuple shows a right-hand side only when the expressions pair one to one. Conditional and deferred markers describe the syntax. An unmarked operation can still be skipped at runtime.
- A project gap can concern a different declaration. Possible destinations share the selected spelling and lack a resolved target. They stay outside the results. A direct query does not follow aliases or infer writes through calls, even when the project has no diagnostics.

`--queries` times selection, combining direct accesses with replacements, and grouping the same 200 sampled targets by procedure. A second batch repeats the target with the largest direct list 200 times. Both p95 values are in microseconds and exclude printing, arena teardown and desktop rendering. `grouped_hits` counts occurrences across sampled queries. `rejected` counts unsuccessful selections across both batches.

`--coverage` runs an independent syntax walk after timing. It checks active project procedures, excludes test and dependency bodies, and follows selected compile-time branches. Unknown branches contribute both arms. It counts each explicit selector destination once, including tuple and compound assignments. For example, `a.x, b.x = b.x, a.x` contributes two destinations. A match requires a write or read-write with a resolved declaration at the exact field token in the same procedure.

- `resolved / selectors` measures whether the analyzer attributed an explicit destination. The [acceptance tests](../../tests/state_access.odin) check which declaration, occurrence and root it chose.
- `reads`, `read_writes`, `initializations` and `addresses` count emitted sites across the selected scope. `indirect_stores` counts assignments ending in an index or dereference. These counters overlap and should not be added to the selector denominator.
- Missing collections are grouped by name with a count of directly unresolved package member uses. Imported types can also affect downstream field resolution. Each missed assignment group shows its procedure, reason, count and first location. Use `--gaps` for individual diagnostics including reads and literals.
- A complete selector count says nothing about untraced calls, aliases or which instance is changed. Assigning a whole record can replace a field without spelling its name.

## Test and benchmark

```sh
odin test tests -out:build/acceptance-tests
python3 tools/state_bench/test_bench.py
python3 tools/state_bench/run.py --project src --coverage --queries --repeat 5
```

The Python tests compile the valid fixture for Linux and Windows and check diagnostics on isolated partial sources. The runner copies Odin files into a temporary snapshot. Use `--target linux_amd64`, `--define NAME=VALUE` and `--collection NAME=PATH` to configure the project. Relative collection paths resolve inside the snapshot. External collection contents are outside its fingerprint.

The runner saves samples in `build/state-bench/`. It checks for stable counts and runs the optional coverage audit and grouped queries in separate processes so their allocations stay out of CPU and peak memory measurements. It also verifies generated record workloads of 10,000 and 100,000 lines with default configuration. For comparisons, use identical input snapshots, compiler and scope. Benchmarking each branch on its own changing source tree mixes workload changes with analyzer changes.

## Desktop latency

Run `python3 tools/state_bench/desktop.py --repeat 5` from the repository root. The opt-in desktop test uses a disposable copy of Odviser's `src`, SDL's dummy video driver and software rendering at 1440 × 920. It clicks **Find state writers** in Outline for `engine.Job.exit_code` and checks that the six stores appear under one writer. Set `--project` to the same frozen Odviser source directory for both versions.

The test starts after the catalog is available. It measures from pointer input through presentation of the first result, including the 60 Hz frame cap. It repeats with a second State tab sharing the index. Three modes cover attached syntax, a cached catalog awaiting syntax, and attached syntax with Memory preload running. The preload run uses the existing Memory service without its disk cache. State never starts that service itself.

The Source and results frame samples measure CPU time before presentation for 20 idle frames. The test checks that idle frames add no State queries or builds. The JSONL file in `build/state-bench/` includes the dataset fingerprint, timing samples, syntax status and whether Memory was pending when results appeared.
