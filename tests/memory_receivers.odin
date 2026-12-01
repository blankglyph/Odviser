#+feature dynamic-literals
package acceptance

import "core:fmt"
import "core:mem"
import "core:testing"
import e "../src/engine"

@test
memory_field_receivers_across_calls_and_copies :: proc(t: ^testing.T) {
    arena: mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena)
    defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    catalog:=e.build_catalog(e.absolute_path("tests/fixtures/memory_receivers"),&e.Config{odin_root=ODIN_ROOT})
    index:=e.build_cleanup_index(&catalog)
    overview:=e.memory_overview(&index,&catalog)
    testing.expect(t,!overview.limited && !index.points_limited)
    expected:=map[string]e.Memory_Fate{
        "first caller"=.Released, "second caller"=.Unreleased,
        "set a"=.Released, "set b"=.Stored,
        "before copy"=.Released, "copy replacement"=.Unreleased, "shared pointer"=.Released,
        "known a"=.Possibly_Released, "known b"=.Possibly_Released, "unknown target"=.Possibly_Released,
        "known old"=.Unreleased, "known replacement"=.Released, "known other"=.Unreleased,
        "zero"=.Released, "one"=.Unreleased,
        "literal member"=.Unreleased, "reset array member"=.Released,
        "array snapshot"=.Released, "after snapshot"=.Unreleased,
        "runtime zero"=.Possibly_Released, "runtime one"=.Possibly_Released,
        "p first"=.Released, "p second"=.Unreleased,
        "returned x"=.Released, "returned y"=.Unreleased, "returned shared pointer"=.Released,
        "local message"=.Released, "other message"=.Unreleased,
        "specific argument"=.Released, "opaque argument"=.Possibly_Released,
    }
    fates:=make(map[string]e.Memory_Fate)
    for allocation,i in index.allocations { fates[allocation.site.text]=overview.allocations[i].fate }
    testing.expect_value(t,len(fates),len(expected))
    for label,want in expected {
        got,found:=fates[fmt.aprintf(`strings.clone("%s")`,label)]
        testing.expectf(t,found && got==want,"%s got %v, expected %v",label,got,want)
    }
    open,closed,mixed:=false,false,false
    for field in index.fields {
        if !field.write || field.name!="text" { continue }
        switch catalog.entries[field.entry].name {
        case "unknown_write": open=open || index.fallback[field.node]
        case "known_write": closed=true; testing.expect(t,!index.fallback[field.node])
        case "write_choice": mixed=mixed || index.fallback[field.node]
        }
    }
    testing.expect(t,open && closed && mixed)
    owner_found:=false
    for owner in overview.owners {
        if owner.label=="External.text" {
            owner_found=true
            testing.expect_value(t,owner.status,e.Memory_Owner_Status.Possibly_Released)
            testing.expect(t,len(owner.releases)==0 && len(owner.possible_releases)>0)
        }
    }
    testing.expect(t,owner_found)
}
