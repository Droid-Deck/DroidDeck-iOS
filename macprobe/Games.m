// Starts Windows programs: loads Wine (wine/Windows.m, libwindows.dylib) when the first one is asked for.
// Documents/windows holds libwindows.dylib and the folders it needs (dev.sh windows).
#import <Foundation/Foundation.h>
#include <dlfcn.h>
#include <sys/clonefile.h>
#include <unistd.h>

extern void probe_log(const char *fmt, ...);
extern void *shell_view(const char *path, size_t *size, bool *known);

static NSString *windows_folder(void) {
    return [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES)[0] stringByAppendingPathComponent:@"windows"];
}
// prefix: folder with drive_c. program: a Windows path or the name of one of Wine's own programs.
bool game_start(NSString *prefix, NSString *program, NSString *arguments, NSString *start_in, void (*over)(int code)) {
    static void *lib;
    if (!lib) {
        NSString *path = [windows_folder() stringByAppendingPathComponent:@"libwindows.dylib"];
        CFTimeInterval began = CFAbsoluteTimeGetCurrent();
        shell_view(path.fileSystemRepresentation, NULL, NULL);
        lib = dlopen(path.fileSystemRepresentation, RTLD_NOW | RTLD_LOCAL);
        probe_log("windows: library %s in %.0f ms%s%s", lib ? "loaded" : "FAILED", (CFAbsoluteTimeGetCurrent() - began) * 1000, lib ? "" : ": ", lib ? "" : dlerror());
        if (!lib) return false;
    }
    bool (*start)(const char *, const char *, const char *, const char *, const char *, void (*)(const char *, ...), void (*)(int)) = dlsym(lib, "windows_start");
    return start && start(windows_folder().fileSystemRepresentation, prefix.fileSystemRepresentation, program.UTF8String, arguments.UTF8String, start_in.UTF8String, probe_log, over);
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
    game_start([documents stringByAppendingPathComponent:@"windows-test"], line[0], line[1], line[2], NULL);
    return true;
}
