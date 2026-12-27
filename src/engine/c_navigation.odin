package engine

import "core:encoding/json"
import "core:os"
import "core:slice"
import "core:strings"

// Owned by the same arena as the C index. Paths and byte offsets are from
// Clang's buffers, never a second read of a possibly changed source tree.
C_Navigation :: struct {
    files:map[string]^C_Source,
    sites,bindings:map[Source_Location]int,
    by_site:map[Source_Location][dynamic]int,
    targets:map[string]C_Target,
}
C_Source :: struct {
    path,text:string,
    tokens:[dynamic]C_Token,
    functions,references:[dynamic]int,
    inconsistent:bool,
}
C_Token :: struct { start,end:int, kind:C_Token_Kind }
C_Token_Kind :: enum u32 { Punctuation, Keyword, Identifier, Literal, Comment }

c_source :: proc(c:^Catalog,path:string) -> ^C_Source {
    if c==nil || c.c_index==nil || strings.has_suffix(path,".odin") { return nil }
    files:=c.c_index.navigation.files
    if file:=files[path]; file!=nil { return file }
    context.allocator=context.temp_allocator
    canonical:=canonical_path(path)
    when ODIN_OS==.Windows {
        for key,file in files { if strings.equal_fold(key,canonical) { return file } }
    }
    return files[canonical]
}

c_capture_source :: proc(s:^C_Scan,file:rawptr,path:string) {
    api,nav:=s.api,&s.inputs.index.navigation
    size:uint
    data:=api.getFileContents(s.tu,file,&size)
    if data==nil || size>uint(max(u32)) { return }
    text:=string(data[:size])
    if prior:=nav.files[path]; prior!=nil {
        if !prior.inconsistent && prior.text!=text {
            prior.inconsistent=true
            c_problem(s.inputs.index,path,"Header changed during C indexing. Refresh the index.")
        }
        return
    }
    src:=new(C_Source)
    src.path=path; src.text=strings.clone(text)
    nav.files[path]=src
    if size==0 { return }
    extent:=api.getRange(api.getLocationForOffset(s.tu,file,0),api.getLocationForOffset(s.tu,file,u32(size)))
    tokens:[^]CX_Token
    count:u32
    api.tokenize(s.tu,extent,&tokens,&count)
    if tokens==nil { return }
    defer api.disposeTokens(s.tu,tokens,count)
    reserve(&src.tokens,int(count))
    for token in tokens[:count] {
        span:=api.getTokenExtent(s.tu,token)
        start:=c_location(s,api.getRangeStart(span))
        end:=c_location(s,api.getRangeEnd(span))
        if start.file==path && end.file==path && start.offset<end.offset && end.offset<=len(text) {
            append(&src.tokens,C_Token{start.offset,end.offset,C_Token_Kind(api.getTokenKind(token))})
        }
    }
}

c_prepare_navigation :: proc(l:^C_Lookup,targets:map[string]C_Target) {
    index:=l.index; nav:=&index.navigation
    nav.targets=targets
    for &f,i in index.functions {
        src:=nav.files[f.identifier.file]
        if src==nil || src.inconsistent || !index.units[f.unit].matches_target { continue }
        // A macro can put the expansion location on an unrelated token.
        at,end:=f.identifier.offset,f.identifier.end_offset
        if at<0 || end>len(src.text) || at>=end || src.text[at:end]!=f.name { continue }
        nav.sites[f.source]=i
        append(&src.functions,i)
        // Prototypes can link to definitions even in the absence of a call.
        if !f.definition && f.symbol not_in nav.targets { nav.targets[f.symbol]=c_call_target(l,f.symbol) }
    }
    for &ref,i in index.references {
        if src:=nav.files[ref.source.file]; src!=nil {
            append(&src.references,i)
            if ref.symbol not_in nav.targets { nav.targets[ref.symbol]=c_call_target(l,ref.symbol) }
        }
    }
    add_binding :: proc(nav:^C_Navigation,index:^C_Index,site:Source_Location,i:int) {
        f,found:=nav.sites[site]
        if !found { return }
        id:=index.functions[f].identifier
        rows:=nav.by_site[id]
        if len(rows)>0 && rows[len(rows)-1]==i { return }
        append(&rows,i); nav.by_site[id]=rows
    }
    for &binding,i in index.bindings {
        nav.bindings[binding.source]=i
        if binding.target.status!=.Resolved && binding.target.status!=.Declaration_Only { continue }
        for loc in binding.declarations { add_binding(nav,index,loc,i) }
        if binding.target.status==.Resolved { add_binding(nav,index,binding.target.source,i) }
    }
    for _,src in nav.files {
        // A static inline header function has a separate identity in every
        // unit, but its physical outline and Explorer row appear just once.
        slice.sort_by_with_data(src.functions[:],proc(a,b:int,data:rawptr)->bool {
            fs:=(^C_Index)(data).functions
            return fs[a].identifier.offset<fs[b].identifier.offset
        },index)
        kept:=0
        for i in src.functions {
            if kept>0 && index.functions[src.functions[kept-1]].identifier==index.functions[i].identifier { continue }
            src.functions[kept]=i; kept+=1
        }
        resize(&src.functions,kept)
    }
}

// Run on the existing editor worker before publication. Cached Odin syntax
// can be requested for individual link attributes at this point.
index_editor_c_sources :: proc(c:^Catalog,job:^Job) {
    // Explicit exclusions stay available for "Include in analysis" even
    // if the excluded source was the last translation unit in the project.
    for path in c.analysis_settings.exclusions.paths {
        if !strings.has_suffix(path,".c") && !strings.has_suffix(path,".h") { continue }
        if !git_ignored(c.git_ignore,path) && path_is_within(c.root,path) && validate_plain_path(path)=="" && os.is_file(path) &&
           analysis_path_exclusion(c.analysis_settings.exclusions.paths,path)==.Path {
            append(&c.excluded,Excluded_Source{path,false,.Path})
        }
    }
    config:C_Config
    path:=join_path(c.root,"odviser-c.json")
    if os.exists(path) {
        if validate_plain_path(path)!="" || !os.is_file(path) {
            append(&c.diagnostics,Diagnostic{warning=true,message="Invalid odviser-c.json path"}); return
        }
        bytes,err:=os.read_entire_file(path,context.allocator)
        if err!=nil || json.unmarshal(bytes,&config)!=nil {
            append(&c.diagnostics,Diagnostic{warning=true,message="Cannot read odviser-c.json"}); return
        }
    }
    index:=build_c_index(c,config,job)
    if len(index.units)==0 && len(index.diagnostics)==0 { return }
    c.c_index=new(C_Index); c.c_index^=index
    for d in index.diagnostics {
        warning:=d; warning.warning=true
        // Invalid configuration paths and external files are never links.
        if warning.source.file not_in index.navigation.files { warning.source={} }
        append(&c.diagnostics,warning)
    }
}
