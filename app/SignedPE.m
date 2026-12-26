#import <Foundation/Foundation.h>
#include <dlfcn.h>

extern void shell_note(const char *, ...);
extern bool shell_unlocked(void);

static uint32_t (*wineCRC)(uint32_t, const void *, int);

bool signed_pe_crc(uint32_t initial, NSData *bytes, uint32_t *value) {
    if (!wineCRC || shell_unlocked() || getenv("WINE_IOS_JIT_SIZE") || bytes.length > 4096) return false;
    *value = wineCRC(initial, bytes.bytes, (int)bytes.length);
    shell_note("Wine call: %zu bytes, CRC32 %08X, debugger %d", (size_t)bytes.length, *value, shell_unlocked());
    return true;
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

static NSString *checkImages(NSDictionary *index) {
    NSDictionary *modules = index[@"modules"], *checks = index[@"checks"];
    unsigned rebased = 0, bound = 0;
    uint8_t *nt = image(modules[@"ntdll.dll"], &rebased);
    if (!nt) return @" · ntdll load failed";
    NSUInteger end = [modules[@"ntdll.dll"][@"split"] unsignedIntegerValue];
    for (NSString *name in @[@"RtlCompareMemory", @"RtlComputeCrc32", @"RtlImageNtHeader"]) {
        NSUInteger rva = [checks[name] unsignedIntegerValue];
        if (rva < 65536 || rva >= end || rva % 4) return @" · Invalid Wine export";
    }
    size_t (*compare)(const void *, const void *, size_t) = (void *)(nt + [checks[@"RtlCompareMemory"] unsignedIntegerValue]);
    uint32_t (*crc)(uint32_t, const void *, int) = (void *)(nt + [checks[@"RtlComputeCrc32"] unsignedIntegerValue]);
    if (compare("Steam", "Steel", 5) != 3 || compare("Wine", "Wine", 4) != 4 ||
        crc(0, "123456789", 9) != 0xcbf43926) return @" · Wine export check failed";
    void *(*header)(void *) = NULL;
    uint8_t *steam = NULL;
    for (NSString *name in @[@"steam.exe", @"lsteamclient.dll"]) {
        NSDictionary *module = modules[name];
        uint8_t *base = image(module, &rebased);
        if (!base) return [NSString stringWithFormat:@" · %@ load failed", name];
        if ([name isEqualToString:@"steam.exe"]) steam = base;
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
    wineCRC = crc;
    shell_note("Signed PE: %u rebases, %u imports, Proton stub OK, CRC32 CBF43926, debugger %d", rebased, bound, shell_unlocked());
    return [NSString stringWithFormat:@" · ARM64EC ntdll CRC32 passed · %u rebases · %u imports", rebased, bound];
}

NSString *signed_pe_probe(void) {
    NSString *path = [NSBundle.mainBundle pathForResource:@"signed-pe" ofType:@"json"];
    if (!path || shell_unlocked() || getenv("WINE_IOS_JIT_SIZE")) return @"";
    static NSString *result;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSData *data = [NSData dataWithContentsOfFile:path];
        NSDictionary *index = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        result = index ? checkImages(index) : @" · Invalid signed PE index";
    });
    return result;
}
