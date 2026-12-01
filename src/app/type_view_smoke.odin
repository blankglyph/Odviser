package main

import "core:fmt"
import "core:os"
import "core:strings"
import e "../engine"
import ui "../ui"
import gfx "../desktop"

Type_View_Smoke :: struct { source:string, zoom:f32 }
type_view_smoke_state:Type_View_Smoke

type_view_smoke_entry :: proc(a:^Editor,name:string) -> ^e.Catalog_Entry {
    for &entry in a.catalog.entries { if entry.name==name && entry.kind==.Type { return &entry } }
    smoke_expect(false,fmt.tprintf("Type fixture contains %s",name)); return nil
}

type_view_members_container :: proc(a:^Editor) -> ^ui.Container {
    ui.push_id(&a.ui,"Type controls"); ui_id(&a.ui,a.type_view.key)
    defer { ui.pop_id(&a.ui); ui.pop_id(&a.ui) }
    return ui.get_container(&a.ui,"Type members")
}

type_view_smoke_button :: proc(a:^Editor,label:string) {
    for command in a.ui.commands { if text,ok:=command.variant.(ui.Command_Text); ok && text.str==label { smoke_mouse({f32(text.pos[0])+6,f32(text.pos[1])+6}); return } }
    smoke_expect(false,fmt.tprintf("Type card button %s is visible",label))
}

type_view_smoke_card :: proc(a:^Editor,name,kind:string,count:int) {
    g:=current_graph(a)
    smoke_expect(type_root_view(a) && visual_code_view_available(a) && !a.visual_code_selection_unavailable,"Types stay in Visual Code")
    smoke_expect(g!=nil && len(g.nodes)==1 && len(g.links)==0 && g.nodes[0].kind==.TypeDefinition && g.nodes[0].name==name && g.nodes[0].type_name==kind,"Type view contains only the selected standardized definition card")
    smoke_expect(a.type_view.description.kind==kind && len(a.type_view.rows)==count && selected_catalog_entry(a).name==name,"Type member rows and Explorer selection agree")
}

type_view_smoke_input :: proc(a:^Editor,frame:int) {
    s:=&type_view_smoke_state
    if frame>0 { smoke_mouse(smoke_pointer) }
    switch frame {
    case 0:
        builder:strings.Builder; strings.write_string(&builder,"package type_fixture\n// Preserve this comment.\nRecord :: struct {\n")
        for i in 0..<20 { strings.write_string(&builder,fmt.tprintf("    value_%d: i32,\n",i)) }
        strings.write_string(&builder,"}\nMode :: enum i32 { Idle, Active = 5, }\nVariant :: union #no_nil { i32, string }\nAlias :: i32\n")
        s.source=strings.to_string(builder)
        smoke_expect(os.write_entire_file(e.join_path(a.root,"main.odin"),s.source)==nil,"Type smoke writes only its fresh local project")
        e.destroy_job(a.index_job); a.index_job=nil
        a.catalog=new(e.Catalog); a.catalog^=e.build_catalog(a.root,&a.project.config)
        a.explore_only=false; a.include_dependencies=false; a.popup=.None; a.preferred_view_mode=.VisualCode
        text_set(&a.query,""); a.hidden_catalog_kinds={}
        rows:=build_catalog_tree(a,catalog_matches(a)[:],a.catalog_expanded.states,true)
        for row in rows { if row.kind==.Directory || row.kind==.File { set_catalog_tree_expansion(&a.catalog_expanded,row.key,true) } }
        select_catalog_declaration(a,type_view_smoke_entry(a,"Record"))
    case 1,2,108:
        r:=type_view_name_rect(a); smoke_mouse({r.x+20,r.y+r.height/2})
    case 40,48,56,88: smoke_open_explorer_row()
    case 3,15,23,33,64,72,80,102,109: smoke_button(.LEFT,true)
    case 4,16,24,34,41,49,57,65,73,81,89,103,110: smoke_button(.LEFT,false)
    case 5,17,25: smoke_key(.LCTRL,true); smoke_key(.A,true)
    case 6,18,26:
        smoke_key(.LCTRL,false); smoke_key(.A,false)
        value:="Record2"; if frame==18 { value="first" }; if frame==26 { value="f64" }; smoke_text(a,value)
    case 7,19,27: smoke_key(.RETURN,true)
    case 8,20,28: smoke_key(.RETURN,false)
    case 13,14,21,22:
        cnt:=type_view_members_container(a); body:=cnt.body
        x:=f32(body.x)+20; if frame>=21 { x+=f32((body.w-6)/2) }
        smoke_mouse({x,f32(body.y)+10})
    case 31,32: type_view_smoke_button(a,"Apply")
    case 38,39: view_preference_smoke_hover_entry(a,type_view_smoke_entry(a,"Mode"))
    case 45:
        table:=type_view_table_rect(a)
        smoke_mouse({table.x+table.width/2,table.y+table.height/2})
        s.zoom=a.view.zoom; gfx.scroll_event(-1)
    case 46,47: view_preference_smoke_hover_entry(a,type_view_smoke_entry(a,"Variant"))
    case 54,55: view_preference_smoke_hover_entry(a,type_view_smoke_entry(a,"Alias"))
    case 62,63: smoke_hover_view_radio(a,.Source)
    case 70,71: smoke_hover_view_radio(a,.Relationships)
    case 78,79: smoke_hover_view_radio(a,.VisualCode)
    case 86,87: view_preference_smoke_hover_entry(a,type_view_smoke_entry(a,"Record2"))
    case 94,95:
        table:=type_view_table_rect(a); smoke_mouse({table.x+table.width/2,table.y+table.height/2})
        if frame==95 { s.zoom=a.view.zoom; gfx.scroll_event(-8) }
    case 99:
        text_set(&a.type_view.name,"bad name")
        smoke_expect(!type_view_apply(a) && a.type_view.error!="","Invalid type drafts are rejected before writing")
    case 101: type_view_smoke_button(a,"Revert")
    case 107:
        a.explore_only=true
        smoke_expect(!type_view_apply(a),"Read-only protection also applies to the save API")
        load_type_view(a,type_view_smoke_entry(a,"Record2"),true); ui.set_focus(&a.ui,0)
    case 111: smoke_text(a,"Forbidden")
    case 114: a.explore_only=false
    case 116:
        declaration:=e.Type_Declaration{id=e.new_id(&a.project),name="Managed_Record",package_dir=".",package_name="type_fixture",kind=.Struct}
        append(&declaration.fields,e.Parameter{id=e.new_id(&a.project),name="value",type_name="i32"}); append(&a.project.types,declaration)
        smoke_expect(generate_project(a,true),"Managed type fixture generates in the local project")
        invalidate_catalog_tree_cache(&a.catalog_tree_cache); a.catalog=new(e.Catalog); a.catalog^=e.build_catalog(a.root,&a.project.config)
        select_catalog_declaration(a,type_view_smoke_entry(a,"Managed_Record"))
        text_set(&a.type_view.name,"Managed_Record2"); text_set(&a.type_view.rows[0].type_name,"f32")
        smoke_expect(type_view_apply(a) && generate_project(a,true),"Managed type edits update the project model and survive regeneration")
    }
}

