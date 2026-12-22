// Plays the part of Valve's "Steam Helper" (Chromium) process: talks to chromehtml.dylib over its own shared-memory
// streams and hands every message to hosthtml.js, which runs Steam's pages in WKWebView.
#import <Foundation/Foundation.h>
#include "HtmlHost.h"
#include <dlfcn.h>
#include <mutex>
#include <string>
#include <thread>
#include <unistd.h>
#include <vector>

extern "C" void probe_log(const char *fmt, ...);

// Offsets in chromehtml.dylib of client 1797451042 (arm64): the CSharedMemStream functions Valve's side uses too.
enum { STREAM_CTOR = 0x532f0, STREAM_GET = 0x535f4, STREAM_PUT = 0x53a54, STREAM_WAIT = 0x539d8 };
enum { STREAM_SIZE = 352, STREAM_READY = 328 };
enum { OPEN_OR_CREATE = 0, CREATE = 1 };

typedef void (*CtorFn)(void *, const char *, uint32_t size, uint32_t timeout, uint32_t chunk, int mode);
typedef uint32_t (*MoveFn)(void *, void *, uint32_t);
static CtorFn stream_ctor;
static MoveFn stream_get, stream_put;
static bool (*stream_wait)(void *, bool forever, uint32_t timeout);

static void *open_stream(const char *name, uint32_t size, uint32_t timeout, int mode) {
    char *s = (char *)calloc(1, STREAM_SIZE);
    stream_ctor(s, name, size, timeout, 0, mode);
    if (!s[STREAM_READY]) { probe_log("host: stream %s did not open", name); return NULL; }
    return s;
}
static bool read_all(void *s, void *buf, uint32_t n) {
    char *p = (char *)buf;
    while (n) {
        if (!stream_wait(s, true, 0)) continue;
        uint32_t got = stream_get(s, p, n);
        if (got > n) return false;
        p += got; n -= got;
    }
    return true;
}

static void (^on_message)(int, uint32_t, NSData *);
static std::mutex send_lock;
static void *to_steam;

void html_host_send(int cmd, uint32_t browser, NSData *body) {
    std::lock_guard<std::mutex> hold(send_lock);
    if (!to_steam) return;
    uint32_t head[3] = {(uint32_t)body.length, (uint32_t)cmd, browser};
    std::vector<char> m(sizeof head + body.length);
    memcpy(m.data(), head, sizeof head);
    memcpy(m.data() + sizeof head, body.bytes, body.length);
    uint32_t put = stream_put(to_steam, m.data(), (uint32_t)m.size());
    if (put != m.size()) probe_log("host: only %u of %zu bytes sent", put, m.size());
}

static void read_loop(void *from) {
    for (;;) {
        uint32_t size, head[2];
        read_all(from, &size, 4);
        read_all(from, head, 8);
        if (size > 128u << 20) { probe_log("host: bad message size %u, stopping", size); return; }
        NSMutableData *d = [NSMutableData dataWithLength:size];
        read_all(from, d.mutableBytes, size);
        on_message((int)head[0], head[1], d);
    }
}

static void run(void) {
    char name[128];
    snprintf(name, sizeof name, "SteamChrome_MasterStream_uid%d_spid%u", getuid(), getpid());
    void *master = open_stream(name, 8192, 500, CREATE);
    if (!master) return;
    probe_log("host: waiting for Steam");
    for (int n = 0;; n++) {
        struct { uint32_t cmd, version, pid; char reply[64]; } hello;
        static_assert(sizeof hello == 76, "layout");
        read_all(master, &hello, sizeof hello);
        hello.reply[63] = 0;
        probe_log("host: Steam connected (%u, %u)", hello.cmd, hello.version);
        struct { uint32_t cmd, pid; char stream[64]; } answer = {2, (uint32_t)getpid(), {0}};
        static_assert(sizeof answer == 72, "layout");
        snprintf(answer.stream, sizeof answer.stream, "SteamChrome_%u_%d", getpid(), n);
        std::string base = answer.stream;
        void *out = open_stream((base + "_server").c_str(), 26214400, 1000, OPEN_OR_CREATE);
        void *in = open_stream((base + "_client").c_str(), 26214400, 1000, OPEN_OR_CREATE);
        void *reply = open_stream(hello.reply, 8192, 500, OPEN_OR_CREATE);
        if (!out || !in || !reply) return;
        { std::lock_guard<std::mutex> hold(send_lock); to_steam = out; }
        stream_put(reply, &answer, sizeof answer);
        std::thread(read_loop, in).detach();
    }
}

bool html_host_start(void *chromehtml, void (^handler)(int, uint32_t, NSData *)) {
    Dl_info i;
    void *f = dlsym(chromehtml, "CreateInterface");
    if (!f || !dladdr(f, &i)) return false;
    char *base = (char *)i.dli_fbase;
    stream_ctor = (CtorFn)(base + STREAM_CTOR);
    stream_get = (MoveFn)(base + STREAM_GET);
    stream_put = (MoveFn)(base + STREAM_PUT);
    stream_wait = (bool (*)(void *, bool, uint32_t))(base + STREAM_WAIT);
    on_message = [handler copy];
    std::thread(run).detach();
    return true;
}
