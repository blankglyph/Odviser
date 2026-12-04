package acceptance

import "core:testing"
import "core:mem"
import "core:fmt"
import "core:strings"
import "core:os"
import e "../src/engine"

operator_has_choice :: proc(type_a,type_b,key:string) -> bool {
    for choice in e.operator_choices(type_a,type_b) { if choice.key==key { return true } }; return false
}

operator_test_node :: proc(p:^e.Project,g:^e.Graph,type_name,operation:string) -> e.Id {
    id:=e.create_node(p,g,.Operator,g.root_scope,{0,0},type_name)
    _=e.configure_operator(p,g,id,type_name,operation)
    return id
}

operator_test_default :: proc(t:^testing.T,g:^e.Graph,id:e.Id,index:int,value:string) {
    n:=e.node_by_id(g,id); testing.expect(t,n!=nil && index<len(n.inputs),"Operator input exists")
    if n==nil || index>=len(n.inputs) { return }
    testing.expectf(t,e.set_input_default(g,id,n.inputs[index].id,value)=="","%s default is valid for %s",value,n.inputs[index].type_name)
}

@test
operator_catalog_respects_operand_types :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    testing.expect(t,operator_has_choice("i32","i32","add") && operator_has_choice("i32","i32","remainder"),"Integer nodes offer integer arithmetic")
    testing.expect(t,!operator_has_choice("i32","i32","sqrt") && !operator_has_choice("i32","i32","sin"),"Float-only functions cannot be chosen for integer operands")
    testing.expect(t,operator_has_choice("f64","f64","sqrt") && operator_has_choice("f64","f64","sin"),"Floating point nodes offer mathematical functions")
    testing.expect(t,operator_has_choice("bool","bool","and") && !operator_has_choice("bool","bool","add"),"Boolean nodes offer logic instead of arithmetic")
    testing.expect(t,operator_has_choice("string","string","equal") && !operator_has_choice("string","string","divide"),"String nodes offer only valid string operations")
    testing.expect(t,!operator_has_choice("i32","f32","add") && operator_has_choice("i32","f32","negate"),"Incompatible pairs require a cast for binary operations while unary operations remain valid")
    testing.expect(t,len(e.operator_choices("[]string","[]string"))==0,"Unsupported types do not acquire numeric operators")
}

@test
operator_reconfiguration_preserves_compatible_sockets_and_defaults :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    p:=e.new_project(); gid:=e.create_graph(&p,"main",".","main"); g:=e.graph_by_id(&p,gid)
    id:=operator_test_node(&p,g,"i32","add"); source:=lit(&p,g,g.root_scope,"7")
    operator_test_default(t,g,id,0,"35"); operator_test_default(t,g,id,1,"2")
    n:=e.node_by_id(g,id); first,second,out:=n.inputs[0].id,n.inputs[1].id,n.outputs[0].id
    testing.expect(t,e.connect_value(&p,g,source,0,id,0)=="")
    testing.expect(t,e.connect_value(&p,g,source,0,id,1)=="")
    testing.expect(t,e.configure_operator(&p,g,id,"i32","multiply")=="")
    n=e.node_by_id(g,id)
    testing.expect(t,n.inputs[0].id==first && n.inputs[1].id==second && n.outputs[0].id==out,"Compatible operation changes keep socket identity")
    testing.expect(t,n.inputs[0].has_default && n.inputs[0].default_value=="35" && n.inputs[1].default_value=="2","An operation change retains user-entered values")
    testing.expect(t,e.incoming(g,id,first)!=nil && !g.links[0].broken,"An operation change retains compatible wires")
    testing.expect(t,e.configure_operator(&p,g,id,"i32","negate")=="")
    n=e.node_by_id(g,id); testing.expect(t,len(n.inputs)==1 && n.inputs[0].id==first,"Unary operations expose one operand and preserve its wire")
    testing.expect(t,len(g.links)==1,"A unary operation has no active wire to an unavailable B socket")
    testing.expect(t,e.configure_operator(&p,g,id,"i32","add")=="")
    n=e.node_by_id(g,id); testing.expect(t,n.inputs[1].id==second && n.inputs[1].default_value=="2" && e.incoming(g,id,second)!=nil,"Returning to a binary operation restores B identity, wire, and stored value")
    testing.expect(t,e.configure_operator(&p,g,id,"i32","clamp")=="")
    n=e.node_by_id(g,id); testing.expect(t,len(n.inputs)==3 && n.inputs[0].id==first,"Clamp exposes a value and two bounds")
    testing.expect(t,e.configure_operator(&p,g,id,"i32","less")=="")
    n=e.node_by_id(g,id); testing.expect(t,len(n.inputs)==2 && n.outputs[0].type_name=="bool","Comparisons expose a Boolean result")
    testing.expect(t,e.configure_operator(&p,g,id,"f64","add")=="")
    testing.expect(t,g.links[0].broken,"Changing operand type leaves incompatible wires visibly broken")
    testing.expect(t,e.configure_operator(&p,g,id,"i32","add")=="")
    testing.expect(t,e.incoming(g,id,first)!=nil && !g.links[0].broken,"Changing back to a compatible type repairs its preserved wire")
    testing.expect(t,e.configure_operator(&p,g,id,"i32","negate","u32")=="")
    n=e.node_by_id(g,id); testing.expect(t,e.operator_input_type(n,1)=="u32","A hidden B input retains a separately chosen unsigned type")
    testing.expect(t,e.configure_operator(&p,g,id,"i32","shift_left","u32")=="")
    n=e.node_by_id(g,id); testing.expect(t,n.inputs[1].id==second && n.inputs[1].type_name=="u32" && n.inputs[1].default_value=="2","Restoring B uses its preserved identity, value, and chosen type")
}

