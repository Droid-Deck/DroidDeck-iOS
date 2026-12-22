// MacProbe: loads Valve's arm64 macOS Steam client core inside an iOS app and reports how far it gets.
#import <UIKit/UIKit.h>
#include <dlfcn.h>
#include <execinfo.h>
#include <fcntl.h>
#include <signal.h>
#include <sys/time.h>

static int log_fd = -1;
static UITextView *view;
__attribute__((visibility("default"))) void probe_log(const char *fmt, ...) {
    char line[2048]; struct timeval t; gettimeofday(&t, NULL);
    int n = snprintf(line, sizeof line, "%02ld:%02ld.%03d ", (t.tv_sec / 60) % 60, t.tv_sec % 60, (int)(t.tv_usec / 1000));
    va_list a; va_start(a, fmt); n += vsnprintf(line + n, sizeof line - n - 2, fmt, a); va_end(a);
    if (n > (int)sizeof line - 2) n = sizeof line - 2;
    line[n++] = '\n'; line[n] = 0;
    write(log_fd, line, n); write(1, line, n);
    NSString *s = [NSString stringWithUTF8String:line] ?: @"?\n";
    dispatch_async(dispatch_get_main_queue(), ^{
        view.text = [view.text stringByAppendingString:s];
        [view scrollRangeToVisible:NSMakeRange(view.text.length - 1, 1)];
    });
}
static void crashed(int sig, siginfo_t *si, void *ctx) {
    char b[128]; int n = snprintf(b, sizeof b, "CRASH signal %d at %p\n", sig, si->si_addr);
    write(log_fd, b, n);
    void *f[40]; backtrace_symbols_fd(f, backtrace(f, 40), log_fd);
    signal(sig, SIG_DFL); raise(sig);
}
static void catch_crashes(void) {
    struct sigaction s = {.sa_sigaction = crashed, .sa_flags = SA_SIGINFO};
    int sigs[] = {SIGSEGV, SIGBUS, SIGABRT, SIGILL, SIGTRAP, SIGFPE, SIGSYS};
    for (int i = 0; i < 7; i++) sigaction(sigs[i], &s, NULL);
}

typedef struct { int user, id; uint8_t *data; int size; } Msg;
#define VT(obj, i, type) ((type)(*(void ***)(obj))[i])

static void run(void) {
    NSString *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES)[0];
    NSString *fw = NSBundle.mainBundle.privateFrameworksPath;
    chdir(docs.UTF8String); setenv("HOME", docs.UTF8String, 1);
    const char *libs[] = {"libMacShim", "crashhandler", "libtier0_s", "libvstdlib_s", "libaudio", "filesystem_stdio", "steamclient"};
    void *client = NULL;
    for (int i = 0; i < 7; i++) {
        char p[1024]; snprintf(p, sizeof p, "%s/%s.dylib", fw.UTF8String, libs[i]);
        double t = CACurrentMediaTime();
        client = dlopen(p, RTLD_NOW | RTLD_GLOBAL);
        probe_log("%s %s (%.0f ms) %s", client ? "loaded" : "FAILED", libs[i], (CACurrentMediaTime() - t) * 1000, client ? "" : dlerror());
        if (!client) return;
    }
    catch_crashes();
    void *(*create)(const char *, int *) = dlsym(client, "CreateInterface");
    int rc = 0; void *sc = NULL;
    for (int v = 25; v >= 17 && !sc; v--) {
        char name[32]; snprintf(name, sizeof name, "SteamClient%03d", v);
        sc = create(name, &rc);
        if (sc) probe_log("CreateInterface(%s) = %p", name, sc);
    }
    if (!sc) { probe_log("no SteamClient interface"); return; }
    int pipe = 0;
    int (*local)(int *, int) = dlsym(client, "Steam_CreateLocalUser");
    int user = local(&pipe, 4 /* anonymous game server */);
    probe_log("CreateLocalUser: pipe %d user %d", pipe, user);
    if (!user) return;
    void *gs = VT(sc, 6, void *(*)(void *, int, int, const char *))(sc, user, pipe, "SteamGameServer015");
    probe_log("SteamGameServer015 = %p", gs);
    if (!gs) return;
    bool ok = VT(gs, 0, bool (*)(void *, uint32_t, uint16_t, uint16_t, uint32_t, uint32_t, const char *))(gs, 0, 27015, 27016, 1, 480, "1.0.0.0");
    probe_log("InitGameServer = %d", ok);
    VT(gs, 1, void (*)(void *, const char *))(gs, "probe");
    VT(gs, 2, void (*)(void *, const char *))(gs, "probe");
    VT(gs, 6, void (*)(void *))(gs);
    probe_log("LogOnAnonymous sent");
    bool (*get)(int, Msg *) = dlsym(client, "Steam_BGetCallback");
    void (*done)(int) = dlsym(client, "Steam_FreeLastCallback");
    bool on = false;
    for (int i = 0; i < 1200; i++) {
        Msg m;
        while (get(pipe, &m)) {
            const char *what = m.id == 101 ? " CONNECTED TO STEAM" : m.id == 102 ? " connect failure" : m.id == 103 ? " disconnected" : "";
            probe_log("callback %d (%d bytes)%s", m.id, m.size, what);
            done(pipe);
        }
        bool now = VT(gs, 8, bool (*)(void *))(gs);
        if (now != on) {
            on = now;
            probe_log("logged on = %d, SteamID %llu", on, VT(gs, 10, uint64_t (*)(void *))(gs));
        }
        usleep(50000);
    }
    probe_log("done, logged on = %d", on);
}

@interface App : UIResponder <UIApplicationDelegate>
@property(nonatomic) UIWindow *window;
@end
@implementation App
- (BOOL)application:(UIApplication *)a didFinishLaunchingWithOptions:(NSDictionary *)o {
    self.window = [[UIWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];
    UIViewController *c = [UIViewController new];
    view = [[UITextView alloc] initWithFrame:CGRectInset(self.window.bounds, 8, 60)];
    view.editable = NO; view.backgroundColor = UIColor.blackColor; view.textColor = UIColor.greenColor;
    view.font = [UIFont monospacedSystemFontOfSize:11 weight:UIFontWeightRegular];
    c.view.backgroundColor = UIColor.blackColor; [c.view addSubview:view];
    self.window.rootViewController = c; [self.window makeKeyAndVisible];
    a.idleTimerDisabled = YES;
    NSString *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES)[0];
    log_fd = open([docs stringByAppendingPathComponent:@"probe.log"].UTF8String, O_WRONLY | O_CREAT | O_TRUNC, 0644);
    probe_log("Steam for Mac core on %s %s", a ? UIDevice.currentDevice.model.UTF8String : "", UIDevice.currentDevice.systemVersion.UTF8String);
    NSThread *t = [[NSThread alloc] initWithBlock:^{ run(); }];
    t.stackSize = 16 << 20; [t start];
    return YES;
}
@end
int main(int argc, char **argv) {
    @autoreleasepool { return UIApplicationMain(argc, argv, nil, @"App"); }
}
