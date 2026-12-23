// Starts Windows programs: loads Wine (wine/Windows.m, libwindows.dylib) when the first one is asked for.
// Documents/windows holds libwindows.dylib and the folders it needs (dev.sh windows).
#import <Foundation/Foundation.h>
#include <dlfcn.h>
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
bool game_start(NSString *prefix, NSString *program, NSString *arguments, NSString *start_in, char *const env[], void *client, void (*over)(int code)) {
    if (!load()) return false;
    bool (*start)(const char *, const char *, const char *, const char *, const char *, char *const *, void *, void (*)(const char *, ...), void (*)(int)) = dlsym(lib, "windows_start");
    return start && start(windows_folder().fileSystemRepresentation, prefix.fileSystemRepresentation, program.UTF8String, arguments.UTF8String, start_in.UTF8String, env, client, probe_log, over);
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
// What a game needs is loaded when Steam starts, while a debugger is there to approve code (App.m).
void game_prepare(void) {
    bool (*prepare)(void (*)(const char *, ...)) = load() ? dlsym(lib, "windows_prepare") : NULL;
    if (prepare) prepare(probe_log);
    if ((steamclient = valve_load("gameclient.dylib"))) create_interface = dlsym(steamclient, "CreateInterface");
}
static void *slot(void *object, int n) { return (*(void ***)object)[n]; }
// A game's connections to Steam end with its process; here they are closed for it.
static void (*game_over)(int code);
static void ended(int code) {
    void *client = create_interface ? create_interface("SteamClient017", NULL) : NULL;
    int closed = 0;
    for (int pipe = 1; client && pipe <= 16; pipe++) closed += ((bool (*)(void *, int))slot(client, 1))(client, pipe);
    probe_log("game: %d connections to Steam closed", closed);
    if (game_over) game_over(code);
}
__attribute__((visibility("default"))) bool game_run(char *const argv[], char *const env[], const char *folder, void (*over)(int code)) {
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
    setenv("MADEIRA_STEAM_APPID", id, 1);
    setenv("MADEIRA_STEAM_APPPATH", windows_path(game, library).UTF8String, 1);
    return game_start(prefix, @"C:\\windows\\system32\\steam.exe", arguments, folder && *folder ? windows_path(@(folder), library) ?: @"" : @"", env, steamclient, ended);
}
__attribute__((visibility("default"))) void game_stop(void) {
    void (*stop)(void) = lib ? dlsym(lib, "windows_stop") : NULL;
    if (stop) stop();
}
