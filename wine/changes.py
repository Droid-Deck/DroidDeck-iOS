"""Changes to Madeira's sources for our app and our iPhone SDK (16.5). Runs in the container; safe to run again."""
import pathlib
import re

ROOT = pathlib.Path("/work/Madeira")
MARK = "/* droiddeck */"


def first(path, text):
    f = ROOT / path
    s = f.read_text()
    if MARK not in s[:400]:
        f.write_text(f"{MARK}\n{text}\n{s}")


first("build/wineserver/fd_ios.c", "#include <sys/types.h>\n#include <sys/socket.h>\n#include <netinet/in.h>")
first("build/ntdll-unix/server_ios.c", "#include <dispatch/dispatch.h>")
# In the kernel's own headers, which only the Mac SDK has: sys/vnode.h, sys/conf.h, and sys/mman.h from iOS 18 on.
first("wine/dlls/ntdll/unix/file.c", "#define VLNK 5\n#define D_TAPE 1\n#define D_DISK 2\n#define D_TTY 3")
first("build/ntdll-unix/virtual_ios.c", "#include <sys/mman.h>\n#ifndef MADV_ZERO\n#define MADV_ZERO 11\n#endif")
# Nettle's assembly is not detected when built here. Only the headers of this build are used; the app links the library in Madeira's repository.
f = ROOT / "build/gnutls-ios/build.sh"
f.write_text(f.read_text().replace("--enable-static --disable-shared --disable-documentation", "--enable-static --disable-shared --disable-assembler --disable-documentation"))
# Server and client are one program here, and these four are in both.
f = ROOT / "build/wineserver/build.sh"
names = "supported_machines supported_machines_count native_machine server_start_time"
s = f.read_text()
if names not in s:
    f.write_text(s.replace("COLLISIONS=(", "COLLISIONS=( " + names, 1))
# Its files are in a folder of the app's data here, not in the app (Windows.m).
f = ROOT / "build/ntdll-unix/loader_ios.c"
s = f.read_text()
if "windows_executable_path" not in s:
    f.write_text(s.replace("_NSGetExecutablePath( exe_path,", "windows_executable_path( exe_path,"))
    first("build/ntdll-unix/loader_ios.c", "#include <stdint.h>" + chr(10) + "extern int windows_executable_path( char *path, uint32_t *size );")
# Metal calls that the phone has and our SDK does not (include/newer-metal.h, include/format).
def swap(path, pairs):
    f = ROOT / path
    s = f.read_text()
    for old, new in pairs:
        if new not in s:
            assert old in s, (path, old)
            s = s.replace(old, new)
    f.write_text(s)


# FEX has the names that it has in Proton, whose registry says them.
swap("build/ntdll-unix/virtual_ios.c", [('ios_nt_name_has_basename( nt_name, "xtajit.dll" )', 'ios_nt_name_has_basename( nt_name, "libwow64fex.dll" )')])
# When translated code finds that its original has changed, FEX removes it and flushes the processor's cache through Windows. Wine reports each flush to FEX as
# a change of code, which then waited for the lock that it held itself (.NET games). As in FEX's other ways in, there are no reports while it works.
swap("FEX/Source/Windows/ARM64EC/Module.cpp", [
    ("uint64_t Start, uint64_t Length) override {\n    InvalidationTracker->InvalidateAlignedInterval(Start, Length, false);\n",
     "uint64_t Start, uint64_t Length) override {\n    auto& Busy = GetCPUArea().Area->InSyscallCallback;\n    const auto Before = Busy;\n    Busy = true;\n"
     "    InvalidationTracker->InvalidateAlignedInterval(Start, Length, false);\n    Busy = Before;\n"),
])
# The addresses for FEX's own memory in a 32-bit program. By itself it takes those that Steam's browser has.
# These are in the room that Windows.m keeps free, above the 4 GB of the program itself: the last 3 GB of the emulator's area if that is the last one, which
# are kept for this, or nothing of anybody's.
swap("build/ntdll-unix/virtual_ios.c", [
    ("return lo >= ios_fex_arena_base_unix && hi <= ios_fex_arena_end_unix;",
     "return lo >= ios_fex_arena_base_unix && hi <= ios_fex_arena_end_unix && lo < ios_fex_arena_end_unix - ios_fex_arena_tail_hold();"),
    ("static int fex_arena_request_is_own(", "static ULONG_PTR ios_fex_arena_tail_hold(void);\nstatic int fex_arena_request_is_own("),
])
# The swap space (Windows.m) has no name once it is open: it goes when the game does.
swap("build/ntdll-unix/virtual_ios.c", [("    ios_swap_fd = open( f, O_RDWR | O_CLOEXEC );\n", "    ios_swap_fd = open( f, O_RDWR | O_CLOEXEC );\n    unlink( f );\n")])
# FEX's tables have to begin with zeros. Madeira reads them all to see that; on iOS, unlike Linux, a page that is only read takes memory too: 2 to 8 MB for
# each thread of a game. Fresh pages are zeros without a look.
swap("FEX/FEXCore/include/FEXCore/Utils/AllocatorHooks.h", [
    ("inline size_t ZeroScrub(void* Base, size_t Size) {\n", "inline size_t ZeroScrub(void* Base, size_t Size) {\n#ifdef _WIN32\n  VirtualDontNeed(Base, Size);\n  return 0;\n#endif\n"),
])
swap("FEX/External/rpmalloc/rpmalloc/rpmalloc.c", [
    ("uintptr_t ios_fex_band_base = 0;", "#ifdef __arm64ec__\n#define BAND(at) 0\n#else\n#define BAND(at) at\n#endif\nuintptr_t ios_fex_band_base = BAND(0x7340000000);"),
    ("uintptr_t ios_fex_band_end = 0;", "uintptr_t ios_fex_band_end = BAND(0x73ffffffff);"),
])

# the first one each time, and the store never got done (.NET games).
swap("build/ntdll-unix/signal_arm64_ios.c", [
    ("if (split_r > 0) emulated = 1;",
     "const uintptr_t edge = (fault_addr + 0x2000) & ~(uintptr_t)0x3fff; if (split_r > 0) emulated = 1; "
     "else if (honor_guest_prot) alias_fault = ios_alias_write_is_trapped( edge ) ? edge : ios_alias_write_is_trapped( edge - 1 ) ? edge - 1 : 0;"),
])
NEWER = '#include "/ours/include/newer-metal.h"'
METAL = "dxmt/src/winemetal/unix/winemetal_unix.c"
swap(METAL, [
    ("(obj_handle_t)MTLCopyAllDevices()", "(obj_handle_t)[[NSArray alloc] initWithObjects:MTLCreateSystemDefaultDevice(), nil]"),
    ("[(id<MTLDevice>)params->handle recommendedMaxWorkingSetSize]", "[(id<NewerMTLDevice>)params->handle recommendedMaxWorkingSetSize]"),
    ("![MTLFXFrameInterpolatorDescriptor supportsDevice", "![NSClassFromString(@" + chr(34) + "MTLFXFrameInterpolatorDescriptor" + chr(34) + ") supportsDevice"),
    ("[[MTLFXFrameInterpolatorDescriptor alloc]", "[[NSClassFromString(@" + chr(34) + "MTLFXFrameInterpolatorDescriptor" + chr(34) + ") alloc]"),
])
first(METAL, NEWER)
first("madeira-d3d12/tests/native/msc_canary.mm", NEWER)
swap(METAL, [("[[MTLResidencySetDescriptor alloc]", "[[NSClassFromString(@" + chr(34) + "MTLResidencySetDescriptor" + chr(34) + ") alloc]")])
first("dxmt/src/airconv/dxbc_instructions.hpp", "#include <string>")
# Our library is loaded without sharing its names with the rest of the app, so it has to look in itself.
swap(METAL, [("dlsym(RTLD_DEFAULT", "dlsym(RTLD_SELF")])
swap("build/ntdll-unix/signal_arm64_ios.c", [("dlsym( RTLD_DEFAULT, " + chr(34) + "madeira_get_present_count", "dlsym( RTLD_SELF, " + chr(34) + "madeira_get_present_count")])
# Steam runs in the same app and has its own home folder.
for path in ("app/Madeira/WineProcessBridge.m", "app/Madeira/WineServerBridge.m"):
    swap(path, [("setenv(" + chr(34) + "HOME" + chr(34) + ", g_prefix_path, 1);", "/* HOME stays Steam's */")])
# 8 GB for Windows programs with their own Chromium, mapped over whatever is there. Here that can be Steam's memory.
swap("build/ntdll-unix/virtual_ios.c", [("if (anon_mmap_fixed( (void *)(uintptr_t)IOS_CAGE_BASE, IOS_CAGE_REAL_SIZE, PROT_NONE, 0 ) != MAP_FAILED)", "if (0 /* not next to Steam */)")])
# Valve's lsteamclient.dll (Proton), has its other half in our library (inside.sh steam).
swap("build/ntdll-unix/virtual_ios.c", [
    ("extern const void *ws2_32_unix_call_funcs[];", "extern const void *ws2_32_unix_call_funcs[];" + chr(10) + "extern const void *lsteamclient_unix_call_funcs[], *lsteamclient_unix_call_wow64_funcs[];"),
    ("} else if (match && strstr(match, " + chr(34) + "ws2_32" + chr(34) + ")) {",
     "} else if (match && strstr(match, " + chr(34) + "steamclient" + chr(34) + ")) {" + chr(10) + "            libname = " + chr(34) + "lsteamclient" + chr(34) + ";" + chr(10)
     + "            funcs64 = (const void *)lsteamclient_unix_call_funcs;" + chr(10)
     + "            funcs_wow64 = (const void *)lsteamclient_unix_call_wow64_funcs;" + chr(10)
     + "        } else if (match && strstr(match, " + chr(34) + "ws2_32" + chr(34) + ")) {"),
])
# A second name for the log. Apple's file service does not open files that have two.
swap("build/ntdll-unix/process_ios.c", [("    if (link( src, dst ) == 0)", "    if (!link)")])
# A new program's WINEDEBUG becomes the whole app's here, so it must be a copy: Wine frees its own. The empty name that this left ended the settings of the next game early,
# which then ran without Steam's and ours.
swap("build/ntdll-unix/process_ios.c", [("if (winedebug) putenv( winedebug );", 'if (winedebug) setenv( "WINEDEBUG", winedebug + sizeof("WINEDEBUG=") - 1, 1 );')])
# Valve's steam.exe ends when no other program is left, which the server says as it shuts down. This one stays, so it only says it.
IDLE = "add_timeout_user( 2 * -TICKS_PER_SEC, server_idle, NULL )"
swap("wine/server/process.c", [
    ("static void server_shutdown_timeout( void *arg )" + chr(10) + "{", "static void server_idle( void *arg )" + chr(10) + "{" + chr(10) + "    shutdown_timeout = NULL;" + chr(10)
     + "    if (shutdown_event) set_event( shutdown_event );" + chr(10) + "}" + chr(10) + "static void server_shutdown_timeout( void *arg )" + chr(10) + "{ /* and stop */"),
    ("if (!--user_processes && !shutdown_stage && master_socket_timeout != TIMEOUT_INFINITE)", "if (!--user_processes && !shutdown_stage && !shutdown_timeout)"),
    ("shutdown_timeout = add_timeout_user( master_socket_timeout, server_shutdown_timeout, NULL );", "shutdown_timeout = " + IDLE + ";"),
    ("    if (!(reply->event = alloc_handle( current->process, shutdown_event, SYNCHRONIZE, 0 )))",
     "    reset_event( shutdown_event );" + chr(10) + "    if (!(reply->event = alloc_handle( current->process, shutdown_event, SYNCHRONIZE, 0 )))"),
])
# Say which shader Metal does not take.
swap(METAL, [
    ("  params->ret_error = (obj_handle_t)err;\n  return STATUS_SUCCESS;\n}\n\nstatic NTSTATUS\n_MTLLibrary_newFunction(",
     "  params->ret_error = (obj_handle_t)err;\n  if (!params->ret_library) fprintf(stderr, \"[metal] library refused: %s\\n\", err.description.UTF8String);\n  return STATUS_SUCCESS;\n}\n\nstatic NTSTATUS\n_MTLLibrary_newFunction("),
    ("  params->ret = (obj_handle_t)[library newFunctionWithName:name];\n  [name release];",
     "  params->ret = (obj_handle_t)metal_owned([library newFunctionWithName:name]);\n  if (!params->ret) fprintf(stderr, \"[metal] no function %s in library %p with %s\\n\", name.UTF8String, library, library.functionNames.description.UTF8String);\n  [name release];"),
])
# Steam's Stop button: end the game and all that it started, but not steam.exe, which then finishes as after any game. The server stays.
# The wish holds until the next game (Windows.m): it can come before steam.exe has started the game.
STOP = """
volatile int stop_programs_wanted;
void stop_programs(void)
{
    struct process *process;
again:
    LIST_FOR_EACH_ENTRY( process, &process_list, struct process, entry )
    {
        if (process->is_system || !process->parent_id || !process->running_threads) continue;
        terminate_process( process, NULL, 1 );
        goto again;
    }
}
/* Before the server stops: services and whatever else still runs end too, or their threads would wait for it forever and no game could start after.
 * A thread that has not reported in yet would never get its answer once killed, so its program waits for a later pass, unless this is the last one. */
void end_all_programs( int last )
{
    struct process *process;
    struct thread *thread;
again:
    LIST_FOR_EACH_ENTRY( process, &process_list, struct process, entry )
    {
        int starting = 0;
        /* Not the first program: it is over, and the thread that the server still counts for it is the app's own, which waits for the server. */
        if (!process->parent_id || !process->running_threads) continue;
        LIST_FOR_EACH_ENTRY( thread, &process->thread_list, struct thread, proc_entry )
            if (thread->state != TERMINATED && thread->unix_tid == -1) starting = 1;
        if (starting && !last) continue;
        terminate_process( process, NULL, 1 );
        goto again;
    }
}
"""
f = ROOT / "wine/server/process.c"
if STOP not in f.read_text():
    f.write_text(f.read_text().split(chr(10) + "volatile int stop_programs_wanted;")[0].rstrip() + chr(10) + STOP)
swap("build/wineserver/fd_ios.c", [("            /* Check stop flag */\n", "            extern volatile int stop_programs_wanted; extern void stop_programs(void);\n            if (stop_programs_wanted) stop_programs();\n            /* Check stop flag */\n")])
# How a killed program's threads end: Killed.m.
swap("build/wineserver/mach_ios.c", [("    mach_port_t process_port = get_process_port( thread->process );\n\n    if (thread->unix_pid != -1 && process_port)",
     "    mach_port_t process_port = get_process_port( thread->process );\n    extern void end_killed_thread( unsigned id, unsigned port );\n\n"
     "    if (sig == SIGQUIT) { if (thread->unix_tid != -1) end_killed_thread( thread->id, thread->unix_tid ); return 1; }\n    if (thread->unix_pid != -1 && process_port)")])
swap("build/ntdll-unix/signal_arm64_ios.c", [("    if (!is_inside_syscall( SP_sig(context) )) user_mode_abort_thread( 0, get_syscall_frame() );\n    abort_thread(0);",
     "    extern int may_end_here( unsigned id, int inside );\n    if (!may_end_here( GetCurrentThreadId(), is_inside_syscall( SP_sig(context) ))) return;\n"
     "    if (!is_inside_syscall( SP_sig(context) )) user_mode_abort_thread( 0, get_syscall_frame() );\n    abort_thread(0);")])
for name, args, call in [("NtWaitForAlertByThreadId", "const void *address, const LARGE_INTEGER *timeout", "address, timeout"),
                         ("NtDelayExecution", "BOOLEAN alertable, const LARGE_INTEGER *timeout", "alertable, timeout")]:
    swap("wine/dlls/ntdll/unix/sync.c", [("NTSTATUS WINAPI %s( %s )\n{" % (name, args),
         "static NTSTATUS plain_%s( %s );\nextern void in_plain_wait( int yes );\nNTSTATUS WINAPI %s( %s )\n{\n    NTSTATUS status;\n    in_plain_wait( 1 );\n"
         "    status = plain_%s( %s );\n    in_plain_wait( 0 );\n    return status;\n}\nstatic NTSTATUS plain_%s( %s )\n{" % (name, args, name, args, name, call, name, args))])
# The thread that paces a program's sound only sleeps once nothing plays any more
swap("build/ntdll-unix/audio_null_ios.c", [
    ("static NTSTATUS ios_timer_loop(void *args) {\n", "extern void in_plain_wait( int yes );\nstatic NTSTATUS ios_timer_loop(void *args) {\n"),
    ("            usleep(10000); /* device period, 10 ms */\n", "            in_plain_wait( 1 );\n            usleep(10000); /* device period, 10 ms */\n            in_plain_wait( 0 );\n"),
    ("        mach_wait_until(deadline);\n        t = mach_absolute_time();\n", "        in_plain_wait( 1 );\n        mach_wait_until(deadline);\n        in_plain_wait( 0 );\n        t = mach_absolute_time();\n"),
])
# The helpers that Madeira starts end with the program: Session.m.
HELPER = "extern void session_helper( void ); extern int session_over( void ), session_sleep( unsigned us );"
SIGNALS = "build/ntdll-unix/signal_arm64_ios.c"
swap(SIGNALS, [("                    /* ml565: is this malloc trap OUT OF MEMORY,",
     "                    { extern void thread_trapped( mach_port_t port ); thread_trapped( thread ); }\n                    /* ml565: is this malloc trap OUT OF MEMORY,")])
