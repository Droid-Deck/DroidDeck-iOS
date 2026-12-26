// What a system does when a process ends, for a Windows program that has none of its own here: its threads, memory, files, thread keys, graphics and sound end with it,
// and Wine's variables get the values back that they had when the library was loaded, so that the next program finds everything as in a new process.
// The functions below replace the system's for this library only. What its other parts ask for (Metal's, the codecs') is theirs to keep: they go on with their state.
#import <AudioToolbox/AudioToolbox.h>
#import <Foundation/Foundation.h>
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <mach/mach.h>
#include <malloc/malloc.h>
#include <objc/runtime.h>
#include <os/lock.h>
#include <dirent.h>
#include <pthread.h>
#include <stdarg.h>
#include <sys/event.h>
#include <sys/mman.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <unistd.h>

extern void (*note)(const char *fmt, ...);  // Windows.m
static void *system_function(const char *name) {
    static void *library;
    if (!library) library = dlopen("/usr/lib/libSystem.B.dylib", RTLD_LAZY);
    return dlsym(library, name);
}
#define REAL(name) ({ static __typeof__(&name) f; if (!f) f = (__typeof__(&name))system_function(#name); f; })
static bool unclean;  // something is left that the next program could not live with
static bool started;

// Where Wine's code is (windows.state)
extern const struct mach_header_64 __dso_handle;
static struct { uint64_t from, to; } code[16];
static int codes;
static bool wine(void *caller) {
    uint64_t at = (uint64_t)caller & 0xFFFFFFFFFF;
    for (int i = 0; i < codes; i++) if (at >= code[i].from && at < code[i].to) return true;
    return false;
}
#define WINE wine(__builtin_return_address(0))

