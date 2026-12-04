package acceptance

import "core:mem"
import "core:os"
import "core:testing"
import "core:strings"
import e "../src/engine"

@test
source_operator_cards_preserve_typed_value_flow :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=e.absolute_path("tests/fixtures/operators")
    source:=e.join_path(root,"main.odin"); before,_:=os.read_entire_file(source,context.allocator)
    catalog:=e.build_catalog(root,&e.Config{target="windows_amd64"})
    entry:=dataflow_fixture_entry(&catalog,"calculate")
    testing.expect(t,entry!=nil); if entry==nil { return }
    g:=e.body_projection(entry,&catalog)
    testing.expect(t,g.read_only)
    found:=make(map[string]bool)
    for &n in g.nodes {
        if n.kind!=.Operator { continue }
        found[n.operation]=true
        testing.expectf(t,n.inputs[0].kind==.Value && len(n.outputs)==1,"%s keeps value sockets",n.operation)
        if n.operation=="not_equal" { testing.expect(t,n.inputs[0].type_name=="string" && n.outputs[0].type_name=="bool") }
        if n.operation=="shift_left" { testing.expect(t,n.inputs[0].type_name=="i32" && n.inputs[1].type_name=="u32" && n.outputs[0].type_name=="i32") }
        if n.operation=="clamp" { testing.expect(t,len(n.inputs)==3 && n.outputs[0].type_name=="f32") }
    }
    for key in ([]string{"add","shift_left","negate","positive","bit_not","not","not_equal","and","clamp"}) { testing.expectf(t,found[key],"Source operator '%s' uses the standardized node",key) }
    after,_:=os.read_entire_file(source,context.allocator)
    testing.expect(t,string(before)==string(after),"Projection keeps the source file unchanged")
}

operator_store_input :: proc(g:^e.Graph,name:string) -> ^e.Node {
    for &store in g.nodes { if store.kind!=.Variable || store.name!=name { continue }
        socket:=store_test_input(g,store.id); if socket==nil { continue }
        link:=e.incoming(g,store.id,socket.id); if link!=nil { return e.node_by_id(g,link.from_node) }
    }; return nil
}

@test
source_numeric_literals_adopt_operand_and_builtin_context :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=e.absolute_path("tests/fixtures/operators"); catalog:=e.build_catalog(root,&e.Config{target="windows_amd64"})
    entry:=dataflow_fixture_entry(&catalog,"contextual"); testing.expect(t,entry!=nil); if entry==nil { return }; g:=e.body_projection(entry,&catalog)
    cases:=[][3]string{
        {"literal_left","add","f32"},{"integer_left","add","f32"},{"literal_right","add","f32"},{"nested_left","add","f32"},
        {"negative_literal","negate","f32"},{"exponent_literal","negate","f32"},{"builtin_abs","abs","f32"},
        {"builtin_min","min","f32"},{"builtin_max","max","f32"},{"builtin_clamp","clamp","f32"},
        {"builtin_clamp_last","clamp","f32"},{"builtin_clamp_literals","clamp","f32"},{"nested_builtin","add","f32"},
        {"comparison","less","bool"},{"integer_literal_left","add","i32"},{"shifted_literal","shift_left","i32"},
    }
    for item in cases {
        n:=operator_store_input(&g,item[0]); testing.expectf(t,n!=nil,"%s has a projected value",item[0]); if n==nil { continue }
        testing.expectf(t,n.kind==.Operator && n.operation==item[1] && len(n.outputs)==1 && n.outputs[0].type_name==item[2],"%s uses a correctly typed %s node",item[0],item[1])
        for socket,index in n.inputs {
            expected:=item[2]; if item[0]=="comparison" { expected="f32" }; if item[0]=="shifted_literal" && index==1 { expected="u32" }
            testing.expectf(t,socket.kind==.Value && socket.type_name==expected,"%s input %s adopts %s",item[0],socket.name,expected)
        }
    }
    nested_constant:=false
    for n in g.nodes { if n.kind==.Operator && strings.trim_space(n.value)=="1.0 + 2.0" { nested_constant=n.outputs[0].type_name=="f32" } }
    testing.expect(t,nested_constant,"A numeric constant-expression subtree adopts the enclosing typed operand")
    testing.expect(t,g.read_only,"Contextual typing keeps source projections read-only")
}

