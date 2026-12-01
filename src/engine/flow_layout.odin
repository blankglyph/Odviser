package engine

// Shared by source projection and the editor's explicit Arrange command.
// These dimensions match the flow cards drawn by the canvas.
NODE_WIDTH_SCALE :: f32(2.0/3.0)
FLOW_NODE_WIDTH :: f32(260)*NODE_WIDTH_SCALE
OPERATOR_NODE_WIDTH :: f32(320)*NODE_WIDTH_SCALE
SOURCE_NODE_WIDTH :: f32(240)
RELATION_NODE_WIDTH :: f32(280)*NODE_WIDTH_SCALE

flow_node_width :: proc(g:^Graph,node:^Node) -> f32 {
    if node.kind==.TypeDefinition || node.kind==.ImportDefinition { return max(SOURCE_NODE_WIDTH,node.size[0]) }
    if node.kind==.Frame { return max(FLOW_NODE_WIDTH,node.size[0]*NODE_WIDTH_SCALE) }
    if g!=nil && g.read_only { return SOURCE_NODE_WIDTH }
    if is_operator_node(node) { return OPERATOR_NODE_WIDTH }
    return FLOW_NODE_WIDTH
}

flow_layout_width :: proc(g:^Graph) -> f32 {
    if g!=nil && g.read_only { return SOURCE_NODE_WIDTH }; return OPERATOR_NODE_WIDTH
}

flow_node_socket_offset :: proc(node:^Node) -> f32 {
    if text_literal_node(node) { return 84 }
    #partial switch node.kind {
    case .Operator,.Add,.Subtract,.Multiply,.Divide,.Compare: return 100
    case .Variable,.Assign: return 84
    case .Read,.Declare: return 112
    }
    return 52
}

flow_layout_node_height :: proc(node:^Node) -> f32 {
    if node.collapsed { return 34 }
    if node.kind==.TypeDefinition || node.kind==.ImportDefinition { return max(150,node.size[1]) }
    if node.kind==.Source { return 150 }
    return flow_node_socket_offset(node)+f32(max(len(node.inputs),len(node.outputs))*24)+28
}

flow_layout_reserved_height :: proc(node:^Node) -> f32 {
    if len(node.branch_arms)>0 { return flow_node_socket_offset(node)+f32(max(len(node.inputs),len(node.outputs))*24)+28 }
    return flow_layout_node_height(node)
}

flow_layout_card_height :: proc(g:^Graph,node:^Node) -> f32 {
    if len(node.branch_arms)>0 { return flow_layout_reserved_height(node) }
    return flow_display_node_height(g,node)
}

// Folded assignments retain their real control/data edges. The layout treats
// their call card as the visible endpoint without changing those edges.
flow_layout_node_id :: proc(g:^Graph,id:Id) -> Id {
    node:=node_by_id(g,id); if node==nil || hidden_scope_entry(g,node) { return 0 }
    if owner:=folded_store_owner(g,id); owner!=0 { return owner }; return id
}

Flow_Layout_Edge :: struct { from,to:int, feedback:bool }
Flow_Layout_Column :: struct { x,bottom:f32 }
Flow_Layout_Helper_Consumer :: struct { target:^Node, next:int }
Flow_Layout_Helper_Card :: struct { node:^Node, width,height:f32, helper:int }

flow_layout_before :: proc(a,b:^Node) -> bool {
    if a.source.file!=b.source.file { return a.source.file<b.source.file }
    if a.source.offset!=b.source.offset { return a.source.offset<b.source.offset }
    return a.id<b.id
}

flow_layout_execution_node :: proc(node:^Node) -> bool {
    if node.kind==.Entry { return true }
    for socket in node.inputs { if socket.kind==.Execution { return true } }
    for socket in node.outputs { if socket.kind==.Execution { return true } }
    return false
}

// Branch arms share the parent canvas while retaining their lexical scopes.
// Source loop bodies share this layout. Collapsing their owner hides the body.
flow_scope_visible :: proc(g:^Graph,scope,view_scope:Id,include_collapsed:=false) -> bool {
    scope:=scope
    for _ in 0..<len(g.scopes)+1 {
        if scope==view_scope { return true }
        current:=scope_by_id(g,scope); if current==nil || current.parent==0 { return false }
        owner:=node_by_id(g,current.owner)
        if branch_arm_for_scope(owner,scope)<0 || owner.collapsed && !include_collapsed { return false }
        scope=current.parent
    }
    return false
}

