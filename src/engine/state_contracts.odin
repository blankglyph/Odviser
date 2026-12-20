package engine

import "core:fmt"
import ast "core:odin/ast"
import "core:slice"
import "core:strings"

// A source assertion about writes through a named input, never a fact
// for the solver. Only line comments attached to declarations count.
STATE_READONLY :: "odviser:readonly"
State_Contract_Status :: enum u8 { Invalid, Verified, Violated, Unverified }
State_Contract :: struct {
    key:State_Parameter_Key,
    name:string,
    source:Source_Location,
    status:State_Contract_Status,
    problem:string,
}

state_contract_comment :: proc(text:string) -> bool {
    return strings.has_prefix(text,"//") && strings.has_prefix(strings.trim_space(text[2:]),STATE_READONLY)
}

state_collect_contracts :: proc(b:^State_Builder,d:^Catalog_Entry,docs:^ast.Comment_Group,conditional:bool) {
    for token in docs.list {
        if !state_contract_comment(token.text) { continue }
        line:=strings.trim_space(token.text[2:])
        rest:=line[len(STATE_READONLY):]
        pos:=token.pos
        source:=Source_Location{pos.file,pos.line,pos.column,pos.offset,pos.offset+len(token.text)}
        if len(rest)>0 && rest[0]!=' ' && rest[0]!='\t' {
            append(&b.contracts,State_Contract{key={d,-1},source=source,problem="Expected a space and parameter names after odviser:readonly"})
            continue
        }
        for {
            if state_stopping(b) { return }
            item,comma,tail:=strings.partition(rest,",")
            name:=strings.trim_space(item)
            check:=State_Contract{key={d,-1},name=name,source=source}
            if name=="" || name=="_" {
                check.problem="Expected a named parameter"
            } else if d.kind!=.Procedure && d.kind!=.Foreign {
                check.problem="Expected a procedure declaration"
            } else {
                for param,i in d.params {
                    if param.name!=name { continue }
                    if check.key.position>=0 { check.problem="Ambiguous parameter name"; break }
                    check.key.position=i
                }
                if check.key.position<0 { check.problem="No such input parameter" }
                if check.problem=="" && conditional {
                    check.status=.Unverified
                    check.problem="Unresolved declaration condition"
                }
            }
            append(&b.contracts,check)
            if comma=="" { break }
            rest=tail
        }
    }
}

// Called only after aliases, returns and call effects have stabilized.
// Known writes take precedence over a gap on a different path.
state_check_contracts :: proc(b:^State_Builder,index:^State_Index) {
    slice.stable_sort_by(b.contracts[:],proc(a,b:State_Contract) -> bool {
        if a.source.file!=b.source.file { return a.source.file<b.source.file }
        return a.source.offset<b.source.offset
    })
    index.contracts=slice.clone(b.contracts[:])
    for &check,i in index.contracts {
        if state_stopping(b) { return }
        if check.problem=="" || check.status==.Unverified {
            d:=check.key.entry
            id,ok:=index.by_parameter[check.key]
            if d.body==nil || d.kind==.Foreign {
                check.status=.Unverified
                check.problem="Procedure body unavailable"
            } else if !ok {
                check.status=.Invalid
                check.problem="Expected a tracked pointer or slice parameter"
            } else if p:=&index.parameters[id]; p.contract!=0 {
                check.status=.Invalid
                check.problem="Duplicate read-only contract"
            } else {
                p.contract=u32(i+1)
                state_contract_effect(&check,p)
            }
        }
        index.contract_counts[check.status]+=1
    }
}

state_contract_effect :: proc(check:^State_Contract,p:^State_Parameter) {
    switch p.effect {
    case .Direct,.Indirect: check.status=.Violated; check.problem=""
    case .Unknown: check.status=.Unverified
    case .Read_Only:
        if p.key.entry.file.syntax_error_count!=0 {
            check.status=.Unverified
            check.problem="Tooling parser reported errors in this file"
        } else if check.problem=="" { check.status=.Verified }
    }
}

state_contract_query :: proc(index:^State_Index,key:State_Parameter_Key) -> (^State_Contract,State_Query_Status) {
    p,status:=state_parameter_query(index,key)
    if status!=.Ready { return nil,status }
    if p.contract==0 { return nil,.Ready }
    return &index.contracts[p.contract-1],.Ready
}

