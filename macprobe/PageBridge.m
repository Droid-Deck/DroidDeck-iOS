// Serves Steam's pages and passes their messages on.
#import "PageBridge.h"
#import "HtmlHost.h"
#import <objc/runtime.h>

extern void probe_log(const char *fmt, ...);
static NSString *const HOST = @"steamloopback.host";

// Steam's pages must come from https://steamloopback.host, so the app serves https itself; WebKit allows that only for
// schemes it says it does not handle.
static BOOL (*handles)(id, SEL, NSString *);
static BOOL handles_other(id c, SEL s, NSString *scheme) { return ![scheme isEqual:@"https"] && handles(c, s, scheme); }

@interface PageBridge ()
@property NSString *base;
@property NSArray<NSDictionary *> *routes;
@property NSMutableSet *running;
@property NSMutableDictionary<NSNumber *, NSURLSessionWebSocketTask *> *sockets;
@end

@implementation PageBridge
- (void)attach:(WKWebViewConfiguration *)c {
    self.running = [NSMutableSet new]; self.sockets = [NSMutableDictionary new];
    Method m = class_getClassMethod(WKWebView.class, @selector(handlesURLScheme:));
    handles = (BOOL (*)(id, SEL, NSString *))method_setImplementation(m, (IMP)handles_other);
    [c setURLSchemeHandler:self forURLScheme:@"https"];
    [c.userContentController addScriptMessageHandler:self name:@"host"];
}

- (void)userContentController:(WKUserContentController *)c didReceiveScriptMessage:(WKScriptMessage *)m {
    NSDictionary *b = m.body;
    if (![m.frameInfo.securityOrigin.host isEqual:HOST] || ![b isKindOfClass:NSDictionary.class]) return;
    if (b[@"log"]) probe_log("page: %s", [b[@"log"] description].UTF8String);
    else if (b[@"ready"]) { probe_log("page: ready"); self.ready(); }
    else if (b[@"routes"]) {
        self.base = b[@"base"]; self.routes = b[@"routes"];
        probe_log("pages come from %s, %d routes", self.base.UTF8String, (int)self.routes.count);
    }
    else if (b[@"ws"]) [self socket:b[@"ws"] message:b on:m.webView];
    else if (b[@"cmd"])
        html_host_send([b[@"cmd"] intValue], [b[@"browser"] unsignedIntValue], [[NSData alloc] initWithBase64EncodedString:b[@"body"] options:0]);
}

