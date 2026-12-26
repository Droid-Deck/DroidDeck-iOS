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
    struct signed_region regions[96];
};

typedef int (*signed_guest_main)(const struct signed_guest *);
