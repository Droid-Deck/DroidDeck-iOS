// The app's controller: the controls on the screen, real controllers, and the button that shows and hides the controls.
// They are in a window of their own above Steam and games, which lets every touch through that is not on a control.
#import <dlfcn.h>
#import <CoreHaptics/CoreHaptics.h>
#import <GameController/GameController.h>
#import <UIKit/UIKit.h>
#include <pthread.h>
#include "../wine/Pads.h"

#define EX __attribute__((visibility("default")))
#define SAVED NSUserDefaults.standardUserDefaults

// The state

static Pad on_screen, together;  // as it is, and as its readers know it
static Pad real;                 // a real controller, for a game that Steam makes no controller for
static unsigned changes = 1;
static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t changed = PTHREAD_COND_INITIALIZER;
static void (*show_game)(int state);  // set while a game runs
static bool game_shown;
extern void cef_host_compose(int state);  // CefHost.m
extern void steam_page_run(const char *script);  // CefHost.m

// The reader can miss a release or a whole game. Track ownership at the transition.
static bool game_input;
static Pad held;
// A real stick rests near its middle, not at it: these are XInput's dead zones.
static bool rests(int16_t x, int16_t y) { return abs(x) < 7849 && abs(y) < 7849; }
static void release_neutral(Pad p) {
    held.low &= p.low;
    held.high &= p.high;
    if (rests(p.lx, p.ly)) held.lx = held.ly = 0;
    if (rests(p.rx, p.ry)) held.rx = held.ry = 0;
    if (p.lt < 3855) held.lt = 0;
    if (p.rt < 3855) held.rt = 0;
}
static void transfer_input(bool game) {
    pthread_mutex_lock(&lock);
    if (game_input != game) {
        game_input = game;
        held = together;
        held.low &= ~PAD_STEAM;
        held.high &= ~PAD_HIGH_QUICK;
        release_neutral(together);
        changes++;
        pthread_cond_broadcast(&changed);
    }
    pthread_mutex_unlock(&lock);
}

static int16_t larger(int16_t a, int16_t b) { return abs(a) > abs(b) ? a : b; }
static void publish(void) {
    pthread_mutex_lock(&lock);
    if (memcmp(&on_screen, &together, sizeof together)) { together = on_screen; release_neutral(together); changes++; pthread_cond_broadcast(&changed); }
    pthread_mutex_unlock(&lock);
}
static unsigned read_for(Pad *now, bool direct) {
    pthread_mutex_lock(&lock);
    *now = together;
    unsigned n = changes;
    if (direct && game_input) {
        *now = (Pad){.low = together.low & PAD_STEAM, .high = together.high & PAD_HIGH_QUICK};
    } else {
        now->low &= ~held.low;
        now->high &= ~held.high;
        if (held.lx || held.ly) now->lx = now->ly = 0;
        if (held.rx || held.ry) now->rx = now->ry = 0;
        if (held.lt) now->lt = 0;
        if (held.rt) now->rt = 0;
        if (held.low & PAD_LEFT_TOUCH) now->left_x = now->left_y = 0;
        if (held.low & PAD_RIGHT_TOUCH) now->right_x = now->right_y = 0;
    }
    pthread_mutex_unlock(&lock);
    return n;
}
EX unsigned pad_read(Pad *now) {
    unsigned n = read_for(now, false);
    pthread_mutex_lock(&lock);
    Pad r = real;
    pthread_mutex_unlock(&lock);
    now->low |= r.low;
    now->lx = larger(now->lx, r.lx); now->ly = larger(now->ly, r.ly); now->rx = larger(now->rx, r.rx); now->ry = larger(now->ry, r.ry);
    now->lt = MAX(now->lt, r.lt); now->rt = MAX(now->rt, r.rt);
    return n;
}
// Keep forwarding non-held inputs to Steam even in keyboard-only layouts.
EX unsigned pad_read_steam(Pad *now) {
    static int (*steams)(int, uint8_t *);
    if (!steams) steams = (int (*)(int, uint8_t *))dlsym(RTLD_DEFAULT, "steam_input_pad");
    uint8_t report[20];
    return read_for(now, !steams || steams(0, report) < 0);
}
EX unsigned pad_wait(unsigned seen, int ms) {
    struct timespec t = {ms / 1000, ms % 1000 * 1000000L};
    pthread_mutex_lock(&lock);
    if (changes == seen) pthread_cond_timedwait_relative_np(&changed, &lock, &t);
    unsigned n = changes;
    pthread_mutex_unlock(&lock);
    return n;
}

