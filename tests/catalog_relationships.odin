package acceptance

import "core:encoding/json"
import "core:testing"
import "core:os"
import "core:mem"
import "core:strings"
import e "../src/engine"

relation_exists :: proc(c:^e.Catalog,from_key,to_key:string,kind:e.Relation_Kind,unresolved:=false) -> bool {
    for rel in c.relations { if rel.from_key==from_key && rel.to_key==to_key && rel.kind==kind && rel.unresolved==unresolved { return true } }; return false
}
projected_key :: proc(g:^e.Graph,key:string) -> bool { for node in g.nodes { if node.callee==key { return true } }; return false }

@test
catalog_references_cover_data_types_callbacks_and_shadowing :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    base:=test_root(t,"relationships"); root:=e.join_path(base,"project"); external:=e.join_path(base,"external")
    _=os.make_directory_all(root); _=os.make_directory_all(external)
    source:=`package sample
import lib "../external"
Point :: struct { x:i32 }
Alias :: Point
Imported_Alias :: lib.Item
Scalar :: string
Callback :: #type proc(p:^Point) -> Point
Registry :: struct { invoke:Callback, item:lib.Item }
Counter:i32
FACTOR :: 4
callback:Callback
Unused :: struct { value: i32 }
Bait :: struct { Point:int }
helper :: proc(p:Point) -> Point { return p }
work :: proc(registry:^Registry, item:lib.Item) -> Point {
    Counter += FACTOR
    _ = lib.LIMIT
    _ = lib.item_new
    _ = Registry{invoke=helper}
    helper(Point{})
    helper(Point{})
    registry.invoke(Point{})
    callback(Point{})
    _ = f32(Counter)
    _ = len([]i32{})
    { helper := proc(p:Point) -> Point { return p }; _ = helper(Point{}) }
    when ODIN_OS == .Windows { helper(Point{}) }
    return helper(Point{})
}
param_shadow :: proc(Counter:i32) { _ = Counter }
strings_only :: proc() { _ = "Point Counter FACTOR" /* Point Counter FACTOR */ }
`
    _=os.write_entire_file(e.join_path(root,"main.odin"),source)
    _=os.write_entire_file(e.join_path(root,"hidden_test.odin"),"package sample\ntest_only :: proc() { helper(Point{}) }\n")
    _=os.write_entire_file(e.join_path(root,"feature_linux.odin"),"package sample\ninactive_only :: proc() {}\n")
    _=os.write_entire_file(e.join_path(external,"items.odin"),"package lib\nItem :: struct { value:i32 }\nLIMIT :: 9\nitem_new :: proc() -> Item { return Item{} }\n")
    config:=e.Config{target="windows_amd64"}; c:=e.build_catalog(root,&config)
    testing.expectf(t,len(c.diagnostics)==0,"Syntax fixture diagnostics: %v",c.diagnostics)
    key:=e.cat(e.canonical_path(root),"::"); ext:=e.cat(e.canonical_path(external),"::")
    for name in ([]string{"Alias","Imported_Alias","Scalar","Callback"}) { entry:=e.catalog_entry(&c,e.cat(key,name)); testing.expect(t,entry!=nil && entry.kind==.Type) }
    testing.expect(t,relation_exists(&c,e.cat(key,"Callback"),e.cat(key,"Point"),.Type))
    testing.expect(t,relation_exists(&c,e.cat(key,"Registry"),e.cat(key,"Callback"),.Type))
    testing.expect(t,relation_exists(&c,e.cat(key,"Registry"),e.cat(ext,"Item"),.Type))
    testing.expect(t,relation_exists(&c,e.cat(key,"work"),e.cat(key,"Registry"),.Type))
    testing.expect(t,relation_exists(&c,e.cat(key,"work"),e.cat(key,"Point"),.Type))
    testing.expect(t,relation_exists(&c,e.cat(key,"work"),e.cat(ext,"Item"),.Type))
    testing.expect(t,relation_exists(&c,e.cat(key,"work"),e.cat(key,"Counter"),.Data))
    testing.expect(t,relation_exists(&c,e.cat(key,"work"),e.cat(key,"FACTOR"),.Data))
    testing.expect(t,relation_exists(&c,e.cat(key,"work"),e.cat(ext,"LIMIT"),.Data))
    testing.expect(t,relation_exists(&c,e.cat(key,"work"),e.cat(ext,"item_new"),.Data))
    testing.expect(t,relation_exists(&c,e.cat(key,"work"),e.cat(key,"helper"),.Data))
    testing.expect(t,relation_exists(&c,e.cat(key,"work"),e.cat(key,"helper"),.Call))
    testing.expect(t,relation_exists(&c,e.cat(key,"work"),e.cat(key,"work::indirect:registry.invoke"),.Call,true))
    testing.expect(t,relation_exists(&c,e.cat(key,"work"),e.cat(key,"callback"),.Call,true))
    testing.expect(t,relation_exists(&c,e.cat(key,"work"),e.cat(key,"work::indirect:helper"),.Call,true))
    testing.expect(t,!relation_exists(&c,e.cat(key,"Bait"),e.cat(key,"Point"),.Type))
    testing.expect(t,!relation_exists(&c,e.cat(key,"param_shadow"),e.cat(key,"Counter"),.Data))
    for rel in c.relations {
        testing.expect(t,rel.from_key!=e.cat(key,"strings_only"))
        if rel.kind==.Call { testing.expect(t,rel.label!="f32" && rel.label!="len") }
    }
    all:=e.overview_projection(&c)
    testing.expect(t,projected_key(&all,e.cat(key,"Unused")))
    testing.expect(t,!projected_key(&all,e.cat(ext,"Item")))
    testing.expect(t,!projected_key(&all,e.cat(key,"test_only")))
    testing.expect(t,!projected_key(&all,e.cat(key,"inactive_only")))
    testing.expect(t,all.read_only && len(all.scopes)==0)
    expanded:=e.overview_projection(&c,"",e.Projection_Options{include_dependencies=true,include_tests=true,include_inactive=true})
    testing.expect(t,projected_key(&expanded,e.cat(ext,"Item")))
    testing.expect(t,projected_key(&expanded,e.cat(key,"test_only")))
    testing.expect(t,projected_key(&expanded,e.cat(key,"inactive_only")))
    calls:=e.relationship_projection(&c,.Call,e.cat(key,"work"))
    resolved_helper_count:=0
    for link in calls.links { a,b:=e.node_by_id(&calls,link.from_node),e.node_by_id(&calls,link.to_node)
        if a.callee==e.cat(key,"work") && b.callee==e.cat(key,"helper") { resolved_helper_count+=1; testing.expect(t,link.broken) }
        socket:=e.socket_by_id(a,link.from_socket,true); testing.expect(t,socket!=nil && socket.name=="calls")
    }
    testing.expect(t,resolved_helper_count==1)

    // The indexed navigation path must produce the same full graph as a
    // catalog assembled by callers that don't populate the lookup tables.
    work:=e.catalog_entry(&c,e.cat(key,"work"))
    indexed:=e.body_projection(work,&c)
    scan:=c; scan.navigation={}
    scanned:=e.body_projection(work,&scan)
    indexed_json,indexed_error:=json.marshal(indexed)
    scanned_json,scanned_error:=json.marshal(scanned)
    testing.expect(t,indexed_error==nil && scanned_error==nil && string(indexed_json)==string(scanned_json),"Navigation lookups preserve the complete procedure graph")
}

