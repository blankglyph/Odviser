package main

import "base:runtime"
import "core:mem"
import ast "core:odin/ast"
import "core:reflect"
import e "../engine"

Source_Language :: enum { Odin, C, ASM, LD }
Source_Definition :: struct {
    language:Source_Language,
    key,name,kind,detail,docs:string,
    source:e.Source_Location,
    binding_number:int, // One-based occurrence of a local name in its declaration.
}

// Only the Odin resolver needs syntax and type information. Source links,
// tooltips and tab requests retain a language-independent destination.
Odin_Symbol :: struct {
    name,kind,detail,docs:string,
    source:e.Source_Location,
    file:^ast.File,
    entry,object_type:^e.Catalog_Entry,
    type_expr:^ast.Expr,
}

source_definition :: proc(s:Odin_Symbol) -> Source_Definition {
    key:=s.entry.key if s.entry!=nil else ""
    return {language=.Odin,key=key,name=s.name,kind=s.kind,detail=s.detail,docs=s.docs,source=s.source}
}

source_entry_definition :: proc(entry:^e.Catalog_Entry,catalog:^e.Catalog=nil) -> Source_Definition {
    return source_definition(source_entry_symbol(entry,catalog))
}

Source_Links :: struct {
    catalog:^e.Catalog,
    ready,hovered,include_inactive,open_in_tab:bool,
    targets:map[int]Source_Definition,
}

// Build exact token destinations by walking the displayed file. Destinations
// and name lookups borrow the indexed snapshot.
Source_Decl_Name :: struct { offset:int, name:string }
Source_Resolver :: struct {
    catalog:^e.Catalog,
    file:^ast.File,
    navigation:^e.Catalog_Navigation,
    include_inactive:bool,
    declarations:map[Source_Decl_Name]^e.Catalog_Entry,
    locals:[dynamic]Odin_Symbol,
    binding_counts:map[string]int,
    scope_node:^ast.Node,
    targets:^map[int]Source_Definition,
}

source_lookup_name :: proc(r:^Source_Resolver,scope,name:string) -> ^e.Catalog_Entry {
    key:=e.Catalog_Name{scope,name}
    // A nil active entry represents an ambiguity, so only a missing key
    // can fall back to a single inactive declaration.
    if entry,found:=r.navigation.names[key]; found { return entry }
    return r.navigation.inactive_names[key] if r.include_inactive else nil
}

source_lookup_import :: proc(r:^Source_Resolver,file:^ast.File,alias:string) -> (^e.Catalog_Entry,bool) {
    targets,found:=r.navigation.source_imports[{file,alias}]
    return (targets.all if r.include_inactive else targets.active),found
}

source_entry_symbol :: proc(entry:^e.Catalog_Entry,catalog:^e.Catalog=nil) -> Odin_Symbol {
    if entry==nil { return {} }
    if entry.kind!=.Package && !e.ensure_entry_syntax(catalog,entry) { return {} }
    return {name=entry.name,kind=reflect.enum_string(entry.kind),detail=entry.signature,docs=entry.documentation,
            source=entry.source,file=entry.file,entry=entry,type_expr=entry.declared_type}
}

source_named_type :: proc(r:^Source_Resolver,file:^ast.File,expr:^ast.Expr) -> ^e.Catalog_Entry {
    if expr==nil || file==nil { return nil }
    entry:^e.Catalog_Entry
    #partial switch n in expr.derived {
    case ^ast.Ident: entry=source_lookup_name(r,r.navigation.packages[file],n.name)
    case ^ast.Selector_Expr:
        pkg,_:=source_lookup_import(r,file,e.name_of(n.expr))
        if pkg!=nil && n.field!=nil { entry=source_lookup_name(r,pkg.package_path,n.field.name) }
    case ^ast.Pointer_Type: return source_named_type(r,file,n.elem)
    case ^ast.Paren_Expr: return source_named_type(r,file,n.expr)
    }
    if entry!=nil && entry.kind==.Type && e.ensure_entry_syntax(r.catalog,entry) { return entry }
    return nil
}

source_object_type :: proc(r:^Source_Resolver,s:Odin_Symbol) -> ^e.Catalog_Entry {
    if s.object_type!=nil { return s.object_type }
    if s.entry!=nil && s.entry.kind==.Type { return s.entry }
    if s.type_expr!=nil { return source_named_type(r,s.file,s.type_expr) }
    if s.entry!=nil && s.entry.value!=nil {
        if lit,ok:=s.entry.value.derived.(^ast.Comp_Lit); ok { return source_named_type(r,s.file,lit.type) }
    }
    return nil
}

