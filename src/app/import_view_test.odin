package main

import "core:fmt"
import "core:mem"
import "core:strings"
import "core:testing"
import e "../engine"
import ui "../ui"

import_view_test_entry :: proc(t:^testing.T,source:string,index:int=0) -> e.Catalog_Entry {
    file,err:=e.parse_source_file("import-fixture.odin",source)
    testing.expectf(t,err=="" && index<len(file.imports),"Import fixture parses: %s",err)
    if err!="" || index>=len(file.imports) { return {} }
    imp:=file.imports[index]; path,_:=e.strconv_unquote(imp.relpath.text); alias:=e.import_effective_alias(imp.name.text,path)
    return {kind=.Import,key=fmt.aprintf("fixture::import:%s",alias),name=alias,signature=path,source=e.location(imp),file=file,project_source=true,active=true}
}

@test
import_definitions_expose_explicit_automatic_and_blank_aliases :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    source:="package import_fixture\nimport log \"core:fmt\"\nimport \"custom:deep/helpers\"\n@(require) import _ `../startup`\n"
    entry:=import_view_test_entry(t,source); description:=e.describe_import(&entry)
    testing.expect(t,description.alias=="log" && description.path=="core:fmt" && description.effective_alias=="log" && !description.required)
    testing.expect(t,source[description.alias_source.offset:description.alias_source.end_offset]=="log" && source[description.path_source.offset:description.path_source.end_offset]=="\"core:fmt\"")
    entry=import_view_test_entry(t,source,1); description=e.describe_import(&entry)
    testing.expect(t,description.alias=="" && description.effective_alias=="helpers" && description.path=="custom:deep/helpers")
    entry=import_view_test_entry(t,source,2); description=e.describe_import(&entry)
    testing.expect(t,description.alias=="_" && description.required && description.path=="../startup" && len(description.required_sources)==1)
    graph:=e.import_definition_projection(&entry,&description)
    testing.expect(t,len(graph.nodes)==1 && graph.nodes[0].kind==.ImportDefinition && len(graph.nodes[0].inputs)==0 && len(graph.nodes[0].outputs)==0 && len(graph.links)==0)
}

@test
import_edits_preserve_source_and_rename_only_unshadowed_uses :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    source:="package import_fixture\r\n// fmt keeps its spelling here\r\nimport \"core:fmt\" // keep this comment\r\nmain :: proc() {\r\n    fmt.println(\"fmt.println\")\r\n    { fmt := local(); fmt.println() }\r\n    fmt.println(\"after\")\r\n}\r\nshadow :: proc(fmt: Thing) { fmt.println() }\r\n"
    entry:=import_view_test_entry(t,source); description:=e.describe_import(&entry)
    updated,err:=e.edited_import_source(source,&description,"log","core:fmt",true)
    testing.expectf(t,err=="","Alias update succeeds: %s",err)
    testing.expect(t,strings.contains(updated,"@(require)\r\nimport log \"core:fmt\" // keep this comment\r\n"))
    testing.expect(t,strings.contains(updated,"log.println(\"fmt.println\")") && strings.contains(updated,"log.println(\"after\")"))
    testing.expect(t,strings.contains(updated,"{ fmt := local(); fmt.println() }") && strings.has_suffix(updated,"shadow :: proc(fmt: Thing) { fmt.println() }\r\n"))
    entry=import_view_test_entry(t,updated); description=e.describe_import(&entry)
    restored:string; restored,err=e.edited_import_source(updated,&description,"","core:fmt",false)
    testing.expect(t,err=="" && strings.contains(restored,"import  \"core:fmt\"") && !strings.contains(restored,"@(require)") && strings.contains(restored,"fmt.println(\"after\")"))
    source="package import_fixture\n@(tag=\"keep\", require)\nimport fmt \"core:fmt\"\n"
    entry=import_view_test_entry(t,source); description=e.describe_import(&entry)
    updated,err=e.edited_import_source(source,&description,"fmt","core:fmt",false)
    testing.expectf(t,err=="" && strings.contains(updated,"@(tag=\"keep\")"),"Removing Required retains other attributes: %s",err)
}

