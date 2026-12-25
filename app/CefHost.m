// Runs Valve's own Chromium and web helper inside this app. The helper is started with the arguments Steam gives it, on a thread.
// On a Mac its pages draw into native windows. Here every browser is created in Chromium's official windowless mode instead:
// Chromium hands over finished pictures, which are shown as layers, and gets touches.
#import <UIKit/UIKit.h>
#include "SdlWindows.h"
#define OS_MAC 1  // this Chromium is the Mac build, so its structures have the Mac layout
#include "include/capi/cef_app_capi.h"
#include "include/capi/cef_browser_capi.h"
#include "include/capi/cef_client_capi.h"
#include <os/lock.h>
#include <dlfcn.h>
#include <pthread.h>
#include <stdatomic.h>
#import <objc/runtime.h>
#include <mach-o/loader.h>
#include <mach/mach.h>
#include <os/proc.h>
#import <Metal/Metal.h>
#import <IOSurface/IOSurfaceRef.h>

#define EX __attribute__((visibility("default")))
void probe_log(const char *fmt, ...);
static int page_wide = 1280, page_tall = 800;  // at least the Deck's screen, in the shape of this one up to 16:9, which most games have too

@interface CefScreen : UIView
@end
static CefScreen *screen;
static NSString *steam_dir;
static bool on_chip;  // the graphics chip paints the pages; Documents/cefsoft.txt leaves it to the processor
void metal_fix(NSString *angle_shaders);
extern NSString *own_folder(void), *valve_folder;
extern int (*valve_program(const char *name))(int, char **);
extern void *valve_load(const char *name);
extern const char *valve_ready(const char *name);
extern void valve_works(void);
static volatile bool drawn;
bool cef_host_drawn(void) { return drawn; }
static Window **last_window;

// What the helper takes for a page's native view. Pages without a window of their own (menus, notifications) are placed, sized, and brought to
// the front or sent to the back through it. Like on a Mac, y counts from the bottom of the view around it.
@interface PageView : NSObject
@property CGRect frame;
@property (strong) PageView *superview;
@property struct Page *page;
@property bool behind;
@end

// One page: a Chromium browser, the window it belongs to and the layers that show it.
typedef struct Page {
    cef_render_handler_t render;  // must be first
    cef_client_t *client;
    cef_browser_host_t *host;
    Window *window;
    CFTypeRef view;
    CFTypeRef layer, popup, metal[2];
    cef_rect_t popup_at;
    int pictures;
    bool hidden;  // a page without a window of its own, put away by Steam
} Page;
static Page *pages[128];

#define RELEASE(p) do { if (p) (p)->base.release(&(p)->base); } while (0)
static void CEF_CALLBACK keep(cef_base_ref_counted_t *b) {}
static int CEF_CALLBACK kept(cef_base_ref_counted_t *b) { return 0; }
static int CEF_CALLBACK one(cef_base_ref_counted_t *b) { return 1; }

static Page *page_of_client(cef_client_t *c) {
    for (int i = 0; i < 128; i++) if (pages[i] && pages[i]->client == c) return pages[i];
    return NULL;
}

// Showing pictures

