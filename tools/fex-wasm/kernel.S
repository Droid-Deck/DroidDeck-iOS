.intel_syntax noprefix
.global _start, kernel
.text
_start:
    jmp run
.org 64
kernel:
    mov edx, eax
#ifdef VARIANT
    shl edx, 9
    or eax, edx
    sub eax, 0x18273541
    add eax, ecx
#else
    shl edx, 5
    xor eax, edx
    add eax, 1013904223
    xor eax, ecx
#endif
    sub ecx, 1
    jne kernel
    cmp eax, 0x63218745
    mov [rdi], eax
    mov [rdi+4], ecx
    pushfq
    pop rdx
    mov [rdi+8], rdx
    ret
run:
    lea rdi, [rip+output]
    .irp seed,12345,0,0x7fffffff,0x80000000,0xffffffff
      .irp count,10000,1,2,17,65537
        mov eax, \seed
        mov ecx, \count
        call kernel
        add rdi, 16
      .endr
    .endr
    lea rsi, [rip+output]
    mov edi, 1
    mov eax, 1
    mov edx, 400
    syscall
    mov eax, 60
    xor edi, edi
    syscall
.bss
output: .skip 400
