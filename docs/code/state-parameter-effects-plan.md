# State Explorer implementation plan for parameter mutations

**Branch `codex/state-explorer` · Starting revision `72554f4`**

Phases 0 through 12 are complete for the scope below. See [the baseline](testing/state-effects-baseline.md), [direct parameter results](testing/state-effects-direct.md), [local alias results](testing/state-effects-aliases.md), [call propagation results](testing/state-effects-calls.md), [desktop results](testing/state-effects-desktop.md) and [how to inspect a parameter](../../tools/state_bench/README.md#inspect-parameter-effects). The [Phase 5 report](testing/state-effects-coverage.md) covers range bindings and dynamic-array mutations. The [Phase 6 report](testing/state-effects-stabilization.md) covers the read-only audit, performance and testing on Odin core. [Phase 7](testing/state-effects-returns.md) follows returned pointers and slices into the caller. [Phase 8](testing/state-effects-models.md) adds explicit read and write rules for selected Odin builtins and core library calls. [Phase 9](testing/state-effects-witnesses.md) finds multiple call paths to a selected field. [Phase 10](testing/state-effects-contracts.md) checks explicit read-only contracts against inferred effects. [Phase 11](testing/state-effects-expectations.md) saves and checks project expectations without changing source. [Phase 12](testing/state-effects-deferred.md) checks deferred writes through implicit fields and the lifetime of local aliases.

Given `update :: proc(player: ^Player)`, can this procedure write to the caller's data through `player`? Show the answer at the parameter and let the reader follow the evidence to a write or to the point where analysis stopped.

Deliver phases 0–4 in order. Allow roughly **2–4 engineering weeks** for one developer familiar with the engine. Phase 5 is a set of independent extensions. Re-estimate those from the unknown cases observed in real projects. The existing [State Explorer](../../tools/state_bench/README.md) keeps field and global writer counts restricted to direct sites.

## What the result means

Classify each reference-bearing input separately for the active target, defines, tests and dependency scope. Follow data reachable through that input, including a pointer or slice inside a value copy. A write through an unrelated global or a second argument that happens to share the same storage is outside this claim. Explain that distinction in the tooltip. This is a source analysis with no compiler enforcement.

| Result | Required evidence |
| --- | --- |
| Direct mutation | A write in this procedure through the parameter or a resolved local alias. Include conditional, deferred and whole-value writes. |
| Indirect mutation | A resolved call chain maps the actual argument to a parameter with a reachable write. Show the first call and the final store. |
| Unknown | An unresolved use, possible escape, incomplete body or analysis limit prevents ruling out a write. Show the reason and location. |
| Inferred read-only | All relevant uses and calls were accounted for, with no write or unresolved effect. An unused parameter with a complete body qualifies. |

A mutation means **may write**, even if only one branch writes. Store direct, indirect and incomplete evidence independently. Prefer a direct write for the headline, then an indirect write, then unknown. Preserve other evidence, including gaps. A missing, stale, cancelled or pending analysis cannot supply a read-only label. Keep ordinary scalar values outside the feature.

For example, if `damage(p)` binds `q := p` and calls `set_health(q)`, which assigns `q.health = 0`, show **Indirect mutation** on `damage.p`. Selecting it should lead through the alias and call to the assignment. Changing the binding to `q := p^` and passing `&q` instead leaves the caller's inline health field unchanged. A copied pointer field can still refer to the caller's data.

## Phases and exit criteria

Each phase includes its tests and a comparison against both its predecessor and phase 0. Use the [measurement protocol](#measurement-protocol) below. Keep intermediate classifications in tests and the benchmark driver until phase 4.

### 0. Freeze behavior and build the comparison harness · 1–2 days

- Save the frozen input and optimized baseline binaries. Extend [the benchmark runner](../../tools/state_bench/run.py) to alternate two binaries, retain raw samples and report paired differences. Keep existing CLI output compatible. Add a separate mode for parameter reports and timing as those APIs land.
- Create `tests/fixtures/state_effects` and `tests/state_effects.odin`. Hand-label expected procedure, parameter position, evidence kind, source token, field path and unknown reason independently of the analyzer. Use separate temporary files for invalid syntax. Add a repeatable generator for chains, diamonds, cycles and high fan-out with known answers.
- **Correctness** — Capture the direct site and query results in stable order using relative paths and source offsets. Compare owners, roots, operations, replacements, diagnostics and procedure groups across runs. Include cold and cached catalogs. Keep the existing [caller exclusion test](../../tests/state_query.odin) passing throughout.
- **Performance** — Run baseline against itself to quantify variation. Record indexing, memory, existing queries and desktop timing. Check that instrumentation disabled in normal builds adds no new traversal. Establish the sample sizes and thresholds before changing the analyzer.

### 1. Identify direct parameter writes · 2–3 days

- Extend [the State walk](../../src/engine/state_walk.odin) and [access recording](../../src/engine/state_access.odin). Key a formal by catalog declaration and parameter position. Map local uses by declaration offset. Keep structured field, dereference and element steps separate from display strings. Record uses of bare parameters even when they produce no field or global site.
- Start with typed pointers and slices. Recognize field stores, dereferences, element stores and whole-record replacement. Treat address-taking as a use. Mark unsupported forwarding, storage or calls unknown for affected inputs, widening to all plausible inputs when attribution fails.
- **Correctness** — Pair `p.x += 1`, `p^ = {}` and `items[i] = 1` with pure reads, equality comparisons, unused parameters and shadowed locals. Check tuples, `defer`, active `when` arms and two same-typed inputs. Verify both the selected input and the untouched sibling.
- **Performance** — Count formals, direct stores, unresolved uses and retained bytes per formal. Time collection and a batch of parameter lookups separately. Compare the existing 10k and 100k record workloads to catch extra work per field.

### 2. Follow local aliases and distinguish copies · 3–4 days

- Track sets of possible origins across declarations, reassignments and simultaneous assignment. Replace old origins on a definite reassignment. Merge alternatives at branches and iterate loops until stable. Cap growing origin sets and path depth. On overflow preserve known writes and record uncertainty for every affected input.
- Model `q := p`, `n := &p.x`, subslices and pointers copied out of records. Separate inline copies from shared backing storage. Track escape through returns, globals and unmodeled containers as unknown until a later phase can explain it.
- **Correctness** — Test the example above, `n^ = 1`, alias chains, swaps, alias reassignment before a store, a branch selecting either input, a loop-carried alias and a copied record with shared slice data. Force a tiny limit and verify unknown propagates. A potentially aliased write must never yield read-only for a possible origin.
- **Performance** — Measure alias edges, largest origin set, merge counts, limit hits and peak scratch memory. Scale chain length and branch width independently. Compare against phase 1 on identical bodies with and without aliasing.

### 3. Propagate effects through calls · 3–5 days

- Record resolved call sites, actual origins and formal positions during the walk. Reuse argument matching from [the Memory engine](../../src/engine/cleanup_review.odin) where compatible. Cover named, reordered and default arguments. For `set(&p.x)`, map a write through the callee's pointer back to `p.x`.
- Build reverse edges and enqueue callers only when a summary gains a fact. Propagate writes and unknowns to a fixed point, including recursive groups. Retain a deterministic predecessor per reported effect. Bound field paths and build explanations on demand. Avoid storing every possible call chain.
- Calls to foreign code, unresolved callbacks, unsupported builtins and excluded bodies require an explicit effect model or an unknown result for the affected arguments. Check cancellation during propagation. Release scratch graphs after building the [generation-owned index](../../src/engine/state_index.odin).
- **Correctness** — Test a read-only chain, a writing leaf, mutually recursive procedures with and without writes, a diamond, cross-package calls, same-named callees, reversed arguments and an unknown leaf. Compare generated graphs to an independent exhaustive search on small graphs. Check the exact call and terminal write locations, including aliases. A cycle alone supplies no write. In [the existing Task fixture](../../tests/fixtures/state_query/calls.odin), require indirect mutation for `wake_sleepers.task` via `model.wake`. The direct query for `Task.state` must still show three writers and one reader.
- **Performance** — Record resolved and unresolved argument edges, queue visits, facts added and propagation time. Test 100, 1,000 and 10,000 forwarding procedures with one alias per hop and a single writing leaf. Expect every wrapper to inherit the write. Repeat with a read-only leaf and a shared callee. Investigate repeated scans or growth proportional to the number of possible paths.

### 4. Expose explanations in State Explorer and Visual Code · 2–5 days

- Use the [parameter query](../../src/engine/state_parameters.odin) and [explanations](../../src/engine/state_calls.odin) alongside [direct queries](../../src/engine/state_query.odin). Show labels on procedure inputs and a navigable explanation in State Explorer. Separate **Through calls** from direct writer counts. Enable field-specific attribution only when the path is resolved. Never count a caller as a direct store or infer that every instance of a field changed.
- Use the [existing lazy worker and shared index](../../src/app/state_explorer.odin). Let users request analysis from a parameter. Show pending or unavailable until ready. Reuse results across tabs. Invalidate on catalog or scope changes. Keep Memory preload independent.
- **Correctness** — Extend [desktop tests](../../src/app/state_explorer_test.odin) for all four labels, keyboard navigation from alias to call to store, unknown reasons, filter changes, cached syntax, cancellation, refresh, project switch and restored tabs. Edit a callee from read-only to writing and back. Verify stale badges clear immediately and the new result reaches callers.
- **Performance** — Extend [the desktop benchmark](../../src/app/state_bench_test.odin) to time first label, second tab and first explanation separately. Keep the existing `Job.exit_code` six-store check. Verify one shared build, zero extra queries on idle frames and no State request from unrelated browsing. Measure explanation expansion on a deep chain with a bounded initial page.

### 5. Expand coverage where unknowns matter · separately scoped

Rank unknown reasons by affected parameters on real projects. Tackle one family at a time, such as returned aliases, references stored in aggregates, container mutators, polymorphic specializations or procedure values with a bounded target set. Keep opaque external calls unknown without a reviewed model.

For each family, add positive, negative and ambiguous fixtures before enabling resolution. Review every transition from unknown to read-only in the labeled corpus. Report the reduction in unknowns, new misclassifications, extra build time and memory against phase 4 and the previous extension. Defer extensions whose cost exceeds the agreed budget.

The [first two extensions](testing/state-effects-coverage.md) follow array and slice range bindings, then model five dynamic-array builtins. The [unknown report](../../tools/state_bench/unknowns.py) ranks distinct inputs with each local gap and lists new read-only classifications for review. Phase 7 handles returned aliases. General aggregate storage, polymorphic specialization and bounded procedure values remain separate follow-ups.

### 6. Stabilize and measure the existing analysis

- Profile preparation, the syntax walk, site sorting, storage for direct queries, parameter publication and call propagation separately. Reduce copying and retained storage while preserving direct results and the identities of steps in parameter paths.
- Cross-check every inferred read-only input against the published sites, uses and outgoing calls. Add executable cases for both paths of short-circuit loop exits. Show uncertainty alongside known writes in the desktop.
- Compare Phase 5 and the Phase 0 baseline on frozen inputs. Exercise the full Odin core library and review the desktop output on an external project. Keep the original Odviser budgets below separate from the larger stress workload.
- See [the results and remaining limits](testing/state-effects-stabilization.md). Later phases cover library models, multiple examples per field and explicit contracts.

### 7. Follow returned aliases

- Associate each supported pointer or slice result with its possible input paths. Project the paths into that invocation's result slots. Follow reads, writes, further calls and forwarded returns while keeping effects inside the helper independent.
- Mark the helper **Returns alias** even when it is read-only. Link the caller's explanation back to a producing return. Keep unsupported escapes and exhausted analysis limits visible.
- Test separate calls, swapped and ignored results, nested calls, local copies, shared storage, opaque targets, recursion and declaration order. Compare direct snapshots, review newly read-only inputs and measure against Phases 6 and 0. See [the Phase 7 report](testing/state-effects-returns.md).

### 8. Model selected builtin and core library calls

- Rank call gaps on Odviser and Odin core. Check operand semantics against the compiler's runtime and core sources. Resolve library calls by package identity and builtins by unshadowed name. Keep opaque operands and possible reference escapes uncertain.
- Identify each modeled read or write at the operation token. Preserve ordinary field and global writer counts. Show the operation in the desktop and benchmark driver.
- Verify named and positional arguments, copied and shared storage, shadowed names, nested calls, returned aliases and callbacks. Audit read-only changes, compare workloads with Phases 7 and 0 and record [the results](testing/state-effects-models.md).

### 9. Show multiple call paths to a field

- Find writes to the exact selected field even when the shortest indirect example targets another field. Keep separate call sites and terminal writes. Apply the existing rules for aliases, returned references, copies and modeled operations.
- Run the search on the first **Through calls** request in a field tab. Bound exploration and mark limited results. Open the selected chain in an independent parameter tab. Preserve direct counts, global queries and parameter classifications.
- Check exact routes, declaration identity, recursive and branching graphs, forced limits, scope changes and tab lifetime. Measure the first search, cached display and route selection separately from indexing. Compare with Phases 8 and 0 in [the Phase 9 report](testing/state-effects-witnesses.md).

### 10. Check explicit read-only contracts

- Recognize `// odviser:readonly a, b` in documentation attached to a procedure. Resolve each name in that declaration. Evaluate contracts after inference so an incorrect promise can never hide a write or an unresolved effect from a caller.
- Report verified, violated, unverified and invalid contracts separately. Reuse the State index, active scope and parameter evidence. Support project review, jumping to the comment and a read-only CLI check that fails on issues.
- Test both targets, direct and transitive writes, aliases, gaps, incorrect comments, scope changes, invalidation, exit codes and declaration order. Compare unannotated trees with Phases 9 and 0, then measure a dense set of contracts and the desktop review workflow. See [the Phase 10 report](testing/state-effects-contracts.md).

### 11. Save and recheck project expectations

- Let a user mark a named project input **Expect read-only** from a parameter tab, persist that expectation across sessions and remove it without editing source. Keep declaration identity independent of line numbers. Report a missing or changed input instead of guessing a new binding.
- Check saved expectations and source comments together. Count a shared input once. Surface violations, uncertainty and invalid entries in the inspector, project list and CLI. Refresh after edits to the procedure or a callee.
- Test restoration, changed and missing declarations, inactive files, filters, malformed metadata and source preservation. Check that changing an expectation reuses the State index. Time desktop edits and large saved reports separately from the paired Phase 10 and Phase 0 measurements. See [the Phase 11 report](testing/state-effects-expectations.md).

### 12. Stabilize deferred mutation tracking

- Treat an implicit field introduced by `using` like an explicit selection on its receiver. Track reassignments until the deferred operation runs. Preserve field paths when taking a local address before assignment.
- Check direct and transitive effects, block exits, compile-time branches, saved expectations, source contracts and CLI status against executable Odin controls.
- Bound the cost of repeated defers on one local. Compare existing evidence, index and desktop measurements with Phases 11 and 0. See [the Phase 12 report](testing/state-effects-deferred.md).

## Correctness gates for every phase

1. Run the existing suites and all new fixtures. Check valid fixtures with Odin for Linux and Windows targets. Exercise both test/dependency filters and cold versus reattached syntax. Compare individual direct results to phase 0 by identity as well as totals.
2. Require exact expected labels, paths and reasons on the supported corpus. Before a phase adds support for a case, expect unknown wherever an unmodeled operation could write. Track counts of direct, indirect, unknown and read-only by feature. **Any false read-only blocks release.** An all-unknown implementation also fails the positive and negative controls. A gap unrelated to the parameter must not hide an otherwise resolved result.
3. Add executable Odin controls that compare caller-visible fields and backing elements before and after representative calls. A changed value disproves read-only. An unchanged value alone cannot prove it. Include a write that restores the original value to test this distinction.
4. Shuffle declaration order and repeat builds. Require stable conclusions and deterministic, terminating explanations. Exercise forced limits and cancellation. Retain failing generated inputs with their seed.

## Measurement protocol

Run from the branch root on Linux. Create one immutable input directory and reuse its absolute path across checkouts. The commands below run the existing single-build checks. Use [paired comparisons](../../tools/state_bench/README.md#parameter-analysis-baseline-and-paired-comparisons) for phase reports. Add `--parameters` to the engine runner to collect the current phase’s parameter measurements.

```sh
mkdir -p build/state-bench
frozen=$(mktemp -d "$PWD/build/state-bench/base.XXXXXXXX")
git archive 72554f4 src | tar -x -C "$frozen"
odin test tests -out:build/acceptance-tests
odin test src/app -out:build/app-tests
python3 tools/state_bench/test_bench.py
python3 tools/state_bench/run.py --project "$frozen/src" --coverage --queries --repeat 10
python3 tools/state_bench/desktop.py --project "$frozen/src" --repeat 7
```

- **Control the input.** Verify 373 files and 84,419 lines with [the dataset fingerprint](../../tools/memory_bench/datasets.py) beginning `14beb38e8be7`. Record both revisions, compiler, flags, binary hashes, full dataset hash, machine, target, defines, collections and filters. Keep the generated record controls and add a second real project when available. For OdinOs use `--collection os=shared` with the engine runner.
- **Compare like with like.** Build with `-o:speed`. Alternate baseline/candidate order in fresh processes. Discard two warm-up pairs, then collect at least ten engine pairs and seven desktop pairs per mode. Report medians, paired deltas and interquartile ranges. Repeat with 20 pairs if variation obscures a decision. Keep raw JSONL under `build/state-bench/`.
- **Separate costs.** Exclude catalog creation from State build time and report it separately. Record CPU time, process peak RSS and retained State bytes. Run coverage, detailed counters and queries separately from peak-memory sampling. Time 200 fixed, source-ordered selections per query class and report p95. Separate summary lookup from explanation traversal. Use the existing ready, cached-syntax and concurrent Memory preload desktop modes. Measure the first available version of each new operation against its absolute target and use it as the reference for later phases.
- **Report each phase.** Include the previous and cumulative deltas, direct-result differences, fixture failures, label counts, unknown reasons, budget hits and links to the samples. Mark unavailable measurements explicitly. Resolve correctness failures before interpreting speedups.

### Proposed budgets for the frozen Odviser workload

These are cumulative review thresholds against phase 0 on the same machine. Revisit them after the baseline variation check. The synthetic workloads test scaling separately.

| Metric | Initial threshold |
| --- | --- |
| State build after syntax is ready | At most 100 ms added and 250 ms total median |
| Retained State storage and process peak | At most 5 MiB and 32 MiB added respectively |
| Existing grouped queries and new summary lookups | Each below 1 ms p95 |
| First State result and reused tab | At most 100 ms added to first display and one 60 Hz frame added on reuse |
| Unused feature and idle results | No unsolicited builds or idle re-queries. Investigate frame CPU increases beyond baseline variation. |

For the new UI, aim to show the first label within one frame of the first State result under equivalent conditions, and the first page of an explanation within two frames of selection on a ready index.

If a phase crosses a threshold, repeat the paired run, isolate the expensive stage and record a decision before proceeding. Prefer compact summaries, capped evidence and lazy expansion. A limit must produce an explicit incomplete result.

An exploratory prototype on this source snapshot measured **132.5 → 153.4 ms** median State build time, **+0.46 MiB** retained and roughly **+12 MiB** process peak over 20 pairs. It covered simple aliases and argument propagation. It did not validate read-only inference or time the new UI. Use the [phase 0 measurements](testing/state-effects-baseline.md) as the baseline for subsequent comparisons.
