// MacProbe: Valve's arm64 macOS Steam client core inside an iOS app, signed in through Valve's own sign-in page.
// The page (steamui) runs in WKWebView; bridge.js stands in for the SteamClient object of Valve's Chromium process.
#import <UIKit/UIKit.h>
#import <WebKit/WebKit.h>
#include <dlfcn.h>
#include <execinfo.h>
#include <fcntl.h>
#include <signal.h>
#include <sys/time.h>

static int log_fd = -1;
static UITextView *view;
static UILabel *title;
static WKWebView *web;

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
static void say(NSString *s) { dispatch_async(dispatch_get_main_queue(), ^{ title.text = s; }); }
static void show_page(BOOL on) { dispatch_async(dispatch_get_main_queue(), ^{ web.hidden = !on; }); }

typedef struct { int user, id; uint8_t *data; int size; } Msg;
#define VT(obj, i, type) ((type)(*(void ***)(obj))[i])
// IClientUser positions for client 1797451042, checked against the method name each function's code uses (vtcheck.py).
enum { U_LOGON = 1, U_LOGGED_ON = 4, U_HAS_CACHED = 49, U_SET_CACHED = 50, U_SET_LOGIN = 54, U_SET_TOKEN = 56, ENGINE_USER = 8 };

// A sign-in handed over by the page, picked up by the Steam thread.
typedef void (^Reply)(id, NSString *);
@interface SignIn : NSObject
@property NSString *token, *account;
@property(copy) Reply reply;
@end
@implementation SignIn
@end
static SignIn *pending;
static NSLock *pending_lock;

static uint64_t token_steam_id(NSString *jwt) {
    NSArray *p = [jwt componentsSeparatedByString:@"."];
    if (p.count < 2) return 0;
    NSString *s = [[p[1] stringByReplacingOccurrencesOfString:@"-" withString:@"+"] stringByReplacingOccurrencesOfString:@"_" withString:@"/"];
    while (s.length % 4) s = [s stringByAppendingString:@"="];
    NSData *d = [[NSData alloc] initWithBase64EncodedString:s options:0];
    NSDictionary *j = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
    return strtoull([j[@"sub"] description].UTF8String ?: "0", NULL, 10);
}

// One Authentication call of the page, passed to Steam's web API as the page wrote it.
static void auth(NSDictionary *a, Reply reply) {
    NSString *method = a[@"method"], *body = a[@"body"];
    if (![method isKindOfClass:NSString.class] || ![body isKindOfClass:NSString.class] ||
        [method rangeOfString:@"^[A-Za-z]+$" options:NSRegularExpressionSearch].location == NSNotFound) { reply(nil, @"bad call"); return; }
    NSMutableCharacterSet *ok = [NSMutableCharacterSet new];
    [ok addCharactersInString:@"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"];
    NSString *form = [@"input_protobuf_encoded=" stringByAppendingString:[body stringByAddingPercentEncodingWithAllowedCharacters:ok]];
    NSString *u = [NSString stringWithFormat:@"https://api.steampowered.com/IAuthenticationService/%@/v%d/", method, [a[@"version"] intValue]];
    BOOL get = [method isEqual:@"GetPasswordRSAPublicKey"];
    NSMutableURLRequest *r = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:get ? [NSString stringWithFormat:@"%@?%@", u, form] : u]];
    if (!get) { r.HTTPMethod = @"POST"; r.HTTPBody = [form dataUsingEncoding:NSUTF8StringEncoding]; }
    [[NSURLSession.sharedSession dataTaskWithRequest:r completionHandler:^(NSData *d, NSURLResponse *resp, NSError *e) {
        int res = [[(NSHTTPURLResponse *)resp valueForHTTPHeaderField:@"x-eresult"] intValue] ?: 2;
        static int polls;
        if (![method isEqual:@"PollAuthSessionStatus"] || res != 1 || ++polls == 1) probe_log("page: %s = %d", method.UTF8String, res);
        dispatch_async(dispatch_get_main_queue(), ^{
            reply(@{@"eresult": @(res), @"body": [d base64EncodedStringWithOptions:0] ?: @""}, nil);
        });
    }] resume];
}

