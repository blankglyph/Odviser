package engine

import "core:fmt"
import "core:strings"
import ast "core:odin/ast"

// The boundary reader receives an API only after resolving the foreign
// declaration's linked symbol and checking its C signature.
Boundary_Operation :: enum { Construct, Destroy, Borrow, Resize, Load_BMP, Open_Font, Prepare }
Boundary_Contract :: struct { operation:Boundary_Operation, domain:string, operand:int, explanation:string }
Memory_Boundary_Kind :: enum { Allocation, Release, Alias, Borrow, Observe, Transfer, Resize, Unknown }
Memory_Boundary :: struct {
    kind:Memory_Boundary_Kind,
    site:Cleanup_Site, source:Source_Location, // dependency statement or foreign declaration
    api,explanation,reference:string,
    value:int, guard:Cleanup_Predicate,
}

boundary_contract :: proc(api:string)->Boundary_Contract {
    switch api {
    case "sqlite3_prepare_v2": return {.Prepare,"SQLite statements",-1,""}
    case "sqlite3_finalize": return {.Destroy,"SQLite statements",0,"Finalizes the statement, including when it returns a previous evaluation error."}
    case "vendor:sdl3.CreateSurface": return {.Construct,"SDL surfaces",-1,"A non-nil result owns a surface reference. Release it with DestroySurface."}
    case "vendor:sdl3.CreateTexture": return {.Construct,"SDL textures",-1,"A non-nil result owns a texture. Release it with DestroyTexture."}
    case "vendor:sdl3.CreateTextureFromSurface": return {.Construct,"SDL textures",-1,"A non-nil result owns a texture. The source surface stays with its owner."}
    case "vendor:sdl3.GetDisplays": return {.Construct,"SDL memory",-1,"A non-nil result owns the ID array. Release it with SDL_free."}
    case "vendor:sdl3.GetClipboardText": return {.Construct,"SDL memory",-1,"Release the returned text with SDL_free, including empty text."}
    case "vendor:sdl3.malloc": return {.Construct,"SDL memory",-1,"A non-nil result owns SDL-allocated bytes."}
    case "vendor:sdl3.IOFromConstMem": return {.Construct,"SDL streams",0,"The new stream borrows the input buffer until CloseIO."}
    case "vendor:sdl3.LoadBMP_IO": return {.Load_BMP,"SDL surfaces",0,"A non-nil result owns a surface. closeio controls stream cleanup independently of this result."}
    case "vendor:sdl3/ttf.OpenFontIO": return {.Open_Font,"SDL_ttf fonts",0,"A non-nil result owns a font. Its stream must stay open until CloseFont."}
    case "vendor:sdl3.GetWindowSurface": return {.Borrow,"SDL surfaces",0,"Window-owned surface. Window destruction or resize invalidates it. Caller must not destroy it."}
    case "vendor:sdl3.DestroySurface": return {.Destroy,"SDL surfaces",0,"Releases the caller's surface reference."}
    case "vendor:sdl3.DestroyTexture": return {.Destroy,"SDL textures",0,"Destroys the texture."}
    case "vendor:sdl3.CloseIO": return {.Destroy,"SDL streams",0,"Closes the stream even if flushing fails."}
    case "vendor:sdl3/ttf.CloseFont": return {.Destroy,"SDL_ttf fonts",0,"Closes the font and its owned stream, if any."}
    case "vendor:sdl3.free": return {.Destroy,"SDL memory",0,"Releases SDL-allocated bytes."}
    case "vendor:sdl3.realloc": return {.Resize,"SDL memory",0,"Nil leaves the old buffer live. Success can relocate it. SDL treats size zero as one byte."}
    }
    return {}
}

boundary_record :: proc(r:^Cleanup_Reader,site:Cleanup_Site,kind:Memory_Boundary_Kind,api,why,reference:string,
                        source:Source_Location,value:int,guard:Cleanup_Predicate)->int {
    observed:=site; observed.guard=guard
    append(&r.b.index.boundaries,Memory_Boundary{kind,observed,source,api,why,reference,value,guard})
    return len(r.b.index.boundaries)
}

