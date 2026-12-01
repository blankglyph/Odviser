package engine

import "core:fmt"
import "core:strings"
import ast "core:odin/ast"
import tokenizer "core:odin/tokenizer"

Import_Description :: struct {
    alias,path,effective_alias:string,
    source,alias_source,path_source:Source_Location,
    required,using_import:bool,
    required_sources:[dynamic]Source_Location,
}

// Import names are file-local. The default comes from the path, even when
// the collection has not been configured or the package has not been indexed.
import_default_alias :: proc(path:string) -> string {
    path:=strings.trim_right(path,"/\\")
    if colon:=strings.last_index(path,":"); colon>=0 { path=path[colon+1:] }
    if slash:=strings.last_index_any(path,"/\\"); slash>=0 { path=path[slash+1:] }
    return path
}
import_effective_alias :: proc(alias,path:string) -> string { if alias!="" { return alias }; return import_default_alias(path) }

describe_import :: proc(entry:^Catalog_Entry) -> Import_Description {
    result:Import_Description
    if entry==nil || entry.kind!=.Import || entry.file==nil { return result }
    for imp in entry.file.imports { if imp.pos.offset==entry.source.offset {
        result.alias=imp.name.text; result.path,_=strconv_unquote(imp.relpath.text)
        result.effective_alias=import_effective_alias(result.alias,result.path)
        result.source=entry.source; result.using_import=imp.is_using
        result.alias_source={file=entry.source.file,offset=imp.name.pos.offset,end_offset=imp.name.pos.offset+len(imp.name.text)}
        result.path_source={file=entry.source.file,offset=imp.relpath.pos.offset,end_offset=imp.relpath.pos.offset+len(imp.relpath.text)}
        for attribute in imp.attributes { for elem,index in attribute.elems { if name_of(elem)=="require" {
            result.required=true
            span:=location(attribute)
            if len(attribute.elems)>1 {
                span=location(elem)
                if index+1<len(attribute.elems) { span.end_offset=attribute.elems[index+1].pos.offset }
                else { span.offset=attribute.elems[index-1].end.offset }
            }
            append(&result.required_sources,span)
        } } }
        break
    } }
    return result
}

import_definition_projection :: proc(entry:^Catalog_Entry,description:^Import_Description) -> Graph {
    p:=new_project(); p.next_id=1
    g:=Graph{id=new_id(&p),name="Import",read_only=true,zoom=1}
    g.root_scope=new_id(&p); append(&g.scopes,Scope{id=g.root_scope,name="Import"})
    append(&g.nodes,Node{id=new_id(&p),scope=g.root_scope,kind=.ImportDefinition,name=description.effective_alias,import_alias=description.alias,import_path=description.path,callee=entry.key,source=entry.source,size={SOURCE_NODE_WIDTH,336}})
    return g
}

import_fields_error :: proc(alias,path:string) -> string {
    if alias!="" && alias!="_" && !valid_identifier(alias) { return "Enter an Odin alias, _ for no namespace, or leave it empty for the default." }
    if path=="" || path!=strings.trim_space(path) { return "Enter an import path without surrounding quotes or whitespace." }
    for c in path { if c<32 || strings.contains_rune("\\\"'`!#$%&()*,;<=>?[]^{|}",c) { return "Import paths cannot contain control characters or reserved path characters." } }
    if strings.count(path,":")>1 { return "An import path has at most one collection prefix." }
    if colon:=strings.index(path,":"); colon>=0 {
        if !valid_identifier(path[:colon]) || colon==len(path)-1 { return "Use collection:package for a collection import." }
    }
    effective:=import_effective_alias(alias,path)
    if effective!="_" && !valid_identifier(effective) { return "This path needs an explicit, valid import alias." }
    return ""
}

