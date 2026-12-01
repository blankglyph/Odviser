package engine

import "core:fmt"
import "core:os"

literals_demo_literal :: proc(p:^Project,g:^Graph,type_name,text:string,pos:Vec2={}) -> Id {
    id:=create_node(p,g,.Literal,g.root_scope,pos,type_name)
    if type_name=="string" { _=record_string_literal_mode(g,id,true) }
    _=record_literal_text(g,id,text)
    return id
}
literals_demo_length :: proc(p:^Project,g:^Graph,source:Id) -> Id {
    id:=create_node(p,g,.Operator,g.root_scope,{},"string")
    _=configure_operator(p,g,id,"string","length"); _=connect_value(p,g,source,0,id,0); return id
}

LITERALS_DEMO_ESCAPES :: `"\a\b\e\f\n\r\t\v\\\"\'\101\x42\u96ea\U0001F600\000\377\xFF"`

literals_demo_project :: proc() -> Project {
    p:=new_project()
    paths_id:=create_graph(&p,"inspect_paths",".","main"); g:=graph_by_id(&p,paths_id)
    quoted:=literals_demo_literal(&p,g,"string",`"C:\\Windows\\notepad.exe"`)
    raw:=literals_demo_literal(&p,g,"string",cat("`","C:\\Windows\\notepad.exe","`"))
    equal:=create_node(&p,g,.Operator,g.root_scope,{},"string"); _=configure_operator(&p,g,equal,"string","equal")
    _=connect_value(&p,g,quoted,0,equal,0); _=connect_value(&p,g,raw,0,equal,1)
    qlen,rlen:=literals_demo_length(&p,g,quoted),literals_demo_length(&p,g,raw)
    params:=[]Parameter{{name="quoted",type_name="string"},{name="raw",type_name="string"},{name="same",type_name="bool"},{name="quoted_length",type_name="int"},{name="raw_length",type_name="int"}}
    verify:=create_call(&p,g,g.root_scope,{},0,"verify_paths",params,nil)
    for id,index in ([]Id{quoted,raw,equal,qlen,rlen}) { _=connect_value(&p,g,id,0,verify,index) }
    _=connect_exec(&p,g,scope_by_id(g,g.root_scope).entry,verify)

    escapes_id:=create_graph(&p,"inspect_escapes",".","main"); g=graph_by_id(&p,escapes_id)
    controls:=literals_demo_literal(&p,g,"string",LITERALS_DEMO_ESCAPES)
    newline:=literals_demo_literal(&p,g,"rune",`'\n'`)
    letter:=literals_demo_literal(&p,g,"rune",`'\101'`)
    hex:=literals_demo_literal(&p,g,"rune",`'\xFF'`)
    snow:=literals_demo_literal(&p,g,"rune",`'\u96ea'`)
    emoji:=literals_demo_literal(&p,g,"rune",`'\U0001F600'`)
    params=[]Parameter{{name="escaped",type_name="string"},{name="newline",type_name="rune"},{name="letter",type_name="rune"},{name="hex",type_name="rune"},{name="snow",type_name="rune"},{name="emoji",type_name="rune"}}
    verify=create_call(&p,g,g.root_scope,{},0,"verify_escapes",params,nil)
    for id,index in ([]Id{controls,newline,letter,hex,snow,emoji}) { _=connect_value(&p,g,id,0,verify,index) }
    _=connect_exec(&p,g,scope_by_id(g,g.root_scope).entry,verify)

    measure_id:=create_graph(&p,"measure_text",".","main"); g=graph_by_id(&p,measure_id)
    append(&g.params,Parameter{id=new_id(&p),name="text",type_name="string"},Parameter{id=new_id(&p),name="marker",type_name="rune"})
    append(&g.results,Parameter{id=new_id(&p),name="bytes",type_name="int"},Parameter{id=new_id(&p),name="marker",type_name="rune"})
    sync_signature(&p,measure_id); entry:=scope_by_id(g,g.root_scope).entry
    length:=literals_demo_length(&p,g,entry)
    returned:=create_node(&p,g,.Return,g.root_scope,{})
    _=connect_value(&p,g,length,0,returned,0); _=connect_value(&p,g,entry,1,returned,1); _=connect_exec(&p,g,entry,returned)

    main_id:=create_graph(&p,"main",".","main"); g=graph_by_id(&p,main_id); entry=scope_by_id(g,g.root_scope).entry
    previous:=entry
    for target_id in ([]Id{paths_id,escapes_id}) {
        target:=graph_by_id(&p,target_id)
        call:=create_call(&p,g,g.root_scope,{},target_id,target.name,nil,nil); _=connect_exec(&p,g,previous,call); previous=call
    }
    unicode:=literals_demo_literal(&p,g,"string",`"snow: \u96ea \U0001F600"`)
    text:=create_node(&p,g,.Variable,g.root_scope,{},"string"); node_by_id(g,text).name="text"; node_by_id(g,text).operation=":="
    _=connect_value(&p,g,unicode,0,text,0); _=connect_exec(&p,g,previous,text)
    marker:=literals_demo_literal(&p,g,"rune",`'😀'`)
    measure:=graph_by_id(&p,measure_id)
    call:=create_call(&p,g,g.root_scope,{},measure_id,measure.name,measure.params[:],measure.results[:])
    _=connect_exec(&p,g,text,call); _=connect_value(&p,g,text,0,call,0); _=connect_value(&p,g,marker,0,call,1)
    ascii:=literals_demo_literal(&p,g,"string",`"Foo"`); empty:=literals_demo_literal(&p,g,"string",`""`)
    ascii_len,empty_len:=literals_demo_length(&p,g,ascii),literals_demo_length(&p,g,empty)
    params=[]Parameter{{name="text",type_name="string"},{name="bytes",type_name="int"},{name="marker",type_name="rune"},{name="ascii_length",type_name="int"},{name="empty_length",type_name="int"}}
    verify=create_call(&p,g,g.root_scope,{},0,"verify_measure",params,nil)
    _=connect_exec(&p,g,call,verify); _=connect_value(&p,g,text,0,verify,0)
    _=connect_value(&p,g,call,0,verify,1); _=connect_value(&p,g,call,1,verify,2)
    _=connect_value(&p,g,ascii_len,0,verify,3); _=connect_value(&p,g,empty_len,0,verify,4)
    for &graph in p.graphs { layout_graph_left_to_right(&graph) }
    p.workspace.active_graph=paths_id
    return p
}