source_field_definition :: proc(file:^ast.File,fields:^ast.Field_List,name,kind:string) -> Odin_Symbol {
    if fields!=nil { for f in fields.list { for ident in f.names {
        if e.name_of(ident)==name {
            return {name=name,kind=kind,detail=e.source_slice(file,f),source=e.location(ident),file=file,type_expr=f.type}
        }
    } } }
    return {}
}

source_member :: proc(r:^Source_Resolver,owner:^e.Catalog_Entry,name:string) -> Odin_Symbol {
    owner:=owner
    // Follow type aliases, with a bound for incomplete or cyclic source.
    for hop:=0; owner!=nil && owner.value!=nil && hop<24; hop+=1 {
        #partial switch n in owner.value.derived {
        case ^ast.Struct_Type: return source_field_definition(owner.file,n.fields,name,"Field")
        case ^ast.Enum_Type:
            for field in n.fields {
                ident:=field
                if pair,ok:=field.derived.(^ast.Field_Value); ok { ident=pair.field }
                if e.name_of(ident)==name { return {name=name,kind="Enum member",detail=e.source_slice(owner.file,field),source=e.location(ident),file=owner.file,object_type=owner} }
            }
            return {}
        }
        owner=source_named_type(r,owner.file,owner.value)
    }
    return {}
}

source_expression_symbol :: proc(r:^Source_Resolver,expr:^ast.Expr) -> Odin_Symbol {
    if expr==nil { return {} }
    #partial switch n in expr.derived {
    case ^ast.Ident:
        if n.name=="_" { return {} }
        for i:=len(r.locals)-1;i>=0;i-=1 { if r.locals[i].name==n.name { return r.locals[i] } }
        if pkg,ok:=source_lookup_import(r,r.file,n.name); ok { return source_entry_symbol(pkg) }
        return source_entry_symbol(source_lookup_name(r,r.navigation.packages[r.file],n.name),r.catalog)
    case ^ast.Selector_Expr:
        if n.field==nil { return {} }
        base:=source_expression_symbol(r,n.expr)
        if base.entry!=nil && base.entry.kind==.Package {
            return source_entry_symbol(source_lookup_name(r,base.entry.package_path,n.field.name),r.catalog)
        }
        return source_member(r,source_object_type(r,base),n.field.name)
    case ^ast.Comp_Lit: return {object_type=source_named_type(r,r.file,n.type)}
    case ^ast.Paren_Expr: return source_expression_symbol(r,n.expr)
    case ^ast.Deref_Expr: return source_expression_symbol(r,n.expr)
    case ^ast.Index_Expr:
        base:=source_expression_symbol(r,n.expr)
        shape:=base.type_expr
        file:=base.file
        if owner:=source_object_type(r,base); owner!=nil { shape=owner.value; file=owner.file }
        if shape!=nil {
            #partial switch t in shape.derived {
            case ^ast.Array_Type: return {file=file,type_expr=t.elem}
            case ^ast.Dynamic_Array_Type: return {file=file,type_expr=t.elem}
            case ^ast.Map_Type: return {file=file,type_expr=t.value}
            }
        }
    case ^ast.Unary_Expr:
        if n.op.text=="&" { return source_expression_symbol(r,n.expr) }
    case ^ast.Call_Expr:
        callee:=source_expression_symbol(r,n.expr).entry
        if callee!=nil && callee.kind==.Type { return {object_type=callee} }
        if callee!=nil && callee.value!=nil {
            if p,ok:=callee.value.derived.(^ast.Proc_Lit); ok && p.type.results!=nil && len(p.type.results.list)==1 {
                return {object_type=source_named_type(r,callee.file,p.type.results.list[0].type)}
            }
        }
    }
    return {}
}

// Odin permits a leading dot when a value's enum type is known from context.
source_walk_value :: proc(v:^ast.Visitor,expr:^ast.Expr,expected:^e.Catalog_Entry) {
    if expr==nil { return }
    if sel,ok:=expr.derived.(^ast.Implicit_Selector_Expr); ok && sel.field!=nil {
        r:=(^Source_Resolver)(v.data)
        member:=source_member(r,expected,sel.field.name)
        if member.kind=="Enum member" { source_record(r,sel.field,member) }
        return
    }
    ast.walk(v,expr)
}

source_record :: proc(r:^Source_Resolver,expr:^ast.Expr,s:Odin_Symbol) {
    if expr!=nil && s.file!=nil && s.source.line>0 { r.targets^[expr.pos.offset]=source_definition(s) }
}

