// The helper that unlocks the app (app/Unlock.m starts it). It is a process of its own, because one that attaches a debugger to itself stops for good.
#import <Foundation/Foundation.h>
#include <arpa/inet.h>
#include <unistd.h>
#include "unlock.h"

// Apple's own files, which Xcode installs on every iPhone it is used with. Apple signs them for this iPhone while they are being installed.
static NSString *const IMAGES = @"https://github.com/doronz88/DeveloperDiskImage/raw/d35005adb77a9912fcacda65873cd7f08fb72f7f/PersonalizedImages/Xcode_iOS_DDI_Cryptex/";

static int app = -1;  // to the app: a letter, the text, a zero byte
static void send_app(char what, const char *text) {
    char line[600];
    int n = snprintf(line, sizeof line, "%c%s", what, text);
    write(app, line, MIN(n, (int)sizeof line - 1) + 1);
}
static void say(const char *text) { send_app('L', text); }

static bool fetch_images(NSString *folder) {
    [NSFileManager.defaultManager createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:nil];
    for (NSString *name in @[@"BuildManifest.plist", @"Image.dmg.trustcache", @"Image.dmg.cryptex_info", @"Image.dmg.root_hash", @"Image.dmg"]) {
        NSString *to = [folder stringByAppendingPathComponent:name];
        if ([NSFileManager.defaultManager fileExistsAtPath:to]) continue;
        dispatch_semaphore_t done = dispatch_semaphore_create(0);
        __block bool ok = false;
        [[NSURLSession.sharedSession downloadTaskWithURL:[NSURL URLWithString:[IMAGES stringByAppendingString:name]] completionHandler:^(NSURL *file, NSURLResponse *r, NSError *e) {
            ok = file && [(NSHTTPURLResponse *)r statusCode] == 200 && [NSFileManager.defaultManager moveItemAtPath:file.path toPath:to error:nil];
            if (!ok) say([NSString stringWithFormat:@"%@: %@ %ld", name, e.localizedDescription ?: @"answer", (long)[(NSHTTPURLResponse *)r statusCode]].UTF8String);
            dispatch_semaphore_signal(done);
        }] resume];
        dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
        if (!ok) return false;
    }
    return true;
}

@interface Helper : NSObject <NSExtensionRequestHandling>
@end
@implementation Helper
- (void)beginRequestWithExtensionContext:(NSExtensionContext *)context {
    NSDictionary *d = [context.inputItems.firstObject userInfo];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        struct sockaddr_in a = {.sin_len = sizeof a, .sin_family = AF_INET, .sin_port = htons([d[@"answer"] intValue]), .sin_addr = {htonl(INADDR_LOOPBACK)}};
        app = socket(AF_INET, SOCK_STREAM, 0);
        setsockopt(app, SOL_SOCKET, SO_NOSIGPIPE, &(int){1}, sizeof(int));
        if (connect(app, (void *)&a, sizeof a)) exit(1);
        NSData *pairing = d[@"pairing"];
        NSString *images = [NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES)[0] stringByAppendingPathComponent:@"image"];
        int r = UNLOCK_NOT_REACHED;
        for (int i = 0; i < 2; i++) {
            r = unlock_run([d[@"address"] UTF8String], [d[@"port"] intValue], pairing.bytes, pairing.length, images.fileSystemRepresentation, [d[@"pid"] intValue], say);
            if (r != UNLOCK_NEEDS_IMAGE || i) break;
            send_app('I', "");
            if (!fetch_images(images)) break;
        }
        send_app('E', [NSString stringWithFormat:@"%d", r].UTF8String);
        close(app);
        [context completeRequestReturningItems:nil completionHandler:^(BOOL expired) { exit(0); }];
    });
}
@end