// Real controllers. Steam has them from SDL (sdl/build.sh), each as what it is.

static int16_t axis(float v) { return (int16_t)lroundf(MIN(MAX(v, -1), 1) * 32767); }
static void read_real(GCExtendedGamepad *g) {
    Pad p = {0};
    struct { GCControllerButtonInput *b; uint32_t bit; } all[] = {
        {g.buttonA, PAD_A}, {g.buttonB, PAD_B}, {g.buttonX, PAD_X}, {g.buttonY, PAD_Y}, {g.leftShoulder, PAD_L1}, {g.rightShoulder, PAD_R1},
        {g.leftTrigger, PAD_L2}, {g.rightTrigger, PAD_R2}, {g.leftThumbstickButton, PAD_L3}, {g.rightThumbstickButton, PAD_R3}, {g.dpad.up, PAD_UP},
        {g.dpad.down, PAD_DOWN}, {g.dpad.left, PAD_LEFT}, {g.dpad.right, PAD_RIGHT}, {g.buttonMenu, PAD_MENU}, {g.buttonOptions, PAD_VIEW}, {g.buttonHome, PAD_STEAM}};
    for (size_t i = 0; i < sizeof all / sizeof *all; i++) if (all[i].b.isPressed) p.low |= all[i].bit;
    p.lt = axis(g.leftTrigger.value); p.rt = axis(g.rightTrigger.value);
    p.lx = axis(g.leftThumbstick.xAxis.value); p.ly = axis(g.leftThumbstick.yAxis.value);
    p.rx = axis(g.rightThumbstick.xAxis.value); p.ry = axis(g.rightThumbstick.yAxis.value);
    pthread_mutex_lock(&lock);
    real = p;
    pthread_mutex_unlock(&lock);
}
static void follow(GCController *c) {
    GCExtendedGamepad *g = c.extendedGamepad;
    if (!g) return;
    g.buttonHome.preferredSystemGestureState = GCSystemGestureStateDisabled;
    g.buttonMenu.preferredSystemGestureState = GCSystemGestureStateDisabled;
    g.buttonOptions.preferredSystemGestureState = GCSystemGestureStateDisabled;
    g.valueChangedHandler = ^(GCExtendedGamepad *now, GCControllerElement *e) { read_real(now); };
}
static bool has_real(void) {
    for (GCController *c in GCController.controllers) if (c.extendedGamepad) return true;
    return false;
}
static UIImpactFeedbackGenerator *tap;
@interface Shaker : NSObject { @public CHHapticEngine *engine; id<CHHapticAdvancedPatternPlayer> player; bool on; }
@end
@implementation Shaker
@end
// Goes on until it is told otherwise: in the controller of the player in this place, or in the phone when that is the controls on the screen.
EX void pad_rumble(int number, uint16_t strong, uint16_t weak) {
    static int (*who)(int);
    if (!who) who = (int (*)(int))dlsym(RTLD_DEFAULT, "steam_input_number");
    int of = who ? who(number) : number;
    dispatch_async(dispatch_get_main_queue(), ^{
        static NSMapTable<id, Shaker *> *all;
        static id last[5];
        if (!all) all = [NSMapTable weakToStrongObjectsMapTable];
        id is = SAVED;  // stands for the phone
        for (GCController *c in GCController.controllers) if (c.extendedGamepad && of >= 0 && c.playerIndex == of) is = c;
        id __strong *was = &last[number + 1];
        bool still = !strong && !weak;
        if (*was && (still || *was != is)) { Shaker *s = [all objectForKey:*was]; if (s->on) [s->player stopAtTime:0 error:nil]; s->on = false; *was = nil; }
        if (still || (is == SAVED && ![SAVED boolForKey:@"controlsRumble"])) return;
        Shaker *s = [all objectForKey:is];
        if (!s) [all setObject:s = [Shaker new] forKey:is];
        if (!s->engine) {
            s->on = false; s->player = nil;
            CHHapticEngine *engine = s->engine = is == SAVED ? [[CHHapticEngine alloc] initAndReturnError:nil] : [((GCController *)is).haptics createEngineWithLocality:GCHapticsLocalityDefault];
            engine.playsHapticsOnly = YES;
            __weak Shaker *me = s;
            void (^gone)(void) = ^{ dispatch_async(dispatch_get_main_queue(), ^{ Shaker *s = me; if (s) { s->engine = nil; s->player = nil; s->on = false; } }); };
            engine.stoppedHandler = ^(CHHapticEngineStoppedReason why) { gone(); };
            engine.resetHandler = gone;
            CHHapticEvent *e = [[CHHapticEvent alloc] initWithEventType:CHHapticEventTypeHapticContinuous parameters:@[] relativeTime:0 duration:30];
            CHHapticPattern *p = [[CHHapticPattern alloc] initWithEvents:@[e] parameters:@[] error:nil];
            if ([engine startAndReturnError:nil] && p) s->player = [engine createAdvancedPlayerWithPattern:p error:nil];
            s->player.loopEnabled = YES;
        }
        *was = is;
        if (!s->on) s->on = [s->player startAtTime:0 error:nil];
        CHHapticDynamicParameter *(^set)(CHHapticDynamicParameterID, float) = ^(CHHapticDynamicParameterID what, float v) { return [[CHHapticDynamicParameter alloc] initWithParameterID:what value:v relativeTime:0]; };
        [s->player sendParameters:@[set(CHHapticDynamicParameterIDHapticIntensityControl, MAX(strong, weak * .7) / 65535),
                                 set(CHHapticDynamicParameterIDHapticSharpnessControl, weak > strong ? .3 : -.4)] atTime:0 error:nil];
    });
}