static bool zeros(const char *p, size_t n) { return !n || (!*p && !memcmp(p, p + 1, n - 1)); }
// Memory: every place that the library asked for, as a sorted list without overlaps.
enum { PLACES = 32768 };
static struct { uint64_t from, to; } place[PLACES];
static int places;
static os_unfair_lock places_lock = OS_UNFAIR_LOCK_INIT;
static void mark(uint64_t from, uint64_t size, bool ours) {
    uint64_t to = (from + size + vm_page_mask) & ~(uint64_t)vm_page_mask;
    from &= ~(uint64_t)vm_page_mask;
    if (from >= to) return;
    os_unfair_lock_lock(&places_lock);
    int low = 0, high = places;
    while (low < high) { int m = (low + high) / 2; if (place[m].to < from) low = m + 1; else high = m; }  // the first that ends at or after from
    int first = low, last = low, n = 0;
    __typeof__(place[0]) now[2];
    if (ours) {
        for (; last < places && place[last].from <= to; last++) {
            if (place[last].from < from) from = place[last].from;
            if (place[last].to > to) to = place[last].to;
        }
        now[n].from = from; now[n++].to = to;
    } else {
        while (first < places && place[first].to <= from) first++;
        for (last = first; last < places && place[last].from < to; last++) {
            if (place[last].from < from) { now[n].from = place[last].from; now[n++].to = from; }
            if (place[last].to > to) { now[n].from = to; now[n++].to = place[last].to; }
        }
    }
    if (places - (last - first) + n > PLACES) unclean = true;
    else {
        memmove(&place[first + n], &place[last], (places - last) * sizeof place[0]);
        memcpy(&place[first], now, n * sizeof place[0]);
        places += n - (last - first);
    }
    os_unfair_lock_unlock(&places_lock);
}
void *mmap(void *at, size_t size, int protection, int flags, int fd, off_t offset) {
    void *got = REAL(mmap)(at, size, protection, flags, fd, offset);
    if (got != MAP_FAILED) mark((uint64_t)got, size, WINE);
    return got;
}
// Addresses of the browser's that it does not use (app/MacIpc.m). They are never free, only empty.
static uint64_t lent, lent_end, windows, windows_end;
// And the place of programs that cannot be moved (app/shell.m). To Wine it is free where Wine has nothing, to everybody else never.
static uint64_t fixed, fixed_end;
static bool session_is_lent(uint64_t at) { return (at >= lent && at < lent_end) || (at >= windows && at < windows_end) || (at >= fixed && at < fixed_end); }
static int flags_there(uint64_t at, uint64_t size, int flags) {
    if (flags & VM_FLAGS_ANYWHERE || at < fixed || at + size > fixed_end) return flags;
    bool taken = false;
    os_unfair_lock_lock(&places_lock);
    for (int i = 0; i < places && !taken; i++) taken = place[i].from < at + size && place[i].to > at;
    os_unfair_lock_unlock(&places_lock);
    return taken ? flags : flags | VM_FLAGS_OVERWRITE;
}
static bool touches_lent(uint64_t at, uint64_t size) {
    uint64_t to = at + size;
    return (at < lent_end && to > lent) || (at < windows_end && to > windows) || (at < fixed_end && to > fixed);
}
// What is lent is only emptied: unmapped, the system would put something of its own there. A range can reach into such a place from outside, as neighbours are one (mark).
static int give_back(uint64_t at, uint64_t size) {
    const uint64_t kept[3][2] = {{lent, lent_end}, {windows, windows_end}, {fixed, fixed_end}};
    uint64_t to = at + size;
    for (int i = 0; i < 3; i++) {
        uint64_t from = MAX(at, kept[i][0]), end = MIN(to, kept[i][1]);
        if (from >= end) continue;
        int bad = REAL(mmap)((void *)from, end - from, PROT_NONE, MAP_PRIVATE | MAP_ANON | MAP_NORESERVE | MAP_FIXED, -1, 0) == MAP_FAILED ? -1 : 0;
        if (at < from) bad |= give_back(at, from - at);
        if (end < to) bad |= give_back(end, to - end);
        return bad;
    }
    return REAL(munmap)((void *)at, size);
}
void *session_lent(size_t *size) {
    void *(*lend)(size_t *) = dlsym(RTLD_DEFAULT, "lend_to_game");
    if (!lent && lend && (lent = (uint64_t)lend(size))) lent_end = lent + *size;
    if (lent) note("windows: %llu MB more at 0x%llx", (lent_end - lent) >> 20, lent);
    return (void *)lent;
}
void *session_lent_window(void) {
    void *(*lend)(void) = dlsym(RTLD_DEFAULT, "lend_window");
    uint64_t at = lend ? (uint64_t)lend() : 0;
    if (!at) return NULL;
    note("windows: room for one more 32-bit program at 0x%llx", at);
    if (!windows_end) windows_end = at + (4ull << 30);
    windows = at;  // each is right below the one before
    return (void *)at;
}
static void return_lent(void) {
    void (*back)(void) = dlsym(RTLD_DEFAULT, "game_gave_back");
    if ((lent || windows) && back) back();
    lent = lent_end = windows = windows_end = 0;
}
int munmap(void *at, size_t size) {
    mark((uint64_t)at, size, false);  // first: once it is free, another thread may get it
    return give_back((uint64_t)at, size);
}
#define AND_MARK(call, at, size) kern_return_t bad = call; if (!bad) mark(*(at), size, WINE); return bad
kern_return_t vm_allocate(vm_map_t task, vm_address_t *at, vm_size_t size, int flags) { AND_MARK(REAL(vm_allocate)(task, at, size, flags), at, size); }
kern_return_t mach_vm_allocate(vm_map_t task, mach_vm_address_t *at, mach_vm_size_t size, int flags);
kern_return_t mach_vm_allocate(vm_map_t task, mach_vm_address_t *at, mach_vm_size_t size, int flags) { AND_MARK(REAL(mach_vm_allocate)(task, at, size, flags), at, size); }
kern_return_t vm_map(vm_map_t task, vm_address_t *at, vm_size_t size, vm_address_t mask, int flags, mem_entry_name_port_t object, vm_offset_t offset, boolean_t copy, vm_prot_t now, vm_prot_t most, vm_inherit_t inherit) {
    AND_MARK(REAL(vm_map)(task, at, size, mask, flags, object, offset, copy, now, most, inherit), at, size);
}
kern_return_t mach_vm_map(vm_map_t task, mach_vm_address_t *at, mach_vm_size_t size, mach_vm_offset_t mask, int flags, mem_entry_name_port_t object, memory_object_offset_t offset, boolean_t copy, vm_prot_t now, vm_prot_t most, vm_inherit_t inherit);
kern_return_t mach_vm_map(vm_map_t task, mach_vm_address_t *at, mach_vm_size_t size, mach_vm_offset_t mask, int flags, mem_entry_name_port_t object, memory_object_offset_t offset, boolean_t copy, vm_prot_t now, vm_prot_t most, vm_inherit_t inherit) {
    AND_MARK(REAL(mach_vm_map)(task, at, size, mask, flags_there(*at, size, flags), object, offset, copy, now, most, inherit), at, size);
}
kern_return_t vm_remap(vm_map_t task, vm_address_t *at, vm_size_t size, vm_address_t mask, int flags, vm_map_t from, vm_address_t source, boolean_t copy, vm_prot_t *now, vm_prot_t *most, vm_inherit_t inherit) {
    AND_MARK(REAL(vm_remap)(task, at, size, mask, flags, from, source, copy, now, most, inherit), at, size);
}
kern_return_t mach_vm_remap(vm_map_t task, mach_vm_address_t *at, mach_vm_size_t size, mach_vm_offset_t mask, int flags, vm_map_t from, mach_vm_address_t source, boolean_t copy, vm_prot_t *now, vm_prot_t *most, vm_inherit_t inherit);
kern_return_t mach_vm_remap(vm_map_t task, mach_vm_address_t *at, mach_vm_size_t size, mach_vm_offset_t mask, int flags, vm_map_t from, mach_vm_address_t source, boolean_t copy, vm_prot_t *now, vm_prot_t *most, vm_inherit_t inherit) {
    AND_MARK(REAL(mach_vm_remap)(task, at, size, mask, flags, from, source, copy, now, most, inherit), at, size);
}
kern_return_t vm_deallocate(vm_map_t task, vm_address_t at, vm_size_t size) { mark(at, size, false); return touches_lent(at, size) ? give_back(at, size) : REAL(vm_deallocate)(task, at, size); }
kern_return_t mach_vm_deallocate(vm_map_t task, mach_vm_address_t at, mach_vm_size_t size);
kern_return_t mach_vm_deallocate(vm_map_t task, mach_vm_address_t at, mach_vm_size_t size) { mark(at, size, false); return touches_lent(at, size) ? give_back(at, size) : REAL(mach_vm_deallocate)(task, at, size); }
// A place that was given back where it does not show here belongs to somebody else by now: the system's malloc says so in the kind of the memory.
static bool somebody_elses(int kind) { return (kind >= 2 && kind <= 12) || kind == VM_MEMORY_STACK; }
static void check_places(void) {
    int parts = 0, foreign = 0;
    for (int i = 0; i < places; i++) for (vm_address_t at = place[i].from; at < place[i].to;) {
        vm_size_t size = 0;
        natural_t depth = 0;
        struct vm_region_submap_info_64 about;
        mach_msg_type_number_t n = VM_REGION_SUBMAP_INFO_COUNT_64;
        if (vm_region_recurse_64(mach_task_self(), &at, &size, &depth, (vm_region_recurse_info_t)&about, &n) || at >= place[i].to) break;
        parts++;
        if (somebody_elses(about.user_tag) && foreign++ < 20) note("windows: %lu KB at %lx are not the program's (kind %d)", size >> 10, at, about.user_tag);
        at += size;
    }
    note("windows: %d places with %d parts, %d not the program's", places, parts, foreign);
}
static void let_go(uint64_t from, uint64_t to) {
    extern bool keep_addresses(uint64_t at, size_t size);  // Windows.m
    uint64_t first = MAX(from, 0x7100000000), last = MIN(to, 0x7400000000);
    if (first < last && keep_addresses(first, last - first)) {
        if (from < first) give_back(from, first - from);
        if (last < to) give_back(last, to - last);
    } else give_back(from, to - from);
}
static uint64_t free_places(void) {
    uint64_t all = 0;
    check_places();
    os_unfair_lock_lock(&places_lock);  // letting go changes the list
    int n = places;
    __typeof__(&place[0]) gone = REAL(malloc)(n * sizeof place[0]);
    memcpy(gone, place, n * sizeof place[0]);
    places = 0;
    os_unfair_lock_unlock(&places_lock);
    for (int i = 0; i < n; i++) { all += gone[i].to - gone[i].from; let_go(gone[i].from, gone[i].to); }
    REAL(free)(gone);
    return_lent();
    return all;
}

