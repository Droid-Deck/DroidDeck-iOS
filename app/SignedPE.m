#import <Foundation/Foundation.h>
#include <dlfcn.h>
#include <mach/mach.h>
#include "../wine/SignedGuest.h"

extern void shell_note(const char *, ...);
extern bool shell_unlocked(void);

static uint32_t (*wineCRC)(uint32_t, const void *, int);
static void (*wineFill)(void *, size_t, uint8_t);
static void *(*createHeap)(uint32_t, void *, size_t, size_t, void *, void *);
static void *(*allocateHeap)(void *, uint32_t, size_t);
static uint8_t (*freeHeap)(void *, uint32_t, void *);
static void *(*destroyHeap)(void *);
static void *guestHeap;
static NSMutableDictionary<NSNumber *, NSNumber *> *allocations;
static NSUInteger heapBytes;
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
static NSDictionary *guestExports;

static NSDictionary *x86Call(NSString *api, NSUInteger batch) {
    NSString *symbol = @{@"kernel32.dll!GetCurrentProcessId":@"GetCurrentProcessId",
                         @"kernel32.dll!GetCurrentThreadId":@"GetCurrentThreadId",
                         @"kernel32.dll!GetSystemTimeAsFileTime":@"GetSystemTimeAsFileTime",
                         @"kernel32.dll!GetTickCount":@"GetTickCount",
                         @"kernel32.dll!QueryPerformanceCounter":@"RtlQueryPerformanceCounter"}[api];
    if (!symbol) return nil;
    void *(*lookup)(void *, const char *) = [guestExports[@"RtlFindExportedRoutineByName"] pointerValue];
    void *module = [guestExports[symbol][0] pointerValue];
    void *expected = [guestExports[symbol][1] pointerValue];
    if (!module || !expected || !lookup) return nil;
    void *proc = lookup(module, symbol.UTF8String);
    if (proc != expected) {
        shell_note("Signed Wine: x86 unresolved %s", symbol.UTF8String);
        return nil;
    }
    uint64_t output = 0;
    uint32_t value = 0;
    if (batch) {
        if ((batch != 1 && batch != 16) || ![symbol isEqualToString:@"GetCurrentProcessId"] ||
            ![NSProcessInfo.processInfo.arguments containsObject:@"--fex-bench"]) return nil;
        for (NSUInteger i = 0; i < batch; i++) {
            uint32_t pid = ((uint32_t (*)(void))proc)();
            if (!pid || (i && pid != value)) return nil;
            value = pid;
        }
        return @{@"value":@(value), @"count":@(batch), @"time":@(NSProcessInfo.processInfo.systemUptime)};
    }
    if ([symbol isEqualToString:@"GetSystemTimeAsFileTime"]) ((void (*)(uint64_t *))proc)(&output);
    else if ([symbol isEqualToString:@"RtlQueryPerformanceCounter"]) value = ((uint8_t (*)(uint64_t *))proc)(&output);
    else value = ((uint32_t (*)(void))proc)();
    shell_note("Signed Wine: x86 %s value %u, output %d, debugger %d", api.UTF8String, value, output != 0, shell_unlocked());
    return @{@"value":@(value), @"output":@(output).stringValue};
}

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

static const struct signed_guest *child;

NSString *signed_pe_callee(void *library, NSUInteger rva) {
    const char *(*lift)(const uint8_t *, size_t, size_t) = dlsym(library, "fex_lift_section");
    NSCondition *condition = sessionCondition();
    [condition lock];
    NSString *result = nil;
    if (ready && !stopping && child && child->teb && !shell_unlocked()) {
        const char *(*x86)(const uint8_t *, size_t, uint32_t, uint32_t) = dlsym(library, "fex_lift_x86");
        const char *dump = x86 ? x86(child->base+child->code_start, child->code_size,
                                       child->guest_base+child->code_start, (uint32_t)rva) : NULL;
        if (dump) result = [NSString stringWithUTF8String:dump];
    } else if (ready && !stopping && child && lift && !shell_unlocked() && rva >= child->code_start &&
        rva - child->code_start < child->code_size) {
        const char *dump = lift(child->base + child->code_start, child->code_size, rva - child->code_start);
        if (dump) {
            result = [NSString stringWithUTF8String:dump];
            shell_note("Signed Wine: FEX callee RVA %zu, PC %p", (size_t)rva, child->base + rva);
        }
    }
    [condition unlock];
    return result;
}

