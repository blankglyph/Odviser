package engine

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:slice"
import "core:strings"
import "core:sync"
import ast "core:odin/ast"

// A project review indexes source sites. Receiver fields identify a field of
// a qualified type; two calls need not operate on the same runtime instance.
Cleanup_Defer_Run :: struct { registration,execution:int }
Cleanup_Site :: struct { entry:int, source:Source_Location, text,label:string, order,path:int, deferred:bool, guard:Cleanup_Predicate, defer_run:Cleanup_Defer_Run, binding:int }
// A view can keep its backing identity while losing its base address.
Cleanup_Displacement :: enum u8 { Base, Interior, Unknown }
cleanup_displace :: proc(base:Cleanup_Displacement,offset:Loop_Integer)->Cleanup_Displacement {
    if !offset.known || offset.value<0 { return .Unknown }
    if offset.value==0 { return base }
    return .Interior
}
cleanup_address_guard :: proc(idx:^Cleanup_Index,offset:Cleanup_Displacement,guard:Cleanup_Predicate)->Cleanup_Predicate {
    if guard==GUARD_FALSE || offset==.Interior { return GUARD_FALSE }
    if offset==.Unknown { return cleanup_and(&idx.conditions,guard,GUARD_UNKNOWN) }
    return guard
}

// empty marks a zero container whose first append or insert allocates.
// is_map: the value is a map, so ranging over it yields keys and values.
Cleanup_Value :: struct {
    displacement:Cleanup_Displacement,
    ownership_address:^Cleanup_Field,
    id:int, members:string, shared,allocator,empty,is_map,pointer:bool,
    dynamic_array:bool,
    growth_allocator:int, // installed by make even when backing capacity is zero
    descriptor_slot:int, // for ^[dynamic]T: binding holding the current array value
    backing:int, // storage borrowed by a slice, raw pointer or element address
    channel_element:string,
    key_type,element_type:string, type_scope:^Catalog_Entry,
    container_address:^Container_Address,
    element_address:^Cleanup_Value, // pointer into a map returned by an insertion
    thread_handle:bool,
    alias_targets:[]Borrow_Target,
    alias_field:^Cleanup_Field,
    alias_slot:int, // a pointer to a known local binding or heap cell
    static_storage:int,
    address_integer,soa,soa_element:bool,
    extent:Loop_Integer, // known contiguous elements from the borrowed address
    columns:[]Borrow_Column,
    backing_borrow:int, // source observation for a pointer or slice into movable storage
    key_source,container_slot:int, // key equality provenance and borrowed descriptor binding
    stack_slot:int, // declaring binding of an explicitly borrowed local address
    inactive_source:int, // inactive declaration that supplied this value (index + 1)
    signature:^ast.Proc_Type,
    predicate:Cleanup_Predicate,
    integer,fixed_length:Loop_Integer,
    fixed_elements:[]int, // known element storage of a small fixed array of records
    integer_choice:Loop_Integer_Choice,
    narrow_integer:bool, // target-width arithmetic is outside the native int constant domain
    range_visit:int, // provenance of a value extracted by range or its field
    binding:int, // source assignment that produced this local value
}
Cleanup_Binding :: struct { value:Cleanup_Value, site:Cleanup_Site, owner:int, persistent:bool }
Cleanup_Saved_Binding :: struct { value:int, site:Cleanup_Site }
// A scoped reset (temp guard or arena_temp_end) retires only the
// allocations made after its begin site at order `since`.
Cleanup_Reset_Call :: struct { call,arena:int, guard:Cleanup_Predicate }
Cleanup_Reset :: struct {
    site:Cleanup_Site, arena:int, bindings:map[int]Cleanup_Saved_Binding,
    requested:int, // allocator handle used for a projected wrapper reset
    shared,allocator_cleanup,scoped,default_temp_only:bool, since:int,
    destroys:bool,
    callers:[dynamic]Cleanup_Reset_Call,
    implicit_guard,conditional_guard:bool, // deferred-out reset executes at unwind of its registration scope
}
Cleanup_Temp :: struct { arena, order:int, label:string, default_temp_only:bool }
// One field access x.f on a value of a project record type: node reads from
// (or writes into) field f of every object x may refer to.
Cleanup_Selector_Site :: struct { source:Source_Location, entry:int, write:bool }
Cleanup_Field :: struct { base,node,entry:int, record,name:string, write,replace:bool }
// A call whose target is a procedure value, resolved once the values that
// reach callee are known. Call: f(args) through a variable, field or
// parameter. Thread: a thread spawn passing args to the worker, which starts
// in a new context. Callback: a library contract supplies the indicated
// callback arguments. Delivery can happen after registration returns.
Cleanup_Indirect_Mode :: enum { Call, Thread, Callback }
Cleanup_Indirect :: struct {
    mode:Cleanup_Indirect_Mode, inline_callback:bool,
    arg_stack:[dynamic]int, // lexical storage borrowed by each async argument
    arg_backing:[dynamic]int, // allocation containing an interior payload pointer
    watch:bool, joinable:Cleanup_Predicate, copies:[dynamic]Cleanup_Site,
    members:[dynamic]Memory_Async_Member, members_limited:bool,
    call,callee:int,
    using context_values:Cleanup_Context,
    thread_temp:int, // default backing on the executing thread, even under an override
    args:[dynamic]int,        // argument values by position
    arg_bindings:[dynamic]int,
    results:[dynamic]int,     // values receiving results 1..n (a, b := f())
    argument_reads:[dynamic]int, // observations of the arguments at this call
    arg_names:[dynamic]string, signature:^ast.Proc_Type `memory_cache:"transient"`, possible_external:bool,
    predicates:[dynamic]Cleanup_Predicate,
    reason:Memory_Call_Reason, // why invocation or effects remain open
    external_targets,supplied_targets:[dynamic]int, // declaration indices, never synchronous project edges
}
Cleanup_Defer :: struct {
    stmt:^ast.Stmt, guard:Cleanup_Predicate, registration:int,
    names:map[string]int, // lexical bindings referenced by this deferred statement
    // A deferred_out temp end captures the mark and allocator at registration.
    mark:Cleanup_Site, arena:int, conditional_guard:bool,
}
Cleanup_Unwind :: struct {
    parent:^Cleanup_Unwind, reader:^Cleanup_Reader,
    extent:^ast.Stmt, scope_id:int,
    actions:[dynamic]Cleanup_Defer,
    exits:[dynamic]Cleanup_Block_Exit,
}
Cleanup_Block_Exit :: struct { target,count:int, state:Cleanup_Reader }
Cleanup_Control :: struct {
    parent:^Cleanup_Control, path:int, label:string, loop,is_switch:bool,
    breaks,continues:^Cleanup_Reader,
}
// owns_allocator: a dynamic array or map frees with the allocator it records.
Cleanup_Allocation :: struct { site:Cleanup_Site, arena, value:int, owns_allocator:bool, grows_existing:bool }
Cleanup_Return_Source :: struct { value:int, selected,created:Cleanup_Predicate }
Cleanup_Allocator_Parameter :: struct { site:Cleanup_Site, default_value:string }
// A free or delete, or a call to a project procedure that releases the
// argument (through is that procedure's entry index plus one). allocator is
// the allocator value the release uses.
Cleanup_Release :: struct {
    site:Cleanup_Site, value,slot,allocator,through:int,
    guard:Cleanup_Predicate,
    // Value to trace for allocation fates. Synchronous arguments are traced
    // at their specialized call sites. Async inputs remain in the callee.
    evidence:int,
    argument:int, // actual operand position at this source call, -1 for an implicit argument
    displacement:Cleanup_Displacement, // keep the attempted address separate from effective release coverage
    descriptor_argument:bool, // the callee releases backing reached through a descriptor pointer
}
Cleanup_Access_Kind :: enum { Value, Descriptor, Backing }
Cleanup_Backing_Choice :: struct { value:[2]int, guard:[2]Cleanup_Predicate }
Cleanup_Access :: struct { site:Cleanup_Site, value,slot:int, unknown:bool, contents:int, kind:Cleanup_Access_Kind }
Cleanup_Receiver_Edge :: struct { base,object:int, other:bool }
Cleanup_Path :: struct { parent, fork, arm:int, iteration:int, test:Cleanup_Predicate }
// Contains puts a value inside a container (append, insert, m[k] = v);
// Extract reads an element back out (indexing, ranging, pop).
Cleanup_Edge_Kind :: enum u8 { Flow, Contains, Extract, Record_Member, Contains_Key, Extract_Key, Backing, Contents }
Cleanup_Edge :: struct { to, call, path:int, kind:Cleanup_Edge_Kind, evidence:int } // positive call enters a callee; negative returns from it
Cleanup_Index :: struct {
    row_build:^Memory_Row_Build `memory_cache:"transient"`,
    increment:^Memory_Increment `memory_cache:"transient"`,
    allocator_frames:map[int]Cleanup_Context, // incoming handles by procedure
    context_events:[dynamic]Allocator_Context_Event,
    invalidation_snapshots:map[[2]int][]Invalidation_Binding,
    reference_accesses:[dynamic]Invalidation_Access,
    independent_clones:[dynamic]Invalidation_Clone,
    handoffs:[dynamic]Handoff_Route,
    stop:^bool `memory_cache:"transient"`, // optional cancellation flag for an unpublished background build
    type_memory:Memory_Type_Index,
    async_events:[dynamic]Memory_Async_Event,
    async_non_nil:map[int][dynamic]Memory_Async_Test,
    async_stack_args:map[[2]int]int,
    async_stack:map[int]Memory_Stack_Address,
    scope_ends:map[int][dynamic]Cleanup_Site,
    async_handles:map[int]Cleanup_Predicate,
    target_selection:map[[2]int]Cleanup_Predicate, // (indirect call, target entry) in the dispatcher
    callable_guards:map[[2]int]Cleanup_Predicate, // indirect invocation and callee value -> caller selection
    ownership:[dynamic]Memory_Ownership,
    ownership_by_entry,ownership_by_slot:map[int][dynamic]int,
    ownership_witness:map[int]int, // filtered value -> one-based ownership row
    ownership_targets:map[int]int, // release index -> value filtered by the record flag
    evidence:[dynamic]Memory_Evidence_Step,
    local_bindings:[dynamic][2]int, // {value, assignment evidence}
    opaque_sites:map[int]Cleanup_Site, // read index -> enclosing call
    opaque_reasons:map[int]string, // same read ID, after resolving procedure aliases
    boolean_args:map[[2]int]Cleanup_Predicate,
    resets:[dynamic]Cleanup_Reset,
    retirements:map[int][dynamic]Cleanup_Reset, // local ends and full resets through synchronous calls
    allocations:[dynamic]Cleanup_Allocation,
    stores,reads:[dynamic]Cleanup_Access,
    pointer_transfers:map[int]bool, // argument observation that only copies a pointer into a known callee
    dereferences:[dynamic]Cleanup_Access, // evaluated pointee reads and writes, excluding pointer copies
    order_transfers:map[[2]int]int, // return expression copying a record member
    order_field_inputs:map[int]int, // implicit parameter -> object whose field it carries
    order_exit_guards:map[[2]int]Cleanup_Predicate, // first exit along this field edge
    other_exit_guards:map[[2]int][dynamic]Cleanup_Predicate,
    order_guards:map[[2]int]Cleanup_Predicate, // feasible predecessor of a merged field version
    receiver_edges:map[[2]int]Cleanup_Receiver_Edge,
    releases:[dynamic]Cleanup_Release,
    countdown_steps:map[int]int, // proven invocation -> recursive call site for the induction step
    release_sources:map[int][dynamic][2]int, // summary release -> {call instance, supporting release}
    array_deletes:map[Source_Location]bool,
    backing_choices:map[int]Cleanup_Backing_Choice,
    // Branch arms (paths) that end early: -1 for a return, otherwise the
    // loop body path that a break or continue leaves.
    exits:map[int]int,
    release_params:map[int][2]int, // parameter value -> {procedure entry, parameter index}
    conditions:Cleanup_Conditions,
    // Per-allocation field storage. objects maps an allocation of a project
    // record type (new(T), T{}, a declared T, a named result) to its type.
    // fields are the field accesses; field_slot maps each access node to the
    // type-level slot it falls back to; fallback marks accesses whose base
    // may need the type-level slot, including mixed known and open receivers.
    objects:map[int]string,
    fields:[dynamic]Cleanup_Field,
    measure_selectors:bool,
    selector_nodes:map[Cleanup_Selector_Site][dynamic]int, // opt-in source-level receiver measurements
    field_slot:map[int]int,
    binding_slot:map[int]int, // receiver-specific live binding -> inventory slot
    field_origin:map[int]int, // reaching value of an unambiguous field read
    fallback:map[int]bool,
    mixed_receiver:map[int]bool, // known candidate plus an explicitly open receiver alternative
    variable_index:map[int]bool, // runtime subscript of a materialized fixed array
    uncertain_receiver:map[int]bool, // only may reach a particular receiver through this field version
    points_limited:bool, // the object search reached CLEANUP_POINTS_LIMIT
    reset_flow_limited:bool, // candidate allocator resets remain after a bounded search
    indirect:[dynamic]Cleanup_Indirect,
    field_types:map[string]string, // declared project record types, for display and inspection
    proc_objects:map[int]int, // procedure value object -> catalog entry
    paths:[dynamic]Cleanup_Path,
    iterations:[dynamic]Memory_Iteration,
    loops:map[Memory_Loop_Key]Memory_Loop,
    range_values:map[int]int,
    loop_headers:map[int][2]int,
    loop_replacements:[dynamic]Loop_Replacement,
    widened_loops:map[Memory_Loop_Key]bool,
    container_sources:map[int][]Container_Source,
    return_sources:map[int][]Cleanup_Return_Source,
    dependency_allocations:map[Source_Location]Cleanup_Site,
    container_storage:map[int]int,
    container_removals:[dynamic]Cleanup_Access,
    summarized_containers:map[int]bool, // procedures with a widened entry set or membership condition
    backing_borrows:[dynamic]Borrow_Link,
    static_storage:map[int]Cleanup_Site,
    borrow_calls:map[int]Borrow_Call_Result, // local value -> invocation and declared result slot
    borrow_returns:map[int][dynamic]Borrow_Return,
    borrow_args:map[[2]int]Borrow_Input,
    backing_moves:map[int][dynamic]Cleanup_Site,
    map_slot_changes:map[int][dynamic]Memory_Evidence_Step,
    borrow_uses:[dynamic]Borrow_Observation,
    borrow_formals:map[int]bool,
    // Value alternatives share guard and identity matching. Only loop
    // versions are transparent to the overwritten-iteration escape check.
    loop_choices:map[int]Cleanup_Backing_Choice,
    selections:map[int]enum { Statement, Expression },
    iteration_conditions:map[Memory_Loop_Key]Body_When_Choice,

    returning_arms:map[Source_Location]bool, // feasible arms that end in return on every indexed visit
    forward,backward:Cleanup_Graph,
    batch:^Cleanup_Edge_Batch `memory_cache:"transient"`,
    names:map[string]int,
    arena_values:map[int]bool,
    individual_free:map[int]Cleanup_Free_Mode,
    interfaces:map[int]^Allocator_Interface, // identity is the procedure + allocator data, independent of physical backing
    interface_ids:map[[2]int]int,
    allocator_roots:map[int]int,
    allocator_alternatives:map[int][dynamic]int,
    allocator_limited:bool,
    return_limited,handoff_limited,type_limited:bool,
    external_backing_context:int,
    opaque_allocator_candidates:[dynamic]int,
    boundary_warnings:[dynamic]Memory_Warning,
    boundary_domains:map[int]string,
    boundaries:[dynamic]Memory_Boundary,
    boundary_status:map[int]Cleanup_Predicate, // zero status denotes success
    boundary_views:map[int]int, // opaque use of a view can expose its backing
    boundary_success:map[int]Cleanup_Predicate,
    boundary_handoffs:map[int]int, // read index to one-based boundary event
    resize_errors:map[int]Cleanup_Predicate,
    resize_results:map[int]int,
    failed_allocator_requests:map[int][dynamic]Cleanup_Site,
    allocator_resizes:[dynamic]Allocator_Resize,
    allocator_events:[dynamic]Allocator_Event,
    allocator_factories:map[int]string,
    arena_sites:map[int]Cleanup_Site,
    call_sites:map[int]Cleanup_Site,
    call_result_names:map[int]string,
    discarded_results:map[int]int, // result value -> invocation assigning this result to a blank
    additional_results:map[int][dynamic]int,
    call_targets:map[int][dynamic]int, // site -> every resolved procedure
    entry_calls:map[int][dynamic]int,  // synchronous invocations within each procedure
    call_bindings:map[int]map[int]Cleanup_Saved_Binding,
    temps:map[int]Cleanup_Temp,
    ambients,results:map[int]int, // value id -> catalog entry
    allocator_parameters:map[int]Cleanup_Allocator_Parameter,
    storage_parameters:map[[2]int]bool, // entry and parameter position for incoming memory tracks
    record_results:map[int]bool,
    shared:map[int]bool, // named storage (fields, globals, the shared allocators) visible to every procedure
    temp_allocator,heap_allocator:int,
    thread_temps:map[int]Cleanup_Site, // default temp backing per analyzed spawn site
    next:int,
}
// result is results[0]; results has one value per declared result. outs has
// one value per parameter: what the procedure writes through it (p^ = v),
// which returns to the caller's argument at each call.
Cleanup_Context :: struct { ambient,temp:int }
Cleanup_Proc :: struct { params,results,outs:[dynamic]int, defaults:[dynamic]string, using context_values:Cleanup_Context, thread_temp,result:int, has_cleanup:bool }
Cleanup_Descriptor_Call :: struct { before,after:int, outputs:[dynamic]int }
Cleanup_Descriptor_Growth :: struct { before:int, allocation:Cleanup_Allocation }
// All shared body effects needed after a procedure boundary. Generation-local
// syntax, lookup caches and per-reader scratch stay on Cleanup_Builder.
Memory_Body_Effects :: struct {
    allocated_values:map[int]bool,
    channel_sites:map[Source_Location]Handoff_Operation,
    container_states:map[int]Container_State,
    container_inputs:map[int]Memory_Stored_Input,
    literal_writes:map[int][dynamic]int,
    container_queries:[dynamic]Container_Query,
    key_literals:map[string]int,
    local_scopes:map[int]Memory_Stack_Address, address_scopes:map[int]bool, next_scope:int,
    ownership:Ownership_Builder,
    selected_groups:map[Source_Location]string, // original group at calls with a uniquely selected member
    return_offsets:map[int]Cleanup_Displacement, // return evidence -> displacement
    literal_counts:map[[2]int]int, // {direct call, formal position} -> nonnegative integer
    call_offsets:map[[2]int]Cleanup_Displacement, // {call, formal} for shifted operands
    call_operands:map[[3]int]int, // {call, formal value, actual value} -> source argument position
    library_models:map[int]Cleanup_Library,
    boolean_args:map[[2]int]Cleanup_Predicate, // (call, formal) -> predicate in the caller
    type_identities:map[int]string,
    member_slots:map[[2]string]int,
    return_projections:[dynamic]Cleanup_Return_Projection,
    copied_results:map[int]int, // caller-local record copy -> call result node
    field_bindings:map[[2]int]int,
    descriptor_fields:map[int]Cleanup_Field, // receiver and field captured by &array_field
    field_events:map[int][dynamic]Cleanup_Field_Event,
    fresh_results:map[int][dynamic]int, // call -> fresh record objects returned by its callee
    returned_objects:map[int]int, // return annotation -> object selected before defers unwind
    returned_members:map[[2]int]int, // object, field declaration -> value exported at return
    field_write_guards:map[int]Cleanup_Predicate,
    pointer_arguments:map[int]bool, // resolved indirect arguments with pointer formals
    out_writes:map[int]Cleanup_Predicate, // paths that assign through an ordinary pointer parameter
    out_calls:[dynamic][3]int,    // {callee out value, argument value, call}
    descriptor_inputs:map[int]int, // formal pointer -> incoming backing value
    descriptor_args:map[[2]int]int, // {call, descriptor address} -> backing at invocation
    descriptor_calls:map[[2]int]Cleanup_Descriptor_Call,
    descriptor_writes:map[int]Cleanup_Predicate, // callee output -> guard of descriptor writes
    descriptor_unchanged:map[int]int,
    zero_arrays,post_call_arrays:map[int]bool,
    descriptor_growth:[dynamic]Cleanup_Descriptor_Growth,
    default_procs:map[int]int, // formal -> procedure value supplied only when its argument is omitted
    opaque_arguments:[dynamic]Cleanup_Callback_Argument,
    external_values:map[int]int, // procedure object -> dependency or foreign declaration
    proc_values:map[int]int,      // catalog entry -> its procedure value object
    indirect_at:map[Source_Location]int, // call expression -> index in idx.indirect
    callback_inputs:map[int]int, // escaped callable value -> leading callback parameters supplied by contract
    open_callable_writes:[dynamic][3]int, // open invocation, unknown procedure, field or result
    callable_formals:map[int]bool,
    thread_contexts:[dynamic]Cleanup_Thread_Context,
    default_temp_procs:map[int]bool,
    optional_contexts:map[int]bool, // parameter or local slot declared Maybe(runtime.Context)
}
Cleanup_Builder :: struct {
    using effects:Memory_Body_Effects,
    replay_positions:map[[2]int]int, // signature-based positions of named indirect arguments
    map_presence:map[Container_Presence]Cleanup_Predicate,
    key_tests:map[[2]Container_Key]Cleanup_Predicate,
    index:^Cleanup_Index, catalog:^Catalog,
    calls:map[Source_Location]int,
    procs:map[int]Cleanup_Proc, targets:map[string]int,
    declarations:map[string]int, // unique active declaration + 1, or -1 if ambiguous
    forwarded_callees:map[string]Cleanup_Callee, // constant procedure aliases and singleton groups
    library_calls:map[Source_Location]int,
    imports:map[^ast.File]map[string]string,
    packages:map[^ast.File]map[string]string, field_types:map[string]string, types:map[string]bool,
    field_text:map[string]string, // declared type text of every project record field
    field_identities:map[string]string,
    parameter_identities:map[^Catalog_Entry][]string,
    foreign_apis:map[^Catalog_Entry]string,
    record_aliases:map[string]string,
    runtime_allocator_key,string_builder_key:string,
    record_fields:map[string][dynamic]Cleanup_Record_Member,
    record_declarations:map[string]^Catalog_Entry,
    collection_types:map[string]^Catalog_Entry,
    integer_constants:map[string]Loop_Integer,
    owns:map[string]bool,         // record types with a field that can hold memory
    inactive_procs:map[string]int,
    // Slots are unique across branches. Keep one map header per procedure so
    // writes by child readers share the current length and backing storage.
    slot_types:map[int]string,
    local_groups:map[int]Cleanup_Local_Group,
    external_procs:map[string]int,
    callable_fields:map[string][dynamic]string,
    signature_scopes:map[^ast.Proc_Type]^Catalog_Entry,
    signatures:map[string]^ast.Proc_Type, // named procedure types and callable fields
    globals:map[string]int,
    constants:map[string]bool,
    global_records:map[int]Cleanup_Value,
    absent_context:int, // empty optional value, with no allocator fields of its own
    scratch,work:mem.Allocator, // per-body scratch and builder-lifetime metadata
}
Cleanup_Reader :: struct {
    b:^Cleanup_Builder, entry:int, order:^int, path:int, deferred,terminated:bool,
    defer_run:Cleanup_Defer_Run,
    exit:int,        // when terminated: -1 for a return, else the loop body path left
    control:^Cleanup_Control,
    names:map[string]int, values:map[int]Cleanup_Binding, using context_values:Cleanup_Context,
    unwind:^Cleanup_Unwind,
    cursor:int, // last field event on this control-flow path
    returning:[]int, // return annotations carried through defer unwinding
    epoch:int, // last change to field state
    field_reads:^map[[2]int][2]int, // (base, declaration) -> (epoch, read node)
    guard:Cleanup_Predicate,
    when_scope:^Body_Projection,
    joining_loop:bool,
    loop_room:int,
}
cleanup_id :: proc(idx:^Cleanup_Index) -> int {
    // Dense tables also need a zero sentinel. Never wrap into another slot.
    if idx.next>=max(int)-1 { panic("Memory graph value space exhausted") }
    idx.next+=1
    return idx.next
}
cleanup_named :: proc(idx:^Cleanup_Index,key:string) -> int {
    if id,ok:=idx.names[key]; ok { return id }
    id:=cleanup_id(idx); idx.names[key]=id
    if field:=idx.type_memory.by_key[key]; field>0 {
        idx.type_memory.by_slot[id]=field; idx.type_memory.fields[field-1].slot=id
    }
    if idx.shared==nil { idx.shared=make(map[int]bool) }
    idx.shared[id]=true; return id
}
// Field versions produce many vertices with just one neighbor. The default
// first append reserves eight edges for each direction of each vertex.
cleanup_append_edge :: proc(graph:^map[$Key][dynamic]Cleanup_Arc,key:Key,edge:Cleanup_Arc) {
    _,list,_,_:=map_entry(graph,key)
    if len(list^)==cap(list^) { reserve(list,max(1,2*cap(list^))) }
    append(list,edge)
}
cleanup_link :: proc(idx:^Cleanup_Index,from,to:int,call:=0,path:=0,kind:=Cleanup_Edge_Kind.Flow,evidence:=0) {
    if from==0 || to==0 || from==to { return }
    if inc:=idx.increment; inc!=nil && inc.recording!=nil {
        memory_leaf_link(inc.recording,from,to,call,path,kind,evidence)
    }
    when MEMORY_GROUPS {
        if inc:=idx.increment; inc!=nil && inc.group_capture!=nil {
            memory_group_link(inc.group_capture,from,{to,call,path,kind,evidence})
        }
    }
    if rows:=idx.row_build; rows!=nil {
        when MEMORY_BENCH {
            rows.out.emitted+=1
            if rows.out.producers[len(rows.out.producers)-1].key.kind==.Linker { rows.out.synthetic+=1 }
        }
        rows.out.links+=1
        rows.out.producers[len(rows.out.producers)-1].links+=1
        if rows.old!=nil {
            edge:=Cleanup_Edge{to,call,path,kind,evidence}
            if b:=idx.batch; b!=nil {
                append(&b.events,{from,edge})
                if len(b.events)==CLEANUP_EDGE_BATCH_SIZE { cleanup_flush_edges(idx) }
            } else { memory_rows_link(idx,from,edge) }
            return
        }
    }
    arc:=cleanup_arc({to,call,path,kind,evidence},idx.forward.allocator)
    if b:=idx.batch; b!=nil {
        append(&b.links,Cleanup_Buffered_Link{from,arc})
        if len(b.links)==CLEANUP_EDGE_BATCH_SIZE { cleanup_flush_edges(idx) }
        return
    }
    cleanup_insert_edge(&idx.forward,from,arc,idx.row_build,0)
    cleanup_insert_edge(&idx.backward,to,cleanup_reverse(arc,from,idx.forward.allocator),idx.row_build,1)
}
cleanup_site :: proc(r:^Cleanup_Reader,n:^ast.Node,label:string) -> Cleanup_Site {
    r.order^+=1
    return {r.entry,location(n),source_slice(r.b.catalog.entries[r.entry].file,n),label,r.order^,r.path,r.deferred,r.guard,r.defer_run,0}
}
cleanup_child :: proc(r:^Cleanup_Reader) -> Cleanup_Reader {
    c:=r^; c.names=make(map[string]int,len(r.names),r.b.scratch); c.values=make(map[int]Cleanup_Binding,len(r.values),r.b.scratch)
    for k,v in r.names { c.names[k]=v }; for k,v in r.values { c.values[k]=v }
    return c
}
cleanup_path :: proc(r:^Cleanup_Reader,fork,arm:int) -> int {
    idx:=r.b.index; append(&idx.paths,Cleanup_Path{parent=r.path,fork=fork,arm=arm,iteration=idx.paths[r.path].iteration}); return len(idx.paths)-1
}
cleanup_visible :: proc(r:^Cleanup_Reader,slot:int,binding:Cleanup_Binding) -> bool {
    _,exists:=r.values[slot]
    _,owner_exists:=r.values[binding.owner]
    // A pointer can escape the block that created its descriptor.
    descriptor_cell:=binding.site.source.file=="" && binding.value.dynamic_array
    return exists || binding.persistent || owner_exists || descriptor_cell
}
cleanup_child_done :: proc(r,c:^Cleanup_Reader) {
    for k,v in c.values { if cleanup_visible(r,k,v) { r.values[k]=v } }
    r.returning=c.returning; r.terminated=c.terminated; r.exit=c.exit; r.cursor=c.cursor; r.epoch=c.epoch; r.guard=loop_widen_guard(r,c.guard)
}
cleanup_symbol :: proc(r:^Cleanup_Reader,name:string) -> string {
    entry:=&r.b.catalog.entries[r.entry]
    return cat(entry.package_path,"::",name)
}
cleanup_type_key :: proc(b:^Cleanup_Builder,entry:^Catalog_Entry,type_name:string) -> string {
    name:=strings.trim_left(type_name,"^ "); path:=entry.package_path
    if dot:=strings.index(name,"."); dot>=0 {
        packages:=b.packages[entry.file]; path=packages[name[:dot]]
        imports:=b.imports[entry.file]
        if imports[name[:dot]]=="base:runtime" && name[dot+1:]=="Context" { return CLEANUP_CONTEXT_TYPE }
        name=name[dot+1:]
    }
    key:=cat(path,"::",name)
    if record,ok:=b.record_aliases[key]; ok { return record }
    return key
}
cleanup_owner_slot :: proc(r:^Cleanup_Reader,x:^ast.Expr) -> int {
    if n,ok:=x.derived.(^ast.Selector_Expr); ok { return cleanup_owner_slot(r,n.expr) }
    if n,ok:=x.derived.(^ast.Index_Expr); ok { return cleanup_owner_slot(r,n.expr) }
    return r.names[name_of(x)]
}
cleanup_lvalue :: proc(r:^Cleanup_Reader,x:^ast.Expr,receiver:^Cleanup_Value=nil) -> (slot:int,value:Cleanup_Value) {
    if x==nil { return }
    #partial switch n in x.derived {
    case ^ast.Paren_Expr: return cleanup_lvalue(r,n.expr)
    case ^ast.Deref_Expr:
        _,value=cleanup_lvalue(r,n.expr)
        if value.descriptor_slot!=0 { return value.descriptor_slot,r.values[value.descriptor_slot].value }
        if value.container_slot!=0 { return value.container_slot,r.values[value.container_slot].value }
        if value.alias_slot!=0 { return value.alias_slot,r.values[value.alias_slot].value }
        if value.element_address!=nil { return 0,value.element_address^ }
        value.pointer=false
    case ^ast.Ident:
        slot=r.names[n.name]
        if slot==0 { slot=r.b.globals[cleanup_symbol(r,n.name)] }
        if slot==0 { return }
        if binding,ok:=r.values[slot]; ok { value=binding.value }
        else if record,ok:=r.b.global_records[slot]; ok { value=record }
        else { value={id=slot,shared=r.names[n.name]==0} }
    case ^ast.Index_Expr:
        _,container:=cleanup_lvalue(r,n.expr)
        index:=loop_operand(r,n.index)
        if len(container.fixed_elements)>0 {
            value=cleanup_element(r,container,source=x,index=index)
            return value.id,value
        }
    case ^ast.Selector_Expr:
        base:Cleanup_Value
        if receiver!=nil { base=receiver^ } else { _,base=cleanup_lvalue(r,n.expr) }
        if base.element_address!=nil { base=base.element_address^ }
        if base.id==0 {
            packages:=r.b.packages[r.b.catalog.entries[r.entry].file]
            pkg:=packages[name_of(n.expr)]
            if pkg!="" {
                slot=r.b.globals[cat(pkg,"::",n.field.name)]
                if slot!=0 {
                    if binding,ok:=r.values[slot]; ok { value=binding.value }
                    else if record,ok:=r.b.global_records[slot]; ok { value=record }
                    else { value={id=slot,shared=true} }
                }
            }
            return
        }
        owner:=base.members
        if owner=="" { owner=fmt.aprintf("#%d",base.id) }
        field:=cat(owner,".",n.field.name)
        slot=cleanup_named(r.b.index,field)
        // The inventory groups stores by declaration. Live bindings and
        // field reads distinguish the receiver of each access.
        typed:=cleanup_typed(base)
        value={id=slot,members=field,shared=base.shared,allocator=r.b.field_identities[field]==CLEANUP_ALLOCATOR_TYPE}
        value.inactive_source=base.inactive_source
        value.range_visit=base.range_visit
        value.signature=r.b.signatures[field]
        value.thread_handle=cleanup_thread_handle_type(r.b,r.b.record_declarations[owner],r.b.field_text[field])
        value.pointer=strings.has_prefix(r.b.field_text[field],"^")
        cleanup_container_type(r,&value,r.b.field_text[field],r.b.record_declarations[owner])
        if field_type:=r.b.field_types[field]; (base.shared || typed) && field_type!="" { value.members=field_type }
        if r.b.owns[owner] {
            key:=[2]int{base.id,slot}
            binding,exists:=r.b.field_bindings[key]
            if !exists {
                binding=cleanup_id(r.b.index); r.b.field_bindings[key]=binding
                r.b.index.binding_slot[binding]=slot
            }
            slot=binding
            value.id=cleanup_field_node(r,base.id,owner,n.field.name,false)
            cleanup_measure_selector(r,n,value.id,false)
            stored:=r.values[slot].value
            if value.thread_handle || value.dynamic_array || value.is_map || stored.backing_borrow!=0 || stored.id in r.b.allocated_values {
                reached:=cleanup_callable_field(r,base,n.field.name,value.id)
                if reached!=0 && reached==stored.id {
                    value.backing_borrow=stored.backing_borrow; value.backing=stored.backing; value.binding=stored.binding
                }
                if value.thread_handle || value.dynamic_array || value.is_map || value.pointer && stored.backing_borrow!=0 { value.id=reached }
            }
            ownership_read(r,base.id,owner,n.field.name,&value,n)
            if base.range_visit!=0 { r.b.index.range_values[value.id]=base.range_visit }
            if value.is_map { value.empty=r.values[slot].value.empty }
            if value.dynamic_array && value.pointer { value.descriptor_slot=r.values[slot].value.descriptor_slot }
        }
        else if binding,ok:=r.values[slot]; ok { value=binding.value }
    }
    cleanup_bind_descriptor(r,&value)
    return
}
Cleanup_Callee :: struct { key,api:string }