// The heap. Wine has one of its own for every program: once its variables are as they were, nothing knows what it had allocated.
// The system's free and realloc find out by themselves which heap something is in.
static malloc_zone_t *heap;
#define HEAP (heap && WINE ? heap : NULL)
void *malloc(size_t size) { malloc_zone_t *h = HEAP; return h ? malloc_zone_malloc(h, size) : REAL(malloc)(size); }
void *calloc(size_t n, size_t size) { malloc_zone_t *h = HEAP; return h ? malloc_zone_calloc(h, n, size) : REAL(calloc)(n, size); }
void *realloc(void *p, size_t size) { malloc_zone_t *h = p ? NULL : HEAP; return h ? malloc_zone_malloc(h, size) : REAL(realloc)(p, size); }
int posix_memalign(void **p, size_t step, size_t size) {
    malloc_zone_t *h = HEAP;
    if (!h) return REAL(posix_memalign)(p, step, size);
    void *got = malloc_zone_memalign(h, step, size);
    if (got) *p = got;
    return got ? 0 : ENOMEM;
}
char *strndup(const char *s, size_t most) {
    malloc_zone_t *h = HEAP;
    if (!h) return REAL(strndup)(s, most);
    size_t n = strnlen(s, most);
    char *new = malloc_zone_malloc(h, n + 1);
    if (new) { memcpy(new, s, n); new[n] = 0; }
    return new;
}
char *strdup(const char *s) {
    malloc_zone_t *h = HEAP;
    if (!h) return REAL(strdup)(s);
    size_t n = strlen(s) + 1;
    char *new = malloc_zone_malloc(h, n);
    return new ? memcpy(new, s, n) : NULL;
}
static size_t drop_heap(void) {
    malloc_statistics_t about = {0};
    malloc_zone_t *old = heap;
    malloc_zone_statistics(old, &about);
    heap = NULL;
    malloc_destroy_zone(old);
    return about.size_in_use;
}

