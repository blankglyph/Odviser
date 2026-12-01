package engine

import "core:fmt"
import "core:math"
import "core:strconv"
import "core:strings"
import "core:mem"
import ast "core:odin/ast"
import parser "core:odin/parser"
import tokenizer "core:odin/tokenizer"

// Operation keys are serialized. Labels and socket layout remain presentation data.
Operator_Choice :: struct { key, label: string, arity: int }
Operator_Definition :: struct { key, label: string, arity: int, families: u8, boolean_result: bool }
OP_INTEGER :: u8(1)
OP_FLOAT :: u8(2)
OP_BOOL :: u8(4)
OP_STRING :: u8(8)
OP_NUMERIC :: OP_INTEGER | OP_FLOAT
OP_ALL :: OP_NUMERIC | OP_BOOL | OP_STRING
OPERATOR_TYPES := []string{"i32","int","i8","i16","i64","u32","uint","u8","u16","u64","f32","f64","bool","string"}
OPERATOR_DEFINITIONS :: []Operator_Definition{
    {"length","Length (len)",1,OP_STRING,false},
    {"add","Add (+)",2,OP_NUMERIC,false},
    {"subtract","Subtract (-)",2,OP_NUMERIC,false},
    {"multiply","Multiply (*)",2,OP_NUMERIC,false},
    {"divide","Divide (/)",2,OP_NUMERIC,false},
    {"multiply_add","Multiply Add",3,OP_NUMERIC,false},
    {"remainder","Remainder (%)",2,OP_INTEGER,false},
    {"modulo","Floored Modulo (%%)",2,OP_INTEGER,false},
    {"negate","Negate (-)",1,OP_NUMERIC,false},
    {"positive","Positive (+)",1,OP_NUMERIC,false},
    {"abs","Absolute",1,OP_NUMERIC,false},
    {"min","Minimum",2,OP_NUMERIC,false},
    {"max","Maximum",2,OP_NUMERIC,false},
    {"clamp","Clamp",3,OP_NUMERIC,false},
    {"equal","Equal (==)",2,OP_ALL,true},
    {"not_equal","Not Equal (!=)",2,OP_ALL,true},
    {"less","Less Than (<)",2,OP_NUMERIC|OP_STRING,true},
    {"less_equal","Less or Equal (<=)",2,OP_NUMERIC|OP_STRING,true},
    {"greater","Greater Than (>)",2,OP_NUMERIC|OP_STRING,true},
    {"greater_equal","Greater or Equal (>=)",2,OP_NUMERIC|OP_STRING,true},
    {"bit_and","Bitwise And (&)",2,OP_INTEGER|OP_BOOL,false},
    {"bit_or","Bitwise Or (|)",2,OP_INTEGER|OP_BOOL,false},
    {"bit_xor","Bitwise Xor (~)",2,OP_INTEGER|OP_BOOL,false},
    {"bit_clear","Clear Bits (&~)",2,OP_INTEGER,false},
    {"bit_not","Bitwise Not (~)",1,OP_INTEGER|OP_BOOL,false},
    {"shift_left","Shift Left (<<)",2,OP_INTEGER,false},
    {"shift_right","Shift Right (>>)",2,OP_INTEGER,false},
    {"and","Logical And (&&)",2,OP_BOOL,false},
    {"or","Logical Or (||)",2,OP_BOOL,false},
    {"not","Logical Not (!)",1,OP_BOOL,false},
    {"power","Power",2,OP_FLOAT,false},
    {"sqrt","Square Root",1,OP_FLOAT,false},
    {"sin","Sine",1,OP_FLOAT,false},
    {"cos","Cosine",1,OP_FLOAT,false},
    {"tan","Tangent",1,OP_FLOAT,false},
    {"asin","Arcsine",1,OP_FLOAT,false},
    {"acos","Arccosine",1,OP_FLOAT,false},
    {"atan","Arctangent",1,OP_FLOAT,false},
    {"atan2","Arctangent 2",2,OP_FLOAT,false},
    {"exp","Exponential",1,OP_FLOAT,false},
    {"log","Natural Logarithm",1,OP_FLOAT,false},
    {"round","Round",1,OP_FLOAT,false},
    {"floor","Floor",1,OP_FLOAT,false},
    {"ceil","Ceiling",1,OP_FLOAT,false},
    {"trunc","Truncate",1,OP_FLOAT,false},
}
operator_type_choices :: proc() -> []string { return OPERATOR_TYPES }
operator_type_mask :: proc(t:string) -> u8 {
    if t=="bool" { return OP_BOOL }; if t=="string" { return OP_STRING }
    if t=="f32" || t=="f64" { return OP_FLOAT }
    for v in ([]string{"int","uint","i8","i16","i32","i64","u8","u16","u32","u64"}) { if t==v { return OP_INTEGER } }
    return 0
}
operator_unsigned_type :: proc(t:string) -> bool {
    return t=="uint" || t=="u8" || t=="u16" || t=="u32" || t=="u64"
}
operator_family :: proc(t:string) -> string {
    switch operator_type_mask(t) {
    case OP_INTEGER: return "Integer Math"
    case OP_FLOAT: return "Float Math"
    case OP_BOOL: return "Boolean Logic"
    case OP_STRING: return "String Operators"
    }; return "Operator"
}
operator_definition :: proc(key:string) -> (Operator_Definition,bool) {
    for item in OPERATOR_DEFINITIONS { if item.key==key { return item,true } }; return {},false
}
operator_allowed :: proc(item:Operator_Definition,a,b:string) -> bool {
    mask:=operator_type_mask(a); if mask==0 || item.families&mask==0 { return false }
    if item.arity==1 { return true }
    if item.key=="shift_left" || item.key=="shift_right" { return operator_unsigned_type(b) }
    return a==b
}
operator_choices :: proc(type_a,type_b:string) -> [dynamic]Operator_Choice {
    choices:=make([dynamic]Operator_Choice,context.temp_allocator); b:=type_b; if b=="" { b=type_a }
    for item in OPERATOR_DEFINITIONS { if operator_allowed(item,type_a,b) { append(&choices,Operator_Choice{item.key,item.label,item.arity}) } }; return choices
}
operator_input_type :: proc(n:^Node,index:int) -> string {
    i:=0; for s in n.inputs { if s.kind==.Value { if i==index { return s.type_name }; i+=1 } }
    names:=[]string{"a","b","c"}; if index>=0 && index<len(names) { for s in n.archived_operator_inputs { if s.name==names[index] { return s.type_name } } }
    return n.type_name
}
operator_label :: proc(key:string) -> string { item,ok:=operator_definition(key); if ok { return item.label }; return key }
operator_key :: proc(n:^Node) -> string {
    #partial switch n.kind {
    case .Add: return "add"
    case .Subtract: return "subtract"
    case .Multiply: return "multiply"
    case .Divide: return "divide"
    case .Compare:
        switch n.operation { case "!=":return "not_equal"; case "<":return "less"; case "<=":return "less_equal"; case ">":return "greater"; case ">=":return "greater_equal" }; return "equal"
    }; return n.operation
}
is_operator_node :: proc(n:^Node) -> bool {
    return n!=nil && (n.kind==.Operator || n.kind==.Add || n.kind==.Subtract || n.kind==.Multiply || n.kind==.Divide || n.kind==.Compare)
}
default_socket_value :: proc(type_name:string) -> (string,bool) {
    if operator_type_mask(type_name)==OP_BOOL { return "false",true }
    if operator_type_mask(type_name)==OP_STRING { return "",true }
    if operator_type_mask(type_name)&OP_NUMERIC!=0 { return "0",true }
    return "",false
}
configure_operator :: proc(p:^Project,g:^Graph,node_id:Id,type_a,operation:string,type_b:="") -> string {
    if g.read_only { return "Source graphs are read-only" }
    n:=node_by_id(g,node_id); if !is_operator_node(n) { return "Select an operator node" }
    b:=type_b; if b=="" { b=type_a }
    item,ok:=operator_definition(operation); if !ok || !operator_allowed(item,type_a,b) { return "Operation is unavailable for these input types" }
    old_inputs,old_outputs:=n.inputs,n.outputs; new_inputs,new_outputs,archive:[dynamic]Socket
    candidates:=make([dynamic]Socket,context.temp_allocator); append(&candidates,..old_inputs[:]); append(&candidates,..n.archived_operator_inputs[:])
    // Stable a/b/c positions preserve wiring and defaults while the operation changes.
    for i in 0..<item.arity {
        t:=type_a; if i==1 { t=b }; names:=[]string{"a","b","c"}; name:=names[i]
        socket:Socket; for candidate in candidates { if candidate.name==name && candidate.kind==.Value { socket=candidate; break } }
        if socket.id==0 && i<len(old_inputs) && old_inputs[i].kind==.Value { socket=old_inputs[i] }
        if socket.id==0 { socket.id=new_id(p); socket.default_value,socket.has_default=default_socket_value(t) }
        socket.name=strings.clone(name); socket.type_name=strings.clone(t); socket.kind=.Value; append(&new_inputs,socket)
    }
    out_type:=type_a; if item.boolean_result { out_type="bool" }; if operation=="length" { out_type="int" }
    out:Socket; if len(old_outputs)>0 { out=old_outputs[0] }; if out.id==0 { out.id=new_id(p) }
    out.name="value"; out.type_name=strings.clone(out_type); out.kind=.Value; append(&new_outputs,out)
    for candidate in candidates {
        active:=false; for socket in new_inputs { if socket.id==candidate.id { active=true; break } }
        if !active {
            socket:=candidate; if socket.name=="b" && type_b!="" { socket.type_name=strings.clone(b) }; if socket.name=="a" || socket.name=="c" { socket.type_name=strings.clone(type_a) }
            append(&archive,socket)
        }
    }
    n.inputs=new_inputs; n.outputs=new_outputs; n.archived_operator_inputs=archive; n.kind=.Operator; n.operation=strings.clone(operation); n.type_name=strings.clone(type_a); n.name=operator_family(type_a)
    // Inactive sockets keep their values and wires, but neither enters the active
    // graph. Choosing a binary/ternary operation again restores the same ports.
    for i:=len(g.links)-1; i>=0; i-=1 {
        l:=&g.links[i]; if l.from_node!=node_id && l.to_node!=node_id { continue }
        from,to:=socket_by_id(node_by_id(g,l.from_node),l.from_socket,true),socket_by_id(node_by_id(g,l.to_node),l.to_socket,false)
        if from==nil || to==nil { found:=false; for hidden in n.operator_hidden_links { if hidden.id==l.id { found=true } }; if !found { append(&n.operator_hidden_links,l^) }; ordered_remove(&g.links,i); continue }
        // Ignore this edge while validating it so a restored type can repair the
        // wire without overlooking cycles, scope changes, or other input wires.
        l.broken=true; l.broken=connection_error(g,l.from_node,l.from_socket,l.to_node,l.to_socket)!=""
    }
    for i:=len(n.operator_hidden_links)-1; i>=0; i-=1 {
        l:=n.operator_hidden_links[i]; a,b:=node_by_id(g,l.from_node),node_by_id(g,l.to_node)
        if a==nil || b==nil { ordered_remove(&n.operator_hidden_links,i); continue }
        from,to:=socket_by_id(a,l.from_socket,true),socket_by_id(b,l.to_socket,false); if from==nil || to==nil { continue }
        if incoming(g,l.to_node,l.to_socket)!=nil { continue }
        l.broken=connection_error(g,l.from_node,l.from_socket,l.to_node,l.to_socket)!=""
        append(&g.links,l); ordered_remove(&n.operator_hidden_links,i)
    }
    return ""
}

