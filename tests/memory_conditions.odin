#+feature dynamic-literals
package acceptance

import "core:fmt"
import "core:mem"
import "core:slice"
import "core:testing"
import e "../src/engine"

@test
memory_release_conditions_and_configured_when :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    for target in ([]string{"windows_amd64","linux_arm64","windows_i386"}) {
        linux:=target=="linux_arm64"
        windows_x64:=target=="windows_amd64"
        config:=e.Config{odin_root=ODIN_ROOT,target=target}
        if linux { append(&config.defines,"ENABLE_RELEASE=true") }
        catalog:=e.build_catalog(e.absolute_path("tests/fixtures/memory_conditions"),&config)
        idx:=e.build_cleanup_index(&catalog)
        o:=e.memory_overview(&idx,&catalog)
        testing.expect(t,!o.limited)
        expected:=map[string]e.Memory_Fate{
            "borrowing p"=.Released,"dropped p"=.Unreleased,"owned p"=.Released,
            "unknown p"=.Possibly_Released,"correlated p"=.Released,"possible_double p"=.Released,
            "via_pointer live"=.Unreleased,"via_pointer freed"=.Released,"default_argument p"=.Unreleased,
            "compile_branches p"=.Released,"choose_value p"=.Released,"target p"=.Released,
            "platform_caller p"=.Unreleased,"opaque_build p"=.Possibly_Released,
            "compound a"=.Released,"compound b"=.Unreleased,"compound c"=.Released,
            "other_guards a"=.Unreleased,"other_guards b"=.Released,
            "short_circuit a"=.Unreleased,"short_circuit b"=.Possibly_Released,"range_caller p"=.Possibly_Released,
        }
        if linux { expected["platform_caller p"]=.Released }
        if !linux && !windows_x64 { expected["target p"]=.Unreleased }
        for allocation,i in idx.allocations {
            name:=catalog.entries[allocation.site.entry].name
            key:=fmt.tprintf("%s %s",name,allocation.site.label)
            want,found:=expected[key]
            testing.expectf(t,found && o.allocations[i].fate==want,"%s %s got %v, expected %v (listed %v)",target,key,o.allocations[i].fate,want,found)
            if name=="choose_value" { testing.expect_value(t,allocation.site.text,"new_clone(4)" if linux else "new(int)") }
            delete_key(&expected,key)
        }
        testing.expectf(t,len(expected)==0,"%s missing allocations %v",target,expected)
        hazards:[dynamic]string
        for w in o.warnings {
            if w.kind!=.Use_After_Free && w.kind!=.Double_Free { continue }
            name:=catalog.entries[w.site.entry].name
            append(&hazards,fmt.tprintf("%s %v %s",name,w.kind,"possible" if w.possible else "definite"))
        }
        want:=[dynamic]string{"opaque_build Use_After_Free possible","owned Double_Free definite",
            "owned Use_After_Free definite","possible_double Double_Free possible","possible_double Use_After_Free definite",
            "unknown Use_After_Free possible","via_pointer Use_After_Free definite"}
        if windows_x64 { append(&want,"target Use_After_Free definite") }
        if linux { append(&want,"compile_branches Use_After_Free definite","compile_branches Double_Free definite","platform_caller Use_After_Free definite") }
        slice.sort(hazards[:]); slice.sort(want[:])
        memory_overview_expect(t,hazards[:],want[:])
        for p in o.procedures {
            switch catalog.entries[p.entry].name {
            case "release_if","unknown": testing.expect_value(t,len(p.releases),0); testing.expect_value(t,len(p.possible_releases),1)
            case "borrowing": testing.expect_value(t,len(p.releases),1); testing.expect_value(t,len(p.possible_releases),0)
            case "dropped","default_argument": testing.expect_value(t,len(p.releases)+len(p.possible_releases),0)
            }
        }
    }
}
