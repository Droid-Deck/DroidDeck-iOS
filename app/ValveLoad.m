// Loads Valve's Mac libraries exactly as Valve ships them. Nothing on disk is changed or signed again.
// The system's loader (dyld) refuses files that are unsigned or made for the Mac. With JIT unlocked this app may run its own memory, so
// dyld is given each file from memory: a private view in which only the load instructions are adjusted (platform, library names, imports).
// What an import needs is decided here by asking the phone's own libraries, not from a list, so it holds for any Steam version.
#import <Foundation/Foundation.h>
#include <dlfcn.h>
#include <sys/clonefile.h>
#include <mach-o/fat.h>
#include <mach-o/loader.h>
#include <unistd.h>

void probe_log(const char *fmt, ...);
extern bool _dyld_shared_cache_contains_path(const char *);

extern void *shell_view(const char *path, size_t *size, bool *known);  // shell.m: dyld sees the file as this view shows it

// Adjusting the load instructions

enum { FLAT = 0xFE };
static const char *const spare[] = {"bz2.1.0", "sqlite3", "xml2.2", "resolv.9", "xslt.1", "compression", "charset.1", "edit.3", "archive.2", "network",
                                    "iconv.2", "exslt.0", "form.5.4", "panel.5.4", "ncurses.5.4", "lzma.5", "tidy.A", "ffi", "mecab", "icucore.A", "objc.A", "z.1"};
// Denied to iOS apps, or answered by this app: the import is renamed to start with Z, which libMacShim supplies.
static const char owned[] = " semget semctl semop sem_open sem_close sem_unlink sem_post sem_wait sem_trywait shm_open shm_unlink fork dup2 system popen pclose"
    " execv execvp posix_spawn posix_spawn_file_actions_addchdir_np kevent kill waitpid waitid usleep nanosleep sysctl dlopen dladdr _NSGetExecutablePath mmap munmap dlsym exit _exit CreateSimpleProcess bind connect IONotificationPortGetRunLoopSource"
    " bootstrap_check_in bootstrap_look_up malloc_zone_register malloc_zone_unregister malloc_get_all_zones AudioObjectHasProperty AudioObjectGetPropertyData AudioObjectGetPropertyDataSize"
    " AudioObjectSetPropertyData AudioObjectIsPropertySettable AudioObjectAddPropertyListener AudioObjectRemovePropertyListener"
    " AudioObjectAddPropertyListenerBlock AudioObjectRemovePropertyListenerBlock AudioDeviceCreateIOProcID AudioDeviceDestroyIOProcID AudioDeviceStart"
    " AudioDeviceStop AudioDeviceDuck AudioHardwareAddPropertyListener AudioHardwareRemovePropertyListener AudioHardwareCreateAggregateDevice"
    " AudioHardwareDestroyAggregateDevice AudioComponentFindNext AudioUnitSetProperty AudioUnitGetProperty AudioUnitInitialize AudioOutputUnitStart AudioOutputUnitStop Plat_IsSteamOS GetPlatformName _Z9V_stristrPKcS0_ ";
static const char owned_by_game[] = " getpid getenv ";  // a game's own instance also has its own process number and environment
static bool for_game;
static const char owned_by_browser[] = " free realloc malloc_size ";
// These take names of files (MacFiles.m). Theirs start with Y.
static const char files_by_name[] = " open openat fopen opendir scandir stat lstat statfs access chdir chmod mkdir rmdir remove unlink utime readlink link symlink copyfile getxattr removexattr"
    " realpath$DARWIN_EXTSN rename ";
static bool takes_name(const char *file, const char *name) {
    char want[128];
    return snprintf(want, sizeof want, " %s ", name + 1) < (int)sizeof want && strstr(files_by_name, want) && !strstr(file, "Chromium");
}
static bool is_owned(const char *file, const char *name) {
    char want[128];
    return snprintf(want, sizeof want, " %s ", name + 1) < (int)sizeof want &&
        (strstr(owned, want) || (for_game && strstr(owned_by_game, want)) || (strstr(file, "Chromium") && strstr(owned_by_browser, want)));
}

static NSMutableDictionary<NSString *, NSString *> *names;  // Valve's file name -> the name it is loaded under
static NSMutableSet<NSString *> *promised;                  // exported by one of Valve's own libraries, some not loaded yet

