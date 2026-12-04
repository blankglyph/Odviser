package acceptance

import "core:mem"
import "core:os"
import "core:strings"
import "core:testing"
import e "../src/engine"

@test
character_literal_escapes_match_the_compiler_and_reject_invalid_code_points :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    Case :: struct { source:string, value:rune }
    literal :: proc(value:rune, source:=#caller_expression(value)) -> Case { return {source,value} }
    cases:=[]Case{
        literal('A'), literal('\a'), literal('\b'), literal('\e'), literal('\f'),
        literal('\n'), literal('\r'), literal('\t'), literal('\v'),
        literal('\\'), literal('\"'), literal('\''), literal('"'),
        literal('\000'), literal('\101'), literal('\377'), literal('\x41'), literal('\xFF'),
        literal('\u96ea'), literal('\U0001F600'), literal('😀'), literal('\uFFFD'),
    }
    for item in cases {
        point,error:=e.character_literal_value(item.source)
        testing.expectf(t,error=="" && point==item.value,"%s decodes to U+%04x: %s",item.source,u32(item.value),error)
        expression,err:=e.input_default_expression("rune",item.source); testing.expect(t,err=="" && expression==item.source)
    }
    for source in ([]string{"''","'ab'","'😀a'","'\\q'","'\\uD800'","'\\U00110000'","'\\400'","'\\xG0'","'\\12'","'a'; panic(\"bad\")","'a\n'","'unterminated"}) {
        _,err:=e.character_literal_value(source); testing.expectf(t,err!="","Reject invalid character literal %s",source)
    }
}

@test
literal_spelling_drafts_preserve_history_wires_and_save_reopen :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    p:=e.new_project(); gid:=e.create_graph(&p,"main",".","main"); g:=e.graph_by_id(&p,gid)
    id:=e.create_node(&p,g,.Literal,g.root_scope,{},"string"); socket:=e.node_by_id(g,id).outputs[0].id
    length:=operator_test_node(&p,g,"string","length"); testing.expect(t,e.connect_value(&p,g,id,0,length,0)=="")
    testing.expect(t,e.record_string_value(g,id,"old text")=="")
    history:e.History; e.checkpoint(&history,&p)
    testing.expect(t,e.record_string_literal_mode(g,id,true)=="")
    raw:=e.cat("`","C:\\Windows\\notepad.exe","`")
    testing.expect(t,e.record_literal_text(g,id,raw)=="" && e.node_by_id(g,id).value=="C:\\Windows\\notepad.exe")
    expression,err:=e.literal_node_expression(e.node_by_id(g,id)); testing.expect(t,err=="" && expression==raw)
    testing.expect(t,e.node_by_id(g,id).outputs[0].id==socket && len(g.links)==1)
    testing.expect(t,e.undo(&history,&p)); g=e.graph_by_id(&p,gid); testing.expect(t,!e.node_by_id(g,id).literal_source_mode && e.node_by_id(g,id).value=="old text")
    testing.expect(t,e.redo(&history,&p)); g=e.graph_by_id(&p,gid); testing.expect(t,e.node_by_id(g,id).literal_source==raw)
    bad:=`"\uD800"`; testing.expect(t,e.record_literal_text(g,id,bad)!="")
    root:=test_root(t,"literal-drafts"); testing.expect(t,e.save_project(root,&p)=="")
    loaded,load_err:=e.load_project(root); testing.expect(t,load_err==""); g=e.graph_by_id(&loaded,gid)
    testing.expect(t,e.node_by_id(g,id).literal_source==bad && e.node_by_id(g,id).outputs[0].id==socket && len(g.links)==1)
    _,diagnostics:=e.generate(&loaded,root); testing.expect(t,len(diagnostics)>0,"A persisted invalid spelling cannot fall back to an older decoded value")
    testing.expect(t,e.record_literal_text(g,id,`"line\nnext"`)=="")
    testing.expect(t,e.record_string_literal_mode(g,id,false)=="" && e.node_by_id(g,id).value=="line\nnext")
    testing.expect(t,e.record_string_literal_mode(g,id,true)=="" && e.record_string_value(g,id,"new text")=="")
    expression,err=e.literal_node_expression(e.node_by_id(g,id)); testing.expect(t,err=="" && expression==`"new text"`,"Plain-value edits also update an active source spelling")
    character:=e.create_node(&loaded,g,.Literal,g.root_scope,{},"rune")
    testing.expect(t,e.record_literal_text(g,character,"'ab'")!=""); _,diagnostics=e.generate(&loaded,root); testing.expect(t,len(diagnostics)>0,"Disconnected invalid Character drafts also block generation")
    testing.expect(t,e.record_literal_text(g,character,"42")!=""); _,diagnostics=e.generate(&loaded,root); testing.expect(t,len(diagnostics)>0,"A Character draft cannot fall back to legacy numeric-rune generation")
    legacy:=e.node_by_id(g,character); legacy.literal_source_mode=false; legacy.value="0"; _,diagnostics=e.generate(&loaded,root); testing.expect(t,len(diagnostics)==0,"Older generic numeric rune literals remain supported")
    testing.expect(t,e.record_literal_text(g,character,`'\n'`)==""); _,diagnostics=e.generate(&loaded,root); testing.expect(t,len(diagnostics)==0)
    g.read_only=true; before:=e.node_by_id(g,id).literal_source
    testing.expect(t,e.record_literal_text(g,id,`"changed"`)!="" && e.record_string_literal_mode(g,id,false)!="" && e.node_by_id(g,id).literal_source==before)
}