swap(SIGNALS, [
    ("static void *ios_stale_va_scanner( void *arg )\n{\n", HELPER + "\nstatic void *ios_stale_va_scanner( void *arg )\n{\n    session_helper();\n"),
    ("        usleep( 100000 );\n        while (ios_stale_va_head", "        if (session_sleep( 100000 )) return NULL;\n        while (ios_stale_va_head"),
    ("static void *ios_mach_exception_thread( void *arg )\n{\n",
     "void ios_end_exception_port( void )\n{\n    if (ios_exc_port) mach_port_mod_refs( mach_task_self(), ios_exc_port, MACH_PORT_RIGHT_RECEIVE, -1 );\n    ios_exc_port = MACH_PORT_NULL;\n}\n"
     "static void *ios_mach_exception_thread( void *arg )\n{\n    session_helper();\n"),
    ("        if (kr != KERN_SUCCESS) continue;\n\n        ios_exc_request_t *req", "        if (kr != KERN_SUCCESS) { if (session_over()) return NULL; continue; }\n\n        ios_exc_request_t *req"),
])
swap("build/ntdll-unix/virtual_ios.c", [
    ("static void *ios_pool_warmer_thread( void *arg )\n{\n", HELPER + "\nstatic void *ios_pool_warmer_thread( void *arg )\n{\n    session_helper();\n"),
    ("                usleep( 250000 );\n                continue;", "                if (session_sleep( 250000 )) return NULL;\n                continue;"),
    ("            usleep( (ios_fast_footprint || ios_last_footprint_mb >= 2400) ? 250000 : 2000000 );", "            if (session_sleep( (ios_fast_footprint || ios_last_footprint_mb >= 2400) ? 250000 : 2000000 )) return NULL;"),
    ("static void *ios_swap_punch_thread( void *arg )\n{\n", "static void *ios_swap_punch_thread( void *arg )\n{\n    session_helper();\n"),
    ("        while (!ios_swap_pq_n) pthread_cond_wait( &ios_swap_pq_cond, &ios_swap_pq_lock );\n",
     "        while (!ios_swap_pq_n)\n        {\n            pthread_mutex_unlock( &ios_swap_pq_lock );\n            if (session_sleep( 100000 )) return NULL;\n            pthread_mutex_lock( &ios_swap_pq_lock );\n        }\n"),
])
swap("app/Madeira/Winios/Winios.m", [("void winios_freeze_watch_start(void) {\n", "void winios_freeze_watch_start(void) {\n    return;  // only measures\n")])
swap(METAL, [("    CFRunLoopAddSource(q->runloop_ref, source, kCFRunLoopCommonModes);\n    CFRunLoopRun();", "    CFRunLoopAddSource(q->runloop_ref, source, kCFRunLoopCommonModes);\n    extern void session_run_loop(void);\n    session_run_loop();")])
# Every Metal object that DXMT gets to own is counted, for the end of the program: Session.m.
def owned(text):
    out, at = [], 0
    for m in re.finditer(r"\(obj_handle_t\)(?=(\[)|(?:buffer|sampler|ret|t|b);)", text):
        if m.end() < at:
            continue
        end, depth = m.end(), 0
        if m[1]:  # a whole [object newSomething...]
            while True:
                depth += {"[": 1, "]": -1}.get(text[end], 0)
                end += 1
                if not depth:
                    break
            top, depth = "", 0
            for c in text[m.end() + 1:end - 1]:  # without what is inside other brackets
                depth += {"[": 1, "(": 1, "{": 1, "]": -1, ")": -1, "}": -1}.get(c, 0)
                top += " " if depth or c in "])}" else c
            if not re.match(r"\s*[\w.>-]*\s+new[A-Z]", top):
                continue
        else:
            end = text.index(";", end)
        out += [text[at:m.end()], "metal_owned(", text[m.end():end], ")"]
        at = end
    return "".join(out + [text[at:]])


f = ROOT / METAL
text = f.read_text()
if "extern void *metal_owned" not in text:
    for a, b in [("  [*obj retain];\n  return STATUS_SUCCESS;", "  [*obj retain];\n  metal_owned(*obj);\n  return STATUS_SUCCESS;"),
                 ("  [*obj release];\n  return STATUS_SUCCESS;", "  metal_released(*obj);\n  [*obj release];\n  return STATUS_SUCCESS;"),
                 ("static NTSTATUS\n_NSObject_retain(", "extern void *metal_owned(void *o); extern void metal_released(void *o);  // Session.m\nstatic NTSTATUS\n_NSObject_retain(")]:
        assert text.count(a) == 1, (text.count(a), a)
        text = text.replace(a, b)
if f.read_text() != owned(text):
    f.write_text(owned(text))
# So are its files of translated shaders, and the shaders themselves.
swap("dxmt/src/winemetal/unix/cache.c", [("int\n_CacheReader_alloc_init(void *obj) {", "extern void *metal_owned(void *o);  // Session.m\nint\n_CacheReader_alloc_init(void *obj) {")] + [
    ("(obj_handle_t)[[Cache%s alloc] initWithPath:path version:params->version];" % n, "(obj_handle_t)metal_owned([[Cache%s alloc] initWithPath:path version:params->version]);" % n) for n in ("Reader", "Writer")])
swap(METAL, [("static NTSTATUS\nthunk_SM50Initialize(void *args) {", """extern void metal_made(void *thing, void (*end)(void *)), metal_ended(void *thing);  // Session.m
static int shader_made(int bad, void *shader) { if (!bad) metal_made(*(void **)shader, (void (*)(void *))SM50Destroy); return bad; }
#define SM50Initialize(code, size, shader, about, error) shader_made(SM50Initialize(code, size, shader, about, error), shader)
#define SM50Destroy(shader) (metal_ended(shader), SM50Destroy(shader))
static NTSTATUS
thunk_SM50Initialize(void *args) {""")])
# One pool of memory for code serves all programs that Steam starts, one after the other (Windows.m), so what is known about it outlives them:
# where iOS no longer runs code, and what is free. These variables are in a section that Session.m does not touch.
f = ROOT / "build/ntdll-unix/virtual_ios.c"
s = f.read_text()
KEPT = '__attribute__((section("__DATA,__kept"))) '
for line in ["static size_t jit_pool_offset = 0;", "static struct ios_pool_alloc ios_pool_ledger[IOS_POOL_LEDGER_MAX];", "static int ios_pool_ledger_count;",
             "static struct ios_pool_free ios_pool_freelist[IOS_POOL_FREE_MAX];", "static int ios_pool_free_count;",
             "static volatile size_t ios_jit_tail_reserved;", "static struct ios_tail_carve ios_tail_carves[IOS_TAIL_CARVE_MAX];", "static unsigned ios_tail_carve_n;"]:
    if KEPT + line not in s:
        assert s.count(line) == 1, line
        s = s.replace(line, KEPT + line)
# FEX takes 8 GB of addresses if it finds them, which is all that Windows has here.
CAP = "unsigned long long arena_size_cap = "
if CAP + "0;" in s:
    s = s.replace(CAP + "0;", CAP + "0x100000000ull;")
assert CAP + "0x100000000ull;" in s
START = "jit_pool_offset = 0x4000;  /* one 16KB iOS page */"
if "if (!jit_pool_offset) " + START not in s:
    assert s.count(START) == 1
    s = s.replace(START, "if (!jit_pool_offset) " + START)
if "ios_pool_end_session" not in s:
    s += """
/* After the last thread of a program: all of the pool is free again. */
void ios_pool_end_session( void )
{
    int i;

    pthread_mutex_init( &ios_pool_lock, NULL );
    pthread_mutex_init( &ios_tail_carve_lock, NULL );
    while (ios_pool_ledger_count)
    {
        if (!ios_pool_ledger[0].peb) ios_pool_ledger[0].peb = (void *)1;
        ios_jit_reclaim_process( ios_pool_ledger[0].peb );
    }
    for (i = 0; i < ios_pool_free_count; i++) ios_pool_freelist[i].freed_at = 0;
    for (i = 0; i < ios_tail_carve_n; i++)
    {
        ios_tail_carves[i].free = ios_tail_carves[i].retired = 1;
        ios_tail_carves[i].freed_at = 0;
        ios_tail_carves[i].peb = NULL;
    }
}
"""
f.write_text(s)

# OpenGL: Mesa and MoltenVK are parts of this library (link.sh), not files of their own.
swap("build/win32u-unix/opengl_ios.c", [
    ('#include <dlfcn.h>\n', '#include <dlfcn.h>\nstatic const char *this_library(void) { Dl_info i; return dladdr( (void *)this_library, &i ) ? i.dli_fname : NULL; }\n'),
    ('const char *dir = getenv( "MADEIRA_GL_DIR" );', 'const char *dir = this_library();'),
    ('"%s/libMoltenVK.dylib", dir );\n        else if', '"%s", dir );\n        else if'),
    ('snprintf( path, sizeof(path), "%s/libOSMesa.dylib", dir );', 'snprintf( path, sizeof(path), "%s", dir );  /* Mesa */'),
])
# Mesa's own threads wait for work, and leave when the program has ended (Session.m).
swap("/work/mesa/src/c11/impl/threads_posix.c", [
    ("static void *\nimpl_thrd_routine(void *p)\n",
     "void session_helper(void); int session_wait(pthread_cond_t *, pthread_mutex_t *); __attribute__((weak)) void session_helper(void) {}\n__attribute__((weak)) int session_wait(pthread_cond_t *cond, pthread_mutex_t *mtx) { return pthread_cond_wait(cond, mtx); }\n"
     "static void * /* droiddeck */\nimpl_thrd_routine(void *p)\n"),
    ("    free(p);\n    return", "    free(p);\n    session_helper();\n    return"),
    ("(pthread_cond_wait(cond, mtx) == 0)", "(session_wait(cond, mtx) == 0)"),
])
# Godot 3 takes 11,000 samples for each pixel when it filters the light of a sky, or 1,000 on phones: "#define SAMPLE_DELTA 0.1". iOS stops the GPU when one
# tile of a picture takes as long as it does with the former, so a Windows game gets the value for phones too.
swap("/work/mesa/src/mesa/main/shaderapi.c", [
    ("   /* Compute the original source blake3 before shader replacement. */\n",
     """   char *delta = strstr(source, "#define SAMPLE_DELTA 0.03"); /* droiddeck */
   if (delta) memcpy(delta, "#define SAMPLE_DELTA 0.10", 25);
   /* Compute the original source blake3 before shader replacement */
"""),
])
# iOS takes the GPU away from a program that kept it too long. Nothing that such a game draws arrives any more, and it would never end, so it is ended here.
# The next one gets a new connection to the GPU.
swap("/work/mesa/src/gallium/drivers/zink/zink_screen.h", [
    ("      screen->device_lost = true;\n      mesa_loge(", "      screen->device_lost = true;\n      { extern int gpu_lost; gpu_lost = 1; }\n      mesa_loge("),
])
# Mesa's Vulkan goes the way of all programs' (Vulkan.m), which frees what is left when the program has ended.
swap("/work/mesa/src/gallium/drivers/zink/zink_screen.c", [
    ('screen->loader_lib, "vkGetInstanceProcAddr")', 'screen->loader_lib, "vulkan_of_instance")'),
    ('screen->loader_lib, "vkGetDeviceProcAddr")', 'screen->loader_lib, "vulkan_of_device")'),
])
swap("/work/mesa/src/gallium/drivers/zink/zink_batch.c", [
    ("      screen->device_lost = true;\n   } else if", "      screen->device_lost = true;\n      { extern int gpu_lost; gpu_lost = 1; }\n   } else if"),
])
swap("/work/mesa/src/gallium/frontends/osmesa/osmesa.c", [
    ("static struct pipe_frontend_screen *global_fscreen = NULL;\n", "static struct pipe_frontend_screen *global_fscreen; /* droiddeck */\nint gpu_lost;\n"),
    ("   call_once(&create_once_flag, create_st_manager);\n\n   return", """   call_once(&create_once_flag, create_st_manager);
   if (gpu_lost && global_fscreen) {
      struct pipe_frontend_screen *next = CALLOC_STRUCT(pipe_frontend_screen);
      gpu_lost = 0;
      next->screen = osmesa_create_screen();
      next->get_param = osmesa_st_get_param;
      global_fscreen = next;
   }

   return"""),
])
swap("build/win32u-unix/opengl_ios.c", [
    ("    if (start) __atomic_store_n( &perf_finish_start, 0, __ATOMIC_RELAXED );\n    perf_add_ticks( &perf_finish_ticks, start );\n",
     """    if (start) __atomic_store_n( &perf_finish_start, 0, __ATOMIC_RELAXED );
    { extern int gpu_lost; if (gpu_lost) { fprintf( stderr, "iOS has taken the GPU away: this program ends\\n" ); NtTerminateProcess( GetCurrentProcess(), 1 ); } }
    perf_add_ticks( &perf_finish_ticks, start );
"""),
])
# More addresses, for the large blocks that a game reserves: Session.m.
swap("build/ntdll-unix/virtual_ios.c", [
    ("            ios_fex_arena_end_unix  = (ULONG_PTR)base + size;\n",
     "            ios_fex_arena_end_unix  = (ULONG_PTR)base + size;\n            { extern void *session_lent( size_t *size ); size_t more = 0; void *at = session_lent( &more ); if (at) ios_wow_hold_lent( (ULONG_PTR)at, more ); ios_wow_hold_windows(); }\n"),
])
# The 4 GB that are kept for a 32-bit program: Windows.m.
swap("build/ntdll-unix/virtual_ios.c", [
    ("    /* ml2020: the guard is the window's own top page (see ios_wow_guard_inside) */\n",
     "    { extern void give_window( unsigned long at ); give_window( base ); }\n    /* ml2020: the guard is the window's own top page (see ios_wow_guard_inside) */\n"),
])
# The next 4 GB are for the program itself if no other 32-bit one is expected: as an area of Wine's own, they are never free for the system's memory.
swap("build/ntdll-unix/virtual_ios.c", [
    ("    ios_wow_session_start();\n    {\n", "    ios_wow_session_start();\n    { extern unsigned long rest_window(void); ULONG_PTR rest = rest_window(); if (rest) mmap_add_reserved_area( (void *)rest, IOS_WOW_WINDOW_SIZE ); }\n    {\n"),
])
# The place in the pool that a library had goes to the same library in the next program, and to others only when there is no other place. Where a library's
# data was, no code runs any more, so places that are cut up differently for each game are lost bit by bit.
swap("build/ntdll-unix/virtual_ios.c", [
    ("        if (best < 0 || fl[i].size < fl[best].size) best = i;\n",
     "        if (best < 0 || (!fl[i].tag == !fl[best].tag ? fl[i].size < fl[best].size : !fl[i].tag)) best = i;\n"),
    ("        if (ios_pool_keep_big( ios_pool_freelist[i].size, alloc_size, bump_ok ))\n",
     "        if ((bump_ok && ios_pool_freelist[i].tag) || ios_pool_keep_big( ios_pool_freelist[i].size, alloc_size, bump_ok ))\n"),
])
# The pool's pages stay approved without being used (Windows.m), so only what holds code takes memory: nothing reads the pool to keep it, and a new buffer for FEX's
# code is not filled. That was a 128 MB buffer in use from its first block on.
swap("build/ntdll-unix/virtual_ios.c", [
    ("            if (tail > total) tail = total;\n", "            if (tail > total) tail = total;\n            head = tail = 0;\n"),
    ("for (size_t i2 = 0; i2 < nwords; i2++) rw_words[i2] = 0xd503201fu;", "for (size_t i2 = 0; 0 && i2 < nwords; i2++) rw_words[i2] = 0xd503201fu;"),
    ("for (size_t i = 0; i < nwords; i++) rw_words[i] = 0xd503201fu;", "for (size_t i = 0; 0 && i < nwords; i++) rw_words[i] = 0xd503201fu;"),
])
# Pictures on their way to the graphics chip wait in blocks of memory. A game that loads hundreds of them at once had 350 MB of such blocks, as nothing waited for the
# chip. Now at most two loads of 32 MB are on their way, and blocks that are not used go sooner. The blocks are smaller too: DXMT_SMALL_RINGS in Windows.m.
swap("dxmt/src/dxmt/dxmt_resource_initializer.hpp", [
    ("constexpr size_t kResourceInitializerFlushThreshold = 0x4000000; // 64MB", "constexpr size_t kResourceInitializerFlushThreshold = 0x2000000; // 32MB"),
])
swap("dxmt/src/dxmt/dxmt_resource_initializer.cpp", [
    ("      upload_bytes_since_flush_ + total_bytes_needed > kResourceInitializerFlushThreshold)\n    flushInternal();\n",
     "      upload_bytes_since_flush_ + total_bytes_needed > kResourceInitializerFlushThreshold) {\n    auto before = flushInternal() - 1;\n    wait(before, 1000);\n    cached_coherent_seq_id = upload_queue_event_.signaledValue();\n    gpu_command_heap_allocator.free_blocks(cached_coherent_seq_id);\n  }\n"),
])
swap("dxmt/src/dxmt/dxmt_ring_bump_allocator.hpp", [("constexpr size_t kStagingBlockLifetime = 300;", "constexpr size_t kStagingBlockLifetime = 60;")])
# Mesa's stored shaders belong to one build of this library, which is read from memory: the file is not always there under its name.
swap("build/win32u-unix/opengl_ios.c", [
    ("static BOOL mkdir_p( char *path )\n{\n",
     """static void loaded_id( char hex[33] )
{
    const unsigned char *top = (const unsigned char *)&__dso_handle, *at = top + 32;
    for (unsigned int n = *(const unsigned int *)(top + 16); n--; at += *(const unsigned int *)(at + 4))
        if (*(const unsigned int *)at == 0x1b) for (int b = 0; b < 16; b++) sprintf( hex + 2 * b, "%02x", at[8 + b] );
}

static BOOL mkdir_p( char *path ) /* loaded_id */
{
"""),
    ('if (!macho_uuid( osmesa_path, id )) strcpy', 'if (!macho_uuid( osmesa_path, id )) loaded_id( id ); if (!*id) strcpy'),
])
# As with Proton, WINEDEBUG in a game's launch options counts.
swap("app/Madeira/WineProcessBridge.m", [
    ('"err+all,err-virtual,fixme-d3dcompiler", 1);', '"err+all,err-virtual,fixme-d3dcompiler", 0);'),
])
# One line in the log for every movement of the mouse
swap("app/Madeira/Winios/Winios.m", [
    ("if (e.type != WINIOS_EV_KEY) {", "if (0) {"),
])
# What Proton's script chooses for single games (app/Proton.m), under Valve's names for it: how many processors they see, how many screen sizes, 2 GB or 4,
# and memory from the top.
swap("wine/dlls/ntdll/unix/system.c", [
    ("        if (want > 0 && want < 64)\n", """        const char *valve = getenv( "WINE_CPU_TOPOLOGY" );
        if (!want && valve && atoll( valve ) < num) want = atoll( valve );
        if (want > 0 && want < 64)
"""),
    ("    lcpu_per_core = lcpu_no / cores_no;\n", "    cores_no = min( cores_no, lcpu_no );\n    lcpu_per_core = lcpu_no / cores_no;\n"),
])
swap("build/win32u-unix/sysparams_ios.c", [
    ("    *sizes_count = count;\n    return sizes;\n", """    if (getenv( "PROTON_LIMIT_RESOLUTIONS" ) && atoi( getenv( "PROTON_LIMIT_RESOLUTIONS" )) > 0) count = min( count, atoi( getenv( "PROTON_LIMIT_RESOLUTIONS" )));
    *sizes_count = count;
    return sizes;
"""),
])
swap("build/ntdll-unix/virtual_ios.c", [
    ("""        const char *e = getenv( "MADEIRA_LAA" );\n""", """        const char *e = getenv( "WINE_LARGE_ADDRESS_AWARE" );\n"""),
])
swap("wine/dlls/ntdll/heap.c", [
    ("    *commit_size = ROUND_SIZE( *commit_size, align - 1 );\n\n#ifdef __i386__\n", "    *commit_size = ROUND_SIZE( *commit_size, align - 1 );\n    if (heap_top_down_hack) reserve_flags |= MEM_TOP_DOWN;\n\n#ifdef __i386__\n"),
    ("                                               MEM_RESERVE | MEM_COMMIT, get_protection_type( flags ) )))", "                                               reserve_flags | MEM_COMMIT, get_protection_type( flags ) )))"),
])

