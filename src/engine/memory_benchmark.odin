package engine

import "base:runtime"
import "core:encoding/json"
import "core:fmt"
import "core:hash/xxhash"
import "core:mem"
import "core:sync"
import "core:time"
// One benchmark process owns one project/open. No profiling storage, clocks
// or query tracking in a normal build. Times are inclusive unless split by lap.
MEMORY_BENCH :: #config(ODVISER_MEMORY_BENCH, false)
Bench_Time :: enum {
    partition_attach, partition_capture, group_validate, group_capture, group_replay, group_walk, group_check,
    transfer_build, transfer_fallback, catalog, discovery, parse_waves, syntax_tasks, deferred_syntax, index_load, index_save,
    index, declarations, procedures, linking, row_freeze, row_identity, row_rebind, row_shift, points_to, field_versions, field_emit, field_origins,
    point_setup, point_wave, point_fallback, field_prepare, field_closure, field_receivers, field_schedule, field_bodies, field_flush,
    allocator_groups, allocator_slices, allocator_roles, allocator_plan, other_origins, release_seeds,
    overview, preparation, allocator_search, allocator_merge, allocator_followup,
    release_resolution, release_effects, release_origins, store_escape_origins, outcomes,
    named_results, name_probe, name_slice, name_project, name_flow, owner_setup, owner_releases, owner_release_origins, store_prepare,
    store_common, store_plan, store_batch, store_queries, owner_matching, local_hazards,
    order, order_batch, async_lifetime, borrows, summaries, allocator_lifetimes,
    order_slice, order_arguments, order_graph, lifetime_index, lifetime_origins, lifetime_paths, lifetime_resets,
    summary_rows, warning_sort, summary_counts, local_reads, local_duplicates, store_collect,
    first_lookup, first_outcome, first_warning, first_reset, reset_dispatch, repeat_outcome, map_build, verification, memory_key, memory_load, memory_save, encode, decode,
    flow_tasks, trace_tasks, search_tasks, search_batch, order_tasks, lifetime_tasks,
}
Bench_Count :: enum {
    connected_seeds,connected_bytes,connected_rows,connected_edges,connected_shared,connected_trims,connected_plain,connected_changed,connected_reads,
    group_candidates, group_hits, group_verified, group_bytes, group_links, group_invalid, group_declines,
    partition_headers,graph_link_inputs,external_shared,partition_hits,partition_edges,partition_values,partition_rows,partition_created,partition_bytes,
    graph_producers,graph_skipped,graph_emitted,graph_compared,graph_synthetic,graph_values,
    graph_forward_written,graph_reverse_written,graph_arcs_packed,graph_temp_allocations,graph_temp_bytes,graph_batch_details_avoided,
    rows_forward_shared, rows_backward_shared, row_bytes, row_obsolete_bytes, row_links_avoided,
    row_pins,row_previous_bytes,row_shared_slab_bytes,row_slab_count,row_pool_reserved,row_pool_used,row_pool_allocations,
    row_directory_bytes,row_owner_bytes,row_ref_bytes,row_translation_bytes,row_producer_bytes,row_producer_spare,
    row_prior_bytes,row_witness_bytes,row_record_bytes,row_record_reserved,row_evidence_bytes,row_forward_bytes,row_reverse_bytes,
    row_identity_bytes,row_translated,row_translated_arcs,row_ambiguous,row_rejected,
    row_values_new, row_values_removed, row_values_bound, row_links_new, row_links_removed, row_links_replaced,
    transfer_queries, transfer_hits, transfer_entries, transfer_rows, transfer_retries, transfer_order_declines, transfer_one_off,
    transfer_names, transfer_ancestors, transfer_interfaces, transfer_owners,
    transfer_avoided_states, transfer_avoided_edges, transfer_arena_bytes,
    probe_steps, probe_findings, map_outcomes, lifetime_origin_work, lifetime_origin_nodes, lifetime_path_nodes,
    body_walks, body_replays, body_captures, body_verified, body_replay_links, body_record_links, body_record_bytes, body_invalidated, body_invalidated_links,
    incremental_bodies, incremental_body_hits,
    incremental_procedures, incremental_procedure_hits,
    incremental_candidates, incremental_hits, incremental_states, incremental_saved, incremental_trivia,
    memory_parts, memory_raw_bytes, memory_stored_bytes, memory_reused_parts,
    partition_projection_saved, point_reserve, point_extra_work, condition_extra_nodes, condition_extra_pairs,
    cached_files, procedures, point_items, point_pending, slots, field_accesses,
    point_edges, point_aliases, point_access_checks, point_nodes, point_pairs,
    field_parents, field_summaries, field_controls, field_calls, field_targets, field_matches, field_facts, field_scanned, field_ids,
    flow_states, flow_edges, flow_limits, duplicate_seed_queries, summary_hits,
    name_ids, name_slice_values, name_probe_states, name_flow_states, name_flow_limits,
    trace_guards, trace_paths, trace_groups, trace_states, trace_limits, frame_comparisons, parent_edges, owner_stores,
    owner_terminal, owner_origin_reused, owner_group_checks, owner_candidates, owner_release_pairs, local_use_pairs, local_release_pairs,
    search_slots_ns, order_slots_ns, order_work, lifetime_work, lifetime_limits,
    condition_node_rejections, conjunction_rejections, condition_work_rejections,
    store_summary_ready, store_plan_declined, store_plan_rows, store_plan_edges, store_plan_states, store_reused, memory_loads, memory_saves,
}
Bench_Allocation :: enum { None, Ancestors, Origins, Reach, Strict, Values, Other, Definite, Possible, Backward }
when MEMORY_BENCH {
    Bench_Search :: struct {
        query:Bench_Allocation, owner,seeds,states,queued,edges,matches,observations,frames:int,
        elapsed_ns,collect_ns:i64, limited:bool,
    }
    Bench_Storage :: struct {
        root, overview, builder, image: Bench_Region,
        worker_outputs:[dynamic]Bench_Region,
        slice_workers,name_workers:int,
        reach_workers,followup_workers,store_workers,origin_workers,order_workers,lifetime_workers:int,
        graph_pages,graph_used,graph_spare,graph_details,graph_annotated:int,
        maps,map_payload,map_reserved,arrays,array_spare:int,
        string_bytes,unique_string_bytes,unique_strings,wire_capacity:int,
        rss_before_save,rss_after_index,rss_after_overview:int,
    }
    bench_storage:Bench_Storage
    bench_search_count:int
    bench_searches:[4096]Bench_Search
    bench_origin: time.Tick
    bench_times, bench_calls: [Bench_Time]i64
    bench_counts: [Bench_Count]i64
    bench_recent: [65536]u64
    @(thread_local)
    bench_parent_edges: int
    @(thread_local)
    bench_local_flow_states:int

    bench_start :: proc() { bench_origin = time.tick_now() }

    // Fingerprint repeated seed vectors within the same search class. This
    // bounded direct-mapped sample is never used to reuse semantic answers.
    bench_seeds :: proc(seeds: []int, opts: Cleanup_Flow_Options, limit: int) {
        flags := [7]int{int(opts.backward), int(opts.origins != nil), int(opts.definite_receivers),
                        int(opts.window != nil), opts.path, opts.site_entry, limit}
        key := xxhash.XXH64(mem.slice_to_bytes(seeds), xxhash.XXH64(mem.ptr_to_bytes(&flags), 1))
        if key != 0 && sync.atomic_exchange(&bench_recent[key % len(bench_recent)], key) == key {
            bench_add(.duplicate_seed_queries, 1)
        }
    }

    bench_emit :: proc(c: ^Catalog, idx: ^Cleanup_Index, o: ^Memory_Overview, hit: bool, first_ns, ready_ns: i64, arena:^mem.Dynamic_Arena) {
        report: struct {
            storage:Bench_Storage,
            searches:[]Bench_Search, omitted_searches:int,
            retained_rss_bytes, arena_blocks, arena_large_allocations: int,
            times_ns, calls, counts: map[string]i64,
            first_usable_ns, complete_ns: i64,
            cache_hit: bool,
            files, declarations, errors, values, edges, fields, allocations, outcomes, releases, reads, stores, resets, owners, groups, warnings, conditions, conjunctions: int,
            limits: struct {
                overview, points, conditions, allocator, reset: bool,
                order, async, ownership, borrow, outcomes, summarized_loops, summarized_containers: int,
            },
        }
        for graph,direction in ([2]Cleanup_Graph{idx.forward,idx.backward}) {
            for page in graph.pages {
                if page==nil { continue }
                bench_storage.graph_pages+=size_of(Cleanup_Graph_Page)
                for &row in page {
                    bench_storage.graph_used+=row.count*size_of(Cleanup_Arc)
                    bench_storage.graph_spare+=(len(row.buffer)-row.count)*size_of(Cleanup_Arc)
                    for arc in row.buffer[:row.count] {
                        if arc.endpoint>=0 { continue }
                        bench_storage.graph_annotated+=1
                        if hit || direction==0 || arc.detail.call!=0 {
                            bench_storage.graph_details+=size_of(Cleanup_Arc_Detail)
                        }
                    }
                }
            }
        }
        report.storage=bench_storage
        defer { delete(bench_storage.worker_outputs); bench_storage.worker_outputs=nil }
        report.searches=bench_searches[:min(bench_search_count,len(bench_searches))]
        report.omitted_searches=bench_search_count-len(report.searches)
        report.retained_rss_bytes=bench_resident()
        report.arena_blocks=len(arena.used_blocks)+len(arena.unused_blocks)+int(arena.current_block!=nil)
        report.arena_large_allocations=len(arena.out_band_allocations)
        report.first_usable_ns=first_ns; report.complete_ns=ready_ns; report.cache_hit=hit
        for k in Bench_Time {
            label:=fmt.aprintf("%v",k)
            report.times_ns[label]=sync.atomic_load(&bench_times[k])
            report.calls[label]=sync.atomic_load(&bench_calls[k])
        }
        for k in Bench_Count { report.counts[fmt.aprintf("%v",k)]=sync.atomic_load(&bench_counts[k]) }
        report.files=len(c.sources); report.declarations=len(c.entries)
        for d in c.diagnostics { if !d.warning { report.errors+=1 } }
        report.values=idx.next
        for page in idx.forward.pages { if page!=nil { for &row in page^ { report.edges+=row.count } } }
        report.fields=len(idx.fields); report.allocations=len(idx.allocations)
        report.releases=len(idx.releases); report.stores=len(idx.stores); report.reads=len(idx.reads)
        report.resets=len(idx.resets); report.owners=len(o.owners); report.groups=len(o.allocators)
        report.warnings=len(o.warnings); report.conditions=len(idx.conditions.nodes)
        report.conjunctions=len(idx.conditions.conjunctions)
        l:=&report.limits
        l.overview=o.limited; l.points=idx.points_limited; l.conditions=idx.conditions.limited
        l.allocator=idx.allocator_limited; l.reset=idx.reset_flow_limited
        l.order=o.order_limited; l.async=o.async_limited
        l.summarized_loops=o.summarized_loops; l.summarized_containers=len(idx.summarized_containers)
        for row in idx.ownership { if row.limited { l.ownership+=1 } }
        for row in o.borrows { if row.limited { l.borrow+=1 } }
        for &a in o.allocations {
            report.outcomes+=len(a.outcomes)
            for &x in a.outcomes { if x.limited || x.lifetime.state==.Incomplete { l.outcomes+=1 } }
        }
        data,err:=json.marshal(report)
        if err==nil { fmt.println("ODVISER_BENCH",string(data)) }
    }
}

