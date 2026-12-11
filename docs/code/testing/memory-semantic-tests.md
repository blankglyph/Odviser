# Independent Memory semantic tests

[Tests](../../../tools/memory_semantics) · [Odin fixtures](../../../tests/fixtures/memory_semantics)

The suite asks which storage exists, who controls it, which executions retire it and which uses follow retirement. Expected answers are written by hand. The analyzer supplies observations only. A [regression baseline](memory-baseline.md) answers a different question about changes between versions.

## Running and interpreting the tests

Run from the repository root with a supported Odin compiler. The normal Windows and Linux test scripts run these checks after the existing suites. To run this suite by itself, use the following commands.

```sh
odin check tests/fixtures/memory_semantic_foreign -no-entry-point
odin test tools/memory_semantics
```

Run the strict suite to fail on every discrepancy, including any future tracked case.

```sh
odin test tools/memory_semantics -define:ODVISER_SEMANTICS_STRICT=true
```

The [case table](../../../tools/memory_semantics/oracle_test.odin) specifies fates in source order and exact warning kinds, including multiplicity. A question mark means a possible hazard. A blank warning list forbids warnings and notes. The tests require active fixture bodies, reject unexpected allocation and warning owners, check source spans and reject unplanned search truncation. Separate tests exercise intentional budget exhaustion.

The default run prints **XFAIL** only for the specified procedure, observed fates and warning signature in `known_discrepancy`. Any other mismatch fails. A corrected case fails with **XPASS** until reviewed. After a repair, check the independent ledger, source sites and proof, remove the corresponding discrepancy entry, and keep the semantic expectation. Document the evidence for the change in the review. The exceptions apply only to the verdict table. They never suppress failures in runtime, evidence, caller, limit or lifetime tests.

## Why these results are expected

| Independent rule | Controls and mutations |
| --- | --- |
| A storage obligation begins with a successful acquisition. Nil has no backing to retire. A descriptor can hold capacity with zero logical length. | [Storage](../../../tests/fixtures/memory_semantics/storage.odin) compares empty and nonempty slices, zero-sized objects, zero vs positive capacity, initialization modes, and a full view vs a view shifted by one element. |
| Copying a pointer preserves the referent. Rebinding a variable changes which referent its next read sees. A subscript selects one slot. | Direct and alias frees agree. Setting the last pointer to nil loses the block. Literal and assignment forms must agree. Repeating index zero loses index one and frees the first pointer twice. Two receivers with the same field name remain distinct. |
| A free covers only the paths on which it runs and selects that allocation. Defers execute in reverse order at scope exit and read the binding then. | [Flow](../../../tests/fixtures/memory_semantics/flow.odin) compares one conditional arm with complementary arms, one pointer vs two selected pointers, reverse defer order, and one allocation per iteration vs a shared pointer freed on each visit. |
| Ownership, reachability and valid use are different facts. | A message with its ownership flag set releases its payload. A borrowed message leaves cleanup to the original owner. A persistent global retains a block with no traced cleanup. Map values and array elements have cleanup obligations separate from their containers. Moving a view read past deletion invalidates it. |
| Each call returns its own value. A procedure value with an unknown target supplies no cleanup guarantee. | [Evidence checks](../../../tools/memory_semantics/evidence_test.odin) distinguish kept and discarded factory and generic results, restrict entry scopes to the correct caller, and follow a nested release through both arguments to a later use. Overload resolution separates the releasing integer procedure from the float observer. A known callback and an unbound parameter have different target sets. |
| A successful SDL allocation pairs with its matching release. An opaque declaration gives no proof of either retention or release. | [Foreign declarations](../../../tests/fixtures/memory_semantic_foreign/contracts.odin) are type-checked and analyzed without linking. The suite checks the modeled SDL contract and an opaque stop. It makes no claim about replacement libraries. |
| Restoring an ambient allocator does not move existing allocations. A reset retires earlier storage. A join orders worker completion before following cleanup. | [Lifetime cases](../../../tests/fixtures/memory_semantics/lifetime.odin) change the allocator, move a use across a reset and move a free across a join. [Channel cases](../../../tests/fixtures/memory_semantics/channel.odin) check sender cleanup on failed send and receiver cleanup on successful receive. The route is not proof of a particular runtime pairing. |
| Exhausted work cannot establish safety. | [Condition saturation](../../../tools/memory_semantics/limits_test.odin) checks the C1 boundary, unknown propagation and reuse of earlier decisions. A separate order search and witness query use tiny local budgets on a known nested hazard. Normal analysis retains the production defaults. |

## Runtime evidence and boundaries

[Runtime controls](../../../tools/memory_semantics/runtime_test.odin) execute an allowlist of the same fixture bodies under fresh tracking allocators. Each control checks that allocations occurred, counts outstanding blocks and rejected frees, then frees remaining storage through the backing heap. The tracker intercepts unregistered addresses before forwarding to the heap. Never execute the invalid-free cases with a passthrough allocator. The zero-storage test uses the heap directly to distinguish nil storage from wrapper bookkeeping.

Both boolean arms and recursion depths zero through eight are exercised. Tests never run stale reads, mismatched allocators, racing workers or unknown foreign calls. The ownership argument comes from the program paths. An observed run cannot establish general path coverage or prove an arbitrary schedule safe.

The [precision tests](../../../tools/memory_semantics/precision_test.odin) cover zero-storage constructors, first growth and branch alternatives. The [repair tests](../../../tools/memory_semantics/repairs_test.odin) check the identity and source location of warnings and the order of branch and release evidence against the [repair fixture](../../../tests/fixtures/memory_repairs/cases.odin).
