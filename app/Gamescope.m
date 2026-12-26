// The app's side of steam-gamescope.js: what the player chooses in Steam's menu for performance goes to the compositor (wine/Gamescope.m), and the meter
// is MangoHud (mangohud/Meter.mm).
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#include "mangohud/Meter.h"

extern void probe_log(const char *fmt, ...);
extern void *windows_function(const char *name);

static NSDictionary *wants;
static int width = 1280, height = 720, hz = 60;
static int composition = 3;
static bool game;

// The display and what was chosen before, for Steam's page, which says here what to keep
static NSString *const KEPT = @"gamescope";
NSString *gamescope_screen(void) {
    return [NSString stringWithFormat:@"{wide:%d,high:%d,hz:%d,kept:%@}", width, height, hz, [NSUserDefaults.standardUserDefaults stringForKey:KEPT] ?: @"{}"];
}
void gamescope_keep(NSData *json) {
    if (![[NSJSONSerialization JSONObjectWithData:json options:0 error:nil] isKindOfClass:NSDictionary.class]) return;
    [NSUserDefaults.standardUserDefaults setObject:[[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding] forKey:KEPT];
}

// When the last pictures of what is in front were shown: the game's (wine/Gamescope.m) or Steam's
extern int page_frames(double *times, int max);  // CefHost.m
extern bool shell_signed(void);
static double start, previous, intervals[2048], since;
static int count;
static int compare_interval(const void *a, const void *b) {
    double x = *(const double *)a, y = *(const double *)b;
    return (x > y) - (x < y);
}
static void measure(double *times,int n) {
    for (int i=0;i<n;i++) {
        double now = times[i];
        if (now < since || now <= previous) continue;
        if (!previous) { start = previous = now; continue; }
        intervals[count++] = (now - previous) * 1000;
        previous = now;
        if (now-start < 10 && count < 2048) continue;
        qsort(intervals,count,sizeof(double),compare_interval);
        probe_log("Game frames %s: %d in %.3f s, %.2f fps, p50 %.2f ms, p95 %.2f ms, max %.2f ms, thermal %ld",
            shell_signed() ? "WebKit" : "JIT",count,now-start,count/(now-start),
            intervals[(count-1)/2],intervals[(count*95-1)/100],intervals[count-1],(long)NSProcessInfo.processInfo.thermalState);
        start = now;
        count = 0;
    }
}
static int frames(double *times, int max) {
    static int (*read)(double *, int);
    if (!game || composition == 3) return page_frames(times, max);
    if (!read) read = windows_function("gamescope_frames");
    int n = read ? read(times, max) : 0;
    if (!composition) measure(times,n);
    return n;
}
// Night mode multiplies the colours of everything in the app. Blur is for the game alone, while something of Steam's is over it. iOS's compositor does both.
static void filter(CALayer *on, NSString *type, NSString *key, id value, id none, double seconds) {
    NSString *path = [NSString stringWithFormat:@"filters.%@.%@", type, key];
    id now = on.filters.count ? [on valueForKeyPath:path] : nil;
    if (!now && !value) return;
    if (now && value && [now isEqual:value]) return;
    if (!now) {
        id f = [NSClassFromString(@"CAFilter") performSelector:@selector(filterWithType:) withObject:type];
        if (!f) return;
        [f setValue:type forKey:@"name"];
        if ([type isEqual:@"gaussianBlur"]) [f setValue:@YES forKey:@"inputNormalizeEdges"];
        on.filters = @[f];
    }
    CABasicAnimation *a = [CABasicAnimation animationWithKeyPath:path];
    a.fromValue = now ?: none; a.toValue = value ?: none; a.duration = seconds;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    if (!value) [CATransaction setCompletionBlock:^{ if ([[on valueForKeyPath:path] isEqual:none]) on.filters = nil; }];
    [on setValue:value ?: none forKeyPath:path];
    [on addAnimation:a forKey:type];
    [CATransaction commit];
}
static void look(void) {
    NSArray *night = [wants[@"night"] isKindOfClass:NSArray.class] ? wants[@"night"] : nil;
    NSDictionary *blur = [wants[@"blur"] isKindOfClass:NSDictionary.class] && game && composition ? wants[@"blur"] : nil;
    id colour = night.count == 3 ? (id)[UIColor colorWithRed:[night[0] doubleValue] green:[night[1] doubleValue] blue:[night[2] doubleValue] alpha:1].CGColor : nil;
    for (UIWindow *w in UIApplication.sharedApplication.windows) {
        filter(w.layer, @"multiplyColor", @"inputColor", colour, (id)UIColor.whiteColor.CGColor, .5);
        if (w.windowLevel != UIWindowLevelNormal + 1) continue;
        // The kernel of gamescope's blur (blur.h) spreads by a third of its radius, on a screen 800 pixels high.
        double most = [blur[@"radius"] doubleValue] * .32 * w.bounds.size.height / 800;
        filter(w.rootViewController.view.layer, @"gaussianBlur", @"inputRadius", most > 0 ? @(most) : nil, @0, blur ? [blur[@"ms"] doubleValue] / 1000 : .3);
    }
}
static void apply(void) {
    look();
    void (*set)(int, int, int, int) = windows_function("gamescope_set");
    int filter = [wants[@"filter"] intValue], sharpness = [wants[@"sharpness"] intValue], level = [wants[@"level"] intValue];
    // Steam's slider goes from 0 to 5, the most, and gamescope's number down to 0, the most. (SteamOS gives MangoHud the 5 to turn it back.)
    if (set) set([wants[@"fps"] intValue], filter, [wants[@"scaler"] intValue], 5 - MIN(MAX(sharpness, 0), 5));
    // Steam's names for the levels are basic, medium, full and, added later, minimal; MangoHud's presets go by how much they show.
    static const int preset[] = {0, 2, 3, 4, 1};
    bool seen = (game && composition != 3) || [wants[@"overSteam"] boolValue];
    meter_show(seen && level > 0 && level < 5 ? preset[level] : 0, (MeterState){frames, hz, filter == 5, filter == 1, sharpness});
}
// Main thread: what steam-gamescope.js says, at every change
void gamescope_wants(NSData *json) {
    NSDictionary *now = [NSJSONSerialization JSONObjectWithData:json options:0 error:nil];
    if (![now isKindOfClass:NSDictionary.class]) return;
    wants = now;
    probe_log("gamescope: %.*s", (int)MIN(json.length, 400), (const char *)json.bytes);
    apply();
}
// Main thread: what is on the screen (Controls.m)
void gamescope_compose(bool runs, int state) {
    if (game != runs || composition != state) { count = 0; previous = 0; since = CACurrentMediaTime(); }
    game = runs; composition = state; apply();
}
// The size of a game's screen, if the player has chosen one
bool gamescope_size(const char *app, int *w, int *h) {
    NSString *s = app ? wants[@"sizes"][@(app)] : nil;
    return s && sscanf(s.UTF8String, "%dx%d", w, h) == 2;
}
// Main thread, before Steam's page is there. The meter has a window of its own, over the game and under Steam's menus (cef_host_compose), as in gamescope.
void gamescope_start(UIWindow *controls) {
    static UIWindow *window;
    UIScreen *s = UIScreen.mainScreen;
    CGFloat a = s.nativeBounds.size.width, b = s.nativeBounds.size.height;
    width = MAX(a, b); height = MIN(a, b); hz = (int)s.maximumFramesPerSecond;
    window = controls.windowScene ? [[UIWindow alloc] initWithWindowScene:controls.windowScene] : [[UIWindow alloc] initWithFrame:controls.bounds];
    window.windowLevel = UIWindowLevelNormal + 1.25;
    window.userInteractionEnabled = NO;
    window.rootViewController = [controls.rootViewController.class new];
    meter_start(window.rootViewController.view);
    window.hidden = NO;
}