// Files. Only what Wine opens; whoever closes one, its number may be somebody else's from then on. So Wine closes nothing else: it could be Steam's.
enum { FILES = 10240 };
static uint64_t file[FILES];  // the system's number for the file itself: some are closed where it does not show here, and then somebody else has theirs
extern int proc_pidfdinfo(int pid, int fd, int what, void *to, int size);
static uint64_t file_number(int fd) {
    struct stat s;
    char about[1024];
    if (fstat(fd, &s)) return 0;
    if (S_ISSOCK(s.st_mode)) return proc_pidfdinfo(getpid(), fd, 3, about, sizeof about) >= 168 ? *(uint64_t *)(about + 160) : 0;  // PROC_PIDFDSOCKETINFO: soi_so
    return s.st_ino ^ (uint64_t)s.st_dev << 40 ^ (uint64_t)s.st_mode << 24;
}
static int opened(int fd, bool ours) { if (fd >= 0 && fd < FILES) file[fd] = ours ? file_number(fd) ?: 1 : 0; return fd; }  // 1: a file that has no number
#define CLOSED(fd) opened(fd, false)
int open(const char *path, int flags, ...) { va_list l; va_start(l, flags); int mode = flags & O_CREAT ? va_arg(l, int) : 0; va_end(l); return opened(REAL(open)(path, flags, mode), WINE); }
int openat(int at, const char *path, int flags, ...) { va_list l; va_start(l, flags); int mode = flags & O_CREAT ? va_arg(l, int) : 0; va_end(l); return opened(REAL(openat)(at, path, flags, mode), WINE); }
int mkstemp(char *path) { return opened(REAL(mkstemp)(path), WINE); }
int socket(int domain, int type, int protocol) { return opened(REAL(socket)(domain, type, protocol), WINE); }
int accept(int fd, struct sockaddr *from, socklen_t *size) { return opened(REAL(accept)(fd, from, size), WINE); }
int dup(int fd) { return opened(REAL(dup)(fd), WINE); }
int dup2(int fd, int to) { int got = REAL(dup2)(fd, to); return got <= 2 ? got : opened(got, WINE); }  // 0 to 2 are put back, not closed
int pipe(int fd[2]) { int bad = REAL(pipe)(fd); if (!bad) { bool w = WINE; opened(fd[0], w); opened(fd[1], w); } return bad; }
int socketpair(int domain, int type, int protocol, int fd[2]) { int bad = REAL(socketpair)(domain, type, protocol, fd); if (!bad) { bool w = WINE; opened(fd[0], w); opened(fd[1], w); } return bad; }
ssize_t recvmsg(int fd, struct msghdr *message, int flags) {
    ssize_t n = REAL(recvmsg)(fd, message, flags);
    bool w = WINE;
    for (struct cmsghdr *c = n < 0 ? NULL : CMSG_FIRSTHDR(message); c; c = CMSG_NXTHDR(message, c)) {
        if (c->cmsg_level != SOL_SOCKET || c->cmsg_type != SCM_RIGHTS) continue;
        for (size_t i = 0; CMSG_LEN((i + 1) * sizeof(int)) <= c->cmsg_len; i++) opened(((int *)CMSG_DATA(c))[i], w);
    }
    return n;
}
int kqueue(void) { return opened(REAL(kqueue)(), WINE); }
int fcntl(int fd, int what, ...) {
    va_list l; va_start(l, what); void *with = va_arg(l, void *); va_end(l);
    int got = REAL(fcntl)(fd, what, with);
    return what == F_DUPFD || what == F_DUPFD_CLOEXEC ? opened(got, WINE) : got;
}
int close(int fd) {
    if (WINE && fd >= 0 && fd < FILES) {
        uint64_t was = file[fd], is = file_number(fd);
        if (!was || (was != 1 && was != is)) {
            static int said;
            if (is && said++ < 20) note("windows: %llx tried to close file %d, which %s", ((uint64_t)__builtin_return_address(0) & 0xFFFFFFFFFF) - (uint64_t)&__dso_handle, fd, was ? "is another by now" : "it did not open");
            file[fd] = 0;
            errno = EBADF;
            return -1;
        }
    }
    CLOSED(fd);
    return REAL(close)(fd);
}
enum { STREAMS = 64 };
static FILE *stream[STREAMS];  // Wine's; what it still has open is closed as a stream, not as a file
static void swap_stream(FILE *from, FILE *to) { for (int i = 0; i < STREAMS; i++) if (__sync_bool_compare_and_swap(&stream[i], from, to)) return; }
FILE *fopen(const char *path, const char *how) {
    FILE *f = REAL(fopen)(path, how);
    if (f) { CLOSED(fileno(f)); if (WINE) swap_stream(NULL, f); }
    return f;
}
int fclose(FILE *f) { swap_stream(f, NULL); CLOSED(fileno(f)); return REAL(fclose)(f); }
int closedir(DIR *d) { CLOSED(dirfd(d)); return REAL(closedir)(d); }
static int close_files(void) {
    int n = 0;
    for (int i = 0; i < STREAMS; i++) if (stream[i]) { fclose(stream[i]); n++; }
    for (int i = 0; i < FILES; i++) if (file[i] && (file[i] == 1 || file[i] == file_number(i))) { CLOSED(i); REAL(close)(i); n++; } else file[i] = 0;
    return n;
}

