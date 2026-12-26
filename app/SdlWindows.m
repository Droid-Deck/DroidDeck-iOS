// The SDL3 window and event functions Valve's web helper uses. Steam calls the same names from the same process: on a Mac the two have separate SDL copies,
// so only the helper gets windows and events here, and Steam the events of SDL's own controllers (sdl/build.sh).
#import <Foundation/Foundation.h>
#include "SdlWindows.h"
#include <dlfcn.h>
#include <pthread.h>
#include <time.h>

#define EX __attribute__((visibility("default")))
#define HELPER() from_helper(__builtin_return_address(0))
extern void probe_log(const char *fmt, ...) __attribute__((weak_import));
EX void (*sdl_window_changed)(Window *w, int what);
EX Window *sdl_last_window;
EX int screen_wide = 1280, screen_tall = 800;

static pthread_mutex_t lock = PTHREAD_RECURSIVE_MUTEX_INITIALIZER;
static bool from_helper(void *at) {
    static void *base;
    Dl_info i;
    if (!dladdr(at, &i)) return false;
    if (!base && i.dli_fname && (strstr(i.dli_fname, "/MacOS/Steam Helper") || strstr(i.dli_fname, "/Frameworks/helper.dylib"))) base = i.dli_fbase;
    return base && i.dli_fbase == base;
}

// Events

typedef union { uint32_t type; struct { uint32_t type, reserved; uint64_t time; uint32_t window; int data1, data2; } win; uint8_t size[128]; } Event;
typedef bool (*Watch)(void *data, Event *e);
enum { QUEUE = 1024 };
static Event queue[QUEUE];
static int first, count;
static struct { Watch f; void *data; } watches[8];
static int watch_count;

extern bool SDL_AddEventWatch_REAL(Watch f, void *data), SDL_PushEvent_REAL(Event *e), SDL_PollEvent_REAL(Event *e);
extern void SDL_RemoveEventWatch_REAL(Watch f, void *data), SDL_PumpEvents_REAL(void), SDL_FlushEvents_REAL(uint32_t low, uint32_t high);
extern int SDL_PeepEvents_REAL(Event *out, int n, int action, uint32_t low, uint32_t high);

EX bool SDL_AddEventWatch(Watch f, void *data) {
    if (!HELPER()) return SDL_AddEventWatch_REAL(f, data);
    if (watch_count == 8) return false;
    watches[watch_count].f = f; watches[watch_count++].data = data;
    return true;
}
static bool push(Event *e) {
    for (int i = 0; i < watch_count; i++) watches[i].f(watches[i].data, e);
    pthread_mutex_lock(&lock);
    bool room = count < QUEUE;
    if (room) queue[(first + count++) % QUEUE] = *e;
    pthread_mutex_unlock(&lock);
    return room;
}
EX bool SDL_PushEvent(Event *e) { return HELPER() ? push(e) : SDL_PushEvent_REAL(e); }
EX void SDL_PumpEvents(void) { if (!HELPER()) SDL_PumpEvents_REAL(); }
EX void SDL_RemoveEventWatch(Watch f, void *data) { if (!HELPER()) SDL_RemoveEventWatch_REAL(f, data); }
EX void SDL_FlushEvents(uint32_t low, uint32_t high) { if (!HELPER()) SDL_FlushEvents_REAL(low, high); }
// action: 0 add, 1 look, 2 take
EX int SDL_PeepEvents(Event *out, int n, int action, uint32_t low, uint32_t high) {
    if (!HELPER()) return SDL_PeepEvents_REAL(out, n, action, low, high);
    if (action == 0) { int i = 0; while (i < n && push(&out[i])) i++; return i; }
    int found = 0, kept = 0;
    pthread_mutex_lock(&lock);
    int total = count;
    for (int i = 0; i < total; i++) {
        Event e = queue[(first + i) % QUEUE];
        bool match = e.type >= low && e.type <= high && (!out || found < n);
        if (match) { if (out) out[found] = e; found++; }
        if (!match || action != 2) queue[(first + kept++) % QUEUE] = e;
    }
    count = kept;
    pthread_mutex_unlock(&lock);
    return found;
}
EX bool SDL_PollEvent(Event *out) {
    if (!HELPER()) return SDL_PollEvent_REAL(out);
    pthread_mutex_lock(&lock);
    bool some = count > 0;
    if (some && out) { *out = queue[first]; first = (first + 1) % QUEUE; count--; }
    pthread_mutex_unlock(&lock);
    return some;
}
static void tell(Window *w, uint32_t type, int a, int b) {
    Event e = {0};
    e.win.type = type; e.win.time = clock_gettime_nsec_np(CLOCK_UPTIME_RAW); e.win.window = w->id; e.win.data1 = a; e.win.data2 = b;
    push(&e);
}
EX uint64_t SDL_GetTicksNS(void) { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW); }

// Properties: only the ones a window is created from are read back.

