package acceptance

import "core:mem"
import "core:testing"
import e "../src/engine"
import names "fixtures/state_when_names"
import pkg "fixtures/state_when_package"

@test
state_when_names_runtime :: proc(t:^testing.T) {
    row:names.Row
    names.generic_input(&row,false)
    testing.expect_value(t,row.value,0)
    names.generic_input(&row,true)
    testing.expect_value(t,row.value,45)
    names.local_boolean(&row)
    testing.expect_value(t,row.value,42)
    names.nested(&row,names.Config(false){})
    testing.expect_value(t,row.value,42)
    names.nested(&row,names.Config(true){})
    testing.expect_value(t,row.value,47)
    names.read_only(&row)
    testing.expect_value(t,row.value,47)
    p:int
    pkg.selected(&p)
    testing.expect_value(t,p,42)
    pkg.read_only(&p)
    testing.expect_value(t,p,42)
}

@test
state_when_names_cold_and_reattached :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    for target in ([]string{"linux_amd64","windows_amd64"}) {
        check_when_scope_cache(t,"state_when_names",target,{
            {"generic_input",.Direct},{"local_boolean",.Direct},{"nested",.Indirect},{"read_only",.Read_Only},
        })
        // Only the first selected declaration is active.
        check_when_scope_cache(t,"state_when_package",target,{{"selected",.Direct},{"read_only",.Read_Only}})
    }
}

@test
state_when_body_choices :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    c:=e.build_catalog(e.absolute_path("tests/fixtures/state_when_names"),&e.Config{})
    for x in ([]struct { name, expected:string }{
        {"generic_input","Depends on compile-time values"},
        {"nested","Depends on compile-time values"},
        {"local_boolean","Condition is true"},
        {"read_only","Condition is false"},
    }) {
        g:=e.body_projection(state_fixture_entry(&c,"state_when_names",x.name),&c)
        gate:=dataflow_node(&g,.When,"Compile-time When")
        testing.expectf(t,gate!=nil && gate.operation==x.expected,"%s should show %s",x.name,x.expected)
    }
}

@test
state_when_conditional_boolean_name :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=test_root(t,"conditional-boolean")
    cache_test_write(t,root,"main.odin",`package conditional_boolean
when true { false :: true }
// odviser:readonly p
change :: proc(p:^int) { when false { p^ = 42 } }
`)
    c:=e.build_catalog(root,&e.Config{})
    check_when_scope(t,&c,"conditional_boolean",{{"change",.Direct}})
}
