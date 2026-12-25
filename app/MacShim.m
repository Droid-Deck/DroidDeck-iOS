// Stand-ins for the macOS functions Steam's Mac client core imports and iOS does not have.
#import "Absorb.h"
#import <objc/runtime.h>
#include <stdarg.h>
#include "SdlWindows.h"

#define hit shim_hit
extern void probe_log(const char *fmt, ...) __attribute__((weak_import));
void shim_hit(const char *name) {
    static CFMutableSetRef seen; static dispatch_once_t once;
    dispatch_once(&once, ^{ seen = CFSetCreateMutable(NULL, 0, NULL); });
    @synchronized ((__bridge id)seen) { if (CFSetContainsValue(seen, name)) return; CFSetAddValue(seen, name); }
    if (probe_log) probe_log("shim: %s", name);
}

STUB(AEBuildAppleEvent) STUB(AESendMessage) STUB(LSRegisterURL) STUB(LSCopyKindStringForRef)
STUB(BreakpadCreate) STUB(BreakpadRelease) STUB(BreakpadAddUploadParameter) STUB(BreakpadGenerateAndSendReport)
STUB(BreakpadSetComment) STUB(BreakpadSetFilterCallback)
STUB(DASessionCreate) STUB(DADiskCreateFromBSDName) STUB(DADiskCopyDescription)
STUB(CGDisplayCopyDisplayMode) STUB(CGDisplayModeRelease)
STUB(CGEventCreate) STUB(CGEventCreateMouseEvent) STUB(CGEventSourceButtonState) STUB(CGEventSourceKeyState)

// Classic file and process managers: report "not found" so callers take their error path.
#define FAIL(name, code) EX int name(void) { hit(#name); return code; }
FAIL(FSPathMakeRef, -43) FAIL(FSGetVolumeInfo, -35) FAIL(FSGetCatalogInfo, -43)
FAIL(GetCurrentProcess, -600) FAIL(GetFrontProcess, -600) FAIL(GetProcessPID, -600)
EX CFStringRef FSCreateStringFromHFSUniStr(void) { hit("FSCreateStringFromHFSUniStr"); return NULL; }

EX uint32_t CGMainDisplayID(void) { return 1; }
EX int CGGetActiveDisplayList(uint32_t max, uint32_t *ids, uint32_t *count) {
    if (ids && max) ids[0] = 1;
    if (count) *count = 1;
    return 0;
}
EX int CGGetDisplaysWithRect(CGRect r, uint32_t max, uint32_t *ids, uint32_t *count) { return CGGetActiveDisplayList(max, ids, count); }
EX CGRect CGDisplayBounds(uint32_t d) { return CGRectMake(0, 0, screen_wide, screen_tall); }
EX CGColorSpaceRef CGDisplayCopyColorSpace(uint32_t d) { return CGColorSpaceCreateWithName(kCGColorSpaceSRGB); }
// Lists of other programs' windows and of login items: there are none, and callers do not expect NULL.
EX CFArrayRef CGWindowListCopyWindowInfo(uint32_t o, uint32_t w) { return CFArrayCreate(NULL, NULL, 0, &kCFTypeArrayCallBacks); }
EX CFArrayRef LSSharedFileListCopySnapshot(void *l, uint32_t *seed) { return CFArrayCreate(NULL, NULL, 0, &kCFTypeArrayCallBacks); }
FAIL(FSRefMakePath, -43) FAIL(LSSharedFileListItemResolve, -43)
EX size_t CGDisplayPixelsWide(uint32_t d) { return screen_wide; }
EX size_t CGDisplayPixelsHigh(uint32_t d) { return screen_tall; }
EX size_t CGDisplayBitsPerPixel(uint32_t d) { return 32; }
EX CGSize CGDisplayScreenSize(uint32_t d) { return CGSizeMake(147, 71); }
EX double CGDisplayModeGetRefreshRate(void *m) { return 60; }
EX CGPoint CGEventGetLocation(void *e) { return CGPointZero; }
EX double CGEventSourceSecondsSinceLastEventType(int s, uint32_t t) { return 0; }

EX NSString *const NSWorkspaceLaunchConfigurationArguments = @"NSWorkspaceLaunchConfigurationArguments";
EX NSString *const NSWorkspaceLaunchConfigurationEnvironment = @"NSWorkspaceLaunchConfigurationEnvironment";
EX const CFStringRef kDADiskDescriptionMediaUUIDKey = CFSTR("DAMediaUUID");