// Keep the catalog key for call edges and the API identity for modeled effects.
// Odin makes base:builtin available both implicitly and through a file import.
cleanup_callee :: proc(b:^Cleanup_Builder,scope:^Catalog_Entry,x:^ast.Expr,locals:map[string]$T,package_api:="") -> (callee:Cleanup_Callee) {
    if x==nil { return }
    #partial switch n in ast.unparen_expr(x).derived {
    case ^ast.Proc_Lit: callee.key=catalog_literal_key(scope.file,ast.unparen_expr(x))
    case ^ast.Ident:
        if n.name in locals { return }
        callee.key=cat(scope.package_path,"::",n.name)
        decl:=b.declarations[callee.key]
        if decl==0 { callee.api=n.name }
        else if decl>0 {
            e:=&b.catalog.entries[decl-1]
            if e.kind==.Foreign { callee.api=e.key }
            else if !e.project_source {
                if dot:=strings.last_index_byte(package_api,'.'); dot>=0 { callee.api=cat(package_api[:dot+1],n.name) }
            }
        }
    case ^ast.Selector_Expr:
        alias:=name_of(n.expr)
        if alias=="" || alias in locals { return }
        imports:=b.imports[scope.file]
        path:=imports[alias]
        if path=="" { return }
        packages:=b.packages[scope.file]
        if pkg:=packages[alias]; pkg!="" { callee.key=cat(pkg,"::",n.field.name) }
        decl:=b.declarations[callee.key]
        if path=="base:builtin" { callee.api=n.field.name }
        else if decl==0 || decl>0 && !b.catalog.entries[decl-1].project_source {
            callee.api=cat(path,".",n.field.name)
        } else if decl>0 && b.catalog.entries[decl-1].kind==.Foreign { callee.api=b.catalog.entries[decl-1].key }
    }
    if target,ok:=b.forwarded_callees[callee.key]; ok { return target }
    return
}

// Bind aliases and group members in their declaring file before visiting calls.
// Resolve chains once, independently of file order. A cycle has no target.
cleanup_forwarded_callees :: proc(b:^Cleanup_Builder,choices:map[Source_Location]Body_When_Choice) {
    direct:=make(map[string]Cleanup_Callee,b.scratch)
    no_locals:map[string]int
    for &e,i in b.catalog.entries {
        if !e.project_source || e.value==nil || b.declarations[e.key]!=i+1 || e.conditional && choices[e.source]!=.Yes { continue }
        expr:=ast.unparen_expr(e.value)
        if e.kind==.Overload {
            group,ok:=expr.derived.(^ast.Proc_Group)
            if !ok || len(group.args)!=1 { continue }
            expr=group.args[0]
        } else if e.kind!=.Constant { continue }
        member:=cleanup_callee(b,&e,expr,no_locals)
        if member.key!="" || member.api!="" { direct[e.key]=member }
    }
    path:=make([dynamic]string,b.scratch)
    for key in direct {
        target:=Cleanup_Callee{key=key}
        clear(&path)
        for {
            if cached,ok:=b.forwarded_callees[target.key]; ok { target=cached; break }
            next,ok:=direct[target.key]; if !ok { break }
            append(&path,target.key); b.forwarded_callees[target.key]={}
            target=next
        }
        if b.declarations[target.key]<0 { target={} }
        for alias in path { b.forwarded_callees[alias]=target }
    }
}

cleanup_reader_callee :: proc(r:^Cleanup_Reader,x:^ast.Expr) -> Cleanup_Callee {
    if x!=nil {
        if group,ok:=r.b.local_groups[r.names[name_of(ast.unparen_expr(x))]]; ok { return group.ref }
    }
    return cleanup_callee(r.b,&r.b.catalog.entries[r.entry],x,r.names)
}
cleanup_project_call :: proc(b:^Cleanup_Builder,n:^ast.Call_Expr,callee:Cleanup_Callee) -> (int,bool) {
    target,known:=b.calls[location(n)]
    return target,known && (b.targets[callee.key]==target+1 || callee.key!="" && b.selected_groups[location(n)]==callee.key)
}
cleanup_library_call :: proc(b:^Cleanup_Builder,n:^ast.Call_Expr,callee:Cleanup_Callee) -> (int,bool) {
    target,known:=b.library_calls[location(n)]
    return target,known && (b.catalog.entries[target].key==callee.key || callee.key!="" && b.selected_groups[location(n)]==callee.key)
}
cleanup_dereference :: proc(r:^Cleanup_Reader,x:^ast.Expr,v:Cleanup_Value) {
    if v.id==0 || v.descriptor_slot!=0 || v.backing!=0 { return }
    site:=cleanup_site(r,x,source_slice(r.b.catalog.entries[r.entry].file,x)); site.binding=v.binding
    append(&r.b.index.dereferences,Cleanup_Access{site=site,value=v.id})
}
cleanup_record_read :: proc(r:^Cleanup_Reader,x:^ast.Expr,v:Cleanup_Value,slot:int,unknown:bool,kind:=Cleanup_Access_Kind.Value) {
    if v.id!=0 {
        site:=cleanup_site(r,x,source_slice(r.b.catalog.entries[r.entry].file,x))
        site.binding=v.binding
        contents:=0
        if unknown { contents=r.b.index.boundary_views[v.id] }
        if unknown && r.b.owns[v.members] {
            contents=cleanup_id(r.b.index)
            cleanup_observe_members(r,contents,v.id,v.members)
        }
        access:=kind
        if access==.Value && (v.dynamic_array && !v.pointer || v.backing!=0) && !unknown { access=.Descriptor }
        append(&r.b.index.reads,Cleanup_Access{site,v.id,slot,unknown,contents,access})
    }
}
cleanup_expr :: proc(r:^Cleanup_Reader,x:^ast.Expr,hint:="",read:=true,expected_record:="",expected_container:=Cleanup_Value{},found:^Cleanup_Predicate=nil) -> Cleanup_Value {
    if x==nil { return {} }
    #partial switch n in x.derived {
    case ^ast.Basic_Lit:
        if n.tok.kind==.String {
            if value,ok:=strconv_unquote(n.tok.text); ok {
                id,known:=r.b.key_literals[value]
                if !known { id= -cleanup_id(r.b.index); r.b.key_literals[value]=id }
                storage:=cleanup_id(r.b.index)
                r.b.index.static_storage[storage]=memory_source_site(r,n,"String literal",0)
                return {key_source=id,extent={len(value),true},static_storage=storage}
            }
        }
        return {integer=loop_integer_literal(n)}
    case ^ast.Implicit:
        return cleanup_context_value(r,r.context_values)
    case ^ast.Ident,^ast.Selector_Expr:
        switch name_of(x) {
        case "true": return {predicate=GUARD_TRUE}
        case "false": return {predicate=GUARD_FALSE}
        }
        receiver:Cleanup_Value
        if field,ok:=x.derived.(^ast.Selector_Expr); ok {
            if v,ok:=borrow_soa_field(r,x,field,false); ok { return v }
            switch cleanup_implicit_context_field(x) {
            case "allocator": return {id=r.ambient,allocator=true}
            case "temp_allocator": return {id=r.temp,allocator=true}
            case "":
                receiver=cleanup_expr(r,field.expr)
                if receiver.soa {
                    for column in receiver.columns { if column.name==field.field.name { return borrow_view(r,x,column.view) } }
                    out:=borrow_view(r,x,receiver); out.soa=false; return out
                }
                if receiver.pointer { cleanup_dereference(r,x,receiver) }
                if receiver.pointer { cleanup_backing_access(r,x,receiver) }
            }
        }
        slot,v:=cleanup_lvalue(r,x,&receiver)
        if slot==0 && v.id==0 {
            name:=name_of(x); key:=cleanup_symbol(r,name)
            if field,ok:=x.derived.(^ast.Selector_Expr); ok {
                packages:=r.b.packages[r.b.catalog.entries[r.entry].file]
                if path:=packages[name_of(field.expr)]; path!="" { key=cat(path,"::",field.field.name) }
            }
            binding,local:=body_binding(r.when_scope,name)
            if r.b.constants[key] || name!="" && local && binding.constant {
                switch body_when_choice(r.when_scope,x) {
                case .Yes: return {predicate=GUARD_TRUE}
                case .No: return {predicate=GUARD_FALSE}
                case .Unknown:
                }
            }
            if procedure:=cleanup_proc_value(r,x); procedure.id!=0 { return procedure }
        }
        if read { cleanup_record_read(r,x,v,slot,false) }
        if v.signature!=nil && receiver.id!=0 {
            if field,ok:=x.derived.(^ast.Selector_Expr); ok {
                v.id=cleanup_callable_field(r,receiver,field.field.name,v.id)
            }
        }
        return v
    case ^ast.Paren_Expr: return cleanup_expr(r,n.expr,hint,read,expected_record,expected_container,found)
    case ^ast.Unary_Expr:
        if n.op.text=="&" {
            // Taking an address is not a use of the memory there: &x.name
            // passed to a setter after delete(x.name) overwrites it.
            v:Cleanup_Value
            if field,ok:=ast.unparen_expr(n.expr).derived.(^ast.Selector_Expr); ok {
                if result,selected:=borrow_soa_field(r,n,field,true); selected { return result }
            }
            if index,ok:=n.expr.derived.(^ast.Index_Expr); ok {
                // &list[i] refers to an element inside the container, typed
                // by its element type; writes through it stay in the container.
                operand:=cleanup_expr(r,index.index); position:=operand.integer
                container:=cleanup_expr(r,index.expr,hint,false)
                if container.id==0 { return container }
                if found!=nil && container.is_map { found^=container_presence(r,container,container_key(operand)) }
                v=cleanup_element(r,container,source=n.expr,index=position,lookup=container_key(operand))
                v.pointer=true
                v.extent=borrow_remaining(borrow_extent(r,container),position)
                if container.soa {
                    v.soa_element=true
                    if len(container.columns)>0 {
                        v.columns=make([]Borrow_Column,len(container.columns),r.b.work)
                        for column,i in container.columns { v.columns[i]={column.name,borrow_view(r,n,column.view)} }
                        return v
                    }
                }
                if container.fixed_length.known && container.backing==0 {
                    local:=cleanup_stack_address(r,index.expr); borrow_from(r,n,&v,container,local,local)
                } else { container_borrow(r,n,&v,container) }
                if container.is_map {
                    if slot,_:=cleanup_lvalue(r,index.expr); slot!=0 {
                        v.container_address=new(Container_Address,r.b.work)
                        v.container_address^={slot,container_backing(r.b.index,container.id),operand,index.expr}
                    }
                } else { v.container_address=borrow_array_address(r,index.expr,container,position) }
                into:=cleanup_field_write(r,index.expr)
                if into==0 { into=container.id }
                cleanup_link(r.b.index,v.id,into,kind=.Contains)
                return v
            } else {
                v=cleanup_expr(r,n.expr,hint,false)
                v.stack_slot=cleanup_stack_address(r,n.expr)
                if v.is_map || v.dynamic_array { v.container_slot,_=cleanup_lvalue(r,n.expr) }
            }
            if v.dynamic_array && !v.pointer {
                slot,_:=cleanup_lvalue(r,n.expr)
                if slot!=0 {
                    if field,ok:=ast.unparen_expr(n.expr).derived.(^ast.Selector_Expr); ok {
                        _,base:=cleanup_lvalue(r,field.expr)
                        if r.b.owns[base.members] { r.b.descriptor_fields[slot]={base=base.id,record=base.members,name=field.field.name} }
                    }
                    if _,ok:=r.values[slot]; !ok { r.values[slot]={value=v} }
                    v.id=slot; v.descriptor_slot=slot; v.pointer=true
                    return v
                }
            }
            // A write through this address can invalidate a known scalar.
            if slot:=r.names[name_of(n.expr)]; slot!=0 {
                binding:=r.values[slot]; binding.value.predicate=GUARD_UNKNOWN; binding.value.integer={}; binding.value.integer_choice={}
                r.values[slot]=binding
            }
            v.predicate=GUARD_UNKNOWN; v.integer={}; v.integer_choice={}
            // &x.f names the field, not its contents: an arena field keeps
            // one identity wherever its address is taken.
            if slot,field:=r.b.index.field_slot[v.id]; field && !r.b.owns[v.members] {
                read,ok:=r.b.ownership.values[v.id]
                flag,flagged:=r.b.ownership.flags[v.id]; if flagged { read=flag }
                if ok || flagged {
                    rule:=r.b.ownership.rules[read.rule]
                    address:=new(Cleanup_Field,r.b.work)
                    address^={base=read.base,record=rule.record,name=rule.flag if flagged else rule.field}
                    v.ownership_address=address
                }
                v.id=slot
            }
            if field,ok:=ast.unparen_expr(n.expr).derived.(^ast.Selector_Expr); ok {
                _,base:=cleanup_lvalue(r,field.expr)
                if r.b.owns[base.members] && v.ownership_address==nil {
                    v.alias_slot,_=cleanup_lvalue(r,n.expr)
                    v.alias_field=new(Cleanup_Field,r.b.work)
                    v.alias_field^={base=base.id,record=base.members,name=field.field.name}
                }
            }
            if v.stack_slot!=0 {
                // A field address uses its parent storage lifetime but its own destination.
                local:=v.stack_slot
                if _,simple:=ast.unparen_expr(n.expr).derived.(^ast.Ident); simple { v.alias_slot=local }
                borrow_from(r,n,&v,{},local,local)
            } else if f,field:=ast.unparen_expr(n.expr).derived.(^ast.Selector_Expr); field {
                _,base:=cleanup_lvalue(r,f.expr)
                if base.pointer { borrow_from(r,n,&v,base,borrow_storage(r,base)) }
            }
            v.pointer=true
            return v
        }
        operand:=cleanup_expr(r,n.expr)
        if n.op.text=="!" { return {predicate= -operand.predicate} }
        if n.op.text=="-" { return loop_integer_binary("-",{0,true},operand.integer) }
    case ^ast.Binary_Expr:
        left:=cleanup_expr(r,n.left)
        c:=&r.b.index.conditions
        if n.op.text=="&&" || n.op.text=="||" {
            test:=left.predicate if n.op.text=="&&" else -left.predicate
            right:=cleanup_guarded_expr(r,n.right,test)
            if n.op.text=="&&" { return {predicate=cleanup_and(c,left.predicate,right.predicate)} }
            return {predicate=cleanup_or(c,left.predicate,right.predicate)}
        }
        right:=cleanup_expr(r,n.right)
        if n.op.text=="+" || n.op.text=="-" {
            if left.address_integer && !right.address_integer {
                offset:=right.integer
                if n.op.text=="-" && offset.known { offset.value= -offset.value }
                return borrow_offset(r,n,left,offset)
            }
            if n.op.text=="+" && right.address_integer && !left.address_integer {
                return borrow_offset(r,n,right,left.integer)
            }
        }
        if left.integer.known && right.integer.known { return loop_integer_binary(n.op.text,left.integer,right.integer) }
        switch n.op.text {
        case "==","!=":
            for operand,i in ([2]Cleanup_Value{left,right}) {
                if success,ok:=r.b.index.boundary_status[operand.id]; ok {
                    other:=n.right if i==0 else n.left
                    number:=right.integer if i==0 else left.integer
                    if !number.known { number=r.b.integer_constants[cleanup_reader_callee(r,other).key] }
                    if number.known && number.value==0 { return {predicate=success if n.op.text=="==" else -success} }
                }
            }
            pointer:=0
            if name_of(ast.unparen_expr(n.right))=="nil" { pointer=left.id }
            if name_of(ast.unparen_expr(n.left))=="nil" { pointer=right.id }
            if ok,tracked:=r.b.index.boundary_success[pointer]; tracked { return {predicate=ok if n.op.text=="!=" else -ok} }
            if ok,tracked:=r.b.index.resize_errors[pointer]; tracked { return {predicate=ok if n.op.text=="==" else -ok} }
            if pointer!=0 && (left.thread_handle || right.thread_handle) {
                if nonnil,ok:=r.b.index.async_handles[pointer]; ok {
                    return {predicate=nonnil if n.op.text=="!=" else -nonnil}
                }
                nonnil:=cleanup_decision(c,cleanup_id(r.b.index),GUARD_FALSE,GUARD_TRUE)
                site:=memory_source_site(r,n,source_slice(r.b.catalog.entries[r.entry].file,n),0)
                list:=r.b.index.async_non_nil[r.entry]; append(&list,Memory_Async_Test{pointer,nonnil,site}); r.b.index.async_non_nil[r.entry]=list
                return {predicate=nonnil if n.op.text=="!=" else -nonnil}
            }
            if variable,ok:=r.b.ownership.nonnil[pointer]; ok && r.b.ownership.destructor_param[pointer] {
                nonnil:=cleanup_decision(c,variable,GUARD_FALSE,GUARD_TRUE)
                return {predicate=nonnil if n.op.text=="!=" else -nonnil}
            }
            // Copies of the same allocator value compare equal. A concrete
            // arena ID alone describes the backing, not the allocator procedure.
            if left.allocator && right.allocator && left.id!=0 && left.id==right.id &&
               (!r.b.index.arena_values[left.id] || cleanup_native_temp(r.b.index,left.id)) {
                return {predicate=GUARD_TRUE if n.op.text=="==" else GUARD_FALSE}
            }
            if left.predicate!=0 && right.predicate!=0 {
                same:=cleanup_or(c,cleanup_and(c,left.predicate,right.predicate),cleanup_and(c,-left.predicate,-right.predicate))
                return {predicate=same if n.op.text=="==" else -same}
            }
        }
    case ^ast.Slice_Expr:
        lo:=cleanup_expr(r,n.low).integer; hi:=cleanup_expr(r,n.high).integer
        v:=cleanup_expr(r,n.expr,hint,read)
        size:=borrow_extent(r,v)
        if n.low==nil { lo={0,true} }
        address:=borrow_array_address(r,n.expr,v,lo)
        v.fixed_elements=nil; v.fixed_length={}
        if v.descriptor_slot!=0 { v=r.values[v.descriptor_slot].value }
        if fixed:=cleanup_fixed_borrow(r,n.expr); fixed!=0 && v.backing==0 {
            borrow_from(r,n,&v,{},fixed,fixed)
        } else { v=borrow_view(r,n,v) }
        v.displacement=cleanup_displace(v.displacement,lo)
        v.container_address=address
        if n.high==nil { hi=size }
        v.extent=borrow_remaining(hi,lo)
        if n.low!=nil || n.high!=nil {
            if v.backing!=0 { v=container_slice(r,v,lo,hi) }
            else { v.key_source=cleanup_id(r.b.index) } // a substring can have different contents
        }
        return v
    case ^ast.Deref_Expr:
        v:=cleanup_expr(r,n.expr)
        cleanup_dereference(r,x,v)
        if v.soa_element && len(v.columns)>0 {
            for column in v.columns { cleanup_backing_access(r,x,column.view) }
            return {}
        }
        if v.descriptor_slot!=0 { return r.values[v.descriptor_slot].value }
        if v.container_slot!=0 { return r.values[v.container_slot].value }
        if v.backing!=0 || v.backing_borrow!=0 || v.id in r.b.index.borrow_calls || r.b.index.borrow_formals[v.id] || v.id in r.b.allocated_values { cleanup_backing_access(r,x,v) }
        if v.alias_slot!=0 { return r.values[v.alias_slot].value }
        if cell:=v.container_address; cell!=nil {
            current:=r.values[cell.slot].value
            if cell.slot!=0 && container_backing(r.b.index,current.id)==cell.storage {
                return cleanup_element(r,current,source=n,index=cell.key.integer,lookup=container_key(cell.key))
            }
        }
        if v.element_address!=nil { return v.element_address^ }
        if !r.b.owns[v.members] && v.element_type=="" { return {} }
        v.pointer=false; return v
    case ^ast.Call_Expr:
        if directive,ok:=n.expr.derived.(^ast.Basic_Directive); ok && directive.name=="config" {
            switch body_when_choice(r.when_scope,x) {
            case .Yes: return {predicate=GUARD_TRUE}
            case .No: return {predicate=GUARD_FALSE}
            case .Unknown:
            }
        }
        return cleanup_call(r,n,hint)
    case ^ast.Proc_Lit: return cleanup_proc_value(r,x)
    case ^ast.Proc_Group:
        if len(n.args)==1 { return cleanup_expr(r,n.args[0],hint,false) }
        return {}
    case ^ast.Comp_Lit:
        // A literal holds references to its elements. A non-empty dynamic
        // array or map literal allocates with the current context allocator.
        idx:=r.b.index; typ:=source_slice(r.b.catalog.entries[r.entry].file,n.type)
        if wrapper,ok:=allocator_literal(r,n,typ,expected_record,hint); ok { return wrapper }
        container:=expected_container if typ=="" else Cleanup_Value{}
        cleanup_container_type(r,&container,typ)
        growable:=container.is_map || container.dynamic_array; id:=cleanup_id(idx)
        if growable && len(n.elems)>0 {
            append(&idx.allocations,Cleanup_Allocation{cleanup_site(r,x,hint if hint!="" else typ),r.ambient,id,true,false})
        }
        // Elements of an array or map literal are contained; a struct
        // literal's fields stay part of the value, and for a project record
        // type also go to the type's field slots, as a field assignment does.
        container.id=id; container.fixed_elements=nil
        if strings.has_prefix(typ,"[?]") {
            // Inferred literals can use sparse, explicit indices.
            container.fixed_length={len(n.elems),true}
            for elem in n.elems {
                if field,ok:=elem.derived.(^ast.Field_Value); ok {
                    index:=loop_operand(r,field.field)
                    if !index.known { container.fixed_length={}; break }
                    container.fixed_length.value=max(container.fixed_length.value,index.value+1)
                }
            }
        }
        cleanup_fixed_array(r,&container)
        indexed:=growable || cleanup_pointer_array(container)
        kind:=Cleanup_Edge_Kind.Flow
        record:=""
        if !growable {
            key:=expected_record if typ=="" else cleanup_type_key(r.b,&r.b.catalog.entries[r.entry],typ)
            if r.b.owns[key] { record=key; cleanup_record_members(r,id,key) }
        }
        if record!="" { kind=.Record_Member }
        fields:=r.b.record_fields[record]
        if growable { container_new(r,container,{0,true},{len(n.elems),true}) }
        for elem,i in n.elems {
            literal_key:=Cleanup_Value{integer={i,true}}
            value:=elem
            name:=""
            if field,ok:=elem.derived.(^ast.Field_Value); ok {
                value=field.value; name=name_of(field.field)
                if indexed {
                    literal_key=cleanup_expr(r,field.field)
                }
            } else if i<len(fields) { name=fields[i].name }
            key:=""; if record!="" && name!="" { key=cat(record,".",name) }
            child:=r.b.field_types[key]
            if r.b.field_identities[key]==CLEANUP_ALLOCATOR_TYPE { child=CLEANUP_ALLOCATOR_TYPE }
            nested:=Cleanup_Value{}
            if lit,ok:=value.derived.(^ast.Comp_Lit); ok && lit.type==nil {
                if key!="" { cleanup_container_type(r,&nested,r.b.field_text[key],r.b.record_declarations[record]) }
                else { cleanup_container_type(r,&nested,container.element_type,container.type_scope) }
            }
            if len(container.fixed_elements)>0 { child=idx.objects[container.fixed_elements[0]] }
            v:=cleanup_expr(r,value,expected_record=child,expected_container=nested)
            if len(container.fixed_elements)>0 {
                index:=Loop_Integer{i,true}
                if field,ok:=elem.derived.(^ast.Field_Value); ok { index=loop_operand(r,field.field) }
                element:=cleanup_element(r,container,index=index)
                cleanup_record_members(r,element.id,child,v.id,false)
                continue
            }
            if indexed {
                if container.is_map { container,_=container_map_edit(r,elem,x,hint,0,container,literal_key,v,false) }
                else { container=container_array_set(r,elem,x,hint,0,container,literal_key,v) }
                continue
            }
            event:=0
            if key!="" { event=memory_record_evidence(r,elem,.Field_Store,name,v.binding) }
            cleanup_link(idx,v.id,id,kind=kind,evidence=event)
            if key!="" {
                if field:=idx.type_memory.by_key[key]; field>0 {
                    memory_note_field_write(r,0,v,idx.evidence[event-1].site,cleared=name_of(value)=="nil",literal=id,field_id=field)
                }
                if r.b.owns[child] && !strings.has_prefix(r.b.field_text[key],"^") {
                    cleanup_record_members(r,cleanup_field_node(r,id,record,name,false),child,v.id,false)
                } else {
                    cleanup_link(idx,v.id,cleanup_field_node(r,id,record,name,true,true),evidence=event)
                    ownership_write(r,id,record,name,v,idx.evidence[event-1].site)
                }
            }
        }
        if container.dynamic_array { state:=r.b.container_states[container.id]; state.length={len(n.elems),true}; r.b.container_states[container.id]=state }
        container.members=record; container.empty=growable && len(n.elems)==0
        return container
    case ^ast.Or_Else_Expr: return cleanup_merge(r,cleanup_expr(r,n.x,hint,read),cleanup_expr(r,n.y,hint,read))
    case ^ast.Ternary_If_Expr:
        cond:=cleanup_expr(r,n.cond)
        if cond.predicate==GUARD_TRUE { return cleanup_expr(r,n.x,hint,read) }
        if cond.predicate==GUARD_FALSE { return cleanup_expr(r,n.y,hint,read) }
        yes:=cleanup_guarded_expr(r,n.x,cond.predicate,hint,read)
        no:=cleanup_guarded_expr(r,n.y,-cond.predicate,hint,read)
        v:=cleanup_merge(r,yes,no,cond.predicate,n.cond)
        v.predicate=cleanup_choose(&r.b.index.conditions,cond.predicate,yes.predicate,no.predicate)
        return v
    case ^ast.Ternary_When_Expr:
        switch body_when_choice(r.when_scope,n.cond) {
        case .Yes: return cleanup_expr(r,n.x,hint,read)
        case .No: return cleanup_expr(r,n.y,hint,read)
        case .Unknown:
            cond:=cleanup_decision(&r.b.index.conditions,cleanup_id(r.b.index),GUARD_FALSE,GUARD_TRUE)
            yes:=cleanup_guarded_expr(r,n.x,cond,hint,read); no:=cleanup_guarded_expr(r,n.y,-cond,hint,read)
            v:=cleanup_merge(r,yes,no,cond,n.cond); v.predicate=cleanup_choose(&r.b.index.conditions,cond,yes.predicate,no.predicate)
            return v
        }
    case ^ast.Or_Return_Expr:
        value:=cleanup_expr(r,n.expr,hint,read)
        cleanup_optional_exit(r,-1)
        return value
    case ^ast.Or_Branch_Expr:
        value:=cleanup_expr(r,n.expr,hint,read)
        if target:=cleanup_branch_target(r,n.token.text=="or_continue",name_of(n.label)); target!=0 { cleanup_optional_exit(r,target) }
        return value
    case ^ast.Type_Assertion: return cleanup_expr(r,n.expr,hint,read)
    case ^ast.Type_Cast:
        v:=cleanup_expr(r,n.expr,hint,read)
        typ:=source_slice(r.b.catalog.entries[r.entry].file,n.type)
        v=borrow_cast(r,n,typ,v)
        if key:=cleanup_type_key(r.b,&r.b.catalog.entries[r.entry],typ); r.b.types[key] {
            v.members=key; v.pointer=strings.has_prefix(typ,"^")
        }
        return v
    case ^ast.Auto_Cast: return cleanup_expr(r,n.expr,hint,read)
    case ^ast.Index_Expr:
        // Reading list[i] or m[k] extracts an element from the container.
        base:=cleanup_expr(r,n.expr,"",read); index:=cleanup_expr(r,n.index)
        if base.id==0 { return {} }
        cleanup_backing_access(r,x,base)
        for column in base.columns { cleanup_backing_access(r,x,column.view) }
        if !base.is_map && !base.dynamic_array { cleanup_dereference(r,x,base) }
        if found!=nil && base.is_map { found^=container_presence(r,base,container_key(index)) }
        if base.container_address!=nil {
            if cell:=borrow_array_address(r,nil,base,index.integer); cell!=nil {
                return cleanup_element(r,r.values[cell.slot].value,source=x,index=cell.key.integer)
            }
        }
        return cleanup_element(r,base,source=x,index=index.integer,lookup=container_key(index))
    case: cleanup_children(r,x)
    }
    return {}
}
// Either of two values: `x or_else y`, a ternary.
cleanup_merge :: proc(r:^Cleanup_Reader,a,b:Cleanup_Value,test:=GUARD_UNKNOWN,condition:^ast.Expr=nil) -> Cleanup_Value {
    integer:=a.integer if a.integer==b.integer else Loop_Integer{}
    choice:=Loop_Integer_Choice{}
    if condition!=nil && !integer.known && a.integer.known && b.integer.known { choice={a.integer,b.integer,test} }
    if a.id==0 && (condition==nil || b.id==0) { v:=b; v.integer=integer; v.integer_choice=choice; return v }
    if b.id==0 && condition==nil { v:=a; v.integer=integer; v.integer_choice=choice; return v }
    id:=cleanup_id(r.b.index)
    cleanup_link(r.b.index,a.id,id,evidence=memory_guard_evidence(r,a.binding,test,condition))
    cleanup_link(r.b.index,b.id,id,evidence=memory_guard_evidence(r,b.binding,-test,condition))
    if condition!=nil {
        r.b.index.loop_choices[id]={{a.id,b.id},{test,-test}}
        r.b.index.selections[id]=.Expression
    }
    v:=a if a.element_type!="" || b.id==0 else b
    if a.id!=0 && b.id!=0 && a.displacement!=b.displacement { v.displacement=.Unknown }
    if a.container_address!=b.container_address { v.container_address=nil }
    if a.alias_slot!=b.alias_slot { v.alias_slot=0 }

    if a.key_source!=b.key_source { v.key_source=0 }
    if a.static_storage!=b.static_storage { v.static_storage=0 }
    v.integer=integer; v.integer_choice=choice
    if a.ownership_address!=b.ownership_address { v.ownership_address=nil }
    if a.id!=b.id { v.fixed_elements=nil }
    v.id=id; v.binding=0; v.members=a.members if a.members!="" else b.members
    v.allocator=a.allocator || b.allocator; v.pointer=a.pointer || b.pointer
    v.empty=a.empty && b.empty
    container_join(r,id,a,b,{test,-test})
    cleanup_join_backing(r,&v,r,a,r,b,{test,-test})
    borrow_join(r,&v,a,b,{test,-test})
    return v
}

