// SPDX-License-Identifier: GPL-3.0-only
// Simulator only. No network or installed runtime. Test real directory updates in a fresh temporary root.
#import <Foundation/Foundation.h>
#include <stdio.h>
#include <errno.h>
#if !TARGET_OS_SIMULATOR
#error Requires iOS Simulator
#endif
static NSString *root, *scenario;
static NSData *zipData;
static int requests;
static NSArray *folders(NSSearchPathDirectory d, NSSearchPathDomainMask mask, BOOL expand) { return @[root]; }
@interface FixtureBundle : NSObject
@end
@implementation FixtureBundle
+ (instancetype)mainBundle { return [self new]; }
- (NSString *)pathForResource:(NSString *)name ofType:(NSString *)ext { return [root stringByAppendingPathComponent:@"pack.json"]; }
@end
@interface FixtureFiles : NSFileManager
@end
@implementation FixtureFiles
+ (instancetype)defaultManager { return [self new]; }
- (BOOL)moveItemAtPath:(NSString *)src toPath:(NSString *)dst error:(NSError **)error {
    if ([scenario isEqual:@"commit-error"]) return NO;
    return [super moveItemAtPath:src toPath:dst error:error];
}
@end
static int __attribute__((unused)) commit(const char *a, const char *b, unsigned flags) {
    if ([scenario isEqual:@"commit-error"]) { errno = EIO; return -1; }
    return renamex_np(a,b,flags);
}
static int move_zip(const char *a, const char *b) {
    if ([scenario isEqual:@"stale-zip"]) { errno = EIO; return -1; }
    return rename(a,b);
}
@interface FixtureSession : NSObject
@property(copy) void (^work)(void);
@end
@implementation FixtureSession
+ (instancetype)sharedSession { return [self new]; }
- (void)resume { self.work(); }
- (NSURLSessionDownloadTask *)downloadTaskWithRequest:(NSURLRequest *)request
    completionHandler:(void (^)(NSURL *,NSURLResponse *,NSError *))reply {
    self.work = ^{
        requests++;
        NSURL *tmp = [NSURL fileURLWithPath:[root stringByAppendingPathComponent:@"source"]];
        if (![zipData writeToURL:tmp atomically:YES]) abort();
        NSInteger status = [scenario isEqual:@"http"] ? 503 : 200;
        reply(tmp,[[NSHTTPURLResponse alloc] initWithURL:request.URL statusCode:status HTTPVersion:nil headerFields:nil],nil);
    };
    return (id)self;
}
@end
#define NSSearchPathForDirectoriesInDomains folders
#define NSBundle FixtureBundle
#define NSURLSession FixtureSession
#define NSFileManager FixtureFiles
#define rename move_zip
#define renamex_np commit
#import "../app/ValveUpdate.m"
#undef NSSearchPathForDirectoriesInDomains
#undef NSBundle
#undef NSURLSession
#undef NSFileManager
#undef rename
#undef renamex_np
void shell_note(const char *fmt, ...) {}
int main(void) { @autoreleasepool {
    if (NSBundle.mainBundle.bundleIdentifier) return 2;
    // Test-owned text in a small deterministic ZIP, never executable code.
    NSData *good = [[NSData alloc] initWithBase64EncodedString:@"UEsDBBQAAAAAAAAAIQDuQOUFBwAAAAcAAAAXAAAAbGVnYWN5Y29tcGF0L3NhbXBsZS50eHRmaXh0dXJlUEsBAhQDFAAAAAAAAAAhAO5A5QUHAAAABwAAABcAAAAAAAAAAAAAAIABAAAAAGxlZ2FjeWNvbXBhdC9zYW1wbGUudHh0UEsFBgAAAAABAAEARQAAADwAAAAAAA==" options:0];
    int failed=0;
    NSArray *cases=@[@"first",@"replace",@"commit-error",@"wrong-size",@"wrong-hash",@"stale-zip",@"http",@"malformed",@"staging"];
    for (NSString *name in cases) @autoreleasepool {
        scenario=name;
        requests=0;
        root=[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        if (![FM createDirectoryAtPath:root withIntermediateDirectories:NO attributes:nil error:nil]) abort();
        NSString *live=[root stringByAppendingPathComponent:@"windows"];
        if (![windows_folder() isEqual:live]) abort();
        NSString *old=[live stringByAppendingPathComponent:@"previous"];
        BOOL first=[name isEqual:@"first"];
        if (!first && (![FM createDirectoryAtPath:live withIntermediateDirectories:NO attributes:nil error:nil] ||
                       ![good writeToFile:old atomically:YES])) abort();
        zipData=[name isEqual:@"malformed"] ? [@"invalid" dataUsingEncoding:NSUTF8StringEncoding] : good;
        if ([name isEqual:@"stale-zip"] && ![good writeToFile:[live stringByAppendingPathExtension:@"zip"] atomically:YES]) abort();
        if ([name isEqual:@"staging"] && ![good writeToFile:[live stringByAppendingString:@".new"] atomically:YES]) abort();
        NSString *hash=[name isEqual:@"wrong-hash"] ? sha256(NSData.data) : sha256(zipData);
        NSDictionary *manifest=@{@"url":@"https://example.invalid/fixture.zip", @"sha256":hash,
                                 @"size":@(zipData.length+[name isEqual:@"wrong-size"])};
        if (![[NSJSONSerialization dataWithJSONObject:manifest options:0 error:nil] writeToFile:[root stringByAppendingPathComponent:@"pack.json"] atomically:YES]) abort();
        BOOL ok=windows_download(^(double part){});
        BOOL success=first || [name isEqual:@"replace"] || [name isEqual:@"staging"];
        BOOL previous=[[NSData dataWithContentsOfFile:old] isEqual:good];
        BOOL payload=[FM fileExistsAtPath:[live stringByAppendingPathComponent:@"legacycompat/sample.txt"]];
        BOOL pass=ok==success && windows_here()==success && previous==!success && payload==success && requests==1 &&
            ![FM fileExistsAtPath:[live stringByAppendingString:@".new"]] && ![FM fileExistsAtPath:[live stringByAppendingString:@".zip"]];
        printf("%s installed=%d previous=%d pass=%d\n",name.UTF8String,ok,previous,pass);
        if(!pass) failed++;
        if (![FM removeItemAtPath:root error:nil]) abort();
    }
    printf("cases=%lu failures=%d\n",(unsigned long)cases.count,failed);
    return failed!=0;
}}