static void give(NSInvocation *i, __unsafe_unretained id object) {  // the object where one is expected, else zeroes
    char zero[256] = {0};
    NSUInteger n = i.methodSignature.methodReturnLength;
    if (!n || n > sizeof zero) return;
    if (i.methodSignature.methodReturnType[0] == '@') [i setReturnValue:&object]; else [i setReturnValue:zero];
}
// Steam asks some of these questions thousands of times per frame. After the first time the class has a real method that gives the same answer.
__attribute__((naked)) static void nothing(void) {
    __asm__("mov x0, #0"); __asm__("movi d0, #0"); __asm__("movi d1, #0"); __asm__("movi d2, #0"); __asm__("movi d3, #0"); __asm__("ret");
}
__attribute__((naked)) static void itself(void) { __asm__("ret"); }
static void learn(id object, NSInvocation *i, bool self_back) {
    if (!strcmp(i.methodSignature.methodReturnType, "@") && i.methodSignature.numberOfArguments == 2)  // the signature given to unknown messages
        class_addMethod(object_getClass(object), i.selector, (IMP)(self_back ? itself : nothing), "@@:");
}
@implementation MSAbsorb
- (NSMethodSignature *)methodSignatureForSelector:(SEL)s { return [super methodSignatureForSelector:s] ?: [NSMethodSignature signatureWithObjCTypes:"@@:"]; }
- (void)forwardInvocation:(NSInvocation *)i {
    const char *name = sel_getName(i.selector);
    hit(name);
    __unsafe_unretained id r = strncmp(name, "init", 4) ? nil : self;
    give(i, r);
    learn(self, i, r);
}
// Results that travel in floating-point registers need real methods.
- (CGRect)frame { return CGRectMake(0, 0, screen_wide, screen_tall); }
- (CGRect)bounds { return CGRectMake(0, 0, screen_wide, screen_tall); }
- (CGRect)contentRectForFrameRect:(CGRect)r { return r; }
- (CGRect)frameRectForContentRect:(CGRect)r { return r; }
- (CGRect)convertRectToScreen:(CGRect)r { return r; }
- (CGRect)convertRectToBacking:(CGRect)r { return r; }
- (CGRect)convertRectFromBacking:(CGRect)r { return r; }
- (CGPoint)convertPoint:(CGPoint)p fromView:(id)v { return p; }
- (CGPoint)convertPoint:(CGPoint)p toView:(id)v { return p; }
- (CGPoint)mouseLocationOutsideOfEventStream { return CGPointZero; }
- (CGFloat)backingScaleFactor { return 1; }
- (CGFloat)maximumExtendedDynamicRangeColorComponentValue { return 1; }
- (CGFloat)maximumPotentialExtendedDynamicRangeColorComponentValue { return 1; }
- (CGFloat)alphaValue { return 1; }
+ (CGPoint)mouseLocation { return CGPointZero; }
+ (NSTimeInterval)doubleClickInterval { return 0.5; }
+ (NSMethodSignature *)methodSignatureForSelector:(SEL)s { return [super methodSignatureForSelector:s] ?: [NSMethodSignature signatureWithObjCTypes:"@@:"]; }
+ (void)forwardInvocation:(NSInvocation *)i { hit(sel_getName(i.selector)); give(i, nil); learn(self, i, false); }
@end