# Pages that change often lose their write protection, and code on them is to check itself instead. The 32-bit module never told FEX which pages those
# are, so there the old translation ran on for good: Mono in TIS-100 relinked the same calls 1.4 million times.
swap("FEX/Source/Windows/WOW64/Module.cpp", [("  void MarkGuestExecutableRange(FEXCore::Core::InternalThreadState* Thread, uint64_t Start, uint64_t Length) override {",
"""  bool IsHotSMCCodePage(uint64_t Address) override {
    return InvalidationTracker->IsHotSMCPage(GuestWindow::ToHost(Address));
  }

  void MarkGuestExecutableRange(FEXCore::Core::InternalThreadState* Thread, uint64_t Start, uint64_t Length) override {""")])

# Where a game shows a picture, our compositor makes the one for the display of it (Gamescope.m).
swap(METAL, [("  int mode = g_madeira_vsync_mode;\n  {   /* madeira-bcd fps-gov", """  extern id gamescope_finish(id commands, id picture);
  struct unixcall_generic_obj_obj_noret one = *params;
  one.arg = (obj_handle_t)gamescope_finish((id)params->handle, (id)params->arg);
  if (!one.arg) return STATUS_SUCCESS;
  params = &one;
  int mode = g_madeira_vsync_mode;
  {   /* madeira-bcd fps-gov"""),
])
# The game's hold on the layer it draws to, and on what brings OpenGL's pictures there, ends with the game (Session.m), and with it the memory of the pictures.
swap("app/Madeira/IOSDisplayShim.m", [
    ("#include \"IOSDisplayShim.h\"\n", "#include \"IOSDisplayShim.h\"\nextern void *metal_owned(void *o); extern void metal_released(void *o);  // Session.m\n"),
    ("    return (macdrv_metal_view)CFBridgingRetain(layer);", "    return (macdrv_metal_view)metal_owned((void *)CFBridgingRetain(layer));"),
    ("        return layer ? (void *)CFBridgingRetain(layer) : NULL;", "        return layer ? metal_owned((void *)CFBridgingRetain(layer)) : NULL;"),
    ("g_layer ? (void *)CFBridgingRetain(g_layer) : NULL;", "g_layer ? metal_owned((void *)CFBridgingRetain(g_layer)) : NULL;"),
    ("    if (v) CFBridgingRelease((CFTypeRef)v);", "    if (v) { metal_released((void *)v); CFBridgingRelease((CFTypeRef)v); }"),
])
swap("app/Madeira/Winios/WiniosGL.m", [
    ("static MadeiraGLPresenter *presenter_get(", """extern void *metal_owned(void *o); extern void metal_released(void *o), metal_made(void *o, void (*end)(void *)), metal_ended(void *o);  // Session.m
static void slots_release(MadeiraGLPresenter *p, BOOL gl_names);
static void presenter_end(void *state) { @autoreleasepool { slots_release((MadeiraGLPresenter *)CFBridgingRelease(state), NO); } }
static MadeiraGLPresenter *presenter_get("""),
    ("        *state = (void *)CFBridgingRetain(p);\n", "        *state = (void *)CFBridgingRetain(p);\n        metal_made(*state, presenter_end);\n"),
    ("        MadeiraGLPresenter *p = (MadeiraGLPresenter *)CFBridgingRelease(state);\n        // Only", "        metal_ended(state);\n        MadeiraGLPresenter *p = (MadeiraGLPresenter *)CFBridgingRelease(state);\n        // Only"),
    ("        MadeiraGLPresenter *p = (MadeiraGLPresenter *)CFBridgingRelease(state);\n        slots_release(p, NO);", "        metal_ended(state);\n        MadeiraGLPresenter *p = (MadeiraGLPresenter *)CFBridgingRelease(state);\n        slots_release(p, NO);"),
])
swap("app/Madeira/Winios/WiniosGL.m", [("    double minimum = gl_cap_frame_time();\n", """    extern id gamescope_finish(id commands, id picture);
    drawable = gamescope_finish(cb, drawable);
    if (!drawable) { [cb commit]; s->last = cb; return NO; }
    double minimum = gl_cap_frame_time();
""")])
# As for Direct3D and Vulkan: what a program painted into its window before is under OpenGL's picture, not over it (Godot 4 paints it grey).
swap("app/Madeira/Winios/WiniosGL.m", [("    if (++p->frames == 1 ||", """    extern void winios_note_game_metal_hwnd(void *hwnd);
    if (!p->frames && hwnd) winios_note_game_metal_hwnd(hwnd);
    if (++p->frames == 1 ||""")])

# A game's Windows folder has links to Proton's libraries. An installer that writes another one there (DirectX, Visual C++) gets a file of its own, instead of
# writing through a link into what all games share. Madeira does this for files that can only be read.
swap("build/wineserver/fd_ios.c", [("    if ((fd->unix_fd = open( name, rw_mode | (flags & ~O_TRUNC), *mode )) == -1)\n", """    errno = EACCES;
    if (ios_replace_readonly_link( name, flags, access, options )) flags |= O_CREAT;
    errno = 0;
    if ((fd->unix_fd = open( name, rw_mode | (flags & ~O_TRUNC), *mode )) == -1)
""")])

# The links to Proton's libraries are made again for each start. A library that an installer put there since the Windows folder was made stays, as in Proton.
swap("app/Madeira/WineProcessBridge.m", [
    ('#include "FEXBridge.h"  // fex_get_jit_write_offset()\n', """#include "FEXBridge.h"  // fex_get_jit_write_offset()
static bool was_installed(NSString *prefix, NSString *library)
{
    struct stat made, there;
    char is[16] = "";
    if (lstat(library.fileSystemRepresentation, &there) || !S_ISREG(there.st_mode)) return false;
    if (stat([prefix stringByAppendingPathComponent:@"version"].fileSystemRepresentation, &made) || there.st_birthtime <= made.st_birthtime) return false;
    int f = open(library.fileSystemRepresentation, O_RDONLY);
    if (f < 0) return false;
    pread(f, is, sizeof is, 64);  // where Wine's own say so
    close(f);
    return memcmp(is, "Wine ", 5) != 0;
}
"""),
    ("                // Remove stale symlinks and re-create (bundle path changes on reinstall)\n", "                if (was_installed(prefix, dst)) continue;\n                // Remove stale symlinks and re-create (bundle path changes on reinstall)\n"),
    ("                        [fm removeItemAtPath:dst error:nil];  // self-heal stale links on reinstall\n", "                        if (was_installed(prefix, dst)) continue;\n                        [fm removeItemAtPath:dst error:nil];  // self-heal stale links on reinstall\n"),
    ("        [fm removeItemAtPath:dst error:nil];  /* self-heal stale links on reinstall */\n", "        if (was_installed(prefix, dst)) continue;\n        [fm removeItemAtPath:dst error:nil];  /* self-heal stale links on reinstall */\n"),
])

# The server makes the desktop's window itself here, without a size, so no point was in it and WindowFromPoint found nothing. The buttons of .NET programs ask that.
swap("build/wineserver/window_ios.c", [
    ("    if (!is_point_in_window( top, &x, &y, dpi )) return 1;\n", "    if (!is_desktop_window( top ) && !is_point_in_window( top, &x, &y, dpi )) return 1;\n"),
    ("    if (!(top->style & (WS_MINIMIZE|WS_DISABLED)) && point_in_rect( &top->client_rect, x, y ))\n",
     "    if (!(top->style & (WS_MINIMIZE|WS_DISABLED)) && (is_desktop_window( top ) || point_in_rect( &top->client_rect, x, y )))\n"),
])

# The addresses of a second 32-bit program lie right below those of FEX. Taken after them, they became one area with them, and FEX got no more memory.
swap("build/ntdll-unix/virtual_ios.c", [("            if (area_next->base > end) break;\n            list_remove( next );\n", "            if (area_next->base > end || area_next->fex_only || area_next->thin_only) break;\n            list_remove( next );\n")])

# Installers start one another: Steam's service, the installer, Windows Installer inside it, its helper and what that runs are five 32-bit programs at a
# time (PhysX), and the 16 GB have room for two. The 4 GB of the others are in the addresses that Steam's browser lends.
swap("build/ntdll-unix/virtual_ios.c", [
    ("static int ios_wow_band_ok( ULONG_PTR base, ULONG_PTR total )\n{\n",
     """static ULONG_PTR ios_lent_from, ios_lent_to;  /* what of the lent addresses any program may have */
static void ios_wow_hold_lent( ULONG_PTR at, ULONG_PTR size )
{
    ULONG_PTR base = (at + IOS_WOW_WINDOW_SIZE - 1) & ~(IOS_WOW_WINDOW_SIZE - 1), end = base + IOS_WOW_WINDOW_SIZE, gap = 0x10000;
    struct ios_wow_placeholder *ph = &ios_wow_placeholders[ios_wow_placeholder_count];

    if (ios_wow_env_ulong( "MADEIRA_WOW_HOLD_WINDOWS", 0 ) <= ios_wow_placeholder_count ||
        ios_wow_placeholder_count >= IOS_WOW_MAX_WINDOWS || end > at + size)
    {
        mmap_add_reserved_area( (void *)at, size );
        ios_lent_from = at;
        ios_lent_to = at + size;
        return;
    }
    /* three areas that do not touch: one that has a program's 4 GB in it is closed to all others */
    if (base > at + gap) mmap_add_reserved_area( (void *)at, base - gap - at );
    mmap_add_reserved_area( (void *)base, IOS_WOW_WINDOW_SIZE );
    if (at + size > end + gap) mmap_add_reserved_area( (void *)(end + gap), at + size - end - gap );
    ph->base = base;
    ph->guard_owned = ph->adopted = 0;
    ios_wow_placeholder_count++;
    ios_wow_lent_from = at;
    ios_wow_lent_to = at + size;
    dprintf( 2, "[wow-window] placeholder in the lent addresses B=%p\\n", (void *)base );
}

static void ios_wow_hold_windows(void)
{
    extern void *session_lent_window(void);
    ULONG_PTR most = min( ios_wow_env_ulong( "MADEIRA_WOW_HOLD_WINDOWS", 0 ), IOS_WOW_MAX_WINDOWS ), base;

    while (ios_wow_placeholder_count < most && (base = (ULONG_PTR)session_lent_window()))
    {
        struct ios_wow_placeholder *ph = &ios_wow_placeholders[ios_wow_placeholder_count++];

        mmap_add_reserved_area( (void *)base, IOS_WOW_WINDOW_SIZE );
        ph->base = base;
        ph->guard_owned = ph->adopted = 0;
    }
}

static int ios_wow_band_ok( ULONG_PTR base, ULONG_PTR total )
{
    if (base >= IOS_WOW_CEF_POOLS_START && ios_wow_placeholder_find( base )) return 1;
"""),
    ("    /* the band is out of slots: a concurrent 32-bit process may trade the\n",
     "    for (unsigned i = 0; i < ios_wow_placeholder_count; i++)\n"
     "        if ((cand = ios_wow_placeholders[i].base) >= IOS_WOW_CEF_POOLS_START && !ios_wow_placeholders[i].adopted &&\n"
     "            ios_wow_window_try( cand, guard_owned )) return cand;\n\n"
     "    /* the band is out of slots: a concurrent 32-bit process may trade the\n"),
    ("            if (ios_wow_placeholders[i].adopted || ios_wow_slot_at_base( ios_wow_placeholders[i].base ))\n                continue;\n",
     "            if (ios_wow_placeholders[i].adopted || ios_wow_slot_at_base( ios_wow_placeholders[i].base ) ||\n"
     "                ios_wow_placeholders[i].base >= IOS_WOW_CEF_POOLS_START)\n                continue;\n"),
    # What is left of the lent addresses is on both sides of it. The 64-bit half of these programs gets the larger side.
    ("static void ios_wow_high_side( void *start, void *end, void **hs, void **he )\n{\n    ULONG_PTR lo = (ULONG_PTR)start, hi = (ULONG_PTR)end, moved;\n",
     "static ULONG_PTR ios_wow_lent_from, ios_wow_lent_to;\n"
     "static void ios_wow_high_side( void *start, void *end, void **hs, void **he )\n{\n    ULONG_PTR lo = (ULONG_PTR)start, hi = (ULONG_PTR)end, moved;\n"
     "    ULONG_PTR lent = (ios_wow_lent_from + IOS_WOW_WINDOW_SIZE - 1) & ~(IOS_WOW_WINDOW_SIZE - 1);\n\n"
     "    if (lent > lo && lent < hi) hi = min( hi, lent - ios_wow_lent_from >= ios_wow_lent_to - lent - IOS_WOW_WINDOW_SIZE ? lent : ios_wow_lent_to );\n"),
])
# Madeira keeps what a program asks for below Chromium's addresses, and looks for a place there until none is left (Prodeus, with 140 threads). Before that, it gets the
# lent ones.
swap("build/ntdll-unix/virtual_ios.c", [
    ("        if (start > address_space_start || end < host_addr_space_limit || top_down)\n        {\n            unsigned int tries0 = ios_va_scan_tries;\n",
     "        if (ios_lent_to && limit_low <= ios_lent_from && (!limit_high || limit_high == ios_furniture_ceiling - 1) &&\n"
     "            (ptr = map_reserved_area( (void *)ios_lent_from, (void *)ios_lent_to, host_size, top_down, unix_prot, align_mask ))) goto done;\n\n"
     "        if (start > address_space_start || end < host_addr_space_limit || top_down)\n        {\n            unsigned int tries0 = ios_va_scan_tries;\n"),
])
# The tables of the system's code pages lie in the memory of the program that starts first. All programs share this library, and that one may be gone.
swap("wine/dlls/win32u/font.c", [
    ("static void update_codepage( UINT screen_dpi )\n{\n", """static void init_kept_codepage( USHORT *data, CPTABLEINFO *info )
{
    USHORT *copy;
    SIZE_T size;

    RtlInitCodePageTable( data, info );
    if (info->CodePage == CP_UTF8 || !info->WideCharTable) return;
    size = (char *)info->WideCharTable + (info->DBCSCodePage ? 0x20000 : 0x10000) - (char *)data;
    if ((copy = malloc( size ))) RtlInitCodePageTable( memcpy( copy, data, size ), info );
}

static void update_codepage( UINT screen_dpi )
{
"""),
    ("RtlInitCodePageTable( NtCurrentTeb()->Peb->AnsiCodePageData, &ansi_cp )", "init_kept_codepage( NtCurrentTeb()->Peb->AnsiCodePageData, &ansi_cp )"),
    ("RtlInitCodePageTable( NtCurrentTeb()->Peb->OemCodePageData, &oem_cp )", "init_kept_codepage( NtCurrentTeb()->Peb->OemCodePageData, &oem_cp )"),
    ("    RtlInitCodePageTable( ptr, &tables[i] );", "    init_kept_codepage( ptr, &tables[i] );"),
    ("        LARGE_INTEGER size;\n        void *addr;\n        LCID lcid;", "        MEMORY_BASIC_INFORMATION mapped;\n        LARGE_INTEGER size;\n        void *addr, *copy;\n        LCID lcid;"),
    ("        if (InterlockedCompareExchangePointer( (void **)&header, addr, NULL ))",
     "        if (!NtQueryVirtualMemory( GetCurrentProcess(), addr, MemoryBasicInformation, &mapped, sizeof(mapped), NULL ) &&\n"
     "            (copy = malloc( mapped.RegionSize )))\n        {\n            memcpy( copy, addr, mapped.RegionSize );\n            NtUnmapViewOfSection( GetCurrentProcess(), addr );\n            addr = copy;\n        }\n"
     "        if (InterlockedCompareExchangePointer( (void **)&header, addr, NULL ))"),
])
# The full name of a file that was opened, from iOS in one call instead of by looking at each of the 15 folders above it: 2.5 ms a file, while everybody waits
# for the server. Max Payne 2 opens its archives 20,000 times before its menu. Of a file with several names iOS could tell another one.
swap("build/wineserver/fd_ios.c", [
    ("    if (g_madeira_srv_fgetpath == 1 && unix_fd != -1)\n    {\n", "    struct stat about;\n    if (!fstat( unix_fd, &about ) && (S_ISDIR( about.st_mode ) || about.st_nlink == 1))\n    {\n"),
])
# Sleep(0) gives the processor away and comes back at once, as in Valve's Wine. Madeira let every call after the 256th sleep for 100 us; wined3d waits with it for its
# graphics thread, and iOS slows down a program that sleeps so much: Peggle had 20 pictures a second instead of 58, and
# Deus Ex, which waits 64 times for each picture, 18 instead of 47. Only who does nothing else for 20 ms has naps, of 20 us.
swap("wine/dlls/ntdll/unix/sync.c", [
    ("        if (now - ios_last_yield_ns < 2000000ull) ios_yield_streak++; else ios_yield_streak = 0;\n        ios_last_yield_ns = now;\n",
     "        static __thread unsigned long long began;\n        if (now - ios_last_yield_ns > 10000) began = now;\n        ios_yield_streak = now - began > 20000000 ? ios_ystreak + 1 : 0;\n        ios_last_yield_ns = now;\n"),
    ('ios_ysleep = madeira_cfg_int( "yield-sleep-us", 100 );', 'ios_ysleep = madeira_cfg_int( "yield-sleep-us", 20 );'),
    ("            usleep( (useconds_t)ios_ysleep );\n            return STATUS_SUCCESS;\n",
     "            usleep( (useconds_t)ios_ysleep );\n            clock_gettime( CLOCK_MONOTONIC, &ts );\n            ios_last_yield_ns = (unsigned long long)ts.tv_sec * 1000000000ull + ts.tv_nsec;\n            return STATUS_SUCCESS;\n"),
])
# Above 0x7c00000000 every fault was answered with a writable page, as only FEX's own memory was there. Windows programs are there too by now: what they have
# protected stays so, or FEX never hears that a program changed its own code.
swap("build/ntdll-unix/signal_arm64_ios.c", [
    ("                if (!handled && fa != (uint64_t)fault_pc &&\n                    fa >= 0x7C00000000ULL && fa < 0x8000000000ULL)\n",
     "                extern unsigned char ios_reclaim_page_vprot( unsigned long long va );\n"
     "                if (!handled && fa != (uint64_t)fault_pc && !(ios_reclaim_page_vprot( fa ) & 0x20 /* VPROT_COMMITTED */) &&\n                    fa >= 0x7C00000000ULL && fa < 0x8000000000ULL)\n"),
])
# Two things that Valve's libraries ask for: which processors belong together (all of them, here), and the settings Proton is started with.
# Those come with the program's own environment, as all programs share this app's.
swap("wine/dlls/ntdll/unix/system.c", [
    ("    case SystemExtendedProcessInformation:  /* 57 */\n",
     "    case SystemNumaProcessorMap:  /* 55 */\n    {\n        SYSTEM_NUMA_INFORMATION *map = info;\n\n        pthread_once( &logical_proc_init_once, init_logical_proc_info );\n"
     "        len = sizeof(ULONG);\n        if (size < len)\n        {\n            ret = STATUS_INFO_LENGTH_MISMATCH;\n            break;\n        }\n        map->HighestNodeNumber = 0;\n"
     "        if (size < offsetof( SYSTEM_NUMA_INFORMATION, ActiveProcessorsGroupAffinity[1] )) break;\n        len = offsetof( SYSTEM_NUMA_INFORMATION, ActiveProcessorsGroupAffinity[1] );\n"
     "        memset( map->ActiveProcessorsGroupAffinity, 0, sizeof(*map->ActiveProcessorsGroupAffinity) );\n        map->ActiveProcessorsGroupAffinity[0].Mask = system_cpu_mask;\n        break;\n    }\n\n"
     "    case SystemExtendedProcessInformation:  /* 57 */\n"),
])
p = ROOT / "wine/dlls/ntdll/env.c"
s = p.read_text(encoding="utf-8")
if "__wine_get_unix_env" not in s:
    p.write_text(s + """

/**********************************************************************
 *      __wine_get_unix_env
 */
NTSTATUS WINAPI __wine_get_unix_env( const char *var, char *val, unsigned int buffer_len )
{
    WCHAR name[64], value[256];
    SIZE_T len;
    DWORD size;
    NTSTATUS status;

    if (!buffer_len) return STATUS_INVALID_PARAMETER;
    if ((status = RtlMultiByteToUnicodeN( name, sizeof(name), &size, var, strlen(var) ))) return status;
    if ((status = RtlQueryEnvironmentVariable( NULL, name, size / sizeof(WCHAR), value, ARRAY_SIZE(value), &len ))) return status;
    status = RtlUnicodeToMultiByteN( val, buffer_len - 1, &size, value, len * sizeof(WCHAR) );
    val[size] = 0;
    return status;
}


/**********************************************************************
 *      __wine_set_unix_env
 */
NTSTATUS WINAPI __wine_set_unix_env( const char *var, const char *val )
{
    return STATUS_NOT_SUPPORTED;
}
""", encoding="utf-8", newline="\n")

