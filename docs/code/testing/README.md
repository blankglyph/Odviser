# Testing Memory analysis

| What you need to check | Guide |
| --- | --- |
| Which fixtures already cover a feature or limitation | [Verification by feature](memory-verification.md) |
| Whether the analyzer agrees with hand-written expectations and runtime controls | [Semantic tests](memory-semantic-tests.md) |
| Whether a change affects the reviewed cases in the bundled fixture | [Run the Memory baseline](memory-baseline.md) |
| Whether two builds agree across edits, cache transitions and worker schedules | [Behavioral equivalence](memory-equivalence.md) |
| How to reproduce cold and warm measurements on the same workload | [Benchmark protocol](memory-benchmarks.md) |

For the algorithms under test, read the [Memory overview walkthrough](../memory-overview-internals.md). For the platforms, workload sizes and analysis limits covered by the release checks, see [tested scope and known limits](memory-verification.md#tested-scope-and-known-limits).
