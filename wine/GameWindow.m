// The game's own window, above Steam's: the picture DXMT draws into, touches as a mouse, and controllers as XInput pads.
#import <UIKit/UIKit.h>
#import <QuartzCore/CAMetalLayer.h>
#import <Metal/Metal.h>
#import "IOSDisplayShim.h"
#import "Winios/Winios.h"
#import "Winios/WiniosGamepad.h"
#include <dlfcn.h>
#include "Pads.h"

@interface GamePicture : UIView
@end
@implementation GamePicture
+ (Class)layerClass { return CAMetalLayer.class; }
@end

@interface GameScreen : UIViewController
@property(nonatomic) GamePicture *picture;
@end
static UIWindow *window;
static CADisplayLink *frames;
static bool running;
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
    madeira_display_set_layer(layer);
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
    CGFloat scale = MIN(all.width / w, all.height / h);
    CGSize s = CGSizeMake(round(w * scale), round(h * scale));
    CGRect at = CGRectMake(round((all.width - s.width) / 2), round((all.height - s.height) / 2), s.width, s.height);
    self.picture.frame = at;
    winios_set_compositor_frame(0, 0, all.width, all.height);
    winios_set_desktop_rect(at.origin.x, at.origin.y, at.size.width, at.size.height, 1);
}
- (void)touch:(NSSet<UITouch *> *)touches with:(void (*)(int, int))post {
    CGPoint p = [touches.anyObject locationInView:self.picture];
    CGSize s = self.picture.bounds.size;
    int w, h, x = 0, y = 0;
    winios_screen_size(&w, &h);
    int cw = w, ch = h;
    if (!winios_game_client_rect(&x, &y, &cw, &ch)) { x = y = 0; cw = w; ch = h; }
    post(x + (int)(MIN(MAX(p.x / s.width, 0), 1) * (cw - 1)), y + (int)(MIN(MAX(p.y / s.height, 0), 1) * (ch - 1)));
}
- (void)touchesBegan:(NSSet *)t withEvent:(UIEvent *)e { [self touch:t with:winios_post_touch_down]; }
- (void)touchesMoved:(NSSet *)t withEvent:(UIEvent *)e { [self touch:t with:winios_post_touch_move]; }
- (void)touchesEnded:(NSSet *)t withEvent:(UIEvent *)e { [self touch:t with:winios_post_touch_up]; }
- (void)touchesCancelled:(NSSet *)t withEvent:(UIEvent *)e { [self touch:t with:winios_post_touch_up]; }
@end

