package selectors

State :: enum { Ready, Finished }

read_state :: proc() -> State {
    return State.Ready
}
