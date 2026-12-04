package main

import "core:encoding/json"
import "core:os"
import e "../engine"

PROJECT_AUTHORING_ENABLED :: false
PROJECT_AUTHORING_DISABLED_LINE_1 :: "Project writability is disabled because authoring"
PROJECT_AUTHORING_DISABLED_LINE_2 :: "features are incomplete and unreliable."
PROJECT_AUTHORING_DISABLED_REASON :: PROJECT_AUTHORING_DISABLED_LINE_1 + " " + PROJECT_AUTHORING_DISABLED_LINE_2

Project_Access :: struct { writable:bool }

project_access_path :: proc(root:string) -> string {
    return e.join_path(e.metadata_dir(root),"access.json")
}

read_project_access :: proc(root:string) -> Project_Access {
    path:=project_access_path(root)
    if e.validate_plain_path(path)!="" { return {} }
    data,err:=os.read_entire_file(path,context.temp_allocator)
    if err!=nil { return {} }
    access:Project_Access
    if json.unmarshal(data,&access,allocator=context.temp_allocator)!=nil { return {} }
    return access
}

project_requires_exploration :: proc(root:string) -> bool {
    return !PROJECT_AUTHORING_ENABLED || !read_project_access(root).writable
}

toggle_project_access :: proc(a:^Editor) {
    if !main_menu_enabled(a,.ProjectAccess) { return }
    if err:=save_editor_on_leave(a); err!="" { a.status=err; return }
    access:=Project_Access{writable=a.explore_only}
    data,err:=json.marshal(access,{pretty=true},allocator=context.temp_allocator)
    if err!=nil { a.status="Cannot encode the project access setting"; return }
    if write_err:=e.write_metadata_file(project_access_path(a.root),data,owner=a.persistence.owner); write_err!="" { a.status=write_err; return }
    _=open_project_directory(a,a.root)
}
