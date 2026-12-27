package state_query

import m "model"

wake :: proc(task: ^m.Task) { task.state = .Ready }
notify_exit :: proc(task: ^m.Task) { task.state = .Exited }
wake_sleepers :: proc(task: ^m.Task) {
    if task.state == .Sleeping { m.wake(task) }
}