source_bind :: proc(r:^Source_Resolver,ident:^ast.Expr,kind,detail:string,t:^ast.Expr=nil,object:^e.Catalog_Entry=nil) {
    name:=e.name_of(ident); if name=="" || name=="_" { return }
    s:=Odin_Symbol{name=name,kind=kind,detail=detail,file=r.file,source=e.location(ident),type_expr=t,object_type=object}
    append(&r.locals,s)
    // Identical names in nested scopes need distinct documentation. Number
    // the defining tokens only, so adding a use or a comment cannot move it.
    r.binding_counts[name]+=1
    d:=source_definition(s)
    d.binding_number=r.binding_counts[name]
    r.targets^[ident.pos.offset]=d
}

source_bind_parameters :: proc(v:^ast.Visitor,p:^ast.Proc_Type) {
    if p==nil { return }
    r:=(^Source_Resolver)(v.data)
    for list,index in ([]^ast.Field_List{p.params,p.results}) { if list!=nil { for field in list.list {
        ast.walk(v,field.type); ast.walk(v,field.default_value)
        for ident in field.names { source_bind(r,ident,"Parameter" if index==0 else "Result",e.source_slice(r.file,field),field.type) }
    } } }
}

source_definition_visit :: proc(v:^ast.Visitor,node:^ast.Node) -> ^ast.Visitor {
    if node==nil { return nil }
    r:=(^Source_Resolver)(v.data)
    if node!=r.scope_node {
        #partial switch _ in node.derived {
        case ^ast.Block_Stmt,^ast.Proc_Lit,^ast.Proc_Type,^ast.If_Stmt,^ast.For_Stmt,^ast.Range_Stmt,^ast.Inline_Range_Stmt,^ast.Switch_Stmt,^ast.Type_Switch_Stmt,^ast.Case_Clause:
            old,count:=r.scope_node,len(r.locals)
            r.scope_node=node; ast.walk(v,node); r.scope_node=old
            resize(&r.locals,count); return nil
        }
    }
    #partial switch n in node.derived {
    case ^ast.Comment_Group,^ast.Attribute,^ast.Branch_Stmt,^ast.Implicit_Selector_Expr,^ast.Poly_Type: return nil
    case ^ast.Value_Decl:
        ast.walk(v,n.type)
        expected:=source_named_type(r,r.file,n.type)
        for value in n.values { source_walk_value(v,value,expected) }
        for ident,i in n.names {
            if entry:=r.declarations[{n.pos.offset,e.name_of(ident)}]; entry!=nil {
                if entry.foreign_role==.Variable && r.catalog.ld_index!=nil {
                    defs:=r.catalog.ld_index.bindings[{entry.source,entry.name}]
                    if len(defs)==1 { r.targets^[ident.pos.offset]=ld_source_definition(&r.catalog.ld_index.symbols[defs[0]]) }
                    continue
                }
                if entry.foreign_role==.Binding {
                    if dest,ok:=binding_destination(r.catalog,foreign_sites(r.catalog,entry.source)); ok {
                        r.targets^[ident.pos.offset]=dest
                    }
                    continue
                }
                source_record(r,ident,source_entry_symbol(entry)); continue
            }
            object:^e.Catalog_Entry
            if n.type==nil && i<len(n.values) { object=source_object_type(r,source_expression_symbol(r,n.values[i])) }
            kind:="Variable" if n.is_mutable else "Constant"
            source_bind(r,ident,kind,e.source_slice(r.file,n),n.type,object)
        }
        return nil
    case ^ast.Assign_Stmt:
        if n.op.kind==.In {
            for rhs in n.rhs { ast.walk(v,rhs) }
            for ident in n.lhs { source_bind(r,ident,"Switch variable",e.name_of(ident)) }
            return nil
        }
        for lhs in n.lhs { ast.walk(v,lhs) }
        for rhs,i in n.rhs {
            expected:^e.Catalog_Entry
            if i<len(n.lhs) { expected=source_object_type(r,source_expression_symbol(r,n.lhs[i])) }
            source_walk_value(v,rhs,expected)
        }
        return nil
    case ^ast.Binary_Expr:
        if n.right==nil { ast.walk(v,n.left); return nil }
        if _,ok:=n.right.derived.(^ast.Implicit_Selector_Expr); ok {
            ast.walk(v,n.left); source_walk_value(v,n.right,source_object_type(r,source_expression_symbol(r,n.left))); return nil
        }
    case ^ast.Proc_Type: source_bind_parameters(v,n); return nil
    case ^ast.Proc_Lit:
        source_bind_parameters(v,n.type); for expr in n.where_clauses { ast.walk(v,expr) }; ast.walk(v,n.body)
        return nil
    case ^ast.Range_Stmt:
        ast.walk(v,n.init); ast.walk(v,n.expr)
        for ident in n.vals { source_bind(r,ident,"Loop variable",e.name_of(ident)) }
        ast.walk(v,n.body); return nil
    case ^ast.Inline_Range_Stmt:
        for arg in n.args { ast.walk(v,arg) }; ast.walk(v,n.expr)
        for ident in ([]^ast.Expr{n.val0,n.val1}) { source_bind(r,ident,"Loop variable",e.name_of(ident)) }
        ast.walk(v,n.body); return nil
    case ^ast.Field:
        for ident in n.names {
            source_record(r,ident,{name=e.name_of(ident),kind="Field",detail=e.source_slice(r.file,n),source=e.location(ident),file=r.file})
        }
        ast.walk(v,n.type); ast.walk(v,n.default_value); return nil
    case ^ast.Field_Value: ast.walk(v,n.value); return nil
    case ^ast.Enum_Type:
        ast.walk(v,n.base_type)
        for field in n.fields {
            ident:=field
            if pair,ok:=field.derived.(^ast.Field_Value); ok { ident=pair.field; ast.walk(v,pair.value) }
            source_record(r,ident,{name=e.name_of(ident),kind="Enum member",detail=e.source_slice(r.file,field),source=e.location(ident),file=r.file})
        }
        return nil
    case ^ast.Comp_Lit:
        ast.walk(v,n.type)
        owner:=source_named_type(r,r.file,n.type)
        for el in n.elems {
            if pair,ok:=el.derived.(^ast.Field_Value); ok {
                if name:=e.name_of(pair.field); name!="" { source_record(r,pair.field,source_member(r,owner,name)) } else { ast.walk(v,pair.field) }
            }
            ast.walk(v,el)
        }
        return nil
    case ^ast.Call_Expr:
        ast.walk(v,n.expr)
        callee:=source_expression_symbol(r,n.expr).entry
        for arg in n.args {
            if pair,ok:=arg.derived.(^ast.Field_Value); ok && callee!=nil && callee.value!=nil {
                if p,ok:=callee.value.derived.(^ast.Proc_Lit); ok {
                    source_record(r,pair.field,source_field_definition(callee.file,p.type.params,e.name_of(pair.field),"Parameter"))
                }
            }
            ast.walk(v,arg)
        }
        return nil
    case ^ast.Selector_Expr:
        ast.walk(v,n.expr); source_record(r,n.field,source_expression_symbol(r,n)); return nil
    case ^ast.Ident: source_record(r,n,source_expression_symbol(r,n)); return nil
    }
    return v
}

