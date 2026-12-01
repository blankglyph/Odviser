package engine

import "core:strings"
import ast "core:odin/ast"

Type_Member :: struct {
    name,type_name,value:string,
    name_source,type_source,value_source:Source_Location,
    enum_value:bool,
}
Type_Description :: struct {
    name,kind,detail:string,
    source,name_source:Source_Location,
    members:[dynamic]Type_Member,
    values:bool,
}

type_member :: proc(file:^ast.File,name,type_expr,value:^ast.Expr) -> Type_Member {
    return {name=source_slice(file,name),type_name=source_slice(file,type_expr),value=source_slice(file,value),name_source=location(name),type_source=location(type_expr),value_source=location(value)}
}

describe_type :: proc(entry:^Catalog_Entry) -> Type_Description {
    if entry==nil || entry.kind!=.Type { return {} }
    result:=Type_Description{name=entry.name,kind="Alias",source=entry.source}
    file:=entry.file
    if file==nil { return result }
    for decl in file.decls { if value,ok:=decl.derived.(^ast.Value_Decl); ok {
        if decl.pos.offset!=entry.source.offset { continue }
        for name in value.names { if name_of(name)==entry.name { result.name_source=location(name); break } }
    } }
    if entry.value==nil { return result }
    #partial switch value in entry.value.derived {
    case ^ast.Struct_Type:
        result.kind="Struct"; if value.is_raw_union { result.kind="Raw Union" }
        if value.fields!=nil { for field in value.fields.list {
            for name in field.names { append(&result.members,type_member(file,name,field.type,nil)) }
        } }
    case ^ast.Enum_Type:
        result.kind="Enum"; result.values=true
        if value.base_type!=nil { result.detail=cat("Underlying type: ",source_slice(file,value.base_type)) }
        for field in value.fields {
            name,assigned:=field,cast(^ast.Expr)nil
            if pair,ok:=field.derived.(^ast.Field_Value); ok { name=pair.field; assigned=pair.value }
            member:=type_member(file,name,nil,assigned); member.enum_value=true
            member.value_source=location(field); member.value_source.offset=name.end.offset
            append(&result.members,member)
        }
    case ^ast.Union_Type:
        result.kind="Union"
        for variant in value.variants { append(&result.members,type_member(file,nil,variant,nil)) }
    case ^ast.Bit_Field_Type:
        result.kind="Bit Field"; result.values=true; result.detail=cat("Backing type: ",source_slice(file,value.backing_type))
        for field in value.fields { append(&result.members,type_member(file,field.name,field.type,field.bit_size)) }
    case ^ast.Proc_Type:
        result.kind="Procedure Type"
        for fields,index in ([]^ast.Field_List{value.params,value.results}) {
            if fields==nil { continue }
            for field in fields.list {
                if len(field.names)==0 {
                    member:=type_member(file,nil,field.type,nil); member.name="Result"; if index==0 { member.name="Input" }; append(&result.members,member)
                } else { for name in field.names { append(&result.members,type_member(file,name,field.type,nil)) } }
            }
        }
    case ^ast.Map_Type:
        result.kind="Map"
        key:=type_member(file,nil,value.key,nil); key.name="Key"; append(&result.members,key)
        item:=type_member(file,nil,value.value,nil); item.name="Value"; append(&result.members,item)
    case ^ast.Array_Type:
        result.kind="Array"; if value.len==nil { result.kind="Slice" }
        member:=type_member(file,nil,entry.value,nil); member.name="Definition"; append(&result.members,member)
    case ^ast.Dynamic_Array_Type,^ast.Fixed_Capacity_Dynamic_Array_Type: result.kind="Dynamic Array"
    case ^ast.Pointer_Type,^ast.Multi_Pointer_Type: result.kind="Pointer"
    case ^ast.Distinct_Type: result.kind="Distinct"
    case ^ast.Bit_Set_Type: result.kind="Bit Set"
    case ^ast.Matrix_Type: result.kind="Matrix"
    case ^ast.Helper_Type: result.kind="Type"
    case: result.kind="Alias"
    }
    if len(result.members)==0 && result.kind!="Struct" && result.kind!="Raw Union" && result.kind!="Enum" && result.kind!="Union" && result.kind!="Bit Field" {
        member:=type_member(file,nil,entry.value,nil); member.name="Definition"; append(&result.members,member)
    }
    return result
}

type_definition_projection :: proc(entry:^Catalog_Entry,description:^Type_Description) -> Graph {
    if entry==nil || entry.kind!=.Type { return Graph{read_only=true,zoom=1} }
    p:=new_project(); g:=Graph{id=new_id(&p),name=entry.name,package_dir=entry.package_path,package_name=entry.package_name,root_scope=new_id(&p),zoom=1,read_only=true}
    node:=Node{id=new_id(&p),scope=g.root_scope,kind=.TypeDefinition,name=entry.name,type_name=description.kind,callee=entry.key,source=entry.source,size={SOURCE_NODE_WIDTH,180+f32(min(8,max(1,len(description.members))))*28}}
    append(&g.nodes,node); append(&g.scopes,Scope{id=g.root_scope,entry=node.id,name=entry.name})
    return g
}

Type_Source_Edit :: struct { source:Source_Location, text:string }

