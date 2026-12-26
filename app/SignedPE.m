#import <Foundation/Foundation.h>
#include <dlfcn.h>
#include <mach/mach.h>

extern void shell_note(const char *, ...);
extern bool shell_unlocked(void);

static uint32_t (*wineCRC)(uint32_t, const void *, int);
static void (*wineFill)(void *, size_t, uint8_t);
static NSCondition *sessionCondition(void) {
    static NSCondition *lock;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ lock = [NSCondition new]; });
    return lock;
}
static NSString *sessionRoot;
static BOOL ready, stopping, ended = YES;
static int guestStatus;
static void (^request)(void);
static NSString *const imageNames[] = {
    @"ntdll.dll",
#define DD_DLL(name) @name,
#include "../wine/SignedModules.h"
#undef DD_DLL
    @"steam.exe",
};
enum { wineImageCount = sizeof(imageNames) / sizeof(*imageNames) };
static uint8_t *images[wineImageCount], *writable[wineImageCount];
static NSData *initialData[wineImageCount];

void signed_pe_finish(bool success) {
    NSCondition *condition = sessionCondition();
    [condition lock];
    if (!ended && !stopping) {
        stopping = YES;
        guestStatus = success && ready ? 0 : 75;
        [condition broadcast];
    }
    [condition unlock];
}

static const uint8_t *childEntry;

enum { entryRVA = 4096, fixtureSize = 20480, dataRVA = 0x3000, dataSize = 16 };

NSDictionary *signed_pe_lift(void *library) {
    const char *(*lift)(const uint8_t *) = dlsym(library, "fex_lift_mapped");
    NSCondition *condition = sessionCondition();
    [condition lock];
    NSDictionary *result = nil;
    if (ready && !stopping && childEntry && lift) {
        vm_address_t base = (vm_address_t)childEntry - entryRVA;
        vm_size_t copied = 0;
        NSMutableData *image = [NSMutableData dataWithLength:fixtureSize];
        if (!vm_read_overwrite(mach_task_self(), base, fixtureSize, (vm_address_t)image.mutableBytes, &copied)
            && copied == fixtureSize) {
            const char *dump = lift(childEntry);
            if (dump) {
                result = @{@"ir": [NSString stringWithUTF8String:dump], @"base": @(base).stringValue,
                           @"image": [image base64EncodedStringWithOptions:0]};
                shell_note("Signed Wine: FEX lifted mapped Win64 child entry, debugger %d", shell_unlocked());
                shell_note("Signed Wine: snapshot %zu bytes at %p", (size_t)copied, (void *)base);
            }
        }
    }
    [condition unlock];
    return result;
}

static int guestMain(const uint8_t *entry) {
    @autoreleasepool {
        NSCondition *condition = sessionCondition();
        [condition lock];
        if (!entry || ready || ended || shell_unlocked()) {
            [condition unlock];
            return 80;
        }
        childEntry = entry;
        ready = YES;
        [condition broadcast];
        while (!stopping || request) {
            NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:30];
            while (!request && !stopping) {
                if (![condition waitUntilDate:deadline] && !request && !stopping) {
                    stopping = YES;
                    guestStatus = 76;
                }
            }
            void (^work)(void) = request;
            request = nil;
            if (work) {
                [condition unlock];
                work();
                [condition lock];
            }
        }
        childEntry = NULL;
        ready = NO;
        int status = guestStatus;
        [condition unlock];
        return status;
    }
}

