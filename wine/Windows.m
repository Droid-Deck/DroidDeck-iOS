// Runs a Windows program inside the app: Wine and FEX as Madeira built them for iOS (GPL-3), started from our own app instead of Madeira's.
// Built by make.sh into libwindows.dylib, which is loaded only when a game starts.
#import <UIKit/UIKit.h>
#include <dlfcn.h>
#include <signal.h>
#include <mach/mach.h>
#include <sys/mman.h>

extern int wineserver_start(const char *prefix), wineserver_is_running(void), wineserver_ready;
extern void wineserver_stop(void), madeira_seed_prefix_if_needed(const char *prefix);
extern int wine_process_start(const char *prefix), wine_process_is_running(void), wine_process_exit_code(void);
extern void wine_set_ui_log_callback(void (*f)(const char *));
extern void game_window_show(void), game_window_hide(void);

void (*note)(const char *fmt, ...);  // Killed.m uses it too
static NSString *folder;
static int64_t to_writable;

// Madeira's code looks for its files in the app; ours are in a folder of the app's data (compiled with -DmainBundle=windowsBundle).
@implementation NSBundle (Windows)
+ (NSBundle *)windowsBundle { return [NSBundle bundleWithPath:folder]; }
@end

int windows_executable_path(char *path, uint32_t *size) {  // for Wine's loader: its folder, as if the app were in it
    return snprintf(path, *size, "%s/app", folder.fileSystemRepresentation) < (int)*size ? 0 : -1;
}

// Wine expects a process of its own, but Steam is in this one. These replace the system's functions for this library only: the current folder is moved
// for one thread, and the app keeps its name and its locale (Wine then asks the phone for the language).
extern int pthread_chdir_np(const char *path), pthread_fchdir_np(int fd);
int chdir(const char *path) { return pthread_chdir_np(path); }
int fchdir(int fd) { return pthread_fchdir_np(fd); }
void setprogname(const char *name) {}
unsigned short umask(unsigned short mask) { return 022; }  // Wine only reads it, by taking all permissions away for a moment
char *setlocale(int category, const char *locale) { return "C"; }

// What Wine sets for the whole process and cannot be kept from it is put back after the game: signal handlers and the environment.
extern char **environ;
static struct sigaction handlers[NSIG];
static NSDictionary<NSString *, NSString *> *settings(void) {
    NSMutableDictionary *all = [NSMutableDictionary new];
    for (char **e = environ; e && *e; e++) {
        char *is = strchr(*e, '=');
        NSString *name = is ? [[NSString alloc] initWithBytes:*e length:is - *e encoding:NSUTF8StringEncoding] : nil, *value = is ? @(is + 1) : nil;
        if (name && value) all[name] = value;
    }
    return all;
}
static NSDictionary *before;
static void remember(void) {
    before = settings();
    for (int i = 1; i < NSIG; i++) sigaction(i, NULL, &handlers[i]);
}
static void restore(void) {
    for (int i = 1; i < NSIG; i++) if (i != SIGKILL && i != SIGSTOP) sigaction(i, &handlers[i], NULL);
    NSDictionary *now = settings();
    for (NSString *n in now) if (!before[n]) unsetenv(n.UTF8String);
    for (NSString *n in before) if (![before[n] isEqual:now[n]]) setenv(n.UTF8String, [before[n] UTF8String], 1);
}

// Valve's lsteamclient loads Steam's library by its path. Here the app has loaded it, and hands it over.
static void *steam;
void *steam_dlopen(const char *path, int mode) { return steam; }
static bool known(const char *version) { return true; }
static void missing(int pipe, const char *version) { note("game: Steam has no %s", version); }
void *steam_dlsym(void *handle, const char *name) {
    void *f = dlsym(handle, name);
    if (f) return f;
    if (!strcmp(name, "Steam_IsKnownInterface")) return known;  // the Mac's library lacks these two
    return !strcmp(name, "Steam_NotifyMissingInterface") ? missing : NULL;
}

// What Madeira's Swift part answers
int64_t fex_get_jit_write_offset(void) { return to_writable; }
int winios_mouse_routing_enabled(void) { return 0; }
long MadeiraDonorPoolStart(long megabytes, int purgeable) { return 0; }  // memory lent by helper processes, which we have none of
static void from_wine(const char *line) {}  // all of it is in Documents/madeira-log.txt

#ifdef NO_DXMT  // Built without DXMT: no Direct3D, but programs that draw through GDI run.
static int no_direct3d(void *arguments) { return (int)0xC00000BB; }  // STATUS_NOT_SUPPORTED
const void *dxmt_winemetal_unix_call_funcs[1024] = {[0 ... 1023] = no_direct3d}, *dxmt_winemetal_unix_call_wow64_funcs[1024] = {[0 ... 1023] = no_direct3d};
const void *const dxmt_d3d9_unix_call_wow64_funcs[1024] = {[0 ... 1023] = no_direct3d};
uint64_t madeira_get_present_count(void) { return 0; }
int madeira_get_vsync_locked(void) { return 1; }
const char *madeira_wmt_released_class(uintptr_t at, uint64_t *ago) { return NULL; }
#endif

