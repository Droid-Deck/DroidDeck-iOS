// Pairs the app with the iPhone it runs on, starts the helper that unlocks the app, and hears from it how it went.
#import "Unlock.h"
#include <arpa/inet.h>
#include <fcntl.h>
#include <unistd.h>
#include <poll.h>

extern void shell_note(const char *, ...);

@interface NSExtension : NSObject
+ (instancetype)extensionWithIdentifier:(NSString *)identifier error:(NSError **)error;
- (void)beginExtensionRequestWithInputItems:(NSArray *)items completion:(void (^)(NSUUID *))done;
@end

static NSString *pairing_file(void) {
    return [NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES)[0] stringByAppendingPathComponent:@"pairing.plist"];
}
static NSBundle *helper(void) { return [NSBundle bundleWithPath:[NSBundle.mainBundle.builtInPlugInsPath stringByAppendingPathComponent:@"Unlock.appex"]]; }
bool unlock_possible(void) {
    if (@available(iOS 27, *)) return helper().bundleIdentifier && NSClassFromString(@"NSExtension");
    return false;
}
bool unlock_paired(void) { return [NSFileManager.defaultManager fileExistsAtPath:pairing_file()]; }
void unlock_forget(void) { [NSFileManager.defaultManager removeItemAtPath:pairing_file() error:nil]; }

// Pairing. iOS 27 finds the announced service, and asks for the passcode once "Pair with DroidDeck" is tapped in its Settings.

static NSNetService *service;
static NSMutableDictionary *record;
static NSString *service_name;
static void on_record(const char *key, const char *value) {
    if (value) record[@(key)] = [@(value) dataUsingEncoding:NSUTF8StringEncoding];
    else service_name = @(key);
}
static void say(const char *text) { shell_note("pairing: %s", text); }

@interface Announced : NSObject <NSNetServiceDelegate>
@property(nonatomic, copy) void (^ready)(void), (^failed)(void);
@end
@implementation Announced
- (void)netServiceDidPublish:(NSNetService *)s { self.ready(); }
- (void)netService:(NSNetService *)s didNotPublish:(NSDictionary *)error { shell_note("pairing: %s", error.description.UTF8String); self.failed(); }
@end

void pair_begin(void (^ready)(void), void (^done)(NSString *)) {
    static Announced *announced;
    if (service) { ready(); return; }
    struct sockaddr_in a = {.sin_len = sizeof a, .sin_family = AF_INET};
    socklen_t n = sizeof a;
    int s = socket(AF_INET, SOCK_STREAM, 0);
    if (bind(s, (void *)&a, n) || listen(s, 1) || getsockname(s, (void *)&a, &n)) { close(s); done(@"This app could not open a connection."); return; }
    record = [NSMutableDictionary new];
    void *host = unlock_host(on_record);
    service = [[NSNetService alloc] initWithDomain:@"" type:@"_remotepairing-pairable-host._tcp." name:service_name port:ntohs(a.sin_port)];
    service.TXTRecordData = [NSNetService dataFromTXTRecordDictionary:record];
    announced = [Announced new];
    announced.ready = ready;
    announced.failed = ^{ shutdown(s, SHUT_RDWR); close(s); };  // which ends the waiting below
    service.delegate = announced;
    [service publish];
    // iOS stops an app soon after another one is in front. This gives it half a minute; after that, pairing goes on when the player is back.
    __block UIBackgroundTaskIdentifier more = [UIApplication.sharedApplication beginBackgroundTaskWithExpirationHandler:^{
        [UIApplication.sharedApplication endBackgroundTask:more]; more = UIBackgroundTaskInvalid;
    }];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        int c = accept(s, NULL, NULL);
        if (c >= 0) close(s);
        shell_note("pairing: %s", c < 0 ? strerror(errno) : "the iPhone has connected");
        [NSFileManager.defaultManager createDirectoryAtPath:pairing_file().stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
        bool ok = c >= 0 && unlock_pair(host, c, pairing_file().fileSystemRepresentation, say);
        dispatch_async(dispatch_get_main_queue(), ^{
            [service stop]; service = nil;
            if (ok) [[NSURL fileURLWithPath:pairing_file()] setResourceValue:@YES forKey:NSURLIsExcludedFromBackupKey error:nil];
            done(ok ? nil : c < 0 ? @"DroidDeck needs the Local Network permission for this. Allow it in Settings, Apps, DroidDeck, and try again."
                                  : @"The iPhone did not finish pairing. Try again.");
            [UIApplication.sharedApplication endBackgroundTask:more]; more = UIBackgroundTaskInvalid;
        });
    });
}