typedef struct { char name[256]; void *handle; bool ours; } Library;
typedef struct { Library list[128]; int count, moved, missing; const char *file; } Imports;

// Where an import is to be looked up: its own library if that has it, otherwise any loaded one. NULL name: keep the given one.
static int choose(Imports *im, const char *name, int ordinal, bool weak, char *renamed) {
    if (is_owned(im->file, name)) { snprintf(renamed, 256, "_Z%s", name + 2); im->moved++; return FLAT; }
    if (takes_name(im->file, name)) { snprintf(renamed, 256, "_Y%s", name + 2); im->moved++; return FLAT; }
    if (ordinal < 1 || ordinal > im->count) return ordinal;
    Library *l = &im->list[ordinal - 1];
    if (l->ours || (l->handle && dlsym(l->handle, name + 1))) return ordinal;
    im->moved++;
    if (!weak && !dlsym(RTLD_DEFAULT, name + 1) && ![promised containsObject:@(name)]) {
        im->missing++;
        probe_log("original: %s needs %s, which nothing here has", im->file, name);
        snprintf(renamed, 256, "_Zabsorb");
    }
    return FLAT;
}
static const uint8_t *skip(const uint8_t *p) { while (*p & 128) p++; return p + 1; }
static uint64_t number(const uint8_t *p) { uint64_t v = 0; int s = 0; do v |= (uint64_t)(*p & 127) << s, s += 7; while (*p++ & 128); return v; }

// The older kind of import table: a small program, written again with other libraries and names.
static NSData *rebind(Imports *im, const uint8_t *p, size_t n) {
    NSMutableData *out = [NSMutableData dataWithCapacity:n * 2];
    const uint8_t *end = p + n;
    const char *symbol = "";
    char named[256] = "";
    uint8_t flags = 0;
    int ordinal = 0, written = INT_MIN;
    while (p < end) {
        uint8_t op = *p & 0xF0, low = *p & 15;
        const uint8_t *q = p + 1;
        if (op == BIND_OPCODE_SET_DYLIB_ORDINAL_IMM) ordinal = low;
        else if (op == BIND_OPCODE_SET_DYLIB_ORDINAL_ULEB) { ordinal = (int)number(q); q = skip(q); }
        else if (op == BIND_OPCODE_SET_DYLIB_SPECIAL_IMM) ordinal = low ? (int8_t)(0xF0 | low) : 0;
        else if (op == BIND_OPCODE_SET_SYMBOL_TRAILING_FLAGS_IMM) { flags = *p; symbol = (const char *)q; named[0] = 0; q += strlen(symbol) + 1; }
        else {
            if (op >= BIND_OPCODE_DO_BIND && op <= BIND_OPCODE_DO_BIND_ULEB_TIMES_SKIPPING_ULEB) {  // the library may follow the name
                char name[256];
                strlcpy(name, symbol, sizeof name);
                int to = choose(im, symbol, ordinal, flags & BIND_SYMBOL_FLAGS_WEAK_IMPORT, name);
                if (to != written) {
                    uint8_t b[3] = {BIND_OPCODE_SET_DYLIB_ORDINAL_ULEB, (uint8_t)(to & 127), 0};
                    if (to == FLAT) b[0] = BIND_OPCODE_SET_DYLIB_SPECIAL_IMM | 0xE;
                    else if (to <= 0) b[0] = BIND_OPCODE_SET_DYLIB_SPECIAL_IMM | (to & 15);
                    [out appendBytes:b length:to > 0 && to != FLAT ? 2 : 1];
                    written = to;
                }
                if (strcmp(name, named)) { [out appendBytes:&flags length:1]; [out appendBytes:name length:strlen(name) + 1]; strlcpy(named, name, sizeof named); }
            }
            if (op == BIND_OPCODE_SET_ADDEND_SLEB || op == BIND_OPCODE_SET_SEGMENT_AND_OFFSET_ULEB || op == BIND_OPCODE_ADD_ADDR_ULEB ||
                op == BIND_OPCODE_DO_BIND_ADD_ADDR_ULEB) q = skip(q);
            else if (op == BIND_OPCODE_DO_BIND_ULEB_TIMES_SKIPPING_ULEB) q = skip(skip(q));
            else if (op == BIND_OPCODE_THREADED) return nil;
            [out appendBytes:p length:q - p];
            if (!op) written = INT_MIN, named[0] = 0;  // entries used on first call are read one by one
        }
        p = q;
    }
    return out;
}