// A syntax error can prevent a declaration from entering the catalog.
// Unrelated unresolved state accesses alone do not hide declarations.
state_contract_source_errors :: proc(index:^State_Index,report:^strings.Builder=nil) -> bool {
    c:=index.catalog
    failed:=false
    if c.file_count==0 {
        if report!=nil { fmt.sbprintf(report,"No source files\n") }
        failed=true
    }
    if c.unreadable_source!="" {
        if report!=nil { fmt.sbprintf(report,"Unreadable source %s\n",c.unreadable_source) }
        failed=true
    }
    for diag in c.diagnostics {
        if diag.warning || !index.scope.include_tests && source_is_test(diag.source.file,c.root,c.test_scope) { continue }
        if report!=nil { fmt.sbprintf(report,"%s %s\n",diag.source.file,diag.message) }
        failed=true
    }
    // parse_file can return true after recovering within a declaration.
    // Recovery may consume the next declaration, including its docs. Look
    // for the marker only in affected files, never infer a contract from it.
    for file in c.files {
        if file.syntax_error_count==0 || !c.file_activity[file] || !strings.contains(file.src,STATE_READONLY) { continue }
        if !index.scope.include_dependencies && c.root!="" && !path_is_within(c.root,file.fullpath) { continue }
        if !index.scope.include_tests && source_is_test(file.fullpath,c.root,c.test_scope) { continue }
        if report!=nil { fmt.sbprintf(report,"%s Tooling parser errors may have hidden read-only contracts\n",file.fullpath) }
        failed=true
    }
    return failed
}

// Shared by the read-only desktop command and the benchmark driver. Fail
// closed when a source error could have hidden an annotated declaration.
state_contract_report :: proc(index:^State_Index) -> (text:string,ok:bool) {
    if status:=state_index_status(index); status!=.Ready {
        return fmt.aprintf("State unavailable (%v)\n",status),false
    }
    b:strings.Builder
    ok= !state_contract_source_errors(index,&b)
    view:=state_project_contracts(index)
    if view.problem!="" { fmt.sbprintf(&b,"%s\n",view.problem); ok=false }
    for check,i in view.contracts {
        d,at:=check.key.entry,check.source
        item:=view.saved[i]
        if d==nil {
            fmt.sbprintf(&b,"%s %v %s.%s(%s)  saved input %d",item.file,check.status,item.package_name,item.procedure,check.name,item.input)
        } else {
            fmt.sbprintf(&b,"%s:%d:%d %v %s.%s(%s)",at.file,at.line,at.column,check.status,d.package_name,d.name,check.name)
            if item!=nil { fmt.sbprintf(&b,"  saved") }
        }
        if check.status!=.Verified { ok=false }
        if check.problem!="" { fmt.sbprintf(&b,"  %s\n",check.problem); continue }
        p:=&index.parameters[index.by_parameter[check.key]]
        fmt.sbprintf(&b,"  %v",p.effect)
        if p.returns_alias { fmt.sbprintf(&b,"  returns alias") }
        fmt.sbprintf(&b,"\n")
        if check.status==.Verified { continue }
        trace:=state_parameter_explain(index,check.key,p.effect,32)
        for h in trace.hops {
            entry:=h.parameter.key.entry
            loc:=location(h.call) if h.call!=nil else location(h.use.token)
            fmt.sbprintf(&b,"  %s:%d:%d %s.%s ",loc.file,loc.line,loc.column,entry.package_name,entry.name)
            if h.call!=nil { fmt.sbprintf(&b,"Call") }
            else if h.use.reason!=.None { fmt.sbprintf(&b,"Unknown (%v)",h.use.reason) }
            else { fmt.sbprintf(&b,"%v",h.use.kind) }
            if h.use.via_alias { fmt.sbprintf(&b," via alias") }
            if h.use.model!=.None { fmt.sbprintf(&b," %s.%s",state_model_package(h.use.model),source_slice(entry.file,h.use.token)) }
            fmt.sbprintf(&b,"\n")
        }
        if trace.more { fmt.sbprintf(&b,"  More steps in State Explorer\n") }
        delete(trace.hops)
        delete(trace.path)
    }
    if view.skipped>0 { fmt.sbprintf(&b,"saved_outside_scope=%d\n",view.skipped) }
    n:=view.counts
    fmt.sbprintf(&b,"contracts=%d verified=%d violated=%d unverified=%d invalid=%d\n",
        len(view.contracts),n[.Verified],n[.Violated],n[.Unverified],n[.Invalid])
    return strings.to_string(b),ok
}