type_definition_type_ast :: proc(expr:^ast.Expr,depth:=0) -> bool {
    if expr==nil || depth>64 { return false }
    #partial switch value in expr.derived {
    case ^ast.Ident: return value.name!="true" && value.name!="false" && value.name!="nil"
    case ^ast.Selector_Expr: return literal_name_chain(expr)
    case ^ast.Paren_Expr: return type_definition_type_ast(value.expr,depth+1)
    case ^ast.Pointer_Type: return type_definition_type_ast(value.elem,depth+1)
    case ^ast.Multi_Pointer_Type: return type_definition_type_ast(value.elem,depth+1)
    case ^ast.Array_Type: return type_definition_type_ast(value.elem,depth+1)
    case ^ast.Dynamic_Array_Type: return type_definition_type_ast(value.elem,depth+1)
    case ^ast.Fixed_Capacity_Dynamic_Array_Type: return type_definition_type_ast(value.elem,depth+1)
    case ^ast.Map_Type: return type_definition_type_ast(value.key,depth+1) && type_definition_type_ast(value.value,depth+1)
    case ^ast.Distinct_Type: return type_definition_type_ast(value.type,depth+1)
    case ^ast.Helper_Type: return type_definition_type_ast(value.type,depth+1)
    case ^ast.Poly_Type: return true
    case ^ast.Relative_Type: return type_definition_type_ast(value.type,depth+1)
    case ^ast.Call_Expr: return literal_name_chain(value.expr)
    case ^ast.Proc_Type,^ast.Struct_Type,^ast.Union_Type,^ast.Enum_Type,^ast.Bit_Field_Type,^ast.Bit_Set_Type,^ast.Matrix_Type,^ast.Typeid_Type: return true
    }
    return false
}

type_definition_type_text_error :: proc(text:string) -> string {
    prefix:="package type_cell\nvalue: "
    file,err:=parse_source_file("type-cell.odin",cat(prefix,text,"\n"))
    if err!="" || len(file.decls)!=1 { return "Enter one valid Odin type." }
    declaration,ok:=file.decls[0].derived.(^ast.Value_Decl)
    if !ok || len(declaration.names)!=1 || len(declaration.values)!=0 || declaration.type==nil || !type_definition_type_ast(declaration.type) { return "Enter one valid Odin type." }
    end:=declaration.type.end.offset-len(prefix)
    if end<0 || end>len(text) || strings.trim_space(text[end:])!="" { return "Enter one valid Odin type." }
    return ""
}

// Replace only edited tokens; field tags, defaults, comments, directives and
// the source around this declaration retain their original spelling.
edited_type_source :: proc(original:string,description:^Type_Description,name:string,members:[]Type_Member) -> (text,err:string) {
    if !valid_identifier(name) { return "","Enter a valid type name." }
    if len(members)!=len(description.members) { return "","The member list no longer matches this declaration." }
    edits:=make([dynamic]Type_Source_Edit,allocator=context.temp_allocator)
    if name!=description.name { append(&edits,Type_Source_Edit{description.name_source,name}) }
    names:=make(map[string]bool,context.temp_allocator)
    for member,index in members {
        previous:=description.members[index]
        if previous.name_source.end_offset>previous.name_source.offset {
            if member.name!="_" && !valid_identifier(member.name) { return "","Enter valid member names." }
            if member.name!="_" && names[member.name] { return "","Member names must be unique." }; names[member.name]=true
            if member.name!=previous.name { append(&edits,Type_Source_Edit{previous.name_source,member.name}) }
        }
        if previous.type_source.end_offset>previous.type_source.offset && member.type_name!=previous.type_name {
            if strings.trim_space(member.type_name)=="" { return "","Enter a member type." }
            if type_error:=type_definition_type_text_error(member.type_name); type_error!="" { return "",type_error }
            append(&edits,Type_Source_Edit{previous.type_source,member.type_name})
        }
        if member.value!=previous.value {
            value:=member.value
            if previous.enum_value { if value!="" { value=cat(" = ",value) } }
            else if previous.value_source.end_offset<=previous.value_source.offset { return "","This member has no editable value." }
            append(&edits,Type_Source_Edit{previous.value_source,value})
        }
    }
    // Few edits per declaration; insertion sort also detects shared type spans.
    for i in 1..<len(edits) { for j:=i;j>0 && edits[j].source.offset<edits[j-1].source.offset;j-=1 { edits[j],edits[j-1]=edits[j-1],edits[j] } }
    builder:strings.Builder; cursor:=0
    for edit,index in edits {
        start,end:=edit.source.offset,edit.source.end_offset
        if start<description.source.offset || end>description.source.end_offset || start<0 || end<start || end>len(original) { return "","The declaration's source range is unavailable." }
        if index>0 && edit.source==edits[index-1].source && edit.text==edits[index-1].text { continue }
        if start<cursor { return "","Names sharing one type must use the same type value." }
        strings.write_string(&builder,original[cursor:start]); strings.write_string(&builder,edit.text); cursor=end
    }
    strings.write_string(&builder,original[cursor:]); text=strings.to_string(builder)
    _,err=parse_source_file(description.source.file,text)
    if err!="" { return "",cat("Invalid type definition. ",err) }
    return
}
