// Steam: Valve's client for the Mac, with its own Chromium, in this app. The shell calls app_start when code can be loaded (shell.m).
#import <UIKit/UIKit.h>
#include <sys/stat.h>
#import <Metal/Metal.h>
#include <dlfcn.h>
#include <mach/mach.h>
#include <execinfo.h>
#include <fcntl.h>
#include <os/proc.h>
#include <signal.h>
#include <sys/time.h>
#include <sys/mman.h>

#define EX __attribute__((visibility("default")))
static int log_fd = -1, notes_fd = -1;
static UILabel *title;
static UIView *title_in;
static volatile bool given_up;  // the title says why
static NSString *documents, *steam_dir;
NSString *valve_folder;  // Valve's packages as downloaded and unpacked
extern bool valve_open(NSString *folder, NSString *links);
extern void *valve_load(const char *name);
extern int (*valve_program(const char *name))(int, char **);
extern NSString *own_folder(void);
extern void *shell_view(const char *path, size_t *size, bool *known);
extern uint64_t game_pictures(void);
extern bool cef_host_drawn(void);

EX void probe_log(const char *fmt, ...) {
    char line[2048]; struct timeval t; gettimeofday(&t, NULL);
    int n = snprintf(line, sizeof line, "%02ld:%02ld.%03d ", (t.tv_sec / 60) % 60, t.tv_sec % 60, (int)(t.tv_usec / 1000));
    va_list a; va_start(a, fmt); n += vsnprintf(line + n, sizeof line - n - 2, fmt, a); va_end(a);
    if (n > (int)sizeof line - 2) n = sizeof line - 2;
    line[n++] = '\n';
    write(log_fd, line, n);
}
extern bool shell_refused(void *context);
static void crashed(int sig, siginfo_t *si, void *ctx) {
    if (sig == SIGTRAP && shell_refused(ctx)) return;
    ucontext_t *u = ctx;
    char b[192]; int n = snprintf(b, sizeof b, "CRASH signal %d at %p, pc %p, lr %p\n", sig, si->si_addr,
                                  (void *)u->uc_mcontext->__ss.__pc, (void *)u->uc_mcontext->__ss.__lr);
    void *f[60]; int deep = backtrace(f, 60);
    write(log_fd, b, n); backtrace_symbols_fd(f, deep, log_fd);
    write(notes_fd, b, n); backtrace_symbols_fd(f, deep, notes_fd);
    // Whose memory it was, and what it allowed, is not in the stack.
    vm_address_t at = (vm_address_t)si->si_addr;
    vm_size_t size = 0;
    natural_t depth = 16;
    struct vm_region_submap_info_64 about;
    mach_msg_type_number_t count = VM_REGION_SUBMAP_INFO_COUNT_64;
    if (!vm_region_recurse_64(mach_task_self(), &at, &size, &depth, (vm_region_recurse_info_t)&about, &count) && at <= (vm_address_t)si->si_addr)
        n = snprintf(b, sizeof b, "there: %p + %#lx, kind %u, access %d of %d\n", (void *)at, (unsigned long)size, about.user_tag, about.protection, about.max_protection);
    else n = snprintf(b, sizeof b, "there: nothing\n");
    write(log_fd, b, n);
    write(notes_fd, b, n);
    signal(sig, SIG_DFL); raise(sig);
}
// The short log that the player can share (Setup.m). Nothing that Steam or a game writes goes there.
static void tell(const char *fmt, ...) {
    char line[300];
    va_list a; va_start(a, fmt); vsnprintf(line, sizeof line, fmt, a); va_end(a);
    probe_log("%s", line);
    dprintf(notes_fd, "%s\n", line);
}
// For what Games.m has to say there
void share_note(const char *line) { tell("%s", line); }
static void thrown(NSException *e) { tell("EXCEPTION %.60s: %.200s", e.name.UTF8String, e.reason.UTF8String ?: ""); }
// Once more after Chromium's start, which puts all of them back to nothing. What somebody else catches stays theirs.
void catch_crashes(void) {
    // The main thread's own stack may be what ran out.
    static char stack[1 << 16];
    sigaltstack(&(stack_t){.ss_sp = stack, .ss_size = sizeof stack}, NULL);
    NSSetUncaughtExceptionHandler(thrown);
    struct sigaction s = {.sa_sigaction = crashed, .sa_flags = SA_SIGINFO | SA_ONSTACK};
    int sigs[] = {SIGSEGV, SIGBUS, SIGABRT, SIGILL, SIGTRAP, SIGFPE, SIGSYS};
    for (int i = 0; i < 7; i++) {
        struct sigaction now;
        if (!sigaction(sigs[i], NULL, &now) && now.sa_handler == SIG_DFL) sigaction(sigs[i], &s, NULL);
    }
}
static void say(NSString *s) { tell("%s", s.UTF8String); dispatch_async(dispatch_get_main_queue(), ^{ title.text = s; [title_in addSubview:title]; }); }
extern void where(char *out, size_t n, void *pc);  // Leaks.m
static thread_t loading;  // the thread that loads Steam and then runs it
// Where that thread is, for a start that shows nothing. Not for the main thread: naming an address takes dyld's lock, which the loading thread may hold.
static void tell_where(void) {
    arm_thread_state64_t a; mach_msg_type_number_t n = ARM_THREAD_STATE64_COUNT;
    uintptr_t at[12]; int deep = 0;
    if (!loading || thread_suspend(loading)) return;
    if (!thread_get_state(loading, ARM_THREAD_STATE64, (thread_state_t)&a, &n)) {
        at[deep++] = a.__pc; at[deep++] = a.__lr;
        uintptr_t frame[2]; vm_size_t got; vm_address_t fp = a.__fp;
        while (deep < 12 && fp && !vm_read_overwrite(mach_task_self(), fp, sizeof frame, (vm_address_t)frame, &got) && frame[1]) {
            at[deep++] = frame[1];
            if (frame[0] <= fp) break;
            fp = frame[0];
        }
    }
    thread_resume(loading);
    for (int i = 0; i < deep; i++) {
        char name[200];
        where(name, sizeof name, (void *)(at[i] & 0xFFFFFFFFF));
        tell("loading is at %s", name);
    }
}
// The title stays in front of Steam's screen until there is something on it.
static void watch_start(void) {
    __block bool warned = false;
    uint64_t from = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    [NSTimer scheduledTimerWithTimeInterval:.1 repeats:YES block:^(NSTimer *t) {
        double after = (clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - from) / 1e9;
        size_t left = os_proc_available_memory() >> 20;
        if (cef_host_drawn()) {
            tell("Steam's first picture was there after %.1f s, with %zu MB of memory left", after, left);
            [title removeFromSuperview];
            [t invalidate];
        } else if (!warned && !given_up && after > 90) {
            warned = true;
            say(@"Steam shows no picture yet.\nIf it stays like this, close the app and open it again.\nThe log under Help tells what happened.");
            tell("%zu MB of memory left", left);
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ tell_where(); });
        }
    }];
}
static void watch_memory(void) {
    static bool low;
    if (low || os_proc_available_memory() >> 20 >= 300) return;
    low = true;
    tell("less than 300 MB of memory left");
}

