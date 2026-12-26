// Starts Windows programs: loads Wine (wine/Windows.m, libwindows.dylib) when the first one is asked for.
// Documents/windows holds libwindows.dylib and the folders it needs (dev.sh windows).
#import <sys/stat.h>
#import <UIKit/UIKit.h>
#include <CommonCrypto/CommonDigest.h>
#include <dlfcn.h>
#include <mach-o/dyld.h>
#include <mach-o/getsect.h>
#include <mach/mach.h>
#include <os/proc.h>
#include <sys/clonefile.h>
#include <sys/utsname.h>
#include <unistd.h>

extern void probe_log(const char *fmt, ...);
extern void share_note(const char *line);  // App.m
// A line of ours for the log that the player can share. Nothing that Steam or a game writes goes there.
static void note_to_share(const char *fmt, ...) {
    char line[200];
    va_list a; va_start(a, fmt); vsnprintf(line, sizeof line, fmt, a); va_end(a);
    share_note(line);
}
extern void *shell_view(const char *path, size_t *size, bool *known);
extern NSString *valve_for_windows(void);

static void *lib;
static NSString *windows_folder(void) {
    return [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES)[0] stringByAppendingPathComponent:@"windows"];
}
// prefix: folder with drive_c. program: a Windows path or the name of one of Wine's own programs.
static bool load(void) {
    extern bool shell_signed(void);
    if (shell_signed()) return false;
    if (lib) return true;
    NSString *path = [windows_folder() stringByAppendingPathComponent:@"libwindows.dylib"];
    CFTimeInterval began = CFAbsoluteTimeGetCurrent();
    shell_view(path.fileSystemRepresentation, NULL, NULL);
    lib = dlopen(path.fileSystemRepresentation, RTLD_NOW | RTLD_LOCAL);
    probe_log("windows: library %s in %.0f ms%s%s", lib ? "loaded" : "FAILED", (CFAbsoluteTimeGetCurrent() - began) * 1000, lib ? "" : ": ", lib ? "" : dlerror());
    return lib;
}
extern void *web_game_function(const char *name);
__attribute__((visibility("default"))) void *windows_function(const char *name) {
    return lib ? dlsym(lib, name) : web_game_function(name);
}
// Proton's Direct3D 12 needs a Vulkan driver that is only there from iOS 26 on (wine/Vulkan.m).
static bool has_direct3d12(void) {
    bool (*has)(void) = load() ? dlsym(lib, "windows_direct3d12") : NULL;
    return has && has();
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
    // Wine's HTML engine, which installers and launchers use. Without it Wine tries to download it, and the program waits for that.
    [fm createSymbolicLinkAtPath:[to stringByAppendingPathComponent:@"gecko"] withDestinationPath:[files stringByAppendingPathComponent:@"share/wine/gecko"] error:nil];
    int valve = 0, ours = 0;
    for (NSString *n in [fm contentsOfDirectoryAtPath:own error:nil]) {
        NSString *from = [own stringByAppendingPathComponent:n], *here = [to stringByAppendingPathComponent:n];
        if (![n hasSuffix:@"-windows"]) { [fm createSymbolicLinkAtPath:here withDestinationPath:from error:nil]; continue; }
        [fm createDirectoryAtPath:here withIntermediateDirectories:YES attributes:nil error:nil];
        NSSet *mine = [NSSet setWithArray:[fm contentsOfDirectoryAtPath:from error:nil]];
        NSString *direct3d12 = [files stringByAppendingPathComponent:[n hasPrefix:@"i386"] ? @"lib/wine/vkd3d-proton/i386-windows" : @"lib/wine/vkd3d-proton/aarch64-windows"];
        for (NSString *f in has_direct3d12() ? [fm contentsOfDirectoryAtPath:direct3d12 error:nil] : nil) valve += !symlink([direct3d12 stringByAppendingPathComponent:f].fileSystemRepresentation, [here stringByAppendingPathComponent:f].fileSystemRepresentation);
        for (NSString *f in mine) ours += !symlink([from stringByAppendingPathComponent:f].fileSystemRepresentation, [here stringByAppendingPathComponent:f].fileSystemRepresentation);
        // Each file of Valve's holds the code for ARM programs and that for x64 ones. Those for 32-bit programs are apart.
        NSString *valves = [files stringByAppendingPathComponent:[n hasPrefix:@"i386"] ? @"lib/wine/i386-windows" : @"lib/wine/aarch64-windows"];
        for (NSString *f in [fm contentsOfDirectoryAtPath:valves error:nil])
            if (![mine containsObject:f] && ![without containsObject:f]) valve += !symlink([valves stringByAppendingPathComponent:f].fileSystemRepresentation, [here stringByAppendingPathComponent:f].fileSystemRepresentation);
    }
    probe_log("windows: %d files of Proton's and %d of ours", valve, ours);
    return to;
}
// As Proton's script does: its fonts under the names that Windows has, and the Unicode library behind Windows' icu.dll (.NET games).
static void link_files(NSString *from, NSString *to, NSArray *kinds) {
    NSFileManager *fm = NSFileManager.defaultManager;
    [fm createDirectoryAtPath:to withIntermediateDirectories:YES attributes:nil error:nil];
    for (NSString *f in [fm contentsOfDirectoryAtPath:from error:nil]) {
        if (![kinds containsObject:f.pathExtension]) continue;
        NSString *at = [to stringByAppendingPathComponent:f];
        if ([fm destinationOfSymbolicLinkAtPath:at error:nil]) [fm removeItemAtPath:at error:nil];  // the app's folder changes when it is installed again
        [fm createSymbolicLinkAtPath:at withDestinationPath:[from stringByAppendingPathComponent:f] error:nil];
    }
}
static void link_proton(NSString *proton, NSString *prefix) {
    NSString *files = [proton.stringByDeletingLastPathComponent stringByAppendingPathComponent:@"files"], *to = [prefix stringByAppendingPathComponent:@"drive_c/windows"];
    for (NSString *from in @[@"share/fonts", @"share/wine/fonts"])
        link_files([files stringByAppendingPathComponent:from], [to stringByAppendingPathComponent:@"Fonts"], @[@"ttf", @"ttc", @"otf", @"fon"]);
    link_files([files stringByAppendingPathComponent:@"lib/wine/icu/aarch64-windows"], [to stringByAppendingPathComponent:@"system32"], @[@"dll"]);
    link_files([files stringByAppendingPathComponent:@"lib/wine/icu/i386-windows"], [to stringByAppendingPathComponent:@"syswow64"], @[@"dll"]);
    // Proton's Mono, for .NET programs, where Madeira looks for one
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *monos = [files stringByAppendingPathComponent:@"share/wine/mono"], *here = [NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES)[0] stringByAppendingPathComponent:@"WineMono"];
    for (NSString *n in [fm contentsOfDirectoryAtPath:monos error:nil]) {
        if (![n hasPrefix:@"wine-mono-"]) continue;
        [fm createDirectoryAtPath:here withIntermediateDirectories:YES attributes:nil error:nil];
        [fm removeItemAtPath:[here stringByAppendingPathComponent:@"wine-mono"] error:nil];
        [fm createSymbolicLinkAtPath:[here stringByAppendingPathComponent:@"wine-mono"] withDestinationPath:[monos stringByAppendingPathComponent:n] error:nil];
    }
}
// A game's Windows folder begins as a copy of the one that comes with Proton. Steam may have put saves from its cloud there before, which stay.
static void fill(NSString *from, NSString *to) {
    NSFileManager *fm = NSFileManager.defaultManager;
    [fm createDirectoryAtPath:to withIntermediateDirectories:YES attributes:nil error:nil];
    for (NSString *n in [fm contentsOfDirectoryAtPath:from error:nil]) {
        NSString *source = [from stringByAppendingPathComponent:n], *at = [to stringByAppendingPathComponent:n];
        if ([[fm attributesOfItemAtPath:source error:nil].fileType isEqual:NSFileTypeDirectory]) fill(source, at);
        else if (![fm attributesOfItemAtPath:at error:nil] && [fm copyItemAtPath:source toPath:at error:nil]) chmod(at.fileSystemRepresentation, 0644);
    }
}
static void make_prefix(NSString *proton, NSString *prefix, NSString *library) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *share = [proton.stringByDeletingLastPathComponent stringByAppendingPathComponent:@"files/share"], *made = [prefix stringByAppendingPathComponent:@"version"];
    for (NSString *n in @[@"default_pfx_arm64", @"default_pfx"]) {
        NSString *from = [share stringByAppendingPathComponent:n];
        if ([fm fileExistsAtPath:made] || ![fm fileExistsAtPath:[from stringByAppendingPathComponent:@"system.reg"]]) continue;
        fill(from, prefix);
        [@"1" writeToFile:made atomically:YES encoding:NSUTF8StringEncoding error:nil];
        probe_log("windows: new folder from Proton's %s", n.UTF8String);
    }
    // The drives that Proton makes: everything, and the game's Steam library. Without them, a program that is started by its path here, like an installer,
    // gets a name for itself that few understand; the second keeps it short.
    NSString *drives = [prefix stringByAppendingPathComponent:@"dosdevices"];
    [fm createDirectoryAtPath:drives withIntermediateDirectories:YES attributes:nil error:nil];
    symlink("/", [drives stringByAppendingPathComponent:@"z:"].fileSystemRepresentation);
    if (library) {
        const char *s = [drives stringByAppendingPathComponent:@"s:"].fileSystemRepresentation;
        unlink(s);
        symlink(library.fileSystemRepresentation, s);
    }
    // Steam knows the folders for saves by the names of Windows XP. What it left under those goes to the real ones, except where a game has its own already.
    NSString *user = [prefix stringByAppendingPathComponent:@"drive_c/users/steamuser"];
    NSArray *moved = @[@[@"Application Data", @"AppData/Roaming", @"AppData/Roaming"], @[@"Local Settings/Application Data", @"AppData/Local", @"../AppData/Local"], @[@"My Documents", @"Documents", @"Documents"]];
    for (NSArray *m in moved) {
        NSString *old = [user stringByAppendingPathComponent:m[0]], *to = [user stringByAppendingPathComponent:m[1]];
        NSString *kind = [fm attributesOfItemAtPath:old error:nil].fileType;
        if ([kind isEqual:NSFileTypeSymbolicLink]) continue;
        [fm createDirectoryAtPath:to withIntermediateDirectories:YES attributes:nil error:nil];
        for (NSString *n in kind ? [fm contentsOfDirectoryAtPath:old error:nil] : nil) [fm copyItemAtPath:[old stringByAppendingPathComponent:n] toPath:[to stringByAppendingPathComponent:n] error:nil];
        if (kind) [fm moveItemAtPath:old toPath:[old stringByAppendingString:@" BACKUP"] error:nil];
        [fm createDirectoryAtPath:old.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
        [fm createSymbolicLinkAtPath:old withDestinationPath:m[2] error:nil];
    }
}
static NSString *windows;  // the folder that the program is started from
bool game_start(NSString *prefix, NSString *program, NSString *arguments, NSString *start_in, char *const env[], void *client, void (*over)(int code)) {
    if (!load()) return false;
    bool (*start)(const char *, const char *, const char *, const char *, const char *, char *const *, void *, void (*)(const char *, ...), void (*)(int)) = dlsym(lib, "windows_start");
    return start && start((windows ?: windows_folder()).fileSystemRepresentation, prefix.fileSystemRepresentation, program.UTF8String, arguments.UTF8String, start_in.UTF8String, env, client, probe_log, over);
}
// Steam's variables with those of Proton's script before them: the first one of a name counts. The lists stay, a few KB for each game.
extern NSDictionary *proton_settings(NSString *script, char *const given[], NSMutableArray *arguments);  // Proton.m
static const char *value(char *const env[], const char *name);
extern bool gamescope_size(const char *app, int *w, int *h);  // Gamescope.m
static char *const *with_settings(NSString *script, char *const env[], NSMutableString *arguments, NSString *beside) {
    NSMutableArray *more = [NSMutableArray new];
    NSMutableDictionary *settings = [proton_settings(script, env, more) mutableCopy];
    if (has_direct3d12()) {
        NSString *others = settings[@"WINEDLLOVERRIDES"] ?: @(value(env, "WINEDLLOVERRIDES") ?: "");
        settings[@"WINEDLLOVERRIDES"] = [others stringByAppendingString:@";d3d12,d3d12core=n"];
        if (!settings[@"VKD3D_FEATURE_LEVEL"] && !value(env, "VKD3D_FEATURE_LEVEL")) settings[@"VKD3D_FEATURE_LEVEL"] = @"12_0";  // all but tiled resources, which are asked for apart
    }
    // Graphics memory is the phone's own, and iOS ends the app at its limit. Told of all of it, Unreal under Direct3D 12 (Severed Steel) fills past that before its menu. A choice in the launch options stays.
    if (!value(env, "DXVK_CONFIG") && !value(env, "DXVK_CONFIG_FILE")) {
        size_t video = MAX(((os_proc_available_memory() >> 20) / 3 + 128) / 256, 2) * 256;
        settings[@"DXVK_CONFIG"] = [NSString stringWithFormat:@"dxgi.maxDeviceMemory = %zu; dxgi.maxSharedMemory = %zu", video, video];
    }
    // A game that ships dgVoodoo for DirectDraw (Syberia) crashes in it on our Direct3D 11, and Wine's own DirectDraw runs it. A choice in the launch options stays.
    NSString *overrides = settings[@"WINEDLLOVERRIDES"] ?: @(value(env, "WINEDLLOVERRIDES") ?: "");
    if (![overrides containsString:@"ddraw"] && [NSFileManager.defaultManager fileExistsAtPath:[beside stringByAppendingPathComponent:@"dgVoodoo.conf"]])
        settings[@"WINEDLLOVERRIDES"] = [overrides stringByAppendingString:@";ddraw,d3dimm=b"];
    // Bully's streaming thread must not be done with a read at once, or the game can wait for it for ever on its loading screen.
    const char *app = value(env, "SteamAppId");
    if (app && !strcmp(app, "12200") && !value(env, "WINE_SIMULATE_ASYNC_READ")) settings[@"WINE_SIMULATE_ASYNC_READ"] = @"1";
    int w, h;
    if (gamescope_size(value(env, "SteamAppId"), &w, &h)) { settings[@"MADEIRA_SCREEN_W"] = @(w).stringValue; settings[@"MADEIRA_SCREEN_H"] = @(h).stringValue; }
    for (NSString *m in more) [arguments appendFormat:@" %@", m];
    probe_log("game: Proton's settings: %s %s", [[settings description] stringByReplacingOccurrencesOfString:@"\n" withString:@""].UTF8String, [more componentsJoinedByString:@" "].UTF8String);
    size_t given = 0, n = 0;
    while (env[given]) given++;
    char **all = calloc(settings.count + given + 1, sizeof *all);
    for (NSString *s in settings) all[n++] = strdup([NSString stringWithFormat:@"%@=%@", s, settings[s]].UTF8String);
    for (size_t i = 0; i < given; i++) all[n++] = strdup(env[i]);
    return all;
}
static bool prepare_windows(void) {
    bool (*prepare)(void (*)(const char *, ...)) = load() ? dlsym(lib, "windows_prepare") : NULL;
    if (!prepare) { probe_log("windows: preparation unavailable"); return false; }
    if (!prepare(probe_log)) { probe_log("windows: preparation rejected"); return false; }
    return true;
}
static bool is_32bit(NSString *program);
static bool enough_addresses(uint64_t ceiling) {
    return ceiling >= 0x7400000000ULL;
}
static bool test_space(void) {
    task_vm_info_data_t vm = {0};
    mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
    if (task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&vm, &count) ||
        count < TASK_VM_INFO_REV2_COUNT) {
        probe_log("windows: test address range unavailable");
        return false;
    }
    if (enough_addresses(vm.max_address)) return true;
    probe_log("windows: insufficient address range for test");
    return false;
}
static void finish_test_setup(NSString *documents) {
    extern void shell_leave_debugger(void);
    if (![NSFileManager.defaultManager fileExistsAtPath:[documents stringByAppendingPathComponent:@"debugger.txt"]]) shell_leave_debugger();
}
// The engine also reports asynchronous startup errors through this callback.
static void test_ended(int code) {
    probe_log("windows: test engine result %d", code);
}
// Development only: Documents/windows.txt runs one program without Steam. Its lines are the program, its arguments, the folder to start in and variables.
bool game_test(void) {
    NSString *documents = windows_folder().stringByDeletingLastPathComponent;
    NSError *error = nil;
    NSString *text = [NSString stringWithContentsOfFile:[documents stringByAppendingPathComponent:@"windows.txt"] encoding:NSUTF8StringEncoding error:&error];
    if (!text && [error.domain isEqual:NSCocoaErrorDomain] && error.code == NSFileReadNoSuchFileError) return false;
    if (!text) {
        probe_log("windows: unreadable test request");
        finish_test_setup(documents);
        return true;
    }
    NSMutableArray<NSString *> *line = [NSMutableArray new];
    for (NSString *s in [text componentsSeparatedByString:@"\n"]) [line addObject:[s stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]];
    while (line.count < 3) [line addObject:@""];
    // A handled test must never fall through to a personal Steam session.
    if (!line[0].length || !test_space()) {
        if (!line[0].length) probe_log("windows: missing test program");
        finish_test_setup(documents);
        return true;
    }
    NSString *proton = nil, *prefix = [documents stringByAppendingPathComponent:@"windows-test"];
    NSString *common = [NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES)[0] stringByAppendingPathComponent:@"home/Library/Application Support/Steam/steamapps/common"];
    for (NSString *n in [NSFileManager.defaultManager contentsOfDirectoryAtPath:common error:nil])
        if ([n hasPrefix:@"Proton"] && !windows) windows = put_together(proton = [NSString stringWithFormat:@"%@/%@/proton", common, n]);
    char *given[line.count];
    int n = 0;
    for (NSUInteger i = 3; i < line.count; i++) if ([line[i] containsString:@"="]) given[n++] = strdup(line[i].UTF8String);
    given[n] = NULL;
    NSMutableString *arguments = [line[1] mutableCopy];
    if (proton) { make_prefix(proton, prefix, nil); link_proton(proton, prefix); }
    if ([line[0] hasPrefix:@"C:"] && is_32bit([prefix stringByAppendingFormat:@"/drive_c%@", [[line[0] substringFromIndex:2] stringByReplacingOccurrencesOfString:@"\\" withString:@"/"]])) setenv("MADEIRA_WOW_HOLD_WINDOWS", "2", 1);
    // As when Steam runs: with a debugger every exception and signal stops the whole app.
    bool prepared = prepare_windows();
    finish_test_setup(documents);
    if (!prepared) {
        for (int i = 0; i < n; ++i) free(given[i]);
        return true;
    }
    if (!game_start(prefix, line[0], arguments, line[2], proton ? with_settings(proton, given, arguments, nil) : given, NULL, test_ended))
        probe_log("windows: test launch request rejected");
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
    bool in = [path hasPrefix:[library stringByAppendingString:@"/"]];  // a game that is not Steam's can be anywhere: Proton's drive for everything
    return [in ? @"C:\\Program Files (x86)\\Steam" : @"Z:" stringByAppendingString:[in ? [path substringFromIndex:library.length] : path stringByReplacingOccurrencesOfString:@"/" withString:@"\\"]];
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
static void find_numbers(const char *library, const char *bundled) {
    const struct mach_header_64 *h = NULL;
    for (uint32_t i = 0; !h && i < _dyld_image_count(); i++) {
        const char *name = strrchr(_dyld_get_image_name(i), '/');
        if (name && ((!strcmp(name + 1, library) && strstr(_dyld_get_image_name(i), "/clones/Game/")) ||
                     (!strcmp(name + 1, bundled) && strstr(_dyld_get_image_name(i), "/Frameworks/"))))
            h = (void *)_dyld_get_image_header(i);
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
    find_numbers("steamclient.dylib", "gameclient.dylib");
    find_numbers("libtier0_s.dylib", "libgtier0.dylib");
    find_numbers("libvstdlib_s.dylib", "libgvstdlib.dylib");
    probe_log("game: Steam's library keeps the game's number in %d places, the process's in %d", app_number.count, process_number.count);
}
static void set_numbers(uint32_t app, uint32_t process) {
    for (int i = 0; i < app_number.count; i++) *app_number.at[i] = app;
    for (int i = 0; i < process_number.count; i++) *process_number.at[i] = process;
}
// What a game needs is loaded when Steam starts, while a debugger is there to approve code (App.m).
void game_prepare(void) {
    extern bool shell_signed(void);
    if (shell_signed()) {
        if ([NSBundle.mainBundle pathForResource:@"wine" ofType:@"zip" inDirectory:@"WebGame"]) load_steam();
        return;
    }
    // Steam has the install scripts of Windows games run by a program of its own from this folder, and writes what it is to do beside it.
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *legacy = valve_for_windows(), *to = [NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES)[0] stringByAppendingPathComponent:@"home/Steam/legacycompat"];
    [fm createDirectoryAtPath:to withIntermediateDirectories:YES attributes:nil error:nil];
    for (NSString *f in [fm contentsOfDirectoryAtPath:legacy error:nil]) {
        const char *at = [to stringByAppendingPathComponent:f].fileSystemRepresentation;
        unlink(at);
        clonefile([legacy stringByAppendingPathComponent:f].fileSystemRepresentation, at, CLONE_NOFOLLOW);
    }
    prepare_windows();
    const char *code = getenv("WINE_IOS_JIT_SIZE");  // set by Windows once it has its memory for code
    note_to_share("Windows games: %zu MB for their code", code ? (size_t)strtoul(code, NULL, 16) >> 20 : 0);
    load_steam();
}
static void *slot(void *object, int n) { return (*(void ***)object)[n]; }