// Record map-ness and the element record type from a container's type text.
cleanup_container_type :: proc(r:^Cleanup_Reader,v:^Cleanup_Value,type_text:string,declaration:^Catalog_Entry=nil) {
    t:=strings.trim_left(strings.trim_space(type_text),"^")
    if t=="" { return }
    if t=="rawptr" || strings.has_prefix(t,"[^]") { v.pointer=true }
    scope:=declaration if declaration!=nil else &r.b.catalog.entries[r.entry]
    // Chan(T) receives T by value. The import identifies the declaration
    // even with a local alias. A runtime sender and its contents may be opaque.
    if open:=strings.index(t,".Chan("); open>0 && strings.has_suffix(t,")") {
        imports:=r.b.imports[scope.file]
        if imports[t[:open]]=="core:sync/chan" {
            args:=t[open+len(".Chan("):len(t)-1]
            if comma:=strings.index_byte(args,','); comma>=0 { args=args[:comma] }
            v.channel_element=strings.trim_space(args); v.type_scope=scope
            return
        }
    }
    if t[0]!='[' && !strings.has_prefix(t,"map[") && !body_scalar_type(t) {
        if named:=r.b.collection_types[cleanup_type_key(r.b,scope,t)]; named!=nil {
            expr:=named.value
            if d,ok:=expr.derived.(^ast.Distinct_Type); ok { expr=d.type }
            t=source_slice(named.file,expr); scope=named
        }
    }
    if strings.has_prefix(t,"#soa") { v.soa=true; t=strings.trim_space(t[len("#soa"):]) }
    element:=""
    key,item,is_map:=body_map_types(t)
    switch {
    case is_map: v.is_map=true; v.key_type=key; element=item
    case strings.has_prefix(t,"[dynamic]"): v.dynamic_array=true; element=t[len("[dynamic]"):]
    case strings.has_prefix(t,"["):
        if close:=strings.index_byte(t,']'); close>=0 {
            element=t[close+1:]
            if close>1 {
                count:=t[1:close]; v.fixed_length=loop_integer_text(count)
                if !v.fixed_length.known && (declaration!=nil || r.names[count]==0) { v.fixed_length=r.b.integer_constants[cleanup_type_key(r.b,scope,count)] }
            }
        }
    }
    if element=="" { return }
    v.type_scope=scope
    v.element_type=strings.trim_space(element)
}
// A value read out of a container, typed by the container's element type.
cleanup_element :: proc(r:^Cleanup_Reader,container:Cleanup_Value,key:=false,source:^ast.Node=nil,index:=Loop_Integer{},lookup:=Container_Key{},all:=false) -> Cleanup_Value {
    container:=container
    if container.descriptor_slot!=0 { container=r.values[container.descriptor_slot].value }
    if index.known && index.value>=0 && index.value<len(container.fixed_elements) {
        object:=container.fixed_elements[index.value]
        return {id=object,members=r.b.index.objects[object]}
    }
    v:=Cleanup_Value{id=cleanup_id(r.b.index)}
    event:=0
    if source!=nil { event=memory_record_evidence(r,source,.Element,"",container.binding) }
    if len(container.fixed_elements)>0 {
        for object in container.fixed_elements { cleanup_link(r.b.index,object,v.id,evidence=event) }
        v.members=r.b.index.objects[container.fixed_elements[0]]
        r.b.index.variable_index[v.id]=len(container.fixed_elements)>1
        return v
    }
    if s,ok:=r.b.container_states[container.id]; ok {
        probe:=Container_Key{index.value,true} if index.known && !container.is_map else lookup
        container_pick(r,v.id,container_sources(r,s,probe,key,all),event)
        // Keep the store and read nodes for witnesses. Compare the actual
        // pointer for local ordering, even when two cells contain it.
        if cleanup_pointer_array(container) {
            sources:=r.b.index.container_sources[v.id]
            if len(sources)==1 && sources[0].guard==GUARD_TRUE {
                if item,ok:=r.b.container_inputs[sources[0].value]; ok { r.b.index.field_origin[v.id]=item.value }
            }
        }
    } else if container.is_map && !all {
        append(&r.b.container_queries,Container_Query{container.id,v.id,event,r.entry,lookup,key})
    } else {
        cleanup_link(r.b.index,container.id,v.id,kind=.Extract_Key if key else .Extract,evidence=event)
    }
    typ:=container.key_type if key else container.element_type
    if typ!="" {
        v.pointer=strings.has_prefix(typ,"^")
        v.allocator=cleanup_type_identity(r.b,container.type_scope,typ)==CLEANUP_ALLOCATOR_TYPE
        if record:=cleanup_type_key(r.b,container.type_scope,typ); r.b.owns[record] { v.members=record }
        cleanup_container_type(r,&v,typ,container.type_scope)
    }
    return v
}

// The first mutation of a known zero container creates its backing allocation.
// Keep its declared type and receiver when replacing the zero descriptor.
cleanup_grow_container :: proc(r:^Cleanup_Reader,n:^ast.Node,x:^ast.Expr,slot:int,v:Cleanup_Value,after_call:=false) -> Cleanup_Value {
    value:=v
    pending:=after_call && r.b.post_call_arrays[value.id]
    if !value.empty && !pending {
        allocator_event(r,.Growth,memory_source_site(r,n,source_slice(r.b.catalog.entries[r.entry].file,x),0),container_backing(r.b.index,value.id))
        return value
    }
    value.id=cleanup_id(r.b.index); value.empty=false; value.growth_allocator=0
    if v.empty { container_new(r,value,{0,true},{0,true}) }
    label:=source_slice(r.b.catalog.entries[r.entry].file,x)
    site:=cleanup_site(r,n,label)
    arena:=v.growth_allocator if v.growth_allocator!=0 else r.ambient
    allocation:=Cleanup_Allocation{site,arena,value.id,true,true}
    if pending { append(&r.b.descriptor_growth,Cleanup_Descriptor_Growth{v.id,allocation}) }
    else {
        append(&r.b.index.allocations,allocation)
        allocator_event(r,.Allocate,site,arena,"descriptor allocator for first growth" if v.growth_allocator!=0 else "context.allocator for first growth")
    }
    binding:=r.values[slot]; binding.value=value; r.values[slot]=binding
    if target:=cleanup_field_write(r,x,true); target!=0 { cleanup_link(r.b.index,value.id,target) }
    else if binding.persistent { cleanup_link(r.b.index,value.id,slot) }
    if !pending { memory_note_field_write(r,slot,value,site) }
    if binding.persistent { append(&r.b.index.stores,Cleanup_Access{site,value.id,slot,false,0,.Value}) }
    return value
}

cleanup_store_element :: proc(r:^Cleanup_Reader,n:^ast.Node,label:string,slot,into:int,v:Cleanup_Value,persistent:bool,key:=false) {
    if v.id==0 || into==0 { return }
    item:=cleanup_record_copy(r,v,carry_contents=true)
    kind:=Cleanup_Edge_Kind.Contains_Key if key else .Contains
    cleanup_link(r.b.index,item.id,into,kind=kind,evidence=memory_record_evidence(r,n,.Container_Store,label,v.binding))
    info:=r.b.procs[r.entry]
    for param,i in info.params {
        if into==param && r.values[param].value.is_map { cleanup_link(r.b.index,item.id,info.outs[i],kind=kind); break }
    }
    if persistent && slot!=0 { append(&r.b.index.stores,Cleanup_Access{cleanup_site(r,n,label),item.id,slot,false,0,.Value}) }
}
// A project procedure named as a value rather than called: its object,
// which flows like any value until a call through it is resolved.
cleanup_proc_value :: proc(r:^Cleanup_Reader,x:^ast.Expr) -> Cleanup_Value {
    return cleanup_proc_object(r,cleanup_reader_callee(r,x).key)
}
cleanup_proc_object :: proc(r:^Cleanup_Reader,key:string) -> Cleanup_Value {
    if key=="" { return {} }
    target:=r.b.targets[key]; project:=target>0
    if !project { target=r.b.external_procs[key] }
    if target<=0 { return {} }
    entry:=target-1
    idx:=r.b.index
    id:=r.b.proc_values[entry]
    if id==0 {
        id=cleanup_named(idx,cat("proc:",key)); r.b.proc_values[entry]=id
        if project { idx.objects[id]="#proc"; idx.proc_objects[id]=entry }
        else { idx.objects[id]="#external_proc"; r.b.external_values[id]=entry }
    }
    v:=Cleanup_Value{id=id}
    if expr:=r.b.catalog.entries[entry].value; expr!=nil {
        if lit,ok:=expr.derived.(^ast.Proc_Lit); ok { v.signature=lit.type; r.b.signature_scopes[lit.type]=&r.b.catalog.entries[entry] }
    }
    return v
}

cleanup_signature :: proc(b:^Cleanup_Builder,e:^Catalog_Entry,expr:^ast.Expr) -> ^ast.Proc_Type {
    if expr==nil { return nil }
    if signature:=body_explicit_proc_type(expr); signature!=nil { b.signature_scopes[signature]=e; return signature }
    #partial switch _ in expr.derived {
    case ^ast.Ident,^ast.Selector_Expr: return b.signatures[cleanup_type_key(b,e,source_slice(e.file,expr))]
    }
    return nil
}

cleanup_parameter_position :: proc(signature:^ast.Proc_Type,params:[]Parameter,name:string) -> int {
    // Named arguments use the callable's declared signature. A concrete
    // implementation can have different names for the same ABI positions.
    if signature!=nil && signature.params!=nil {
        pos:=0
        for field in signature.params.list {
            for param in field.names { if name_of(param)==name { return pos }; pos+=1 }
            if len(field.names)==0 { pos+=1 }
        }
    } else { for param,i in params { if param.name==name { return i } } }
    return -1
}
cleanup_argument_position :: proc(params:[]Parameter,signature:^ast.Proc_Type,position:int,name:string) -> int {
    if name!="" { return cleanup_parameter_position(signature,params,name) }
    for p,i in params {
        if i==position || strings.has_prefix(p.type_name,"..") { return i }
    }
    return -1
}
// The access node for field name of base, reading or writing. The walk only
// records the access; cleanup_solve_fields links it to per-object slots.
cleanup_field_node :: proc(r:^Cleanup_Reader,base:int,record,name:string,write:bool,replace:=false) -> int {
    idx:=r.b.index
    member:=[2]string{record,name}
    slot:=r.b.member_slots[member]
    if slot==0 {
        slot=cleanup_named(idx,cat(record,".",name)); r.b.member_slots[member]=slot
    }
    key:=[2]int{base,slot}
    // Ownership versions are evidence about the two source fields. A
    // metadata write must not invalidate cached reads of actual Odin fields.
    paired:=strings.has_prefix(name,"$ownership(")
    if !write && !paired {
        if saved,ok:=r.field_reads^[key]; ok && saved[0]==r.epoch { return saved[1] }
    }
    node:=cleanup_id(idx)
    cleanup_field_event(r,.Access,len(idx.fields))
    append(&idx.fields,Cleanup_Field{base=base,node=node,entry=r.entry,record=record,name=name,write=write,replace=replace})
    idx.field_slot[node]=slot
    if !paired {
        if write { r.epoch=r.cursor } else { r.field_reads^[key]={r.epoch,node} }
    }
    return node
}
cleanup_measure_selector :: proc(r:^Cleanup_Reader,expr:^ast.Node,node:int,write:bool) {
    idx:=r.b.index
    if !idx.measure_selectors { return }
    key:=Cleanup_Selector_Site{location(expr),r.entry,write}
    nodes:=idx.selector_nodes[key]
    if !slice.contains(nodes[:],node) { append(&nodes,node); idx.selector_nodes[key]=nodes }
}
// For x.f (or &x.f) with x of a project record type, the node that writes
// into f of every object x may be. Otherwise 0.
cleanup_field_write :: proc(r:^Cleanup_Reader,x:^ast.Expr,replace:=false,receiver:^Cleanup_Value=nil) -> int {
    x:=x
    for {
        #partial switch n in x.derived {
        case ^ast.Paren_Expr: x=n.expr; continue
        case ^ast.Unary_Expr: if n.op.text=="&" { x=n.expr; continue }
        }
        break
    }
    selector,ok:=x.derived.(^ast.Selector_Expr); if !ok { return 0 }
    base:Cleanup_Value
    if receiver!=nil { base=receiver^ } else { _,base=cleanup_lvalue(r,selector.expr) }
    if base.id==0 || !r.b.owns[base.members] { return 0 }
    node:=cleanup_field_node(r,base.id,base.members,selector.field.name,true,replace)
    cleanup_measure_selector(r,selector,node,true)
    return node
}
cleanup_typed :: proc(v:Cleanup_Value) -> bool { return v.members!="" && !strings.has_prefix(v.members,"#") }
// A type used as a conversion: (^T)(p), T(x), string(bytes), []u8(s).
cleanup_type_expr :: proc(r:^Cleanup_Reader,x:^ast.Expr) -> bool {
    x:=x
    for {
        paren,ok:=x.derived.(^ast.Paren_Expr); if !ok { break }
        x=paren.expr
    }
    #partial switch n in x.derived {
    case ^ast.Pointer_Type,^ast.Array_Type,^ast.Dynamic_Array_Type,^ast.Map_Type: return true
    case ^ast.Ident:
        switch n.name {
        case "int","uint","i8","i16","i32","i64","u8","u16","u32","u64","uintptr","f32","f64","bool","string","cstring","rune","byte","rawptr": return true
        }
        return r.b.types[cleanup_type_key(r.b,&r.b.catalog.entries[r.entry],n.name)]
    case ^ast.Selector_Expr:
        return r.b.types[cleanup_type_key(r.b,&r.b.catalog.entries[r.entry],source_slice(r.b.catalog.entries[r.entry].file,x))]
    }
    return false
}
// The type an initializer produces, when the source states it.
cleanup_value_type :: proc(r:^Cleanup_Reader,x:^ast.Expr) -> string {
    file:=r.b.catalog.entries[r.entry].file
    #partial switch n in x.derived {
    case ^ast.Type_Cast: return source_slice(file,n.type)
    case ^ast.Call_Expr:
        callee:=cleanup_reader_callee(r,n.expr)
        if callee.api=="new" && len(n.args)>0 { return source_slice(file,n.args[0]) }
        if len(n.args)==1 && cleanup_type_expr(r,n.expr) { return strings.trim(source_slice(file,n.expr),"()") }
        if target,ok:=cleanup_project_call(r.b,n,callee); ok {
            callee:=&r.b.catalog.entries[target]
            if len(callee.results)>0 { return callee.results[0].type_name }
        }
    case ^ast.Comp_Lit: return source_slice(file,n.type)
    case ^ast.Unary_Expr:
        if lit,ok:=n.expr.derived.(^ast.Comp_Lit); ok && n.op.text=="&" { return source_slice(file,lit.type) }
    case ^ast.Paren_Expr: return cleanup_value_type(r,n.expr)
    }
    return ""
}
cleanup_growable_type :: proc(typ:string) -> bool {
    t:=strings.trim_space(typ)
    return strings.has_prefix(t,"[dynamic]") || strings.has_prefix(t,"map[")
}
// Allocator constructors over a concrete allocator object. The object's
// identity names the arena in findings and in the allocator inventory.
cleanup_factory :: proc(name:string) -> bool {
    switch name {
    case "core:mem.arena_allocator","core:mem.dynamic_arena_allocator","core:mem.scratch_allocator","core:mem.stack_allocator",
         "core:mem.small_stack_allocator","core:mem.buddy_allocator","core:mem.rollback_stack_allocator",
         "core:mem/virtual.arena_allocator","base:runtime.arena_allocator","base:runtime.default_temp_allocator": return true
    }
    return false
}
// bulk is true for free_all, which resets through the Allocator interface
// rather than a concrete allocator object.
cleanup_reset_call :: proc(name:string) -> (reset,bulk:bool) {
    switch name {
    case "free_all","core:mem.free_all","base:runtime.free_all","base:runtime.mem_free_all": return true,true
    case "core:mem.arena_free_all","core:mem.dynamic_arena_free_all","core:mem.dynamic_arena_reset","core:mem.dynamic_arena_destroy",
         "core:mem.scratch_free_all","core:mem.scratch_destroy","core:mem.stack_free_all","core:mem.small_stack_free_all",
         "core:mem.buddy_allocator_free_all","core:mem.rollback_stack_destroy",
         "core:mem/virtual.arena_free_all","core:mem/virtual.arena_destroy","base:runtime.arena_free_all","base:runtime.arena_destroy": return true,false
    }
    return false,false
}
// Temporary regions retire only the allocations made after they begin.
cleanup_temp_call :: proc(name:string) -> (begin,end,guard:bool) {
    switch name {
    case "core:mem/virtual.arena_temp_begin","base:runtime.arena_temp_begin","core:mem.begin_arena_temp_memory","base:runtime.default_temp_allocator_temp_begin": begin=true
    case "core:mem/virtual.arena_temp_end","base:runtime.arena_temp_end","core:mem.end_arena_temp_memory","base:runtime.default_temp_allocator_temp_end": end=true
    case "base:runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD": guard=true
    }
    return
}
// Container growth allocates with the container's allocator. A zero
// container receives the context allocator on its first growth.
cleanup_growth :: proc(name:string) -> bool {
    switch name {
    case "append","append_elem","append_elems","append_string","append_soa","inject_at","inject_at_elem","inject_at_elems","assign_at",
         "resize","reserve","non_zero_append","non_zero_resize","non_zero_reserve": return true
    }
    return false
}
// Builtins and standard APIs with an allocation contract. Other library
// results are classified separately from the allocator argument's signature.
// mem_alloc_bytes and mem_alloc_non_zeroed return nil for zero bytes
// before calling even a custom allocator. Only prove syntactic zero sizes.
cleanup_zero_type :: proc(r:^Cleanup_Reader,x:^ast.Expr)->bool {
    if x==nil { return false }
    #partial switch t in ast.unparen_expr(x).derived {
    case ^ast.Struct_Type: return t.fields==nil || len(t.fields.list)==0
    case ^ast.Array_Type:
        if t.len==nil { return false }
        count:=loop_operand(r,t.len)
        return count.known && count.value==0 || cleanup_zero_type(r,t.elem)
    case ^ast.Distinct_Type: return cleanup_zero_type(r,t.type)
    }
    return false
}

// These runtime constructor variants differ in initialization, not ownership.
cleanup_make_builtin :: proc(name:string)->bool {
    switch strings.trim_prefix(name,"base:runtime.") {
    case "make","non_zero_make","make_slice","non_zero_make_slice",
         "make_multi_pointer","non_zero_make_multi_pointer","make_dynamic_array",
         "make_dynamic_array_len","make_dynamic_array_len_cap",
         "non_zero_make_dynamic_array_len","non_zero_make_dynamic_array_len_cap": return true
    }
    return false
}
cleanup_named_alloc :: proc(name:string) -> (alloc,temp:bool) {
    switch name {
    case "make","new","new_clone","core:strings.clone","core:strings.clone_to_cstring","core:strings.concatenate","core:strings.join","core:strings.repeat",
         "core:fmt.aprintf","core:fmt.aprint","core:fmt.aprintln","core:fmt.caprintf","core:fmt.caprint","core:fmt.caprintln","core:slice.clone": return true,false
    case "core:fmt.tprintf","core:fmt.tprint","core:fmt.tprintln","core:fmt.tprintfln","core:fmt.ctprintf","core:fmt.ctprint","core:fmt.ctprintfln": return true,true
    }
    return false,false
}
cleanup_release_call :: proc(name:string) -> bool {
    switch name {
    case "free","delete","core:mem.free","core:mem.free_bytes","core:mem.free_with_size","base:runtime.mem_free",
         "base:runtime.mem_free_bytes","base:runtime.mem_free_with_size","core:mem.delete","delete_string","delete_cstring","delete_slice","delete_dynamic_array","delete_map",
         "core:strings.builder_destroy": return true
    }
    return false
}
cleanup_children :: proc(r:^Cleanup_Reader,root:^ast.Node) {
    Visitor_Data :: struct { r:^Cleanup_Reader,root:^ast.Node }
    data:=Visitor_Data{r,root}
    visitor:=ast.Visitor{data=&data,visit=proc(v:^ast.Visitor,node:^ast.Node)->^ast.Visitor {
        if node==nil { return nil }
        d:=cast(^Visitor_Data)v.data
        if node==d.root { return v }
        #partial switch n in node.derived {
        case ^ast.Proc_Lit: return nil
        case ^ast.Call_Expr: _=cleanup_call(d.r,n,""); return nil
        case ^ast.Ident,^ast.Selector_Expr: _=cleanup_expr(d.r,cast(^ast.Expr)node); return nil
        case ^ast.Block_Stmt,^ast.Value_Decl,^ast.Assign_Stmt,^ast.Defer_Stmt: cleanup_statement(d.r,cast(^ast.Stmt)node); return nil
        }
        return v
    }}
    ast.walk(&visitor,root)
}
cleanup_snapshot :: proc(r:^Cleanup_Reader) -> map[int]Cleanup_Saved_Binding {
    bindings:=make(map[int]Cleanup_Saved_Binding,len(r.values))
    for slot,v in r.values {
        if v.site.source.file=="" { continue } // synthetic cell for a descriptor's contents
        if visible:=r.names[v.site.label]; visible!=0 && visible!=slot { continue }
        bindings[slot]={v.value.id,v.site}
    }
    return bindings
}
// The scope walk follows synchronous calls. Field and data flow can also
// reach a worker or a registered callback.
cleanup_call_target :: proc(idx:^Cleanup_Index,call,entry:int,synchronous:bool) {
    targets:=idx.call_targets[call]
    if len(targets)==0 && synchronous {
        caller:=idx.call_sites[call].entry
        calls:=idx.entry_calls[caller]; append(&calls,call); idx.entry_calls[caller]=calls
    }
    append(&targets,entry); idx.call_targets[call]=targets
}

cleanup_argument_index :: proc(args:[]^ast.Expr,formal:string,position:int) -> int {
    for arg,i in args {
        if field,ok:=arg.derived.(^ast.Field_Value); ok {
            if name_of(field.field)==formal { return i }
        } else if i==position { return i }
    }
    return -1
}

