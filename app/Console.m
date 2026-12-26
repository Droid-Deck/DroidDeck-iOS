#import <UIKit/UIKit.h>
#import <WebKit/WebKit.h>
#include <dlfcn.h>

extern bool shell_unlocked(void);
extern NSString *signed_pe_probe(void *wine);
extern NSDictionary *signed_pe_lift(void *library);
extern NSString *signed_pe_callee(void *library, NSUInteger rva);
extern void signed_pe_call(NSDictionary *, NSData *, void (^)(id, NSString *));
extern void signed_pe_finish(bool success);
extern void shell_note(const char *, ...);
static _Atomic(bool) active;
__attribute__((visibility("default"))) bool console_active(void) { return active; }

@interface ConsoleReport : NSObject <WKScriptMessageHandler, WKScriptMessageHandlerWithReply>
@property(nonatomic) BOOL closed;
@property(nonatomic, copy) NSString *(^callee)(NSUInteger);
@property(nonatomic) BOOL x86;
@end
@implementation ConsoleReport
- (void)userContentController:(WKUserContentController *)controller didReceiveScriptMessage:(WKScriptMessage *)message
                replyHandler:(void (^)(id, NSString *))reply {
    if (self.closed) { reply(nil, @"Console closed"); return; }
    if ([message.name isEqualToString:@"wineLift"]) {
        NSNumber *rva = message.body;
        if (![rva isKindOfClass:NSNumber.class] || !self.callee ||
            ![rva isEqualToNumber:@(rva.unsignedIntegerValue)] ||
            rva.unsignedIntegerValue > (self.x86 ? UINT32_MAX : (16u << 20)-1)) {
            reply(nil, @"Invalid Wine code offset");
            return;
        }
        NSThread *worker = [[NSThread alloc] initWithBlock:^{
            @autoreleasepool {
                NSString *dump = self.callee(rva.unsignedIntegerValue);
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (self.closed || !dump) reply(nil, @"Wine callee unavailable");
                    else reply(dump, nil);
                });
            }
        }];
        worker.stackSize = 8 * 1024 * 1024;
        [worker start];
        return;
    }
    NSDictionary *call = [message.body isKindOfClass:NSDictionary.class] ? message.body : nil;
    NSArray *data = call[@"data"];
    if (![call[@"name"] isKindOfClass:NSString.class] || ![call[@"size"] isKindOfClass:NSNumber.class]) {
        reply(nil, @"Invalid Wine arguments");
        return;
    }
    for (NSString *key in data ? @[@"allocation"] : @[@"handle", @"pointer"]) {
        NSString *address = call[key];
        if (![address isKindOfClass:NSString.class] || address.longLongValue < 0 ||
            ![address isEqualToString:@(address.longLongValue).stringValue]) {
            reply(nil, @"Invalid guest address");
            return;
        }
    }
    if (!data) { signed_pe_call(call, nil, reply); return; }
    if (![data isKindOfClass:NSArray.class] || data.count > 4096 || ![call[@"argument"] isKindOfClass:NSNumber.class] ||
        ![call[@"rva"] isKindOfClass:NSNumber.class] || ![call[@"onStack"] isKindOfClass:NSNumber.class] ||
        [call[@"size"] unsignedIntegerValue] != data.count) {
        reply(nil, @"Invalid Wine call");
        return;
    }
    NSMutableData *bytes = [NSMutableData dataWithLength:data.count];
    uint8_t *dst = bytes.mutableBytes;
    for (id byte in data) {
        if (![byte isKindOfClass:NSNumber.class] || [byte unsignedIntegerValue] > 255) {
            reply(nil, @"Invalid guest byte");
            return;
        }
        *dst++ = [byte unsignedCharValue];
    }
    signed_pe_call(call, bytes, reply);
}
- (void)userContentController:(WKUserContentController *)controller didReceiveScriptMessage:(WKScriptMessage *)message {
    if (self.closed || ![message.body isKindOfClass:NSDictionary.class]) return;
    NSDictionary *record = message.body;
    if (record[@"lift"]) {
        if (self.x86) {
            if ([record[@"bench"] isKindOfClass:NSArray.class]) {
                for (id sample in record[@"bench"]) {
                    if ([sample isKindOfClass:NSString.class]) shell_note("Wine bridge: %.200s", [sample UTF8String]);
                }
            }
            NSString *reason = [record[@"reason"] isKindOfClass:NSString.class] ? record[@"reason"] : @"unknown";
            shell_note("FEX x86: stopped at 0x%x, %u blocks, %u returns, %u Wine calls, debugger %d, %.140s",
                       [record[@"pc"] unsignedIntValue], [record[@"blocks"] unsignedIntValue],
                       [record[@"returns"] unsignedIntValue], [record[@"calls"] unsignedIntValue],
                       shell_unlocked(), reason.UTF8String);
        }
        if (record[@"guestCalls"]) shell_note("FEX IR: %u guest calls, %u translated functions, %u Wine imports",
            [record[@"guestCalls"] unsignedIntValue], [record[@"functions"] unsignedIntValue], [record[@"calls"] unsignedIntValue]);
        shell_note("FEX IR: %d bytes matched, Proton cases %d, Wine return %d, debugger %d", [record[@"lift"] intValue],
                   [record[@"proton"] intValue], [record[@"returned"] intValue], shell_unlocked());
        signed_pe_finish([record[@"returned"] boolValue]);
        return;
    }
    shell_note("Win64 console: %d instructions, %d calls, exit %d, debugger %d, FEX %d", [record[@"instructions"] intValue],
               [record[@"calls"] intValue], [record[@"exit"] intValue], shell_unlocked(), [record[@"fex"] intValue]);
}
@end