NSDictionary *signed_pe_lift(void *library) {
    const char *(*lift)(const uint8_t *, size_t, size_t) = dlsym(library, "fex_lift_section");
    NSCondition *condition = sessionCondition();
    [condition lock];
    NSDictionary *result = nil;
    if (ready && !stopping && child && lift) {
        vm_address_t base = (vm_address_t)child->base;
        vm_size_t copied = 0;
        NSMutableData *image = [NSMutableData dataWithLength:child->size];
        if (!vm_read_overwrite(mach_task_self(), base, child->size, (vm_address_t)image.mutableBytes, &copied)
            && copied == child->size) {
            if (child->teb) {
                // Wine stores per-thread debug_info immediately after TEB32.
                NSData *teb = [NSData dataWithBytes:child->teb length:child->loader_sp ? 0x1800 : 0x1000];
                NSMutableData *peb = [NSMutableData data];
                if (child->loader_sp) {
                    // Wine places debug channel options one page after PEB32.
                    peb.length = 8192;
                    vm_size_t read = 0;
                    if (child->loader_sp < child->stack_addr || child->loader_sp > child->stack_addr + child->stack_size - 36 ||
                        vm_read_overwrite(mach_task_self(), base-child->guest_base+child->initial_ebx, peb.length,
                                          (vm_address_t)peb.mutableBytes, &read) || read != peb.length) {
                        [condition unlock];
                        return nil;
                    }
                }
                NSData *frame = child->loader_sp ? [NSData dataWithBytes:child->stack + (child->loader_sp - child->stack_addr)
                    length:child->stack_addr + child->stack_size - 16 - child->loader_sp] : NSData.data;
                result = @{@"pe32":[image base64EncodedStringWithOptions:0], @"base":@(child->guest_base),
                           @"loaderSp":@(child->loader_sp), @"entry":@(child->entry-child->base),
                           @"eax":@(child->initial_eax), @"ebx":@(child->initial_ebx),
                           @"frame":[frame base64EncodedStringWithOptions:0],
                           @"peb":[peb base64EncodedStringWithOptions:0],
                           @"bench":@([NSProcessInfo.processInfo.arguments containsObject:@"--fex-bench"]),
                           @"params":[[NSData dataWithBytes:child->params length:child->params_size] base64EncodedStringWithOptions:0],
                           @"stack":@(child->stack_addr), @"stackSize":@(child->stack_size),
                           @"fs":@(child->teb_addr), @"teb":[teb base64EncodedStringWithOptions:0]};
                shell_note("FEX x86: Wine mapped %zu bytes, debugger %d", (size_t)copied, shell_unlocked());
                [condition unlock];
                return result;
            }
            const uint8_t *code = child->base + child->code_start;
            const char *dump = lift(code, child->code_size, child->entry - code);
            if (dump) {
                result = @{@"ir": [NSString stringWithUTF8String:dump], @"base": @(base).stringValue,
                           @"stack": @((uintptr_t)child->stack).stringValue,
                           @"image": [image base64EncodedStringWithOptions:0]};
                shell_note("Signed Wine: FEX lifted mapped Win64 child entry, debugger %d", shell_unlocked());
                shell_note("Signed Wine: code RVA %u size %u, FEX PC %p", child->code_start, child->code_size, child->entry);
                shell_note("Signed Wine: snapshot %zu bytes at %p", (size_t)copied, (void *)base);
            }
        }
    }
    [condition unlock];
    return result;
}