void signed_pe_call(NSString *name, uint32_t argument, NSData *bytes, NSUInteger rva, NSUInteger size,
                    void (^reply)(id, NSString *)) {
    BOOL fill = [name isEqualToString:@"RtlFillMemory"];
    if (!wineCRC || !wineFill || shell_unlocked() || getenv("WINE_IOS_JIT_SIZE") ||
        (!fill && ![name isEqualToString:@"RtlComputeCrc32"]) ||
        bytes.length != dataSize || !size || rva < dataRVA || rva >= dataRVA + dataSize ||
        size > dataRVA + dataSize - rva) {
        reply(nil, @"Signed Wine unavailable");
        return;
    }
    BOOL live = [NSBundle.mainBundle pathForResource:@"windows" ofType:@"state"] != nil;
    void (^work)(void) = ^{
        uint8_t local[dataSize], *region = local;
        if (live) {
            region = (uint8_t *)childEntry + (dataRVA - entryRVA);
            if (fill && vm_write(mach_task_self(), (vm_address_t)region, (vm_offset_t)bytes.bytes, dataSize)) {
                dispatch_async(dispatch_get_main_queue(), ^{ reply(nil, @"Wine child data is not writable"); });
                return;
            }
            if (memcmp(region, bytes.bytes, dataSize)) {
                dispatch_async(dispatch_get_main_queue(), ^{ reply(nil, @"Wine child data mismatch"); });
                return;
            }
        } else memcpy(local, bytes.bytes, dataSize);
        uint8_t *buffer = region + (rva - dataRVA);
        uint32_t value = 0;
        if (fill) {
            wineFill(buffer, size, (uint8_t)argument);
            if (live) shell_note("Signed Wine: RtlFillMemory child RVA %zu at %p, %zu bytes, first %u",
                                 (size_t)rva, buffer, (size_t)size, buffer[0]);
        } else {
            if (live) shell_note("Signed Wine: CRC input from child RVA %zu at %p", (size_t)rva, buffer);
            value = wineCRC(argument, buffer, (int)size);
            shell_note("Wine call: %zu bytes, CRC32 %08X, Wine thread %d, debugger %d",
                       (size_t)size, value, live, shell_unlocked());
        }
        NSMutableArray *updated = [NSMutableArray arrayWithCapacity:dataSize];
        for (unsigned i = 0; i < dataSize; i++) [updated addObject:@(region[i])];
        dispatch_async(dispatch_get_main_queue(), ^{ reply(@{@"value": @(value), @"data": updated}, nil); });
    };
    if (!live) { work(); return; }
    NSCondition *condition = sessionCondition();
    [condition lock];
    BOOL accepted = ready && childEntry && !stopping && !request;
    if (accepted) {
        request = work;
        [condition signal];
    }
    [condition unlock];
    if (!accepted) reply(nil, @"Wine guest thread unavailable");
}

static uint8_t *image(NSDictionary *module, unsigned *rebased) {
    NSString *path = [NSBundle.mainBundle.privateFrameworksPath stringByAppendingPathComponent:module[@"library"]];
    void *lib = dlopen(path.fileSystemRepresentation, RTLD_NOW | RTLD_LOCAL | RTLD_FIRST);
    if (!lib) {
        shell_note("Signed PE: %s", dlerror());
        return NULL;
    }
    uint8_t *base = dlsym(lib, "pe_image");
    NSUInteger split = [module[@"split"] unsignedIntegerValue], size = [module[@"size"] unsignedIntegerValue];
    if (!base || split >= size || dlsym(lib, "pe_data") != base + split || memcmp(base, "MZ", 2)) return NULL;
    for (NSArray *pair in module[@"rebases"]) {
        NSUInteger slot = [pair[0] unsignedIntegerValue], target = [pair[1] unsignedIntegerValue];
        if (slot < split || slot > size - 8 || slot % 8 || target >= size ||
            *(uintptr_t *)(base + slot) != (uintptr_t)(base + target)) {
            shell_note("Signed PE: invalid rebase at %lx", (unsigned long)slot);
            return NULL;
        }
        ++*rebased;
    }
    return base;
}

static void bootstrapEnded(int code) {
    NSCondition *condition = sessionCondition();
    shell_note("Signed Wine: session ended %d, debugger %d", code, shell_unlocked());
    [condition lock];
    for (int i = 0; i < wineImageCount; ++i)
        memcpy(writable[i], initialData[i].bytes, initialData[i].length);
    [NSFileManager.defaultManager removeItemAtPath:sessionRoot error:nil];
    sessionRoot = nil;
    ended = YES;
    ready = NO;
    [condition broadcast];
    [condition unlock];
}

