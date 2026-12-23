"""Changes to Madeira's sources for our app and our iPhone SDK (16.5). Runs in the container; safe to run again."""
import pathlib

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
    ("extern const void *ws2_32_unix_call_funcs[];", "extern const void *ws2_32_unix_call_funcs[];" + chr(10) + "extern const void *lsteamclient_unix_call_funcs[];"),
    ("} else if (match && strstr(match, " + chr(34) + "ws2_32" + chr(34) + ")) {",
     "} else if (match && strstr(match, " + chr(34) + "steamclient" + chr(34) + ")) {" + chr(10) + "            libname = " + chr(34) + "lsteamclient" + chr(34) + ";" + chr(10)
     + "            funcs64 = (const void *)lsteamclient_unix_call_funcs;" + chr(10)
     + "        } else if (match && strstr(match, " + chr(34) + "ws2_32" + chr(34) + ")) {"),
])
# A second name for the log. Apple's file service does not open files that have two.
swap("build/ntdll-unix/process_ios.c", [("    if (link( src, dst ) == 0)", "    if (!link)")])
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
     "  params->ret = (obj_handle_t)[library newFunctionWithName:name];\n  if (!params->ret) fprintf(stderr, \"[metal] no function %s in library %p with %s\\n\", name.UTF8String, library, library.functionNames.description.UTF8String);\n  [name release];"),
])
