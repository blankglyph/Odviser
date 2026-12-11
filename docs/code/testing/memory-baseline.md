# Memory overview baseline

For strict comparisons across revisions, schedules, cache transitions, evidence and UI queries, run the [Memory equivalence suite](memory-equivalence.md). The anchor checks here remain useful for independent expectations.

Run the baseline against the [checked-in fixture](../../../tests/fixtures/memory_baseline) from the repository root with Odin and Python on your PATH.

```powershell
python -B tools/memory_baseline/run.py
```

The report is written to `build/memory-baseline/fixture.json`. Pass `--include-tests` to include test procedures and add `-with-tests` to the filename. The report records the compiler version, target, test selection, source fingerprint, and any reached analysis limits.

## Compare two runs

```powershell
Copy-Item build/memory-baseline/fixture.json build/memory-baseline/before.json
python -B tools/memory_baseline/run.py --compare build/memory-baseline/before.json
```

The comparison uses the [reviewed cases](../../../tools/memory_baseline/fixture.json). Each case has a stable ID and a source anchor within a procedure, so moving a statement can preserve the case match. The separate `changes-fixture.json` report compares all rows by exact source location, including duplicate counts and related source sites. Reports must have the same dataset, target, test selection, and format version.

An allocation **site** is a source expression. An **instance** is an analysis visit to it. One instance can have several outcomes when the allocator, caller, or possible execution path differs. If a search reaches its limit, the report records the affected analysis and the command returns a nonzero exit code.

## Check another source tree

To check an allocation in your own project, give the verifier a source root and a JSON file of reviewed expectations.

```sh
python -B tools/memory_baseline/verify.py PATH_TO_SOURCE PATH_TO_EXPECTATIONS.json
```

Each case identifies a file relative to the root, a procedure and a unique substring of the source line. A check matches its fields against a single row. If it specifies evidence steps, they must appear in order in the same outcome. Omitting the count requires at least one match. A count of zero requires a unique indexed anchor and sufficient search coverage to establish absence.

The verifier writes the observed rows, paths, compiler version, source fingerprints and reached limits under `build/memory-portability-final`. A failed case returns a nonzero exit code. Use `--include-tests` to include test procedures or `--revision LABEL` to identify the snapshot. [Verifier and expectation format](../../../tools/memory_baseline/verify.py) · [Verification by feature](memory-verification.md)
