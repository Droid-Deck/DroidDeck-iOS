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

// Windows programs live in the 16 GB from START. Steam's browser reserves much more than it uses, and would take that too, and Steam's pictures would lie anywhere.
// So 12 GB of it are kept while no program runs, under a label of their own; what is in the first 4 GB stays there. An address is asked for without force, so
// nothing that exists is replaced. When a program ends, its addresses are never free for others: Session.m gives them the label at once.
#define START ((char *)0x7000000000)
#define GB ((size_t)1 << 30)
// The first two times 4 GB are for 32-bit programs, each of which needs them in one piece. They stay kept until one asks for them: while a game runs, the
// system's memory for Steam may come to lie anywhere, and stay there.
#define WINDOW (START + 4 * GB)
#define END (START + 16 * GB)
enum { KEPT = 245, WINDOWS = 2 };
static bool window_kept[WINDOWS];
bool keep_addresses(uint64_t at, size_t size) { return mmap((void *)at, size, PROT_NONE, MAP_PRIVATE | MAP_ANON | MAP_NORESERVE | MAP_FIXED, VM_MAKE_TAG(KEPT), 0) != MAP_FAILED; }
static void each_region(char *at, char *end, void (^does)(char *from, size_t size, int kind)) {  // kind -1: nothing there
    while (at < end) {
        vm_address_t next = (vm_address_t)at;
        vm_size_t size = 0;
        natural_t depth = 0;
        struct vm_region_submap_info_64 i;
        mach_msg_type_number_t count = VM_REGION_SUBMAP_INFO_COUNT_64;
        bool last = vm_region_recurse_64(mach_task_self(), &next, &size, &depth, (vm_region_recurse_info_t)&i, &count) || (char *)next >= end;
        char *from = last ? end : MAX((char *)next, at);
        if (from > at) does(at, from - at, -1);
        if (last) return;
        at = MIN((char *)next + size, end);
        does(from, at - from, i.user_tag);
    }
}
void give_window(unsigned long at) {  // changes.py
    for (int i = 0; i < WINDOWS; i++) {
        if (!window_kept[i] || (char *)at != WINDOW + i * 4 * GB) continue;
        munmap((void *)at, 4 * GB);
        window_kept[i] = false;
    }
}
unsigned long rest_window(void) {  // changes.py
    if (getenv("MADEIRA_WOW_HOLD_WINDOWS") || !window_kept[WINDOWS - 1]) return 0;  // Games.m: other 32-bit programs will need it
    window_kept[WINDOWS - 1] = false;
    return (unsigned long)(WINDOW + (WINDOWS - 1) * 4 * GB);
}
static void keep_room(void) {
    each_region(WINDOW, END, ^(char *from, size_t size, int kind) {
        void *p = kind < 0 ? mmap(from, size, PROT_NONE, MAP_PRIVATE | MAP_ANON | MAP_NORESERVE, VM_MAKE_TAG(KEPT), 0) : from;
        if (p != from && p != MAP_FAILED) munmap(p, size);
    });
    for (int i = 0; i < WINDOWS; i++) {
        __block bool whole = true;
        each_region(WINDOW + i * 4 * GB, WINDOW + (i + 1) * 4 * GB, ^(char *from, size_t size, int kind) {
            if (whole && kind != KEPT) note("windows: %zu KB of kind %d at %p, where a 32-bit program could be", size >> 10, kind, from);
            whole &= kind == KEPT;
        });
        window_kept[i] = whole;
    }
}
static void give_room(void) {
    __block size_t all = 0;
    for (int i = 0; i <= WINDOWS; i++) {
        char *from = WINDOW + i * 4 * GB;
        if (i == WINDOWS || !window_kept[i]) each_region(from, i == WINDOWS ? END : from + 4 * GB, ^(char *at, size_t size, int kind) { if (kind == KEPT && !munmap(at, size)) all += size; });
    }
    note("windows: %zu MB of addresses kept for it", all >> 20);
}