// What the macOS startup program exports for steamui.
EX int SteamBootstrapper_GetEUniverse(void) { return 1; }
EX const char *SteamBootstrapper_GetInstallDir(void) { return steam_dir.fileSystemRepresentation; }
EX const char *SteamBootstrapper_GetBaseUserDir(void) { return steam_dir.fileSystemRepresentation; }
EX const char *SteamBootstrapper_GetLoggingDir(void) {
    static char *p; if (!p) p = strdup([steam_dir stringByAppendingString:@"/logs"].fileSystemRepresentation); return p;
}
EX bool SteamBootstrapper_GetForwardedCommandLine(void *run, void *ctx) { return false; }
EX void SteamBootstrapper_SetCommandLineToRunOnExit(const char *c) {}

// Valve's Proton for ARM, which Steam downloads like any tool. Valve lists it for its Linux client on ARM (app 3043620); a Mac client does not read that
// list and refuses tools with arm64 in the name. The other names are Valve's for the Protons it chose for games.
static const struct { const char *name; int app; const char *title, *aliases; } protons[] = {
    {"proton_11_arm", 4628740, "Proton 11.0 (ARM64)",
     "proton-stable-arm64,proton-stable,proton-9,proton-9.0-1RC,proton-next,proton_next,proton-7.0-1,proton-7.0-2,proton-7.0-3,proton-7.0-4,proton-7.0-5,"
     "proton-7.0-6,proton-8.0-1,proton-8.0-2,proton-8.0-3,proton-8.0-4,proton-8.0-5,proton-8.0RC,proton-9.0-2RC,proton-9.0-3RC,proton-9.0-4RC,proton-10,"
     "proton-10.0-beta,proton-10.0-3RC,proton-10.0-4pin,proton-11.0-beta,proton-11.0,proton-11.0-2RC,proton-11.0-3RC,proton-experimental"},
};
NSString *steam_play_tools(void) {
    NSMutableArray *all = [NSMutableArray new];
    for (int i = 0; i < sizeof protons / sizeof *protons; i++) [all addObject:@[@(protons[i].name), @(protons[i].title)]];
    return [[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:all options:0 error:nil] encoding:NSUTF8StringEncoding];
}

