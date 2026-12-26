#import <UIKit/UIKit.h>
#import <WebKit/WebKit.h>
#include <netinet/in.h>
#include <unistd.h>
#include <fcntl.h>
#include <dlfcn.h>
#include <zlib.h>

extern void probe_log(const char *, ...);
extern bool shell_unlocked(void);
extern NSString *valve_for_windows(void);
extern NSString *web_steam(NSString *);
extern void web_disconnect(void);
extern void controls_game(void (*show)(int), int state);
static NSString *resource(NSString *file);

static void put(NSMutableData *out, uint32_t n, int bytes) { [out appendBytes:&n length:bytes]; }

// Wine's web launcher mounts a ZIP. Keep the installed game in place and store the entries without compression.
static NSData *archive(NSString *program, unsigned app) {
    NSString *folder = program.stringByDeletingLastPathComponent;
    NSMutableData *out = [NSMutableData data], *dir = [NSMutableData data];
    int count = 0;
    NSDirectoryEnumerator *walk = [NSFileManager.defaultManager enumeratorAtPath:folder];
    NSMutableDictionary *entries = [NSMutableDictionary new];
    for (NSString *name in walk) {
        if ([name isEqual:@"unix"] || [name isEqual:@".config"]) { [walk skipDescendants]; continue; }
        if ([walk.fileAttributes.fileType isEqual:NSFileTypeRegular])
            entries[name] = [folder stringByAppendingPathComponent:name];
    }
    NSString *legacy = valve_for_windows();
    if (app == 3480 || app == 8400) {
        entries[@"Steam.dll"] = [legacy stringByAppendingPathComponent:@"Steam.dll"];
        entries[@"steamclient.dll"] = [legacy.stringByDeletingLastPathComponent stringByAppendingPathComponent:@"steamclient.dll"];
    }
    entries[@"lsteamclient.dll"] = resource(@"bridge.bin");
    entries[@"steam.exe"] = resource(@"launcher.bin");
    entries[@"ddlaunch.ini"] = [[NSString stringWithFormat:@"%u %@ ", app, program.lastPathComponent] dataUsingEncoding:NSUTF8StringEncoding];
    for (NSString *name in entries) @autoreleasepool {
        NSData *file = [entries[name] isKindOfClass:NSData.class] ? entries[name] :
            [NSData dataWithContentsOfFile:entries[name] options:NSDataReadingMappedIfSafe error:nil];
        if (out.length + file.length > 128 * 1024 * 1024 || count >= 4096) return nil;
        NSData *path = [name dataUsingEncoding:NSUTF8StringEncoding];
        if (!file || path.length > 65535) return nil;
        uint32_t offset = (uint32_t)out.length;
        put(dir, 0x02014b50, 4); put(dir, 20, 2);
        put(out, 0x04034b50, 4);
        NSMutableData *fields = [NSMutableData data];
        put(fields, 20, 2); put(fields, 0x800, 2); put(fields, 0, 2);
        put(fields, 0x50210000, 4);
        put(fields, (uint32_t)crc32(0, file.bytes, (uInt)file.length), 4);
        put(fields, (uint32_t)file.length, 4); put(fields, (uint32_t)file.length, 4);
        put(fields, (uint32_t)path.length, 2); put(fields, 0, 2);
        [out appendData:fields]; [out appendData:path]; [out appendData:file];
        [dir appendData:fields]; put(dir, 0, 4); put(dir, 0, 2); put(dir, 0, 4);
        put(dir, offset, 4); [dir appendData:path];
        count++;
    }
    uint32_t offset = (uint32_t)out.length;
    [out appendData:dir];
    put(out, 0x06054b50, 4); put(out, 0, 4);
    put(out, count, 2); put(out, count, 2);
    put(out, (uint32_t)dir.length, 4); put(out, offset, 4); put(out, 0, 2);
    probe_log("WebGame: %d files, %lu bytes", count, out.length);
    return count ? out : nil;
}

static NSString *resource(NSString *file) {
    return [[NSBundle.mainBundle.bundlePath stringByAppendingPathComponent:@"WebGame"] stringByAppendingPathComponent:file];
}

static void send_all(int fd, NSData *data) {
    const uint8_t *p = data.bytes;
    size_t left = data.length;
    while (left) {
        ssize_t n = send(fd, p, left, 0);
        if (n <= 0) return;
        left -= n; p += n;
    }
}

