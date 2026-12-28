# State access checks

Run from the repository root. The driver reads Odin source directly and does not open a project workspace or run Memory analysis.

```sh
mkdir -p build
odin build tools/state_bench -o:speed -out:build/state-query
./build/state-query tests/fixtures/state_access --coverage -target:windows_amd64 -define:PICK_LEFT=true
./build/state-query src engine.Job.exit_code
./build/state-query tests/fixtures/state_query state_query.State.mode
./build/state-query src --queries
./build/state-query tests/fixtures/state_witnesses --field-examples:state_witnesses.Row.value
./build/state-query src --field-timing
./build/state-query src --gaps
./build/state-query tests/fixtures/state_parameters --parameters
./build/state-query tests/fixtures/state_query '--parameter-trace:state_query.wake_sleepers[0]'
./build/state-query src --parameter-timing
./build/state-query src --profile
./build/state-query src --audit-read-only
./build/state-query src --check-readonly
```

Use the same target, defines and collections as the code under review. Omit `-target` to use the host. Run `odin build tools/state_bench -target:?` to list compiler targets. An unsupported target makes the driver exit with status 2 before analysis. Pass a separate `-define:NAME=VALUE` or `-collection:NAME=PATH` for each setting. Relative collection paths start at the source folder. For example, use `-collection:os=shared` for an OdinOs root containing `shared/abi`.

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

## Inspect parameter effects

In **Visual Code**, select the procedure card or the **Inputs** node. In **Inspector → Parameter effects**, click **Analyze parameter**. The same action is available on a parameter declaration in **Source**. A State tab shows the result for the current build. Other procedure inputs show their labels while the index is available. Ordinary browsing leaves analysis idle. Closing the last State tab releases its index.