// Steam writes next to its own files, so its folder lives in the app data. ValveUpdate.m puts Valve's shared files there.
static void lay_out(void) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *home = [NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES)[0] stringByAppendingPathComponent:@"home"];
    steam_dir = [home stringByAppendingPathComponent:@"Steam"];
    for (NSString *d in @[@"config", @"logs", @"package"])
        [fm createDirectoryAtPath:[steam_dir stringByAppendingPathComponent:d] withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *usual = [home stringByAppendingPathComponent:@"Library/Application Support"];
    [fm createDirectoryAtPath:usual withIntermediateDirectories:YES attributes:nil error:nil];
    [fm removeItemAtPath:[usual stringByAppendingPathComponent:@"Steam"] error:nil];
    [fm createSymbolicLinkAtPath:[usual stringByAppendingPathComponent:@"Steam"] withDestinationPath:steam_dir error:nil];
    // Steam Play, by Valve's own means: with these settings the client uses compatibility tools as it does on Linux on ARM.
    NSString *tools = [steam_dir stringByAppendingPathComponent:@"compatibilitytools.d"], *proton = [tools stringByAppendingPathComponent:@"proton"];
    [fm removeItemAtPath:[tools stringByAppendingPathComponent:@"ios-windows"] error:nil];  // from earlier versions
    [fm createDirectoryAtPath:proton withIntermediateDirectories:YES attributes:nil error:nil];
    NSMutableString *list = [@"\"compatibilitytools\"\n{\n\t\"compat_tools\"\n\t{\n" mutableCopy];
    for (int i = 0; i < sizeof protons / sizeof *protons; i++)
        [list appendFormat:@"\t\t\"%s\"\n\t\t{\n\t\t\t\"appid\" \"%d\"\n\t\t\t\"depotid\" \"%d\"\n\t\t\t\"install_path\" \".\"\n\t\t\t\"display_name\" \"%s\"\n\t\t\t\"from_oslist\" \"windows\"\n"
            "\t\t\t\"to_oslist\" \"linux\"\n\t\t\t\"aliases\" \"%s\"\n\t\t}\n", protons[i].name, protons[i].app, protons[i].app + 1, protons[i].title, protons[i].aliases];
    // When Proton has been installed or updated, Steam reads Proton's own manifest and keeps it in the last tool with that app number. This one takes it, so
    // that the manifest below stays in force: Proton's asks for Valve's container of Linux programs, which a Mac client does not know, and no game would start.
    for (int i = 0; i < sizeof protons / sizeof *protons; i++)
        [list appendFormat:@"\t\t\"%s_files\"\n\t\t{\n\t\t\t\"appid\" \"%d\"\n\t\t\t\"install_path\" \".\"\n\t\t\t\"display_name\" \"%s\"\n\t\t\t\"from_oslist\" \"windows\"\n"
            "\t\t\t\"to_oslist\" \"linux\"\n\t\t\t\"unlisted\" \"1\"\n\t\t}\n", protons[i].name, protons[i].app, protons[i].title];
    [list appendString:@"\t}\n}\n"];
    NSDictionary *own = @{
        [steam_dir stringByAppendingPathComponent:@"steam_dev.cfg"]: @"@sSteamCmdForcePlatformType linux\n@sSteamCmdForcePlatformCPU arm64\n",
        // Proton's own manifest also asks for Valve's container of Linux programs, which has no use here.
        [proton stringByAppendingPathComponent:@"toolmanifest.vdf"]: @"\"manifest\"\n{\n\t\"version\" \"2\"\n\t\"commandline\" \"/proton %verb%\"\n\t\"use_sessions\" \"1\"\n\t\"compatmanager_layer_name\" \"proton\"\n}\n",
        [proton stringByAppendingPathComponent:@"compatibilitytool.vdf"]: list};
    for (NSString *path in own) [own[path] writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil];
    chdir(steam_dir.fileSystemRepresentation);
    setenv("HOME",home.fileSystemRepresentation, 1);
    setenv("STEAM_BASE_FOLDER", steam_dir.fileSystemRepresentation, 1);
}