p = ROOT / "wine/dlls/ntdll/ntdll.spec"
s = p.read_text(encoding="utf-8")
if "__wine_get_unix_env" not in s:
    p.write_text(s + "@ stdcall __wine_get_unix_env(ptr ptr long)\n@ stdcall __wine_set_unix_env(ptr ptr)\n", encoding="utf-8", newline="\n")

# As in Valve's Wine: the old protection is written once FEX's lock is free. Packed programs have it written to a page of code, which FEX watches (Peggle's bass.dll).
swap("wine/dlls/wow64/virtual.c", [
    ("    ULONG *old_prot = get_ptr( &args );\n\n    ULONG_PTR base = wow_guest_base_for_process( process );\n",
     "    ULONG *old_prot_ptr = get_ptr( &args );\n\n    ULONG_PTR base = wow_guest_base_for_process( process );\n    ULONG old_prot = *old_prot_ptr;\n"),
    ("    status = NtProtectVirtualMemory( process, &addr, &size, new_prot, old_prot );\n\n    if (!is_current) send_cross_process_notification( process, CrossProcessPostVirtualProtect,\n"
     "                                                      addr, size, 2, new_prot, status );\n    else if (pBTCpuNotifyMemoryProtect) pBTCpuNotifyMemoryProtect( addr, size, new_prot, TRUE, status );\n\n"
     "    if (!status)\n    {\n        put_addr_in( base, addr32, addr );\n        put_size( size32, size );\n",
     "    status = NtProtectVirtualMemory( process, &addr, &size, new_prot, &old_prot );\n\n    if (!is_current) send_cross_process_notification( process, CrossProcessPostVirtualProtect,\n"
     "                                                      addr, size, 2, new_prot, status );\n    else if (pBTCpuNotifyMemoryProtect) pBTCpuNotifyMemoryProtect( addr, size, new_prot, TRUE, status );\n\n"
     "    if (!status)\n    {\n        put_addr_in( base, addr32, addr );\n        put_size( size32, size );\n        *old_prot_ptr = old_prot;\n"),
])
# A 32-bit program that needs the service manager starts it as Windows has it, a 64-bit program. The 32-bit one would need 4 GB of its own.
swap("wine/dlls/sechost/service.c", [
    ("    lstrcpyW( path, dir );\n    lstrcatW( path, L\"\\\\services.exe\" );\n    if (!CreateProcessW( path,",
     "    lstrcpyW( path, dir );\n    if (IsWow64Process( GetCurrentProcess(), &wow64 ) && wow64 && GetWindowsDirectoryW( path, MAX_PATH )) lstrcatW( path, L\"\\\\sysnative\" );\n"
     "    lstrcatW( path, L\"\\\\services.exe\" );\n    if (!CreateProcessW( path,"),
    ("    const WCHAR *name;\n    DWORD len, i;\n\n    if (GetEnvironmentVariableW( L\"MADEIRA_SCM_ON_DEMAND\"", "    const WCHAR *name;\n    BOOL wow64;\n    DWORD len, i;\n\n    if (GetEnvironmentVariableW( L\"MADEIRA_SCM_ON_DEMAND\""),
])

import xbox_pad
xbox_pad.apply(swap)
import textures
textures.apply(swap)

# Valve's: a key made from a shared secret with something put before it. Madeira's bcrypt has the secret at another place.
swap("wine/dlls/bcrypt/bcrypt_main.c", [
    ("""    ULONG hash_len;
    UCHAR hash_buf[MAX_HASH_OUTPUT_BYTES];
    struct algorithm *alg = NULL;
    NTSTATUS status;
    ULONG i;

    for (i = 0; i < (desc ? desc->cBuffers : 0); i++)
""", """    ULONG hash_len, before = 0, len = secret->derived_key_len;
    UCHAR hash_buf[MAX_HASH_OUTPUT_BYTES], *key = secret->derived_key;
    struct algorithm *alg = NULL;
    NTSTATUS status;
    ULONG i;

    for (i = 0; i < (desc ? desc->cBuffers : 0); i++) if (desc->pBuffers[i].BufferType == KDF_SECRET_PREPEND) before += desc->pBuffers[i].cbBuffer;
    if (before)
    {
        if (!(key = malloc( before + len ))) return STATUS_NO_MEMORY;
        for (i = before = 0; i < desc->cBuffers; i++)
        {
            if (desc->pBuffers[i].BufferType != KDF_SECRET_PREPEND) continue;
            memcpy( key + before, desc->pBuffers[i].pvBuffer, desc->pBuffers[i].cbBuffer );
            before += desc->pBuffers[i].cbBuffer;
        }
        memcpy( key + before, secret->derived_key, len );
        len += before;
    }

    for (i = 0; i < (desc ? desc->cBuffers : 0); i++)
"""),
    ("""            if (!alg) return STATUS_NOT_SUPPORTED;
        }
        else FIXME( "buffer type %lu not supported\\n", desc->pBuffers[i].BufferType );
    }
    if (!alg) alg = get_alg_object( BCRYPT_SHA1_ALG_HANDLE );
""", """            if (!alg)
            {
                if (key != secret->derived_key) free( key );
                return STATUS_NOT_SUPPORTED;
            }
        }
        else if (desc->pBuffers[i].BufferType != KDF_SECRET_PREPEND) FIXME( "buffer type %lu not supported\\n", desc->pBuffers[i].BufferType );
    }
    if (!alg) alg = get_alg_object( BCRYPT_SHA1_ALG_HANDLE );
"""),
    ("hash_single( alg, NULL, 0, secret->derived_key, secret->derived_key_len, hash_buf, hash_len )))", "hash_single( alg, NULL, 0, key, len, hash_buf, hash_len )))"),
    ("""            memcpy( output, hash_buf, *ret_len );
        }
    }
    return status;
""", """            memcpy( output, hash_buf, *ret_len );
        }
    }
    if (key != secret->derived_key) free( key );
    return status;
"""),
])

# In FEX as it is, all of its memory comes from its own allocator. Madeira's build for iOS leaves that file out, so what C++ takes came from the program's heap.
# A program that gave memory back held that heap and waited for FEX, which held its own lock and waited for the heap (HYPER DEMON).
swap("FEX/Source/Windows/Common/CRT/CRT_iOS.cpp", [("#include <rpmalloc/rpmalloc.h>\n", """#include <rpmalloc/rpmalloc.h>
#include <new>

extern "C" void fex_ios_rpm_lock(void);
extern "C" void fex_ios_rpm_unlock(void);
static void* Take(std::size_t Size, std::size_t Align = 16) {
  fex_ios_rpm_lock();
  void* At = Align > 16 ? rpaligned_alloc(Align, Size) : rpmalloc(Size);
  fex_ios_rpm_unlock();
  if (!At) {
    __builtin_trap();
  }
  return At;
}
static void Give(void* At) {
  fex_ios_rpm_lock();
  rpfree(At);
  fex_ios_rpm_unlock();
}
void* operator new(std::size_t Size) { return Take(Size); }
void* operator new[](std::size_t Size) { return Take(Size); }
void* operator new(std::size_t Size, const std::nothrow_t&) noexcept { return Take(Size); }
void* operator new[](std::size_t Size, const std::nothrow_t&) noexcept { return Take(Size); }
void* operator new(std::size_t Size, std::align_val_t Align) { return Take(Size, std::size_t(Align)); }
void* operator new[](std::size_t Size, std::align_val_t Align) { return Take(Size, std::size_t(Align)); }
void operator delete(void* At) noexcept { Give(At); }
void operator delete[](void* At) noexcept { Give(At); }
void operator delete(void* At, std::size_t) noexcept { Give(At); }
void operator delete[](void* At, std::size_t) noexcept { Give(At); }
void operator delete(void* At, std::align_val_t) noexcept { Give(At); }
void operator delete[](void* At, std::align_val_t) noexcept { Give(At); }
void operator delete(void* At, std::size_t, std::align_val_t) noexcept { Give(At); }
void operator delete[](void* At, std::size_t, std::align_val_t) noexcept { Give(At); }
""")])

# OpenGL's texts have an address in each 32-bit program. The table of those is for one program, and here it is for all: what came after a launcher was given
# the launcher's addresses, read any number there as OpenGL's version, and none of its shaders worked (Deus Ex). A number is used again after a program ends.
swap("wine/dlls/opengl32/unix_wgl.c", [
    ("NTSTATUS process_attach( void *args )\n{\n    struct process_attach_params *params = args;\n",
     "static void forget_wow64_strings(void);\n\nNTSTATUS process_attach( void *args )\n{\n    struct process_attach_params *params = args;\n    forget_wow64_strings();\n"),
    ("    const char *str;\n    PTR32 wow64_str;\n};", "    const char *str;\n    HANDLE program;\n    PTR32 wow64_str;\n};"),
    ("static SIZE_T wow64_strings_count;\n", """static SIZE_T wow64_strings_count;

static void forget_wow64_strings(void)
{
    SIZE_T i;

    pthread_mutex_lock( &wgl_lock );
    for (i = 0; i < wow64_strings_count; i++)
        if (wow64_strings[i].program == NtCurrentTeb()->ClientId.UniqueProcess) wow64_strings[i].program = 0;
    pthread_mutex_unlock( &wgl_lock );
}
"""),
    ("if (wow64_strings[i].str == str) break;", "if (wow64_strings[i].str == str && wow64_strings[i].program == NtCurrentTeb()->ClientId.UniqueProcess) break;"),
    ("        wow64_strings[i].str = str;\n", "        wow64_strings[i].str = str;\n        wow64_strings[i].program = NtCurrentTeb()->ClientId.UniqueProcess;\n"),
    ("    if ((status = process_detach( NULL ))) return status;\n\n    free( wow64_strings );\n    wow64_strings = NULL;\n    wow64_strings_count = 0;\n",
     "    if ((status = process_detach( NULL ))) return status;\n\n    forget_wow64_strings();\n"),
])

# As with Proton, only the games that its script names get a short list of extensions (MESA_EXTENSION_MAX_YEAR). Cut for all, it hid from wined3d what is newer than
# 2009: every small write to a buffer copied half a megabyte there and back.
swap("wine/dlls/opengl32/unix_wgl.c", [("return ctx->buffers ? 3072 : 0;", "return 0;")])

# DXMT's own Windows part for screens and windows, as the 32-bit build has. Madeira's stand-in for it names a screen that no window is on, has three sizes,
# and says yes to full screen without doing it: Unity found no sizes at all, and Prodeus stopped there.
swap("dxmt/src/util/meson.build", [("elif host_machine.cpu_family() == 'aarch64' and host_machine.system() == 'windows'\n", "elif false\n")])