// WebKit refuses ws:// to this device from an https page, so Steam's own local connections are made here.
- (void)socket:(NSNumber *)n message:(NSDictionary *)b on:(WKWebView *)w {
    if (![n isKindOfClass:NSNumber.class]) return;
    void (^tell)(NSString *, NSString *) = ^(NSString *kind, NSString *data) {
        NSString *js = [NSString stringWithFormat:@"__ws(%d,'%@','%@')", n.intValue, kind, data ?: @""];
        dispatch_async(dispatch_get_main_queue(), ^{ [w evaluateJavaScript:js completionHandler:nil]; });
    };
    if (b[@"open"]) {
        NSURL *u = [NSURL URLWithString:b[@"open"]];
        if (![u.scheme isEqual:@"ws"] || !([u.host isEqual:@"127.0.0.1"] || [u.host isEqual:@"localhost"])) { tell(@"close", nil); return; }
        NSMutableURLRequest *r = [NSMutableURLRequest requestWithURL:u];
        [r setValue:@"https://steamloopback.host" forHTTPHeaderField:@"Origin"];
        NSURLSessionWebSocketTask *t = [NSURLSession.sharedSession webSocketTaskWithRequest:r];
        t.maximumMessageSize = 64 << 20;
        self.sockets[n] = t;
        [t resume];
        [t sendPingWithPongReceiveHandler:^(NSError *e) { if (!e) tell(@"open", nil); else probe_log("socket: %s", e.localizedDescription.UTF8String); }];
        [self listen:t tell:tell];
    } else if (b[@"data"]) {
        NSData *d = [[NSData alloc] initWithBase64EncodedString:b[@"data"] options:0];
        NSURLSessionWebSocketMessage *m = [b[@"text"] boolValue]
            ? [[NSURLSessionWebSocketMessage alloc] initWithString:[[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] ?: @""]
            : [[NSURLSessionWebSocketMessage alloc] initWithData:d];
        [self.sockets[n] sendMessage:m completionHandler:^(NSError *e) {}];
    } else {
        [self.sockets[n] cancelWithCloseCode:NSURLSessionWebSocketCloseCodeNormalClosure reason:nil];
        [self.sockets removeObjectForKey:n];
    }
}
- (void)listen:(NSURLSessionWebSocketTask *)t tell:(void (^)(NSString *, NSString *))tell {
    [t receiveMessageWithCompletionHandler:^(NSURLSessionWebSocketMessage *m, NSError *e) {
        if (!m) { tell(@"close", nil); return; }
        BOOL text = m.type == NSURLSessionWebSocketMessageTypeString;
        tell(text ? @"text" : @"data", [text ? [m.string dataUsingEncoding:NSUTF8StringEncoding] : m.data base64EncodedStringWithOptions:0]);
        [self listen:t tell:tell];
    }];
}

- (NSString *)fileFor:(NSString *)path remote:(NSString **)remote {
    NSString *best = nil, *file = [(self.base ?: [self.steam stringByAppendingPathComponent:@"steamui"]) stringByAppendingPathComponent:path];
    NSFileManager *fm = NSFileManager.defaultManager;
    for (NSDictionary *r in self.routes) {
        NSString *u = [r[@"url"] hasPrefix:@"/"] ? r[@"url"] : [@"/" stringByAppendingString:r[@"url"]];
        if (![path hasPrefix:u] || u.length <= best.length) continue;
        best = u;
        NSString *rest = [path substringFromIndex:u.length], *spare = r[@"spare"], *far = r[@"remote"];
        BOOL folder = NO, there = [fm fileExistsAtPath:r[@"path"] isDirectory:&folder];
        file = there && !folder ? r[@"path"] : [r[@"path"] stringByAppendingPathComponent:rest];
        if (spare.length && ![fm fileExistsAtPath:file]) file = [spare stringByAppendingPathComponent:rest];
        *remote = far.length ? [far stringByAppendingString:rest] : nil;
    }
    return file.stringByStandardizingPath;
}

- (void)answer:(id<WKURLSchemeTask>)task response:(NSURLResponse *)r data:(NSData *)d error:(NSError *)e {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (![self.running containsObject:task]) return;
        [self.running removeObject:task];
        if (!r) { [task didFailWithError:e]; return; }
        [task didReceiveResponse:r]; [task didReceiveData:d ?: [NSData data]]; [task didFinish];
    });
}
- (void)answer:(id<WKURLSchemeTask>)task file:(NSString *)file data:(NSData *)d {
    static NSDictionary *kinds;
    if (!kinds) kinds = @{@"js": @"text/javascript", @"css": @"text/css", @"html": @"text/html; charset=utf-8", @"svg": @"image/svg+xml",
                          @"png": @"image/png", @"jpg": @"image/jpeg", @"gif": @"image/gif", @"webp": @"image/webp", @"json": @"application/json",
                          @"ttf": @"font/ttf", @"woff2": @"font/woff2", @"wav": @"audio/wav", @"webm": @"video/webm", @"mp4": @"video/mp4"};
    NSDictionary *head = @{@"Content-Type": kinds[file.pathExtension.lowercaseString] ?: @"application/octet-stream",
                           @"Content-Length": @(d.length).stringValue, @"Access-Control-Allow-Origin": @"*"};
    [self answer:task response:[[NSHTTPURLResponse alloc] initWithURL:task.request.URL statusCode:d ? 200 : 404 HTTPVersion:@"HTTP/1.1" headerFields:head]
            data:d error:nil];
}

- (void)webView:(WKWebView *)w startURLSchemeTask:(id<WKURLSchemeTask>)task {
    [self.running addObject:task];
    NSURL *url = task.request.URL;
    if (![url.host isEqual:HOST]) {
        [[NSURLSession.sharedSession dataTaskWithRequest:task.request completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
            if (!r) probe_log("web request to %s failed: %s", url.host.UTF8String, e.localizedDescription.UTF8String);
            [self answer:task response:r data:d error:e];
        }] resume];
        return;
    }
    if ([url.path isEqual:@"/__outer.html"]) {
        NSString *page = @"<!doctype html><meta name=viewport content='width=1100,viewport-fit=cover'><body style=margin:0>";
        [self answer:task file:@"outer.html" data:[page dataUsingEncoding:NSUTF8StringEncoding]];
        return;
    }
    NSString *remote = nil, *file = [self fileFor:url.path remote:&remote];
    BOOL ours = [file hasPrefix:NSHomeDirectory().stringByStandardizingPath];
    NSData *d = ours ? [NSData dataWithContentsOfFile:file] : nil;
    if (d || !remote) {
        if (!d) probe_log("page file not found: %s", url.path.UTF8String);
        [self answer:task file:file data:d];
        return;
    }
    // Pictures Steam keeps on its servers are saved where Steam looks for them.
    [[NSURLSession.sharedSession dataTaskWithURL:[NSURL URLWithString:remote] completionHandler:^(NSData *got, NSURLResponse *r, NSError *e) {
        NSData *good = [(NSHTTPURLResponse *)r statusCode] == 200 ? got : nil;
        if (good && ours) {
            [NSFileManager.defaultManager createDirectoryAtPath:file.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
            [good writeToFile:file atomically:YES];
        }
        [self answer:task file:file data:good];
    }] resume];
}
- (void)webView:(WKWebView *)w stopURLSchemeTask:(id<WKURLSchemeTask>)task { [self.running removeObject:task]; }
- (void)webView:(WKWebView *)w didFailProvisionalNavigation:(WKNavigation *)n withError:(NSError *)e { probe_log("page failed: %s", e.localizedDescription.UTF8String); }
- (void)webViewWebContentProcessDidTerminate:(WKWebView *)w { probe_log("page process ended"); }
@end