@test
literals_demo_generates_compiles_runs_and_survives_save_reopen :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=test_root(t,"literals-demo"); p:=e.new_project(); err:=e.create_literals_demo_files(root,&p)
    testing.expectf(t,err=="","%s",err); if err!="" { return }
    files,diagnostics:=e.generate(&p,root); testing.expect(t,len(files)==1 && len(diagnostics)==0); if len(files)!=1 { return }
    source:=files[0].content
    for spelling in ([]string{`"C:\\Windows\\notepad.exe"`,e.cat("`","C:\\Windows\\notepad.exe","`"),e.LITERALS_DEMO_ESCAPES,`'\xFF'`,`'\U0001F600'`,"len(text)",`len("Foo")`,`len("")`}) {
        testing.expectf(t,strings.contains(source,spelling),"Generated source preserves literal/length expression %s",spelling)
    }
    loaded,load_err:=e.load_project(root); testing.expectf(t,load_err=="","%s",load_err); if load_err!="" { return }
    regenerated,reopened_diagnostics:=e.generate(&loaded,root)
    testing.expect(t,len(regenerated)==1 && len(reopened_diagnostics)==0)
    if len(regenerated)==1 { testing.expect(t,source==regenerated[0].content && len(files[0].mappings)==len(regenerated[0].mappings)) }
    // Use the exact emitted expression in a constant declaration and array
    // length: the compiler rejects it if generation has lost constness.
    emitted:=`len("Foo")`; offset:=strings.index(source,emitted)
    testing.expect(t,offset>=0)
    if offset>=0 {
        expression:=source[offset:offset+len(emitted)]
        checks:=e.cat("package main\nGENERATED_LITERAL_LENGTH :: ",expression,"\n#assert(GENERATED_LITERAL_LENGTH == 3)\nconstant_length_witness: [GENERATED_LITERAL_LENGTH]u8\n")
        testing.expect(t,os.write_entire_file(e.join_path(root,"constant_checks.odin"),checks)==nil)
    }
    job:=e.start_job(.Build,root,loaded.config,run_after_build=true); defer e.destroy_job(job); wait_job(t,job)
    output:=strings.to_string(job.output)
    testing.expectf(t,job.exit_code==0 && strings.contains(output,"paths: quoted=raw, bytes=22\nescapes: 23 exact bytes, 5 character checks passed\nlengths: unicode=14, ascii=3, empty=0\nall string and character literal checks passed"),"Generated source must compile and assert every expected value: %s",output)
    before,_:=os.read_entire_file(e.project_path(root),context.allocator)
    testing.expect(t,e.create_literals_demo_files(root,&p)!="")
    after,_:=os.read_entire_file(e.project_path(root),context.allocator); testing.expect(t,string(before)==string(after),"Demo creation leaves an existing project intact")
}

