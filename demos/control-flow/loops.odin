package control_flow

dispatch_after_checks :: proc(checks: []bool) {
    for cleared in checks {
        if cleared {
            break
        } else {
            continue
        }
    }
    dispatch()
}

sum_weights :: proc(weights: []int) -> int {
    total := 0
    for weight in weights {
        if weight < 0 {
            break
        }
        if weight == 0 {
            continue
        }
        total += weight
    }
    return total
}