// These APIs specify that the indicated userdata becomes callback parameter
// zero. For local foreign bindings, use the linked C symbol and ABI positions.
cleanup_userdata_callback :: proc(r:^Cleanup_Reader,n:^ast.Call_Expr,name:string,decl:^Catalog_Entry,args:[]Cleanup_Value,registered:^Cleanup_Predicate) -> int {
    position:=0
    switch name {
    case "vendor:sdl3.ShowOpenFileDialog","vendor:sdl3.ShowSaveFileDialog","vendor:sdl3.ShowOpenFolderDialog","vendor:sdl3.AddEventWatch","vendor:sdl3.SetEventFilter":
    case "vendor:sdl3.ShowFileDialogWithProperties","sqlite3_update_hook","sqlite3_rollback_hook","sqlite3_commit_hook": position=1
    case: return -1
    }
    cb:=cleanup_argument_index(n.args,decl.params[position].name,position)
    data:=cleanup_argument_index(n.args,decl.params[position+1].name,position+1)
    if cb<0 || data<0 || args[cb].id==0 { return -1 }
    idx:=r.b.index
    call:=cleanup_id(idx); idx.call_sites[call]=cleanup_site(r,n,source_slice(r.b.catalog.entries[r.entry].file,n.expr))
    record:=Cleanup_Indirect{mode=.Callback,call=call,callee=args[cb].id}
    record.watch=name=="vendor:sdl3.AddEventWatch"
    if record.watch {
        registered^=cleanup_decision(&idx.conditions,call,GUARD_FALSE,GUARD_TRUE)
        site:=idx.call_sites[call]
        site.guard=cleanup_and(&idx.conditions,site.guard,registered^)
        idx.call_sites[call]=site
    }
    cleanup_async_members(r,&record,0,args[data])
    append(&record.arg_stack,args[data].stack_slot)
    append(&record.arg_backing,args[data].backing)
    append(&record.args,cleanup_argument_value(r,call,args[data]))
    append(&record.arg_bindings,args[data].binding); append(&idx.indirect,record)
    cleanup_field_event(r,.Async_Call,call)
    return cb
}

cleanup_map_call :: proc(r:^Cleanup_Reader,n:^ast.Call_Expr,name:string,args:[]Cleanup_Value,additional:[]Cleanup_Value) -> Cleanup_Value {
    idx:=r.b.index; file:=r.b.catalog.entries[r.entry].file
    // Odin's removal returns the old key and value. None of these
    // operations individually releases the key, value, or backing.
    positions:=[3]int{-1,-1,-1}
    for arg,i in n.args {
        pos:=i
        if field,ok:=arg.derived.(^ast.Field_Value); ok {
            switch name_of(field.field) {
            case "m": pos=0
            case "key": pos=1
            case "value": pos=2
            case: continue
            }
        }
        if pos<len(positions) { positions[pos]=i }
    }
    if positions[0]<0 { return {} }
    x:=memory_argument(n.args[positions[0]])
    if u,ok:=x.derived.(^ast.Unary_Expr); ok && u.op.text=="&" { x=u.expr }
    slot,container:=cleanup_lvalue(r,x)
    if container.id==0 { container=args[positions[0]] }
    if container.container_slot!=0 { slot=container.container_slot; container=r.values[slot].value }
    if positions[1]<0 { return {} }
    probe:=args[positions[1]]; lookup:=container_key(probe)
    if name=="delete_key" {
        if len(additional)>0 { additional[0]=cleanup_element(r,container,source=n,lookup=lookup) }
        old:=cleanup_element(r,container,key=true,source=n,lookup=lookup)
        container_map_edit(r,n,x,source_slice(file,x),slot,container,probe,{},true)
        return old
    }
    if positions[2]<0 { return {} }
    old_key:=Cleanup_Value{}
    if name=="map_upsert" { old_key=cleanup_element(r,container,key=true,source=n,lookup=lookup) }
    container=cleanup_grow_container(r,n,x,slot,container)
    found:Cleanup_Predicate
    container,found=container_map_edit(r,n,x,source_slice(file,x),slot,container,probe,args[positions[2]],false)
    address:=Cleanup_Value{id=cleanup_id(idx),pointer=true,element_address=new(Cleanup_Value)}
    address.element_address^=cleanup_element(r,container,source=n,lookup=lookup)
    address.container_address=new(Container_Address)
    address.container_address^={slot,container_backing(idx,container.id),probe,x}
    container_borrow(r,n,&address,container)
    if name=="map_insert" { return address }
    if len(additional)>0 { additional[0]=address }
    if len(additional)>1 { additional[1]={predicate=found} }
    return old_key
}

// A selected formal needs a summary for its own argument position. Keep
// local selections intact so their condition and binding evidence survives.
cleanup_record_release :: proc(r:^Cleanup_Reader,attempt:Cleanup_Release) {
    idx:=r.b.index
    if choice,ok:=idx.loop_choices[attempt.value]; ok {
        params:=r.b.procs[r.entry].params
        if slice.contains(params[:],choice.value[0]) || slice.contains(params[:],choice.value[1]) {
            for value,i in choice.value {
                if value==0 || i==1 && value==choice.value[0] { continue }
                leaf:=attempt; leaf.value=value
                if choice.value[0]!=choice.value[1] { leaf.guard=cleanup_and(&idx.conditions,attempt.guard,choice.guard[i]) }
                append(&idx.releases,leaf)
                ownership_release(r,len(idx.releases)-1)
            }
            return
        }
    }
    append(&idx.releases,attempt)
    ownership_release(r,len(idx.releases)-1)
}

