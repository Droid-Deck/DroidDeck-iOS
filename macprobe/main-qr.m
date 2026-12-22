// MacProbe: runs Valve's arm64 macOS Steam client core inside an iOS app and signs it in with a Steam QR code.
#import <UIKit/UIKit.h>
#import <CoreImage/CoreImage.h>
#include <dlfcn.h>
#include <execinfo.h>
#include <fcntl.h>
#include <signal.h>
#include <sys/time.h>

static int log_fd = -1;
static UITextView *view;
static UIImageView *qr;
static UILabel *title;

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
// IClientUser positions for client 1797451042, checked against the method name each function's code uses (vtcheck.py).
enum { U_LOGON = 1, U_LOGGED_ON = 4, U_HAS_CACHED = 49, U_SET_CACHED = 50, U_SET_LOGIN = 54, U_SET_TOKEN = 56, ENGINE_USER = 8 };

static void say(NSString *s) { dispatch_async(dispatch_get_main_queue(), ^{ title.text = s; }); }
static void show_qr(NSString *url) {
    dispatch_async(dispatch_get_main_queue(), ^{
        qr.hidden = url == nil;
        if (!url) { qr.image = nil; return; }
        CIFilter *f = [CIFilter filterWithName:@"CIQRCodeGenerator"];
        [f setValue:[url dataUsingEncoding:NSUTF8StringEncoding] forKey:@"inputMessage"];
        [f setValue:@"M" forKey:@"inputCorrectionLevel"];
        CIImage *i = [f.outputImage imageByApplyingTransform:CGAffineTransformMakeScale(12, 12)];
        CGImageRef c = [[CIContext context] createCGImage:i fromRect:i.extent];
        qr.image = [UIImage imageWithCGImage:c]; CGImageRelease(c);
    });
}

static NSDictionary *auth_call(NSString *method, NSDictionary *form) {
    NSMutableCharacterSet *ok = [NSMutableCharacterSet new];
    [ok addCharactersInString:@"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"];
    NSMutableArray *parts = [NSMutableArray array];
    for (NSString *k in form)
        [parts addObject:[NSString stringWithFormat:@"%@=%@", k, [[form[k] description] stringByAddingPercentEncodingWithAllowedCharacters:ok]]];
    NSString *u = [NSString stringWithFormat:@"https://api.steampowered.com/IAuthenticationService/%@/v1/", method];
    NSMutableURLRequest *r = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:u]];
    r.HTTPMethod = @"POST"; r.timeoutInterval = 20;
    r.HTTPBody = [[parts componentsJoinedByString:@"&"] dataUsingEncoding:NSUTF8StringEncoding];
    __block NSDictionary *out = nil;
    dispatch_semaphore_t s = dispatch_semaphore_create(0);
    [[NSURLSession.sharedSession dataTaskWithRequest:r completionHandler:^(NSData *d, NSURLResponse *resp, NSError *e) {
        NSHTTPURLResponse *h = (NSHTTPURLResponse *)resp;
        NSString *res = [h valueForHTTPHeaderField:@"x-eresult"];
        if (e) probe_log("%s: %s", method.UTF8String, e.localizedDescription.UTF8String);
        else if (res.intValue != 1) probe_log("%s: HTTP %ld, result %s", method.UTF8String, (long)h.statusCode, res.UTF8String ?: "-");
        id j = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
        if ([j isKindOfClass:NSDictionary.class] && res.intValue == 1) out = j[@"response"];
        dispatch_semaphore_signal(s);
    }] resume];
    dispatch_semaphore_wait(s, DISPATCH_TIME_FOREVER);
    return out;
}