// The app's controller (app/Controls.m) as an Xbox controller. While Steam's menus are over the game, nothing is pressed.
static void read_pad(void) {
    // Steam Input's controller, when Steam makes one. Its report is an Xbox controller's.
    static bool (*steams)(uint8_t *);
    if (!steams) steams = dlsym(RTLD_DEFAULT, "steam_input_pad");
    struct { uint8_t kind, size; uint16_t buttons; uint8_t lt, rt; int16_t lx, ly, rx, ry; uint8_t more[6]; } r;
    if (steams && steams((uint8_t *)&r)) {
        struct winios_gamepad s = {.connected = 1, .buttons = r.buttons, .lx = r.lx, .ly = r.ly, .rx = r.rx, .ry = r.ry, .left_trigger = r.lt, .right_trigger = r.rt};
        winios_gamepad_set_state(0, &s);
        static bool said;
        if (!said) { said = true; fprintf(stderr, "[pad] Steam Input's\n"); }
        return;
    }
    static unsigned (*read)(Pad *);
    if (!read) read = dlsym(RTLD_DEFAULT, "pad_read");
    Pad p = {0};
    if (read && state < 2) read(&p);
    static const uint32_t bit[16] = {PAD_UP, PAD_DOWN, PAD_LEFT, PAD_RIGHT, PAD_MENU, PAD_VIEW, PAD_L3, PAD_R3, PAD_L1, PAD_R1, 0, 0, PAD_A, PAD_B, PAD_X, PAD_Y};
    struct winios_gamepad s = {.connected = 1, .lx = p.lx, .ly = p.ly, .rx = p.rx, .ry = p.ry, .left_trigger = p.lt >> 7, .right_trigger = p.rt >> 7};
    for (int i = 0; i < 16; i++) if (p.low & bit[i]) s.buttons |= 1 << i;
    // A finger on the trackpad turns the view as a stick does, by how fast it moves.
    static int16_t x, y;
    static bool touched;
    static float vx, vy;
    if (p.low & PAD_RIGHT_TOUCH) {
        if (touched) { vx = vx * .5f + (p.right_x - x) * 6.f; vy = vy * .5f + (p.right_y - y) * 6.f; } else vx = vy = 0;
        x = p.right_x; y = p.right_y;
        s.rx = MIN(MAX(vx, -32767), 32767); s.ry = MIN(MAX(vy, -32767), 32767);
        if (p.low & PAD_RIGHT_CLICK) s.buttons |= 1 << 7;
    }
    touched = p.low & PAD_RIGHT_TOUCH;
    winios_gamepad_set_state(0, &s);
}
// Keys, text and a mouse that Steam makes of the controller or of its keyboard on the screen (app/SteamInput.m). Any thread.
__attribute__((visibility("default"))) void game_key(int vk, bool down) { if (running) winios_post_key(vk, down); }
__attribute__((visibility("default"))) void game_text(unsigned c, int vk, bool shift) { if (running) winios_try_post_text(c, vk, shift, 20); }
__attribute__((visibility("default"))) void game_mouse(int x, int y, int wheel, unsigned buttons) {
    static const unsigned DOWN[] = {0x0002, 0x0008, 0x0020, 0x0080, 0x0080}, UP[] = {0x0004, 0x0010, 0x0040, 0x0100, 0x0100};  // MOUSEEVENTF_*
    static unsigned was;
    if (!running) return;
    if (x || y) winios_pointer(x, y, 0x0001, 0);
    for (int i = 0; i < 5; i++) if ((was ^ buttons) >> i & 1) winios_pointer(0, 0, buttons >> i & 1 ? DOWN[i] : UP[i], i > 2 ? i - 2 : 0);
    was = buttons;
    if (wheel) winios_pointer(0, 0, 0x0800, wheel * 120);
}
static void game_window_compose(int now);
static void tell_controls(void) {
    void (*game)(void (*)(int), int) = dlsym(RTLD_DEFAULT, "controls_game");
    if (game) game(running ? game_window_compose : NULL, state);
}
// Steam's menus open over the game, and its pages in place of it. The game goes on.
static void game_window_compose(int now) {
    state = now;
    window.hidden = now == 3;
    if (now < 2) [window makeKeyAndVisible]; else [before makeKeyAndVisible];
    winios_compositor_set_hidden(now == 3);
    tell_controls();
}

// Main thread only.
void game_window_show(void) {
    if (!window) {
        for (UIScene *s in UIApplication.sharedApplication.connectedScenes)
            if ([s isKindOfClass:UIWindowScene.class]) { window = [[UIWindow alloc] initWithWindowScene:(UIWindowScene *)s]; break; }
        if (!window) window = [[UIWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];
        window.windowLevel = UIWindowLevelNormal + 1;
        window.rootViewController = [GameScreen new];
    }
    for (UIWindow *w in UIApplication.sharedApplication.windows) if (w.isKeyWindow && w != window) before = w;
    running = true;
    state = 0;
    [window makeKeyAndVisible];
    [window.rootViewController.view setNeedsLayout];
    tell_controls();
    // One reading per frame, as games ask for it.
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
    winios_gamepad_set_state(0, NULL);
    tell_controls();
    winios_compositor_set_hidden(1);
    [before makeKeyAndVisible];
}
@implementation GameScreen (Pads)
- (void)readPad { if (running) read_pad(); }
@end
