// The app's own screens. Until all is set up they lead through it, one thing at a time: Steam from Valve, then what unlocks the app. On iOS 27 that is
// the app's own helper (Unlock.m), for which the iPhone is paired with the app once and a VPN app leads back to the iPhone itself; StikDebug does it
// otherwise. After that there is one screen, with the options and the button that unlocks the app and starts Steam.
#import "Unlock.h"

typedef void (^Tell)(double part);
extern bool shell_unlocked(void), valve_here(void), valve_download(Tell), windows_here(void), windows_download(Tell);
extern bool valve_pinned_here(void), valve_download_pinned(Tell);
extern void valve_forget(void);
extern NSString *valve_use(NSString *steam), *shell_start(UIWindow *, NSString *valve);
extern void shell_notes(void), shell_note(const char *fmt, ...), shell_leave_debugger(void);
extern const char *shell_last_note(void);
extern NSArray<NSString *> *own_games(void);  // OwnGames.m
extern void own_game_add(UIViewController *on, void (^said)(NSString *what, bool busy)), own_game_remove(NSString *name);
extern NSString *shell_device(void);
extern NSString *valve_local(NSString *, bool), *shell_signed_start(UIWindow *, NSString *, bool);
extern void console_show(UIViewController *, UIWindow *);
static bool signed_client(void) { return [NSBundle.mainBundle pathForResource:@"steam-build" ofType:@"txt"] != nil; }

#define SAVED NSUserDefaults.standardUserDefaults
static NSString *const STIKDEBUG_PAGE = @"https://github.com/StikDebug/StikDebug", *const VPN_PAGE = @"https://apps.apple.com/app/clash-mi/id6744321968";
static NSString *const VPN_PROFILE = @"clashmi://install-config?url=https%3A%2F%2Fraw.githubusercontent.com%2FDroid-Deck%2FDroidDeck-iOS%2Fmain%2Fapp%2Floopback.yaml&name=DroidDeck.yaml";
static NSString *const NOT_PAIRED = @"The iPhone does not know DroidDeck any more. Pair it again.";
static void open_page(NSString *url) { [UIApplication.sharedApplication openURL:[NSURL URLWithString:url] options:@{} completionHandler:nil]; }
static bool can_open(NSString *url) { return [UIApplication.sharedApplication canOpenURL:[NSURL URLWithString:url]]; }

// The screen Steam is shown on
@interface Screen : UIViewController
@end
@implementation Screen
- (UIInterfaceOrientationMask)supportedInterfaceOrientations { return UIInterfaceOrientationMaskLandscape; }
- (BOOL)prefersStatusBarHidden { return YES; }
- (BOOL)prefersHomeIndicatorAutoHidden { return YES; }
@end

// What the screens are made of

static UIColor *rgb(int c) { return [UIColor colorWithRed:(c >> 16) / 255. green:(c >> 8 & 255) / 255. blue:(c & 255) / 255. alpha:1]; }
#define BACK rgb(0x0E141B)
#define CARD rgb(0x1B232D)
#define BLUE rgb(0x1A9FFF)
#define GOOD rgb(0x4CD37F)
#define AMBER rgb(0xFFB84D)
#define SOFT rgb(0x9AA3AF)

