// The only part of the app that is signed. It lets dyld load unsigned files from memory, which works while a debugger that knows the requests
// below is attached (jit_host.py), and starts the rest of the app from Documents/dev/app.dylib, so a change there needs no signing: copy it over
// USB and start the app again (dev.sh).
#import <UIKit/UIKit.h>
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <libkern/OSCacheControl.h>
#include <mach-o/dyld_images.h>
#include <mach-o/loader.h>
#include <mach/mach.h>
#include <stdarg.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <sys/sysctl.h>
#include <unistd.h>

#define EX __attribute__((visibility("default")))
extern int csops(pid_t, unsigned, void *, size_t);

static FILE *notes;
static void note(const char *fmt, ...) {
    va_list a; va_start(a, fmt); vfprintf(notes, fmt, a); va_end(a);
    fputc('\n', notes); fflush(notes);
}

// Code that is not signed. From iOS 26 on it runs only from pages that a debugger has written to, so the debugger is asked for each range.

__attribute__((naked, noinline)) static void *ask(void *at, size_t n, const void *from, uint64_t what) {
    __asm__("mov x16, x3");
    __asm__("brk #0xf00d");
    __asm__("ret");
}
enum { LEAVE, APPROVE, CHANGE };
static bool has_debugger(void) {
    struct kinfo_proc p = {0};
    size_t n = sizeof p;
    return !sysctl((int[]){CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()}, 4, &p, &n, NULL, 0) && p.kp_proc.p_flag & P_TRACED;
}
// Maps n bytes to run code from. writable is a second view of the same memory, the only one that can be written to; vm_deallocate it when done.
EX void *shell_code(void *at, size_t n, bool fixed, void **writable) {
    n = (n + vm_page_size - 1) & ~(vm_page_size - 1);
    void *p = mmap(at, n, PROT_READ | PROT_EXEC, (fixed ? MAP_FIXED : 0) | MAP_PRIVATE | MAP_ANON, -1, 0);
    if (p == MAP_FAILED) { note("no memory for %zu bytes of code at %p", n, at); return NULL; }
    vm_address_t other = 0;
    vm_prot_t now, most;
    kern_return_t r = KERN_FAILURE;
    if (ask(p, n, NULL, APPROVE) &&
        !(r = vm_remap(mach_task_self(), &other, n, 0, VM_FLAGS_ANYWHERE, mach_task_self(), (vm_address_t)p, false, &now, &most, VM_INHERIT_NONE)) &&
        !(r = vm_protect(mach_task_self(), other, n, false, VM_PROT_READ | VM_PROT_WRITE))) { *writable = (void *)other; return p; }
    note("no permission for %zu bytes of code at %p (%d)", n, p, r);
    if (other) vm_deallocate(mach_task_self(), other, n);
    munmap(p, n);
    return NULL;
}
EX void shell_leave_debugger(void) { if (has_debugger()) ask(NULL, 0, NULL, LEAVE); }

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

// dyld's own copies of two system calls are pointed at the functions above. No other thread runs yet.
static bool redirect(uint32_t *at, void *to) {
    struct { uint32_t code[2]; void *to; } jump = {{0x58000050, 0xD61F0200}, to};  // ldr x16, the address after the next instruction; br x16
    bool done = ask(at, sizeof jump, &jump, CHANGE);
    if (!done) note("dyld cannot be changed");
    sys_icache_invalidate(at, sizeof jump);
    return done;
}
static bool reach_dyld(void) {
    struct task_dyld_info info;
    mach_msg_type_number_t n = TASK_DYLD_INFO_COUNT;
    if (task_info(mach_task_self(), TASK_DYLD_INFO, (task_info_t)&info, &n)) return false;
    const struct mach_header_64 *h = (void *)((struct dyld_all_image_infos *)info.all_image_info_addr)->dyldImageLoadAddress;
    const struct load_command *c = (void *)(h + 1);
    uint32_t *text = NULL, *map = NULL, *control = NULL;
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
    if (!map || !control) { note("dyld looks different on this iOS version"); return false; }
    return redirect(map, my_mmap) && redirect(control, my_fcntl);
}

@interface Plain : UIResponder <UIApplicationDelegate>
@property(nonatomic) UIWindow *window;
@end
static NSString *problem;
@implementation Plain
- (BOOL)application:(UIApplication *)a didFinishLaunchingWithOptions:(NSDictionary *)o {
    self.window = [[UIWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];
    UIViewController *c = [UIViewController new];
    UILabel *l = [[UILabel alloc] initWithFrame:c.view.bounds];
    l.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    l.textAlignment = NSTextAlignmentCenter; l.numberOfLines = 0; l.textColor = UIColor.whiteColor; l.text = problem;
    [c.view addSubview:l];
    self.window.rootViewController = c; [self.window makeKeyAndVisible];
    return YES;
}
@end
int main(int argc, char **argv) {
    @autoreleasepool {
        NSString *documents = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES)[0];
        NSString *app = [documents stringByAppendingPathComponent:@"dev/app.dylib"];
        notes = fopen([documents stringByAppendingPathComponent:@"shell.log"].fileSystemRepresentation, "w");
        uint32_t flags = 0;
        csops(getpid(), 0, &flags, sizeof flags);
        note("code flags %x", flags);
        if (!has_debugger()) problem = @"JIT isn't unlocked";
        else if (access(app.fileSystemRepresentation, R_OK)) problem = @"The app's code hasn't been copied yet";
        else if (!reach_dyld()) problem = @"This iOS version needs an update of the app";
        else {
            shell_view(app.fileSystemRepresentation, NULL, NULL);
            void *h = dlopen(app.fileSystemRepresentation, RTLD_NOW | RTLD_GLOBAL);
            int (*start)(int, char **) = h ? dlsym(h, "app_main") : NULL;
            note("app %p, start %p %s", h, start, start ? "" : dlerror());
            if (start) return start(argc, argv);
            problem = @"The app's code didn't load";
        }
        note("%s", problem.UTF8String);
        return UIApplicationMain(argc, argv, nil, @"Plain");
    }
}
