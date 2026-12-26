// The game's own window, above Steam's: the picture DXMT draws into, touches as a mouse, and controllers as XInput pads.
#import <UIKit/UIKit.h>
#import <QuartzCore/CAMetalLayer.h>
#import <Metal/Metal.h>
#import "IOSDisplayShim.h"
#import "Winios/Winios.h"
#import "Winios/WiniosGamepad.h"
#import "Winios/WiniosCursor.h"
#include <dlfcn.h>
#include <os/lock.h>
#include <stdatomic.h>
#include "Pads.h"
#include "Gamescope.h"

@interface GamePicture : UIView
@end
@implementation GamePicture
+ (Class)layerClass { return GameLayer.class; }
@end

@interface GameScreen : UIViewController <UIPointerInteractionDelegate>
@property(nonatomic) GamePicture *picture;
@property(nonatomic) CALayer *cursor;
@property(nonatomic) BOOL right;  // the button that is down is a mouse's right one
@end
static UIWindow *window;
static CADisplayLink *frames;
static _Atomic bool running;
static _Atomic unsigned mouse_buttons;
static bool trackpad_touched;
static _Atomic double mouse_moved;  // when Steam Input last moved the mouse
static int state;  // what is on the screen, see controls_composition in app/Controls.m
static __weak UIWindow *before;

