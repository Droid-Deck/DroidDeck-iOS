// The signed part of the app, with Setup.m and ValveUpdate.m. It lets dyld load unsigned files from memory, which works while a debugger that knows
// the requests below is attached (StikDebug with unlock.js, or jit_host.py on a PC), and starts the rest of the app: app.dylib, from the app itself
// or, for development, from Documents/dev, so a change there needs no signing (dev.sh).
#import <UIKit/UIKit.h>
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <libkern/OSCacheControl.h>
#include <mach-o/dyld_images.h>
#include <mach-o/loader.h>
#include <mach/mach.h>
#include <signal.h>
#include <stdarg.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <sys/sysctl.h>
#include <sys/ucontext.h>
#include <unistd.h>

#define EX __attribute__((visibility("default")))
extern int csops(pid_t, unsigned, void *, size_t);

static FILE *notes;
static char last_note[300];
#define note shell_note
void note(const char *fmt, ...) {
    va_list a; va_start(a, fmt); vsnprintf(last_note, sizeof last_note, fmt, a); va_end(a);
    fprintf(notes, "%s\n", last_note); fflush(notes);
}
const char *shell_last_note(void) { return last_note; }

// Most 64-bit Windows programs that cannot be moved have to lie here. It is kept for them from the first moment on, before the system puts something there
// (wine/Session.m).
static vm_address_t fixed_at = 0x140000000;
static vm_size_t fixed_size;
__attribute__((constructor(101))) static void keep_fixed_place(void) {
    for (vm_size_t n = 256 << 20; n && !fixed_size; n -= 16 << 20) if (!vm_allocate(mach_task_self(), &fixed_at, n, VM_FLAGS_FIXED)) fixed_size = n;
    if (fixed_size) vm_protect(mach_task_self(), fixed_at, fixed_size, false, VM_PROT_NONE);
}
EX size_t fixed_place(uint64_t *at) { *at = fixed_at; return fixed_size; }

// Code that is not signed. From iOS 26 on it runs only from pages that a debugger has written to, so the debugger is asked for each range.

__attribute__((naked, noinline)) static void *ask(void *at, size_t n, const void *from, uint64_t what) {
    __asm__("mov x16, x3");
    __asm__("brk #0xf00d");
    __asm__("ret");
}
enum { LEAVE, APPROVE, SCRIPT, CHANGE };
// A debugger that is gone, or goes while it is asked, answers nothing: the request reaches the app itself as a signal. That counts as a refusal.
EX bool shell_refused(void *context) {
    ucontext_t *u = context;
    if (*(uint32_t *)u->uc_mcontext->__ss.__pc != 0xD43E01A0) return false;  // brk #0xf00d
    u->uc_mcontext->__ss.__x[0] = 0;
    u->uc_mcontext->__ss.__pc += 4;
    return true;
}
static void unanswered(int sig, siginfo_t *info, void *context) {
    if (!shell_refused(context)) signal(sig, SIG_DFL);
}
static bool has_debugger(void) {
    struct kinfo_proc p = {0};
    size_t n = sizeof p;
    return !sysctl((int[]){CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()}, 4, &p, &n, NULL, 0) && p.kp_proc.p_flag & P_TRACED;
}
// Maps n bytes to run code from. writable is a second view of the same memory, the only one that can be written to; vm_deallocate it when done.
EX void *shell_code_up_to(void *at, size_t n, size_t *most, bool fixed, void **writable) {
    if (!has_debugger()) { note("%zu bytes of code after the debugger left", n); return NULL; }
    size_t step = n = (n + vm_page_size - 1) & ~(vm_page_size - 1);
    if (most) n = *most;
    void *p = mmap(at, n, PROT_READ | PROT_EXEC, (fixed ? MAP_FIXED : 0) | MAP_PRIVATE | MAP_ANON, -1, 0);
    if (p == MAP_FAILED) { note("no memory for %zu bytes of code at %p", n, at); return NULL; }
    vm_address_t other = 0;
    vm_prot_t now, highest;
    kern_return_t r = KERN_FAILURE;
    CFTimeInterval began = CFAbsoluteTimeGetCurrent();
    void *good = ask(p, step, NULL, APPROVE);
    if (most && good) {  // More of it if the debugger is a quick one; StikDebug takes its time for each page.
        size_t done = step;
        while (done < n && (CFAbsoluteTimeGetCurrent() - began) * step < 2.5 * done && ask((char *)p + done, step, NULL, APPROVE)) done += step;
        if (done < n) munmap((char *)p + done, n - done);
        *most = n = done;
    }
    if (good &&
        !(r = vm_remap(mach_task_self(), &other, n, 0, VM_FLAGS_ANYWHERE, mach_task_self(), (vm_address_t)p, false, &now, &highest, VM_INHERIT_NONE)) &&
        !(r = vm_protect(mach_task_self(), other, n, false, VM_PROT_READ | VM_PROT_WRITE))) { *writable = (void *)other; return p; }
    note("no permission for %zu bytes of code at %p (%d)", n, p, r);
    if (other) vm_deallocate(mach_task_self(), other, n);
    munmap(p, n);
    return NULL;
}
EX void *shell_code(void *at, size_t n, bool fixed, void **writable) { return shell_code_up_to(at, n, NULL, fixed, writable); }
EX void shell_leave_debugger(void) { if (has_debugger()) ask(NULL, 0, NULL, LEAVE); }

