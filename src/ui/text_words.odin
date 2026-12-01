package ui

import "core:unicode"
import "core:unicode/utf8"

Word_Kind :: enum { Word, Space, Punctuation }
Word_Span :: struct { start,end:int, kind:Word_Kind }

word_character :: proc(r:rune) -> bool {
    return unicode.is_letter(r) || unicode.is_number(r) || r=='_' ||
        unicode.is_nonspacing_mark(r) || unicode.is_spacing_mark(r) || unicode.is_enclosing_mark(r)
}

text_word_span :: proc(value:string,byte_offset:int) -> Word_Span {
    if value=="" { return {} }
    offset:=clamp(byte_offset,0,len(value)-1)
    span:Word_Span
    iter:=utf8.decode_grapheme_iterator_make(value)
    for cluster,g in utf8.decode_grapheme_iterate(&iter) {
        r,_:=utf8.decode_rune_in_string(cluster)
        start,end:=g.byte_index,g.byte_index+len(cluster)
        kind:=Word_Kind.Punctuation
        if word_character(r) { kind=.Word }
        else if unicode.is_space(r) { kind=.Space }
        else if (r=='\'' || r=='’' || r=='-' || r=='‑') && start>0 && end<len(value) {
            prev,_:=utf8.decode_last_rune_in_string(value[:start])
            next,_:=utf8.decode_rune_in_string(value[end:])
            if word_character(prev) && word_character(next) { kind=.Word }
        }
        if start==0 || kind!=span.kind {
            if start>offset { break }
            span={start,end,kind}
        } else { span.end=end }
    }
    return span
}

text_word_boundary :: proc(value:string,offset:int,forward:bool) -> int {
    if forward {
        if offset>=len(value) { return len(value) }
        span:=text_word_span(value,offset)
        if span.end<len(value) {
            next:=text_word_span(value,span.end)
            if next.kind==.Space { return next.end }
        }
        return span.end
    }
    if offset<=0 { return 0 }
    span:=text_word_span(value,offset-1)
    if span.kind==.Space && span.start>0 { return text_word_span(value,span.start-1).start }
    return span.start
}