boundary_source :: proc(r:^Cleanup_Reader,n:^ast.Call_Expr,model:Cleanup_Library,api:string,fresh,released:Cleanup_Predicate) {
    site:=memory_source_site(r,n,api,0)
    if model.guarded {
        add :: proc(r:^Cleanup_Reader,site:Cleanup_Site,kind:Memory_Boundary_Kind,api,why:string,source:Source_Location,test:Cleanup_Predicate) {
            guard:=cleanup_and(&r.b.index.conditions,r.guard,test)
            if guard!=GUARD_FALSE { boundary_record(r,site,kind,api,why,fmt.aprintf("%s:%d",source.file,source.line),source,0,guard) }
        }
        if model.destroy>0 { add(r,site,.Release,api,"Releases the supplied value.",model.release_source,released) }
        if model.fresh { add(r,site,.Allocation,api,"Returns fresh storage.",model.source,fresh) }
        if model.alias>0 {
            add(r,site,.Borrow if model.view else .Alias,api,
                "Returns a view of the argument's backing storage." if model.view else "Returns caller-supplied storage.",model.alias_source,-fresh)
        }
        return
    }
    kind:=Memory_Boundary_Kind.Allocation; why:="Returns fresh storage."
    if model.destroy!=0 { kind=.Release; why="The Odin body releases the supplied value." }
    else if model.fresh && model.alias!=0 { why="May allocate or return the original argument." }
    else if model.view { kind=.Borrow; why="Returns a view of the argument's backing storage." }
    else if model.alias!=0 { kind=.Alias; why="Returns caller-supplied storage." }
    else if model.reads_backing { kind=.Observe; why="Reads the supplied storage and returns scalar values." }
    source:=model.source
    reference:=api
    if source.file!="" { reference=fmt.aprintf("%s:%d",source.file,source.line) }
    boundary_record(r,site,kind,api,why,reference,source,0,r.guard)
}

boundary_unknown :: proc(r:^Cleanup_Reader,n:^ast.Call_Expr,name:string,e:^Catalog_Entry) {
    site:=memory_source_site(r,n,e.name,0)
    explanation:="Foreign declaration. Ownership and result effects are unknown." if e.body==nil else "Odin body has no complete effect summary. Ownership and result effects are unknown."
    api:=name if name!="" && name!=e.key else e.name
    boundary_record(r,site,.Unknown,api,explanation,e.source.file,e.source,0,r.guard)
}

boundary_domain :: proc(idx:^Cleanup_Index,domain:string)->int {
    id:=cleanup_named(idx,cat("#foreign:",domain)); idx.boundary_domains[id]=domain
    return id
}

boundary_release :: proc(r:^Cleanup_Reader,n:^ast.Call_Expr,args:[]Cleanup_Value,pos,domain:int,guard:Cleanup_Predicate,deletes:=false) {
    if pos<0 || guard==GUARD_FALSE { return }
    idx:=r.b.index; actual:=memory_argument(n.args[pos]); v:=args[pos]
    if v.id==0 { return }
    guard:=guard
    if success,nullable:=idx.boundary_success[v.id]; nullable { guard=cleanup_and(&idx.conditions,guard,success) }
    if guard==GUARD_FALSE { return }
    slot,_:=cleanup_lvalue(r,actual)
    site:=cleanup_site(r,n,source_slice(r.b.catalog.entries[r.entry].file,actual)); site.binding=v.binding; site.guard=guard
    id:=v.id
    if deletes && !v.pointer && (v.dynamic_array || v.is_map) {
        id=container_backing(idx,id)
        if v.dynamic_array { idx.array_deletes[site.source]=true }
    }
    append(&idx.releases,Cleanup_Release{site=site,argument=pos,value=id,slot=cleanup_inventory_slot(idx,slot),allocator=domain,guard=guard})
    ownership_release(r,len(idx.releases)-1)
}

