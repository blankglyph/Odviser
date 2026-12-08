package memory_semantics

import "core:fmt"
import "core:mem"
import "core:strings"
import "core:testing"
import e "../../src/engine"

STRICT :: #config(ODVISER_SEMANTICS_STRICT, false)
FIXTURE :: "tests/fixtures/memory_semantics"
FOREIGN :: "tests/fixtures/memory_semantic_foreign"

Analysis :: struct {
    c: e.Catalog,
    idx: e.Cleanup_Index,
    o: e.Memory_Overview,
    lookup: e.Memory_Evidence_Index,
}

analyze :: proc(t: ^testing.T, a: ^Analysis, root := FIXTURE) {
    a.c = e.build_catalog(e.absolute_path(root), &e.Config{odin_root=ODIN_ROOT})
    for d in a.c.diagnostics { testing.expectf(t, d.warning, "%s: %s", d.source.file, d.message) }
    a.idx = e.build_cleanup_index(&a.c)
    a.o = e.memory_overview(&a.idx, &a.c)
    a.lookup = e.memory_evidence_index(&a.idx, &a.o)
    testing.expect(t, !a.o.limited && a.o.order_limited == 0 && a.o.async_limited == 0)
    testing.expect(t, len(a.o.allocations) == len(a.idx.allocations))
    for row in a.o.borrows { testing.expect(t, !row.limited) }
    for row in a.idx.ownership { testing.expect(t, !row.limited) }
    for alloc in a.o.allocations {
        testing.expect(t, len(alloc.outcomes) > 0)
        for x in alloc.outcomes { testing.expect(t, !x.limited) }
    }
}

name :: proc(a: ^Analysis, site: e.Cleanup_Site) -> string {
    return a.c.entries[site.entry].name
}

// Verify coordinates against the actual source, independently of the evidence label.
// All fixture source before an anchor is ASCII. Columns are one-based.
check_site :: proc(t: ^testing.T, a: ^Analysis, site: e.Cleanup_Site, owner, expression: string) {
    entry := a.c.entries[site.entry]
    s := site.source
    src := entry.file.src
    if !testing.expectf(t, entry.name == owner && s.file == entry.source.file &&
        s.offset >= entry.source.offset && s.end_offset <= len(src) && s.offset < s.end_offset,
        "%s: invalid location for %s: %v", owner, expression, s) { return }
    prefix := src[:s.offset]
    line := 1 + strings.count(prefix, "\n")
    col := s.offset - strings.last_index_byte(prefix, '\n')
    testing.expectf(t, s.line == line && s.column == col && src[s.offset:s.end_offset] == expression,
        "%s: expected %s at %d:%d, got %s at %d:%d", owner, expression, line, col,
        src[s.offset:s.end_offset], s.line, s.column)
}

// Source-order fates, then the exact warning kinds at this procedure (including
// notes). A '?' means a possible hazard. Empty strings forbid extra rows.
Case :: struct {
    owner, fates, warnings: string,
}

// Quarantine only a specific observed signature. Never derive the oracle above
// or the semantic cases below from this table.
Discrepancy :: struct { issue, fates, warnings: string }
known_discrepancy :: proc(owner: string) -> Discrepancy {
    switch owner {
    case "conditional": return {"A1", "Released", ""}
    case "choose": return {"A1", "Released Released", ""}
    case "interior": return {"A2", "Released", ""}
    case "literal": return {"A3", "Unreleased Unreleased", "Unreleased Unreleased"}
    case "repeat_index": return {"A3", "Unreleased Unreleased", "Unreleased Unreleased"}
    case "nonzero": return {"A4", "", ""}
    case "nonzero_clean": return {"A4", "", ""}
    case "empty_slice": return {"A5", "Unreleased", "Unreleased"}
    case "empty_array": return {"A5", "Unreleased", "Unreleased"}
    case "empty_object": return {"A5", "Unreleased", "Unreleased"}
    case "countdown": return {"P1", "Possibly_Released", ""}
    }
    return {}
}

