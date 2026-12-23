// Starts Windows programs: loads Wine (wine/Windows.m, libwindows.dylib) when the first one is asked for.
// Documents/windows holds libwindows.dylib and the folders it needs (dev.sh windows).
#import <UIKit/UIKit.h>
#include <dlfcn.h>
#include <mach-o/dyld.h>
#include <mach-o/getsect.h>
#include <unistd.h>

extern void probe_log(const char *fmt, ...);
extern void *shell_view(const char *path, size_t *size, bool *known);
extern NSString *valve_for_windows(void);

static void *lib;
static NSString *windows_folder(void) {
    return [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES)[0] stringByAppendingPathComponent:@"windows"];
}
// prefix: folder with drive_c. program: a Windows path or the name of one of Wine's own programs.
static bool load(void) {
    if (lib) return true;
    NSString *path = [windows_folder() stringByAppendingPathComponent:@"libwindows.dylib"];
    CFTimeInterval began = CFAbsoluteTimeGetCurrent();
    shell_view(path.fileSystemRepresentation, NULL, NULL);
    lib = dlopen(path.fileSystemRepresentation, RTLD_NOW | RTLD_LOCAL);
    probe_log("windows: library %s in %.0f ms%s%s", lib ? "loaded" : "FAILED", (CFAbsoluteTimeGetCurrent() - began) * 1000, lib ? "" : ": ", lib ? "" : dlerror());
    return lib;
}
// Windows itself: Valve's files from the Proton that Steam downloaded (its script is given), and over them the few that have to be ours (wine/ours.txt).
// All of them are links in one folder, which looks to Wine as if it had been installed there.
static NSString *put_together(NSString *proton) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *own = windows_folder(), *files = [proton.stringByDeletingLastPathComponent stringByAppendingPathComponent:@"files"];
    if (![fm fileExistsAtPath:[files stringByAppendingPathComponent:@"lib/wine/aarch64-windows/ntdll.dll"]]) { probe_log("windows: no files in %s", files.fileSystemRepresentation); return nil; }
    NSString *to = [NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES)[0] stringByAppendingPathComponent:@"run/windows"];
    [fm removeItemAtPath:to error:nil];
    [fm createDirectoryAtPath:to withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *list = [NSString stringWithContentsOfFile:[own stringByAppendingPathComponent:@"without.txt"] encoding:NSUTF8StringEncoding error:nil];
    NSSet *without = [NSSet setWithArray:[list componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet] ?: @[]];
    [fm createSymbolicLinkAtPath:[to stringByAppendingPathComponent:@"nls"] withDestinationPath:[files stringByAppendingPathComponent:@"share/wine/nls"] error:nil];
    int valve = 0, ours = 0;
    for (NSString *n in [fm contentsOfDirectoryAtPath:own error:nil]) {
        NSString *from = [own stringByAppendingPathComponent:n], *here = [to stringByAppendingPathComponent:n];
        if (![n hasSuffix:@"-windows"]) { [fm createSymbolicLinkAtPath:here withDestinationPath:from error:nil]; continue; }
        [fm createDirectoryAtPath:here withIntermediateDirectories:YES attributes:nil error:nil];
        NSSet *mine = [NSSet setWithArray:[fm contentsOfDirectoryAtPath:from error:nil]];
        for (NSString *f in mine) ours += !symlink([from stringByAppendingPathComponent:f].fileSystemRepresentation, [here stringByAppendingPathComponent:f].fileSystemRepresentation);
        // Each file of Valve's holds the code for ARM programs and that for x64 ones. Those for 32-bit programs are apart.
        NSString *valves = [files stringByAppendingPathComponent:[n hasPrefix:@"i386"] ? @"lib/wine/i386-windows" : @"lib/wine/aarch64-windows"];
        for (NSString *f in [fm contentsOfDirectoryAtPath:valves error:nil])
            if (![mine containsObject:f] && ![without containsObject:f]) valve += !symlink([valves stringByAppendingPathComponent:f].fileSystemRepresentation, [here stringByAppendingPathComponent:f].fileSystemRepresentation);
    }
    probe_log("windows: %d files of Proton's and %d of ours", valve, ours);
    return to;
}
// As Proton's script does: its fonts under the names that Windows has.
static void link_fonts(NSString *proton, NSString *prefix) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *to = [prefix stringByAppendingPathComponent:@"drive_c/windows/Fonts"], *share = [proton.stringByDeletingLastPathComponent stringByAppendingPathComponent:@"files/share"];
    [fm createDirectoryAtPath:to withIntermediateDirectories:YES attributes:nil error:nil];
    for (NSString *folder in @[@"fonts", @"wine/fonts"]) for (NSString *f in [fm contentsOfDirectoryAtPath:[share stringByAppendingPathComponent:folder] error:nil]) {
        if (![@[@"ttf", @"ttc", @"otf", @"fon"] containsObject:f.pathExtension]) continue;
        NSString *at = [to stringByAppendingPathComponent:f];
        if ([fm destinationOfSymbolicLinkAtPath:at error:nil]) [fm removeItemAtPath:at error:nil];  // the app's folder changes when it is installed again
        [fm createSymbolicLinkAtPath:at withDestinationPath:[NSString stringWithFormat:@"%@/%@/%@", share, folder, f] error:nil];
    }
}
static NSString *windows;  // the folder that the program is started from
bool game_start(NSString *prefix, NSString *program, NSString *arguments, NSString *start_in, char *const env[], void *client, void (*over)(int code)) {
    if (!load()) return false;
    bool (*start)(const char *, const char *, const char *, const char *, const char *, char *const *, void *, void (*)(const char *, ...), void (*)(int)) = dlsym(lib, "windows_start");
    return start && start((windows ?: windows_folder()).fileSystemRepresentation, prefix.fileSystemRepresentation, program.UTF8String, arguments.UTF8String, start_in.UTF8String, env, client, probe_log, over);
}
// Development only: Documents/windows.txt runs one program without Steam. Its lines are the program, its arguments and the folder to start in.
bool game_test(void) {
    NSString *documents = windows_folder().stringByDeletingLastPathComponent;
    NSString *text = [NSString stringWithContentsOfFile:[documents stringByAppendingPathComponent:@"windows.txt"] encoding:NSUTF8StringEncoding error:nil];
    if (!text.length) return false;
    NSMutableArray<NSString *> *line = [NSMutableArray new];
    for (NSString *s in [text componentsSeparatedByString:@"\n"]) [line addObject:[s stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]];
    while (line.count < 3) [line addObject:@""];
    probe_log("windows: test of %s", line[0].UTF8String);
    NSString *common = [NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES)[0] stringByAppendingPathComponent:@"home/Library/Application Support/Steam/steamapps/common"];
    for (NSString *n in [NSFileManager.defaultManager contentsOfDirectoryAtPath:common error:nil])
        if ([n hasPrefix:@"Proton"] && !windows) windows = put_together([NSString stringWithFormat:@"%@/%@/proton", common, n]);
    game_start([documents stringByAppendingPathComponent:@"windows-test"], line[0], line[1], line[2], NULL, NULL, NULL);
    return true;
}
// What Steam asks for when it starts a game with our compatibility tool: run waitforexitandrun <program> <arguments>. As with Proton, the game's Windows
// folder is compatdata/<id>/pfx in Steam's library, and the library is where a Windows Steam has it.
static const char *value(char *const env[], const char *name) {
    size_t n = strlen(name);
    for (int i = 0; env && env[i]; i++) if (!strncmp(env[i], name, n) && env[i][n] == '=') return env[i] + n + 1;
    return NULL;
}
static NSString *windows_path(NSString *path, NSString *library) {
    if (![path hasPrefix:library]) return nil;
    return [@"C:\\Program Files (x86)\\Steam" stringByAppendingString:[[path substringFromIndex:library.length] stringByReplacingOccurrencesOfString:@"/" withString:@"\\"]];
}
// A game's own Steam library (ValveLoad.m). On a Mac it is in the game's process and reaches Steam through shared memory; so it does here.
extern void *valve_load(const char *name);
static void *(*create_interface)(const char *version, int *error);
static void *steamclient;
// Steam's library reads the numbers of its game and of its process once, when it is loaded. That is before there is a game, so it gets two numbers that
// nothing else has, and where it kept them is remembered: each game's own go there before it starts.
static struct { uint32_t stand_in, *at[16]; int count; } app_number = {1979837161}, process_number = {1979837163};
static bool loading;
__attribute__((visibility("default"))) pid_t game_stand_in(void) { return loading ? (pid_t)process_number.stand_in : getpid(); }
static void find_numbers(const char *library) {
    const struct mach_header_64 *h = NULL;
    for (uint32_t i = 0; !h && i < _dyld_image_count(); i++) {
        const char *name = strrchr(_dyld_get_image_name(i), '/');
        if (name && strstr(_dyld_get_image_name(i), "/clones/Game/") && !strcmp(name + 1, library)) h = (void *)_dyld_get_image_header(i);
    }
    for (int s = 0; h && s < 2; s++) {
        unsigned long size = 0;
        uint32_t *p = (void *)getsegmentdata(h, s ? "__DATA_DIRTY" : "__DATA", &size);
        for (unsigned long n = 0; p && n < size / 4; n++) {
            if (p[n] == app_number.stand_in && app_number.count < 16) app_number.at[app_number.count++] = p + n;
            if (p[n] == process_number.stand_in && process_number.count < 16) process_number.at[process_number.count++] = p + n;
        }
    }
}
static void load_steam(void) {
    char text[16];
    snprintf(text, sizeof text, "%u", app_number.stand_in);
    setenv("SteamAppId", text, 1);
    loading = true;
    if ((steamclient = valve_load("gameclient.dylib"))) create_interface = dlsym(steamclient, "CreateInterface");
    loading = false;
    unsetenv("SteamAppId");
    for (int i = 0; i < 3; i++) find_numbers((const char *[]){"steamclient.dylib", "libtier0_s.dylib", "libvstdlib_s.dylib"}[i]);
    probe_log("game: Steam's library keeps the game's number in %d places, the process's in %d", app_number.count, process_number.count);
}
static void set_numbers(uint32_t app, uint32_t process) {
    for (int i = 0; i < app_number.count; i++) *app_number.at[i] = app;
    for (int i = 0; i < process_number.count; i++) *process_number.at[i] = process;
}
// What a game needs is loaded when Steam starts, while a debugger is there to approve code (App.m).
void game_prepare(void) {
    bool (*prepare)(void (*)(const char *, ...)) = load() ? dlsym(lib, "windows_prepare") : NULL;
    if (prepare) prepare(probe_log);
    load_steam();
}
static void *slot(void *object, int n) { return (*(void ***)object)[n]; }
extern void leaks_game(bool starts);
// A game's connections to Steam end with its process; here they are closed for it.
static void (*game_over)(int code);
static void ended(int code) {
    leaks_game(false);
    void *client = create_interface ? create_interface("SteamClient017", NULL) : NULL;
    int closed = 0;
    for (int pipe = 1; client && pipe <= 16; pipe++) closed += ((bool (*)(void *, int))slot(client, 1))(client, pipe);
    probe_log("game: %d connections to Steam closed", closed);
    if (game_over) game_over(code);
}
static bool is_32bit(NSString *program) {
    NSFileHandle *h = [NSFileHandle fileHandleForReadingAtPath:program];
    NSData *d = [h readDataOfLength:4096];
    [h closeFile];
    uint32_t at = d.length > 64 ? *(uint32_t *)((char *)d.bytes + 60) : 0;
    return at && at + 6ul <= d.length && *(uint16_t *)((char *)d.bytes + at + 4) == 0x14c;
}
static bool run(char *const argv[], char *const env[], const char *folder, void (*over)(int code)) {
    int n = 0;
    while (argv[n]) n++;
    if (n < 3) return false;
    NSString *program = @(argv[2]);
    NSRange at = [program rangeOfString:@"/steamapps/"];
    const char *id = value(env, "SteamAppId") ?: value(env, "STEAM_COMPAT_APP_ID"), *data = value(env, "STEAM_COMPAT_DATA_PATH");
    if (at.location == NSNotFound || !id) { probe_log("game: no library or number for %s", argv[2]); return false; }
    NSString *library = [program substringToIndex:at.location];
    NSString *prefix = [data ? @(data) : [NSString stringWithFormat:@"%@/steamapps/compatdata/%s", library, id] stringByAppendingPathComponent:@"pfx"];
    NSString *steam = [prefix stringByAppendingPathComponent:@"drive_c/Program Files (x86)/Steam"], *apps = [steam stringByAppendingPathComponent:@"steamapps"];
    NSFileManager *fm = NSFileManager.defaultManager;
    if ([fm destinationOfSymbolicLinkAtPath:apps error:nil]) [fm removeItemAtPath:apps error:nil];
    [fm createDirectoryAtPath:apps withIntermediateDirectories:YES attributes:nil error:nil];  // steam.exe writes a library list of its own there
    NSMutableDictionary *links = [@{[apps stringByAppendingPathComponent:@"common"]: [library stringByAppendingPathComponent:@"steamapps/common"],
                            [apps stringByAppendingPathComponent:@"workshop"]: [library stringByAppendingPathComponent:@"steamapps/workshop"]} mutableCopy];
    // Valve's Windows files for this, from the Linux client. Games check that they are genuine; Wine loads lsteamclient in the place of steamclient (Windows.m).
    NSString *legacy = valve_for_windows();
    for (NSString *f in [fm contentsOfDirectoryAtPath:legacy error:nil]) links[[steam stringByAppendingPathComponent:f]] = [legacy stringByAppendingPathComponent:f];
    for (NSString *link in links) {  // the app's folder changes when it is installed again
        [fm removeItemAtPath:link error:nil];
        [fm createSymbolicLinkAtPath:link withDestinationPath:links[link] error:nil];
    }
    // As Proton does: Valve's steam.exe prepares what a game expects of a running Steam, starts the game and ends with it.
    NSMutableString *arguments = [NSMutableString stringWithFormat:@"\"%@\"", windows_path(program, library)];
    for (int i = 3; i < n; i++) [arguments appendFormat:strpbrk(argv[i], " \t") || !*argv[i] ? @" \"%s\"" : @" %s", argv[i]];
    NSArray *parts = [[program substringFromIndex:at.location + 11] pathComponents];  // common/<game>/...
    NSString *game = parts.count > 2 ? [NSString stringWithFormat:@"%@/steamapps/%@/%@", library, parts[0], parts[1]] : program.stringByDeletingLastPathComponent;
    game_over = over;
    leaks_game(true);
    if (!(windows = put_together(@(argv[0])))) return false;
    link_fonts(@(argv[0]), prefix);
    pid_t (*number)(void) = dlsym(RTLD_DEFAULT, "running_game");
    set_numbers((uint32_t)strtoul(id, NULL, 10), number ? number() : getpid());
    setenv("MADEIRA_STEAM_APPID", id, 1);
    // A 32-bit program needs 4 GB of addresses in one place, which has to be taken before anything else of the game is there
    if (is_32bit(program)) setenv("MADEIRA_WOW_HOLD_WINDOWS", "1", 1); else unsetenv("MADEIRA_WOW_HOLD_WINDOWS");
    setenv("MADEIRA_STEAM_APPPATH", windows_path(game, library).UTF8String, 1);
    return game_start(prefix, @"C:\\windows\\system32\\steam.exe", arguments, folder && *folder ? windows_path(@(folder), library) ?: @"" : @"", env, steamclient, ended);
}
// Rare: the last game left something behind that only a new start of the app clears. Steam itself says nothing then.
static void ask_to_close(void) {
    static UIWindow *window;
    if (window) return;
    for (UIScene *s in UIApplication.sharedApplication.connectedScenes) if ([s isKindOfClass:UIWindowScene.class]) window = [[UIWindow alloc] initWithWindowScene:(UIWindowScene *)s];
    window.windowLevel = UIWindowLevelAlert;
    window.rootViewController = [UIViewController new];
    window.hidden = NO;
    UIAlertController *a = [UIAlertController alertControllerWithTitle:@"The game can't start" message:@"The last game didn't close completely. Close DroidDeck and open it again, then you can play." preferredStyle:UIAlertControllerStyleAlert];
    [a addAction:[UIAlertAction actionWithTitle:@"Later" style:UIAlertActionStyleCancel handler:^(UIAlertAction *x) { window.hidden = YES; window = nil; }]];
    [a addAction:[UIAlertAction actionWithTitle:@"Close DroidDeck" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) { _exit(0); }]];
    [window.rootViewController presentViewController:a animated:YES completion:nil];
}
// Steam's threads have no autorelease pool.
// How many pictures games have drawn so far, for the log
uint64_t game_pictures(void) {
    uint64_t (*count)(void) = lib ? dlsym(lib, "windows_pictures") : NULL;
    return count ? count() : 0;
}
__attribute__((visibility("default"))) bool game_run(char *const argv[], char *const env[], const char *folder, void (*over)(int code)) {
    @autoreleasepool {
        bool good = run(argv, env, folder, over);
        bool (*again)(void) = lib ? dlsym(lib, "windows_can_start") : NULL;
        if (!good && again && !again()) dispatch_async(dispatch_get_main_queue(), ^{ ask_to_close(); });
        return good;
    }
}
__attribute__((visibility("default"))) void game_stop(void) {
    void (*stop)(void) = lib ? dlsym(lib, "windows_stop") : NULL;
    if (stop) stop();
}
