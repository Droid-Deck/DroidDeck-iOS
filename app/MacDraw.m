// AppKit's colours, fonts and screen facts for Chromium, answered with their iOS equivalents.
#import <UIKit/UIKit.h>
#import <CoreText/CoreText.h>
#include <objc/runtime.h>

#define EX __attribute__((visibility("default")))
@interface MSAbsorb : NSObject
@end

EX @interface NSColorSpace : MSAbsorb
@property(nonatomic) CGColorSpaceRef CGColorSpace;
@end
@implementation NSColorSpace
+ (NSColorSpace *)named:(CFStringRef)name {
    NSColorSpace *s = [self new];
    s.CGColorSpace = CGColorSpaceCreateWithName(name);
    return s;
}
+ (NSColorSpace *)sRGBColorSpace { static NSColorSpace *s; static dispatch_once_t o; dispatch_once(&o, ^{ s = [self named:kCGColorSpaceSRGB]; }); return s; }
+ (NSColorSpace *)deviceRGBColorSpace { return [self sRGBColorSpace]; }
+ (NSColorSpace *)genericRGBColorSpace { return [self sRGBColorSpace]; }
- (NSInteger)numberOfColorComponents { return 3; }
- (NSData *)ICCProfileData { return CFBridgingRelease(CGColorSpaceCopyICCData(self.CGColorSpace)); }
@end

EX @interface NSColor : MSAbsorb
@property(nonatomic) UIColor *own;
@end
@implementation NSColor
static NSColor *color(CGFloat r, CGFloat g, CGFloat b, CGFloat a) {
    NSColor *c = [NSColor new];
    c.own = [UIColor colorWithRed:r green:g blue:b alpha:a];
    return c;
}
+ (NSColor *)colorWithSRGBRed:(CGFloat)r green:(CGFloat)g blue:(CGFloat)b alpha:(CGFloat)a { return color(r, g, b, a); }
+ (NSColor *)colorWithCalibratedRed:(CGFloat)r green:(CGFloat)g blue:(CGFloat)b alpha:(CGFloat)a { return color(r, g, b, a); }
+ (NSColor *)colorWithDeviceRed:(CGFloat)r green:(CGFloat)g blue:(CGFloat)b alpha:(CGFloat)a { return color(r, g, b, a); }
+ (NSColor *)colorWithCalibratedWhite:(CGFloat)w alpha:(CGFloat)a { return color(w, w, w, a); }
+ (NSColor *)colorWithColorSpace:(NSColorSpace *)s components:(const CGFloat *)c count:(NSInteger)n { return n == 4 ? color(c[0], c[1], c[2], c[3]) : color(c[0], c[0], c[0], c[1]); }
+ (NSColor *)colorWithCGColor:(CGColorRef)c { NSColor *n = [NSColor new]; n.own = [UIColor colorWithCGColor:c]; return n; }
+ (NSColor *)blackColor { return color(0, 0, 0, 1); }
+ (NSColor *)whiteColor { return color(1, 1, 1, 1); }
+ (NSColor *)clearColor { return color(0, 0, 0, 0); }
+ (NSColor *)redColor { return color(1, 0, 0, 1); }
+ (NSColor *)selectedTextBackgroundColor { return color(0.702, 0.843, 1, 1); }
+ (NSColor *)controlAccentColor { return color(0, 0.478, 1, 1); }
+ (NSColor *)keyboardFocusIndicatorColor { return color(0, 0.404, 0.957, 0.5); }
+ (NSColor *)alternateSelectedControlTextColor { return [self whiteColor]; }
+ (NSColor *)controlColor { return [self whiteColor]; }
+ (NSColor *)controlTextColor { return color(0, 0, 0, 0.85); }
+ (NSColor *)labelColor { return color(0, 0, 0, 0.85); }
+ (NSColor *)secondaryLabelColor { return color(0, 0, 0, 0.5); }
+ (NSColor *)disabledControlTextColor { return color(0, 0, 0, 0.25); }
+ (NSColor *)unemphasizedSelectedContentBackgroundColor { return color(0.863, 0.863, 0.863, 1); }
+ (NSArray *)alternatingContentBackgroundColors { return @[[self whiteColor], color(0.957, 0.961, 0.961, 1)]; }
+ (NSMethodSignature *)methodSignatureForSelector:(SEL)s { return [super methodSignatureForSelector:s] ?: [NSMethodSignature signatureWithObjCTypes:"@@:"]; }
+ (void)forwardInvocation:(NSInvocation *)i {  // any other named colour is a middle grey
    __unsafe_unretained NSColor *grey = nil;
    static NSColor *kept; if (!kept) kept = color(0.5, 0.5, 0.5, 1);
    if ([NSStringFromSelector(i.selector) hasSuffix:@"Color"]) grey = kept;
    [i setReturnValue:&grey];
}
- (CGColorRef)CGColor { return self.own.CGColor; }
- (NSColor *)colorUsingColorSpace:(id)s { return self; }
- (NSColor *)colorUsingColorSpaceName:(id)s { return self; }
- (NSColor *)colorWithAlphaComponent:(CGFloat)a { NSColor *c = [NSColor new]; c.own = [self.own colorWithAlphaComponent:a]; return c; }
- (NSColorSpace *)colorSpace { return [NSColorSpace sRGBColorSpace]; }
- (NSInteger)numberOfComponents { return 4; }
- (void)getComponents:(CGFloat *)c { [self.own getRed:c green:c + 1 blue:c + 2 alpha:c + 3]; }
- (void)getRed:(CGFloat *)r green:(CGFloat *)g blue:(CGFloat *)b alpha:(CGFloat *)a { [self.own getRed:r green:g blue:b alpha:a]; }
- (CGFloat)redComponent { CGFloat c[4]; [self getComponents:c]; return c[0]; }
- (CGFloat)greenComponent { CGFloat c[4]; [self getComponents:c]; return c[1]; }
- (CGFloat)blueComponent { CGFloat c[4]; [self getComponents:c]; return c[2]; }
- (CGFloat)alphaComponent { CGFloat c[4]; [self getComponents:c]; return c[3]; }
- (void)set {}
- (void)setFill {}
- (void)setStroke {}
@end