static bool placed(Page *p) { return p->window || ((__bridge PageView *)p->view).superview; }
static cef_rect_t rect_of(Page *p) {  // on the screen, from its top left corner
    Window *w = p->window;
    if (w) return (cef_rect_t){w->x, w->y, w->w, w->h};
    PageView *v = (__bridge PageView *)p->view;
    CGRect f = v.frame, in = v.superview ? v.superview.frame : CGRectMake(0, 0, page_wide, page_tall);
    return (cef_rect_t){f.origin.x, in.size.height - f.origin.y - f.size.height, MAX(f.size.width, 1), MAX(f.size.height, 1)};
}
static void place(Page *p) {  // main thread
    CALayer *l = (__bridge CALayer *)p->layer, *q = (__bridge CALayer *)p->popup;
    if (!placed(p)) { [l removeFromSuperlayer]; return; }
    [CATransaction begin]; [CATransaction setDisableActions:YES];
    cef_rect_t at = rect_of(p);
    l.frame = CGRectMake(at.x, at.y, at.width, at.height);
    l.hidden = p->window ? p->window->flags & W_HIDDEN : p->hidden;
    q.frame = CGRectMake(p->popup_at.x, p->popup_at.y, p->popup_at.width, p->popup_at.height);
    for (int i = 0; i < 2; i++) ((__bridge CALayer *)p->metal[i]).frame = (i ? q : l).bounds;
    [CATransaction commit];
}
static void CEF_CALLBACK get_view_rect(cef_render_handler_t *h, cef_browser_t *b, cef_rect_t *r) {
    cef_rect_t at = rect_of((Page *)h);
    *r = (cef_rect_t){0, 0, at.width, at.height};
    RELEASE(b);
}
static int CEF_CALLBACK get_root_screen_rect(cef_render_handler_t *h, cef_browser_t *b, cef_rect_t *r) {
    *r = rect_of((Page *)h);
    RELEASE(b);
    return 1;
}
static int CEF_CALLBACK get_screen_point(cef_render_handler_t *h, cef_browser_t *b, int x, int y, int *sx, int *sy) {
    cef_rect_t at = rect_of((Page *)h);
    *sx = x + at.x; *sy = y + at.y;
    RELEASE(b);
    return 1;
}
static int CEF_CALLBACK get_screen_info(cef_render_handler_t *h, cef_browser_t *b, cef_screen_info_t *s) {
    s->device_scale_factor = 1; s->depth = 32; s->depth_per_component = 8; s->is_monochrome = 0;
    s->rect = s->available_rect = (cef_rect_t){0, 0, page_wide, page_tall};
    RELEASE(b);
    return 1;
}
static void CEF_CALLBACK on_popup_show(cef_render_handler_t *h, cef_browser_t *b, int show) {
    Page *p = (Page *)h;
    dispatch_async(dispatch_get_main_queue(), ^{ ((__bridge CALayer *)p->popup).hidden = !show; });
    RELEASE(b);
}
static void CEF_CALLBACK on_popup_size(cef_render_handler_t *h, cef_browser_t *b, const cef_rect_t *r) {
    Page *p = (Page *)h;
    p->popup_at = *r;
    dispatch_async(dispatch_get_main_queue(), ^{ place(p); });
    RELEASE(b);
}
static void CEF_CALLBACK on_paint(cef_render_handler_t *h, cef_browser_t *b, cef_paint_element_type_t type, size_t n, const cef_rect_t *dirty,
                                  const void *pixels, int w, int height) {
    Page *p = (Page *)h;
    if (!p->pictures && p->window) { drawn = true; valve_works(); }
    if (!p->pictures++) probe_log("page %d: first picture, %dx%d, window %u", b->get_identifier(b), w, height, p->window ? p->window->id : 0);
    CFDataRef data = CFDataCreate(NULL, pixels, (CFIndex)w * height * 4);
    CGDataProviderRef from = CGDataProviderCreateWithCFData(data);
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGImageRef image = CGImageCreate(w, height, 8, 32, w * 4, space, kCGBitmapByteOrder32Little | kCGImageAlphaPremultipliedFirst, from,
                                     NULL, false, kCGRenderingIntentDefault);
    CFRelease(space); CFRelease(from); CFRelease(data);
    dispatch_async(dispatch_get_main_queue(), ^{
        [CATransaction begin]; [CATransaction setDisableActions:YES];
        ((__bridge CALayer *)(type == PET_POPUP ? p->popup : p->layer)).contents = (__bridge id)image;
        [CATransaction commit];
        CGImageRelease(image);
    });
    RELEASE(b);
}
// When Steam's last pictures were shown, for the meter. Its pages paint one after the other for one picture.
static double shown[256];
static _Atomic uint32_t shown_count;
static void page_shown(void) {
    static os_unfair_lock one = OS_UNFAIR_LOCK_INIT;
    double now = CACurrentMediaTime();
    os_unfair_lock_lock(&one);
    if (now - shown[(shown_count - 1) & 255] > .5 / UIScreen.mainScreen.maximumFramesPerSecond) { shown[shown_count & 255] = now; shown_count++; }
    os_unfair_lock_unlock(&one);
}
int page_frames(double *times, int max) {
    uint32_t n = shown_count;
    int have = MIN(MIN(n, 255), max);
    for (int i = 0; i < have; i++) times[i] = shown[(n - have + i) & 255];
    return have;
}
// The same, painted by the graphics chip. The picture goes back to Chromium after this call, so the chip copies it to the layer first.
static void CEF_CALLBACK on_accelerated_paint(cef_render_handler_t *h, cef_browser_t *b, cef_paint_element_type_t type, size_t n,
                                              const cef_rect_t *dirty, const cef_accelerated_paint_info_t *info) {
    Page *p = (Page *)h;
    IOSurfaceRef from = info->shared_texture_io_surface;
    size_t w = from ? IOSurfaceGetWidth(from) : 0, height = from ? IOSurfaceGetHeight(from) : 0;
    if (!p->pictures && p->window) { drawn = true; valve_works(); }
    if (!p->pictures++) probe_log("page %d: first picture from the graphics chip, %zux%zu, format %x, window %u", b->get_identifier(b), w, height,
                                  from ? IOSurfaceGetPixelFormat(from) : 0, p->window ? p->window->id : 0);
    RELEASE(b);
    if (!from) return;
    page_shown();
    @autoreleasepool {
        static id<MTLCommandQueue> queue;
        if (!queue) queue = [MTLCreateSystemDefaultDevice() newCommandQueue];
        CAMetalLayer *to = (__bridge CAMetalLayer *)p->metal[type == PET_POPUP];
        if (!to) {
            to = [CAMetalLayer layer];
            to.device = queue.device; to.framebufferOnly = NO; to.opaque = NO; to.pixelFormat = MTLPixelFormatBGRA8Unorm;
            to.contentsGravity = kCAGravityResize; to.drawableSize = CGSizeMake(w, height);
            p->metal[type == PET_POPUP] = CFBridgingRetain(to);
            CALayer *in = (__bridge CALayer *)(type == PET_POPUP ? p->popup : p->layer);
            dispatch_async(dispatch_get_main_queue(), ^{ [in insertSublayer:to atIndex:0]; place(p); });
        }
        if (to.drawableSize.width != w || to.drawableSize.height != height) to.drawableSize = CGSizeMake(w, height);
        MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:w height:height mipmapped:NO];
        id<MTLTexture> picture = [queue.device newTextureWithDescriptor:d iosurface:from plane:0];
        id<CAMetalDrawable> next = picture ? [to nextDrawable] : nil;
        if (!next || next.texture.width != w || next.texture.height != height) return;
        id<MTLCommandBuffer> commands = [queue commandBuffer];
        id<MTLBlitCommandEncoder> copy = [commands blitCommandEncoder];
        [copy copyFromTexture:picture sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(w, height, 1)
                    toTexture:next.texture destinationSlice:0 destinationLevel:0 destinationOrigin:MTLOriginMake(0, 0, 0)];
        [copy endEncoding];
        [commands presentDrawable:next];
        [commands commit];
        [commands waitUntilCompleted];
    }
}