static bool adjust(uint8_t *d, size_t size, const char *file, NSString *loaded_as) {
    struct mach_header_64 *h = (void *)d;
    Imports *im = calloc(1, sizeof *im);
    im->file = file;
    if (h->filetype == MH_EXECUTE) { h->filetype = MH_DYLIB; h->flags = (h->flags & ~MH_PIE) | MH_NO_REEXPORTED_DYLIBS; }  // its start stays in LC_MAIN
    struct dyld_info_command *older = NULL;
    struct linkedit_data_command *chained = NULL, *signature = NULL;
    struct load_command *c = (void *)(h + 1);
    int spares = 0;
    bool shim = false;
    for (uint32_t i = 0; i < h->ncmds; i++, c = (void *)((char *)c + c->cmdsize)) {
        struct dylib_command *l = (void *)c;
        switch (c->cmd) {
        case LC_SEGMENT_64: {
            struct segment_command_64 *s = (void *)c;
            if (!strcmp(s->segname, "__PAGEZERO")) { s->vmaddr = 0x100000000 - 0x4000; s->vmsize = 0x4000; }
            break; }
        case LC_BUILD_VERSION: ((struct build_version_command *)c)->platform = PLATFORM_IOS; ((struct build_version_command *)c)->minos = 16 << 16; break;
        case LC_LOAD_DYLINKER:  // a program has no library name; this unused entry has room for one
            c->cmd = LC_ID_DYLIB; l->dylib = (struct dylib){{24}, 1, 0x10000, 0x10000};
            memset((char *)c + 24, 0, c->cmdsize - 24); strlcpy((char *)c + 24, "helper", c->cmdsize - 24);
            break;
        case LC_DYLD_INFO: case LC_DYLD_INFO_ONLY: older = (void *)c; break;
        case LC_DYLD_CHAINED_FIXUPS: chained = (void *)c; break;
        case LC_CODE_SIGNATURE: signature = (void *)c; break;
        case LC_ID_DYLIB: case LC_LOAD_DYLIB: case LC_LOAD_WEAK_DYLIB: case LC_REEXPORT_DYLIB: case LC_LOAD_UPWARD_DYLIB: {
            char *path = (char *)c + l->dylib.name.offset;
            size_t room = c->cmdsize - l->dylib.name.offset;
            NSString *old = @(path), *base = old.lastPathComponent, *new = old;
            if (c->cmd == LC_ID_DYLIB) {
                new = [@"@rpath/" stringByAppendingString:loaded_as];
                if (new.length < room) { memset(path, 0, room); strlcpy(path, new.UTF8String, room); }
                break;
            }
            Library *to = &im->list[im->count++];
            NSRange v = [old rangeOfString:@".framework/Versions/"];
            if (v.length) new = [[old substringToIndex:v.location + 10] stringByAppendingPathComponent:base];
            if (names[base]) { new = [@"@rpath/" stringByAppendingString:names[base]]; to->ours = true; }
            else if ([old hasPrefix:@"@"] || !_dyld_shared_cache_contains_path(new.UTF8String)) {
                if (!shim) { new = @"@rpath/libMacShim.dylib"; shim = true; }
                else {  // dyld refuses the same file twice, so further ones become libraries that are not otherwise used; they may be missing
                    NSData *commands = [NSData dataWithBytesNoCopy:d length:h->sizeofcmds freeWhenDone:NO];
                    do new = [NSString stringWithFormat:@"/usr/lib/lib%s.dylib", spare[spares++]];
                    while (spares < 22 && [commands rangeOfData:[new dataUsingEncoding:NSUTF8StringEncoding] options:0 range:NSMakeRange(0, commands.length)].length);
                    c->cmd = LC_LOAD_WEAK_DYLIB;
                }
            }
            if (new.length >= room) { probe_log("original: %s: no room for %s", file, new.UTF8String); return false; }
            memset(path, 0, room); strlcpy(path, new.UTF8String, room);
            strlcpy(to->name, new.UTF8String, sizeof to->name);
            if (!to->ours) to->handle = dlopen(to->name, RTLD_LAZY | RTLD_FIRST);
            break; }
        }
    }
    int total = 0;
    if (chained) {
        struct { uint32_t version, starts, imports, symbols, count, format, packed; } *f = (void *)(d + chained->dataoff);
        if (f->format != 1) { probe_log("original: %s: import format %u is new", file, f->format); return false; }
        uint32_t *list = (void *)((char *)f + f->imports);
        total = f->count;
        for (uint32_t i = 0; i < f->count; i++) {
            char *name = (char *)f + f->symbols + (list[i] >> 9), renamed[256];
            strlcpy(renamed, name, sizeof renamed);
            int to = choose(im, name, (int8_t)(list[i] & 0xFF) < 0 ? (int8_t)(list[i] & 0xFF) : (int)(list[i] & 0xFF), list[i] >> 8 & 1, renamed);
            list[i] = (list[i] & ~0xFFu) | (to & 0xFF);
            if (strcmp(renamed, name)) {
                if (strlen(renamed) <= strlen(name)) strcpy(name, renamed);
                else { probe_log("original: %s: no room to rename %s", file, name); return false; }
            }
        }
    } else if (older) {  // the new tables go where Valve's signature was; dyld is told the rest is the signature, which it no longer reads
        NSData *now = rebind(im, d + older->bind_off, older->bind_size), *late = rebind(im, d + older->lazy_bind_off, older->lazy_bind_size);
        uint32_t at = signature ? (signature->dataoff + 15) & ~15u : 0, then = (uint32_t)(at + now.length + 15) & ~15u, end = (uint32_t)(then + late.length + 15) & ~15u;
        if (!now || !late || !signature || end >= signature->dataoff + signature->datasize) { probe_log("original: %s: no room for its imports", file); return false; }
        uint32_t stop = signature->dataoff + signature->datasize;
        memcpy(d + at, now.bytes, now.length); memcpy(d + then, late.bytes, late.length);
        older->bind_off = at; older->bind_size = (uint32_t)now.length; older->lazy_bind_off = then; older->lazy_bind_size = (uint32_t)late.length;
        signature->dataoff = end; signature->datasize = stop - end;
    }
    probe_log("original: %s: %d libraries, %d imports, %d looked up elsewhere, %d missing", file, im->count, total, im->moved, im->missing);
    free(im);
    return true;
}

