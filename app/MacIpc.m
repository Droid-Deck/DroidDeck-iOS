// In-process versions of the system calls iOS denies to apps (System V semaphores end the app with SIGSYS).
// macport.py renames the imports: the first letter becomes Z, so the system's own versions are never picked.
#import <Foundation/Foundation.h>
#include <crt_externs.h>
#include <dlfcn.h>
#include <sys/param.h>
#include <errno.h>
#include <execinfo.h>
#include <fcntl.h>
#include <limits.h>
#include <sys/event.h>
#include <sys/sysctl.h>
#include <sys/wait.h>
#include <mach/mach.h>
#include <pthread.h>
#include <netinet/in.h>
#include <semaphore.h>
#include <stdarg.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/sem.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <time.h>
#include <unistd.h>

#define EX __attribute__((visibility("default")))
extern void probe_log(const char *fmt, ...) __attribute__((weak_import));
static int denied(const char *what, const char *detail) {
    if (probe_log) probe_log("denied: %s %s", what, detail ? detail : "");
    errno = EPERM;
    return -1;
}

static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t changed = PTHREAD_COND_INITIALIZER;

#define SETS 8192
#define PER_SET 25
typedef struct { int used, n; key_t key; unsigned short seq, val[PER_SET]; pid_t pid[PER_SET]; time_t otime, ctime; int mode; } Set;
static Set sets[SETS];
static Set *find(int id) {
    int i = id & 0xFFFF;
    return id >= 0 && i < SETS && sets[i].used && sets[i].seq == (id >> 16) ? &sets[i] : NULL;
}

EX int Zemget(key_t key, int n, int flags) {
    int id = -1, slot = -1;
    pthread_mutex_lock(&lock);
    for (int i = 0; i < SETS; i++) {
        if (!sets[i].used) { if (slot < 0) slot = i; continue; }
        if (key == IPC_PRIVATE || sets[i].key != key) continue;
        if ((flags & IPC_CREAT) && (flags & IPC_EXCL)) errno = EEXIST;
        else if (n > sets[i].n) errno = EINVAL;
        else id = sets[i].seq << 16 | i;
        goto out;
    }
    if (key != IPC_PRIVATE && !(flags & IPC_CREAT)) errno = ENOENT;
    else if (n < 1 || n > PER_SET) errno = EINVAL;
    else if (slot < 0) errno = ENOSPC;
    else {
        unsigned short seq = (sets[slot].seq + 1) & 0x7FFF;
        sets[slot] = (Set){.used = 1, .n = n, .key = key, .seq = seq, .ctime = time(NULL), .mode = flags & 0777};
        id = seq << 16 | slot;
    }
out:
    pthread_mutex_unlock(&lock);
    return id;
}

EX int Zemctl(int id, int num, int cmd, ...) {
    union semun arg = {0};
    va_list a; va_start(a, cmd);
    if (cmd == IPC_SET || cmd == IPC_STAT || cmd == GETALL || cmd == SETALL || cmd == SETVAL) arg = va_arg(a, union semun);
    va_end(a);
    int r = 0;
    pthread_mutex_lock(&lock);
    Set *s = find(id);
    if (!s || ((cmd == GETVAL || cmd == SETVAL || cmd == GETPID) && (num < 0 || num >= s->n))) { errno = EINVAL; r = -1; }
    else switch (cmd) {
        case IPC_RMID: s->used = 0; pthread_cond_broadcast(&changed); break;
        case IPC_SET: s->mode = arg.buf->sem_perm.mode & 0777; s->ctime = time(NULL); break;
        case IPC_STAT:
            memset(arg.buf, 0, sizeof *arg.buf);
            arg.buf->sem_perm.uid = arg.buf->sem_perm.cuid = getuid();
            arg.buf->sem_perm.gid = arg.buf->sem_perm.cgid = getgid();
            arg.buf->sem_perm.mode = s->mode;
            arg.buf->sem_nsems = s->n; arg.buf->sem_otime = s->otime; arg.buf->sem_ctime = s->ctime;
            break;
        case GETVAL: r = s->val[num]; break;
        case GETPID: r = s->pid[num]; break;
        case GETNCNT: case GETZCNT: break;
        case GETALL: memcpy(arg.array, s->val, s->n * sizeof *s->val); break;
        case SETVAL: s->val[num] = arg.val; s->ctime = time(NULL); pthread_cond_broadcast(&changed); break;
        case SETALL: memcpy(s->val, arg.array, s->n * sizeof *s->val); s->ctime = time(NULL); pthread_cond_broadcast(&changed); break;
        default: errno = EINVAL; r = -1;
    }
    pthread_mutex_unlock(&lock);
    return r;
}

EX int Zemop(int id, struct sembuf *ops, size_t count) {
    int r = 0;
    pthread_mutex_lock(&lock);
    if (!find(id)) { errno = EINVAL; r = -1; }
    while (!r) {
        Set *s = find(id);
        if (!s) { errno = EIDRM; r = -1; break; }
        unsigned short v[PER_SET]; memcpy(v, s->val, sizeof v);
        size_t i = 0;
        for (; i < count; i++) {
            if (ops[i].sem_num >= s->n) { errno = EFBIG; r = -1; break; }
            unsigned short *p = &v[ops[i].sem_num];
            int op = ops[i].sem_op;
            if (op == 0 ? *p != 0 : *p + op < 0) break;
            *p += op;
        }
        if (r) break;
        if (i == count) {
            memcpy(s->val, v, sizeof v); s->otime = time(NULL);
            for (i = 0; i < count; i++) s->pid[ops[i].sem_num] = getpid();
            pthread_cond_broadcast(&changed);
            break;
        }
        if (ops[i].sem_flg & IPC_NOWAIT) { errno = EAGAIN; r = -1; break; }
        pthread_cond_wait(&changed, &lock);
    }
    pthread_mutex_unlock(&lock);
    return r;
}

