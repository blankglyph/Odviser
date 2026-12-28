package engine

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:sync"

// Persist the declaration identity, never a result, AST pointer or line number.
// Input is one-based and includes untracked value parameters.
State_Expectation :: struct {
    file,package_name,procedure,parameter:string,
    input:int,
}

state_expectations_path :: proc(root:string) -> string {
    return join_path(metadata_dir(root),"readonly.json")
}

state_valid_expectation :: proc(item:State_Expectation) -> bool {
    if item.input<=0 || item.parameter=="_" || !strings.has_suffix(item.file,".odin") ||
       strings.contains_any(item.file,"\\:\x00\r\n") { return false }
    for part in strings.split(item.file,"/",context.temp_allocator) {
        if part=="" || part=="." || part==".." { return false }
    }
    for name in ([3]string{item.package_name,item.procedure,item.parameter}) {
        if name=="" || strings.contains_any(name," \t\r\n\x00/\\") { return false }
    }
    return true
}

state_expectation :: proc(c:^Catalog,p:^State_Parameter) -> (State_Expectation,bool) {
    d:=p.key.entry
    if !d.project_source || d.nested_literal || d.kind!=.Procedure { return {},false }
    file,ok:=relative_path(c.root,d.source.file)
    item:=State_Expectation{file,d.package_name,d.name,d.params[p.key.position].name,p.key.position+1}
    return item,ok && state_valid_expectation(item)
}

read_state_expectations :: proc(root:string) -> ([]State_Expectation,string) {
    if root=="" { return nil,"" }
    path:=state_expectations_path(root)
    if err:=validate_plain_path(path); err!="" { return nil,err }
    data,err:=os.read_entire_file(path,context.allocator)
    if err==.Not_Exist { return nil,"" }
    if err!=nil { return nil,fmt.aprintf("Cannot read .odviser/readonly.json (%v)",err) }
    items:[]State_Expectation
    if !strings.has_prefix(strings.trim_space(string(data)),"[") ||
       json.unmarshal(data,&items,spec=.JSON,flags={.Disallow_Unknown_Fields,.Disallow_Integer_Wrap})!=nil {
        return nil,"Invalid or unsupported .odviser/readonly.json"
    }
    seen:=make(map[State_Expectation]bool,len(items),context.temp_allocator)
    for item,i in items {
        if !state_valid_expectation(item) || seen[item] {
            return nil,fmt.aprintf("Invalid or duplicate expectation %d in .odviser/readonly.json",i+1)
        }
        seen[item]=true
    }
    return items,""
}

// Serialize local writers as well as other processes. Re-read under the
// project lock so two windows editing different inputs preserve both edits.
state_expectations_mutex:sync.Mutex
save_state_expectation :: proc(root:string,owner:Project_Root,item:State_Expectation,enabled:bool) -> string {
    context.allocator=context.temp_allocator
    if !state_valid_expectation(item) { return "Expected a named project input." }
    if err:=validate_project_metadata(root); err!="" { return err }
    path:=state_expectations_path(root)
    sync.mutex_lock(&state_expectations_mutex); defer sync.mutex_unlock(&state_expectations_mutex)
    lock,err:=open_metadata_lock(cat(path,".lock"),owner)
    if err!="" { return err }
    defer os.close(lock)
    if !lock_metadata_file(lock) { return "Cannot lock read-only expectations." }
    old,problem:=read_state_expectations(root)
    if problem!="" { return problem }
    items:=make([]State_Expectation,len(old)+1)
    n:=0
    for saved in old {
        if saved==item { continue }
        items[n]=saved; n+=1
    }
    if (n!=len(old))==enabled { return "" }
    if enabled { items[n]=item; n+=1 }
    items=items[:n]
    data,failure:=json.marshal(items,{pretty=true})
    if failure!=nil { return "Cannot encode read-only expectations." }
    return write_metadata_file(path,data,owner=owner)
}

// The review borrows the immutable State index. Source rows keep their
// indices so open Uses tabs and field explanations survive metadata edits.
State_Contract_Review :: struct {
    contracts:[]State_Contract,
    counts:[State_Contract_Status]int,
    saved:map[int]^State_Expectation,
    by_input:map[State_Parameter_Key]int,
    skipped:int,
    problem:string,
}

