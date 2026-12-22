// The only part of the app that is signed. It lets dyld load unsigned files from memory, which works once JIT is unlocked, and starts the rest
// of the app from Documents/dev/app.dylib, so a change there needs no signing: copy it over USB and start the app again (dev.sh).
#import <UIKit/UIKit.h>
#include <dlfcn.h>
#include <fcntl.h>
#include <libkern/OSCacheControl.h>
#include <mach-o/dyld_images.h>
#include <mach-o/loader.h>
#include <mach/mach.h>
#include <stdarg.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>

#define EX __attribute__((visibility("default")))
extern int csops(pid_t, unsigned, void *, size_t);

static FILE *notes;
static void note(const char *fmt, ...) {
    va_list a; va_start(a, fmt); vfprintf(notes, fmt, a); va_end(a);
    fputc('\n', notes); fflush(notes);
}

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
    void *p = mmap(at, n, PROT_READ | PROT_WRITE, (flags & MAP_FIXED) | MAP_PRIVATE | MAP_ANON, -1, 0);
    if (p == MAP_FAILED) return p;
    if ((size_t)from < v->size) memcpy(p, v->data + from, MIN(n, v->size - from));
    if (prot & PROT_EXEC) sys_icache_invalidate(p, n);
    if (mprotect(p, n, prot)) { note("no permission for %zu bytes at %p", n, p); munmap(p, n); return MAP_FAILED; }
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
    vm_address_t base = (vm_address_t)at & ~(vm_page_size - 1);
    vm_size_t size = (((vm_address_t)at + 16 + vm_page_size - 1) & ~(vm_page_size - 1)) - base;
    kern_return_t a = vm_protect(mach_task_self(), base, size, false, VM_PROT_READ | VM_PROT_WRITE | VM_PROT_COPY);
    if (a) { note("dyld cannot be changed (%d)", a); return false; }
    at[0] = 0x58000050; at[1] = 0xD61F0200;  // ldr x16, the address after the next instruction; br x16
    memcpy(at + 2, &to, 8);
    a = vm_protect(mach_task_self(), base, size, false, VM_PROT_READ | VM_PROT_EXECUTE);
    if (a) note("dyld cannot run again (%d)", a);
    sys_icache_invalidate(at, 16);
    return !a;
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
        if (!(flags & 0x10000000)) problem = @"JIT isn't unlocked";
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