// Metal's objects, as far as DXMT owns them: how many references it has. A table with open addressing; a place once used keeps its object's address.
enum { OBJECTS = 1 << 17 };
static struct { void *object; int references; void (*end)(void *); } object[OBJECTS];  // end: for what is not an object of Metal's
static os_unfair_lock objects_lock = OS_UNFAIR_LOCK_INIT;
static int objects_used;
static void refer(void *o, int by, void (*end)(void *)) {
    if (!o) return;
    uint32_t i = ((uint64_t)o >> 4) * 0x9E3779B1u % OBJECTS;
    os_unfair_lock_lock(&objects_lock);
    while (object[i].object && object[i].object != o) i = (i + 1) % OBJECTS;
    if (!object[i].object && by > 0 && objects_used < OBJECTS * 3 / 4) { object[i].object = o; objects_used++; }
    if (object[i].object && object[i].references + by >= 0) { object[i].references += by; object[i].end = end; }
    os_unfair_lock_unlock(&objects_lock);
}
void *metal_owned(void *o) { refer(o, 1, NULL); return o; }
void metal_released(void *o) { refer(o, -1, NULL); }
void metal_made(void *o, void (*end)(void *)) { refer(o, 1, end); }
void metal_ended(void *o) { refer(o, -1, NULL); }
static int release_objects(void) {
    int n = 0, odd = 0;
    for (int i = 0; i < OBJECTS; i++) if (object[i].references && object[i].end) { object[i].end(object[i].object); object[i].references = 0; n++; }
    for (int i = 0; i < OBJECTS; i++) if (object[i].references) {
        long has = malloc_size(object[i].object) ? CFGetRetainCount(object[i].object) : 0;
        if (has < object[i].references && odd++ < 20) note("windows: object %p (%s) has %ld references, %d were counted", object[i].object, has ? object_getClassName((__bridge id)object[i].object) : "gone", has, object[i].references);
    }
    if (odd) note("windows: %d objects with too few references", odd);
    @autoreleasepool {
        for (int i = 0; i < OBJECTS; i++) for (; object[i].references; object[i].references--, n++) CFRelease(object[i].object);
    }
    memset(object, 0, sizeof object);
    objects_used = 0;
    return n;
}