static NSString *probeWine(void) {
    NSString *path = [NSBundle.mainBundle.privateFrameworksPath stringByAppendingPathComponent:@"libwindows.dylib"];
    if (![NSFileManager.defaultManager fileExistsAtPath:path]) return @"";
    if (shell_unlocked() || getenv("WINE_IOS_JIT_SIZE")) return @"Wine probe skipped in JIT session";
    static void *wine;
    if (!wine) wine = dlopen(path.fileSystemRepresentation, RTLD_NOW | RTLD_LOCAL);
    if (!wine) {
        shell_note("Wine probe: %s", dlerror());
        return @"Wine load failed";
    }
    int (*running)(void) = dlsym(wine, "wine_process_is_running");
    bool (*ready)(void) = dlsym(wine, "windows_can_start");
    bool bridge = dlsym(wine, "lsteamclient_unix_call_funcs") && dlsym(wine, "lsteamclient_unix_call_wow64_funcs");
    bool idle = running && !running() && ready && ready() && dlsym(wine, "windows_start");
    shell_note("Wine probe: idle %d, Proton tables %d, debugger %d", idle, bridge, shell_unlocked());
    if (!idle || !bridge) return @"Wine runtime check failed";
    return [@"Wine loaded · Proton bridge exports found" stringByAppendingString:signed_pe_probe(wine)];
}