# The screen has the sizes and depths that Proton shows (get_virtual_modes, Valve's), the depth that a program sets is the depth, and the saved size is the session's.
swap("build/win32u-unix/sysparams_ios.c", [
    ("static int ios_screen_def_w, ios_screen_def_h;\n", "static int ios_screen_def_w, ios_screen_def_h, ios_screen_depth = 32;\n"),
    ("static const struct { short w, h; } ios_standard_modes[] =\n", """static const DEVMODEW *ios_modes( UINT *count )
{
    static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
    static DEVMODEW *modes;
    static UINT32 n;

    pthread_mutex_lock( &lock );
    if (!modes)
    {
        DEVMODEW own = {.dmSize = sizeof(own), .dmBitsPerPel = 32, .dmDisplayFrequency = 60,
                        .dmFields = DM_DISPLAYORIENTATION | DM_BITSPERPEL | DM_PELSWIDTH | DM_PELSHEIGHT | DM_DISPLAYFLAGS | DM_DISPLAYFREQUENCY};
        int w, h;

        ios_screen_size( &w, &h );
        own.dmPelsWidth = ios_screen_def_w;
        own.dmPelsHeight = ios_screen_def_h;
        if ((modes = get_virtual_modes( &own, &own, &own, 1, &n )))
        {
            memset( modes + n, 0, sizeof(*modes) );
            qsort( modes, n, sizeof(*modes), mode_compare );
        }
    }
    pthread_mutex_unlock( &lock );
    if (count) *count = modes ? n : 0;
    return modes;
}

#if 0
static const struct { short w, h; } ios_standard_modes[] =
"""),
    ("static BOOL ios_virtual_enum_display_settings( DWORD index, DEVMODEW *devmode, DWORD flags )\n{\n", "#endif\nstatic BOOL ios_virtual_enum_display_settings( DWORD index, DEVMODEW *devmode, DWORD flags )\n{\n"),
    ("        devmode->dmPelsWidth = sw;\n        devmode->dmPelsHeight = sh;\n",
     "        devmode->dmPelsWidth = index == ENUM_CURRENT_SETTINGS ? sw : ios_screen_def_w;\n        devmode->dmPelsHeight = index == ENUM_CURRENT_SETTINGS ? sh : ios_screen_def_h;\n        if (index == ENUM_CURRENT_SETTINGS) devmode->dmBitsPerPel = ios_screen_depth;\n"),
    ("""        int mw, mh;

        if (!ios_mode_at_index( index, &mw, &mh ))
""", """        UINT count;
        const DEVMODEW *modes = ios_modes( &count );

        if (index >= count)
"""),
    ("        devmode->dmPelsWidth = mw;\n        devmode->dmPelsHeight = mh;\n", "        memcpy( &devmode->dmFields, &modes[index].dmFields, offsetof(DEVMODEW, dmICMMethod) - FIELD_OFFSET(DEVMODEW, dmFields) );\n"),
    ("static LONG ios_virtual_change_display_settings( UNICODE_STRING *devname, const DEVMODEW *devmode,\n                                                 DWORD flags )\n{\n",
     "static const DEVMODEW *find_display_mode( const DEVMODEW *modes, DEVMODEW *devmode );\n\nstatic LONG ios_virtual_change_display_settings( UNICODE_STRING *devname, const DEVMODEW *devmode,\n                                                 DWORD flags )\n{\n    int depth = 32;\n"),
    ("        BOOL found = FALSE;\n        int mw, mh;\n        UINT i;\n\n", "        DEVMODEW want = {0};\n        const DEVMODEW *mode;\n        BOOL found = FALSE;\n\n"),
    ("""        for (i = 0; !found && i < ARRAY_SIZE(ios_standard_modes); i++)
        {
            mw = ios_standard_modes[i].w;
            mh = ios_standard_modes[i].h;
            if ((INT64)mw * mh <= 4 * (INT64)ios_screen_def_w * ios_screen_def_h)
                found = (mw == want_w && mh == want_h);
        }
""", """        memcpy( &want, devmode, min( devmode->dmSize, sizeof(want) ) );
        if (want_w && want_h && (mode = find_display_mode( ios_modes( NULL ), &want ))) found = TRUE, depth = mode->dmBitsPerPel;
"""),
    ("        /* the session default is always acceptable */\n        if (want_w == ios_screen_def_w && want_h == ios_screen_def_h) found = TRUE;\n", "        /* found as Wine finds it: */\n"),
    ("    if (apply && (want_w != sw || want_h != sh))\n    {\n", "    if (apply && (want_w != sw || want_h != sh || depth != ios_screen_depth))\n    {\n"),
    ("            ios_screen_cur_w = want_w;\n            ios_screen_cur_h = want_h;\n", "            ios_screen_depth = depth;\n            ios_screen_cur_w = want_w;\n            ios_screen_cur_h = want_h;\n"),
    ("WM_DISPLAYCHANGE, 32, MAKELPARAM", "WM_DISPLAYCHANGE, ios_screen_depth, MAKELPARAM"),
    ("        unlock_display_devices();\n        return 32;\n", "        unlock_display_devices();\n        return ios_screen_depth;\n"),
    ("""        on = e && (!strcmp( e, "1" ) || !strcasecmp( e, "on" ) || !strcasecmp( e, "true" ) || !strcasecmp( e, "yes" ));
        if (on)
            dprintf( 2, "[vdcfg]""", """        on = !e || strcmp( e, "0" );  /* names the screen in both answers */
        if (on)
            dprintf( 2, "[vdcfg]"""),
])

# A suspended thread stands still and has its true registers, as in Proton (suspend.h). Madeira copied what the processor had at that moment, which in translated
# code or in a system call is nothing of the program's, let the thread run on, and gave the same answer ever after. The garbage collectors of .NET and Unity
# games stop all threads to look through their registers and stacks. 32-bit programs have Madeira's own way.
swap("build/wineserver/mach_ios.c", [
    ("#endif  /* WINE_IOS */\n\n/* read data from a process memory space */", "#include \"/ours/suspend.h\"\n#endif  /* WINE_IOS */\n\n/* read data from a process memory space */"),
])
swap("wine/server/thread.c", [
    ("    int                     ios_dirty;    /* WoW64: a SetThreadContext waits for resume_thread() */\n",
     "    int                     ios_dirty;    /* WoW64: a SetThreadContext waits for resume_thread() */\n    int                     cooperative;  /* waiting for the cooperative suspend */\n"),
    ("static inline int is_thread_suspended( struct thread *thread )\n{\n",
     "static inline int is_thread_suspended( struct thread *thread )\n{\n    if (thread->context && thread->context->cooperative) return 0;\n"),
    ("    context->ios_dirty    = 0;\n#endif\n    memset( &context->regs", "    context->ios_dirty    = 0;\n    context->cooperative  = 0;\n#endif\n    memset( &context->regs"),
    ("""/* stop a thread (at the Unix level) */
void stop_thread( struct thread *thread )
{
#ifdef WINE_IOS
    if (thread->context)
""", """extern void ios_ec_ring( struct thread *thread );
extern void ios_ec_unring( struct thread *thread );
extern void ios_ec_told( struct thread *thread );
extern int ios_ec_stop( struct thread *thread, struct context_data *regs, int lasting );
static struct thread *ec_suspending;

/* ios_snapshot: 1 for registers that were only asked for, 2 for those of a suspended thread */
static void ec_stop_thread( struct thread *thread )
{
    struct context *context = thread->context;
    int lasting = ec_suspending == thread || is_thread_suspended( thread );

    if (context && (context->ios_snapshot != 1 || context->ios_dirty)) return;
    if (context && context->status != STATUS_PENDING)
    {
        release_object( context );
        context = thread->context = NULL;
    }
    if (!context && !(context = thread->context = create_thread_context( thread ))) return;
    if (thread->ios_start_pending && thread != current) return;  /* it tells them when it starts */
    context->ios_snapshot = 1;
    if (!is_process_init_done( thread->process )) return;
    switch (ios_ec_stop( thread, &context->regs[CTX_NATIVE], lasting ))
    {
    case 1:
        context->ios_snapshot = 0;
        context->cooperative = 1;
        break;
    case 2:
        context->ios_snapshot = 1 + lasting;
        context->status = STATUS_SUCCESS;
        signal_sync( context->sync );
        break;
    }
}

static void ec_resume_thread( struct thread *thread )
{
    extern int ios_thread_mach_release( struct thread * );

    if (ios_process_is_wow64( thread->process )) return;
    if (thread->context && thread->context->ios_snapshot && !thread->context->ios_dirty)
    {
        ios_ec_unring( thread );
        release_object( thread->context );
        thread->context = NULL;
    }
    ios_thread_mach_release( thread );
}

/* stop a thread (at the Unix level) */
void stop_thread( struct thread *thread )
{
#ifdef WINE_IOS
    if (!ios_process_is_wow64( thread->process ))
    {
        ec_stop_thread( thread );
        return;
    }
    if (thread->context)
"""),
    ("        if (!is_thread_suspended( thread )) stop_thread( thread );\n        thread->suspend++;\n",
     "        ec_suspending = thread;\n        if (!is_thread_suspended( thread )) stop_thread( thread );\n        ec_suspending = NULL;\n        thread->suspend++;\n"),
    ("        if (!is_thread_suspended( thread )) wake_thread( thread );\n    }\n    return old_count;\n",
     "        if (!is_thread_suspended( thread ))\n        {\n            ec_resume_thread( thread );\n            wake_thread( thread );\n        }\n    }\n    return old_count;\n"),
    ("        ctx->status = STATUS_SUCCESS;\n        current->suspend_cookie = req->cookie;\n",
     "        ctx->status = STATUS_SUCCESS;\n        ios_ec_told( current );\n        current->suspend_cookie = req->cookie;\n"),
    # ios_dirty has the registers that were set, which are not to be replaced by those that the thread tells
    ("            if (ctx->status != STATUS_PENDING) goto invalid_param;\n",
     """            if (ctx->ios_snapshot && !ios_process_is_wow64( current->process ))
            {
                ctx->regs[CTX_NATIVE].flags = ctx->ios_dirty;
                ctx->ios_snapshot = ctx->ios_dirty = 0;
                ctx->status = STATUS_PENDING;
            }
            ctx->cooperative = 0;
            if (ctx->status != STATUS_PENDING) goto invalid_param;
"""),
    ("            if (ios_process_is_wow64( process ) && ios_ctx_switch( &ctx_start_wait, \"MADEIRA_CTX_START_WAIT\" ))\n",
     "            if (ios_ctx_switch( &ctx_start_wait, \"MADEIRA_CTX_START_WAIT\" ))\n"),
    ("                thread->context->ios_dirty = 1;\n#endif\n",
     """                thread->context->ios_dirty = 1;
            if (thread != current && !ios_process_is_wow64( thread->process ) && thread->context->ios_snapshot)
            {
                thread->context->ios_dirty |= native_flags;
                ios_ec_ring( thread );
            }
#endif
"""),
])
swap("wine/server/process.c", [
    ("            if (!thread->bypass_proc_suspend && !thread->suspend) wake_thread( thread );\n",
     "            if (!thread->bypass_proc_suspend && !thread->suspend) { extern void resume_stopped_thread( struct thread *thread ); resume_stopped_thread( thread ); }\n"),
])
swap("wine/server/thread.c", [
    ("/* suspend a thread */\nint suspend_thread(", "void resume_stopped_thread( struct thread *thread )\n{\n    ec_resume_thread( thread );\n    wake_thread( thread );\n}\n\n/* suspend a thread */\nint suspend_thread("),
])
swap("build/ntdll-unix/signal_arm64_ios.c", [
    ("    DWORD ml944_req_flags = context->ContextFlags;\n    NTSTATUS status = NtSetContextThread( GetCurrentThread(), context );\n",
     """    DWORD ml944_req_flags = context->ContextFlags;
    volatile int *suspend_pending = (volatile int *)&ntdll_get_thread_data()->cpu_data[0];
    CHPE_V2_CPU_AREA_INFO *cpu_area = NtCurrentTeb()->ChpeV2CpuAreaInfo;
    NTSTATUS status;

    if (*suspend_pending && !cpu_area->InSyscallCallback && !cpu_area->InSimulation)
    {
        sigset_t old_set;
        pthread_sigmask( SIG_BLOCK, &server_block_set, &old_set );
        *cpu_area->SuspendDoorbell = 0;
        *suspend_pending = 2;  /* suspend.h */
        wait_suspend( context );
        status = NtSetContextThread( GetCurrentThread(), context );
        *suspend_pending = 0;
        pthread_sigmask( SIG_SETMASK, &old_set, NULL );
    }
    else status = NtSetContextThread( GetCurrentThread(), context );
"""),
])
swap("wine/dlls/ntdll/signal_arm64ec.c", [
    ("    CHPE_V2_CPU_AREA_INFO *area = get_arm64ec_cpu_area();\n\n    if (area) area->InSyscallCallback = 0;\n",
     """    CHPE_V2_CPU_AREA_INFO *area = get_arm64ec_cpu_area();
    CONTEXT ctx;

    if (!area) return;
    area->InSyscallCallback = 0;
    if (!area->InSimulation && area->SuspendDoorbell && *area->SuspendDoorbell)
    {
        RtlCaptureContext( &ctx );
        if (*area->SuspendDoorbell) NtContinue( &ctx, FALSE );
    }
"""),
    # RtlCaptureContext as in current Wine and Proton: the caller's registers, and those of the caller's caller only for emulated code. With the latter always, a
    # thread suspended during a system call went on after the call without its result: ReadFile failed although it had read, and memory was given out as an error.
    ("/* capture context information; helper for RtlCaptureContext */\n", """static void __attribute__((used)) unwind_entry_thunk( CONTEXT *context )
{
    CONTEXT unwind_context = *context;

    /* if the caller is emulated, we're in an entry thunk, so use the caller's context instead */
    if (unwind_one_frame( &unwind_context ) && !RtlIsEcCode( unwind_context.Rip ))
        memcpy( &context->Rax, &unwind_context.Rax, offsetof(CONTEXT,FltSave) - offsetof(CONTEXT,Rax) );
}

/* capture context information; helper for RtlCaptureContext */
"""),
    ("""UINT fpsr )
{
    CONTEXT unwind_context;

    context->ContextFlags""", """UINT fpsr )
{
    context->ContextFlags"""),
    ("""    /* unwind one level to get register values from caller function */
    unwind_context = *context;
    unwind_one_frame( &unwind_context );
    memcpy( &context->Rax, &unwind_context.Rax, offsetof(CONTEXT,FltSave) - offsetof(CONTEXT,Rax) );
""", """    unwind_entry_thunk( context );
"""),
    (r"""         "add x1, sp, #0x20\n\t"       /* context pointer */
         "ldr x0, [sp, #0x10]\n\t"     /* rec */
         "ldr x2, [x1, #0xf8]\n\t"     /* context->Rip */
         "str x2, [x0, #0x10]\n\t"     /* rec->ExceptionAddress */
         "ldr w2, [x1, #0x30]\n\t"     /* context->ContextFlags */
         "orr w2, w2, #0x20000000\n\t" /* CONTEXT_UNWOUND_TO_CALL */
         "str w2, [x1, #0x30]\n\t"
""", r"""         "add x0, sp, #0x20\n\t"       /* context pointer */
         "add x1, x0, #0x4d0\n\t"      /* orig stack pointer */
         "str x1, [x0, #0x98]\n\t"     /* context->Rsp */
         "ldr x1, [sp, #0x10]\n\t"     /* rec */
         "str x1, [x0, #0x80]\n\t"     /* context->Rcx */
         "ldr x1, [sp, #0x08]\n\t"     /* return address */
         "str x1, [x0, #0xf8]\n\t"     /* context->Rip */
         "ldr w1, [x0, #0x30]\n\t"     /* context->ContextFlags */
         "orr w1, w1, #0x20000000\n\t" /* CONTEXT_UNWOUND_TO_CALL */
         "str w1, [x0, #0x30]\n\t"
         "bl \"#unwind_entry_thunk\"\n\t"
         "ldr x0, [sp, #0x10]\n\t"     /* rec */
         "add x1, sp, #0x20\n\t"       /* context pointer */
         "ldr x2, [x1, #0xf8]\n\t"     /* ctx->Rip */
         "str x2, [x0, #0x10]\n\t"     /* rec->ExceptionAddress */
"""),
    # The first functions are this library's own, whose code runs elsewhere than its unwind information says.
    ("""        if ((context.ContextFlags & CONTEXT_UNWOUND_TO_CALL) && RtlIsEcCode( pc )) pc -= 4;
        func = RtlLookupFunctionEntry( pc, &base, &table );
        if (RtlVirtualUnwind2(""", """        if ((context.ContextFlags & CONTEXT_UNWOUND_TO_CALL) && RtlIsEcCode( pc )) pc -= 4;
        {
            extern void *xlate_ios_jit_rev( void *ptr );
            pc = (ULONG_PTR)xlate_ios_jit_rev( (void *)pc );
        }
        func = RtlLookupFunctionEntry( pc, &base, &table );
        if (RtlVirtualUnwind2("""),
])
# A 32-bit game's Direct3D 9 buffers are copied for the graphics chip, a vertex buffer whole before every draw after a lock. Unity and others keep one
# of some MB, and lock a bit of it for each draw. As with Madeira's index buffers, only what the draw reads is copied, told by its indices.
swap("dxmt/src/d3d9/d3d9_buffer.hpp", [
    ("  // splitting one.\n  void refreshWholeMirror();\n",
     "  // splitting one.\n  void refreshWholeMirror();\n  // The same for the bytes one draw reads, for the reasons given at MTLD3D9IndexBuffer::refreshRange.\n  void refreshRange(int64_t begin, int64_t end);\n"
     "  bool\n  wantsRange() const {\n    return m_dirty && !m_direct && m_hostPtr && (m_usage & D3DUSAGE_DYNAMIC);\n  }\n"),
    ("  // See MTLD3D9VertexBuffer::m_dirty and ::m_writeLocked.\n",
     "  // refreshRange: as in MTLD3D9IndexBuffer, and how much it stored since the last lock.\n  bool m_renameDue = false;\n  bool m_renameEachStore = false;\n"
     "  UINT m_currentBegin = 0;\n  UINT m_currentEnd = 0;\n  uint64_t m_stored = 0;\n  // See MTLD3D9VertexBuffer::m_dirty and ::m_writeLocked.\n"),
])
swap("dxmt/src/d3d9/d3d9_buffer.cpp", [
    ("    m_dirty = true;\n    m_writeLocked = true;\n  }\n",
     """    m_dirty = true;
    m_writeLocked = true;
    m_currentBegin = m_currentEnd = 0;
    m_stored = 0;
    if (!(Flags & D3DLOCK_NOOVERWRITE))
      m_renameDue = m_renameEachStore = true;
  }
"""),
    ("  if (m_lockCount.decrement() == 0)\n    m_writeLocked = false;\n", "  if (m_lockCount.decrement() == 0)\n    m_writeLocked = m_renameEachStore = false;\n"),
    ("void\nMTLD3D9VertexBuffer::markLosable() {", """void
MTLD3D9VertexBuffer::refreshRange(int64_t begin, int64_t end) {
  if (!wantsRange())
    return refreshWholeMirror();
  begin = std::max<int64_t>(begin, 0);
  end = std::min<int64_t>(end, m_size);
  if (begin >= end || (!m_writeLocked && begin >= m_currentBegin && end <= m_currentEnd))
    return;
  const UINT size = static_cast<UINT>(end - begin);
  // Many draws from places far apart would store the same bytes again and again.
  if (!m_writeLocked && m_stored + size > m_size / 2)
    return refreshWholeMirror();
  if (m_renameDue) {
    if (FAILED(renameDynamicBuffer(
            m_device, m_dynamic.ptr(), m_device->m_currentCmdSeq,
            m_device->m_cachedSignaled.load(std::memory_order_acquire)
        )))
      return refreshWholeMirror();
    m_renameDue = m_renameEachStore;
    m_currentBegin = m_currentEnd = 0;
  }
  const uint32_t sub = m_dynamic->immediateSuballocation();
  auto store = [&](UINT from, UINT to) {
    if (from >= to)
      return;
    m_dynamic->immediateName()->updateContents(from, static_cast<const char *>(m_hostPtr) + from, to - from, sub);
    m_stored += to - from;
  };
  UINT lo = static_cast<UINT>(begin), hi = static_cast<UINT>(end);
  const bool grow = !m_writeLocked && m_currentBegin < m_currentEnd && begin <= int64_t(m_currentEnd) + size &&
                    int64_t(m_currentBegin) <= end + size;
  if (grow) {
    lo = std::min(lo, m_currentBegin);
    hi = std::max(hi, m_currentEnd);
    store(lo, m_currentBegin);
    store(m_currentEnd, hi);
  } else {
    store(lo, hi);
  }
  if (m_writeLocked)
    return;
  if (grow || hi - lo >= m_currentEnd - m_currentBegin) {
    m_currentBegin = lo;
    m_currentEnd = hi;
  }
  if (m_currentBegin == 0 && m_currentEnd == m_size)
    m_dirty = false;
}

void
MTLD3D9VertexBuffer::markLosable() {"""),
])
swap("dxmt/src/d3d9/d3d9_device.hpp", [
    ("  D3D9DrawCapture BuildDrawCapture(UINT ib_begin = 0, UINT ib_end = UINT_MAX);\n",
     "  // Likewise the vertices it reads, of which there are none known by default.\n"
     "  D3D9DrawCapture BuildDrawCapture(UINT ib_begin = 0, UINT ib_end = UINT_MAX, int64_t first_vertex = 0, int64_t vertices = -1);\n"),
])
swap("dxmt/src/d3d9/d3d9_device.cpp", [
    ("MTLD3D9Device::BuildDrawCapture(UINT ib_begin, UINT ib_end) {\n", "MTLD3D9Device::BuildDrawCapture(UINT ib_begin, UINT ib_end, int64_t first_vertex, int64_t vertices) {\n"),
    ("    if (auto *vb = m_vertexBuffers[s].ptr())\n      vb->refreshWholeMirror();\n",
     """    auto *vb = m_vertexBuffers[s].ptr();
    if (!vb)
      continue;
    const int64_t stride = m_streamStrides[s];
    if (vertices <= 0 || !vb->wantsRange() || !stride || (m_streamFreq[s] & D3DSTREAMSOURCE_INSTANCEDATA)) {
      vb->refreshWholeMirror();
      continue;
    }
    // A vertex may reach beyond the distance to the next one.
    int64_t reach = stride;
    const auto *decl = m_vertexDeclaration.ptr();
    for (UINT i = 0; decl && i < decl->elementCount(); ++i)
      if (decl->elements()[i].Stream == s)
        reach = std::max<int64_t>(reach, decl->elements()[i].Offset + 16);
    const int64_t begin = m_streamOffsets[s] + first_vertex * stride;
    vb->refreshRange(begin, begin + (vertices - 1) * stride + reach);
"""),
    ("  UINT vertex_count = prim_to_vertex_count(PrimitiveType, PrimitiveCount);\n  BatchedDraw draw{};\n  draw.cap = BuildDrawCapture(0, 0);\n",
     "  UINT vertex_count = prim_to_vertex_count(PrimitiveType, PrimitiveCount);\n  BatchedDraw draw{};\n  draw.cap = BuildDrawCapture(0, 0, StartVertex, vertex_count);\n"),
    ("  draw.cap = BuildDrawCapture(static_cast<UINT>(ib_begin), static_cast<UINT>(ib_end));\n",
     """  int64_t first_vertex = 0, vertices = -1;
  bool ranges = false;
  for (uint32_t s = 0; s < D3D9_MAX_VERTEX_STREAMS && !ranges; ++s)
    ranges = m_vertexBuffers[s].ptr() && m_vertexBuffers[s]->wantsRange() && ib_end - ib_begin < m_vertexBuffers[s]->size() / 4;
  if (const char *indices = ranges ? static_cast<const char *>(m_indexBuffer->hostPointer()) : nullptr) {
    uint32_t least = UINT_MAX, most = 0;
    auto look = [&](const auto *index, size_t count) {
      auto lo = index[0], hi = index[0];
      for (size_t i = 1; i < count; ++i) {
        lo = std::min(lo, index[i]);
        hi = std::max(hi, index[i]);
      }
      least = lo;
      most = hi;
    };
    if (const size_t count = (ib_end - ib_begin) / ib_index_size) {
      if (ib_index_size == 4)
        look(reinterpret_cast<const uint32_t *>(indices + ib_begin), count);
      else
        look(reinterpret_cast<const uint16_t *>(indices + ib_begin), count);
      first_vertex = int64_t(BaseVertexIndex) + least;
      vertices = int64_t(most) - least + 1;
    }
  }
  draw.cap = BuildDrawCapture(static_cast<UINT>(ib_begin), static_cast<UINT>(ib_end), first_vertex, vertices);
"""),
])
# FEX counts for its developers what programs use, in the middle of the translated code: with 32-bit ones each copy or fill had two atomic writes more
for kind in ["arm64ec", "wow64"]:
    swap(f"build/fex-{kind}/build.sh", [(" -DBUILD_TESTING=OFF", " -DENABLE_OFFLINE_TELEMETRY=OFF -DBUILD_TESTING=OFF"), ("    -DBUILD_TESTING=OFF", "    -DENABLE_OFFLINE_TELEMETRY=OFF -DBUILD_TESTING=OFF")])
