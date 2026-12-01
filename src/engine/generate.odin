package engine

import "core:fmt"
import "core:strings"
import "core:path/filepath"
import ast "core:odin/ast"

Generator :: struct {
    p: ^Project, g: ^Graph,
    builder: strings.Builder,
    line, indent: int,
    diagnostics: ^[dynamic]Diagnostic,
    mappings: ^[dynamic]Source_Map,
    available: map[Id]bool,
    variables: map[string]string,
    active: map[Id]bool,
    store_done, executed: map[Id]bool,
    bindings: map[string]Id,
    file, math_alias: string,
}
issue :: proc(c:^Generator,n:Id,message:string) { append(c.diagnostics,Diagnostic{graph=c.g.id,node=n,message=message}) }
emit_line :: proc(c:^Generator,n:Id,text:string) {
    for _ in 0..<c.indent { strings.write_string(&c.builder,"    ") }
    strings.write_string(&c.builder,text); strings.write_string(&c.builder,"\n")
    if n!=0 { append(c.mappings,Source_Map{file=c.file,line=c.line,last_line=c.line,graph=c.g.id,node=n}) }; c.line+=1
}
safe_type :: proc(t:string) -> bool {
    if t=="" || t=="?" { return false }
    for c in t { if !(c=='_' || c=='.' || c=='^' || c=='[' || c==']' || c>='a'&&c<='z' || c>='A'&&c<='Z' || c>='0'&&c<='9') { return false } }; return true
}
numeric_type :: proc(t:string) -> bool { for v in ([]string{"int","uint","i8","i16","i32","i64","u8","u16","u32","u64","f32","f64"}) { if t==v { return true } }; return false }
value_input :: proc(c:^Generator,n:^Node,index:int,depth:int) -> string {
    i:=0
    for s in n.inputs { if s.kind==.Value {
        if i==index { l:=incoming(c.g,n.id,s.id); if l==nil {
            if s.has_default { text,err:=input_default_expression(s.type_name,s.default_value); if err!="" { issue(c,n.id,fmt.aprintf("Input '%s': %s",s.name,err)); return "0" }; return text }
            issue(c,n.id,fmt.aprintf("Connect input '%s' or enter a default value",s.name)); return "0"
        }; return expression(c,l.from_node,l.from_socket,depth+1) }; i+=1
    } }; issue(c,n.id,"Input socket missing"); return "0"
}
expression :: proc(c:^Generator,node,socket:Id,depth:=0) -> string {
    n:=node_by_id(c.g,node); if n==nil { issue(c,node,"Value node missing"); return "0" }
    if depth>len(c.g.nodes) { issue(c,node,"Value cycle"); return "0" }
    out:=socket_by_id(n,socket,true); if out==nil || out.kind!=.Value { issue(c,node,"Value output missing"); return "0" }
    #partial switch n.kind {
    case .Entry:
        root:=scope_by_id(c.g,c.g.root_scope)
        if n.scope!=c.g.root_scope || root==nil || root.entry!=n.id { issue(c,node,"Body entry has no parameters"); return "0" }
        parameter_found:=false
        for parameter in c.g.params { if parameter.name==out.name {
            parameter_found=true
            if parameter.type_name!=out.type_name { issue(c,node,"Inputs socket type differs from its procedure parameter") }
            break
        } }
        if !parameter_found { issue(c,node,"Inputs socket no longer matches a procedure parameter") }
        if c.bindings[out.name]!=n.id { issue(c,node,"Input parameter is shadowed here; store the original input before declaring the local shadow") }
        return out.name
    case .Literal:
        text,err:=literal_node_expression(n); if err!="" { issue(c,node,err); return "0" }; return text
    case .Operator: return operator_expression(c,n,depth)
    case .Add,.Subtract,.Multiply,.Divide,.Compare:
        op:="+"; #partial switch n.kind { case .Subtract: op="-"; case .Multiply:op="*"; case .Divide:op="/"; case .Compare:
            op=n.operation; if !(op=="==" || op=="!=" || op=="<" || op==">" || op=="<=" || op==">=") { issue(c,node,"Invalid comparison operator"); op="==" }
        }
        return fmt.aprintf("(%s %s %s)",value_input(c,n,0,depth),op,value_input(c,n,1,depth))
    case .Cast:
        if !safe_type(n.type_name) { issue(c,node,"Invalid cast type") }; return fmt.aprintf("%s(%s)",n.type_name,value_input(c,n,0,depth))
    case .Read:
        if t,ok:=c.variables[n.name]; !ok { issue(c,node,"Variable is not declared before this use in the current scope") } else if !compatible(t,n.type_name) { issue(c,node,"Read type differs from the variable type") }
        if binding:=node_by_id(c.g,n.callee_id); binding!=nil && binding.kind==.Entry && binding.scope==c.g.root_scope && c.bindings[n.name]!=binding.id { issue(c,node,"Parameter Read is shadowed here; select the local variable or store the original input before declaring the shadow") }
        if n.read_address {
            // Validate at this execution point as well as in the editor: an
            // existing Read can become shadowed by a nonaddressable binding.
            binding:=node_by_id(c.g,c.bindings[n.name])
            if !is_variable_declaration(binding) { issue(c,node,"Address Read requires a declared local variable with addressable storage") }
            return cat("&",n.name)
        }
        return n.name
    case .Variable,.Assign:
        if !c.store_done[n.id] { issue(c,node,"Stored value used before its input is available or outside its branch") }; return n.name
    case .Declare:
        if !c.available[n.id] { issue(c,node,"Variable declaration used before its execution or outside its scope") }
        return n.name
    case .Range:
        if !c.available[n.id] { issue(c,node,"Loop index is outside its body") }; return n.name
    case .Call:
        if !c.available[n.id] { issue(c,node,"Call result used before its execution or outside its branch") }
        i:=0; for s in n.outputs { if s.kind==.Value { if s.id==socket { return fmt.aprintf("vo_%d_%d",n.id,i) }; i+=1 } }
    case .Field:
        if !valid_identifier(n.value) { issue(c,node,"Invalid field name") }; return fmt.aprintf("(%s).%s",value_input(c,n,0,depth),n.value)
    case .Construct:
        if !safe_type(n.type_name) { issue(c,node,"Invalid struct type") }
        b:strings.Builder; strings.write_string(&b,n.type_name); strings.write_string(&b,"{")
        for s,i in n.inputs { if i>0 { strings.write_string(&b,", ") }; if !valid_identifier(s.name) { issue(c,node,"Invalid struct field") }; strings.write_string(&b,fmt.aprintf("%s = %s",s.name,value_input(c,n,i,depth))) }
        strings.write_string(&b,"}"); return strings.to_string(b)
    case .Reroute: return value_input(c,n,0,depth)
    case: issue(c,node,"This node does not produce a value")
    }; return "0"
}
copy_available :: proc(m:map[Id]bool) -> map[Id]bool { r:=make(map[Id]bool); for k,v in m { r[k]=v }; return r }
copy_variables :: proc(m:map[string]string) -> map[string]string { r:=make(map[string]string); for k,v in m { r[k]=v }; return r }
variable_binding_is_local :: proc(g:^Graph,binding,scope:Id) -> bool {
    n:=node_by_id(g,binding)
    // Odin permits a mutable local to shadow a procedure parameter at the
    // procedure root. The parameter itself remains immutable on an RHS.
    if n!=nil && n.kind==.Entry { return false }
    return n==nil || n.scope==scope || n.kind==.Range && n.body_scope==scope
}
emit_nested :: proc(c:^Generator,scope:Id,stop:Id=0) {
    available,variables:=c.available,c.variables
    done,executed,bindings:=c.store_done,c.executed,c.bindings
    c.available=copy_available(available); c.variables=copy_variables(variables)
    c.store_done=copy_available(done); c.executed=copy_available(executed); c.bindings=copy_variable_bindings(bindings)
    c.indent+=1; emit_scope(c,scope,stop); c.indent-=1
    delete(c.available); delete(c.variables); c.available=available; c.variables=variables
    delete(c.store_done); delete(c.executed); delete(c.bindings); c.store_done=done; c.executed=executed; c.bindings=bindings
}