typedef struct Named { struct Named *next; char name[256]; unsigned value; int linked; } Named;
static Named *named;
EX sem_t *Zem_open(const char *name, int flags, ...) {
    va_list a; va_start(a, flags);
    unsigned value = 0;
    if (flags & O_CREAT) { (void)va_arg(a, int); value = va_arg(a, unsigned); }
    va_end(a);
    pthread_mutex_lock(&lock);
    Named *n = named;
    while (n && !(n->linked && !strcmp(n->name, name))) n = n->next;
    if (n && (flags & O_CREAT) && (flags & O_EXCL)) { errno = EEXIST; n = NULL; }
    else if (!n && !(flags & O_CREAT)) errno = ENOENT;
    else if (!n) {
        n = calloc(1, sizeof *n);
        strlcpy(n->name, name, sizeof n->name);
        n->value = value; n->linked = 1; n->next = named; named = n;
    }
    pthread_mutex_unlock(&lock);
    return n ? (sem_t *)n : SEM_FAILED;
}
EX int Zem_close(sem_t *s) { return 0; }
EX int Zem_unlink(const char *name) {
    int r = -1;
    pthread_mutex_lock(&lock);
    for (Named *n = named; n; n = n->next) if (n->linked && !strcmp(n->name, name)) { n->linked = 0; r = 0; }
    pthread_mutex_unlock(&lock);
    if (r) errno = ENOENT;
    return r;
}
EX int Zem_post(sem_t *s) {
    pthread_mutex_lock(&lock);
    ((Named *)s)->value++; pthread_cond_broadcast(&changed);
    pthread_mutex_unlock(&lock);
    return 0;
}
EX int Zem_wait(sem_t *s) {
    pthread_mutex_lock(&lock);
    while (!((Named *)s)->value) pthread_cond_wait(&changed, &lock);
    ((Named *)s)->value--;
    pthread_mutex_unlock(&lock);
    return 0;
}
EX int Zem_trywait(sem_t *s) {
    int r = 0;
    pthread_mutex_lock(&lock);
    if (((Named *)s)->value) ((Named *)s)->value--;
    else { errno = EAGAIN; r = -1; }
    pthread_mutex_unlock(&lock);
    return r;
}

// The one service that launchd would find for Steam runs in this app (ipcserver).
static mach_port_t ipctool;
static bool is_ipctool(const char *name) { return !strcmp(name, "com.valvesoftware.steam.ipctool"); }
extern kern_return_t bootstrap_check_in(mach_port_t, const char *, mach_port_t *), bootstrap_look_up(mach_port_t, const char *, mach_port_t *);
EX kern_return_t Zootstrap_check_in(mach_port_t from, const char *name, mach_port_t *to) {
    if (!is_ipctool(name)) return bootstrap_check_in(from, name, to);
    kern_return_t r = mach_port_allocate(mach_task_self(), MACH_PORT_RIGHT_RECEIVE, to);
    if (!r) ipctool = *to;
    if (probe_log) probe_log("ipcserver: serves on %x (%d)", ipctool, r);
    return r;
}
EX kern_return_t Zootstrap_look_up(mach_port_t from, const char *name, mach_port_t *to) {
    if (!is_ipctool(name)) return bootstrap_look_up(from, name, to);
    for (int i = 0; !ipctool && i < 100; i++) usleep(10000);
    *to = ipctool;
    return ipctool ? mach_port_insert_right(mach_task_self(), ipctool, ipctool, MACH_MSG_TYPE_MAKE_SEND) : 1102;
}

// Shared memory as files in a folder of this run, so nothing stale is found after a restart.
static void shm_path(const char *name, char *out) {
    static char dir[PATH_MAX];
    static pthread_once_t once = PTHREAD_ONCE_INIT;
    extern void shm_dir(void);
    pthread_once(&once, shm_dir);
    snprintf(dir, sizeof dir, "%s/shm.%d", getenv("TMPDIR") ?: "/tmp", getpid());
    int n = snprintf(out, PATH_MAX, "%s/", dir);
    for (; *name && n < PATH_MAX - 1; name++) out[n++] = *name == '/' ? '_' : *name;
    out[n] = 0;
}
void shm_dir(void) {
    char dir[PATH_MAX];
    snprintf(dir, sizeof dir, "%s/shm.%d", getenv("TMPDIR") ?: "/tmp", getpid());
    mkdir(dir, 0700);
}
EX int Zhm_open(const char *name, int flags, ...) {
    char p[PATH_MAX]; shm_path(name, p);
    return open(p, flags, 0600);
}
EX int Zhm_unlink(const char *name) { char p[PATH_MAX]; shm_path(name, p); return unlink(p); }