static NSString *bootstrap(void *wine) {
    void (*provide)(uint8_t **, unsigned, int (*)(const uint8_t *)) = dlsym(wine, "signed_windows_child");
    if (!provide) return @"";
    for (int i = 0; i < wineImageCount; ++i)
        if (!images[i]) return @" · Missing Wine modules";
    NSCondition *condition = sessionCondition();
    [condition lock];
    BOOL busy = !ended;
    [condition unlock];
    if (busy) return @" · Wine is still stopping";
    bool (*start)(const char *, const char *, const char *, const char *, const char *, char *const *,
                  void *, void (*)(const char *, ...), void (*)(int)) = dlsym(wine, "windows_start");
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *support = NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES)[0];
    NSString *common = [support stringByAppendingPathComponent:@"home/Steam/steamapps/common"];
    NSString *share = nil;
    for (NSString *name in [fm contentsOfDirectoryAtPath:common error:nil]) {
        if (![name hasPrefix:@"Proton "]) continue;
        NSString *path = [[common stringByAppendingPathComponent:name] stringByAppendingPathComponent:@"files/share"];
        if ([fm fileExistsAtPath:[path stringByAppendingPathComponent:@"default_pfx_arm64/system.reg"]]) { share = path; break; }
    }
    if (!share || !start) return @" · Wine bootstrap unavailable";
    NSString *root = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    NSString *prefix = [root stringByAppendingPathComponent:@"pfx"];
    NSString *files = [root stringByAppendingPathComponent:@"windows"];
    NSString *own = [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES)[0] stringByAppendingPathComponent:@"windows"];
    NSString *system = [prefix stringByAppendingPathComponent:@"drive_c/windows/system32"];
    if (![fm createDirectoryAtPath:files withIntermediateDirectories:YES attributes:nil error:nil] ||
        ![fm copyItemAtPath:[share stringByAppendingPathComponent:@"default_pfx_arm64"] toPath:prefix error:nil]) {
        [fm removeItemAtPath:root error:nil];
        return @" · Prefix staging failed";
    }
    NSString *schema = [share.stringByDeletingLastPathComponent stringByAppendingPathComponent:@"lib/wine/aarch64-windows/apisetschema.dll"];
    for (NSString *dir in @[@"arm64ec-windows", @"aarch64-windows"]) {
        NSString *src = [own stringByAppendingPathComponent:dir];
        NSString *dst = [files stringByAppendingPathComponent:dir];
        NSArray *names = [fm contentsOfDirectoryAtPath:src error:nil];
        BOOL ok = names.count && [fm createDirectoryAtPath:dst withIntermediateDirectories:NO attributes:nil error:nil];
        for (NSString *name in names) {
            if (!ok) break;
            ok = [fm createSymbolicLinkAtPath:[dst stringByAppendingPathComponent:name]
                          withDestinationPath:[src stringByAppendingPathComponent:name] error:nil];
        }
        if (!ok || (![names containsObject:@"apisetschema.dll"] &&
                    ![fm copyItemAtPath:schema toPath:[dst stringByAppendingPathComponent:@"apisetschema.dll"] error:nil])) {
            [fm removeItemAtPath:root error:nil];
            return @" · Wine modules unavailable";
        }
    }
    for (NSString *dir in @[@"i386-windows", @"compat"])
        [fm createSymbolicLinkAtPath:[files stringByAppendingPathComponent:dir] withDestinationPath:[own stringByAppendingPathComponent:dir] error:nil];
    [fm createSymbolicLinkAtPath:[files stringByAppendingPathComponent:@"nls"] withDestinationPath:[share stringByAppendingPathComponent:@"wine/nls"] error:nil];
    if (![fm copyItemAtPath:[NSBundle.mainBundle pathForResource:@"windows" ofType:@"state"]
                    toPath:[files stringByAppendingPathComponent:@"windows.state"] error:nil] ||
        ![fm copyItemAtPath:[NSBundle.mainBundle pathForResource:@"wine-call" ofType:@"bin"]
                    toPath:[system stringByAppendingPathComponent:@"wine-call.exe"] error:nil] ||
        ![fm copyItemAtPath:[NSBundle.mainBundle pathForResource:@"steam-helper" ofType:@"bin"]
                    toPath:[system stringByAppendingPathComponent:@"ddsteam.exe"] error:nil]) {
        [fm removeItemAtPath:root error:nil];
        return @" · Wine files unavailable";
    }
    BOOL steamWindows = [NSProcessInfo.processInfo.arguments containsObject:@"--signed-steam-windows"];
    void *client = NULL;
    if (steamWindows) {
        NSString *steam = [prefix stringByAppendingPathComponent:@"drive_c/Program Files (x86)/Steam"];
        if (![fm createDirectoryAtPath:steam withIntermediateDirectories:YES attributes:nil error:nil]) {
            [fm removeItemAtPath:root error:nil];
            return @" · Steam prefix unavailable";
        }
        static void *app;
        if (!app) {
            NSString *bundle = NSBundle.mainBundle.bundlePath;
            app = dlopen([bundle stringByAppendingPathComponent:@"app.dylib"].fileSystemRepresentation, RTLD_NOW | RTLD_GLOBAL);
        }
        void *(*load)(void) = app ? dlsym(app, "signed_probe_client") : NULL;
        void *library = load ? load() : NULL;
        if (!library || !dlsym(library, "CreateInterface")) {
            shell_note("Signed Wine: gameclient load failed: %s", dlerror() ?: "missing interface");
            [fm removeItemAtPath:root error:nil];
            return @" · Signed Steam library unavailable";
        }
        client = library;
        shell_note("Signed Wine: resolved Steam gameclient CreateInterface, debugger %d", shell_unlocked());
    }
    provide(images, wineImageCount, guestMain);
    [condition lock];
    sessionRoot = root;
    ended = stopping = ready = NO;
    guestStatus = 75;
    [condition unlock];
    char *env[] = {"NO_SWAP_FILE=1", steamWindows ? "MADEIRA_STEAM_APPID=0" : "MADEIRA_NO_STEAM_IDENTITY=1",
                   steamWindows ? "MADEIRA_STEAM_APPPATH=C:\\windows\\system32" : NULL, NULL};
    if (!start(files.fileSystemRepresentation, prefix.fileSystemRepresentation, "C:\\windows\\system32\\ddsteam.exe",
               "C:\\windows\\system32\\wine-call.exe", "C:\\windows", env, client, shell_note, bootstrapEnded)) {
        bootstrapEnded(77);
        return @" · Wine startup rejected";
    }
    [condition lock];
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:30];
    while (!ended && !ready && [condition waitUntilDate:deadline]) {}
    BOOL started = ready;
    if (!started) stopping = YES;
    [condition unlock];
    return started ? @" · Wine process initialized" : @" · Wine startup failed";
}

