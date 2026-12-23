// Development only, on with Documents/leaks.txt: remembers each allocation of 4 KB or more, and one in 32 of the others, until it is freed. Logs which code
// keeps the most of what was allocated while a game ran.
#import <Foundation/Foundation.h>
#include <dlfcn.h>
#include <execinfo.h>
#include <mach/mach.h>
#include <os/lock.h>

extern void probe_log(const char *fmt, ...);
extern void (*malloc_logger)(uint32_t type, uintptr_t a, uintptr_t b, uintptr_t c, uintptr_t result, uint32_t skip);
enum { SLOTS = 1 << 17, DEPTH = 22 };
typedef struct { uintptr_t at; uint32_t size; uint32_t when; void *by[DEPTH]; } Kept;
static Kept *kept;
static uint32_t now_s;
static os_unfair_lock lock = OS_UNFAIR_LOCK_INIT;

static uint32_t mix(uintptr_t p) { return (uint32_t)((p >> 4) * 0x9E3779B97F4A7C15ull >> 32); }
enum { LARGE = 4096 };
static bool sampled(uintptr_t p) { return !(mix(p) & 31); }
static uint32_t weight(uint32_t size) { return size >= LARGE ? 1 : 32; }
static void heard(uint32_t type, uintptr_t a, uintptr_t b, uintptr_t c, uintptr_t result, uint32_t skip) {
    bool zone = type & 8, alloc = type & 2, gone = type & 4;
    uintptr_t freed = gone ? (zone ? b : a) : 0, size = alloc ? (gone ? (zone ? c : b) : (zone ? b : a)) : 0;
    if (freed) {
        os_unfair_lock_lock(&lock);
        for (uint32_t i = mix(freed) >> 5, n = 0; n < 64 && kept[i % SLOTS].at; i++, n++) if (kept[i % SLOTS].at == freed) { kept[i % SLOTS].at = 1; break; }
        os_unfair_lock_unlock(&lock);
    }
    if (alloc && result && (size >= LARGE || sampled(result))) {
        Kept k = {result, (uint32_t)size, now_s};
        backtrace(k.by, DEPTH);
        os_unfair_lock_lock(&lock);
        for (uint32_t i = mix(result) >> 5, n = 0; n < 64; i++, n++) if (kept[i % SLOTS].at < 2) { kept[i % SLOTS] = k; break; }
        os_unfair_lock_unlock(&lock);
    }
}
static void where(char *out, size_t n, void *pc) {
    Dl_info i;
    if (!dladdr(pc, &i)) { snprintf(out, n, "%p", pc); return; }
    const char *f = strrchr(i.dli_fname, '/');
    snprintf(out, n, "%s+%lx(%s)", f ? f + 1 : i.dli_fname, (long)pc - (long)i.dli_fbase, i.dli_sname ?: "?");
}
static void tell(uint32_t from, uint32_t to) {  // what was allocated in this span and is still there
    Kept *copy = malloc(SLOTS * sizeof *copy);
    os_unfair_lock_lock(&lock); memcpy(copy, kept, SLOTS * sizeof *copy); os_unfair_lock_unlock(&lock);
    NSMutableDictionary *bytes = [NSMutableDictionary new], *count = [NSMutableDictionary new], *example = [NSMutableDictionary new];
    size_t all = 0;
    for (int i = 0; i < SLOTS; i++) {
        Kept *k = &copy[i];
        if (k->at < 2 || k->when < from || k->when >= to) continue;
        NSData *key = [NSData dataWithBytes:k->by + 2 length:8 * sizeof(void *)];
        bytes[key] = @([bytes[key] unsignedLongValue] + k->size * weight(k->size)); count[key] = @([count[key] intValue] + weight(k->size)); example[key] = @(i);
        all += k->size * weight(k->size);
    }
    probe_log("leaks: %zu MB allocated from %u to %u s and still there", all >> 20, from, to);
    int shown = 0;
    for (NSData *key in [bytes keysSortedByValueUsingComparator:^(id x, id y) { return [y compare:x]; }]) {
        if (shown++ == 14) break;
        Kept *k = &copy[[example[key] intValue]];
        probe_log("leaks: %lu KB in %d pieces, such as one of %u bytes:", [bytes[key] unsignedLongValue] >> 10, [count[key] intValue], k->size);
        for (int f = 2; f < DEPTH && k->by[f]; f++) { char s[300]; where(s, sizeof s, k->by[f]); probe_log("leaks:     %.200s", s); }
    }
    free(copy);
}
// Development only: Documents/sample.txt starts a look at what the busiest threads are doing.
void sample_threads(void) {
    enum { MOST = 160, SAMPLES = 60, FRAMES = 14 };
    thread_act_array_t all; mach_msg_type_number_t n;
    if (task_threads(mach_task_self(), &all, &n)) return;
    NSMutableDictionary<NSNumber *, NSCountedSet *> *seen = [NSMutableDictionary new];
    thread_t me = mach_thread_self();
    for (int k = 0; k < SAMPLES; k++) {
        for (mach_msg_type_number_t j = 0; j < n && j < MOST; j++) {
            thread_basic_info_data_t b; mach_msg_type_number_t bn = THREAD_BASIC_INFO_COUNT;
            if (all[j] == me || thread_info(all[j], THREAD_BASIC_INFO, (thread_info_t)&b, &bn) || b.cpu_usage < TH_USAGE_SCALE / 12) continue;
            void *f[FRAMES]; int c = 0;
            arm_thread_state64_t a; mach_msg_type_number_t an = ARM_THREAD_STATE64_COUNT;
            if (thread_suspend(all[j])) continue;
            if (!thread_get_state(all[j], ARM_THREAD_STATE64, (thread_state_t)&a, &an)) {
                f[c++] = (void *)a.__pc; f[c++] = (void *)a.__lr;
                uintptr_t frame[2]; vm_size_t got; vm_address_t fp = a.__fp;
                while (c < FRAMES && fp && !vm_read_overwrite(mach_task_self(), fp, 16, (vm_address_t)frame, &got) && frame[1]) { f[c++] = (void *)frame[1]; if (frame[0] <= fp) break; fp = frame[0]; }
            }
            thread_resume(all[j]);
            if (!seen[@(all[j])]) seen[@(all[j])] = [NSCountedSet new];
            [seen[@(all[j])] addObject:[NSData dataWithBytes:f length:c * sizeof *f]];
        }
        usleep(23000);
    }
    for (NSNumber *t in seen) {
        thread_extended_info_data_t e = {0}; mach_msg_type_number_t en = THREAD_EXTENDED_INFO_COUNT;
        thread_info(t.unsignedIntValue, THREAD_EXTENDED_INFO, (thread_info_t)&e, &en);
        NSCountedSet *s = seen[t];
        NSArray *top = [s.allObjects sortedArrayUsingComparator:^(id x, id y) { return [@([s countForObject:y]) compare:@([s countForObject:x])]; }];
        probe_log("sample: thread %u %s, %lu kinds of stack", t.unsignedIntValue, e.pth_name, (unsigned long)top.count);
        for (NSUInteger i = 0; i < top.count && i < 4; i++) {
            const void *const *f = [top[i] bytes]; char line[1500]; int k = 0;
            for (NSUInteger q = 0; q < [top[i] length] / 8 && k < 1300; q++) { char w[300]; where(w, sizeof w, (void *)((uintptr_t)f[q] & 0xFFFFFFFFF)); k += snprintf(line + k, sizeof line - k, " < %.110s", w); }
            probe_log("sample: %lux%s", (unsigned long)[s countForObject:top[i]], line);
        }
    }
    for (mach_msg_type_number_t j = 0; j < n; j++) mach_port_deallocate(mach_task_self(), all[j]);
    vm_deallocate(mach_task_self(), (vm_address_t)all, n * sizeof *all);
}
static uint32_t began, ended;
void leaks_game(bool starts) { if (starts) { began = now_s; ended = 0; } else ended = now_s; }
void leaks_start(void) {
    kept = calloc(SLOTS, sizeof *kept);
    dispatch_queue_t q = dispatch_queue_create("leaks", NULL);
    static dispatch_source_t t;
    t = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, q);
    dispatch_source_set_timer(t, DISPATCH_TIME_NOW, NSEC_PER_SEC, 0);
    dispatch_source_set_event_handler(t, ^{ now_s++; if (ended && now_s == ended + 8) tell(began, ended + 1); });
    dispatch_resume(t);
    malloc_logger = heard;
}
