package model

Status :: enum { Sleeping, Ready, Exited }
Task :: struct { state: Status }
wake :: proc(task: ^Task) { task.state = .Ready }