@test
source_incompatible_typed_operands_do_not_gain_implicit_casts :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=test_root(t,"operator-source-incompatible")
    text:="package incompatible\nincompatible :: proc(a:f32,b:f64) -> f64 { return a + b }\nincompatible_min :: proc(a:f32,b:f64) -> f64 { return min(a,b) }\n"
    testing.expect(t,os.write_entire_file(e.join_path(root,"main.odin"),text)==nil)
    catalog:=e.build_catalog(root,&e.Config{target="windows_amd64"})
    for name in ([]string{"incompatible","incompatible_min"}) {
        entry:=dataflow_fixture_entry(&catalog,name); testing.expect(t,entry!=nil); if entry==nil { continue }; g:=e.body_projection(entry,&catalog)
        found:=false
        for n in g.nodes {
            if strings.trim_space(n.value)!="a + b" && strings.trim_space(n.value)!="min(a,b)" { continue }; found=true
            if name=="incompatible" {
                testing.expect(t,n.kind==.BinaryOperator && n.operation=="+" && n.outputs[0].type_name=="?","A syntactic operator retains incompatible operands without asserting a result type")
            } else { testing.expect(t,n.kind==.Call,"A builtin with incompatible operands keeps its call interface") }
            types:[dynamic]string; for socket in n.inputs { if socket.kind==.Value { append(&types,socket.type_name) } }
            testing.expect(t,len(types)==2 && types[0]=="f32" && types[1]=="f64","Each operand retains its declared type")
        }
        testing.expect(t,found)
    }
}

@test
source_conditions_keep_conditional_calls_and_contextual_members :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=e.absolute_path("tests/fixtures/operators"); catalog:=e.build_catalog(root,&e.Config{})
    entry:=dataflow_fixture_entry(&catalog,"project_conditions"); testing.expect(t,entry!=nil); if entry==nil { return }
    g:=e.body_projection(entry,&catalog)
    outer:=dataflow_node(&g,.ConditionalOperand,"Evaluate if true",g.root_scope)
    testing.expect(t,outer!=nil); if outer==nil { return }
    inner:=dataflow_node(&g,.ConditionalOperand,"Evaluate if false",outer.body_scope)
    testing.expect(t,inner!=nil); if inner==nil { return }
    testing.expect(t,outer.operation=="&&" && inner.operation=="||")
    first:=dataflow_node(&g,.Call,"first",g.root_scope)
    second:=dataflow_node(&g,.Call,"second",outer.body_scope)
    third:=dataflow_node(&g,.Call,"third",inner.body_scope)
    testing.expect(t,first!=nil && second!=nil && third!=nil); if first==nil || second==nil || third==nil { return }
    testing.expect(t,e.execution_next(&g,first.id)==outer.id && e.execution_next(&g,second.id)==inner.id)
    testing.expect(t,e.scope_exec_start(&g,outer.body_scope)==second.id && e.scope_exec_start(&g,inner.body_scope)==third.id)
    for gate in ([]^e.Node{outer,inner}) {
        logical:=dataflow_node(&g,.BinaryOperator,"Logical And (&&)" if gate==outer else "Logical Or (||)",gate.scope)
        testing.expect(t,logical!=nil); if logical==nil { continue }
        testing.expect(t,dataflow_link(&g,gate.id,dataflow_value_socket(gate,true,"bool","right"),logical.id,dataflow_value_socket(logical,false,"bool","b")))
        exit_node:=dataflow_node(&g,.Return,"Right operand result",gate.body_scope)
        testing.expect(t,exit_node!=nil && e.incoming(&g,exit_node.id,dataflow_value_socket(exit_node,false,"bool","value").id)!=nil)
    }
    sum:=operator_store_input(&g,"sum")
    testing.expect(t,sum!=nil && sum.kind==.BinaryOperator && sum.operation=="+" && sum.outputs[0].type_name=="?")
    if sum!=nil { for socket in sum.inputs { testing.expect(t,socket.type_name=="?" && e.incoming(&g,sum.id,socket.id)!=nil) } }
    included:=operator_store_input(&g,"included")
    testing.expect(t,included!=nil && included.kind==.BinaryOperator && included.outputs[0].type_name=="bool")
    typed,unknown:=0,0
    for n in g.nodes {
        testing.expect(t,n.kind!=.Source)
        if n.kind==.ImplicitSelector {
            testing.expect(t,n.name==n.value && n.source.line>0 && len(n.inputs)==0 && len(n.outputs)==1)
            if n.outputs[0].type_name=="Stage" { typed+=1 }
            if n.outputs[0].type_name=="?" { unknown+=1 }
        }
    }
    testing.expect(t,typed==5 && unknown==1,"Declaration, fallback, comparison, membership and map key supply Stage; an indirect call leaves it unknown")
}