// Stores are statements. Their inputs are evaluated only when execution reaches
// them; an assignment group captures all right-hand values before any write.
store_assignment_operator :: proc(n:^Node) -> string {
    if n.operation=="" || n.operation=="Store local" { return "=" }
    for op in ([]string{"=","+=","-=","*=","/=","%=","%%=","&=","|=","~=","<<=",">>=","&&=","||="}) { if n.operation==op { return op } }
    return ""
}
emit_store :: proc(c:^Generator,n:^Node,initial:string) {
    valid_type:=declaration_type_text_error(n.type_name)==""
    if !valid_identifier(n.name) || !valid_type { issue(c,n.id,"Invalid variable name or type") }
    if n.kind==.Variable {
        if _,ok:=c.variables[n.name]; ok && variable_binding_is_local(c.g,c.bindings[n.name],n.scope) { issue(c,n.id,"Variable name is already in scope") }
        if store_statement_mode(n)==":=" { emit_line(c,n.id,fmt.aprintf("%s := %s",n.name,initial)) }
        else { emit_line(c,n.id,fmt.aprintf("%s: %s = %s",n.name,declaration_value_type(n),initial)) }
        c.variables[n.name]=declaration_value_type(n); c.bindings[n.name]=n.id
        emit_line(c,n.id,cat("_ = ",n.name))
    } else {
        t,ok:=c.variables[n.name]
        if !ok { issue(c,n.id,"Assignment target is not declared in this scope") } else if !compatible(t,n.type_name) { issue(c,n.id,"Assignment type differs from the variable type") }
        if binding:=node_by_id(c.g,c.bindings[n.name]); binding!=nil && binding.kind==.Entry { issue(c,n.id,"Procedure parameters are immutable; declare a local variable before assigning") }
        op:=store_assignment_operator(n); if op=="" { issue(c,n.id,"Unsupported assignment operator"); op="=" }
        emit_line(c,n.id,fmt.aprintf("%s %s %s",n.name,op,initial))
    }
    c.store_done[n.id]=true; c.executed[n.id]=true
}
emit_store_group :: proc(c:^Generator,first:^Node) -> Id {
    if first.assignment_group==0 && first.kind!=.Declare { emit_store(c,first,value_input(c,first,0,0)); return first.id }
    nodes:=store_statement_members(c.g,first.id); defer delete(nodes)
    mode:=store_statement_mode(first); homogeneous:=true
    for id in nodes { if declaration_value_type(node_by_id(c.g,id))!=declaration_value_type(first) { homogeneous=false } }
    if (mode==":" || mode=="zero") && !homogeneous {
        // Source tuples can bind differently typed results. Capture every RHS
        // in the old environment before introducing any of the new bindings.
        if mode==":" { for id in nodes { n:=node_by_id(c.g,id); emit_line(c,id,fmt.aprintf("vo_store_%d: %s = %s",id,declaration_value_type(n),value_input(c,n,0,0))) } }
        for id in nodes { n:=node_by_id(c.g,id); c.active[id]=true
            if mode==":" { emit_store(c,n,fmt.aprintf("vo_store_%d",id)) } else { emit_zero_declaration(c,n) }
        }; return nodes[len(nodes)-1]
    }
    names,values:strings.Builder
    for id,index in nodes {
        n:=node_by_id(c.g,id)
        if err:=variable_name_error(n); err!="" { issue(c,id,err) }
        if err:=declaration_type_text_error(n.type_name); err!="" { issue(c,id,err) }
        if n.kind==.Assign {
            t,ok:=c.variables[n.name]
            if !ok { issue(c,id,"Assignment target is not declared in this scope") } else if !compatible(t,n.type_name) { issue(c,id,"Assignment type differs from the variable type") }
            if binding:=node_by_id(c.g,c.bindings[n.name]); binding!=nil && binding.kind==.Entry { issue(c,id,"Procedure parameters are immutable; declare a local variable before assigning") }
        } else if _,ok:=c.variables[n.name]; ok && variable_binding_is_local(c.g,c.bindings[n.name],n.scope) { issue(c,id,"Variable name is already in scope") }
        if index>0 { strings.write_string(&names,", "); if mode!="zero" { strings.write_string(&values,", ") } }
        strings.write_string(&names,n.name)
        if mode!="zero" { strings.write_string(&values,value_input(c,n,0,0)) }
    }
    text:=strings.to_string(names)
    if mode=="zero" { text=cat(text,": ",declaration_value_type(first)) }
    else if mode==":" { text=fmt.aprintf("%s: %s = %s",text,declaration_value_type(first),strings.to_string(values)) }
    else { text=fmt.aprintf("%s %s %s",text,mode,strings.to_string(values)) }
    emit_line(c,first.id,text)
    for id,index in nodes {
        n:=node_by_id(c.g,id); c.active[id]=true
        if index>0 { append(c.mappings,Source_Map{file=c.file,line=c.line-1,last_line=c.line-1,graph=c.g.id,node=id}) }
        if is_variable_declaration(n) { c.variables[n.name]=declaration_value_type(n); c.bindings[n.name]=id; c.available[id]=true }
        c.store_done[id]=true; c.executed[id]=true
    }
    for id in nodes { n:=node_by_id(c.g,id); if is_variable_declaration(n) { emit_line(c,id,cat("_ = ",n.name)) } }
    return nodes[len(nodes)-1]
}