# A combo box's list is a window on the desktop that keeps its WS_CHILD style: being on the desktop is what counts. And windows lie over each other in
# Windows' order, not in the order they first drew in.
swap("build/win32u-unix/driver_ios.c", [
    ("""        || (winios_game_windows() && !(get_window_long( hwnd, GWL_STYLE ) & WS_CHILD)
            && NtUserGetAncestor( hwnd, GA_PARENT ) == get_desktop_window())))
""", """        || (winios_game_windows() && NtUserGetAncestor( hwnd, GA_PARENT ) == get_desktop_window())))
"""),
    ("""        if (visible && surface && winios_game_windows()) winios_note_dialog_thread( hwnd, v );
""", """        if (visible && (!(swp_flags & SWP_NOZORDER) || (swp_flags & SWP_SHOWWINDOW)) && winios_game_windows())
        {
            HWND list[256];
            ULONG count = 0;
            if (!NtUserBuildHwndList( 0, 0, FALSE, TRUE, 0, ARRAY_SIZE(list), list, &count ) && count) winios_window_order( list, count - 1 );
        }
        if (visible && surface && winios_game_windows()) winios_note_dialog_thread( hwnd, v );
"""),
    ("""extern void winios_window_visibility( HWND hwnd, int visible ) __attribute__((weak));
""", """extern void winios_window_visibility( HWND hwnd, int visible ) __attribute__((weak));
extern void winios_window_order( HWND *windows, int count );
"""),
])
swap("app/Madeira/Winios/Winios.m", [
    # Into the game's window. The one with the keyboard can be Steam's, and then a game's dialog was over Steam's menus.
    ("""        for (UIWindow *w in UIApplication.sharedApplication.windows) {
            if (w.isKeyWindow) { win = w; break; }
        }
        if (!win) win = UIApplication.sharedApplication.windows.firstObject;
        if (!win) return;
""", """        extern UIWindow *game_window(void);  // GameWindow.m
        win = game_window();
        if (!win) return;
"""),
    ("""/* main thread only */
static CALayer *winios_layer_for(HWND hwnd, bool create) {
""", """/* From the topmost window down. Wine thread. */
static NSDictionary<NSNumber *, NSNumber *> *g_order;
void winios_window_order(HWND *windows, int count) {
    NSMutableDictionary<NSNumber *, NSNumber *> *order = [NSMutableDictionary dictionaryWithCapacity:count];
    for (int i = 0; i < count; i++) order[@((uintptr_t)windows[i])] = @(count - i);
    dispatch_async(dispatch_get_main_queue(), ^{
        g_order = order;
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        for (NSNumber *key in g_layers) g_layers[key].zPosition = order[key].intValue;
        [CATransaction commit];
    });
}

/* main thread only */
static CALayer *winios_layer_for(HWND hwnd, bool create) {
"""),
    ("""        l.hidden = YES;
        [g_compositor_view.layer addSublayer:l];
""", """        l.hidden = YES;
        l.zPosition = g_order[key].intValue;
        [g_compositor_view.layer addSublayer:l];
"""),
])
# The real server saves the registry as it ends. Without that, what a game wrote in its last half minute was lost, and many save their options as they quit.
# It also ends what still runs first (end_all_programs, above), and goes on for half a second, to answer a thread that was only just starting.
swap("build/wineserver/fd_ios.c", [
    ("""            if (g_wineserver_should_stop)
            {
""", """            static unsigned long long stop_at;
            if (g_wineserver_should_stop)
            {
                extern void end_all_programs( int last );
                if (!stop_at) stop_at = clock_gettime_nsec_np( CLOCK_MONOTONIC ) + 500000000ull;
                end_all_programs( clock_gettime_nsec_np( CLOCK_MONOTONIC ) >= stop_at );
            }
            if (stop_at && clock_gettime_nsec_np( CLOCK_MONOTONIC ) >= stop_at)
            {
                extern void flush_registry(void);
                flush_registry();
"""),
    ("            if (!active_users) { ws_log(", "            if (!active_users) { extern void flush_registry(void); flush_registry(); ws_log("),
])
# On a PC explorer.exe owns the desktop's window and answers what programs send to it. Here nobody does, and a dialog box that names the desktop as its owner
# waited for ever: the usual answers come from the sender's own thread.
swap("build/win32u-unix/message_ios.c", [
    ("""    if (is_exiting_thread( info->dest_tid )) return FALSE;

    if (info->params && info->dest_tid == GetCurrentThreadId() &&
""", """    if (is_exiting_thread( info->dest_tid )) return FALSE;
    if (info->dest_tid != GetCurrentThreadId() && is_desktop_window( info->hwnd ))
    {
        switch (info->msg)
        {
        case WM_CLOSE: case WM_SYSCOMMAND: case WM_PAINT: case WM_SETTINGCHANGE: case WM_PARENTNOTIFY: break;
        case WM_NCHITTEST: result = HTCLIENT; break;
        case WM_ERASEBKGND: result = 1; break;
        default: result = default_window_proc( info->hwnd, info->msg, info->wparam, info->lparam, ansi );
        }
        if (info->type == MSG_CALLBACK && info->callback)
            call_sendmsg_callback( info->callback, info->hwnd, info->msg, info->data, result );
        if (res_ptr) *res_ptr = result;
        return TRUE;
    }

    if (info->params && info->dest_tid == GetCurrentThreadId() &&
"""),
])
# Full screen as in DXVK (EnterFullscreenMode, D3D9Ex::CreateDeviceEx): a device made full screen brings its window to the front once; every switch hooks the
# device's window first and changes it with the filter on, and a windowed device has no hook. The other way round the game saw the WM_SIZE of the switch, and
# Unity 4 answers that with a Reset of its own, inside the first one, and then finds no screen size that works (The Expendabros, from its second start on).
swap("dxmt/src/d3d9/d3d9_device.cpp", [
    ("""  SetWindowPos(focus, nullptr, 0, 0, 0, 0, SWP_NOSIZE | SWP_NOMOVE);
""", ""),
    ("""  HWND focus = m_creationParams.hFocusWindow;
  if (!focus)
    focus = fallbackWindow;
#ifdef DXMT_MADEIRA""", """  HWND focus = fallbackWindow;
  if (!focus)
    focus = m_creationParams.hFocusWindow;
#ifdef DXMT_MADEIRA"""),
    ("""    enterFullscreenWindow(effectiveWindow, validatedParams.BackBufferWidth, validatedParams.BackBufferHeight);
    hookFocusWindowProc(effectiveWindow);""", """#ifndef DXMT_MADEIRA
    if (HWND front = focusWindow ? focusWindow : effectiveWindow; front && IsWindow(front))
      SetWindowPos(front, nullptr, 0, 0, 0, 0, SWP_NOSIZE | SWP_NOMOVE);
#endif
    hookFocusWindowProc(effectiveWindow);
    enterFullscreenWindow(effectiveWindow, validatedParams.BackBufferWidth, validatedParams.BackBufferHeight);"""),
    ("""      enterFullscreenWindow(effectiveWindow, m_presentParams.BackBufferWidth, m_presentParams.BackBufferHeight);
      hookFocusWindowProc(effectiveWindow);""", """      if (m_focusWindow != effectiveWindow)
        unhookFocusWindowProc();
      hookFocusWindowProc(effectiveWindow);
      enterFullscreenWindow(effectiveWindow, m_presentParams.BackBufferWidth, m_presentParams.BackBufferHeight);"""),
    ("""      leaveFullscreenWindow();
      unhookFocusWindowProc();""", """      unhookFocusWindowProc();
      leaveFullscreenWindow();"""),
])
swap("dxmt/src/d3d9shim/d3d9shim_object.h", [("    HWND           focus_window;", "    HWND           hooked_window;" + chr(10) + "    HWND           focus_window;")])
swap("dxmt/src/d3d9shim/d3d9shim_window.c", [
    ("""    focus = extra->focus_window;
    if (!focus)
        focus = fallback;
""", """    focus = fallback;
    if (!focus)
        focus = extra->focus_window;
"""),
    ("""    SetWindowPos(focus, NULL, 0, 0, 0, 0, SWP_NOSIZE | SWP_NOMOVE);
""", ""),
    ("    extra->focus_window = focus;", "    extra->hooked_window = focus;"),
    ("""    focus = extra->focus_window;
    extra->focus_hooked = 0;""", """    focus = extra->hooked_window;
    extra->focus_hooked = 0;"""),
    ("""        d3d9shim_window_enter_fullscreen(dev, window, params->BackBufferWidth,
                                         params->BackBufferHeight);
        d3d9shim_window_hook_focus(dev, window);""", """        if (extra->hooked_window != window)
            d3d9shim_window_unhook_focus(dev);
        d3d9shim_window_hook_focus(dev, window);
        d3d9shim_window_enter_fullscreen(dev, window, params->BackBufferWidth,
                                         params->BackBufferHeight);"""),
    ("""    } else {
        d3d9shim_window_leave_fullscreen(dev);""", """    } else {
        d3d9shim_window_unhook_focus(dev);
        d3d9shim_window_leave_fullscreen(dev);"""),
])
swap("dxmt/src/d3d9shim/d3d9shim_custom.c", [("""    d3d9shim_window_hook_focus(dev, device_window);
    if (!parameters->Windowed)
        d3d9shim_window_enter_fullscreen(dev, device_window,
                                         parameters->BackBufferWidth,
                                         parameters->BackBufferHeight);
    else""", """    if (!parameters->Windowed) {
        SetWindowPos(focus_window ? focus_window : device_window, NULL, 0, 0, 0, 0, SWP_NOSIZE | SWP_NOMOVE);
        d3d9shim_window_hook_focus(dev, device_window);
        d3d9shim_window_enter_fullscreen(dev, device_window,
                                         parameters->BackBufferWidth,
                                         parameters->BackBufferHeight);
    } else""")])
# setup has put Madeira's own patch in, and what is above builds on it: the patch cannot be recognised any more.
swap("build/dxmt-ios/build.sh", [('bash "$REPO_ROOT/build/dxmt-patches/apply.sh"', ': # patched in setup')])
# The LuaJIT that stands in for those of LOVE games (inside.sh lua) lies beside this library, as the rest of our files does.
swap("build/wineserver/luajit_compat.c", [
    ("#include <fcntl.h>", "#include <dlfcn.h>" + chr(10) + "#include <fcntl.h>"),
    ("""    const char *bundle = getenv( "WINEDLLPATH" );
    char path[4096];
""", """    char path[4096], bundle[4096] = "";
    Dl_info at;
"""),
    ("""    if (!bundle || snprintf(""", """    if (dladdr( (void *)madeira_luajit_compat_fd, &at ) && at.dli_fname) strlcpy( bundle, at.dli_fname, sizeof(bundle) );
    if (strrchr( bundle, '/' )) *strrchr( bundle, '/' ) = 0;
    if (!*bundle || snprintf("""),
])

# What wineboot also does at each start, which has no process here: it gives the computer its name. Without one GetComputerName fails, and with it all that
# asks who the user is or where the user's folder lies. The name is the one that SteamOS gives a Deck; the prefix came with that of the machine that made it.
swap("build/ntdll-unix/server_ios.c", [("    count = hwreg_cpu_count( peb->NumberOfProcessors );", r"""    {
        static const char user[] = "\\Registry\\User\\S-1-5-21-0-0-0-1000";
        const struct { const char *base, *key, *name, *value; } names[] =
        {
            { machine, "System\\CurrentControlSet\\Control\\ComputerName\\ComputerName", "ComputerName", "STEAMDECK" },
            { machine, "System\\CurrentControlSet\\Control\\ComputerName\\ActiveComputerName", "ComputerName", "STEAMDECK" },
            { machine, "System\\CurrentControlSet\\Services\\Tcpip\\Parameters", "Hostname", "steamdeck" },
            { user, "Volatile Environment", "USERDOMAIN", "STEAMDECK" },
            { user, "Volatile Environment", "LOGONSERVER", "\\\\STEAMDECK" },
        };
        for (i = 0; i < ARRAY_SIZE(names); i++)
        {
            if (!(key = ios_hw_key( names[i].base, names[i].key ))) continue;
            ios_hw_env_value( key, names[i].name, names[i].value );
            NtClose( key );
        }
    }
    count = hwreg_cpu_count( peb->NumberOfProcessors );""")])
# Programs give OpenGL's pinned memory (LOVE does for its vertices) pages of 4 KB, as a PC has them. Apple's chips take 16 KB ones only: not to be had, then.
swap("/work/mesa/src/gallium/drivers/zink/zink_screen.c", [("caps->resource_from_user_memory = screen->info.have_EXT_external_memory_host;",
    "caps->resource_from_user_memory = screen->info.have_EXT_external_memory_host && screen->info.ext_host_mem_props.minImportedHostPointerAlignment <= 4096;")])