@test
literals_generated_source_projects_character_values_and_pure_typed_lengths :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=test_root(t,"literals-projection"); p:=e.new_project(); err:=e.create_literals_demo_files(root,&p)
    testing.expectf(t,err=="","%s",err); if err!="" { return }
    catalog:=e.build_catalog(root,&p.config)
    for name in ([]string{"inspect_paths","inspect_escapes","measure_text","main"}) {
        entry:=dataflow_fixture_entry(&catalog,name); testing.expect(t,entry!=nil); if entry==nil { continue }
        g:=e.body_projection(entry,&catalog); lengths,characters:=0,0
        for &n in g.nodes {
            if n.kind==.Operator && n.operation=="length" {
                lengths+=1; testing.expectf(t,e.operator_validation_error(&n)=="","%s",e.operator_validation_error(&n))
                testing.expect(t,len(n.inputs)==1 && n.inputs[0].type_name=="string" && n.outputs[0].type_name=="int")
                for socket in n.inputs { testing.expect(t,socket.kind!=.Execution,"len stays a pure value expression") }
            }
            if e.character_node(&n) { characters+=1; _,error:=e.character_literal_value(n.value); testing.expect(t,error=="" && n.name=="Character") }
            if n.kind==.Call { testing.expect(t,n.callee!="len","Known string len never becomes an execution statement") }
        }
        if name=="inspect_paths" { testing.expect(t,lengths==2) }
        if name=="inspect_escapes" {
            testing.expect(t,characters==5)
            for &n in g.nodes { if e.string_node(&n) { decoded,_:=e.string_literal_value(e.LITERALS_DEMO_ESCAPES); testing.expect(t,n.value==decoded && len(n.value)==23) } }
        }
        if name=="measure_text" {
            testing.expect(t,lengths==1); root_entry:=e.scope_by_id(&g,g.root_scope).entry; direct:=false
            for n in g.nodes { if n.kind==.Operator && n.operation=="length" { link:=e.incoming(&g,n.id,n.inputs[0].id); direct=link!=nil && link.from_node==root_entry } }
            testing.expect(t,direct,"The nearby string parameter connects directly from Inputs")
        }
        if name=="main" { testing.expect(t,lengths==2 && characters==1) }
    }
}

@test
source_length_projection_preserves_user_defined_len_calls :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=test_root(t,"shadowed-len")
    source:="package shadowed\nlen :: proc(value:string)->int { return 99 }\nuse_len :: proc(value:string)->int { return len(value) }\n"
    testing.expect(t,os.write_entire_file(e.join_path(root,"main.odin"),source)==nil)
    catalog:=e.build_catalog(root,&e.Config{}); entry:=dataflow_fixture_entry(&catalog,"use_len"); testing.expect(t,entry!=nil); if entry==nil { return }
    g:=e.body_projection(entry,&catalog); call:=false
    for n in g.nodes { testing.expect(t,n.kind!=.Operator || n.operation!="length"); if n.kind==.Call && n.name=="len" { call=true } }
    testing.expect(t,call,"A user-defined procedure named len retains its call and execution interface")
}

