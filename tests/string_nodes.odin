package acceptance

import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import "core:testing"
import e "../src/engine"

@test
string_source_literals_decode_values_without_source_spelling :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    Case :: struct { source:string, value:string }
    literal :: proc(value:string, source:=#caller_expression(value)) -> Case { return {source,value} }
    cases:=[]Case{
        literal(""),
        literal("line\n\"quoted\"\\path"),
        literal(`C:\raw\path`),
        literal(`first
second`),
        literal("雪 😀"),
        literal("\u96ea \U0001f600"),
        literal("\101fter \x41\e"),
        literal("""a\n\"quoted\""""),
        literal("""
            first
            second
            """),
        literal(```
            C:\raw\path
            next
            ```),
    }
    for item in cases {
        value,error:=e.string_literal_value(item.source)
        testing.expectf(t,error=="" && value==item.value,"Literal %s supplies its decoded raw string value (%s)",item.source,error)
    }
    for source in ([]string{"no quotes","\"unterminated","\"\\q\"","\"\\uZZZZ\""}) {
        _,error:=e.string_literal_value(source); testing.expectf(t,error!="","Malformed source string %s is not silently accepted",source)
    }
}

@test
string_fallback_projection_has_standard_values_and_preserves_lazy_calls :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=e.absolute_path("tests/fixtures/strings"); source:=e.join_path(root,"main.odin"); before,_:=os.read_entire_file(source,context.allocator)
    catalog:=e.build_catalog(root,&e.Config{target="windows_amd64"}); entry:=dataflow_fixture_entry(&catalog,"source_strings")
    testing.expect(t,entry!=nil); if entry==nil { return }; g:=e.body_projection(entry,&catalog)
    for item in ([][2]string{{"empty",""},{"escaped","line\n\"quoted\"\\path"},{"raw","C:\\raw\\path"},{"unicode","雪 😀"},{"parenthesized","parenthesized"}}) {
        selection:=operator_store_input(&g,item[0]); testing.expectf(t,selection!=nil,"%s stores a projected value",item[0]); if selection==nil { continue }
        testing.expect(t,selection.kind==.OrElse,"The selection operation remains separate from its fallback value")
        literal:^e.Node
        for socket in selection.inputs { if socket.name=="fallback" { link:=e.incoming(&g,selection.id,socket.id); if link!=nil { literal=e.node_by_id(&g,link.from_node) } } }
        testing.expectf(t,literal!=nil,"%s has a linked fallback value",item[0]); if literal==nil { continue }
        testing.expectf(t,e.string_node(literal) && literal.name=="String" && literal.value==item[1],"%s uses a String with its decoded value",item[0])
        testing.expect(t,len(literal.inputs)==0 && len(literal.outputs)==1 && literal.outputs[0].kind==.Value && literal.outputs[0].type_name=="string","String has one typed output and no execution or input sockets")
    }
    direct:=operator_store_input(&g,"direct"); testing.expect(t,direct!=nil)
    if direct!=nil { testing.expect(t,e.string_node(direct) && direct.name=="String" && direct.value=="direct text","Ordinary source strings use the same standardized node") }
    lazy:=operator_store_input(&g,"lazy"); testing.expect(t,lazy!=nil)
    if lazy!=nil {
        testing.expect(t,lazy.kind==.OrElse && lazy.body_scope!=0 && dataflow_node(&g,.Call,"fallback_side_effect",lazy.body_scope)!=nil)
        testing.expect(t,dataflow_node(&g,.Call,"fallback_side_effect",g.root_scope)==nil,"The fallback only runs on failure")
    }
    testing.expect(t,g.read_only,"Source string fields remain read-only")
    after,_:=os.read_entire_file(source,context.allocator); testing.expect(t,string(before)==string(after),"Reading strings preserves the source file")
}

@test
string_raw_values_compile_as_data_including_empty_quotes_and_unicode :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=test_root(t,"string-values"); p:=e.new_project(); gid:=e.create_graph(&p,"main",".","main"); g:=e.graph_by_id(&p,gid)
    values:=[]string{"","C:\\worker\\\"quoted\"","雪 😀\nnext line","\"); panic(\"a string remains data\"); //"}
    expected:[dynamic]string; previous:=e.scope_by_id(g,g.root_scope).entry
    for value in values {
        literal:=e.create_node(&p,g,.Literal,g.root_scope,{},"string"); testing.expect(t,e.record_string_value(g,literal,value)=="")
        call:=e.create_call(&p,g,g.root_scope,{},0,"report",[]e.Parameter{{name="value",type_name="string"}},nil)
        testing.expect(t,e.connect_value(&p,g,literal,0,call,0)==""); testing.expect(t,e.connect_exec(&p,g,previous,call)==""); previous=call
        append(&expected,fmt.aprintf("%q",value))
    }
    helper:=e.cat("package main\nimport \"core:fmt\"\nexpected := []string{",strings.join(expected[:],","),"}\nseen: int\nreport :: proc(value:string) { if value != expected[seen] { panic(\"String value changed\") }; seen += 1; fmt.println(\"string-value-ok\") }\n")
    testing.expect(t,os.write_entire_file(e.join_path(root,"helpers.odin"),helper)==nil)
    files,d:=e.generate(&p,root); testing.expect(t,len(d)==0); testing.expect(t,e.write_generated(root,&p,files[:])=="")
    job:=e.start_job(.Build,root,p.config,run_after_build=true); defer e.destroy_job(job); wait_job(t,job)
    testing.expectf(t,job.exit_code==0,"%s",strings.to_string(job.output)); testing.expect(t,strings.count(strings.to_string(job.output),"string-value-ok")==len(values),"Every raw String value compiles and reaches the consumer unchanged")
}

@test
string_value_edits_roundtrip_with_history_and_protect_source_nodes :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=test_root(t,"string-history"); p:=e.new_project(); gid:=e.create_graph(&p,"main",".","main"); g:=e.graph_by_id(&p,gid)
    id:=e.create_node(&p,g,.Literal,g.root_scope,{},"string"); n:=e.node_by_id(g,id)
    testing.expect(t,e.string_node(n) && n.value=="" && n.name=="String","New String nodes start with an empty raw value and standardized title")
    socket:=n.outputs[0].id; history:e.History; e.checkpoint(&history,&p); raw:="quoted \"text\" \\ 雪\nline"
    testing.expect(t,e.record_string_value(g,id,raw)==""); testing.expect(t,n.value==raw && n.outputs[0].id==socket,"Editing raw text preserves output socket identity")
    testing.expect(t,e.save_project(root,&p)==""); loaded,error:=e.load_project(root); testing.expect(t,error=="")
    testing.expect(t,e.node_by_id(e.graph_by_id(&loaded,gid),id).value==raw,"Save/reopen preserves raw string bytes")
    testing.expect(t,e.undo(&history,&p)); g=e.graph_by_id(&p,gid); testing.expect(t,e.node_by_id(g,id).value=="","Undo restores the empty string")
    testing.expect(t,e.redo(&history,&p)); g=e.graph_by_id(&p,gid); testing.expect(t,e.node_by_id(g,id).value==raw,"Redo restores the complete raw value")
    g.read_only=true; testing.expect(t,e.record_string_value(g,id,"changed")!="" && e.node_by_id(g,id).value==raw,"Read-only source values cannot be overwritten")
    g.read_only=false; numeric:=e.create_node(&p,g,.Literal,g.root_scope,{},"i32"); testing.expect(t,e.record_string_value(g,numeric,"wrong")!="" && e.node_by_id(g,numeric).value=="0","String editing does not mutate other literal types")
}
