// SPDX-License-Identifier: GPL-3.0-only
// Exercise the real Steam layout and fallback using only private temporary files.
#import <Foundation/Foundation.h>
#include <sys/clonefile.h>
#include <errno.h>
#if !TARGET_OS_SIMULATOR
#error Requires iOS Simulator
#endif

static bool fail_copy, fail_all;
static unsigned copies;
static int copy_resource(const char *src, const char *dst, uint32_t flags) {
    copies++;
    if (fail_all || (fail_copy && strstr(src, "/42/"))) { errno = ENOSPC; return -1; }
    return clonefile(src, dst, flags);
}
#define clonefile copy_resource
// Do not schedule a real network update after valve_use().
#define dispatch_after(...) ((void)0)
#import "../app/ValveUpdate.m"
#undef dispatch_after
#undef clonefile
void shell_note(const char *fmt, ...) {}

static NSString *read_file(NSString *file) {
    return [NSString stringWithContentsOfFile:file encoding:NSUTF8StringEncoding error:nil];
}

int main(void) { @autoreleasepool {
    base = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    NSString *steam = [base stringByAppendingPathComponent:@"Steam"];
    NSString *live = [steam stringByAppendingPathComponent:@"menu.txt"];
    NSString *stamp = [steam stringByAppendingPathComponent:@"laid_out"];
    for (NSString *v in @[@"41", @"42"]) {
        NSString *source = at(v, @"public_all/menu.txt");
        if (![FM createDirectoryAtPath:source.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil] ||
            ![v writeToFile:source atomically:YES encoding:NSUTF8StringEncoding error:nil]) abort();
        // Each fixture represents an installed version including the Windows supplement.
        NSString *legacy = at(v, @"bins_misc_linuxarm64/legacycompat");
        if (![FM createDirectoryAtPath:legacy withIntermediateDirectories:YES attributes:nil error:nil] ||
            ![FM createDirectoryAtPath:at(v, @"have") withIntermediateDirectories:YES attributes:nil error:nil] ||
            ![v writeToFile:[legacy stringByAppendingPathComponent:@"file"] atomically:YES encoding:NSUTF8StringEncoding error:nil]) abort();
        mark(v, @"have/bins_misc_linuxarm64");
        mark(v, @"complete");
    }
    mark(@"41", @"good");
    if (!lay_shared(@"41", steam) || ![read_file(live) isEqual:@"41"]) abort();
    copies = 0;
    bool cached = lay_shared(@"41", steam) && !copies;
    fail_copy = true;
    bool failed = !lay_shared(choose(), steam);
    fail_copy = false;
    bool stale = [read_file(stamp) isEqual:@"41"] && ![read_file(live) isEqual:@"41"];
    bool restored = lay_shared(@"41", steam) && [read_file(live) isEqual:@"41"] && [read_file(stamp) isEqual:@"41"];
    fail_all = true;
    bool blocked = !valve_use(steam) && !has(@"42", @"tried");
    fail_all = false;
    fail_copy = true;
    bool recovered = [valve_use(steam) isEqual:at(@"41", @"")] && [read_file(live) isEqual:@"41"] &&
                     [choose() isEqual:@"42"] && !has(@"42", @"tried");
    fail_copy = false;
    bool retry = [valve_use(steam) isEqual:at(@"42", @"")] && [read_file(live) isEqual:@"42"] && has(@"42", @"tried");
    bool fallback = [choose() isEqual:@"41"] && lay_shared(choose(), steam) && [read_file(live) isEqual:@"41"];
    bool missing = !lay_shared(@"43", steam) && [read_file(live) isEqual:@"41"] && [read_file(stamp) isEqual:@"41"];
    printf("cached=%d failedCopy=%d stale=%d restored=%d retry=%d fallback=%d missingRejected=%d blocked=%d recovered=%d\n",
           cached, failed, stale, restored, retry, fallback, missing, blocked, recovered);
    if (![FM removeItemAtPath:base error:nil]) abort();
    return !(cached && failed && !stale && restored && retry && fallback && missing && blocked && recovered);
}}