**Uses** shows the declaration and local uses. **Direct write**, **Through calls** and **Unknown** show one example of each available kind. A local transfer appears as an alias row before its use. Use the arrow keys and **Enter** for a preview, or **Ctrl+Enter** for a Source tab. Select **Show next steps** to extend a long trace by up to 32 more hops. A [field tab](#follow-calls-to-a-field) can show several paths through the same input. A procedure can have other effects beyond the displayed examples. Field and global query counts remain direct.

Use `--parameters` to inspect named typed pointer and slice inputs. The first line contains counters and timings. Each header below it shows the parameter declaration, its zero-based position in the full input list and a label. Indented use lines give the source line and column, operation, field or element path and any uncertainty. For example, the [fixture](../../tests/fixtures/state_parameters/main.odin) contains `tuple(flag, a, b, c)`. Only `a` and `b` are direct writers. The two reads of `b` and `c` on the right side do not change `c`'s read-only result.

| Label | Meaning |
| --- | --- |
| `Direct` | At least one write through this input or a local alias. Inspect other uses for uncertainty. |
| `Indirect` | A resolved argument reaches a write in a callee. There is no direct write. |
| `Unknown` | No known write, but at least one use or reachable call remains unresolved. |
| `Read_Only` | No writes or unresolved uses through this input in the body or its callees. This includes unused inputs. |

A resolved argument shows `call=package.procedure[position]@line:column`. The header can have both `indirect_hops` and `unknown_hops`, even when the label is `Direct`. They count calls to the nearest known write and gap respectively. A local gap has zero hops.

Use `'--parameter-trace:package.procedure[position]'` to expand one example of each available effect. In the [Task example](../../tests/fixtures/state_query/calls.odin), `state_query.wake_sleepers[0]` calls `model.wake[0]`, which assigns to `.state`. The trace shows both locations. A trailing ellipsis indicates a truncated path. A read-only input has no write or gap to trace.

The result concerns access through that input in the selected build scope. Another argument or a global may reference the same storage. The desktop continues to show direct field and global queries.

A line marked `via_alias` gives a path relative to the original input. For example, in the [alias fixture](../../tests/fixtures/state_aliases/main.odin), `copy_inline` changes only a local field and a local array. In `copy_slice`, the slice still shares storage with the caller. Its write appears as `Read_Write.data[:][] via_alias`. A branch may give several inputs evidence at the same source location. Forwarding an alias to an unmodeled call gives `unknown=Call` at the argument. An unsupported return or store gives `Return` or `Store`. A tracking bound gives `Limit`.

### Check read-only contracts

Use **Expect read-only** in the editor to [save an expectation](#saved-expectations) with a project. To put a contract in source, write `// odviser:readonly a, b` in the declaration's attached documentation. The names refer to inputs of that procedure, including grouped inputs. You can also use separate lines. Directives immediately above and below an attribute both count. Detached comments, block comments, strings and comments inside the body do not declare contracts.

```odin
// odviser:readonly a, b
pair :: proc(a, b: ^int) {
    b^ = a^
}
```

Here `a` verifies and `b` violates its contract. The solver always uses the inferred effects when analyzing callers. Even a verified helper can return an alias that a caller writes through later. The contract applies to writes through the named input during the call. Other arguments or globals may reach the same storage.

A deferred assignment can change what a local points to when the block exits. The [alias examples](../../tests/fixtures/state_alias_control_flow/main.odin) show how the order of deferred assignments affects a later write. A cleanup registered by `@(deferred_in=finish)` runs in the caller's scope. In the [call examples](../../tests/fixtures/state_implicit_calls/main.odin), `begin` verifies and its caller `implicit_cleanup` violates the contract because `finish` writes through its input.

The [compile-time examples](../../tests/fixtures/state_when_scope/main.odin) show how a local constant can select a write, an alias or a procedure even when a package constant of the same name is false. State resolves constants in their declaration scope and considers both arms when the condition is unknown. An unsupported Odin build target stops State analysis in the editor and fails the command-line check.

An [explicit or inferred generic input](../../tests/fixtures/state_when_names/main.odin) can hide a package constant. Before specialization, a possible write in either arm violates the contract. A declaration named `true` or `false` also takes precedence over the built-in value. In the [package example](../../tests/fixtures/state_when_package/main.odin), `false :: true` selects the writer in the first arm of `when false`. Both fixtures include a reader that must still verify.

A [conditional package declaration](../../tests/fixtures/state_when_targets/main.odin) can hide `ODIN_OS` or `ODIN_ARCH`. When State cannot resolve the name, it considers both branches. This keeps possible writes visible even if the selected build target would exclude them with the usual compiler-provided names.

| Status | How to interpret it |
| --- | --- |
| Verified | The input is inferred read-only in this scope. |
| Violated | A direct or indirect write is possible. This takes precedence over an independent gap. |
| Unverified | A gap, analysis limit, unresolved condition, incomplete source or missing body prevents verification. |
| Invalid | Inspect the comment for malformed syntax, a duplicate, an unknown name, an unsupported input or a non-procedure declaration. |

Open **View → Read-only contracts** to review active declarations. **Needs review only** hides verified rows. Open a row to inspect its evidence, or press **Ctrl+Enter** to open the comment or saved input. **Uses** links back to the comment from a parameter tab. Refresh after edits. Restored contract tabs wait for **Check read-only contracts**.

```sh
# This fixture intentionally exits with status 1.
./build/state-query tests/fixtures/state_contracts --check-readonly -target:linux_amd64
./build/state-query tests/fixtures/state_contracts '--parameter-trace:state_contracts.indirect[0]'
```

The first command reports `contracts=10 verified=4 violated=5 unverified=1 invalid=0`. On `windows_amd64` the guarded write is active, so four verified become three and five violations become six. The report gives source locations and up to 32 call steps per example. The second command follows the indirect violation through `relay` to `store`.

For CI, use `Odviser --check-readonly DIR` for the project configuration or `state-query DIR --check-readonly` with explicit build settings. Both use the default State scope with tests and dependencies off. A zero exit means the check ran and all recognized contracts verified, including the case of zero contracts. Parse failures in scope and unreadable input can hide declarations and fail the check. Run `odin check` separately for language and type errors. The [read-only audit](#inspect-build-cost-and-read-only-evidence) checks consistency of inferred results even without annotations.

Odin's tooling parser can recover from errors and skip a declaration, even in source accepted by the compiler. If an active file contains the marker and the parser reports errors there, the list is partial and the CLI check fails. Inferred read-only inputs in that file stay **Unverified**. This conservative check can also flag the marker in a string in a file with parser errors.

### Saved expectations

1. Open a named pointer or slice input in State Explorer. Click **Expect read-only**. The current check appears immediately. You can also mark an input with a known write to track it while refactoring.
2. Change the procedure or a callee, then **Refresh**. The first State request checks the project. The status bar reports issues and the Inspector shows the result next to each marked input. Open **View → Read-only contracts** to inspect the list.
3. Choose **Remove expectation** on the input tab to forget it. You can also select a saved row with the arrow keys and click **Remove saved**. This works even when the original input no longer exists.

Changes save immediately to `.odviser/readonly.json`. The file is a JSON array. For a top-level procedure `inspect :: proc(flag: bool, row: ^Row)` in package `example`, the expectation for `row` looks like this.

```json
[
  {
    "file": "model/rows.odin",
    "package_name": "example",
    "procedure": "inspect",
    "parameter": "row",
    "input": 2
  }
]
```

The path is project-relative and uses forward slashes. The position is **one-based** and includes ordinary value inputs. The trace command for the same input uses `'--parameter-trace:example.inspect[1]'` because trace positions are zero-based. Moving a declaration within a file preserves its identity. A rename, reordering, ambiguous match or missing file produces an invalid row. Remove the old entry and mark the replacement explicitly.

Saving requires writable project metadata. Blank identifiers, nested procedure literals and external dependency declarations cannot be marked in the editor. If a source comment covers a saved input, the list counts it once and links to the comment. Removing the saved expectation leaves the source contract in force.

The CLI reports saved checks outside the selected target, test filter or exclusion rules as `saved_outside_scope`. This includes files the catalog excludes through Git ignore rules. Those entries do not count toward active results. A missing source file in scope makes its saved check **Invalid**. A malformed file or duplicate entry fails the check and blocks edits until corrected. The CLI only reads metadata. Include the file in CI explicitly if the repository ignores `.odviser/`. A missing metadata file means there are no saved expectations.

### Follow calls to a field

```sh
odin run tools/state_bench -- tests/fixtures/state_witnesses state_witnesses.Row.value
odin run tools/state_bench -- tests/fixtures/state_witnesses --field-examples:state_witnesses.Row.value
odin run tools/state_bench -- src --field-timing
```

The [fixture](../../tests/fixtures/state_witnesses/main.odin) has two direct writers of `Row.value`. The second command finds 16 examples from seven inputs. Four begin at `root.p`, whose default direct and indirect explanations both lead to `flag`. Select an example on a field tab to open that specific call chain. Closing the original tab keeps the explanation available. After a refresh the parameter tab resolves the input again and shows its default evidence.

The [query](../../src/engine/state_witnesses.odin) requires a complete path ending at that declaration. A write to `values[0]` changes an element and does not end at the field slot `values`. The search keeps up to eight examples per input and 2,048 per field. A route can contain 31 calls and the store, with up to 16 composed path steps by default. A route never repeats an argument edge. The search also bounds intermediate paths and visits. `limited=true` corresponds to **Partial** in the field view. Even an empty search cannot establish read-only access.

`--field-timing` runs 200 searches on a ready index. It samples field sites in source order with repetition, resets the result arena between requests and excludes rendering. Times are in microseconds. `examples` and `inputs` sum the results across all selections. `limited` counts selections that hit a bound.

### Returned aliases

The [return fixture](../../tests/fixtures/state_returns/main.odin) includes `pass(p)`, which calls `set(field(next(p)))`. The helper `field` returns the address of a field. Only `set` writes. To inspect both the returned address and the final store, run

```sh
odin run tools/state_bench -- tests/fixtures/state_returns --parameters
odin run tools/state_bench -- tests/fixtures/state_returns '--parameter-trace:state_returns.pass[0]'
```

`result=0` identifies the first result. `from=state_returns.swap[0]` identifies the first **result** of `swap`. The corresponding trace shows `state_returns.swap[1] Return result=0` because its second **input** supplies that result. The driver counts both from zero. The desktop numbers results from one. A trace shows a representative producing return for a use. Returning an alias does not count as a call to a writer. The helper can be read-only even if a caller writes through its result.

`returned_paths` counts published uses with a modeled result, including repeated returns. `return_projections` counts matches between actual arguments and returned paths before duplicate origins are removed. The [Phase 7 report](../../docs/code/testing/state-effects-returns.md) covers scope, limits and performance.

### Parameter counters

Use `--parameter-timing` for the first line alone. `formals` counts supported inputs. `stores` counts write and read-modify-write evidence per input, including whole-value stores. `unresolved` and the reason counters count uses, even for a parameter already known to be written. `addresses` can overlap unresolved uses. `parameter_bytes` counts allocations retained for the summary array, key map, uses, paths and call links before allocator rounding.

`alias_edges` counts parameter bindings and connections between local values, including merge inputs. `alias_merges` counts joins and loop back edges. `largest_set` counts distinct origins at the busiest value. `limited_inputs` counts parameters with at least one limit hit, even if another path proves a write. `alias_peak_bytes` measures the peak allocation of the reusable alias arena, including spare blocks. `solve_ms` measures propagation after recording the edges.

`resolved_args` counts links from input uses to supported callee parameters. `unresolved_args` counts uses with a local `Call` gap. One argument can have several possible origins. `facts` counts distinct write and uncertainty facts added across inputs, and `queue_visits` counts processed facts. `propagation_ms` includes linking, propagation and choosing the labels. `explanation_p95_us` times the first 32 rows of each sampled input's headline explanation, including empty read-only results.

The Python runner's `--parameters` option adds separate instrumented runs for the new driver only. It excludes two warm-ups and saves the raw counters, collection and publication times, and the p95 of 200 source-ordered parameter queries. A workload with no supported inputs has zero lookups and a null p95 in the summary. Timers for collecting bindings, paths and uses include clock overhead. Use the paired uninstrumented builds to assess indexing cost. See [phase 4 measurements](../../docs/code/testing/state-effects-desktop.md).

### Inspect build cost and read-only evidence

Run `--profile` to separate name and scope preparation, the syntax walk (including local and returned aliases), site sorting, direct index storage, parameter publication and call propagation. The total also includes setup and cleanup. This mode reads the clock at stage boundaries only. Use the normal paired runs for budgets and `--parameter-timing` separately for detailed counters.

Run `--audit-read-only` to check every read-only result against direct parameter-rooted sites, recorded uses, proofs and resolved calls. An effect confined to the slot of a local copy is allowed. A shared write or unresolved effect is a contradiction. The command prints offending locations and exits unsuccessfully on contradictions. Counts include unused inputs, call edges and the subset of calls writing only to local copies. A clean audit cannot detect an omitted use. Keep the runtime controls and review changed labels too.

The desktop marks a known write **Partial** when another effect on the same input is unresolved. Choose **Unknown** to inspect an example. Inferred read-only applies to the selected input in the current scope. Odin does not enforce it.

### Range elements and dynamic arrays

`for &row in rows { row.value += 1 }` writes to `rows[].value`. Passing `&row` to a writer gives an indirect mutation. A value binding in `for row in rows` copies the element. A slice or pointer inside that copy can still lead to a write. Selecting a range alias in State Explorer takes you to the loop binding. Unmodeled iterators, map ranges and ambiguous iterable expressions can still show a `Range` gap.

For `append`, `clear`, removal, reserve and resize operations, a recognized dynamic-array destination gives direct evidence at the builtin. A copied dynamic-array header can still share its backing storage. Clearing the copy changes only its length. Removing an element can overwrite the caller's data. A fixed-capacity array stores elements inline. Shadowed names, unsupported destinations and references passed as elements keep the ordinary call rules. A single operation can provide both header and backing evidence in the parameter report. Field and global writer counts still describe textual sites.

### Builtin and library calls

Selected calls have explicit rules for individual operands. For example, `copy(dst, src)` on integer slices gives `Write[] model=builtin.copy` on the destination and `Read[] model=builtin.copy` on the source. For a slice of pointers, copying the elements can expose references through the destination. The source retains a call gap. A supplied callback such as the comparator in `slice.sort_by` also keeps the call uncertain.

```sh
odin run tools/state_bench -- tests/fixtures/state_models --parameters
odin run tools/state_bench -- tests/fixtures/state_models '--parameter-trace:state_models.returned[0]'
```

The second command follows a returned subslice to `core:slice.reverse`. In the desktop, select the write row to visit the operation. The package name in the evidence stays the same when the import uses a different alias. The analyzer checks the declaration under the configured Odin root. Builtin rules require an unshadowed identifier.

`model_reads` counts published read uses. `model_writes` counts writes and read-modify-write uses. These counters include effects through aliases, repeated operands and separate header and backing evidence. They can exceed the number of calls. See the [supported operations and limits](../../docs/code/testing/state-effects-models.md#supported-operations) and [implementation](../../src/engine/state_models.odin).

### Rank unknowns and review new read-only inputs

Use the same project snapshot and scope for both reports. Each reason counts an unknown input once, even if the operation occurs repeatedly. An input may have multiple reasons. **Sole local reason** ignores gaps in callees. **Propagated only** means the input has no local gap and inherits uncertainty through calls.

```sh
"$previous/engine" "$base/src" --parameters > "$out/before.txt"
"$out/engine" "$base/src" --parameters > "$out/after.txt"
python3 tools/state_bench/unknowns.py "$out/before.txt"
python3 tools/state_bench/unknowns.py "$out/after.txt" --before "$out/before.txt"
```

The comparison rejects changed parameter identities, counts each transition and lists every new read-only input. Check the corresponding code or independent labels before treating a reduction in unknowns as an improvement. For focused repeat measurements, `run.py --project-only` skips the generated record controls.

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

Add `--parameters` to `desktop.py` to time the first parameter label, second parameter tab and first uncached explanation on a ready index. These samples use the candidate alone after the direct comparisons. On Phase 9 builds the test also opens **Through calls** on `engine.Node.inputs`, returns to direct sites, reopens the cached results, and selects a second route from one input. The three extra measurements are `field_first_ms`, `field_cached_ms` and `field_open_ms`. The project must contain the frozen `engine.body_input` procedure and `engine.Node.inputs` field. The driver also creates a shuffled 10,000-call chain, checks that just 32 hops appear initially and extends that explanation by one page. Two warm-ups per workload are excluded from medians and quartiles.

### Desktop contract review

Use the [optimized desktop test](#prepare-artifacts-on-linux) and a disposable copy of the Linux fixture. With `ODVISER_STATE_MODE=cached` the test waits for cached syntax to attach.

```sh
sample=$(mktemp -d)
cp tests/fixtures/state_contracts/main.odin "$sample/"
SDL_VIDEODRIVER=dummy SDL_RENDER_DRIVER=software ODVISER_STATE_SNAPSHOT="$sample" \
  ODVISER_STATE_MODE=ready ODVISER_STATE_INPUT=contracts build/state-bench/effects-10/desktop
```

The test times opening the list, filtering to six issues and selecting the indirect violation. It requires a single build and two queries, including 20 idle frames between filtering and selection. Set `ODVISER_STATE_CAPTURE` to a file prefix to save the list and the selected call chain in a separate run.

### Measure saved expectations

With optimized binaries and the [frozen project](#prepare-artifacts-on-linux), run the following from the repository root.

```sh
out=build/state-bench/effects-11
python3 tools/state_bench/expectations.py --project build/state-bench/effects-0/src \
  --engine "$out/engine" --desktop "$out/desktop" --revision f7401ea --repeat 10
```

The driver generates 10,000 inputs and alternates CLI runs with missing and populated metadata on the same temporary tree. It checks exact counts and exit codes. Use `--count` with a positive multiple of four to vary the workload. The desktop test marks `engine.body_input`, opens its violation in the project list and removes the expectation. It runs with attached and cached syntax on a disposable copy. The JSONL under `build/state-bench/` includes timing, process memory, build hashes, dataset identity and two warm-ups per mode.

### Desktop smoke test on Odin core

With the Odin version in the [Phase 8 report](../../docs/code/testing/state-effects-models.md), the opt-in desktop test follows `bytes.buffer_write_slice` into `buffer_write`, checks the modeled read of the byte source and opens the read-only result for `buffer_length`. Point the compiled test at a disposable source snapshot. The editor creates a workspace there. Use an absolute path for the screenshot prefix.

```sh
mkdir -p build/state-bench
sample=$(mktemp -d "$PWD/build/state-bench/core.XXXXXXXX")
cp -R "$(odin root)/core" "$sample/source"
SDL_VIDEODRIVER=dummy SDL_RENDER_DRIVER=software \
  ODVISER_STATE_SNAPSHOT="$sample/source" ODVISER_STATE_MODE=ready \
  ODVISER_STATE_INPUT=core ODVISER_STATE_CAPTURE="$sample/state" \
  odin test src/app -o:speed -out:"$sample/test" -define:ODVISER_STATE_BENCH=true \
    -define:ODIN_TEST_NAMES=state_desktop_benchmark
```

## Parameter analysis baseline and paired comparisons

[Implementation plan](../../docs/code/state-parameter-effects-plan.md) · [Phase 0 results](../../docs/code/testing/state-effects-baseline.md) · [Phase 1 results](../../docs/code/testing/state-effects-direct.md) · [Phase 2 results](../../docs/code/testing/state-effects-aliases.md) · [Phase 3 results](../../docs/code/testing/state-effects-calls.md) · [Phase 4 results](../../docs/code/testing/state-effects-desktop.md) · [Phase 5 results](../../docs/code/testing/state-effects-coverage.md) · [Phase 6 results](../../docs/code/testing/state-effects-stabilization.md) · [Phase 7 results](../../docs/code/testing/state-effects-returns.md) · [Phase 8 results](../../docs/code/testing/state-effects-models.md) · [Phase 9 results](../../docs/code/testing/state-effects-witnesses.md) · [Phase 10 results](../../docs/code/testing/state-effects-contracts.md) · [Phase 11 results](../../docs/code/testing/state-effects-expectations.md) · [Phase 12 results](../../docs/code/testing/state-effects-deferred.md)

Use the same compiler and host for both builds. The revision labels describe the engine and app being measured. Both benchmark drivers must support the same snapshot format. The new capture code lives entirely in the benchmark package. The app already has an opt-in desktop test. No capture runs during ordinary indexing or timed samples.

### Prepare artifacts on Linux

From the repository root, freeze the input once. Keep it outside the source being measured. The desktop test opens a disposable copy because the editor creates a local workspace. The following commands assume a fresh output directory. Keep the phase 0 binaries when building a later candidate.

```sh
base="$PWD/build/state-bench/effects-0"
mkdir -p "$base"
git archive 72554f4 src | tar -x -C "$base"
out="$base"
odin build tools/state_bench -o:speed -out:"$out/engine"
preview=$(mktemp -d)
cp -R "$base/src" "$preview/source"
SDL_VIDEODRIVER=dummy SDL_RENDER_DRIVER=software \
ODVISER_STATE_SNAPSHOT="$preview/source" ODVISER_STATE_MODE=ready \
odin test src/app -o:speed -keep-executable -out:"$out/desktop" \
  -define:ODVISER_STATE_BENCH=true -define:ODIN_TEST_NAMES=state_desktop_benchmark
```

For a later phase, set `out` to a fresh directory, create it and repeat the build commands from that revision. Keep `base` pointing at the original absolute path. For a comparison against the preceding phase, change the first executable and revision label while keeping the frozen project.

```sh
candidate="$base"  # use the same executable twice to measure variation
revision=72554f4
python3 tools/state_bench/run.py --project "$base/src" --repeat 10 --queries --coverage \
  --compare "$base/engine" "$candidate/engine" --revisions 72554f4 "$revision"
python3 tools/state_bench/desktop.py --project "$base/src" --repeat 7 \
  --compare "$base/desktop" "$candidate/desktop" --revisions 72554f4 "$revision"
```

Each runner prints its JSONL path under `build/state-bench/`. The header records the local Odin version, supplied revision labels, executable hashes, host and settings. Each pair records the input fingerprint and execution order (0 is baseline, 1 is candidate). Two warm-up pairs per workload remain in the log and are excluded from summaries. Each measured pair starts two fresh processes in alternating order. For each metric the summary gives separate medians plus the median and inclusive quartiles of candidate minus baseline **within each pair**. A positive time delta means slower. For queries the input to this calculation is each process's p95 over 200 lookups. A single pair is useful only for smoke testing.

### Compare direct behavior

Before timing each engine workload, the runner compares both binaries on the same source with fresh and cached catalogs. It stores the baseline as a gzip text file beside the log. On mismatch it saves the first differing capture and reports its first differing line. Capture files include source expressions and must be handled like the original project. Run checks manually with the following commands.

```sh
"$base/engine" tests/fixtures/state_effects --snapshot
"$base/engine" tests/fixtures/state_effects --snapshot-cached
```

The cached mode primes a private temporary cache, requires deferred syntax and attaches it before analysis. Both modes produce the same line format. Project files use relative paths, Odin collection files use the `odin/` prefix and other external paths keep their canonical identity. Rows cover diagnostic IDs, sites with source offsets and binding roots, selected targets, direct and replacement hits, possible destinations, procedure groups and package initializers. Queries include unused project fields. Their count can exceed the number of targets with a direct site.

### Measure local aliases

Use the same optimized binaries as the engine comparison. The candidate must report Phase 2 counters. This example assumes the builds are under `effects-2/pre` and `effects-2`.

```sh
out=build/state-bench/effects-2
previous="$out/pre"
python3 tools/state_bench/aliases.py --repeat 10 \
  --compare "$previous/engine" "$out/engine" --revisions 065d90e 14bc1a8
```

The [generator](aliases.py) varies chain length from 10 to 10,000 assignments and branch width from 2 to 128 pointer inputs. Each workload has a matching control rooted in local storage. Both binaries process the same generated files. Before timing, the driver checks the candidate's labels, the default 16-origin bound and the existing direct captures. It writes paired samples and separate parameter profiles to `build/state-bench/alias-pairs-*.jsonl`.

### Generate call graphs

```sh
python3 tools/state_bench/effects.py build/chain-10000 chain 10000
python3 tools/state_bench/effects.py build/cycle-read cycle 100 --seed 42 --read-only
```

Choose an empty output directory. Size counts wrappers for `chain`, successive split/join layers for `diamond`, recursive members for `cycle`, and outgoing arms for `fanout`. Each wrapper introduces a local pointer alias. The generator writes `graph.odin` and `expected.json`. The latter contains each procedure's callees, expected label for argument zero, path and shortest distance to the writing leaf. A seed shuffles declaration order. Use `--read-only` to remove the only store. The [comparison driver](calls.py) checks each label, call destination and distance, then expands a longest writing trace before timing the graph.

```sh
previous=build/state-bench/effects-2
out=build/state-bench/effects-3/final
python3 tools/state_bench/calls.py --repeat 10 \
  --compare "$previous/engine" "$out/engine" --revisions 14bc1a8 5999b57
```

This runs chains and fan-out graphs at sizes 100, 1,000 and 10,000 with reading and writing leaves, all shuffled with seed 42. It compares cold and cached direct captures before collecting paired timings and separate parameter profiles in `build/state-bench/call-pairs-*.jsonl`.