check_cases :: proc(t: ^testing.T, a: ^Analysis, cases: []Case) {
    checked: map[string]bool
    for spec in cases {
        testing.expectf(t, spec.owner not_in checked, "Duplicate case %s", spec.owner)
        checked[spec.owner] = true
        known := known_discrepancy(spec.owner)
        present := false
        for entry in a.c.entries {
            if entry.name == spec.owner && entry.project_source && entry.body != nil && entry.active {
                present = true
            }
        }
        if !testing.expectf(t, present, "Missing procedure %s", spec.owner) { continue }
        fates, warnings: [dynamic]string
        previous := -1
        for allocation, i in a.idx.allocations {
            if name(a, allocation.site) != spec.owner { continue }
            check_site(t, a, allocation.site, spec.owner, allocation.site.text)
            if spec.owner == "literal" || spec.owner == "repeat_index" || spec.owner == "same_field" || spec.owner == "separate" {
                // These pairs share a source line and expression text, never a column.
                testing.expectf(t, allocation.site.source.offset > previous, "%s conflated source sites", spec.owner)
                previous = allocation.site.source.offset
            }
            append(&fates, fmt.aprintf("%v", a.o.allocations[i].fate))
        }
        for w in a.o.warnings {
            if name(a, w.site) == spec.owner {
                if w.kind == .Unreleased && !w.has_related {
                    testing.expect(t, w.allocation >= 0 && w.site.source == a.idx.allocations[w.allocation].site.source)
                }
                append(&warnings, fmt.aprintf("%v%s", w.kind, "?" if w.possible else ""))
            }
        }
        f := strings.join(fates[:], " ")
        w := strings.join(warnings[:], " ")
        correct := f == spec.fates && w == spec.warnings
        if known.issue != "" {
            if correct {
                testing.expectf(t, false, "XPASS %s %s: review and retire the known discrepancy", known.issue, spec.owner)
                continue
            }
            if !STRICT && f == known.fates && w == known.warnings {
                fmt.printf("XFAIL %s %s: expected [%s | %s], observed [%s | %s]\n",
                           known.issue, spec.owner, spec.fates, spec.warnings, f, w)
                continue
            }
        }
        testing.expectf(t, correct, "%s %s: expected [%s | %s], observed [%s | %s]",
                        known.issue, spec.owner, spec.fates, spec.warnings, f, w)
    }
    for alloc in a.idx.allocations { testing.expectf(t, checked[name(a, alloc.site)], "Unspecified allocation %v", alloc.site) }
    for w in a.o.warnings { testing.expectf(t, checked[name(a, w.site)], "Unexpected warning %v in %v", w.kind, w.site) }
}

@test
allocation_obligations :: proc(t: ^testing.T) {
    arena: mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena)
    defer mem.dynamic_arena_destroy(&arena)
    context.allocator = mem.dynamic_arena_allocator(&arena)
    a: Analysis
    analyze(t, &a)
    check_cases(t, &a, []Case{
        // Only a selected non-nil arm can be discharged in each invocation.
        {"conditional", "Possibly_Released", ""},
        {"choose", "Possibly_Released Possibly_Released", ""},
        {"interior", "Unreleased", "Unreleased"},
        {"full_view", "Released", ""},
        {"literal", "Released Released", ""},
        {"repeat_index", "Released Unreleased", "Double_Free Unreleased"},
        {"assigned", "Released Released", ""},
        {"nonzero", "Unreleased", "Unreleased"},
        {"nonzero_clean", "Released", ""},
        {"positive", "Unreleased", "Unreleased"},
        {"empty_slice", "", ""},
        {"empty_array", "", ""},
        {"empty_object", "", ""},
        {"capacity", "Unreleased", "Unreleased"},
        {"map_keys", "Released Released Released", ""},
        {"elements", "Released Released", ""},
        {"view_before", "Released", ""},
        {"view_after", "Released", "Use_After_Free"},
        {"direct", "Released", ""},
        {"alias", "Released", ""},
        {"lost", "Unreleased", "Unreleased"},
        {"maybe", "Possibly_Released", ""},
        {"complement", "Released", ""},
        {"rebound", "Unreleased Released", "Unreleased"},
        {"late_read", "Released", "Use_After_Free"},
        {"early_read", "Released", ""},
        {"twice", "Released", "Double_Free"},
        {"once_each", "Released Released", ""},
        {"separate", "Released Released", ""},
        {"same_field", "Released Unreleased", "Double_Free Unreleased"},
        {"transfer", "Released", ""},
        {"loan", "Released", ""},
        {"factory", "Mixed", "Context_Result"},
        {"keep", "", ""},
        {"discard", "", "Unreleased"},
        {"nested", "Released", "Use_After_Free"},
        {"callback", "Released", ""},
        // For all tested finite nonnegative depths, the base case frees once.
        {"countdown", "Released", ""},
        {"supplied", "Handed_Off", ""},
        {"store", "Stored", "No_Release"},
        {"maybe_read", "Possibly_Released", "Use_After_Free?"},
        {"generic", "Mixed", "Context_Result"},
        {"generic_keep", "", ""},
        {"generic_drop", "", "Unreleased"},
        {"overloads", "Released Unreleased", "Unreleased"},
        {"overlap", "Released", "Async_Lifetime?"},
        {"joined", "Released", ""},
        {"mismatch", "Unreleased", "Allocator_Mismatch Unreleased"},
        {"restore", "Temp", "Allocator_Mismatch"},
        {"retired", "Temp", ""},
        {"before_reset", "Temp", ""},
        {"arena", "Arena", ""},
    })
}
