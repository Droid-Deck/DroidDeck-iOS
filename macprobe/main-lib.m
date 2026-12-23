// MacProbe: Valve's real steamui from the arm64 macOS client, running inside an iOS app.
// Steam's Chromium helper is replaced by HtmlHost.mm (its message stream) and hosthtml.js (its pages, in WKWebView).
#import <UIKit/UIKit.h>
#include <sys/stat.h>
#import <WebKit/WebKit.h>
#import <Metal/Metal.h>
#import "HtmlHost.h"
#import "PageBridge.h"
#include <dlfcn.h>
#include <mach/mach.h>
#include <execinfo.h>
#include <fcntl.h>
#include <signal.h>
#include <sys/time.h>

#define EX __attribute__((visibility("default")))
static int log_fd = -1;
static UILabel *title;
static WKWebView *web;
static NSString *documents, *steam_dir;
NSString *valve_folder;  // Valve's packages as downloaded and unpacked
extern bool valve_open(NSString *folder, NSString *links);
extern void *valve_load(const char *name);
extern int (*valve_program(const char *name))(int, char **);
extern NSString *valve_choose(NSString *folder, NSString *steam, void (^tell)(NSString *));
extern void *shell_view(const char *path, size_t *size, bool *known);
EX NSString *own_folder(void) { return [documents stringByAppendingPathComponent:@"dev"]; }

EX void probe_log(const char *fmt, ...) {
    char line[2048]; struct timeval t; gettimeofday(&t, NULL);
    int n = snprintf(line, sizeof line, "%02ld:%02ld.%03d ", (t.tv_sec / 60) % 60, t.tv_sec % 60, (int)(t.tv_usec / 1000));
    va_list a; va_start(a, fmt); n += vsnprintf(line + n, sizeof line - n - 2, fmt, a); va_end(a);
    if (n > (int)sizeof line - 2) n = sizeof line - 2;
    line[n++] = '\n';
    write(log_fd, line, n);
}
static void crashed(int sig, siginfo_t *si, void *ctx) {
    ucontext_t *u = ctx;
    char b[192]; int n = snprintf(b, sizeof b, "CRASH signal %d at %p, pc %p, lr %p\n", sig, si->si_addr,
                                  (void *)u->uc_mcontext->__ss.__pc, (void *)u->uc_mcontext->__ss.__lr);
    write(log_fd, b, n);
    void *f[60]; backtrace_symbols_fd(f, backtrace(f, 60), log_fd);
    signal(sig, SIG_DFL); raise(sig);
}
static void catch_crashes(void) {
    struct sigaction s = {.sa_sigaction = crashed, .sa_flags = SA_SIGINFO};
    int sigs[] = {SIGSEGV, SIGBUS, SIGABRT, SIGILL, SIGTRAP, SIGFPE, SIGSYS};
    for (int i = 0; i < 7; i++) sigaction(sigs[i], &s, NULL);
}
static void say(NSString *s) { dispatch_async(dispatch_get_main_queue(), ^{ title.text = s; }); }

// What the macOS startup program exports for steamui.
EX int SteamBootstrapper_GetEUniverse(void) { return 1; }
EX const char *SteamBootstrapper_GetInstallDir(void) { return steam_dir.fileSystemRepresentation; }
EX const char *SteamBootstrapper_GetBaseUserDir(void) { return steam_dir.fileSystemRepresentation; }
EX const char *SteamBootstrapper_GetLoggingDir(void) {
    static char *p; if (!p) p = strdup([steam_dir stringByAppendingString:@"/logs"].fileSystemRepresentation); return p;
}
EX bool SteamBootstrapper_GetForwardedCommandLine(void *run, void *ctx) { return false; }
EX void SteamBootstrapper_SetCommandLineToRunOnExit(const char *c) {}