// Threads. Wine's own end by themselves or by Killed.m; Madeira's helpers sleep with session_sleep and are asked to leave when the others have.
enum { THREADS = 512 };
static pthread_t threads[THREADS];
static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t wake = PTHREAD_COND_INITIALIZER;
static pthread_key_t living;
static int count, helpers;
static volatile bool over;
static void change(pthread_t from, pthread_t to) {
    pthread_mutex_lock(&lock);
    for (int i = 0; i < THREADS; i++) if (threads[i] == from) { threads[i] = to; break; }
    count += to ? 1 : -1;
    pthread_mutex_unlock(&lock);
}
static void leaving(void *round) {  // last of the thread's keys, so that Wine is done with it
    if ((long)round < PTHREAD_DESTRUCTOR_ITERATIONS) pthread_setspecific(living, (void *)((long)round + 1));
    else change(pthread_self(), NULL);
}
struct begin { void *(*function)(void *); void *argument; };
static void *begin(void *given) {
    struct begin b = *(struct begin *)given;
    free(given);
    change(NULL, pthread_self());
    pthread_setspecific(living, (void *)1);
    void *result = b.function(b.argument);
    pthread_self()->__cleanup_stack = NULL;
    return result;
}
// A fault that Wine takes out of a call of the system's, such as pthread_once, leaves that call's record of what to do when the thread ends, in a stack
// that has other things in it by then. Nothing here has such records of its own.
void pthread_exit(void *result) {
    pthread_self()->__cleanup_stack = NULL;
    REAL(pthread_exit)(result);
    __builtin_unreachable();
}
int pthread_create(pthread_t *thread, const pthread_attr_t *how, void *(*function)(void *), void *argument) {
    struct begin *b = malloc(sizeof *b);
    *b = (struct begin){function, argument};
    int bad = REAL(pthread_create)(thread, how, begin, b);
    if (bad) free(b);
    return bad;
}
void session_helper(void) { pthread_mutex_lock(&lock); helpers++; pthread_mutex_unlock(&lock); }
int session_over(void) { return over; }
int session_sleep(unsigned us) {
    struct timespec t = {us / 1000000, us % 1000000 * 1000};
    pthread_mutex_lock(&lock);
    if (!over) pthread_cond_timedwait_relative_np(&wake, &lock, &t);
    pthread_mutex_unlock(&lock);
    return over;
}
// Mesa's threads wait for work without an end of their own.
enum { WAITS = 64 };
static struct { pthread_cond_t *cond; pthread_mutex_t *mutex; } waits[WAITS];
int session_wait(pthread_cond_t *cond, pthread_mutex_t *mutex) {
    int i = 0, bad = 0;
    pthread_mutex_lock(&lock);
    while (i < WAITS && waits[i].cond) i++;
    if (i < WAITS && !over) { waits[i].cond = cond; waits[i].mutex = mutex; }
    bool leave = over;
    pthread_mutex_unlock(&lock);
    if (!leave) {
        bad = pthread_cond_wait(cond, mutex);
        pthread_mutex_lock(&lock);
        if (i < WAITS) waits[i].cond = NULL;
        leave = over;
        pthread_mutex_unlock(&lock);
    }
    if (leave) { pthread_mutex_unlock(mutex); pthread_exit(NULL); }
    return bad;
}
static void wake_waits(void) {
    for (int i = 0; i < WAITS; i++) {
        pthread_mutex_lock(&lock);
        __typeof__(waits[0]) w = waits[i];
        pthread_mutex_unlock(&lock);
        if (!w.cond) continue;
        int tries = 0;
        while (pthread_mutex_trylock(w.mutex) && tries++ < 100) usleep(1000);  // whoever has it is not waiting yet
        pthread_cond_broadcast(w.cond);
        if (tries <= 100) pthread_mutex_unlock(w.mutex);
    }
}
static bool threads_left(bool helpers_too, int patience) {  // some helpers start only now
    for (int i = 0; i < patience / 5 && count > (helpers_too ? 0 : helpers); i++) usleep(5000);
    return count > (helpers_too ? 0 : helpers);
}

// Thread keys: a process has only 512.
enum { KEYS = 64 };
static pthread_key_t key[KEYS];
static int keys;
int pthread_key_create(pthread_key_t *new, void (*end)(void *)) {
    int bad = REAL(pthread_key_create)(new, end), i;
    if (!bad && started && WINE && (i = __atomic_fetch_add(&keys, 1, __ATOMIC_RELAXED)) < KEYS) key[i] = *new;
    return bad;
}