// Windows programs live in the 16 GB from START. Steam's browser reserves much more than it uses, and would take that too. 12 GB of it are kept free while no program
// runs; what is in the other 4 GB stays there. An address is asked for without force, so nothing that exists is replaced.
#define START ((char *)0x7000000000)
#define GB ((size_t)1 << 30)
static void *kept[64];
static size_t kept_size[64];
static void keep_room(void) {
    int n = 0;
    for (char *at = START + 4 * GB; at < START + 16 * GB && n < 64;) {
        vm_address_t next = (vm_address_t)at;
        vm_size_t size = 0;
        natural_t depth = 0;
        struct vm_region_submap_info_64 i;
        mach_msg_type_number_t count = VM_REGION_SUBMAP_INFO_COUNT_64;
        if (vm_region_recurse_64(mach_task_self(), &next, &size, &depth, (vm_region_recurse_info_t)&i, &count)) next = (vm_address_t)(START + 16 * GB);
        size_t free = MIN((char *)next, START + 16 * GB) - at;
        if ((char *)next > at && free >= 1 << 20) {
            void *p = mmap(at, free, PROT_NONE, MAP_PRIVATE | MAP_ANON | MAP_NORESERVE, -1, 0);
            if (p == at) { kept[n] = p; kept_size[n++] = free; } else if (p != MAP_FAILED) munmap(p, free);
        }
        at = (char *)next + size;
    }
}
static void give_room(void) {
    size_t all = 0;
    for (int i = 0; i < 64; i++) if (kept_size[i]) { munmap(kept[i], kept_size[i]); all += kept_size[i]; kept_size[i] = 0; }
    note("windows: %zu MB of addresses kept for it", all >> 20);
}

// The debugger approves one range for all the code that Wine and FEX produce, before the first program. Memory is only used for what is written there.
// Code runs in these addresses only, not in another view of the same memory, so every program uses them; Madeira's records of the pool stay (changes.py).
static bool code_pool(void) {
    enum { size = 256 << 20 };
    static void *run, *writable;
    void *(*shell_code)(void *, size_t, bool, void **) = dlsym(RTLD_DEFAULT, "shell_code");
    if (!run) run = shell_code ? shell_code(START, size, false, &writable) : NULL;
    if (!run) { note("windows: no memory to run code from"); return false; }
    to_writable = (char *)writable - (char *)run;
    char text[32];
    snprintf(text, sizeof text, "%lx", (unsigned long)run); setenv("WINE_IOS_JIT_RX", text, 1);
    snprintf(text, sizeof text, "%lx", (unsigned long)writable); setenv("WINE_IOS_JIT_RW", text, 1);
    snprintf(text, sizeof text, "%x", size); setenv("WINE_IOS_JIT_SIZE", text, 1);
    note("windows: %d MB for code at %p, written at %p", size >> 20, run, writable);
    return true;
}

// Before the debugger leaves (app/App.m)
__attribute__((visibility("default"))) bool windows_prepare(void (*log)(const char *, ...)) {
    note = log;
    bool good = code_pool();
    keep_room();
    return good;
}

// What a game looks up to find Steam. Proton's Wine has these in the registry of every new prefix (wine.inf); ours gets them before its first start.
static void steam_registry(NSString *prefix) {
    NSString *user = @"\n[Software\\\\Valve\\\\Steam] 1\n\"SteamExe\"=\"C:\\\\Program Files (x86)\\\\Steam\\\\Steam.exe\"\n\"SteamPath\"=\"C:\\\\Program Files (x86)\\\\Steam\"\n"
        "\n[Software\\\\Valve\\\\Steam\\\\ActiveProcess] 1\n\"PID\"=dword:0000fffe\n\"SteamClientDll\"=\"C:\\\\Program Files (x86)\\\\Steam\\\\steamclient.dll\"\n"
        "\"SteamClientDll64\"=\"C:\\\\Program Files (x86)\\\\Steam\\\\steamclient64.dll\"\n\"SteamPath\"=\"C:\\\\Program Files (x86)\\\\Steam\"\n";
    NSString *system = @"\n[Software\\\\Wow6432Node\\\\Valve\\\\Steam] 1\n\"InstallPath\"=\"C:\\\\Program Files (x86)\\\\Steam\"\n";
    NSDictionary *files = @{@"user.reg": user, @"system.reg": system};
    for (NSString *f in files) {
        NSString *path = [prefix stringByAppendingPathComponent:f];
        NSData *now = [NSData dataWithContentsOfFile:path];
        const char *known = [f isEqual:@"user.reg"] ? "\"SteamClientDll64\"" : "Valve\\\\Steam]";
        if (!now.length || memmem(now.bytes, now.length, known, strlen(known))) continue;
        NSFileHandle *h = [NSFileHandle fileHandleForWritingAtPath:path];
        [h seekToEndOfFile]; [h writeData:[files[f] dataUsingEncoding:NSUTF8StringEncoding]]; [h closeFile];
    }
}