// The controls on the screen

typedef enum { BUTTON, STICK, CROSS, TRACKPAD } Kind;
@interface Control : NSObject
@property(nonatomic) Kind kind;
@property(nonatomic) uint32_t low, high;
@property(nonatomic) NSString *title;
@property(nonatomic) CGPoint at;
@property(nonatomic) CGSize size;
@property(nonatomic) bool right;  // which stick or trackpad
@property(nonatomic) UITouch *touch;
@property(nonatomic) CGPoint value;  // -1 to 1, up is positive
@property(nonatomic) bool click;     // a stick held after a double tap
@property(nonatomic) NSTimeInterval ended;
@property bool linger;  // let go, but not for long enough
@property double began;
@property(nonatomic) CAShapeLayer *shape, *knob;
@property(nonatomic) CATextLayer *text;
@end
@implementation Control
@end

@interface ControlsView : UIView
@property(nonatomic) NSMutableArray<Control *> *controls;
@property(nonatomic) UIButton *toggle, *back;
@end
static UIWindow *window;
static __weak UIViewController *steamScreen;
static ControlsView *view;

static NSString *place(void) { return show_game && game_shown ? @"controlsInGames" : @"controlsInSteam"; }
static bool keyboard;  // Steam's is open. It needs the room, and is for fingers.
static bool shown(void) { return !keyboard && [SAVED boolForKey:place()]; }