@interface Bridge : NSObject <WKScriptMessageHandlerWithReply, WKURLSchemeHandler, WKNavigationDelegate>
@end
@implementation Bridge
- (void)userContentController:(WKUserContentController *)c didReceiveScriptMessage:(WKScriptMessage *)m replyHandler:(Reply)reply {
    NSDictionary *b = m.body, *args = [b isKindOfClass:NSDictionary.class] ? b[@"args"] : nil;
    if (!m.frameInfo.mainFrame || ![m.frameInfo.securityOrigin.protocol isEqual:@"steamui"] || ![args isKindOfClass:NSDictionary.class]) {
        reply(nil, @"refused"); return;
    }
    if ([b[@"name"] isEqual:@"auth"]) auth(args, reply);
    else if ([b[@"name"] isEqual:@"login"]) {
        SignIn *s = [SignIn new]; s.token = args[@"token"]; s.account = args[@"account"]; s.reply = reply;
        [pending_lock lock]; pending = s; [pending_lock unlock];
    } else if ([b[@"name"] isEqual:@"log"]) { probe_log("page: %s", [args[@"text"] description].UTF8String); reply(@{}, nil); }
    else reply(nil, @"unknown call");
}
- (void)webView:(WKWebView *)w startURLSchemeTask:(id<WKURLSchemeTask>)task {
    NSString *root = [NSBundle.mainBundle.bundlePath stringByAppendingPathComponent:@"steamui"].stringByStandardizingPath;
    NSString *file = [root stringByAppendingPathComponent:task.request.URL.path].stringByStandardizingPath;
    NSData *d = [file hasPrefix:[root stringByAppendingString:@"/"]] ? [NSData dataWithContentsOfFile:file] : nil;
    if (!d && ![file hasSuffix:@".uifont"]) probe_log("page file not found: %s", task.request.URL.path.UTF8String);
    NSDictionary *kinds = @{@"js": @"text/javascript", @"css": @"text/css", @"html": @"text/html; charset=utf-8", @"svg": @"image/svg+xml",
                            @"png": @"image/png", @"jpg": @"image/jpeg", @"gif": @"image/gif", @"webp": @"image/webp", @"json": @"application/json"};
    NSString *kind = kinds[file.pathExtension.lowercaseString] ?: @"application/octet-stream";
    NSHTTPURLResponse *r = [[NSHTTPURLResponse alloc] initWithURL:task.request.URL statusCode:d ? 200 : 404 HTTPVersion:@"HTTP/1.1"
                                                    headerFields:@{@"Content-Type": kind, @"Content-Length": @(d.length).stringValue,
                                                                   @"Access-Control-Allow-Origin": @"*"}];
    [task didReceiveResponse:r]; [task didReceiveData:d ?: [NSData data]]; [task didFinish];
}
- (void)webView:(WKWebView *)w stopURLSchemeTask:(id<WKURLSchemeTask>)task {}
- (void)webView:(WKWebView *)w decidePolicyForNavigationAction:(WKNavigationAction *)n decisionHandler:(void (^)(WKNavigationActionPolicy))decide {
    NSString *s = n.request.URL.scheme;
    decide([s isEqual:@"steamui"] || [s isEqual:@"about"] ? WKNavigationActionPolicyAllow : WKNavigationActionPolicyCancel);
}
- (void)webView:(WKWebView *)w didFailProvisionalNavigation:(WKNavigation *)n withError:(NSError *)e { probe_log("page failed: %s", e.localizedDescription.UTF8String); }
- (void)webViewWebContentProcessDidTerminate:(WKWebView *)w { probe_log("page process ended, reloading"); [w reload]; }
@end

static void signed_in(void *(*create)(const char *, int *), int user, int pipe) {
    sleep(2);
    void *sc = create("SteamClient023", NULL);
    void *fr = sc ? VT(sc, 8, void *(*)(void *, int, int, const char *))(sc, user, pipe, "SteamFriends017") : NULL;
    const char *n = fr ? VT(fr, 0, const char *(*)(void *))(fr) : NULL;
    int friends = fr ? VT(fr, 3, int (*)(void *, int))(fr, 4) : -1;
    probe_log("persona name read: %s, friends: %d", n && *n ? "yes" : "no", friends);
    say([NSString stringWithFormat:@"Signed in as %@\n%d friends", n ? [NSString stringWithUTF8String:n] : @"?", friends]);
    show_page(NO);
}