static NSString *checkImages(NSDictionary *index) {
    NSDictionary *modules = index[@"modules"], *checks = index[@"checks"];
    unsigned rebased = 0, bound = 0;
    uint8_t *nt = image(modules[@"ntdll.dll"], &rebased);
    if (!nt) return @" · ntdll load failed";
    NSUInteger end = [modules[@"ntdll.dll"][@"split"] unsignedIntegerValue];
    for (NSString *name in @[@"RtlCompareMemory", @"RtlComputeCrc32", @"RtlImageNtHeader", @"RtlFillMemory"]) {
        NSUInteger rva = [checks[name] unsignedIntegerValue];
        if (rva < 65536 || rva >= end || rva % 4) return @" · Invalid Wine export";
    }
    size_t (*compare)(const void *, const void *, size_t) = (void *)(nt + [checks[@"RtlCompareMemory"] unsignedIntegerValue]);
    uint32_t (*crc)(uint32_t, const void *, int) = (void *)(nt + [checks[@"RtlComputeCrc32"] unsignedIntegerValue]);
    if (compare("Steam", "Steel", 5) != 3 || compare("Wine", "Wine", 4) != 4 ||
        crc(0, "123456789", 9) != 0xcbf43926) return @" · Wine export check failed";
    void *(*header)(void *) = NULL;
    uint8_t *steam = NULL, *client = NULL;
    for (NSString *name in @[@"steam.exe", @"lsteamclient.dll"]) {
        NSDictionary *module = modules[name];
        uint8_t *base = image(module, &rebased);
        if (!base) return [NSString stringWithFormat:@" · %@ load failed", name];
        if ([name isEqualToString:@"steam.exe"]) steam = base;
        else client = base;
        for (NSString *symbol in module[@"imports"]) {
            NSArray *pair = module[@"imports"][symbol];
            NSUInteger slot = [pair[0] unsignedIntegerValue], target = [pair[1] unsignedIntegerValue];
            if (slot < [module[@"split"] unsignedIntegerValue] || slot > [module[@"size"] unsignedIntegerValue] - 8 ||
                slot % 8 || target < 65536 || target >= end || target % 4) return @" · Invalid Wine import";
            void **entry = (void **)(base + slot);
            *entry = nt + target;
            if ([symbol isEqualToString:@"RtlImageNtHeader"]) {
                NSUInteger stub = [module[@"headerStub"] unsignedIntegerValue];
                if (stub < 65536 || stub >= [module[@"split"] unsignedIntegerValue] - 12 ||
                    target != [checks[symbol] unsignedIntegerValue]) return @" · Invalid Proton stub";
                header = (void *)(base + stub);
            }
            ++bound;
        }
        if (header && header(base) != base + [module[@"header"] unsignedIntegerValue]) return @" · Import call failed";
    }
    if (!header || bound != 10) return @" · Missing Wine imports";
    if (!steam || header(steam) != steam + [modules[@"steam.exe"][@"header"] unsignedIntegerValue])
        return @" · Proton header check failed";
    for (int i = 0; i < (modules[@"kernelbase.dll"] ? wineImageCount : 1); ++i) {
        NSDictionary *module = modules[imageNames[i]];
        uint8_t *base = !i ? nt : i == wineImageCount - 1 ? steam :
                        [imageNames[i] isEqualToString:@"lsteamclient.dll"] ? client : image(module, &rebased);
        if (!base) return @" · Wine image load failed";
        NSUInteger split = [module[@"split"] unsignedIntegerValue];
        images[i] = base;
        writable[i] = base + split;
        initialData[i] = [NSData dataWithBytes:writable[i] length:[module[@"size"] unsignedIntegerValue] - split];
    }
    wineCRC = crc;
    wineFill = (void *)(nt + [checks[@"RtlFillMemory"] unsignedIntegerValue]);
    shell_note("Signed PE: %u rebases, %u imports, Proton stub OK, CRC32 CBF43926, debugger %d", rebased, bound, shell_unlocked());
    return [NSString stringWithFormat:@" · ARM64EC ntdll CRC32 passed · %u rebases · %u imports", rebased, bound];
}

NSString *signed_pe_probe(void *wine) {
    NSString *path = [NSBundle.mainBundle pathForResource:@"signed-pe" ofType:@"json"];
    if (!path || shell_unlocked() || getenv("WINE_IOS_JIT_SIZE")) return @"";
    static NSString *result;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSData *data = [NSData dataWithContentsOfFile:path];
        NSDictionary *index = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        result = index ? checkImages(index) : @" · Invalid signed PE index";
    });
    return wineCRC ? [result stringByAppendingString:bootstrap(wine)] : result;
}