@implementation GameScreen
- (void)loadView {
    self.view = [UIView new];
    self.view.backgroundColor = UIColor.blackColor;
    self.picture = [GamePicture new];
    self.picture.userInteractionEnabled = NO;
    self.picture.contentScaleFactor = UIScreen.mainScreen.scale;
    CAMetalLayer *layer = (CAMetalLayer *)self.picture.layer;
    layer.device = MTLCreateSystemDefaultDevice();
    layer.pixelFormat = MTLPixelFormatBGRA8Unorm;
    layer.opaque = YES;
    [self.view addSubview:self.picture];
    self.cursor = [CALayer layer];
    self.cursor.anchorPoint = CGPointZero;
    self.cursor.hidden = YES;
    self.cursor.actions = @{@"position": NSNull.null, @"bounds": NSNull.null, @"contents": NSNull.null, @"hidden": NSNull.null};
    [self.picture.layer addSublayer:self.cursor];
    madeira_display_set_layer(layer);
    [self.view addGestureRecognizer:[[UIHoverGestureRecognizer alloc] initWithTarget:self action:@selector(hover:)]];
    UIPanGestureRecognizer *wheel = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(wheel:)];
    wheel.allowedScrollTypesMask = UIScrollTypeMaskAll;
    wheel.allowedTouchTypes = @[];  // scrolling only: a finger that drags is the mouse
    [self.view addGestureRecognizer:wheel];
    [self.view addInteraction:[[UIPointerInteraction alloc] initWithDelegate:self]];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(modeChanged) name:MadeiraDisplayModeChangedNotification object:nil];
}
- (void)modeChanged { dispatch_async(dispatch_get_main_queue(), ^{ [self.view setNeedsLayout]; }); }
- (UIInterfaceOrientationMask)supportedInterfaceOrientations { return UIInterfaceOrientationMaskLandscape; }
- (BOOL)prefersStatusBarHidden { return YES; }
- (BOOL)prefersHomeIndicatorAutoHidden { return YES; }
- (UIRectEdge)preferredScreenEdgesDeferringSystemGestures { return UIRectEdgeAll; }
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGSize all = self.view.bounds.size;
    int w, h;
    winios_screen_size(&w, &h);
    // gamescope's scalers, in the display's pixels
    CGFloat px = UIScreen.mainScreen.nativeScale, x = all.width * px / w, y = all.height * px / h;
    switch (gamescope_wants.scaler) {
    case 1: x = y = MIN(x, y) > 1 ? floor(MIN(x, y)) : MIN(x, y); break;
    case 3: x = y = MAX(x, y); break;
    case 4: break;
    default: x = y = MIN(x, y);
    }
    CGSize s = CGSizeMake(round(w * x), round(h * y));
    CGRect at = CGRectMake(floor((all.width * px - s.width) / 2) / px, floor((all.height * px - s.height) / 2) / px, s.width / px, s.height / px);
    self.picture.frame = at;
    self.picture.layer.magnificationFilter = gamescope_wants.filter == 1 ? kCAFilterNearest : kCAFilterLinear;
    gamescope_output(s.width, s.height);
    winios_set_compositor_frame(0, 0, all.width, all.height);
    winios_set_desktop_rect(at.origin.x, at.origin.y, at.size.width, at.size.height, 1);
}
// The part of Windows' screen that the picture shows
- (CGRect)shows {
    int x = 0, y = 0, w, h;
    if (!winios_game_client_rect(&x, &y, &w, &h)) { x = y = 0; winios_screen_size(&w, &h); }
    return CGRectMake(x, y, w, h);
}
// The pixel of Windows' screen under a point of the picture
- (CGPoint)under:(CGPoint)p {
    CGSize s = self.picture.bounds.size;
    CGRect all = [self shows];
    return CGPointMake(all.origin.x + (int)(MIN(MAX(p.x / s.width, 0), 1) * (all.size.width - 1)), all.origin.y + (int)(MIN(MAX(p.y / s.height, 0), 1) * (all.size.height - 1)));
}
- (void)touch:(NSSet<UITouch *> *)touches with:(void (*)(int, int))post {
    UITouch *t = touches.anyObject;
    CGPoint p = [self under:[t locationInView:self.picture]];
    mouse_moved = t.type == UITouchTypeIndirectPointer ? CACurrentMediaTime() : 0;  // a mouse has the game's cursor under it, a finger is its own
    [self drawCursor];
    post(p.x, p.y);
}
// A mouse or trackpad (an iPad has them): it moves the cursor with no button down, and it has a wheel and a right button
- (void)hover:(UIHoverGestureRecognizer *)g {
    if (g.state != UIGestureRecognizerStateBegan && g.state != UIGestureRecognizerStateChanged) return;
    CGPoint p = [self under:[g locationInView:self.picture]];
    mouse_moved = CACurrentMediaTime();
    winios_post_touch_move(p.x, p.y);
    [self drawCursor];
}
- (void)wheel:(UIPanGestureRecognizer *)g {
    int notches = [g translationInView:self.view].y / 20;
    if (!notches) return;
    [g setTranslation:CGPointZero inView:self.view];
    winios_pointer(0, 0, 0x0800, notches * 120);
}
- (UIPointerStyle *)pointerInteraction:(UIPointerInteraction *)i styleForRegion:(UIPointerRegion *)r { return UIPointerStyle.hiddenPointerStyle; }
static void right_down(int x, int y) { winios_pointer(x, y, 0x8009, 0); }  // MOUSEEVENTF_MOVE, ABSOLUTE and RIGHTDOWN
static void right_up(int x, int y) { winios_pointer(x, y, 0x8011, 0); }
// The game's own cursor, where Windows has it: while Steam Input moves the mouse and three seconds longer, as on a Steam Deck.
- (void)drawCursor {
    static uint8_t image[WINIOS_CURSOR_MAX * WINIOS_CURSOR_MAX * 4];
    static unsigned drawn;
    struct winios_direct_cursor_state c, i = {0};
    winios_direct_cursor_get(&c);
    self.cursor.hidden = !c.shown || !c.w || CACurrentMediaTime() - mouse_moved > 3;
    if (self.cursor.hidden) return;
    if ((c.image_serial != drawn || !self.cursor.contents) && winios_direct_cursor_copy_image(image, sizeof image, &i)) {
        CGColorSpaceRef colors = CGColorSpaceCreateDeviceRGB();
        CGDataProviderRef data = CGDataProviderCreateWithCFData((__bridge CFDataRef)[NSData dataWithBytes:image length:i.w * i.h * 4]);
        CGImageRef picture = CGImageCreate(i.w, i.h, 8, 32, i.w * 4, colors, kCGBitmapByteOrder32Little | kCGImageAlphaFirst, data, NULL, false, kCGRenderingIntentDefault);
        self.cursor.contents = (__bridge id)picture;
        CGImageRelease(picture); CGDataProviderRelease(data); CGColorSpaceRelease(colors);
        drawn = i.image_serial;
    }
    CGRect all = [self shows];
    CGFloat sx = self.picture.bounds.size.width / all.size.width, sy = self.picture.bounds.size.height / all.size.height;
    self.cursor.bounds = CGRectMake(0, 0, c.w * sx, c.h * sy);
    self.cursor.position = CGPointMake((c.x - c.hot_x - all.origin.x) * sx, (c.y - c.hot_y - all.origin.y) * sy);
}
- (void)touchesBegan:(NSSet *)t withEvent:(UIEvent *)e {
    self.right = e.buttonMask & UIEventButtonMaskSecondary;
    [self touch:t with:self.right ? right_down : winios_post_touch_down];
}
- (void)touchesMoved:(NSSet *)t withEvent:(UIEvent *)e { [self touch:t with:winios_post_touch_move]; }
- (void)touchesEnded:(NSSet *)t withEvent:(UIEvent *)e { [self touch:t with:self.right ? right_up : winios_post_touch_up]; }
- (void)touchesCancelled:(NSSet *)t withEvent:(UIEvent *)e { [self touchesEnded:t withEvent:e]; }
@end