// The debugger approves one range for all the code that Wine and FEX produce, before the first program: 1 GB if it is quick and the iPhone has the memory for it,
// as programs that consist of many (Chromium: RPG Maker games) need more than half of that. It does so by writing to every page. After that iOS gets the memory
// back; the pages stay approved, also when they come back empty. It takes only pages that are this app's alone, which each becomes with a write from here,
// and that are in memory: one that was compressed meanwhile counts at both addresses until it is used there.
// Pages count as memory of the app when they are declared to be in use again, all of them, so that is not done: what is written to them stays, also when iOS runs
// short of memory.
// Never MADV_ZERO here: iOS 27.3 may not write to these pages itself and the iPhone restarts.
// Code runs in these addresses only, not in another view of the same memory, so every program uses them; Madeira's records of the pool stay (changes.py).
static void *run, *writable;
static size_t size;
static void code_pool_empty(void) {
    enum { PART = 64 << 20 };
    for (size_t part = 0; part < size; part += PART) {
        for (size_t at = part; at < part + PART; at += vm_page_size) { (void)((volatile char *)run)[at]; ((volatile char *)writable)[at] = 0; }
        madvise((char *)writable + part, PART, MADV_FREE_REUSABLE);
    }
}
static bool code_pool(void) {
    void *(*shell_code)(void *, size_t, size_t *, bool, void **) = dlsym(RTLD_DEFAULT, "shell_code_up_to");
    if (!run) {
        size = NSProcessInfo.processInfo.physicalMemory > 5 * GB ? GB : GB / 2;
        run = shell_code ? shell_code(START, GB / 2, &size, false, &writable) : NULL;
        if (run) code_pool_empty();
    }
    if (!run) { note("windows: no memory to run code from"); return false; }
    to_writable = (char *)writable - (char *)run;
    char text[32];
    snprintf(text, sizeof text, "%lx", (unsigned long)run); setenv("WINE_IOS_JIT_RX", text, 1);
    snprintf(text, sizeof text, "%lx", (unsigned long)writable); setenv("WINE_IOS_JIT_RW", text, 1);
    snprintf(text, sizeof text, "%zx", size); setenv("WINE_IOS_JIT_SIZE", text, 1);
    note("windows: %zu MB for code at %p, written at %p", size >> 20, run, writable);
    return true;
}

// Before the debugger leaves (app/App.m)
__attribute__((visibility("default"))) bool windows_prepare(void (*log)(const char *, ...)) {
    note = log;
    bool good = code_pool();
    keep_room();
    extern void vulkan_prepare(void (*log)(const char *, ...));  // Vulkan.m
    vulkan_prepare(log);
    return good;
}

// Swap space, as SteamOS has: a game's large blocks of memory are kept in a file, which iOS writes out and reads again as it needs the room, and which does not
// count against what an app may use. Wine takes the name away as soon as it has the file (changes.py), so that nothing is left of it when the game or the app ends.
static void swap_file(void) {
    if (getenv("NO_SWAP_FILE")) return;
    NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:@"swap"];
    NSNumber *room = [[NSURL fileURLWithPath:NSTemporaryDirectory()] resourceValuesForKeys:@[NSURLVolumeAvailableCapacityForImportantUsageKey] error:nil][NSURLVolumeAvailableCapacityForImportantUsageKey];
    long long most = MIN(4096, (room.longLongValue >> 20) - 1024);
    unlink(path.fileSystemRepresentation);
    if (most < 512 || ![NSFileManager.defaultManager createFileAtPath:path contents:nil attributes:@{NSFileProtectionKey: NSFileProtectionNone}]) { note("windows: no swap space, %lld MB are free", room.longLongValue >> 20); return; }
    setenv("MADEIRA_SWAP_FILE", path.fileSystemRepresentation, 1);
    setenv("MADEIRA_SWAP_MB", [NSString stringWithFormat:@"%lld", most].UTF8String, 1);
    setenv("MADEIRA_SWAP_COVERAGE", "broad", 0);
    setenv("MADEIRA_SWAP_MIN_KB", "1024", 0);
}