build_source_links :: proc(c:^e.Catalog,content:Source_Content,targets:^map[int]Source_Definition,include_inactive:=false) {
    if c==nil || !content.available { return }
    if e.ld_source_path(content.file) {
        if src:=e.ld_source(c,content.file); content.whole_file && src!=nil && src.text==content.text {
            build_ld_source_links(c,src,targets)
        }
        return
    }
    if e.asm_source_path(content.file) {
        if src:=e.asm_source(c,content.file); content.whole_file && src!=nil && src.text==content.text {
            build_asm_source_links(c,src,targets)
        }
        return
    }
    if src:=e.c_source(c,content.file); src!=nil {
        if content.whole_file && !src.inconsistent && src.text==content.text {
            build_c_source_links(c,src,targets)
        }
        return
    }
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena,block_allocator=runtime.default_context().allocator,array_allocator=runtime.default_context().allocator)
    defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    fallback:e.Catalog_Navigation
    navigation:=&c.navigation
    if navigation.active==nil { fallback=e.catalog_navigation(c); navigation=&fallback }
    file:=navigation.files[content.file]
    if file==nil { for f in c.files { if same_path(f.fullpath,content.file) { file=f; break } } }
    start:=content.first_offset
    if file==nil || start<0 || start+len(content.text)>len(file.src) || file.src[start:start+len(content.text)]!=content.text ||
       content.whole_file && len(content.text)!=len(file.src) { return }
    if !e.ensure_file_syntax(c,file) { return }
    r:=Source_Resolver{file=file,targets=targets,catalog=c,navigation=navigation,include_inactive=include_inactive}
    for entry in navigation.file_entries[file] {
        #partial switch entry.kind {
        case .Package: continue
        case .Import:
            candidates:=navigation.source_import_sites[entry.source]
            pkg:=candidates.all if include_inactive else candidates.active
            if pkg==nil { continue }
            for imp in file.imports { if imp.pos.offset==entry.source.offset {
                dest:=source_entry_definition(pkg)
                targets^[imp.relpath.pos.offset]=dest
                if imp.name.text!="" { targets^[imp.name.pos.offset]=dest }
                break
            } }
        case: r.declarations[{entry.source.offset,entry.name}]=entry
        }
    }
    v:=ast.Visitor{visit=source_definition_visit,data=&r}
    for declaration in file.decls {
        if len(r.binding_counts)>0 { clear(&r.binding_counts) }
        ast.walk(&v,declaration)
    }
}