@test
input_defaults_accept_only_typed_literal_values :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    valid:=[][2]string{{"i8","-128"},{"u8","255"},{"i32","42"},{"u64","18446744073709551615"},{"i64","-9223372036854775808"},{"f64","3.25"},{"f32","1e-3"},{"bool","true"},{"bool","false"},{"string","hello \"world\""},{"[]string","[]string{\"worker\", \"fallback\"}"},{"Pair","Pair{x=9}"},{"Mode","Mode.Active"},{"^Pair","nil"}}
    for pair in valid { expression,err:=e.input_default_expression(pair[0],pair[1]); testing.expectf(t,err=="" && expression!="","%s accepts %s: %s",pair[0],pair[1],err) }
    invalid:=[][2]string{{"i8","128"},{"i8","-129"},{"u8","256"},{"u8","-1"},{"u64","18446744073709551616"},{"i64","9223372036854775808"},{"i32","_1"},{"i32","1_"},{"i32","1.5"},{"i32","os.exit(0)"},{"f64","fmt.println(42)"},{"bool","1"},{"[]string","anything"},{"[]string","[]string{os.get_env(\"PATH\")}"},{"Pair","Pair{x=9}; os.exit(0)"}}
    for pair in invalid { _,err:=e.input_default_expression(pair[0],pair[1]); testing.expectf(t,err!="","%s rejects %s",pair[0],pair[1]) }
    p:=e.new_project(); gid:=e.create_graph(&p,"main",".","main"); g:=e.graph_by_id(&p,gid); id:=operator_test_node(&p,g,"i32","add")
    operator_test_default(t,g,id,0,"21"); socket:=e.node_by_id(g,id).inputs[0].id
    testing.expect(t,e.set_input_default(g,id,socket,"bad value")!="","Invalid edits are rejected")
    testing.expect(t,e.node_by_id(g,id).inputs[0].default_value=="21","A failed edit leaves the previous valid default intact")
    g.read_only=true; testing.expect(t,e.set_input_default(g,id,socket,"22")!="","Source projections cannot be edited through default fields")
    testing.expect(t,e.configure_operator(&p,g,id,"i32","subtract")!="","Source operator configuration stays read-only")
}