// Alias refactoring follows lexical scopes rather than replacing text. It
// leaves comments, strings, member labels, and shadowing locals untouched.
Import_Reference_Edit :: struct {
    old_alias,new_alias:string,
    locals:map[string]bool,
    edits:^[dynamic]Type_Source_Edit,
    error:^string,
}
walk_import_reference :: proc(data:^Import_Reference_Edit,node:^ast.Node) { if node!=nil { v:=ast.Visitor{visit=import_reference_visit,data=data}; ast.walk(&v,node) } }
import_reference_child :: proc(data:^Import_Reference_Edit) -> Import_Reference_Edit {
    child:=data^; child.locals=make(map[string]bool)
    for name,bound in data.locals { child.locals[name]=bound }; return child
}
scoped_import_reference :: proc(data:^Import_Reference_Edit,node:^ast.Node) { child:=import_reference_child(data); defer delete(child.locals); walk_import_reference(&child,node) }
import_reference_visit :: proc(v:^ast.Visitor,node:^ast.Node) -> ^ast.Visitor {
    if node==nil { return nil }; data:=cast(^Import_Reference_Edit)v.data
    #partial switch n in node.derived {
    case ^ast.Comment_Group,^ast.Import_Decl,^ast.Foreign_Import_Decl,^ast.Package_Decl,^ast.Implicit_Selector_Expr,^ast.Branch_Stmt: return nil
    case ^ast.Ident:
        if n.name==data.old_alias && !data.locals[n.name] {
            if data.locals[data.new_alias] { data.error^="The new alias would be shadowed at an existing use. Choose another alias." }
            else { append(data.edits,Type_Source_Edit{location(n),data.new_alias}) }
        }; return nil
    case ^ast.Selector_Expr: walk_import_reference(data,n.expr); return nil
    case ^ast.Field: walk_import_reference(data,n.type); walk_import_reference(data,n.default_value); return nil
    case ^ast.Field_Value:
        if name_of(n.field)=="" { walk_import_reference(data,n.field) }; walk_import_reference(data,n.value); return nil
    case ^ast.Block_Stmt:
        child:=import_reference_child(data); defer delete(child.locals)
        // Immutable declarations are visible throughout their block.
        for stmt in n.stmts { if decl,ok:=stmt.derived.(^ast.Value_Decl); ok && !decl.is_mutable { for name in decl.names { child.locals[name_of(name)]=true } } }
        for stmt in n.stmts { walk_import_reference(&child,stmt) }; return nil
    case ^ast.Value_Decl:
        walk_import_reference(data,n.type); for value in n.values { walk_import_reference(data,value) }
        for name in n.names { data.locals[name_of(name)]=true }; return nil
    case ^ast.Proc_Lit:
        child:=import_reference_child(data); defer delete(child.locals)
        walk_import_reference(&child,n.type)
        for list in ([]^ast.Field_List{n.type.params,n.type.results}) { if list!=nil { for field in list.list { for name in field.names { child.locals[name_of(name)]=true } } } }
        walk_import_reference(&child,n.body); for clause in n.where_clauses { walk_import_reference(&child,clause) }; return nil
    case ^ast.If_Stmt:
        child:=import_reference_child(data); defer delete(child.locals)
        walk_import_reference(&child,n.init); walk_import_reference(&child,n.cond); scoped_import_reference(&child,n.body); scoped_import_reference(&child,n.else_stmt); return nil
    case ^ast.For_Stmt:
        child:=import_reference_child(data); defer delete(child.locals)
        walk_import_reference(&child,n.init); walk_import_reference(&child,n.cond); walk_import_reference(&child,n.post); walk_import_reference(&child,n.body); return nil
    case ^ast.Range_Stmt:
        child:=import_reference_child(data); defer delete(child.locals)
        walk_import_reference(&child,n.init); walk_import_reference(&child,n.expr); for name in n.vals { child.locals[name_of(name)]=true }; walk_import_reference(&child,n.body); return nil
    case ^ast.Inline_Range_Stmt:
        child:=import_reference_child(data); defer delete(child.locals)
        walk_import_reference(&child,n.expr); child.locals[name_of(n.val0)]=true; child.locals[name_of(n.val1)]=true; walk_import_reference(&child,n.body); return nil
    case ^ast.Switch_Stmt:
        child:=import_reference_child(data); defer delete(child.locals)
        walk_import_reference(&child,n.init); walk_import_reference(&child,n.cond); walk_import_reference(&child,n.body); return nil
    case ^ast.Type_Switch_Stmt:
        child:=import_reference_child(data); defer delete(child.locals)
        if tag,ok:=n.tag.derived.(^ast.Assign_Stmt); ok {
            for expr in tag.rhs { walk_import_reference(&child,expr) }
            for name in tag.lhs { child.locals[name_of(name)]=true }
        } else { walk_import_reference(&child,n.tag) }
        walk_import_reference(&child,n.body); return nil
    case ^ast.Case_Clause:
        child:=import_reference_child(data); defer delete(child.locals)
        for expr in n.list { walk_import_reference(&child,expr) }; for stmt in n.body { walk_import_reference(&child,stmt) }; return nil
    case ^ast.When_Stmt:
        walk_import_reference(data,n.cond); scoped_import_reference(data,n.body); scoped_import_reference(data,n.else_stmt); return nil
    }
    return v
}