static UILabel *text(NSString *what, CGFloat size, UIFontWeight weight, UIColor *color) {
    UILabel *l = [UILabel new];
    l.text = what; l.textColor = color; l.font = [UIFont systemFontOfSize:size weight:weight]; l.numberOfLines = 0;
    return l;
}
static UIStackView *stack(UILayoutConstraintAxis axis, CGFloat space, NSArray<UIView *> *views) {
    UIStackView *s = [[UIStackView alloc] initWithArrangedSubviews:views];
    s.axis = axis; s.spacing = space;
    if (axis == UILayoutConstraintAxisHorizontal) s.alignment = UIStackViewAlignmentCenter;
    return s;
}
static UIImageView *symbol(NSString *name, CGFloat size, UIColor *color) {
    UIImageView *v = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:name withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:size weight:UIImageSymbolWeightMedium]]];
    v.tintColor = color; v.contentMode = UIViewContentModeCenter;
    [v setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [v setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    return v;
}
static UIView *sized(UIView *v, CGFloat w, CGFloat h) {
    [v.widthAnchor constraintEqualToConstant:w].active = YES;
    if (h) [v.heightAnchor constraintEqualToConstant:h].active = YES;
    return v;
}
static UIView *logo(CGFloat size) {
    UIImageView *v = [[UIImageView alloc] initWithImage:[UIImage imageWithContentsOfFile:[NSBundle.mainBundle pathForResource:@"logo" ofType:@"png"]]];
    v.contentMode = UIViewContentModeScaleAspectFit;
    return sized(v, size, size);
}
// Rows on one surface, with a line between them
static UIView *card(NSArray<UIView *> *rows) {
    UIStackView *s = stack(UILayoutConstraintAxisVertical, 0, @[]);
    s.backgroundColor = CARD; s.layer.cornerRadius = 16; s.clipsToBounds = YES;
    for (UIView *row in rows) {
        if (row != rows.firstObject) {
            UIView *line = [UIView new], *inset = [UIView new];
            line.backgroundColor = [UIColor colorWithWhite:1 alpha:.07]; line.translatesAutoresizingMaskIntoConstraints = NO;
            [inset addSubview:line];
            [NSLayoutConstraint activateConstraints:@[[inset.heightAnchor constraintEqualToConstant:1], [line.heightAnchor constraintEqualToAnchor:inset.heightAnchor],
                [line.leadingAnchor constraintEqualToAnchor:inset.leadingAnchor constant:16], [line.trailingAnchor constraintEqualToAnchor:inset.trailingAnchor]]];
            [s addArrangedSubview:inset];
        }
        [s addArrangedSubview:row];
    }
    return s;
}
static UIStackView *row(UIView *before, NSString *title, NSString *detail, UIView *after) {
    UIStackView *words = stack(UILayoutConstraintAxisVertical, 2, @[text(title, 16, UIFontWeightRegular, UIColor.whiteColor)]);
    if (detail) [words addArrangedSubview:text(detail, 13, UIFontWeightRegular, SOFT)];
    UIStackView *s = stack(UILayoutConstraintAxisHorizontal, 14, @[words]);
    if (before) [s insertArrangedSubview:sized(before, 28, 0) atIndex:0];
    if (after) {
        [after setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [after setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [s addArrangedSubview:after];
    }
    s.layoutMarginsRelativeArrangement = YES; s.directionalLayoutMargins = NSDirectionalEdgeInsetsMake(11, 16, 11, 16);
    [s.heightAnchor constraintGreaterThanOrEqualToConstant:52].active = YES;
    return s;
}
static UIView *step(int number, NSString *title, NSString *detail, bool done) {
    return row(symbol(done ? @"checkmark.circle.fill" : [NSString stringWithFormat:@"%d.circle.fill", number], 22, done ? GOOD : BLUE), title, detail, nil);
}
static UISwitch *toggle(NSString *key) {
    UISwitch *s = [UISwitch new];
    s.on = [SAVED boolForKey:key]; s.onTintColor = BLUE;
    __weak UISwitch *me = s;
    [s addAction:[UIAction actionWithHandler:^(UIAction *a) { [SAVED setBool:me.on forKey:key]; }] forControlEvents:UIControlEventValueChanged];
    return s;
}
static UIButton *menu(NSArray<UIMenuElement *> *children) {
    UIButtonConfiguration *look = UIButtonConfiguration.plainButtonConfiguration;
    look.baseForegroundColor = SOFT; look.contentInsets = NSDirectionalEdgeInsetsMake(6, 0, 6, 0);
    UIButton *b = [UIButton buttonWithConfiguration:look primaryAction:nil];
    b.menu = [UIMenu menuWithTitle:@"" children:children];
    b.showsMenuAsPrimaryAction = YES; b.changesSelectionAsPrimaryAction = YES;
    return b;
}
static UIButton *pick(NSString *key, NSArray<NSString *> *names, NSArray<NSNumber *> *values) {
    NSMutableArray *all = [NSMutableArray new];
    for (NSUInteger i = 0; i < names.count; i++) {
        UIAction *a = [UIAction actionWithTitle:names[i] image:nil identifier:nil handler:^(UIAction *x) { [SAVED setFloat:values[i].floatValue forKey:key]; }];
        a.state = fabsf([SAVED floatForKey:key] - values[i].floatValue) < .01 ? UIMenuElementStateOn : UIMenuElementStateOff;
        [all addObject:a];
    }
    return menu(all);
}

typedef enum { STEAM, PAIR, VPN, STIKDEBUG, HOME, SIGNED } Page;

@interface Setup : UIViewController
@property(nonatomic) UIScrollView *scroll;
@property(nonatomic) UIStackView *content, *bottom;
@property(nonatomic) UIView *splash;
@property(nonatomic) UILabel *doing, *amount;  // what is being done while Steam starts, and how far the download is
@property(nonatomic) UIProgressView *bar;
@property(nonatomic) NSString *problem, *drawn, *copied;
@property(nonatomic) NSTimer *watch;
@property(nonatomic) int vpn;  // 1 on, 0 off, -1 not known yet
@property(nonatomic) bool busy, copying, started, starting, asking, broken, looking;
@property(nonatomic) bool signedStart, prepare, configuringJIT, downloadingSigned;
@end
@implementation Setup
// On a phone upright, as the apps it leads to are, and on an iPad however it is held. Lying down like Steam while Steam starts.
- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
    if (self.starting) return UIInterfaceOrientationMaskLandscape;
    return UIDevice.currentDevice.userInterfaceIdiom == UIUserInterfaceIdiomPad ? UIInterfaceOrientationMaskAll : UIInterfaceOrientationMaskPortrait;
}
- (BOOL)prefersStatusBarHidden { return YES; }
- (BOOL)prefersHomeIndicatorAutoHidden { return self.starting; }

// LiveContainer may not ask about StikDebug, so there it is taken to be installed, and opening it tells
- (bool)stikdebug { return in_livecontainer() || can_open(@"stikdebug://"); }
// Whether the app unlocks itself: what the player chose, or else what is set up already
- (bool)own {
    NSNumber *chosen = [SAVED objectForKey:@"unlockItself"];
    return unlock_possible() && (chosen ? chosen.boolValue : unlock_paired() || ![self stikdebug]);
}
- (void)useOwn:(bool)own {
    [SAVED setBool:own forKey:@"unlockItself"];
    self.problem = nil;
    [self refresh];
}
- (Page)page {
    if (self.downloadingSigned) return STEAM;
    Page page = [self jitPage];
    return signed_client() && !self.configuringJIT && page != HOME ? SIGNED : page;
}
- (Page)jitPage {
    if (!valve_here() || !windows_here()) return STEAM;
    if (![self own]) return [self stikdebug] ? HOME : STIKDEBUG;
    if (!unlock_paired()) return PAIR;
    return [SAVED boolForKey:@"setUp"] && (self.vpn == 1 || can_open(@"clashmi://")) ? HOME : VPN;
}

- (instancetype)init {
    if ((self = [super init])) {
        self.vpn = -1;
        NSArray *args = NSProcessInfo.processInfo.arguments;
        self.prepare = [args containsObject:@"--prepare-steam"];
        self.signedStart = self.prepare || [args containsObject:@"--signed-steam"];
        bool automatic = ![args containsObject:@"--setup"] && [SAVED boolForKey:@"startAtOnce"];
        bool signedPreference = [SAVED boolForKey:@"signedSteam"];
        if (automatic && signedPreference && signed_client() && valve_pinned_here()) self.signedStart = true;
        self.starting = !self.signedStart && automatic && !signedPreference && [self page] == HOME;
    }
    return self;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = BACK;
    self.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    self.scroll = [UIScrollView new];
    self.content = stack(UILayoutConstraintAxisVertical, 12, @[]);
    self.bottom = stack(UILayoutConstraintAxisVertical, 4, @[]);
    self.doing = text(@"Starting Steam", 15, UIFontWeightRegular, SOFT);
    UIActivityIndicatorView *turning = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
    [turning startAnimating];
    UIStackView *splash = stack(UILayoutConstraintAxisVertical, 22, @[logo(88), stack(UILayoutConstraintAxisHorizontal, 10, @[turning, self.doing])]);
    splash.alignment = UIStackViewAlignmentCenter;
    self.splash = splash;
    [self.scroll addSubview:self.content];
    for (UIView *v in @[self.scroll, self.bottom, splash]) [self.view addSubview:v];
    for (UIView *v in @[self.scroll, self.content, self.bottom, splash]) v.translatesAutoresizingMaskIntoConstraints = NO;
    UILayoutGuide *safe = self.view.safeAreaLayoutGuide, *in = self.scroll.contentLayoutGuide;
    NSLayoutConstraint *wide = [self.bottom.widthAnchor constraintEqualToAnchor:safe.widthAnchor constant:-40];
    wide.priority = UILayoutPriorityRequired - 1;
    [NSLayoutConstraint activateConstraints:@[
        [self.scroll.topAnchor constraintEqualToAnchor:safe.topAnchor], [self.scroll.bottomAnchor constraintEqualToAnchor:self.bottom.topAnchor constant:-10],
        [self.scroll.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor], [self.scroll.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [self.content.topAnchor constraintEqualToAnchor:in.topAnchor constant:16], [self.content.bottomAnchor constraintEqualToAnchor:in.bottomAnchor constant:-16],
        [in.widthAnchor constraintEqualToAnchor:self.scroll.widthAnchor],
        [self.content.centerXAnchor constraintEqualToAnchor:in.centerXAnchor], [self.content.widthAnchor constraintEqualToAnchor:self.bottom.widthAnchor],
        [self.bottom.centerXAnchor constraintEqualToAnchor:safe.centerXAnchor], [self.bottom.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor constant:-8],
        [self.bottom.widthAnchor constraintLessThanOrEqualToConstant:520], wide,
        [splash.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor], [splash.centerYAnchor constraintEqualToAnchor:self.view.centerYAnchor]]];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(again) name:UIApplicationDidBecomeActiveNotification object:nil];
    if (self.signedStart) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self start]; });
        return;
    }
    [self wait];
    [self refresh];
    if (!signed_client() && valve_here() && !windows_here()) [self download];
    else if (self.starting && !shell_unlocked()) [self ask];
}
// Steam starts as soon as something has unlocked the app, which on a development phone can be the computer.
- (void)wait {
    __block int turn = 0;
    self.watch = [NSTimer scheduledTimerWithTimeInterval:.25 repeats:YES block:^(NSTimer *t) {
        if (shell_unlocked() && valve_here() && windows_here()) [self start];
        else if (++turn % 8 == 0) [self look];
    }];
}
// Whether the VPN is on, as long as that matters here
- (void)look {
    if ([self page] == SIGNED || self.downloadingSigned) return;
    if (self.looking || self.starting || self.vpn == 1 || ![self own] || !unlock_paired() || UIApplication.sharedApplication.applicationState != UIApplicationStateActive) return;
    self.looking = true;
    unlock_look(^(int outcome) {
        self.looking = false;
        self.vpn = outcome == UNLOCK_DONE;
        if (self.vpn == 1) [SAVED setBool:YES forKey:@"setUp"];
        if (outcome == UNLOCK_NOT_PAIRED) { unlock_forget(); self.problem = NOT_PAIRED; }
        [self refresh];
    });
}
// Back from another app
- (void)again {
    if (self.signedStart) return;
    if (self.vpn == 1) self.vpn = -1;
    [self look];
    [self refresh];
    if (self.starting && !self.asking && !self.started) dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{  // from StikDebug
        if (!self.started && !self.asking && self.starting) [self stop:@"StikDebug did not unlock the app. Check that its VPN is on."];
    });
}

