#define _GNU_SOURCE
#include <errno.h>
#include <pthread.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/epoll.h>
#include <sys/eventfd.h>
#include <sys/inotify.h>
#include <sys/mman.h>
#include <sys/prctl.h>
#include <sys/sem.h>
#include <sys/shm.h>
#include <sys/socket.h>
#include <sys/syscall.h>
#include <sys/timerfd.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

#define T(name, expr) do { errno = 0; long r = (long)(expr); \
    printf("%-22s %s (%ld%s%s)\n", name, r >= 0 ? "ok" : "FAIL", r, r < 0 ? " " : "", r < 0 ? strerror(errno) : ""); fflush(stdout); } while (0)

static void child_test(const char *name, void (*fn)(void)) {
    fflush(stdout);
    pid_t p = fork();
    if (!p) { fn(); _exit(0); }
    int st = 0; waitpid(p, &st, 0);
    if (WIFSIGNALED(st)) printf("%-22s FAIL signal %d (%s)\n", name, WTERMSIG(st), strsignal(WTERMSIG(st)));
    else printf("%-22s ok\n", name);
}
__attribute__((target("arch=armv8.1-a"))) static void lse(void) {
    uint64_t v = 1, a = 2, o; asm volatile(".arch armv8.1-a\nldaddal %1, %0, [%2]" : "=&r"(o) : "r"(a), "r"(&v) : "memory");
    if (v != 3 || o != 1) _exit(1);
    uint64_t c[2] __attribute__((aligned(16))) = {1, 2};
    register uint64_t x0 asm("x0") = 1, x1 asm("x1") = 2, x2 asm("x2") = 5, x3 asm("x3") = 6;
    asm volatile("caspal x0, x1, x2, x3, [%4]" : "+r"(x0), "+r"(x1) : "r"(x2), "r"(x3), "r"(c) : "memory");
    if (c[0] != 5) _exit(1);
}
static void crc(void) { uint32_t r; asm volatile(".arch armv8.1-a+crc\ncrc32cw %w0, %w1, %w2" : "=r"(r) : "r"(1), "r"(2)); }
static void sha(void) { asm volatile(".arch armv8-a+crypto\nsha256su0 v0.4s, v1.4s\naese v0.16b, v1.16b\npmull v0.1q, v1.1d, v2.1d" ::: "v0"); }
static void lrcpc(void) { uint64_t v = 1, r; asm volatile(".arch armv8.3-a\nldapr %0, [%1]" : "=r"(r) : "r"(&v)); }
static void *thr(void *p) { __atomic_fetch_add((int *)p, 1, __ATOMIC_SEQ_CST); return 0; }

int main(void) {
    child_test("LSE atomics", lse); child_test("CRC32", crc); child_test("SHA/AES/PMULL", sha); child_test("LDAPR", lrcpc);
    T("semget", semget(IPC_PRIVATE, 1, 0600 | IPC_CREAT));
    int id = shmget(IPC_PRIVATE, 4096, 0600 | IPC_CREAT); T("shmget", id); T("shmat", shmat(id, 0, 0));
    int fd = memfd_create("x", MFD_CLOEXEC | MFD_ALLOW_SEALING); T("memfd_create", fd); T("ftruncate memfd", ftruncate(fd, 1 << 20));
    T("memfd seal", syscall(SYS_fcntl, fd, 1033, 2));
    void *m = mmap(0, 1 << 20, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0); T("mmap shared", m);
    T("epoll", epoll_create1(0)); T("eventfd", eventfd(0, 0)); T("timerfd", timerfd_create(CLOCK_MONOTONIC, 0));
    T("inotify", inotify_init1(0)); int sv[2]; T("socketpair seqpacket", socketpair(AF_UNIX, SOCK_SEQPACKET, 0, sv));
    T("reserve 8 GB", mmap(0, 8UL << 30, PROT_NONE, MAP_PRIVATE | MAP_ANONYMOUS | MAP_NORESERVE, -1, 0));
    T("reserve 64 GB", mmap(0, 64UL << 30, PROT_NONE, MAP_PRIVATE | MAP_ANONYMOUS | MAP_NORESERVE, -1, 0));
    T("rwx mapping", mmap(0, 65536, 7, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0));
    T("no_new_privs", prctl(PR_SET_NO_NEW_PRIVS, 1, 0, 0, 0)); T("membarrier", syscall(SYS_membarrier, 0, 0, 0));
    T("getrandom", syscall(SYS_getrandom, &id, 4, 0)); T("statx", syscall(SYS_statx, -100, "/", 0, 0xfff, (char[256]){0}));
    T("pidfd_open", syscall(434, getpid(), 0)); T("clone3", syscall(435, 0, 0)); T("userfaultfd", syscall(282, 0));
    pthread_t t[200]; int n = 0, made = 0; for (; made < 200 && !pthread_create(&t[made], 0, thr, &n); made++);
    for (int i = 0; i < made; i++) pthread_join(t[i], 0); printf("%-22s %d created, %d ran\n", "200 threads", made, n);
    struct timespec a, b; clock_gettime(CLOCK_MONOTONIC, &a); double x = 1; uint64_t h = 1;
    for (long i = 0; i < 200000000; i++) { h = h * 6364136223846793005UL + 1; x += (double)(h >> 40) * 1e-9; }
    clock_gettime(CLOCK_MONOTONIC, &b); printf("200M loop: %.2f s (%g)\n", b.tv_sec - a.tv_sec + (b.tv_nsec - a.tv_nsec) / 1e9, x);
    return 0;
}