// Shows a QR code until it is approved. The answer holds refresh_token and account_name; neither is logged.
static NSDictionary *qr_sign_in(void) {
    for (;;) {
        NSDictionary *b = auth_call(@"BeginAuthSessionViaQR",
                                    @{@"device_friendly_name": @"Steam for Mac core (iPhone test)", @"platform_type": @1});
        if (!b[@"challenge_url"]) { say(@"Can't reach Steam, trying again"); sleep(5); continue; }
        NSString *client = [b[@"client_id"] description], *request = b[@"request_id"];
        show_qr(b[@"challenge_url"]); say(@"Scan with the Steam app to sign in");
        probe_log("QR code shown");
        BOOL scanned = NO; int misses = 0;
        for (;;) {
            usleep((useconds_t)(MAX([b[@"interval"] doubleValue], 2) * 1e6));
            NSDictionary *p = auth_call(@"PollAuthSessionStatus", @{@"client_id": client, @"request_id": request});
            if (!p) { if (++misses < 3) continue; probe_log("QR code expired, making a new one"); break; }
            misses = 0;
            if ([p[@"refresh_token"] length]) { show_qr(nil); return p; }
            if (p[@"new_client_id"]) client = [p[@"new_client_id"] description];
            if (p[@"new_challenge_url"]) show_qr(p[@"new_challenge_url"]);
            if ([p[@"had_remote_interaction"] boolValue] && !scanned) {
                scanned = YES; probe_log("QR code scanned"); say(@"Scanned. Approve it in the Steam app");
            }
        }
    }
}

static uint64_t token_steam_id(NSString *jwt) {
    NSArray *p = [jwt componentsSeparatedByString:@"."];
    if (p.count < 2) return 0;
    NSString *s = [[p[1] stringByReplacingOccurrencesOfString:@"-" withString:@"+"] stringByReplacingOccurrencesOfString:@"_" withString:@"/"];
    while (s.length % 4) s = [s stringByAppendingString:@"="];
    NSData *d = [[NSData alloc] initWithBase64EncodedString:s options:0];
    NSDictionary *j = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
    return strtoull([j[@"sub"] description].UTF8String ?: "0", NULL, 10);
}

static void signed_in(void *(*create)(const char *, int *), int user, int pipe) {
    sleep(2);
    void *sc = create("SteamClient023", NULL);
    void *fr = sc ? VT(sc, 8, void *(*)(void *, int, int, const char *))(sc, user, pipe, "SteamFriends017") : NULL;
    const char *n = fr ? VT(fr, 0, const char *(*)(void *))(fr) : NULL;
    int friends = fr ? VT(fr, 3, int (*)(void *, int))(fr, 4) : -1;
    probe_log("persona name read: %s, friends: %d", n && *n ? "yes" : "no", friends);
    say([NSString stringWithFormat:@"Signed in as %@\n%d friends", n ? [NSString stringWithUTF8String:n] : @"?", friends]);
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
    probe_log("CreateGlobalUser: pipe %d user %d", pipe, user);
    void *engine = create("CLIENTENGINE_INTERFACE_VERSION005", NULL);
    if (!user || !engine) { probe_log("no global user or engine (%p)", engine); say(@"Steam's core didn't start"); return; }
    void *cu = VT(engine, ENGINE_USER, void *(*)(void *, int, int, const char *))(engine, user, pipe, "CLIENTUSER_INTERFACE_VERSION001");
    Dl_info di = {0};
    if (!cu || !dladdr(VT(cu, U_SET_TOKEN, void *), &di) || !strstr(di.dli_fname, "steamclient")) {
        probe_log("unexpected IClientUser %p", cu); say(@"Steam's core didn't start"); return;
    }
    probe_log("IClientUser = %p", cu);
    bool (*get)(int, Msg *) = dlsym(client, "Steam_BGetCallback");
    void (*done)(int) = dlsym(client, "Steam_FreeLastCallback");

    NSUserDefaults *def = NSUserDefaults.standardUserDefaults;
    bool on = false;
    for (;;) {
        NSString *account = [def stringForKey:@"account"];
        uint64_t sid = strtoull([def stringForKey:@"steamid"].UTF8String ?: "0", NULL, 10);
        if (account && sid && VT(cu, U_HAS_CACHED, bool (*)(void *, const char *))(cu, account.UTF8String)) {
            probe_log("using the login Steam saved");
            VT(cu, U_SET_CACHED, void (*)(void *, const char *, bool))(cu, account.UTF8String, true);
        } else {
            NSDictionary *p = qr_sign_in();
            NSString *token = p[@"refresh_token"]; account = p[@"account_name"]; sid = token_steam_id(token);
            probe_log("QR sign-in approved, passing the login to the Mac core");
            [def setObject:account forKey:@"account"];
            [def setObject:[NSString stringWithFormat:@"%llu", sid] forKey:@"steamid"];
            VT(cu, U_SET_LOGIN, void (*)(void *, const char *, const char *, bool))(cu, account.UTF8String, "", true);
            VT(cu, U_SET_TOKEN, void (*)(void *, const char *, const char *))(cu, token.UTF8String, account.UTF8String);
        }
        say(@"Signing in to Steam");
        probe_log("LogOn = %d", VT(cu, U_LOGON, int (*)(void *, uint64_t))(cu, sid));
        int refused = 0;
        while (!refused) {
            Msg m;
            while (get(pipe, &m)) {
                int r = m.size >= 4 ? *(int *)m.data : 0;
                if (m.id == 101) probe_log("CONNECTED TO STEAM");
                else if (m.id == 102 || m.id == 103) {
                    probe_log("%s, result %d", m.id == 102 ? "sign-in failed" : "disconnected", r);
                    if (m.id == 102 && (r == 5 || r == 15 || r == 18 || r == 50 || r == 63 || r == 65 || r == 85)) refused = r;
                }
                done(pipe);
            }
            bool now = VT(cu, U_LOGGED_ON, bool (*)(void *))(cu);
            if (now != on) {
                on = now; probe_log("signed in = %d", on);
                if (on) signed_in(create, user, pipe);
                else say(@"Disconnected, reconnecting");
            }
            usleep(50000);
        }
        [def removeObjectForKey:@"account"];
    }
}