// Pages and windows

static Page *page_for(cef_client_t *client, Window *w, PageView *in, cef_rect_t at) {
    Page *p = calloc(1, sizeof *p);
    PageView *v = [PageView new];
    if (!in) { in = [PageView new]; in.frame = CGRectMake(0, 0, w ? w->w : page_wide, w ? w->h : page_tall); }
    v.frame = CGRectMake(at.x, in.frame.size.height - at.y - at.height, at.width, at.height);
    v.superview = in; v.page = p;
    p->view = CFBridgingRetain(v);
    p->render.base = (cef_base_ref_counted_t){.size = sizeof p->render, .add_ref = keep, .release = kept, .has_one_ref = one, .has_at_least_one_ref = one};
    p->render.get_view_rect = get_view_rect; p->render.get_root_screen_rect = get_root_screen_rect;
    p->render.get_screen_point = get_screen_point; p->render.get_screen_info = get_screen_info;
    p->render.on_popup_show = on_popup_show; p->render.on_popup_size = on_popup_size; p->render.on_paint = on_paint; p->render.on_accelerated_paint = on_accelerated_paint;
    p->client = client; p->window = w;
    CALayer *l = [CALayer layer], *q = [CALayer layer];
    q.hidden = YES; [l addSublayer:q];
    l.contentsGravity = q.contentsGravity = kCAGravityResize;
    p->layer = CFBridgingRetain(l); p->popup = CFBridgingRetain(q);
    if (w) w->page = p;
    for (int i = 0; i < 128; i++) if (!pages[i]) { pages[i] = p; break; }
    dispatch_async(dispatch_get_main_queue(), ^{ [screen.layer addSublayer:l]; place(p); });
    return p;
}
static void view_changed(PageView *v, bool sized) {
    Page *p = v.page;
    if (!p || p->window) return;
    if (sized && p->host) p->host->was_resized(p->host);
    dispatch_async(dispatch_get_main_queue(), ^{
        if (placed(p)) [screen.layer insertSublayer:(__bridge CALayer *)p->layer atIndex:v.behind ? 0 : (unsigned)screen.layer.sublayers.count];
        place(p);
    });
}
@implementation PageView
@synthesize frame = _frame;
- (void)setFrame:(CGRect)f {
    bool sized = !CGSizeEqualToSize(f.size, _frame.size);
    _frame = f;
    probe_log("page view %p: %.0f,%.0f %.0fx%.0f", self, f.origin.x, f.origin.y, f.size.width, f.size.height);
    view_changed(self, sized);
}
- (CGRect)frame { return _frame; }
- (CGRect)bounds { return (CGRect){.size = _frame.size}; }
- (void)setFrameSize:(CGSize)s { self.frame = (CGRect){_frame.origin, s}; }
- (void)setFrameOrigin:(CGPoint)o { self.frame = (CGRect){o, _frame.size}; }
- (void)removeFromSuperview { self.superview = nil; view_changed(self, false); }
- (void)addSubview:(PageView *)v { [self addSubview:v positioned:1 relativeTo:nil]; }
- (void)addSubview:(PageView *)v positioned:(NSInteger)where relativeTo:(id)other {
    v.superview = self; v.behind = where < 0;
    probe_log("page view %p: %s", v, where < 0 ? "to the back" : "to the front");
    view_changed(v, false);
}
- (NSArray *)subviews { return @[]; }
- (id)window { return nil; }
- (void)setNeedsDisplay:(BOOL)yes {}
- (NSMethodSignature *)methodSignatureForSelector:(SEL)s {
    return [super methodSignatureForSelector:s] ?: [NSMethodSignature signatureWithObjCTypes:"@@:"];
}
- (void)forwardInvocation:(NSInvocation *)i {
    probe_log("page view: no %s", sel_getName(i.selector));
    if (i.methodSignature.methodReturnLength == sizeof(id)) { void *none = NULL; [i setReturnValue:&none]; }
}
@end
static void window_changed(Window *w, int what) {
    Page *p = w->page;
    if (!p) return;
    if (p->host && what == WINDOW_SIZED) p->host->was_resized(p->host);
    if (p->host && (what == WINDOW_SHOWN || what == WINDOW_HIDDEN)) p->host->was_hidden(p->host, what == WINDOW_HIDDEN);
    if (p->host && (what == WINDOW_SHOWN || what == WINDOW_RAISED)) p->host->set_focus(p->host, 1);
    if (what == WINDOW_GONE) {
        p->window = NULL; w->page = NULL; ((__bridge PageView *)p->view).superview = nil;
        dispatch_sync(dispatch_get_main_queue(), ^{ place(p); });
        return;
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!p->window) return;
        if (what == WINDOW_RAISED || what == WINDOW_SHOWN) [screen.layer addSublayer:(__bridge CALayer *)p->layer];
        place(p);
    });
}

// Chromium's calls into the helper that are looked at on the way. The helper's functions are the same for every page.

static cef_render_handler_t *CEF_CALLBACK my_render_handler(cef_client_t *c) { return &page_of_client(c)->render; }
static cef_life_span_handler_t *(CEF_CALLBACK *their_life_span)(cef_client_t *);
static int(CEF_CALLBACK *their_before_popup)(cef_life_span_handler_t *, cef_browser_t *, cef_frame_t *, const cef_string_t *, const cef_string_t *,
                                             cef_window_open_disposition_t, int, const cef_popup_features_t *, cef_window_info_t *, cef_client_t **,
                                             cef_browser_settings_t *, cef_dictionary_value_t **, int *);
