package main

import "core:os"
import "core:strings"
import e "../engine"
import gfx "../desktop"

// The project document, workspace and rebuildable caches can each have
// different permissions. A cache error must never mark the document saved.
Project_Persistence :: struct {
    owner:e.Project_Root,
    revision:e.Exploration_Revision,
    workspace_revisions:[2][32]u8, // authored and exploration workspaces are separate files
    session_only,document_failed,workspace_failed,workspace_dirty:bool,
    view_snapshot_pending,workspace_reset,workspace_source_skipped:bool,
    index_failed,memory_failed,scope_unreadable,workspace_unreadable:bool,
}

// A denied read must not be mistaken for a missing document, even if
// permissions are restored after opening a blank session.
metadata_read_denied :: proc(path:string) -> bool {
    file,err:=os.open(path,{.Read})
    if err==nil { os.close(file); return false }
    return err==.Permission_Denied || err!=.Not_Exist && os.exists(path)
}

check_project_documents :: proc(root:string) -> (denied:bool,message:string) {
    if err:=e.validate_project_metadata(root); err!="" { return false,err }
    for path in ([]string{e.project_path(root),e.join_path(e.metadata_dir(root),"layout.json")}) {
        if err:=e.validate_plain_path(path); err!="" { return false,err }
        if metadata_read_denied(path) { denied=true }
    }
    return
}

// Check the actual directory used for atomic publication, including ACLs
// and read-only mounts. Do not create a probe anywhere outside .odviser.
metadata_writable :: proc(root:string,owner:e.Project_Root) -> bool {
    context.allocator=context.temp_allocator
    if !os.is_directory(root) || e.validate_project_metadata(root)!="" { return false }
    path,err:=e.stage_metadata_file(e.project_path(root),nil,owner=owner)
    return err=="" && e.remove_metadata(path,owner)
}

persistence_notice :: proc(a:^Editor) -> string {
    p:=&a.persistence
    if a.protected_project { return "Session only – project metadata unreadable. Reopen after restoring access." }
    if p.session_only && p.scope_unreadable { return "Session only – cannot access .odviser. Using default exclusions." }
    if p.session_only { return "Session only – cannot write .odviser. Save to retry." }
    if p.document_failed { return "Project changes not saved. Save to retry." }
    if p.workspace_unreadable { return "Workspace unreadable. Reopen after restoring access." }
    if p.workspace_failed { return "Workspace not saved. Save to retry." }
    if review_draft_pending(a) { return "Unsaved Memory review · Edit → Copy review draft" }
    if p.scope_unreadable { return "Cannot read analysis exclusions. Using project defaults." }
    if p.revision.reset { return "Old exploration metadata skipped. Saving starts a new layout." }
    if p.workspace_reset { return "Invalid or outdated workspace settings reset. Saving keeps the current tabs." }
    if p.workspace_source_skipped { return "Skipped an unavailable or unsafe workspace source. Check the file path and reopen it." }
    if p.index_failed || p.memory_failed { return "Cache unavailable – analysis continues in memory." }
    return ""
}

// A failed save leaves the editor and its jobs intact unless the user
// explicitly elects to discard the changes. No dialog is needed for caches.
allow_editor_leave :: proc(a:^Editor,confirm:=gfx.confirm_discard_changes) -> bool {
    err:=save_editor_on_leave(a)
    if err=="" { return true }
    a.status=err
    if !a.dirty && !a.persistence.workspace_dirty && !review_draft_pending(a) { return false }
    return confirm(err)
}
