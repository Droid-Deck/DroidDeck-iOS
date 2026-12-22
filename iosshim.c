#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <sys/socket.h>
#include <sys/syscall.h>
#include <unistd.h>

/* LinuxRunner's pipe2 rejects O_DIRECT; a SEQPACKET pair keeps the same one-read-per-write packets. */
int pipe2(int fd[2], int flags) {
    if (flags & O_DIRECT) {
        int type = SOCK_SEQPACKET | (flags & O_CLOEXEC ? SOCK_CLOEXEC : 0) | (flags & O_NONBLOCK ? SOCK_NONBLOCK : 0);
        return socketpair(AF_UNIX, type, 0, fd);
    }
    return syscall(SYS_pipe2, fd, flags);
}

/* Steam runs "lsof -i TCP@127.0.0.1:<port>" to learn which process opened a local connection, and there is no
 * /proc/net/tcp here. Same approach as DroidDeck's net.c: record the owner of each loopback socket for lsof-ios. */
#include <arpa/inet.h>
#include <dlfcn.h>
#include <stdio.h>
#include <string.h>

static int loopback(const struct sockaddr *a, socklen_t n) {
    return a && n >= sizeof(struct sockaddr_in) && a->sa_family == AF_INET &&
           (ntohl(((const struct sockaddr_in *)a)->sin_addr.s_addr) >> 24) == 127;
}
static void record(int fd, unsigned peer) {
    struct sockaddr_in s; socklen_t n = sizeof s; char path[64], text[96];
    if (getsockname(fd, (struct sockaddr *)&s, &n) || s.sin_family != AF_INET || !s.sin_port) return;
    snprintf(path, sizeof path, "/tmp/iosnet/p%u", ntohs(s.sin_port));
    int out = open(path, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0644);
    if (out < 0) return;
    int len = snprintf(text, sizeof text, "%d %d %d %u\n", getpid(), getppid(), getuid(), peer);
    if (write(out, text, len) != len) { }
    close(out);
}
int connect(int fd, const struct sockaddr *addr, socklen_t len) {
    static int (*real)(int, const struct sockaddr *, socklen_t);
    if (!real) real = dlsym(RTLD_NEXT, "connect");
    int type = 0; socklen_t tl = sizeof type;
    if (loopback(addr, len) && !getsockopt(fd, SOL_SOCKET, SO_TYPE, &type, &tl) && type == SOCK_STREAM) {
        int saved = errno;
        struct sockaddr_in local; socklen_t ln = sizeof local;
        if (!getsockname(fd, (struct sockaddr *)&local, &ln) && !local.sin_port) {
            memset(&local, 0, sizeof local); local.sin_family = AF_INET; local.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
            bind(fd, (struct sockaddr *)&local, sizeof local);
        }
        record(fd, ntohs(((const struct sockaddr_in *)addr)->sin_port));
        errno = saved;
    }
    return real(fd, addr, len);
}
