# Memory behavioral equivalence

Use this gate before and after changing Memory analysis. It extends the [source-anchored baseline](memory-baseline.md) with exact ordered observations from two builds. The [semantic suite](memory-semantic-tests.md) independently checks correctness. Two implementations can agree on the same defect.

## Run the full comparison

From the repository root, with Git history, Python 3.10+ and the normal Odin and SDL prerequisites installed, run

```sh
python tools/memory_baseline/equivalence/run_suite.py
```

The default reference is the commit in [reference.txt](../../../tools/memory_baseline/equivalence/reference.txt). Fetch that commit if a shallow checkout lacks it. The candidate defaults to the working tree, including local changes. Both builds use the **same** capture code, input files, compiler, target and test inclusion mode. No UI window or user project is needed. Only run trusted checkouts.

| Exit | Meaning |
| --- | --- |
| 0 | Observations matched, with no detected limit unless explicitly acknowledged. Review uncertainty and probe counts. |
| 1 | At least one difference, including any reference replay mismatch. Review the diffs before accepting changes. |
| 2 | Observations matched but at least one normal result was limited or summarized. This includes the intentional depth control in a full run. |
| 3 | A fixture could not be verified, for example a timeout, changed source, missing cache hit, invalid capture or failed control. Setup or build failures also terminate unsuccessfully. |

`--allow-incomplete` acknowledges exit 2 for an equality-only CI check. It leaves every limit recorded, never changes a budget and cannot override a discrepancy or error. **MATCH means equality of the captured observations only.** MATCH_UNCERTAIN records an unresolved evidence stop or handoff. MATCH_LIMITED takes precedence when the analysis was bounded or summarized. Per-run coverage is recorded for both sides even on DIFFERENT. Counts refer to observations and can overlap.

Useful variants include

```sh
python tools/memory_baseline/equivalence/run_suite.py --case memory_literals --case memory_handoff --randomized 8 --seed 71
python tools/memory_baseline/equivalence/run_suite.py --reference-root ../reference-checkout --candidate ../optimized-checkout
python tools/memory_baseline/equivalence/run_suite.py --reference-rev HEAD --case edit_sequence
python tools/memory_baseline/equivalence/test_equivalence.py
python -m unittest discover -s tools/memory_baseline
```

The first command makes schedule-sensitive behavior easier to reproduce. Replaying a seed repeats the delay plan, while OS scheduling and hash iteration may differ. `--timeout` is the per-capture deadline in seconds, default 90. Ctrl+C stops the current subprocess. All captures run serially, each in a fresh process. Temporary directories contain the two source copies, caches and disposable input projects. Output stays in ignored `build/memory-equivalence/<run>/`. These are correctness builds with checks enabled and minimal optimization. Use the [release benchmark protocol](memory-benchmarks.md) for performance.

## Read a failure

The runner prints the run directory first. Open `summary.json` for totals and `results.jsonl` for fixture, mode, requested worker cap, seed, work claims, index reuse, Memory cache hit, hashes and limitations. `manifest.json` records the pinned revision, compiler, source and harness digests, fixture digest and schedule settings. The test inclusion variant has an `-include` suffix.

Every case stores the clean reference as `reference.json.gz`. A differing sample also has a compressed snapshot and a `<mode>.diff.jsonl` file. Each line gives a JSON Pointer, change type, before and after values where present, and the nearest query or source context. The `sites` dictionary resolves source tokens to file, procedure, line, column, offsets, expression, label, deferred state, condition and iteration. An ordered insertion can produce a series of positional differences. Start with the first mismatch in that table and inspect both complete rows.

- A `reference-repeat` difference demonstrates instability within the pinned implementation. A single matching replay cannot establish determinism.
- A `*-vs-fresh.diff.jsonl` file isolates drift against the candidate's own fresh result. A cached result can disagree with the reference and still match its own clean build. Inspect both comparisons.
- Check for changed evidence and destinations even when verdicts match. Inspect the query's `stop`, reason, last supported site, uncertainty and applicable limits. Published search operation counts are also compared because they appear in JSON and Markdown exports.
- A partial stream, duplicate JSON key, missing observation dictionary, unexpected cache state, stale source or missing required control fails verification. Do not interpret an absent report as an empty finding list.

## What the runner exercises

The matrix discovers the repository's `memory_*`, `cleanup_*` and `allocator_*` fixture packages. Where a fixture separates project and dependency roots it selects the project directory. It also runs the baseline both with and without test files. The original baseline probe runs with all procedures selected against both engines for that fixture, including the existing manual anchor review and selector measurements. This supplemental probe always runs fresh. The app adapter captures the requested cache state.