enum { PADS = 4 };
// One of Steam Input's controllers, when Steam makes it. Its report is an Xbox controller's.
static bool steam_pad(int number) {
    static os_unfair_lock lock = OS_UNFAIR_LOCK_INIT;
    static int (*steams)(int, uint8_t *);
    if (!steams) steams = dlsym(RTLD_DEFAULT, "steam_input_pad");
    if (!steams) return false;
    struct { uint8_t kind, size; uint16_t buttons; uint8_t lt, rt; int16_t lx, ly, rx, ry; uint8_t more[6]; } r;
    os_unfair_lock_lock(&lock);
    int is = steams(number, (uint8_t *)&r);
    if (is >= 0) {
        struct winios_gamepad s = {.connected = 1, .buttons = r.buttons, .lx = r.lx, .ly = r.ly, .rx = r.rx, .ry = r.ry, .left_trigger = r.lt, .right_trigger = r.rt};
        winios_gamepad_set_state(number, is ? &s : NULL);
    }
    os_unfair_lock_unlock(&lock);
    return is >= 0;
}
// app/SteamInput.m calls this for each report, so that a press does not wait for the next picture.
__attribute__((visibility("default"))) void game_pad(int number) { if (running) steam_pad(number); }
// The app's controller (app/Controls.m) as an Xbox controller. While Steam's menus are over the game, nothing is pressed.
static void read_pad(void) {
    static void (*rumble)(int, uint16_t, uint16_t);
    static uint32_t shaken[PADS];
    if (!rumble) rumble = dlsym(RTLD_DEFAULT, "pad_rumble");
    bool steams = false;
    for (int i = 0; i < PADS; i++) {
        struct winios_gamepad_vibration v = {0};
        winios_gamepad_get_vibration(i, &v);
        uint32_t want = state < 2 ? (uint32_t)v.left << 16 | v.right : 0;
        if (want != shaken[i] && rumble) rumble(i, (shaken[i] = want) >> 16, want);
        steams |= steam_pad(i);
    }
    if (steams) { trackpad_touched = false; return; }
    static unsigned (*read)(Pad *);
    if (!read) read = dlsym(RTLD_DEFAULT, "pad_read");
    Pad p = {0};
    if (read && state < 2) read(&p);
    static const uint32_t bit[16] = {PAD_UP, PAD_DOWN, PAD_LEFT, PAD_RIGHT, PAD_MENU, PAD_VIEW, PAD_L3, PAD_R3, PAD_L1, PAD_R1, 0, 0, PAD_A, PAD_B, PAD_X, PAD_Y};
    struct winios_gamepad s = {.connected = 1, .lx = p.lx, .ly = p.ly, .rx = p.rx, .ry = p.ry, .left_trigger = p.lt >> 7, .right_trigger = p.rt >> 7};
    for (int i = 0; i < 16; i++) if (p.low & bit[i]) s.buttons |= 1 << i;
    // A finger on the trackpad turns the view as a stick does, by how fast it moves.
    static int16_t x, y;
    static float vx, vy;
    if (p.low & PAD_RIGHT_TOUCH) {
        if (trackpad_touched) { vx = vx * .5f + (p.right_x - x) * 6.f; vy = vy * .5f + (p.right_y - y) * 6.f; } else vx = vy = 0;
        x = p.right_x; y = p.right_y;
        s.rx = MIN(MAX(vx, -32767), 32767); s.ry = MIN(MAX(vy, -32767), 32767);
        if (p.low & PAD_RIGHT_CLICK) s.buttons |= 1 << 7;
    }
    trackpad_touched = p.low & PAD_RIGHT_TOUCH;
    winios_gamepad_set_state(0, &s);
}
// Keys, text and a mouse that Steam makes of the controller or of its keyboard on the screen (app/SteamInput.m). Any thread.
__attribute__((visibility("default"))) void game_key(int vk, bool down) { if (running) winios_post_key(vk, down); }
__attribute__((visibility("default"))) void game_text(unsigned c, int vk, bool shift) { if (running) winios_try_post_text(c, vk, shift, 20); }
__attribute__((visibility("default"))) void game_mouse(int x, int y, int wheel, unsigned buttons) {
    static const unsigned DOWN[] = {0x0002, 0x0008, 0x0020, 0x0080, 0x0080}, UP[] = {0x0004, 0x0010, 0x0040, 0x0100, 0x0100};  // MOUSEEVENTF_*
    if (!running) return;
    unsigned was = atomic_exchange(&mouse_buttons, buttons);
    if (x || y) { mouse_moved = CACurrentMediaTime(); winios_pointer(x, y, 0x0001, 0); }
    for (int i = 0; i < 5; i++) if ((was ^ buttons) >> i & 1) winios_pointer(0, 0, buttons >> i & 1 ? DOWN[i] : UP[i], i > 2 ? i - 2 : 0);
    if (wheel) winios_pointer(0, 0, 0x0800, wheel * 120);
}
static void game_window_compose(int now);
static void tell_controls(void) {
    void (*game)(void (*)(int), int) = dlsym(RTLD_DEFAULT, "controls_game");
    if (game) game(running ? game_window_compose : NULL, state);
}
// Steam's menus open over the game, and its pages in place of it. The game goes on.
static void game_window_compose(int now) {
    if (now >= 2) trackpad_touched = false;  // Menu can close before the next tick.
    state = now;
    window.hidden = now == 3;
    if (now < 2) [window makeKeyAndVisible]; else [before makeKeyAndVisible];
    tell_controls();
}

