package depot

import "core:fmt"
import "route"

MAX_WEIGHT :: 30

parcels_sent: int

Parcel :: struct {
	id:     int,
	weight: int,
	zone:   route.Zone,
}

main :: proc() {
	parcels := []Parcel{{1, 4, .Local}, {2, 12, .Regional}, {3, 45, .Regional}}
	for &parcel in parcels {
		ship(&parcel, describe)
	}
	fmt.println("Parcels sent:", parcels_sent)
}

ship :: proc(parcel: ^Parcel, label: proc(parcel: ^Parcel) -> string) {
	if !accept(parcel^) {
		fmt.println("Rejected", label(parcel))
		return
	}
	when ODIN_DEBUG {
		audit(parcel^)
	}
	van := route.pick_van(parcel.zone)
	route.load(van, parcel.weight)
	parcels_sent += 1
}

accept :: proc(parcel: Parcel) -> bool {
	return parcel.weight <= MAX_WEIGHT
}

describe :: proc(parcel: ^Parcel) -> string {
	return fmt.tprintf("parcel %d (%d kg)", parcel.id, parcel.weight)
}

audit :: proc(parcel: Parcel) {
	fmt.println("Audit", parcel.id, parcel.zone)
}