boundary_call :: proc(r:^Cleanup_Reader,n:^ast.Call_Expr,api:string,c:Boundary_Contract,decl:^Catalog_Entry,args:[]Cleanup_Value,hint:string)->Cleanup_Value {
    idx:=r.b.index
    site:=cleanup_site(r,n,hint if hint!="" else source_slice(r.b.catalog.entries[r.entry].file,n.expr))
    source:=decl.source
    prefix:="https://wiki.libsdl.org/SDL3/SDL_"
    if strings.has_prefix(api,"vendor:sdl3/ttf.") { prefix="https://wiki.libsdl.org/SDL3_ttf/TTF_" }
    reference:=cat(prefix,api[strings.last_index_byte(api,'.')+1:])
    pos:=cleanup_argument_index(n.args,decl.params[c.operand].name,c.operand) if c.operand>=0 else -1
    if api=="sqlite3_prepare_v2" {
        return boundary_prepare(r,n,args,decl,site)
    }
    if api=="sqlite3_finalize" { reference="https://sqlite.org/c3ref/finalize.html" }
    input:=Cleanup_Value{}; if pos>=0 { input=args[pos] }
    domain:=boundary_domain(idx,c.domain)
    if c.operation==.Destroy {
        boundary_record(r,site,.Release,api,c.explanation,reference,source,input.id,r.guard)
        boundary_release(r,n,args,pos,domain,r.guard)
        return {}
    }
    success:=cleanup_decision(&idx.conditions,cleanup_id(idx),GUARD_FALSE,GUARD_TRUE)
    result:=Cleanup_Value{id=cleanup_id(idx),pointer=true}
    idx.boundary_success[result.id]=success
    allocated:=site; allocated.guard=cleanup_and(&idx.conditions,r.guard,success)
    if c.operation==.Borrow {
        borrow_from(r,n,&result,input,input.id); idx.boundary_views[result.id]=result.backing
        boundary_record(r,site,.Borrow,api,c.explanation,reference,source,result.id,allocated.guard)
        return result
    }
    if c.operation==.Resize {
        if pos<0 { return {} }
        fresh:=name_of(ast.unparen_expr(memory_argument(n.args[pos])))=="nil"
        ev:=Allocator_Resize{allocator=domain,site=site,op=.Resize,old=input.id,result=result.id,fresh=fresh,success=success}
        if fresh { append(&idx.allocations,Cleanup_Allocation{allocated,domain,result.id,false,false}) }
        else {
            cleanup_link(idx,input.id,result.id,evidence=memory_record_evidence(r,n,.Result,site.label,input.binding))
            idx.resize_results[result.id]=len(idx.allocator_resizes); result.backing=input.id
        }
        append(&idx.allocator_resizes,ev)
        boundary_record(r,site,.Resize,api,c.explanation,reference,source,result.id,allocated.guard)
        return result
    }
    append(&idx.allocations,Cleanup_Allocation{allocated,domain,result.id,false,false})
    boundary_record(r,site,.Allocation,api,c.explanation,reference,source,result.id,allocated.guard)
    if c.operation==.Construct && pos>=0 { borrow_from(r,n,&result,input,borrow_storage(r,input)) }
    if c.operation!=.Load_BMP && c.operation!=.Open_Font { return result }
    flag:=cleanup_argument_index(n.args,decl.params[1].name,1)
    if flag<0 || pos<0 { return result }
    closes:=cleanup_and(&idx.conditions,r.guard,args[flag].predicate)
    if c.operation==.Load_BMP {
        if closes!=GUARD_FALSE {
            boundary_release(r,n,args,pos,boundary_domain(idx,"SDL streams"),closes)
            boundary_record(r,site,.Release,api,"With closeio true, SDL closes the input on both success and failure.",reference,source,input.id,closes)
        }
    } else {
        borrow_from(r,n,&result,input,input.id)
        if closes!=GUARD_FALSE && input.id!=0 {
            // The API specifies ownership on successful open. Its public
            // contract does not promise a usable stream after a failed open.
            actual:=memory_argument(n.args[pos])
            for failed in ([2]bool{false,true}) {
                condition:=cleanup_and(&idx.conditions,closes,-success if failed else success)
                if condition==GUARD_FALSE { continue }
                s:=site; s.guard=condition
                why:="After a successful open with closeio true, only the font owns stream cleanup."
                if failed { why="Stream disposition after a failed open with closeio true is unspecified by this contract." }
                row:=boundary_record(r,s,.Unknown if failed else .Transfer,api,why,reference,source,input.id,condition)
                cleanup_record_read(r,actual,input,0,true)
                i:=len(idx.reads)-1; idx.reads[i].site.guard=condition; idx.reads[i].unknown=failed
                idx.opaque_sites[i]=s; idx.boundary_handoffs[i]=row
            }
        }
    }
    return result
}

boundary_out :: proc(r:^Cleanup_Reader,address,value:Cleanup_Value,site:Cleanup_Site)->bool {
    if address.alias_slot!=0 { borrow_write_slot(r,{address.alias_slot,address.alias_field,GUARD_TRUE},value,site); return true }
    for target in address.alias_targets { borrow_write_slot(r,target,value,site) }
    return len(address.alias_targets)>0
}