# A cube map has six layers, which Mesa has counted before this counts them again: 36, and six times the memory. Newer Mesa does without.
swap("/work/mesa/src/gallium/drivers/zink/zink_resource.c", [("""
   if (templ->target == PIPE_TEXTURE_CUBE)
      ici->arrayLayers *= 6;
}""", "\n   /* six layers already */\n}")])
# A program's manifest can ask for UTF-8 as its code page (Ren'Py's does). It is read before the code pages are set up the first time: FEX's library brings
# kernelbase, which takes them as they are then. And UTF-8 has no table, so the one of the first time has to go.
swap("wine/dlls/ntdll/loader.c", [
    ("""        locale_init();
        ERR( "loader_init: [iOS] early""", """        actctx_init();
        locale_init();
        ERR( "loader_init: [iOS] early"""),
    ("""        actctx_init();
        locale_init();
        if (needs_elevation())""", """#ifndef __arm64ec__
        actctx_init();
#endif
        locale_init();
        if (needs_elevation())"""),
])
swap("wine/dlls/ntdll/locale.c", [
    ("""        if (peb64) peb64->AnsiCodePageData = PtrToUlong( ansi_ptr );
    }
""", """        if (peb64) peb64->AnsiCodePageData = PtrToUlong( ansi_ptr );
    }
    else
    {
        NtCurrentTeb()->Peb->AnsiCodePageData = NULL;
        if (peb64) peb64->AnsiCodePageData = 0;
    }
"""),
    ("""        if (peb64) peb64->OemCodePageData = PtrToUlong( oem_ptr );
    }
""", """        if (peb64) peb64->OemCodePageData = PtrToUlong( oem_ptr );
    }
    else
    {
        NtCurrentTeb()->Peb->OemCodePageData = NULL;
        if (peb64) peb64->OemCodePageData = 0;
    }
"""),
])
# Memory that is given back in part of an iPhone's page is zeroed by hand. A program may have made it read-only before (Chromium's V8: NW.js games),
# and the write would fail for ever, with the lock held that all memory calls take.
swap("build/ntdll-unix/virtual_ios.c", [
    ("""            memset( p, 0, next - p );
            zeroed += next - p;""", """            char *host = ROUND_ADDR( p, host_page_mask );
            int prot = get_unix_prot( get_host_page_vprot( p ));
            if (!(prot & PROT_WRITE)) mprotect( host, host_page_size, PROT_READ | PROT_WRITE );
            memset( p, 0, next - p );
            if (!(prot & PROT_WRITE)) mprotect( host, host_page_size, prot );
            zeroed += next - p;"""),
])
# Vulkan is always there, as in Proton (Vulkan.m). Its files are with all others (ours.txt), and need no folder of their own.
swap("app/Madeira/WineProcessBridge.m", [("            madeira_setup_vulkan(fm, prefix, bundlePath, use_arm64ec);", "            (void)madeira_setup_vulkan;")])
# OpenGL lets a program give an integer vertex input no data (GZDoom's bones): it then reads the current value, which is floats. Vulkan leaves what arrives
# undefined, but Metal refuses such a pipeline, and nothing that uses it is drawn. So zink reads those floats as integers.
swap("/work/mesa/src/gallium/drivers/zink/zink_types.h", [
    ("""   bool has_edgeflags;
   bool needs_inlining;
   struct spirv_shader *spirv;
""", """   bool has_edgeflags;
   bool needs_inlining;
   struct spirv_shader *spirv;
   uint64_t int_inputs, uint_inputs; /* droiddeck: the vertex inputs that are integers */
"""),
])
swap("/work/mesa/src/gallium/drivers/zink/zink_compiler.c", [
    ("""      nir_sort_variables_by_location(nir, nir_var_shader_out);
   }
""", """      nir_sort_variables_by_location(nir, nir_var_shader_out);
   }

   if (nir->info.stage == MESA_SHADER_VERTEX) { /* droiddeck */
      nir_foreach_shader_in_variable(var, nir) {
         enum glsl_base_type type = glsl_get_base_type(glsl_without_array_or_matrix(var->type));
         uint64_t *mask = type == GLSL_TYPE_INT ? &zs->int_inputs : type == GLSL_TYPE_UINT ? &zs->uint_inputs : NULL;
         for (unsigned i = 0; mask && i < glsl_count_attribute_slots(var->type, true); i++)
            if (var->data.driver_location + i < 64) *mask |= BITFIELD64_BIT(var->data.driver_location + i);
      }
   }
"""),
])
swap("/work/mesa/src/gallium/drivers/zink/zink_pipeline.c", [
    ("""   struct zink_rasterizer_hw_state *hw_rast_state = (void*)&state->dyn_state3;
   VkPipelineVertexInputStateCreateInfo vertex_input_state;
""", """   struct zink_rasterizer_hw_state *hw_rast_state = (void*)&state->dyn_state3;
   VkPipelineVertexInputStateCreateInfo vertex_input_state;
   VkVertexInputAttributeDescription typed[PIPE_MAX_ATTRIBS]; /* droiddeck */
"""),
    ("""      vertex_input_state.vertexAttributeDescriptionCount = state->element_state->num_attribs;
      if (!screen->info.have_EXT_extended_dynamic_state""", """      vertex_input_state.vertexAttributeDescriptionCount = state->element_state->num_attribs;
      const struct zink_shader *vs = prog->shaders[MESA_SHADER_VERTEX]; /* droiddeck */
      if (vs->int_inputs | vs->uint_inputs) {
         for (unsigned i = 0; i < state->element_state->num_attribs; i++) {
            typed[i] = state->element_state->attribs[i];
            const VkFormat f = typed[i].format;
            const uint64_t at = BITFIELD64_BIT(typed[i].location);
            if ((f == VK_FORMAT_R32_SFLOAT || f == VK_FORMAT_R32G32_SFLOAT || f == VK_FORMAT_R32G32B32_SFLOAT || f == VK_FORMAT_R32G32B32A32_SFLOAT) &&
                (at & (vs->int_inputs | vs->uint_inputs)))
               typed[i].format = (VkFormat)(f - (at & vs->int_inputs ? 1 : 2)); /* the _SINT and _UINT ones come just before */
         }
         vertex_input_state.pVertexAttributeDescriptions = typed;
      }
      if (!screen->info.have_EXT_extended_dynamic_state"""),
])
# As in Proton: a thread is not inside a call into FEX while it waits in ReadFile. It stayed so, and whoever asked for its registers waited for the read to end.
swap("wine/dlls/ntdll/signal_arm64ec.c", [
    ("""        pBTCpu64NotifyReadFile( handle, buffer, length, FALSE, 0 );
        status = syscall_NtReadFile( handle, event, apc, apc_user, io, buffer, length, offset, key );
        if (pBTCpu64NotifyReadFile) pBTCpu64NotifyReadFile( handle, buffer, length, TRUE, status );
        leave_syscall_callback();
        return status;
    }
    return syscall_NtReadFile( handle, event, apc, apc_user, io, buffer, length, offset, key );
""", """        pBTCpu64NotifyReadFile( handle, buffer, length, FALSE, 0 );
        leave_syscall_callback();
    }
    status = syscall_NtReadFile( handle, event, apc, apc_user, io, buffer, length, offset, key );
    if (pBTCpu64NotifyReadFile && enter_syscall_callback())
    {
        pBTCpu64NotifyReadFile( handle, buffer, length, TRUE, status );
        leave_syscall_callback();
    }
    return status;
"""),
])
# The next vectored handler is found after the one that runs, which may remove it (as in newer Wine).
swap("wine/dlls/ntdll/exception.c", [
    ("""        entry = entry->Flink;
        ++*handler->count;
""", """        ++*handler->count; /* droiddeck: the next one is read after the handler */
"""),
    ("""        if (!--*handler->count)  /* removed during execution */""", """        entry = handler->entry.Flink; /* droiddeck */
        if (!--*handler->count)  /* removed during execution */"""),
])
# As in Proton: an AnyCPU .NET program is an x64 process, with Mono's x64 parts. Madeira made it a plain ARM64 one, which has no mscoree.dll, and so
# ran it as 32-bit: it then picked its 32-bit DLLs, and failed where a game ships only the 64-bit ones.
swap("build/wineserver/mapping_ios.c", [
    ('snprintf( file, sizeof(file), "%s/aarch64-windows/mscoree.dll", tok )', 'snprintf( file, sizeof(file), "%s/arm64ec-windows/mscoree.dll", tok )'),
    ("""            current->process->machine = (view->image.image_flags & IMAGE_FLAGS_ComPlusNativeReady) ?
                                         native_machine : req->machine;
""", """            current->process->machine = (view->image.image_flags & IMAGE_FLAGS_ComPlusNativeReady) ?
                                         (native_machine == IMAGE_FILE_MACHINE_ARM64 ? IMAGE_FILE_MACHINE_AMD64 : native_machine) : req->machine;
"""),
])
swap("build/ntdll-unix/loader_ios.c", [
    ("    if (pe_info->image_flags & IMAGE_FLAGS_ComPlusNativeReady) machine = native_machine;\n",
     "    if (pe_info->image_flags & IMAGE_FLAGS_ComPlusNativeReady) machine = native_machine == IMAGE_FILE_MACHINE_ARM64 ? IMAGE_FILE_MACHINE_AMD64 : native_machine;\n"),
    ("            info->Machine = native_machine;\n            status = STATUS_SUCCESS;\n",
     "            info->Machine = native_machine == IMAGE_FILE_MACHINE_ARM64 ? IMAGE_FILE_MACHINE_AMD64 : native_machine;\n            status = STATUS_SUCCESS;\n"),
])
swap("build/ntdll-unix/process_ios.c", [
    ("                             ? native_machine : args->pe_info.machine;\n",
     "                             ? (native_machine == IMAGE_FILE_MACHINE_ARM64 ? IMAGE_FILE_MACHINE_AMD64 : native_machine) : args->pe_info.machine;\n"),
])
# A game that is told of fewer processors (WINE_CPU_TOPOLOGY above) is never told that it runs on one past them.
swap("build/ntdll-unix/thread_ios.c", [
    ("        pthread_cpu_number_np( &cpu_id );\n        return cpu_id;\n",
     "        pthread_cpu_number_np( &cpu_id );\n        return cpu_id % NtCurrentTeb()->Peb->NumberOfProcessors;\n"),
])
# The same for the header that is read before Wine starts: an AnyCPU .NET program names i386 there, and only its .NET header says otherwise.
swap("app/Madeira/WineProcessBridge.m", [
    ("""/* IMAGE_FILE_HEADER.Machine, read off disk (MZ -> e_lfanew -> "PE\\0\\0").
""", """/* Is the i386 image at pe an IL-only .NET one that does not ask for 32 bits? Windows runs those as 64-bit. */
static int droiddeck_anycpu(FILE *f, uint32_t pe)
{
    unsigned char head[24], opt[224], s[40], clr[20];
    uint32_t rva, at, i, sections, opt_size;

    if (fseek(f, (long)pe, SEEK_SET) || fread(head, 1, sizeof(head), f) != sizeof(head)) return 0;
    sections = head[6] | (head[7] << 8);
    opt_size = head[20] | (head[21] << 8);
    if (opt_size < sizeof(opt) || fread(opt, 1, sizeof(opt), f) != sizeof(opt)) return 0;
    if (opt[0] != 0x0b || opt[1] != 0x01 || opt[92] < 15) return 0;  /* PE32 with a .NET entry */
    memcpy(&rva, opt + 208, 4);
    if (!rva) return 0;
    for (i = 0; i < sections && i < 96; i++)
    {
        uint32_t size, start, raw;
        if (fseek(f, (long)(pe + 24 + opt_size + i * 40), SEEK_SET) || fread(s, 1, sizeof(s), f) != sizeof(s)) return 0;
        memcpy(&size, s + 8, 4);
        memcpy(&start, s + 12, 4);
        memcpy(&raw, s + 20, 4);
        if (rva < start || rva >= start + size) continue;
        at = raw + (rva - start);
        if (fseek(f, (long)at, SEEK_SET) || fread(clr, 1, sizeof(clr), f) != sizeof(clr)) return 0;
        return (clr[16] & 1) && !(clr[16] & 2);  /* IL only, not 32 bits required */
    }
    return 0;
}

/* IMAGE_FILE_HEADER.Machine, read off disk (MZ -> e_lfanew -> "PE\\0\\0").
"""),
    ("""            machine = (uint16_t)(pe[4] | (pe[5] << 8));
    }
    fclose(f);
""", """            machine = (uint16_t)(pe[4] | (pe[5] << 8));
        if (machine == 0x014c && droiddeck_anycpu(f, lfanew)) machine = 0x8664;
    }
    fclose(f);
"""),
])
# A game's own DLL gives way to Wine's when WINEDLLOVERRIDES or the registry says builtin. Madeira's loader skipped that part of load_builtin(), so only
# "disabled" did anything: it is refused as Madeira refuses other DLLs of a program's folder, and the search goes on to the system's.
swap("build/ntdll-unix/virtual_ios.c", [
    ("static BOOL ios_ucrt_shadow_refused( HANDLE handle, const struct pe_image_info *pi )\n{",
     """static BOOL droiddeck_override_refused( HANDLE handle, const struct pe_image_info *pi )
{
    struct pe_image_info *info = NULL;
    unsigned int sec_flags;
    mem_size_t full_size;
    HANDLE shared_file = 0;
    UNICODE_STRING nt_name;
    ANSI_STRING exp_name;
    BOOL ret;

    if (pi->wine_builtin || pi->wine_fakedll) return FALSE;
    memset( &nt_name, 0, sizeof(nt_name) );
    if (get_mapping_info( handle, SECTION_QUERY, &sec_flags, &full_size, &shared_file, &info, &nt_name, &exp_name )) return FALSE;
    if (shared_file) NtClose( shared_file );
    if (!info) return FALSE;
    ret = nt_name.Length && !ios_path_in_windows( nt_name.Buffer, nt_name.Length / sizeof(WCHAR) ) && get_load_order( &nt_name ) == LO_BUILTIN;
    free( info );
    return ret;
}

static BOOL ios_ucrt_shadow_refused( HANDLE handle, const struct pe_image_info *pi )
{"""),
    ("    if (!status && is_image && ios_ucrt_shadow_refused( handle, &image_info ))\n",
     "    if (!status && is_image && (ios_ucrt_shadow_refused( handle, &image_info ) || droiddeck_override_refused( handle, &image_info )))\n"),
])
# As Proton does (there for a few games, under the same name): an overlapped read takes about as long as one from a disk. Games whose streaming code breaks
# when a read is done at once need it.
swap("wine/dlls/ntdll/unix/file.c", [
    ("""        if (offset && offset->QuadPart != FILE_USE_FILE_POINTER_POSITION)
        {
            /* async I/O doesn't make sense on regular files */
            while ((result = virtual_locked_pread(""",
     """        if (async_read && length && !apc)
        {
            const char *slow = getenv( "WINE_SIMULATE_ASYNC_READ" );
            if (slow && atoi( slow )) usleep( 1000 );
        }

        if (offset && offset->QuadPart != FILE_USE_FILE_POINTER_POSITION)
        {
            /* async I/O doesn't make sense on regular files */
            while ((result = virtual_locked_pread("""),
])

# 3 of FEX's 4 GB are held for a 32-bit program when the game's folder has one, also a helper such as SUPERHOT's ffmpeg.exe. A 64-bit program that filled the
# rest got nothing, and FEX wrote into the null it was given: give it the held part before it fails.
swap("build/ntdll-unix/virtual_ios.c", [
    ("""                if ((ptr = find_reserved_free_area_outside_preloader( a_start, a_end, size, top_down, align_mask ))) break;
                continue;
""",
     """                if ((ptr = find_reserved_free_area_outside_preloader( a_start, a_end, size, top_down, align_mask ))) break;
                if (fex_arena_request_is_own( limit_low, limit_high ) && a_end != end &&
                    (ptr = find_reserved_free_area_outside_preloader( a_start, end, size, top_down, align_mask ))) break;
                continue;
"""),
])

# win32u's screen DC lasts for the session, but its attributes were in the memory of the program that first asked for it: after that one ended, the next to read
# the system's metrics crashed (DmC's install script, at the second Visual C++ setup).
swap("wine/dlls/win32u/dc.c", [
    ("""static DC_ATTR *alloc_dc_attr(void)
{
    struct dc_attr_bucket *bucket;
    DC_ATTR *dc_attr = NULL;
""",
     """__thread int session_dc_wanted;  /* sysparams_ios.c */

static DC_ATTR *alloc_dc_attr(void)
{
    struct dc_attr_bucket *bucket;
    DC_ATTR *dc_attr = NULL;
    if (session_dc_wanted) return calloc( 1, sizeof(*dc_attr) );  /* in no program's memory; free_dc_attr leaves it */
"""),
])
swap("build/win32u-unix/sysparams_ios.c", [
    ("""        dc = NtGdiOpenDCW( NULL, NULL, NULL, 0, TRUE, NULL, NULL, NULL );
""",
     """        extern __thread int session_dc_wanted;  /* dc.c */
        session_dc_wanted = 1;
        dc = NtGdiOpenDCW( NULL, NULL, NULL, 0, TRUE, NULL, NULL, NULL );
        session_dc_wanted = 0;
"""),
])

# Windows finds any installed device by its ID. Wine only found one that the program had already listed, and DmC asks for the graphics adapter until it is found.
swap("wine/dlls/setupapi/devinst.c", [
    ("""        *devinst = ret;
        return CR_SUCCESS;
    }

    return CR_NO_SUCH_DEVNODE;
}
""",
     """        *devinst = ret;
        return CR_SUCCESS;
    }
    else
    {
        HKEY enum_key, key;
        LSTATUS err = RegOpenKeyExW(HKEY_LOCAL_MACHINE, L"System\\\\CurrentControlSet\\\\Enum", 0, KEY_READ, &enum_key);
        if (!err)
        {
            err = RegOpenKeyExW(enum_key, device_id, 0, KEY_READ, &key);
            RegCloseKey(enum_key);
        }
        if (!err)
        {
            RegCloseKey(key);
            *devinst = alloc_devinst_for_device_id(device_id);
            return CR_SUCCESS;
        }
    }

    return CR_NO_SUCH_DEVNODE;
}
"""),
])

