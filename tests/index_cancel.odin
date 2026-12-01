package acceptance

import "core:testing"
import "core:mem"
import "core:time"
import e "../src/engine"

@test
build_catalog_stops_when_its_job_requests_it :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=e.absolute_path("tests/fixtures/explore"); config:=e.Config{}
    complete:=e.build_catalog(root,&config)
    testing.expect(t,!complete.cancelled && len(complete.entries)>0 && complete.file_count>0)
    stopped:e.Job; stopped.stop_requested=true
    cancelled:=e.build_catalog(root,&config,&stopped)
    testing.expect(t,cancelled.cancelled && len(cancelled.entries)==0 && cancelled.file_count==0)
}

@test
stopping_an_index_job_ends_it_without_finishing_the_index :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    // Odviser's own source takes far longer to index than a stop request takes to arrive.
    job:=e.start_job(.Index,e.absolute_path("src"),e.Config{})
    started:=time.tick_now(); e.stop_job(job); wait_job(t,job)
    testing.expect(t,job.catalog.cancelled && job.exit_code==-1)
    testing.expectf(t,time.tick_since(started)<2*time.Second,"Stopped index job took %v",time.tick_since(started))
    e.destroy_job(job)
}
