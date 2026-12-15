bits 64
section .text
global port_in, halt, optional, unresolved
extern kernel_main, trap, ordinary, helper
port_in:
    call kernel_main
    lea rax, [rel buffer]
    jmp .done
.done:
    ret
halt:
    call trap
    jne .done
.done:
    call ordinary
    call helper
    jmp rcx
private_label:
    ret
section .data
global buffer
buffer: db "halt: ; port_in", 0 ; jmp port_in
section .text
%if FLAG
optional:
%endif
%rep 4
generated%+i:
%endrep
api_run:
    ret
global api_run
unresolved:
    ret