// A value in Steam's registry, unless Steam has written one there.
static void registry_default(NSString *name, NSString *value) {
    NSString *file = [steam_dir stringByAppendingPathComponent:@"registry.vdf"];
    NSString *r = [NSString stringWithContentsOfFile:file encoding:NSUTF8StringEncoding error:nil];
    if (!r.length) r = @"\"Registry\"\n{\n\t\"HKCU\"\n\t{\n\t\t\"Software\"\n\t\t{\n\t\t\t\"Valve\"\n\t\t\t{\n\t\t\t\t\"Steam\"\n\t\t\t\t{\n\t\t\t\t}\n\t\t\t}\n\t\t}\n\t}\n}\n";
    if ([r rangeOfString:[NSString stringWithFormat:@"\"%@\"", name] options:NSCaseInsensitiveSearch].length) return;
    NSRange at = NSMakeRange(0, 0);
    for (NSString *next in @[@"\"Valve\"", @"\"Steam\"", @"{"]) {
        at = [r rangeOfString:next options:NSCaseInsensitiveSearch range:NSMakeRange(NSMaxRange(at), r.length - NSMaxRange(at))];
        if (!at.length) return;
    }
    [[r stringByReplacingCharactersInRange:NSMakeRange(NSMaxRange(at), 0) withString:[NSString stringWithFormat:@"\n\t\t\t\t\t\"%@\"\t\t\"%@\"", name, value]]
        writeToFile:file atomically:YES encoding:NSUTF8StringEncoding error:nil];
}

