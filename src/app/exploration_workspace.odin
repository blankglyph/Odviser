package main

import "core:fmt"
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
odviser_settings_directory :: proc() -> string {
    directory,err:=os.user_config_dir(context.allocator)
    if err!=nil || !os.is_absolute_path(directory) { return "" }
    return e.join_path(directory,"Odviser")
}

validate_project_open :: proc(local,root:string) -> string {
    if !os.is_directory(root) { return fmt.aprintf("Folder not found: %s",root) }
    if local!="" && e.path_is_within(e.join_path(local,"build"),root) {
        return "Open the source project outside Odviser's build directory."
    }
    return e.validate_project_metadata(root)
}

validate_diagnostic_output :: proc(local,path,read_only_source:string) -> string {
    if local!="" && e.path_is_within(e.join_path(local,"build"),path) {
        return "Choose an output path outside Odviser's build directory."
    }
    if read_only_source!="" && e.path_is_within(read_only_source,path) && !e.path_is_within(e.metadata_dir(read_only_source),path) {
        return "Save diagnostics inside the project’s .odviser folder or outside the source project."
    }
    return e.validate_plain_path(path)
}

load_exploration_workspace :: proc(root:string,initial:^e.Project=nil) -> (p:e.Project,err:string) {
    path:=e.exploration_project_path(root)
    if err=e.validate_plain_path(path); err!="" { return }
    p,err=e.load_project_file(path)
    if err!="" {
        if os.exists(path) { return }
        p=initial^ if initial!=nil else e.new_project()
        err=""
    }
    if p.exploration_source!="" && p.exploration_source!="." && !same_path(e.resolve_path(root,p.exploration_source),root) {
        return p,"The exploration metadata belongs to a different source project."
    }
    if initial!=nil {
        // Use the current authored definitions even if layouts were saved
        // against an older version of the project.
        p.graphs=initial.graphs; p.types=initial.types; p.generated=initial.generated
        p.next_id=max(p.next_id,initial.next_id)
    }
    p.exploration_source="."
    for &g in p.graphs { g.read_only=true }
    return
}
validate_screenshot :: proc(a:^Editor) -> string {
    if a.screenshot=="" { return "" }
    path:=e.absolute_path(a.screenshot)
    if err:=validate_diagnostic_output(a.local_root,path,a.root if a.explore_only else ""); err!="" { return err }
    a.screenshot=strings.clone(path)
    if err:=os.make_directory_all(filepath.dir(path)); err!=nil && !os.is_directory(filepath.dir(path)) { return fmt.aprintf("Cannot create screenshot directory: %v",err) }
    return ""
}
load_editor_project :: proc(root:string,exploring:^bool) -> (p:e.Project,err:string) {
    exploring^=exploring^ || project_requires_exploration(root)
    if err=e.validate_plain_path(e.project_path(root)); err!="" { return }
    p,err=e.load_project(root)
    if exploring^ {
        initial:=&p if err=="" && p.exploration_source=="" else nil
        return load_exploration_workspace(root,initial)
    }
    if err!="" && !os.exists(e.project_path(root)) { return e.new_project(),"" }
    if err=="" { p.exploration_source=""; p.exploration_source_version=0 }
    return
}

prepare_editor_project :: proc(a:^Editor) -> string {
    if err:=validate_project_open(a.local_root,a.root); err!="" { return err }
    p,err:=load_editor_project(a.root,&a.explore_only)
    if a.explore_only {
        if err!="" { return err }
        a.project=p; a.status=fmt.aprintf("Exploring source. Metadata folder: %s",e.metadata_dir(a.root))
    } else {
        if err!="" {
            a.project=e.new_project()
            a.status=err; a.protected_project=true
        } else {
            a.project=p
            a.status="Project loaded" if os.exists(e.project_path(a.root)) else "New project. Create a procedure or open a project directory."
        }
    }
    return validate_screenshot(a)
}
validate_compiler_workspace :: proc(root:string,config:e.Config) -> string {
    for path in ([]string{root,e.resolve_path(root,config.entry_package),e.resolve_path(root,config.working_directory),e.join_path(root,".odviser","build"),e.executable_path(root)}) {
        if !e.path_is_within(root,path) { return "Compiler paths must stay inside the project directory" }
        if err:=e.validate_plain_path(path); err!="" { return err }
    }
    return ""
}