@test
operator_defaults_roundtrip_and_undo_redo :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=test_root(t,"operator-storage"); p:=e.new_project(); gid:=e.create_graph(&p,"main",".","main"); g:=e.graph_by_id(&p,gid); id:=operator_test_node(&p,g,"i32","add")
    operator_test_default(t,g,id,0,"20"); operator_test_default(t,g,id,1,"22"); socket:=e.node_by_id(g,id).inputs[0].id
    history:e.History; e.checkpoint(&history,&p); testing.expect(t,e.configure_operator(&p,g,id,"i32","multiply")==""); testing.expect(t,e.set_input_default(g,id,socket,"7")=="")
    testing.expect(t,e.undo(&history,&p)); g=e.graph_by_id(&p,gid); n:=e.node_by_id(g,id)
    testing.expect(t,n.operation=="add" && n.inputs[0].id==socket && n.inputs[0].default_value=="20","Undo restores operation and operand values together")
    testing.expect(t,e.redo(&history,&p)); g=e.graph_by_id(&p,gid); n=e.node_by_id(g,id)
    testing.expect(t,n.operation=="multiply" && n.inputs[0].default_value=="7","Redo restores the edited operation and operand value")
    second:=n.inputs[1].id; testing.expect(t,e.configure_operator(&p,g,id,"i32","clamp")=="")
    third:=e.node_by_id(g,id).inputs[2].id; operator_test_default(t,g,id,2,"44")
    source:=lit(&p,g,g.root_scope,"42"); testing.expect(t,e.connect_value(&p,g,source,0,id,1)==""); parked_link:=e.incoming(g,id,second).id
    testing.expect(t,e.configure_operator(&p,g,id,"i32","negate")=="")
    p.next_id=0 // Loading repairs stale IDs, including parked socket/wire identities.
    testing.expect(t,e.save_project(root,&p)==""); loaded,err:=e.load_project(root); testing.expect(t,err==""); restored:=e.graph_by_id(&loaded,gid); n=e.node_by_id(restored,id)
    testing.expect(t,n!=nil && n.kind==.Operator && n.operation=="negate" && n.inputs[0].id==socket && n.inputs[0].has_default && n.inputs[0].default_value=="7","JSON preserves operator configuration and socket defaults")
    fresh:=lit(&loaded,restored,restored.root_scope,"3")
    testing.expect(t,fresh>parked_link && fresh>third,"New identities after loading exceed inactive socket and wire IDs")
    copied:=e.duplicate_nodes(&loaded,restored,[]e.Id{id}); testing.expect(t,len(copied)==1,"Unary operator can be duplicated with hidden inputs")
    testing.expect(t,e.configure_operator(&loaded,restored,id,"i32","multiply")==""); n=e.node_by_id(restored,id)
    testing.expect(t,n.inputs[1].id==second && n.inputs[1].default_value=="22" && e.incoming(restored,id,second)!=nil && e.incoming(restored,id,second).id==parked_link,"A saved unary node retains B and its wire for later binary reuse")
    if len(copied)==1 {
        testing.expect(t,e.configure_operator(&loaded,restored,copied[0],"i32","multiply")==""); duplicate:=e.node_by_id(restored,copied[0])
        testing.expect(t,duplicate.inputs[0].id!=socket && duplicate.inputs[1].id!=second && duplicate.inputs[0].default_value=="7" && duplicate.inputs[1].default_value=="22","Duplicating gives hidden sockets fresh identities while retaining their user-entered values")
    }
    testing.expect(t,e.configure_operator(&loaded,restored,id,"i32","clamp")==""); n=e.node_by_id(restored,id)
    testing.expect(t,n.inputs[2].id==third && n.inputs[2].default_value=="44","A saved unary node also retains its third operand without ID collisions")
}

@test
invalid_input_drafts_persist_and_block_generation :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=test_root(t,"operator-invalid-draft"); p:=e.new_project(); gid:=e.create_graph(&p,"main",".","main"); g:=e.graph_by_id(&p,gid); id:=operator_test_node(&p,g,"i32","add"); socket:=e.node_by_id(g,id).inputs[0].id
    testing.expect(t,e.record_input_default(g,id,socket,"uncompleted value")!="","An unfinished edit reports a typed validation error")
    testing.expect(t,e.node_by_id(g,id).inputs[0].has_default && e.node_by_id(g,id).inputs[0].default_value=="uncompleted value","The visible invalid draft remains the actual stored input")
    _,d:=e.generate(&p,root); testing.expect(t,len(d)>0,"Invalid unused input drafts cannot silently generate from an older value")
    testing.expect(t,e.save_project(root,&p)==""); loaded,err:=e.load_project(root); testing.expect(t,err==""); g=e.graph_by_id(&loaded,gid)
    testing.expect(t,e.node_by_id(g,id).inputs[0].default_value=="uncompleted value","Saving and reopening retains an unfinished draft")
    _,d=e.generate(&loaded,root); testing.expect(t,len(d)>0,"Reopened unfinished inputs still block generation")
    testing.expect(t,e.set_input_default(g,id,socket,"42")==""); _,d=e.generate(&loaded,root); testing.expect(t,len(d)==0,"Correcting the draft restores valid generation")
}