// Loading

// Valve's files that run here, where Valve's packages have them. The web helper and a game are processes of their own on a Mac, so each gets its own
// instance of some libraries: file clones that go by other names in memory. Every other missing library is answered by libMacShim.
enum { STEAM, HELPS, HELPS_CLONE, GAME, GAME_CLONE, SERVES };  // ipcserver removes the names that ended programs leave behind; launchd runs it on a Mac
#define HELPER "webhelpers_osx/Frameworks/Steam Helper.app/Contents/MacOS/"
#define CEF "webkit_osx/Frameworks/Chromium Embedded Framework.framework/Versions/A/"
static struct { const char *path, *as; int kind; uint8_t *part; size_t size; bool adjusted; } files[] = {
    {"bins_osx/crashhandler.dylib"}, {"bins_osx/libtier0_s.dylib"}, {"bins_osx/libvstdlib_s.dylib"}, {"bins_osx/libaudio.dylib"},
    {"bins_osx/filesystem_stdio.dylib"}, {"bins_client_osx/steamclient.dylib"}, {"bins_osx/libvideo.dylib"}, {"bins_osx/vgui2_s.dylib"},
    {"bins_osx/chromehtml.dylib"}, {"bins_osx/steamservice.dylib"}, {"bins_osx/friendsui.dylib"}, {"bins_osx/steamui.dylib"},
    {"MacOS/libtier0_s.dylib", "libhtier0.dylib", HELPS_CLONE}, {"MacOS/libvstdlib_s.dylib", "libhvstdlib.dylib", HELPS_CLONE},
    {HELPER "Steam Helper", "helper", HELPS},
    {CEF "Chromium Embedded Framework", "libcef.dylib", HELPS}, {CEF "Libraries/libEGL.dylib", NULL, HELPS}, {CEF "Libraries/libGLESv2.dylib", NULL, HELPS},
    {"bins_osx/ipcserver", NULL, SERVES},
    {"Game/libtier0_s.dylib", "libgtier0.dylib", GAME_CLONE}, {"Game/libvstdlib_s.dylib", "libgvstdlib.dylib", GAME_CLONE},
    {"Game/steamclient.dylib", "gameclient.dylib", GAME_CLONE}};