// What the player chose in Steam's menu for performance (app/Gamescope.m). Main thread only, as the rest.
__attribute__((visibility("default"))) void gamescope_set(int fps, int filter, int scaler, int sharpness) {
    gamescope_wants = (GamescopeWants){fps, filter, scaler, sharpness};
    [window.rootViewController.view setNeedsLayout];
}
UIWindow *game_window(void) { return window; }  // for Windows' own dialogs, see changes.py
void game_window_show(void) {
    if (!window) {
        for (UIScene *s in UIApplication.sharedApplication.connectedScenes)
            if ([s isKindOfClass:UIWindowScene.class]) { window = [[UIWindow alloc] initWithWindowScene:(UIWindowScene *)s]; break; }
        if (!window) window = [[UIWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];
        window.windowLevel = UIWindowLevelNormal + 1;
        window.rootViewController = [GameScreen new];
    }
    for (UIWindow *w in UIApplication.sharedApplication.windows) if (w.isKeyWindow && w != window) before = w;
    // The first contact in a new game has no previous position or buttons.
    trackpad_touched = false;
    mouse_buttons = 0;
    running = true;
    state = 0;
    mouse_moved = 0;
    winios_direct_cursor_enable(NULL);
    winios_gamepad_set_rumble_caps(1);
    [window makeKeyAndVisible];
    [window.rootViewController.view setNeedsLayout];
    tell_controls();
    // One reading per frame, for what does not come from Steam.
    if (!frames) {
        frames = [CADisplayLink displayLinkWithTarget:window.rootViewController selector:@selector(readPad)];
        [frames addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
    }
}
// All of it goes: the next game would begin with the last picture of this one.
void game_window_hide(void) {
    [frames invalidate];
    frames = nil;
    window.hidden = YES;
    window = nil;
    madeira_display_set_layer(nil);
    running = false;
    winios_direct_cursor_show(0);
    for (int i = 0; i < PADS; i++) winios_gamepad_set_vibration(i, 0, 0);
    read_pad();
    trackpad_touched = false;
    mouse_buttons = 0;
    for (int i = 0; i < PADS; i++) winios_gamepad_set_state(i, NULL);
    tell_controls();
    winios_compositor_set_hidden(1);
    [before makeKeyAndVisible];
}
@implementation GameScreen (Pads)
- (void)readPad {
    gamescope_vblank(frames.timestamp, (int)UIScreen.mainScreen.maximumFramesPerSecond);
    if (running) { read_pad(); [self drawCursor]; }
}
@end
