# Puts Valve's changes to Wine (the ones in Proton) into Madeira's Wine, file by file: a three-way merge of
# Madeira's file, upstream Wine 11.0 and Proton's Wine, which is 11.0 with Valve's changes. Runs in the container.
#   /work/valve-wine   ValveSoftware/wine at the commit Proton pins
#   /work/base-wine    the upstream Wine it is based on
import difflib, pathlib, re, subprocess, sys

ROOT, VALVE, BASE = pathlib.Path("/work/Madeira"), pathlib.Path("/work/valve-wine"), pathlib.Path("/work/base-wine")
KEEP = ROOT / ".git/droiddeck-valve"  # Madeira's files as they were, so that this can run again
# Whole libraries, for the per-game fixes and the functions that Proton has and Wine has not
LIBRARIES = ["kernelbase", "kernel32", "user32", "gdi32", "imm32", "sechost", "combase", "ws2_32", "crypt32", "mmdevapi", "setupapi", "dwrite", "secur32", "wininet", "mscoree"]
FILES = ["dlls/ntdll/loader.c", "dlls/ntdll/heap.c", "dlls/ntdll/env.c", "dlls/ntdll/path.c", "dlls/ntdll/ntdll_misc.h", "dlls/win32u/rawinput.c",
         "dlls/wow64/system.c", "dlls/wow64/struct32.h", "include/winternl.h", "include/winbase.h", "include/winnt.h", "include/appmodel.h", "include/ws2spi.h", "include/wincrypt.h"]
# Changes that need more than this file. They are left out until that is there too.
LATER = {
    "dlls/ntdll/loader.c": r"tls|exception_directory|compat_wine_nt|compat___wine|libarm64ecfex|ObjectId|BirthVolumeId|fid",
    "dlls/ntdll/env.c": r"unix_env",  # changes.py has them
    "dlls/user32/input.c": r"touch|PT_MOUSE|GetPointerDevice", "dlls/user32/misc.c": r"PT_MOUSE|PT_TOUCH", "dlls/user32/user32.spec": r"touch|Pointer",  # in win32u, or newer in Madeira's
}
NOT = ["dlls/setupapi/fakedll.c", "dlls/crypt32/unixlib.c", "dlls/secur32/schannel_gnutls.c"]  # how Proton fills a prefix, and Linux's halves
ONLY = {  # just these
    "include/winternl.h": r"LDR_DONT_CALL_DLLMAIN|unix_env|NUMA", "include/winnt.h": r"DECLSPEC_ALLOCATE", "dlls/ntdll/ntdll_misc.h": r"heap",
}


def text(path):
    return path.read_text(encoding="utf-8", errors="surrogateescape").replace("\r\n", "\n")


def put(path, s):
    if not path.exists() or text(path) != s:
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(s, encoding="utf-8", errors="surrogateescape", newline="\n")


def chosen(name):
    """Valve's file without the changes that have to wait."""
    old, new = text(BASE / name).splitlines(True), text(VALVE / name).splitlines(True)
    if name not in LATER and name not in ONLY:
        return "".join(new)
    out = []
    for op, a, b, c, d in difflib.SequenceMatcher(None, old, new, autojunk=False).get_opcodes():
        change = "".join(old[a:b] + new[c:d])
        wait = name in LATER and re.search(LATER[name], change, re.I) or name in ONLY and not re.search(ONLY[name], change)
        out += old[a:b] if op == "equal" or wait else new[c:d]
    return "".join(out)


def merge(name):
    first = KEEP / name
    if not first.exists():
        put(first, text(ROOT / "wine" / name))
    put(KEEP / "base", text(BASE / name))
    put(KEEP / "valve", chosen(name))
    clash = subprocess.run(["git", "merge-file", "-p", first, KEEP / "base", KEEP / "valve"], capture_output=True).returncode
    done = subprocess.run(["git", "merge-file", "-p", "--ours", first, KEEP / "base", KEEP / "valve"], capture_output=True)
    put(ROOT / "wine" / name, done.stdout.decode("utf-8", "surrogateescape"))
    print(name, f"({clash} places kept as Madeira has them)" if clash else "")