type_view_smoke_verify :: proc(a:^Editor,frame:int) -> bool {
    switch frame {
    case 12: smoke_expect(text_get(&a.type_view.name)=="Record2","Native typing edits the type name below its fixed kind title")
    case 30: smoke_expect(text_get(&a.type_view.rows[0].name)=="first" && text_get(&a.type_view.rows[0].type_name)=="f64","Native typing edits separate member name and type cells")
    case 36:
        type_view_smoke_card(a,"Record2","Struct",20)
        bytes,err:=os.read_entire_file(e.join_path(a.root,"main.odin"),context.temp_allocator)
        smoke_expect(err==nil && strings.contains(string(bytes),"Record2 :: struct") && strings.contains(string(bytes),"first: f64,") && strings.contains(string(bytes),"// Preserve this comment."),"Apply persists only the requested type edits and preserves surrounding source")
        sidebar_smoke_capture(a,"type-struct.png")
    case 44: type_view_smoke_card(a,"Mode","Enum",2); smoke_expect(text_get(&a.type_view.rows[1].value)=="5","Enum cells show existing assigned values"); sidebar_smoke_capture(a,"type-enum.png")
    case 45: smoke_expect(a.view.zoom<type_view_smoke_state.zoom && type_view_members_container(a).scroll.y==0,"The wheel zooms over a member table that fits")
    case 52: type_view_smoke_card(a,"Variant","Union",2); sidebar_smoke_capture(a,"type-union.png")
    case 60,84: type_view_smoke_card(a,"Alias","Alias",1)
    case 68: smoke_expect(a.view_mode==.Source && selected_catalog_entry(a).name=="Alias" && strings.contains(a.source_view_content.text,"Alias :: i32"),"Source follows the current type selection")
    case 76: smoke_expect(relation_view(a) && selected_catalog_entry(a).name=="Alias" && visual_code_view_available(a),"Explicit Relationships keeps the same type and flow stays available")
    case 92: type_view_smoke_card(a,"Record2","Struct",20)
    case 97: smoke_expect(type_view_members_container(a).scroll.y>0 && a.view.zoom==type_view_smoke_state.zoom,"Long member tables scroll without zooming the canvas")
    case 105: smoke_expect(text_get(&a.type_view.name)=="Record2" && a.type_view.error=="","Revert discards invalid drafts and restores source")
    case 112: smoke_expect(text_get(&a.type_view.name)=="Record2" && a.ui.focus_id==0,"Read-only type cells do not accept typing"); sidebar_smoke_capture(a,"type-readonly.png")
    case 118:
        generated,err:=os.read_entire_file(e.join_path(a.root,"odviser_generated.odin"),context.temp_allocator)
        smoke_expect(err==nil && strings.contains(string(generated),"Managed_Record2 :: struct") && strings.contains(string(generated),"value: f32,"),"Saved managed type fields remain in regenerated source")
        fmt.println("Type view smoke passed: isolated Struct/Enum/Union/Alias cards, native editable name/member cells, persisted source edits, member scrolling, view-selection continuity, invalid-draft rejection, read-only protection, and managed-type regeneration.")
        return true
    }
    return false
}