static void(CEF_CALLBACK *their_after_created)(cef_life_span_handler_t *, cef_browser_t *);
static void(CEF_CALLBACK *their_before_close)(cef_life_span_handler_t *, cef_browser_t *);

static void take_over(cef_window_info_t *info, cef_client_t *client);
static int CEF_CALLBACK my_before_popup(cef_life_span_handler_t *self, cef_browser_t *b, cef_frame_t *f, const cef_string_t *url,
                                        const cef_string_t *name, cef_window_open_disposition_t how, int gesture, const cef_popup_features_t *features,
                                        cef_window_info_t *info, cef_client_t **client, cef_browser_settings_t *settings,
                                        cef_dictionary_value_t **extra, int *no_js) {
    *last_window = NULL;
    int stop = their_before_popup(self, b, f, url, name, how, gesture, features, info, client, settings, extra, no_js);
    probe_log("popup %s, %dx%d, windowless %d", stop ? "refused" : "allowed", info->bounds.width, info->bounds.height, info->windowless_rendering_enabled);
    if (!stop && !info->windowless_rendering_enabled) { settings->background_color = 0; take_over(info, *client); }  // 0: see-through
    return stop;
}
static cef_client_t *client_of(cef_browser_t *b, cef_browser_host_t **host) {
    *host = b->get_host(b);
    cef_client_t *c = *host ? (*host)->get_client(*host) : NULL;
    return c;
}
// Steam puts a page without a window away by telling Chromium alone, and brings it back the same way.
static cef_browser_host_t *(CEF_CALLBACK *their_get_host)(cef_browser_t *);
static void(CEF_CALLBACK *their_was_hidden)(cef_browser_host_t *, int);
static void CEF_CALLBACK my_was_hidden(cef_browser_host_t *h, int hidden) {
    cef_client_t *c = h->get_client(h);
    Page *p = page_of_client(c);
    if (p) p->hidden = hidden;
    RELEASE(c);
    their_was_hidden(h, hidden);
    if (p) dispatch_async(dispatch_get_main_queue(), ^{ place(p); });
}
static cef_browser_host_t *CEF_CALLBACK my_get_host(cef_browser_t *b) {
    cef_browser_host_t *h = their_get_host(b);
    if (h && h->was_hidden != my_was_hidden) { their_was_hidden = h->was_hidden; h->was_hidden = my_was_hidden; }
    return h;
}
static void CEF_CALLBACK my_after_created(cef_life_span_handler_t *self, cef_browser_t *b) {
    cef_browser_host_t *host;
    cef_client_t *c = client_of(b, &host);
    Page *p = page_of_client(c);
    probe_log("page %d: created%s", b->get_identifier(b), p ? "" : ", not one of ours");
    if (p && !p->host) {
        p->host = host;  // its reference is kept
        host->set_windowless_frame_rate(host, 60);
        bool shown = !p->window || !(p->window->flags & W_HIDDEN);
        host->was_hidden(host, !shown);
        if (shown && p->window) host->set_focus(host, 1);
    } else RELEASE(host);
    RELEASE(c);
    if (b->get_host != my_get_host) { their_get_host = b->get_host; b->get_host = my_get_host; }  // the helper keeps this browser
    their_after_created(self, b);
}
static void CEF_CALLBACK my_before_close(cef_life_span_handler_t *self, cef_browser_t *b) {
    cef_browser_host_t *host;
    cef_client_t *c = client_of(b, &host);
    Page *p = page_of_client(c);
    if (p) {
        cef_browser_host_t *h = p->host;
        p->host = NULL; p->client = NULL;
        if (p->window) p->window->page = NULL;
        p->window = NULL; ((__bridge PageView *)p->view).superview = nil;
        for (int i = 0; i < 128; i++) if (pages[i] == p) pages[i] = NULL;
        dispatch_async(dispatch_get_main_queue(), ^{ place(p); });  // the few bytes of the page itself stay: late calls may still come
        RELEASE(h);
    }
    RELEASE(host); RELEASE(c);
    their_before_close(self, b);
}
static cef_life_span_handler_t *CEF_CALLBACK my_life_span(cef_client_t *c) {
    cef_life_span_handler_t *h = their_life_span(c);
    if (!h || h->on_after_created == my_after_created) return h;
    their_before_popup = h->on_before_popup; their_after_created = h->on_after_created; their_before_close = h->on_before_close;
    h->on_before_popup = my_before_popup; h->on_after_created = my_after_created; h->on_before_close = my_before_close;
    return h;
}
// Steam's own page gets three scripts (steam-play.js, steam-gamescope.js, steam-own.js) as soon as it starts to load.
__asm__(".section __TEXT,__const\n.globl _steam_play_js\n_steam_play_js:\n.incbin \"app/steam-play.js\"\n.incbin \"app/steam-gamescope.js\"\n.incbin \"app/steam-own.js\"\n.byte 0\n.text\n");
extern const char steam_play_js[];
extern NSString *steam_play_tools(void), *gamescope_screen(void);  // Gamescope.m
extern void gamescope_wants(NSData *json), gamescope_keep(NSData *json);
static NSString *(*own_games_wanted)(void);  // OwnGames.m, in the program itself
static void (*own_games_done)(NSData *);
static cef_frame_t *steam_frame;
void steam_page_run(const char *script) {
    if (!steam_frame) return;
    cef_string_utf8_t code = {.str = (char *)script, .length = strlen(script)}, name = {0};
    steam_frame->execute_java_script(steam_frame, (cef_string_t *)&code, (cef_string_t *)&name, 0);
}
static cef_load_handler_t *(CEF_CALLBACK *their_load)(cef_client_t *);
static void(CEF_CALLBACK *their_load_start)(cef_load_handler_t *, cef_browser_t *, cef_frame_t *, cef_transition_type_t);
static void CEF_CALLBACK my_load_start(cef_load_handler_t *self, cef_browser_t *b, cef_frame_t *f, cef_transition_type_t how) {
    // Valve builds Chromium with UTF-8 strings, unlike the headers here.
    static const char ours[] = "https://steamloopback.host/";
    cef_string_utf8_t *at = f->is_main(f) ? (cef_string_utf8_t *)f->get_url(f) : NULL;
    if (at && at->length >= sizeof ours - 1 && !memcmp(at->str, ours, sizeof ours - 1)) {
        NSData *js = [[NSString stringWithFormat:@"{const TOOLS=%@,SCREEN=%@,OWN=%@;%@}", steam_play_tools(), gamescope_screen(), own_games_wanted ? own_games_wanted() : @"{}", @(steam_play_js)] dataUsingEncoding:NSUTF8StringEncoding];
        cef_string_utf8_t code = {.str = (char *)js.bytes, .length = js.length}, name = {0};
        f->execute_java_script(f, (cef_string_t *)&code, (cef_string_t *)&name, 0);
        RELEASE(steam_frame);
        f->base.add_ref(&f->base);
        steam_frame = f;
    }
    if (at && at->dtor) at->dtor(at->str);
    if (their_load_start) their_load_start(self, b, f, how);
}
// The page tells through its console what is to be seen while a game runs: 0 the game, 1 the game and a message, 2 Steam over the game, 3 Steam.
// And whether its keyboard is open.
extern void controls_composition(int state), controls_keyboard(bool open);  // Controls.m
static cef_display_handler_t *(CEF_CALLBACK *their_display)(cef_client_t *);
static int(CEF_CALLBACK *their_console)(cef_display_handler_t *, cef_browser_t *, cef_log_severity_t, const cef_string_t *, const cef_string_t *, int);
static int CEF_CALLBACK my_console(cef_display_handler_t *self, cef_browser_t *b, cef_log_severity_t level, const cef_string_t *message, const cef_string_t *file, int line) {
    static const char ours[] = "composition ", keyboard[] = "keyboard ";
    const cef_string_utf8_t *m = (const cef_string_utf8_t *)message;
    if (m && m->length == sizeof ours && !memcmp(m->str, ours, sizeof ours - 1)) {
        int state = m->str[sizeof ours - 1] - '0';
        dispatch_async(dispatch_get_main_queue(), ^{ controls_composition(state); });
        return 1;
    }
    const struct { const char *name; void (*to)(NSData *); } said[] = {{"gamescope ", gamescope_wants}, {"gamescope-kept ", gamescope_keep}, {"own-game ", own_games_done}};
    for (int i = 0; m && i < 3; i++) {
        size_t n = strlen(said[i].name);
        if (m->length <= n || memcmp(m->str, said[i].name, n)) continue;
        NSData *json = [NSData dataWithBytes:m->str + n length:m->length - n];
        void (*to)(NSData *) = said[i].to;
        if (to) dispatch_async(dispatch_get_main_queue(), ^{ to(json); });
        return 1;
    }
    if (m && m->length == sizeof keyboard && !memcmp(m->str, keyboard, sizeof keyboard - 1)) {
        bool open = m->str[sizeof keyboard - 1] == '1';
        dispatch_async(dispatch_get_main_queue(), ^{ controls_keyboard(open); });
        return 1;
    }
    return their_console ? their_console(self, b, level, message, file, line) : 0;
}
static cef_display_handler_t *CEF_CALLBACK my_display(cef_client_t *c) {
    static cef_display_handler_t own = {.base = {.size = sizeof own, .add_ref = keep, .release = kept, .has_one_ref = one, .has_at_least_one_ref = one}};
    cef_display_handler_t *h = (their_display ? their_display(c) : NULL) ?: &own;
    if (h->on_console_message == my_console) return h;
    their_console = h->on_console_message;
    h->on_console_message = my_console;
    return h;
}
static cef_load_handler_t *CEF_CALLBACK my_load(cef_client_t *c) {
    static cef_load_handler_t own = {.base = {.size = sizeof own, .add_ref = keep, .release = kept, .has_one_ref = one, .has_at_least_one_ref = one}};
    cef_load_handler_t *h = (their_load ? their_load(c) : NULL) ?: &own;
    if (h->on_load_start == my_load_start) return h;
    their_load_start = h->on_load_start;
    h->on_load_start = my_load_start;
    return h;
}
// Steam's first page is hidden and has no window, but it opens the pages that do, so every client is watched.
static void watch_client(cef_client_t *client) {
    if (client->base.size < sizeof *client || client->get_life_span_handler == my_life_span) return;
    their_life_span = client->get_life_span_handler;
    client->get_life_span_handler = my_life_span;
    their_load = client->get_load_handler;
    client->get_load_handler = my_load;
    their_display = client->get_display_handler;
    client->get_display_handler = my_display;
}
static void take_over(cef_window_info_t *info, cef_client_t *client) {
    if (client->base.size < sizeof *client) {  // Valve adds its own entries at the end
        probe_log("cef: this Chromium's client has another layout (%zu, not %zu)", client->base.size, sizeof *client); return; }
    id in = (__bridge id)info->parent_view;
    Page *p = page_for(client, *last_window, [in isKindOfClass:PageView.class] ? in : nil, info->bounds);
    probe_log("browser: view %p in %p", p->view, info->parent_view);
    probe_log("browser: %dx%d, window %u", info->bounds.width, info->bounds.height, p->window ? p->window->id : 0);
    info->windowless_rendering_enabled = 1; info->shared_texture_enabled = on_chip; info->external_begin_frame_enabled = 0;
    info->parent_view = (void *)p->view;  // Chromium gives this to the helper as the page's view
    client->get_render_handler = my_render_handler;
    watch_client(client);
}

