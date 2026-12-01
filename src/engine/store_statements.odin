package engine

import "core:fmt"
import "core:strings"

is_store_statement :: proc(n:^Node) -> bool { return is_store_node(n) || is_declaration_node(n) }

// Empty operations in saved authored graphs mean an explicitly typed Store.
// Source projection used '=' for typed initializers before ':' was editable.
store_statement_mode :: proc(n:^Node) -> string {
    if n==nil { return "" }
    if n.kind==.Declare { return "zero" }
    if n.kind==.Assign { return store_assignment_operator(n) }
    if n.kind==.Variable {
        if n.operation=="::" { return "::" }
        if n.operation==":=" { return ":=" }
        if n.operation=="" || n.operation=="Store local" || n.operation=="=" || n.operation==":" { return ":" }
    }; return ""
}

// Row identities are existing nodes. Their execution edges determine tuple
// order, so each row keeps its defaults, wires, binding and source mapping.
store_statement_members :: proc(g:^Graph,id:Id) -> [dynamic]Id {
    result:[dynamic]Id
    if g==nil { return result }; selected:=node_by_id(g,id)
    if !is_store_statement(selected) { return result }
    group:=selected.assignment_group
    if group==0 { append(&result,id); return result }
    head:=id
    for _ in 0..<len(g.nodes)+1 {
        predecessor:Id
        for link in g.links {
            if link.broken || link.to_node!=head { continue }
            source:=node_by_id(g,link.from_node); socket:=socket_by_id(source,link.from_socket,true)
            if is_store_statement(source) && source.assignment_group==group && socket!=nil && socket.kind==.Execution { predecessor=source.id; break }
        }
        if predecessor==0 || predecessor==id { break }; head=predecessor
    }
    current:=head
    for _ in 0..<len(g.nodes)+1 {
        n:=node_by_id(g,current); if !is_store_statement(n) || n.assignment_group!=group { break }
        repeated:=false; for found in result { if found==current { repeated=true; break } }; if repeated { break }
        append(&result,current); current=execution_next(g,current)
    }
    // Keep invalid/disconnected drafts visible in the inspector; validation
    // prevents their accidental conversion into several separate statements.
    for n in g.nodes { if n.assignment_group!=group { continue }; found:=false; for row in result { if row==n.id { found=true; break } }; if !found { append(&result,n.id) } }
    return result
}

store_statement_error :: proc(g:^Graph,id:Id) -> string {
    n:=node_by_id(g,id); if !is_store_statement(n) { return "Select a Store or Declare node" }
    if store_statement_mode(n)=="" { return "Unsupported Store declaration or assignment mode" }
    if store_statement_mode(n)=="::" && !g.read_only { return "Constant Store authoring is not supported yet" }
    if n.assignment_group==0 { return "" }
    rows:=store_statement_members(g,id); defer delete(rows)
    names:=make(map[string]bool,context.temp_allocator); defer delete(names)
    mode:=store_statement_mode(n)
    for row,index in rows {
        member:=node_by_id(g,row)
        if !is_store_statement(member) || member.scope!=n.scope { return "Store statement rows must belong to one scope" }
        if store_statement_mode(member)!=mode { return "Store statement rows must use the same declaration or assignment mode" }
        if names[member.name] { return "Store statement repeats a variable name" }; names[member.name]=true
        if index+1<len(rows) && execution_next(g,row)!=rows[index+1] { return "Store statement rows must be consecutive in execution order" }
        for link in g.links {
            if link.to_node!=row && link.from_node!=row { continue }
            source:=node_by_id(g,link.from_node); target:=node_by_id(g,link.to_node)
            out,input:=socket_by_id(source,link.from_socket,true),socket_by_id(target,link.to_socket,false)
            if out==nil || input==nil || out.kind!=.Execution && input.kind!=.Execution { continue }
            if link.broken { return "Store statement execution order contains a broken connection" }
            if index>0 && link.to_node==row && link.from_node!=rows[index-1] { return "Store statement row is entered outside its tuple" }
        }
    }
    if mode!="=" && mode!=":" && mode!=":=" && mode!="zero" { return "Compound assignment requires a single Store row" }
    return ""
}

