package engine

import ast "core:odin/ast"

// Induction for a direct two-argument tail recursion. At zero the sole
// effect releases this formal. Every other step forwards it unchanged
// and decreases the nonnegative integer by one. Do not infer termination
// from the presence of a recursive edge or a reachable free alone.
cleanup_countdown_step :: proc(b:^Cleanup_Builder,param:[2]int,release:Cleanup_Release)->int {
    entry,pos:=param[0],param[1]
    decl:=&b.catalog.entries[entry]
    if decl.body==nil || len(decl.params)!=2 || len(decl.results)!=0 || release.displacement!=.Base { return 0 }
    body,ok:=decl.body.derived.(^ast.Block_Stmt)
    if !ok || len(body.stmts)!=2 { return 0 }
    base,branch:=body.stmts[0].derived.(^ast.If_Stmt)
    if !branch || base.init!=nil || base.else_stmt!=nil || base.cond==nil { return 0 }
    condition,comparison:=ast.unparen_expr(base.cond).derived.(^ast.Binary_Expr)
    if !comparison || condition.op.text!="==" { return 0 }
    counter:=decl.params[1-pos]
    ident :: proc(x:^ast.Expr,name:string)->bool {
        id,ok:=ast.unparen_expr(x).derived.(^ast.Ident)
        return ok && id.name==name
    }
    literal :: proc(x:^ast.Expr,value:int)->bool {
        n,ok:=ast.unparen_expr(x).derived.(^ast.Basic_Lit)
        return ok && loop_integer_literal(n)==Loop_Integer{value,true}
    }
    if counter.type_name!="int" || !ident(condition.left,counter.name) || !literal(condition.right,0) { return 0 }
    arm,block:=base.body.derived.(^ast.Block_Stmt)
    if !block || len(arm.stmts)!=2 { return 0 }
    action,expression:=arm.stmts[0].derived.(^ast.Expr_Stmt)
    if !expression || location(action.expr)!=release.site.source { return 0 }
    free_call,invocation:=action.expr.derived.(^ast.Call_Expr)
    if !invocation || len(free_call.args)!=1 || !ident(free_call.args[0],decl.params[pos].name) { return 0 }
    ret,returns:=arm.stmts[1].derived.(^ast.Return_Stmt)
    if !returns || len(ret.results)!=0 { return 0 }
    tail,stmt:=body.stmts[1].derived.(^ast.Expr_Stmt)
    if !stmt { return 0 }
    next,call:=tail.expr.derived.(^ast.Call_Expr)
    if !call || len(next.args)!=2 || !ident(next.args[pos],decl.params[pos].name) { return 0 }
    delta,binary:=ast.unparen_expr(next.args[1-pos]).derived.(^ast.Binary_Expr)
    if !binary || delta.op.text!="-" || !ident(delta.left,counter.name) || !literal(delta.right,1) { return 0 }
    calls:=b.index.entry_calls[entry]
    for step in calls {
        targets:=b.index.call_targets[step]
        if len(targets)==1 && targets[0]==entry && b.index.call_sites[step].source==location(next) { return step }
    }
    return 0
}