static NSMutableDictionary<NSNumber *, NSMutableDictionary *> *sets;
static NSMutableDictionary *set_of(uint32_t id) {
    if (!sets) sets = [NSMutableDictionary new];
    if (!sets[@(id)]) sets[@(id)] = [NSMutableDictionary new];
    return sets[@(id)];
}
EX uint32_t SDL_CreateProperties(void) { static uint32_t n; return __sync_add_and_fetch(&n, 1); }
EX bool SDL_SetNumberProperty(uint32_t id, const char *name, int64_t v) { pthread_mutex_lock(&lock); set_of(id)[@(name)] = @(v); pthread_mutex_unlock(&lock); return true; }
EX bool SDL_SetStringProperty(uint32_t id, const char *name, const char *v) {
    pthread_mutex_lock(&lock); set_of(id)[@(name)] = v ? @(v) : nil; pthread_mutex_unlock(&lock); return true;
}
EX void SDL_DestroyProperties(uint32_t id) { pthread_mutex_lock(&lock); [sets removeObjectForKey:@(id)]; pthread_mutex_unlock(&lock); }
EX uint32_t SDL_GetWindowProperties(Window *w) { return 0; }
EX void *SDL_GetPointerProperty(uint32_t id, const char *name, void *none) { return none; }  // there is no NSWindow

// Windows

