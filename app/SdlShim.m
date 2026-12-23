// The part of SDL3 that steamui calls and that must answer something real; the rest are generated stubs.
#import <UIKit/UIKit.h>
#include <mach/mach_time.h>
#include <pthread.h>
#include <stdbool.h>
#include "SdlWindows.h"

#define EX __attribute__((visibility("default")))
typedef struct { int x, y, w, h; } Area;
typedef struct { uint32_t display, format; int w, h; float density, rate; int num, den; void *internal; } Mode;
enum { XRGB8888 = 0x16161804 };

EX bool SDL_Init(uint32_t f) { return true; }
EX bool SDL_InitSubSystem(uint32_t f) { return true; }
EX uint32_t SDL_WasInit(uint32_t f) { return f ? f : 0x20; }
EX bool SDL_SetHint(const char *n, const char *v) { return true; }
EX const char *SDL_GetError(void) { return ""; }
EX const char *SDL_GetPlatform(void) { return "macOS"; }
EX const char *SDL_GetRevision(void) { return "SDL-release-3.2.0"; }
EX uint64_t SDL_GetTicks(void) { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1000000; }
// Steam opens and reads controllers only while it holds this lock.
static pthread_mutex_t joysticks = PTHREAD_RECURSIVE_MUTEX_INITIALIZER;
EX void SDL_LockJoysticks(void) { pthread_mutex_lock(&joysticks); }
EX bool SDL_TryLockJoysticks(void) { return !pthread_mutex_trylock(&joysticks); }
EX void SDL_UnlockJoysticks(void) { pthread_mutex_unlock(&joysticks); }
EX void SDL_free(void *p) { free(p); }
EX int SDL_abs(int v) { return abs(v); }
EX uint32_t SDL_GetPrimaryDisplay(void) { return 1; }
EX uint32_t *SDL_GetDisplays(int *count) {
    uint32_t *d = calloc(2, sizeof *d);
    d[0] = 1;
    if (count) *count = 1;
    return d;
}
EX bool SDL_GetDisplayBounds(uint32_t id, Area *r) { *r = (Area){0, 0, screen_wide, screen_tall}; return true; }
EX const Mode *SDL_GetDesktopDisplayMode(uint32_t id) {
    static Mode m = {1, XRGB8888, 0, 0, 1, 60, 60, 1, NULL};
    m.w = screen_wide; m.h = screen_tall;
    return &m;
}
EX float SDL_GetDisplayContentScale(uint32_t id) { return 1; }
EX float SDL_GetWindowDisplayScale(void *w) { return 1; }
EX const char *SDL_GetDisplayName(uint32_t id) { return "iPhone"; }
EX uint32_t SDL_GetDisplayProperties(uint32_t id) { return 0; }
EX uint32_t SDL_GetGlobalMouseState(float *x, float *y) { if (x) *x = 0; if (y) *y = 0; return 0; }
EX int SDL_GetPowerInfo(int *seconds, int *percent) { if (seconds) *seconds = -1; if (percent) *percent = -1; return 0; }
#define NONE(name) EX void *name(int *count) { if (count) *count = 0; return NULL; }
NONE(SDL_GetGamepads) NONE(SDL_GetJoysticks) NONE(SDL_GetAudioPlaybackDevices) NONE(SDL_GetAudioRecordingDevices)
EX bool SDL_GetRectIntersection(const Area *a, const Area *b, Area *r) {
    CGRect c = CGRectIntersection(CGRectMake(a->x, a->y, a->w, a->h), CGRectMake(b->x, b->y, b->w, b->h));
    bool some = !CGRectIsNull(c) && c.size.width > 0 && c.size.height > 0;
    *r = some ? (Area){c.origin.x, c.origin.y, c.size.width, c.size.height} : (Area){0};
    return some;
}
EX bool SDL_GetRectUnion(const Area *a, const Area *b, Area *r) {
    CGRect c = CGRectUnion(CGRectMake(a->x, a->y, a->w, a->h), CGRectMake(b->x, b->y, b->w, b->h));
    *r = (Area){c.origin.x, c.origin.y, c.size.width, c.size.height};
    return true;
}
EX void SDL_GUIDToString(uint64_t a, uint64_t b, char *out, int n) { snprintf(out, n, "%016llx%016llx", a, b); }
