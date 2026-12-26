// Ends the threads of a Windows program that was killed. On Linux its process goes away with them. Here the program's threads are the app's
// own, and one that ends while it holds a lock of the system's would stop Steam too. So the server's SIGQUIT is repeated until the thread
// is in Windows code or in a plain wait, which is where Wine's handler (changes.py) lets it end.
#include <mach/mach.h>
#include <pthread.h>
#include <signal.h>
#include <stdbool.h>
#include <stdlib.h>
#include <unistd.h>

extern void (*note)(const char *fmt, ...);  // Windows.m
extern void session_stop_loop(pthread_t thread);  // Session.m
enum { ROOM = 512, PATIENCE = 100 };
static struct { volatile unsigned id; mach_port_t port; pthread_t thread; int tries; } killed[ROOM];
static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_key_t waiting;
static bool running;
__attribute__((constructor)) static void make_key(void) { pthread_key_create(&waiting, NULL); }

// Some threads reach these waits with the server's signal blocked (seen in those of Windows services), and would never hear that they were killed.
void in_plain_wait(int yes) {
    static const char blocked;
    sigset_t quit, now;
    sigemptyset(&quit);
    sigaddset(&quit, SIGQUIT);
    if (!yes) {
        bool was = pthread_getspecific(waiting) == &blocked;
        pthread_setspecific(waiting, NULL);
        if (was) pthread_sigmask(SIG_BLOCK, &quit, NULL);
        return;
    }
    pthread_sigmask(SIG_SETMASK, NULL, &now);
    bool was = sigismember(&now, SIGQUIT);
    pthread_setspecific(waiting, was ? &blocked : (const void *)&waiting);
    if (was) pthread_sigmask(SIG_UNBLOCK, &quit, NULL);
}
// For the handler. inside: the thread is in Wine's or the system's code
int may_end_here(unsigned id, int inside) {
    bool found = false;
    for (int i = 0; i < ROOM && !found; i++) found = id && killed[i].id == id;
    return found && (!inside || pthread_getspecific(waiting));
}
// Where a thread is, as places in this library (stacks.py knows their names)
extern const char __dso_handle;
void thread_where(const char *what, unsigned id, mach_port_t port) {
    arm_thread_state64_t t;
    mach_msg_type_number_t n = ARM_THREAD_STATE64_COUNT;
    char text[400];
    int at = 0;
    kern_return_t bad = thread_get_state(port, ARM_THREAD_STATE64, (thread_state_t)&t, &n);
    if (bad) { note("windows: thread %04x %s (%d)", id, what, bad); return; }
    uint64_t frame = t.__fp, pair[2] = {0, t.__lr};
    vm_size_t size;
    for (int i = 0; i < 16; i++) {
        at += snprintf(text + at, sizeof text - at, " %llx", (pair[1] & 0xFFFFFFFFFF) - (uint64_t)&__dso_handle);
        if (vm_read_overwrite(mach_task_self(), frame, 16, (vm_address_t)pair, &size) || pair[0] <= frame) break;
        frame = pair[0];
    }
    note("windows: thread %04x %s:%s", id, what, text);
}
// One that the system stopped for a mistake (changes.py)
void thread_trapped(mach_port_t port) { thread_where("was stopped by the system", port, port); }
// Before the app's own signal handlers are put back: a later SIGQUIT would end the app.
void stop_ending_threads(void) {
    pthread_mutex_lock(&lock);
    for (int i = 0; i < ROOM; i++) {
        if (killed[i].id && pthread_from_mach_thread_np(killed[i].port) == killed[i].thread) thread_where("is still there", killed[i].id, killed[i].port);
        killed[i].id = 0;
    }
    pthread_mutex_unlock(&lock);
}

// A thread that the program had suspended does not even get to the handler.
static void go_on(mach_port_t port) {
    struct thread_basic_info i;
    mach_msg_type_number_t n = THREAD_BASIC_INFO_COUNT;
    if (thread_info(port, THREAD_BASIC_INFO, (thread_info_t)&i, &n)) return;
    for (; i.suspend_count > 0; i.suspend_count--) thread_resume(port);
}
static void *repeat(void *unused) {
    pthread_setname_np("killed threads");
    int rounds = 0;
    for (;;) {
        int n = 0;
        pthread_mutex_lock(&lock);
        for (int i = 0; i < ROOM; i++) {
            if (!killed[i].id) continue;
            if (pthread_from_mach_thread_np(killed[i].port) != killed[i].thread || ++killed[i].tries > PATIENCE) {
                if (killed[i].tries > PATIENCE && note) note("windows: thread %04x did not end", killed[i].id);
                killed[i].id = 0;
                continue;
            }
            if (killed[i].tries > 10) go_on(killed[i].port);
            session_stop_loop(killed[i].thread);
            if (pthread_kill(killed[i].thread, SIGQUIT)) { killed[i].id = 0; continue; }  // ended, but nothing has joined it
            n++;
        }
        if (!n) running = false;
        pthread_mutex_unlock(&lock);
        if (!n) return NULL;
        usleep(rounds++ < 20 ? 5000 : 100000);  // often enough to be quick, seldom enough for the threads to get on
    }
}
// Called by the server for a thread that it killed.
void end_killed_thread(unsigned id, unsigned port) {
    pthread_t t = pthread_from_mach_thread_np(port), helper;
    if (!t) return;
    pthread_mutex_lock(&lock);
    for (int i = 0; i < ROOM; i++) {
        if (killed[i].id) continue;
        killed[i].port = port; killed[i].thread = t; killed[i].tries = 0;
        killed[i].id = id;
        break;
    }
    if (!running && !pthread_create(&helper, NULL, repeat, NULL)) { running = true; pthread_detach(helper); }
    pthread_mutex_unlock(&lock);
}