// Literal inputs are data, never executable source. Integer parsing checks overflow
// before each digit because strconv's integer parser deliberately wraps on overflow.
integer_literal :: proc(type_name,value:string) -> (string,string) {
    s:=strings.trim_space(value); if s=="" { return "","Enter an integer value" }
    negative:=false; if s[0]=='-' || s[0]=='+' { negative=s[0]=='-'; s=s[1:] }
    unsigned:=operator_unsigned_type(type_name); if negative && unsigned { return "","Unsigned input cannot be negative" }
    bits:=64; switch type_name { case "i8","u8":bits=8; case "i16","u16":bits=16; case "i32","u32":bits=32; case "int","uint":bits=8*size_of(int) }
    limit:=~u64(0); if !unsigned { limit=(u64(1)<<uint(bits-1))-1; if negative { limit+=1 } } else if bits<64 { limit=(u64(1)<<uint(bits))-1 }
    base:=u64(10); if len(s)>2 && s[0]=='0' { switch s[1] { case 'b':base=2;s=s[2:]; case 'o':base=8;s=s[2:]; case 'd':s=s[2:]; case 'z':base=12;s=s[2:]; case 'x':base=16;s=s[2:] } }
    number:u64; previous_digit:=false; digits:=0
    for c,i in s {
        if c=='_' { if !previous_digit || i==len(s)-1 { return "","Invalid integer literal" }; previous_digit=false; continue }
        digit:=u64(99); if c>='0' && c<='9' { digit=u64(c-'0') }; if c>='a'&&c<='f' { digit=u64(c-'a'+10) }; if c>='A'&&c<='F' { digit=u64(c-'A'+10) }
        if digit>=base { return "","Invalid integer literal" }; if number>(limit-digit)/base || digit>limit { return "","Integer value is outside the socket type's range" }
        number=number*base+digit; previous_digit=true; digits+=1
    }
    if digits==0 { return "","Invalid integer literal" }
    return fmt.aprintf("%s(%s)",type_name,strings.trim_space(value)),""
}
input_default_expression :: proc(type_name,value:string) -> (expression,error:string) {
    if type_name=="string" { return fmt.aprintf("%q",value),"" }
    s:=strings.trim_space(value)
    if type_name=="rune" {
        if strings.has_prefix(s,"'") { _,err:=character_literal_value(s); return strings.clone(s),err }
        number,err:=integer_literal("i32",s); if err!="" { return "",err }; return fmt.aprintf("rune(%s)",number),""
    }
    if type_name=="bool" { if s=="true" || s=="false" { return s,"" }; return "","Boolean value must be true or false" }
    mask:=operator_type_mask(type_name)
    if mask==OP_INTEGER { return integer_literal(type_name,s) }
    if mask==OP_FLOAT {
        if s=="" { return "","Enter a floating point value" }
        for c,i in s {
            if c=='_' { if i==0 || i==len(s)-1 || s[i-1]<'0' || s[i-1]>'9' || s[i+1]<'0' || s[i+1]>'9' { return "","Invalid floating point literal" }; continue }
            if !(c>='0'&&c<='9' || c=='+' || c=='-' || c=='.' || c=='e' || c=='E') { return "","Invalid floating point literal" }
        }
        clean,_:=strings.replace_all(s,"_","",context.temp_allocator)
        number,ok:=strconv.parse_f64(clean); if !ok || math.is_nan(number) || math.is_inf(number) { return "","Floating point value must be finite" }
        if type_name=="f32" && abs(number)>f64(f32(math.F32_MAX)) { return "","Floating point value is outside the socket type's range" }
        return fmt.aprintf("%s(%s)",type_name,s),""
    }
    if type_name=="" || type_name=="?" { return "","Choose a concrete input type before entering a value" }
    if structured_input_literal(s) { return s,"" }
    return "","Enter a typed literal, composite value, enum member, or nil; expressions need nodes"
}
literal_name_chain :: proc(expr:^ast.Expr,depth:=0) -> bool {
    if expr==nil || depth>64 { return false }
    #partial switch n in expr.derived {
    case ^ast.Ident: return valid_identifier(n.name)
    case ^ast.Selector_Expr: return literal_name_chain(n.expr,depth+1) && valid_identifier(n.field.name)
    }; return false
}
literal_type_ast :: proc(expr:^ast.Expr,depth:=0) -> bool {
    if expr==nil || depth>64 { return false }
    if literal_name_chain(expr) { return true }
    #partial switch n in expr.derived {
    case ^ast.Array_Type: return n.tag==nil && literal_type_ast(n.elem,depth+1) && (n.len==nil || literal_value_ast(n.len,depth+1))
    case ^ast.Pointer_Type: return n.tag==nil && literal_type_ast(n.elem,depth+1)
    case ^ast.Multi_Pointer_Type: return literal_type_ast(n.elem,depth+1)
    case ^ast.Dynamic_Array_Type: return n.tag==nil && literal_type_ast(n.elem,depth+1)
    case ^ast.Map_Type: return literal_type_ast(n.key,depth+1) && literal_type_ast(n.value,depth+1)
    }; return false
}
literal_value_ast :: proc(expr:^ast.Expr,depth:=0) -> bool {
    if expr==nil || depth>64 { return false }
    #partial switch n in expr.derived {
    case ^ast.Basic_Lit: return true
    case ^ast.Ident: return n.name=="nil" || n.name=="true" || n.name=="false"
    case ^ast.Selector_Expr: return literal_name_chain(expr)
    case ^ast.Implicit_Selector_Expr: return valid_identifier(n.field.name)
    case ^ast.Paren_Expr: return literal_value_ast(n.expr,depth+1)
    case ^ast.Unary_Expr:
        if n.op.text!="+" && n.op.text!="-" && n.op.text!="~" && n.op.text!="!" { return false }
        return literal_value_ast(n.expr,depth+1)
    case ^ast.Comp_Lit:
        if n.tag!=nil || n.type!=nil && !literal_type_ast(n.type,depth+1) { return false }
        for elem in n.elems { if !literal_value_ast(elem,depth+1) { return false } }; return true
    case ^ast.Field_Value:
        return (literal_name_chain(n.field) || literal_value_ast(n.field,depth+1)) && literal_value_ast(n.value,depth+1)
    }; return false
}
structured_input_literal :: proc(value:string) -> bool {
    if value=="" || len(value)>64*1024 { return false }
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    prefix:="package input_value\nvalue :: "; file:=ast.File{fullpath="input-default.odin",src=cat(prefix,value,"\n")}
    p:=parser.default_parser(); p.err=proc(pos:tokenizer.Pos,format:string,args:..any) {}; p.warn=p.err
    if !parser.parse_file(&p,&file) || len(file.decls)!=1 { return false }
    decl,ok:=file.decls[0].derived.(^ast.Value_Decl)
    if !ok || len(decl.names)!=1 || len(decl.values)!=1 || decl.type!=nil || len(decl.attributes)!=0 { return false }
    expr:=decl.values[0]; if !literal_value_ast(expr) { return false }
    end:=expr.end.offset-len(prefix); if end<0 || end>len(value) { return false }
    return strings.trim_space(value[end:])==""
}
valid_input_default :: proc(type_name,value:string) -> bool { _,err:=input_default_expression(type_name,value); return err=="" }
set_input_default :: proc(g:^Graph,node_id,socket_id:Id,value:string) -> string {
    if g.read_only { return "Source graphs are read-only" }; n:=node_by_id(g,node_id); s:=socket_by_id(n,socket_id,false)
    if s==nil || s.kind!=.Value { return "Select a value input" }
    _,err:=input_default_expression(s.type_name,value); if err!="" { return err }
    s.default_value=strings.clone(value); s.has_default=true; return ""
}
// Interactive drafts are saved even when incomplete. Validation then prevents
// generation from silently using a previously valid value behind the text field.
record_input_default :: proc(g:^Graph,node_id,socket_id:Id,value:string) -> string {
    if g.read_only { return "Source graphs are read-only" }; s:=socket_by_id(node_by_id(g,node_id),socket_id,false)
    if s==nil || s.kind!=.Value { return "Select a value input" }
    s.default_value=strings.clone(value); s.has_default=true; _,err:=input_default_expression(s.type_name,value); return err
}
clear_input_default :: proc(g:^Graph,node_id,socket_id:Id) {
    if g.read_only { return }; s:=socket_by_id(node_by_id(g,node_id),socket_id,false); if s!=nil { s.has_default=false; s.default_value="" }
}
operator_needs_math :: proc(operation:string) -> bool {
    for key in ([]string{"power","sqrt","sin","cos","tan","asin","acos","atan","atan2","exp","log","round","floor","ceil","trunc"}) { if key==operation { return true } }; return false
}
operator_validation_error :: proc(n:^Node) -> string {
    item,ok:=operator_definition(n.operation); if !ok { return "Unknown operator operation" }
    if len(n.inputs)!=item.arity || len(n.outputs)!=1 { return "Operator sockets do not match its operation" }
    a:=operator_input_type(n,0); b:=operator_input_type(n,1)
    if a!=n.type_name || !operator_allowed(item,a,b) { return "Operator is unavailable for its input types" }
    for input,i in n.inputs { expected:=a; if i==1 { expected=b }; if input.kind!=.Value || input.type_name!=expected { return "Invalid operator input socket" } }
    result:=a; if item.boolean_result { result="bool" }; if n.operation=="length" { result="int" }; if n.outputs[0].kind!=.Value || n.outputs[0].type_name!=result { return "Operator output type does not match its operation" }
    return ""
}
operator_expression :: proc(c:^Generator,n:^Node,depth:int) -> string {
    if err:=operator_validation_error(n); err!="" { issue(c,n.id,err); return "0" }
    item,_:=operator_definition(n.operation); a:=value_input(c,n,0,depth); b,third:string
    if item.arity>=2 { b=value_input(c,n,1,depth) }; if item.arity>=3 { third=value_input(c,n,2,depth) }
    symbol:=""; switch n.operation {
    case "add":symbol="+"; case "subtract":symbol="-"; case "multiply":symbol="*"; case "divide":symbol="/"; case "remainder":symbol="%"; case "modulo":symbol="%%"
    case "equal":symbol="=="; case "not_equal":symbol="!="; case "less":symbol="<"; case "less_equal":symbol="<="; case "greater":symbol=">"; case "greater_equal":symbol=">="
    case "bit_and":symbol="&"; case "bit_or":symbol="|"; case "bit_xor":symbol="~"; case "bit_clear":symbol="&~"; case "shift_left":symbol="<<"; case "shift_right":symbol=">>"; case "and":symbol="&&"; case "or":symbol="||"
    }
    if symbol!="" { return fmt.aprintf("(%s %s %s)",a,symbol,b) }
    switch n.operation {
    case "length":return fmt.aprintf("len(%s)",a)
    case "negate":return fmt.aprintf("(-%s)",a)
    case "positive":return fmt.aprintf("(+%s)",a)
    case "not":return fmt.aprintf("(!%s)",a)
    case "bit_not":return fmt.aprintf("(~%s)",a)
    case "abs":return fmt.aprintf("abs(%s)",a)
    case "min":return fmt.aprintf("min(%s, %s)",a,b)
    case "max":return fmt.aprintf("max(%s, %s)",a,b)
    case "clamp":return fmt.aprintf("clamp(%s, %s, %s)",a,b,third)
    case "multiply_add":return fmt.aprintf("((%s * %s) + %s)",a,b,third)
    }
    if operator_needs_math(n.operation) {
        function:=n.operation; if function=="power" { function="pow" }; if function=="log" { function="ln" }
        if item.arity==1 { return fmt.aprintf("%s.%s(%s)",c.math_alias,function,a) }
        return fmt.aprintf("%s.%s(%s, %s)",c.math_alias,function,a,b)
    }
    issue(c,n.id,"Unknown operator expression"); return "0"
}
