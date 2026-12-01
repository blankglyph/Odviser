package engine

// The Visual Code root is one callable interface. Its implementation is only
// expanded after entering the procedure, so declaration relationships never
// become part of this graph.
procedure_root_projection :: proc(entry:^Catalog_Entry) -> Graph {
    if entry==nil || entry.kind!=.Procedure { return Graph{read_only=true,zoom=1} }
    p:=new_project()
    g:=Graph{id=new_id(&p),name=entry.name,package_dir=entry.package_path,package_name=entry.package_name,root_scope=new_id(&p),zoom=1,read_only=true}
    node:=Node{id=new_id(&p),scope=g.root_scope,kind=.Call,position={0,0},name=entry.name,value=entry.signature,callee=entry.key,source=entry.source,type_name="Procedure",operation="Visual Code",import_alias=entry.package_name}
    for param in entry.params {
        item:=param; item.id=new_id(&p); append(&g.params,item)
        add_socket(&p,&node.inputs,param.name,param.type_name,.Value)
    }
    for result in entry.results {
        item:=result; item.id=new_id(&p); append(&g.results,item)
        add_socket(&p,&node.outputs,result.name,result.type_name,.Value)
    }
    append(&g.nodes,node)
    append(&g.scopes,Scope{id=g.root_scope,entry=node.id,name=entry.name})
    return g
}