// files: folder with arm64ec-windows, aarch64-windows, nls and prefix-template.tar.gz. prefix: the game's Windows folder (Steam's compatdata/<id>/pfx).
// env: more settings for the program. client: Steam's library for it, or NULL. program: a Windows path. Returns at once; over is called with the exit code when the program and what it started have ended.
__attribute__((visibility("default"))) bool windows_start(const char *files, const char *prefix, const char *program, const char *arguments, const char *start_in, char *const env[], void *client,
                                                          void (*log)(const char *, ...), void (*over)(int code)) {
    note = log;
    folder = @(files);
    wine_set_ui_log_callback(from_wine);
    if (wine_process_is_running()) { note("windows: another program is still running"); return false; }
    extern bool session_begin(NSString *folder); extern void session_end(void (*signals)(void));  // Session.m
    if (!session_begin(folder)) return false;
    remember();
    if (!code_pool()) { restore(); return false; }
    NSString *documents = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES)[0];
    unlink([documents stringByAppendingPathComponent:@"madeira-log.txt"].fileSystemRepresentation);  // one game at a time
    steam = client;
    for (int i = 0; env && env[i]; i++) {  // Steam gives a game all of its own settings and more; the additions are the game's
        char name[128], *is = strchr(env[i], '=');
        if (!is || is - env[i] >= (long)sizeof name) continue;
        snprintf(name, sizeof name, "%.*s", (int)(is - env[i]), env[i]);
        if (!getenv(name) && strncmp(name, "DYLD_", 5)) setenv(name, is + 1, 1);
    }
    setenv("MADEIRA_EXE", program, 1);
    // SDL reads Xbox controllers from USB reports, which there are none of here, unless told not to. Then it asks XInput.
    if (!getenv("SDL_JOYSTICK_RAWINPUT")) setenv("SDL_JOYSTICK_RAWINPUT", "0", 1);
    setenv("MADEIRA_PROBES", "0", 0);  // measuring that stops all threads up to 500 times a second
    setenv("MADEIRA_WOW_MIN_FREE_GB", "3", 0);  // a 32-bit program gets 4 GB of addresses if this much is left beside them; Steam has most of an app's 63
    setenv("MADEIRA_WOW_RWX_PLAIN", "1", 0);  // what a 32-bit program calls code is data here, which FEX translates: it can be written to without a fault for each write
    setenv("MADEIRA_LEAN_DIAG", "1", 0);  // walks through all memory every ten minutes, not every one
    setenv("DXMT_CENSUS_THROTTLE", "1", 0);  // DXMT's report on its memory every 10 seconds, not several times a second between frames
    if (arguments && *arguments) setenv("MADEIRA_ARGS", arguments, 1); else unsetenv("MADEIRA_ARGS");
    if (start_in && *start_in) setenv("MADEIRA_WORKDIR", start_in, 1); else unsetenv("MADEIRA_WORKDIR");
    [NSFileManager.defaultManager createDirectoryAtPath:@(prefix) withIntermediateDirectories:YES attributes:nil error:nil];
    char *place = strdup(prefix);
    if (!getenv("MADEIRA_SCREEN_W")) { setenv("MADEIRA_SCREEN_W", "1280", 1); setenv("MADEIRA_SCREEN_H", "720", 1); }
    dispatch_async(dispatch_get_main_queue(), ^{ game_window_show(); });
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        madeira_seed_prefix_if_needed(place);
        if (steam && !wineserver_is_running()) steam_registry(@(place));
        int bad = wineserver_start(place);
        for (int i = 0; !bad && i < 500 && !__atomic_load_n(&wineserver_ready, __ATOMIC_ACQUIRE); i++) usleep(20000);
        if (bad || !wineserver_ready) note("windows: the server did not start (%d)", bad = bad ? bad : -1);
        else { give_room(); bad = wine_process_start(place); }
        note("windows: %s in %s: %s", getenv("MADEIRA_EXE"), place, bad ? "did not start" : "started");
        while (!bad && wine_process_is_running()) usleep(100000);
        int code = bad ? bad : wine_process_exit_code();
        note("windows: ended with %d", code);
        session_end(restore);
        keep_room();
        dispatch_async(dispatch_get_main_queue(), ^{ game_window_hide(); });
        free(place);
        if (over) over(code);
    });
    return true;
}
__attribute__((visibility("default"))) void windows_stop(void) {
    extern volatile int stop_programs_wanted;  // changes.py
    stop_programs_wanted = 1;
}

// What @available becomes; Apple's compiler brings it, the one that builds this does not.
int32_t __isPlatformVersionAtLeast(uint32_t platform, uint32_t major, uint32_t minor, uint32_t patch) {
    return [NSProcessInfo.processInfo isOperatingSystemAtLeastVersion:(NSOperatingSystemVersion){major, minor, patch}];
}
