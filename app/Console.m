#import <UIKit/UIKit.h>
#import <WebKit/WebKit.h>

extern bool shell_unlocked(void);
extern void shell_note(const char *, ...);
static _Atomic(bool) active;
__attribute__((visibility("default"))) bool console_active(void) { return active; }

@interface ConsoleReport : NSObject <WKScriptMessageHandler>
@end
@implementation ConsoleReport
- (void)userContentController:(WKUserContentController *)controller didReceiveScriptMessage:(WKScriptMessage *)message {
    if (![message.body isKindOfClass:NSDictionary.class]) return;
    NSDictionary *record = message.body;
    shell_note("Win64 console: %d instructions, %d calls, exit %d, debugger %d, FEX %d", [record[@"instructions"] intValue],
               [record[@"calls"] intValue], [record[@"exit"] intValue], shell_unlocked(), [record[@"fex"] intValue]);
}
@end

@interface WinConsole : UIViewController
@property(nonatomic, weak) UIWindow *controls;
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
- (void)viewDidDisappear:(BOOL)animated {
    [super viewDidDisappear:animated];
    self.controls.hidden = NO;
    active = false;
}
- (void)close { [self dismissViewControllerAnimated:YES completion:nil]; }
- (void)loadView {
    WKWebViewConfiguration *cfg = [WKWebViewConfiguration new];
    cfg.websiteDataStore = WKWebsiteDataStore.nonPersistentDataStore;
    [cfg.userContentController addScriptMessageHandler:[ConsoleReport new] name:@"report"];
    WKWebView *web = [[WKWebView alloc] initWithFrame:CGRectZero configuration:cfg];
    self.view = web;
    self.title = @"Windows console";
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
    [host presentViewController:nav animated:YES completion:nil];
}