static void run(void) {
    NSString *fw = NSBundle.mainBundle.privateFrameworksPath;
    // Steam keeps its saved login here, so not in Documents, which file sharing exposes.
    NSString *home = [NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES)[0]
                      stringByAppendingPathComponent:@"home"];
    NSString *steam = [home stringByAppendingPathComponent:@"Steam"];
    NSFileManager *fm = NSFileManager.defaultManager;
    for (NSString *d in @[@"config", @"logs"])
        [fm createDirectoryAtPath:[steam stringByAppendingPathComponent:d] withIntermediateDirectories:YES attributes:nil error:nil];
    NSDictionary *seed = @{@"config/config.vdf": @"\"InstallConfigStore\"\n{\n}\n",
                           @"config/local.vdf": @"\"MachineUserConfigStore\"\n{\n}\n"};
    for (NSString *k in seed) {
        NSString *p = [steam stringByAppendingPathComponent:k];
        if (![fm fileExistsAtPath:p]) [seed[k] writeToFile:p atomically:YES encoding:NSUTF8StringEncoding error:nil];
    }
    chdir(steam.UTF8String); setenv("HOME", home.UTF8String, 1); setenv("STEAM_BASE_FOLDER", steam.UTF8String, 1);
    const char *libs[] = {"libMacShim", "crashhandler", "libtier0_s", "libvstdlib_s", "libaudio", "filesystem_stdio", "steamclient"};
    void *client = NULL;
    for (int i = 0; i < 7; i++) {
        char p[1024]; snprintf(p, sizeof p, "%s/%s.dylib", fw.UTF8String, libs[i]);
        client = dlopen(p, RTLD_NOW | RTLD_GLOBAL);
        if (!client) { probe_log("FAILED %s %s", libs[i], dlerror()); return; }
    }
    probe_log("Mac client core loaded");
    catch_crashes();
    void *(*create)(const char *, int *) = dlsym(client, "CreateInterface");
    int pipe = 0;
    int user = ((int (*)(int *))dlsym(client, "Steam_CreateGlobalUser"))(&pipe);
    void *engine = create("CLIENTENGINE_INTERFACE_VERSION005", NULL);
    if (!user || !engine) { probe_log("no global user or engine (%p)", engine); say(@"Steam's core didn't start"); return; }
    void *cu = VT(engine, ENGINE_USER, void *(*)(void *, int, int, const char *))(engine, user, pipe, "CLIENTUSER_INTERFACE_VERSION001");
    Dl_info di = {0};
    if (!cu || !dladdr(VT(cu, U_SET_TOKEN, void *), &di) || !strstr(di.dli_fname, "steamclient")) {
        probe_log("unexpected IClientUser %p", cu); say(@"Steam's core didn't start"); return;
    }
    probe_log("Mac client core ready");
    bool (*get)(int, Msg *) = dlsym(client, "Steam_BGetCallback");
    void (*done)(int) = dlsym(client, "Steam_FreeLastCallback");

    NSUserDefaults *def = NSUserDefaults.standardUserDefaults;
    NSString *account = [def stringForKey:@"page_account"];
    uint64_t sid = strtoull([def stringForKey:@"page_steamid"].UTF8String ?: "0", NULL, 10);
    __block SignIn *now_in = nil;
    double since = 0;
    bool on = false;
    if (account && sid && VT(cu, U_HAS_CACHED, bool (*)(void *, const char *))(cu, account.UTF8String)) {
        probe_log("using the login Steam saved");
        say(@"Signing in to Steam");
        VT(cu, U_SET_CACHED, void (*)(void *, const char *, bool))(cu, account.UTF8String, true);
        VT(cu, U_LOGON, int (*)(void *, uint64_t))(cu, sid);
    } else show_page(YES);
    for (;; usleep(50000)) {
        [pending_lock lock]; SignIn *s = pending; pending = nil; [pending_lock unlock];
        void (^finish)(int) = ^(int result) {
            SignIn *w = now_in;
            if (w) dispatch_async(dispatch_get_main_queue(), ^{ w.reply(@{@"result": @(result), @"message": @""}, nil); });
        };
        if (s.token.length && s.account.length) {
            probe_log("page: SetLoginToken, passing the login to the Mac core");
            now_in = s; since = CACurrentMediaTime(); sid = token_steam_id(s.token);
            VT(cu, U_SET_LOGIN, void (*)(void *, const char *, const char *, bool))(cu, s.account.UTF8String, "", true);
            VT(cu, U_SET_TOKEN, void (*)(void *, const char *, const char *))(cu, s.token.UTF8String, s.account.UTF8String);
            s.token = nil;
            probe_log("LogOn = %d", VT(cu, U_LOGON, int (*)(void *, uint64_t))(cu, sid));
        }
        Msg m;
        while (get(pipe, &m)) {
            int r = m.size >= 4 ? *(int *)m.data : 0;
            if (m.id == 101) probe_log("CONNECTED TO STEAM");
            else if (m.id == 102 || m.id == 103) {
                probe_log("%s, result %d", m.id == 102 ? "sign-in failed" : "disconnected", r);
                if (m.id == 102 && (r == 5 || r == 15 || r == 18 || r == 50 || r == 63 || r == 65 || r == 85)) {
                    finish(r); now_in = nil; show_page(YES);
                }
            }
            done(pipe);
        }
        bool now = VT(cu, U_LOGGED_ON, bool (*)(void *))(cu);
        if (now != on) {
            on = now; probe_log("signed in = %d", on);
            if (on) {
                if (now_in) {
                    [def setObject:now_in.account forKey:@"page_account"];
                    [def setObject:[NSString stringWithFormat:@"%llu", sid] forKey:@"page_steamid"];
                }
                finish(1); now_in = nil;
                signed_in(create, user, pipe);
            } else say(@"Disconnected, reconnecting");
        }
        if (now_in && CACurrentMediaTime() - since > 45) { probe_log("no answer in 45 s"); finish(16); now_in = nil; }
    }
}