@test
legacy_arithmetic_graph_loads_without_new_socket_fields :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    // This graph predates standardized operators and socket defaults.
    legacy:=`{"version":2,"next_id":50,"graphs":[{"id":1,"name":"main","package_dir":".","package_name":"main","root_scope":2,"zoom":1,"scopes":[{"id":2,"name":"Inputs","entry":3}],"nodes":[{"id":3,"scope":2,"kind":"Entry","name":"Inputs","outputs":[{"id":4,"name":"then","kind":"Execution"}]},{"id":5,"scope":2,"kind":"Add","name":"Add","type_name":"i32","inputs":[{"id":6,"name":"a","type_name":"i32","kind":"Value"},{"id":7,"name":"b","type_name":"i32","kind":"Value"}],"outputs":[{"id":8,"name":"value","type_name":"i32","kind":"Value"}]}]}]}`
    p:e.Project; testing.expect(t,e.restore(transmute([]u8)legacy,&p),"Old saved graphs still deserialize")
    old_version,_:=strings.replace(legacy,`"version":2`,`"version":1`,1); rejected:e.Project
    testing.expect(t,!e.restore(transmute([]u8)old_version,&rejected),"Unsupported project versions are refused rather than misread")
    g:=e.graph_by_id(&p,1); testing.expect(t,g!=nil); if g==nil { return }; n:=e.node_by_id(g,5)
    testing.expect(t,n!=nil && n.kind==.Add && !n.inputs[0].has_default && n.inputs[0].id==6,"Absent defaults preserve the legacy disconnected-input behavior")
    testing.expect(t,e.configure_operator(&p,g,5,"i32","add")==""); n=e.node_by_id(g,5)
    testing.expect(t,n.kind==.Operator && n.inputs[0].id==6 && n.inputs[1].id==7 && n.outputs[0].id==8,"Legacy math nodes can be standardized without losing compatible sockets")
}

@test
every_advertised_operator_choice_compiles_with_its_socket_types :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=test_root(t,"operator-catalog-check"); p:=e.new_project(); _=e.create_graph(&p,"main",".","main")
    pairs:=[][2]string{{"i32","i32"},{"u32","u32"},{"f32","f32"},{"f64","f64"},{"bool","bool"},{"string","string"},{"i32","u32"}}
    names:=[]string{"a","b","c"}
    for pair in pairs { for choice in e.operator_choices(pair[0],pair[1]) {
        gid:=e.create_graph(&p,fmt.aprintf("operator_%s_%s_%s",pair[0],pair[1],choice.key),".","main"); g:=e.graph_by_id(&p,gid)
        for index in 0..<choice.arity { type_name:=pair[0]; if index==1 { type_name=pair[1] }; append(&g.params,e.Parameter{name=names[index],type_name=type_name}) }
        node:=e.create_node(&p,g,.Operator,g.root_scope,{0,0},pair[0]); testing.expectf(t,e.configure_operator(&p,g,node,pair[0],choice.key,pair[1])=="","Advertised %s choice configures for %s/%s",choice.key,pair[0],pair[1])
        n:=e.node_by_id(g,node); append(&g.results,e.Parameter{name="value",type_name=n.outputs[0].type_name}); e.sync_signature(&p,gid)
        entry:=e.scope_by_id(g,g.root_scope).entry
        for index in 0..<choice.arity { testing.expect(t,e.connect_value(&p,g,entry,index,node,index)=="") }
        ret:=e.create_node(&p,g,.Return,g.root_scope,{0,0}); testing.expect(t,e.connect_value(&p,g,node,0,ret,0)==""); testing.expect(t,e.connect_exec(&p,g,entry,ret)=="")
    } }
    files,d:=e.generate(&p,root); for diagnostic in d { testing.expectf(t,false,"%s",diagnostic.message) }; testing.expect(t,e.write_generated(root,&p,files[:])=="")
    job:=e.start_job(.Check,root,p.config); defer e.destroy_job(job); wait_job(t,job)
    testing.expectf(t,job.exit_code==0,"All dropdown choices compile against their advertised socket types:\n%s",strings.to_string(job.output))
}