static NSString *const NOT_FOUND = @"DroidDeck can't load Steam on this iOS version yet.", *const NOT_CHANGED = @"The app was not unlocked. StikDebug is the only app known to do that so far. "
    "Press Try again. If StikDebug has a script chosen for DroidDeck, remove it: the app brings its own.";

// Files that dyld gets from memory

typedef struct { dev_t dev; ino_t ino; uint8_t *data; size_t size; } View;
static View views[128];
static int view_count;

static View *view_of(int fd) {
    struct stat s;
    if (fd < 0 || fstat(fd, &s)) return NULL;
    for (int i = 0; i < view_count; i++) if (views[i].ino == s.st_ino && views[i].dev == s.st_dev) return &views[i];
    return NULL;
}
// A private, changeable view of a file. From now on dyld sees the file as this view shows it. The file itself never changes.
EX void *shell_view(const char *path, size_t *size, bool *known) {
    int fd = open(path, O_RDONLY);
    struct stat s;
    if (fd < 0) return NULL;
    View *v = view_of(fd);
    if (known) *known = v;
    if (!v && !fstat(fd, &s) && view_count < 128) {
        void *data = mmap(NULL, s.st_size, PROT_READ | PROT_WRITE, MAP_PRIVATE, fd, 0);
        if (data != MAP_FAILED) { views[view_count] = (View){s.st_dev, s.st_ino, data, s.st_size}; v = &views[view_count++]; }
    }
    close(fd);
    if (v && size) *size = v->size;
    return v ? v->data : NULL;
}
static void *my_mmap(void *at, size_t n, int prot, int flags, int fd, off_t from) {
    View *v = flags & MAP_ANON ? NULL : view_of(fd);
    if (!v) return mmap(at, n, prot, flags, fd, from);
    if (!(prot & PROT_EXEC)) {  // shares the view's pages until something writes to them
        vm_address_t to = (vm_address_t)at;
        vm_prot_t now, most;
        if (!vm_remap(mach_task_self(), &to, n, 0, flags & MAP_FIXED ? VM_FLAGS_FIXED | VM_FLAGS_OVERWRITE : VM_FLAGS_ANYWHERE, mach_task_self(),
                      (vm_address_t)v->data + from, true, &now, &most, VM_INHERIT_COPY) &&
            !mprotect((void *)to, n, prot)) return (void *)to;
    }
    void *p, *to;
    if (prot & PROT_EXEC) { if (!(p = shell_code(at, n, flags & MAP_FIXED, &to))) { errno = EPERM; return MAP_FAILED; } }
    else if ((to = p = mmap(at, n, PROT_READ | PROT_WRITE, (flags & MAP_FIXED) | MAP_PRIVATE | MAP_ANON, -1, 0)) == MAP_FAILED) return p;
    if ((size_t)from < v->size) memcpy(to, v->data + from, MIN(n, v->size - from));
    if (to == p) {
        if (mprotect(p, n, prot)) { note("no permission for %zu bytes at %p", n, p); munmap(p, n); return MAP_FAILED; }
        return p;
    }
    vm_deallocate(mach_task_self(), (vm_address_t)to, (n + vm_page_size - 1) & ~(vm_page_size - 1));
    sys_icache_invalidate(p, n);
    return p;
}
static int my_fcntl(int fd, int what, void *with) {
    if ((what == F_ADDFILESIGS_RETURN || what == F_CHECK_LV) && view_of(fd)) {
        if (what == F_ADDFILESIGS_RETURN) ((fsignatures_t *)with)->fs_file_start = UINT32_MAX;
        return 0;
    }
    return fcntl(fd, what, with);
}