@interface App : UIResponder <UIApplicationDelegate>
@property(nonatomic) UIWindow *window;
@property(nonatomic) Bridge *bridge;
@end
@implementation App
- (BOOL)application:(UIApplication *)a didFinishLaunchingWithOptions:(NSDictionary *)o {
    self.window = [[UIWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];
    UIViewController *c = [UIViewController new];
    UIView *v = c.view;
    v.backgroundColor = [UIColor colorWithRed:0.09 green:0.10 blue:0.11 alpha:1];
    title = [UILabel new];
    title.textColor = UIColor.whiteColor; title.font = [UIFont boldSystemFontOfSize:20];
    title.textAlignment = NSTextAlignmentCenter; title.numberOfLines = 2; title.text = @"Starting Steam's Mac core";
    view = [UITextView new];
    view.editable = NO; view.backgroundColor = UIColor.blackColor; view.textColor = UIColor.greenColor;
    view.font = [UIFont monospacedSystemFontOfSize:11 weight:UIFontWeightRegular];

    self.bridge = [Bridge new];
    WKWebViewConfiguration *cfg = [WKWebViewConfiguration new];
    [cfg setURLSchemeHandler:self.bridge forURLScheme:@"steamui"];
    [cfg.userContentController addScriptMessageHandlerWithReply:self.bridge contentWorld:WKContentWorld.pageWorld name:@"steam"];
    for (NSString *f in @[@"carrier", @"bridge"]) {
        NSString *src = [NSString stringWithContentsOfFile:[NSBundle.mainBundle pathForResource:f ofType:@"js"] encoding:NSUTF8StringEncoding error:nil];
        [cfg.userContentController addUserScript:[[WKUserScript alloc] initWithSource:src ?: @"" injectionTime:WKUserScriptInjectionTimeAtDocumentStart
                                                                   forMainFrameOnly:YES]];
    }
    web = [[WKWebView alloc] initWithFrame:CGRectZero configuration:cfg];
    web.navigationDelegate = self.bridge; web.hidden = YES; web.opaque = NO;
    web.backgroundColor = v.backgroundColor; web.scrollView.scrollEnabled = NO;

    UILayoutGuide *g = v.safeAreaLayoutGuide;
    for (UIView *x in @[title, view, web]) { x.translatesAutoresizingMaskIntoConstraints = NO; [v addSubview:x]; }
    [NSLayoutConstraint activateConstraints:@[
        [title.topAnchor constraintEqualToAnchor:g.topAnchor constant:8], [title.leadingAnchor constraintEqualToAnchor:g.leadingAnchor],
        [title.trailingAnchor constraintEqualToAnchor:g.trailingAnchor],
        [view.topAnchor constraintEqualToAnchor:title.bottomAnchor constant:8], [view.leadingAnchor constraintEqualToAnchor:g.leadingAnchor],
        [view.trailingAnchor constraintEqualToAnchor:g.trailingAnchor], [view.bottomAnchor constraintEqualToAnchor:g.bottomAnchor],
        [web.topAnchor constraintEqualToAnchor:g.topAnchor], [web.leadingAnchor constraintEqualToAnchor:g.leadingAnchor],
        [web.trailingAnchor constraintEqualToAnchor:g.trailingAnchor], [web.bottomAnchor constraintEqualToAnchor:g.bottomAnchor],
    ]];
    self.window.rootViewController = c; [self.window makeKeyAndVisible];
    a.idleTimerDisabled = YES;
    NSString *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES)[0];
    log_fd = open([docs stringByAppendingPathComponent:@"probe.log"].UTF8String, O_WRONLY | O_CREAT | O_TRUNC, 0644);
    pending_lock = [NSLock new];
    [web loadRequest:[NSURLRequest requestWithURL:[NSURL URLWithString:@"steamui://app/index.html"]]];
    NSThread *t = [[NSThread alloc] initWithBlock:^{ run(); }];
    t.stackSize = 16 << 20; [t start];
    return YES;
}
@end
int main(int argc, char **argv) {
    @autoreleasepool { return UIApplicationMain(argc, argv, nil, @"App"); }
}