@test
operator_defaults_generate_compile_run_and_link_override :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=test_root(t,"operator-run"); p:=e.new_project(); gid:=e.create_graph(&p,"main",".","main"); g:=e.graph_by_id(&p,gid)
    append(&p.types,e.Type_Declaration{id=e.new_id(&p),name="Pair",package_dir=".",package_name="main"},e.Type_Declaration{id=e.new_id(&p),name="Mode",kind=.Enum,package_dir=".",package_name="main"})
    append(&p.types[0].fields,e.Parameter{name="x",type_name="i32"}); append(&p.types[1].values,"Active","Idle")
    integer:=operator_test_node(&p,g,"i32","add"); operator_test_default(t,g,integer,0,"35"); operator_test_default(t,g,integer,1,"7")
    square:=operator_test_node(&p,g,"f64","sqrt"); operator_test_default(t,g,square,0,"9")
    sine:=operator_test_node(&p,g,"f64","sin"); operator_test_default(t,g,sine,0,"0")
    bounded:=operator_test_node(&p,g,"f64","clamp"); operator_test_default(t,g,bounded,0,"8"); operator_test_default(t,g,bounded,1,"1"); operator_test_default(t,g,bounded,2,"5")
    least:=operator_test_node(&p,g,"f64","min"); operator_test_default(t,g,least,0,"2"); operator_test_default(t,g,least,1,"7")
    greatest:=operator_test_node(&p,g,"f64","max"); operator_test_default(t,g,greatest,0,"2"); operator_test_default(t,g,greatest,1,"7")
    logical:=operator_test_node(&p,g,"bool","or"); operator_test_default(t,g,logical,0,"false"); operator_test_default(t,g,logical,1,"true")
    params:=[]e.Parameter{{name="integer",type_name="i32"},{name="square",type_name="f64"},{name="sine",type_name="f64"},{name="bounded",type_name="f64"},{name="least",type_name="f64"},{name="greatest",type_name="f64"},{name="logical",type_name="bool"},{name="words",type_name="string"},{name="candidates",type_name="[]string"},{name="pair",type_name="Pair"},{name="mode",type_name="Mode"}}
    printer:=e.create_call(&p,g,g.root_scope,{0,0},0,"report",params,nil); sources:=[]e.Id{integer,square,sine,bounded,least,greatest,logical}
    for source,index in sources { testing.expect(t,e.connect_value(&p,g,source,0,printer,index)=="") }
    for socket in e.node_by_id(g,printer).inputs { if socket.name=="words" { testing.expect(t,e.set_input_default(g,printer,socket.id,"hello \"world\"")=="") } }
    for socket in e.node_by_id(g,printer).inputs {
        if socket.name=="candidates" { testing.expect(t,e.set_input_default(g,printer,socket.id,"[]string{\"worker\", \"fallback\"}")=="") }
        if socket.name=="pair" { testing.expect(t,e.set_input_default(g,printer,socket.id,"Pair{x=9}")=="") }
        if socket.name=="mode" { testing.expect(t,e.set_input_default(g,printer,socket.id,"Mode.Active")=="") }
    }
    testing.expect(t,e.connect_exec(&p,g,e.scope_by_id(g,g.root_scope).entry,printer)=="")
    _=os.write_entire_file(e.join_path(root,"helpers.odin"),"package main\nimport \"core:fmt\"\nreport :: proc(integer:i32, square,sine,bounded,least,greatest:f64,logical:bool,words:string,candidates:[]string,pair:Pair,mode:Mode) { fmt.printf(\"operator-result: %d %.0f %.0f %.0f %.0f %.0f %v %s %s %d %v\\n\",integer,square,sine,bounded,least,greatest,logical,words,candidates[1],pair.x,mode) }\n")
    source:=lit(&p,g,g.root_scope,"100"); first:=e.node_by_id(g,integer).inputs[0].id
    testing.expect(t,e.connect_value(&p,g,source,0,integer,0)=="")
    files,d:=e.generate(&p,root); testing.expect(t,len(d)==0); testing.expect(t,e.write_generated(root,&p,files[:])=="")
    job:=e.start_job(.Build,root,p.config,run_after_build=true); wait_job(t,job)
    testing.expectf(t,job.exit_code==0,"%s",strings.to_string(job.output)); testing.expect(t,strings.contains(strings.to_string(job.output),"operator-result: 107 3 0 5 2 7 true hello \"world\" fallback 9 Active"),"A linked socket uses the wire while typed scalar, slice, struct, and enum defaults execute correctly"); e.destroy_job(job)
    for index:=len(g.links)-1; index>=0; index-=1 { if g.links[index].to_node==integer && g.links[index].to_socket==first { ordered_remove(&g.links,index) } }
    testing.expect(t,e.node_by_id(g,integer).inputs[0].has_default && e.node_by_id(g,integer).inputs[0].default_value=="35","Disconnecting retains the stored default")
    files,d=e.generate(&p,root); testing.expect(t,len(d)==0); testing.expect(t,e.write_generated(root,&p,files[:])=="")
    job=e.start_job(.Build,root,p.config,run_after_build=true); defer e.destroy_job(job); wait_job(t,job)
    testing.expectf(t,job.exit_code==0,"%s",strings.to_string(job.output)); testing.expect(t,strings.contains(strings.to_string(job.output),"operator-result: 42 3 0 5 2 7 true hello \"world\" fallback 9 Active"),"Disconnecting makes the retained default active again")
}