// Messages for the page are kept in order and handed over in batches.
static NSMutableArray *waiting;
static bool page_ready, flushing;
static void flush(void) {
    if (!page_ready || flushing || !waiting.count) return;
    flushing = true;
    NSArray *batch = waiting; waiting = [NSMutableArray new];
    NSData *j = [NSJSONSerialization dataWithJSONObject:batch options:0 error:nil];
    NSString *js = [NSString stringWithFormat:@"__host(%@)", [[NSString alloc] initWithData:j encoding:NSUTF8StringEncoding]];
    [web evaluateJavaScript:js completionHandler:^(id r, NSError *e) {
        if (e) probe_log("page: batch failed: %s", [e.userInfo[@"WKJavaScriptExceptionMessage"] ?: e.localizedDescription UTF8String]);
        flushing = false; flush();
    }];
}
static void from_steam(int cmd, uint32_t browser, NSData *body) {
    NSArray *m = @[@(cmd), @(browser), [body base64EncodedStringWithOptions:0]];
    dispatch_async(dispatch_get_main_queue(), ^{ [waiting addObject:m]; flush(); });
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
    // Steam Play, by Valve's own means: with this setting the client offers and uses compatibility tools as it does on Linux, among them ours.
    NSString *tool = [steam_dir stringByAppendingPathComponent:@"compatibilitytools.d/ios-windows"];
    [fm createDirectoryAtPath:tool withIntermediateDirectories:YES attributes:nil error:nil];
    NSDictionary *own = @{
        [steam_dir stringByAppendingPathComponent:@"steam_dev.cfg"]: @"@sSteamCmdForcePlatformType linux\n",
        [tool stringByAppendingPathComponent:@"compatibilitytool.vdf"]: @"\"compatibilitytools\"\n{\n\t\"compat_tools\"\n\t{\n\t\t\"ios-windows\"\n\t\t{\n"
            "\t\t\t\"install_path\" \".\"\n\t\t\t\"display_name\" \"Windows games on iOS\"\n\t\t\t\"from_oslist\" \"windows\"\n\t\t\t\"to_oslist\" \"linux\"\n\t\t}\n\t}\n}\n",
        [tool stringByAppendingPathComponent:@"toolmanifest.vdf"]: @"\"manifest\"\n{\n\t\"version\" \"2\"\n\t\"commandline\" \"/run %verb%\"\n}\n",
        [tool stringByAppendingPathComponent:@"run"]: @"#!/bin/sh\n"};
    for (NSString *path in own) [own[path] writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil];
    chmod([tool stringByAppendingPathComponent:@"run"].fileSystemRepresentation, 0755);
    chdir(steam_dir.fileSystemRepresentation);
    setenv("HOME",home.fileSystemRepresentation, 1);
    setenv("STEAM_BASE_FOLDER", steam_dir.fileSystemRepresentation, 1);
}