@implementation ControlsView
- (instancetype)initWithFrame:(CGRect)f {
    self = [super initWithFrame:f];
    self.multipleTouchEnabled = YES;
    self.controls = [NSMutableArray new];
    self.toggle = [self button:@"gamecontroller.fill" title:nil action:@selector(flip)];
    self.back = [self button:@"play.fill" title:@"Back to the game" action:@selector(backToGame)];
    return self;
}
- (UIButton *)button:(NSString *)image title:(NSString *)title action:(SEL)action {
    UIButtonConfiguration *c = UIButtonConfiguration.filledButtonConfiguration;
    c.image = [UIImage systemImageNamed:image withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:14]];
    c.title = title; c.imagePadding = 6; c.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    c.baseBackgroundColor = [UIColor colorWithWhite:.12 alpha:.7]; c.baseForegroundColor = [UIColor colorWithWhite:1 alpha:.85];
    c.contentInsets = NSDirectionalEdgeInsetsMake(7, 10, 7, 10);
    UIButton *b = [UIButton buttonWithConfiguration:c primaryAction:nil];
    [b addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    [self addSubview:b];
    return b;
}
- (void)flip { [SAVED setBool:!shown() forKey:place()]; [self rebuild]; }
- (void)backToGame { steam_page_run("steamPlay.resume()"); }
- (UIMenu *)options {
    UIAction *(^choice)(NSString *, NSString *, float) = ^(NSString *title, NSString *key, float value) {
        UIAction *a = [UIAction actionWithTitle:title image:nil identifier:nil handler:^(UIAction *x) { [SAVED setFloat:value forKey:key]; [self rebuild]; }];
        a.state = fabsf([SAVED floatForKey:key] - value) < .01 ? UIMenuElementStateOn : UIMenuElementStateOff;
        return a;
    };
    UIAction *(^option)(NSString *, NSString *) = ^(NSString *title, NSString *key) {
        UIAction *a = [UIAction actionWithTitle:title image:nil identifier:nil handler:^(UIAction *x) { [SAVED setBool:![SAVED boolForKey:key] forKey:key]; [self rebuild]; }];
        a.state = [SAVED boolForKey:key] ? UIMenuElementStateOn : UIMenuElementStateOff;
        return a;
    };
    extern bool shell_signed(void);
    extern void console_show(UIViewController *, UIWindow *);
    NSMutableArray *items = [NSMutableArray new];
    if (shell_signed()) [items addObject:[UIAction actionWithTitle:@"Windows console" image:[UIImage systemImageNamed:@"terminal"] identifier:nil handler:^(UIAction *a) {
        console_show(steamScreen, window);
    }]];
    [items addObjectsFromArray:@[
        [UIMenu menuWithTitle:@"Size" children:@[choice(@"Small", @"controlsSize", .85), choice(@"Medium", @"controlsSize", 1), choice(@"Large", @"controlsSize", 1.15)]],
        [UIMenu menuWithTitle:@"Visibility" children:@[choice(@"Faint", @"controlsAlpha", .35), choice(@"Medium", @"controlsAlpha", .6), choice(@"Strong", @"controlsAlpha", .9)]],
        option(@"Right trackpad instead of stick", @"controlsTrackpad"), option(@"Back buttons", @"controlsBack"), option(@"Vibrate when touched", @"controlsTap"), option(@"Rumble", @"controlsRumble"),
        [UIMenu menuWithTitle:@"" image:nil identifier:nil options:UIMenuOptionsDisplayInline children:@[option(@"Start Steam when the app opens", @"startAtOnce")]]]];
    return [UIMenu menuWithTitle:@"On-screen controls" children:items];
}
- (Control *)add:(Kind)kind title:(NSString *)title low:(uint32_t)low high:(uint32_t)high at:(CGPoint)at size:(CGSize)size {
    Control *c = [Control new];
    c.kind = kind; c.title = title; c.low = low; c.high = high; c.at = at; c.size = size;
    CGRect r = CGRectMake(at.x - size.width / 2, at.y - size.height / 2, size.width, size.height);
    c.shape = [CAShapeLayer layer];
    c.shape.fillColor = [UIColor colorWithWhite:.08 alpha:.55].CGColor;
    c.shape.strokeColor = [UIColor colorWithWhite:1 alpha:.75].CGColor;
    c.shape.lineWidth = 1.5;
    if (kind == CROSS) {
        CGFloat t = size.width / 6, h = size.width / 2;
        UIBezierPath *p = [UIBezierPath bezierPathWithRoundedRect:CGRectMake(at.x - t, at.y - h, 2 * t, 2 * h) cornerRadius:6];
        UIBezierPath *q = [UIBezierPath bezierPathWithRoundedRect:CGRectMake(at.x - h, at.y - t, 2 * h, 2 * t) cornerRadius:6];
        CGPathRef both = CGPathCreateCopyByUnioningPath(p.CGPath, q.CGPath, false);
        c.shape.path = both;
        CGPathRelease(both);
    } else c.shape.path = [UIBezierPath bezierPathWithRoundedRect:r cornerRadius:kind == TRACKPAD ? 14 : MIN(size.width, size.height) / 2].CGPath;
    [self.layer addSublayer:c.shape];
    if (kind == STICK) {
        CGFloat k = size.width * .27;
        c.knob = [CAShapeLayer layer];
        c.knob.path = [UIBezierPath bezierPathWithOvalInRect:CGRectMake(-k, -k, 2 * k, 2 * k)].CGPath;
        c.knob.fillColor = [UIColor colorWithWhite:1 alpha:.55].CGColor;
        c.knob.position = at;
        [self.layer addSublayer:c.knob];
    }
    if (title) {
        UIFont *font = [UIFont systemFontOfSize:MIN(size.height * .42, 19) weight:UIFontWeightSemibold];
        c.text = [CATextLayer layer];
        c.text.string = title; c.text.font = (__bridge CFTypeRef)font; c.text.fontSize = font.pointSize;
        c.text.alignmentMode = kCAAlignmentCenter; c.text.contentsScale = UIScreen.mainScreen.scale;
        c.text.foregroundColor = [UIColor colorWithWhite:1 alpha:.95].CGColor;
        c.text.frame = CGRectMake(r.origin.x, at.y - font.lineHeight / 2, size.width, font.lineHeight);
        [self.layer addSublayer:c.text];
    }
    c.shape.opacity = c.knob.opacity = c.text.opacity = [SAVED floatForKey:@"controlsAlpha"];
    [self.controls addObject:c];
    return c;
}
// Placed for two thumbs, measured from the corners in points. The sticks and buttons are where an Xbox controller has them.
- (void)rebuild {
    [CATransaction begin]; [CATransaction setDisableActions:YES];
    for (Control *c in self.controls) { [c.shape removeFromSuperlayer]; [c.knob removeFromSuperlayer]; [c.text removeFromSuperlayer]; }
    [self.controls removeAllObjects];
    on_screen = (Pad){0};
    publish();
    CGSize all = self.bounds.size;
    UIEdgeInsets edge = self.safeAreaInsets;
    CGFloat side = MAX(MAX(edge.left, edge.right) - 24, 10), k = [SAVED floatForKey:@"controlsSize"] * MIN(all.height / 430, 1.4), W = all.width, H = all.height;
    if (shown()) {
        CGPoint (^left)(CGFloat, CGFloat) = ^(CGFloat x, CGFloat y) { return CGPointMake(side + x * k, H - y * k); };
        CGPoint (^right)(CGFloat, CGFloat) = ^(CGFloat x, CGFloat y) { return CGPointMake(W - side - x * k, H - y * k); };
        CGSize shoulder = {74 * k, 36 * k}, round = {50 * k, 50 * k}, small = {46 * k, 28 * k}, big = {116 * k, 116 * k};
        [self add:STICK title:nil low:PAD_L3 high:0 at:left(66, 230) size:big];
        [self add:CROSS title:nil low:0 high:0 at:left(142, 100) size:CGSizeMake(112 * k, 112 * k)];
        bool trackpad = [SAVED boolForKey:@"controlsTrackpad"];
        Control *r = [self add:trackpad ? TRACKPAD : STICK title:nil low:trackpad ? PAD_RIGHT_CLICK : PAD_R3 high:0 at:right(142, 100) size:big];
        r.right = true;
        CGFloat x = 72, y = 230, d = 43;
        [self add:BUTTON title:@"A" low:PAD_A high:0 at:right(x, y - d) size:round];
        [self add:BUTTON title:@"B" low:PAD_B high:0 at:right(x - d, y) size:round];
        [self add:BUTTON title:@"X" low:PAD_X high:0 at:right(x + d, y) size:round];
        [self add:BUTTON title:@"Y" low:PAD_Y high:0 at:right(x, y + d) size:round];
        [self add:BUTTON title:@"L2" low:PAD_L2 high:0 at:left(42, 395) size:shoulder];
        [self add:BUTTON title:@"L1" low:PAD_L1 high:0 at:left(42, 340) size:shoulder];
        [self add:BUTTON title:@"R2" low:PAD_R2 high:0 at:right(42, 395) size:shoulder];
        [self add:BUTTON title:@"R1" low:PAD_R1 high:0 at:right(42, 340) size:shoulder];
        [self add:BUTTON title:@"⧉" low:PAD_VIEW high:0 at:CGPointMake(W / 2 - 92 * k, H - 24 * k) size:small];
        [self add:BUTTON title:@"STEAM" low:PAD_STEAM high:0 at:CGPointMake(W / 2 - 27 * k, H - 24 * k) size:CGSizeMake(66 * k, 28 * k)];
        [self add:BUTTON title:@"•••" low:0 high:PAD_HIGH_QUICK at:CGPointMake(W / 2 + 37 * k, H - 24 * k) size:small];
        [self add:BUTTON title:@"☰" low:PAD_MENU high:0 at:CGPointMake(W / 2 + 92 * k, H - 24 * k) size:small];
        if ([SAVED boolForKey:@"controlsBack"]) {
            [self add:BUTTON title:@"L4" low:0 high:PAD_HIGH_L4 at:left(152, 230) size:small];
            [self add:BUTTON title:@"L5" low:PAD_L5 high:0 at:left(152, 190) size:small];
            [self add:BUTTON title:@"R4" low:0 high:PAD_HIGH_R4 at:right(172, 230) size:small];
            [self add:BUTTON title:@"R5" low:PAD_R5 high:0 at:right(172, 190) size:small];
        }
    }
    [CATransaction commit];
    self.toggle.menu = [self options];
    self.toggle.alpha = shown() ? .8 : .45;
    CGSize t = [self.toggle sizeThatFits:all], b = [self.back sizeThatFits:all];
    self.toggle.frame = CGRectMake(W / 2 - t.width / 2, 6, t.width, t.height);
    self.back.hidden = !show_game || game_shown || keyboard;
    self.back.frame = CGRectMake(W / 2 + t.width / 2 + 8, 6, b.width, b.height);
    [self bringSubviewToFront:self.toggle]; [self bringSubviewToFront:self.back];
}
- (void)layoutSubviews { [super layoutSubviews]; [self rebuild]; }
- (Control *)controlAt:(CGPoint)p {
    Control *best = nil;
    CGFloat nearest = 1.25;  // a finger may be a little beside it
    for (Control *c in self.controls) {
        CGFloat x = (p.x - c.at.x) / (c.size.width / 2), y = (p.y - c.at.y) / (c.size.height / 2), d = hypot(x, y);
        if (d < nearest) { nearest = d; best = c; }
    }
    return best;
}
- (UIView *)hitTest:(CGPoint)p withEvent:(UIEvent *)e {
    for (UIButton *b in @[self.toggle, self.back]) if (!b.hidden && CGRectContainsPoint(CGRectInset(b.frame, -4, -4), p)) return b;
    return [self controlAt:p] ? self : nil;
}
- (void)update {
    Pad p = {0};
    [CATransaction begin]; [CATransaction setDisableActions:YES];
    for (Control *c in self.controls) {
        bool held = c.touch || c.linger;
        c.shape.fillColor = [UIColor colorWithWhite:held && c.kind != STICK ? 1 : .08 alpha:held && c.kind != STICK ? .45 : .55].CGColor;
        if (c.kind == BUTTON && held) { p.low |= c.low; p.high |= c.high; }
        if (c.low == PAD_L2 && held) p.lt = 32767;
        if (c.low == PAD_R2 && held) p.rt = 32767;
        if (c.kind == CROSS && held) {
            CGFloat a = fabs(c.value.x), b = fabs(c.value.y);
            if (hypot(a, b) > .2) {  // eight directions
                if (a > b * .42) p.low |= c.value.x > 0 ? PAD_RIGHT : PAD_LEFT;
                if (b > a * .42) p.low |= c.value.y > 0 ? PAD_UP : PAD_DOWN;
            }
        }
        if (c.kind == STICK) {
            c.knob.position = CGPointMake(c.at.x + c.value.x * c.size.width * .32, c.at.y - c.value.y * c.size.height * .32);
            if (c.right) { p.rx = axis(c.value.x); p.ry = axis(c.value.y); } else { p.lx = axis(c.value.x); p.ly = axis(c.value.y); }
            if (held && c.click) p.low |= c.low;
        }
        if (c.kind == TRACKPAD && held) {
            p.low |= PAD_RIGHT_TOUCH | (c.click ? c.low : 0);
            p.right_x = axis(c.value.x); p.right_y = axis(c.value.y);
        }
    }
    [CATransaction commit];
    on_screen = p;
    publish();
}
- (void)move:(Control *)c to:(CGPoint)p {
    CGFloat x = (p.x - c.at.x) / (c.size.width / 2), y = (c.at.y - p.y) / (c.size.height / 2), d = hypot(x, y);
    if (d > 1 && c.kind != TRACKPAD) { x /= d; y /= d; }
    c.value = CGPointMake(x, y);
}
- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)e {
    for (UITouch *t in touches) {
        Control *c = [self controlAt:[t locationInView:self]];
        if (!c || c.touch) continue;
        c.touch = t; c.linger = false; c.began = CACurrentMediaTime();
        c.click = t.timestamp - c.ended < .3;
        if (c.kind != BUTTON) [self move:c to:[t locationInView:self]];
        if ([SAVED boolForKey:@"controlsTap"]) [tap impactOccurredWithIntensity:.5];
    }
    [self update];
}
- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)e {
    for (Control *c in self.controls) {
        if (!c.touch || ![touches containsObject:c.touch]) continue;
        CGPoint p = [c.touch locationInView:self];
        if (c.kind != BUTTON) { [self move:c to:p]; continue; }
        Control *other = [self controlAt:p];  // a thumb may roll from one button to the next
        if (other && other != c && other.kind == BUTTON && !other.touch) { other.touch = c.touch; c.touch = nil; break; }
    }
    [self update];
}
- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)e {
    for (Control *c in self.controls) {
        if (!c.touch || ![touches containsObject:c.touch]) continue;
        c.ended = c.touch.timestamp;
        c.touch = nil;
        // Games look at the controller once per frame, and slow ones miss a quick tap: a press lasts at least this long.
        double began = c.began, left = began + .1 - CACurrentMediaTime();
        c.linger = left > 0 && (c.kind == BUTTON || c.kind == CROSS);
        if (!c.linger) { c.value = CGPointZero; continue; }
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, left * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
            if (!c.linger || c.began != began) return;
            c.linger = false; c.value = CGPointZero;
            [self update];
        });
    }
    [self update];
}
- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)e { [self touchesEnded:touches withEvent:e]; }
@end