// The helper finds Chromium's functions by name; three of them are answered from here.

static __typeof__(cef_browser_host_create_browser) *their_create;
static __typeof__(cef_browser_host_create_browser_sync) *their_create_sync;
static __typeof__(cef_initialize) *their_initialize;
static int my_create(const cef_window_info_t *info, cef_client_t *c, const cef_string_t *url, const cef_browser_settings_t *s,
                     cef_dictionary_value_t *extra, cef_request_context_t *rc) {
    probe_log("create browser: windowless %d", info->windowless_rendering_enabled);
    watch_client(c);
    if (!info->windowless_rendering_enabled) take_over((cef_window_info_t *)info, c);
    return their_create(info, c, url, s, extra, rc);
}
static cef_browser_t *my_create_sync(const cef_window_info_t *info, cef_client_t *c, const cef_string_t *url, const cef_browser_settings_t *s,
                                     cef_dictionary_value_t *extra, cef_request_context_t *rc) {
    probe_log("create browser and wait: windowless %d", info->windowless_rendering_enabled);
    watch_client(c);
    if (!info->windowless_rendering_enabled) take_over((cef_window_info_t *)info, c);
    return their_create_sync(info, c, url, s, extra, rc);
}
static int my_initialize(const cef_main_args_t *args, const cef_settings_t *settings, cef_app_t *app, void *sandbox) {
    cef_settings_t *s = (cef_settings_t *)settings;
    probe_log("cef: initialize, settings %zu bytes (%zu expected), windowless %d, threads %d, pump %d", s->size, sizeof *s,
              s->windowless_rendering_enabled, s->multi_threaded_message_loop, s->external_message_pump);
    if (s->size == sizeof *s) { s->windowless_rendering_enabled = 1; s->no_sandbox = 1; s->log_severity = LOGSEVERITY_INFO; }
    int ok = their_initialize(args, settings, app, sandbox);
    probe_log("cef: initialized %d, memory left %zu MB", ok, os_proc_available_memory() >> 20);
    extern void catch_crashes(void);
    dispatch_async(dispatch_get_main_queue(), ^{ catch_crashes(); });
    return ok;
}
static void *replaced(const char *name, void *found) {
    if (!found) return found;
    if (!strcmp(name, "cef_browser_host_create_browser")) { their_create = found; return my_create; }
    if (!strcmp(name, "cef_browser_host_create_browser_sync")) { their_create_sync = found; return my_create_sync; }
    if (!strcmp(name, "cef_initialize")) { their_initialize = found; return my_initialize; }
    return found;
}