cleanup_call :: proc(r:^Cleanup_Reader,n:^ast.Call_Expr,hint:string,additional:[]Cleanup_Value=nil) -> Cleanup_Value {
    idx:=r.b.index; file:=r.b.catalog.entries[r.entry].file
    callee_ref:=cleanup_reader_callee(r,n.expr)
    group:=cleanup_overload_call(r,n,&callee_ref)
    target,known:=cleanup_project_call(r.b,n,callee_ref)
    name:=container_builtin_name(callee_ref.api) if !known else ""
    if cleanup_make_builtin(name) { name="make" }
    if name=="base:runtime.default_context" { return cleanup_context_value(r,{idx.heap_allocator,r.b.procs[r.entry].thread_temp}) }
    library:=Cleanup_Library{position= -1}
    library_entry,indexed:=cleanup_library_call(r.b,n,callee_ref)
    if indexed {
        entry:=library_entry
        library=cleanup_library_model(r.b,entry,name)
    }
    library_alloc:=library.fresh
    reset,bulk:=cleanup_reset_call(name)
    begin,end,guard:=cleanup_temp_call(name)
    direct,raw_alloc:bool
    switch name {
    case "core:mem.arena_alloc","core:mem.arena_alloc_bytes","core:mem.arena_alloc_non_zeroed","core:mem.arena_alloc_bytes_non_zeroed",
         "core:mem.dynamic_arena_alloc","core:mem.dynamic_arena_alloc_bytes","core:mem.dynamic_arena_alloc_non_zeroed","core:mem.dynamic_arena_alloc_bytes_non_zeroed",
         "core:mem/virtual.arena_alloc": direct=true
    case "core:mem.alloc","core:mem.alloc_bytes","core:mem.alloc_non_zeroed","core:mem.alloc_bytes_non_zeroed": raw_alloc=true
    }
    named_alloc,temp_alloc:=cleanup_named_alloc(name)
    alloc:=direct || raw_alloc || named_alloc || library_alloc && !known
    factory:=cleanup_factory(name)
    release:=cleanup_release_call(name)
    sized_free:=name=="core:mem.free_with_size" || name=="base:runtime.mem_free_with_size"
    growth:=cleanup_growth(name)
    temp:=begin || end || guard
    // scanner_destroy deletes s.buf. The scanner object remains with its caller.
    interface_call:=allocator_interface_call(name)
    foreign_decl:^Catalog_Entry
    if !known {
        if ext:=r.b.external_procs[callee_ref.key]; ext>0 { foreign_decl=&r.b.catalog.entries[ext-1] }
    }
    boundary_api:=foreign_contract_api(r.b,foreign_decl)
    contract:=boundary_contract(boundary_api)
    observation:=contract.domain!="" || library.reads_backing || library.destroy!=0 || interface_call || borrow_builtin(name) || name=="len" || name=="cap" || name=="size_of" || name=="core:bufio.scanner_destroy"
    extract:=name=="pop" || name=="pop_front" || name=="pop_safe" || name=="pop_front_safe"
    if !known && len(n.args)==1 && cleanup_type_expr(r,n.expr) {
        // A conversion keeps the value: string(bytes) aliases the bytes.
        v:=cleanup_expr(r,memory_argument(n.args[0]),hint)
        typ:=strings.trim(source_slice(file,n.expr),"()")
        v=borrow_cast(r,n,typ,v)
        if key:=cleanup_type_key(r.b,&r.b.catalog.entries[r.entry],typ); r.b.types[key] {
            v.members=key; v.pointer=strings.has_prefix(typ,"^")
        }
        return v
    }
    // A thread spawn: the arguments before the worker are its data.
    thread_data:=-1
    switch name {
    case "core:thread.create_and_start","core:thread.run": thread_data=0
    case "core:thread.create_and_start_with_data","core:thread.run_with_data",
         "core:thread.create_and_start_with_poly_data","core:thread.run_with_poly_data": thread_data=1
    case "core:thread.create_and_start_with_poly_data2","core:thread.run_with_poly_data2": thread_data=2
    case "core:thread.create_and_start_with_poly_data3","core:thread.run_with_poly_data3": thread_data=3
    case "core:thread.create_and_start_with_poly_data4","core:thread.run_with_poly_data4": thread_data=4
    }
    // A call through a procedure value: a variable, parameter, or field.
    callee:Cleanup_Value
    argument_reads:[dynamic]int
    map_operation:=name=="delete_key" || name=="map_insert" || name=="map_upsert"
    sort_callback:=name=="core:slice.sort_by" || name=="core:slice.stable_sort_by" || name=="core:slice.reverse_sort_by"
    event_kind,async_event:=memory_async_event_kind(name)
    if boundary_api=="vendor:sdl3.RemoveEventWatch" { event_kind=.Remove_Watch; async_event=true }
    container_op:=container_array_op(name)
    unknown:=!container_op && !async_event && !sort_callback && !known && !reset && !alloc && !factory && !release && !observation && !temp && !growth && !extract && !map_operation && thread_data<0
    if unknown && group!=nil {
        callee.id=cleanup_id(idx)
        for key in group {
            if key=="" { cleanup_open_callable(r.b,0,callee.id) }
            else { cleanup_link(idx,cleanup_proc_object(r,key).id,callee.id) }
        }
    } else if !known && name=="" && thread_data<0 { callee=cleanup_expr(r,n.expr) }
    through:=callee.id!=0
    args:=make([]Cleanup_Value,len(n.args),r.b.scratch)
    positions:=make([]int,len(n.args),r.b.scratch) if known else nil
    alias_arg:=-1
    if library.alias>0 { alias_arg=cleanup_argument_index(n.args,library.alias_name,library.alias-1) }
    arena:=r.ambient
    explicit:=-1
    for arg,i in n.args {
        actual:=memory_argument(arg)
        // A release is not a use of the memory it releases.
        unknown_arg:=unknown && !(library.only_observes_alias && i==alias_arg)
        if indexed && !known && (library.fresh || library.destroy!=0 || library.alias!=0) && len(library.opaque_params)>0 {
            formal:=""; if field,named:=arg.derived.(^ast.Field_Value); named { formal=name_of(field.field) }
            pos:=cleanup_argument_position(r.b.catalog.entries[library_entry].params[:],nil,i,formal)
            unknown_arg=library.opaque_params[pos]
        }
        record:=""; container:=Cleanup_Value{}
        if known {
            callee:=&r.b.catalog.entries[target]; label:=""
            if f,named:=arg.derived.(^ast.Field_Value); named { label=name_of(f.field) }
            pos:=cleanup_argument_position(callee.params[:],nil,i,label); positions[i]=pos
            if lit,ok:=ast.unparen_expr(actual).derived.(^ast.Comp_Lit); ok && lit.type==nil && pos>=0 {
                typ:=strings.trim_prefix(callee.params[pos].type_name,"..")
                record=cleanup_expected_type(r.b,callee,typ); cleanup_container_type(r,&container,typ,callee)
            }
        }
        releasing:=library.destroy!=0 || contract.operation==.Destroy || contract.operation==.Resize
        v:=cleanup_expr(r,actual,"",!releasing && !unknown_arg && !reset && !factory && !temp && !release,record,container); args[i]=v
        if known && positions[i]>=0 && v.id==0 && name_of(ast.unparen_expr(actual))!="nil" {
            typ:=r.b.catalog.entries[target].params[positions[i]].type_name
            if strings.has_prefix(typ,"^") && r.b.owns[cleanup_type_key(r.b,&r.b.catalog.entries[target],typ)] {
                v.id=cleanup_id(idx); args[i]=v
            }
        }
        if known && positions[i]>=0 && len(idx.reads)>0 {
            last:=len(idx.reads)-1; access:=idx.reads[last]
            formal:=r.b.catalog.entries[target].params[positions[i]].type_name
            if (strings.has_prefix(formal,"^") || formal=="rawptr") && access.value==v.id &&
               access.site.entry==r.entry && access.site.source==location(ast.unparen_expr(actual)) {
                idx.pointer_transfers[last]=true
            }
        }
        if unknown_arg && v.id!=0 {
            slot,_:=cleanup_lvalue(r,actual); cleanup_record_read(r,actual,v,slot,true)
            idx.opaque_sites[len(idx.reads)-1]=memory_source_site(r,n,source_slice(file,n.expr),v.binding)
            if foreign_decl!=nil && foreign_decl.kind==.Foreign {
                idx.opaque_reasons[len(idx.reads)-1]=MEMORY_FOREIGN_STOP
            }
            if through { append(&argument_reads,len(idx.reads)-1) }
        }
        if field,ok:=arg.derived.(^ast.Field_Value); ok {
            label:=name_of(field.field)
            if label=="allocator" { arena=v.id; explicit=i }
        } else {
            fixed:=i==1 && (name=="new" || name=="new_clone" || name=="core:strings.clone") ||
                   i==2 && (raw_alloc || name=="make" && (strings.has_prefix(source_slice(file,n.args[0]),"[]") || strings.has_prefix(source_slice(file,n.args[0]),"[^]"))) ||
                   release && i==(2 if sized_free else 1)
            if fixed || alloc && i>0 && v.allocator { arena=v.id; explicit=i }
        }
    }
    if library_alloc && !direct && !raw_alloc {
        explicit= -1
        arena=r.temp if library.default_value=="context.temp_allocator" else r.ambient
        if library.position>=0 {
            pos:=cleanup_argument_index(n.args,library.name,-1 if library.named_allocator else library.position)
            if pos>=0 { arena=args[pos].id; explicit=pos }
        }
    } else if named_alloc && strings.has_prefix(name,"core:fmt.") {
        // The built-in formatting contracts also work without an Odin root.
        // An allocator printed as a variadic value is ordinary format data.
        arena=r.ambient
        explicit=cleanup_argument_index(n.args,"allocator",-1)
        if explicit>=0 { arena=args[explicit].id }
    }
    if temp_alloc { arena=r.temp }
    first:=Cleanup_Value{}; if len(args)>0 { first=args[0] }
    handoff_record_channel(r,n,name,args)
    if contract.domain!="" { return boundary_call(r,n,boundary_api,contract,foreign_decl,args,hint) }
    if library.reads_backing {
        for arg in args { cleanup_backing_access(r,n,arg) }
    }
    fresh_guard:=GUARD_UNKNOWN
    if indexed && !known && (library.fresh || library.alias>0 || library.destroy>0 || library.reads_backing) {
        decl:=&r.b.catalog.entries[library_entry]
        released:Cleanup_Predicate
        fresh_guard,released=library_call_guards(r,n,decl,library,args)
        boundary_source(r,n,library,name,fresh_guard,released)
        if library.reads_backing && !library.view { return {} }
        if library.destroy!=0 {
            formal:=library.destroy-1
            if pos:=cleanup_argument_index(n.args,decl.params[formal].name,formal); pos>=0 {
                boundary_release(r,n,args,pos,r.ambient,cleanup_and(&idx.conditions,r.guard,released),library.deletes)
            }
            if !library.fresh && library.alias==0 { return {} }
        }
    } else if unknown && !through {
        ext:=r.b.external_procs[callee_ref.key]
        if ext>0 { boundary_unknown(r,n,name,&r.b.catalog.entries[ext-1]) }
    }
    if interface_call { return allocator_operation(r,n,name,args,hint,additional) }
    if borrow_builtin(name) { return borrow_call(r,n,name,args,additional) }
    if async_event {
        return cleanup_async_event(r,n,args,event_kind,name,foreign_decl)
    }
    if name=="core:sync/chan.recv" || name=="core:sync/chan.try_recv" {
        if first.channel_element!="" {
            record:=cleanup_type_key(r.b,first.type_scope,first.channel_element)
            if r.b.owns[record] {
                payload:=Cleanup_Value{id=cleanup_id(idx),members=record,pointer=strings.has_prefix(first.channel_element,"^")}
                cleanup_link(idx,first.id,payload.id,kind=.Extract,evidence=memory_record_evidence(r,n,.Element,"",first.binding))
                return cleanup_record_copy(r,payload)
            }
        }
    }
    borrowed:=Cleanup_Value{}
    if library.alias>0 && fresh_guard!=GUARD_TRUE {
        if alias_arg>=0 { borrowed=args[alias_arg] }
        if library.view && alias_arg>=0 {
            view:=r^
            if library.guarded && library.fresh { view.guard=cleanup_and(&idx.conditions,r.guard,-fresh_guard) }
            borrowed=borrow_view(&view,n,borrowed)
            borrowed.id=cleanup_id(idx); idx.boundary_views[borrowed.id]=borrowed.backing
            borrowed.extent={}; borrowed.alias_slot=0; borrowed.alias_targets=nil; borrowed.container_address=nil
        }
        if !alloc || fresh_guard==GUARD_FALSE { return borrowed }
    }
    if container_op {
        if v,handled:=container_array_call(r,n,name,args,additional); handled { return v }
    }
    if map_operation { return cleanup_map_call(r,n,name,args,additional) }
    if factory || direct {
        pos:=0
        if direct {
            formal:="arena" if name=="core:mem/virtual.arena_alloc" else "a"
            pos=cleanup_argument_index(n.args,formal,0)
        }
        if pos>=0 && pos<len(args) {
            backing:=args[pos]; arena=backing.id
            if backing.id!=0 {
                idx.arena_values[backing.id]=true
                idx.allocator_factories[backing.id]=name
                mode:=cleanup_free_mode(name)
                if old,seen:=idx.individual_free[backing.id]; seen && old!=mode { mode=.Order_Dependent }
                idx.individual_free[backing.id]=mode
                if _,seen:=idx.arena_sites[backing.id]; !seen {
                    idx.arena_sites[backing.id]=cleanup_site(r,n,strings.trim_prefix(source_slice(file,memory_argument(n.args[pos])),"&"))
                }
                if name=="base:runtime.default_temp_allocator" { r.b.default_temp_procs[backing.id]=true }
            }
            if factory { backing.allocator=true; return backing }
        }
        else if factory { return {} }
    }
    if name=="base:runtime.heap_allocator" { return {id=idx.heap_allocator,allocator=true} }
    if name=="base:runtime.nil_allocator" { return {id=cleanup_named(idx,name),allocator=true} }
    if reset {
        key:=r.ambient; label:="context.allocator"
        if len(args)>0 { key=first.id; label=source_slice(file,memory_argument(n.args[0])) }
        site:=cleanup_site(r,n,strings.trim_prefix(label,"&"))
        invalidation_snapshot(r,site)
        append(&idx.resets,Cleanup_Reset{site=site,arena=key,bindings=cleanup_snapshot(r),shared=first.shared,allocator_cleanup=bulk,destroys=strings.has_suffix(name,"_destroy")}); return {}
    }
    if begin {
        default_only:=name=="base:runtime.default_temp_allocator_temp_begin"
        key:=r.temp; label:="context.temp_allocator"
        if !default_only && len(args)>0 { key=first.id; label=strings.trim_prefix(source_slice(file,memory_argument(n.args[0])),"&") }
        site:=cleanup_site(r,n,label)
        id:=cleanup_id(idx); idx.temps[id]={key,site.order,label,default_only}; return {id=id}
    }
    if end {
        if mark,ok:=idx.temps[first.id]; ok {
            site:=cleanup_site(r,n,mark.label)
            invalidation_snapshot(r,site)
            append(&idx.resets,Cleanup_Reset{site=site,arena=mark.arena,bindings=cleanup_snapshot(r),scoped=true,since=mark.order,default_temp_only=mark.default_temp_only})
        }
        return {}
    }
    if guard {
        active:=r.guard
        if i:=cleanup_argument_index(n.args,"ignore",0); i>=0 {
            active=cleanup_and(&idx.conditions,active,-args[i].predicate)
        }
        if r.unwind!=nil && active!=GUARD_FALSE {
            append(&r.unwind.actions,Cleanup_Defer{mark=cleanup_site(r,n,"context.temp_allocator"),arena=r.temp,guard=active,conditional_guard=active!=r.guard})
        }
        return {}
    }
    if alloc {
        site:=cleanup_site(r,n,hint if hint!="" else source_slice(file,n.expr))
        if explicit>=0 && !temp_alloc {
            allocator_event(r,.Explicit,site,arena,source_slice(file,memory_argument(n.args[explicit])))
        } else {
            allocator_event(r,.Allocate,site,arena,"context.temp_allocator" if temp_alloc || arena==r.temp && arena!=r.ambient else "context.allocator")
        }
        if library.guarded && library.alias!=0 { site.guard=cleanup_and(&idx.conditions,r.guard,fresh_guard) }
        if library.allocation_expr!=nil || library.allocation_text!="" {
            decl:=&r.b.catalog.entries[library_entry]
            idx.dependency_allocations[site.source]={entry=library_entry,source=library.source,text=library.allocation_text,label=decl.name,guard=site.guard}
        }
        id:=cleanup_id(idx); value:=Cleanup_Value{id=id}
        owns:=library_alloc && library.owns
        if (name=="make" || name=="make_map") && len(n.args)>0 {
            typ:=source_slice(file,memory_argument(n.args[0]))
            cleanup_container_type(r,&value,typ); owns=value.is_map || value.dynamic_array
        }
        if name=="make" && !value.is_map {
            if p:=cleanup_argument_index(n.args,"len",1); p>=0 { value.extent=args[p].integer }
        }
        if name=="new" && len(n.args)>0 && cleanup_zero_type(r,memory_argument(n.args[0])) {
            value.pointer=true
            return value
        }
        if name=="make" && !value.is_map && len(n.args)>0 {
            typ:=memory_argument(n.args[0])
            zero_element:=false
            #partial switch t in typ.derived {
            case ^ast.Array_Type: zero_element=cleanup_zero_type(r,t.elem)
            case ^ast.Dynamic_Array_Type: zero_element=cleanup_zero_type(r,t.elem)
            }
            if value.dynamic_array {
                length:=Loop_Integer{0,true}; capacity:=length
                if p:=cleanup_argument_index(n.args,"len",1); p>=0 && !args[p].allocator { length=args[p].integer; capacity=length }
                if p:=cleanup_argument_index(n.args,"cap",2); p>=0 && !args[p].allocator { capacity=args[p].integer }
                container_new(r,value,length,capacity)
                if zero_element || capacity.known && capacity.value==0 {
                    value.empty=!zero_element
                    value.growth_allocator=arena
                    r.b.zero_arrays[id]=true
                    return value
                }
            } else if zero_element || value.extent.known && value.extent.value==0 { return value }
        }
        append(&idx.allocations,Cleanup_Allocation{site,arena,id,owns,false})
        if r.b.allocated_values==nil { r.b.allocated_values=make(map[int]bool,r.b.work) }
        r.b.allocated_values[id]=true
        invalidation_record_clone(r,n,name,args,id,site)
        if name=="new_clone" && !first.pointer && r.b.owns[first.members] {
            cleanup_record_members(r,id,first.members,first.id); value.members=first.members; value.pointer=true
        } else if name=="new" && len(n.args)>0 {
            typ:=source_slice(file,memory_argument(n.args[0]))
            content:=Cleanup_Value{}
            cleanup_container_type(r,&content,typ)
            if content.dynamic_array && !strings.has_prefix(typ,"^") {
                content.id=cleanup_id(idx); content.empty=true
                r.values[content.id]={value=content}
                value=content; value.id=id; value.pointer=true; value.descriptor_slot=content.id
            } else if key:=cleanup_type_key(r.b,&r.b.catalog.entries[r.entry],typ); r.b.owns[key] {
                cleanup_record_members(r,id,key); value.members=key; value.pointer=true
            }
        }
        if name=="new" || name=="new_clone" {
            value.pointer=true; value.extent={1,true}
            if len(n.args)>0 && strings.has_prefix(source_slice(file,memory_argument(n.args[0])),"^") {
                value.alias_slot=cleanup_id(idx)
                r.values[value.alias_slot]={value={pointer=true}}
            }
        }
        if name=="core:strings.clone" {
            if i:=cleanup_argument_index(n.args,"s",0); i>=0 { value.key_source=container_key(args[i]).number }
        }
        if name=="make" && value.is_map { container_new(r,value,{0,true},{0,true}) }
        if borrowed.id!=0 && fresh_guard!=GUARD_TRUE {
            result:=cleanup_merge(r,value,borrowed,fresh_guard)
            if library.guarded {
                idx.return_sources[result.id]=slice.clone([]Cleanup_Return_Source{{value.id,fresh_guard,site.guard},{borrowed.id,-fresh_guard,GUARD_TRUE}})
            }
            return result
        }
        return value
    }
    if release {
        // Record the attempt. Its allocator and target may only become
        // known after resolving the caller and field flows.
        ptr_pos:=cleanup_argument_index(n.args,"ptr",0) if sized_free else -1
        for arg,i in n.args {
            if sized_free && i!=ptr_pos { continue }
            if f,named:=arg.derived.(^ast.Field_Value); named && (name_of(f.field)=="allocator" || name_of(f.field)=="loc") { continue }
            actual:=memory_argument(arg); slot,_:=cleanup_lvalue(r,actual)
            site:=cleanup_site(r,n,source_slice(file,actual))
            site.binding=args[i].binding
            if name=="delete" && args[i].dynamic_array && !args[i].pointer { idx.array_deletes[site.source]=true }
            value:=args[i].id
            if name=="delete" && (args[i].dynamic_array || args[i].is_map) && !args[i].pointer { value=container_backing(idx,value) }
            guard:=loop_element_release(idx,site,args[i].id,r.b.scratch)
            attempt:=Cleanup_Release{site=site,argument=i,value=value,slot=cleanup_inventory_slot(idx,slot),allocator=arena,
                                     displacement=args[i].displacement,guard=cleanup_address_guard(idx,args[i].displacement,guard)}
            invalidation_snapshot(r,site)
            cleanup_record_release(r,attempt)
            break
        }
        return {}
    }
    if extract && len(args)>0 {
        if first.id==0 { return {} }
        cleanup_backing_access(r,n,first)
        return cleanup_element(r,first,source=n)
    }
    if growth && len(n.args)>0 {
        container_expr:=memory_argument(n.args[0])
        if u,ok:=container_expr.derived.(^ast.Unary_Expr); ok && u.op.text=="&" { container_expr=u.expr }
        slot,base:=cleanup_lvalue(r,container_expr); label:=source_slice(file,container_expr)
        if base.descriptor_slot!=0 { slot=base.descriptor_slot; base=r.values[slot].value }
        if base.id==0 { base=first }
        cleanup_backing_access(r,n,base)
        container:=cleanup_grow_container(r,n,container_expr,slot,base,after_call=true)
        persistent:=container.shared || r.values[slot].persistent
        // Elements stay reachable through the container.
        into:=cleanup_field_write(r,container_expr)
        if into==0 { into=container.id }
        for v,i in args {
            if i==0 || v.id==0 { continue }
            if !container.is_map { cleanup_store_element(r,n,label,slot,into,v,persistent) }
        }
        return {}
    }
    if thread_data>=0 {
        worker:=cleanup_argument_index(n.args,"fn",thread_data)
        if worker<0 { return {} }
        call:=cleanup_id(idx); idx.call_sites[call]=cleanup_site(r,n,source_slice(file,n.expr))
        record:=Cleanup_Indirect{mode=.Thread,call=call,callee=args[worker].id,thread_temp=cleanup_id(idx)}
        record.joinable=GUARD_TRUE
        if cleanup:=cleanup_argument_index(n.args,"self_cleanup",thread_data+3); cleanup>=0 {
            record.joinable= -args[cleanup].predicate
            if record.joinable==GUARD_UNKNOWN { record.joinable=cleanup_decision(&idx.conditions,call,GUARD_FALSE,GUARD_TRUE) }
        }
        site:=idx.call_sites[call]; site.label=source_slice(file,memory_argument(n.args[worker]))
        idx.thread_temps[record.thread_temp]=site
        idx.arena_values[record.thread_temp]=true
        record.context_values={idx.heap_allocator,record.thread_temp}
        ci:=cleanup_argument_index(n.args,"init_context",thread_data+1)
        if ci>=0 && name_of(ast.unparen_expr(memory_argument(n.args[ci])))!="nil" && args[ci].id!=r.b.absent_context {
            supplied:=cleanup_context_fields(r,args[ci])
            record.context_values={cleanup_id(idx),cleanup_id(idx)}
            initial_temp:=cleanup_id(idx)
            cleanup_link(idx,supplied.ambient,record.ambient)
            cleanup_link(idx,supplied.temp,initial_temp)
            append(&r.b.thread_contexts,Cleanup_Thread_Context{initial_temp,record.temp,record.thread_temp,args[ci].id,record.ambient})
        }
        formals:=[4]string{"arg1","arg2","arg3","arg4"}
        for i in 0..<thread_data {
            formal:="data" if thread_data==1 else formals[i]
            arg:=cleanup_argument_index(n.args,formal,i)
            append(&record.args,cleanup_argument_value(r,call,args[arg]) if arg>=0 else 0)
            append(&record.arg_bindings,args[arg].binding if arg>=0 else 0)
            append(&record.arg_stack,args[arg].stack_slot if arg>=0 else 0)
            append(&record.arg_backing,args[arg].backing if arg>=0 else 0)
            append(&record.predicates,args[arg].predicate if arg>=0 else GUARD_UNKNOWN)
            if arg>=0 {
                v:=args[arg]
                cleanup_async_members(r,&record,i,v)
                // Poly-data copies the record itself into the launch payload.
                // Its captured pointer fields continue to name their original storage.
                if strings.contains(name,"_poly_data") {
                    append(&record.copies,memory_source_site(r,memory_argument(n.args[arg]),"Value copied into worker",v.binding))
                    if !v.pointer && r.b.owns[v.members] {
                        record.args[i]=cleanup_record_copy(r,v).id
                        record.arg_stack[i]=0
                    }
                }
            }
        }
        append(&idx.indirect,record)
        cleanup_field_event(r,.Async_Call,call)
        if strings.has_prefix(name,"core:thread.create_and_start") {
            idx.async_handles[call]=cleanup_decision(&idx.conditions,cleanup_id(idx),GUARD_FALSE,GUARD_TRUE)
            return {id=call,pointer=true,thread_handle=true}
        }
        return {}
    }
    if sort_callback {
        less:=cleanup_argument_index(n.args,"less",1)
        data:=cleanup_argument_index(n.args,"data",0)
        if less>=0 && data>=0 && args[less].id!=0 {
            call:=cleanup_id(idx)
            site:=cleanup_site(r,n,source_slice(file,n.expr))
            // Comparison is synchronous, and may never run (e.g. length 0).
            compare:=cleanup_decision(&idx.conditions,cleanup_id(idx),GUARD_FALSE,GUARD_TRUE)
            site.guard=cleanup_and(&idx.conditions,site.guard,compare)
            idx.call_sites[call]=site
            record:=Cleanup_Indirect{mode=.Callback,inline_callback=true,call=call,callee=args[less].id,
                context_values=r.context_values,thread_temp=r.b.procs[r.entry].thread_temp}
            for _ in 0..<2 {
                element:=cleanup_element(r,args[data],source=n)
                append(&record.args,element.id); append(&record.arg_bindings,args[data].binding)
            }
            append(&idx.indirect,record); cleanup_field_event(r,.Call,call)
        }
        return {}
    }
    if through {
        call:=cleanup_id(idx); idx.call_sites[call]=cleanup_site(r,n,source_slice(file,n.expr))
        if hint!="" { idx.call_result_names[call]=hint }
        record:=Cleanup_Indirect{mode=.Call,call=call,callee=callee.id,context_values=r.context_values,thread_temp=r.b.procs[r.entry].thread_temp,argument_reads=argument_reads,signature=callee.signature}
        if callee.inactive_source!=0 { record.reason=.Inactive_Source }
        idx.call_bindings[call]=cleanup_snapshot(r)
        invalidation_snapshot(r,idx.call_sites[call])
        for arg,i in n.args {
            name:=""
            if field,named:=arg.derived.(^ast.Field_Value); named { name=name_of(field.field) }
            append(&record.arg_names,name)
            value:=cleanup_argument_value(r,call,args[i],synchronous=true)
            if name_of(ast.unparen_expr(memory_argument(arg)))=="nil" { value=r.b.absent_context }
            append(&record.args,value)
            append(&record.arg_bindings,args[i].binding)
            append(&record.predicates,args[i].predicate)
            append(&record.arg_stack,args[i].stack_slot)
        }
        cleanup_callback_arguments(r,n,args,call,-1)
        r.b.indirect_at[location(n)]=len(idx.indirect); append(&idx.indirect,record)
        cleanup_field_event(r,.Call,call)
        for arg in args { ownership_opaque(r,arg,idx.call_sites[call],call) }
        for arg in args { cleanup_open_callable_fields(r,arg,call) }
        result:=cleanup_callable_result(r,callee.signature,0,call)
        if result.allocator { append(&idx.opaque_allocator_candidates,call) }
        if result.signature!=nil { cleanup_open_callable(r.b,call,result.id) }
        return result
    }
    registered:=GUARD_UNKNOWN
    if unknown {
        callback:=cleanup_userdata_callback(r,n,boundary_api,foreign_decl,args,&registered)
        cleanup_callback_arguments(r,n,args,0,callback)
        for v,i in args {
            if v.id==0 { continue }
            supplied:=1 if i==callback else 0
            if previous,ok:=r.b.callback_inputs[v.id]; !ok || supplied<previous { r.b.callback_inputs[v.id]=supplied }
        }
    }
    if known {
        proc_info:=r.b.procs[target]; callee:=&r.b.catalog.entries[target]
        call:=cleanup_id(idx)
        idx.call_sites[call]=cleanup_site(r,n,source_slice(file,n.expr)); cleanup_call_target(idx,call,target,true)
        if hint!="" { idx.call_result_names[call]=hint }
        if proc_info.has_cleanup {
            idx.call_bindings[call]=cleanup_snapshot(r)
            invalidation_snapshot(r,idx.call_sites[call])
        }
        cleanup_link(idx,r.ambient,proc_info.ambient,call)
        cleanup_link(idx,r.temp,proc_info.temp,call)
        cleanup_link(idx,r.b.procs[r.entry].thread_temp,proc_info.thread_temp,call)
        given:=make([]bool,len(proc_info.params),r.b.scratch)
        for arg,i in n.args {
            pos:=positions[i]
            if pos>=0 && pos<len(proc_info.params) {
                param:=proc_info.params[pos]; value:=args[i].id
                if cleanup_parameter_identities(r.b,callee)[pos]==CLEANUP_ALLOCATOR_TYPE {
                    allocator_event(r,.Argument,idx.call_sites[call],value,cat(callee.params[pos].name," = ",source_slice(file,memory_argument(arg))),call)
                }
                if r.b.optional_contexts[param] && name_of(ast.unparen_expr(memory_argument(arg)))=="nil" { value=r.b.absent_context }
                if args[i].stack_slot!=0 { idx.async_stack_args[{call,param}]=args[i].stack_slot }
                if idx.borrow_formals[param] { idx.borrow_args[{call,param}]={borrow_storage(r,args[i]),args[i].backing_borrow} }
                if len(proc_info.params)==2 && callee.params[pos].type_name=="int" {
                    if lit,ok:=ast.unparen_expr(memory_argument(arg)).derived.(^ast.Basic_Lit); ok {
                        if count:=loop_integer_literal(lit); count.known && count.value>=0 { r.b.literal_counts[{call,pos}]=count.value }
                    }
                }
                if args[i].displacement!=.Base { r.b.call_offsets[{call,param}]=args[i].displacement }
                r.b.call_operands[{call,param,value}]=i
                given[pos]=true; cleanup_link(idx,value,param,call,evidence=memory_record_evidence(r,n,.Argument,source_slice(file,memory_argument(arg)),args[i].binding,call))
                if args[i].descriptor_slot!=0 {
                    _=cleanup_argument_value(r,call,args[i],synchronous=true)
                    backing,input:=r.b.descriptor_args[{call,value}],cleanup_descriptor_input(r.b,param)
                    r.b.call_operands[{call,input,backing}]=i
                    cleanup_link(idx,backing,input,call)
                }
                if variable,needed:=r.b.ownership.nonnil[param]; needed {
                    argument:=ast.unparen_expr(memory_argument(arg))
                    if u,address:=argument.derived.(^ast.Unary_Expr); address && u.op.text=="&" { r.b.boolean_args[{call,variable}]=GUARD_TRUE }
                    else if name_of(argument)=="nil" { r.b.boolean_args[{call,variable}]=GUARD_FALSE }
                    else if parent,ok:=r.b.ownership.nonnil[value]; ok { r.b.boolean_args[{call,variable}]=cleanup_decision(&idx.conditions,parent,GUARD_FALSE,GUARD_TRUE) }
                }
                if args[i].predicate!=0 { r.b.boolean_args[{call,param}]=args[i].predicate }
                // A write through the parameter reaches what the argument
                // points to. Linked after every body is read, and only for
                // parameters the callee writes through.
                actual:=memory_argument(arg)
                out:=0
                if args[i].descriptor_slot!=0 {
                    out=cleanup_descriptor_output(r.b,call,value,proc_info.outs[pos])
                }
                else if addr:=args[i].ownership_address; addr!=nil {
                    out=cleanup_field_node(r,addr.base,addr.record,addr.name,true,true)
                } else if u,ok:=actual.derived.(^ast.Unary_Expr); ok && u.op.text=="&" { out=cleanup_field_write(r,actual) }
                if out==0 { out=args[i].id }
                if out!=0 { append(&r.b.out_calls,[3]int{proc_info.outs[pos],out,call}) }
            }
        }
        // An omitted `allocator := context.allocator` parameter receives the
        // caller's allocator at this call.
        for j in 0..<len(proc_info.params) {
            if given[j] || j>=len(proc_info.defaults) { continue }
            if v:=r.b.default_procs[proc_info.params[j]]; v!=0 { cleanup_link(idx,v,proc_info.params[j],call) }
            switch proc_info.defaults[j] {
            case "true": r.b.boolean_args[{call,proc_info.params[j]}]=GUARD_TRUE
            case "false": r.b.boolean_args[{call,proc_info.params[j]}]=GUARD_FALSE
            case "context.allocator","context.temp_allocator":
                value:=r.ambient if proc_info.defaults[j]=="context.allocator" else r.temp
                cleanup_link(idx,value,proc_info.params[j],call)
                allocator_event(r,.Default,idx.call_sites[call],value,cat(callee.params[j].name," = ",proc_info.defaults[j]),call)
            case "nil": if r.b.optional_contexts[proc_info.params[j]] { cleanup_link(idx,r.b.absent_context,proc_info.params[j],call) }
            }
        }
        cleanup_link(idx,proc_info.result,call,-call)
        cleanup_field_event(r,.Call,call)
        for arg,i in args {
            addr:=arg.ownership_address
            if addr==nil || positions[i]<0 { continue }
            read:=cleanup_field_node(r,addr.base,addr.record,addr.name,false)
            ownership_write(r,addr.base,addr.record,addr.name,{id=read},idx.call_sites[call],proc_info.outs[positions[i]],call)
        }
        v:=Cleanup_Value{id=call}
        if lit,ok:=callee.value.derived.(^ast.Proc_Lit); ok { v=cleanup_callable_result(r,lit.type,0,call,callee) }
        if len(callee.results)>0 && borrow_type(callee.results[0].type_name) { idx.borrow_calls[call]={call,proc_info.result} }
        return cleanup_copy_result(r,v,target,args,positions)
    }
    if unknown {
        for v in args {
            ownership_opaque(r,v,memory_source_site(r,n,source_slice(file,n),v.binding))
            cleanup_open_callable_fields(r,v,0)
        }
        if registered!=GUARD_UNKNOWN { return {predicate=registered} }
        key:=callee_ref.key
        if inactive:=r.b.inactive_procs[key]; inactive!=0 && r.b.targets[key]==0 && r.b.external_procs[key]==0 {
            return {id=cleanup_id(idx),inactive_source=inactive}
        }
        if ext:=r.b.external_procs[key]; ext>0 {
            decl:=&r.b.catalog.entries[ext-1]
            if len(decl.results)>0 {
                if cleanup_type_identity(r.b,decl,decl.results[0].type_name)==CLEANUP_ALLOCATOR_TYPE {
                    id:=cleanup_id(idx); site:=cleanup_site(r,n,source_slice(file,n.expr))
                    info:=new(Allocator_Interface); info^={kind=.Opaque,site=site,implementation= -1}
                    idx.interfaces[id]=info
                    return {id=id,allocator=true}
                }
                sig:=r.b.signatures[cleanup_type_key(r.b,decl,decl.results[0].type_name)]
                if decl.value!=nil {
                    if lit,ok:=decl.value.derived.(^ast.Proc_Lit); ok && lit.type.results!=nil && len(lit.type.results.list)>0 {
                        if direct:=body_explicit_proc_type(lit.type.results.list[0].type); direct!=nil { sig=direct }
                    }
                }
                if sig!=nil {
                    id:=cleanup_id(idx); idx.objects[id]="#runtime_proc"
                    return {id=id,signature=sig}
                }
            }
        }
    }
    return {}
}
cleanup_assign :: proc(r:^Cleanup_Reader,n:^ast.Stmt,lhs,rhs:[]^ast.Expr,declare:bool,declared_type:^ast.Expr=nil) {
    file:=r.b.catalog.entries[r.entry].file; idx:=r.b.index
    typ:=source_slice(file,declared_type)
    values:=make([]Cleanup_Value,len(lhs),r.b.scratch)
    inferred_types:=make([]string,len(lhs),r.b.scratch) if declare && typ=="" && len(lhs)==len(rhs) else nil
    declaration,_:=n.derived.(^ast.Value_Decl)
    for x,i in rhs {
        label:=""; if i<len(lhs) { label=source_slice(file,lhs[i]) }
        expected:=""; container:=Cleanup_Value{}
        if lit,ok:=x.derived.(^ast.Comp_Lit); ok && lit.type==nil && i<len(lhs) {
            if declare {
                expected=cleanup_expected_type(r.b,&r.b.catalog.entries[r.entry],typ,declared_type,r.when_scope)
                cleanup_container_type(r,&container,typ)
            } else if index,ok:=ast.unparen_expr(lhs[i]).derived.(^ast.Index_Expr); ok {
                // The literal takes its type from the element, including the
                // package where the container's element type was declared.
                _,base:=cleanup_lvalue(r,index.expr)
                if base.element_type!="" && base.type_scope!=nil {
                    expected=cleanup_expected_type(r.b,base.type_scope,base.element_type)
                    cleanup_container_type(r,&container,base.element_type,base.type_scope)
                }
            } else { _,dest:=cleanup_lvalue(r,lhs[i]); expected=CLEANUP_ALLOCATOR_TYPE if dest.allocator else dest.members; container=dest }
        }
        v:=Cleanup_Value{}
        if call,ok:=ast.unparen_expr(x).derived.(^ast.Call_Expr); ok && len(rhs)==1 && len(lhs)>1 {
            v=cleanup_call(r,call,label,values[1:])
        } else if len(rhs)==1 && len(lhs)==2 {
            v=cleanup_expr(r,x,label,expected_record=expected,expected_container=container,found=&values[1].predicate)
        } else { v=cleanup_expr(r,x,label,expected_record=expected,expected_container=container) }
        if i<len(values) { values[i]=v }
        if i<len(inferred_types) { inferred_types[i]=cleanup_overload_argument(r,x,declaration!=nil && declaration.is_mutable) }
        if label=="_" {
            if _,called:=ast.unparen_expr(x).derived.(^ast.Call_Expr); called {
                id:=v.id
                if original,ok:=r.b.copied_results[id]; ok { id=original }
                if id in idx.call_sites { idx.discarded_results[id]=id }
            }
        }
        // Snapshot a record lvalue while evaluating the RHS, before any
        // destination of a parallel assignment is written.
        if i<len(values) && cleanup_record_lvalue(x) {
            // A snapshot stored into a field or global carries the values
            // of its members as evidence for that store.
            stored:=!declare && r.names[name_of(lhs[i])]==0
            copy_event:=0
            if len(r.b.ownership.by_record[v.members])>0 && !v.pointer {
                copy_event=memory_record_evidence(r,n,.Assignment,label,v.binding)
            }
            values[i]=cleanup_record_copy(r,v,carry_contents=stored,copy_event=copy_event)
        }
    }
    if len(rhs)==1 && len(lhs)>1 && values[0].id!=0 {
        call:=rhs[0]
        for {
            #partial switch n in call.derived {
            case ^ast.Or_Return_Expr: call=n.expr; continue
            case ^ast.Paren_Expr: call=n.expr; continue
            }
            break
        }
        if c,ok:=call.derived.(^ast.Call_Expr); ok {
            invocation:=values[0].id
            if original,ok:=r.b.copied_results[invocation]; ok { invocation=original }
            if at,indirect:=r.b.indirect_at[location(c)]; indirect {
                for i in 1..<len(lhs) {
                    id:=cleanup_id(idx); append(&idx.indirect[at].results,id)
                    values[i]=cleanup_callable_result(r,idx.indirect[at].signature,i,id)
                    if values[i].signature!=nil { cleanup_open_callable(r.b,idx.indirect[at].call,id) }
                }
            } else if target,known:=cleanup_project_call(r.b,c,cleanup_reader_callee(r,c.expr)); known {
                results:=r.b.procs[target].results
                for i in 1..<min(len(lhs),len(results)) {
                    id:=cleanup_id(idx); cleanup_link(idx,results[i],id,-invocation); values[i]={id=id}
                    callee:=&r.b.catalog.entries[target]; result_type:=callee.results[i].type_name
                    if borrow_type(result_type) { idx.borrow_calls[id]={invocation,results[i]} }
                    cleanup_container_type(r,&values[i],result_type,callee)
                    if key:=cleanup_type_key(r.b,callee,result_type); r.b.types[key] {
                        values[i].members=key; values[i].pointer=strings.has_prefix(result_type,"^")
                    }
                }
            }
            if _,project_call:=idx.call_sites[invocation]; project_call {
                extra:=idx.additional_results[invocation]
                for i in 1..<len(lhs) {
                    if values[i].id==0 { continue }
                    id:=values[i].id; name:=source_slice(file,lhs[i])
                    append(&extra,id); idx.call_result_names[id]=name
                    if name=="_" { idx.discarded_results[id]=invocation }
                }
                idx.additional_results[invocation]=extra
            }
        }
    }
    growable:=declare && cleanup_growable_type(typ)
    for x,i in lhs {
        name:=source_slice(file,x); if name=="_" { continue }
        v:=values[i]
        if i>0 && len(rhs)==1 && len(lhs)>1 { v=cleanup_copy_result(r,v) }
        // Give a local of a project record type (x := new(T), x: T, a call
        // returning ^T) its type, so its fields use the type's field slots.
        if declare && v.members=="" {
            type_name:=typ
            if type_name=="" && i<len(rhs) { type_name=cleanup_value_type(r,rhs[i]) }
            if type_name!="" {
                if key:=cleanup_type_key(r.b,&r.b.catalog.entries[r.entry],type_name); r.b.types[key] {
                    v.members=key; v.pointer=strings.has_prefix(type_name,"^")
                }
            }
        }
        if declare && typ!="" { cleanup_container_type(r,&v,typ) }
        if growable || declare && (v.is_map || v.dynamic_array && !v.pointer) {
            if i>=len(rhs) || name_of(rhs[i])=="nil" { v.empty=true }
            else if lit,ok:=rhs[i].derived.(^ast.Comp_Lit); ok && len(lit.elems)==0 { v.empty=true }
        }
        switch cleanup_implicit_context_field(x) {
        case "allocator":
            r.ambient=v.id if v.id!=0 else cleanup_id(idx)
            allocator_event(r,.Override,memory_source_site(r,n,"context.allocator",0),r.ambient)
            continue
        case "temp_allocator":
            r.temp=v.id if v.id!=0 else cleanup_id(idx)
            allocator_event(r,.Override,memory_source_site(r,n,"context.temp_allocator",0),r.temp)
            continue
        }
        if _,implicit:=ast.unparen_expr(x).derived.(^ast.Implicit); implicit {
            r.context_values=cleanup_context_fields(r,v)
            allocator_event(r,.Override,memory_source_site(r,n,"context.allocator",0),r.ambient)
            allocator_event(r,.Override,memory_source_site(r,n,"context.temp_allocator",0),r.temp)
            continue
        }
        // m[k] = v stores v in the container. The first insert into a zero
        // map allocates with the context allocator.
        if index,ok:=x.derived.(^ast.Index_Expr); ok {
            slot,base:=cleanup_lvalue(r,index.expr)
            if base.dynamic_array || base.backing!=0 || base.id==0 { base=cleanup_expr(r,index.expr) }
            cleanup_backing_access(r,x,base)
            if !base.is_map && !base.dynamic_array { cleanup_dereference(r,x,base) }
            key:=cleanup_expr(r,index.index)
            if base.container_address!=nil {
                if cell:=borrow_array_address(r,nil,base,key.integer); cell!=nil {
                    container_array_set(r,n,cell.expr,name,cell.slot,r.values[cell.slot].value,cell.key,v)
                    continue
                }
            }
            if len(base.fixed_elements)>0 {
                element:=cleanup_element(r,base,source=x,index=key.integer)
                cleanup_record_members(r,element.id,element.members,v.id,false)
                continue
            }
            base=cleanup_grow_container(r,n,index.expr,slot,base)
            if base.is_map { container_map_edit(r,n,index.expr,name,slot,base,key,v,false); continue }
            if base.dynamic_array || cleanup_pointer_array(base) { container_array_set(r,n,index.expr,name,slot,base,key,v); continue }
            persistent:=base.shared || r.values[slot].persistent
            into:=cleanup_field_write(r,index.expr)
            if into==0 { into=base.id }
            cleanup_store_element(r,n,name,slot,into,v,persistent)
            continue
        }
        receiver:Cleanup_Value
        if selector,ok:=x.derived.(^ast.Selector_Expr); ok {
            if _,selected:=borrow_soa_field(r,x,selector,false); selected { continue }
            receiver=cleanup_expr(r,selector.expr)
            if i<len(rhs) && (selector.field.name=="bad_free_callback" || selector.field.name=="clear_on_free_all") {
                allocator_tracker_setting(r,n,receiver,selector.field.name,rhs[i],v.predicate)
            }
            if receiver.pointer { cleanup_dereference(r,x,receiver) }
        }
        slot,previous:=cleanup_lvalue(r,x,&receiver)
        if declare && typ=="int" && i>=len(rhs) { v.integer={0,true} }
        v.narrow_integer=typ!="" && typ!="int" if declare else previous.narrow_integer
        if v.narrow_integer { v.integer={}; v.integer_choice={} }
        if deref,ok:=ast.unparen_expr(x).derived.(^ast.Deref_Expr); ok {
            _,address:=cleanup_lvalue(r,deref.expr)
            if cell:=address.container_address; cell!=nil && cell.slot!=0 {
                current:=r.values[cell.slot].value
                if container_backing(idx,current.id)==cell.storage {
                    cleanup_backing_access(r,x,address)
                    if current.is_map { container_map_edit(r,n,cell.expr,name,cell.slot,current,cell.key,v,false) }
                    else { container_array_set(r,n,cell.expr,name,cell.slot,current,cell.key,v) }
                    continue
                }
            }
            if address.descriptor_slot==0 && (address.alias_slot!=0 || len(address.alias_targets)>0) {
                cleanup_backing_access(r,x,address)
                if v.id==0 { v.id=cleanup_id(idx) }
                site:=cleanup_site(r,n,name)
                v.binding=memory_add_evidence(idx,.Assignment,site)
                if address.alias_slot!=0 { borrow_write_slot(r,{address.alias_slot,address.alias_field,GUARD_TRUE},v,site) }
                else { for target in address.alias_targets { borrow_write_slot(r,target,v,site) } }
                append(&idx.local_bindings,[2]int{v.id,v.binding})
                continue
            }
            if member:=address.ownership_address; member!=nil {
                if v.id==0 { v.id=cleanup_id(idx) }
                site:=cleanup_site(r,n,name)
                field:=cleanup_field_node(r,member.base,member.record,member.name,true,true)
                cleanup_link(idx,v.id,field,evidence=memory_add_evidence(idx,.Field_Store,site))
                ownership_write(r,member.base,member.record,member.name,v,site)
                continue
            }
            if address.descriptor_slot!=0 {
                // The destination is the descriptor itself. A copy of its old
                // value still refers to the old backing after this assignment.
                _=cleanup_expr(r,deref.expr)
                if v.id==0 {
                    v=previous; v.id=cleanup_id(idx)
                    v.empty=i<len(rhs) && name_of(ast.unparen_expr(rhs[i]))=="nil"
                }
                binding:=r.values[slot]; binding.value=v; r.values[slot]=binding
                if v.empty { r.b.zero_arrays[v.id]=true }
                if field,ok:=r.b.descriptor_fields[slot]; ok {
                    cleanup_link(idx,v.id,cleanup_field_node(r,field.base,field.record,field.name,true,true))
                }
                info:=&r.b.procs[r.entry]
                for param,j in info.params {
                    if param!=address.id { continue }
                    out:=info.outs[j]; cleanup_link(idx,v.id,out)
                    prior:=r.b.descriptor_writes[out] if out in r.b.descriptor_writes else GUARD_FALSE
                    guard:=r.guard
                    if v.id==r.b.descriptor_inputs[param] { r.b.descriptor_writes[out]=cleanup_and(&idx.conditions,prior,-guard) }
                    else { r.b.descriptor_writes[out]=cleanup_or(&idx.conditions,prior,guard) }
                    break
                }
                continue
            }
        }
        if declare {
            if sig:=cleanup_signature(r.b,&r.b.catalog.entries[r.entry],declared_type); sig!=nil { v.signature=sig }
        } else if previous.signature!=nil { v.signature=previous.signature }
        if (previous.is_map || previous.dynamic_array && !previous.pointer) && !declare && i<len(rhs) && name_of(rhs[i])=="nil" {
            v=previous; v.id=0; v.empty=true; v.growth_allocator=0
        }
        owner:=cleanup_owner_slot(r,x)
        persistent:=!declare && owner==0 && slot!=0
        typed_field:=false
        if !declare && len(previous.fixed_elements)>0 && !previous.pointer {
            cleanup_fixed_array_copy(r,previous,v)
            continue
        }
        if !declare && previous.id!=0 && !previous.pointer && r.b.owns[previous.members] {
            cleanup_record_members(r,previous.id,previous.members,v.id,false)
            // Updates use the existing address, including aliases to a local.
            if name_of(x)!="" {
                if persistent { append(&idx.stores,Cleanup_Access{cleanup_site(r,n,name),v.id,slot,false,0,.Value}) }
                continue
            }
            if deref,ok:=x.derived.(^ast.Deref_Expr); ok {
                _,address:=cleanup_lvalue(r,deref.expr); cleanup_dereference(r,x,address); continue
            }
            if _,field:=x.derived.(^ast.Selector_Expr); field {
                if previous.shared || persistent { append(&idx.stores,Cleanup_Access{cleanup_site(r,n,name),v.id,slot,false,0,.Value}) }
                continue
            }
        }
        if _,ok:=x.derived.(^ast.Selector_Expr); ok {
            persistent=persistent || receiver.shared
            typed_field=cleanup_typed(receiver)
            if receiver.pointer { cleanup_backing_access(r,x,receiver) }
        } else if !declare && name_of(x)=="" {
            _=cleanup_expr(r,x)
            // p^ = v writes into what p points to. Through a parameter that is
            // the caller's argument; otherwise the pointer's own value.
            if deref,ok:=x.derived.(^ast.Deref_Expr); ok {
                target:=cleanup_expr(r,deref.expr,"",false)
                info:=&r.b.procs[r.entry]
                for param,j in info.params {
                    if param!=target.id { continue }
                    target.id=info.outs[j]
                    pred:=v.predicate
                    if previous,ok:=r.b.ownership.out_flags[target.id]; ok && previous!=pred { pred=GUARD_UNKNOWN }
                    r.b.ownership.out_flags[target.id]=pred
                    prior,seen:=r.b.out_writes[target.id]; if !seen { prior=GUARD_FALSE }
                    r.b.out_writes[target.id]=cleanup_or(&idx.conditions,prior,r.guard)
                    if v.id==0 { v.id=cleanup_id(idx) }
                    break
                }
                cleanup_link(idx,v.id,target.id,evidence=memory_guard_evidence(r,v.binding,r.guard))
            }
        }
        if declare {
            // Keep a hoisted constant group attached to this declaration's slot.
            group:=r.b.local_groups[r.names[name]]
            slot=cleanup_id(idx); r.names[name]=slot; owner=0
            if i<len(rhs) && group.expr==rhs[i] { r.b.local_groups[slot]=group }
            if typ!="" {
                if t:=cleanup_overload_type(r.b,&r.b.catalog.entries[r.entry],typ,r.when_scope); t!="" { r.b.slot_types[slot]=t }
            } else if i<len(inferred_types) && inferred_types[i]!="" { r.b.slot_types[slot]=inferred_types[i] }
        }
        if slot==0 { continue }
        if declare && cleanup_optional_context(r.b,&r.b.catalog.entries[r.entry],typ) { r.b.optional_contexts[slot]=true }
        if r.b.optional_contexts[slot] && (declare && len(rhs)==0 || i<len(rhs) && name_of(ast.unparen_expr(rhs[i]))=="nil") {
            v={id=r.b.absent_context}
        }
        if v.id==0 {
            v.id=cleanup_id(idx)
            if declare && i>=len(rhs) && !v.pointer {
                if r.b.owns[v.members] { cleanup_record_members(r,v.id,v.members) }
                else { cleanup_fixed_array(r,&v) }
            }
        }
        if i<len(rhs) && v.pointer && v.backing_borrow==0 && v.descriptor_slot==0 {
            if _,copy_pointer:=ast.unparen_expr(rhs[i]).derived.(^ast.Ident); copy_pointer && name_of(rhs[i])!="nil" {
                // Keep the pointer value for existing alias and call analyses.
                // Copying an address records a borrow only when it is accessed.
                base:=v; borrow_from(r,n,&v,base,borrow_storage(r,base)); v.backing=base.backing
                idx.backing_borrows[v.backing_borrow-1].binding=base.binding
                idx.backing_borrows[v.backing_borrow-1].copy_only=true
            }
        }
        site:=cleanup_site(r,n,name)
        site.binding=v.binding
        if declare && r.unwind!=nil { r.b.local_scopes[slot]={r.unwind.scope_id,site} }
        if !declare && r.names[name]==slot && previous.id!=v.id && idx.paths[site.path].iteration!=0 {
            aliased:=false
            for other,binding in r.values {
                if other!=slot && (binding.value.id==previous.id || binding.value.backing==previous.id) { aliased=true; break }
            }
            if !aliased { append(&idx.loop_replacements,Loop_Replacement{previous.id,v.id,site}) }
        }
        target:=cleanup_field_write(r,x,true,&receiver)
        kind:=Memory_Evidence_Kind.Field_Store if typed_field || persistent else .Assignment
        v.binding=memory_add_evidence(idx,kind,site)
        if kind==.Assignment { append(&idx.local_bindings,[2]int{v.id,v.binding}) }
        if target==0 { target=slot }
        if persistent {
            append(&idx.stores,Cleanup_Access{site,v.id,slot,false,0,.Value})
            cleanup_link(idx,v.id,target,evidence=v.binding)
        } else if typed_field {
            // Local fields participate in the live snapshot. Only a store
            // through a persistent receiver belongs in the owner inventory.
            cleanup_link(idx,v.id,target,evidence=v.binding)
        }
        if typed_field { memory_note_field_write(r,slot,v,site,cleared=i<len(rhs) && name_of(rhs[i])=="nil",dest=x) }
        if target!=slot {
            if selector,ok:=x.derived.(^ast.Selector_Expr); ok { ownership_write(r,receiver.id,receiver.members,selector.field.name,v,site) }
        }
        r.values[slot]={v,site,owner,persistent}
        if v.dynamic_array && v.empty { r.b.zero_arrays[v.id]=true }
    }
}
// Slot traversal allocates dense IDs and predicate variables. Map iteration
// order would change later evidence IDs even with identical source.
cleanup_ordered_slots :: proc(values:map[int]$T,allocator:mem.Allocator)->[]int {
    ids:=make([]int,len(values),allocator)
    i:=0
    for id in values { ids[i]=id; i+=1 }
    slice.sort(ids)
    return ids
}