// What the app's memory is made of, by the system's own labels, for the log
static void tell_memory(void) {
    task_vm_info_data_t v; mach_msg_type_number_t n = TASK_VM_INFO_COUNT;
    if (task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&v, &n)) return;
    size_t by[256] = {0};
    vm_address_t at = 0; vm_size_t size = 0; natural_t depth = 0;
    for (;;) {
        struct vm_region_submap_info_64 i; mach_msg_type_number_t c = VM_REGION_SUBMAP_INFO_COUNT_64;
        if (vm_region_recurse_64(mach_task_self(), &at, &size, &depth, (vm_region_recurse_info_t)&i, &c)) break;
        if (i.is_submap) { depth++; continue; }
        by[i.user_tag & 255] += ((size_t)i.pages_dirtied + i.pages_swapped_out) * vm_page_size;
        at += size;
    }
    char line[512]; int k = 0;
    for (int t = 0; t < 256; t++) if (by[t] >> 20 >= 15 && k < 480) k += snprintf(line + k, sizeof line - k, " %d:%zu", t, by[t] >> 20);
    thread_act_array_t all; mach_msg_type_number_t count;
    static struct { thread_t t; double used; } before[256];
    char busy[600] = ""; int b = 0;
    if (!task_threads(mach_task_self(), &all, &count)) {
        for (mach_msg_type_number_t j = 0; j < count; j++) {
            thread_extended_info_data_t e; mach_msg_type_number_t en = THREAD_EXTENDED_INFO_COUNT;
            if (!thread_info(all[j], THREAD_EXTENDED_INFO, (thread_info_t)&e, &en)) {
                double used = (e.pth_user_time + e.pth_system_time) / 1e9; int k2 = all[j] / 256 % 256;
                double spent = before[k2].t == all[j] ? used - before[k2].used : 0;
                before[k2].t = all[j]; before[k2].used = used;
                if (spent > 0.4 && b < 540) b += snprintf(busy + b, sizeof busy - b, " %.30s=%.0f%%", e.pth_name[0] ? e.pth_name : "?", spent * 10);
            }
            mach_port_deallocate(mach_task_self(), all[j]);
        }
        vm_deallocate(mach_task_self(), (vm_address_t)all, count * sizeof *all);
    }
    probe_log("busy:%s", busy);
    static uint64_t drawn, when;
    uint64_t pictures = game_pictures(), now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    if (pictures != drawn) probe_log("game: %.1f pictures a second", (pictures - drawn) * 1e9 / (now - when));
    drawn = pictures; when = now;
    probe_log("memory: %llu MB in use, graphics %lu MB, by label%s, by the system's count graphics %lld media %lld network %lld own %llu compressed %llu", v.phys_footprint >> 20, (unsigned long)[MTLCreateSystemDefaultDevice() currentAllocatedSize] >> 20, line,
        v.ledger_tag_graphics_footprint >> 20, v.ledger_tag_media_footprint >> 20, v.ledger_tag_network_nonvolatile >> 20, v.internal >> 20, v.compressed >> 20);
}
extern void leaks_start(void), sample_threads(void);
extern bool game_test(void);
extern void game_prepare(void);
extern void controls_start(UIWindow *over);
extern void valve_load_rest(void), shell_leave_debugger(void);
extern bool cef_host_load(void), shell_unlocked(void);
extern bool shell_signed(void), valve_stage(NSString *, NSString *);
extern void valve_bundled(void);