for library in LIBRARIES:
    for path in sorted((VALVE / "dlls" / library).rglob("*")):
        name = path.relative_to(VALVE).as_posix()
        if path.suffix in (".c", ".h", ".spec", ".rgs", ".in") and "tests" not in path.parts and name not in NOT and (BASE / name).exists() and text(path) != text(BASE / name):
            FILES.append(name)
for name in FILES:
    merge(name)


# The other half of the loader's redirection of steamclient64.dll to lsteamclient.dll. The phone runs a copy of each program's code, which has to change too.
def swap(path, pairs):
    s = text(ROOT / path)
    for old, new in pairs:
        if new not in s:
            assert old in s, (path, old)
            s = s.replace(old, new)
    put(ROOT / path, s)


s = text(VALVE / "dlls/ntdll/unix/loader.c")
s = s[s.index("static void *steamclient_srcs"):s.index("BOOL debugstr_pc_impl")]
s = s.replace("PROT_READ|PROT_WRITE|PROT_EXEC", "PROT_READ|PROT_WRITE")
for old, new in [("page_mask = info.PageSize - 1;", "page_mask = 0x3fff; /* the phone's pages, not Windows' */"),
                 ("size = (src_sec[i].Misc.VirtualSize + page_mask)", "size = ((UINT_PTR)src_mod + src_sec[i].VirtualAddress - (UINT_PTR)addr + src_sec[i].Misc.VirtualSize + page_mask)")]:
    assert old in s, old
    s = s.replace(old, new)
s, n = re.subn(r"(memcpy\(\(char \*\)src_addr \+ sizeof\(mov\) \+ sizeof\(tgt_addr\), jmp, sizeof\(jmp\)\);)",
               r"\1\n    ios_jit_sync_write(src_addr, sizeof(mov) + sizeof(tgt_addr) + sizeof(jmp));", s)
assert n == 2
put(ROOT / "build/ntdll-unix/steamclient_valve.h", s)