cleanup_join :: proc(r,a,b:^Cleanup_Reader) {
    r.cursor=a.cursor; r.epoch=a.epoch
    if a.cursor!=b.cursor {
        cleanup_field_event(r,.Join,b.cursor)
        events:=r.b.field_events[r.entry]; events[r.cursor-1].guards={a.guard,b.guard}
    }
    if a.terminated && b.terminated {
        // Code after a loop still runs when either arm only left the loop.
        r.terminated=true; r.exit=b.exit if a.exit<0 else a.exit; return
    }
    if a.terminated { cleanup_child_done(r,b); return }
    if b.terminated { cleanup_child_done(r,a); return }
    r.guard=loop_widen_guard(r,cleanup_or(&r.b.index.conditions,a.guard,b.guard))
    for side in ([2]^Cleanup_Reader{a,b}) {
        for k in cleanup_ordered_slots(side.values,r.b.scratch) {
            binding:=side.values[k]
            if _,visited:=a.values[k]; side==b && visited { continue }
            if !cleanup_visible(r,k,binding) { continue }
            va,oca:=a.values[k]; vb,ocb:=b.values[k]
            left:=va.value.id if oca else k; right:=vb.value.id if ocb else k
            v:=binding
            if va.value.displacement!=vb.value.displacement { v.value.displacement=.Unknown }
            if va.value.key_source!=vb.value.key_source { v.value.key_source=0 }
            if va.value.static_storage!=vb.value.static_storage { v.value.static_storage=0 }
            if va.value.container_address!=vb.value.container_address { v.value.container_address=nil }
            if va.value.alias_slot!=vb.value.alias_slot { v.value.alias_slot=0 }
            if va.value.container_slot!=vb.value.container_slot { v.value.container_slot=0 }
            if va.value.stack_slot!=vb.value.stack_slot { v.value.stack_slot=0 }
            if va.value.inactive_source!=vb.value.inactive_source { v.value.inactive_source=0 }
            if va.value.ownership_address!=vb.value.ownership_address { v.value.ownership_address=nil }
            if va.value.integer_choice!=vb.value.integer_choice { v.value.integer_choice={} }
            if va.value.integer!=vb.value.integer {
                v.value.integer={}; v.value.integer_choice={va.value.integer,vb.value.integer,a.guard}
            }
            if va.value.range_visit!=vb.value.range_visit { v.value.range_visit=0 }
            if va.value.id!=vb.value.id { v.value.fixed_elements=nil }
            if va.value.fixed_length!=vb.value.fixed_length { v.value.fixed_length={} }
            if va.value.predicate!=vb.value.predicate {
                c:=&r.b.index.conditions
                v.value.predicate=loop_widen_guard(r,cleanup_or(c,cleanup_and(c,a.guard,va.value.predicate),cleanup_and(c,b.guard,vb.value.predicate)))
            }
            if left!=right {
                v.value.id=cleanup_id(r.b.index)
                cleanup_link(r.b.index,left,v.value.id,path=a.path,evidence=memory_guard_evidence(a,va.value.binding,a.guard))
                cleanup_link(r.b.index,right,v.value.id,path=b.path,evidence=memory_guard_evidence(b,vb.value.binding,b.guard))
                v.value.binding=0
                r.b.index.loop_choices[v.value.id]={{left,right},{a.guard,b.guard}}
                if !r.joining_loop { r.b.index.selections[v.value.id]=.Statement }
                container_join(r,v.value.id,va.value,vb.value,{a.guard,b.guard})
                cleanup_join_backing(r,&v.value,a,va.value,b,vb.value,{a.guard,b.guard})
            }
            borrow_join(r,&v.value,va.value,vb.value,{a.guard,b.guard})
            r.values[k]=v
        }
    }
}
cleanup_arm_exit :: proc(r:^Cleanup_Reader,arm:^ast.Stmt) {
    if arm==nil || r.guard==GUARD_FALSE { return }
    loc:=location(arm)
    previous,seen:=r.b.index.returning_arms[loc]
    r.b.index.returning_arms[loc]=(!seen || previous) && r.terminated && r.exit<0
}
cleanup_branches :: proc(r:^Cleanup_Reader,yes,no:^ast.Stmt,condition:=GUARD_UNKNOWN,expr:^ast.Expr=nil) {
    fork:=cleanup_id(r.b.index); a:=cleanup_child(r); b:=cleanup_child(r)
    a.path=cleanup_path(r,fork,1); b.path=cleanup_path(r,fork,2)
    if expr!=nil {
        text:=source_slice(r.b.catalog.entries[r.entry].file,expr)
        site:=memory_source_site(r,expr,text,0)
        r.b.index.type_memory.conditions[a.path]=site
        site.label=fmt.aprintf("!(%s)",text)
        r.b.index.type_memory.conditions[b.path]=site
    }
    c:=&r.b.index.conditions
    test:=condition if condition!=GUARD_UNKNOWN else cleanup_decision(c,fork,GUARD_FALSE,GUARD_TRUE)
    r.b.index.paths[a.path].test=test; r.b.index.paths[b.path].test= -test
    a.guard=cleanup_and(c,r.guard,test); b.guard=cleanup_and(c,r.guard,-test)
    if a.guard!=GUARD_FALSE { cleanup_statement(&a,yes) }
    if b.guard!=GUARD_FALSE { cleanup_statement(&b,no) }
    cleanup_arm_exit(&a,yes); cleanup_arm_exit(&b,no)
    if a.terminated { r.b.index.exits[a.path]=a.exit }
    if b.terminated { r.b.index.exits[b.path]=b.exit }
    if a.guard==GUARD_FALSE { cleanup_child_done(r,&b); return }
    if b.guard==GUARD_FALSE { cleanup_child_done(r,&a); return }
    cleanup_join(r,&a,&b)
}
// Carry the state at an actual exit to the next lexical scope with pending
// work. Each registration sees only exits after it. The defer reads names
// and the implicit context in its own scope, including writes by inner defers.
cleanup_queue_exit :: proc(r:^Cleanup_Reader,frame:^Cleanup_Unwind,target:int) {
    path:=cleanup_exit_path(target)
    for f:=frame;f!=nil;f=f.parent {
        if target!= -1 && !cleanup_dominates(r.b.index,path,f.reader.path) { break }
        count:=len(f.actions)
        if count==0 { cleanup_async_scope_end(r,f); continue }
        state:=cleanup_child(f.reader)
        cleanup_child_done(&state,r)
        state.terminated=false; state.exit=0
        cleanup_add_exit(f,Cleanup_Block_Exit{target,count,state})
        return
    }
    if target== -1 { cleanup_field_event(r,.Exit,0); return }
    for control:=r.control;control!=nil;control=control.parent {
        if control.path!=path { continue }
        states:=&control.breaks if target>0 else &control.continues
        if states^==nil { states^=new(Cleanup_Reader,r.b.scratch); states^^=cleanup_child(r) }
        else { merged:=cleanup_child(states^); cleanup_join(&merged,states^,r); states^^=merged }
        return
    }
}

cleanup_resume :: proc(r,arrived:^Cleanup_Reader) {
    if arrived==nil { return }
    if r.terminated || r.guard==GUARD_FALSE { cleanup_child_done(r,arrived); return }
    continuing:=cleanup_child(r)
    cleanup_join(r,&continuing,arrived)
}

cleanup_exit_path :: proc(target:int) -> int { return -target-1 if target< -1 else target }
// -1 is return, positive paths break, and -(path+1) continues at the post.
cleanup_branch_target :: proc(r:^Cleanup_Reader,continuing:bool,label:string) -> int {
    for t:=r.control;t!=nil;t=t.parent {
        if label!="" && t.label!=label { continue }
        if !t.loop && (continuing || label=="" && !t.is_switch) { continue }
        return -(t.path+1) if continuing else t.path
    }
    return 0
}

cleanup_optional_exit :: proc(r:^Cleanup_Reader,target:int) {
    c:=&r.b.index.conditions
    passed:=cleanup_decision(c,cleanup_id(r.b.index),GUARD_FALSE,GUARD_TRUE)
    failed:=r^; failed.guard=cleanup_and(c,r.guard,-passed)
    cleanup_queue_exit(&failed,r.unwind,target)
    r.guard=cleanup_and(c,r.guard,passed)
}

cleanup_add_exit :: proc(frame:^Cleanup_Unwind,leaving:Cleanup_Block_Exit) {
    for &prior in frame.exits {
        if prior.count!=leaving.count || prior.target!=leaving.target || prior.state.context_values!=leaving.state.context_values { continue }
        // A conditional cleanup may select a different pointer or allocator
        // at each exit. Keep its data paired with the guard that selected it.
        if !cleanup_same_defer_inputs(frame,prior,leaving) { continue }
        merged:=cleanup_child(&prior.state)
        state:=leaving.state
        cleanup_join(&merged,&prior.state,&state)
        if len(state.returning)>0 {
            ids:=make([dynamic]int,0,len(prior.state.returning)+len(state.returning),merged.b.work)
            append(&ids,..prior.state.returning); for id in state.returning { memory_append_unique(&ids,id) }
            merged.returning=ids[:]
        }
        prior.state=merged
        return
    }
    append(&frame.exits,leaving)
}

cleanup_same_defer_inputs :: proc(frame:^Cleanup_Unwind,prior,leaving:Cleanup_Block_Exit) -> bool {
    for f:=frame;f!=nil;f=f.parent {
        if leaving.target!= -1 && !cleanup_dominates(f.reader.b.index,cleanup_exit_path(leaving.target),f.reader.path) { break }
        count:=leaving.count if f==frame else len(f.actions)
        for action in f.actions[:count] {
            for _,slot in action.names {
                a:=prior.state.values[slot].value; b:=leaving.state.values[slot].value
                if a.id!=b.id && (a.predicate==GUARD_UNKNOWN || b.predicate==GUARD_UNKNOWN) { return false }
            }
        }
    }
    return true
}

cleanup_register_defer :: proc(r:^Cleanup_Reader,stmt:^ast.Stmt) {
    State :: struct { reader:^Cleanup_Reader, names:map[string]int }
    state:=State{r,make(map[string]int,r.b.scratch)}
    visitor:=ast.Visitor{data=&state,visit=proc(v:^ast.Visitor,node:^ast.Node)->^ast.Visitor {
        if node==nil { return nil }
        if id,ok:=node.derived.(^ast.Ident); ok {
            state:=cast(^State)v.data
            if slot:=state.reader.names[id.name]; slot!=0 { state.names[id.name]=slot }
        }
        return v
    }}
    ast.walk(&visitor,stmt)
    append(&r.unwind.actions,Cleanup_Defer{stmt=stmt,guard=r.guard,names=state.names,registration=cleanup_id(r.b.index)})
}

cleanup_run_defer :: proc(r:^Cleanup_Reader,action:Cleanup_Defer) {
    guard,names:=r.guard,r.names
    r.guard=cleanup_and(&r.b.index.conditions,guard,action.guard)
    defer { r.guard=guard; r.names=names }
    if r.guard==GUARD_FALSE { return }
    r.deferred=true
    if action.stmt!=nil {
        previous:=r.defer_run; r.defer_run={action.registration,cleanup_id(r.b.index)}
        r.names=action.names; cleanup_statement(r,action.stmt); r.defer_run=previous
        return
    }
    site:=action.mark
    r.order^+=1; site.order=r.order^; site.deferred=true; site.guard=r.guard
    invalidation_snapshot(r,site)
    append(&r.b.index.resets,Cleanup_Reset{site=site,arena=action.arena,bindings=cleanup_snapshot(r),scoped=true,since=action.mark.order,default_temp_only=true,implicit_guard=true,conditional_guard=action.conditional_guard})
}

cleanup_block :: proc(r:^Cleanup_Reader,stmts:[]^ast.Stmt,extent:^ast.Stmt) {
    child:=cleanup_child(r)
    frame:=Cleanup_Unwind{parent=r.unwind,reader=&child,actions=make([dynamic]Cleanup_Defer,r.b.scratch),exits=make([dynamic]Cleanup_Block_Exit,r.b.scratch)}
    r.b.next_scope+=1; frame.scope_id=r.b.next_scope; frame.extent=extent
    child.unwind=&frame
    if frame.parent==nil {
        for result in r.b.catalog.entries[r.entry].results {
            if slot:=child.names[result.name]; slot!=0 { r.b.local_scopes[slot]={frame.scope_id,child.values[slot].site} }
        }
    }
    scope:=child.when_scope
    bindings:=len(scope.bindings); frames:=len(scope.frames); parent:=body_child_frame(scope,0)
    defer { resize(&scope.bindings,bindings); resize(&scope.frames,frames); scope.frame=parent }
    cleanup_block_statements(&child,stmts)
    if !child.terminated {
        if frame.parent==nil { cleanup_queue_exit(&child,&frame,-1) }
        else {
            for i:=len(frame.actions)-1;i>=0;i-=1 { cleanup_run_defer(&child,frame.actions[i]) }
            cleanup_async_scope_end(&child,&frame)
        }
    }
    // Exits taken before a later registration join at the next older defer.
    for count:=len(frame.actions);count>0;count-=1 {
        for i:=len(frame.exits)-1;i>=0;i-=1 {
            if frame.exits[i].count!=count { continue }
            leaving:=frame.exits[i]; unordered_remove(&frame.exits,i)
            leaving.count-=1
            cleanup_run_defer(&leaving.state,frame.actions[leaving.count])
            cleanup_add_exit(&frame,leaving)
        }
    }
    for &leaving in frame.exits {
        cleanup_async_scope_end(&leaving.state,&frame)
        cleanup_queue_exit(&leaving.state,frame.parent,leaving.target)
        if child.terminated && child.exit==cleanup_exit_path(leaving.target) {
            cleanup_child_done(&child,&leaving.state); child.terminated=true; child.exit=cleanup_exit_path(leaving.target)
        }
    }
    allocator_scope_exit(r,&child,extent)
    cleanup_child_done(r,&child)
}
// Odin splices a selected when arm into this lexical block. Its declarations
// and defers share the lifetime of the enclosing statements.
cleanup_block_statements :: proc(r:^Cleanup_Reader,stmts:[]^ast.Stmt) {
    cleanup_block_constants(r,stmts)
    for stmt in stmts {
        if cleanup_stopping(r.b.index) { return }
        arm:=stmt
        for arm!=nil {
            n,ok:=arm.derived.(^ast.When_Stmt); if !ok { break }
            choice:=body_when_choice(r.when_scope,n.cond); if choice==.Unknown { break }
            arm=n.body if choice==.Yes else n.else_stmt
        }
        if arm==nil { continue }
        if block,ok:=arm.derived.(^ast.Block_Stmt); ok && arm!=stmt { cleanup_block_statements(r,block.stmts) }
        else if d,ok:=arm.derived.(^ast.Defer_Stmt); ok { cleanup_register_defer(r,d.stmt) }
        else { cleanup_statement(r,arm) }
        if r.terminated { break }
    }
}
cleanup_cases :: proc(r:^Cleanup_Reader,body:^ast.Stmt,tag:=GUARD_UNKNOWN,label:="") {
    block,ok:=body.derived.(^ast.Block_Stmt); if !ok { return }
    fork:=cleanup_id(r.b.index)
    joined:=cleanup_child(r); joined.terminated=true; joined.exit= -1
    has_default:=false
    c:=&r.b.index.conditions; remaining:=r.guard
    guards:=make([]Cleanup_Predicate,len(block.stmts),r.b.scratch)
    for stmt,i in block.stmts {
        arm,ok:=stmt.derived.(^ast.Case_Clause); if !ok || len(arm.list)==0 { continue }
        match:=GUARD_FALSE
        for x in arm.list {
            item:=cleanup_expr(r,x).predicate
            equal:=cleanup_or(c,cleanup_and(c,tag,item),cleanup_and(c,-tag,-item))
            if equal==GUARD_UNKNOWN { equal=cleanup_decision(c,cleanup_id(r.b.index),GUARD_FALSE,GUARD_TRUE) }
            match=cleanup_or(c,match,equal)
        }
        guards[i]=cleanup_and(c,remaining,match); remaining=cleanup_and(c,remaining,-match)
    }
    for stmt,i in block.stmts {
        arm,is_case:=stmt.derived.(^ast.Case_Clause); if !is_case { continue }
        child:=cleanup_child(r); child.path=cleanup_path(r,fork,i+1)
        control:=Cleanup_Control{parent=r.control,path=child.path,label=label,is_switch=true}; child.control=&control
        child.guard=guards[i]
        if len(arm.list)==0 { has_default=true; child.guard=remaining }
        if child.guard==GUARD_FALSE { continue }
        cleanup_block(&child,arm.body,arm)
        cleanup_arm_exit(&child,stmt)
        if child.terminated { r.b.index.exits[child.path]=child.exit }
        cleanup_resume(&child,control.breaks)
        next:=cleanup_child(r); cleanup_join(&next,&joined,&child); joined=next
    }
    if !has_default && remaining!=GUARD_FALSE {
        skipped:=cleanup_child(r); skipped.guard=remaining
        cleanup_join(r,&joined,&skipped)
    } else { cleanup_child_done(r,&joined) }
}
cleanup_statement :: proc(r:^Cleanup_Reader,s:^ast.Stmt) {
    if s==nil { return }
    #partial switch n in s.derived {
    case ^ast.Block_Stmt:
        if n.label==nil { cleanup_block(r,n.stmts,n); return }
        child:=cleanup_child(r); child.path=cleanup_path(r,cleanup_id(r.b.index),1)
        control:=Cleanup_Control{parent=r.control,path=child.path,label=name_of(n.label)}; child.control=&control
        cleanup_block(&child,n.stmts,n); cleanup_resume(&child,control.breaks); cleanup_child_done(r,&child)
    case ^ast.Value_Decl: cleanup_assign(r,s,n.names,n.values,true,n.type)
    case ^ast.Assign_Stmt:
        if n.op.text=="=" { cleanup_assign(r,s,n.lhs,n.rhs,false) } else {
            cleanup_children(r,s)
            if len(n.lhs)==1 && len(n.rhs)==1 {
                slot:=r.names[name_of(n.lhs[0])]
                if slot!=0 {
                    b:=r.values[slot]; rhs:=loop_operand(r,n.rhs[0])
                    b.value.integer_choice={}
                    b.value.integer=loop_integer_binary(strings.trim_suffix(n.op.text,"="),b.value.integer,rhs).integer
                    r.values[slot]=b
                }
            }
        }
    case ^ast.Expr_Stmt: _=cleanup_expr(r,n.expr)
    case ^ast.If_Stmt:
        child:=cleanup_child(r)
        control:=Cleanup_Control{parent=r.control,label=name_of(n.label)}
        if n.label!=nil { child.path=cleanup_path(r,cleanup_id(r.b.index),1); control.path=child.path; child.control=&control }
        cleanup_statement(&child,n.init); condition:=cleanup_expr(&child,n.cond)
        if iteration:=r.b.index.paths[r.path].iteration; iteration!=0 {
            choice:=Body_When_Choice.Unknown
            if condition.predicate==GUARD_TRUE { choice=.Yes }
            if condition.predicate==GUARD_FALSE { choice=.No }
            r.b.index.iteration_conditions[{location(s),iteration}]=choice
        }
        cleanup_branches(&child,n.body,n.else_stmt,condition=condition.predicate,expr=n.cond)
        cleanup_resume(&child,control.breaks); cleanup_child_done(r,&child)
    case ^ast.When_Stmt:
        switch body_when_choice(r.when_scope,n.cond) {
        case .Yes: cleanup_statement(r,n.body)
        case .No: cleanup_statement(r,n.else_stmt)
        case .Unknown: cleanup_branches(r,n.body,n.else_stmt,condition=cleanup_expr(r,n.cond).predicate,expr=n.cond)
        }
    case ^ast.Switch_Stmt:
        child:=cleanup_child(r); cleanup_statement(&child,n.init); tag:=cleanup_expr(&child,n.cond).predicate
        if n.cond==nil { tag=GUARD_TRUE }
        cleanup_cases(&child,n.body,tag,name_of(n.label)); cleanup_child_done(r,&child)
    case ^ast.Type_Switch_Stmt:
        child:=cleanup_child(r); cleanup_statement(&child,n.tag)
        cleanup_cases(&child,n.body,label=name_of(n.label)); cleanup_child_done(r,&child)
    case ^ast.For_Stmt:
        cleanup_loop(r,s,n.init,n.cond,n.post,n.body,name_of(n.label),nil)
    case ^ast.Range_Stmt:
        cleanup_loop(r,s,n.init,n.expr,nil,n.body,name_of(n.label),n)
    case ^ast.Return_Stmt:
        results:=r.b.procs[r.entry].results
        entry:=&r.b.catalog.entries[r.entry]
        r.returning=nil
        capture:=len(entry.results)>0 && r.b.owns[cleanup_type_key(r.b,entry,entry.results[0].type_name)]
        for x,i in n.results {
            record:=""; container:=Cleanup_Value{}
            if lit,ok:=ast.unparen_expr(x).derived.(^ast.Comp_Lit); ok && lit.type==nil && i<len(entry.results) {
                typ:=entry.results[i].type_name
                record=cleanup_expected_type(r.b,entry,typ); cleanup_container_type(r,&container,typ,entry)
            }
            v:=cleanup_expr(r,x,expected_record=record,expected_container=container)
            if v.id==0 && i<len(entry.results) && strings.has_prefix(entry.results[i].type_name,"^") &&
               name_of(ast.unparen_expr(x))!="nil" {
                // An opaque pointer result is still an alternative to any
                // formal returned by another arm of the same procedure.
                v.id=cleanup_id(r.b.index); v.pointer=true
            }
            if i<len(results) {
                returning:=memory_record_evidence(r,n,.Return,entry.results[i].name,v.binding)
                if i==0 && capture { r.returning=make([]int,1,r.b.work); r.returning[0]=returning }
                if borrow_type(entry.results[i].type_name) { borrow_return(r,results[i],v,r.b.index.evidence[returning-1].site) }
                ownership_returns(r,v,r.b.index.evidence[returning-1].site)
                v=cleanup_record_copy(r,v,carry_contents=true,transfer=returning)
                if v.displacement!=.Base { r.b.return_offsets[returning]=v.displacement }
                cleanup_link(r.b.index,v.id,results[i],evidence=returning)
                if !v.pointer && r.b.owns[v.members] { r.b.index.record_results[results[i]]=true }
            }
        }
        if len(n.results)==0 {
            // A bare return returns the named results' current values.
            for res,i in entry.results {
                if i>=len(results) || body_unnamed_result(res.name) { continue }
                if slot:=r.names[res.name]; slot!=0 {
                    value:=slot; returning:=memory_record_evidence(r,n,.Return,res.name,r.values[slot].value.binding)
                    if borrow_type(res.type_name) { borrow_return(r,results[i],r.values[slot].value,r.b.index.evidence[returning-1].site) }
                    if i==0 && capture { r.returning=make([]int,1,r.b.work); r.returning[0]=returning }
                    if binding,ok:=r.values[slot]; ok {
                        if binding.value.displacement!=.Base { r.b.return_offsets[returning]=binding.value.displacement }
                        ownership_returns(r,binding.value,r.b.index.evidence[returning-1].site)
                        v:=cleanup_record_copy(r,binding.value,carry_contents=true,transfer=returning); value=v.id
                        if !v.pointer && r.b.owns[v.members] { r.b.index.record_results[results[i]]=true }
                    }
                    cleanup_link(r.b.index,value,results[i],evidence=returning)
                }
            }
        }
        cleanup_queue_exit(r,r.unwind,-1)
        r.terminated=true; r.exit= -1
    case ^ast.Branch_Stmt:
        if n.tok.text=="break" || n.tok.text=="continue" {
            label:=""; if n.label!=nil { label=n.label.name }
            if target:=cleanup_branch_target(r,n.tok.text=="continue",label); target!=0 {
                cleanup_queue_exit(r,r.unwind,target)
                r.terminated=true; r.exit=cleanup_exit_path(target)
            }
        }
    case: cleanup_children(r,s)
    }
}
// Default value text per parameter, in the order of Catalog_Entry.params.
cleanup_defaults :: proc(e:^Catalog_Entry) -> [dynamic]string {
    result:[dynamic]string
    if e.value==nil { return result }
    lit,ok:=e.value.derived.(^ast.Proc_Lit); if !ok || lit.type==nil || lit.type.params==nil { return result }
    for field in lit.type.params.list {
        value:=source_slice(e.file,field.default_value)
        if len(field.names)==0 { append(&result,value) }
        for _ in field.names { append(&result,value) }
    }
    return result
}
cleanup_stopping :: proc(idx:^Cleanup_Index)->bool {
    return idx.stop!=nil && sync.atomic_load(idx.stop)
}
build_cleanup_index :: proc(c:^Catalog,include_tests:=false,measure_selectors:=false,stop:^bool=nil,progress:^Memory_Progress=nil,increment:^Memory_Increment=nil,previous_rows:^Memory_Row_Image=nil,rows:^Memory_Row_Image=nil) -> Cleanup_Index {
    index_clock:=bench_now(); defer bench_end(.index,index_clock)
    builder_arena:mem.Dynamic_Arena
    builder_blocks:Bench_Backing
    backing:=bench_backing(&builder_blocks)
    when MEMORY_BENCH { defer bench_release(&builder_blocks) }
    mem.dynamic_arena_init(&builder_arena,backing,backing)
    defer mem.dynamic_arena_destroy(&builder_arena)
    when MEMORY_BENCH { defer { bench_storage.builder=bench_region(&builder_blocks) } }
    work:=mem.dynamic_arena_allocator(&builder_arena)
    idx:=cleanup_grow_index(c,include_tests,measure_selectors,stop,progress,index_clock,increment,previous_rows,rows,work)
    if idx.row_build!=nil {
        // Early cancellation never publishes temporary graph storage.
        memory_rows_discard_pending(idx.row_build.out)
        idx.row_build=nil; idx.forward={}; idx.backward={}
    }
    // Only these flat tables are built on the heap. They contain value
    // records and indices, never pointers into each other's buffers. Move
    // one at a time, including on cancellation, before publishing the index.
    freeze :: proc(rows:^[dynamic]$T) {
        old:=rows^
        rows^=slice.clone_to_dynamic(old[:])
        delete(old)
    }
    freeze_map :: proc(m:^map[$K]$V) {
        old:=m^
        m^=make(map[K]V,cap(old))
        for key,value in old { m^[key]=value }
        delete(old)
    }
    freeze(&idx.evidence)
    freeze(&idx.fields)
    freeze(&idx.reads)
    freeze(&idx.stores)
    freeze(&idx.local_bindings)
    freeze(&idx.dereferences)
    freeze(&idx.borrow_uses)
    freeze(&idx.reference_accesses)
    freeze_map(&idx.order_field_inputs)
    freeze_map(&idx.order_exit_guards)
    freeze_map(&idx.order_guards)
    freeze_map(&idx.receiver_edges)
    idx.forward.allocator=context.allocator; idx.backward.allocator=context.allocator
    return idx
}