enum { FILES = sizeof files / sizeof *files };
static NSString *root, *clones;
static bool bundled;

static const char *leaf(const char *path) { const char *s = strrchr(path, '/'); return s ? s + 1 : path; }
static const char *loaded_as(int i) { return files[i].as ?: leaf(files[i].path); }
static int group(int i) { return (files[i].kind + 1) / 2; }
static bool cloned(int i) { return files[i].kind == HELPS_CLONE || files[i].kind == GAME_CLONE; }
static NSString *signed_name(int i) {
    NSString *name = @(loaded_as(i));
    return [name hasSuffix:@".dylib"] ? name : [name stringByAppendingString:@".dylib"];
}
static NSString *full(int i) {
    if (bundled) return [NSBundle.mainBundle.privateFrameworksPath stringByAppendingPathComponent:signed_name(i)];
    return [cloned(i) ? clones : root stringByAppendingPathComponent:@(files[i].path)];
}
void valve_bundled(void) { bundled = true; }

static uint8_t *arm64_part(uint8_t *data, size_t *size) {
    struct fat_header *f = (void *)data;
    if (f->magic != FAT_CIGAM) return data;
    struct fat_arch *a = (void *)(f + 1);
    for (uint32_t i = 0; i < OSSwapInt32(f->nfat_arch); i++)
        if (OSSwapInt32(a[i].cputype) == CPU_TYPE_ARM64) { *size = OSSwapInt32(a[i].size); return data + OSSwapInt32(a[i].offset); }
    return NULL;
}
static void walk(const uint8_t *trie, const uint8_t *node, char *name, size_t n) {
    uint64_t here = number(node);
    const uint8_t *p = skip(node);
    if (here) [promised addObject:@(name)];
    p += here;
    for (int kids = *p++; kids--;) {
        size_t more = strlen((const char *)p);
        if (n + more >= 4096) return;
        memcpy(name + n, p, more + 1);
        p += more + 1;
        walk(trie, trie + number(p), name, n + more);
        name[n] = 0;
        p = skip(p);
    }
}
static void note_exports(const uint8_t *d) {
    const struct mach_header_64 *h = (void *)d;
    const struct load_command *c = (void *)(h + 1);
    uint32_t at = 0, size = 0;
    for (uint32_t i = 0; i < h->ncmds; i++, c = (void *)((char *)c + c->cmdsize)) {
        if (c->cmd == LC_DYLD_EXPORTS_TRIE) { at = ((struct linkedit_data_command *)c)->dataoff; size = ((struct linkedit_data_command *)c)->datasize; }
        if (c->cmd == LC_DYLD_INFO_ONLY) { at = ((struct dyld_info_command *)c)->export_off; size = ((struct dyld_info_command *)c)->export_size; }
    }
    char name[4096] = "";
    if (size) walk(d + at, d + at, name, 0);
}

