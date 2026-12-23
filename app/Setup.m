// The app's first screen. It gets Steam from Valve, unpacks Wine, has StikDebug unlock the app, and starts Steam.
// After the first time it only passes by: StikDebug is asked at once, and Steam starts when it has answered.
#import <UIKit/UIKit.h>

typedef void (^Tell)(double part);
extern bool shell_unlocked(void), valve_here(void), valve_download(Tell), windows_here(void), windows_install(void);
extern NSString *valve_use(NSString *steam), *shell_start(UIWindow *, NSString *valve);
extern void shell_notes(void), shell_note(const char *fmt, ...), shell_leave_debugger(void);
extern const char *shell_last_note(void);
extern NSString *shell_device(void);

#define SAVED NSUserDefaults.standardUserDefaults
static NSString *const STIKDEBUG_PAGE = @"https://github.com/StikDebug/StikDebug";
static UIColor *blue(void) { return [UIColor colorWithRed:.102 green:.624 blue:1 alpha:1]; }
static UIColor *white(CGFloat a) { return [UIColor colorWithWhite:1 alpha:a]; }

// The screen Steam is shown on
@interface Screen : UIViewController
@end
@implementation Screen
- (UIInterfaceOrientationMask)supportedInterfaceOrientations { return UIInterfaceOrientationMaskLandscape; }
- (BOOL)prefersStatusBarHidden { return YES; }
- (BOOL)prefersHomeIndicatorAutoHidden { return YES; }
@end

// One line of what is needed: a mark, a name, what it is or how far it is
@interface Step : UIView
@property(nonatomic) UIImageView *mark;
@property(nonatomic) UILabel *name, *detail;
@property(nonatomic) UIProgressView *bar;
@end
@implementation Step
- (instancetype)initWithName:(NSString *)name {
    self = [super initWithFrame:CGRectZero];
    self.backgroundColor = white(.06);
    self.layer.cornerRadius = 14;
    self.mark = [UIImageView new]; self.mark.contentMode = UIViewContentModeScaleAspectFit;
    self.name = [UILabel new]; self.name.text = name; self.name.textColor = UIColor.whiteColor; self.name.font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
    self.detail = [UILabel new]; self.detail.textColor = white(.65); self.detail.font = [UIFont systemFontOfSize:13]; self.detail.numberOfLines = 0;
    self.bar = [UIProgressView new]; self.bar.progressTintColor = blue(); self.bar.trackTintColor = white(.12); self.bar.hidden = YES;
    UIStackView *text = [[UIStackView alloc] initWithArrangedSubviews:@[self.name, self.detail, self.bar]];
    text.axis = UILayoutConstraintAxisVertical; text.spacing = 3; [text setCustomSpacing:7 afterView:self.detail];
    UIStackView *all = [[UIStackView alloc] initWithArrangedSubviews:@[self.mark, text]];
    all.spacing = 12; all.alignment = UIStackViewAlignmentCenter; all.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:all];
    [NSLayoutConstraint activateConstraints:@[
        [self.mark.widthAnchor constraintEqualToConstant:24], [self.mark.heightAnchor constraintEqualToConstant:24],
        [all.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:14], [all.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-14],
        [all.topAnchor constraintEqualToAnchor:self.topAnchor constant:11], [all.bottomAnchor constraintEqualToAnchor:self.bottomAnchor constant:-11]]];
    return self;
}
- (void)show:(NSString *)detail done:(bool)done {
    self.detail.text = detail;
    self.mark.image = [UIImage systemImageNamed:done ? @"checkmark.circle.fill" : @"circle"];
    self.mark.tintColor = done ? blue() : white(.35);
}
@end

@interface Setup : UIViewController
@property(nonatomic) Step *steam, *unlock;
@property(nonatomic) UIButton *main, *share;
@property(nonatomic) UILabel *problem;
@property(nonatomic) NSTimer *watch;
@property(nonatomic) bool busy, started;
@end
@implementation Setup
- (UIInterfaceOrientationMask)supportedInterfaceOrientations { return UIInterfaceOrientationMaskLandscape; }
- (BOOL)prefersStatusBarHidden { return YES; }
- (BOOL)prefersHomeIndicatorAutoHidden { return YES; }
- (UIStatusBarStyle)preferredStatusBarStyle { return UIStatusBarStyleLightContent; }