@(private="file")
cleanup_grow_index :: proc(c:^Catalog,include_tests,measure_selectors:bool,stop:^bool,progress:^Memory_Progress,index_clock:i64,increment:^Memory_Increment,previous_rows,rows:^Memory_Row_Image,work:mem.Allocator) -> Cleanup_Index {
    phase_clock:=index_clock
    memory_progress_begin(progress,.Indexing)
    idx:=Cleanup_Index{names=make(map[string]int),forward={allocator=context.allocator},backward={allocator=context.allocator},call_sites=make(map[int]Cleanup_Site)}
    heap:=runtime.heap_allocator()
    idx.evidence.allocator=heap; idx.fields.allocator=heap
    idx.reads.allocator=heap; idx.stores.allocator=heap
    idx.local_bindings.allocator=heap; idx.dereferences.allocator=heap
    idx.borrow_uses.allocator=heap; idx.reference_accesses.allocator=heap
    idx.order_field_inputs=make(map[int]int,heap)
    idx.order_exit_guards=make(map[[2]int]Cleanup_Predicate,heap)
    idx.order_guards=make(map[[2]int]Cleanup_Predicate,heap)
    idx.receiver_edges=make(map[[2]int]Cleanup_Receiver_Edge,heap)
    idx.call_bindings=make(map[int]map[int]Cleanup_Saved_Binding)
    idx.stop=stop
    if increment!=nil && increment.active { idx.increment=increment }
    idx.opaque_sites=make(map[int]Cleanup_Site)
    idx.opaque_reasons=make(map[int]string)
    idx.call_result_names=make(map[int]string)
    idx.discarded_results=make(map[int]int)
    idx.additional_results=make(map[int][dynamic]int)
    idx.arena_values=make(map[int]bool); idx.arena_sites=make(map[int]Cleanup_Site)
    idx.call_targets=make(map[int][dynamic]int); idx.entry_calls=make(map[int][dynamic]int); idx.temps=make(map[int]Cleanup_Temp)
    idx.ambients=make(map[int]int); idx.results=make(map[int]int)
    idx.allocator_parameters=make(map[int]Cleanup_Allocator_Parameter)
    idx.storage_parameters=make(map[[2]int]bool)
    idx.record_results=make(map[int]bool)
    idx.returning_arms=make(map[Source_Location]bool)
    idx.exits=make(map[int]int); idx.release_params=make(map[int][2]int)
    // The first decision can be created under a temporary analysis allocator.
    // Both parallel arrays must survive that pass and cache serialization.
    idx.conditions={
        partitioned=true,
        nodes=make([dynamic]Cleanup_Decision),sizes=make([dynamic]u8),
        intern=make(map[Cleanup_Decision]Cleanup_Predicate),conjunctions=make(map[[2]Cleanup_Predicate]Cleanup_Predicate),
    }
    idx.individual_free=make(map[int]Cleanup_Free_Mode)
    idx.array_deletes=make(map[Source_Location]bool)
    idx.backing_choices=make(map[int]Cleanup_Backing_Choice)
    idx.measure_selectors=measure_selectors
    if measure_selectors { idx.selector_nodes=make(map[Cleanup_Selector_Site][dynamic]int) }
    idx.objects=make(map[int]string); idx.field_slot=make(map[int]int); idx.fallback=make(map[int]bool)
    idx.field_origin=make(map[int]int)
    idx.binding_slot=make(map[int]int)
    idx.proc_objects=make(map[int]int)
    append(&idx.paths,Cleanup_Path{}); append(&idx.iterations,Memory_Iteration{})
    // Uncalled entries may execute on the same external thread. Known thread
    // launches have separate source identities, propagated through calls.
    idx.thread_temps=make(map[int]Cleanup_Site)
    idx.temp_allocator=cleanup_named(&idx,"context.temp_allocator"); idx.arena_values[idx.temp_allocator]=true
    idx.heap_allocator=cleanup_named(&idx,"base:runtime.heap_allocator")
    scratch:mem.Dynamic_Arena
    mem.dynamic_arena_init(&scratch,runtime.heap_allocator(),runtime.heap_allocator())
    defer mem.dynamic_arena_destroy(&scratch)
    if rows!=nil {
        scope:=index_order_append(c.analysis_configuration,c.root)
        memory_rows_begin(&idx,previous_rows,rows,index_order_append(scope,c.build_target),work,c)
    }
    b:=Cleanup_Builder{
        index=&idx,catalog=c,procs=make(map[int]Cleanup_Proc,work),targets=make(map[string]int,work),
        declarations=make(map[string]int,work),forwarded_callees=make(map[string]Cleanup_Callee,work),
        selected_groups=make(map[Source_Location]string,work),
        return_offsets=make(map[int]Cleanup_Displacement,work),
        literal_counts=make(map[[2]int]int,work),
        call_offsets=make(map[[2]int]Cleanup_Displacement,work),
        call_operands=make(map[[3]int]int,work),
        calls=make(map[Source_Location]int,work),imports=make(map[^ast.File]map[string]string,work),
        packages=make(map[^ast.File]map[string]string,work),field_types=make(map[string]string),
        types=make(map[string]bool,work),globals=make(map[string]int,work),scratch=mem.dynamic_arena_allocator(&scratch),
        field_text=make(map[string]string,work),owns=make(map[string]bool,work),
        field_identities=make(map[string]string,work),type_identities=make(map[int]string,work),
        parameter_identities=make(map[^Catalog_Entry][]string,work),
        foreign_apis=make(map[^Catalog_Entry]string,work),
        record_aliases=make(map[string]string,work),
        runtime_allocator_key=cat(import_destination(&c.analysis_settings,"","base:runtime"),"::Allocator"),
        string_builder_key=cat(import_destination(&c.analysis_settings,"","core:strings"),"::Builder"),
        field_events=make(map[int][dynamic]Cleanup_Field_Event,work),record_fields=make(map[string][dynamic]Cleanup_Record_Member,work),
        member_slots=make(map[[2]string]int,work),
        field_bindings=make(map[[2]int]int,work),work=work,
        container_states=make(map[int]Container_State,work),container_inputs=make(map[int]Memory_Stored_Input,work),
        literal_writes=make(map[int][dynamic]int,work),container_queries=make([dynamic]Container_Query,work),
        descriptor_inputs=make(map[int]int,work),descriptor_args=make(map[[2]int]int,work),
        descriptor_calls=make(map[[2]int]Cleanup_Descriptor_Call,work),descriptor_writes=make(map[int]Cleanup_Predicate,work),
        descriptor_unchanged=make(map[int]int,work),
        zero_arrays=make(map[int]bool,work),post_call_arrays=make(map[int]bool,work),
        descriptor_fields=make(map[int]Cleanup_Field,work),
        global_records=make(map[int]Cleanup_Value,work),
        default_temp_procs=make(map[int]bool,work),
        optional_contexts=make(map[int]bool,work),absent_context=cleanup_id(&idx),
        record_declarations=make(map[string]^Catalog_Entry,work),
        collection_types=make(map[string]^Catalog_Entry,work),
        proc_values=make(map[int]int,work),indirect_at=make(map[Source_Location]int,work),
        callback_inputs=make(map[int]int,work),
        external_procs=make(map[string]int,work),inactive_procs=make(map[string]int,work),signatures=make(map[string]^ast.Proc_Type,work),signature_scopes=make(map[^ast.Proc_Type]^Catalog_Entry,work),callable_fields=make(map[string][dynamic]string,work),
        library_calls=make(map[Source_Location]int,work),library_models=make(map[int]Cleanup_Library,work),
        boolean_args=make(map[[2]int]Cleanup_Predicate),constants=make(map[string]bool,work),
    }
    library_targets:=make(map[string]int,b.scratch)
    declarations:=cleanup_declaration_choices(c)
    selected:=make(map[string]bool,b.scratch)
    destinations:=make(map[Source_Location]string)
    for rel in c.relations { if rel.kind==.Import && !rel.unresolved { destinations[rel.source]=strings.trim_suffix(rel.to_key,"::package") } }
    for &e,i in c.entries {
        if cleanup_stopping(&idx) { return idx }
        if e.project_source && e.kind==.Procedure && (!e.active || declarations[e.source]==.No) { b.inactive_procs[e.key]=i+1 }
        if declarations[e.source]==.No { continue }
        if idx.row_build!=nil { memory_rows_owner(&idx,.Declaration,&e) }
        if e.active && !(e.test_file && !include_tests) {
            if e.key in b.declarations { b.declarations[e.key]= -1 } else { b.declarations[e.key]=i+1 }
        }
        if e.active && e.kind==.Constant {
            b.constants[e.key]=true
            if e.project_source && !e.conditional && e.value!=nil {
                if lit,ok:=e.value.derived.(^ast.Basic_Lit); ok { b.integer_constants[e.key]=loop_integer_literal(lit) }
            }
        }
        if e.conditional && declarations[e.source]==.Yes { selected[e.key]=true }
        if e.active && (!e.project_source && e.kind==.Procedure || e.kind==.Foreign && e.value!=nil) {
            if _,exists:=b.external_procs[e.key]; exists { b.external_procs[e.key]= -1 } else { b.external_procs[e.key]=i+1 }
        }
        if !e.project_source && e.active && e.kind==.Procedure {
            if _,exists:=library_targets[e.key]; exists { library_targets[e.key]= -1 } else { library_targets[e.key]=i+1 }
        }
        if e.kind==.Import && e.active {
            aliases:=b.imports[e.file]; if aliases==nil { aliases=make(map[string]string,work) }
            aliases[e.name]=e.signature; b.imports[e.file]=aliases
            packages:=b.packages[e.file]; if packages==nil { packages=make(map[string]string,work) }
            packages[e.name]=destinations[e.source]; b.packages[e.file]=packages
        }
        if !e.project_source || !e.active || e.test_file && !include_tests { continue }
        if e.kind==.Type {
            b.types[e.key]=true
            if sig:=body_explicit_proc_type(e.value); sig!=nil { b.signatures[e.key]=sig; b.signature_scopes[sig]=&e }
        }
        if e.kind==.Global { b.globals[e.key]=cleanup_named(&idx,e.key) }
        if e.kind!=.Procedure || e.body==nil { continue }
        info:=Cleanup_Proc{context_values={cleanup_id(&idx),cleanup_id(&idx)},thread_temp=cleanup_id(&idx),result=cleanup_id(&idx)}
        // Only keep caller environments for bodies that can contain a
        // recognized cleanup primitive. The AST walk resolves the actual call.
        info.has_cleanup=memory_body_cleanup(&b,&e,i)
        for _ in e.params { append(&info.params,cleanup_id(&idx)); append(&info.outs,cleanup_id(&idx)) }
        info.defaults=cleanup_defaults(&e)
        idx.ambients[info.ambient]=i; idx.results[info.result]=i
        idx.allocator_frames[i]=info.context_values
        append(&info.results,info.result)
        for _ in 1..<max(1,len(e.results)) { id:=cleanup_id(&idx); append(&info.results,id); idx.results[id]=i }
        b.procs[i]=info
        if _,exists:=b.targets[e.key]; exists { b.targets[e.key]= -1 } else { b.targets[e.key]=i+1 }
    }
    memory_rows_owner(&idx,.Defaults)
    cleanup_record_aliases(&b)
    cleanup_forwarded_callees(&b,declarations)
    for rel in c.relations { if rel.kind==.Call {
        key:=rel.to_key
        if member,ok:=b.forwarded_callees[key]; ok { key=member.key }
        else if rel.unresolved && !selected[key] { continue }
        if target:=b.targets[key]; target>0 { b.calls[rel.source]=target-1 }
        else if target:=library_targets[key]; target>0 {
            b.library_calls[rel.source]=target-1
        }
    } }
    b.types[CLEANUP_CONTEXT_TYPE]=true
    b.owns[CLEANUP_CONTEXT_TYPE]=true
    idx.objects[b.absent_context]=CLEANUP_CONTEXT_TYPE
    for entry,info in b.procs {
        for param,j in c.entries[entry].params {
            if cleanup_optional_context(&b,&c.entries[entry],param.type_name) { b.optional_contexts[info.params[j]]=true }
        }
    }
    context_fields:=make([dynamic]Cleanup_Record_Member,b.work)
    append(&context_fields,Cleanup_Record_Member{"allocator","",true},Cleanup_Record_Member{"temp_allocator","",true})
    b.record_fields[CLEANUP_CONTEXT_TYPE]=context_fields
    for field in context_fields {
        key:=cat(CLEANUP_CONTEXT_TYPE,".",field.name)
        b.field_text[key]="Allocator"
        b.field_identities[key]=CLEANUP_ALLOCATOR_TYPE
    }
    copy_types:=cleanup_copy_types(&b)
    for &e in c.entries {
        if e.kind!=.Type || !b.types[e.key] || e.value==nil { continue }
        base:=e.value
        if d,ok:=base.derived.(^ast.Distinct_Type); ok { base=d.type }
        #partial switch _ in base.derived {
        case ^ast.Map_Type,^ast.Array_Type,^ast.Dynamic_Array_Type: b.collection_types[e.key]=&e
        }
        record,ok:=e.value.derived.(^ast.Struct_Type); if !ok || record.fields==nil { continue }
        b.record_declarations[e.key]=&e
        for field in record.fields.list {
            type_text:=source_slice(e.file,field.type)
            identity:=cleanup_expr_type_identity(&b,&e,field.type)
            key:=cleanup_type_key(&b,&e,type_text)
            embedded:=key if b.types[key] && !strings.has_prefix(type_text,"^") else ""
            copy:=!cleanup_plain_copy(&b,&copy_types,&e,field.type)
            for name in field.names {
                label:=name_of(name); b.field_text[cat(e.key,".",label)]=type_text
                b.field_identities[cat(e.key,".",label)]=identity
                if sig:=cleanup_signature(&b,&e,field.type); sig!=nil {
                    b.signatures[cat(e.key,".",label)]=sig
                    fields:=b.callable_fields[e.key]; fields.allocator=work
                    append(&fields,label); b.callable_fields[e.key]=fields
                }
                members:=b.record_fields[e.key]; members.allocator=work
                append(&members,Cleanup_Record_Member{label,embedded,copy}); b.record_fields[e.key]=members
            }
            if !b.types[key] { continue }
            for name in field.names { b.field_types[cat(e.key,".",name_of(name))]=key }
        }
    }
    for &e,i in c.entries {
        if info,ok:=b.procs[i]; ok && !e.nested_literal { cleanup_default_callables(&b,&e,i,info.params[:]) }
    }
    memory_type_declarations(&b,include_tests,declarations)
    ownership_discover(&b)
    for &e,i in c.entries {
        if !e.active || !e.project_source || e.test_file && !include_tests || declarations[e.source]==.No { continue }
        if e.kind!=.Global && e.kind!=.Constant { continue }
        memory_rows_owner(&idx,.Initializer,&e)
        slot:=b.globals[e.key]
        literal:^ast.Comp_Lit
        if e.value!=nil { literal,_=ast.unparen_expr(e.value).derived.(^ast.Comp_Lit) }
        if slot==0 && literal==nil { continue }
        typ:=source_slice(e.file,e.declared_type)
        if typ=="" && e.value!=nil {
            if lit,ok:=e.value.derived.(^ast.Comp_Lit); ok { typ=source_slice(e.file,lit.type) }
        }
        record:=cleanup_type_key(&b,&e,typ)
        reader:=Cleanup_Reader{b=&b,entry=i}
        if slot==0 {
            if !b.owns[record] { continue }
            slot=cleanup_named(&idx,e.key)
            if !cleanup_global_callables(&reader,slot,record,literal) { continue }
            b.globals[e.key]=slot
        } else if literal!=nil && b.owns[record] { cleanup_global_callables(&reader,slot,record,literal) }
        v:=Cleanup_Value{id=slot,shared=true,pointer=strings.has_prefix(typ,"^")}
        cleanup_container_type(&reader,&v,typ,&e)
        if b.owns[record] {
            v.members=record
            if !v.pointer { idx.objects[slot]=record }
        }
        if v.members!="" || v.element_type!="" || v.channel_element!="" { b.global_records[slot]=v }
    }
    bench_lap(.declarations,&phase_clock)
    group:Memory_Group_Capture
    when MEMORY_CHECKPOINT { memory_group_begin(&b,&group) }
    defer { when MEMORY_CHECKPOINT { if idx.increment!=nil { idx.increment.group_capture=nil } } }
    memory_progress_begin(progress,.Procedures,len(b.procs))
    bench_add(.procedures,len(b.procs))
    for &e,i in c.entries {
        info,ok:=b.procs[i]; if !ok { continue }
        if cleanup_stopping(&idx) { return idx }
        defer memory_progress_advance(progress)
        when MEMORY_CHECKPOINT { if memory_group_step(&b,&group,i) { continue } }
        memory_rows_owner(&idx,.Body,&e)
        if e.nested_literal && b.proc_values[i]==0 { continue }
        if e.nested_literal { cleanup_default_callables(&b,&e,i,info.params[:]) }
        order:=0
        mem.dynamic_arena_reset(&scratch)
        b.key_tests=make(map[[2]Container_Key]Cleanup_Predicate,b.scratch)
        b.map_presence=make(map[Container_Presence]Cleanup_Predicate,b.scratch)
        field_reads:=make(map[[2]int][2]int,b.scratch)
        scope:=Body_Projection{catalog=c,entry=&e,frame= -1,frames=make([dynamic]Body_Frame,b.scratch),bindings=make([dynamic]Body_Binding,b.scratch)}
        _=body_child_frame(&scope,0)
        reachable:=GUARD_UNKNOWN if e.conditional && declarations[e.source]==.Unknown else GUARD_TRUE
        r:=Cleanup_Reader{b=&b,entry=i,order=&order,names=make(map[string]int,b.scratch),values=make(map[int]Cleanup_Binding,b.scratch),context_values=info.context_values,field_reads=&field_reads,guard=reachable,when_scope=&scope}
        b.slot_types=make(map[int]string,b.scratch)
        b.local_groups=make(map[int]Cleanup_Local_Group,b.scratch)
        // A certified scalar body needs no parameter bindings in private
        // reader maps. Pointer formals still run normal descriptor setup.
        if rows:=idx.row_build; rows!=nil && rows.previous.partition!=nil && idx.increment!=nil &&
           !measure_selectors && len(b.imports[e.file])==0 {
            scalar:=true
            for p in e.params { if p.type_name!="int" { scalar=false; break } }
            if scalar && memory_leaf_body(&r,&e,info,true) {
                bench_add(.partition_headers,1)
                continue
            }
        }
        param_names:[dynamic]^ast.Expr
        param_types:[dynamic]^ast.Expr
        if e.value!=nil {
            if lit,ok:=e.value.derived.(^ast.Proc_Lit); ok && lit.type.params!=nil {
                for field in lit.type.params.list {
                    append(&param_names,..field.names)
                    for _ in field.names { append(&param_types,field.type) }
                }
            }
        }
        parameter_types:=cleanup_parameter_identities(&b,&e)
        for p,j in e.params {
            id:=info.params[j]; r.names[p.name]=id
            if typ:=cleanup_overload_type(&b,&e,p.type_name); typ!="" { b.slot_types[id]=typ }
            default_value:=""; if j<len(info.defaults) { default_value=info.defaults[j] }
            v:=Cleanup_Value{id=id,thread_handle=cleanup_thread_handle_type(&b,&e,p.type_name),allocator=parameter_types[j]==CLEANUP_ALLOCATOR_TYPE}
            append(&scope.bindings,Body_Binding{name=p.name,frame=scope.frame})
            if parameter_types[j]==CLEANUP_BOOL_TYPE {
                v.predicate=cleanup_decision(&idx.conditions,id,GUARD_FALSE,GUARD_TRUE)
            }
            if j<len(param_types) {
                v.signature=cleanup_signature(&b,&e,param_types[j])
                if storage,_:=cleanup_storage_layout(&b,&e,param_types[j]); storage { idx.storage_parameters[{i,j}]=true }
            }
            if v.signature!=nil { b.callable_formals[id]=true }
            if strings.has_prefix(p.type_name,"^") {
                v.members=cleanup_type_key(&b,&e,p.type_name); v.shared=true; v.pointer=true
            } else if key:=cleanup_type_key(&b,&e,p.type_name); b.types[key] {
                v.members=key // a record passed by value: its fields use the type's slots
            }
            if borrow_type(p.type_name) { idx.borrow_formals[id]=true }
            cleanup_container_type(&r,&v,p.type_name)
            node:=cast(^ast.Node)e.body
            if j<len(param_names) { node=param_names[j] }
            site:=cleanup_site(&r,node,p.name)
            cleanup_bind_descriptor(&r,&v)
            r.values[id]={value=cleanup_record_copy(&r,v),site=site}
            if v.allocator {
                idx.allocator_parameters[id]={r.values[id].site,default_value}
            }
        }
        for res in e.results {
            if body_unnamed_result(res.name) { continue }
            id:=cleanup_id(&idx); r.names[res.name]=id
            if typ:=cleanup_overload_type(&b,&e,res.type_name); typ!="" { b.slot_types[id]=typ }
            v:=Cleanup_Value{id=id}
            if key:=cleanup_type_key(&b,&e,res.type_name); b.types[key] {
                v.members=key; v.pointer=strings.has_prefix(res.type_name,"^")
                if !v.pointer && b.owns[key] { cleanup_record_members(&r,id,key) }
            }
            cleanup_container_type(&r,&v,res.type_name)
            r.values[id]={value=v,site=cleanup_site(&r,e.body,res.name)}
        }
        if idx.increment!=nil && !measure_selectors && memory_leaf_body(&r,&e,info) { continue }
        if inc:=idx.increment; inc!=nil { inc.walked+=1; bench_add(.body_walks,1) }
        cleanup_statement(&r,e.body)
    }
    if cleanup_stopping(&idx) { return idx }
    when MEMORY_BENCH {
        if inc:=idx.increment; inc!=nil {
            prior_links:=0
            for leaf in inc.old_leaves { prior_links+=len(leaf.links) }
            bench_add(.body_invalidated,len(inc.old_leaves)-inc.replayed+inc.resident_only-inc.verified-inc.group_leaves)
            bench_add(.body_invalidated_links,prior_links-inc.replayed_links)
        }
    }
    bench_lap(.procedures,&phase_clock)
    bench_add(.graph_link_inputs,len(b.out_calls)+len(idx.fields)+len(idx.indirect)+len(b.call_operands))
    memory_rows_owner(&idx,.Linker)
    memory_progress_begin(progress,.Linking)
    field_by_node:=make(map[int]int,b.scratch)
    for field,i in idx.fields { if field.write { field_by_node[field.node]=i } }
    write_guards:=make(map[Cleanup_Predicate]Cleanup_Predicate,b.scratch)
    for out in b.out_calls {
        if fi,field:=field_by_node[out[1]]; field {
            if guard,assigned:=b.out_writes[out[0]]; assigned {
                clear(&write_guards)
                written:=cleanup_substitute_guard(&b,guard,out[2],&write_guards)
                idx.fields[fi].replace=written==GUARD_TRUE
                b.field_write_guards[fi]=written
            }
        }
        if len(cleanup_edges(idx.backward,out[0]).arcs)!=0 { cleanup_link(&idx,out[0],out[1],-out[2]) }
    }
    ownership_finish_outputs(&b,field_by_node)
    idx.field_types=b.field_types
    cleanup_fresh_record_results(&b)
    container_resolve_queries(&b)
    cleanup_solve_fields(&b)
    if cleanup_stopping(&idx) { return idx }
    cleanup_finish_descriptor_calls(&b)
    cleanup_thread_contexts(&b)
    allocator_tracker_arguments(&b)
    allocator_resolve_interfaces(&idx)
    cleanup_filter_resets(&idx,b.scratch)
    cleanup_index_retirements(&b)
    boundary_check_cleanup(&idx)
    cleanup_release_summaries(&b)
    cleanup_released_results(&b)
    ownership_finish(&b)
    idx.boolean_args=b.boolean_args
    memory_type_release_index(&idx,work)
    handoff_build(&b)
    bench_lap(.linking,&phase_clock)
    if idx.row_build!=nil { memory_rows_freeze(&idx) }
    return idx
}

cleanup_index_retirements :: proc(b:^Cleanup_Builder) {
    idx:=b.index
    idx.retirements=make(map[int][dynamic]Cleanup_Reset)
    memo:=make(map[Cleanup_Predicate]Cleanup_Predicate,b.scratch)
    opaque:=make(map[int]bool,b.scratch)
    for record in idx.indirect { if record.possible_external || idx.points_limited { opaque[record.call]=true } }
    for &reset in idx.resets {
        local:=idx.retirements[reset.site.entry]; append(&local,reset); idx.retirements[reset.site.entry]=local
        if reset.scoped { continue }
        // A full reset of a parameter or the inherited context also ends
        // the corresponding caller allocation at the synchronous call site.
        operand:=reset.requested if reset.requested!=0 else reset.arena
        incoming:=cleanup_edges(idx.backward,operand)
        for arc in incoming.arcs {
            edge:=cleanup_bound(incoming,arc)
            if edge.call>=0 { continue }
            call:= -edge.call
            if _,ok:=idx.call_bindings[call]; !ok { continue }
            site:=idx.call_sites[call]
            calls:=idx.entry_calls[site.entry]
            if !slice.contains(calls[:],call) { continue }
            clear(&memo)
            active:=cleanup_substitute_guard(b,reset.site.guard,call,&memo)
            if opaque[call] || len(idx.call_targets[call])!=1 { active=cleanup_and(&idx.conditions,active,GUARD_UNKNOWN) }
            site.guard=cleanup_and(&idx.conditions,site.guard,active)
            backing:=allocator_storage(idx,edge.to)
            if dispatch:=idx.interfaces[allocator_identity(idx,edge.to)]; dispatch!=nil && reset.allocator_cleanup {
                cap:=dispatch.caps[.Free_All]
                if cap==.Unsupported || cap==.No_Effect { continue }
                if cap!=.Supported { site.guard=cleanup_and(&idx.conditions,site.guard,GUARD_UNKNOWN) }
            }
            append(&reset.callers,Cleanup_Reset_Call{call,backing,site.guard})
            projected:=idx.retirements[site.entry]
            append(&projected,Cleanup_Reset{site=site,arena=backing,conditional_guard=reset.conditional_guard})
            idx.retirements[site.entry]=projected
        }
    }
}

// A free_all through an Allocator is an arena reset only when an arena
// reaches it. Procedure-value calls, out parameters and field versions
// must already be linked before ruling out a site.
cleanup_filter_resets :: proc(idx:^Cleanup_Index,scratch:mem.Allocator) {
    context.allocator=scratch
    candidates,seeds:[dynamic]int
    defaults:[dynamic]int
    for reset in idx.resets {
        if reset.allocator_cleanup || reset.default_temp_only { append(&candidates,reset.arena) }
        if reset.default_temp_only { append(&defaults,reset.arena) }
    }
    if len(candidates)>0 {
        for arena in idx.arena_values { append(&seeds,cleanup_fact(arena,0)) }
        for id,info in idx.interfaces {
            if info.caps[.Free_All]==.Unsupported || info.caps[.Free_All]==.No_Effect { continue }
            append(&seeds,cleanup_fact(id,0),cleanup_fact(allocator_storage(idx,id),0))
        }
        slice.sort(seeds[:])
        relevant:=memory_graph_slice(idx.backward,candidates[:],idx.next)
        search:=Cleanup_Search{index=idx}
        reached:=cleanup_flow(&search,idx.forward,seeds[:],{relevant=relevant})
        default_reached:Cleanup_Reached
        if len(defaults)>0 {
            clear(&seeds); append(&seeds,cleanup_fact(idx.temp_allocator,0))
            for id in idx.thread_temps { append(&seeds,cleanup_fact(id,0)) }
            slice.sort(seeds[1:])
            default_reached=cleanup_flow(&search,idx.forward,seeds[:],{relevant=memory_graph_slice(idx.backward,defaults[:],idx.next)})
        }
        idx.reset_flow_limited=search.limited || idx.points_limited
        if !idx.reset_flow_limited {
            for i:=len(idx.resets)-1;i>=0;i-=1 {
                reset:=&idx.resets[i]
                if reset.allocator_cleanup && !cleanup_reached_at(reached,reset.arena,0) ||
                   reset.default_temp_only && !cleanup_reached_at(default_reached,reset.arena,0) { unordered_remove(&idx.resets,i) }
            }
        }
    }
    slice.sort_by(idx.resets[:],proc(a,b:Cleanup_Reset)->bool {
        if a.site.source.file!=b.site.source.file { return a.site.source.file<b.site.source.file }
        return a.site.source.offset<b.site.source.offset
    })
}
// Per-allocation field storage. A context-insensitive points-to pass finds
// the objects each field access's base may be, and links the access to
// those objects' own slots (@object.field). Objects arrive through any
// flow, including fields of other objects, so linking repeats to a fixpoint.
//
// A base with no known object (a callback's userdata, a procedure with no
// callers) uses the type-level slot T.f instead. Every object's slot flows
// into T.f, and writes to T.f (through `T.f#in`) reach every object's slot,
// so an unknown instance sees all of them while two known objects of the
// same type stay apart.
// A safety bound on (node, object) pairs in the object search.
CLEANUP_POINTS_LIMIT :: 6_000_000
cleanup_point_add :: proc(has:^Cleanup_State_Set,pts:^map[int][dynamic]int,queue:^[dynamic][2]int,node,fact:int) {
    if node==0 || !cleanup_state_insert(has,node,fact) { return }
    _,row,_,_:=map_entry(pts,node)
    row.allocator=pts^.allocator
    append(row,fact)
    append(queue,[2]int{node,fact})
}