The default schedule compares a reference replay, a fresh candidate, its cache reopen, a second fresh process, a one-worker run and two seeded scheduling variants with two or three workers where the normal pool permits. A generated 16-file, 160-allocation case crosses the parallel order threshold. The adapter instruments task acquisition in catalog, allocator/store, order, lifetime and scope workers. It perturbs completion with short seeded delays without changing task numbers, result merge order or solver budgets. A worker request is a cap, not proof that all slots were occupied. If an injection site changes, staging fails so the adapter can be reviewed.

The incremental sequence reuses one workspace through a same-length edit with restored modification time, a new caller, a rename and a revert. Each step has an independent clean reference and candidate, an index-cache refresh and a Memory-cache reopen. The gate requires reuse of unchanged index records, a Memory miss after each change, a hit on reopening, a warning change after the edit and an exact clean revert. This exercises the current file-based incremental path. It does not simulate an open editor receiving concurrent filesystem notifications.

A 41-call chain must reach both the regular evidence depth and order limits. The evidence fixture also requests separate one-unit query probes and checks that they actually reach Search_Limit. These are additional negative controls, never substitutes for full-budget paths. Their outcomes are labeled separately. The independent semantic suite additionally tests the 100,000-node decision threshold.

### Comparison contract

- Allocation instances and outcomes retain their order, including identical-looking rows, caller chains, bindings, loop visits, replacement sites, boundary events, allocator groups, lifetime stops and resets. Procedure summaries connect receiving calls back to individual outcomes.
- Allocator capabilities, interface parents and metadata, configuration, bookkeeping, resize flags, release routes and effects, owner stores, ownership flags, borrow derivations, field alternatives, async activity, handoff stages, warning severity and related sites are captured directly. The full application report supplements these tables with displayed facts, classification, fingerprint, disposition, condition text and navigation.
- Direct evidence requests cover outcomes, supported opposite branches, every warning, owner and allocator stores, releases, ownership, borrows, asynchronous rows and field writes. Steps retain their call sites and ordering. Reset queries cover allocation, store and release subjects, including allocator-specific results. Timeline rows are captured in each cleanup section. Invalidation details use the app's presentation order and keep the backing, reference, use and clone lists.
- The real map builder and detail functions return source, fate, edge, owner, remainder and owner-link rows. The gate preserves card order, multiplicity, lifetime buckets, contributor ties and exact detail references. List projections retain merged members, path choices, result order, group names and counts under level, grouping, trace, intentional-only, text, combined-term and empty-result controls. The scope fixture exercises every discovered entry, package and call subtree and restoration of the project view. This is headless model coverage, not pixel or mouse-event comparison.
- Procedure, target and call IDs resolve through declarations and source sites. Site pools are interned by full semantic content with collision checks. A reordered site pool cannot create a difference by itself. Referenced predicates retain signed branches and variable sharing, with source/formal anchors where available and first-use names for anonymous variables. Unreachable solver intern tables are excluded. Indices into published arrays remain positional relationships because their order and multiplicity matter. A different ordering of exported indirect targets, paths or timeline rows fails.
- Object key order, disposable root prefixes, raw graph caller IDs already represented by sites and the enumeration order of the legacy selector map are irrelevant. The selector map is sorted by the complete row with duplicates preserved. The comparison does not sort evidence, discard repeated observations, equate null with an empty list or equate booleans with numbers.

## Reviewing a correctness fix

1. Keep the pinned reference unchanged during investigation. Save the failing JSON Pointer, source anchors, old and new witnesses, scope, schedule and all applicable limits. Reproduce any reference instability separately.
2. Derive the correct result from Odin semantics, source ownership and safe runtime observations. Add a focused example, a negative control and an independent expectation. Demonstrate the old failure and new behavior. A changed golden file alone cannot establish a fix.
3. Review every changed category across fresh, cached, incremental and scheduled runs. An optimization must explain even exported work changes. Reject lost paths, newly limited results, suppressed warnings and unexplained changes. Never whitelist a whole fixture to silence one difference.
4. Record the finding, rationale, evidence, previous commit, corrected commit and reviewer decision in the change review. After acceptance, update only the reference commit in `reference.txt` in a separate reviewable change. Keep the old revision available. Use `--reference-rev` to replay it. Re-run the full comparison and independent semantic suite and retain the new report. There is no automatic baseline update.
