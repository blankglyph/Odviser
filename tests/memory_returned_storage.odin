package acceptance

import "core:mem"
import "core:testing"
import e "../src/engine"

@test
memory_returned_elements_and_discarded_results :: proc(t: ^testing.T) {
    arena: mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena)
    defer mem.dynamic_arena_destroy(&arena)
    context.allocator = mem.dynamic_arena_allocator(&arena)
    c := e.build_catalog(e.absolute_path("tests/fixtures/memory_returned_storage"), &e.Config{odin_root=ODIN_ROOT})
    idx := e.build_cleanup_index(&c)
    overview := e.memory_overview(&idx, &c)
    lookup := e.memory_evidence_index(&idx, &overview)
    language, title, rollback, released, scratch, aliases := 0, 0, 0, 0, 0, 0
    blank_lines: map[int]bool
    for allocation, ai in idx.allocations {
        producer := c.entries[allocation.site.entry].name
        for outcome, oi in overview.allocations[ai].outcomes {
            scope := e.memory_outcome_site(&idx, ai, outcome)
            switch producer {
            case "batch":
                if allocation.site.text==`strings.clone("title")` {
                    testing.expect_value(t, outcome.fate, e.Memory_Fate.Unreleased)
                    title += 1
                }
                if allocation.site.text!=`strings.clone("language")` { continue }
                testing.expect_value(t, outcome.fate, e.Memory_Fate.Possibly_Released)
                path := e.memory_evidence(&lookup, {.Outcome, ai, oi})
                last := path.steps[len(path.steps)-1]
                testing.expect_value(t, last.site.text, "delete(row.language)")
                language += 1
            case "diagnostic":
                #partial switch overview.allocators[outcome.allocator].kind {
                case .Temp:
                    testing.expect_value(t, outcome.fate, e.Memory_Fate.Temp)
                    scratch += 1
                case .Context:
                    if outcome.fate==.Released {
                        testing.expect_value(t, c.entries[scope.entry].name, "heap_caller")
                        released += 1
                    } else {
                        testing.expect_value(t, outcome.fate, e.Memory_Fate.Unreleased)
                        testing.expect_value(t, c.entries[scope.entry].name, "transaction")
                        testing.expect_value(t, scope.source.line, 36)
                        rollback += 1
                    }
                case: testing.expect(t, false)
                }
            case "aliases":
                testing.expect_value(t, outcome.fate, e.Memory_Fate.Released)
                aliases += 1
            }
        }
    }
    testing.expect(t, language==3 && title==3 && rollback==1 && released==1 && scratch==1 && aliases==1)
    warnings := 0
    for w, wi in overview.warnings {
        if w.kind!=.Unreleased { continue }
        producer := c.entries[idx.allocations[w.allocation].site.entry].name
        if producer=="batch" {
            testing.expect_value(t, w.site.text, `strings.clone("title")`)
            continue
        }
        testing.expect(t, producer=="diagnostic" || producer=="fresh")
        if producer=="fresh" { blank_lines[w.site.source.line]=true }
        if producer=="diagnostic" { testing.expect(t, w.site.source.line==36 && w.related.source.line==30) }
        testing.expect(t, !w.possible && overview.allocators[w.allocator].kind==.Context)
        path := e.memory_evidence(&lookup, {.Warning, wi, 0})
        testing.expect_value(t, path.stop, e.Memory_Evidence_Stop.No_Release_Observed)
        last := path.steps[len(path.steps)-1]
        testing.expect_value(t, last.kind, e.Memory_Evidence_Kind.Drop)
        testing.expect_value(t, last.site.source, w.site.source)
        warnings += 1
    }
    testing.expect(t, warnings==3 && len(blank_lines)==2)
}