static int guestMain(const struct signed_guest *guest) {
    @autoreleasepool {
        NSCondition *condition = sessionCondition();
        [condition lock];
        if (!guest || !guest->entry || !guest->stack || guest->stack_size < 4096 || guest->stack_size > 65536 ||
            ready || ended || shell_unlocked()) {
            [condition unlock];
            return 80;
        }
        child = guest;
        allocations = [NSMutableDictionary dictionary];
        heapBytes = 0;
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
        if (guestHeap) {
            void *failed = destroyHeap(guestHeap);
            shell_note("Signed Wine: heap cleanup %d, outstanding blocks %zu", !failed, (size_t)allocations.count);
            if (failed || !guestStatus) guestStatus = 83;
            guestHeap = NULL;
        }
        allocations = nil;
        child = NULL;
        ready = NO;
        int status = guestStatus;
        [condition unlock];
        return status;
    }
}

static NSNumber *heapCall(NSDictionary *call) {
    NSString *name = call[@"name"];
    uintptr_t handle = [call[@"handle"] longLongValue], pointer = [call[@"pointer"] longLongValue];
    NSUInteger size = [call[@"size"] unsignedIntegerValue];
    if (handle != (uintptr_t)guestHeap) return nil;
    if ([name isEqualToString:@"RtlCreateHeap"] && !guestHeap) {
        guestHeap = createHeap(2, NULL, 0, 0, NULL, NULL);
        shell_note("Signed Wine: created Wine heap %p", guestHeap);
        return @((uintptr_t)guestHeap);
    }
    if (!guestHeap) return nil;
    if ([name isEqualToString:@"RtlAllocateHeap"] && size && size <= (16u << 20) - heapBytes && allocations.count < 128) {
        void *block = allocateHeap(guestHeap, 8, size);
        if (!block) return nil;
        heapBytes += size;
        allocations[@((uintptr_t)block)] = @(size);
        shell_note("Signed Wine: allocated %zu bytes at %p", (size_t)size, block);
        return @((uintptr_t)block);
    }
    if ([name isEqualToString:@"RtlFreeHeap"] && allocations[@(pointer)]) {
        if (!freeHeap(guestHeap, 0, (void *)pointer)) return nil;
        heapBytes -= allocations[@(pointer)].unsignedIntegerValue;
        [allocations removeObjectForKey:@(pointer)];
        shell_note("Signed Wine: freed %p, remaining %zu", (void *)pointer, (size_t)heapBytes);
        return @1;
    }
    if ([name isEqualToString:@"RtlDestroyHeap"] && !allocations.count) {
        if (destroyHeap(guestHeap)) return nil;
        shell_note("Signed Wine: destroyed Wine heap %p", guestHeap);
        guestHeap = NULL;
        return @0;
    }
    return nil;
}

static uint8_t *childBuffer(uintptr_t allocation, BOOL stack, NSUInteger offset, NSUInteger size, BOOL *writable) {
    if (allocation) {
        NSUInteger length = allocations[@(allocation)].unsignedIntegerValue;
        if (stack || offset >= length || size > length - offset) return NULL;
        *writable = YES;
        return (uint8_t *)allocation + offset;
    }
    if (stack) {
        *writable = YES;
        if (offset >= child->stack_size || size > child->stack_size - offset) return NULL;
        return (uint8_t *)child->stack + offset;
    }
    for (unsigned i = 0; i < child->count; ++i) {
        const struct signed_region *region = &child->regions[i];
        if (offset < region->start || offset - region->start >= region->length ||
            size > region->length - (offset - region->start)) continue;
        *writable = region->writable;
        return child->base + offset;
    }
    return NULL;
}