@test
import_edits_reject_invalid_duplicate_and_captured_aliases :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    source:="package import_fixture\nimport \"core:fmt\"\nimport \"core:os\"\nmain :: proc() { log := Thing{}; fmt.println(log) }\n"
    entry:=import_view_test_entry(t,source); description:=e.describe_import(&entry)
    for alias in ([]string{"bad name","proc","os","log","_"}) {
        _,err:=e.edited_import_source(source,&description,alias,"core:fmt",false); testing.expectf(t,err!="","Unsafe alias %s is rejected",alias)
    }
    for path in ([]string{"","\"core:fmt\"","core:","core:foo:bar","a\nimport \"core:os\""}) { testing.expectf(t,e.import_fields_error("fmt",path)!="","Invalid path %q is rejected",path) }
    testing.expect(t,e.import_fields_error("pkg","folder with spaces")=="","Explicit aliases support package directory names that are not identifiers")
    testing.expect(t,e.import_fields_error("","vendor:sdl3")=="" && e.import_fields_error("pkg","../version-1")=="")
    _,err:=e.edited_import_source(source,&description,"","core:strings",false)
    testing.expect(t,err=="","Changing an automatic path changes the effective alias and its references")
    source="package import_fixture\nimport _ \"core:fmt\"\nimport _ \"core:os\"\n"
    entry=import_view_test_entry(t,source); description=e.describe_import(&entry)
    _,err=e.edited_import_source(source,&description,"_","core:fmt",true); testing.expect(t,err=="","Blank imports may share their non-name")
    source="package import_fixture\nimport \"core:fmt\"\nmain :: proc() { switch fmt in item { case Thing: fmt.println() }; fmt.println(1) }\n"
    entry=import_view_test_entry(t,source); description=e.describe_import(&entry)
    updated:string; updated,err=e.edited_import_source(source,&description,"log","core:fmt",false)
    testing.expect(t,err=="" && strings.contains(updated,"switch fmt in item { case Thing: fmt.println() }") && strings.contains(updated,"log.println(1)"))
}

@test
imports_stay_in_flow_and_three_views_keep_file_local_selection :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    first:=import_view_test_entry(t,"package import_fixture\nimport io \"core:fmt\"\n")
    second:=import_view_test_entry(t,"package import_fixture\nimport io \"core:os\"\n"); second.source.file="second.odin"; second.file.fullpath="second.odin"
    catalog:=e.Catalog{}; append(&catalog.entries,first,second)
    a:=new(Editor); mem.dynamic_arena_init(&a.session_arena); mem.dynamic_arena_init(&a.view_arena)
    defer mem.dynamic_arena_destroy(&a.session_arena); defer mem.dynamic_arena_destroy(&a.view_arena)
    a.catalog=&catalog; a.selection=make(map[e.Id]bool); a.canvas={0,0,600,600}; a.preferred_view_mode=.VisualCode; a.explore_only=true
    ui.init(&a.ui,nil,nil); defer ui.destroy(&a.ui); a.ui.frame=1
    select_catalog_declaration(a,&catalog.entries[0])
    testing.expect(t,import_root_view(a) && visual_code_view_available(a) && !a.visual_code_selection_unavailable && a.import_view.description.path=="core:fmt")
    switch_view_mode(a,.Source); testing.expect(t,strings.contains(a.source_view_content.text,"import io \"core:fmt\""))
    switch_view_mode(a,.Relationships); testing.expect(t,selected_catalog_entry(a)==&catalog.entries[0] && visual_code_view_available(a))
    switch_view_mode(a,.VisualCode); testing.expect(t,import_root_view(a) && a.import_view.description.path=="core:fmt")
    select_catalog_declaration(a,&catalog.entries[1]); testing.expect(t,import_root_view(a) && a.import_view.description.path=="core:os" && selected_catalog_entry(a)==&catalog.entries[1])
    testing.expect(t,default_visual_code_entry(a)==&catalog.entries[0],"Imports-only startup has an applicable flow declaration")
    switch_view_mode(a,.Relationships); select_catalog_declaration(a,&catalog.entries[0]); testing.expect(t,a.view_mode==.Relationships && visual_code_view_available(a),"Explicit Relationships is still respected")
}

@test
import_qualifier_changes_preserve_strings_and_member_names :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    input:="pkg.Kind{value = pkg.Enum.Item, label = \"pkg.Kind\", field = object.pkg.Kind} // pkg.Kind"
    testing.expect(t,e.renamed_import_qualifiers(input,"pkg","lib")=="lib.Kind{value = lib.Enum.Item, label = \"pkg.Kind\", field = object.pkg.Kind} // pkg.Kind")
}
