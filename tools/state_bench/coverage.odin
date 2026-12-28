package main

import "core:fmt"
import "core:slice"
import "core:strings"
import ast "core:odin/ast"
import e "../../src/engine"

// Count the syntax independently of the reported writes. A selector skipped
// entirely by State must still contribute to the denominator.
Coverage :: struct {
    using reader:e.State_Reader,
    writes:map[e.Source_Location]^e.Catalog_Entry,
    reasons:map[e.Source_Location]string,
    selectors,resolved:int,
    missed:map[Miss_Group]Miss_Count,
    missing:map[e.Catalog_File_Name]string,
    affected:map[string]int,
    counts:[e.State_Access_Kind]int,
    indirect:int,
}
Miss_Group :: struct { entry:^e.Catalog_Entry, reason:string }
Miss_Count :: struct { first:e.Source_Location, count:int }

coverage_block :: proc(v:^ast.Visitor,statements:[]^ast.Stmt) {
    r:=(^Coverage)(v.data)
    parent:=r.constants
    e.state_predeclare(&r.reader,statements,parent)
    for stmt in statements { ast.walk(v,stmt) }
    r.constants=parent
}

coverage_visit :: proc(v:^ast.Visitor,node:^ast.Node) -> ^ast.Visitor {
    if node==nil { return nil }
    r:=(^Coverage)(v.data)
    #partial switch n in node.derived {
    case ^ast.Proc_Lit:
        return nil // nested procedures have their own catalog entry
    case ^ast.Block_Stmt:
        coverage_block(v,n.stmts)
        return nil
    case ^ast.Case_Clause:
        for expr in n.list { ast.walk(v,expr) }
        coverage_block(v,n.body)
        return nil
    case ^ast.When_Stmt:
        choice:=e.state_when_choice(&r.reader,n.cond)
        for arm,i in ([2]^ast.Stmt{n.body,n.else_stmt}) {
            if arm==nil || i==0 && choice==.No || i==1 && choice==.Yes { continue }
            // Selected statements belong to the surrounding block.
            if block,ok:=arm.derived.(^ast.Block_Stmt); ok {
                for stmt in block.stmts { ast.walk(v,stmt) }
            } else { ast.walk(v,arm) }
        }
        return nil
    case ^ast.Assign_Stmt:
        for lhs in n.lhs {
            expr:=ast.unparen_expr(lhs)
            #partial switch _ in expr.derived {
            case ^ast.Index_Expr,^ast.Deref_Expr: r.indirect+=1
            }
            sel,ok:=expr.derived.(^ast.Selector_Expr)
            if !ok || sel.field==nil { continue }
            r.selectors+=1
            loc:=e.location(sel.field)
            if r.writes[loc]==r.entry { r.resolved+=1; continue }
            reason:=r.reasons[loc]
            if reason=="" { reason="No matching write site" }
            key:=Miss_Group{r.entry,reason}
            group:=r.missed[key]
            if group.count==0 || loc.offset<group.first.offset { group.first=loc }
            group.count+=1
            r.missed[key]=group
        }
    case ^ast.Selector_Expr:
        if len(r.missing)>0 && r.reasons[e.location(n.field)]=="Unresolved package member" {
            if key,ok:=r.missing[{r.entry.file,e.name_of(n.expr)}]; ok {
                r.affected[key]+=1
            }
        }
    }
    return v
}

assignment_coverage :: proc(idx:^e.State_Index) -> Coverage {
    c:=idx.catalog
    // Resolve lexical constants from syntax without consulting State sites.
    builder:=e.State_Builder{c=c}
    r:=Coverage{}
    for site in idx.sites {
        r.counts[site.kind]+=1
        if site.target.owner!=nil && (site.kind==.Write || site.kind==.Read_Write) {
            r.writes[site.source]=site.entry
        }
    }
    for gap in idx.gaps { r.reasons[gap.source]=gap.reason }
    choices:=e.cleanup_declaration_choices(c)
    for &entry in c.entries {
        if entry.kind!=.Import || !e.projection_entry_visible(c,&entry,{}) { continue }
        collection,sep,_:=strings.partition(entry.signature,":")
        if sep!="" && c.navigation.body_imports[{entry.file,entry.name}]=="" {
            r.missing[{entry.file,entry.name}]=collection
            r.affected[collection]=0
        }
    }
    v:=ast.Visitor{visit=coverage_visit,data=&r}
    for &entry in c.entries {
        if !e.projection_entry_visible(c,&entry,{}) || entry.conditional && choices[entry.source]==.No { continue }
        r.reader={b=&builder,entry=&entry}
        if entry.kind==.Procedure {
            r.constants=e.state_procedure_constants(&builder,&entry)
            ast.walk(&v,entry.body)
        }
        else if entry.kind==.Global { ast.walk(&v,entry.value) }
    }
    r.reader={}
    return r
}

print_coverage :: proc(idx:^e.State_Index,cfg:^e.Config) {
    r:=assignment_coverage(idx)
    target:=cfg.target if cfg.target!="" else fmt.tprintf("%v_%v",ODIN_OS,ODIN_ARCH)
    fmt.printf("Scope: active project sources, tests excluded, target=%s",target)
    for define in cfg.defines { fmt.printf(" -define:%s",define) }
    for col in cfg.collections { fmt.printf(" -collection:%s=%s",col.name,col.path) }
    fmt.println()
    fmt.printf("selectors=%d resolved=%d unresolved=%d reads=%d read_writes=%d initializations=%d addresses=%d indirect_stores=%d\n",
        r.selectors,r.resolved,r.selectors-r.resolved,r.counts[.Read],r.counts[.Read_Write],r.counts[.Initialize],r.counts[.Address],r.indirect)
    names:[dynamic]string
    for name in r.affected { append(&names,name) }
    slice.sort(names[:])
    for name in names { fmt.printf("Missing collection %s: %d unresolved package member sites (set -collection:%s=PATH)\n",name,r.affected[name],name) }
    Row :: struct { using group:Miss_Group, using totals:Miss_Count }
    rows:[dynamic]Row
    for key,value in r.missed { append(&rows,Row{key,value}) }
    slice.sort_by(rows[:],proc(a,b:Row)->bool {
        if a.count!=b.count { return a.count>b.count }
        if a.first.file!=b.first.file { return a.first.file<b.first.file }
        return a.first.offset<b.first.offset
    })
    for row in rows {
        s:=row.first
        fmt.printf("missed=%d  %s.%s  %s  first=%s:%d:%d\n",row.count,row.entry.package_name,row.entry.name,row.reason,s.file,s.line,s.column)
    }
}
