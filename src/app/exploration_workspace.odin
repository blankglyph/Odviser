package main

import "base:runtime"
import "core:fmt"
import "core:hash"
import "core:os"
import "core:path/filepath"
import "core:strings"
import e "../engine"

ODVISER_HOME :: #config(ODVISER_HOME, "")
odviser_home :: proc(loc:=#caller_location) -> string {
    when e.ODVISER_PORTABLE {
        directory, err := os.get_executable_directory(context.allocator)
        if err != nil {
            fmt.eprintln("Cannot locate the Odviser executable:", err)
            os.exit(1)
        }
        return directory
    } else when ODVISER_HOME != "" {
        return e.absolute_path(ODVISER_HOME)
    } else {
        return e.absolute_path(e.join_path(filepath.dir(loc.file_path), "..", ".."))
    }
}
same_path :: e.same_path
hashed_workspace :: proc(base,source:string) -> string {
    key:=e.canonical_path(source)
    when ODIN_OS==.Windows { key=strings.to_lower(key,context.temp_allocator) }
    return e.join_path(base,fmt.aprintf("%s-%x",filepath.base(source),hash.fnv64a(transmute([]u8)key)))
}

requires_exploration :: proc(local_root, source: string) -> bool {
    return !e.path_is_within(local_root, source) || e.is_bundled_source(local_root, source)
}

exploration_workspace_for_source :: proc(local_root, source: string, requested := "") -> string {
    if requested != "" && !same_path(source, requested) { return requested }
    if e.is_bundled_source(local_root, source) {
        return hashed_workspace(e.join_path(local_root, "build", "bundled-exploration"), source)
    }
    return source
}
// A detached layout under Odviser/build serves as a shortcut to its saved
// owner. A source folder can carry its own or a copied exploration layout.
source_for_project_folder :: proc(local_root,folder:string,p:^e.Project) -> string {
    if p.exploration_source=="" || !e.path_is_within(e.join_path(local_root,"build"),folder) { return folder }
    return e.resolve_path(folder,p.exploration_source)
}

// Version-one history included automatic children of both the default storage
// folder and user-selected workspaces.
is_legacy_workspace :: proc(a:^Editor,choice:Startup_Project_Selection) -> bool {
    if choice.format_version!=1 || !choice.explore_only { return false }
    build:=e.join_path(a.local_root,"build")
    if e.path_is_within(e.join_path(build,"exploration"),choice.workspace_root) { return true }
    return e.path_is_within(build,choice.workspace_root) &&
        same_path(choice.workspace_root,hashed_workspace(filepath.dir(choice.workspace_root),choice.root))
}
workspace_for_selection :: proc(a:^Editor,choice:Startup_Project_Selection) -> string {
    if is_legacy_workspace(a,choice) { return choice.root }
    return choice.workspace_root
}

