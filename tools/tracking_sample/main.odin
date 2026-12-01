package main

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:time"
import sample "../../tests/fixtures/memory_runtime"

main :: proc() {
    snapshot:=sample.observe(fmt.aprintf("sample-%d-%d",os.get_pid(),time.now()._nsec),false)
    bytes,err:=json.marshal(snapshot,{pretty=true}); assert(err==nil)
    fmt.println(string(bytes))
}