- (UIButton *)button:(SEL)action {
    UIButtonConfiguration *c = UIButtonConfiguration.filledButtonConfiguration;
    c.cornerStyle = UIButtonConfigurationCornerStyleLarge; c.buttonSize = UIButtonConfigurationSizeLarge;
    c.baseBackgroundColor = blue(); c.baseForegroundColor = UIColor.whiteColor;
    UIButton *b = [UIButton buttonWithConfiguration:c primaryAction:nil];
    [b addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    b.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;  // for the colours it has while it is off
    return b;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor colorWithRed:.055 green:.078 blue:.106 alpha:1];
    UIImageView *logo = [[UIImageView alloc] initWithImage:[UIImage imageWithContentsOfFile:[NSBundle.mainBundle pathForResource:@"logo" ofType:@"png"]]];
    logo.contentMode = UIViewContentModeScaleAspectFit;
    UILabel *name = [UILabel new]; name.text = @"DroidDeck"; name.textColor = UIColor.whiteColor; name.font = [UIFont systemFontOfSize:30 weight:UIFontWeightBold];
    UILabel *what = [UILabel new]; what.text = @"Your Steam library, on your iPhone. Everything runs here: nothing is streamed."; what.numberOfLines = 0;
    what.textColor = white(.65); what.font = [UIFont systemFontOfSize:14];
    self.main = [self button:@selector(next)];
    UIStackView *left = [[UIStackView alloc] initWithArrangedSubviews:@[logo, name, what, self.main]];
    left.axis = UILayoutConstraintAxisVertical; left.spacing = 8; left.alignment = UIStackViewAlignmentLeading;
    [left setCustomSpacing:18 afterView:what];

    self.steam = [[Step alloc] initWithName:@"Steam"];
    self.unlock = [[Step alloc] initWithName:@"Unlock"];
    self.problem = [UILabel new]; self.problem.numberOfLines = 0; self.problem.font = [UIFont systemFontOfSize:13]; self.problem.textColor = [UIColor colorWithRed:1 green:.62 blue:.45 alpha:1];
    UIButtonConfiguration *plain = UIButtonConfiguration.grayButtonConfiguration;
    plain.title = @"Share the log"; plain.image = [UIImage systemImageNamed:@"square.and.arrow.up"]; plain.imagePadding = 6; plain.buttonSize = UIButtonConfigurationSizeSmall;
    self.share = [UIButton buttonWithConfiguration:plain primaryAction:nil];
    [self.share addTarget:self action:@selector(shareLog) forControlEvents:UIControlEventTouchUpInside];
    self.share.overrideUserInterfaceStyle = UIUserInterfaceStyleDark; self.share.hidden = YES;
    self.share.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeading;
    UIStackView *right = [[UIStackView alloc] initWithArrangedSubviews:@[self.steam, self.unlock, self.problem, self.share]];
    right.axis = UILayoutConstraintAxisVertical; right.spacing = 10;

    UIStackView *all = [[UIStackView alloc] initWithArrangedSubviews:@[left, right]];
    all.spacing = 36; all.alignment = UIStackViewAlignmentCenter; all.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:all];
    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    NSLayoutConstraint *wide = [all.widthAnchor constraintEqualToAnchor:safe.widthAnchor constant:-32];
    wide.priority = UILayoutPriorityRequired - 1;
    [NSLayoutConstraint activateConstraints:@[
        [logo.widthAnchor constraintEqualToConstant:64], [logo.heightAnchor constraintEqualToConstant:64],
        [left.widthAnchor constraintEqualToAnchor:all.widthAnchor multiplier:.38], [self.main.widthAnchor constraintEqualToAnchor:left.widthAnchor],
        [all.centerXAnchor constraintEqualToAnchor:safe.centerXAnchor], [all.centerYAnchor constraintEqualToAnchor:safe.centerYAnchor],
        [all.widthAnchor constraintLessThanOrEqualToConstant:860], wide]];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(refresh) name:UIApplicationDidBecomeActiveNotification object:nil];
    [self wait];
    [self refresh];
    if (valve_here() && !windows_here()) [self download];  // a new version of the app
    else if (!shell_unlocked() && valve_here() && [SAVED boolForKey:@"unlockedBefore"] && [self stikdebug]) [self ask];
}
- (void)wait {
    self.watch = [NSTimer scheduledTimerWithTimeInterval:.25 repeats:YES block:^(NSTimer *t) { if (shell_unlocked() && valve_here() && windows_here()) [self start]; }];
}
- (bool)stikdebug { return [UIApplication.sharedApplication canOpenURL:[NSURL URLWithString:@"stikdebug://"]]; }
- (void)title:(NSString *)title of:(UIButton *)b { UIButtonConfiguration *c = b.configuration; c.title = title; b.configuration = c; b.hidden = !title; }
- (void)refresh {
    if (self.busy || self.started) return;
    bool steam = valve_here(), here = [self stikdebug];
    [self.steam show:steam ? @"Ready" : @"Valve's own client, downloaded from Valve (330 MB)" done:steam];
    [self.unlock show:here ? @"Steam and Wine bring code of their own. iOS allows that when StikDebug unlocks this app, at every start."
                           : @"iOS lets an app run code it downloaded only with the help of StikDebug, a free app. Install it and turn on its loopback VPN, then come back." done:false];
    [self title:!steam ? @"Download" : here ? @"Unlock and play" : @"Get StikDebug" of:self.main];
}
- (void)next {
    self.problem.text = nil; self.share.hidden = YES;
    if (!valve_here() || !windows_here()) [self download];
    else if ([self stikdebug]) [self ask];
    else [UIApplication.sharedApplication openURL:[NSURL URLWithString:STIKDEBUG_PAGE] options:@{} completionHandler:nil];
}
- (void)download {
    if (self.busy) return;
    self.busy = true;
    [self title:valve_here() ? @"Unpacking" : @"Downloading" of:self.main];
    self.main.userInteractionEnabled = NO; self.main.alpha = .55;
    UIApplication.sharedApplication.idleTimerDisabled = YES;
    Step *s = self.steam;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        bool windows = windows_here() || windows_install();
        bool steam = valve_here() || (windows && valve_download(^(double part) { dispatch_async(dispatch_get_main_queue(), ^{
            s.bar.hidden = NO;
            [s.bar setProgress:part animated:YES];
            s.detail.text = part < .999 ? [NSString stringWithFormat:@"Downloading, %.0f%%", part * 100] : @"Unpacking";
        }); }));
        dispatch_async(dispatch_get_main_queue(), ^{
            self.busy = false;
            self.main.userInteractionEnabled = YES; self.main.alpha = 1;
            s.bar.hidden = YES;
            self.problem.text = !windows ? @"Wine could not be unpacked. There may be too little space on this iPhone."
                : !steam ? @"Steam could not be downloaded. Check the internet connection and try again; what is there already is kept." : nil;
            [self refresh];
        });
    });
}
// StikDebug gets the script with the request, so nothing has to be set up in it. It comes back to this app by itself.
- (void)ask {
    NSData *script = [NSData dataWithContentsOfFile:[NSBundle.mainBundle pathForResource:@"unlock" ofType:@"js"]];
    NSString *text = [[[script base64EncodedStringWithOptions:0] stringByReplacingOccurrencesOfString:@"+" withString:@"-"] stringByReplacingOccurrencesOfString:@"/" withString:@"_"];
    text = [text stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"="]];
    NSURL *url = [NSURL URLWithString:[NSString stringWithFormat:@"stikdebug://enable-jit?bundle-id=%@&pid=%d&script-name=DroidDeck&script-data=%@", NSBundle.mainBundle.bundleIdentifier, getpid(), text]];
    self.unlock.detail.text = @"Waiting for StikDebug";
    [UIApplication.sharedApplication openURL:url options:@{} completionHandler:^(BOOL opened) {
        if (!opened) self.problem.text = @"StikDebug did not open.";
    }];
}
- (void)start {
    if (self.started || self.busy) return;
    self.started = true;
    [self.watch invalidate];
    [self.unlock show:@"Unlocked" done:true];
    [SAVED setBool:YES forKey:@"unlockedBefore"];
    NSString *steam = [NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES)[0] stringByAppendingPathComponent:@"home/Steam"];
    dispatch_async(dispatch_get_main_queue(), ^{  // after this screen has been drawn
        NSString *valve = valve_use(steam), *problem = valve ? nil : @"Steam's files could not be put in place. There may be too little space.";
        UIWindow *w = self.view.window;
        if (valve) {
            UIViewController *plain = [Screen new];
            plain.view.backgroundColor = self.view.backgroundColor;
            w.rootViewController = plain;
            problem = shell_start(w, valve);
        }
        if (!problem) return;
        [self failed:problem in:w];
    });
}
// What went wrong, for the player and for whoever is asked about it. StikDebug lets go of the app, so that it can be asked again.
- (void)failed:(NSString *)problem in:(UIWindow *)w {
    NSString *detail = [NSString stringWithFormat:@"%s", shell_last_note()];
    shell_note("%s", problem.UTF8String);
    w.rootViewController = self;
    self.problem.text = [NSString stringWithFormat:@"%@\n\nDroidDeck %@ on %@\n%@", problem, NSBundle.mainBundle.infoDictionary[@"CFBundleShortVersionString"], shell_device(), detail];
    self.share.hidden = NO;
    shell_leave_debugger();
    self.started = false;
    [self refresh];
    if (shell_unlocked()) { self.main.hidden = YES; self.unlock.detail.text = @"Close the app and open it again."; return; }
    [self title:@"Try again" of:self.main];
    [self wait];
}
- (void)shareLog {
    NSURL *log = [NSFileManager.defaultManager URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask][0];
    UIActivityViewController *a = [[UIActivityViewController alloc] initWithActivityItems:@[[log URLByAppendingPathComponent:@"shell.log"]] applicationActivities:nil];
    a.popoverPresentationController.sourceView = self.share;
    [self presentViewController:a animated:YES completion:nil];
}
@end

@interface Shell : UIResponder <UIApplicationDelegate>
@property(nonatomic) UIWindow *window;
@end
@implementation Shell
- (BOOL)application:(UIApplication *)a didFinishLaunchingWithOptions:(NSDictionary *)o {
    self.window = [[UIWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];
    self.window.rootViewController = [Setup new];
    [self.window makeKeyAndVisible];
    return YES;
}
@end
int main(int argc, char **argv) {
    @autoreleasepool {
        shell_notes();
        return UIApplicationMain(argc, argv, nil, @"Shell");
    }
}