// UIFont and NSFont are the same CoreText font underneath, so NSFont hands out UIFonts. iOS has an NSFont class without these methods.
@interface MSFontMethods : NSObject
@end
@implementation MSFontMethods
#define SIZE(s) ((s) > 0 ? (s) : 13)
+ (UIFont *)systemFontOfSize:(CGFloat)s { return [UIFont systemFontOfSize:SIZE(s)]; }
+ (UIFont *)systemFontOfSize:(CGFloat)s weight:(CGFloat)w { return [UIFont systemFontOfSize:SIZE(s) weight:w]; }
+ (UIFont *)boldSystemFontOfSize:(CGFloat)s { return [UIFont boldSystemFontOfSize:SIZE(s)]; }
+ (UIFont *)monospacedDigitSystemFontOfSize:(CGFloat)s weight:(CGFloat)w { return [UIFont monospacedDigitSystemFontOfSize:SIZE(s) weight:w]; }
+ (UIFont *)menuFontOfSize:(CGFloat)s { return [UIFont systemFontOfSize:SIZE(s)]; }
+ (UIFont *)toolTipsFontOfSize:(CGFloat)s { return [UIFont systemFontOfSize:SIZE(s)]; }
+ (UIFont *)userFontOfSize:(CGFloat)s { return [UIFont fontWithName:@"Helvetica" size:SIZE(s)]; }
+ (UIFont *)controlContentFontOfSize:(CGFloat)s { return [UIFont systemFontOfSize:SIZE(s)]; }
+ (UIFont *)messageFontOfSize:(CGFloat)s { return [UIFont systemFontOfSize:SIZE(s)]; }
+ (UIFont *)fontWithName:(NSString *)n size:(CGFloat)s { return n ? [UIFont fontWithName:n size:SIZE(s)] : nil; }
+ (UIFont *)fontWithDescriptor:(UIFontDescriptor *)d size:(CGFloat)s { return d ? [UIFont fontWithDescriptor:d size:s] : nil; }
+ (CGFloat)systemFontSize { return 13; }
+ (CGFloat)smallSystemFontSize { return 11; }
+ (CGFloat)systemFontSizeForControlSize:(NSInteger)k { return k == 1 ? 11 : k == 2 ? 9 : 13; }
@end