LITERALS_DEMO_HELPERS :: `package main

import "core:fmt"

verify_paths :: proc(quoted, raw: string, same: bool, quoted_length, raw_length: int) {
    assert(quoted == "C:\\Windows\\notepad.exe" && raw == quoted, "Path escaping changed the actual string")
    assert(same && quoted_length == 22 && raw_length == 22, "String comparison or len wiring is incorrect")
    fmt.println("paths: quoted=raw, bytes=22")
}

verify_escapes :: proc(escaped: string, newline, letter, hex, snow, emoji: rune) {
    expected := []u8{7,8,27,12,10,13,9,11,92,34,39,65,66,233,155,170,240,159,152,128,0,255,255}
    assert(len(escaped) == len(expected), "Escapes were expanded twice or Unicode was counted as characters")
    for byte, index in expected { assert(escaped[index] == byte, "An escaped byte changed") }
    assert(newline == 10 && letter == 65 && hex == 255, "Character escapes lost their code points")
    assert(snow == 0x96ea && emoji == 0x1f600, "Unicode character escapes changed")
    fmt.println("escapes: 23 exact bytes, 5 character checks passed")
}

verify_measure :: proc(text: string, bytes: int, marker: rune, ascii_length, empty_length: int) {
    assert(text == "snow: 雪 😀", "Unicode string did not survive a Store and procedure call")
    assert(bytes == 14 && len(text) == bytes && marker == '😀', "Procedure input or return conversion lost its type/value")
    assert(ascii_length == 3 && empty_length == 0, "Literal string length is incorrect")
    fmt.println("lengths: unicode=14, ascii=3, empty=0")
    fmt.println("all string and character literal checks passed")
}
`

LITERALS_DEMO_README :: `# String and character literals demo

Open this directory in Odviser. inspect_paths compares equivalent quoted and raw Windows paths, with each string feeding comparison and Length nodes. inspect_escapes supplies all documented escape families to a verifier that compares every resulting byte, including embedded NUL and bytes 255. Five Character nodes check newline, octal, hexadecimal, Unicode, and supplementary Unicode values.

main calls those two generated procedures, stores a Unicode string, passes it and a Character into measure_text, and verifies both returned values. measure_text wires Inputs directly to Length and Return. Length generates the built-in len expression and measures UTF-8 bytes. Foo and the empty string also exercise constant literal lengths. All four procedures are generated from nodes; helpers.odin contains only runtime verifiers.

Select a String and enable Odin literal spelling in the Inspector to edit a quoted or raw literal, including its delimiters. Disable it to edit the decoded text itself. Character nodes accept a single quoted code point. Search for Character or String Length (len) to add those nodes. Invalid drafts remain saved and block generation.

The authored project is .odviser/project.json. Generate writes odviser_generated.odin and its node source map. Run compiles the generated source and fails on any incorrect byte, character, length, type, or result.

From the Odviser repository root:

    ./build/Odviser.exe demos/literals
    ./build/Odviser.exe --run demos/literals

Expected output:

    paths: quoted=raw, bytes=22
    escapes: 23 exact bytes, 5 character checks passed
    lengths: unicode=14, ascii=3, empty=0
    all string and character literal checks passed

This directory is temporarily gitignored. Remove /demos/literals/ from the repository ignore file when promoting it to a committed fixture. Its reproducible builder and acceptance tests are tracked separately.

Reference: https://odin-lang.org/docs/overview/#string-and-character-literals
`

create_literals_demo_files :: proc(root:string,p:^Project) -> string {
    if err:=validate_plain_path(root); err!="" { return err }
    generated_path:=join_path(root,"odviser_generated.odin")
    for path in ([]string{project_path(root),join_path(root,"helpers.odin"),join_path(root,"README.md"),generated_path,cat(generated_path,".map.json")}) {
        if os.exists(path) { return "Literals demo destination contains existing files; it was left intact" }
        if err:=validate_plain_path(path); err!="" { return err }
    }
    demo:=literals_demo_project(); files,diagnostics:=generate(&demo,root)
    for diagnostic in diagnostics { if !diagnostic.warning { return fmt.aprintf("Cannot generate literals demo: %s",diagnostic.message) } }
    if err:=os.make_directory_all(root); err!=nil && !os.is_directory(root) { return fmt.aprintf("Cannot create demo directory: %v",err) }
    if err:=os.write_entire_file(join_path(root,"helpers.odin"),LITERALS_DEMO_HELPERS); err!=nil { return fmt.aprintf("Cannot write demo helpers: %v",err) }
    if err:=os.write_entire_file(join_path(root,"README.md"),LITERALS_DEMO_README); err!=nil { return fmt.aprintf("Cannot write demo README: %v",err) }
    if err:=write_generated(root,&demo,files[:]); err!="" { return err }; p^=demo; return ""
}
