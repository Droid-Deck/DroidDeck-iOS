#pragma once
#include <stddef.h>

struct signed_region {
    unsigned start, length, writable;
};

struct signed_guest {
    unsigned char *base, *entry;
    void *stack;
    size_t stack_size;
    unsigned size, count;
    unsigned code_start, code_size;
    void *teb;
    unsigned guest_base, teb_addr, stack_addr;
    unsigned loader_sp, initial_eax, initial_ebx;
    void *params;
    unsigned params_size;
    struct signed_region regions[96];
};

typedef int (*signed_guest_main)(const struct signed_guest *);
