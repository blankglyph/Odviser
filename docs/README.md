# Odviser documentation

| I want to… | Start here |
| --- | --- |
| Try Odviser on a small project | [Hands-on tutorials](tutorials/README.md) |
| Read a procedure graph or investigate a warning | [Reading a procedure graph](guides/procedure-graphs.md) · [Using Memory overview](guides/procedure-graphs.md#see-where-a-projects-memory-lives) |
| Understand how a feature is implemented | [How Odviser works](code/README.md) · [How Memory overview is generated](code/memory-overview-internals.md) |
| Check which Memory workloads were tested and where coverage ends | [Verification and known limits](code/testing/memory-verification.md#tested-scope-and-known-limits) |

## Editor reference

- Follow execution wires, inspect allocation lifetimes, and review the references still live at an arena reset. [Procedure graphs](guides/procedure-graphs.md)
- Understand what Odviser saves in a project and what happens during generation, source edits and compiler jobs. [Project files](guides/project-files.md)
- Import observations from an Odin tracking allocator and compare them with the static analysis. [Tracking snapshots](guides/tracking-snapshot.md)

## Code and testing

- Follow the bundled demo through the app, engine and compiler. [Code walkthrough](code/README.md#follow-a-program-through-the-code) · [Source packages](code/README.md#where-the-code-lives)
- Trace a wire gesture through the editor or look up how operator nodes choose types and emit Odin. [Editor changes and tests](code/editor-and-tests.md) · [Operator nodes](code/operator-nodes.md)
- Follow a temp allocation from source to a warning, or run the suites that check the analyzer. [Memory overview internals](code/memory-overview-internals.md) · [Memory analysis testing](code/testing/README.md)