// Sound goes on until its unit is closed, and asks the program's memory for more.
enum { UNITS = 32 };
static AudioComponentInstance unit[UNITS];
static void *audio_function(const char *name) { return dlsym(dlopen("/System/Library/Frameworks/AudioToolbox.framework/AudioToolbox", RTLD_LAZY), name); }
static void swap_unit(AudioComponentInstance from, AudioComponentInstance to) {
    pthread_mutex_lock(&lock);
    for (int i = 0; i < UNITS; i++) if (unit[i] == from) { unit[i] = to; break; }
    pthread_mutex_unlock(&lock);
}
OSStatus AudioComponentInstanceNew(AudioComponent component, AudioComponentInstance *new) {
    OSStatus bad = ((__typeof__(&AudioComponentInstanceNew))audio_function("AudioComponentInstanceNew"))(component, new);
    if (!bad) swap_unit(NULL, *new);
    return bad;
}
OSStatus AudioComponentInstanceDispose(AudioComponentInstance old) {
    swap_unit(old, NULL);
    return ((__typeof__(&AudioComponentInstanceDispose))audio_function("AudioComponentInstanceDispose"))(old);
}

// DXMT waits for the graphics chip in a run loop. It is kept: the chip may finish something later.
enum { LOOPS = 32 };
static struct { pthread_t thread; CFRunLoopRef loop; } loops[LOOPS];
static void swap_loop(pthread_t from, pthread_t to, CFRunLoopRef loop) {
    pthread_mutex_lock(&lock);
    for (int i = 0; i < LOOPS; i++) if (loops[i].thread == from) { loops[i].thread = to; loops[i].loop = loop; break; }
    pthread_mutex_unlock(&lock);
}
void session_run_loop(void) {
    swap_loop(NULL, pthread_self(), CFRunLoopGetCurrent());
    if (!over) CFRunLoopRun();
    swap_loop(pthread_self(), NULL, NULL);
}
// thread: NULL for all. The loop ends, and with it the thread, or it gets to where Killed.m can end it.
void session_stop_loop(pthread_t thread) {
    pthread_mutex_lock(&lock);
    for (int i = 0; i < LOOPS; i++) if (loops[i].thread && (!thread || loops[i].thread == thread)) CFRunLoopStop(loops[i].loop);
    pthread_mutex_unlock(&lock);
}

// Variables. windows.state, made with the library, says where those of Wine are; Metal's, the codecs' and our own stay.
static struct saved { uint64_t at, size; void *was; } *saved;  // was: NULL for zeros
static int pieces;
static bool touched(uint64_t page) { char in = 0; return mincore((void *)page, vm_page_size, &in) || in; }
static void save_variables(NSString *file) {
    NSArray<NSString *> *lines = [[NSString stringWithContentsOfFile:file encoding:NSUTF8StringEncoding error:nil] componentsSeparatedByString:@"\n"];
    int room = 0;
    size_t kept = 0;
    for (NSString *line in lines) {
        unsigned long long from, size;
        bool is_code = [line hasPrefix:@"code "];
        if (sscanf(line.UTF8String + (is_code ? 5 : 0), "%llx %llx", &from, &size) != 2) continue;
        from += (uint64_t)&__dso_handle;
        if (is_code) { if (codes < 16) { code[codes].from = from; code[codes++].to = from + size; } continue; }
        for (uint64_t at = from, next; at < from + size; at = next) {  // in pieces of a page
            next = MIN((at | vm_page_mask) + 1, from + size);
            if (pieces == room) saved = realloc(saved, (room = room * 2 + 4096) * sizeof *saved);
            struct saved s = {at, next - at, NULL};
            if (touched(at & ~(uint64_t)vm_page_mask) && !zeros((char *)at, s.size)) { s.was = malloc(s.size); memcpy(s.was, (void *)at, s.size); kept += s.size; }
            saved[pieces++] = s;
        }
    }
    if (!pieces || !codes) unclean = true;
    note("windows: %zu KB of variables kept from %d pieces", kept >> 10, pieces);
}
static void restore_variables(void) {
    for (int i = 0; i < pieces; i++) {
        if (saved[i].was) memcpy((void *)saved[i].at, saved[i].was, saved[i].size);
        else if (touched(saved[i].at & ~(uint64_t)vm_page_mask) && !zeros((char *)saved[i].at, saved[i].size)) memset((void *)saved[i].at, 0, saved[i].size);
    }
}