boundary_prepare :: proc(r:^Cleanup_Reader,n:^ast.Call_Expr,args:[]Cleanup_Value,e:^Catalog_Entry,site:Cleanup_Site)->Cleanup_Value {
    ref :: "https://sqlite.org/c3ref/prepare.html"
    api :: "sqlite3_prepare_v2"
    idx:=r.b.index
    positions:[5]int
    for &p,i in positions { p=cleanup_argument_index(n.args,e.params[i].name,i); if p<0 { return {} } }
    status:=Cleanup_Value{id=cleanup_id(idx)}
    success:=cleanup_decision(&idx.conditions,cleanup_id(idx),GUARD_FALSE,GUARD_TRUE)
    idx.boundary_status[status.id]=success
    text:=args[positions[1]]
    tail:=positions[4]
    if name_of(memory_argument(n.args[tail]))!="nil" {
        view:=Cleanup_Value{id=cleanup_id(idx),pointer=true}
        borrow_from(r,n,&view,text,borrow_storage(r,text))
        traced:=boundary_out(r,args[tail],view,site)
        boundary_record(r,site,.Borrow if traced else .Unknown,api,"The tail points into the caller's SQL text.",ref,e.source,view.id,r.guard)
    }
    stmt:=positions[3]; dest:=args[stmt]
    arg:=memory_argument(n.args[stmt])
    size:=args[positions[2]].integer
    no_sql:=size.known && size.value==0
    if string_lit,ok:=ast.unparen_expr(memory_argument(n.args[positions[1]])).derived.(^ast.Basic_Lit); ok && string_lit.tok.kind==.String {
        if sql,decoded:=strconv_unquote(string_lit.tok.text); decoded && strings.trim(sql," \t\r\n\v\f")=="" { no_sql=true }
    }
    if no_sql {
        _=boundary_out(r,dest,{},site)
        boundary_record(r,site,.Observe,api,"The SQL input is empty. No statement is produced.",ref,e.source,0,r.guard)
        return status
    }
    value:=Cleanup_Value{id=cleanup_id(idx),pointer=true}
    nonempty:=cleanup_decision(&idx.conditions,cleanup_id(idx),GUARD_FALSE,GUARD_TRUE)
    idx.boundary_success[value.id]=cleanup_and(&idx.conditions,success,nonempty)
    allocated:=site
    allocated.label=strings.trim_prefix(source_slice(r.b.catalog.entries[r.entry].file,arg),"&")
    allocated.guard=cleanup_and(&idx.conditions,r.guard,idx.boundary_success[value.id])
    append(&idx.allocations,Cleanup_Allocation{allocated,boundary_domain(idx,"SQLite statements"),value.id,false,false})
    value.binding=memory_add_evidence(idx,.Call_Write,allocated)
    traced:=boundary_out(r,dest,value,allocated)
    why:="A successful prepare with a statement writes caller-owned storage. Empty SQL and failures write nil."
    if !traced { why="The call can create a statement. The destination of the output pointer is unresolved." }
    boundary_record(r,allocated,.Allocation,api,why,ref,e.source,value.id,allocated.guard)
    return status
}

// Diagnose a release at its actual ownership boundary. Keep the failed-open
// path separate and leave a subsequent read legal when only cleanup moved.
boundary_check_cleanup :: proc(idx:^Cleanup_Index) {
    restrictions:=make(map[[2]int][dynamic]int)
    for b,i in idx.boundaries {
        if b.value==0 || b.kind!=.Transfer && !(b.kind==.Borrow && b.api=="vendor:sdl3.GetWindowSurface") { continue }
        k:=[2]int{b.site.entry,b.value}; list:=restrictions[k]; append(&list,i); restrictions[k]=list
    }
    for &release in idx.releases {
        candidates:=restrictions[{release.site.entry,release.value}]
        for i in candidates {
            b:=idx.boundaries[i]
            if !memory_runs_after(idx,b.site,release.site) { continue }
            active:=cleanup_and(&idx.conditions,release.guard,b.guard)
            if active==GUARD_FALSE { continue }
            possible:=cleanup_and(&idx.conditions,release.guard,-b.guard)!=GUARD_FALSE
            append(&idx.boundary_warnings,Memory_Warning{kind=.Boundary_Cleanup,possible=possible,
                site=release.site,related=b.site,has_related=true,owner= -1,allocator= -1,allocation= -1,condition=active,boundary=i})
            release.guard=cleanup_and(&idx.conditions,release.guard,-b.guard)
        }
    }
}

// Only split a local escape when the alternatives at one external call cover
// the acquisition guard. An unresolved receiver or caller keeps its broader
// fate; it cannot inherit the witness from another invocation.
boundary_outcome_sites :: proc(idx:^Cleanup_Index)->map[int][dynamic]int {
    by_value:=make(map[int][dynamic]int)
    for _,row in idx.boundary_handoffs {
        value:=idx.boundaries[row-1].value
        list:=by_value[value]; append(&list,row); by_value[value]=list
    }
    return by_value
}
boundary_split_outcomes :: proc(idx:^Cleanup_Index,alloc:Cleanup_Allocation,m:^Memory_Allocation,rows:[dynamic]int) {
    if len(rows)==0 || len(m.outcomes)!=1 { return }
    original:=m.outcomes[0]
    if original.fate!=.Handed_Off || original.call!=0 || original.limited { return }
    first:=idx.boundaries[rows[0]-1].site; coverage:=GUARD_FALSE
    if first.entry!=alloc.site.entry { return }
    for row in rows {
        b:=idx.boundaries[row-1]
        if b.site.source!=first.source || b.site.order!=first.order { return }
        coverage=cleanup_or(&idx.conditions,coverage,b.guard)
    }
    if cleanup_and(&idx.conditions,alloc.site.guard,-coverage)!=GUARD_FALSE { return }
    clear(&m.outcomes)
    for row in rows {
        b:=idx.boundaries[row-1]; item:=original; item.boundary=row
        if b.kind==.Transfer { item.fate=.Transferred }
        append(&m.outcomes,item)
    }
}