@test
literal_byte_values_defaults_and_invalid_drafts_roundtrip_without_invalid_json :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    p:=e.new_project(); gid:=e.create_graph(&p,"main",".","main"); g:=e.graph_by_id(&p,gid)
    literal:=e.create_node(&p,g,.Literal,g.root_scope,{},"string"); bytes:=[]u8{255,0,128,65}; value:=string(bytes)
    testing.expect(t,e.record_string_value(g,literal,value)=="")
    call:=e.create_call(&p,g,g.root_scope,{},0,"verify_bytes",[]e.Parameter{{name="wired",type_name="string"},{name="defaulted",type_name="string"}},nil)
    testing.expect(t,e.connect_value(&p,g,literal,0,call,0)=="" && e.connect_exec(&p,g,e.scope_by_id(g,g.root_scope).entry,call)=="")
    input:=e.node_by_id(g,call).inputs[2].id
    testing.expect(t,e.set_input_default(g,call,input,value)=="")
    op:=operator_test_node(&p,g,"string","equal"); operator_test_default(t,g,op,1,value)
    testing.expect(t,e.configure_operator(&p,g,op,"string","length")=="")
    history:e.History; e.checkpoint(&history,&p)
    testing.expect(t,e.record_string_literal_mode(g,literal,true)=="")
    testing.expect(t,e.record_literal_text(g,literal,"\"\\q\"")!="")
    testing.expect(t,e.undo(&history,&p)); g=e.graph_by_id(&p,gid)
    testing.expect(t,e.node_by_id(g,literal).value==value && !e.node_by_id(g,literal).literal_source_mode,"Undo restores the complete byte string")
    testing.expect(t,e.redo(&history,&p)); g=e.graph_by_id(&p,gid)
    root:=test_root(t,"literal-byte-storage"); testing.expect(t,e.save_project(root,&p)=="")
    loaded,err:=e.load_project(root); testing.expectf(t,err=="","%s",err); if err!="" { return }; g=e.graph_by_id(&loaded,gid)
    testing.expect(t,e.node_by_id(g,literal).value==value && e.node_by_id(g,literal).literal_source=="\"\\q\"","Invalid spelling and the previous valid decoded bytes both survive")
    testing.expect(t,e.socket_by_id(e.node_by_id(g,call),input,false).default_value==value)
    testing.expect(t,len(e.node_by_id(g,op).archived_operator_inputs)==1 && e.node_by_id(g,op).archived_operator_inputs[0].default_value==value,"Hidden operator defaults also retain arbitrary bytes")
    _,diagnostics:=e.generate(&loaded,root); testing.expect(t,len(diagnostics)>0)
    testing.expect(t,e.record_literal_text(g,literal,"\"\\xff\\000\\x80A\"")=="")
    copies:=e.duplicate_nodes(&loaded,g,[]e.Id{literal}); testing.expect(t,len(copies)==1 && e.node_by_id(g,copies[0]).value==value)
    helper:="package main\nimport \"core:fmt\"\nverify_bytes :: proc(wired,defaulted:string) { for text in ([]string{wired,defaulted}) { assert(len(text)==4 && text[0]==255 && text[1]==0 && text[2]==128 && text[3]==65) }; fmt.println(\"literal-byte-storage-ok\") }\n"
    store_test_run(t,&loaded,root,helper,"literal-byte-storage-ok")
}

@test
literals_demo_layout_runs_with_the_default_heap_allocator :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=test_root(t,"literals-heap-layout")
    helper:="package main\nimport \"core:fmt\"\nimport e \"odviser:engine\"\nmain :: proc() { p:=e.literals_demo_project(); assert(len(p.graphs)==4); fmt.println(\"literal-heap-layout-ok\") }\n"
    testing.expect(t,os.write_entire_file(e.join_path(root,"main.odin"),helper)==nil)
    config:=e.new_project().config
    append(&config.collections,e.Collection{"odviser",e.absolute_path("src")})
    job:=e.start_job(.Build,root,config,run_after_build=true); defer e.destroy_job(job); wait_job(t,job)
    testing.expectf(t,job.exit_code==0 && strings.contains(strings.to_string(job.output),"literal-heap-layout-ok"),"Layout must free temporary slices with their own allocator in CLI/default-heap contexts: %s",strings.to_string(job.output))
}
