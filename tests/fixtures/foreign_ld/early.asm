section .text
extern __start, __end
early:
    lea rax, [rel __end]
    sub rax, __start
    ret
