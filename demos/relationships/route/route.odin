package route

import "core:fmt"

Zone :: enum {
	Local,
	Regional,
}

Van :: struct {
	name: string,
	zone: Zone,
	load: int,
}

vans := [Zone]Van {
	.Local    = {"Courier", .Local, 0},
	.Regional = {"Freight", .Regional, 0},
}

pick_van :: proc(zone: Zone) -> ^Van {
	return &vans[zone]
}

load :: proc(van: ^Van, weight: int) {
	van.load += weight
	fmt.println("Loaded", weight, "kg into", van.name)
}
