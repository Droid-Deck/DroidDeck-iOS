// SDL windows as Valve's web helper sees them; CefHost.m shows their pictures on the phone.
#pragma once
#include <stdbool.h>
#include <stdint.h>

extern int screen_wide, screen_tall;  // the display Steam is told of; its page fills it
typedef struct { uint32_t flags, format; int w, h, pitch; void *pixels; int refs; void *reserved; } Surface;
typedef struct Window {
    uint32_t id;
    int x, y, w, h, min_w, min_h, max_w, max_h;
    uint64_t flags;
    struct Window *parent;
    char *title;
    Surface *surface;
    void *page;  // the browser drawn in it (CefHost.m)
} Window;
enum { W_FULLSCREEN = 1, W_HIDDEN = 8, W_BORDERLESS = 0x10, W_RESIZABLE = 0x20, W_FOCUS = 0x200, W_MOUSE = 0x400 };
enum { WINDOW_SIZED, WINDOW_MOVED, WINDOW_SHOWN, WINDOW_HIDDEN, WINDOW_RAISED, WINDOW_GONE };