@interface App : UIResponder <UIApplicationDelegate>
@property(nonatomic) UIWindow *window;
@end
@implementation App
- (BOOL)application:(UIApplication *)a didFinishLaunchingWithOptions:(NSDictionary *)o {
    self.window = [[UIWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];
    CGFloat w = self.window.bounds.size.width, h = self.window.bounds.size.height, side = MIN(w - 80, 320);
    UIViewController *c = [UIViewController new];
    c.view.backgroundColor = UIColor.blackColor;
    title = [[UILabel alloc] initWithFrame:CGRectMake(16, 70, w - 32, 60)];
    title.textColor = UIColor.whiteColor; title.font = [UIFont boldSystemFontOfSize:20];
    title.textAlignment = NSTextAlignmentCenter; title.numberOfLines = 2; title.text = @"Starting Steam's Mac core";
    qr = [[UIImageView alloc] initWithFrame:CGRectMake((w - side) / 2, 145, side, side)];
    qr.backgroundColor = UIColor.whiteColor; qr.contentMode = UIViewContentModeCenter; qr.hidden = YES;
    qr.contentMode = UIViewContentModeScaleAspectFit; qr.layer.magnificationFilter = kCAFilterNearest;
    CGFloat top = 145 + side + 20;
    view = [[UITextView alloc] initWithFrame:CGRectMake(8, top, w - 16, h - top - 40)];
    view.editable = NO; view.backgroundColor = UIColor.blackColor; view.textColor = UIColor.greenColor;
    view.font = [UIFont monospacedSystemFontOfSize:11 weight:UIFontWeightRegular];
    [c.view addSubview:title]; [c.view addSubview:qr]; [c.view addSubview:view];
    self.window.rootViewController = c; [self.window makeKeyAndVisible];
    a.idleTimerDisabled = YES;
    NSString *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES)[0];
    log_fd = open([docs stringByAppendingPathComponent:@"probe.log"].UTF8String, O_WRONLY | O_CREAT | O_TRUNC, 0644);
    NSThread *t = [[NSThread alloc] initWithBlock:^{ run(); }];
    t.stackSize = 16 << 20; [t start];
    return YES;
}
@end
int main(int argc, char **argv) {
    @autoreleasepool { return UIApplicationMain(argc, argv, nil, @"App"); }
}
