#+feature dynamic-literals
package acceptance

import "core:mem"
import "core:testing"
import e "../src/engine"

@test
memory_borrows_match_the_backing_at_each_access :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    c:=e.build_catalog(e.absolute_path("tests/fixtures/memory_borrows"),&e.Config{odin_root=ODIN_ROOT})
    idx:=e.build_cleanup_index(&c); o:=e.memory_overview(&idx,&c); lookup:=e.memory_evidence_index(&idx,&o)
    Example :: struct { procedure,use,owner:string, state:e.Memory_Borrow_State, possible:bool }
    want:=[]Example{
        {"slice_chain","ptr^","owner",.Observed,false}, {"slice_chain","ptr^","owner",.Released,false},
        {"strings_view","raw[0]","owner",.Released,false},
        {"reset_view","view[0]","owner",.Reset,false}, {"reset_view","safe[0]","unrelated",.Observed,false},
        {"growth","before^","a",.Observed,false}, {"growth","before^","a",.May_Move,true}, {"growth","after^","a",.Observed,false},
        {"local_escape","outside^","local",.Observed,false}, {"local_escape","outside^","local",.Scope_End,false},
        {"stack_array","outside[0]","a",.Scope_End,false}, {"returned_local","p^","x",.Scope_End,false},
        {"soa_views","xs[0]","owner",.Released,false}, {"zipped","x[0]","xs",.Released,false}, {"zipped","y[0]","ys",.Observed,false},
        {"soa_growth","xs[0]","points",.Observed,false}, {"soa_growth","xs[0]","points",.May_Move,true},
        {"opaque","ptr^","",.Unknown,false}, {"static_view","view[0]","String literal",.Observed,false},
        {"arithmetic","ptr^","owner",.Released,false}, {"uncertain_offset","ptr^","owner",.Released,true},
        {"mixed","view[0]","a",.Released,true}, {"mixed","view[0]","b",.Observed,true},
        {"read_byte","p^","left",.Released,false}, {"read_byte","p^","right",.Observed,false},
        {"returned_view","a[0]","first",.Released,false}, {"returned_view","b[0]","second",.Observed,false},
        {"int_copy","p^","a",.Released,false}, {"alias_write","alias^","p",.Observed,false},
        {"column_access","view[0].y","ys",.Observed,false}, {"column_access","view[0].x","xs",.Released,false},
        {"column_access","element.x","xs",.Released,false}, {"column_access","element.y","ys",.Observed,false},
        {"column_access","field^","ys",.Observed,false}, {"conditional_reader","p^","a",.Released,false},
        {"map_address","slot^","m",.Observed,false}, {"map_address","slot^","m",.Released,false}, {"map_address","alias^","m",.Released,false},
        {"slot_shuffle","slot^","m",.Observed,false}, {"slot_shuffle","slot^","m",.Map_Slot,true},
        {"region_views","keep[0]","outside",.Observed,false}, {"region_views","scratch[0]","inside",.Reset,false},
        {"chosen_views","bad[0]","a",.Released,false}, {"chosen_views","good[0]","b",.Observed,false},
        {"offset_write","destination^","items",.Observed,false}, {"subslice_write","tail[0]","items",.Observed,false},
        {"result_deletion","first[0]","a",.Released,false}, {"result_deletion","second[0]","b",.Observed,false},
        {"reset_result","scratch[0]","data",.Reset,false}, {"reset_result","heap[0]","data",.Observed,false},
        {"multiple_results","first[0]","a",.Observed,false}, {"multiple_results","second[0]","b",.Released,false},
        {"fresh_callers","a[0]","owner",.Released,false}, {"fresh_callers","b[0]","owner",.Observed,false},
        {"alias_choice","p^","left",.Released,true}, {"alias_choice","p^","live",.Observed,true},
        {"alias_choice","q^","right",.Released,true}, {"alias_choice","q^","live",.Observed,true},
        {"field_cell","dest^","holder",.Observed,false}, {"element_cell","dest^","a",.Observed,false}, {"heap_cell","alias^","box",.Observed,false},
    }
    seen:map[Example]bool
    for b,i in o.borrows {
        proc_name:=c.entries[b.use.entry].name
        seen[Example{proc_name,b.use.text,b.owner.label,b.state,b.possible}]=true
        r:=e.memory_evidence(&lookup,{.Borrow,i,0})
        testing.expect_value(t,r.steps[len(r.steps)-1].site.source,b.use.source)
        testing.expect_value(t,r.possible,b.possible)
        if b.state==.Unknown { testing.expect_value(t,r.stop,e.Memory_Evidence_Stop.Unknown_Origin); continue }
        testing.expect_value(t,r.steps[0].site.source,b.owner.source)
        if proc_name=="slice_chain" && b.state==.Released {
            evidence_expect(t,r,{"Allocation make([]u8,8)","Backing_Borrow owner[1:]","Backing_Borrow view[1:3]",
                "Backing_Borrow raw_data(part)","Backing_Borrow &raw[0]","Backing_Borrow mem.ptr_offset(&raw[0],1)","Release delete(owner)","Use ptr^"})
        }
        if proc_name=="fresh_callers" { testing.expect_value(t,idx.call_result_names[r.call],"a" if b.state==.Released else "b") }
        if proc_name=="conditional_reader" { testing.expect_value(t,idx.call_sites[r.call].text,"conditional_reader(p,true)") }
        if proc_name=="read_byte" { testing.expect_value(t,idx.call_sites[r.call].text,"read_byte(bad)" if b.state==.Released else "read_byte(good)") }
        if proc_name=="returned_view" {
            called:=false
            for s in r.steps { if s.kind==.Argument || s.kind==.Result || s.kind==.Return {
                testing.expect_value(t,idx.call_sites[s.call].text,"window(first)" if b.owner.label=="first" else "window(second)")
                called=true
            } }
            testing.expect(t,called)
        }
    }
    for ex in want { testing.expectf(t,seen[ex],"Missing borrow outcome %v",ex) }
    // Every warning must identify a witnessed invalidation. This also guards
    // copies and post-growth borrows that should have no lifetime diagnostic.
    for w,i in o.warnings {
        if w.kind==.Context_Result && (c.entries[w.site.entry].name=="fresh_view" || c.entries[w.site.entry].name=="allocated_window") { continue }
        if !testing.expectf(t,w.kind==.Use_After_Free && w.borrow_row>0,"Unexpected warning %v at %s",w.kind,w.site.text) { continue }
        b:=o.borrows[w.borrow_row-1]
        ex:=Example{c.entries[w.site.entry].name,w.site.text,b.owner.label,b.state,w.possible}
        expected:=false
        for sample in want { if sample==ex && sample.state!=.Observed && sample.state!=.Unknown { expected=true } }
        testing.expectf(t,expected,"Unexpected invalidation %v",ex)
        r:=e.memory_evidence(&lookup,{.Warning,i,0})
        invalidated:=false
        for s in r.steps { if s.site.source==w.related.source && (s.kind in bit_set[e.Memory_Evidence_Kind]{.Release,.Reset,.Scope_End,.Backing_Move,.Container_Store,.Container_Remove}) { invalidated=true } }
        testing.expectf(t,invalidated,"Missing invalidation at %v",ex)
    }
    for ex in want {
        if (ex.state in bit_set[e.Memory_Borrow_State]{.Observed,.Unknown}) { continue }
        warned:=false
        for w in o.warnings {
            if w.borrow_row==0 { continue }
            row:=o.borrows[w.borrow_row-1]
            if c.entries[w.site.entry].name==ex.procedure && w.site.text==ex.use && row.owner.label==ex.owner && row.state==ex.state && w.possible==ex.possible { warned=true }
        }
        testing.expectf(t,warned,"Missing warning %v",ex)
    }
    cells:=0
    for alloc,i in idx.allocations {
        switch c.entries[alloc.site.entry].name {
        case "alias_write","element_cell","field_cell","heap_cell","offset_write","subslice_write":
            testing.expect_value(t,o.allocations[i].fate,e.Memory_Fate.Released); cells+=1
        }
    }
    testing.expect_value(t,cells,18)
}
