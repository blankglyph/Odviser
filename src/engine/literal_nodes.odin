package engine

import "core:fmt"
import "core:strings"
import "core:unicode/utf8"

character_node :: proc(n:^Node) -> bool { return n!=nil && n.kind==.Literal && n.type_name=="rune" }
text_literal_node :: proc(n:^Node) -> bool { return string_node(n) || character_node(n) }

character_literal_value :: proc(source:string) -> (value:rune,error:string) {
    decoded,err:=quoted_literal_value(source,true); if err!="" { return 0,err }; defer delete(decoded)
    point,width:=utf8.decode_rune_in_string(decoded)
    if width==0 || width!=len(decoded) || point==utf8.RUNE_ERROR && width==1 { return 0,"A character literal must contain exactly one Unicode code point" }
    return point,""
}

literal_node_expression :: proc(n:^Node) -> (expression,error:string) {
    if n==nil || n.kind!=.Literal { return "","Select a literal node" }
    if string_node(n) && n.literal_source_mode {
        value,err:=string_literal_value(n.literal_source); if err!="" { return "",err }; delete(value)
        return strings.clone(strings.trim_space(n.literal_source)),""
    }
    if character_node(n) {
        // Older generic Literal cards could hold a numeric rune value.
        if !n.literal_source_mode && !strings.has_prefix(strings.trim_space(n.value),"'") { return input_default_expression("rune",n.value) }
        _,err:=character_literal_value(n.value); if err!="" { return "",err }
        return strings.clone(strings.trim_space(n.value)),""
    }
    return input_default_expression(n.type_name,n.value)
}

literal_node_edit_text :: proc(n:^Node) -> string {
    if string_node(n) && n.literal_source_mode { return n.literal_source }; return n.value
}

record_literal_text :: proc(g:^Graph,id:Id,text:string) -> string {
    if g==nil { return "Open an authored graph" }; if g.read_only { return "Source graphs are read-only" }
    n:=node_by_id(g,id); if !text_literal_node(n) { return "Select a String or Character node" }
    if character_node(n) { n.name="Character"; n.literal_source_mode=true; n.value=strings.clone(text); _,err:=character_literal_value(text); return err }
    if !n.literal_source_mode { return record_string_value(g,id,text) }
    n.literal_source=strings.clone(text)
    value,err:=string_literal_value(text); if err!="" { return err }; n.value=value; return ""
}

record_string_literal_mode :: proc(g:^Graph,id:Id,source_mode:bool) -> string {
    if g==nil { return "Open an authored graph" }; if g.read_only { return "Source graphs are read-only" }
    n:=node_by_id(g,id); if !string_node(n) { return "Select a String node" }
    if source_mode==n.literal_source_mode { return "" }
    if source_mode { n.literal_source=fmt.aprintf("%q",n.value) }
    else { value,err:=string_literal_value(n.literal_source); if err!="" { return err }; n.value=value }
    n.literal_source_mode=source_mode; return ""
}
