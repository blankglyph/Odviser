package engine

import "core:encoding/json"
import "core:strings"
import "core:unicode/utf8"

literal_storage_sockets :: proc(sockets:[]Socket) -> [dynamic]Socket {
    result:=make([dynamic]Socket,len(sockets),context.temp_allocator); copy(result[:],sockets)
    for &socket in result {
        socket.default_value_bytes=nil
        if !utf8.valid_string(socket.default_value) { socket.default_value_bytes=transmute([]u8)socket.default_value; socket.default_value="" }
    }
    return result
}

// Serialize copies, never changing the live graph. Odin strings can contain
// bytes that are not UTF-8, while JSON strings cannot represent those bytes.
// Optional byte arrays preserve them without changing the format version or IDs.
marshal_project :: proc(p:^Project,root:="") -> ([]u8,json.Marshal_Error) {
    serial:=p^
    serial.graphs=make([dynamic]Graph,len(p.graphs),context.temp_allocator); copy(serial.graphs[:],p.graphs[:])
    defer {
        for graph in serial.graphs {
            for node in graph.nodes { delete(node.inputs); delete(node.outputs); delete(node.archived_operator_inputs) }
            delete(graph.nodes)
        }
        delete(serial.graphs)
    }
    for &graph in serial.graphs {
        original:=graph.nodes
        graph.nodes=make([dynamic]Node,len(original),context.temp_allocator); copy(graph.nodes[:],original[:])
        for &node in graph.nodes {
            node.value_bytes=nil
            if !utf8.valid_string(node.value) { node.value_bytes=transmute([]u8)node.value; node.value="" }
            node.inputs=literal_storage_sockets(node.inputs[:])
            node.outputs=literal_storage_sockets(node.outputs[:])
            node.archived_operator_inputs=literal_storage_sockets(node.archived_operator_inputs[:])
        }
    }
    // In-memory undo and document snapshots keep live catalog identities.
    if root!="" {
        context.allocator=context.temp_allocator
        prepare_disk_identities(&serial,root)
    }
    return json.marshal(serial,{pretty=true,use_enum_names=true})
}

restore_literal_bytes :: proc(p:^Project) {
    for &graph in p.graphs { for &node in graph.nodes {
        if len(node.value_bytes)>0 { node.value=strings.clone(string(node.value_bytes)); delete(node.value_bytes); node.value_bytes=nil }
        for sockets in ([] []Socket{node.inputs[:],node.outputs[:],node.archived_operator_inputs[:]}) {
            for &socket in sockets { if len(socket.default_value_bytes)>0 {
                socket.default_value=strings.clone(string(socket.default_value_bytes)); delete(socket.default_value_bytes); socket.default_value_bytes=nil
            } }
        }
    } }
}