static void respond(int fd, NSString *prefix, NSData *game) {
    char buf[8192] = {0}, url[4096] = {0};
    size_t used = 0;
    while (!strstr(buf, "\r\n\r\n")) {
        ssize_t n = recv(fd, buf+used, sizeof(buf)-used-1, 0);
        if (n <= 0) return;
        used += n;
    }
    if (sscanf(buf, "GET %4095s", url) != 1) return;
    NSString *path = [@(url) componentsSeparatedByString:@"?"].firstObject;
    if (![path hasPrefix:prefix]) return;
    NSString *file = [path substringFromIndex:prefix.length];
    NSDictionary *types = @{@"boxedwine.html":@"text/html; charset=utf-8", @"boxedwine.css":@"text/css",
        @"boxedwine-shell.js":@"application/javascript", @"boxedwine.js":@"application/javascript", @"fsfs.js":@"application/javascript",
        @"boxedwine.wasm":@"application/wasm", @"wine.zip":@"application/zip", @"peggle.zip":@"application/zip"};
    NSData *data = [file isEqual:@"peggle.zip"] ? game : types[file] ? [NSData dataWithContentsOfFile:resource(file) options:NSDataReadingMappedIfSafe error:nil] : nil;
    if ([file hasPrefix:@"steam/"]) {
        NSString *call = [file substringFromIndex:6];
        NSString *result = web_steam(call);
        probe_log("WebGame Steam: %.60s %s", call.UTF8String, result ? "returned" : "unavailable");
        data = [result dataUsingEncoding:NSUTF8StringEncoding];
    }
    NSString *header = [NSString stringWithFormat:@"HTTP/1.1 %@\r\nContent-Type: %@\r\nContent-Length: %lu\r\nConnection: close\r\nCache-Control: no-store\r\nCross-Origin-Opener-Policy: same-origin\r\nCross-Origin-Embedder-Policy: require-corp\r\nCross-Origin-Resource-Policy: same-origin\r\n\r\n",
        data ? @"200 OK" : @"404 Not Found", types[file] ?: @"text/plain", data.length];
    send_all(fd, [header dataUsingEncoding:NSUTF8StringEncoding]);
    send_all(fd, data);
}

@interface WebGame : UIViewController <WKScriptMessageHandler, WKNavigationDelegate>
@property(nonatomic) WKWebView *web;
@property(nonatomic) UIWindow *screen;
@property(nonatomic,weak) UIWindow *steam;
@property(nonatomic) UILabel *status;
@property(nonatomic) dispatch_source_t server;
@property(nonatomic) void (*over)(int);
@property(nonatomic) int exitCode;
@property(nonatomic) unsigned port;
@property(nonatomic) unsigned appID;
@property(atomic,strong) NSData *archiveData;
@end
static WebGame *current;
static _Atomic(unsigned) generation;
static void web_pad(int number);
static void compose(int state) {
    if (!current) return;
    current.screen.hidden = state == 3;
    if (state < 2) [current.screen makeKeyAndVisible];
    else [current.steam makeKeyAndVisible];
    controls_game(compose,state);
    web_pad(0);
    probe_log("WebGame composition %d", state);
}