# A program's read of its own memory at a bad address has to fail, not fault: the fault was not caught on the stack of the call, and DmC's crash report of a null
# pointer ended its main thread, which left the last picture on the screen.
swap("build/ntdll-unix/virtual_ios.c", [
    ("""        __TRY
        {
            memmove( buffer, addr, size );
            status = STATUS_SUCCESS;
        }
        __EXCEPT
        {
            status = STATUS_PARTIAL_COPY;
            size = 0;
        }
        __ENDTRY
""",
     """        mach_vm_size_t got = 0;
        if (!size || mach_vm_read_overwrite( mach_task_self(), (mach_vm_address_t)addr, size, (mach_vm_address_t)buffer, &got ) == KERN_SUCCESS)
            status = STATUS_SUCCESS;
        else
        {
            status = STATUS_PARTIAL_COPY;
            size = 0;
        }
"""),
])

# As Windows and Proton: a program whose manifest does not name Windows 10 is told 6.2. Madeira left that out for the Windows Steam client, which does not run
# here, and because programs had no activation context, which they have now (above). DmC knows nothing newer than 6.x and crashed on 10.
swap("build/wineserver/mach_ios.c", [
    ("""/* write data to a process memory space */
int write_process_memory(""",
     """/* The one byte that says a program is being debugged: all programs are in this task, which the writes below refuse for the others. */
int ios_write_peb_byte( struct process *process, client_ptr_t ptr, char data )
{
    kern_return_t ret;

    if (process->unix_pid != getpid()) { set_error( STATUS_ACCESS_DENIED ); return 0; }
    ret = mach_vm_write( mach_task_self(), (mach_vm_address_t)ptr, (vm_offset_t)&data, 1 );
    mach_set_error( ret );
    return ret == KERN_SUCCESS;
}

/* write data to a process memory space */
int write_process_memory("""),
])
# A program may start itself again as its own debugger (Metal Gear Solid V does): the new one's start was refused when its flag could not be set, and it ended.
swap("wine/server/process.c", [
    ("""    /* BeingDebugged flag is the byte at offset 2 in the PEB */
""",
     """    /* BeingDebugged flag is the byte at offset 2 in the PEB */
    {
        extern int ios_write_peb_byte( struct process *process, client_ptr_t ptr, char data );
        if (peb32 && !ios_write_peb_byte( process, peb32 + 2, data )) return 0;
        return ios_write_peb_byte( process, process->peb + 2, data );
    }
"""),
])
# iOS gives a BRK other codes than TRAP_BRKPT, and it then counted as an illegal instruction: DbgBreakPoint, which ntdll runs at the start of a debugged
# program, was not caught.
swap("build/ntdll-unix/signal_arm64_ios.c", [
    ("""    switch (siginfo->si_code)
    {
    case TRAP_TRACE:
        rec.ExceptionCode = EXCEPTION_SINGLE_STEP;
        break;
    case TRAP_BRKPT:
""",
     """    switch (!(PC_sig( context ) & 3) && (*(ULONG *)PC_sig( context ) & 0xffe0001f) == 0xd4200000 ? TRAP_BRKPT : siginfo->si_code)
    {
    case TRAP_TRACE:
        rec.ExceptionCode = EXCEPTION_SINGLE_STEP;
        break;
    case TRAP_BRKPT:
"""),
])
# A trap's address is in the code pool's copy of its module, and was passed on as it was: neither the debugger nor the handlers around it knew it was ntdll's.
# And the emulator's own traps (how it raises what an x64 program raises) reached a debugger as illegal instructions: Metal Gear Solid V's guard process
# never saw the program's breakpoint. ntdll tells the debugger instead, once the emulator has made the trap what the program raised, as on Windows.
swap("build/ntdll-unix/thread_ios.c", [
    ("""    if (!peb->BeingDebugged) return 0;  /* no debugger present */
""",
     """    NtCurrentTeb()->Instrumentation[2] = NULL;  /* nothing left to tell of an emulator trap */
    if (!peb->BeingDebugged) return 0;  /* no debugger present */
"""),
])
swap("wine/dlls/ntdll/signal_arm64ec.c", [
    ("""    if (pResetToConsistentState) pResetToConsistentState( rec, &context->AMD64_Context, arm_ctx );
""",
     """    if (pResetToConsistentState) pResetToConsistentState( rec, &context->AMD64_Context, arm_ctx );
    if (NtCurrentTeb()->Instrumentation[2] && NtCurrentTeb()->Peb->BeingDebugged && !RtlIsEcCode( arm_ctx->Pc ))
    {
        NtCurrentTeb()->Instrumentation[2] = NULL;
        NtRaiseException( rec, &context->AMD64_Context, TRUE );
    }
"""),
])
swap("build/ntdll-unix/signal_arm64_ios.c", [
    ("""    ios_note_guest_delivery( (uint64_t)pthread_mach_thread_np( pthread_self() ) );   /* restarts [fault-stuck] */

    status = send_debug_event( rec, context, TRUE, TRUE );
""",
     """    ios_note_guest_delivery( (uint64_t)pthread_mach_thread_np( pthread_self() ) );   /* restarts [fault-stuck] */

    {
        extern uint64_t ios_jit_reverse_translate( uint64_t addr, uint64_t *module_base );
        extern void *ios_jit_rx_base_global;
        extern size_t ios_jit_pool_size_global;
        uint64_t pc = (uint64_t)(uintptr_t)rec->ExceptionAddress;
        uint64_t pe = ios_jit_reverse_translate( pc, NULL );

        if (pe) rec->ExceptionAddress = (void *)(uintptr_t)pe;
        /* (brk #0xcafe is its suspend check, which its DLL has too) */
        NtCurrentTeb()->Instrumentation[2] = (void *)(ULONG_PTR)(is_arm64ec() &&
                                             pc - (uint64_t)(uintptr_t)ios_jit_rx_base_global < ios_jit_pool_size_global &&
                                             (!pe || *(const unsigned int *)(uintptr_t)pc == 0xd4395fc0));
    }

    status = NtCurrentTeb()->Instrumentation[2] ? STATUS_SUCCESS : send_debug_event( rec, context, TRUE, TRUE );
"""),
])
# A program that starts itself again (Metal Gear Solid V's guard, which debugs the copy) reads the copy at addresses of its own image: Windows loads an image
# at the same base in both, which one address space cannot, so it read itself. Those addresses are moved to where the other one has the image.
swap("build/ntdll-unix/virtual_ios.c", [
    ("""/***********************************************************************
 *             NtReadVirtualMemory   (NTDLL.@)
""",
     """static const void *ios_other_image_address( HANDLE process, const void *addr )
{
    const char *own = NtCurrentTeb()->Peb->ImageBaseAddress, *other = NULL;
    const IMAGE_NT_HEADERS *nt = (const IMAGE_NT_HEADERS *)(own + ((const IMAGE_DOS_HEADER *)own)->e_lfanew);
    IMAGE_NT_HEADERS theirs;
    IMAGE_DOS_HEADER dos;
    PROCESS_BASIC_INFORMATION info;
    mach_vm_size_t got;

    if (process == GetCurrentProcess()) return addr;
    if ((const char *)addr < own || (const char *)addr >= own + nt->OptionalHeader.SizeOfImage) return addr;
    if (NtQueryInformationProcess( process, ProcessBasicInformation, &info, sizeof(info), NULL )) return addr;
    if (mach_vm_read_overwrite( mach_task_self(), (mach_vm_address_t)&info.PebBaseAddress->ImageBaseAddress, sizeof(other),
                                (mach_vm_address_t)&other, &got ) || other == own) return addr;
    if (mach_vm_read_overwrite( mach_task_self(), (mach_vm_address_t)other, sizeof(dos), (mach_vm_address_t)&dos, &got )) return addr;
    if (mach_vm_read_overwrite( mach_task_self(), (mach_vm_address_t)(other + dos.e_lfanew), sizeof(theirs), (mach_vm_address_t)&theirs, &got )) return addr;
    if (theirs.FileHeader.TimeDateStamp != nt->FileHeader.TimeDateStamp ||
        theirs.OptionalHeader.SizeOfImage != nt->OptionalHeader.SizeOfImage) return addr;
    return other + ((const char *)addr - own);
}


/***********************************************************************
 *             NtReadVirtualMemory   (NTDLL.@)
"""),
    ("""    else
    {
        SERVER_START_REQ( read_process_memory )
        {
            req->handle = wine_server_obj_handle( process );
            req->addr   = wine_server_client_ptr( addr );
""",
     """    else
    {
        addr = ios_other_image_address( process, addr );
        SERVER_START_REQ( read_process_memory )
        {
            req->handle = wine_server_obj_handle( process );
            req->addr   = wine_server_client_ptr( addr );
"""),
    ("""    if (virtual_check_buffer_for_read( buffer, size ))
    {
        SERVER_START_REQ( write_process_memory )
""",
     """    if (virtual_check_buffer_for_read( buffer, size ) && ios_other_image_address( process, addr ) != addr)
    {
        /* Writes into other programs are refused (below); into the other copy of this one's image they are what the guard is for. */
        if (mach_vm_write( mach_task_self(), (mach_vm_address_t)ios_other_image_address( process, addr ), (vm_offset_t)buffer, size ))
        {
            status = STATUS_PARTIAL_COPY;
            size = 0;
        }
        else status = STATUS_SUCCESS;
    }
    else if (virtual_check_buffer_for_read( buffer, size ))
    {
        SERVER_START_REQ( write_process_memory )
"""),
])
# The handler around the breakpoint a debugged program starts with gets an x64 context here, and stepped over it at the ARM64 offset: it ran again for ever.
f = ROOT / "wine/dlls/ntdll/signal_arm64ec.c"
s = f.read_text()
start = s.index('__ASM_GLOBAL_FUNC( "#process_breakpoint",')
end = s.index('"ret" )', start)
old = s[start:end]
new = old.replace("[x2, #0x108]", "[x2, #0xf8]").replace("context->Pc", "context->Rip")
if old != new: f.write_text(s[:start] + new + s[end:])
f = ROOT / "wine/dlls/kernelbase/version.c"
s = f.read_text()
start = s.find("    /* iOS-Madeira (task #29, 2026-07-10): never apply")
if start >= 0:
    end = s.index("    return TRUE;\n", start) + len("    return TRUE;\n")
    f.write_text(s[:start] + s[end:].lstrip("\n"))
# The Windows half of a graphics library runs from a copy of its image in the code pool, so the methods in its objects' tables are addresses outside the
# library. Metal Gear Solid V takes a device context like that for a hooked one, and quits without a word. Name them in the image the loader knows:
# a call there ends up at the same code.
swap("dxmt/src/d3d11/d3d11_context.hpp", [
    ("""std::unique_ptr<MTLD3D11DeviceContextBase>
InitializeImmediateContext""",
     """extern "C" IMAGE_DOS_HEADER __ImageBase;

// A copy of a context's table with its COM methods (ID3D11DeviceContext4's 149) at the addresses they have in d3d11.dll as it is loaded.
inline char **MethodsInImage(char **table) {
  constexpr size_t kBefore = 2, kMethods = 149, kRoom = 512;  // Itanium keeps two words before the table
  auto *copy_of = reinterpret_cast<char *>(&__ImageBase);
  auto *loaded = reinterpret_cast<char *>(GetModuleHandleW(L"d3d11.dll"));
  if (!loaded || loaded == copy_of)
    return table;
  auto size = reinterpret_cast<IMAGE_NT_HEADERS *>(copy_of + __ImageBase.e_lfanew)->OptionalHeader.SizeOfImage;
  auto **named = new char *[kBefore + kRoom]();
  for (size_t i = 0; i < kBefore + kRoom; i++) {
    char **from = table - kBefore + i;
    if (reinterpret_cast<char *>(from + 1) > copy_of + size)
      break;
    named[i] = *from;
    if (i >= kBefore && i < kBefore + kMethods && named[i] >= copy_of && named[i] < copy_of + size)
      named[i] = loaded + (named[i] - copy_of);
  }
  return named + kBefore;
}

// One copy serves all contexts of a class.
template <typename Context> void NameMethodsInImage(Context *context) {
  auto **&table = *reinterpret_cast<char ***>(static_cast<MTLD3D11DeviceContextBase *>(context));
  static char **named = MethodsInImage(table);
  table = named;
}

std::unique_ptr<MTLD3D11DeviceContextBase>
InitializeImmediateContext"""),
])
swap("dxmt/src/d3d11/d3d11_context_imm.cpp", [
    ("""  return std::make_unique<MTLD3D11ImmediateContext>(pDevice, cmd_queue);
""",
     """  auto context = std::make_unique<MTLD3D11ImmediateContext>(pDevice, cmd_queue);
  NameMethodsInImage(context.get());
  return context;
"""),
])
swap("dxmt/src/d3d11/d3d11_context_def.cpp", [
    ("""  return new MTLD3D11DeferredContext(pDevice, ContextFlags);
""",
     """  auto *context = new MTLD3D11DeferredContext(pDevice, ContextFlags);
  NameMethodsInImage(context);
  return context;
"""),
])

# A system library runs from a copy of its image (the pool) with its own .data, and its code reaches its own variables there. A program that imports
# one (std::cout, msvcrt's _environ) was given the address in the image, which nothing ever sets up. ntdll's are kept in step by other means.
swap("wine/dlls/ntdll/loader.c", [
    ("""        return find_forwarded_export( module, (const char *)proc, load_path, importer, is_dynamic );

    if (TRACE_ON(snoop))""",
     """        return find_forwarded_export( module, (const char *)proc, load_path, importer, is_dynamic );

#ifdef __arm64ec__
    {
        extern void *xlate_ios_jit( void *ptr );
        extern IMAGE_DOS_HEADER __ImageBase;  /* ntdll's own, in the copy that this runs from */
        const IMAGE_NT_HEADERS *nt = RtlImageNtHeader( module );
        const IMAGE_SECTION_HEADER *sec = IMAGE_FIRST_SECTION( nt );
        void *copy = xlate_ios_jit( module );
        DWORD i, rva = functions[ordinal];

        for (i = 0; copy != (void *)module && copy != (void *)&__ImageBase && module != (HMODULE)&__ImageBase
                    && i < nt->FileHeader.NumberOfSections; i++)
        {
            if (rva < sec[i].VirtualAddress || rva - sec[i].VirtualAddress >= sec[i].Misc.VirtualSize) continue;
            if (sec[i].Characteristics & IMAGE_SCN_MEM_WRITE) proc = xlate_ios_jit( proc );
            break;
        }
    }
#endif

    if (TRACE_ON(snoop))"""),
])
# The desktop window belongs to whichever program asked for it first: no explorer.exe runs here. That program looked for it among its own windows, found
# nothing, and so found no top-level window above any control: every click on a button was thrown away (EA's installer, its "Let's go").
swap("wine/dlls/win32u/window.c", [
    ("""NTUSER_OBJ_WINDOW )) == WND_OTHER_PROCESS)
    {
        if (is_desktop_window( hwnd )) win = WND_DESKTOP;""",
     """NTUSER_OBJ_WINDOW )) == WND_OTHER_PROCESS || !win)
    {
        if (is_desktop_window( hwnd )) win = WND_DESKTOP;"""),
])
# A finished overlapped read or write whose thread was busy, with no other thread to hand it to, was thrown away: the event fired and nothing had
# been read (a pipe or socket then looks closed). Windows' own Linux side interrupts the thread with a signal, which iOS cannot send. It now waits
# for that thread's next wait, which Madeira can do but had switched off (EA's installer: error 1603; wine/tests/pipetest.c).
swap("wine/server/thread.c", [
    ("enabled = e && e[0] == '1';\n        if (enabled)\n            fprintf( stderr, \"[apc-requeue] MADEIRA_APC_BUSY_QUEUE=1:",
     "enabled = !(e && e[0] == '0');\n        if (enabled)\n            fprintf( stderr, \"[apc-requeue] MADEIRA_APC_BUSY_QUEUE on:"),
])
# Variadic calls between Wine's libraries (variadic_imports.c says why).
swap("wine/dlls/ntdll/loader.c", [
    ("void ios_eager_delay_resolve( const char *when )\n{", '#include "/ours/variadic_imports.c"\nvoid ios_eager_delay_resolve( const char *when )\n{'),
    ("    in_progress = 0;\n}", "    ios_bind_variadic_imports();\n    in_progress = 0;\n}"),
    # and before the program's own code and that of its libraries, not only when a library is loaded later
    ("        if ((status = walk_node_dependencies( wm->ldr.DdagNode, context, process_attach )))",
     "#ifdef __arm64ec__\n        ios_eager_delay_resolve( \"start\" );\n#endif\n        if ((status = walk_node_dependencies( wm->ldr.DdagNode, context, process_attach )))"),
])
# The translator's memory of 32-bit programs that have ended goes back (band_reap.c says why).
swap("build/ntdll-unix/virtual_ios.c", [
    ("NTSTATUS WINAPI NtAllocateVirtualMemoryEx( HANDLE process, PVOID *ret, SIZE_T *size_ptr, ULONG type,",
     "static NTSTATUS ios_allocate_ex( HANDLE process, PVOID *ret, SIZE_T *size_ptr, ULONG type,"),
    ("NTSTATUS WINAPI NtFreeVirtualMemory( HANDLE process,", '#include "/ours/band_reap.c"\nNTSTATUS WINAPI NtFreeVirtualMemory( HANDLE process,'),
    ('    TRACE("%p %p %08lx %x\\n", process, addr, size, type );\n', '    TRACE("%p %p %08lx %x\\n", process, addr, size, type );\n    if (type & MEM_RELEASE) ios_band_forget( addr, 0 );\n'),
])
swap("build/ntdll-unix/server_ios.c", [
    ("        ios_jit_reclaim_process( dead_peb );\n",
     "        ios_jit_reclaim_process( dead_peb );\n        { extern void ios_band_owner_exited( void *peb ); ios_band_owner_exited( dead_peb ); }\n"),
])
