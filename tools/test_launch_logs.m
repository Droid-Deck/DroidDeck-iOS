// SPDX-License-Identifier: GPL-3.0-only
// Link with app/MacIpc.m on the iOS simulator. Never issue a real launch.
#include <TargetConditionals.h>
#if !TARGET_OS_SIMULATOR
#error This regression belongs on the simulator
#endif
#include <errno.h>
#include <stdbool.h>
#include <stdlib.h>
#include <stdarg.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>
extern int Zystem(const char *);
extern FILE *Zopen(const char *, const char *);
extern int Zxecv(const char *, char *const []);
extern int Zxecvp(const char *, char *const []);
extern int Zosix_spawn(pid_t *, const char *, const void *, const void *, char *const [], char *const []);
extern int ZreateSimpleProcess(char *const [], int, char *const [], const char *);
extern void (*helper_start)(char *const []);
bool game_run(char *const args[], char *const env[], const char *folder, void (*over)(int)) { abort(); }
static unsigned lines, leaked, forwarded;
void probe_log(const char *fmt, ...) {
    char text[2048];
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(text, sizeof text, fmt, ap);
    va_end(ap);
    ++lines;
    if (strstr(text, "FIXTURE_")) ++leaked;
}
static void helper(char *const args[]) {
    if (args[1] && !strcmp(args[1], "FIXTURE_argument") && !args[2]) ++forwarded;
}
#define CHECK(x) do { errno = 0; unsigned before = lines; if (!(x) || errno != EPERM || lines == before) return __LINE__; } while (0)
int main(void) {
    char *args[] = {"FIXTURE_program", "FIXTURE_argument", NULL};
    char *env[] = {"SteamAppId=FIXTURE_id", "STEAM_COMPAT_CONFIG=FIXTURE_value", NULL};
    char cmd[] = "FIXTURE_command";
    CHECK(Zystem(cmd) == -1);
    CHECK(Zopen(cmd, "r") == NULL);
    CHECK(Zxecv(args[0], args) == -1);
    CHECK(Zxecvp(args[0], args) == -1);
    CHECK(Zosix_spawn(NULL, args[0], NULL, NULL, args, env) == EPERM);
    CHECK(ZreateSimpleProcess(args, 8, env, "FIXTURE_folder") == 0);
    CHECK(ZreateSimpleProcess((void *)cmd, 0, env, "FIXTURE_folder") == 0);
    helper_start = helper;
    args[0] = "Steam Helper";
    if (ZreateSimpleProcess(args, 8, env, "FIXTURE_folder") != getpid() || forwarded != 1) return 2;
    printf("denials=7 helper=%u messages=%u with_marker=%u\n", forwarded, lines, leaked);
    return leaked != 0;
}
