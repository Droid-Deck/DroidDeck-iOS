// SPDX-License-Identifier: GPL-3.0-only
// Isolated simulator regression. Only this test supplies transport responses.
#import <Foundation/Foundation.h>
#if !TARGET_OS_SIMULATOR
#error Requires iOS Simulator
#endif
static NSString *dir, *scenario;
static NSUInteger macCalls, linuxCalls, downloads;
static NSData *package;
static NSString *digest;
static NSString *sha256(NSData *d);
typedef void (^Reply)(NSURL *, NSURLResponse *, NSError *);

@interface FakeTask : NSObject
@property(copy) void (^work)(void);
@end
@implementation FakeTask
- (void)resume { self.work(); }
@end
@interface FixtureTransport : NSObject
+ (instancetype)sharedSession;
- (NSURLSessionDownloadTask *)downloadTaskWithRequest:(NSURLRequest *)request completionHandler:(Reply)reply;
@end
@implementation FixtureTransport
+ (instancetype)sharedSession { return [self new]; }
- (NSURLSessionDownloadTask *)downloadTaskWithRequest:(NSURLRequest *)request completionHandler:(Reply)reply {
    FakeTask *task = [FakeTask new];
    task.work = ^{
        NSString *name = request.URL.lastPathComponent;
        BOOL mac = [name isEqual:@"steam_client_osx"], linuxList = [name isEqual:@"steam_client_linuxarm64"];
        if (mac) macCalls++;
        if (linuxList) linuxCalls++;
        BOOL offline = [scenario isEqual:@"offline"] && linuxList;
        BOOL denied = [scenario isEqual:@"denied"] && linuxList;
        BOOL payload = [scenario isEqual:@"payload"] && !mac && !linuxList;
        if (payload) downloads++;
        if (offline || denied || payload) {
            NSInteger code = denied ? NSURLErrorDataNotAllowed : NSURLErrorNotConnectedToInternet;
            reply(nil,nil,[NSError errorWithDomain:NSURLErrorDomain code:code userInfo:nil]);
            return;
        }
        int status = linuxList && [scenario isEqual:@"http"] ? 403 : 200;
        NSData *body;
        if (mac || linuxList) {
            NSString *p = mac ? ([scenario isEqual:@"no-mac"] ? @"other" : @"bins_osx") : [scenario isEqual:@"absent"] ? @"other" : @"bins_misc_linuxarm64";
            NSString *hash = linuxList && [scenario isEqual:@"bad-hash"] ? sha256(NSData.data) : digest;
            NSString *list = [NSString stringWithFormat:@"\"version\" \"42\" \"%@\" { \"file\" \"%@.zip\" \"size\" \"%lu\" \"sha2\" \"%@\" }",p,p,(unsigned long)package.length,hash];
            body = [list dataUsingEncoding:NSUTF8StringEncoding];
        } else {
            if (![name hasSuffix:@".zip"]) abort();
            downloads++;
            body = package;
        }
        NSURL *tmp = [NSURL fileURLWithPath:[dir stringByAppendingPathComponent:NSUUID.UUID.UUIDString]];
        if (![body writeToURL:tmp atomically:YES]) abort();
        reply(tmp,[[NSHTTPURLResponse alloc] initWithURL:request.URL statusCode:status HTTPVersion:nil headerFields:nil],nil);
    };
    return (id)task;
}
@end
#define NSURLSession FixtureTransport
#import "../app/ValveUpdate.m"
#undef NSURLSession
void shell_note(const char *fmt, ...) {}