// Authored graph type/default expressions store package qualifiers as text.
// Tokenization avoids changing string literals, comments, or member names.
renamed_import_qualifiers :: proc(text,old_alias,new_alias:string) -> string {
    if old_alias==new_alias || text=="" { return text }
    lexer:tokenizer.Tokenizer; tokenizer.init(&lexer,text,"",nil)
    tokens:=make([dynamic]tokenizer.Token,allocator=context.temp_allocator)
    for { token:=tokenizer.scan(&lexer); if token.kind==.EOF { break }; if token.kind!=.Comment { append(&tokens,token) } }
    builder:strings.Builder; cursor:=0
    for token,index in tokens {
        if token.kind!=.Ident || token.text!=old_alias || index+1>=len(tokens) || tokens[index+1].kind!=.Period || index>0 && tokens[index-1].kind==.Period { continue }
        strings.write_string(&builder,text[cursor:token.pos.offset]); strings.write_string(&builder,new_alias); cursor=token.pos.offset+len(token.text)
    }
    if cursor==0 { return text }; strings.write_string(&builder,text[cursor:]); return strings.to_string(builder)
}

edited_import_source :: proc(original:string,description:^Import_Description,alias,path:string,required:bool) -> (text,err:string) {
    if err=import_fields_error(alias,path); err!="" { return }
    file,parse_error:=parse_source_file(description.source.file,original); if parse_error!="" { return "",parse_error }
    if description.using_import { return "","This compiler does not support using import; edit it in source first." }
    effective:=import_effective_alias(alias,path)
    for imp in file.imports {
        if imp.pos.offset==description.source.offset { continue }
        other_path,_:=strconv_unquote(imp.relpath.text)
        if effective!="_" && import_effective_alias(imp.name.text,other_path)==effective { return "","An import with that alias already exists in this file." }
    }
    edits:=make([dynamic]Type_Source_Edit,allocator=context.temp_allocator)
    if alias!=description.alias {
        replacement:=alias; if description.alias=="" && alias!="" { replacement=cat(alias," ") }
        append(&edits,Type_Source_Edit{description.alias_source,replacement})
    }
    if path!=description.path { append(&edits,Type_Source_Edit{description.path_source,fmt.aprintf("%q",path)}) }
    if required!=description.required {
        if required {
            newline:="\n"; if strings.contains(original,"\r\n") { newline="\r\n" }
            at:=description.source.offset; append(&edits,Type_Source_Edit{{offset=at,end_offset=at},cat("@(require)",newline)})
        } else {
            for span in description.required_sources { append(&edits,Type_Source_Edit{span,""}) }
        }
    }
    if effective!=description.effective_alias && description.effective_alias!="_" {
        ref:=Import_Reference_Edit{old_alias=description.effective_alias,new_alias=effective,locals=make(map[string]bool),edits=&edits,error=&err}; defer delete(ref.locals)
        for decl in file.decls { if value,ok:=decl.derived.(^ast.Value_Decl); ok { for name in value.names { ref.locals[name_of(name)]=true } } }
        if effective!="_" && ref.locals[effective] { return "","The alias conflicts with a declaration in this file." }
        before:=len(edits)
        for decl in file.decls { walk_import_reference(&ref,decl) }
        if err!="" { return "",err }
        if effective=="_" && len(edits)>before { return "","This import is used by name. Remove its named uses before choosing _." }
    }
    for i in 1..<len(edits) { for j:=i;j>0 && edits[j].source.offset<edits[j-1].source.offset;j-=1 { edits[j],edits[j-1]=edits[j-1],edits[j] } }
    builder:strings.Builder; cursor:=0
    for edit in edits {
        start,end:=edit.source.offset,edit.source.end_offset
        if start<cursor || start<0 || end<start || end>len(original) { return "","The import source range is unavailable. Refresh before editing." }
        strings.write_string(&builder,original[cursor:start]); strings.write_string(&builder,edit.text); cursor=end
    }
    strings.write_string(&builder,original[cursor:]); text=strings.to_string(builder)
    _,err=parse_source_file(description.source.file,text)
    if err!="" { return "",cat("Invalid import. ",err) }; return
}
