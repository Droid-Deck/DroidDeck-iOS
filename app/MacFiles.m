// A Mac's disk takes "Game.exe" and "game.exe" for the same file, an iPhone's does not. Games rely on it: their files, the names that Steam starts them by
// and the folders that two of their downloads share are often written differently. ValveLoad.m leads the file functions of Valve's libraries here, by
// names that begin with Y. Only the folder with the games is looked at.
#import <Foundation/Foundation.h>
#include <copyfile.h>
#include <dirent.h>
#include <fcntl.h>
#include <sys/mount.h>
#include <sys/stat.h>
#include <sys/xattr.h>
#include <unistd.h>
#include <utime.h>

#define EX __attribute__((visibility("default")))
typedef char Path[PATH_MAX];

// The path as it is on the disk. What is not there keeps the name it was given, in the folder that is there.
static const char *found(const char *path, char *to) {
    const char *games = path && *path == '/' ? strstr(path, "/steamapps/") : NULL;
    struct stat s;
    int before = errno;
    if (!games || strlen(path) >= PATH_MAX || !lstat(path, &s)) { errno = before; return path; }
    size_t end = games + strlen("/steamapps") - path;
    memcpy(to, path, end);
    to[end] = 0;
    for (const char *at = path + end; *at;) {
        while (*at == '/') at++;
        size_t n = strcspn(at, "/");
        if (!n) break;
        to[end] = '/';
        memcpy(to + end + 1, at, n);
        to[end + 1 + n] = 0;
        if (lstat(to, &s)) {
            to[end] = 0;
            DIR *d = opendir(to);
            to[end] = '/';
            bool some = false;
            for (struct dirent *e; d && !some && (e = readdir(d));)
                if (e->d_namlen == n && !strncasecmp(e->d_name, at, n)) { memcpy(to + end + 1, e->d_name, n); some = true; }
            if (d) closedir(d);
            if (!some) { strcpy(to + end + 1, at); break; }
        }
        end += 1 + n;
        at += n;
    }
    errno = before;
    return to;
}

EX int Ypen(const char *path, int flags, ...) {
    va_list more;
    va_start(more, flags);
    int mode = flags & O_CREAT ? va_arg(more, int) : 0;
    va_end(more);
    Path p;
    return open(found(path, p), flags, mode);
}
EX int Ypenat(int folder, const char *path, int flags, ...) {
    va_list more;
    va_start(more, flags);
    int mode = flags & O_CREAT ? va_arg(more, int) : 0;
    va_end(more);
    Path p;
    return openat(folder, found(path, p), flags, mode);
}
EX FILE *Yopen(const char *path, const char *how) { Path p; return fopen(found(path, p), how); }
EX DIR *Ypendir(const char *path) { Path p; return opendir(found(path, p)); }
EX int Ycandir(const char *path, struct dirent ***list, int (*want)(const struct dirent *), int (*order)(const struct dirent **, const struct dirent **)) { Path p; return scandir(found(path, p), list, want, order); }
EX int Ytat(const char *path, struct stat *s) { Path p; return stat(found(path, p), s); }
EX int Ystat(const char *path, struct stat *s) { Path p; return lstat(found(path, p), s); }
EX int Ytatfs(const char *path, struct statfs *s) { Path p; return statfs(found(path, p), s); }
EX int Yccess(const char *path, int mode) { Path p; return access(found(path, p), mode); }
EX int Yhdir(const char *path) { Path p; return chdir(found(path, p)); }
EX int Yhmod(const char *path, mode_t mode) { Path p; return chmod(found(path, p), mode); }
EX int Ykdir(const char *path, mode_t mode) { Path p; return mkdir(found(path, p), mode); }
EX int Ymdir(const char *path) { Path p; return rmdir(found(path, p)); }
EX int Yemove(const char *path) { Path p; return remove(found(path, p)); }
EX int Ynlink(const char *path) { Path p; return unlink(found(path, p)); }
EX int Ytime(const char *path, const struct utimbuf *t) { Path p; return utime(found(path, p), t); }
EX ssize_t Yeadlink(const char *path, char *to, size_t size) { Path p; return readlink(found(path, p), to, size); }
EX int Yink(const char *from, const char *path) { Path a, b; return link(found(from, a), found(path, b)); }
EX int Yymlink(const char *text, const char *path) { Path p; return symlink(text, found(path, p)); }
EX int Yopyfile(const char *from, const char *to, copyfile_state_t state, copyfile_flags_t flags) { Path a, b; return copyfile(found(from, a), found(to, b), state, flags); }
EX ssize_t Yetxattr(const char *path, const char *name, void *to, size_t size, uint32_t at, int options) { Path p; return getxattr(found(path, p), name, to, size, at, options); }
EX int Yemovexattr(const char *path, const char *name, int options) { Path p; return removexattr(found(path, p), name, options); }
EX char *Yealpath(const char *path, char *to) __asm("_Yealpath$DARWIN_EXTSN");
EX char *Yealpath(const char *path, char *to) { Path p; return realpath(found(path, p), to); }
// Only the letters of the name change: the new one is not looked for.
EX int Yename(const char *from, const char *to) { Path a, b; return rename(found(from, a), from && to && !strcasecmp(from, to) ? to : found(to, b)); }