restore_legacy_metadata :: proc(a:^Editor,source,layout:string) -> string {
    catalog:=e.join_path(e.metadata_dir(source),"catalog.json")
    if os.exists(layout) && os.exists(catalog) { return "" }
    base:=e.join_path(a.local_root,"build","exploration")
    candidates:=[dynamic]string{}
    for choice in a.recent_projects {
        if is_legacy_workspace(a,choice) && same_path(choice.root,source) { append(&candidates,choice.workspace_root); break }
    }
    append(&candidates,hashed_workspace(base,source),base)
    for old in candidates {
        if !os.is_directory(old) || e.validate_exploration_workspace(a.local_root,source,old)!="" { continue }
        for file in ([]struct{from,to,owner_key:string}{
            {e.project_path(old),layout,"exploration_source"}, {e.join_path(old,"catalog.json"),catalog,"source_root"},
        }) {
            from,to:=file.from,file.to
            if os.exists(to) || !os.exists(from) { continue }
            if err:=e.validate_plain_path(from); err!="" { return err }
            data,read_err:=os.read_entire_file(from,runtime.heap_allocator())
            if read_err!=nil { return fmt.aprintf("Cannot read %s: %v",from,read_err) }
            defer delete(data,runtime.heap_allocator())
            owner,found:=e.metadata_string_field(data,file.owner_key)
            if !found || owner=="" || !same_path(owner,source) { continue }
            if err:=e.write_metadata_file(to,data,replace_existing=false); err!="" { return err }
        }
        if os.exists(layout) && os.exists(catalog) { break }
    }
    return ""
}
load_exploration_workspace :: proc(a:^Editor,source,workspace:string) -> (p:e.Project,err:string) {
    if !os.is_directory(source) { err=fmt.aprintf("Folder not found: %s",source); return }
    if err=e.validate_exploration_workspace(a.local_root,source,workspace); err!="" { return }
    path:=e.exploration_project_path(source,workspace)
    if err=e.validate_plain_path(path); err!="" { return }
    in_project:=same_path(source,workspace)
    if in_project {
        context.allocator=context.temp_allocator
        if err=restore_legacy_metadata(a,source,path); err!="" { return }
    }
    p,err=e.load_project_file(path)
    if err!="" {
        if os.exists(path) { return }
        p=e.new_project(); err=""
    }
    if !in_project && p.exploration_source!="" && !same_path(e.resolve_path(workspace,p.exploration_source),source) {
        err="This workspace belongs to another source tree. Choose a separate local workspace."; return
    }
    p.exploration_source=strings.clone(source)
    for &g in p.graphs { g.read_only=true }
    return
}
validate_screenshot :: proc(a:^Editor) -> string {
    if a.screenshot=="" { return "" }
    path:=e.absolute_path(a.screenshot)
    if err:=e.validate_local_output(a.local_root,path); err!="" { return err }
    if a.explore_only && !e.path_is_within(e.join_path(a.local_root,"build"),path) { return "Exploration screenshots must be saved under Odviser/build, which is ignored by Git" }
    if a.explore_only && e.path_is_within(a.root,path) { return "Screenshots cannot be saved in the read-only source tree" }
    a.screenshot=strings.clone(path)
    if err:=os.make_directory_all(filepath.dir(path)); err!=nil && !os.is_directory(filepath.dir(path)) { return fmt.aprintf("Cannot create screenshot directory: %v",err) }
    return ""
}
prepare_editor_project :: proc(a:^Editor) -> string {
    // A saved exploration workspace is also a safe launch target. Recover its
    // source path before indexing, and never treat it as an authored project.
    if !os.is_directory(a.root) { return fmt.aprintf("Folder not found: %s",a.root) }
    if requires_exploration(a.local_root, a.root) { a.explore_only=true }
    p:e.Project; err:string
    if !a.explore_only { p,err=e.load_project(a.root) }
    if err=="" && p.exploration_source!="" {
        a.workspace_root=a.root; a.root=source_for_project_folder(a.local_root,a.workspace_root,&p); a.explore_only=true
    }
    if a.explore_only {
        a.workspace_root=exploration_workspace_for_source(a.local_root, a.root, a.workspace_root)
        p,err=load_exploration_workspace(a,a.root,a.workspace_root)
        if err!="" { return err }
        a.project=p; a.status=fmt.aprintf("Exploring source. Metadata folder: %s",e.metadata_dir(a.workspace_root))
    } else {
        a.workspace_root=a.root
        if err!="" {
            a.project=e.new_project()
            if os.exists(e.project_path(a.root)) { a.status=err; a.protected_project=true }
            else { a.status="New project. Create a procedure or open a project directory." }
        } else { a.project=p; a.status="Project loaded" }
    }
    return validate_screenshot(a)
}
validate_compiler_workspace :: proc(local_root,root:string,config:e.Config) -> string {
    for path in ([]string{root,e.resolve_path(root,config.entry_package),e.resolve_path(root,config.working_directory),e.join_path(root,".odviser","build"),e.executable_path(root)}) {
        if err:=e.validate_local_output(local_root,path); err!="" { return err }
    }
    return ""
}