// Open actuals and joins form a dependency graph. A newly opened formal
// may itself be an actual at another call. A single pass in map order can
// miss that predecessor. Compute the closure before seeding the FIFO so
// branch order and hash table layout cannot affect receiver alternatives.
cleanup_open_inputs :: proc(b:^Cleanup_Builder,formal,joins:map[int]bool,points:map[int][dynamic]int)->[]int {
    context.allocator=b.scratch
    needed:=make(map[int][dynamic]int)
    for key in b.call_operands {
        param,actual:=key[1],key[2]
        if !formal[param] || actual==0 || len(points[actual])!=0 { continue }
        _,row,_,_:=map_entry(&needed,param)
        row.allocator=b.scratch
        append(row,actual)
    }
    for base in joins {
        if base in b.index.objects { continue }
        incoming:=cleanup_edges(b.index.backward,base)
        if len(incoming.arcs)<2 { continue }
        for arc in incoming.arcs {
            edge:=cleanup_bound(incoming,arc)
            if edge.kind!=.Flow || len(points[edge.to])!=0 { continue }
            _,row,_,_:=map_entry(&needed,base)
            row.allocator=b.scratch
            append(row,edge.to)
        }
    }
    work:=make([dynamic]int)
    seen:=make(map[int]bool)
    for base in needed { if len(points[base])!=0 { append(&work,base) } }
    start:=len(work)
    for head:=0; head<len(work); head+=1 {
        if head%4096==0 && cleanup_stopping(b.index) { return nil }
        for id in needed[work[head]] {
            if seen[id] { continue }
            seen[id]=true
            append(&work,id)
        }
    }
    ids:=work[start:]
    slice.sort(ids)
    return ids
}

cleanup_discover_fields :: proc(b:^Cleanup_Builder)->(pts:map[int][dynamic]int,storage:map[int]Cleanup_Field_Storage) {
    bench_begin:=bench_now()
    idx:=b.index
    // Keep discovery in FIFO order. Only membership is packed. The
    // ordered rows remain available to callable and field analysis.
    heap:=runtime.heap_allocator()
    has:Cleanup_State_Set
    cleanup_state_set_init(&has,heap)
    queue:=make([dynamic][2]int,heap)
    defer { cleanup_state_set_destroy(&has); delete(queue) }
    pts=make(map[int][dynamic]int,b.scratch)
    // Add an edge and carry the objects already at its source across it.
    link :: proc(idx:^Cleanup_Index,has:^Cleanup_State_Set,pts:^map[int][dynamic]int,queue:^[dynamic][2]int,from,to:int,call:=0) {
        if from==0 || to==0 { return }
        cleanup_link(idx,from,to,call)
        objects:=pts^[from]
        for object in objects { cleanup_point_add(has,pts,queue,to,object) }
    }
    // The type-level slot T.f, and the node that writes to every T's f.
    type_in:=make(map[int]int,b.scratch)
    type_slots :: proc(idx:^Cleanup_Index,type_in:^map[int]int,has:^Cleanup_State_Set,pts:^map[int][dynamic]int,queue:^[dynamic][2]int,field:Cleanup_Field) -> (out,into:int) {
        out=idx.field_slot[field.node]
        if existing,ok:=type_in^[out]; ok { return out,existing }
        into=cleanup_named(idx,cat(field.record,".",field.name,"#in")); type_in^[out]=into
        link(idx,has,pts,queue,into,out)
        return
    }
    object_slots:=make(map[[2]int]int,b.scratch) // {object, field declaration} -> concrete slot
    open_external:=make(map[int]bool,b.scratch)
    by_callee:=make(map[int][dynamic]int,b.scratch)
    for call,i in idx.indirect { list:=by_callee[call.callee]; append(&list,i); by_callee[call.callee]=list }
    resolved_calls:=make(map[[2]int]bool,b.scratch) // {indirect call, entry}
    by_base:=make(map[int][dynamic]int,b.scratch)
    for field,i in idx.fields { list:=by_base[field.base]; append(&list,i); by_base[field.base]=list }
    // A fact normally enters once. Callback discovery can requeue a
    // procedure fact, so keep the access/object replay guard.
    resolved:Cleanup_State_Set
    cleanup_state_set_init(&resolved,heap)
    defer cleanup_state_set_destroy(&resolved)
    has_object:=make([]bool,len(idx.fields),b.scratch)  // field accesses with any object
    // An unbound external callback argument has its own unknown receiver.
    // Its fields cannot supply evidence about every project object of its type.
    external_roots:=make(map[int]int,b.scratch)
    external_children:=make(map[[2]int]int,b.scratch)
    // May-alias edges discover receivers. Field contents for the final
    // memory graph are linked in execution order after receivers stabilize.
    alias_edges:=make(map[int][dynamic]int,b.scratch)
    // Receiver discovery also needs the contents of the returned record.
    // The ordered field pass links their versions after this fixpoint.
    result_aliases :: proc(b:^Cleanup_Builder,call:int,edges:^map[int][dynamic]int,
            has:^Cleanup_State_Set,pts:^map[int][dynamic]int,queue:^[dynamic][2]int) {
        objects:=b.fresh_results[call]; members:=b.record_fields[b.index.objects[call]]
        for object in objects { for member in members {
            from:=cleanup_named(b.index,fmt.aprintf("@%d.%s",object,member.name))
            to:=cleanup_named(b.index,fmt.aprintf("@%d.%s",call,member.name))
            links:=edges^[from]; if slice.contains(links[:],to) { continue }
            links.allocator=b.scratch; append(&links,to); edges^[from]=links
            existing:=pts^[from]; for fact in existing { cleanup_point_add(has,pts,queue,to,fact) }
        } }
    }
    borrowed:=cleanup_borrowed_receivers(b)
    // Both alias sources seed the FIFO. Fresh results also allocate
    // named field slots. Neither order may depend on a map seed.
    calls:=make([dynamic]int,0,max(len(borrowed),len(b.fresh_results)),b.scratch)
    for call in borrowed { append(&calls,call) }
    slice.sort(calls[:])
    for call in calls {
        actual:=borrowed[call]
        list:=alias_edges[actual]; append(&list,call); alias_edges[actual]=list
    }
    clear(&calls)
    for call in b.fresh_results { append(&calls,call) }
    slice.sort(calls[:])
    for call in calls { result_aliases(b,call,&alias_edges,&has,&pts,&queue) }
    storage=make(map[int]Cleanup_Field_Storage,b.scratch)
    // Object identity follows the same container roles as allocation flow.
    // An object inside a map is a field receiver only after extracting it.
    // The worklist determines indirect target and first-witness order.
    seeds:=make([dynamic]int,0,len(idx.objects),b.scratch)
    for object in idx.objects { append(&seeds,object) }
    slice.sort(seeds[:])
    for object in seeds { cleanup_point_add(&has,&pts,&queue,object,cleanup_fact(object,1)) }
    unknown:=cleanup_id(idx)
    open_fields:=make([]bool,len(idx.fields),b.scratch)
    seeded_open:=false
    head:=0
    point_limit:=CLEANUP_POINTS_LIMIT
    defer { if head>CLEANUP_POINTS_LIMIT { bench_add(.point_extra_work,head-CLEANUP_POINTS_LIMIT) } }
    edge_count,alias_count,access_checks:=0,0,0
    bench_end(.point_setup,bench_begin)
    for {
        wave:=bench_now()
        for ;head<len(queue);head+=1 {
            if head%1024==0 && cleanup_stopping(idx) { return }
            if head==CLEANUP_POINTS_LIMIT {
                // The queue stays in the original discovery order, including
                // dynamic callback links and late external receiver seeds.
                extra:=cleanup_point_reserve(idx,pts)
                if cleanup_stopping(idx) { return }
                point_limit+=extra
                bench_add(.point_reserve,extra)
            }
            if head>=point_limit { idx.points_limited=true; break }
            node,fact:=queue[head][0],queue[head][1]
            object,layer:=cleanup_fact_value(fact),fact%CLEANUP_LAYERS
            external:=external_roots[object]
            accesses:=by_base[node] if layer==1 else nil
            when MEMORY_BENCH { access_checks+=len(accesses) }
            for fi in accesses {
                field:=idx.fields[fi]
                if object==unknown { open_fields[fi]=true; continue }
                if external==0 && idx.objects[object]!=field.record || !cleanup_state_insert(&resolved,fi,object) { continue }
                has_object[fi]=true
                out,into,slot:int
                if external!=0 {
                    declaration:=idx.field_slot[field.node]
                    slot=cleanup_named(idx,fmt.aprintf("@external%d.%d",object,declaration))
                    if !field.write {
                        key:=[2]int{external,declaration}
                        child:=external_children[key]
                        if child==0 { child=cleanup_id(idx); external_children[key]=child; external_roots[child]=external }
                        cleanup_point_add(&has,&pts,&queue,field.node,cleanup_fact(child,1))
                    }
                } else {
                    out,into=type_slots(idx,&type_in,&has,&pts,&queue,field)
                    slot=object_slots[{object,out}]
                    if slot==0 {
                        slot=cleanup_named(idx,fmt.aprintf("@%d.%s",object,field.name))
                        object_slots[{object,out}]=slot
                        link(idx,&has,&pts,&queue,into,slot); link(idx,&has,&pts,&queue,slot,out)
                    }
                }
                s:=storage[slot]; s.object=object; s.input=slot; s.output=slot; s.type_in=into; s.type_out=out
                s.accesses.allocator=b.scratch; append(&s.accesses,fi); storage[slot]=s
                from,to:=slot,field.node
                if field.write { from,to=to,from }
                links:=alias_edges[from]; links.allocator=b.scratch; append(&links,to); alias_edges[from]=links
                objects:=pts[from]
                for candidate in objects { cleanup_point_add(&has,&pts,&queue,to,candidate) }
            }
            if entry,procedure:=idx.proc_objects[object]; layer==1 && procedure {
                if supplied,escapes:=b.callback_inputs[node]; escapes {
                    info:=b.procs[entry]
                    for param,j in info.params {
                        if j<supplied { continue }
                        external_roots[param]=param
                        cleanup_point_add(&has,&pts,&queue,param,cleanup_fact(param,1))
                    }
                }
                calls:=by_callee[node]
                for ci in calls {
                    if resolved_calls[{ci,entry}] { continue }
                    resolved_calls[{ci,entry}]=true
                    cleanup_resolve_call(b,ci,entry,&has,&pts,&queue)
                    result_aliases(b,idx.indirect[ci].call,&alias_edges,&has,&pts,&queue)
                }
            }
            if layer==1 && node in by_callee && (idx.objects[object]=="#external_proc" || idx.objects[object]=="#runtime_proc" || idx.objects[object]=="#caller_proc" || external!=0 || object==unknown) {
                calls:=by_callee[node]
                for ci in calls {
                    call:=&idx.indirect[ci]; call.possible_external=true; open_external[call.call]=true
                    if entry,known:=b.external_values[object]; known { memory_append_unique(&call.external_targets,entry) }
                    if external!=0 { call.reason=.External_Input }
                    else if call.reason!=.External_Input {
                        if object==unknown || idx.objects[object]=="#runtime_proc" { call.reason=.Runtime_Value }
                        else if idx.objects[object]=="#caller_proc" && call.reason==.Resolved { call.reason=.Caller_Value }
                    }
                }
            }
            edges:=cleanup_edges(idx.forward,node)
            // A record carries its member's storage when returned or handed
            // off, while keeping a distinct receiver identity.
            for arc in edges.arcs {
                edge:=cleanup_bound(edges,arc)
                if edge.kind==.Record_Member { continue }
                // A returned fresh record gets a receiver identity per call.
                // Its pointer flow is retained for allocation/release queries.
                if edge.call<0 && (edge.to in borrowed || edge.to== -edge.call && edge.to in b.fresh_results && node in idx.results) { continue }
                if edge.kind==.Flow {
                    cleanup_point_add(&has,&pts,&queue,edge.to,fact)
                    continue
                }
                layers,count:=cleanup_layers_after(edge.kind,layer,false)
                for k in 0..<count { cleanup_point_add(&has,&pts,&queue,edge.to,cleanup_fact(object,layers[k])) }
            }
            aliases:=alias_edges[node]
            when MEMORY_BENCH { edge_count+=len(edges.arcs); alias_count+=len(aliases) }
            for to in aliases { cleanup_point_add(&has,&pts,&queue,to,fact) }
        }
        bench_lap(.point_wave,&wave)
        defer bench_end(.point_fallback,wave)
        // Arguments to an unresolved registrar can themselves be procedures.
        // Mark their external inputs before falling back from an unknown
        // receiver to every project instance of its type.
        for record in idx.indirect {
            if record.mode!=.Call || !record.possible_external && len(idx.call_targets[record.call])>0 { continue }
            for arg in record.args {
                if arg==0 { continue }
                if supplied,marked:=b.callback_inputs[arg]; marked && supplied==0 { continue }
                b.callback_inputs[arg]=0
                facts:=pts[arg]
                for fact in facts {
                    if _,proc_value:=idx.proc_objects[cleanup_fact_value(fact)]; proc_value && fact%CLEANUP_LAYERS==1 {
                        append(&queue,[2]int{arg,fact})
                    }
                }
            }
        }
        if head<len(queue) && !idx.points_limited { continue }
        // A known actual at one call cannot close the points-to set of a
        // formal also reached from an opaque address. Carry that alternative
        // through the same argument, result and member links.
        if !seeded_open && !idx.points_limited {
            seeded_open=true
            receiver_params:=make(map[int]bool,b.scratch)
            for entry,info in b.procs {
                decl:=&b.catalog.entries[entry]
                for param,j in decl.params {
                    typ:=param.type_name
                    if typ=="rawptr" || strings.has_prefix(typ,"^") && b.owns[cleanup_type_key(b,decl,typ)] {
                        receiver_params[info.params[j]]=true
                    }
                }
            }
            joins:=make(map[int]bool,b.scratch)
            for base in by_base { joins[base]=true }
            for entry,info in b.procs {
                for res,i in b.catalog.entries[entry].results {
                    if strings.has_prefix(res.type_name,"^") { joins[info.results[i]]=true }
                }
            }
            for actual in cleanup_open_inputs(b,receiver_params,joins,pts) {
                cleanup_point_add(&has,&pts,&queue,actual,cleanup_fact(unknown,1))
            }
            if head<len(queue) { continue }
        }
        // Accesses still without an object use the type-level slot. That can
        // carry objects to further bases, so repeat until nothing changes.
        changed:=false
        for field,fi in idx.fields {
            if has_object[fi] && !open_fields[fi] || idx.fallback[field.node] { continue }
            idx.fallback[field.node]=true; changed=true
            out,into:=type_slots(idx,&type_in,&has,&pts,&queue,field)
            idx.uncertain_receiver[out]=true; idx.uncertain_receiver[into]=true
            // Track successive writes through the same unresolved receiver.
            // Its externally visible state still uses the type-wide slots.
            slot:=cleanup_named(idx,fmt.aprintf("?%d.%s",field.base,field.name))
            s:=storage[slot]; s.input=out; s.output=into; s.accesses.allocator=b.scratch; append(&s.accesses,fi); storage[slot]=s
            from,to:=out,field.node
            if field.write { from,to=field.node,into }
            links:=alias_edges[from]; links.allocator=b.scratch; append(&links,to); alias_edges[from]=links
            objects:=pts[from]
            for candidate in objects { cleanup_point_add(&has,&pts,&queue,to,candidate) }
        }
        if idx.points_limited { break }
        if !changed && head>=len(queue) {
            // Wait for provider fields and actual arguments before opening
            // results of opaque calls or externally supplied procedure inputs.
            for &write in b.open_callable_writes {
                if write[0]==0 || len(idx.call_targets[write[0]])>0 && !open_external[write[0]] { continue }
                link(idx,&has,&pts,&queue,write[1],write[2]); write[0]=0
            }
            // A map can select the set but must never order the FIFO.
            clear(&seeds)
            for param in b.callable_formals {
                if len(pts[param])==0 && len(cleanup_edges(idx.backward,param).arcs)==0 { append(&seeds,param) }
            }
            slice.sort(seeds[:])
            for param in seeds {
                idx.objects[param]="#caller_proc"
                cleanup_point_add(&has,&pts,&queue,param,cleanup_fact(param,1))
            }
            if head>=len(queue) { break }
        }
    }
    // Past the bound, every access left without an object still gets the
    // type-level slot, so no flow is lost, only precision.
    if idx.points_limited {
        for field,fi in idx.fields {
            if has_object[fi] && !open_fields[fi] || idx.fallback[field.node] { continue }
            idx.fallback[field.node]=true
            out,into:=type_slots(idx,&type_in,&has,&pts,&queue,field)
            if field.write { cleanup_link(idx,field.node,into) } else { cleanup_link(idx,out,field.node) }
        }
    }
    for open,fi in open_fields { if open && has_object[fi] { idx.mixed_receiver[idx.fields[fi].node]=true } }
    open_calls:=make(map[int]bool,b.scratch)
    for record in idx.indirect {
        if record.possible_external || idx.points_limited || len(idx.call_targets[record.call])==0 { open_calls[record.call]=true }
    }
    for item in b.ownership.opaque { if open_calls[item[0]] { cleanup_link(idx,item[1],item[2]) } }
    bench_end(.points_to,bench_begin)
    bench_add(.point_edges,edge_count); bench_add(.point_aliases,alias_count)
    bench_add(.point_access_checks,access_checks); bench_add(.point_nodes,len(pts)); bench_add(.point_pairs,has.count+len(has.wide))
    bench_add(.point_items,head); bench_add(.point_pending,len(queue)-head)
    bench_add(.slots,len(storage)); bench_add(.field_accesses,len(idx.fields))
    return
}

cleanup_solve_fields :: proc(b:^Cleanup_Builder) {
    idx:=b.index
    // Release the queue and membership sets before allocating field versions.
    pts,storage:=cleanup_discover_fields(b)
    if cleanup_stopping(idx) { return }
    bt_field_emit:=bench_now()
    cleanup_link_field_values(b,storage,pts)
    bench_end(.field_emit,bt_field_emit)
    cleanup_classify_calls(b,pts)
    cleanup_callable_guards(b,pts)
    for record in idx.indirect {
        if record.mode==.Call && !record.possible_external && !idx.points_limited && len(idx.call_targets[record.call])>0 {
            for ri in record.argument_reads { idx.reads[ri].unknown=false; idx.pointer_transfers[ri]=b.pointer_arguments[ri] }
        }
    }
}
// Link a call through a procedure value to one procedure it may be, as a
// direct call would be linked, carrying known objects across new edges.
cleanup_resolve_call :: proc(b:^Cleanup_Builder,ci,entry:int,has:^Cleanup_State_Set,pts:^map[int][dynamic]int,queue:^[dynamic][2]int) {
    idx:=b.index
    info,ok:=b.procs[entry]; if !ok { return }
    record:=&idx.indirect[ci]; call:=record.call
    flow :: proc(idx:^Cleanup_Index,has:^Cleanup_State_Set,pts:^map[int][dynamic]int,queue:^[dynamic][2]int,from,to,call:int,event:=0) {
        if from==0 || to==0 { return }
        cleanup_link(idx,from,to,call,evidence=event)
        objects:=pts^[from]
        for object in objects { cleanup_point_add(has,pts,queue,to,object) }
    }
    for arg,i in record.args {
        backing,ok:=b.descriptor_args[{call,arg}]; if !ok { continue }
        pos:=i
        if record.mode==.Call { pos=memory_indirect_position(b,record,entry,i) }
        if pos>=0 && pos<len(info.params) {
            input:=cleanup_descriptor_input(b,info.params[pos])
            b.call_operands[{call,input,backing}]=i
            flow(idx,has,pts,queue,backing,input,0 if record.mode==.Callback else call)
        }
    }
    if record.mode!=.Callback || record.inline_callback {
        flow(idx,has,pts,queue,record.ambient,info.ambient,call)
        flow(idx,has,pts,queue,record.temp,info.temp,call)
        flow(idx,has,pts,queue,record.thread_temp,info.thread_temp,call)
    }
    switch record.mode {
    case .Call:
        given:=make([]bool,len(info.params),b.scratch)
        for arg,i in record.args {
            pos:=memory_indirect_position(b,record,entry,i)
            if pos<0 || pos>=len(info.params) { continue }
            given[pos]=true
            formal:=b.catalog.entries[entry].params[pos].type_name
            if strings.has_prefix(formal,"^") || formal=="rawptr" {
                for ri in record.argument_reads { if idx.reads[ri].value==arg { b.pointer_arguments[ri]=true } }
            }
            if i<len(record.arg_stack) && record.arg_stack[i]!=0 { idx.async_stack_args[{call,info.params[pos]}]=record.arg_stack[i] }
            b.call_operands[{call,info.params[pos],arg}]=i
            if record.predicates[i]!=0 { b.boolean_args[{call,info.params[pos]}]=record.predicates[i] }
            if arg==b.absent_context && !b.optional_contexts[info.params[pos]] { continue }
            site:=idx.call_sites[call]; site.binding=record.arg_bindings[i]
            flow(idx,has,pts,queue,arg,info.params[pos],call,memory_add_evidence(idx,.Argument,site,call))
            out:=arg
            if ([2]int{call,arg}) in b.descriptor_calls { out=cleanup_descriptor_output(b,call,arg,info.outs[pos]) }
            if len(cleanup_edges(idx.backward,info.outs[pos]).arcs)!=0 {
                flow(idx,has,pts,queue,info.outs[pos],out,-call)
            }
        }
        for j in 0..<min(len(info.params),len(info.defaults)) {
            if given[j] { continue }
            if v:=b.default_procs[info.params[j]]; v!=0 { flow(idx,has,pts,queue,v,info.params[j],call) }
            switch info.defaults[j] {
            case "true": b.boolean_args[{call,info.params[j]}]=GUARD_TRUE
            case "false": b.boolean_args[{call,info.params[j]}]=GUARD_FALSE
            case "context.allocator": flow(idx,has,pts,queue,record.ambient,info.params[j],call)
            case "context.temp_allocator": flow(idx,has,pts,queue,record.temp,info.params[j],call)
            case "nil": if b.optional_contexts[info.params[j]] { flow(idx,has,pts,queue,b.absent_context,info.params[j],call) }
            }
        }
        if len(info.results)>0 {
            if cleanup_bind_record_result(b,call,entry,nil) {
                // A by-value return through a procedure variable is also a
                // new descriptor/record instance at this invocation.
                cleanup_link(idx,info.results[0],call,-call)
                object:=cleanup_fact(call,1)
                cleanup_point_add(has,pts,queue,call,object)
            } else { flow(idx,has,pts,queue,info.results[0],call,-call) }
        }
        for value,k in record.results { if k+1<len(info.results) { flow(idx,has,pts,queue,info.results[k+1],value,-call) } }
    case .Thread:
        for arg,i in record.args { if i<len(info.params) {
            if record.predicates[i]!=GUARD_UNKNOWN { b.boolean_args[{call,info.params[i]}]=record.predicates[i] }
            site:=idx.call_sites[call]; site.binding=record.arg_bindings[i]
            b.call_operands[{call,info.params[i],arg}]=i
            flow(idx,has,pts,queue,arg,info.params[i],call,memory_add_evidence(idx,.Thread,site,call))
        } }
    case .Callback:
        // Data escapes to the callback. Registration itself is not a
        // synchronous call to a procedure that frees the argument.
        for arg,i in record.args { if i<len(info.params) {
            site:=idx.call_sites[call]; site.binding=record.arg_bindings[i]
            b.call_operands[{call,info.params[i],arg}]=i
            event:=memory_add_evidence(idx,.Callback,site,call)
            flow(idx,has,pts,queue,arg,info.params[i],call if record.inline_callback else 0,event)
        } }
    }
    cleanup_call_target(idx,call,entry,record.mode==.Call || record.inline_callback)
}
// Summarize the alternatives that free each parameter with a given allocator.
// Instantiate that predicate at each synchronous call, including wrapper calls.
cleanup_release_summaries :: proc(b:^Cleanup_Builder) {
    idx:=b.index
    async:=make(map[int]bool,b.scratch); ambiguous:=make(map[int]bool,b.scratch)
    for record in idx.indirect {
        if record.mode!=.Call { async[record.call]=true }
        else { ambiguous[record.call]=len(idx.call_targets[record.call])>1 || record.possible_external }
    }
    for entry,info in b.procs { for id,j in info.params {
        idx.release_params[id]={entry,j}
        if backing,ok:=b.descriptor_inputs[id]; ok { idx.release_params[backing]={entry,j} }
    } }
    summaries:=make(map[[2]int]Cleanup_Predicate,b.scratch)
    at_call:=make(map[[3]int]int,b.scratch)
    memo:=make(map[Cleanup_Predicate]Cleanup_Predicate,b.scratch)
    queue:=make([dynamic]int,b.scratch)
    for _,i in idx.releases { append(&queue,i) }
    for head:=0;head<len(queue);head+=1 {
        i:=queue[head]
        if before,ok:=b.descriptor_unchanged[idx.releases[i].value]; ok { idx.releases[i].value=before }
        release:=idx.releases[i]
        param,ok:=idx.release_params[release.value]
        if !ok || param[0]!=release.site.entry { continue }
        incoming:=cleanup_edges(idx.backward,release.value)
        key:=[2]int{release.value,release.allocator}
        guard:=release.guard
        if previous,exists:=summaries[key]; exists {
            guard=cleanup_or(&idx.conditions,previous,guard)
            if previous==guard { continue }
        }
        summaries[key]=guard
        for arc in incoming.arcs {
            edge:=cleanup_bound(incoming,arc)
            if edge.call>=0 || async[-edge.call] { continue }
            call:= -edge.call
            site:=idx.call_sites[call]; site.label=site.text
            clear(&memo)
            applied:=cleanup_substitute_guard(b,guard,call,&memo)
            if depth,known:=b.literal_counts[{call,1-param[1]}]; known && release.through==0 && guard!=GUARD_FALSE {
                if step:=cleanup_countdown_step(b,param,release); step!=0 {
                    applied=GUARD_TRUE
                    if depth>0 { idx.countdown_steps[call]=step }
                }
            }
            applied=cleanup_address_guard(idx,b.call_offsets[{call,release.value}],applied)
            applied=cleanup_and(&idx.conditions,loop_element_release(idx,site,edge.to,b.scratch),applied)
            if ambiguous[call] {
                selected:=idx.callable_guards[{call,release.value}]
                applied=cleanup_and(&idx.conditions,applied,selected)
            }
            if applied==GUARD_FALSE { continue }
            allocator:=release.allocator
            inputs:=cleanup_edges(idx.backward,allocator)
            for arc in inputs.arcs { input:=cleanup_bound(inputs,arc); if input.call==edge.call { allocator=input.to; break } }
            instance:=[3]int{call,edge.to,allocator}
            if ri,exists:=at_call[instance]; exists {
                combined:=cleanup_or(&idx.conditions,idx.releases[ri].guard,applied)
                if combined!=idx.releases[ri].guard { idx.releases[ri].guard=combined; append(&queue,ri) }
            } else {
                ri:=len(idx.releases); at_call[instance]=ri; append(&queue,ri)
                operand,known:=b.call_operands[{call,release.value,edge.to}]
                info:=b.procs[param[0]]
                backing:=release.value!=info.params[param[1]]
                append(&idx.releases,Cleanup_Release{site=site,argument=operand if known else -1,descriptor_argument=backing,value=edge.to,slot=idx.field_slot[edge.to],allocator=allocator,through=param[0]+1,guard=applied})
            }
            ri:=at_call[instance]; sources:=idx.release_sources[ri]; link:=[2]int{call,i}
            if !slice.contains(sources[:],link) { append(&sources,link); idx.release_sources[ri]=sources }
        }
    }
    sources:=make(map[int]int,b.scratch)
    for &release in idx.releases {
        release.evidence=release.value
        param,ok:=idx.release_params[release.value]
        if !ok || param[0]!=release.site.entry { continue }
        if id,seen:=sources[release.value]; seen { release.evidence=id; continue }
        inputs:=cleanup_edges(idx.backward,release.value)
        specialized:=false
        for arc in inputs.arcs { edge:=cleanup_bound(inputs,arc); if edge.call<0 && !async[-edge.call] { specialized=true; break } }
        if !specialized { continue }
        release.evidence=0
        for arc in inputs.arcs {
            edge:=cleanup_bound(inputs,arc)
            if edge.call<0 && !async[-edge.call] { continue }
            if release.evidence==0 { release.evidence=cleanup_id(idx) }
            cleanup_link(idx,edge.to,release.evidence,-edge.call,edge.path,edge.kind)
        }
        sources[release.value]=release.evidence
    }
}
