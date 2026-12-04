package main

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import e "../engine"

// Classify the first child of every .odviser ancestor. A reserved filename
// must not become a directory, even in a different or still-unsaved project.
reserved_project_output :: proc(name:string,report:bool)->bool {
    switch name {
    case "project.json","layout.json","project.lock","access.json","workspace.json","exploration-workspace.json",
         "analysis-exclusions.json","analysis-exclusions.json.lock","tracking-snapshot.json",
         "catalog.json","cache","memory-reviews","build": return true
    case "memory-overview.json","memory-filtered.json","memory-selected.json",
         "memory-overview.md","memory-filtered.md","memory-selected.md": return !report
    }
    return false
}

output_case :: proc(path:string)->string {
    when ODIN_OS==.Windows || ODIN_OS==.Darwin { return strings.to_lower(path,context.temp_allocator) }
    else { return path }
}

validate_diagnostic_output :: proc(path,read_only_source:string,settings_root:="",report:=false)->string {
    context.allocator=context.temp_allocator
    if path=="" || strings.contains(path,"\x00") { return "Invalid diagnostic output filename." }
    absolute:=e.absolute_path(path)
    if !os.is_absolute_path(absolute) { return "Cannot resolve diagnostic output path." }
    if err:=e.validate_plain_path(absolute); err!="" { return err }
    resolved,err:=output_identity(absolute,true)
    if err!="" { return err }
    resolved=output_case(resolved)
    if read_only_source!="" {
        source,source_err:=output_identity(e.absolute_path(read_only_source),false)
        if source_err!="" { return source_err }
        source=output_case(source)
        if e.path_is_within(source,resolved) && !e.path_is_within(e.metadata_dir(source),resolved) {
            return "Save diagnostics inside the project’s .odviser folder or outside the source project."
        }
    }
    settings:=""
    config:=settings_root if settings_root!="" else odviser_settings_directory()
    if config!="" {
        root,root_err:=output_identity(e.absolute_path(config),false)
        if root_err!="" { return root_err }
        settings=output_case(root)
    }
    reserved :: "Output destination is reserved for Odviser data. Choose another filename or folder."
    if resolved==settings || filepath.base(resolved)==".odviser" { return reserved }
    child:=resolved
    for {
        parent:=filepath.dir(child)
        if parent==child { break }
        name:=filepath.base(child)
        metadata:=filepath.base(parent)==".odviser"
        if metadata && reserved_project_output(name,report && child==resolved) { return reserved }
        if parent==settings {
            switch name {
            case "window.json","recent-projects.json","recent-projects.json.lock",
                 "memory-preload.txt","memory-investigation-view.txt": return reserved
            }
        }
        if (metadata || parent==settings) && strings.has_prefix(name,".odviser-") && strings.has_suffix(name,".tmp") { return reserved }
        child=parent
    }
    return ""
}

editor_output_error :: proc(a:^Editor,path:string,report:=false)->string {
    return validate_diagnostic_output(path,a.root if a.explore_only else "",a.settings_root,report)
}

// Preflight before starting the desktop session. Recheck at publication too,
// since a profile may run for many frames or the user may switch projects.
prepare_diagnostic_outputs :: proc(a:^Editor)->string {
    for output in ([2]^string{&a.screenshot,&a.profile.output}) {
        if output^=="" { continue }
        if err:=editor_output_error(a,output^); err!="" { return fmt.aprintf("%s: %s",output^,err) }
        output^=e.absolute_path(output^)
    }
    return ""
}

write_diagnostic :: proc(a:^Editor,path:string,data:[]u8,report:=false)->string {
    destination:=e.absolute_path(path)
    if err:=editor_output_error(a,destination,report); err!="" { return err }
    if a.root!="" && e.path_is_within(e.metadata_dir(a.root),destination) {
        return e.write_metadata_file(destination,data,owner=a.persistence.owner)
    }
    return e.write_metadata_file(destination,data)
}