// Steam starts its web helper as a process; HtmlHost.mm plays that part inside this one, so the start "succeeds".
// Any other start is refused, or Steam waits ten seconds for its answer.
// The program for a game's install script is started with fork and exec. As after vfork, the thread goes on as the child up to there; then the program is
// started inside this app like a game, and fork returns a second time, as the parent, with the registers and the caller's part of the stack as they were.
static struct { pthread_t thread; double wanted; uint64_t registers[20], sp; size_t kept; int folder; char **environment; char stack[16384]; } child;
static bool start_game(pid_t *pid, char *const v[], char *const e[], const char *folder);
static bool in_child(void) { return child.thread && pthread_equal(child.thread, pthread_self()); }
__attribute__((naked, noreturn)) static void return_again(int64_t result, const uint64_t *registers, uint64_t sp) {
    __asm__("ldp x19, x20, [x1]\n ldp x21, x22, [x1, #16]\n ldp x23, x24, [x1, #32]\n ldp x25, x26, [x1, #48]\n ldp x27, x28, [x1, #64]\n"
            "ldp x29, x30, [x1, #80]\n ldp d8, d9, [x1, #96]\n ldp d10, d11, [x1, #112]\n ldp d12, d13, [x1, #128]\n ldp d14, d15, [x1, #144]\n"
            "mov sp, x2\n ret");
}
__attribute__((noinline, noreturn)) static void end_child(pid_t result) {
    child.thread = NULL;
    if (child.environment) *_NSGetEnviron() = child.environment;
    if (child.folder >= 0) { fchdir(child.folder); close(child.folder); }
    memcpy((void *)child.sp, child.stack, child.kept);
    if (result < 0) errno = EPERM;
    return_again(result, child.registers, child.sp);
}
__attribute__((used)) static pid_t fork_asked(const uint64_t *registers, uint64_t sp) {
    void *at[24];
    Dl_info i;
    for (int n = backtrace(at, 24); n-- > 0;)
        if (dladdr(at[n], &i) && i.dli_fname && strstr(i.dli_fname, "/chromehtml.dylib")) return getpid();
    uint64_t end = registers[10] + 16;  // of the caller's frame
    if (child.thread || CFAbsoluteTimeGetCurrent() - child.wanted > 10 || end < sp || end - sp > sizeof child.stack) return denied("fork", NULL);
    child.wanted = 0;
    memcpy(child.registers, registers, sizeof child.registers);
    memcpy(child.stack, (void *)sp, child.kept = end - sp);
    child.sp = sp;
    child.environment = *_NSGetEnviron();
    child.folder = open(".", O_RDONLY);
    child.thread = pthread_self();
    return 0;
}
EX __attribute__((naked)) pid_t Zork(void) {
    __asm__("sub sp, sp, #160\n stp x19, x20, [sp]\n stp x21, x22, [sp, #16]\n stp x23, x24, [sp, #32]\n stp x25, x26, [sp, #48]\n stp x27, x28, [sp, #64]\n"
            "stp x29, x30, [sp, #80]\n stp d8, d9, [sp, #96]\n stp d10, d11, [sp, #112]\n stp d12, d13, [sp, #128]\n stp d14, d15, [sp, #144]\n"
            "mov x0, sp\n add x1, sp, #160\n bl _fork_asked\n ldr x30, [sp, #88]\n add sp, sp, #160\n ret");
}
EX int Zup2(int from, int to) { return in_child() ? to : dup2(from, to); }
// Steam loads its libraries by several paths; all of them are this app's own copy.
EX void *Zlopen(const char *path, int mode) {
    static void *(*original)(const char *, int);
    static char folder[PATH_MAX];
    if (!original) {
        Dl_info i;
        original = (void *(*)(const char *, int))dlsym(RTLD_DEFAULT, "dlopen");
        if (dladdr((void *)Zlopen, &i)) strlcpy(folder, i.dli_fname, sizeof folder);
        char *end = strrchr(folder, '/');
        if (end) *end = 0;
    }
    if (!path) return original(path, mode);
    const char *base = strrchr(path, '/') ? strrchr(path, '/') + 1 : path;
    char own[PATH_MAX];
    // SdlShim.m answers for SDL.
    const char *(*valve_ready)(const char *) = (const char *(*)(const char *))dlsym(RTLD_DEFAULT, "valve_ready"), *ready = valve_ready ? valve_ready(base) : NULL;
    if (ready) strlcpy(own, ready, sizeof own);
    else snprintf(own, sizeof own, "%s/%s", folder, !strncmp(base, "libSDL3.", 8) || !strcmp(base, "libsteaminput.dylib") ? "libMacShim.dylib" : base);
    void *h = original(access(own, F_OK) ? path : own, mode);
    if (probe_log) probe_log("dlopen %s%s%s", path, h ? "" : ": ", h ? "" : dlerror());
    return h;
}
// Valve's web helper is a program of its own on a Mac; here it is a library running on a thread (CefHost.m sets these).
EX const char *helper_path;
EX void (*helper_start)(char *const argv[]);
EX void *(*helper_symbol)(const char *name, void *found);
static bool in_helper(const void *at) {
    Dl_info i;
    if (!dladdr(at, &i) || !i.dli_fname) return false;
    return strstr(i.dli_fname, "/MacOS/Steam Helper") || strstr(i.dli_fname, "/Chromium Embedded Framework") || strstr(i.dli_fname, "/MacOS/libtier0_s.dylib")
        || strstr(i.dli_fname, "/Frameworks/helper.dylib") || strstr(i.dli_fname, "/Frameworks/libcef.dylib") || strstr(i.dli_fname, "/Frameworks/libhtier0.dylib");
}
static intptr_t answer_zero(void) { return 0; }
// Stands in for a Mac function that neither the phone nor this library has, such as one a newer Steam starts to use.
EX intptr_t Zabsorb(void) { return 0; }
EX void *Zlsym(void *lib, const char *name) {
    if (lib == RTLD_NEXT || lib == RTLD_SELF) lib = RTLD_DEFAULT;
    void *f = dlsym(lib, name);
    if (!f && in_helper(__builtin_return_address(0)) && (!strncmp(name, "SDL_", 4) || !strncmp(name, "IMG_", 4))) {
        if (probe_log) probe_log("helper: no %s", name);
        f = (void *)answer_zero;
    }
    return helper_symbol && in_helper(__builtin_return_address(0)) ? helper_symbol(name, f) : f;
}
// The helper may end; the app must not.
static void ended(int code, void *from, void (*really)(int)) {
    if (in_child()) end_child(-1);
    if (probe_log) probe_log("exit(%d) called from %s", code, in_helper(from) ? "the web helper" : "Steam");
    Dl_info i;
    if (dladdr(from, &i) && strstr(i.dli_fname, "/ipcserver")) for (;;) pause();
    if (in_helper(from)) {
        void *at[40];
        int n = backtrace(at, 40);
        backtrace_symbols_fd(at, n, 2);
        for (;;) pause();
    }
    really(code);
}
// Valve's libraries for the Mac know SteamOS too and ask one function whether they are on it. Yes, as on a Steam Deck: its boot video, menus and settings.
EX int Zlat_IsSteamOS(void) { return 1; }
// Before a game starts, Steam looks for its compatibility tool's target, "linux", in the name of the platform. If it is there, the game's install script
// (DirectX, Visual C++ and so on) runs in the tool. Only that question gets a yes: all others about the platform still hear that this is a Mac.
static char platform[32];
EX const char *ZetPlatformName(bool *is_64bit) {
    const char *(*real)(bool *) = dlsym(RTLD_DEFAULT, "GetPlatformName");
    strlcpy(platform, real ? real(is_64bit) : "macos", sizeof platform);
    return platform;
}
EX const char *ZZ9V_stristrPKcS0_(const char *in, const char *what) {
    if (in == platform && what && !strcmp(what, "linux")) { child.wanted = CFAbsoluteTimeGetCurrent(); return in; }
    return in && what ? strcasestr(in, what) : NULL;
}
EX void Zxit(int code) { ended(code, __builtin_return_address(0), exit); }
EX void Zexit(int code) { ended(code, __builtin_return_address(0), _exit); }
// Steam's own way of starting a program: with flag 8 the command is an argument list.
EX int ZreateSimpleProcess(char *const argv[], int flags, char *const env[], const char *folder) {
    if (!(flags & 8) || !argv[0] || !strstr(argv[0], "Steam Helper")) {
        const char *line = flags & 8 ? NULL : (const char *)argv;
        if (probe_log && line) probe_log("start (%x) in %s: %s", flags, folder ? folder : "-", line);
        for (int i = 0; probe_log && !line && argv[i]; i++) probe_log("start (%x) in %s: argument %d: %s", flags, folder ? folder : "-", i, argv[i]);
        for (int i = 0; probe_log && env && env[i]; i++) if (!strncmp(env[i], "STEAM_COMPAT", 12) || !strncmp(env[i], "SteamAppId", 10)) probe_log("start: with %s", env[i]);
        return denied("start", "of a program") * 0;
    }
    if (helper_start) helper_start(argv);
    return getpid();
}
// On a Mac Steam's program, libraries and files share one folder; here the files are in the app's data (STEAM_BASE_FOLDER).
EX int ZNSGetExecutablePath(char *out, uint32_t *size) {
    if (helper_path && in_helper(__builtin_return_address(0))) {
        if (*size < strlen(helper_path) + 1) { *size = (uint32_t)strlen(helper_path) + 1; return -1; }
        strlcpy(out, helper_path, *size);
        return 0;
    }
    int n = snprintf(NULL, 0, "%s/steam_osx", getenv("STEAM_BASE_FOLDER"));
    if (*size < n + 1) { *size = n + 1; return -1; }
    snprintf(out, *size, "%s/steam_osx", getenv("STEAM_BASE_FOLDER"));
    return 0;
}
EX int Zladdr(const void *at, Dl_info *i) {
    static __thread char path[PATH_MAX];
    int r = dladdr(at, i);
    const char *f = r ? i->dli_fname : NULL;  // Steam finds its folder through its libraries, which are kept as packaged
    if (f && ((strstr(f, "/Documents/valve/") && strstr(f, "/bins_")) || strstr(f, "/run/clones/") || (strstr(f, "/DroidDeck.app/Frameworks/") && strstr(f, ".dylib")))) {
        snprintf(path, sizeof path, "%s/%s", getenv("STEAM_BASE_FOLDER"), strrchr(f, '/') + 1);
        i->dli_fname = path;
    }
    return r;
}
// Address space. An app gets 63 GB of it; Chromium reserves two pools of 16 GB, and each of its script engines three tables of 512 MB. It fills those from
// the start and uses less than 1 MB of each, so they get 64 MB (8 million entries), and what would be the rest of a table is there for all: Steam starts
// another engine for a page now and then, and programs for Windows need whole pieces of 4 GB. When nothing else is free, tables go to the end of a pool:
// the pool would need 4 GB of real memory, more than an app may use, to get there. What is given back there stays reserved, so that nothing else lands
// inside a pool.
#define GB ((size_t)1 << 30)
enum { TABLE = 64 << 20, TABLES = 192 };
static struct { uintptr_t from; int count; bool lent[TABLES]; } pools[2];
static int pool_count;
static struct { uintptr_t at; size_t size; } oversize;  // a reservation larger than a pool, of which the aligned part is kept
static pthread_mutex_t lending = PTHREAD_MUTEX_INITIALIZER;
static struct { uintptr_t at; size_t more; } tables[256];  // more: what was asked for beyond 512 MB, to cut an aligned piece from, and is given back at once