void *game_probe_client(void) {
    pid_t (*number)(void) = dlsym(RTLD_DEFAULT, "running_game");
    if (!number || number() || !steamclient || !create_interface) return NULL;
    set_numbers(0, getpid());
    void *client = create_interface("SteamClient017", NULL);
    int pipe = client ? ((int (*)(void *))slot(client, 0))(client) : 0;
    int user = pipe ? ((int (*)(void *, int))slot(client, 2))(client, pipe) : 0;
    probe_log("game: probe SteamClient017 pipe %d user %d", !!pipe, !!user);
    if (user) ((void (*)(void *, int, int))slot(client, 4))(client, pipe, user);
    if (pipe) ((bool (*)(void *, int))slot(client, 1))(client, pipe);
    return steamclient;
}

// The Wine guest has a separate address space. Keep all Steam objects and handles in the native process.
static void *web_client, *web_user, *web_apps, *web_utils, *web_stats;
static int web_pipe, web_account;
static unsigned web_app;
static bool web_connect(unsigned app) {
    web_app = app;
    pid_t (*number)(void) = dlsym(RTLD_DEFAULT, "running_game");
    set_numbers(app, number ? number() : getpid());
    web_client = create_interface ? create_interface("SteamClient017", NULL) : NULL;
    return web_client != NULL;
}
void web_disconnect(void) {
    @synchronized (@"DroidDeckSteamGuest") {
        if (web_client && web_pipe) {
            if (web_account) ((void (*)(void *,int,int))slot(web_client,4))(web_client,web_pipe,web_account);
            ((bool (*)(void *,int))slot(web_client,1))(web_client,web_pipe);
        }
        web_user = web_apps = web_stats = NULL;
        web_account = web_pipe = 0;
        web_client = web_utils = NULL;
    }
}
NSString *web_steam(NSString *call) {
    @synchronized (@"DroidDeckSteamGuest") {
        if (!web_client) return nil;
        if ([call isEqual:@"client"]) return @"1";
        if ([call isEqual:@"shutdown"] && !web_pipe) return @(((bool (*)(void *))slot(web_client,22))(web_client)).stringValue;
        if ([call isEqual:@"pipe"] && !web_pipe) {
            web_pipe = ((int (*)(void *))slot(web_client,0))(web_client);
            return @(web_pipe).stringValue;
        }
        if (!web_pipe) return nil;
        if ([call isEqual:@"release"]) {
            bool ok = ((bool (*)(void *,int))slot(web_client,1))(web_client,web_pipe);
            web_pipe = 0; web_account = 0; web_user = web_apps = web_utils = web_stats = NULL;
            return @(ok).stringValue;
        }
        if ([call isEqual:@"connect"]) {
            if (!web_account) web_account = ((int (*)(void *,int))slot(web_client,2))(web_client,web_pipe);
            return @(web_account).stringValue;
        }
        if ([call isEqual:@"utils"]) {
            web_utils = ((void *(*)(void *,int,const char *))slot(web_client,9))(web_client,web_pipe,"SteamUtils009");
            return @(web_utils != NULL).stringValue;
        }
        if (web_utils && [call isEqual:@"appid"]) {
            unsigned actual = ((unsigned (*)(void *))slot(web_utils,9))(web_utils);
            if (actual != web_app) probe_log("Steam game ID mismatch: expected %u, got %u", web_app, actual);
            return @(actual).stringValue;
        }
        if (web_utils && [call isEqual:@"universe"]) return @(((unsigned (*)(void *))slot(web_utils,2))(web_utils)).stringValue;
        if (!web_account) return nil;
        if ([call hasPrefix:@"iface_"]) {
            NSString *version = [call substringFromIndex:6];
            NSDictionary *interfaces = @{@"SteamFriends":@8, @"SteamMatchMaking":@10, @"SteamMatchMakingServers":@11,
                @"STEAMUSERSTATS_INTERFACE_VERSION":@13, @"SteamNetworking":@16, @"STEAMREMOTESTORAGE_INTERFACE_VERSION":@17,
                @"STEAMHTTP_INTERFACE_VERSION":@23};
            if (version.length < 4) return nil;
            NSNumber *method = interfaces[[version substringToIndex:version.length-3]];
            if (!method) return nil;
            typedef void *(*Interface)(void *,int,int,const char *);
            void *result = ((Interface)slot(web_client,method.intValue))(web_client,web_account,web_pipe,version.UTF8String);
            if (method.intValue == 13) web_stats = result;
            return result ? @"1" : nil;
        }
        if (web_stats && [call isEqual:@"requestStats"]) return @(((bool (*)(void *))slot(web_stats,0))(web_stats)).stringValue;
        if ([call isEqual:@"ticket"] || [call isEqual:@"ownership"]) {
            typedef void *(*Generic)(void *,int,int,const char *);
            void *tickets = ((Generic)slot(web_client,12))(web_client,web_account,web_pipe,"STEAMAPPTICKET_INTERFACE_VERSION001");
            if ([call isEqual:@"ticket"]) return @(tickets != NULL).stringValue;
            if (!tickets || !web_utils || ((unsigned (*)(void *))slot(web_utils,9))(web_utils) != web_app) return nil;
            typedef unsigned (*Read)(void *,unsigned,void *,unsigned,unsigned *,unsigned *,unsigned *,unsigned *);
            struct { unsigned size, appOffset, userOffset, signatureOffset, signatureSize; uint8_t bytes[4096]; } reply = {0};
            reply.size = ((Read)slot(tickets,0))(tickets,web_app,reply.bytes,sizeof reply.bytes,
                &reply.appOffset,&reply.userOffset,&reply.signatureOffset,&reply.signatureSize);
            if (!reply.size || reply.size > sizeof reply.bytes) return nil;
            return [[NSData dataWithBytes:&reply length:sizeof reply] base64EncodedStringWithOptions:0];
        }
        if ([call isEqual:@"disconnect"]) {
            ((void (*)(void *,int,int))slot(web_client,4))(web_client,web_pipe,web_account);
            web_account = 0; web_user = web_apps = web_stats = NULL;
            return @"0";
        }
        typedef void *(*Interface)(void *,int,int,const char *);
        if ([call isEqual:@"user"]) {
            web_user = ((Interface)slot(web_client,5))(web_client,web_account,web_pipe,"SteamUser019");
            return @(web_user != NULL).stringValue;
        }
        if ([call isEqual:@"apps"]) {
            web_apps = ((Interface)slot(web_client,15))(web_client,web_account,web_pipe,"STEAMAPPS_INTERFACE_VERSION008");
            return @(web_apps != NULL).stringValue;
        }
        if (web_user && [call isEqual:@"steamid"]) return @(((uint64_t (*)(void *))slot(web_user,2))(web_user)).stringValue;
        if (web_user && [call isEqual:@"logged"]) return @(((bool (*)(void *))slot(web_user,1))(web_user)).stringValue;
        if (web_user && [call isEqual:@"handle"]) return @(((int (*)(void *))slot(web_user,0))(web_user)).stringValue;
        if (web_apps && [call isEqual:@"subscribed"]) return @(((bool (*)(void *))slot(web_apps,0))(web_apps)).stringValue;
        if (web_apps && [call isEqual:@"owns"]) return @(((bool (*)(void *,unsigned))slot(web_apps,6))(web_apps,web_app)).stringValue;
        if (web_apps && [call isEqual:@"depots"]) {
            unsigned ids[10];
            unsigned n = ((unsigned (*)(void *,unsigned,unsigned *,unsigned))slot(web_apps,17))(web_apps,web_app,ids,10);
            if (n > 10) return nil;
            NSMutableArray *values = [NSMutableArray array];
            for (unsigned i=0; i<n; ++i) [values addObject:@(ids[i]).stringValue];
            return [values componentsJoinedByString:@","];
        }
        if (web_apps && [call isEqual:@"installed"]) return @(((bool (*)(void *,unsigned))slot(web_apps,19))(web_apps,web_app)).stringValue;
        if (web_apps && [call isEqual:@"build"]) return @(((int (*)(void *))slot(web_apps,23))(web_apps)).stringValue;
        if (web_apps && [call isEqual:@"low"]) return @(((bool (*)(void *))slot(web_apps,1))(web_apps)).stringValue;
        if (web_apps && [call isEqual:@"cafe"]) return @(((bool (*)(void *))slot(web_apps,2))(web_apps)).stringValue;
        if (web_apps && [call isEqual:@"owner"]) return @(((uint64_t (*)(void *))slot(web_apps,20))(web_apps)).stringValue;
        if (web_apps && [call isEqual:@"language"]) {
            const char *s = ((const char *(*)(void *))slot(web_apps,4))(web_apps);
            return s ? @(s) : nil;
        }
        return nil;
    }
}
extern void leaks_game(bool starts);
// A game's connections to Steam end with its process; here they are closed for it, in a game's own order: first the users, then the connection. What
// Steam keeps for a user points to what it keeps for the connection, and the next game would be given what is left.
static void (*game_over)(int code);
static void ended_early(int code);
static double game_began;
static volatile bool asked_to_stop;
static bool evaluator;  // this is Steam's program for install scripts, not a game
// Steam runs it before each start of a game. For a script that has run in the game's Windows folder, Windows does not have to start: its hash is kept there.
static NSString *script_mark, *script_hash;
static bool ran_before(NSString *script, NSString *prefix) {
    NSData *d = [NSData dataWithContentsOfFile:script];
    uint8_t h[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(d.bytes, (CC_LONG)d.length, h);
    script_hash = d.length ? [[NSData dataWithBytes:h length:sizeof h] base64EncodedStringWithOptions:0] : nil;
    script_mark = [prefix stringByAppendingPathComponent:@"install-script"];
    return script_hash && [script_hash isEqual:[NSString stringWithContentsOfFile:script_mark encoding:NSUTF8StringEncoding error:nil]];
}
static volatile bool steam_is_stuck;
static NSString *login_name;
static void close_connections(void) {
    enum { RELEASE_USER = 6, IS_USER = 7 };  // of IClientEngine
    void *client = create_interface ? create_interface("SteamClient017", NULL) : NULL, *engine = create_interface ? create_interface("CLIENTENGINE_INTERFACE_VERSION005", NULL) : NULL;
    int closed = 0, users = 0;
    for (int pipe = 1; client && pipe <= 16; pipe++) {
        for (int user = 1; engine && user <= 16; user++)
            for (int n = 0; n < 64 && ((bool (*)(void *, int, int))slot(engine, IS_USER))(engine, user, pipe); n++, users++)
                ((void (*)(void *, int, int))slot(engine, RELEASE_USER))(engine, pipe, user);
        closed += ((bool (*)(void *, int))slot(client, 1))(client, pipe);
    }
    probe_log("game: %d connections to Steam closed, %d users", closed, users);
}
static uint64_t watched;
static void ended(int code) {
    watched++;
    leaks_game(false);
    note_to_share("%s ended with %d after %.0f s, %zu MB of memory left", evaluator ? "install script" : "game", code, CACurrentMediaTime() - game_began,
                  (size_t)os_proc_available_memory() >> 20);
    if (evaluator && !code && !asked_to_stop) [script_hash writeToFile:script_mark atomically:YES encoding:NSUTF8StringEncoding error:nil];
    // A game that crashed inside Steam's library may have left it locked. Steam has to hear of the end all the same.
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    steam_is_stuck = true;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        close_connections();
        steam_is_stuck = false;
        dispatch_semaphore_signal(done);
    });
    if (dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 8 * NSEC_PER_SEC))) probe_log("game: Steam's library does not let go of the game");
    // Steam gives the next game all of the app's settings
    for (NSString *n in @[@"MADEIRA_STEAM_APPID", @"MADEIRA_STEAM_APPPATH", @"MADEIRA_NO_STEAM_IDENTITY", @"MADEIRA_WOW_HOLD_WINDOWS"]) unsetenv(n.UTF8String);
    if (game_over) game_over(code);
    ended_early(code);
}
static bool is_32bit(NSString *program) {
    // By its name on the disk, which Steam may write differently (MacFiles.m)
    FILE *(*by_name)(const char *, const char *) = dlsym(RTLD_DEFAULT, "Yopen");
    FILE *f = by_name ? by_name(program.fileSystemRepresentation, "rb") : NULL;
    NSFileHandle *h = f ? [[NSFileHandle alloc] initWithFileDescriptor:dup(fileno(f)) closeOnDealloc:YES] : nil;
    if (f) fclose(f);
    NSData *d = [h readDataOfLength:4096];
    [h closeFile];
    uint32_t at = d.length > 64 ? *(uint32_t *)((char *)d.bytes + 60) : 0;
    return at && at + 6ul <= d.length && *(uint16_t *)((char *)d.bytes + at + 4) == 0x14c;
}
// A 64-bit launcher can have a 32-bit game behind it. Installers and the like in its folder say nothing about the game.
static bool has_32bit(NSString *game) {
    NSDirectoryEnumerator *all = [NSFileManager.defaultManager enumeratorAtPath:game];
    for (NSString *f in all) {
        if (all.level >= 4) [all skipDescendants];
        if ([f.pathExtension caseInsensitiveCompare:@"exe"]) continue;
        if ([f rangeOfString:@"redist|setup|install|unins|crash|report|dotnet|directx" options:NSRegularExpressionSearch | NSCaseInsensitiveSearch].length) continue;
        if (is_32bit([game stringByAppendingPathComponent:f])) return true;
    }
    return false;
}
static bool run(char *const argv[], char *const env[], const char *folder, void (*over)(int code)) {
    int n = 0;
    while (argv[n]) n++;
    if (n < 3) return false;
    NSString *program = @(argv[2]);
    NSRange at = [program rangeOfString:@"/steamapps/"];
    evaluator = [program hasSuffix:@"/legacycompat/iscriptevaluator.exe"];
    if (evaluator) at = [program rangeOfString:@"/legacycompat/"];
    const char *id = value(env, "SteamAppId") ?: value(env, "STEAM_COMPAT_APP_ID"), *data = value(env, "STEAM_COMPAT_DATA_PATH");
    // EA's games are started by a link, which Proton's steam.exe hands to the EA app: there is no file, and the game's folder is what Steam says it is.
    bool link = [program rangeOfString:@"://"].location != NSNotFound;
    // One that was added to Steam by hand has its Windows folder in Steam's own library and no number. The app's folder may have moved since.
    bool own = !link && at.location == NSNotFound && data;
    NSRange in = own || (link && data) ? [@(data) rangeOfString:@"/steamapps/compatdata/"] : at;
    if (in.location == NSNotFound || !(id || own)) { probe_log("game: no library or number for %s", argv[2]); return false; }
    NSString *library = [own || (link && data) ? @(data) : program substringToIndex:in.location];
    if (own) {
        NSString *documents = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES)[0];
        NSRange d = [program rangeOfString:@"/Documents/"];
        if (d.location != NSNotFound && ![NSFileManager.defaultManager fileExistsAtPath:program]) program = [documents stringByAppendingPathComponent:[program substringFromIndex:NSMaxRange(d)]];
        id = "0"; folder = NULL;
        probe_log("game: %s is not from Steam", program.lastPathComponent.UTF8String);
    }
    NSString *prefix = [data ? @(data) : [NSString stringWithFormat:@"%@/steamapps/compatdata/%s", library, id] stringByAppendingPathComponent:@"pfx"];
    NSString *steam = [prefix stringByAppendingPathComponent:@"drive_c/Program Files (x86)/Steam"], *apps = [steam stringByAppendingPathComponent:@"steamapps"];
    make_prefix(@(argv[0]), prefix, library);
    if (evaluator && ran_before([NSString stringWithFormat:@"%@/legacycompat/evaluatorscript_%s.vdf", library, id], prefix)) {
        probe_log("game: its install script has run already");
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 50 * NSEC_PER_MSEC), dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{ over(0); });
        return true;
    }
    NSFileManager *fm = NSFileManager.defaultManager;
    if ([fm destinationOfSymbolicLinkAtPath:apps error:nil]) [fm removeItemAtPath:apps error:nil];
    [fm createDirectoryAtPath:apps withIntermediateDirectories:YES attributes:nil error:nil];  // steam.exe writes a library list of its own there
    NSMutableDictionary *links = [@{[apps stringByAppendingPathComponent:@"common"]: [library stringByAppendingPathComponent:@"steamapps/common"],
                            [apps stringByAppendingPathComponent:@"workshop"]: [library stringByAppendingPathComponent:@"steamapps/workshop"],
                            [steam stringByAppendingPathComponent:@"legacycompat"]: [library stringByAppendingPathComponent:@"legacycompat"]} mutableCopy];
    // Valve's Windows files for this, from the Linux client. Games check that they are genuine; Wine loads lsteamclient in the place of steamclient (Windows.m).
    NSString *legacy = valve_for_windows();
    for (NSString *f in [fm contentsOfDirectoryAtPath:legacy error:nil]) links[[steam stringByAppendingPathComponent:f]] = [legacy stringByAppendingPathComponent:f];
    for (NSString *link in links) {  // the app's folder changes when it is installed again
        [fm removeItemAtPath:link error:nil];
        [fm createSymbolicLinkAtPath:link withDestinationPath:links[link] error:nil];
    }
    // As Proton does: Valve's steam.exe prepares what a game expects of a running Steam, starts the game and ends with it.
    NSMutableString *arguments = [NSMutableString stringWithFormat:@"\"%@\"", link ? program : windows_path(program, library)];
    for (int i = 3; i < n; i++) [arguments appendFormat:strpbrk(argv[i], " \t") || !*argv[i] ? @" \"%s\"" : @" %s", argv[i]];
    const char *installed = value(env, "STEAM_COMPAT_INSTALL_PATH");
    NSString *beside = link ? (installed ? @(installed) : library) : program.stringByDeletingLastPathComponent;
    env = with_settings(@(argv[0]), env, arguments, beside);
    NSArray *parts = own || link ? nil : [[program substringFromIndex:NSMaxRange(at)] pathComponents];  // common/<game>/...
    NSString *game = parts.count > 2 && !evaluator ? [NSString stringWithFormat:@"%@/steamapps/%@/%@", library, parts[0], parts[1]] : beside;
    game_over = over;
    const char *name = value(env, "SteamUser") ?: value(env, "SteamAppUser");
    login_name = name ? @(name) : nil;
    leaks_game(true);
    if (!(windows = put_together(@(argv[0])))) return false;
    link_proton(@(argv[0]), prefix);
    pid_t (*number)(void) = dlsym(RTLD_DEFAULT, "running_game");
    set_numbers(evaluator ? 0 : (uint32_t)strtoul(id, NULL, 10), number ? number() : getpid());
    void (*order)(void) = dlsym(RTLD_DEFAULT, "steam_input_order");
    if (order) dispatch_async(dispatch_get_main_queue(), ^{ order(); });
    // Madeira gives the program this number, or that of a game of its own if there is none and it is not told that this is no game
    if (evaluator || own) setenv("MADEIRA_NO_STEAM_IDENTITY", "1", 1); else setenv("MADEIRA_STEAM_APPID", id, 1);
    // A 32-bit program needs 4 GB of addresses in one place, which has to be taken before anything else of the game is there
    // for each that runs: often a launcher and the game. The program for install scripts has a service that starts an installer, which may start
    // Windows Installer, that a helper, and that a program of the installer's.
    // The EA app is several programs and services before the game, like an install script.
    if (evaluator || link || is_32bit(program) || has_32bit(game)) setenv("MADEIRA_WOW_HOLD_WINDOWS", evaluator || link ? "5" : "2", 1); else unsetenv("MADEIRA_WOW_HOLD_WINDOWS");
    setenv("MADEIRA_STEAM_APPPATH", windows_path(game, library).UTF8String, 1);
    note_to_share("%s of app %s starts, %zu MB of memory left", evaluator ? "install script" : "game", id, (size_t)os_proc_available_memory() >> 20);
    return game_start(prefix, @"C:\\windows\\system32\\steam.exe", arguments, evaluator ? @"C:\\Program Files (x86)\\Steam" : windows_path(folder && *folder ? @(folder) : beside, library), env, steamclient, ended);
}
// Steam itself says nothing when a game does not start or ends at once.
static UIWindow *telling;
static void told(void) { telling.hidden = YES; telling = nil; }
static void tell(NSString *title, NSString *message, NSString *button, void (^action)(void)) {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (telling) return;
        for (UIScene *s in UIApplication.sharedApplication.connectedScenes) if ([s isKindOfClass:UIWindowScene.class]) telling = [[UIWindow alloc] initWithWindowScene:(UIWindowScene *)s];
        telling.windowLevel = UIWindowLevelAlert;
        telling.rootViewController = [UIViewController new];
        telling.hidden = NO;
        UIAlertController *a = [UIAlertController alertControllerWithTitle:title message:message preferredStyle:UIAlertControllerStyleAlert];
        [a addAction:[UIAlertAction actionWithTitle:button ? @"Later" : @"OK" style:UIAlertActionStyleCancel handler:^(UIAlertAction *x) { told(); }]];
        if (button) [a addAction:[UIAlertAction actionWithTitle:button style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) { action(); }]];
        [telling.rootViewController presentViewController:a animated:YES completion:nil];
    });
}
// Rare: the last game left something behind that only a new start of the app clears.
static void ask_to_close(void) {
    tell(@"The game can't start", @"The last game didn't close completely. Close DroidDeck and open it again, then you can play.", @"Close DroidDeck", ^{ _exit(0); });
}
// The logs of the last game, without the number and the login name of the Steam account. Steam gives a game the name in its settings, which Wine's log lists.
static void share_logs(void) {
    NSString *documents = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES)[0];
    NSMutableArray *files = [NSMutableArray new];
    NSString *name = login_name;
    for (NSString *n in @[@"shell.log", @"probe.log", @"madeira-log.txt"]) {
        NSData *d = [NSData dataWithContentsOfFile:[documents stringByAppendingPathComponent:n]];
        NSString *s = d ? [[NSString alloc] initWithData:d encoding:NSISOLatin1StringEncoding] : nil;
        s = [s stringByReplacingOccurrencesOfString:@"7656[0-9]{13}|(?<=userdata/)[0-9]+" withString:@"(account)" options:NSRegularExpressionSearch range:NSMakeRange(0, s.length)];
        if (name.length) s = [s stringByReplacingOccurrencesOfString:name withString:@"(name)" options:NSCaseInsensitiveSearch range:NSMakeRange(0, s.length)];
        NSURL *to = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:[@"DroidDeck-" stringByAppendingString:n]]];
        if ([[s dataUsingEncoding:NSISOLatin1StringEncoding] writeToURL:to atomically:YES]) [files addObject:to];
    }
    UIActivityViewController *a = [[UIActivityViewController alloc] initWithActivityItems:files applicationActivities:nil];
    a.completionWithItemsHandler = ^(UIActivityType t, BOOL done, NSArray *items, NSError *e) { told(); };
    a.popoverPresentationController.sourceView = telling.rootViewController.view;
    a.popoverPresentationController.sourceRect = CGRectMake(CGRectGetMidX(telling.bounds), CGRectGetMidY(telling.bounds), 1, 1);
    [telling.rootViewController presentViewController:a animated:YES completion:nil];
}
// Games are at 0x7000000000 and above (Windows.m). iOS gives an app addresses that high, and the memory for a game, only with this right.
static bool has_right(NSString *name) {
    CFTypeRef (*mine)(CFAllocatorRef) = dlsym(RTLD_DEFAULT, "SecTaskCreateFromSelf");
    CFTypeRef (*get)(CFTypeRef, CFStringRef, CFErrorRef *) = dlsym(RTLD_DEFAULT, "SecTaskCopyValueForEntitlement");
    CFTypeRef task = mine && get ? mine(NULL) : NULL;
    id value = task ? CFBridgingRelease(get(task, (__bridge CFStringRef)name, NULL)) : nil;
    if (task) CFRelease(task);
    return !task || [value isEqual:@YES];
}
// Also for App.m: without the right, a phone with less memory gives Steam's browser too few addresses to start
bool app_has_memory_right(void) { return has_right(@"com.apple.developer.kernel.increased-memory-limit"); }
static bool has_room(void) {
    extern bool shell_signed(void);
    if (shell_signed()) {
        tell(@"Windows games need the regular start", @"Reopen DroidDeck and start Steam with the JIT unlock to play this game.", nil, nil);
        return false;
    }
    task_vm_info_data_t i = {0};
    mach_msg_type_number_t n = TASK_VM_INFO_COUNT;
    if (task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&i, &n) || n < TASK_VM_INFO_REV2_COUNT) return true;
    struct utsname phone;
    uname(&phone);
    bool right = has_right(@"com.apple.developer.kernel.increased-memory-limit");
    probe_log("game: %s, iOS %s, %zu MB left, addresses up to %llx, memory right %d", phone.machine, UIDevice.currentDevice.systemVersion.UTF8String,
              os_proc_available_memory() >> 20, i.max_address, right);
    if (enough_addresses(i.max_address)) return true;
    if (right) tell(@"Games can't run on this device", @"iOS gives apps fewer addresses here than Windows games need. Steam works, games don't.", nil, nil);
    else tell(@"Games can't run in this install", @"DroidDeck was installed without Apple's \u201cIncreased Memory Limit\u201d right. Steam works without it, games don't.\n\n"
              "Install the app again with a tool that gives it this right, such as iloader.", nil, nil);
    return false;
}
void game_stop(void);
static uint64_t pictures_before;
extern uint64_t game_pictures(void);
// Wine counts the pictures; some, such as Peggle's, are only known to what puts them on the screen (wine/Gamescope.m).
static bool drew(void) {
    int (*frames)(double *, int) = lib ? dlsym(lib, "gamescope_frames") : NULL;
    double last;
    return game_pictures() != pictures_before || (frames && frames(&last, 1) == 1 && last > game_began);
}
static void ended_early(int code) {
    if (evaluator || asked_to_stop || drew()) return;
    note_to_share("the game ended with %d before it drew anything", code);
    tell(@"The game ended before it showed anything", @"It may not work in DroidDeck yet. The log can show why: share it and add it to an issue on GitHub.", @"Share the log", ^{ share_logs(); });
}