// Starting the helper

static NSString *lay_out(void) {  // the folders Chromium expects around its program, pointing at the files in the app
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *app = [steam_dir.stringByDeletingLastPathComponent stringByAppendingPathComponent:@"Frameworks/Steam Helper.app"];
    NSString *framework = [app stringByAppendingPathComponent:@"Contents/Frameworks/Chromium Embedded Framework.framework"];
    NSString *files = [valve_folder stringByAppendingPathComponent:@"webkit_osx/Frameworks/Chromium Embedded Framework.framework/Versions/A/Resources"];
    [fm removeItemAtPath:framework error:nil];
    [fm createDirectoryAtPath:framework withIntermediateDirectories:YES attributes:nil error:nil];
    [fm createDirectoryAtPath:[app stringByAppendingPathComponent:@"Contents/MacOS"] withIntermediateDirectories:YES attributes:nil error:nil];
    [fm createSymbolicLinkAtPath:[framework stringByAppendingPathComponent:@"Resources"] withDestinationPath:files error:nil];
    for (NSString *f in [fm contentsOfDirectoryAtPath:files error:nil])
        [fm createSymbolicLinkAtPath:[framework stringByAppendingPathComponent:f] withDestinationPath:[files stringByAppendingPathComponent:f] error:nil];
    [@{@"CFBundleIdentifier": @"com.valvesoftware.steam.helper", @"CFBundleName": @"Steam Helper", @"CFBundleExecutable": @"Steam Helper",
       @"CFBundlePackageType": @"APPL"} writeToFile:[app stringByAppendingPathComponent:@"Contents/Info.plist"] atomically:YES];
    NSString *program = [app stringByAppendingPathComponent:@"Contents/MacOS/Steam Helper"];
    if (![fm fileExistsAtPath:program]) [NSData.data writeToFile:program atomically:YES];
    return app;
}
// Steam's library keeps a list of the connections to it. Every new one can move the list in memory, while Steam's main thread reads it without a lock. On a
// Mac the helper is a process with a list of its own; here it shares Steam's. So the list gets its size now, while Steam's main thread waits in
// steam_rests, which it comes through whenever it sleeps.
static pthread_t steam_thread;
static dispatch_semaphore_t waits, goes_on;
static atomic_bool must_wait;
static void steam_rests(void) {
    if (!must_wait || pthread_self() != steam_thread || !atomic_exchange(&must_wait, false)) return;
    dispatch_semaphore_signal(waits);
    dispatch_semaphore_wait(goes_on, DISPATCH_TIME_FOREVER);
}
static void size_connection_list(void) {
    enum { MANY = 32 };
    void *lib = valve_load("steamclient.dylib");
    int (*open)(void) = dlsym(lib, "Steam_CreateSteamPipe"), all[MANY], n = 0;
    bool (*close)(int) = dlsym(lib, "Steam_BReleaseSteamPipe");
    for (int i = 0; open && close && !n && i < 500; i++) {
        if (i) usleep(20000);  // Steam did not listen yet
        must_wait = true;
        dispatch_semaphore_wait(waits, DISPATCH_TIME_FOREVER);
        while (n < MANY && (all[n] = open())) n++;
        for (int k = n; k;) close(all[--k]);
        dispatch_semaphore_signal(goes_on);
    }
    probe_log("helper: room for %d connections", n);
}
// Everything of Chromium's that brings code, before Steam starts: by the time Steam asks for its helper, what unlocked the app may be gone.
static NSString *helper_app;
static int (*helper_main)(int, char **);
bool cef_host_load(void) {
    NSString *documents = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES)[0], *app = helper_app = lay_out();
    on_chip = access([documents stringByAppendingPathComponent:@"cefsoft.txt"].fileSystemRepresentation, F_OK) != 0;
    if (on_chip) metal_fix([own_folder() stringByAppendingPathComponent:@"angle.metal"]);
    void *shim = dlopen([own_folder() stringByAppendingPathComponent:@"libMacShim.dylib"].fileSystemRepresentation, RTLD_NOW);
    own_games_wanted = dlsym(RTLD_MAIN_ONLY, "own_games_wanted");
    own_games_done = dlsym(RTLD_MAIN_ONLY, "own_games_done");
    *(const char **)dlsym(shim, "helper_path") = strdup([app stringByAppendingPathComponent:@"Contents/MacOS/Steam Helper"].fileSystemRepresentation);
    *(void *(**)(const char *, void *))dlsym(shim, "helper_symbol") = replaced;
    *(void (**)(Window *, int))dlsym(shim, "sdl_window_changed") = window_changed;
    last_window = dlsym(shim, "sdl_last_window");
    *(void (**)(void))dlsym(shim, "before_sleep") = steam_rests;
    helper_main = valve_program("Steam Helper");
    for (int i = 0; helper_main && i < 3; i++) {
        const char *path = valve_ready((const char *[]){"Chromium Embedded Framework", "libEGL.dylib", "libGLESv2.dylib"}[i]);
        if (!path || !dlopen(path, RTLD_NOW | RTLD_LOCAL)) { probe_log("helper: %s", path ? dlerror() : "no Chromium"); return false; }
    }
    return helper_main;
}
static void start_helper(char *const argv[]) {
    static int started;
    if (started++) { probe_log("helper: asked to start again"); return; }
    NSMutableArray<NSString *> *args = [NSMutableArray new];
    for (int i = 0; argv[i]; i++) { [args addObject:@(argv[i])]; probe_log("helper argument: %s", argv[i]); }
    NSString *app = helper_app, *documents = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES)[0];
    [args addObjectsFromArray:@[
        @"--single-process", @"--no-sandbox",  // iOS apps cannot start processes
        @"--js-flags=--jitless",               // nor create new code
        @"--use-mock-keychain", @"--disable-breakpad", @"--touch-events=enabled",
        [@"--main-bundle-path=" stringByAppendingString:app],
        [@"--framework-dir-path=" stringByAppendingString:[app stringByAppendingPathComponent:@"Contents/Frameworks/Chromium Embedded Framework.framework"]],
        [@"--log-file=" stringByAppendingString:[documents stringByAppendingPathComponent:@"cef.log"]]]];
    [args addObjectsFromArray:on_chip ? @[@"--use-angle=metal", @"--ignore-gpu-blocklist"]
                                      : @[@"--disable-gpu", @"--disable-gpu-compositing", @"--disable-software-rasterizer"]];
    // Development only: more arguments, one per line; a line starting with "!" removes the argument that follows it.
    NSString *more = [NSString stringWithContentsOfFile:[documents stringByAppendingPathComponent:@"cefargs.txt"] encoding:NSUTF8StringEncoding error:nil];
    for (NSString *s in [more componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet]) {
        if ([s hasPrefix:@"!"]) [args removeObject:[s substringFromIndex:1]];
        else if (s.length) [args addObject:s];
    }
    steam_thread = pthread_self();
    waits = dispatch_semaphore_create(0); goes_on = dispatch_semaphore_create(0);
    char **list = calloc(args.count + 1, sizeof *list);
    for (NSUInteger i = 0; i < args.count; i++) list[i] = strdup(args[i].UTF8String);
    int n = (int)args.count;
    NSThread *t = [[NSThread alloc] initWithBlock:^{
        size_connection_list();
        int r = helper_main(n, list);
        probe_log("helper: ended with %d", r);
    }];
    t.name = @"Web helper"; t.stackSize = 8 << 20; [t start];
}