// dyld's own copies of two system calls are pointed at the functions above. Nothing else is being loaded meanwhile.
static bool redirect(uint32_t *at, void *to) {
    struct { uint32_t code[2]; void *to; } jump = {{0x58000050, 0xD61F0200}, to};  // ldr x16, the address after the next instruction; br x16
    if (!memcmp(at, &jump, sizeof jump)) return true;
    void *answer = ask(at, sizeof jump, &jump, CHANGE);
    if (memcmp(at, &jump, sizeof jump)) {
        // A script that is not ours does not know CHANGE, but each one can approve pages. That writes to the first byte of a page and makes it this
        // app's own; the byte and the change are then written through a second view.
        uintptr_t page = (uintptr_t)at & ~(vm_page_size - 1), size = ((uintptr_t)(at + 4) + vm_page_size - 1 & ~(vm_page_size - 1)) - page;
        void *before = malloc(size);
        vm_address_t view = 0;
        vm_prot_t now, most;
        memcpy(before, (void *)page, size);
        void *approved = ask((void *)page, size, NULL, APPROVE);
        kern_return_t r = vm_remap(mach_task_self(), &view, size, 0, VM_FLAGS_ANYWHERE, mach_task_self(), page, false, &now, &most, VM_INHERIT_NONE);
        if (!r) r = vm_protect(mach_task_self(), view, size, false, VM_PROT_READ | VM_PROT_WRITE);
        if (!r) {
            memcpy((char *)before + ((uintptr_t)at - page), &jump, sizeof jump);
            memcpy((void *)view, before, size);
            sys_icache_invalidate((void *)page, size);
        }
        note("dyld changed through a view: answers %p %p, result %d", answer, approved, r);
        if (view) vm_deallocate(mach_task_self(), view, size);
        free(before);
    }
    sys_icache_invalidate(at, sizeof jump);
    return !memcmp(at, &jump, sizeof jump);
}
// Returns what is wrong, or nil.
static NSString *reach_dyld(void) {
    static uint32_t *map, *control;  // they look different once they are changed
    if (map && control) return redirect(map, my_mmap) && redirect(control, my_fcntl) ? nil : NOT_CHANGED;
    struct task_dyld_info info;
    mach_msg_type_number_t n = TASK_DYLD_INFO_COUNT;
    kern_return_t r = task_info(mach_task_self(), TASK_DYLD_INFO, (task_info_t)&info, &n);
    if (r) { note("no information about dyld (%d)", r); return NOT_FOUND; }
    const struct mach_header_64 *h = (void *)((struct dyld_all_image_infos *)info.all_image_info_addr)->dyldImageLoadAddress;
    const struct load_command *c = (void *)(h + 1);
    uint32_t *text = NULL;
    size_t words = 0;
    for (uint32_t i = 0; i < h->ncmds; i++, c = (void *)((char *)c + c->cmdsize)) {
        const struct segment_command_64 *s = (void *)c;
        if (c->cmd == LC_SEGMENT_64 && !strcmp(s->segname, "__TEXT")) { text = (uint32_t *)h; words = s->vmsize / 4; }
    }
    for (size_t i = 0; i + 4 < words; i++) {
        if (text[i + 1] != 0xD4001001) continue;  // svc #0x80
        if (text[i] == (0xD2800010 | 197 << 5) && !map) map = text + i;
        if (text[i] == (0xD2800010 | 92 << 5) && !control) control = text + i;
    }
    if (!map || !control) { note("dyld looks different: %zu words, mmap %p, fcntl %p", words, map, control); return NOT_FOUND; }
    return redirect(map, my_mmap) && redirect(control, my_fcntl) ? nil : NOT_CHANGED;
}

