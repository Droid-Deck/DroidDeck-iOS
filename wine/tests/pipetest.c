// A program and its helper talking over a named pipe with overlapped reads and writes, as Windows Installer's .NET actions do.
// Built by build.sh here (32-bit and 64-bit); prints "ok" or "FAILED".
#include <windows.h>
#include <stdio.h>

#define ROUNDS 20

static HANDLE event;

static DWORD transfer(HANDLE pipe, int writing, void *data, DWORD size) {
    DWORD total = 0;
    while (total < size) {
        OVERLAPPED over = {0};
        DWORD done = 0, error = 0;
        over.hEvent = event;
        ResetEvent(event);
        BOOL at_once = writing ? WriteFile(pipe, (char *)data + total, size - total, &done, &over)
                               : ReadFile(pipe, (char *)data + total, size - total, &done, &over);
        if (!at_once) {
            error = GetLastError();
            if (error != ERROR_IO_PENDING) return error;
            if (WaitForSingleObject(event, 10000) != WAIT_OBJECT_0) return WAIT_TIMEOUT;
            if (!GetOverlappedResult(pipe, &over, &done, FALSE)) {
                DWORD first = GetLastError();
                ULONG_PTR status = over.Internal;
                Sleep(300);
                printf("pipetest: %s early: error %lu, status %llx, 300 ms later %llx (%llu bytes), event %lu\n", writing ? "write" : "read", first,
                       (unsigned long long)status, (unsigned long long)over.Internal, (unsigned long long)over.InternalHigh, WaitForSingleObject(event, 0));
                return first;
            }
        }
        if (!done) return ERROR_NO_DATA;
        total += done;
    }
    return 0;
}

static int client(const char *name) {
    HANDLE pipe = CreateFileA(name, GENERIC_READ | GENERIC_WRITE, 0, NULL, OPEN_EXISTING, FILE_FLAG_OVERLAPPED, NULL);
    if (pipe == INVALID_HANDLE_VALUE) {
        printf("pipetest: client could not connect (%lu)\n", GetLastError());
        return 1;
    }
    for (DWORD i = 0; i < ROUNDS; i++) {
        DWORD reply = 0, error = transfer(pipe, 1, &i, sizeof i);
        if (!error) error = transfer(pipe, 0, &reply, sizeof reply);
        if (error || reply != i + 1) {
            printf("pipetest: client round %lu FAILED (error %lu, reply %lu)\n", i, error, reply);
            return 1;
        }
    }
    printf("pipetest: client ok\n");
    return 0;
}

int main(int argc, char **argv) {
    setvbuf(stdout, NULL, _IONBF, 0);
    event = CreateEventA(NULL, TRUE, FALSE, NULL);
    if (argc > 2) return client(argv[2]);

    char name[64], self[MAX_PATH], line[MAX_PATH + 96];
    snprintf(name, sizeof name, "\\\\.\\pipe\\pipetest-%lu", GetCurrentProcessId());
    HANDLE pipe = CreateNamedPipeA(name, PIPE_ACCESS_DUPLEX | FILE_FLAG_OVERLAPPED | FILE_FLAG_FIRST_PIPE_INSTANCE,
                                   PIPE_TYPE_BYTE | PIPE_READMODE_BYTE, 1, 1024, 1024, 0, NULL);
    OVERLAPPED connecting = {0};
    connecting.hEvent = CreateEventA(NULL, TRUE, FALSE, NULL);
    BOOL connected = ConnectNamedPipe(pipe, &connecting);
    DWORD waiting = connected ? 0 : GetLastError();
    printf("pipetest: %u-bit, waiting for the client (%lu)\n", (unsigned)sizeof(void *) * 8, waiting);

    GetModuleFileNameA(NULL, self, sizeof self);
    snprintf(line, sizeof line, "\"%s\" client %s", self, name);
    STARTUPINFOA start = {sizeof start};
    PROCESS_INFORMATION child = {0};
    if (!CreateProcessA(self, line, NULL, NULL, FALSE, 0, NULL, NULL, &start, &child)) {
        printf("pipetest: could not start the client (%lu) FAILED\n", GetLastError());
        return 1;
    }

    DWORD unused, error = 0;
    if (!connected && waiting != ERROR_PIPE_CONNECTED) {
        if (WaitForSingleObject(connecting.hEvent, 15000) != WAIT_OBJECT_0) error = WAIT_TIMEOUT;
        else if (!GetOverlappedResult(pipe, &connecting, &unused, FALSE)) error = GetLastError();
    }
    DWORD round = 0;
    while (!error && round < ROUNDS) {
        DWORD value = 0;
        error = transfer(pipe, 0, &value, sizeof value);
        value++;
        if (!error) error = transfer(pipe, 1, &value, sizeof value);
        if (!error) round++;
    }
    DWORD code = 1;
    WaitForSingleObject(child.hProcess, 15000);
    GetExitCodeProcess(child.hProcess, &code);
    printf("pipetest: server %s (round %lu, error %lu), client exit %lu\n", !error && !code ? "ok" : "FAILED", round, error, code);
    printf("pipetest: done\n");
    return error || code;
}
