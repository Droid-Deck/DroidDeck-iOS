// The app's first screen. It gets Steam from Valve, unpacks Wine, unlocks the app, and starts Steam. On iOS 27 the app's own helper unlocks it (Unlock.m),
// for which the iPhone is paired with the app once and a VPN app leads back to the iPhone itself; StikDebug does it otherwise.
// After the first time this screen only passes by: the app is unlocked at once, and Steam starts when that is done.
#import "Unlock.h"

typedef void (^Tell)(double part);
extern bool shell_unlocked(void), valve_here(void), valve_download(Tell), windows_here(void), windows_install(void);
extern NSString *valve_use(NSString *steam), *shell_start(UIWindow *, NSString *valve);
extern void shell_notes(void), shell_note(const char *fmt, ...), shell_leave_debugger(void);
extern const char *shell_last_note(void);
extern NSString *shell_device(void);

#define SAVED NSUserDefaults.standardUserDefaults
static NSString *const STIKDEBUG_PAGE = @"https://github.com/StikDebug/StikDebug", *const VPN_PAGE = @"https://apps.apple.com/app/clash-mi/id6744321968";
static NSString *const VPN_PROFILE = @"clashmi://install-config?url=https%3A%2F%2Fraw.githubusercontent.com%2FDroid-Deck%2FDroidDeck-iOS%2Fmain%2Fapp%2Floopback.yaml&name=DroidDeck.yaml";
static void open_page(NSString *url) { [UIApplication.sharedApplication openURL:[NSURL URLWithString:url] options:@{} completionHandler:nil]; }
static bool can_open(NSString *url) { return [UIApplication.sharedApplication canOpenURL:[NSURL URLWithString:url]]; }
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
@property(nonatomic) UIButton *main, *profile, *other, *share;
@property(nonatomic) UILabel *problem;
@property(nonatomic) NSTimer *watch;
@property(nonatomic) UIStackView *left, *right, *all;
@property(nonatomic) NSArray<NSLayoutConstraint *> *beside;
@property(nonatomic) bool busy, started, asking, noVPN, passing;
@end
@implementation Setup
// Upright while there is something to do here, like the apps it leads to. When it only passes by it lies down already, as Steam does.
- (UIInterfaceOrientationMask)supportedInterfaceOrientations { return self.passing ? UIInterfaceOrientationMaskLandscape : UIInterfaceOrientationMaskPortrait; }
- (instancetype)init {
    if ((self = [super init])) self.passing = valve_here() && windows_here() && [SAVED boolForKey:@"unlockedBefore"] && ([self own] ? unlock_paired() : [self stikdebug]);
    return self;
}
- (void)viewWillLayoutSubviews {
    [super viewWillLayoutSubviews];
    bool upright = self.view.bounds.size.height > self.view.bounds.size.width;
    if (upright == (self.all.axis == UILayoutConstraintAxisVertical)) return;
    [NSLayoutConstraint deactivateConstraints:self.beside];
    self.all.axis = upright ? UILayoutConstraintAxisVertical : UILayoutConstraintAxisHorizontal;
    self.all.alignment = upright ? UIStackViewAlignmentFill : UIStackViewAlignmentCenter;
    if (upright) [self.right insertArrangedSubview:self.main atIndex:[self.right.arrangedSubviews indexOfObject:self.problem] + 1];
    else { [self.left addArrangedSubview:self.main]; [NSLayoutConstraint activateConstraints:self.beside]; }
}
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
    UIStackView *left = self.left = [[UIStackView alloc] initWithArrangedSubviews:@[logo, name, what, self.main]];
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
    self.other = [UIButton buttonWithConfiguration:UIButtonConfiguration.plainButtonConfiguration primaryAction:nil];
    [self.other addTarget:self action:@selector(change) forControlEvents:UIControlEventTouchUpInside];
    self.other.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeading;
    self.profile = [UIButton buttonWithConfiguration:UIButtonConfiguration.plainButtonConfiguration primaryAction:nil];
    [self.profile setTitle:@"Add the DroidDeck profile again" forState:UIControlStateNormal];
    [self.profile addTarget:self action:@selector(addProfile) forControlEvents:UIControlEventTouchUpInside];
    self.profile.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeading;
    UIStackView *right = self.right = [[UIStackView alloc] initWithArrangedSubviews:@[self.steam, self.unlock, self.problem, self.share, self.profile, self.other]];
    right.axis = UILayoutConstraintAxisVertical; right.spacing = 10;

    UIStackView *all = self.all = [[UIStackView alloc] initWithArrangedSubviews:@[left, right]];
    all.spacing = 36; all.alignment = UIStackViewAlignmentCenter; all.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:all];
    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    NSLayoutConstraint *wide = [all.widthAnchor constraintEqualToAnchor:safe.widthAnchor constant:-32];
    wide.priority = UILayoutPriorityRequired - 1;
    self.beside = @[[left.widthAnchor constraintEqualToAnchor:all.widthAnchor multiplier:.38], [self.main.widthAnchor constraintEqualToAnchor:left.widthAnchor]];
    [NSLayoutConstraint activateConstraints:self.beside];
    [NSLayoutConstraint activateConstraints:@[
        [logo.widthAnchor constraintEqualToConstant:64], [logo.heightAnchor constraintEqualToConstant:64],
        [all.centerXAnchor constraintEqualToAnchor:safe.centerXAnchor], [all.centerYAnchor constraintEqualToAnchor:safe.centerYAnchor],
        [all.widthAnchor constraintLessThanOrEqualToConstant:860], wide]];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(again) name:UIApplicationDidBecomeActiveNotification object:nil];
    [self wait];
    [self refresh];
    if (valve_here() && !windows_here()) [self download];  // a new version of the app
    else if (!shell_unlocked() && valve_here() && [SAVED boolForKey:@"unlockedBefore"] && ([self own] ? unlock_paired() : [self stikdebug])) [self ask];
}
- (void)wait {
    self.watch = [NSTimer scheduledTimerWithTimeInterval:.25 repeats:YES block:^(NSTimer *t) { if (shell_unlocked() && valve_here() && windows_here()) [self start]; }];
}
- (bool)stikdebug { return can_open(@"stikdebug://"); }
// Whether the app unlocks itself: what the player chose, or else what is set up already
- (bool)own {
    NSNumber *chosen = [SAVED objectForKey:@"unlockItself"];
    return unlock_possible() && (chosen ? chosen.boolValue : unlock_paired() || ![self stikdebug]);
}
- (void)change {
    [SAVED setBool:![self own] forKey:@"unlockItself"];
    self.problem.text = nil; self.noVPN = false;
    [self refresh];
}
- (void)title:(NSString *)title of:(UIButton *)b { UIButtonConfiguration *c = b.configuration; c.title = title; b.configuration = c; b.hidden = !title; }
- (void)refresh {
    if (self.busy || self.started || self.asking) return;
    bool steam = valve_here(), here = [self stikdebug];
    [self.steam show:steam ? @"Ready" : @"Valve's own client, downloaded from Valve (330 MB)" done:steam];
    self.other.hidden = !steam || !unlock_possible();
    self.profile.hidden = !steam || ![self own] || !unlock_paired() || !self.noVPN || !can_open(@"clashmi://") || ![SAVED boolForKey:@"vpnProfile"];
    [self.other setTitle:[self own] ? @"Use StikDebug instead" : @"Unlock without StikDebug" forState:UIControlStateNormal];
    if ([self own]) {
        bool paired = unlock_paired(), vpn = can_open(@"clashmi://");
        [self.unlock show:!paired ? @"Steam and Wine bring code of their own, which iOS allows once DroidDeck may unlock itself. Pair it once: in Settings, open Privacy & Security, then Developer "
                                     "Mode, and tap Pair with DroidDeck."
                         : self.noVPN ? vpn ? @"Turn on the VPN in Clash Mi with the DroidDeck profile, then come back. It leads from this iPhone to itself."
                                            : @"One more app is needed: Clash Mi, a free VPN app. With the DroidDeck profile it leads from this iPhone to itself."
                         : @"DroidDeck unlocks itself at every start. The VPN in Clash Mi has to be on for that." done:false];
        [self title:!steam ? @"Download" : !paired ? @"Open Settings" : !self.noVPN ? @"Unlock and play" : !vpn ? @"Get Clash Mi"
                   : [SAVED boolForKey:@"vpnProfile"] ? @"Open Clash Mi" : @"Add the profile" of:self.main];
        return;
    }
    [self.unlock show:here ? @"Steam and Wine bring code of their own. iOS allows that when StikDebug unlocks this app, at every start."
                           : @"iOS lets an app run code it downloaded only with the help of StikDebug, a free app. Install it and turn on its loopback VPN, then come back." done:false];
    [self title:!steam ? @"Download" : here ? @"Unlock and play" : @"Get StikDebug" of:self.main];
}
- (void)next {
    self.problem.text = nil; self.share.hidden = YES;
    if (!valve_here() || !windows_here()) [self download];
    else if ([self own]) {
        if (!unlock_paired()) [self pair];
        else if (!self.noVPN) [self ask];
        else if (!can_open(@"clashmi://")) open_page(VPN_PAGE);
        else if ([SAVED boolForKey:@"vpnProfile"]) open_page(@"clashmi://connect");
        else [self addProfile];
    }
    else if ([self stikdebug]) [self ask];
    else open_page(STIKDEBUG_PAGE);
}
- (void)addProfile { [SAVED setBool:YES forKey:@"vpnProfile"]; open_page(VPN_PROFILE); }
- (void)pair {
    pair_begin(^{ open_page(@"App-prefs:"); }, ^(NSString *problem) {
        self.problem.text = problem;
        [self refresh];
        if (!problem && UIApplication.sharedApplication.applicationState == UIApplicationStateActive) [self ask];
    });
}
// Back from another app, such as the one with the VPN
- (void)again {
    [self refresh];
    if ([self own] && self.noVPN && !self.asking && can_open(@"clashmi://")) [self ask];
}
// The app's own helper
- (void)askHelper {
    if (self.asking) return;
    self.asking = true;
    self.unlock.detail.text = @"Unlocking"; self.problem.text = nil;
    unlock_ask(^(int outcome) {
        if (outcome < 0) { self.unlock.detail.text = @"Downloading Apple's developer image (20 MB)"; return; }
        self.asking = false;
        shell_note("unlock: %d", outcome);
        self.noVPN = outcome == UNLOCK_NOT_REACHED;
        if (outcome == UNLOCK_DONE) return;
        self.passing = false;
        [self setNeedsUpdateOfSupportedInterfaceOrientations];
        if (outcome == UNLOCK_NOT_PAIRED) unlock_forget();
        self.problem.text = outcome == UNLOCK_NOT_PAIRED ? @"The iPhone does not know DroidDeck any more, as after a change of its passcode. Pair it again."
            : outcome == UNLOCK_NEEDS_IMAGE ? @"Apple's developer image could not be downloaded. Check the internet connection and try again."
            : outcome == UNLOCK_FAILED ? [NSString stringWithFormat:@"The app could not unlock itself.\n%s", shell_last_note()] : nil;
        self.share.hidden = outcome != UNLOCK_FAILED;
        [self refresh];
    });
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
    if ([self own]) { [self askHelper]; return; }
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
            [plain setNeedsUpdateOfSupportedInterfaceOrientations];
            [self startSteam:valve in:w tries:20];
        }
        else [self failed:problem in:w];
    });
}
// Steam takes its size from the window, so it waits until that lies down.
- (void)startSteam:(NSString *)valve in:(UIWindow *)w tries:(int)tries {
    if (w.bounds.size.height > w.bounds.size.width && tries) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 10), dispatch_get_main_queue(), ^{ [self startSteam:valve in:w tries:tries - 1]; });
        return;
    }
    NSString *problem = shell_start(w, valve);
    if (problem) [self failed:problem in:w];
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