// Track backing blocks only, so ordinary arena suballocations stay cheap.
Bench_Region :: struct { live,peak,total,allocations:i64 }
when MEMORY_BENCH { Bench_Backing :: struct { tracker:mem.Tracking_Allocator } }
else { Bench_Backing :: struct {} }
bench_backing :: proc(b:^Bench_Backing)->mem.Allocator {
    heap:=runtime.heap_allocator()
    when MEMORY_BENCH {
        mem.tracking_allocator_init(&b.tracker,heap,heap)
        return mem.tracking_allocator(&b.tracker)
    } else { return heap }
}
when MEMORY_BENCH {
    bench_region :: proc(b:^Bench_Backing)->Bench_Region {
        t:=&b.tracker
        return {t.current_memory_allocated,t.peak_memory_allocated,t.total_memory_allocated,t.total_allocation_count}
    }
    bench_release :: proc(b:^Bench_Backing) {
        assert(b.tracker.current_memory_allocated==0)
        mem.tracking_allocator_destroy(&b.tracker)
    }
}

bench_flow_states :: #force_inline proc()->int {
    when MEMORY_BENCH { return bench_local_flow_states }
    else { return 0 }
}
bench_now :: #force_inline proc() -> i64 {
    when MEMORY_BENCH { return i64(time.tick_since(bench_origin)) }
    else { return 0 }
}
bench_add :: #force_inline proc(k: Bench_Count, n: int) {
    when MEMORY_BENCH { sync.atomic_add(&bench_counts[k], i64(n)) }
}
bench_end :: #force_inline proc(k: Bench_Time, start: i64) {
    when MEMORY_BENCH {
        sync.atomic_add(&bench_times[k], bench_now()-start)
        sync.atomic_add(&bench_calls[k], i64(1))
    }
}
bench_lap :: #force_inline proc(k: Bench_Time, start: ^i64) {
    when MEMORY_BENCH { bench_end(k,start^); start^=bench_now() }
}
