// Runs a Windows program inside the app: Wine and FEX as Madeira built them for iOS (GPL-3), started from our own app instead of Madeira's.
// Built by make.sh into libwindows.dylib, which is loaded only when a game starts.
#import <UIKit/UIKit.h>
#include <dlfcn.h>
#include <mach/mach.h>
#include <sys/mman.h>

extern int wineserver_start(const char *prefix), wineserver_is_running(void), wineserver_ready;
extern int wine_process_start(const char *prefix), wine_process_is_running(void), wine_process_exit_code(void);
extern void wine_set_ui_log_callback(void (*f)(const char *));
extern void game_window_show(void), game_window_hide(void);

static void (*note)(const char *fmt, ...);
static NSString *folder;
static int64_t to_writable;

// Madeira's code looks for its files in the app; ours are in a folder of the app's data (compiled with -DmainBundle=windowsBundle).
@implementation NSBundle (Windows)
+ (NSBundle *)windowsBundle { return [NSBundle bundleWithPath:folder]; }
@end

int windows_executable_path(char *path, uint32_t *size) {  // for Wine's loader: its folder, as if the app were in it
    return snprintf(path, *size, "%s/app", folder.fileSystemRepresentation) < (int)*size ? 0 : -1;
}

// What Madeira's Swift part answers
int64_t fex_get_jit_write_offset(void) { return to_writable; }
int winios_mouse_routing_enabled(void) { return 0; }
long MadeiraDonorPoolStart(long megabytes, int purgeable) { return 0; }  // memory lent by helper processes, which we have none of
static void from_wine(const char *line) { note("windows: %s", line); }

#ifdef NO_DXMT  // Built without DXMT: no Direct3D, but programs that draw through GDI run.
static int no_direct3d(void *arguments) { return (int)0xC00000BB; }  // STATUS_NOT_SUPPORTED
const void *dxmt_winemetal_unix_call_funcs[1024] = {[0 ... 1023] = no_direct3d}, *dxmt_winemetal_unix_call_wow64_funcs[1024] = {[0 ... 1023] = no_direct3d};
const void *const dxmt_d3d9_unix_call_wow64_funcs[1024] = {[0 ... 1023] = no_direct3d};
uint64_t madeira_get_present_count(void) { return 0; }
int madeira_get_vsync_locked(void) { return 1; }
const char *madeira_wmt_released_class(uintptr_t at, uint64_t *ago) { return NULL; }
#endif

// The debugger approves one range for all the code that Wine and FEX produce. Memory is only used for what is written there.
static bool code_pool(size_t size) {
    if (to_writable) return true;
    void *(*shell_code)(void *, size_t, bool, void **) = dlsym(RTLD_DEFAULT, "shell_code"), *writable = NULL;
    void *run = shell_code ? shell_code(NULL, size, false, &writable) : NULL;
    if (!run) { note("windows: no memory to run code from"); return false; }
    to_writable = (char *)writable - (char *)run;
    char text[32];
    snprintf(text, sizeof text, "%lx", (unsigned long)run); setenv("WINE_IOS_JIT_RX", text, 1);
    snprintf(text, sizeof text, "%lx", (unsigned long)writable); setenv("WINE_IOS_JIT_RW", text, 1);
    snprintf(text, sizeof text, "%lx", size); setenv("WINE_IOS_JIT_SIZE", text, 1);
    note("windows: %zu MB for code at %p, written at %p", size >> 20, run, writable);
    return true;
}

// files: folder with arm64ec-windows, aarch64-windows, nls and prefix-template.tar.gz. prefix: the game's Windows folder (Steam's compatdata/<id>/pfx).
// program: a Windows path. Returns at once; over is called with the exit code when the program and what it started have ended.
__attribute__((visibility("default"))) bool windows_start(const char *files, const char *prefix, const char *program, const char *arguments, const char *start_in,
                                                          void (*log)(const char *, ...), void (*over)(int code)) {
    note = log;
    folder = @(files);
    wine_set_ui_log_callback(from_wine);
    if (wine_process_is_running()) { note("windows: another program is still running"); return false; }
    if (!code_pool((size_t)256 << 20)) return false;
    setenv("MADEIRA_EXE", program, 1);
    if (arguments && *arguments) setenv("MADEIRA_ARGS", arguments, 1); else unsetenv("MADEIRA_ARGS");
    if (start_in && *start_in) setenv("MADEIRA_WORKDIR", start_in, 1); else unsetenv("MADEIRA_WORKDIR");
    [NSFileManager.defaultManager createDirectoryAtPath:@(prefix) withIntermediateDirectories:YES attributes:nil error:nil];
    // Wine raises signals and faults all the time, and with a debugger attached each one takes a round trip to it. Approved code keeps running without it.
    void (*leave)(void) = dlsym(RTLD_DEFAULT, "shell_leave_debugger");
    if (leave) leave();
    char *place = strdup(prefix);
    if (!getenv("MADEIRA_SCREEN_W")) { setenv("MADEIRA_SCREEN_W", "1280", 1); setenv("MADEIRA_SCREEN_H", "720", 1); }
    dispatch_async(dispatch_get_main_queue(), ^{ game_window_show(); });
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        int bad = wineserver_start(place);
        for (int i = 0; !bad && i < 500 && !__atomic_load_n(&wineserver_ready, __ATOMIC_ACQUIRE); i++) usleep(20000);
        if (bad || !wineserver_ready) note("windows: the server did not start (%d)", bad = bad ? bad : -1);
        else bad = wine_process_start(place);
        note("windows: %s in %s: %s", getenv("MADEIRA_EXE"), place, bad ? "did not start" : "started");
        while (!bad && wine_process_is_running()) usleep(100000);
        int code = bad ? bad : wine_process_exit_code();
        note("windows: ended with %d", code);
        dispatch_async(dispatch_get_main_queue(), ^{ game_window_hide(); });
        free(place);
        if (over) over(code);
    });
    return true;
}
// What @available becomes; Apple's compiler brings it, the one that builds this does not.
int32_t __isPlatformVersionAtLeast(uint32_t platform, uint32_t major, uint32_t minor, uint32_t patch) {
    return [NSProcessInfo.processInfo isOperatingSystemAtLeastVersion:(NSOperatingSystemVersion){major, minor, patch}];
}