flow_scope_bounds :: proc(g:^Graph,scope:Id,exact:=false) -> (lo,hi:Vec2,found:bool) {
    lo={1e9,1e9}; hi={-1e9,-1e9}
    for &node in g.nodes {
        if node.kind==.Frame || (exact ? node.scope!=scope : !flow_scope_visible(g,node.scope,scope,true)) || !flow_node_visible(g,&node) { continue }
        lo[0]=min(lo[0],node.position[0]); lo[1]=min(lo[1],node.position[1])
        hi[0]=max(hi[0],node.position[0]+flow_node_width(g,&node)); hi[1]=max(hi[1],node.position[1]+flow_layout_card_height(g,&node)); found=true
    }
    return
}

flow_scope_translate :: proc(g:^Graph,scope:Id,offset:Vec2,exact:=false) {
    for &node in g.nodes {
        if exact ? node.scope==scope : flow_scope_visible(g,node.scope,scope,true) { node.position+=offset }
    }
}

layout_scope_left_to_right :: proc(g:^Graph,scope:Id,node_width:f32=SOURCE_NODE_WIDTH,depth:=0) {
    if g==nil || depth>len(g.scopes) { return }
    layout_scope_nodes_left_to_right(g,scope,node_width)
    selectors:[dynamic]Id; selectors.allocator=context.temp_allocator; defer delete(selectors)
    for &node in g.nodes { if node.scope==scope && len(node.branch_arms)>0 { append(&selectors,node.id) } }
    for i in 1..<len(selectors) {
        item:=selectors[i]; j:=i
        for j>0 {
            left,right:=node_by_id(g,item),node_by_id(g,selectors[j-1])
            before:=left.position[0]<right.position[0] || left.position[0]==right.position[0] && (left.position[1]<right.position[1] || left.position[1]==right.position[1] && flow_layout_before(left,right))
            if !before { break }; selectors[j]=selectors[j-1]; j-=1
        }
        selectors[j]=item
    }
    // Reserve condition-input widths before placing any forest: selectors in
    // the same stage must move together without stranding an earlier tree.
    for id in selectors {
        selector:=node_by_id(g,id); if selector==nil { continue }
        condition_width:=f32(0)
        for arm in selector.branch_arms { if arm.condition_scope!=0 {
            layout_scope_nodes_left_to_right(g,arm.condition_scope,node_width)
            lo,hi,found:=flow_scope_bounds(g,arm.condition_scope,true)
            if found { condition_width=max(condition_width,hi[0]-lo[0]) }
        } }
        if condition_width>0 {
            entry:=node_by_id(g,scope_by_id(g,scope).entry)
            minimum:=f32(0); if flow_node_visible(g,entry) { minimum=entry.position[0]+flow_node_width(g,entry)+80 }
            extra:=max(f32(0),minimum+condition_width+80-selector.position[0])
            old_x:=selector.position[0]
            for &node in g.nodes { if node.scope==scope && node.position[0]>=old_x { node.position[0]+=extra } }
        }
    }
    columns:[dynamic]Flow_Layout_Column; columns.allocator=context.temp_allocator; defer delete(columns)
    next_condition_y:=f32(0)
    for id in selectors {
        selector:=node_by_id(g,id); if selector==nil { continue }
        for column in columns { if column.x==selector.position[0] { selector.position[1]=max(selector.position[1],column.bottom) } }
        x:=selector.position[0]+flow_node_width(g,selector)+80
        // Arms begin at their first statement and reconverge at the shared
        // continuation to the right of the complete conditional forest.
        y:=selector.position[1]+flow_layout_card_height(g,selector)+72; right:=x
        _,parent_bottom,_:=flow_scope_bounds(g,scope,true); condition_y:=max(parent_bottom[1]+72,next_condition_y); has_condition_tree:=false
        for arm in selector.branch_arms {
            if arm.condition_scope!=0 {
                // Later conditions are lazy input trees. Keep them to the left
                // of the selector, separate from the matched execution arms.
                lo,hi,found:=flow_scope_bounds(g,arm.condition_scope,true)
                if found {
                    has_condition_tree=true
                    target:=Vec2{selector.position[0]-80-(hi[0]-lo[0]),condition_y}
                    flow_scope_translate(g,arm.condition_scope,target-lo,true)
                    condition_y+=hi[1]-lo[1]+72
                }
            }
            if arm.scope==0 { continue }
            layout_scope_left_to_right(g,arm.scope,node_width,depth+1)
            lo,hi,found:=flow_scope_bounds(g,arm.scope)
            if !found { continue }
            // Put a case's leading value helpers below the switch so its
            // execution wire can reach the first statement in the next column.
            arm_x:=x
            if selector.kind==.Switch || selector.kind==.TypeSwitch || inline_loop(selector) {
                first:=node_by_id(g,scope_exec_start(g,arm.scope))
                if first!=nil && first.scope==arm.scope { arm_x-=min(x-selector.position[0],first.position[0]-lo[0]) }
            }
            flow_scope_translate(g,arm.scope,Vec2{arm_x,y}-lo)
            right=max(right,arm_x+hi[0]-lo[0]); y+=hi[1]-lo[1]+72
        }
        // Reserve the entire arm forest before placing the continuation.
        extra:=max(f32(0),right+80-(selector.position[0]+flow_node_width(g,selector)+80))
        for &node in g.nodes { if node.scope==scope && node.position[0]>selector.position[0] { node.position[0]+=extra } }
        bottom:=max(y,selector.position[1]+flow_layout_card_height(g,selector)+72)
        if has_condition_tree { next_condition_y=condition_y; bottom=max(bottom,condition_y) }
        updated:=false
        for &column in columns { if column.x==selector.position[0] { column.bottom=max(column.bottom,bottom); updated=true; break } }
        if !updated { append(&columns,Flow_Layout_Column{x=selector.position[0],bottom=bottom}) }
    }
    // Expanded arm forests can insert space between a later consumer and its
    // local input helpers. Repack those helpers beside the actual consumer.
    helpers:[dynamic]^Node; helpers.allocator=context.temp_allocator; defer delete(helpers)
    for &node in g.nodes { if node.scope==scope && node.kind!=.Frame && !flow_layout_execution_node(&node) && flow_node_visible(g,&node) { append(&helpers,&node) } }
    for i in 1..<len(helpers) {
        item:=helpers[i]; j:=i
        for j>0 && flow_layout_before(helpers[j-1],item) { helpers[j]=helpers[j-1]; j-=1 }
        helpers[j]=item
    }
    // Resolve consumers once. Re-scanning every graph link for every helper
    // on every propagation pass made a large procedure take seconds to open.
    helper_order:=make(map[Id]int,context.temp_allocator); defer delete(helper_order)
    heads:=make([]int,len(helpers),context.temp_allocator); defer delete(heads,context.temp_allocator)
    for node,i in helpers { helper_order[node.id]=i; heads[i]= -1 }
    consumers:[dynamic]Flow_Layout_Helper_Consumer; consumers.allocator=context.temp_allocator; defer delete(consumers)
    targets:=make(map[Id]^Node,context.temp_allocator); defer delete(targets)
    for link in g.links {
        if link.broken { continue }
        index,is_helper:=helper_order[link.from_node]; if !is_helper { continue }
        target,resolved:=targets[link.to_node]
        if !resolved { target=node_by_id(g,flow_layout_node_id(g,link.to_node)); targets[link.to_node]=target }
        if target==nil || target.scope!=scope { continue }
        append(&consumers,Flow_Layout_Helper_Consumer{target=target,next=heads[index]}); heads[index]=len(consumers)-1
    }
    for _ in 0..<len(helpers) {
        changed:=false
        for node,i in helpers {
            latest:=f32(1e9); consumed:=false
            for edge:=heads[i];edge>=0;edge=consumers[edge].next {
                latest=min(latest,consumers[edge].target.position[0]-node_width-80); consumed=true
            }
            if consumed && latest>node.position[0] { node.position[0]=latest; changed=true }
        }
        if !changed { break }
    }
    // Pack helper rows below all overlapping execution/arm cards, using stable
    // source order rather than dynamic-array order. Visibility and card sizes
    // remain constant during layout; calculate them once for this scope.
    cards:[dynamic]Flow_Layout_Helper_Card; cards.allocator=context.temp_allocator; defer delete(cards)
    if len(helpers)>0 {
        for &node in g.nodes {
            if node.kind==.Frame || !flow_scope_visible(g,node.scope,scope,true) || !flow_node_visible(g,&node) { continue }
            order,is_helper:=helper_order[node.id]; if !is_helper { order= -1 }
            append(&cards,Flow_Layout_Helper_Card{node=&node,width=flow_node_width(g,&node),height=flow_layout_card_height(g,&node),helper=order})
        }
    }
    for i:=len(helpers)-1;i>=0;i-=1 {
        node:=helpers[i]; bottom:=f32(0); width:=flow_node_width(g,node)
        for card in cards {
            other:=card.node
            if other==node || card.helper>=0 && card.helper<i { continue }
            if other.position[0]<node.position[0]+width && node.position[0]<other.position[0]+card.width { bottom=max(bottom,other.position[1]+card.height+36) }
        }
        node.position[1]=bottom
    }
}