static int open_files(void) { int n = 0; for (int i = 0; i < getdtablesize() && i < 10240; i++) n += fcntl(i, F_GETFD) != -1; return n; }
static int files_before;
// Wine makes the standard files its own. Steam and the web helper print to them as well, so they are never without one: what they print would go to
// whatever is opened next.
static int standard[3];
static void put_back_standard(void) { for (int i = 0; i < 3; i++) if (standard[i] >= 0) { REAL(dup2)(standard[i], i); REAL(close)(standard[i]); } }
__attribute__((visibility("default"))) bool windows_can_start(void) { return !unclean; }
// Direct3D's and OpenGL's pictures, and those of plain windows such as a game's launcher
extern uint64_t madeira_frame_count(void);
extern unsigned long long winios_surface_present_count(void);
__attribute__((visibility("default"))) uint64_t windows_pictures(void) { return madeira_frame_count() + winios_surface_present_count(); }
bool session_begin(NSString *folder) {
    if (!started) {
        pthread_key_create(&living, leaving);
        save_variables([folder stringByAppendingPathComponent:@"windows.state"]);
        started = true;
        size_t (*place)(uint64_t *) = dlsym(RTLD_DEFAULT, "fixed_place"), size = place ? place(&fixed) : 0;
        char text[40];
        snprintf(text, sizeof text, "%llx:%zx", fixed, size);
        if (size) { fixed_end = fixed + size; setenv("WINE_IOS_EXE_WINDOW", text, 1); }
    }
    if (unclean) { note("windows: the last program left something behind; the app has to be started again"); return false; }
    over = false; helpers = 0;
    memset(loops, 0, sizeof loops);
    files_before = open_files();
    for (int i = 0; i < 3; i++) standard[i] = REAL(dup)(i);
    heap = malloc_create_zone(0, 0);
    malloc_set_zone_name(heap, "Windows");
    return true;
}
extern void thread_where(const char *what, unsigned id, mach_port_t port);  // Killed.m
static void name_threads(const char *what) {
    pthread_mutex_lock(&lock);
    for (int i = 0; i < THREADS; i++) {
        char name[64] = "";
        if (!threads[i]) continue;
        pthread_getname_np(threads[i], name, sizeof name);
        note("windows: thread %x (%s) %s", pthread_mach_thread_np(threads[i]), name, what);
        if (!*name) thread_where(what, pthread_mach_thread_np(threads[i]), pthread_mach_thread_np(threads[i]));
    }
    pthread_mutex_unlock(&lock);
}
// After Wine's first thread has ended. signals: puts the app's signal handlers back.
void session_end(void (*signals)(void)) {
    extern void stop_ending_threads(void), ios_end_exception_port(void), ios_pool_end_session(void);  // Killed.m, changes.py
    extern int vulkan_end(void);  // Vulkan.m
    double began = CFAbsoluteTimeGetCurrent();
    for (int i = 0; i < UNITS; i++) {
        AudioComponentInstance u = unit[i];
        if (!u) continue;
        AudioOutputUnitStop(u); AudioUnitUninitialize(u); AudioComponentInstanceDispose(u);
    }
    session_stop_loop(NULL);
    bool left = threads_left(false, 5000);  // while faults are still answered
    if (left) name_threads("takes long to end");
    stop_ending_threads();
    pthread_mutex_lock(&lock);
    over = true;
    pthread_cond_broadcast(&wake);
    pthread_mutex_unlock(&lock);
    wake_waits();
    task_set_exception_ports(mach_task_self(), EXC_MASK_BAD_ACCESS | EXC_MASK_BAD_INSTRUCTION | EXC_MASK_BREAKPOINT, MACH_PORT_NULL, EXCEPTION_DEFAULT, THREAD_STATE_NONE);
    ios_end_exception_port();
    left = threads_left(true, 5000);
    signals();
    put_back_standard();
    if (left) { unclean = true; name_threads("did not end"); return; }
    ios_pool_end_session();
    int metal = vulkan_end() + release_objects(), files = close_files();
    uint64_t freed = free_places();
    restore_variables();
    for (int i = 0; i < keys && i < KEYS; i++) pthread_key_delete(key[i]);
    keys = 0;
    size_t in_heap = drop_heap();
    note("windows: cleaned up in %.0f ms: %zu MB of heap, %llu MB of addresses, %d files (%d more open than before), %d references to Metal's objects", (CFAbsoluteTimeGetCurrent() - began) * 1000, in_heap >> 20, freed >> 20, files, open_files() - files_before, metal);
}