record_store_type :: proc(g:^Graph,id:Id,value:string) -> string {
    if g==nil { return "Open an authored graph" }; if g.read_only { return "Source graphs are read-only" }
    n:=node_by_id(g,id); if !is_store_statement(n) { return "Select a Store or Declare node" }
    if n.kind==.Declare { return record_declaration_type(g,id,value) }
    state:=variable_name_usage(g)
    defer { delete(state.bindings); delete(state.references); delete(state.ambiguous); delete(state.ambiguous_scope); delete(state.expression_active); delete(state.available); delete(state.executed); delete(state.done) }
    references:[dynamic]Id; defer delete(references)
    if n.kind==.Variable { for &reference in g.nodes { if reference.kind==.Read || reference.kind==.Assign { if variable_reference_binding(&state,&reference)==id { append(&references,reference.id) } } } }
    n.type_name=strings.clone(value)
    for &input in n.inputs { if input.kind==.Value { input.type_name=strings.clone(strings.trim_space(value)) } }
    for &input in n.archived_operator_inputs { if input.kind==.Value { input.type_name=strings.clone(strings.trim_space(value)) } }
    for &output in n.outputs { if output.kind==.Value { output.type_name=strings.clone(strings.trim_space(value)) } }
    for reference_id in references { reference:=node_by_id(g,reference_id); reference.callee_id=id; sync_variable_reference_type(g,reference,n) }
    refresh_variable_links(g)
    return declaration_type_text_error(value)
}

record_store_mode :: proc(p:^Project,g:^Graph,id:Id,mode:string) -> string {
    if g==nil { return "Open an authored graph" }; if g.read_only { return "Source graphs are read-only" }
    if mode!=":" && mode!=":=" && mode!="=" && mode!="zero" { return "Choose :=, a typed declaration, =, or a zero-initialized declaration" }
    rows:=store_statement_members(g,id); defer delete(rows); if len(rows)==0 { return "Select a Store or Declare node" }
    scope:=node_by_id(g,id).scope
    for row,index in rows {
        n:=node_by_id(g,row)
        if !is_store_statement(n) || n.scope!=scope { return "Store statement rows must belong to one scope" }
        if index+1<len(rows) && execution_next(g,row)!=rows[index+1] { return "Store statement rows must be consecutive in execution order" }
    }
    if mode=="zero" {
        for row in rows { n:=node_by_id(g,row); for input in n.inputs { if input.kind==.Value { for link in g.links { if link.to_node==row && link.to_socket==input.id { return "Disconnect initializer wires before choosing a zero-initialized declaration" } } } } }
    }
    for row in rows {
        n:=node_by_id(g,row)
        if mode=="zero" {
            n.kind=.Declare; n.operation=":"
            // This archive is only populated on Store nodes, independently of
            // Operator nodes' archive. Returning to an initialized mode keeps
            // socket identities and unfinished/default initializer text.
            for i:=len(n.inputs)-1;i>=0;i-=1 { if n.inputs[i].kind==.Value { append(&n.archived_operator_inputs,n.inputs[i]); ordered_remove(&n.inputs,i) } }
        } else {
            n.kind= mode=="=" ? .Assign : .Variable; n.operation=strings.clone(mode)
            has_value:=false
            for &input in n.inputs { if input.kind==.Value { input.name=mode=="=" ? "value" : "initial"; has_value=true } }
            if !has_value && len(n.archived_operator_inputs)>0 {
                for input in n.archived_operator_inputs { restored:=input; restored.name=mode=="=" ? "value" : "initial"; restored.type_name=declaration_value_type(n); append(&n.inputs,restored); has_value=true }
                clear(&n.archived_operator_inputs)
            }
            if !has_value { add_socket(p,&n.inputs,mode=="=" ? "value" : "initial",declaration_value_type(n)) }
            if mode=="=" { n.callee_id=0; _=record_variable_name(g,row,n.name) }
        }
    }
    refresh_variable_links(g); return ""
}