// Drawing

- (UIButton *)button:(NSString *)title does:(void (^)(void))does {
    UIButtonConfiguration *look = UIButtonConfiguration.filledButtonConfiguration;
    look.attributedTitle = [[NSAttributedString alloc] initWithString:title attributes:@{NSFontAttributeName: [UIFont systemFontOfSize:17 weight:UIFontWeightSemibold]}];
    look.baseBackgroundColor = BLUE; look.baseForegroundColor = UIColor.whiteColor; look.background.cornerRadius = 16; look.cornerStyle = UIButtonConfigurationCornerStyleFixed;
    UIButton *b = [UIButton buttonWithConfiguration:look primaryAction:nil];
    [b addAction:[UIAction actionWithHandler:^(UIAction *a) { does(); }] forControlEvents:UIControlEventTouchUpInside];
    [b.heightAnchor constraintEqualToConstant:54].active = YES;
    return b;
}
- (UIButton *)link:(NSString *)title does:(void (^)(void))does {
    UIButtonConfiguration *look = UIButtonConfiguration.plainButtonConfiguration;
    look.attributedTitle = [[NSAttributedString alloc] initWithString:title attributes:@{NSFontAttributeName: [UIFont systemFontOfSize:15]}];
    look.baseForegroundColor = BLUE;
    UIButton *b = [UIButton buttonWithConfiguration:look primaryAction:nil];
    [b addAction:[UIAction actionWithHandler:^(UIAction *a) { does(); }] forControlEvents:UIControlEventTouchUpInside];
    [b.heightAnchor constraintEqualToConstant:40].active = YES;
    return b;
}
- (void)add:(UIView *)v space:(CGFloat)space {
    [self.content addArrangedSubview:v];
    [self.content setCustomSpacing:space afterView:v];
}
// The head of a page: how far the player is, a picture, what is to be done and why
- (void)head:(int)number picture:(NSString *)picture title:(NSString *)title why:(NSString *)why {
    UIStackView *parts = stack(UILayoutConstraintAxisHorizontal, 6, @[]);
    int count = [self own] ? 3 : 2;
    for (int i = 0; i < count; i++) {
        UIView *part = [UIView new];
        part.backgroundColor = i <= number ? BLUE : [UIColor colorWithWhite:1 alpha:.12]; part.layer.cornerRadius = 2;
        [parts addArrangedSubview:sized(part, 34, 4)];
    }
    UIView *round = sized([UIView new], 92, 92), *image = symbol(picture, 38, BLUE);
    round.backgroundColor = [BLUE colorWithAlphaComponent:.14]; round.layer.cornerRadius = 46;
    image.translatesAutoresizingMaskIntoConstraints = NO;
    [round addSubview:image];
    [NSLayoutConstraint activateConstraints:@[[image.centerXAnchor constraintEqualToAnchor:round.centerXAnchor], [image.centerYAnchor constraintEqualToAnchor:round.centerYAnchor]]];
    UILabel *name = text(title, 28, UIFontWeightBold, UIColor.whiteColor), *reason = text(why, 16, UIFontWeightRegular, SOFT);
    name.textAlignment = reason.textAlignment = NSTextAlignmentCenter;
    for (NSArray *a in @[@[parts, @36], @[round, @22]]) {
        UIStackView *middle = stack(UILayoutConstraintAxisVertical, 0, @[a[0]]);
        middle.alignment = UIStackViewAlignmentCenter;
        [self add:middle space:[a[1] doubleValue]];
    }
    [self add:name space:10];
    [self add:reason space:28];
}
- (void)refresh {
    if (!self.isViewLoaded || self.started) return;
    self.splash.hidden = !self.starting;
    self.scroll.hidden = self.bottom.hidden = self.starting;
    Page page = [self page];
    bool vpnApp = can_open(@"clashmi://"), profile = [SAVED boolForKey:@"vpnProfile"];
    // Drawn anew only when something is different, so that an open menu stays
    NSString *now = [NSString stringWithFormat:@"%d %d %d %d %d %d %d %d %d %@ %@ %@", page, self.busy, vpnApp, profile, self.vpn, [self own], [self stikdebug], self.broken, self.copying, self.problem, self.copied, own_games()];
    if ([now isEqual:self.drawn]) return;
    self.drawn = now;
    for (UIStackView *s in @[self.content, self.bottom]) for (UIView *v in s.arrangedSubviews) [v removeFromSuperview];
    if (page == SIGNED) {
        [self drawHeader];
        [self drawSigned];
        [self add:card(@[row(nil, @"Start Steam when the app opens", @"Uses your last launch choice", toggle(@"startAtOnce"))]) space:12];
        [self.bottom addArrangedSubview:[self button:@"Set up JIT" does:^{ self.configuringJIT = true; self.problem = nil; [self refresh]; }]];
    } else if (page == STEAM) [self drawSteam];
    else if (page == PAIR) [self drawPair];
    else if (page == VPN) [self drawVPN:vpnApp profile:profile];
    else if (page == STIKDEBUG) [self drawStikDebug];
    else [self drawHome];
    [self add:[self title:@"Experimental"] space:8];
    [self add:card(@[row(nil, @"Windows console", @"x86-64 without a JIT unlock", [self link:@"Open" does:^{ console_show(self, nil); }])]) space:12];
    if (signed_client() && !self.busy) {
        bool ready = valve_pinned_here();
        [self.bottom insertArrangedSubview:[self button:ready ? @"Start Steam without JIT" : @"Download Steam for use without JIT" does:^{
            if (!ready) { self.downloadingSigned = true; [self download]; return; }
            [SAVED setBool:YES forKey:@"signedSteam"];
            self.signedStart = true;
            [self start];
        }] atIndex:0];
    }
    if (self.problem) {
        UIView *said = card(@[row(symbol(@"exclamationmark.triangle.fill", 18, AMBER), self.problem, nil, nil)]);
        if (page == HOME) [self.content insertArrangedSubview:said atIndex:1];
        else [self.content addArrangedSubview:said];
    }
}
- (void)drawSteam {
    bool update = valve_here();
    if (self.downloadingSigned) [self head:0 picture:@"arrow.down.to.line" title:@"Get Steam" why:@"Downloading the Steam files that match this app from Valve."];
    else [self head:0 picture:@"arrow.down.to.line" title:update ? @"One moment" : @"Get Steam"
           why:update ? @"This version of DroidDeck brings a new part for Windows games." : @"Your Steam library, on your iPhone. Everything runs here: nothing is streamed."];
    if (self.busy) {
        self.bar = [UIProgressView new]; self.bar.progressTintColor = BLUE; self.bar.trackTintColor = [UIColor colorWithWhite:1 alpha:.12];
        self.amount = text(@"Starting the download", 14, UIFontWeightRegular, SOFT);
        self.amount.textAlignment = NSTextAlignmentCenter;
        [self add:self.bar space:12];
        [self add:self.amount space:12];
        return;
    }
    [self add:card(@[row(symbol(@"checkmark.seal", 20, BLUE), @"Valve's own client", @"Downloaded from Valve, 330 MB, and never changed", nil),
                     row(symbol(@"gamecontroller", 20, BLUE), @"Your Windows games", @"With the Proton that Steam downloads", nil)]) space:12];
    [self.bottom addArrangedSubview:[self button:update ? @"Try again" : @"Download Steam" does:^{ [self download]; }]];
}
- (void)drawPair {
    [self head:1 picture:@"link" title:@"Pair with this iPhone" why:signed_client() ? @"Pair once to let DroidDeck unlock itself for Windows games." : @"iOS lets Steam run only if DroidDeck may unlock itself. You do this once."];
    [self add:card(@[step(1, @"Open Settings with the button below", @"Allow the local network if iOS asks", false),
                     step(2, @"Go to Privacy & Security, then Developer Mode", nil, false),
                     step(3, @"Tap Pair with DroidDeck", @"Then come back here", false)]) space:12];
    [self.bottom addArrangedSubview:[self button:@"Open Settings" does:^{ [self pair]; }]];
    [self.bottom addArrangedSubview:[self link:@"Use StikDebug instead" does:^{ [self useOwn:false]; }]];
}
- (void)drawVPN:(bool)app profile:(bool)profile {
    [self head:2 picture:@"arrow.trianglehead.2.clockwise.rotate.90" title:@"Turn on the VPN" why:@"iOS takes the unlock only from outside the iPhone. A free VPN app leads there and straight back. The rest of your traffic goes its usual way."];
    [self add:card(@[step(1, @"Install Clash Mi", @"Free, from the App Store", app),
                     step(2, @"Add the DroidDeck profile", @"In Clash Mi, tap ✓ at the top right to save it", app && profile),
                     step(3, @"Select DroidDeck.yaml and connect", @"Allow the VPN, then come back here", false)]) space:12];
    [self.bottom addArrangedSubview:[self button:!app ? @"Get Clash Mi" : !profile ? @"Add the profile" : @"Open Clash Mi" does:^{
        if (!app) open_page(VPN_PAGE);
        else if (!profile) [self addProfile];
        else open_page(@"clashmi://connect");
    }]];
    [self.bottom addArrangedSubview:app && profile ? [self link:@"Add the profile again" does:^{ [self addProfile]; }]
                                                   : [self link:@"Use StikDebug instead" does:^{ [self useOwn:false]; }]];
}
- (void)drawStikDebug {
    [self head:1 picture:@"lock.open" title:@"Install StikDebug" why:signed_client() ? @"StikDebug unlocks DroidDeck at each start so it can run Windows games." : @"iOS lets Steam run only if something unlocks DroidDeck. StikDebug, a free app, does it at every start."];
    [self add:card(@[step(1, @"Install StikDebug", @"Its page explains how", false), step(2, @"Set it up, with its VPN", nil, false), step(3, @"Come back here", nil, false)]) space:12];
    [self.bottom addArrangedSubview:[self button:@"Get StikDebug" does:^{ open_page(STIKDEBUG_PAGE); }]];
    if (unlock_possible()) [self.bottom addArrangedSubview:[self link:@"Set up without StikDebug" does:^{ [self useOwn:true]; }]];
}
- (UIView *)title:(NSString *)title {
    UIStackView *s = stack(UILayoutConstraintAxisVertical, 0, @[text(title, 14, UIFontWeightSemibold, SOFT)]);
    s.layoutMarginsRelativeArrangement = YES; s.directionalLayoutMargins = NSDirectionalEdgeInsetsMake(12, 16, 0, 16);
    return s;
}
- (void)drawHeader {
    NSString *version = NSBundle.mainBundle.infoDictionary[@"CFBundleShortVersionString"];
    [self add:stack(UILayoutConstraintAxisHorizontal, 14, @[logo(52), stack(UILayoutConstraintAxisVertical, 1, @[text(@"DroidDeck", 26, UIFontWeightBold, UIColor.whiteColor),
        text([@"Version " stringByAppendingString:version], 13, UIFontWeightRegular, SOFT)])]) space:20];
}
- (void)drawHome {
    [self drawHeader];
    bool own = [self own], off = own && self.vpn == 0;
    UIView *state = !own ? row(symbol(@"lock.open", 20, BLUE), @"StikDebug unlocks the app", @"Its VPN has to be on", nil)
        : off ? row(symbol(@"exclamationmark.circle.fill", 20, AMBER), @"The VPN is off", @"Turn it on in Clash Mi, with the DroidDeck profile.", nil)
        : self.vpn == 1 ? row(symbol(@"checkmark.circle.fill", 20, GOOD), @"Ready", @"The VPN is on", nil)
        : row(symbol(@"circle.dotted", 20, SOFT), @"Looking for the VPN", nil, nil);
    if (signed_client()) [self drawSigned];
    [self add:card(@[state]) space:12];

    [self drawSettings:own off:off];
}
- (void)drawSigned {
    BOOL wine = [NSBundle.mainBundle pathForResource:@"wine" ofType:@"zip" inDirectory:@"WebGame"] != nil;
    NSString *detail = wine ? @"Browse your library and try supported Windows games without JIT. Game saves stay on this iPhone."
                            : @"Browse your library without JIT. Windows games still need the unlock.";
    [self add:card(@[row(symbol(@"checkmark.circle.fill", 20, GOOD), @"Steam is signed", detail, nil)]) space:12];
}
- (void)drawSettings:(bool)own off:(bool)off {
    [self add:[self title:@"Start"] space:8];
    NSMutableArray *start = [NSMutableArray arrayWithObject:row(nil, @"Start Steam when the app opens", @"To undo it in Steam, hold the controller button at the top", toggle(@"startAtOnce"))];
    if (unlock_possible()) {
        UIAction *(^way)(NSString *, bool) = ^(NSString *name, bool yes) {
            UIAction *a = [UIAction actionWithTitle:name image:nil identifier:nil handler:^(UIAction *x) { [self useOwn:yes]; }];
            a.state = yes == own ? UIMenuElementStateOn : UIMenuElementStateOff;
            return a;
        };
        [start addObject:row(nil, @"Unlocked by", nil, menu(@[way(@"DroidDeck", true), way(@"StikDebug", false)]))];
    }
    [self add:card(start) space:12];

    [self add:[self title:@"Windows games that are not from Steam"] space:8];
    NSMutableArray *games = [NSMutableArray new];
    for (NSString *name in own_games()) {
        UIButton *off = [self link:@"Remove" does:^{}];
        UIButtonConfiguration *look = off.configuration; look.contentInsets = NSDirectionalEdgeInsetsZero; off.configuration = look;
        UIAction *sure = [UIAction actionWithTitle:@"Delete the game and its files" image:nil identifier:nil handler:^(UIAction *a) { own_game_remove(name); [self refresh]; }];
        sure.attributes = UIMenuElementAttributesDestructive;
        off.menu = [UIMenu menuWithChildren:@[sure]]; off.showsMenuAsPrimaryAction = YES;
        [games addObject:row(nil, name, nil, off)];
    }
    UIButton *more = [self link:@"Choose" does:^{ own_game_add(self, ^(NSString *what, bool busy) { self.copied = what; self.copying = busy; [self refresh]; }); }];
    UIButtonConfiguration *look = more.configuration; look.contentInsets = NSDirectionalEdgeInsetsZero; more.configuration = look;
    more.enabled = !self.copying;
    [games addObject:row(nil, @"Add a game", self.copied ?: @"Its folder, from the Files app", more)];
    [self add:card(games) space:12];

    [self add:[self title:@"On-screen controls"] space:8];
    [self add:card(@[row(nil, @"Size", nil, pick(@"controlsSize", @[@"Small", @"Medium", @"Large"], @[@.85, @1, @1.15])),
                     row(nil, @"Visibility", nil, pick(@"controlsAlpha", @[@"Faint", @"Medium", @"Strong"], @[@.35, @.6, @.9])),
                     row(nil, @"Right trackpad instead of stick", nil, toggle(@"controlsTrackpad")), row(nil, @"Back buttons", nil, toggle(@"controlsBack")),
                     row(nil, @"Vibrate when touched", nil, toggle(@"controlsTap")), row(nil, @"Rumble", nil, toggle(@"controlsRumble"))]) space:12];

    [self add:[self title:@"Help"] space:8];
    UIButton *share = [self link:@"Share" does:^{ [self shareLog]; }];
    UIButton *anew = [self link:@"Reset" does:^{}];
    for (UIButton *b in @[share, anew]) { UIButtonConfiguration *look = b.configuration; look.contentInsets = NSDirectionalEdgeInsetsZero; b.configuration = look; }
    UIAction *unlocking = [UIAction actionWithTitle:@"Unlocking" image:nil identifier:nil handler:^(UIAction *a) { [self reset:false]; }];
    UIAction *all = [UIAction actionWithTitle:@"Unlocking, and download Steam again" image:nil identifier:nil handler:^(UIAction *a) { [self reset:true]; }];
    all.attributes = unlocking.attributes = UIMenuElementAttributesDestructive;
    anew.menu = [UIMenu menuWithTitle:@"Your login, games and saves stay." children:@[unlocking, all]];
    anew.showsMenuAsPrimaryAction = YES;
    [self add:card(@[row(nil, @"Log of the last start", @"Without your login name", share), row(nil, @"Set up again", nil, anew)]) space:12];

    if (self.broken) return;
    [self.bottom addArrangedSubview:[self button:off ? @"Turn on the VPN" : signed_client() ? @"Start Steam with JIT" : @"Start Steam" does:^{
        if (off) open_page(@"clashmi://connect");
        else { [SAVED setBool:NO forKey:@"signedSteam"]; self.problem = nil; [self go:true]; [self ask]; }
    }]];
    if (off) [self.bottom addArrangedSubview:[self link:@"Add the profile again" does:^{ [self addProfile]; }]];
}

