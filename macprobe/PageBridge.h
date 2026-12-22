#import <WebKit/WebKit.h>
@interface PageBridge : NSObject <WKScriptMessageHandler, WKURLSchemeHandler, WKNavigationDelegate>
@property NSString *steam;          // Steam's folder
@property(copy) void (^ready)(void); // the outer page can take messages
- (void)attach:(WKWebViewConfiguration *)c;
@end