add_store_assignment :: proc(p:^Project,g:^Graph,id:Id) -> (row:Id,err:string) {
    if g==nil { return 0,"Open an authored graph" }; if g.read_only { return 0,"Source graphs are read-only" }
    if err=store_statement_error(g,id); err!="" { return 0,err }
    rows:=store_statement_members(g,id); defer delete(rows); if len(rows)==0 { return 0,"Select a Store or Declare node" }
    first:=node_by_id(g,rows[0]); mode:=store_statement_mode(first)
    if mode!="=" && mode!=":" && mode!=":=" && mode!="zero" { return 0,"Compound assignment requires a single Store row" }
    kind,scope,type_name,position,group:=first.kind,first.scope,first.type_name,first.position,first.assignment_group
    last:=rows[len(rows)-1]
    if group==0 { group=new_id(p); for existing in rows { node_by_id(g,existing).assignment_group=group } }
    row=create_node(p,g,kind,scope,position+Vec2{0,100},type_name)
    n:=node_by_id(g,row); n.assignment_group=group; n.operation=strings.clone(mode)
    candidate:="value"; suffix:=2
    for { used:=false; for &other in g.nodes { if other.id!=row && is_variable_node(&other) && other.name==candidate { used=true; break } }; for param in g.params { if param.name==candidate { used=true } }; if !used { break }; candidate=fmt.aprintf("value%d",suffix); suffix+=1 }
    n.name=strings.clone(candidate)
    new_in,new_out:Id
    for socket in n.inputs { if socket.kind==.Execution { new_in=socket.id; break } }; for socket in n.outputs { if socket.kind==.Execution { new_out=socket.id; break } }
    for &link in g.links { if link.from_node!=last { continue }; socket:=socket_by_id(node_by_id(g,last),link.from_socket,true); if socket!=nil && socket.kind==.Execution { link.from_node=row; link.from_socket=new_out } }
    last_out:Id; for socket in node_by_id(g,last).outputs { if socket.kind==.Execution { last_out=socket.id; break } }
    append(&g.links,Link{id=new_id(p),from_node=last,from_socket=last_out,to_node=row,to_socket=new_in})
    return row,""
}

remove_store_assignment :: proc(p:^Project,g:^Graph,id:Id) -> string {
    if g==nil { return "Open an authored graph" }; if g.read_only { return "Source graphs are read-only" }
    if err:=store_statement_error(g,id); err!="" { return err }
    rows:=store_statement_members(g,id); defer delete(rows)
    if len(rows)<2 { return "A Store statement must keep at least one row" }
    n:=node_by_id(g,id)
    for link in g.links { if link.from_node==id { socket:=socket_by_id(n,link.from_socket,true); if socket!=nil && socket.kind==.Value { return "Disconnect this row's value consumers before removing it" } } }
    if is_variable_declaration(n) {
        state:=variable_name_usage(g)
        defer { delete(state.bindings); delete(state.references); delete(state.ambiguous); delete(state.ambiguous_scope); delete(state.expression_active); delete(state.available); delete(state.executed); delete(state.done) }
        for &reference in g.nodes { if reference.kind==.Read || reference.kind==.Assign { if variable_reference_binding(&state,&reference)==id { return "Change or remove this row's variable references before removing it" } } }
    }
    successor:=execution_next(g,id); successor_input:Id
    if next:=node_by_id(g,successor); next!=nil { for socket in next.inputs { if socket.kind==.Execution { successor_input=socket.id; break } } }
    for i:=len(g.links)-1;i>=0;i-=1 { link:=&g.links[i]; if link.to_node!=id { continue }; input:=socket_by_id(n,link.to_socket,false)
        if input!=nil && input.kind==.Execution && successor!=0 { link.to_node=successor; link.to_socket=successor_input } else { ordered_remove(&g.links,i) }
    }
    // A tuple header can be the common continuation of several branch arms.
    // Retarget that structured identity before delete_node clears references.
    for &other in g.nodes { if other.join_node==id { other.join_node=successor } }
    delete_node(g,id)
    if len(rows)==2 { for existing in rows { if existing!=id { node_by_id(g,existing).assignment_group=0 } } }
    return ""
}