// Doing

- (void)go:(bool)starting {
    self.starting = starting;
    self.doing.text = @"Starting Steam";
    [self refresh];
    [self setNeedsUpdateOfSupportedInterfaceOrientations];
}
- (void)stop:(NSString *)problem {
    self.problem = problem;
    [self go:false];
}
- (void)reset:(bool)steam {
    unlock_forget();
    for (NSString *key in @[@"setUp", @"vpnProfile", @"unlockItself", @"startAtOnce", @"signedSteam"]) [SAVED removeObjectForKey:key];
    if (steam) valve_forget();
    self.vpn = -1;
    self.problem = nil;
    [self refresh];
}
- (void)addProfile { [SAVED setBool:YES forKey:@"vpnProfile"]; open_page(VPN_PROFILE); }
- (void)pair {
    pair_begin(^{ open_page(@"App-prefs:"); }, ^(NSString *problem) {
        self.problem = problem;
        [self refresh];
    });
}
// The app's own helper
- (void)askHelper {
    if (self.asking) return;
    self.asking = true;
    unlock_ask(^(int outcome) {
        if (outcome < 0) { self.doing.text = @"Downloading Apple's developer image (20 MB)"; return; }
        self.asking = false;
        shell_note("unlock: %d", outcome);
        if (outcome == UNLOCK_DONE) return;
        if (outcome == UNLOCK_NOT_REACHED) self.vpn = 0;
        if (outcome == UNLOCK_NOT_PAIRED) unlock_forget();
        [self stop:outcome == UNLOCK_NOT_PAIRED ? NOT_PAIRED
            : outcome == UNLOCK_NEEDS_IMAGE ? @"Apple's developer image could not be downloaded. Check the internet connection."
            : outcome == UNLOCK_FAILED ? [NSString stringWithFormat:@"The app could not unlock itself.\n%s", shell_last_note()] : nil];
    });
}
- (void)download {
    if (self.busy) return;
    self.busy = true;
    self.problem = nil;
    [self refresh];
    UIApplication.sharedApplication.idleTimerDisabled = YES;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        const double wine = windows_here() ? 0 : valve_here() ? 1 : .14;  // its part of all that is to come
        Tell tell = ^(double part) { dispatch_async(dispatch_get_main_queue(), ^{
            [self.bar setProgress:part animated:YES];
            self.amount.text = part < .999 ? [NSString stringWithFormat:@"Downloading, %.0f%%", part * 100] : @"Unpacking";
        }); };
        bool windows = self.downloadingSigned || windows_here() || windows_download(^(double part) { tell(part * wine); });
        bool steam = self.downloadingSigned ? valve_download_pinned(tell) : valve_here() || (windows && valve_download(^(double part) { tell(wine + part * (1 - wine)); }));
        dispatch_async(dispatch_get_main_queue(), ^{
            if (self.downloadingSigned) {
                self.configuringJIT = false;
                self.downloadingSigned = false;
            }
            self.busy = false;
            UIApplication.sharedApplication.idleTimerDisabled = NO;
            self.problem = !windows ? @"Wine could not be downloaded. Check the internet connection and the free space, and try again."
                : !steam ? @"Steam could not be downloaded. Check the internet connection and try again; what is there already is kept." : nil;
            [self refresh];
        });
    });
}
// StikDebug gets the script with the request, so nothing has to be set up in it. It comes back to this app by itself.
- (void)ask {
    if ([self own]) { [self askHelper]; return; }
    NSData *script = [NSData dataWithContentsOfFile:[NSBundle.mainBundle pathForResource:@"unlock" ofType:@"js"]];
    NSString *code = [[[script base64EncodedStringWithOptions:0] stringByReplacingOccurrencesOfString:@"+" withString:@"-"] stringByReplacingOccurrencesOfString:@"/" withString:@"_"];
    code = [code stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"="]];
    NSURL *url = [NSURL URLWithString:[NSString stringWithFormat:@"stikdebug://enable-jit?bundle-id=%@&pid=%d&script-name=DroidDeck&script-data=%@", NSBundle.mainBundle.bundleIdentifier, getpid(), code]];
    self.doing.text = @"Waiting for StikDebug";
    [UIApplication.sharedApplication openURL:url options:@{} completionHandler:^(BOOL opened) {
        if (!opened) [self stop:@"StikDebug did not open."];
    }];
}
- (void)start {
    if (self.started || self.busy) return;
    if (!self.starting) [self go:true];
    self.started = true;
    [self.watch invalidate];
    NSString *steam = [NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES)[0] stringByAppendingPathComponent:@"home/Steam"];
    dispatch_async(dispatch_get_main_queue(), ^{  // after this screen has been drawn
        NSString *valve = self.signedStart ? valve_local(steam, self.prepare) : valve_use(steam);
        if (valve) [self startSteam:valve in:self.view.window tries:20];
        else [self failed:self.signedStart ? @"This build needs its matching Steam files. Prepare Steam again and sign a new build." : @"Steam's files could not be put in place. There may be too little space." in:self.view.window];
    });
}
// Steam takes its size from the window, so it waits until that lies down.
- (void)startSteam:(NSString *)valve in:(UIWindow *)w tries:(int)tries {
    if (w.bounds.size.height > w.bounds.size.width && tries) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 10), dispatch_get_main_queue(), ^{ [self startSteam:valve in:w tries:tries - 1]; });
        return;
    }
    UIViewController *plain = [Screen new];
    plain.view.backgroundColor = BACK;
    w.rootViewController = plain;
    NSString *problem = self.signedStart ? shell_signed_start(w, valve, self.prepare) : shell_start(w, valve);
    if (problem) shell_note("start failed: %s", problem.UTF8String);
    if (problem) [self failed:problem in:w];
}
// What went wrong, for the player and for whoever is asked about it. StikDebug lets go of the app, so that it can be asked again.
- (void)failed:(NSString *)problem in:(UIWindow *)w {
    NSString *detail = [NSString stringWithFormat:@"%s", shell_last_note()];
    shell_note("%s", problem.UTF8String);
    w.rootViewController = self;
    if (!self.signedStart) shell_leave_debugger();
    self.signedStart = false;
    self.prepare = false;
    self.started = false;
    self.broken = shell_unlocked();
    [self stop:[NSString stringWithFormat:@"%@%@\n\nDroidDeck %@ on %@\n%@", problem, self.broken ? @" Close the app and open it again." : @"",
                NSBundle.mainBundle.infoDictionary[@"CFBundleShortVersionString"], shell_device(), detail]];
    if (!self.broken) [self wait];
}
- (void)shareLog {
    NSURL *log = [NSFileManager.defaultManager URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask][0];
    NSMutableArray *files = [NSMutableArray new];
    for (NSString *name in @[@"shell-before.log", @"shell.log"]) {
        NSURL *file = [log URLByAppendingPathComponent:name];
        if ([file checkResourceIsReachableAndReturnError:nil]) [files addObject:file];
    }
    UIActivityViewController *a = [[UIActivityViewController alloc] initWithActivityItems:files applicationActivities:nil];
    a.popoverPresentationController.sourceView = self.view;
    a.popoverPresentationController.sourceRect = CGRectMake(CGRectGetMidX(self.view.bounds), CGRectGetMidY(self.view.bounds), 1, 1);
    a.popoverPresentationController.permittedArrowDirections = 0;
    [self presentViewController:a animated:YES completion:nil];
}
@end

@interface Shell : UIResponder <UIApplicationDelegate>
@property(nonatomic) UIWindow *window;
@end
@implementation Shell
- (BOOL)application:(UIApplication *)a didFinishLaunchingWithOptions:(NSDictionary *)o {
    [SAVED registerDefaults:@{@"controlsInGames": @YES, @"controlsInSteam": @NO, @"controlsSize": @1, @"controlsAlpha": @.6, @"controlsTap": @YES, @"controlsRumble": @YES}];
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