@test
relationship_projection_focus_expands_neighbors_and_keeps_isolated_symbols :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    c:e.Catalog
    for name in ([]string{"a","b","c","isolated"}) { append(&c.entries,e.Catalog_Entry{key=name,name=name,kind=.Procedure,active=true}) }
    append(&c.relations,e.Relation{from_key="a",to_key="b",kind=.Call},e.Relation{from_key="b",to_key="c",kind=.Call})
    one:=e.relationship_projection(&c,.Call,"a"); testing.expect(t,projected_key(&one,"a") && projected_key(&one,"b") && !projected_key(&one,"c"))
    two:=e.relationship_projection(&c,.Call,"a",e.Projection_Options{depth=2}); testing.expect(t,projected_key(&two,"c") && len(two.links)==2)
    isolated:=e.relationship_projection(&c,.Call,"isolated"); testing.expect(t,len(isolated.nodes)==1 && len(isolated.links)==0)
    complete:=e.relationship_projection(&c,.Call); testing.expect(t,len(complete.nodes)==4 && len(complete.links)==2)
}

@test
relationship_projection_filters_categories_before_following_neighbors :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena)
    defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)

    c:e.Catalog
    append(&c.entries,
        e.Catalog_Entry{key="focus",name="focus",kind=.Procedure,active=true},
        e.Catalog_Entry{key="helper",name="helper",kind=.Procedure,active=true},
        e.Catalog_Entry{key="record",name="record",kind=.Type,active=true},
        e.Catalog_Entry{key="constant",name="constant",kind=.Constant,active=true},
        e.Catalog_Entry{key="library",name="library",kind=.Package,active=true},
        e.Catalog_Entry{key="conditional",name="conditional",kind=.Type,active=true},
    )
    append(&c.relations,
        e.Relation{from_key="focus",to_key="helper",kind=.Call},
        e.Relation{from_key="focus",to_key="helper",kind=.Call,conditional=true},
        e.Relation{from_key="helper",to_key="record",kind=.Type},
        e.Relation{from_key="focus",to_key="constant",kind=.Data},
        e.Relation{from_key="focus",to_key="library",kind=.Import},
        e.Relation{from_key="focus",to_key="conditional",kind=.Type,conditional=true},
        e.Relation{from_key="focus",to_key="missing",kind=.Call,unresolved=true},
    )

    options:=e.Projection_Options{depth=2,relationship_filters=e.Relationship_Filter{.Call,.Type,.Data,.Import}}
    regular:=e.overview_projection(&c,"focus",options)
    testing.expect(t,len(regular.links)==4 && len(regular.nodes)==5 && projected_key(&regular,"record"))
    for link in regular.links { testing.expect(t,!link.broken) }

    options.relationship_filters=e.Relationship_Filter{.Uncertain}
    uncertain:=e.overview_projection(&c,"focus",options)
    testing.expect(t,len(uncertain.links)==3 && projected_key(&uncertain,"missing") && projected_key(&uncertain,"conditional"))
    for link in uncertain.links { testing.expect(t,link.broken) }

    options.relationship_filters=e.Relationship_Filter{.Type,.Data}
    filtered:=e.overview_projection(&c,"focus",options)
    testing.expect(t,len(filtered.links)==1 && projected_key(&filtered,"constant") && !projected_key(&filtered,"record"))
    overview:=e.overview_projection(&c,"",options)
    testing.expect(t,len(overview.links)==2 && !projected_key(&overview,"library"))

    options.relationship_filters=e.Relationship_Filter{}
    isolated:=e.overview_projection(&c,"focus",options)
    testing.expect(t,len(isolated.links)==0 && len(isolated.nodes)==1 && projected_key(&isolated,"focus"))
}