// Fingers. Steam scrolls by them, and opens its keyboard for a field that is touched, not for one that is clicked.
@implementation CefScreen {
    struct { __unsafe_unretained UITouch *touch; cef_browser_host_t *host; CGPoint from; } finger[10];
}
- (Page *)pageAt:(CGPoint)at {
    for (CALayer *l in self.layer.sublayers.reverseObjectEnumerator) {
        if (l.hidden || !CGRectContainsPoint(l.frame, at)) continue;
        for (int i = 0; i < 128; i++) if (pages[i] && pages[i]->layer == (__bridge CFTypeRef)l && pages[i]->host) return pages[i];
    }
    return NULL;
}
- (void)send:(cef_touch_event_type_t)type finger:(int)i {
    CGPoint at = [finger[i].touch locationInView:self];
    struct { int id; float x, y, radius_x, radius_y, angle, pressure; int valve; cef_touch_event_type_t type; uint32_t modifiers; cef_pointer_type_t pointer; int more[8]; }
        t = {.id = i, .x = at.x - finger[i].from.x, .y = at.y - finger[i].from.y, .type = type, .pointer = CEF_POINTER_TYPE_TOUCH};  // as Valve's Chromium has it, not CEF's headers
    bool there = false;  // its page may be gone
    for (int n = 0; n < 128 && !there; n++) there = pages[n] && pages[n]->host == finger[i].host;
    if (there) finger[i].host->send_touch_event(finger[i].host, (cef_touch_event_t *)&t);
}
- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)e {
    for (UITouch *t in touches) {
        CGPoint at = [t locationInView:self];
        Page *p = [self pageAt:at];
        int i = 0;
        while (i < 10 && finger[i].touch) i++;
        if (!p || i == 10) continue;
        cef_rect_t in = rect_of(p);
        finger[i].touch = t; finger[i].host = p->host; finger[i].from = CGPointMake(in.x, in.y);
        [self send:CEF_TET_PRESSED finger:i];
    }
}
- (void)touches:(NSSet<UITouch *> *)touches are:(cef_touch_event_type_t)type {
    for (int i = 0; i < 10; i++) {
        if (!finger[i].touch || ![touches containsObject:finger[i].touch]) continue;
        [self send:type finger:i];
        if (type != CEF_TET_MOVED) finger[i].touch = nil;
    }
}
- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)e { [self touches:touches are:CEF_TET_MOVED]; }
- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)e { [self touches:touches are:CEF_TET_RELEASED]; }
- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)e { [self touches:touches are:CEF_TET_CANCELLED]; }
@end