EX void *signed_probe_client(void) {
    if (shell_unlocked()) return NULL;
    if (shell_signed()) {
        extern void *game_probe_client(void);
        return game_probe_client();
    }
    static void *library;
    if (library) return library;
    NSString *path = [NSBundle.mainBundle.bundlePath stringByAppendingPathComponent:@"libMacShim.dylib"];
    void *shim = dlopen(path.fileSystemRepresentation, RTLD_NOW | RTLD_GLOBAL);
    void (*complete)(void) = shim ? dlsym(shim, "shim_complete_hidden_classes") : NULL;
    if (!complete) return NULL;
    complete();
    NSString *client = [NSBundle.mainBundle.privateFrameworksPath stringByAppendingPathComponent:@"gameclient.dylib"];
    library = dlopen(client.fileSystemRepresentation, RTLD_NOW | RTLD_GLOBAL);
    return library;
}
static void not_loaded(NSString *what) {
    given_up = true;
    say([(shell_signed() || shell_unlocked()) ? what : @"The app did not stay unlocked while Steam was loading." stringByAppendingString:@"\nClose the app and open it again."]);
}
extern void cef_host_show(UIView *in, NSString *steam), cef_host_fit(void), cef_host_start(void);
extern bool app_has_memory_right(void);
// Steam's browser takes two blocks of 16 GB of addresses and stops dead without them, and iOS does not give every install that many.
static bool addresses_enough(void) {
    size_t size = 16ull << 30;
    void *a = mmap(NULL, size, PROT_NONE, MAP_PRIVATE | MAP_ANON, -1, 0), *b = mmap(NULL, size, PROT_NONE, MAP_PRIVATE | MAP_ANON, -1, 0);
    if (a != MAP_FAILED) munmap(a, size);
    if (b != MAP_FAILED) munmap(b, size);
    return a != MAP_FAILED && b != MAP_FAILED;
}
static void run(void) {
    loading = mach_thread_self();
    if (!shell_signed() && game_test()) return;
    if (!addresses_enough()) {
        bool right = app_has_memory_right();
        tell("iOS refuses the 2 x 16 GB of addresses that Steam's browser needs; memory right %d", right);
        given_up = true;
        say(right ? @"iOS gives apps on this device too few addresses for Steam."
                  : @"iOS gives this install too few addresses for Steam.\nInstall DroidDeck again with Apple's \u201cIncreased Memory Limit\u201d right, which iloader gives it. That may help.");
        return;
    }
    // SteamOS's own first setup is about plugging in a keyboard and updating the system.
    for (NSString *n in @[@"CompletedOOBEStage1", @"CompletedOOBE"]) registry_default(n, @"1");
    if ([NSFileManager.defaultManager fileExistsAtPath:[documents stringByAppendingPathComponent:@"leaks.txt"]]) leaks_start();
    NSString *shim = [own_folder() stringByAppendingPathComponent:@"libMacShim.dylib"];
    if (!shell_signed()) shell_view(shim.fileSystemRepresentation, NULL, NULL);
    void *lib = dlopen(shim.fileSystemRepresentation, RTLD_NOW | RTLD_GLOBAL);
    if (!lib) { probe_log("FAILED libMacShim %s", dlerror()); return; }
    ((void (*)(void))dlsym(lib, "shim_complete_hidden_classes"))();
    if (shell_signed()) valve_bundled();
    else if (!valve_open(valve_folder, [own_folder() stringByAppendingPathComponent:@"links"])) { not_loaded(@"Steam's files are missing."); return; }
    const char *libs[] = {"crashhandler", "libtier0_s", "libvstdlib_s", "libaudio", "filesystem_stdio", "steamclient", "libvideo", "vgui2_s", "chromehtml", "steamui"};
    for (int i = 0; i < 10; i++) {
        char name[64]; snprintf(name, sizeof name, "%s.dylib", libs[i]);
        lib = valve_load(name);
        if (!lib) { not_loaded(@"A Steam library did not load."); return; }
    }
    tell("Steam's libraries are loaded");
    int (*serve)(int, char **) = valve_program("ipcserver");
    if (serve) {
        NSThread *t = [[NSThread alloc] initWithBlock:^{ char *args[] = {"ipcserver", NULL}; serve(1, args); }];
        t.name = @"ipcserver"; [t start];
    }
    catch_crashes();
    cef_host_start();
    tell("the browser has started");
    game_prepare();
    // Everything that brings code is loaded by now, so what unlocked the app can go. Without a debugger the app is faster, and StikDebug can go to sleep.
    // Development only: with Documents/debugger.txt it stays, to show crashes on the PC.
    if (!cef_host_load()) { not_loaded(@"Steam's web browser did not load."); return; }
    tell("Steam's browser is loaded");
    valve_load_rest();
    if (!shell_signed() && ![NSFileManager.defaultManager fileExistsAtPath:[documents stringByAppendingPathComponent:@"debugger.txt"]]) shell_leave_debugger();
    int (*start)(int, const char **, void *) = dlsym(lib, "SteamDllMainEx");
    NSMutableArray *args = [@[@"steam_osx", @"-noverifyfiles", @"-nobootstrapupdate", @"-skipinitialbootstrap", @"-gamepadui", @"-nocrashdialog"] mutableCopy];
    NSString *extra = [NSString stringWithContentsOfFile:[documents stringByAppendingPathComponent:@"args.txt"] encoding:NSUTF8StringEncoding error:nil];
    for (NSString *s in [extra componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]) if (s.length) [args addObject:s];
    static const char *argv[64];
    int argc = 0;
    for (NSString *s in args) if (argc < 63) argv[argc++] = strdup(s.UTF8String);
    say(@"Starting Steam");
    probe_log("starting steamui %p", start);
    int r = start(argc, argv, NULL);
    probe_log("steamui ended with %d", r);
    say(@"Steam stopped");
}