static Window *all[256];
static Window *make(const char *title, int x, int y, int w, int h, uint64_t flags, Window *parent) {
    Window *n = calloc(1, sizeof *n);
    static uint32_t ids;
    pthread_mutex_lock(&lock);
    n->id = ++ids;
    for (int i = 0; i < 256; i++) if (!all[i]) { all[i] = n; break; }
    pthread_mutex_unlock(&lock);
    bool anywhere = (x & 0xFFFF0000) == 0x2FFF0000 || (x & 0xFFFF0000) == 0x1FFF0000;  // SDL's "centered" and "undefined"
    n->x = anywhere ? 0 : x; n->y = anywhere ? 0 : y;
    n->w = w > 0 ? w : 1; n->h = h > 0 ? h : 1;
    if (flags & W_FULLSCREEN) { n->x = n->y = 0; n->w = screen_wide; n->h = screen_tall; }
    n->flags = flags; n->parent = parent; n->title = strdup(title ? title : "");
    if (probe_log) probe_log("window %u: %dx%d at %d,%d flags %llx \"%s\"", n->id, n->w, n->h, n->x, n->y, flags, n->title);
    sdl_last_window = n;
    if (!(flags & W_HIDDEN)) { n->flags |= W_FOCUS; tell(n, 0x202, 0, 0); tell(n, 0x20E, 0, 0); }
    return n;
}
EX Window *SDL_CreateWindowWithProperties(uint32_t id) {
    if (!HELPER()) return NULL;
    pthread_mutex_lock(&lock);
    NSDictionary *p = [set_of(id) copy];
    pthread_mutex_unlock(&lock);
#define NUMBER(k) [p[@"SDL.window.create." k] longLongValue]
    return make([p[@"SDL.window.create.title"] UTF8String], (int)NUMBER("x"), (int)NUMBER("y"), (int)NUMBER("width"), (int)NUMBER("height"), NUMBER("flags"), NULL);
}
EX Window *SDL_CreateWindow(const char *title, int w, int h, uint64_t flags) { return HELPER() ? make(title, 0, 0, w, h, flags, NULL) : NULL; }
EX Window *SDL_CreatePopupWindow(Window *parent, int dx, int dy, int w, int h, uint64_t flags) {
    return HELPER() ? make("popup", (parent ? parent->x : 0) + dx, (parent ? parent->y : 0) + dy, w, h, flags, parent) : NULL;
}
static void drop_surface(Window *w) { if (w->surface) { free(w->surface->pixels); free(w->surface); w->surface = NULL; } }
EX void SDL_DestroyWindow(Window *w) {
    if (!w) return;
    if (probe_log) probe_log("window %u: gone", w->id);
    if (sdl_window_changed) sdl_window_changed(w, WINDOW_GONE);
    pthread_mutex_lock(&lock);
    for (int i = 0; i < 256; i++) { if (all[i] == w) all[i] = NULL; else if (all[i] && all[i]->parent == w) all[i]->parent = NULL; }
    if (sdl_last_window == w) sdl_last_window = NULL;
    pthread_mutex_unlock(&lock);
    drop_surface(w); free(w->title); free(w);
}
EX Window *SDL_GetWindowFromID(uint32_t id) {
    for (int i = 0; i < 256; i++) if (all[i] && all[i]->id == id) return all[i];
    return NULL;
}
EX uint32_t SDL_GetWindowID(Window *w) { return w ? w->id : 0; }
EX Window *SDL_GetWindowParent(Window *w) { return w ? w->parent : NULL; }
EX uint64_t SDL_GetWindowFlags(Window *w) { return w ? w->flags : 0; }
EX uint32_t SDL_GetDisplayForWindow(Window *w) { return 1; }
#define PAIR(name, a, b) EX bool name(Window *w, int *p, int *q) { if (!w) return false; if (p) *p = w->a; if (q) *q = w->b; return true; }
PAIR(SDL_GetWindowSize, w, h) PAIR(SDL_GetWindowSizeInPixels, w, h) PAIR(SDL_GetWindowPosition, x, y)
PAIR(SDL_GetWindowMinimumSize, min_w, min_h) PAIR(SDL_GetWindowMaximumSize, max_w, max_h)
EX bool SDL_SetWindowMinimumSize(Window *w, int a, int b) { if (!w) return false; w->min_w = a; w->min_h = b; return true; }
EX bool SDL_SetWindowMaximumSize(Window *w, int a, int b) { if (!w) return false; w->max_w = a; w->max_h = b; return true; }
static void changed(Window *w, int what) { if (sdl_window_changed) sdl_window_changed(w, what); }
EX bool SDL_SetWindowSize(Window *w, int a, int b) {
    if (!w) return false;
    if ((w->w == a && w->h == b) || a < 1 || b < 1 || w->flags & W_FULLSCREEN) return true;
    w->w = a; w->h = b;
    changed(w, WINDOW_SIZED); tell(w, 0x206, a, b); tell(w, 0x207, a, b);
    return true;
}
EX bool SDL_SetWindowPosition(Window *w, int a, int b) {
    if (!w) return false;
    if ((a & 0xFFFF0000) == 0x2FFF0000 || (a & 0xFFFF0000) == 0x1FFF0000) a = b = 0;
    if ((w->x == a && w->y == b) || w->flags & W_FULLSCREEN) return true;
    w->x = a; w->y = b;
    changed(w, WINDOW_MOVED); tell(w, 0x205, a, b);
    return true;
}
EX bool SDL_ShowWindow(Window *w) {
    if (!w) return false;
    if (!(w->flags & W_HIDDEN)) return true;
    w->flags = (w->flags & ~(uint64_t)W_HIDDEN) | W_FOCUS;
    changed(w, WINDOW_SHOWN); tell(w, 0x202, 0, 0); tell(w, 0x204, 0, 0); tell(w, 0x20E, 0, 0);
    return true;
}
EX bool SDL_HideWindow(Window *w) {
    if (!w) return false;
    if (w->flags & W_HIDDEN) return true;
    w->flags = (w->flags & ~(uint64_t)W_FOCUS) | W_HIDDEN;
    changed(w, WINDOW_HIDDEN); tell(w, 0x203, 0, 0); tell(w, 0x20F, 0, 0);
    return true;
}
EX bool SDL_RaiseWindow(Window *w) { if (!w) return false; w->flags |= W_FOCUS; changed(w, WINDOW_RAISED); tell(w, 0x20E, 0, 0); return true; }
EX bool SDL_SetWindowFullscreen(Window *w, bool on) { if (!w) return false; w->flags = on ? w->flags | W_FULLSCREEN : w->flags & ~(uint64_t)W_FULLSCREEN; return true; }
EX bool SDL_MaximizeWindow(Window *w) { return true; }
EX bool SDL_MinimizeWindow(Window *w) { return true; }
EX bool SDL_RestoreWindow(Window *w) { return true; }
EX bool SDL_SetWindowTitle(Window *w, const char *t) { if (!w) return false; free(w->title); w->title = strdup(t ? t : ""); return true; }
EX bool SDL_SetWindowIcon(Window *w, Surface *s) { return true; }
EX bool SDL_SetWindowHitTest(Window *w, void *f, void *data) { return true; }
EX bool SDL_SetAppMetadata(const char *a, const char *b, const char *c) { return true; }

// The helper only clears a window itself; its pages are drawn by Chromium.

EX Surface *SDL_CreateSurfaceFrom(int w, int h, uint32_t format, void *pixels, int pitch) {
    Surface *s = calloc(1, sizeof *s);
    *s = (Surface){.format = format, .w = w, .h = h, .pitch = pitch, .pixels = pixels, .refs = 1};
    return s;
}
EX void SDL_DestroySurface(Surface *s) { free(s); }
EX Surface *SDL_GetWindowSurface(Window *w) {
    if (!w) return NULL;
    if (w->surface && (w->surface->w != w->w || w->surface->h != w->h)) drop_surface(w);
    if (!w->surface) w->surface = SDL_CreateSurfaceFrom(w->w, w->h, 0x16161804, calloc(w->w * w->h, 4), w->w * 4);
    return w->surface;
}
EX void *SDL_CreateSoftwareRenderer(Surface *s) { return calloc(1, 16); }
EX void SDL_DestroyRenderer(void *r) { free(r); }
EX bool SDL_SetRenderDrawColor(void *r, uint8_t a, uint8_t b, uint8_t c, uint8_t d) { return true; }
EX bool SDL_RenderClear(void *r) { return true; }
EX bool SDL_RenderPresent(void *r) { return true; }
