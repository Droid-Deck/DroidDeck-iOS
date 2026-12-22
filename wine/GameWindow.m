// The game's own window, above Steam's: the picture DXMT draws into, touches as a mouse, and controllers as XInput pads.
#import <UIKit/UIKit.h>
#import <QuartzCore/CAMetalLayer.h>
#import <Metal/Metal.h>
#import <GameController/GameController.h>
#import "IOSDisplayShim.h"
#import "Winios/Winios.h"
#import "Winios/WiniosGamepad.h"

@interface GamePicture : UIView
@end
@implementation GamePicture
+ (Class)layerClass { return CAMetalLayer.class; }
@end

@interface GameScreen : UIViewController
@property(nonatomic) GamePicture *picture;
@end
static UIWindow *window;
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
    [NSNotificationCenter.defaultCenter addObserverForName:MadeiraDisplayModeChangedNotification object:nil queue:NSOperationQueue.mainQueue
                                                usingBlock:^(NSNotification *n) { [self.view setNeedsLayout]; }];
}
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

static int16_t axis(float v) { return (int16_t)lroundf(MIN(MAX(v, -1), 1) * 32767); }
static void read_pads(void) {
    NSArray<GCController *> *all = window && !window.hidden ? GCController.controllers : @[];
    for (int i = 0; i < WINIOS_GAMEPAD_MAX; i++) {
        GCExtendedGamepad *g = i < (int)all.count ? all[i].extendedGamepad : nil;
        if (!g) { winios_gamepad_set_state(i, NULL); continue; }
        struct winios_gamepad s = {.connected = 1};
        GCControllerButtonInput *b[] = {g.dpad.up, g.dpad.down, g.dpad.left, g.dpad.right, g.buttonMenu, g.buttonOptions, g.leftThumbstickButton, g.rightThumbstickButton,
                                        g.leftShoulder, g.rightShoulder, g.buttonHome, nil, g.buttonA, g.buttonB, g.buttonX, g.buttonY};
        for (int k = 0; k < 16; k++) if (b[k].isPressed) s.buttons |= 1 << k;
        s.left_trigger = (uint8_t)lroundf(g.leftTrigger.value * 255);
        s.right_trigger = (uint8_t)lroundf(g.rightTrigger.value * 255);
        s.lx = axis(g.leftThumbstick.xAxis.value); s.ly = axis(g.leftThumbstick.yAxis.value);
        s.rx = axis(g.rightThumbstick.xAxis.value); s.ry = axis(g.rightThumbstick.yAxis.value);
        winios_gamepad_set_state(i, &s);
    }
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
    [window makeKeyAndVisible];
    [window.rootViewController.view setNeedsLayout];
    // One reading per frame, as games ask for it.
    static CADisplayLink *link;
    if (!link) {
        link = [CADisplayLink displayLinkWithTarget:window.rootViewController selector:@selector(readPads)];
        [link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
    }
}
void game_window_hide(void) {
    window.hidden = YES;
    read_pads();
    winios_compositor_set_hidden(1);
    [before makeKeyAndVisible];
}
@implementation GameScreen (Pads)
- (void)readPads { if (!window.hidden) read_pads(); }
@end
