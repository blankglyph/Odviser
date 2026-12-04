#+feature dynamic-literals
package acceptance

import "core:mem"
import "core:strings"
import "core:testing"
import e "../src/engine"

@test
memory_procedure_literals_bind_targets_arguments_results_and_context :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena)
    defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=e.absolute_path("tests/fixtures/memory_literals")
    config:=e.Config{odin_root=ODIN_ROOT}
    cache:=e.index_cache_path(test_root(t,"literal-source-identities"))
    cold:=e.build_catalog(root,&config,nil,cache)
    catalog:=e.build_catalog(root,&config,nil,cache)
    if !expect_same_catalog(t,&catalog,&cold,"cached procedure literals") { return }
    keys:map[string]bool
    for entry,i in catalog.entries {
        if !entry.nested_literal { continue }
        testing.expect(t,entry.body!=nil && cold.entries[i].nested_literal && entry.key not_in keys)
        keys[entry.key]=true
    }
    testing.expect(t,len(keys)>=14)
    idx:=e.build_cleanup_index(&catalog)
    overview:=e.memory_overview(&idx,&catalog)
    lookup:=e.memory_evidence_index(&idx,&overview)
    // Number of records is checked as well as their targets. Multiple lines
    // can invoke the same body; assignment can also change the body.
    counts:map[string]int
    replacements:map[string]int
    for r in idx.indirect {
        site:=idx.call_sites[r.call]
        caller:=catalog.entries[site.entry].name
        counts[caller]+=1
        ts:=idx.call_targets[r.call]
        name:=""
        if len(ts)==1 { name=catalog.entries[ts[0]].name }
        switch caller {
        case "locals": testing.expect(t,name=="locals.make_value" && r.reason==.Resolved)
        case "field": testing.expect(t,name=="field.make_value" && r.reason==.Resolved)
        case "global_table": testing.expect(t,name=="provider.make_value" && r.reason==.Resolved)
        case "replace_field":
            if !testing.expect(t,name=="replace_field.table.make_value" && r.reason==.Resolved) { continue }
            replacements["before" if strings.contains(site.text,"before") else "after"]=catalog.entries[ts[0]].source.offset
        case "known_callback","worker":
            testing.expect(t,strings.has_prefix(name,strings.concatenate({caller,".proc@"})) && r.reason==.Resolved)
            testing.expect(t,r.mode==(.Callback if caller=="known_callback" else .Thread))
        case "sort_items":
            testing.expect(t,r.inline_callback && r.mode==.Callback && r.reason==.Resolved && strings.has_prefix(name,"sort_items.proc@"))
        case "hooks":
            testing.expect(t,!r.inline_callback && r.mode==.Callback && r.reason==.Resolved && (name=="hooks.handler" || strings.has_prefix(name,"hooks.proc@")))
        case "opaque_callback":
            testing.expect(t,len(ts)==0 && r.reason==.Missing_Callback_Contract && r.mode==.Callback)
            if testing.expect_value(t,len(r.supplied_targets),1) {
                testing.expect(t,strings.has_prefix(catalog.entries[r.supplied_targets[0]].name,"opaque_callback.proc@"))
            }
        case "dispatch_mixed": testing.expect(t,strings.has_prefix(name,"source_value.proc@")); testing.expect(t,r.reason==.Caller_Value && r.possible_external)
        case "runtime_choice","editable":
            testing.expect(t,r.reason==.Runtime_Value && r.possible_external)
            expected:=0 if site.label=="g" else 1
            testing.expect_value(t,len(ts),expected)
        case "invoke","call_factory","factory_with_allocator","default_hook":
            testing.expect_value(t,len(ts),2)
            for target in ts { testing.expect(t,catalog.entries[target].nested_literal) }
        case "returned_table":
            testing.expect_value(t,name,"returned_table.factory" if site.label=="factory" else "returned_table.factory.make_value")
        case: testing.expectf(t,false,"Unexpected indirect record %s %s",caller,site.text)
        }
    }
    expected_counts:=map[string]int{"locals"=2,"field"=1,"global_table"=1,"replace_field"=2,"known_callback"=1,"worker"=1,
        "opaque_callback"=1,"runtime_choice"=2,"editable"=1,"invoke"=1,"returned_table"=2,"call_factory"=1,"hooks"=2,"sort_items"=1,"factory_with_allocator"=1,"dispatch_mixed"=1,"default_hook"=1}
    for name,want in expected_counts {
        testing.expectf(t,counts[name]==want,"%s: got %d calls, expected %d",name,counts[name],want)
    }
    testing.expect(t,replacements["before"]>0 && replacements["after"]>replacements["before"])

    expected:=map[string]e.Memory_Fate{
        "hooks.database"=.Released,"hooks.cookie"=.Released,"hooks.data"=.Released,
        "choose_default.released"=.Released,"choose_default.retained"=.Unreleased,
        "known_callback.p"=.Released,"worker.p"=.Released,"opaque_callback.cookie"=.Handed_Off,"opaque_callback.other"=.Handed_Off,
        "distinct_callers.kept"=.Released,"distinct_callers.discarded"=.Unreleased,
        "field.make_value.strings.clone"=.Released,"provider.make_value.strings.clone"=.Released,
        "replace_field.table.make_value.strings.clone"=.Released,"returned_table.factory.make_value.strings.clone"=.Released,
    }
    locals,returns,scoped:=0,0,0
    for a,i in idx.allocations {
        caller:=catalog.entries[a.site.entry].name
        result:=overview.allocations[i]
        if caller=="locals.make_value" {
            locals+=1
            testing.expect(t,result.fate==.Mixed && len(result.outcomes)==2)
            for x in result.outcomes {
                if strings.contains(idx.call_sites[x.call].text,"kept") {
                    testing.expect(t,x.fate==.Released && overview.allocators[x.allocator].label=="context.allocator")
                } else { testing.expect(t,x.fate==.Temp && overview.allocators[x.allocator].label=="context.temp_allocator") }
            }
        } else if strings.has_prefix(caller,"scoped_returns.proc@") {
            scoped+=1
            if !testing.expect_value(t,len(result.outcomes),1) { continue }
            x:=result.outcomes[0]
            want:=e.Memory_Fate.Released
            // Identify the caller by the allocator actually passed at the
            // source site enclosing this body, independent of the engine edge.
            for _,caller_site in idx.call_sites {
                if catalog.entries[caller_site.entry].name=="scoped_returns" && caller_site.source.offset<a.site.source.offset && caller_site.source.end_offset>=a.site.source.end_offset {
                    if strings.contains(caller_site.text,"context.temp_allocator") { want=.Temp }
                }
            }
            testing.expect_value(t,x.fate,want)
            kind:=e.Memory_Allocator_Kind.Temp if want==.Temp else .Context
            testing.expect(t,result.allocators=={kind} && overview.allocators[x.allocator].kind==kind)
        } else if strings.has_prefix(caller,"sort_items.proc@") { testing.expect(t,result.fate==.Temp)
        } else if strings.has_prefix(caller,"distinct_returns.proc@") {
            returns+=1
            if !testing.expect_value(t,len(result.outcomes),1) { continue }
            x:=result.outcomes[0]
            name:=idx.call_result_names[x.call]
            testing.expect(t,name=="kept" || name=="lost")
            testing.expect_value(t,x.fate,e.Memory_Fate.Released if name=="kept" else .Unreleased)
            // Identical source text occurs twice. Only the enclosing call
            // whose span contains this literal can receive its allocation.
            path:=e.memory_evidence(&lookup,{.Outcome,i,0})
            testing.expect_value(t,path.stop,e.Memory_Evidence_Stop.Complete if name=="kept" else .No_Release_Observed)
            release:=false
            for step in path.steps {
                if step.kind==.Release { release=true; testing.expect_value(t,step.site.text,"free(kept)") }
                if step.kind==.Allocation { testing.expect_value(t,step.site.source,a.site.source) }
                if step.kind==.Result && catalog.entries[step.site.entry].name=="distinct_returns" {
                    testing.expect_value(t,step.call,x.call)
                }
            }
            testing.expect_value(t,release,name=="kept")
            invocation:=idx.call_sites[x.call].source
            testing.expect(t,invocation.offset<a.site.source.offset && invocation.end_offset>=a.site.source.end_offset)
        } else {
            key:=strings.concatenate({caller,".",a.site.label})
            want,present:=expected[key]
            testing.expectf(t,present && result.fate==want,"%s has fate %v",key,result.fate)
            delete_key(&expected,key)
        }
    }
    testing.expect(t,locals==1 && returns==2 && scoped==2 && len(expected)==0)
}
