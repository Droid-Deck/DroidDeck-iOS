// Chromium's graphics library (ANGLE) is the Mac build. This makes its Metal calls fit the iPhone: its built-in shaders come compiled for
// macOS, so the phone compiles the same shaders from ANGLE's published source, and Mac-only memory modes become shared memory.
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include <dlfcn.h>
#include <objc/runtime.h>

void probe_log(const char *fmt, ...);
#define OWNED __attribute__((ns_returns_retained))  // like every method whose name begins with "new"
static NSString *source_path;
enum { MANAGED = 1, MANAGED_OPTION = 1 << 4 };  // MTLStorageModeManaged and MTLResourceStorageModeManaged exist only in the Mac headers

static IMP replace(Class c, SEL s, IMP with) {
    Method m = class_getInstanceMethod(c, s);
    if (!m) return NULL;
    IMP old = method_getImplementation(m);
    if (!class_addMethod(c, s, with, method_getTypeEncoding(m))) method_setImplementation(m, with);
    return old;
}
static bool from_angle(void *caller) { Dl_info i; return dladdr(caller, &i) && i.dli_fname && strstr(i.dli_fname, "/libGLESv2.dylib"); }
static id (*their_library)(id, SEL, dispatch_data_t, NSError **) OWNED;
OWNED static id my_library(id device, SEL s, dispatch_data_t data, NSError **error) {
    const void *p = NULL; size_t n = 0;
    dispatch_data_t whole = dispatch_data_create_map(data, &p, &n);
    // A compiled library begins with "MTLB" and then its platform: 0x8001 is macOS.
    bool mac = n > 8 && !memcmp(p, "MTLB", 4) && ((const uint8_t *)p)[4] == 1 && ((const uint8_t *)p)[5] == 0x80;
    (void)whole;
    if (!mac || !from_angle(__builtin_return_address(0))) return their_library(device, s, data, error);
    CFAbsoluteTime t = CFAbsoluteTimeGetCurrent();
    NSString *source = [NSString stringWithContentsOfFile:source_path encoding:NSUTF8StringEncoding error:nil];
    MTLCompileOptions *o = [MTLCompileOptions new];
    o.languageVersion = MTLLanguageVersion2_1;
    NSError *e = nil;
    id library = [device newLibraryWithSource:source options:o error:&e];
    probe_log("metal: Mac shader library of %zu bytes, compiled from source in %.0f ms: %s", n, (CFAbsoluteTimeGetCurrent() - t) * 1000,
              library ? "ok" : e.localizedDescription.UTF8String);
    if (error) *error = library ? nil : e;
    return library;
}
static id (*their_source)(id, SEL, NSString *, MTLCompileOptions *, NSError **) OWNED;
OWNED static id my_source(id device, SEL s, NSString *text, MTLCompileOptions *o, NSError **error) {
    NSError *e = nil;
    id library = their_source(device, s, text, o, &e);
    static int failed;
    if (!library && failed++ < 5) probe_log("metal: a shader did not compile: %.900s", e.localizedDescription.UTF8String);
    if (error) *error = library ? nil : e;
    return library;
}
static void (*their_mode)(id, SEL, NSUInteger);
static void my_mode(id d, SEL s, NSUInteger mode) { their_mode(d, s, mode == MANAGED ? MTLStorageModeShared : mode); }
static void (*their_options)(id, SEL, NSUInteger);
static void my_options(id d, SEL s, NSUInteger o) { their_options(d, s, o & ~(NSUInteger)MANAGED_OPTION); }
static id (*their_buffer)(id, SEL, NSUInteger, NSUInteger) OWNED;
OWNED static id my_buffer(id d, SEL s, NSUInteger n, NSUInteger o) { return their_buffer(d, s, n, o & ~(NSUInteger)MANAGED_OPTION); }
static id (*their_filled)(id, SEL, const void *, NSUInteger, NSUInteger) OWNED;
OWNED static id my_filled(id d, SEL s, const void *p, NSUInteger n, NSUInteger o) { return their_filled(d, s, p, n, o & ~(NSUInteger)MANAGED_OPTION); }
static id (*their_wrapped)(id, SEL, void *, NSUInteger, NSUInteger, id) OWNED;
OWNED static id my_wrapped(id d, SEL s, void *p, NSUInteger n, NSUInteger o, id done) { return their_wrapped(d, s, p, n, o & ~(NSUInteger)MANAGED_OPTION, done); }
static BOOL no(id self, SEL s) { return NO; }
// The Mac build of ANGLE starts only if the chip is in the "Mac 2" family, and asks that once, first. iPhone chips are not, though they
// do all that ANGLE needs. Every other question gets the true answer.
static BOOL (*their_family)(id, SEL, NSInteger);
static BOOL my_family(id d, SEL s, NSInteger family) {
    static int asked;
    if (family == MTLGPUFamilyMac2 && !asked && from_angle(__builtin_return_address(0))) {
        asked = 1;
        return YES;
    }
    return their_family(d, s, family);
}
static void modified(id self, SEL s, NSRange r) {}
static void synchronize(id self, SEL s, id resource) {}
static void synchronize_texture(id self, SEL s, id texture, NSUInteger slice, NSUInteger level) {}

void metal_fix(NSString *angle_shaders) {
    source_path = angle_shaders;
    id<MTLDevice> device = MTLCreateSystemDefaultDevice();
    if (!device) { probe_log("metal: no device"); return; }
    Class c = object_getClass(device);
    their_library = (void *)replace(c, @selector(newLibraryWithData:error:), (IMP)my_library);
    their_source = (void *)replace(c, @selector(newLibraryWithSource:options:error:), (IMP)my_source);
    their_buffer = (void *)replace(c, @selector(newBufferWithLength:options:), (IMP)my_buffer);
    their_filled = (void *)replace(c, @selector(newBufferWithBytes:length:options:), (IMP)my_filled);
    their_wrapped = (void *)replace(c, @selector(newBufferWithBytesNoCopy:length:options:deallocator:), (IMP)my_wrapped);
    their_family = (void *)replace(c, @selector(supportsFamily:), (IMP)my_family);
    const char *facts[] ={"isLowPower", "isRemovable", "isHeadless", "isDepth24Stencil8PixelFormatSupported"};
    for (int i = 0; i < 4; i++) class_addMethod(c, sel_registerName(facts[i]), (IMP)no, "B@:");
    Class d = object_getClass([MTLTextureDescriptor new]);
    their_mode = (void *)replace(d, @selector(setStorageMode:), (IMP)my_mode);
    their_options = (void *)replace(d, @selector(setResourceOptions:), (IMP)my_options);
    id<MTLBuffer> buffer = [device newBufferWithLength:16 options:0];
    class_addMethod(object_getClass(buffer), sel_registerName("didModifyRange:"), (IMP)modified, "v@:{_NSRange=QQ}");
    id<MTLCommandBuffer> commands = [[device newCommandQueue] commandBuffer];
    id<MTLBlitCommandEncoder> blit = [commands blitCommandEncoder];
    class_addMethod(object_getClass(blit), sel_registerName("synchronizeResource:"), (IMP)synchronize, "v@:@");
    class_addMethod(object_getClass(blit), sel_registerName("synchronizeTexture:slice:level:"), (IMP)synchronize_texture, "v@:@QQ");
    [blit endEncoding];
    probe_log("metal: %s ready (%s)", device.name.UTF8String, class_getName(c));
}