// files: folder with arm64ec-windows, aarch64-windows, i386-windows and nls. prefix: the game's Windows folder (Steam's compatdata/<id>/pfx), a copy of Proton's.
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
    extern volatile int stop_programs_wanted;  // changes.py
    stop_programs_wanted = 0;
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
    setenv("USER", "steamuser", 1);  // Windows' user has this name in Proton, and Steam keeps the saves of its cloud there
    // The controller is also a HID device (xbox_pad.py), with the numbers that Proton gives it.
    const char *spoof = getenv("PROTON_SPOOF_STEAMINPUT_VIDPID");
    setenv("MADEIRA_HIDPAD", spoof && *spoof != '0' ? "x360" : "steam", 0);
    setenv("MADEIRA_X64_IMAGE_NOCOPY", "1", 0);  // FEX only reads x64 code, so it needs no place in the memory for code
    setenv("MADEIRA_CA_BUNDLE", [folder stringByAppendingPathComponent:@"cacert.pem"].fileSystemRepresentation, 1);  // the certificates a game trusts
    setenv("MADEIRA_GL_BACKEND", "zink", 0);  // OpenGL as on a PC: Mesa's
    setenv("MADEIRA_VULKAN_LIBRARY", "madeira-static-moltenvk", 0);  // Vulkan.m
    setenv("MADEIRA_GL_PERF", "0", 0);
    setenv("MADEIRA_PROBES", "0", 0);  // measuring that stops all threads up to 500 times a second
    setenv("MADEIRA_WOW_MIN_FREE_GB", "3", 0);  // a 32-bit program gets 4 GB of addresses if this much is left beside them; Steam has most of an app's 63
    setenv("MADEIRA_WOW_REAP_DEAD", "0", 0);  // the addresses of a 32-bit program are used again once its threads are gone: Killed.m ends them, and a suspended one goes on for that
    setenv("MADEIRA_WOW_RWX_PLAIN", "1", 0);  // what a 32-bit program calls code is data here, which FEX translates: it can be written to without a fault for each write
    setenv("MADEIRA_HW_REGISTRY", "2", 0);  // how many processors there are, as wineboot writes it: the prefix came with the 128 of the machine that made it
    setenv("MADEIRA_LEAN_DIAG", "1", 0);  // walks through all memory every ten minutes, not every one
    setenv("DXMT_SMALL_RINGS", "1", 0);  // blocks of 4 MB, not 32, for what is on its way to the graphics chip
    setenv("DXMT_CENSUS_THROTTLE", "1", 0);  // DXMT's report on its memory every 10 seconds, not several times a second between frames
    swap_file();
    if (arguments && *arguments) setenv("MADEIRA_ARGS", arguments, 1); else unsetenv("MADEIRA_ARGS");
    if (start_in && *start_in) setenv("MADEIRA_WORKDIR", start_in, 1); else unsetenv("MADEIRA_WORKDIR");
    [NSFileManager.defaultManager createDirectoryAtPath:@(prefix) withIntermediateDirectories:YES attributes:nil error:nil];
    char *place = strdup(prefix);
    if (!getenv("MADEIRA_SCREEN_W")) { setenv("MADEIRA_SCREEN_W", "1280", 1); setenv("MADEIRA_SCREEN_H", "720", 1); }
    // Windows tells the app about the screen's size only when a program changes it, and the last program may have.
    void winios_display_mode_changed(int, int);
    winios_display_mode_changed(atoi(getenv("MADEIRA_SCREEN_W")), atoi(getenv("MADEIRA_SCREEN_H")));
    dispatch_async(dispatch_get_main_queue(), ^{ game_window_show(); });
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        madeira_seed_prefix_if_needed(place);
        int bad = wineserver_start(place);
        for (int i = 0; !bad && i < 500 && !__atomic_load_n(&wineserver_ready, __ATOMIC_ACQUIRE); i++) usleep(20000);
        if (bad || !wineserver_ready) note("windows: the server did not start (%d)", bad = bad ? bad : -1);
        else { give_room(); bad = wine_process_start(place); }
        note("windows: %s in %s: %s", getenv("MADEIRA_EXE"), place, bad ? "did not start" : "started");
        while (!bad && wine_process_is_running()) usleep(100000);
        int code = bad ? bad : wine_process_exit_code();
        note("windows: ended with %d", code);
        session_end(restore);
        code_pool_empty();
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
