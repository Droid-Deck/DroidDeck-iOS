// lib.rs. Every call blocks. say gets what happened, for the log.
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
enum { UNLOCK_DONE, UNLOCK_NOT_REACHED, UNLOCK_NOT_PAIRED, UNLOCK_NEEDS_IMAGE, UNLOCK_FAILED };
typedef void (*UnlockSay)(const char *);
int unlock_run(const char *address, uint16_t port, const void *pairing, size_t size, const char *images, int pid, UnlockSay say);
int unlock_check(const char *address, uint16_t port, const void *pairing, size_t size);
void *unlock_host(void (*tell)(const char *key, const char *value));
bool unlock_pair(void *host, int fd, const char *path, UnlockSay say);
