package main

import "core:mem"
import "core:testing"
import e "../engine"

when ODIN_TEST {
    @(test)
    catalog_neighbors_match_relations_and_rebuild_only_on_change :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        a:=new(Editor); a.show_inactive=true; defer destroy_catalog_tree_cache(&a.catalog_tree_cache)
        a.catalog=new(e.Catalog)
        append(&a.catalog.entries,
            e.Catalog_Entry{key="a",name="alpha",kind=.Procedure,project_source=true,active=true},
            e.Catalog_Entry{key="b",name="beta",kind=.Procedure,project_source=true,active=true},
            e.Catalog_Entry{key="t",name="tested",kind=.Procedure,project_source=true,active=true,test_file=true},
            // A later duplicate key; neighbors resolve to the first entry, as catalog_entry does.
            e.Catalog_Entry{key="b",name="beta duplicate",kind=.Procedure,project_source=true,active=true},
        )
        append(&a.catalog.relations,
            e.Relation{from_key="a",to_key="b",kind=.Call},
            e.Relation{from_key="b",to_key="a",kind=.Type},
            e.Relation{from_key="a",to_key="t",kind=.Call},
            e.Relation{from_key="a",to_key="b",kind=.Call},
            e.Relation{from_key="a",to_key="missing",kind=.Call},
            e.Relation{from_key="b",to_key="t",kind=.Data},
        )
        entry:=&a.catalog.entries[0]
        neighbors:=cached_catalog_neighbors(a,entry)
        testing.expect_value(t,neighbors.outgoing,4)
        testing.expect_value(t,neighbors.incoming,1)
        testing.expect_value(t,neighbors.shown,2)
        if testing.expect_value(t,len(neighbors.rows),2) {
            testing.expect(t,neighbors.rows[0].other==1 && neighbors.rows[0].label=="uses / Call / beta")
            testing.expect(t,neighbors.rows[1].other==1 && neighbors.rows[1].label=="used by / Type / beta")
        }
        _=cached_catalog_neighbors(a,entry)
        testing.expect_value(t,neighbors.builds,u64(1))

        a.include_tests=true
        neighbors=cached_catalog_neighbors(a,entry)
        testing.expect_value(t,neighbors.builds,u64(2))
        testing.expect_value(t,neighbors.shown,3)

        neighbors=cached_catalog_neighbors(a,&a.catalog.entries[1])
        testing.expect_value(t,neighbors.builds,u64(3))
        testing.expect(t,neighbors.outgoing==2 && neighbors.incoming==2 && neighbors.shown==3)

        invalidate_catalog_tree_cache(&a.catalog_tree_cache)
        neighbors=cached_catalog_neighbors(a,&a.catalog.entries[1])
        testing.expect_value(t,neighbors.builds,u64(4))
        testing.expect_value(t,neighbors.shown,3)
    }
}
