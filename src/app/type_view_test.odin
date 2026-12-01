package main

import "core:mem"
import "core:strings"
import "core:testing"
import ast "core:odin/ast"
import e "../engine"
import ui "../ui"

type_view_test_entry :: proc(t:^testing.T,source,name:string) -> e.Catalog_Entry {
    file,err:=e.parse_source_file("type_fixture.odin",source)
    testing.expectf(t,err=="","Fixture parses: %s",err)
    if err!="" { return {} }
    for decl in file.decls { if value,ok:=decl.derived.(^ast.Value_Decl); ok {
        for expr in value.names { if e.name_of(expr)==name {
            return e.Catalog_Entry{key=name,name=name,kind=.Type,source=e.location(value),file=file,value=value.values[0],package_path=".",package_name="type_fixture",project_source=true,active=true}
        } }
    } }
    testing.expectf(t,false,"Fixture contains %s",name); return {}
}

@test
type_view_describes_struct_enum_union_and_alias_members :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    source:="package type_fixture\nRecord :: struct { x, y: i32, label: string `json:\"label\"`, }\nMode :: enum i32 { Idle, Active = 5, }\nVariant :: union #no_nil { i32, string }\nDictionary :: map[string]i32\nAlias :: Record\n"
    record:=type_view_test_entry(t,source,"Record"); description:=e.describe_type(&record)
    testing.expect(t,description.kind=="Struct" && len(description.members)==3)
    testing.expect(t,description.members[0].name=="x" && description.members[1].name=="y" && description.members[0].type_source==description.members[1].type_source)
    testing.expect(t,description.members[2].type_name=="string" && source[description.name_source.offset:description.name_source.end_offset]=="Record")
    mode:=type_view_test_entry(t,source,"Mode"); description=e.describe_type(&mode)
    testing.expect(t,description.kind=="Enum" && description.values && len(description.members)==2 && description.members[0].name=="Idle" && description.members[1].value=="5")
    variant:=type_view_test_entry(t,source,"Variant"); description=e.describe_type(&variant)
    testing.expect(t,description.kind=="Union" && len(description.members)==2 && description.members[0].name=="" && description.members[0].type_name=="i32")
    dictionary:=type_view_test_entry(t,source,"Dictionary"); description=e.describe_type(&dictionary)
    testing.expect(t,description.kind=="Map" && description.members[0].name=="Key" && description.members[0].type_name=="string" && description.members[1].type_name=="i32")
    alias:=type_view_test_entry(t,source,"Alias"); description=e.describe_type(&alias)
    testing.expect(t,description.kind=="Alias" && len(description.members)==1 && description.members[0].type_name=="Record")
}

@test
type_edits_preserve_surrounding_code_tags_and_shared_field_types :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    source:="package type_fixture\r\n// keep this comment\r\nRecord :: struct {\r\n    x, y: i32, // pair\r\n    label: string `json:\"label\"`,\r\n}\r\nhelper :: proc() {}\r\n"
    entry:=type_view_test_entry(t,source,"Record"); description:=e.describe_type(&entry)
    members:=make([]e.Type_Member,len(description.members)); copy(members,description.members[:])
    members[0].name="width"; members[0].type_name="f64"; members[1].type_name="f64"
    updated,err:=e.edited_type_source(source,&description,"Dimensions",members)
    testing.expectf(t,err=="","Valid type edits apply: %s",err)
    testing.expect(t,strings.contains(updated,"Dimensions :: struct") && strings.contains(updated,"width, y: f64, // pair\r\n"))
    testing.expect(t,strings.contains(updated,"label: string `json:\"label\"`") && strings.has_prefix(updated,"package type_fixture\r\n// keep this comment\r\n") && strings.has_suffix(updated,"helper :: proc() {}\r\n"))
    members[1].type_name="i64"; _,err=e.edited_type_source(source,&description,"Dimensions",members); testing.expect(t,err!="")
    members[1].type_name="f64"; members[1].name="width"; _,err=e.edited_type_source(source,&description,"Dimensions",members); testing.expect(t,err!="")
    members[1].name="y"; members[0].type_name="not a type"; members[1].type_name="not a type"; _,err=e.edited_type_source(source,&description,"Dimensions",members); testing.expect(t,err!="")
}