static void send_input(NSString *event) {
    unsigned session = generation;
    if (!(session & 1)) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (session != generation || !current.web) return;
        [current.web evaluateJavaScript:[NSString stringWithFormat:@"window.deckInput?.(%@)", event] completionHandler:nil];
    });
}
static void web_key(int vk, bool down) {
    send_input([NSString stringWithFormat:@"'key',%d,%d", vk, down]);
}
static void web_text(unsigned c, int vk, bool shift) {
    send_input([NSString stringWithFormat:@"'text',%d,%u,%d", vk, c, shift]);
}
static void web_mouse(int x, int y, int wheel, unsigned buttons) {
    send_input([NSString stringWithFormat:@"'mouse',%d,%d,%d,%u", x,y,wheel,buttons]);
}
static void web_pad(int number) {
    if (number != 0 || !(generation & 1)) return;
    static int (*readPad)(int,uint8_t *);
    static dispatch_once_t once;
    dispatch_once(&once, ^{ readPad = dlsym(RTLD_DEFAULT,"steam_input_pad"); });
    struct { uint8_t kind, size; uint16_t buttons; uint8_t lt, rt; int16_t lx, ly, rx, ry; uint8_t more[6]; } r = {0};
    if (!readPad || readPad(number,(uint8_t *)&r) != 1) return;
    send_input([NSString stringWithFormat:@"'pad',%u,%u,%u,%d,%d,%d,%d",r.buttons,r.lt,r.rt,r.lx,r.ly,r.rx,r.ry]);
}
void *web_game_function(const char *name) {
    if (!(generation & 1)) return NULL;
    if (!strcmp(name,"game_key")) return web_key;
    if (!strcmp(name,"game_text")) return web_text;
    if (!strcmp(name,"game_mouse")) return web_mouse;
    if (!strcmp(name,"game_pad")) return web_pad;
    return NULL;
}
@implementation WebGame
- (UIInterfaceOrientationMask)supportedInterfaceOrientations { return UIInterfaceOrientationMaskLandscape; }
- (BOOL)prefersStatusBarHidden { return YES; }
- (void)finish {
    if (current != self) return;
    generation++;
    [self.web.configuration.userContentController removeScriptMessageHandlerForName:@"deck"];
    [self.web stopLoading];
    if (self.server) dispatch_source_cancel(self.server);
    self.screen.hidden = YES;
    self.screen.rootViewController = nil;
    self.screen = nil;
    current = nil;
    controls_game(NULL,3);
    [self.steam makeKeyAndVisible];
    web_disconnect();
    if (self.over) self.over(self.exitCode);
}
- (void)show:(NSString *)program app:(unsigned)app {
    self.appID = app;
    for (UIWindow *w in UIApplication.sharedApplication.windows) if (w.isKeyWindow) self.steam = w;
    self.screen = self.steam.windowScene ? [[UIWindow alloc] initWithWindowScene:self.steam.windowScene]
                                        : [[UIWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];
    self.screen.windowLevel = UIWindowLevelNormal+1;
    self.screen.rootViewController = self;
    self.view.backgroundColor = UIColor.blackColor;
    generation++;
    compose(0);
    self.status = [[UILabel alloc] initWithFrame:self.view.bounds];
    self.status.autoresizingMask = UIViewAutoresizingFlexibleWidth|UIViewAutoresizingFlexibleHeight;
    self.status.textAlignment = NSTextAlignmentCenter; self.status.textColor = UIColor.whiteColor;
    self.status.text = @"Starting Windows game…";
    [self.view addSubview:self.status];
    UIButton *back = [UIButton buttonWithType:UIButtonTypeSystem];
    [back setImage:[UIImage systemImageNamed:@"xmark.circle.fill"] forState:UIControlStateNormal];
    back.tintColor = UIColor.lightGrayColor;
    back.frame = CGRectMake(self.view.bounds.size.width-169, 12, 48, 48);
    back.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin;
    [back addTarget:self action:@selector(finish) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:back];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0), ^{
        NSData *game = archive(program,app);
        dispatch_async(dispatch_get_main_queue(), ^{ if (current == self) [self start:game]; });
    });
}
- (void)failed:(NSString *)message {
    if (current != self || self.exitCode) return;
    self.exitCode = 1;
    self.archiveData = nil;
    self.web.hidden = YES;
    self.status.numberOfLines = 0;
    self.status.text = message;
    UIButton *back = [UIButton buttonWithType:UIButtonTypeSystem];
    [back setTitle:@"Return to Steam" forState:UIControlStateNormal];
    back.frame = CGRectMake(0,0,200,48);
    back.center = CGPointMake(CGRectGetMidX(self.view.bounds),CGRectGetMidY(self.view.bounds)+56);
    back.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin|UIViewAutoresizingFlexibleRightMargin|
        UIViewAutoresizingFlexibleTopMargin|UIViewAutoresizingFlexibleBottomMargin;
    [back addTarget:self action:@selector(finish) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:back];
}
- (void)start:(NSData *)game {
    if (!game) { [self failed:@"Steam could not read the game files."]; return; }
    int s = socket(AF_INET, SOCK_STREAM, 0), one = 1;
    struct sockaddr_in address = {.sin_family=AF_INET,.sin_addr.s_addr=htonl(INADDR_LOOPBACK),.sin_port=htons(self.port)};
    setsockopt(s,SOL_SOCKET,SO_REUSEADDR,&one,sizeof one);
    if (s<0 || bind(s,(void *)&address,sizeof address) || listen(s,16)) {
        if (s>=0) close(s);
        [self failed:@"Cannot start the local Wine server."];
        return;
    }
    NSString *prefix = [NSString stringWithFormat:@"/%@/", NSUUID.UUID.UUIDString];
    dispatch_queue_t q = dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0);
    fcntl(s,F_SETFL,O_NONBLOCK);
    self.server = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ,s,0,q);
    self.archiveData = game;
    __weak WebGame *owner = self;
    dispatch_source_set_event_handler(self.server, ^{
        int fd = accept(s,NULL,NULL);
        if (fd < 0) return;
        dispatch_async(q, ^{ @autoreleasepool {
            struct timeval timeout = {15,0};
            fcntl(fd,F_SETFL,0);
            setsockopt(fd,SOL_SOCKET,SO_NOSIGPIPE,&one,sizeof one);
            setsockopt(fd,SOL_SOCKET,SO_RCVTIMEO,&timeout,sizeof timeout);
            setsockopt(fd,SOL_SOCKET,SO_SNDTIMEO,&timeout,sizeof timeout);
            respond(fd,prefix,owner.archiveData); close(fd);
        } });
    });
    dispatch_source_set_cancel_handler(self.server, ^{ close(s); });
    dispatch_resume(self.server);
    WKWebViewConfiguration *cfg = [WKWebViewConfiguration new];
    cfg.mediaTypesRequiringUserActionForPlayback = WKAudiovisualMediaTypeNone;
    NSString *script = [NSString stringWithContentsOfFile:resource(@"webgame.js") encoding:NSUTF8StringEncoding error:nil];
    [cfg.userContentController addUserScript:[[WKUserScript alloc] initWithSource:script injectionTime:WKUserScriptInjectionTimeAtDocumentStart forMainFrameOnly:YES]];
    [cfg.userContentController addScriptMessageHandler:self name:@"deck"];
    self.web = [[WKWebView alloc] initWithFrame:self.view.bounds configuration:cfg];
    self.web.autoresizingMask = UIViewAutoresizingFlexibleWidth|UIViewAutoresizingFlexibleHeight;
    self.web.scrollView.scrollEnabled = NO;
    self.web.navigationDelegate = self;
    self.web.opaque = NO;
    [self.view insertSubview:self.web aboveSubview:self.status];
    // The archive name is part of Boxedwine's existing IndexedDB save path.
    NSString *resolution = self.appID == 48000 ? @"1280x720" : @"800x600";
    NSString *url = [NSString stringWithFormat:@"http://localhost:%u%@boxedwine.html?root=wine.zip&app=peggle.zip&p=steam.exe&auto=true&wine-override=nomono&resolution=%@&storage=indexeddb&rootfs=indexeddb&sound=true&steamid=%u",self.port,prefix,resolution,self.appID];
    [self.web loadRequest:[NSURLRequest requestWithURL:[NSURL URLWithString:url]]];
}
- (void)userContentController:(WKUserContentController *)controller didReceiveScriptMessage:(WKScriptMessage *)message {
    if ([message.body isEqual:@"mounted"]) self.archiveData = nil;
    if ([message.body isEqual:@"pad-ready"]) web_pad(0);
    if ([message.body isEqual:@"guest-fault"]) [self failed:@"The Windows game stopped unexpectedly."];
    if ([message.body isKindOfClass:NSString.class]) probe_log("WebGame: %.500s", [message.body UTF8String]);
    if (message.frameInfo.isMainFrame && [message.body isKindOfClass:NSDictionary.class] &&
        [message.body[@"exit"] isKindOfClass:NSNumber.class]) {
        if (!self.exitCode) self.exitCode = [message.body[@"exit"] intValue];
        probe_log("WebGame: guest exited %d", self.exitCode);
        [self finish];
    }
}
- (void)webViewWebContentProcessDidTerminate:(WKWebView *)webView {
    probe_log("WebGame: WebKit terminated");
    self.exitCode = 1;
    [self finish];
}
@end
bool web_game(NSString *program, unsigned app, unsigned port, void (*over)(int)) {
    if (shell_unlocked() || ![NSFileManager.defaultManager fileExistsAtPath:resource(@"wine.zip")]) return false;
    dispatch_async(dispatch_get_main_queue(), ^{
        current = [WebGame new]; current.over = over;
        current.port = port;
        [current show:program app:app];
    });
    return true;
}
void web_stop(void) { dispatch_async(dispatch_get_main_queue(), ^{ [current finish]; }); }