h = text(VALVE / "dlls/ntdll/unixlib.h")
params = h[h.index("struct steamclient_setup_trampolines_params"):]
params = params[:params.index("};") + 3]
swap("wine/dlls/ntdll/unixlib.h", [
    ("struct ios_sync_pe_write_params\n", params + "\nstruct ios_sync_pe_write_params\n"),
    ("    unix_ios_sync_pe_write,     /* append only: sync loader TLS index into JIT copy */\n",
     "    unix_ios_sync_pe_write,     /* append only: sync loader TLS index into JIT copy */\n    unix_steamclient_setup_trampolines,\n"),
])
WRAP = "static NTSTATUS ios_wrap_13(void *a) { return ios_wrap_unix_call(13, a, unixcall_ios_sync_pe_write); }\n"
swap("build/ntdll-unix/loader_ios.c", [
    (WRAP, WRAP + "extern void ios_jit_sync_write(void *addr, size_t size);\nstatic ULONG_PTR find_named_export( HMODULE module, const IMAGE_EXPORT_DIRECTORY *exports, const char *name );\nstatic inline void *get_rva( void *module, ULONG_PTR addr );\nstatic const void *get_module_data_dir( HMODULE module, ULONG dir, ULONG *size );\n#include \"steamclient_valve.h\"\n"
     "static NTSTATUS ios_wrap_14(void *a) { return ios_wrap_unix_call(14, a, steamclient_setup_trampolines); }\n"
     "static NTSTATUS wow64_steamclient_setup_trampolines(void *args)\n{\n    ULONG const *params32 = args;\n    struct steamclient_setup_trampolines_params params;\n"
     "    params.src_mod = ios_wow_host_ptr( params32[0] );\n    params.tgt_mod = ios_wow_host_ptr( params32[1] );\n    return steamclient_setup_trampolines( &params );\n}\n"),
    ("    ios_wrap_13,                                        /* loader TLS index */\n", "    ios_wrap_13,                                        /* loader TLS index */\n    ios_wrap_14,\n"),
    ("    wow64_ios_unsupported,               /* ios_sync_pe_write */\n", "    wow64_ios_unsupported,               /* ios_sync_pe_write */\n    wow64_steamclient_setup_trampolines,\n"),
])
# lsteamclient has more calls than any library of Wine's.
swap("build/ntdll-unix/signal_arm64_ios.c", [("IOS_UNIXLIB_MAX_CODE     0x1000", "IOS_UNIXLIB_MAX_CODE     0x4000"), ('IOS_UNIXLIB_MAX_CODE_STR "0x1000"', 'IOS_UNIXLIB_MAX_CODE_STR "0x4000"')])
# Steam starts a 32-bit game from its own steam.exe, an ARM64EC program. The 64-bit half of a 32-bit program is plain ARM64 and needs that kind of ntdll.
swap("build/ntdll-unix/loader_ios.c", [
    ("static int ios_load_child_ec_ntdll( PEB *child_peb )", "static int ios_load_child_ec_ntdll( PEB *child_peb, WORD machine )"),
    ("const char *pe_dir = get_pe_dir( IMAGE_FILE_MACHINE_AMD64 );  /* owner-aware", "const char *pe_dir = get_pe_dir( machine );  /* owner-aware"),
    ("                                   IMAGE_FILE_MACHINE_AMD64, FALSE, 0 );\n    if (status == STATUS_IMAGE_NOT_AT_BASE) status = virtual_relocate_module( module );\n    if (status)\n    {\n        dprintf(2, \"[ec-child-ntdll] FAILED",
     "                                   machine, FALSE, 0 );\n    if (status == STATUS_IMAGE_NOT_AT_BASE) status = virtual_relocate_module( module );\n    if (status)\n    {\n        dprintf(2, \"[ec-child-ntdll] FAILED"),
    ("    if (!child_peb->EcCodeBitMap) child_peb->EcCodeBitMap = ios_arm64ec_bitmap_base();\n    dprintf(2, \"[ec-child-ntdll] EcCodeBitMap",
     "    if (machine == IMAGE_FILE_MACHINE_ARM64)\n    {\n        void *block = (void *)find_named_export( module, exports, \"LdrSystemDllInitBlock\" );\n"
     "        if (!block) return -1;\n        memcpy( block, pLdrSystemDllInitBlock, sizeof(*pLdrSystemDllInitBlock) );\n        ios_jit_sync_write( block, sizeof(*pLdrSystemDllInitBlock) );\n    }\n"
     "    else if (!child_peb->EcCodeBitMap) child_peb->EcCodeBitMap = ios_arm64ec_bitmap_base();\n    dprintf(2, \"[ec-child-ntdll] EcCodeBitMap"),
    ("        if (ios_cur_image_info()->Machine == IMAGE_FILE_MACHINE_AMD64 && !is_arm64ec())\n        {\n            CHILD_STAGE( \"load_child_ec_ntdll\" );\n            if (ios_load_child_ec_ntdll( child_peb ) != 0)",
     "        if (is_arm64ec() != (ios_cur_image_info()->Machine == IMAGE_FILE_MACHINE_AMD64))\n        {\n            CHILD_STAGE( \"load_child_ec_ntdll\" );\n            if (ios_load_child_ec_ntdll( child_peb, is_arm64ec() ? IMAGE_FILE_MACHINE_ARM64 : IMAGE_FILE_MACHINE_AMD64 ) != 0)"),
])
# Raw input gives Steam's controller the name that Steam's own part has on Windows (rawinput.c above); a program that opens it gets the device (xbox_pad.py).
s = text(VALVE / "dlls/ntdll/unix/file.c")
s = s[s.index("static BOOL replace_steam_input_path("):]
put(ROOT / "wine/dlls/ntdll/unix/steam_input_valve.h", s[:s.index("\n}\n") + 3])
# system32 has the ARM64EC files in such a session; those for the 64-bit half of a 32-bit program are next to it.
swap("wine/dlls/ntdll/unix/file.c", [
    ("NTSTATUS get_nt_and_unix_names( OBJECT_ATTRIBUTES *attr,", '#include "steam_input_valve.h"\nNTSTATUS get_nt_and_unix_names( OBJECT_ATTRIBUTES *attr,'),
    ("#ifndef _WIN64\n        get_redirect( attr, nt_name );\n#endif\n        status = nt_to_unix_file_name( attr, nt_name, unix_name_ret, disposition, open_reparse );\n",
     "#ifndef _WIN64\n        get_redirect( attr, nt_name );\n#else\n        replace_steam_input_path( attr, nt_name );\n#endif\n"
     "        extern int ios_is_arm64ec_cur(void);\n"
     "        static const WCHAR ecW[] = u\"\\\\??\\\\C:\\\\windows\\\\system32\\\\\", plainW[] = u\"\\\\??\\\\C:\\\\windows\\\\sysaa64\\\\\";\n"
     "        const ULONG ec = ARRAY_SIZE(ecW) - 1, plain = ARRAY_SIZE(plainW) - 1;\n\n"
     "        status = STATUS_NO_SUCH_FILE;\n"
     "        if (is_arm64ec() && !attr->RootDirectory && lenW > ec && !wcsnicmp( orig->Buffer, ecW, ec ) && !ios_is_arm64ec_cur() &&\n"
     "            (nt_name->Buffer = malloc( lenW * sizeof(WCHAR) )))\n        {\n"
     "            memcpy( nt_name->Buffer, plainW, plain * sizeof(WCHAR) );\n"
     "            memcpy( nt_name->Buffer + plain, orig->Buffer + ec, (lenW - ec) * sizeof(WCHAR) );\n"
     "            nt_name->Buffer[lenW - 1] = 0;\n"
     "            nt_name->Length = (lenW - 1) * sizeof(WCHAR);\n            nt_name->MaximumLength = lenW * sizeof(WCHAR);\n"
     "            attr->ObjectName = nt_name;\n"
     "            if ((status = nt_to_unix_file_name( attr, nt_name, unix_name_ret, FILE_OPEN, open_reparse )))\n            {\n"
     "                free( nt_name->Buffer );\n                nt_name->Buffer = NULL;\n                free( *unix_name_ret );\n                *unix_name_ret = NULL;\n                attr->ObjectName = orig;\n            }\n        }\n"
     "        if (status) status = nt_to_unix_file_name( attr, nt_name, unix_name_ret, disposition, open_reparse );\n"),
])
swap("wine/dlls/winegstreamer/main.c", [("static struct class_factory wma_decoder_cf =", '#include "/ours/media_valve.c"' + chr(10) + "static struct class_factory wma_decoder_cf =")])
swap("wine/dlls/winegstreamer/winegstreamer.spec", [("@ stdcall winegstreamer_create_video_decoder(ptr)", "@ stdcall winegstreamer_create_video_decoder(ptr)" + chr(10) + "@ stdcall winegstreamer_create_wma_decoder(ptr ptr ptr)" + chr(10) + "@ stdcall winegstreamer_create_color_converter(ptr)")])
# A DLL that is not in the folder where a program looks for it is not there, as on Windows. Madeira then takes one from its second set of system files, and .NET
# got another ntdll, which nothing had set up. That set is for sessions that began with an ARM64 program; ours never do.
swap("wine/dlls/ntdll/loader.c", [("if (status == STATUS_INVALID_IMAGE_FORMAT || status == STATUS_DLL_NOT_FOUND)", "if (0 /* only in mixed sessions */)")])
