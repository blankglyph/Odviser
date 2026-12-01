package engine

import "core:strings"
import "core:fmt"
import "core:unicode/utf8"

// String cards store the value itself, rather than Odin source spelling. The
// generator quotes it once or uses the validated optional literal spelling.
string_node :: proc(n:^Node) -> bool {
    return n!=nil && n.kind==.Literal && n.type_name=="string"
}

record_string_value :: proc(g:^Graph,node_id:Id,value:string) -> string {
    if g==nil { return "Open an authored graph" }
    if g.read_only { return "Source graphs are read-only" }
    n:=node_by_id(g,node_id); if !string_node(n) { return "Select a String node" }
    n.name="String"; n.value=strings.clone(value)
    if n.literal_source_mode { n.literal_source=fmt.aprintf("%q",value) }
    return ""
}

string_literal_digit :: proc(c:byte) -> int {
    if c>='0' && c<='9' { return int(c-'0') }
    if c>='a' && c<='f' { return int(c-'a')+10 }
    if c>='A' && c<='F' { return int(c-'A')+10 }
    return -1
}

// Match the compiler's multiline triple-delimiter indentation rules. The
// opening and closing lines are omitted; the closing indent is removed from
// each nonblank content line. Normal raw strings retain their indentation.
string_literal_deindent :: proc(body:string) -> (value,error:string) {
    first:=strings.index(body,"\n"); last:=strings.last_index(body,"\n")
    if first<0 { return strings.clone(body),"" }
    for c in body[:first] { if c!=' ' && c!='\t' && c!='\r' { return "","String content must begin below the opening triple delimiter" } }
    indent:=body[last+1:]
    for c in indent { if c!=' ' && c!='\t' { return "","The closing triple delimiter must be on its own line" } }
    content:=""; if last>first { content=body[first+1:last] }
    b:strings.Builder; valid:=false; defer if !valid { strings.builder_destroy(&b) }
    start:=0
    for {
        end:=start; for end<len(content) && content[end]!='\n' { end+=1 }
        line:=content[start:end]; if strings.has_suffix(line,"\r") { line=line[:len(line)-1] }
        blank:=true; for c in line { if c!=' ' && c!='\t' { blank=false; break } }
        if !blank {
            if !strings.has_prefix(line,indent) { return "","String content does not match the closing delimiter indentation" }
            strings.write_string(&b,line[len(indent):])
        }
        if end==len(content) { break }
        strings.write_byte(&b,'\n'); start=end+1
    }
    valid=true; return strings.to_string(b),""
}

// core:strconv's unquoter differs from Odin for escape-character and octal
// sequences and does not handle triple delimiters. Decode only a bounded
// literal here; no expression evaluation or procedure calls are performed.
string_literal_value :: proc(source:string) -> (value,error:string) { return quoted_literal_value(source,false) }

quoted_literal_value :: proc(source:string,character:bool) -> (value,error:string) {
    text:=strings.trim(source," \t\r\n")
    if !utf8.valid_string(text) { return "","Literal source must be valid UTF-8; use byte escapes for arbitrary bytes" }
    if len(text)<2 || (character ? text[0]!='\'' : text[0]!='"' && text[0]!='`') || text[len(text)-1]!=text[0] { return "","Expected an Odin literal with matching quotes" }
    quote:=text[0]; delimiter:=1
    if !character && len(text)>=6 && text[1]==quote && text[2]==quote {
        delimiter=3
        if text[len(text)-2]!=quote || text[len(text)-3]!=quote { return "","Unterminated triple string literal" }
    }
    body:=text[delimiter:len(text)-delimiter]
    if delimiter==3 {
        marker:="\"\"\""; if quote=='`' { marker="```" }
        if strings.contains(body,marker) { return "","Unexpected triple string delimiter" }
    }
    deindented:=""
    if delimiter==3 && strings.contains(body,"\n") {
        decoded,err:=string_literal_deindent(body); if err!="" { return "",err }
        deindented=decoded; body=decoded
    }
    defer if deindented!="" { delete(deindented) }
    b:strings.Builder; valid:=false; defer if !valid { strings.builder_destroy(&b) }
    i:=0
    for i<len(body) {
        c:=body[i]; i+=1
        if quote=='`' {
            if delimiter==1 && c=='`' { return "","Unexpected raw string delimiter" }
            if c!='\r' { strings.write_byte(&b,c) }; continue
        }
        if delimiter==1 && (c==quote || c=='\n' || character && c=='\r') { return "","Unexpected character in literal" }
        if delimiter==3 && c=='\r' { continue }
        if c!='\\' { strings.write_byte(&b,c); continue }
        if i>=len(body) { return "","Unterminated string escape" }
        escape:=body[i]; i+=1
        switch escape {
        case 'a': strings.write_byte(&b,'\a'); continue
        case 'b': strings.write_byte(&b,'\b'); continue
        case 'e': strings.write_byte(&b,0x1b); continue
        case 'f': strings.write_byte(&b,'\f'); continue
        case 'n': strings.write_byte(&b,'\n'); continue
        case 'r': strings.write_byte(&b,'\r'); continue
        case 't': strings.write_byte(&b,'\t'); continue
        case 'v': strings.write_byte(&b,'\v'); continue
        case '\\','\'','"': strings.write_byte(&b,escape); continue
        }
        count,base:=0,16; number:u32
        if escape>='0' && escape<='7' { count=2; base=8; number=u32(escape-'0') }
        else { switch escape { case 'x':count=2; case 'u':count=4; case 'U':count=8; case:return "","Unknown string escape" } }
        if i+count>len(body) { return "","Unterminated string escape" }
        for _ in 0..<count {
            digit:=string_literal_digit(body[i]); i+=1
            if digit<0 || digit>=base { return "","Invalid digit in string escape" }
            number=number*u32(base)+u32(digit)
        }
        if base==8 || escape=='x' {
            if number>255 { return "","Byte literal escape is out of range" }
            if character { strings.write_rune(&b,rune(number)) } else { strings.write_byte(&b,byte(number)) }
        } else {
            if number>0x10ffff || (number>=0xd800 && number<=0xdfff) { return "","String escape is not a Unicode code point" }
            strings.write_rune(&b,rune(number))
        }
    }
    valid=true; return strings.to_string(b),""
}