@interface ControlsWindow : UIWindow
@end
@implementation ControlsWindow
- (UIView *)hitTest:(CGPoint)p withEvent:(UIEvent *)e {
    UIView *v = [super hitTest:p withEvent:e];
    return v == self || v == self.rootViewController.view ? nil : v;
}
- (BOOL)canBecomeKeyWindow { return NO; }
@end
@interface ControlsScreen : UIViewController
@end
@implementation ControlsScreen
- (UIInterfaceOrientationMask)supportedInterfaceOrientations { return UIInterfaceOrientationMaskLandscape; }
- (BOOL)prefersStatusBarHidden { return YES; }
- (BOOL)prefersHomeIndicatorAutoHidden { return YES; }
- (UIRectEdge)preferredScreenEdgesDeferringSystemGestures { return UIRectEdgeAll; }
@end

static void follow_keys(GCKeyboard *keyboard) {
    keyboard.keyboardInput.keyChangedHandler = ^(GCKeyboardInput *all, GCControllerButtonInput *key, GCKeyCode code, BOOL down) {
        extern bool console_active(void);
        if (console_active()) return;
        void (*tell)(unsigned, bool) = dlsym(RTLD_DEFAULT, "hardware_key");  // SteamInput.m, which loads after this
        if (tell) tell((unsigned)code, down);
    };
}
extern void gamescope_start(UIWindow *controls), gamescope_compose(bool game, int state);  // Gamescope.m
// Main thread.
void controls_start(UIWindow *over) {
    steamScreen = over.rootViewController;
    tap = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
    window = over.windowScene ? [[ControlsWindow alloc] initWithWindowScene:over.windowScene] : [[ControlsWindow alloc] initWithFrame:over.bounds];
    window.windowLevel = UIWindowLevelNormal + 2;
    window.rootViewController = [ControlsScreen new];
    view = [[ControlsView alloc] initWithFrame:window.rootViewController.view.bounds];
    view.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [window.rootViewController.view addSubview:view];
    gamescope_start(window);
    window.hidden = NO;
    NSArray *args = NSProcessInfo.processInfo.arguments;
    extern bool shell_signed(void), shell_unlocked(void);
    if (shell_signed() && [args containsObject:@"--fex-test"] && [args containsObject:@"--signed-steam-windows"]) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 18 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
            extern void console_show(UIViewController *, UIWindow *);
            if (!shell_unlocked() && steamScreen.view.window && !steamScreen.presentedViewController)
                console_show(steamScreen, window);
        });
    }
    for (GCController *c in GCController.controllers) follow(c);
    if (GCKeyboard.coalescedKeyboard) follow_keys(GCKeyboard.coalescedKeyboard);
    [NSNotificationCenter.defaultCenter addObserverForName:GCKeyboardDidConnectNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n) {
        follow_keys(n.object);
    }];
    [NSNotificationCenter.defaultCenter addObserverForName:GCControllerDidConnectNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n) {
        follow(n.object);
        [SAVED setBool:NO forKey:@"controlsInGames"];  // a real controller takes over; the button brings the controls back
        [view rebuild];
    }];
    [NSNotificationCenter.defaultCenter addObserverForName:GCControllerDidDisconnectNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n) {
        pthread_mutex_lock(&lock);
        real = (Pad){0};
        pthread_mutex_unlock(&lock);
        if (!has_real()) [SAVED setBool:YES forKey:@"controlsInGames"];
        [view rebuild];
    }];
}
EX void controls_swap(int place, int other) { steam_page_run([NSString stringWithFormat:@"SteamClient.Input.SwapControllerOrder(%d,%d)", place, other].UTF8String); }
static int composition;
static void front_changed(void) {  // MacShim.m, which loads after this
    void (*tell)(void) = dlsym(RTLD_DEFAULT, "front_changed");
    if (tell) tell();
}
// Whether what Steam types and points at is for the game: also with its keyboard over it.
EX bool controls_to_game(void) { return show_game && composition != 2 && composition != 3; }
// Main thread. Steam's page says what is to be seen (steam-play.js), with the numbers it gives SteamOS's compositor: 0 the game,
// 1 a message over the game, 2 Steam's menus over the game, 3 Steam alone, 4 Steam's keyboard over what was there.
EX void controls_composition(int state) {
    if (!show_game) return;
    if (game_shown == (state < 2) && composition == state) return;
    composition = state;
    show_game(state);
    gamescope_compose(true, state);
    front_changed();
}
EX void controls_keyboard(bool open) {
    if (keyboard == open) return;
    keyboard = open;
    [view rebuild];
}
// Main thread. A game has started (show: puts its window on the screen or away), another state was reached, or the game has ended (NULL).
EX void controls_game(void (*show)(int state), int state) {
    bool same = show == show_game && game_shown == (state < 2);
    show_game = show;
    game_shown = show && state < 2;
    transfer_input(game_shown);
    composition = state;
    cef_host_compose(show ? state : 3);
    if (!same) [view rebuild];
    gamescope_compose(show, show ? state : 3);
    front_changed();
}