// folder: Valve's unpacked packages. links: gets a link per library under the name others know it by, where dyld looks (see dev.sh).
bool valve_open(NSString *folder, NSString *links) {
    NSFileManager *fm = NSFileManager.defaultManager;
    root = folder; promised = [NSMutableSet new];
    [fm removeItemAtPath:links error:nil];
    [fm createDirectoryAtPath:links withIntermediateDirectories:YES attributes:nil error:nil];
    clones = [links.stringByDeletingLastPathComponent stringByAppendingPathComponent:@"clones"];
    [fm removeItemAtPath:clones error:nil];
    for (NSString *n in @[@"MacOS", @"Game"]) [fm createDirectoryAtPath:[clones stringByAppendingPathComponent:n] withIntermediateDirectories:YES attributes:nil error:nil];
    for (int i = 0; i < FILES; i++) {
        for (int k = 0; cloned(i) && k < FILES; k++)
            if (files[k].kind == STEAM && !strcmp(leaf(files[k].path), leaf(files[i].path))) clonefile(full(k).fileSystemRepresentation, full(i).fileSystemRepresentation, 0);
        uint8_t *data = shell_view(full(i).fileSystemRepresentation, &files[i].size, NULL);
        files[i].part = data ? arm64_part(data, &files[i].size) : NULL;
        if (!files[i].part) { probe_log("original: no %s", files[i].path); return false; }
        note_exports(files[i].part);
        [fm createSymbolicLinkAtPath:[links stringByAppendingPathComponent:@(loaded_as(i))] withDestinationPath:full(i) error:nil];
    }
    probe_log("original: %d files, %lu names between them", FILES, promised.count);
    return true;
}
// The path of one of Valve's files, made ready for dyld; NULL if it is not one of those above.
const char *valve_ready(const char *name) {
    int i = 0;
    while (i < FILES && strcmp(leaf(files[i].path), leaf(name)) && strcmp(loaded_as(i), leaf(name))) i++;
    if (i == FILES) return NULL;
    if (bundled) return full(i).fileSystemRepresentation;
    for (int k = 0; k < FILES; k++) {  // what it uses must be ready too
        if (group(k) != group(i) || files[k].adjusted) continue;
        names = [NSMutableDictionary new];
        for_game = files[k].kind == GAME_CLONE;
        if (for_game) names[@"libaudio.dylib"] = @"libaudio.dylib";  // shared with Steam
        for (int j = 0; j < FILES; j++) if (group(j) == group(k)) names[@(leaf(files[j].path))] = @(loaded_as(j));
        files[k].adjusted = true;
        if (!adjust(files[k].part, files[k].size, leaf(files[k].path), @(loaded_as(k)))) return NULL;
    }
    return full(i).fileSystemRepresentation;
}
void *valve_load(const char *name) {
    CFTimeInterval began = CFAbsoluteTimeGetCurrent();
    const char *path = valve_ready(name);
    void *h = path ? dlopen(path, RTLD_NOW | RTLD_GLOBAL) : NULL;
    probe_log("original: %s %s in %.0f ms%s%s", name, h ? "loaded" : "FAILED", (CFAbsoluteTimeGetCurrent() - began) * 1000, h ? "" : ": ", h ? "" : dlerror());
    return h;
}
// Steam opens some of its libraries only when it needs them, such as after signing in. By then nothing new can be approved, so they are loaded now.
void valve_load_rest(void) {
    for (int i = 0; i < FILES; i++) if (files[i].kind == STEAM && !dlopen(full(i).fileSystemRepresentation, RTLD_NOLOAD)) valve_load(leaf(files[i].path));
}
// Loads one of Valve's programs and finds where it starts. A program exports nothing useful to look up, so that is found through its header.
int (*valve_program(const char *name))(int, char **) {
    extern uint32_t _dyld_image_count(void); extern const char *_dyld_get_image_name(uint32_t); extern const struct mach_header *_dyld_get_image_header(uint32_t);
    if (!valve_load(name)) return NULL;
    for (uint32_t i = 0; i < _dyld_image_count(); i++) {
        if (bundled ? strcmp(_dyld_get_image_name(i), valve_ready(name)) : strcmp(leaf(_dyld_get_image_name(i)), name)) continue;
        const struct mach_header_64 *h = (void *)_dyld_get_image_header(i);
        const struct load_command *c = (const void *)(h + 1);
        for (uint32_t n = 0; n < h->ncmds; n++, c = (const void *)((const char *)c + c->cmdsize))
            if (c->cmd == LC_MAIN) return (void *)((char *)h + ((const struct entry_point_command *)c)->entryoff);
    }
    return NULL;
}

bool valve_stage(NSString *folder, NSString *out) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *work = [NSTemporaryDirectory() stringByAppendingPathComponent:@"steam-stage"];
    if (![fm createDirectoryAtPath:work withIntermediateDirectories:YES attributes:nil error:nil]) return false;
    if (!valve_open(folder, [work stringByAppendingPathComponent:@"links"])) return false;
    [fm removeItemAtPath:out error:nil];
    if (![fm createDirectoryAtPath:out withIntermediateDirectories:YES attributes:nil error:nil]) return false;
    for (int i = 0; i < FILES; i++) @autoreleasepool {
        if (!valve_ready(loaded_as(i))) return false;
        NSData *data = [NSData dataWithBytesNoCopy:files[i].part length:files[i].size freeWhenDone:NO];
        if (![data writeToFile:[out stringByAppendingPathComponent:signed_name(i)] atomically:YES]) return false;
    }
    [fm removeItemAtPath:work error:nil];
    return [folder.lastPathComponent writeToFile:[out stringByAppendingPathComponent:@"steam-build.txt"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
}