// The end of the second pool, which is no whole 4 GB (lend_window), is for the browser itself.
static int own_end(void) { return pool_count > 1 ? (int)(((pools[1].from + (size_t)pools[1].count * TABLE) / (4 * GB) * (4 * GB) - pools[1].from + TABLE - 1) / TABLE) : TABLES; }
static void *lend(void) {
    void *p = MAP_FAILED;
    pthread_mutex_lock(&lending);
    for (int i = own_end(); pool_count > 1 && i < pools[1].count && p == MAP_FAILED; i++)
        if (!pools[1].lent[i]) { pools[1].lent[i] = true; p = (void *)(pools[1].from + (size_t)i * TABLE); }
    for (int k = 0; k < pool_count; k++) for (int i = 0; i < pools[k].count && p == MAP_FAILED; i++)
        if (!pools[k].lent[pools[k].count - 1 - i]) { pools[k].lent[pools[k].count - 1 - i] = true; p = (void *)(pools[k].from + (size_t)(pools[k].count - 1 - i) * TABLE); }
    pthread_mutex_unlock(&lending);
    return p;
}
static void *new_table(size_t size) {
    void *p = mmap(NULL, 2 * TABLE, PROT_NONE, MAP_PRIVATE | MAP_ANON | MAP_NORESERVE, VM_MAKE_TAG(255), 0);  // Chromium's own label
    if (p != MAP_FAILED) {
        uintptr_t from = (uintptr_t)p, at = (from + TABLE - 1) / TABLE * TABLE;
        if (at > from) munmap(p, at - from);
        if (from + 2 * TABLE > at + TABLE) munmap((void *)(at + TABLE), from + TABLE - at);
        p = (void *)at;
    } else p = lend();
    if (p == MAP_FAILED) return p;
    pthread_mutex_lock(&lending);
    int i = 0;
    while (i < 256 && tables[i].at) i++;
    if (i < 256) { tables[i].at = (uintptr_t)p; tables[i].more = size - GB / 2; }
    pthread_mutex_unlock(&lending);
    return i < 256 ? p : MAP_FAILED;
}
// Whether this belongs to a table; then *size becomes what is really there of it.
static bool table_goes(uintptr_t at, size_t *size) {
    bool is = false;
    pthread_mutex_lock(&lending);
    for (int i = 0; i < 256 && !is; i++) {
        if (!tables[i].at) continue;
        if (tables[i].more && at == tables[i].at + GB / 2 && *size == tables[i].more) { tables[i].more = 0; *size = 0; is = true; }
        else if (at == tables[i].at && *size >= GB / 2) { tables[i].at = 0; *size = TABLE; is = true; }
    }
    pthread_mutex_unlock(&lending);
    return is;
}
// A game gets the start of what is not used of the first pool as long as it runs (wine/Session.m). It stays reserved, so that nothing of the system's comes to lie in it.
static int game_first = -1, game_last;
EX void *lend_to_game(size_t *size) {
    int for_browser = 12;  // it may start other script engines meanwhile
    void *p = NULL;
    pthread_mutex_lock(&lending);
    for (int i = own_end(); pool_count > 1 && i < pools[1].count; i++) for_browser -= !pools[1].lent[i];
    if (pool_count && game_first < 0) {
        int n = 0;
        while (n < pools[0].count - MAX(for_browser, 0) && !pools[0].lent[n]) n++;
        if (n) {
            game_first = 0; game_last = n;
            for (int j = 0; j < n; j++) pools[0].lent[j] = true;
        }
    }
    if (game_first >= 0) { p = (void *)(pools[0].from + (size_t)game_first * TABLE); *size = (size_t)(game_last - game_first) * TABLE; }
    pthread_mutex_unlock(&lending);
    return p;
}
// And each further 32-bit program needs 4 GB more, at a multiple of 4 GB. They are taken from the end of the second pool.
static uintptr_t window_at;
static int window_first, window_last;
EX void *lend_window(void) {
    void *p = NULL;
    pthread_mutex_lock(&lending);
    if (pool_count > 1) {
        uintptr_t from = pools[1].from, at = (window_at ?: (from + (size_t)pools[1].count * TABLE) / (4 * GB) * (4 * GB)) - 4 * GB;
        int first = (int)((at - from) / TABLE), last = window_at ? window_first : (int)((at + 4 * GB - 1 - from) / TABLE) + 1, i = first;
        while (at >= from && i < last && !pools[1].lent[i]) i++;
        if (at >= from && i == last) {
            for (i = first; i < last; i++) pools[1].lent[i] = true;
            if (!window_at) window_last = last;
            window_at = at; window_first = first;
            p = (void *)at;
        }
    }
    pthread_mutex_unlock(&lending);
    return p;
}
EX void game_gave_back(void) {
    pthread_mutex_lock(&lending);
    for (int j = game_first; j >= 0 && j < game_last; j++) pools[0].lent[j] = false;
    for (int j = window_first; window_at && j < window_last; j++) pools[1].lent[j] = false;
    game_first = -1;
    window_at = 0;
    pthread_mutex_unlock(&lending);
}
static void pool_there(uintptr_t start, uintptr_t end) {
    if (pool_count > 1 || end <= start + 5 * GB) return;
    pools[pool_count].from = start + 4 * GB;
    pools[pool_count].count = (int)MIN((end - start - 4 * GB) / TABLE, TABLES);
    pool_count++;
}
EX int Zunmap(void *at, size_t size) {
    uintptr_t p = (uintptr_t)at;
    if (p == oversize.at && size < oversize.size) {
        uintptr_t start = (p + size + 16 * GB - 1) / (16 * GB) * (16 * GB), end = MIN(start + 16 * GB, oversize.at + oversize.size);
        pool_there(start, end);
        oversize.at = 0;
    }
    bool table = table_goes(p, &size);
    if (table && !size) return 0;
    for (int k = 0; k < pool_count; k++) {
        if (p < pools[k].from || p >= pools[k].from + (size_t)pools[k].count * TABLE) continue;
        if (mmap(at, size, PROT_NONE, MAP_PRIVATE | MAP_ANON | MAP_NORESERVE | MAP_FIXED, -1, 0) == MAP_FAILED) return -1;
        if (table) { pthread_mutex_lock(&lending); pools[k].lent[(p - pools[k].from) / TABLE] = false; pthread_mutex_unlock(&lending); }
        return 0;
    }
    return munmap(at, size);
}
EX void *Zmap(void *at, size_t size, int prot, int flags, int fd, off_t offset) {
    bool reserve = prot == PROT_NONE && flags & MAP_ANON && !(flags & (MAP_FIXED | MAP_JIT));
    // The second pool needs 32 GB to cut an aligned 16 GB from. Only 31 GB are left, and the pool never reaches the missing end.
    const uintptr_t place = 32 * GB, top = 63 * GB;
    if (size == 32 * GB && reserve) {
        void *p = mmap((void *)place, top - place, prot, flags, fd, offset);
        if (p == (void *)place) { oversize.at = place; oversize.size = top - place; return p; }
        if (p != MAP_FAILED) munmap(p, top - place);
    }
    void *p = reserve && size >= GB / 2 && size <= GB / 2 + (1 << 20) ? new_table(size) : mmap(at, size, prot, flags, fd, offset);
    if (p != MAP_FAILED && reserve && size > 16 * GB) { oversize.at = (uintptr_t)p; oversize.size = size; }
    if (p != MAP_FAILED && reserve && size == 16 * GB && !((uintptr_t)p % size)) pool_there((uintptr_t)p, (uintptr_t)p + size);  // it lay right at once
    if (p == MAP_FAILED && probe_log) { int e = errno; probe_log("memory: %zu MB refused (protection %x, flags %x): %d", size >> 20, prot, flags, e); errno = e; }
    return p;
}
EX int Zystem(const char *c) { return c ? denied("system", c) : 0; }
// Steam asks lsof who holds a local port before it trusts a connection. The answer comes from this process's own sockets:
// itself, or nobody when any connection on the port has its other end outside the app.
static int port_of(int fd, int (*name)(int, struct sockaddr *, socklen_t *)) {
    struct sockaddr_storage a; socklen_t n = sizeof a;
    if (name(fd, (struct sockaddr *)&a, &n)) return 0;
    if (a.ss_family == AF_INET) return ntohs(((struct sockaddr_in *)&a)->sin_port);
    return a.ss_family == AF_INET6 ? ntohs(((struct sockaddr_in6 *)&a)->sin6_port) : 0;
}
static bool only_we_use(int port) {
    int own[1024], peer[1024], n = 0, found = 0;
    for (int fd = 0; fd < getdtablesize() && fd < 4096 && n < 1024; fd++) {
        int p = port_of(fd, getpeername);
        if (p) { own[n] = port_of(fd, getsockname); peer[n++] = p; }
    }
    for (int i = 0; i < n; i++) {
        if (own[i] != port) continue;
        bool ours = false;
        for (int j = 0; j < n; j++) ours |= own[j] == peer[i] && peer[j] == port;
        if (!ours) return false;
        found++;
    }
    return found > 0;
}
pid_t running_game(void);
EX FILE *Zopen(const char *c, const char *m) {
    int port;
    if (!strcmp(c, "/bin/ps -x -o pid=,ppid=")) {  // to end a game with all that it started
        static __thread char list[64];
        snprintf(list, sizeof list, "%5d %5d\n", getpid(), getppid());
        if (running_game()) snprintf(list + strlen(list), sizeof list - strlen(list), "%5d %5d\n", running_game(), getpid());
        return fmemopen(list, strlen(list), "r");
    }
    if (sscanf(c, "/usr/sbin/lsof -F up -i TCP@127.0.0.1:%d", &port) == 1) {
        static __thread char answer[64];
        snprintf(answer, sizeof answer, "p%d\nu%d\n", getpid(), getuid());
        bool ok = only_we_use(port);
        if (probe_log) probe_log("port %d is used by %s", port, ok ? "this app only" : "someone else");
        return ok ? fmemopen(answer, strlen(answer), "r") : NULL;
    }
    denied("popen", c);
    return NULL;
}
EX int Zclose(FILE *f) { return fclose(f); }
EX int Zxecv(const char *p, char *const v[]) { return denied("execv", p); }
// Steam's command for a shell, as the arguments that the shell would make of it. Steam only quotes.
static char **arguments(const char *command) {
    char **all = calloc(strlen(command) / 2 + 2, sizeof *all), *out = malloc(strlen(command) + 1), quote = 0;  // never freed: a few hundred bytes for each script
    int n = 0;
    for (const char *c = command; *c;) {
        while (*c == ' ') c++;
        if (!*c) break;
        for (all[n++] = out; *c && (quote || *c != ' '); c++) {
            if (quote ? *c == quote : *c == '\'' || *c == '"') quote = quote ? 0 : *c;
            else if (*c == '\\' && quote != '\'' && c[1]) *out++ = *++c;
            else *out++ = *c;
        }
        *out++ = 0;
    }
    return all;
}
EX int Zxecvp(const char *p, char *const v[]) {
    if (!in_child()) return denied("execvp", p);
    char folder[PATH_MAX] = "";
    pid_t pid = -1;
    if (!strcmp(p, "/bin/sh") && v[1] && !strcmp(v[1], "-c") && v[2]) v = arguments(v[2]);
    char **e = *_NSGetEnviron();  // the program's; this app keeps its own
    *_NSGetEnviron() = child.environment;
    child.environment = NULL;  // the list moves when variables are added
    if (!start_game(&pid, v, e, getcwd(folder, sizeof folder))) denied("execvp", p);
    end_child(pid);
}
// A game runs inside this app (Games.m), but Steam keeps track of it as a program of its own. So it gets a process number, and what Steam asks the
// system about that number is answered here.
extern bool game_run(char *const argv[], char *const env[], const char *folder, void (*over)(int code)) __attribute__((weak_import));
extern void game_stop(void) __attribute__((weak_import));
static struct { pid_t pid; bool running, collected; int code, queues[16], count; } game;
static pthread_mutex_t game_lock = PTHREAD_MUTEX_INITIALIZER;
static char **game_env;
// For the game's own instance of Steam's library (ValveLoad.m). It is loaded before there is a game (Games.m).
extern pid_t game_stand_in(void) __attribute__((weak_import));
EX pid_t Zetpid(void) { return game.running ? game.pid : game_stand_in ? game_stand_in() : getpid(); }
EX char *Zetenv(const char *name) {
    size_t n = strlen(name);
    for (char **e = game_env; e && *e; e++) if (!strncmp(*e, name, n) && (*e)[n] == '=') return *e + n + 1;
    return getenv(name);
}
static bool is_game(uintptr_t pid) { return game.pid && pid == (uintptr_t)game.pid; }
__attribute__((visibility("default"))) pid_t running_game(void) { return game.running ? game.pid : 0; }
static void game_over(int code) {
    pthread_mutex_lock(&game_lock);
    game.running = false;
    game.code = code & 255;
    for (int i = 0; i < game.count; i++) {
        struct kevent e = {.ident = game.pid, .filter = EVFILT_USER, .fflags = NOTE_TRIGGER};
        kevent(game.queues[i], &e, 1, NULL, 0, NULL);
    }
    game.count = 0;
    pthread_mutex_unlock(&game_lock);
    if (probe_log) probe_log("game %d ended with %d", game.pid, code);
}
static __thread char spawn_folder[PATH_MAX];
EX int Zosix_spawn_file_actions_addchdir_np(void *actions, const char *folder) { strlcpy(spawn_folder, folder, sizeof spawn_folder); return 0; }
static bool start_game(pid_t *pid, char *const v[], char *const e[], const char *folder) {
    // Proton's own command is "proton <verb> <program> <arguments>". Before it there may be Valve's Linux runtime or tools that are not here,
    // and what the game's launch options add to its environment.
    char *more[64];
    int added = 0;
    for (; *v && !(strlen(*v) > 7 && !strcmp(*v + strlen(*v) - 7, "/proton")); v++) {
        size_t name = strspn(*v, "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_");
        if (name && (*v)[name] == '=' && (**v < '0' || **v > '9') && added < 63) more[added++] = *v;
    }
    if (!*v || !game_run || game.running) return false;
    int had = 0;
    while (e && e[had]) had++;
    char *all[had + added + 1], **to = all;
    for (int i = 0; i < had + added; i++) {
        char *one = i < had ? e[i] : more[i - had];
        size_t name = strcspn(one, "=") + 1;
        bool again = false;  // the last one counts
        for (int k = i < had ? 0 : i - had + 1; k < added; k++) again |= !strncmp(more[k], one, name);
        if (!again) *to++ = one;
    }
    *to = NULL;
    e = all;
    pthread_mutex_lock(&game_lock);
    static int last = 90000;  // above any number the system gives out in practice
    game.pid = ++last;
    game.running = true;
    game.collected = false;
    int n = 0;
    while (e && e[n]) n++;
    game_env = calloc(n + 1, sizeof *game_env);  // never freed: the game's library may still read the last one
    for (int i = 0; i < n; i++) game_env[i] = strdup(e[i]);
    game.count = 0;
    pthread_mutex_unlock(&game_lock);
    bool ok = game_run(v, e, folder, game_over);
    if (probe_log) probe_log("game %d %s", game.pid, ok ? "started" : "did not start");
    if (!ok) game.running = false;
    else if (pid) *pid = game.pid;
    return ok;
}
pid_t game_launch(NSArray<NSString *> *words, NSDictionary<NSString *, NSString *> *env) {
    char *v[words.count + 1], *e[env.count + 1];
    pid_t pid = 0;
    int n = 0;
    for (NSString *w in words) v[n++] = (char *)w.UTF8String;
    v[n] = NULL;
    n = 0;
    for (NSString *name in env) e[n++] = strdup([NSString stringWithFormat:@"%@=%@", name, env[name]].UTF8String);  // never freed: a few KB for a game
    e[n] = NULL;
    return start_game(&pid, v, e, NULL) ? pid : 0;
}
EX int Zosix_spawn(pid_t *pid, const char *p, const void *fa, const void *at, char *const v[], char *const e[]) {
    if (strstr(p, "Steam Helper")) { if (pid) *pid = getpid(); return 0; }
    bool ok = start_game(pid, v, e, spawn_folder);
    spawn_folder[0] = 0;
    if (ok) return 0;
    denied("posix_spawn", p);
    return EPERM;
}
EX int Zevent(int queue, const struct kevent *change, int changes, struct kevent *event, int events, const struct timespec *wait) {
    struct kevent own[8];
    for (int i = 0; i < changes && changes <= 8; i++) {
        own[i] = change[i];
        if (change[i].filter != EVFILT_PROC || !is_game(change[i].ident)) continue;
        pthread_mutex_lock(&game_lock);
        bool there = game.running;
        if (there && (change[i].flags & EV_ADD) && game.count < 16) game.queues[game.count++] = queue;
        pthread_mutex_unlock(&game_lock);
        if (!there && (change[i].flags & EV_ADD)) { errno = ESRCH; return -1; }
        own[i].filter = EVFILT_USER;
        own[i].fflags = 0;
        own[i].flags |= change[i].flags & EV_ADD ? EV_ONESHOT : 0;
    }
    int n = kevent(queue, changes <= 8 ? own : change, changes, event, events, wait);
    for (int i = 0; i < n; i++) if (event[i].filter == EVFILT_USER && is_game(event[i].ident)) {
        event[i].filter = EVFILT_PROC;
        event[i].fflags = NOTE_EXIT | NOTE_EXITSTATUS;
        event[i].data = game.code << 8;
    }
    return n;
}
EX int Zill(pid_t pid, int signal) {
    if (!is_game(pid < 0 ? -pid : pid)) return kill(pid, signal);
    if (!game.running) { if (!game.collected) return 0; errno = ESRCH; return -1; }
    if (signal && probe_log) probe_log("game %d: signal %d", pid, signal);
    if (signal && game_stop) game_stop();
    return 0;
}
// Like any child, a game that ended stays known until its end has been collected.
EX pid_t Zaitpid(pid_t pid, int *status, int options) {
    if (!is_game(pid)) return waitpid(pid, status, options);
    while (game.running && !(options & WNOHANG)) usleep(50000);
    if (game.running) return 0;
    if (status) *status = game.code << 8;
    game.collected = true;
    return pid;
}
EX int Zaitid(idtype_t kind, id_t id, siginfo_t *info, int options) {
    if (kind != P_PID || !is_game(id)) return waitid(kind, id, info, options);
    while (game.running && !(options & WNOHANG)) usleep(50000);
    memset(info, 0, sizeof *info);
    if (game.running) return 0;
    if (game.collected) { errno = ECHILD; return -1; }
    info->si_signo = SIGCHLD;
    info->si_code = CLD_EXITED;
    info->si_pid = game.pid;
    info->si_status = game.code;
    if (!(options & WNOWAIT)) game.collected = true;
    return 0;
}
// Steam's threads sleep through these.
EX void (*before_sleep)(void);  // CefHost.m
EX int Zsleep(useconds_t us) { if (before_sleep) before_sleep(); return usleep(us); }
EX int Zanosleep(const struct timespec *t, struct timespec *left) { if (before_sleep) before_sleep(); return nanosleep(t, left); }
EX int Zysctl(int *name, u_int count, void *out, size_t *size, void *in, size_t in_size) {
    if (count != 4 || name[0] != CTL_KERN || name[1] != KERN_PROC || name[2] != KERN_PROC_PID || !is_game(name[3])) return sysctl(name, count, out, size, in, in_size);
    if (!game.running) { if (size) *size = 0; return 0; }
    int own[] = {CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()};
    int r = sysctl(own, 4, out, size, NULL, 0);
    if (!r && out && *size >= sizeof(struct kinfo_proc)) {
        struct kinfo_proc *k = out;
        k->kp_proc.p_pid = game.pid;
        k->kp_eproc.e_ppid = getpid();
        k->kp_proc.p_stat = SRUN;
    }
    return r;
}
// A socket's path holds 104 characters and iOS app folders have long names, so socket files get a short name in the temporary folder.
static const struct sockaddr *shorter(const struct sockaddr *a, socklen_t *n, struct sockaddr_un *room) {
    if (!a || a->sa_family != AF_UNIX) return a;
    const char *path = ((const struct sockaddr_un *)a)->sun_path;
    uint32_t h = 2166136261u;
    for (int i = 0; i < 104 && path[i]; i++) h = (h ^ (uint8_t)path[i]) * 16777619u;
    memset(room, 0, sizeof *room);
    room->sun_family = AF_UNIX;
    const char *tmp = getenv("TMPDIR") ?: "/tmp";
    snprintf(room->sun_path, sizeof room->sun_path, "%s%ss%08x", tmp, tmp[strlen(tmp) - 1] == '/' ? "" : "/", h);
    *n = sizeof *room;
    return (const struct sockaddr *)room;
}
EX int Zind(int fd, const struct sockaddr *a, socklen_t n) {
    struct sockaddr_un room;
    const struct sockaddr *b = shorter(a, &n, &room);
    if (b != a) unlink(room.sun_path);
    int r = bind(fd, b, n);
    if (b != a && probe_log) probe_log("socket %s: %s", room.sun_path, r ? strerror(errno) : "listening");
    return r;
}
EX int Zonnect(int fd, const struct sockaddr *a, socklen_t n) {
    struct sockaddr_un room;
    const struct sockaddr *b = shorter(a, &n, &room);
    return connect(fd, b, n);
}
// iOS tells apps nothing about sleep through IOKit, and Chromium adds the missing source to its run loop.
extern CFRunLoopSourceRef IONotificationPortGetRunLoopSource(void *port);
static void nothing(void *info) {}
EX CFRunLoopSourceRef ZONotificationPortGetRunLoopSource(void *port) {
    if (port) return IONotificationPortGetRunLoopSource(port);
    static CFRunLoopSourceRef quiet;
    if (!quiet) quiet = CFRunLoopSourceCreate(NULL, 0, &(CFRunLoopSourceContext){.perform = nothing});
    return quiet;
}
// Chromium makes its own allocator the whole process's. On a Mac that process is only the web helper; here it includes Steam and
// iOS, whose memory from before the change it cannot free. So the system's allocator stays, and Chromium sees the list it expects.
#include <malloc/malloc.h>
static malloc_zone_t *chromium_zone;
EX void Zalloc_zone_register(malloc_zone_t *z) { if (!chromium_zone) chromium_zone = z; }
EX void Zalloc_zone_unregister(malloc_zone_t *z) {}
EX kern_return_t Zalloc_get_all_zones(task_t task, memory_reader_t reader, vm_address_t **zones, unsigned *count) {
    kern_return_t r = malloc_get_all_zones(task, reader, zones, count);
    static vm_address_t list[256];
    if (r || !chromium_zone) return r;
    unsigned n = *count < 255 ? *count : 255;
    list[0] = (vm_address_t)chromium_zone;
    memcpy(list + 1, *zones, n * sizeof *list);
    *zones = list; *count = n + 1;
    return r;
}
// So Chromium has two allocators here, and in places gives one's memory to the other: Skia takes its from Chromium's and enlarges it with realloc.
static bool chromiums(const void *p) { return p && chromium_zone && chromium_zone->size(chromium_zone, p); }
EX void Zree(void *p) { if (chromiums(p)) chromium_zone->free(chromium_zone, p); else free(p); }
EX void *Zealloc(void *p, size_t size) { return chromiums(p) ? chromium_zone->realloc(chromium_zone, p, size) : realloc(p, size); }
EX size_t Zalloc_size(const void *p) { return chromiums(p) ? chromium_zone->size(chromium_zone, p) : malloc_size(p); }
// The Mac's audio device functions exist inside iOS, but using them starts an audio server in the app, and iOS ends the app for it.
// MacAudio.m answers those that ask about devices.
#define NO_AUDIO_DEVICES(name) EX int32_t name(void) { return 0x77686F3F; }  // 'who?': unknown property
NO_AUDIO_DEVICES(ZudioDeviceCreateIOProcID) NO_AUDIO_DEVICES(ZudioDeviceDestroyIOProcID)
NO_AUDIO_DEVICES(ZudioDeviceStart) NO_AUDIO_DEVICES(ZudioDeviceStop) NO_AUDIO_DEVICES(ZudioHardwareCreateAggregateDevice)
NO_AUDIO_DEVICES(ZudioHardwareAddPropertyListener) NO_AUDIO_DEVICES(ZudioHardwareRemovePropertyListener)
NO_AUDIO_DEVICES(ZudioHardwareDestroyAggregateDevice) NO_AUDIO_DEVICES(ZudioDeviceDuck)