layout_graph_left_to_right :: proc(g:^Graph,node_width:f32=SOURCE_NODE_WIDTH) {
    if g==nil { return }
    // Inline bodies are arranged recursively by their owner. Each other view
    // has a separate layout pass.
    for i:=len(g.scopes)-1;i>=0;i-=1 {
        scope:=&g.scopes[i]; owner:=node_by_id(g,scope.owner)
        if branch_arm_for_scope(owner,scope.id)>=0 { continue }
        layout_scope_left_to_right(g,scope.id,node_width)
    }
    // Hidden storage and lexical sentinels also receive stable coordinates so
    // source refresh/layout persistence never depends on an old arrangement.
    for &node in g.nodes { if owner:=folded_store_owner(g,node.id); owner!=0 { node.position=node_by_id(g,owner).position } }
    for &node in g.nodes { if hidden_scope_entry(g,&node) {
        first:=node_by_id(g,scope_exec_start(g,node.scope)); scope:=scope_by_id(g,node.scope)
        if first!=nil && first.scope==node.scope { node.position=first.position }
        else if scope!=nil { if owner:=node_by_id(g,scope.owner); owner!=nil { node.position=owner.position } }
    } }
}

layout_scope_nodes_left_to_right :: proc(g:^Graph,scope:Id,node_width:f32=SOURCE_NODE_WIDTH) {
    if g==nil { return }
    allocator:=context.temp_allocator
    nodes:[dynamic]int; nodes.allocator=allocator; defer delete(nodes)
    for &node,i in g.nodes { if node.scope==scope && node.kind!=.Frame && flow_node_visible(g,&node) { append(&nodes,i) } }
    if len(nodes)==0 { return }
    // Source/identity order makes arrangements independent of array or link order.
    for i in 1..<len(nodes) {
        item:=nodes[i]; j:=i
        for j>0 && flow_layout_before(&g.nodes[item],&g.nodes[nodes[j-1]]) { nodes[j]=nodes[j-1]; j-=1 }
        nodes[j]=item
    }
    indices:=make(map[Id]int,allocator); defer delete(indices)
    // Links may come from any of the procedure's conditional scopes. Resolve
    // only this scope's endpoints once, including its folded assignment rows.
    for index,i in nodes {
        node:=&g.nodes[index]; indices[node.id]=i
        if node.kind==.Call {
            stores:=folded_call_stores(g,node)
            for store in stores { indices[store]=i }
            delete(stores)
        }
    }
    count:=len(nodes)
    ranks:=make([]int,count,allocator); defer delete(ranks,allocator)
    indegree:=make([]int,count,allocator); defer delete(indegree,allocator)
    done:=make([]bool,count,allocator); defer delete(done,allocator)
    execution:=make([]bool,count,allocator); defer delete(execution,allocator)
    for index,i in nodes {
        node:=&g.nodes[index]; execution[i]=flow_layout_execution_node(node)
        if node.kind!=.Entry && !hidden_scope_entry(g,node_by_id(g,scope_by_id(g,scope).entry)) { ranks[i]=1 }
    }
    edges:[dynamic]Flow_Layout_Edge; edges.allocator=allocator; defer delete(edges)
    for link in g.links {
        if link.broken || link.loop_back { continue }
        from,has_from:=indices[link.from_node]; to,has_to:=indices[link.to_node]
        if !has_from || !has_to || from==to || g.nodes[nodes[to]].kind==.Entry { continue }
        append(&edges,Flow_Layout_Edge{from=from,to=to}); indegree[to]+=1
    }
    // A structured branch's shared continuation remains a layout dependency
    // even though its only visible routes originate at the arm tails.
    for index,from in nodes { node:=&g.nodes[index]; if len(node.branch_arms)==0 { continue }
        to,exists:=indices[node.join_node]; if !exists || from==to { continue }
        append(&edges,Flow_Layout_Edge{from=from,to=to}); indegree[to]+=1
    }
    // Reads stay to the right of their defining declaration/call card.
    for index,to in nodes {
        node:=&g.nodes[index]; dependency:Id
        if node.kind==.Read {
            if binding:=node_by_id(g,node.callee_id); binding!=nil && (binding.kind==.Variable || binding.kind==.Declare) { dependency=binding.id }
        }
        from,exists:=indices[dependency]; if !exists || from==to { continue }
        duplicate:=false; for edge in edges { if edge.from==from && edge.to==to { duplicate=true; break } }
        if !duplicate { append(&edges,Flow_Layout_Edge{from=from,to=to}); indegree[to]+=1 }
    }
    order:[dynamic]int; order.allocator=allocator; defer delete(order)
    for len(order)<count {
        chosen:= -1
        for i in 0..<count { if !done[i] && indegree[i]==0 { chosen=i; break } }
        if chosen<0 {
            // Invalid/cyclic authored graphs must still be arrangeable. Treat
            // only the incoming cycle edges as feedback, without changing links.
            for i in 0..<count { if !done[i] { chosen=i; break } }
            for &edge in edges { if edge.to==chosen && !done[edge.from] { edge.feedback=true } }
            indegree[chosen]=0
        }
        done[chosen]=true; append(&order,chosen)
        for edge in edges { if !edge.feedback && edge.from==chosen {
            ranks[edge.to]=max(ranks[edge.to],ranks[chosen]+1); indegree[edge.to]-=1
        } }
    }
    // Every exit is on the right, including disconnected/early-return paths.
    right:=0
    for index,i in nodes { if g.nodes[index].kind!=.Return { right=max(right,ranks[i]) } }
    for index,i in nodes { if g.nodes[index].kind==.Return { ranks[i]=max(ranks[i],right+1) } }
    // Local reads and literals sit near their first consumer, rather than
    // collecting in one very tall input column at the start of a long procedure.
    for i:=len(order)-1;i>=0;i-=1 {
        index:=order[i]
        if execution[index] { continue }
        latest:=count+1; consumed:=false
        for edge in edges { if !edge.feedback && edge.from==index {
            latest=min(latest,ranks[edge.to]-1); consumed=true
        } }
        if consumed { ranks[index]=max(ranks[index],latest) }
    }
    rows:=make(map[int]f32,allocator); defer delete(rows)
    pitch:=node_width+80
    // Execution nodes form a horizontal spine. Expression helpers use the
    // remaining space in each column; tall cards reserve their actual height.
    for pass in 0..<2 {
        if pass==1 {
            // Keep expression cards out of the execution lane even in a
            // column with no statement. Direct then/exec wires stay visible
            // instead of passing behind a value-only Store or expression.
            spine_bottom:=f32(0); for _,bottom in rows { spine_bottom=max(spine_bottom,bottom) }
            for index,i in nodes { if !execution[i] { column:=ranks[i]; rows[column]=max(rows[column],spine_bottom) } }
        }
        for index,i in nodes {
            if execution[i]!=(pass==0) { continue }
            node:=&g.nodes[index]; column:=ranks[i]
            node.position={f32(column)*pitch,rows[column]}
            rows[column]+=flow_layout_card_height(g,node)+36
        }
    }
}