// How many pictures games have drawn so far, for the log
uint64_t game_pictures(void) {
    uint64_t (*count)(void) = lib ? dlsym(lib, "windows_pictures") : NULL;
    return count ? count() : 0;
}
// Who reports a slow start cannot say how long it was, so the log does.
static void watch_for_picture(uint64_t game) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        if (game != watched) return;
        if (!drew()) watch_for_picture(game);
        else note_to_share("the game drew its first picture after %.0f s", CACurrentMediaTime() - game_began);
    });
}
// Steam's threads have no autorelease pool.
__attribute__((visibility("default"))) bool game_run(char *const argv[], char *const env[], const char *folder, void (*over)(int code)) {
    @autoreleasepool {
        dispatch_async(dispatch_get_main_queue(), ^{ told(); });  // about the game before
        extern bool shell_signed(void), web_game(NSString *, unsigned, unsigned, void (*)(int));
        if (shell_signed() && argv[0] && argv[1] && argv[2]) {
            NSString *program = @(argv[2]);
            const char *id = value(env, "SteamAppId") ?: value(env, "STEAM_COMPAT_APP_ID");
            probe_log("signed launch: %s %s", id ?: "-", program.lastPathComponent.UTF8String);
            // The local port is part of the origin that owns this game's WebKit saves.
            NSDictionary *profiles = @{@"3480":@[@"Peggle.exe",@49348], @"8400":@[@"GeometryWars.exe",@49349],
                                       @"48000":@[@"limbo.exe",@49350], @"219150":@[@"HotlineMiami.exe",@49351]};
            NSArray *profile = id ? profiles[@(id)] : nil;
            NSString *exe = profile.firstObject;
            if (exe && [program.lastPathComponent caseInsensitiveCompare:exe] == NSOrderedSame) {
                unsigned app = (unsigned)atoi(id);
                if (!web_connect(app)) return false;
                if (web_game([program.stringByDeletingLastPathComponent stringByAppendingPathComponent:exe], app, [profile.lastObject unsignedIntValue], over)) return true;
                web_disconnect();
                return false;
            }
        }
        if (!has_room()) return false;
        asked_to_stop = false;
        pictures_before = game_pictures();
        uint64_t game = ++watched;
        game_began = CACurrentMediaTime();
        bool good = !steam_is_stuck && run(argv, env, folder, over);
        if (good && !evaluator) watch_for_picture(game);
        if (asked_to_stop) game_stop();  // while it was being prepared
        bool (*again)(void) = lib ? dlsym(lib, "windows_can_start") : NULL;
        if (!good && (steam_is_stuck || (again && !again()))) ask_to_close();
        return good;
    }
}
__attribute__((visibility("default"))) void game_stop(void) {
    extern void web_stop(void);
    web_stop();
    void (*stop)(void) = lib ? dlsym(lib, "windows_stop") : NULL;
    asked_to_stop = true;
    if (stop) stop();
}