// Unlocking

static void hear(int s, void (^said)(int)) {
    int c = poll(&(struct pollfd){s, POLLIN}, 1, 10000) > 0 ? accept(s, NULL, NULL) : -1, outcome = UNLOCK_FAILED;
    close(s);
    FILE *f = c < 0 ? NULL : fdopen(c, "r");
    char *line = NULL;
    size_t room = 0;
    while (f && getdelim(&line, &room, 0, f) > 0) {
        if (*line == 'E') outcome = atoi(line + 1);
        else if (*line == 'I') dispatch_async(dispatch_get_main_queue(), ^{ said(-1); });
        else shell_note("unlock: %s", line + 1);
    }
    free(line);
    if (f) fclose(f);
    dispatch_async(dispatch_get_main_queue(), ^{ said(outcome); });
}
// What the VPN app's loopback profile calls this iPhone. For development, Documents/dev/unlock.txt names another place, such as a computer that passes it on.
static NSArray<NSString *> *place(void) {
    NSString *own = [NSString stringWithContentsOfFile:[NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES)[0] stringByAppendingPathComponent:@"dev/unlock.txt"]
                                              encoding:NSUTF8StringEncoding error:nil];
    NSArray *part = [[own stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] componentsSeparatedByString:@" "];
    return part.count == 2 ? part : @[@"10.7.0.1", @"49152"];
}
void unlock_reachable(void (^said)(bool)) {
    NSArray<NSString *> *part = place();
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        struct sockaddr_in a = {.sin_len = sizeof a, .sin_family = AF_INET, .sin_port = htons(part[1].intValue), .sin_addr = {inet_addr(part[0].UTF8String)}};
        int s = socket(AF_INET, SOCK_STREAM, 0), bad = 1;
        socklen_t n = sizeof bad;
        fcntl(s, F_SETFL, O_NONBLOCK);
        connect(s, (void *)&a, sizeof a);
        if (poll(&(struct pollfd){s, POLLOUT}, 1, 1500) > 0) getsockopt(s, SOL_SOCKET, SO_ERROR, &bad, &n);
        close(s);
        dispatch_async(dispatch_get_main_queue(), ^{ said(!bad); });
    });
}
void unlock_ask(void (^said)(int)) {
    NSArray<NSString *> *part = place();
    struct sockaddr_in a = {.sin_len = sizeof a, .sin_family = AF_INET, .sin_addr = {htonl(INADDR_LOOPBACK)}};
    socklen_t n = sizeof a;
    int s = socket(AF_INET, SOCK_STREAM, 0);
    NSData *pairing = [NSData dataWithContentsOfFile:pairing_file()];
    if (!pairing || bind(s, (void *)&a, n) || listen(s, 1) || getsockname(s, (void *)&a, &n)) { close(s); said(UNLOCK_NOT_PAIRED); return; }
    NSExtensionItem *item = [NSExtensionItem new];
    item.userInfo = @{@"answer": @(ntohs(a.sin_port)), @"address": part[0], @"port": @([part[1] intValue]), @"pairing": pairing, @"pid": @(getpid())};
    NSError *e = nil;
    static NSExtension *running;
    running = [NSClassFromString(@"NSExtension") extensionWithIdentifier:helper().bundleIdentifier error:&e];
    if (!running) { shell_note("no helper: %s", e.localizedDescription.UTF8String); close(s); said(UNLOCK_FAILED); return; }
    [running beginExtensionRequestWithInputItems:@[item] completion:^(NSUUID *request) { shell_note("helper: %s", request ? "started" : "did not start"); }];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{ hear(s, said); });
}
