package state_effects

Player :: struct {
    health: int,
    scores: []int,
}

observe :: proc(p: ^Player) -> int { return p.health }
unused :: proc(p: ^Player) {}
change :: proc(p: ^Player) { p.health += 1 }
restore :: proc(p: ^Player) { before := p.health; p.health = 0; p.health = before }
reset :: proc(p: ^Player) { p^ = {} }
choose :: proc(a, b: ^Player) { a.health = b.health }
delayed :: proc(p: ^Player, ok: bool) { if ok { defer p.health = 1 } }
element :: proc(xs: []int) { xs[0] = 3 }

alias :: proc(p: ^Player) { q := p; q.health = 4 }
field_alias :: proc(p: ^Player) { n := &p.health; n^ = 1 }
copy_value :: proc(p: ^Player) { q := p^; q.health = 4 }
shared :: proc(p: ^Player) { q := p^; q.scores[0] = 5 }
rebind :: proc(a, b: ^Player) { q := a; q = b; q.health = 2 }

relay :: proc(p: ^Player) { q := p; change(q) }
copy_call :: proc(p: ^Player) { q := p^; change(&q) }
forward :: proc(p: ^Player) -> int { return observe(p) }
reorder :: proc(a, b: ^Player) { choose(b = a, a = b) }

escaped: ^Player
publish :: proc(p: ^Player) { escaped = p }
opaque :: proc(p: ^Player, f: proc(^Player)) { f(p) }