int main(void) { @autoreleasepool {
    if (NSBundle.mainBundle.bundleIdentifier) return 2;
    // Tiny ZIP with three test-owned text files, generated once for a deterministic fixture.
    package = [[NSData alloc] initWithBase64EncodedString:@"UEsDBBQAAAAAAAAAIQDuQOUFBwAAAAcAAAAhAAAAbGVnYWN5Y29tcGF0L2lzY3JpcHRldmFsdWF0b3IuZXhlZml4dHVyZVBLAwQUAAAAAAAAACEA7kDlBQcAAAAHAAAADwAAAHN0ZWFtY2xpZW50LmRsbGZpeHR1cmVQSwMEFAAAAAAAAAAhAO5A5QUHAAAABwAAABEAAABzdGVhbWNsaWVudDY0LmRsbGZpeHR1cmVQSwECFAMUAAAAAAAAACEA7kDlBQcAAAAHAAAAIQAAAAAAAAAAAAAAgAEAAAAAbGVnYWN5Y29tcGF0L2lzY3JpcHRldmFsdWF0b3IuZXhlUEsBAhQDFAAAAAAAAAAhAO5A5QUHAAAABwAAAA8AAAAAAAAAAAAAAIABRgAAAHN0ZWFtY2xpZW50LmRsbFBLAQIUAxQAAAAAAAAAIQDuQOUFBwAAAAcAAAARAAAAAAAAAAAAAACAAXoAAABzdGVhbWNsaWVudDY0LmRsbFBLBQYAAAAAAwADAMsAAACwAAAAAAA=" options:0];
    digest = sha256(package);
    int failed = 0;
    for (NSString *name in @[@"offline", @"http", @"absent", @"bad-hash", @"no-mac", @"payload", @"ok", @"lost-files", @"empty", @"unrelated", @"missing64", @"zero", @"denied"]) {
        scenario = name;
        dir = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        base = dir;
        macCalls = linuxCalls = downloads = 0;
        [FM createDirectoryAtPath:at(@"41",@"") withIntermediateDirectories:YES attributes:nil error:nil];
        [FM createDirectoryAtPath:at(@"41",@"have") withIntermediateDirectories:YES attributes:nil error:nil];
        [FM createDirectoryAtPath:at(@"41",@"bins_misc_linuxarm64/legacycompat") withIntermediateDirectories:YES attributes:nil error:nil];
        [@"previous" writeToFile:at(@"41",@"bins_misc_linuxarm64/legacycompat/iscriptevaluator.exe") atomically:YES encoding:NSUTF8StringEncoding error:nil];
        for (NSString *dll in @[@"steamclient.dll", @"steamclient64.dll"])
            [@"x" writeToFile:at(@"41", [@"bins_misc_linuxarm64" stringByAppendingPathComponent:dll]) atomically:YES encoding:NSUTF8StringEncoding error:nil];
        [@"old" writeToFile:at(@"41",@"have/bins_misc_linuxarm64") atomically:YES encoding:NSUTF8StringEncoding error:nil];
        mark(@"41",@"complete"); mark(@"41",@"good");
        BOOL repair = [@[@"lost-files", @"empty", @"unrelated", @"missing64", @"zero"] containsObject:name];
        if (repair) {
            [FM createDirectoryAtPath:at(@"42",@"have") withIntermediateDirectories:YES attributes:nil error:nil];
            [digest writeToFile:at(@"42",@"have/bins_misc_linuxarm64") atomically:YES encoding:NSUTF8StringEncoding error:nil];
            if ([name isEqual:@"empty"]) [FM createDirectoryAtPath:at(@"42",@"bins_misc_linuxarm64/legacycompat") withIntermediateDirectories:YES attributes:nil error:nil];
            if ([@[@"unrelated", @"missing64", @"zero"] containsObject:name]) {
                NSString *dest = at(@"42",@"bins_misc_linuxarm64");
                if (![FM copyItemAtPath:at(@"41",@"bins_misc_linuxarm64") toPath:dest error:nil]) abort();
                NSString *lost = [dest stringByAppendingPathComponent:[name isEqual:@"missing64"] ? @"steamclient64.dll" : @"legacycompat/iscriptevaluator.exe"];
                if (![FM removeItemAtPath:lost error:nil]) abort();
                if ([name isEqual:@"zero"]) [NSData.data writeToFile:lost atomically:YES];
                [@"x" writeToFile:[dest stringByAppendingPathComponent:@"legacycompat/other"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
            }
            mark(@"42",@"complete");
        }
        BOOL previous = [choose() isEqual:@"41"];
        NSString *version = update(^(double part){});
        BOOL need = repair || [name isEqual:@"ok"];
        BOOL complete = has(@"42",@"complete");
        BOOL component = has(@"42",@"have/bins_misc_linuxarm64") && has(@"42",@"bins_misc_linuxarm64/legacycompat/iscriptevaluator.exe");
        if (need) {
            for (NSString *name in @[@"legacycompat/iscriptevaluator.exe", @"steamclient.dll", @"steamclient64.dll"])
                component &= [[NSData dataWithContentsOfFile:at(@"42", [@"bins_misc_linuxarm64" stringByAppendingPathComponent:name])] length] == 7;
        }
        BOOL valid = previous && complete == need && (version != nil) == need && component == need && has(@"41",@"good")
            && [choose() isEqual:(need ? @"42" : @"41")];
        NSUInteger requests = downloads;
        scenario = @"ok";
        valid &= [update(^(double part){}) isEqual:@"42"] && has(@"42",@"bins_misc_linuxarm64/legacycompat/iscriptevaluator.exe");
        if (need) valid &= requests == downloads;
        printf("%s previous=%d complete=%d component=%d pass=%d\n",name.UTF8String,previous,complete,component,valid);
        failed += !valid;
        if (![FM removeItemAtPath:dir error:nil]) abort();
    }
    printf("cases=13 failures=%d\n",failed);
    return failed != 0;
}}