// iOS does not empty this folder. Steam's shared memory alone is 57 MB for each start, and what an earlier run left is of no use to this one.
static void clear_leftovers(void) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *tmp = NSTemporaryDirectory(), *old = [tmp stringByAppendingPathComponent:[NSString stringWithFormat:@".old-%d-%ld", getpid(), time(NULL)]];
    NSArray *left = [fm contentsOfDirectoryAtPath:tmp error:nil];
    if (!left.count || ![fm createDirectoryAtPath:old withIntermediateDirectories:YES attributes:nil error:nil]) return;
    for (NSString *n in left) rename([tmp stringByAppendingPathComponent:n].fileSystemRepresentation, [old stringByAppendingPathComponent:n].fileSystemRepresentation);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ [fm removeItemAtPath:old error:nil]; probe_log("%zu things of earlier runs removed", left.count); });
}

EX void app_stage(UIWindow *window, NSString *valve) {
    UILabel *label = [[UILabel alloc] initWithFrame:window.bounds];
    label.textAlignment = NSTextAlignmentCenter;
    label.textColor = UIColor.whiteColor;
    label.text = @"Preparing Steam for local signing…";
    [window.rootViewController.view addSubview:label];
    NSString *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES)[0];
    log_fd = open([docs stringByAppendingPathComponent:@"stage.log"].UTF8String, O_WRONLY | O_CREAT | O_TRUNC, 0644);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSString *shim = [own_folder() stringByAppendingPathComponent:@"libMacShim.dylib"];
        void *lib = dlopen(shim.fileSystemRepresentation, RTLD_NOW | RTLD_GLOBAL);
        if (!lib) probe_log("shim: %s", dlerror());
        bool ok = lib && valve_stage(valve, [docs stringByAppendingPathComponent:@"steam-stage"]);
        probe_log("stage %s", ok ? "complete" : "failed");
        dispatch_async(dispatch_get_main_queue(), ^{ label.text = ok ? @"Steam is ready for signing" : @"Could not prepare Steam"; });
    });
}

EX void app_start(UIWindow *window, NSString *valve) {
    documents = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES)[0];
    valve_folder = valve;
    NSString *log = [documents stringByAppendingPathComponent:@"probe.log"];
    rename(log.fileSystemRepresentation, [documents stringByAppendingPathComponent:@"probe-before.log"].fileSystemRepresentation);
    log_fd = open(log.UTF8String, O_WRONLY | O_CREAT | O_TRUNC, 0644);
    notes_fd = open([documents stringByAppendingPathComponent:@"shell.log"].UTF8String, O_WRONLY | O_CREAT | O_APPEND, 0644);
    dup2(log_fd, 1); dup2(log_fd, 2);
    clear_leftovers();
    lay_out();
    UIView *v = window.rootViewController.view;
    title = [[UILabel alloc] initWithFrame:v.bounds];
    title.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    title.textColor = UIColor.whiteColor; title.font = [UIFont boldSystemFontOfSize:20]; title.numberOfLines = 0;
    title.textAlignment = NSTextAlignmentCenter; title.text = @"Loading Steam";
    title_in = v;
    UIApplication.sharedApplication.idleTimerDisabled = YES;
    cef_host_show(v, steam_dir);
    [v addSubview:title];
    watch_start();
    controls_start(window);
    [NSTimer scheduledTimerWithTimeInterval:1 repeats:YES block:^(NSTimer *x) { cef_host_fit(); }];
    [NSTimer scheduledTimerWithTimeInterval:10 repeats:YES block:^(NSTimer *x) { watch_memory(); dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        tell_memory();
        if (!unlink([documents stringByAppendingPathComponent:@"sample.txt"].fileSystemRepresentation)) sample_threads();
    }); }];
    NSThread *t = [[NSThread alloc] initWithBlock:^{ run(); }];
    t.stackSize = 16 << 20;
    [t start];
}