emit_zero_declaration :: proc(c:^Generator,n:^Node) {
    if err:=variable_name_error(n); err!="" { issue(c,n.id,err) }
    if err:=declaration_type_error(n); err!="" { issue(c,n.id,err) }
    if _,ok:=c.variables[n.name]; ok && variable_binding_is_local(c.g,c.bindings[n.name],n.scope) { issue(c,n.id,"Variable name is already in scope") }
    t:=declaration_value_type(n)
    emit_line(c,n.id,fmt.aprintf("%s: %s",n.name,t)); emit_line(c,n.id,cat("_ = ",n.name))
    c.variables[n.name]=t; c.bindings[n.name]=n.id; c.available[n.id]=true; c.store_done[n.id]=true; c.executed[n.id]=true
}

finish_store_scope :: proc(c:^Generator,scope:Id) {
    for &n in c.g.nodes { if n.scope==scope && is_store_node(&n) && store_is_active(c.g,&n) && !c.store_done[n.id] {
        issue(c,n.id,"Store is not on a reachable execution path; connect its exec input")
    } }
}

emit_scope :: proc(c:^Generator,scope:Id,stop:Id=0) {
    s:=scope_by_id(c.g,scope); if s==nil { issue(c,0,"Missing structured scope"); return }
    c.executed[s.entry]=true
    next:=scope_exec_start(c.g,scope)
    count:=0
    for next!=0 && next!=stop {
        id:=next; n:=node_by_id(c.g,id); if n==nil { issue(c,id,"Missing execution node"); return }
        if n.scope!=scope || c.active[id] || count>len(c.g.nodes) { issue(c,id,"Execution cycle or invalid scope"); return }
        c.active[id]=true; count+=1
        #partial switch n.kind {
        case .Variable,.Assign,.Declare:
            id=emit_store_group(c,n)
        case .Call:
            callee:=n.callee
            if n.callee_id!=0 { target:=graph_by_id(c.p,n.callee_id); if target==nil { issue(c,id,"Procedure no longer exists") } else { callee=target.name } }
            if !valid_identifier(callee) { issue(c,id,"Select a concrete procedure") }
            if n.import_path!="" { if !valid_identifier(n.import_alias) { issue(c,id,"Invalid import alias") }; callee=cat(n.import_alias,".",callee) }
            args:strings.Builder; i:=0
            for input in n.inputs { if input.kind==.Value { if i>0 { strings.write_string(&args,", ") }; strings.write_string(&args,value_input(c,n,i,0)); i+=1 } }
            lhs:strings.Builder; i=0
            for output in n.outputs { if output.kind==.Value { if i>0 { strings.write_string(&lhs,", ") }; strings.write_string(&lhs,fmt.aprintf("vo_%d_%d",id,i)); i+=1 } }
            prefix:=""; if i>0 { prefix=cat(strings.to_string(lhs)," := ") }
            emit_line(c,id,fmt.aprintf("%s%s(%s)",prefix,callee,strings.to_string(args))); c.available[id]=true
            i=0; for output in n.outputs { if output.kind==.Value { emit_line(c,id,fmt.aprintf("_ = vo_%d_%d",id,i)); i+=1 } }
        case .Branch:
            condition_index:=0
            for arm,index in n.branch_arms {
                if arm.scope==0 { continue }
                if arm.condition_socket==0 { emit_line(c,id,"} else {") }
                else { prefix:="if "; if index>0 { prefix="} else if " }; emit_line(c,id,cat(prefix,value_input(c,n,condition_index,0)," {")); condition_index+=1 }
                emit_nested(c,arm.scope,n.join_node)
            }; emit_line(c,id,"}")
        case .While:
            emit_line(c,id,cat("for ",value_input(c,n,0,0)," {")); emit_nested(c,n.body_scope); emit_line(c,id,"}")
        case .Range:
            if !valid_identifier(n.name) || !numeric_type(n.type_name) { issue(c,id,"Invalid loop index or type") }
            emit_line(c,id,cat(fmt.aprintf("for %s in %s..<%s",n.name,value_input(c,n,0,0),value_input(c,n,1,0))," {"))
            previous_type,had_variable:=c.variables[n.name]
            previous_binding,had_binding:=c.bindings[n.name]
            c.variables[n.name]=n.type_name; c.bindings[n.name]=id; c.available[id]=true; emit_nested(c,n.body_scope); c.available[id]=false
            if had_variable { c.variables[n.name]=previous_type } else { delete_key(&c.variables,n.name) }; emit_line(c,id,"}")
            if had_binding { c.bindings[n.name]=previous_binding } else { delete_key(&c.bindings,n.name) }
        case .Return:
            b:strings.Builder; i:=0; for input in n.inputs { if input.kind==.Value { if i>0 { strings.write_string(&b,", ") }; strings.write_string(&b,value_input(c,n,i,0)); i+=1 } }
            emit_line(c,id,cat("return ",strings.to_string(b))); finish_store_scope(c,scope); return
        case: issue(c,id,"Only statement nodes accept execution links")
        }
        c.executed[id]=true; next=execution_next(c.g,id)
    }
    finish_store_scope(c,scope)
}
validate_graph :: proc(g:^Graph) -> [dynamic]Diagnostic {
    d:[dynamic]Diagnostic
    if g.read_only { return d }
    seen:=make(map[Id]bool); defer delete(seen)
    if !valid_identifier(g.name) || !valid_identifier(g.package_name) { append(&d,Diagnostic{graph=g.id,message="Invalid procedure or package name"}) }
    root:=scope_by_id(g,g.root_scope)
    if root==nil || root.parent!=0 { append(&d,Diagnostic{graph=g.id,message="Missing or invalid root scope"}) }
    for s in g.scopes {
        entry:=node_by_id(g,s.entry); owner:=node_by_id(g,s.owner)
        if seen[s.id] || s.id==0 || entry==nil || entry.kind!=.Entry || entry.scope!=s.id { append(&d,Diagnostic{graph=g.id,message="Invalid scope or entry node"}) }; seen[s.id]=true
        if s.parent!=0 && (scope_by_id(g,s.parent)==nil || within_scope(g,s.parent,s.id) || owner==nil || owner.scope!=s.parent || !scope_owned_by_node(g,owner,s.id)) { append(&d,Diagnostic{graph=g.id,message="Invalid scope ownership or scope cycle"}) }
    }
    for &n in g.nodes {
        if seen[n.id] || n.id==0 { append(&d,Diagnostic{graph=g.id,node=n.id,message="Duplicate or invalid node ID"}) }; seen[n.id]=true
        if scope_by_id(g,n.scope)==nil { append(&d,Diagnostic{graph=g.id,node=n.id,message="Unknown node scope"}) }
        if text_literal_node(&n) { if _,err:=literal_node_expression(&n); err!="" { append(&d,Diagnostic{graph=g.id,node=n.id,message=err}) } }
        if is_variable_node(&n) { if err:=variable_name_error(&n); err!="" { append(&d,Diagnostic{graph=g.id,node=n.id,message=err}) } }
        if is_store_statement(&n) { if err:=store_statement_error(g,n.id); err!="" { append(&d,Diagnostic{graph=g.id,node=n.id,message=err}) }; if err:=declaration_type_text_error(n.type_name); err!="" { append(&d,Diagnostic{graph=g.id,node=n.id,message=err}) } }
        if n.kind==.Declare {
            if err:=declaration_type_error(&n); err!="" { append(&d,Diagnostic{graph=g.id,node=n.id,message=err}) }
            valid:=len(n.inputs)==1 && len(n.outputs)==2
            if valid { valid=n.inputs[0].kind==.Execution && n.inputs[0].name=="exec" && n.outputs[0].kind==.Execution && n.outputs[0].name=="then" && n.outputs[1].kind==.Value && n.outputs[1].type_name==declaration_value_type(&n) }
            if !valid { append(&d,Diagnostic{graph=g.id,node=n.id,message="Declare requires exec/then sockets and one typed value output"}) }
        }
        if n.kind==.Read {
            if n.read_address { if err:=read_address_error(g,&n); err!="" { append(&d,Diagnostic{graph=g.id,node=n.id,message=err}) } }
            for socket in n.outputs { if socket.kind==.Value && (socket.type_name!=read_output_type(&n) || socket.name!= (n.read_address ? "address" : "value")) { append(&d,Diagnostic{graph=g.id,node=n.id,message="Read output does not match its value/address mode"}) } }
        }
        if is_store_node(&n) {
            exec_in,exec_out,values,outputs:=0,0,0,0
            for socket in n.inputs { if socket.kind==.Execution { exec_in+=1 } else { values+=1 } }
            for socket in n.outputs { if socket.kind==.Execution { exec_out+=1 } else { outputs+=1 } }
            if exec_in!=1 || exec_out!=1 || values<1 || outputs!=1 { append(&d,Diagnostic{graph=g.id,node=n.id,message="Store requires exec/then and typed value sockets"}) }
            if n.kind==.Assign && store_assignment_operator(&n)=="" { append(&d,Diagnostic{graph=g.id,node=n.id,message="Unsupported assignment operator"}) }
        }
        if n.kind==.Operator { if err:=operator_validation_error(&n); err!="" { append(&d,Diagnostic{graph=g.id,node=n.id,message=err}) } }
        if n.kind==.Branch { if err:=branch_validation_error(g,&n); err!="" { append(&d,Diagnostic{graph=g.id,node=n.id,message=err}) } }
        if n.kind==.While || n.kind==.Range { body:=scope_by_id(g,n.body_scope); if body==nil || body.parent!=n.scope || body.owner!=n.id { append(&d,Diagnostic{graph=g.id,node=n.id,message="Invalid structured body"}) } }
        for socket in n.inputs { if seen[socket.id] || socket.id==0 { append(&d,Diagnostic{graph=g.id,node=n.id,message="Duplicate socket ID"}) }; seen[socket.id]=true
            if socket.kind==.Value && socket.has_default && incoming(g,n.id,socket.id)==nil { _,err:=input_default_expression(socket.type_name,socket.default_value); if err!="" { append(&d,Diagnostic{graph=g.id,node=n.id,message=fmt.aprintf("Input '%s': %s",socket.name,err)}) } }
        }
        for socket in n.outputs { if seen[socket.id] || socket.id==0 { append(&d,Diagnostic{graph=g.id,node=n.id,message="Duplicate socket ID"}) }; seen[socket.id]=true }
    }
    inputs:=make(map[Id]bool); execs:=make(map[Id]bool); defer delete(inputs); defer delete(execs)
    for l in g.links {
        a,b:=node_by_id(g,l.from_node),node_by_id(g,l.to_node); o,i:=socket_by_id(a,l.from_socket,true),socket_by_id(b,l.to_socket,false)
        err:=""
        if l.broken || o==nil || i==nil { err="Broken connection" } else if o.kind!=i.kind || !compatible(o.type_name,i.type_name) { err="Incompatible connection" } else {
            if inputs[i.id] && (i.kind==.Value || !execution_join_input_valid(g,b.id,i.id)) { err="Input has multiple incompatible execution paths" }; inputs[i.id]=true
            if o.kind==.Execution { if route_error:=execution_route_error(g,a.id,o.id,b.id,i.id); route_error!="" { err=route_error }; if execs[o.id] { err="Execution output has multiple connections" }; execs[o.id]=true
            } else { if !within_scope(g,b.scope,a.scope) { err="Value crosses an invalid scope" }; if a.kind==.Range && !within_scope(g,b.scope,a.body_scope) { err="Loop index escapes its body" } }
            if path_exists(g,b.id,a.id,o.kind) { err="Graph contains a cycle" }
        }
        if err!="" { append(&d,Diagnostic{graph=g.id,node=l.to_node,message=err}) }
    }; return d
}
signature_text :: proc(g:^Graph) -> string {
    b:strings.Builder; strings.write_string(&b,cat(g.name," :: proc("))
    for param,i in g.params { if i>0 { strings.write_string(&b,", ") }; strings.write_string(&b,cat(param.name,": ",param.type_name)) }
    strings.write_string(&b,")")
    if len(g.results)>0 { strings.write_string(&b," -> ("); for param,i in g.results { if i>0 { strings.write_string(&b,", ") }; strings.write_string(&b,param.type_name) }; strings.write_string(&b,")") }
    return strings.to_string(b)
}
generate :: proc(p:^Project,root:string,only_file:="") -> (files:[dynamic]Generated_File,diagnostics:[dynamic]Diagnostic) {
    dirs,targets,packages:[dynamic]string
    package_symbols:=make(map[string]bool); defer delete(package_symbols)
    for g in p.graphs {
        if g.read_only { continue }
        key:=cat(canonical_path(resolve_path(root,g.package_dir)),"::",g.name)
        if package_symbols[key] { append(&diagnostics,Diagnostic{graph=g.id,message="Duplicate declaration name in package"}) }; package_symbols[key]=true
    }
    for t in p.types {
        key:=cat(canonical_path(resolve_path(root,t.package_dir)),"::",t.name)
        if package_symbols[key] { append(&diagnostics,Diagnostic{message="Duplicate declaration name in package"}) }; package_symbols[key]=true
    }
    for &g in p.graphs { if g.read_only { continue }; target:=graph_source_filename(&g); found:=false; for dir,index in dirs { if dir==g.package_dir && targets[index]==target { found=true } }; if !found { append(&dirs,g.package_dir); append(&targets,target); append(&packages,g.package_name) } }
    for t in p.types { found:=false; for dir,index in dirs { if dir==t.package_dir && targets[index]=="odviser_generated.odin" { found=true } }; if !found { append(&dirs,t.package_dir); append(&targets,"odviser_generated.odin"); append(&packages,t.package_name) } }
    for dir,di in dirs {
        target:=targets[di]
        file:=Generated_File{path=join_path(root,dir,target),source_merge=target!="odviser_generated.odin"}
        if only_file!="" && !same_source_directory(file.path,only_file) { continue }
        c:=Generator{p=p,line=1,diagnostics=&diagnostics,mappings=&file.mappings,file=file.path}
        prefix,suffix:="",""
        manual_names:=make(map[string]bool); defer delete(manual_names)
        if file.source_merge {
            if _,err:=source_child_path(join_path(root,dir),target); err!="" || !strings.has_suffix(target,".odin") || !path_is_within(root,file.path) { append(&diagnostics,Diagnostic{message="Invalid procedure destination file"}); continue }
            original,err:string
            prefix,suffix,original,err=source_graph_parts(file.path)
            if err!="" { append(&diagnostics,Diagnostic{message=err}); continue }
            file.original_content=original
            manual,parse_error:=parse_source_file(file.path,cat(prefix,suffix))
            if parse_error!="" || manual.pkg_name!=packages[di] { append(&diagnostics,Diagnostic{message="The procedure's destination file must have the same valid package"}); continue }
            for decl in manual.decls { if value,ok:=decl.derived.(^ast.Value_Decl); ok { for name in value.names { manual_names[name_of(name)]=true } } }
            strings.write_string(&c.builder,prefix); c.line=1+strings.count(prefix,"\n")
            emit_line(&c,0,SOURCE_GRAPH_BEGIN)
        } else {
            emit_line(&c,0,"// Generated by Odviser. Edit the graph, then regenerate."); emit_line(&c,0,cat("package ",packages[di])); emit_line(&c,0,"")
        }
        imports:=make(map[string]string); defer delete(imports)
        printed:=make(map[string]bool); defer delete(printed)
        if file.source_merge {
            manual,_:=parse_source_file(file.path,cat(prefix,suffix))
            for imp in manual.imports {
                path,_:=strconv_unquote(imp.relpath.text); alias:=imp.name.text
                if alias=="" { alias=filepath.base(path); if colon:=strings.last_index(alias,":"); colon>=0 { alias=alias[colon+1:] } }
                imports[alias]=path; printed[alias]=true
            }
        }
        for &g in p.graphs { if g.package_dir==dir && graph_source_filename(&g)==target && !g.read_only { for n in g.nodes { if n.kind==.Call && n.import_path!="" {
            previous,ok:=imports[n.import_alias]; if ok && previous!=n.import_path { append(&diagnostics,Diagnostic{graph=g.id,node=n.id,message="Conflicting import aliases"}) }; imports[n.import_alias]=n.import_path
        } } } }
        needs_math:=false; for &g in p.graphs { if g.package_dir!=dir || graph_source_filename(&g)!=target || g.read_only { continue }; for n in g.nodes { if n.kind==.Operator && operator_needs_math(n.operation) { needs_math=true } } }
        if needs_math {
            c.math_alias="vo_math"; suffix:=2
            for {
                conflict:=false; if _,ok:=imports[c.math_alias]; ok { conflict=true }
                if manual_names[c.math_alias] { conflict=true }
                for g in p.graphs { if g.package_dir!=dir { continue }; if g.name==c.math_alias { conflict=true }; for param in g.params { if param.name==c.math_alias { conflict=true } }; for &n in g.nodes { if (is_variable_declaration(&n) || n.kind==.Range) && n.name==c.math_alias { conflict=true } } }
                for t in p.types { if t.package_dir==dir && t.name==c.math_alias { conflict=true } }
                if !conflict { break }; c.math_alias=fmt.aprintf("vo_math_%d",suffix); suffix+=1
            }
            emit_line(&c,0,fmt.aprintf("import %s \"core:math\"",c.math_alias))
        }
        // Collect in graph/node order so output remains deterministic.
        for &g in p.graphs { if g.package_dir==dir && graph_source_filename(&g)==target && !g.read_only { for n in g.nodes { if n.import_path!="" && !printed[n.import_alias] { emit_line(&c,0,fmt.aprintf("import %s %q",n.import_alias,n.import_path)); printed[n.import_alias]=true } } } }
        emit_line(&c,0,"")
        declarations:=make(map[string]bool); defer delete(declarations)
        for name in manual_names { declarations[name]=true }
        for t in p.types { if t.package_dir!=dir || file.source_merge { continue }
            if !valid_identifier(t.name) || declarations[t.name] { append(&diagnostics,Diagnostic{message="Invalid or duplicate type name"}) }; declarations[t.name]=true
            kind:="struct"; if t.kind==.Enum { kind="enum" }; emit_line(&c,0,cat(t.name," :: ",kind," {")); c.indent=1
            for field in t.fields { if !valid_identifier(field.name) || !safe_type(field.type_name) { append(&diagnostics,Diagnostic{message="Invalid struct field"}) }; emit_line(&c,0,cat(field.name,": ",field.type_name,",")) }
            for value in t.values { if !valid_identifier(value) { append(&diagnostics,Diagnostic{message="Invalid enum member"}) }; emit_line(&c,0,cat(value,",")) }
            c.indent=0; emit_line(&c,0,"}"); emit_line(&c,0,"")
        }
        for &g in p.graphs { if g.package_dir!=dir || graph_source_filename(&g)!=target || g.read_only { continue }; c.g=&g
            append(&diagnostics,..validate_graph(&g)[:])
            if declarations[g.name] { issue(&c,0,"Duplicate declaration name") }; declarations[g.name]=true
            names:=make(map[string]bool)
            for param in g.params { if !valid_identifier(param.name) || !safe_type(param.type_name) || names[param.name] { issue(&c,0,"Invalid or duplicate parameter") }; names[param.name]=true }
            for result in g.results { if !safe_type(result.type_name) { issue(&c,0,"Invalid result type") } }; delete(names)
            c.available=make(map[Id]bool); c.variables=make(map[string]string); c.active=make(map[Id]bool)
            c.store_done=make(map[Id]bool); c.executed=make(map[Id]bool); c.bindings=make(map[string]Id)
            for param in g.params { c.variables[param.name]=param.type_name; if root:=scope_by_id(&g,g.root_scope); root!=nil { c.bindings[param.name]=root.entry } }
            append(&file.mappings,Source_Map{file=file.path,line=c.line,last_line=c.line,graph=g.id,node=0})
            emit_line(&c,0,cat(signature_text(&g)," {")); c.indent=1
            if len(validate_graph(&g))==0 { emit_scope(&c,g.root_scope) }
            c.indent=0; emit_line(&c,0,"}"); emit_line(&c,0,"")
            delete(c.available); delete(c.variables); delete(c.active)
            delete(c.store_done); delete(c.executed); delete(c.bindings)
        }
        if file.source_merge { emit_line(&c,0,SOURCE_GRAPH_END); strings.write_string(&c.builder,suffix) }
        file.content=strings.to_string(c.builder); append(&files,file)
    }; return
}