EX @interface NSScreen : MSAbsorb
@end
@implementation NSScreen
+ (NSScreen *)mainScreen { static NSScreen *s; static dispatch_once_t o; dispatch_once(&o, ^{ s = [NSScreen new]; }); return s; }
+ (NSArray *)screens { return @[ [self mainScreen] ]; }
- (CGRect)frame { return CGRectMake(0, 0, screen_wide, screen_tall); }
- (CGRect)visibleFrame { return self.frame; }
- (CGFloat)backingScaleFactor { return 1; }
- (CGFloat)maximumExtendedDynamicRangeColorComponentValue { return 1; }
- (CGFloat)maximumPotentialExtendedDynamicRangeColorComponentValue { return 1; }
- (NSDictionary *)deviceDescription { return @{ @"NSScreenNumber" : @1 }; }
- (id)colorSpace { return [NSClassFromString(@"NSColorSpace") performSelector:NSSelectorFromString(@"sRGBColorSpace")]; }
@end
// Steam's main loop takes its pause in here, while it waits for a key or the mouse. Those come another way (CefHost.m), so there is only the pause.
EX @interface NSApplication : MSAbsorb
@end
@implementation NSApplication
+ (NSApplication *)sharedApplication { static NSApplication *a; static dispatch_once_t o; dispatch_once(&o, ^{ a = [NSApplication new]; }); return a; }
- (id)nextEventMatchingMask:(unsigned long long)mask untilDate:(NSDate *)date inMode:(NSString *)mode dequeue:(BOOL)take {
    NSTimeInterval left = date.timeIntervalSinceNow;
    if (left > 0) [NSThread sleepForTimeInterval:MIN(left, 0.1)];
    return nil;
}
@end
// The one other program that Steam asks about is the game: to quit it (MacIpc.m), and whether it is in front, for its controller layout.
extern pid_t running_game(void) __attribute__((weak_import)), game_launch(NSArray<NSString *> *words, NSDictionary<NSString *, NSString *> *env);  // MacIpc.m
extern void game_stop(void) __attribute__((weak_import));
extern bool controls_to_game(void) __attribute__((weak_import));  // Controls.m
EX @interface NSRunningApplication : MSAbsorb
@property pid_t processIdentifier;
@end
@implementation NSRunningApplication
+ (instancetype)of:(pid_t)pid { NSRunningApplication *a = [self new]; a.processIdentifier = pid; return a; }
+ (instancetype)runningApplicationWithProcessIdentifier:(pid_t)pid { return running_game && pid && pid == running_game() ? [self of:pid] : nil; }
- (BOOL)terminate { if (game_stop) game_stop(); return YES; }
- (BOOL)forceTerminate { return [self terminate]; }
@end
EX @interface NSWorkspace : MSAbsorb
@end
@implementation NSWorkspace
- (NSRunningApplication *)frontmostApplication {
    pid_t game = running_game && controls_to_game && controls_to_game() ? running_game() : 0;
    return [NSRunningApplication of:game ?: getpid()];
}
+ (NSWorkspace *)sharedWorkspace { static NSWorkspace *w; static dispatch_once_t o; dispatch_once(&o, ^{ w = [NSWorkspace new]; }); return w; }
- (NSNotificationCenter *)notificationCenter { return NSNotificationCenter.defaultCenter; }
- (NSArray *)runningApplications { return @[]; }
// Steam has the system open a command that does not begin with a file: a game whose launch options are "NAME=value %command%", as SteamOS's shell takes them.
- (NSRunningApplication *)openURL:(NSURL *)url options:(NSUInteger)options configuration:(NSDictionary *)how error:(NSError **)error {
    NSArray<NSString *> *words = [@[url.relativePath ?: @""] arrayByAddingObjectsFromArray:how[NSWorkspaceLaunchConfigurationArguments] ?: @[]];
    pid_t pid = game_launch(words, how[NSWorkspaceLaunchConfigurationEnvironment]);
    return pid ? [NSRunningApplication of:pid] : nil;
}
@end
// Main thread, whenever that may have changed. Without it Steam finds out seconds later, and the game has the controller while a menu is open.
extern NSString *const NSWorkspaceDidActivateApplicationNotification;
EX void front_changed(void) {
    static pid_t was;
    NSWorkspace *w = NSWorkspace.sharedWorkspace;
    pid_t now = w.frontmostApplication.processIdentifier;
    if (now == was) return;
    was = now;
    [w.notificationCenter postNotificationName:NSWorkspaceDidActivateApplicationNotification object:w];
}
EX @interface IOBluetoothDevice : MSAbsorb
@end
@implementation IOBluetoothDevice
@end

// iOS has some Mac classes with fewer methods. A call that would end the app is logged and answered with nil instead.
static NSMethodSignature *(*sig_of[2])(id, SEL, SEL);
static void any_call(id self, SEL c, NSInvocation *i);
static NSMethodSignature *any_sig(id self, SEL c, SEL s) {
    NSMethodSignature *known = sig_of[object_isClass(self)](self, c, s);
    // Not for an object that forwards messages itself: it is told what is true, or what it sends on is wrong. UIKit's keyboard forwarders asked here for
    // what a message takes, and passed on none of it, which ended the app when a keyboard was unplugged.
    if (known || class_getMethodImplementation(object_getClass(self), @selector(forwardInvocation:)) != (IMP)any_call) return known;
    return [NSMethodSignature signatureWithObjCTypes:"@@:"];
}
static void any_call(id self, SEL c, NSInvocation *i) {
    shim_hit(sel_getName(i.selector));
    id none = nil;
    if (!strcmp(i.methodSignature.methodReturnType, "@")) [i setReturnValue:&none];
    learn(self, i, false);
}
__attribute__((constructor)) static void guard_unknown_methods(void) {
    Class k[2] = {NSObject.class, object_getClass(NSObject.class)};
    for (int n = 0; n < 2; n++) {
        Method m = class_getInstanceMethod(k[n], @selector(methodSignatureForSelector:));
        sig_of[n] = (NSMethodSignature * (*)(id, SEL, SEL)) method_getImplementation(m);
        method_setImplementation(m, (IMP)any_sig);
        method_setImplementation(class_getInstanceMethod(k[n], @selector(forwardInvocation:)), (IMP)any_call);
    }
}