@test
type_edits_support_enum_assignments_and_union_variants :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    source:="package type_fixture\nMode :: enum i32 { Idle, Active = 5, }\nVariant :: union #no_nil { i32, string }\n"
    entry:=type_view_test_entry(t,source,"Mode"); description:=e.describe_type(&entry)
    members:=make([]e.Type_Member,len(description.members)); copy(members,description.members[:])
    members[0].value="2"; members[1].name="Ready"; members[1].value=""
    updated,err:=e.edited_type_source(source,&description,"Mode",members)
    testing.expectf(t,err=="","Enum values apply: %s",err)
    testing.expect(t,strings.contains(updated,"Idle = 2, Ready,") && strings.contains(updated,"union #no_nil { i32, string }"))
    entry=type_view_test_entry(t,source,"Variant"); description=e.describe_type(&entry)
    members=make([]e.Type_Member,len(description.members)); copy(members,description.members[:]); members[0].type_name="f32"
    updated,err=e.edited_type_source(source,&description,"Variant",members)
    testing.expect(t,err=="" && strings.contains(updated,"union #no_nil { f32, string }") && strings.contains(updated,"Active = 5"))
    members[0].type_name="42"; _,err=e.edited_type_source(source,&description,"Variant",members); testing.expect(t,err!="","A valid value expression is not a type")
    testing.expect(t,e.type_definition_type_text_error("distinct i32")=="" && e.type_definition_type_text_error("map[string]i32")=="" && e.type_definition_type_text_error("true")!="")
    testing.expect(t,e.type_definition_type_text_error("[COUNT]i32")=="","Array dimensions may refer to constants")
}

@test
types_stay_in_flow_and_view_switches_keep_the_same_selection :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    source:="package type_fixture\nRecord :: struct { value: i32 }\nVariant :: union { i32, string }\n"
    record:=type_view_test_entry(t,source,"Record"); variant:=type_view_test_entry(t,source,"Variant")
    catalog:=e.Catalog{}; append(&catalog.entries,record,variant)
    a:=new(Editor); mem.dynamic_arena_init(&a.session_arena); mem.dynamic_arena_init(&a.view_arena)
    defer mem.dynamic_arena_destroy(&a.session_arena); defer mem.dynamic_arena_destroy(&a.view_arena)
    a.catalog=&catalog; a.selection=make(map[e.Id]bool); a.canvas={0,0,600,600}; a.preferred_view_mode=.VisualCode; a.explore_only=true
    ui.init(&a.ui,nil,nil); defer ui.destroy(&a.ui); a.ui.frame=1
    select_catalog_declaration(a,&catalog.entries[0])
    testing.expect(t,type_root_view(a) && visual_code_view_available(a) && !a.visual_code_selection_unavailable && len(a.view.nodes)==1 && len(a.view.links)==0 && a.view.nodes[0].kind==.TypeDefinition)
    switch_view_mode(a,.Source); testing.expect(t,a.source_view_content.text==record.signature || strings.contains(a.source_view_content.text,"Record :: struct"))
    switch_view_mode(a,.Relationships); testing.expect(t,selected_catalog_entry(a)==&catalog.entries[0] && visual_code_view_available(a))
    switch_view_mode(a,.VisualCode); testing.expect(t,type_root_view(a) && a.view.nodes[0].name=="Record")
    select_catalog_declaration(a,&catalog.entries[1]); testing.expect(t,type_root_view(a) && a.view.nodes[0].name=="Variant" && a.type_view.description.kind=="Union")
    testing.expect(t,default_visual_code_entry(a)==&catalog.entries[0])
}