// AppKit's traits (italic 1, bold 2) and weights (0 to 15, 5 is regular, 9 is bold).
static NSInteger weight_of(UIFont *f) {
    NSDictionary *t = CFBridgingRelease(CTFontCopyTraits((__bridge CTFontRef)f));
    CGFloat w = [t[(__bridge id)kCTFontWeightTrait] doubleValue];
    const CGFloat steps[] = {-0.7, -0.5, -0.3, -0.1, 0.15, 0.27, 0.35, 0.5, 0.6};
    const NSInteger names[] = {1, 2, 3, 5, 5, 6, 8, 9, 10, 11};
    int i = 0;
    while (i < 9 && w > steps[i]) i++;
    return names[i];
}
static NSUInteger traits_of(UIFont *f) {
    CTFontSymbolicTraits t = CTFontGetSymbolicTraits((__bridge CTFontRef)f);
    return (t & kCTFontTraitItalic ? 1 : 0) | (t & kCTFontTraitBold ? 2 : 4) | (t & kCTFontTraitCondensed ? 0x40 : 0) | (t & kCTFontTraitMonoSpace ? 0x400 : 0);
}
EX @interface NSFontManager : MSAbsorb
@end
@implementation NSFontManager
+ (NSFontManager *)sharedFontManager { static NSFontManager *m; static dispatch_once_t o; dispatch_once(&o, ^{ m = [NSFontManager new]; }); return m; }
- (NSArray *)availableFontFamilies { return UIFont.familyNames; }
- (NSArray *)availableFonts {
    NSMutableArray *a = [NSMutableArray new];
    for (NSString *f in UIFont.familyNames) [a addObjectsFromArray:[UIFont fontNamesForFamilyName:f]];
    return a;
}
- (NSArray *)availableMembersOfFontFamily:(NSString *)family {
    NSMutableArray *a = [NSMutableArray new];
    for (NSString *n in family ? [UIFont fontNamesForFamilyName:family] : @[]) {
        UIFont *f = [UIFont fontWithName:n size:12];
        if (f) [a addObject:@[n, [f.fontDescriptor objectForKey:UIFontDescriptorFaceAttribute] ?: @"Regular", @(weight_of(f)), @(traits_of(f))]];
    }
    return a.count ? a : nil;
}
- (UIFont *)fontWithFamily:(NSString *)family traits:(NSUInteger)traits weight:(NSInteger)weight size:(CGFloat)size {
    UIFont *best = nil; NSInteger least = 1000;
    for (NSString *n in family ? [UIFont fontNamesForFamilyName:family] : @[]) {
        UIFont *f = [UIFont fontWithName:n size:SIZE(size)];
        NSInteger off = labs(weight_of(f) - weight) + ((traits_of(f) & 1) != (traits & 1) ? 100 : 0) + (traits_of(f) & 0x40 ? 50 : 0);
        if (f && off < least) { best = f; least = off; }
    }
    return best;
}
- (NSUInteger)traitsOfFont:(UIFont *)f { return f ? traits_of(f) : 0; }
- (NSInteger)weightOfFont:(UIFont *)f { return f ? weight_of(f) : 5; }
- (UIFont *)convertFont:(UIFont *)f toHaveTrait:(NSUInteger)t { return [self fontWithFamily:f.familyName traits:traits_of(f) | t weight:t & 2 ? 9 : weight_of(f) size:f.pointSize] ?: f; }
- (UIFont *)convertFont:(UIFont *)f toSize:(CGFloat)s { return [f fontWithSize:s]; }
@end

EX @interface NSAppearance : MSAbsorb
@property(nonatomic) NSString *name;
@end
@implementation NSAppearance
+ (NSAppearance *)appearanceNamed:(NSString *)n { NSAppearance *a = [self new]; a.name = n; return a; }
+ (NSAppearance *)currentAppearance { return [self appearanceNamed:@"NSAppearanceNameAqua"]; }
+ (NSAppearance *)currentDrawingAppearance { return [self currentAppearance]; }
- (NSString *)bestMatchFromAppearancesWithNames:(NSArray *)n { return [n containsObject:self.name] ? self.name : n.firstObject; }
- (void)performAsCurrentDrawingAppearance:(void (^)(void))f { f(); }
@end

EX @interface NSScroller : MSAbsorb
@end
@implementation NSScroller
+ (NSInteger)preferredScrollerStyle { return 1; }  // thin bars over the content
+ (CGFloat)scrollerWidthForControlSize:(NSInteger)c scrollerStyle:(NSInteger)s { return 15; }
@end
__attribute__((constructor)) static void complete_nsfont(void) {
    Class to = object_getClass(objc_getClass("NSFont"));
    unsigned n = 0;
    Method *m = class_copyMethodList(object_getClass(MSFontMethods.class), &n);
    for (unsigned i = 0; to && i < n; i++) class_addMethod(to, method_getName(m[i]), method_getImplementation(m[i]), method_getTypeEncoding(m[i]));
    free(m);
}
// iOS has hidden classes named like some of these stand-ins, and Valve's libraries find those first. They get the stand-ins' class
// methods, which hand out the stand-ins' own objects.
#include <dlfcn.h>
extern void probe_log(const char *fmt, ...) __attribute__((weak_import));
EX void shim_complete_hidden_classes(void) {
    Dl_info self;
    dladdr((void *)shim_complete_hidden_classes, &self);
    unsigned n = 0;
    const char **names = objc_copyClassNamesForImage(self.dli_fname, &n);
    for (unsigned i = 0; i < n; i++) {
        char symbol[256];
        snprintf(symbol, sizeof symbol, "OBJC_CLASS_$_%s", names[i]);
        Class mine = (__bridge Class)dlsym(dlopen(self.dli_fname, RTLD_NOW | RTLD_NOLOAD), symbol), found = (__bridge Class)dlsym(RTLD_DEFAULT, symbol);
        if (!mine || !found || mine == found) continue;
        unsigned count = 0;
        for (Class k = mine; k && k != NSObject.class; k = class_getSuperclass(k)) {
            Method *m = class_copyMethodList(object_getClass(k), &count);
            for (unsigned j = 0; j < count; j++) {
                SEL s = method_getName(m[j]);
                if (k == mine) class_replaceMethod(object_getClass(found), s, method_getImplementation(m[j]), method_getTypeEncoding(m[j]));
                else class_addMethod(object_getClass(found), s, method_getImplementation(m[j]), method_getTypeEncoding(m[j]));
            }
            free(m);
        }
        if (probe_log) probe_log("hidden iOS class %s: completed", names[i]);
    }
    free(names);
}