// An earlier build of this app signed in and Steam kept the login, but steamui signs in by itself only for an account on its list.
static void list_saved_login(void) {
    NSUserDefaults *def = NSUserDefaults.standardUserDefaults;
    NSString *account = [def stringForKey:@"page_account"], *sid = [def stringForKey:@"page_steamid"];
    NSString *users = [steam_dir stringByAppendingPathComponent:@"config/loginusers.vdf"], *reg = [steam_dir stringByAppendingPathComponent:@"registry.vdf"];
    NSString *now = [NSString stringWithContentsOfFile:users encoding:NSUTF8StringEncoding error:nil];
    if (!account.length || !sid.length || [now containsString:@"AccountName"]) return;
    [[NSString stringWithFormat:@"\"users\"\n{\n\t\"%@\"\n\t{\n\t\t\"AccountName\"\t\t\"%@\"\n\t\t\"PersonaName\"\t\t\"%@\"\n\t\t\"RememberPassword\"\t\t\"1\"\n"
      "\t\t\"WantsOfflineMode\"\t\t\"0\"\n\t\t\"SkipOfflineModeWarning\"\t\t\"0\"\n\t\t\"AllowAutoLogin\"\t\t\"1\"\n\t\t\"MostRecent\"\t\t\"1\"\n"
      "\t\t\"Timestamp\"\t\t\"%ld\"\n\t}\n}\n", sid, account, account, time(NULL)] writeToFile:users atomically:YES encoding:NSUTF8StringEncoding error:nil];
    NSString *r = [NSString stringWithContentsOfFile:reg encoding:NSUTF8StringEncoding error:nil];
    if (!r.length) r = @"\"Registry\"\n{\n\t\"HKCU\"\n\t{\n\t\t\"Software\"\n\t\t{\n\t\t\t\"Valve\"\n\t\t\t{\n\t\t\t\t\"Steam\"\n\t\t\t\t{\n\t\t\t\t}\n\t\t\t}\n\t\t}\n\t}\n}\n";
    NSString *add = [NSString stringWithFormat:@"\t\"Steam\"\n\t\t\t\t{\n\t\t\t\t\t\"AutoLoginUser\"\t\t\"%@\"\n\t\t\t\t\t\"RememberPassword\"\t\t\"1\"\n", account];
    if (![r containsString:@"AutoLoginUser"])
        [[r stringByReplacingOccurrencesOfString:@"\t\"Steam\"\n\t\t\t\t{\n" withString:add] writeToFile:reg atomically:YES encoding:NSUTF8StringEncoding error:nil];
    probe_log("listed the saved login for automatic sign-in");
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
    probe_log("memory: %llu MB in use, graphics %lu MB, by label%s", v.phys_footprint >> 20, (unsigned long)[MTLCreateSystemDefaultDevice() currentAllocatedSize] >> 20, line);
}
extern void leaks_start(void), sample_threads(void);
extern bool game_test(void);
extern void cef_host_show(UIView *in, NSString *steam), cef_host_fit(void), cef_host_start(void);
static bool chromium;  // Documents/cef.txt: Valve's own Chromium draws the pages instead of WebKit
static void run(void) {
    if (game_test()) return;
    list_saved_login();
    if ([NSFileManager.defaultManager fileExistsAtPath:[documents stringByAppendingPathComponent:@"leaks.txt"]]) leaks_start();
    valve_folder = valve_choose([documents stringByAppendingPathComponent:@"valve"], steam_dir, ^(NSString *s) { say(s); });
    if (!valve_folder) return;
    NSString *shim = [own_folder() stringByAppendingPathComponent:@"libMacShim.dylib"];
    shell_view(shim.fileSystemRepresentation, NULL, NULL);
    void *lib = dlopen(shim.fileSystemRepresentation, RTLD_NOW | RTLD_GLOBAL), *chrome = NULL;
    if (!lib) { probe_log("FAILED libMacShim %s", dlerror()); return; }
    ((void (*)(void))dlsym(lib, "shim_complete_hidden_classes"))();
    if (!valve_open(valve_folder, [own_folder() stringByAppendingPathComponent:@"links"])) { say(@"Steam's files are missing"); return; }
    const char *libs[] = {"crashhandler", "libtier0_s", "libvstdlib_s", "libaudio", "filesystem_stdio", "steamclient", "libvideo", "vgui2_s", "chromehtml", "steamui"};
    for (int i = 0; i < 10; i++) {
        char name[64]; snprintf(name, sizeof name, "%s.dylib", libs[i]);
        lib = valve_load(name);
        if (!lib) { say(@"A Steam library didn't load"); return; }
        if (!strcmp(libs[i], "chromehtml")) chrome = lib;
    }
    probe_log("all of Steam's libraries loaded");
    int (*serve)(int, char **) = valve_program("ipcserver");
    if (serve) {
        NSThread *t = [[NSThread alloc] initWithBlock:^{ char *args[] = {"ipcserver", NULL}; serve(1, args); }];
        t.name = @"ipcserver"; [t start];
    }
    catch_crashes();
    if (chromium) cef_host_start();
    else if (!html_host_start(chrome, ^(int cmd, uint32_t browser, NSData *body) { from_steam(cmd, browser, body); })) { probe_log("no web host"); return; }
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

@interface App : UIResponder <UIApplicationDelegate>
@property(nonatomic) UIWindow *window;
@property(nonatomic) PageBridge *bridge;
@end
@implementation App
- (BOOL)application:(UIApplication *)a didFinishLaunchingWithOptions:(NSDictionary *)o {
    documents = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES)[0];
    NSString *log = [documents stringByAppendingPathComponent:@"probe.log"];
    rename(log.fileSystemRepresentation, [documents stringByAppendingPathComponent:@"probe-before.log"].fileSystemRepresentation);
    log_fd = open(log.UTF8String, O_WRONLY | O_CREAT | O_TRUNC, 0644);
    dup2(log_fd, 1); dup2(log_fd, 2);
    lay_out();
    waiting = [NSMutableArray new];
    self.window = [[UIWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];
    UIViewController *c = [UIViewController new];
    UIView *v = c.view;
    v.backgroundColor = [UIColor colorWithRed:0.055 green:0.078 blue:0.106 alpha:1];
    title = [UILabel new];
    title.textColor = UIColor.whiteColor; title.font = [UIFont boldSystemFontOfSize:20];
    title.textAlignment = NSTextAlignmentCenter; title.text = @"Loading Steam";

    self.bridge = [PageBridge new]; self.bridge.steam = steam_dir; self.bridge.ready = ^{ page_ready = true; flush(); };
    WKWebViewConfiguration *cfg = [WKWebViewConfiguration new];
    cfg.allowsInlineMediaPlayback = YES; cfg.mediaTypesRequiringUserActionForPlayback = WKAudiovisualMediaTypeNone;
    [self.bridge attach:cfg];
    // A script pushed over USB replaces the bundled one, for quick changes.
    NSString *src = [NSString stringWithContentsOfFile:[documents stringByAppendingPathComponent:@"hosthtml.js"] encoding:NSUTF8StringEncoding error:nil]
        ?: [NSString stringWithContentsOfFile:[own_folder() stringByAppendingPathComponent:@"hosthtml.js"] encoding:NSUTF8StringEncoding error:nil];
    [cfg.userContentController addUserScript:[[WKUserScript alloc] initWithSource:src injectionTime:WKUserScriptInjectionTimeAtDocumentStart forMainFrameOnly:NO]];
    web = [[WKWebView alloc] initWithFrame:v.bounds configuration:cfg];
    web.navigationDelegate = self.bridge; web.opaque = NO; web.backgroundColor = UIColor.clearColor; web.scrollView.scrollEnabled = NO;
    web.scrollView.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    if ([web respondsToSelector:NSSelectorFromString(@"setInspectable:")]) [web setValue:@YES forKey:@"inspectable"];
    for (UIView *x in @[title, web]) { x.frame = v.bounds; x.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight; }
    [v addSubview:title];
    self.window.rootViewController = c; [self.window makeKeyAndVisible];
    a.idleTimerDisabled = YES;
    NSThread *t = [[NSThread alloc] initWithBlock:^{ run(); }];
    t.stackSize = 16 << 20;
    chromium = [NSFileManager.defaultManager fileExistsAtPath:[documents stringByAppendingPathComponent:@"cef.txt"]];
    if (chromium) {
        web = nil;
        cef_host_show(v, steam_dir);
        [NSTimer scheduledTimerWithTimeInterval:1 repeats:YES block:^(NSTimer *x) { cef_host_fit(); }];
        [NSTimer scheduledTimerWithTimeInterval:10 repeats:YES block:^(NSTimer *x) { dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
            tell_memory();
            if (!unlink([documents stringByAppendingPathComponent:@"sample.txt"].fileSystemRepresentation)) sample_threads();
        }); }];
        [t start];
        return YES;
    }
    [v addSubview:web];
    [web loadRequest:[NSURLRequest requestWithURL:[NSURL URLWithString:@"https://steamloopback.host/__outer.html"]]];
    [NSTimer scheduledTimerWithTimeInterval:15 repeats:YES block:^(NSTimer *t) {
        [web evaluateJavaScript:@"__status()" completionHandler:^(id r, NSError *e) { probe_log("status %s", [r description].UTF8String); }];
    }];
    // Development only: Documents/do.js runs once in the page, and its result goes to the log.
    [NSTimer scheduledTimerWithTimeInterval:0.5 repeats:YES block:^(NSTimer *t) {
        NSString *path = [NSHomeDirectory() stringByAppendingPathComponent:@"Documents/do.js"];
        NSString *js = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
        if (!js.length) return;
        unlink(path.fileSystemRepresentation);
        [web evaluateJavaScript:js completionHandler:^(id r, NSError *e) { probe_log("do: %s", [(e ?: r) description].UTF8String); }];
    }];
    [t start];
    return YES;
}
@end
__attribute__((visibility("default"))) int app_main(int argc, char **argv) {  // called by shell.m
    @autoreleasepool { return UIApplicationMain(argc, argv, nil, @"App"); }
}