@interface WinConsole : UIViewController
@property(nonatomic, weak) UIWindow *controls;
@property(nonatomic) ConsoleReport *report;
@property(atomic) BOOL cancelled;
@property(nonatomic) BOOL lifting;
@end
@implementation WinConsole
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    self.controls.hidden = YES;
}
- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    active = true;
}
- (void)stopLift {
    if (!self.lifting || self.cancelled) return;
    self.cancelled = YES;
    self.report.closed = YES;
    signed_pe_finish(false);
}
- (void)viewDidDisappear:(BOOL)animated {
    [super viewDidDisappear:animated];
    [self stopLift];
    self.controls.hidden = NO;
    active = false;
}
- (void)close {
    [self stopLift];
    [self dismissViewControllerAnimated:YES completion:nil];
}
- (void)lift {
    self.lifting = YES;
    self.navigationItem.leftBarButtonItem.enabled = NO;
    self.title = @"Translating x86…";
    NSThread *worker = [[NSThread alloc] initWithBlock:^{
        @autoreleasepool {
            NSMutableArray *dumps = [NSMutableArray array];
            NSString *wine;
            unsigned count = [NSBundle.mainBundle pathForResource:@"Proton-helper-LICENSE" ofType:@"txt"] ? 3 : 2;
            if ([NSBundle.mainBundle pathForResource:@"signed-pe" ofType:@"json"]) count = 4;
            @synchronized (WinConsole.class) {
                if (self.cancelled) return;
                wine = probeWine();
                if (self.cancelled) { signed_pe_finish(false); return; }
                static void *handle;
                if (!handle) handle = dlopen([NSBundle.mainBundle.privateFrameworksPath stringByAppendingPathComponent:@"FEXLift.dylib"].fileSystemRepresentation, RTLD_NOW | RTLD_LOCAL);
                const char *(*lift)(unsigned) = handle ? dlsym(handle, "fex_lift") : NULL;
                if (!lift) shell_note("FEX IR: %s", dlerror());
                for (unsigned i = 0; lift && i < count; ++i) {
                    if (i == 3 && [NSBundle.mainBundle pathForResource:@"windows" ofType:@"state"]) {
                        NSDictionary *dump = signed_pe_lift(handle);
                        if (dump) {
                            self.report.x86 = dump[@"pe32"] != nil;
                            [dumps addObject:dump];
                            self.report.callee = ^NSString *(NSUInteger rva) {
                                @synchronized (WinConsole.class) {
                                    return signed_pe_callee(handle, rva);
                                }
                            };
                        }
                        break;
                    }
                    const char *dump = lift(i);
                    if (!dump) break;
                    [dumps addObject:[NSString stringWithUTF8String:dump]];
                }
            }
            NSString *page = [NSString stringWithContentsOfFile:[NSBundle.mainBundle pathForResource:@"lift" ofType:@"html"] encoding:NSUTF8StringEncoding error:nil];
            page = [page stringByReplacingOccurrencesOfString:@"<!--wine-->" withString:wine];
            NSData *data = [NSJSONSerialization dataWithJSONObject:dumps options:0 error:nil];
            NSString *json = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
            json = [json stringByReplacingOccurrencesOfString:@"<" withString:@"\\u003c"];
            NSString *html = dumps.count == count ? [page stringByReplacingOccurrencesOfString:@"/*dumps*/" withString:json] : nil;
            dispatch_async(dispatch_get_main_queue(), ^{
                if (self.cancelled) return;
                if (!html) {
                    shell_note("FEX IR: launch failed");
                    signed_pe_finish(false);
                }
                self.title = html ? @"FEX IR" : @"FEX lift failed";
                self.navigationItem.leftBarButtonItem = nil;
                if (html) [(WKWebView *)self.view loadHTMLString:html baseURL:nil];
            });
        }
    }];
    worker.stackSize = 8 * 1024 * 1024;
    [worker start];
}
- (void)loadView {
    WKWebViewConfiguration *cfg = [WKWebViewConfiguration new];
    cfg.websiteDataStore = WKWebsiteDataStore.nonPersistentDataStore;
    self.report = [ConsoleReport new];
    [cfg.userContentController addScriptMessageHandler:self.report name:@"report"];
    if ([NSBundle.mainBundle pathForResource:@"windows" ofType:@"state"])
        [cfg.userContentController addScriptMessageHandlerWithReply:self.report contentWorld:WKContentWorld.pageWorld name:@"wineLift"];
    if ([NSBundle.mainBundle pathForResource:@"signed-pe" ofType:@"json"])
        [cfg.userContentController addScriptMessageHandlerWithReply:self.report contentWorld:WKContentWorld.pageWorld name:@"wineCall"];
    WKWebView *web = [[WKWebView alloc] initWithFrame:CGRectZero configuration:cfg];
    self.view = web;
    self.title = @"Windows console";
    if ([NSBundle.mainBundle pathForResource:@"lift" ofType:@"html"])
        self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"FEX IR" style:UIBarButtonItemStylePlain target:self action:@selector(lift)];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone target:self action:@selector(close)];
    NSString *html = [NSString stringWithContentsOfFile:[NSBundle.mainBundle pathForResource:@"console" ofType:@"html"] encoding:NSUTF8StringEncoding error:nil];
    [web loadHTMLString:html baseURL:nil];
}
@end

__attribute__((visibility("default"))) void console_show(UIViewController *host, UIWindow *controls) {
    WinConsole *console = [WinConsole new];
    console.controls = controls;
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:console];
    nav.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    nav.modalPresentationStyle = UIModalPresentationFormSheet;
    NSArray *args = NSProcessInfo.processInfo.arguments;
    BOOL test = controls && [args containsObject:@"--fex-test"] && [args containsObject:@"--signed-steam-windows"];
    [host presentViewController:nav animated:!test completion:^{
        if (!test || shell_unlocked() || !console.navigationItem.leftBarButtonItem) return;
        shell_note("FEX test: pid %d", NSProcessInfo.processInfo.processIdentifier);
        [console lift];
    }];
}