state_review_input :: proc(review:^State_Contract_Review,p:^State_Parameter) -> (^State_Contract,bool) {
    i:=int(p.contract)-1
    if i<0 {
        id,ok:=review.by_input[p.key]
        if !ok { return nil,false }
        i=id
    }
    return &review.contracts[i],i in review.saved
}

state_project_contracts :: proc(index:^State_Index,stop:^bool=nil) -> State_Contract_Review {
    if problem:=state_index_problem(index); problem!="" { return {problem=problem} }
    c:=index.catalog
    view:=State_Contract_Review{contracts=index.contracts,counts=index.contract_counts}
    items,err:=read_state_expectations(c.root)
    if err!="" || len(items)==0 { view.problem=err; return view }

    // Index each requested file once, including deliberately missing or
    // inactive declarations. Never open a path supplied in the JSON.
    Target :: struct { entry:^Catalog_Entry, ambiguous,conditional:bool }
    targets:=make(map[Catalog_Name]Target,context.temp_allocator)
    skipped:=make(map[string]bool,context.temp_allocator)
    choices:map[Source_Location]Body_When_Choice
    for item in items {
        context.allocator=context.temp_allocator
        if stop!=nil && sync.atomic_load(stop) { return {problem="Cancelled"} }
        if item.file in skipped { continue }
        path:=resolve_path(c.root,item.file)
        file:=c.navigation.files[path]
        skipped[item.file]=source_exclusion(c.analysis_settings.exclusions,c.root,path,scope=c.test_scope)!=.None ||
            !index.scope.include_tests && source_is_test(path,c.root,c.test_scope) ||
            file!=nil && !c.file_activity[file]
        // Catalogs with Git filtering omit ignored files and entire subtrees.
        // Use the generation's snapshot so a removed file still reports Invalid.
        when #defined(git_ignored) {
            if file==nil && git_ignored(c.git_ignore,path) { skipped[item.file]=true }
        }
        if skipped[item.file] || file==nil { continue }
        for d in c.navigation.file_entries[file] {
            if stop!=nil && sync.atomic_load(stop) { return {problem="Cancelled"} }
            if !d.active || !d.project_source || d.nested_literal || d.kind!=.Procedure && d.kind!=.Foreign { continue }
            name:=Catalog_Name{item.file,d.name}
            choice:=Body_When_Choice.Yes
            if d.conditional {
                if choices==nil { choices=cleanup_declaration_choices(c) }
                choice=choices[d.source]
            }
            old:=targets[name]
            if choice==.No {
                if old.entry==nil { targets[name]={} }
                continue
            }
            targets[name]={d,old.entry!=nil,choice==.Unknown}
        }
    }
    view.contracts=make([]State_Contract,len(index.contracts)+len(items))
    view.saved=make(map[int]^State_Expectation,len(items))
    view.by_input=make(map[State_Parameter_Key]int,len(items))
    copy(view.contracts,index.contracts)
    n:=len(index.contracts)
    for &item in items {
        if stop!=nil && sync.atomic_load(stop) { return {problem="Cancelled"} }
        target,found:=targets[{item.file,item.procedure}]
        if skipped[item.file] || found && target.entry==nil { view.skipped+=1; continue }
        check:=State_Contract{name=item.parameter}
        d:=target.entry
        pos:=item.input-1
        if d==nil || d.package_name!=item.package_name {
            check.problem="Saved procedure or file no longer found"
        } else if target.ambiguous {
            check.problem="Ambiguous saved procedure"
        } else if pos>=len(d.params) || d.params[pos].name!=item.parameter {
            check.problem="Saved input was renamed, removed or reordered"
        } else {
            check.key={d,pos}
            check.source=d.source
            if id,ok:=index.by_parameter[check.key]; ok {
                p:=&index.parameters[id]
                if p.contract!=0 {
                    view.saved[int(p.contract)-1]=&item
                    continue
                }
                check.source=p.binding
                view.by_input[p.key]=n
                if target.conditional { check.status=.Unverified; check.problem="Unresolved declaration condition" }
                state_contract_effect(&check,p)
            } else if d.body==nil || d.kind==.Foreign {
                check.status=.Unverified
                check.problem="Procedure body unavailable"
            } else { check.problem="Expected a tracked pointer or slice parameter" }
        }
        view.saved[n]=&item
        view.contracts[n]=check
        view.counts[check.status]+=1
        n+=1
    }
    view.contracts=view.contracts[:n]
    return view
}
