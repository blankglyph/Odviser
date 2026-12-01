package main

import "core:fmt"
import "core:os"
import "core:strings"
import e "../engine"
import ui "../ui"
import gfx "../desktop"

Import_View_Smoke :: struct { source:string,frame:int,zoom:f32 }
import_view_smoke_state:Import_View_Smoke

import_view_smoke_entry :: proc(a:^Editor,name:string) -> ^e.Catalog_Entry {
    for &entry in a.catalog.entries { if entry.kind==.Import && entry.project_source && same_path(entry.source.file,e.join_path(a.root,"main.odin")) && entry.name==name { return &entry } }
    smoke_expect(false,fmt.tprintf("Import fixture contains %s",name)); return nil
}
import_view_smoke_expect :: proc(a:^Editor,alias,path:string) {
    g:=current_graph(a)
    smoke_expect(import_root_view(a) && visual_code_view_available(a) && !a.visual_code_selection_unavailable,fmt.tprintf("Import remains in flow at frame %d (mode=%v, key=%s, selected=%s)",import_view_smoke_state.frame,a.view_mode,a.view_key,a.entry_key))
    smoke_expect(g!=nil && len(g.nodes)==1 && len(g.links)==0 && g.nodes[0].kind==.ImportDefinition && len(g.nodes[0].inputs)==0 && len(g.nodes[0].outputs)==0,"Import view contains only the file-scoped Import card")
    smoke_expect(text_get(&a.import_view.alias)==alias && text_get(&a.import_view.path)==path && selected_catalog_entry(a).name==e.import_effective_alias(alias,path),"Import fields and the selected Explorer declaration agree")
}
import_view_smoke_hover_entry :: proc(a:^Editor,name:string) {
    entry:=import_view_smoke_entry(a,name); rows:=catalog_explorer_smoke_rows(a)
    for row,index in rows { if row.kind==.Declaration && row.entry_index==catalog_entry_index(a,entry) {
        cnt:=catalog_tree_container(a)
        cnt.scroll.y=clamp(i32(index)*CATALOG_TREE_ROW_HEIGHT-cnt.body.h/3,0,max(0,cnt.content_size.y+2*a.ui.style.padding-cnt.body.h))
        smoke_mouse(catalog_explorer_smoke_position(a,row,index,false)); return
    } }
    smoke_expect(false,"Import is visible in the Explorer")
}
import_view_smoke_input :: proc(a:^Editor,frame:int) {
    s:=&import_view_smoke_state
    s.frame=frame
    if frame>0 { smoke_mouse(smoke_pointer) }
    switch frame {
    case 0:
        s.source="package import_fixture\r\n// Preserve this import comment.\r\nimport helpers \"lib/first\" // Preserve this trailing comment.\r\nimport \"lib/second\"\r\nmain :: proc() { _ = helpers.value(); _ = second.value() }\r\n"
        for name in ([]string{"first","second"}) {
            folder:=e.join_path(a.root,"lib",name)
            smoke_expect(os.make_directory_all(folder)==nil && os.write_entire_file(e.join_path(folder,"lib.odin"),e.cat("package ",name,"\nvalue :: proc() -> i32 { return 7 }\n"))==nil,"Native Import dependencies are written only inside the fresh fixture")
        }
        smoke_expect(os.write_entire_file(e.join_path(a.root,"main.odin"),s.source)==nil,"Native Import source stays inside Odviser")
        e.destroy_job(a.index_job); a.index_job=nil; a.catalog=new(e.Catalog); a.catalog^=e.build_catalog(a.root,&a.project.config)
        a.explore_only=false; a.include_dependencies=false; a.popup=.None; a.preferred_view_mode=.VisualCode
        text_set(&a.query,""); a.hidden_catalog_kinds={}
        rows:=build_catalog_tree(a,catalog_matches(a)[:],a.catalog_expanded.states,true)
        for row in rows { if row.kind==.Directory || row.kind==.File { set_catalog_tree_expansion(&a.catalog_expanded,row.key,true) } }
        select_catalog_declaration(a,import_view_smoke_entry(a,"helpers"))
    case 1,2,91,92:
        r:=import_view_field_rect(a); smoke_mouse({r.x+20,r.y+r.height/2})
    case 13,14:
        r:=import_view_field_rect(a,true); smoke_mouse({r.x+20,r.y+r.height/2})
    case 63,71: smoke_open_explorer_row()
    case 3,15,23,31,39,47,55,79,87,93: smoke_button(.LEFT,true)
    case 4,16,24,32,40,48,56,64,72,80,88,94: smoke_button(.LEFT,false)
    case 9: s.zoom=a.view.zoom; gfx.scroll_event(1) // Pointer is over the alias field.
    case 5,17: smoke_key(.LCTRL,true); smoke_key(.A,true)
    case 6,18:
        smoke_key(.LCTRL,false); smoke_key(.A,false); value:="tools"; if frame==18 { value="lib/second" }; smoke_text(a,value)
    case 7,19: smoke_key(.RETURN,true)
    case 8,20: smoke_key(.RETURN,false)
    case 21,22:
        g:=current_graph(a); r:=node_rect(a,g,&g.nodes[0]); smoke_mouse({r.x+20*g.zoom,r.y+173*g.zoom})
        if frame==21 { s.zoom=g.zoom; gfx.scroll_event(-1) }
    case 29,30: type_view_smoke_button(a,"Apply")
    case 37,38: smoke_hover_view_radio(a,.Source)
    case 45,46: smoke_hover_view_radio(a,.Relationships)
    case 53,54: smoke_hover_view_radio(a,.VisualCode)
    case 61,62: import_view_smoke_hover_entry(a,"second")
    case 69,70: import_view_smoke_hover_entry(a,"tools")
    case 77,78: type_view_smoke_button(a,"Load package in Explorer")
    case 84:
        text_set(&a.import_view.alias,"bad name")
        smoke_expect(!import_view_apply(a) && a.import_view.error!="","Invalid import drafts cannot be saved")
    case 85,86: type_view_smoke_button(a,"Revert")
    case 90:
        a.explore_only=true
        smoke_expect(!import_view_apply(a),"Read-only Import save is rejected")
        load_import_view(a,import_view_smoke_entry(a,"tools"),true); ui.set_focus(&a.ui,0)
    case 95: smoke_text(a,"Forbidden")
    case 98: a.explore_only=false
    case 100:
        text_set(&a.import_view.alias,"renamed")
        disk:=e.cat(a.import_view.original,"// external edit\r\n")
        smoke_expect(os.write_entire_file(e.join_path(a.root,"main.odin"),disk)==nil,"Stale-edit fixture modifies only owned source")
        smoke_expect(!import_view_apply(a) && strings.contains(a.import_view.error,"changed"),"Concurrent source changes are preserved")
        current,err:=os.read_entire_file(e.join_path(a.root,"main.odin"),context.temp_allocator)
        smoke_expect(err==nil && string(current)==disk,"Rejected stale import edit does not overwrite source")
        offset:=a.import_view.description.source.offset; reindex_declaration_view(a,.Import,a.import_view.description.source.file,offset=offset)
    case 102:
        source:="// Generated by Odviser.\npackage import_fixture\nimport generated \"lib/first\"\n"
        smoke_expect(os.write_entire_file(e.join_path(a.root,"odviser_generated.odin"),source)==nil,"Generated Import fixture stays local")
        invalidate_catalog_tree_cache(&a.catalog_tree_cache); a.catalog=new(e.Catalog); a.catalog^=e.build_catalog(a.root,&a.project.config)
        for &entry in a.catalog.entries { if entry.kind==.Import && entry.name=="generated" { select_catalog_declaration(a,&entry); break } }
    case 106:
        id:=e.create_graph(&a.project,"calculated",".","import_fixture"); g:=e.graph_by_id(&a.project,id); g.source_file="main.odin"
        result:=e.Parameter{id=e.new_id(&a.project),name="result",type_name="i32"}; append(&g.results,result)
        call:=e.create_call(&a.project,g,g.root_scope,{200,0},0,"value",nil,[]e.Parameter{result},"lib/second","tools")
        ret:=e.create_node(&a.project,g,.Return,g.root_scope,{450,0}); e.sync_signature(&a.project,id)
        smoke_expect(e.connect_exec(&a.project,g,e.scope_by_id(g,g.root_scope).entry,call)=="" && e.connect_exec(&a.project,g,call,ret)=="" && e.connect_value(&a.project,g,call,0,ret,0)=="","Regeneration fixture has valid execution/value wiring")
        smoke_expect(generate_project(a,true),"Authored graph generates beside the handwritten import")
        invalidate_catalog_tree_cache(&a.catalog_tree_cache); a.catalog=new(e.Catalog); a.catalog^=e.build_catalog(a.root,&a.project.config)
        select_catalog_declaration(a,import_view_smoke_entry(a,"tools"))
        text_set(&a.import_view.alias,"library"); text_set(&a.import_view.path,"lib/first"); a.import_view.required=false
        smoke_expect(import_view_apply(a) && generate_project(a,true),"Import edits also update authored calls for regeneration")
    }
}
import_view_smoke_verify :: proc(a:^Editor,frame:int) -> bool {
    switch frame {
    case 9: smoke_expect(a.view.zoom>import_view_smoke_state.zoom,"The wheel zooms in over an Import text field")
    case 21: smoke_expect(a.view.zoom<import_view_smoke_state.zoom && !a.import_view.required,"The wheel zooms out over Required without toggling it")
    case 12: smoke_expect(text_get(&a.import_view.alias)=="tools","Native textbox edits the alias")
    case 26: smoke_expect(text_get(&a.import_view.path)=="lib/second" && a.import_view.required,"Native path textbox and Required checkbox edit the draft")
    case 34:
        import_view_smoke_expect(a,"tools","lib/second")
        source,err:=os.read_entire_file(e.join_path(a.root,"main.odin"),context.temp_allocator)
        smoke_expect(err==nil && strings.contains(string(source),"@(require)\r\nimport tools \"lib/second\" // Preserve this trailing comment.") && strings.contains(string(source),"tools.value()") && strings.contains(string(source),"// Preserve this import comment."),"Apply persists the fields, alias uses, and Required while preserving source")
        sidebar_smoke_capture(a,"import-node.png")
    case 42: smoke_expect(a.view_mode==.Source && selected_catalog_entry(a).name=="tools" && strings.contains(a.source_view_content.text,"import tools"),"Source keeps the selected import")
    case 50: smoke_expect(relation_view(a) && selected_catalog_entry(a).name=="tools" && visual_code_view_available(a),"Explicit Relationships keeps the import and flow remains available")
    case 58,74,82: import_view_smoke_expect(a,"tools","lib/second")
    case 66: import_view_smoke_expect(a,"","lib/second"); sidebar_smoke_capture(a,"import-automatic.png")
    case 89: smoke_expect(text_get(&a.import_view.alias)=="tools" && a.import_view.error=="","Revert discards the invalid alias draft")
    case 97: smoke_expect(text_get(&a.import_view.alias)=="tools" && a.ui.focus_id==0,"Read-only imports do not accept typing"); sidebar_smoke_capture(a,"import-readonly.png")
    case 104:
        smoke_expect(import_root_view(a) && visual_code_view_available(a) && strings.contains(import_view_write_error(a),"generated"),"Generated imports remain in flow with their source ownership visible")
    case 108:
        source,err:=os.read_entire_file(e.join_path(a.root,"main.odin"),context.temp_allocator)
        smoke_expect(err==nil && strings.contains(string(source),"import library \"lib/first\"") && strings.count(string(source),"library.value()")==2 && !strings.contains(string(source),"tools.value()") && !strings.contains(string(source),"@(require)"),"Alias/path/Required changes survive regeneration with handwritten and graph call sites in sync")
        fmt.println("Import view smoke passed: editable native alias/path controls, Required checkbox, persisted alias refactoring, automatic aliases, same-selection mode switching, Explorer selection updates, package loading without fallback, Revert, stale-source protection, read-only imports, and authored-call regeneration.")
        return true
    }
    return false
}