// Any thread: a key (Windows' number and the web's name for it) or text, typed into the page in front. As Chromium's own tools type, since what CEF has
// for it on a Mac makes AppKit's events.
void cef_host_type(int vk, const char *name, const char *text) {
    NSString *t = text ? @(text) : nil, *key = name ? @(name) : t;
    dispatch_async(dispatch_get_main_queue(), ^{
        static int number = 1 << 20;
        Page *p = [screen pageAt:CGPointMake(page_wide / 2, page_tall / 2)];
        if (!p || !key) return;
        for (NSString *type in @[@"keyDown", @"keyUp"]) {
            NSMutableDictionary *of = [@{@"type": type, @"key": key, @"code": name ? key : @"", @"windowsVirtualKeyCode": @(vk)} mutableCopy];
            NSString *typed = vk == 0x0D ? @"\r" : t;
            if (typed && [type isEqual:@"keyDown"]) of[@"text"] = typed;
            NSData *m = [NSJSONSerialization dataWithJSONObject:@{@"id": @(number++), @"method": @"Input.dispatchKeyEvent", @"params": of} options:0 error:nil];
            p->host->send_dev_tools_message(p->host, m.bytes, m.length);
        }
    });
}

// Main thread: puts the screen into the app's view, scaled to fit.
void cef_host_show(UIView *in, NSString *steam) {
    steam_dir = steam;
    CGSize s = UIScreen.mainScreen.bounds.size;
    UIEdgeInsets edge = in.window.safeAreaInsets;
    CGFloat shape = (MAX(s.width, s.height) - 2 * MAX(MAX(edge.top, edge.bottom), MAX(edge.left, edge.right))) / MIN(s.width, s.height);
    if (shape > 1.6) page_wide = (int)(800 * MIN(shape, 16 / 9.)) & ~1; else page_tall = (int)(1280 / shape) & ~1;
    probe_log("Steam's screen: %dx%d", page_wide, page_tall);
    screen = [[CefScreen alloc] initWithFrame:CGRectMake(0, 0, page_wide, page_tall)];
    screen.clipsToBounds = YES;
    screen.backgroundColor = UIColor.blackColor;
    screen.multipleTouchEnabled = YES;
    [in addSubview:screen];
}
// Main thread. What of Steam is on the screen while a game runs, as SteamOS's compositor has it (controls_composition).
// Over the game, Steam's page is see-through where it paints nothing.
void cef_host_compose(int state) {
    static UIColor *around;
    UIView *in = screen.superview;
    UIWindow *w = in.window;
    bool over = state == 1 || state == 2 || state == 4;
    if (!around) around = in.backgroundColor ?: UIColor.blackColor;
    for (UIView *v in in.subviews) if (v != screen) v.hidden = over;
    in.backgroundColor = over ? UIColor.clearColor : around;
    screen.backgroundColor = over ? UIColor.clearColor : UIColor.blackColor;
    w.opaque = !over;
    w.backgroundColor = over ? UIColor.clearColor : UIColor.blackColor;
    w.windowLevel = UIWindowLevelNormal + (over ? 1.5 : 0);  // the game's is 1, the controls' is 2
    w.userInteractionEnabled = state != 1;
}
void cef_host_fit(void) {
    CGSize s = screen.superview.bounds.size;
    CGFloat k = MIN(s.width / page_wide, s.height / page_tall);
    screen.transform = CGAffineTransformMakeScale(k, k);
    screen.center = CGPointMake(s.width / 2, s.height / 2);
}
void cef_host_start(void) {
    void *shim = dlopen([own_folder() stringByAppendingPathComponent:@"libMacShim.dylib"].fileSystemRepresentation, RTLD_NOW);
    *(void (**)(char *const *))dlsym(shim, "helper_start") = start_helper;
    *(int *)dlsym(shim, "screen_wide") = page_wide; *(int *)dlsym(shim, "screen_tall") = page_tall;
}