// The folder everything is loaded from: this app's own files and links to Valve's.
static NSString *run_folder;
EX NSString *own_folder(void) { return run_folder; }
static bool gather(void) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *dev = [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES)[0] stringByAppendingPathComponent:@"dev"];
    run_folder = [NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES)[0] stringByAppendingPathComponent:@"run"];
    [fm removeItemAtPath:run_folder error:nil];
    [fm createDirectoryAtPath:run_folder withIntermediateDirectories:YES attributes:nil error:nil];
    for (NSString *f in @[@"app.dylib", @"libMacShim.dylib", @"angle.metal"]) {
        NSString *from = [dev stringByAppendingPathComponent:f];
        if (![fm fileExistsAtPath:from]) from = [NSBundle.mainBundle.bundlePath stringByAppendingPathComponent:f];
        if (![fm copyItemAtPath:from toPath:[run_folder stringByAppendingPathComponent:f] error:nil]) { note("no %s", f.UTF8String); return false; }
    }
    return true;
}
// iPhone15,4, iOS 27.3.1 (24C101)
NSString *shell_device(void) {
    char model[64] = "", build[64] = "";
    size_t m = sizeof model, b = sizeof build;
    sysctlbyname("hw.machine", model, &m, NULL, 0);
    sysctlbyname("kern.osversion", build, &b, NULL, 0);
    return [NSString stringWithFormat:@"%s, iOS %@ (%s)", model, UIDevice.currentDevice.systemVersion, build];
}
void shell_notes(void) {
    // The log of the start before stays, for a player who comes back after one that went wrong. app.dylib adds to this file as well.
    NSString *log = [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES)[0] stringByAppendingPathComponent:@"shell.log"];
    rename(log.fileSystemRepresentation, [log.stringByDeletingLastPathComponent stringByAppendingPathComponent:@"shell-before.log"].fileSystemRepresentation);
    notes = fopen(log.fileSystemRepresentation, "a");
    uint32_t flags = 0;
    csops(getpid(), 0, &flags, sizeof flags);
    NSDictionary *app = NSBundle.mainBundle.infoDictionary;
    note("DroidDeck %s on %s, code flags %x", [app[@"CFBundleShortVersionString"] UTF8String], shell_device().UTF8String, flags);
}
EX bool shell_unlocked(void) { return has_debugger(); }
static bool signed_mode;
EX bool shell_signed(void) { return signed_mode; }
NSString *shell_signed_start(UIWindow *window, NSString *valve, bool prepare) {
    if (has_debugger()) return @"Close the debugger and start DroidDeck again.";
    signed_mode = true;
    run_folder = NSBundle.mainBundle.bundlePath;
    NSString *path = [run_folder stringByAppendingPathComponent:@"app.dylib"];
    void *app = dlopen(path.fileSystemRepresentation, RTLD_NOW | RTLD_GLOBAL);
    if (!app) return @(dlerror());
    note("signed mode, debugger absent, %s", prepare ? "preparing libraries" : "launching Steam");
    if (!prepare && [NSProcessInfo.processInfo.arguments containsObject:@"--fex-pe32"]) {
        NSString *winePath = [NSBundle.mainBundle.privateFrameworksPath stringByAppendingPathComponent:@"libwindows.dylib"];
        void *wine = dlopen(winePath.fileSystemRepresentation, RTLD_NOW | RTLD_LOCAL);
        void (*reserve)(void (*)(const char *, ...)) = wine ? dlsym(wine, "signed_windows_reserve") : NULL;
        if (!reserve) return @"This build cannot reserve memory for 32-bit Windows games.";
        reserve(note);
    }
    if (prepare) {
        void (*stage)(UIWindow *, NSString *) = dlsym(app, "app_stage");
        if (!stage) return @"This build cannot prepare Steam.";
        stage(window, valve);
    } else {
        void (*start)(UIWindow *, NSString *) = dlsym(app, "app_start");
        if (!start) return @"Steam could not start.";
        start(window, valve);
    }
    return nil;
}
// With the debugger attached: starts Steam in the window. Returns what is wrong, or nil.
NSString *shell_start(UIWindow *window, NSString *valve) {
    // StikDebug's own script for all apps does not know CHANGE, but takes additions to itself. It also needs one for approving: it writes 9 hex digits of
    // an address (unlock.js).
    static const char addition[4096] = "commands[3]=r=>{const f=littleEndianHexStringToNumber(/;02:([0-9a-f]{16});/.exec(r)[1]),n=x1.toString(16);"
        "send_command('M'+x0.toString(16)+','+n+':'+send_command('m'+f.toString(16)+','+n))};"
        "const q=commands[1];commands[1]=r=>{if(x0<1n<<36n)return q(r);for(let p=x0,e=x0+x1;p<e;p+=32768n)"
        "send_command(p+16384n<e?'M'+(p+16383n).toString(16)+',2:6969':'M'+p.toString(16)+',1:69');"
        "send_command('P0='+numberToLittleEndianHexString(x0)+';thread:'+tid+';')}";
    sigaction(SIGTRAP, &(struct sigaction){.sa_sigaction = unanswered, .sa_flags = SA_SIGINFO}, NULL);
    ask((void *)addition, strlen(addition), NULL, SCRIPT);
    if (!gather()) return @"A part of the app is missing. Install it again.";
    NSString *problem = reach_dyld();
    if (problem) return problem;
    NSString *app = [run_folder stringByAppendingPathComponent:@"app.dylib"];
    shell_view(app.fileSystemRepresentation, NULL, NULL);
    void *h = dlopen(app.fileSystemRepresentation, RTLD_NOW | RTLD_GLOBAL);
    void (*start)(UIWindow *, NSString *) = h ? dlsym(h, "app_start") : NULL;
    note("app %p, start %p %s", h, start, start ? "" : dlerror());
    if (!start) return @"The app's code didn't load.";
    start(window, valve);
    return nil;
}