void signed_pe_call(NSDictionary *call, NSData *bytes, void (^reply)(id, NSString *)) {
    NSString *name = call[@"name"];
    uint32_t argument = bytes ? [call[@"argument"] unsignedIntValue] : 0;
    BOOL stack = bytes && [call[@"onStack"] boolValue];
    NSUInteger rva = bytes ? [call[@"rva"] unsignedIntegerValue] : 0;
    uintptr_t allocation = bytes ? [call[@"allocation"] longLongValue] : 0;
    BOOL fill = [name isEqualToString:@"RtlFillMemory"];
    NSUInteger size = bytes.length;
    BOOL live = [NSBundle.mainBundle pathForResource:@"windows" ofType:@"state"] != nil;
    if (!wineCRC || !wineFill || shell_unlocked() || getenv("WINE_IOS_JIT_SIZE") ||
        (!bytes && !live) || (bytes && ((!fill && ![name isEqualToString:@"RtlComputeCrc32"]) || !size || size > 4096))) {
        reply(nil, @"Signed Wine unavailable");
        return;
    }
    void (^work)(void) = ^{
        if (!bytes) {
            if ([name hasPrefix:@"kernel32.dll!"]) {
                NSNumber *batch = call[@"batch"];
                NSDictionary *response = !batch || [batch isKindOfClass:NSNumber.class] ? x86Call(name, batch.unsignedIntegerValue) : nil;
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (response) reply(response, nil);
                    else reply(nil, @"Wine x86 import unavailable");
                });
                return;
            }
            NSNumber *result = heapCall(call);
            BOOL twoLive = allocations.count == 2 && [name isEqualToString:@"RtlAllocateHeap"] && result.unsignedLongLongValue;
            dispatch_async(dispatch_get_main_queue(), ^{
                static BOOL cancelledOnce;
                if (twoLive && !cancelledOnce && [NSProcessInfo.processInfo.arguments containsObject:@"--cancel-live-heap-once"]) {
                    cancelledOnce = YES;
                    shell_note("Signed Wine: cancelling with two live allocations");
                    signed_pe_finish(false);
                    reply(nil, @"Cancelled Wine heap test");
                    return;
                }
                if (result) reply(@{@"value": result.stringValue}, nil);
                else reply(nil, @"Wine heap operation failed");
            });
            return;
        }
        __attribute__((objc_precise_lifetime)) NSMutableData *local = live ? nil : bytes.mutableCopy;
        uint8_t *buffer = local.mutableBytes;
        if (live) {
            BOOL writable = NO;
            buffer = childBuffer(allocation, stack, rva, size, &writable);
            if (!buffer || (fill && !writable)) {
                dispatch_async(dispatch_get_main_queue(), ^{ reply(nil, @"Invalid Wine buffer"); });
                return;
            }
            if (!fill && memcmp(buffer, bytes.bytes, size) &&
                (!writable || vm_write(mach_task_self(), (vm_address_t)buffer, (vm_offset_t)bytes.bytes, (unsigned)size))) {
                dispatch_async(dispatch_get_main_queue(), ^{ reply(nil, @"Wine child data mismatch"); });
                return;
            }
        }
        uint32_t value = 0;
        const char *region = allocation ? "heap offset" : stack ? "stack offset" : "child RVA";
        if (fill) {
            wineFill(buffer, size, (uint8_t)argument);
            if (live) shell_note("Signed Wine: RtlFillMemory %s %zu at %p, %zu bytes, first %u",
                                 region, (size_t)rva, buffer, (size_t)size, buffer[0]);
        } else {
            if (live) shell_note("Signed Wine: CRC input from %s %zu at %p", region, (size_t)rva, buffer);
            value = wineCRC(argument, buffer, (int)size);
            shell_note("Wine call: %zu bytes, CRC32 %08X, Wine thread %d, debugger %d",
                       (size_t)size, value, live, shell_unlocked());
        }
        NSMutableArray *updated = [NSMutableArray arrayWithCapacity:size];
        for (unsigned i = 0; i < size; i++) [updated addObject:@(buffer[i])];
        dispatch_async(dispatch_get_main_queue(), ^{ reply(@{@"value": @(value), @"data": updated}, nil); });
    };
    if (!live) { work(); return; }
    NSCondition *condition = sessionCondition();
    [condition lock];
    BOOL accepted = ready && child && !stopping && !request;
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
    void (*provide)(uint8_t **, unsigned, signed_guest_main) = dlsym(wine, "signed_windows_child_v4");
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
    NSArray *args = NSProcessInfo.processInfo.arguments;
    NSString *program = @"C:\\windows\\system32\\wine-call.exe";
    NSString *cwd = @"C:\\windows";
    NSUInteger at = [args indexOfObject:@"--fex-pe32"];
    if (at != NSNotFound) {
        NSString *rootPath = common.stringByResolvingSymlinksInPath;
        NSString *relative = at+1<args.count ? args[at+1] : @"";
        NSString *game = [rootPath stringByAppendingPathComponent:relative].stringByResolvingSymlinksInPath;
        if (![game hasPrefix:[rootPath stringByAppendingString:@"/"]] || ![game.pathExtension.lowercaseString isEqualToString:@"exe"] ||
            ![fm isReadableFileAtPath:game] || [game.lastPathComponent containsString:@"\""] ||
            ![fm createSymbolicLinkAtPath:[prefix stringByAppendingPathComponent:@"drive_c/game"]
                       withDestinationPath:game.stringByDeletingLastPathComponent error:nil]) {
            [fm removeItemAtPath:root error:nil];
            return @" · Game file unavailable";
        }
        cwd = @"C:\\game";
        program = [NSString stringWithFormat:@"\"C:\\game\\%@\"", game.lastPathComponent];
        shell_note("Signed Wine: requesting i386 game %s", game.lastPathComponent.UTF8String);
    }
    BOOL steamWindows = [args containsObject:@"--signed-steam-windows"];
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
                   steamWindows ? "MADEIRA_STEAM_APPPATH=C:\\windows\\system32" : NULL, NULL, NULL, NULL};
    if (at != NSNotFound) env[steamWindows ? 3 : 2] = "MADEIRA_WOW_HOLD_WINDOWS=2";
    if (at != NSNotFound && [args containsObject:@"--fex-loader"]) env[steamWindows ? 4 : 3] = "DD_FEX_LOADER=1";
    if (!start(files.fileSystemRepresentation, prefix.fileSystemRepresentation, "C:\\windows\\system32\\ddsteam.exe",
               program.UTF8String, cwd.UTF8String, env, client, shell_note, bootstrapEnded)) {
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
    for (NSString *name in @[@"RtlCompareMemory", @"RtlComputeCrc32", @"RtlImageNtHeader", @"RtlFillMemory",
                              @"RtlCreateHeap", @"RtlAllocateHeap", @"RtlFreeHeap", @"RtlDestroyHeap"]) {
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
    NSMutableDictionary *exports = [NSMutableDictionary dictionary];
    for (int i = 0; i < (modules[@"kernelbase.dll"] ? wineImageCount : 1); ++i) {
        NSDictionary *module = modules[imageNames[i]];
        uint8_t *base = !i ? nt : i == wineImageCount - 1 ? steam :
                        [imageNames[i] isEqualToString:@"lsteamclient.dll"] ? client : image(module, &rebased);
        if (!base) return @" · Wine image load failed";
        NSUInteger split = [module[@"split"] unsignedIntegerValue];
        images[i] = base;
        for (NSString *symbol in module[@"guestExports"]) {
            NSUInteger rva = [module[@"guestExports"][symbol] unsignedIntegerValue];
            if (rva < 65536 || rva >= split || rva % 4) return @" · Invalid x86 bridge export";
            NSValue *address = [NSValue valueWithPointer:base+rva];
            if ([symbol isEqualToString:@"RtlFindExportedRoutineByName"]) exports[symbol] = address;
            else exports[symbol] = @[[NSValue valueWithPointer:base], address];
        }
        writable[i] = base + split;
        initialData[i] = [NSData dataWithBytes:writable[i] length:[module[@"size"] unsignedIntegerValue] - split];
    }
    guestExports = exports.copy;
    wineCRC = crc;
    wineFill = (void *)(nt + [checks[@"RtlFillMemory"] unsignedIntegerValue]);
    createHeap = (void *)(nt + [checks[@"RtlCreateHeap"] unsignedIntegerValue]);
    allocateHeap = (void *)(nt + [checks[@"RtlAllocateHeap"] unsignedIntegerValue]);
    freeHeap = (void *)(nt + [checks[@"RtlFreeHeap"] unsignedIntegerValue]);
    destroyHeap = (void *)(nt + [checks[@"RtlDestroyHeap"] unsignedIntegerValue]);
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
