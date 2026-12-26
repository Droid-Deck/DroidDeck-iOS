"""Build signed-at-install ARM64EC images from the pinned personal Windows pack."""
import argparse
import hashlib
import json
from pathlib import Path
import struct
import subprocess
import tempfile
import zipfile

import pefile


ROOT = Path(__file__).resolve().parents[1]
MODULES = ("ntdll.dll", "steam.exe", "lsteamclient.dll")
LOADER_MODULES = tuple(line.split('"')[1] for line in (ROOT / "wine/SignedModules.h").read_text().splitlines())


def require(ok, reason):
    if not ok:
        raise ValueError(reason)


def inspect(raw):
    pe = pefile.PE(data=raw)
    opt = pe.OPTIONAL_HEADER
    image = pe.get_memory_mapped_image()
    require(pe.FILE_HEADER.Machine == 0x8664 and opt.SectionAlignment == 65536 and
            len(image) == opt.SizeOfImage, "Expected an aligned hybrid image")
    split = next(s.VirtualAddress for s in pe.sections if not s.Characteristics & 0x20000000)
    for section in pe.sections:
        execute = bool(section.Characteristics & 0x20000000)
        require(execute == (section.VirtualAddress < split) and
                not (execute and section.Characteristics & 0x80000000), "Unsupported executable layout")
    metadata = pe.DIRECTORY_ENTRY_LOAD_CONFIG.struct.CHPEMetadataPointer - opt.ImageBase
    arm = struct.unpack_from("<24I", image, metadata)
    require(arm[0] == 2, "Unsupported ARM64EC metadata")
    offset, count = arm[1:3]
    require(split <= offset and count and offset + 8 * count <= len(image), "Invalid ARM64EC code map")
    native, guest = set(), set()
    for start, length in struct.iter_unpack("<II", image[offset:offset + 8 * count]):
        kind, rva = start & 3, start & ~3
        require(kind in (1, 2) and length and 65536 <= rva <= split - length, "Invalid hybrid code range")
        pages = native if kind == 1 else guest
        pages.update(range(rva >> 12, ((rva + length - 1) >> 12) + 1))
    require(native and native.isdisjoint(guest), "Invalid ARM64EC page classification")
    redirects = dict(struct.iter_unpack("<II", pe.get_data(arm[4], arm[13] * 8)))
    exports = {s.name.decode(): redirects[s.address] for s in pe.DIRECTORY_ENTRY_EXPORT.symbols
               if s.name and s.address in redirects} if hasattr(pe, "DIRECTORY_ENTRY_EXPORT") else {}
    relocations = {}
    for block in pe.DIRECTORY_ENTRY_BASERELOC:
        for entry in block.entries:
            if not entry.type:
                continue
            rva = entry.rva
            require(entry.type == 10 and split <= rva <= len(image)-8 and not rva % 8,
                    "Only aligned data DIR64 relocations are supported")
            target = struct.unpack_from("<Q", image, rva)[0] - opt.ImageBase
            require(0 <= target < len(image), "External relocation")
            relocations[rva] = target
    imports = {}
    for library in getattr(pe, "DIRECTORY_ENTRY_IMPORT", []):
        if library.dll.lower() != b"ntdll.dll":
            continue
        for item in library.imports:
            offset = item.address - opt.ImageBase - opt.DATA_DIRECTORY[12].VirtualAddress
            slot = arm[11] + offset
            require(item.name and arm[11] and split <= slot <= len(image)-8 and slot % 8 == 0,
                    "Invalid auxiliary import")
            imports[item.name.decode()] = slot
    return image, split, relocations, exports, imports


def verify_macho(binary, image, split):
    magic, cpu, _, kind, count = struct.unpack_from("<5I", binary)
    require((magic, cpu, kind) == (0xfeedfacf, 0x100000c, 6), "Expected arm64 dylib")
    sections = {}
    pos = 32
    for _ in range(count):
        cmd, size = struct.unpack_from("<II", binary, pos)
        if cmd == 0x19:
            prot, nsects = struct.unpack_from("<II", binary, pos + 60)
            for i in range(nsects):
                name, _, addr, length, offset = struct.unpack_from("<16s16sQQI", binary, pos+72+80*i)
                sections[name.rstrip(b"\0")] = (addr, length, offset, prot)
        pos += size
    base, length, off, prot = sections[b"__text"]
    data, remaining, _, rw = sections[b"__data"]
    require(prot == 5 and rw == 3 and data == base + split and base % 16384 == 0 and
            length == split and remaining == len(image)-split, "Broken PE layout or permissions")
    require(binary[off:off+split] == image[:split], "Executable bytes changed during link")


def link(image, split, relocations, target, llvm):
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        (root / "image.bin").write_bytes(image)
        with (root / "image.s").open("w") as asm:
            print(".text\n.p2align 14\n.globl _pe_image\n_pe_image:", file=asm)
            print(f'.incbin "image.bin",0,{split}', file=asm)
            print(".data\n.p2align 14\n.globl _pe_data\n_pe_data:", file=asm)
            cursor = split
            for rva, dest in sorted(relocations.items()):
                if rva > cursor:
                    print(f'.incbin "image.bin",{cursor},{rva-cursor}', file=asm)
                print(f".quad _pe_image+{dest}", file=asm)
                cursor = rva + 8
            if cursor < len(image):
                print(f'.incbin "image.bin",{cursor},{len(image)-cursor}', file=asm)
        subprocess.run([llvm / "clang", "-target", "arm64-apple-ios17.0", "-c", "image.s",
                        "-o", "image.o"], cwd=root, check=True)
        subprocess.run([llvm / "ld64.lld", "-dylib", "-arch", "arm64", "-platform_version",
                        "ios", "17.0", "17.0", "-install_name", "@rpath/" + target.name,
                        "-no_fixup_chains", "image.o", "-o", target.resolve()], cwd=root, check=True)
    verify_macho(target.read_bytes(), image, split)


def import_stub(image, split, slot, continuation):
    rva = continuation - 12
    require(65536 <= rva < split - 12 and rva % 4 == 0, "Invalid import stub")
    adrp, load, branch = struct.unpack_from("<III", image, rva)
    page_delta = ((slot >> 12) - (rva >> 12)) & 0x1fffff
    require(adrp == 0x90000010 | ((page_delta & 3) << 29) | ((page_delta >> 2) << 5) and
            load == 0xf9400210 | (((slot & 4095) >> 3) << 10) and branch == 0xd61f0200,
            "Expected ARM64EC ADRP/LDR/BR import stub")
    return rva


GUEST_EXPORTS = {"kernel32.dll": ("GetCurrentProcessId", "GetCurrentThreadId"),
                 "kernelbase.dll": ("GetTickCount", "GetSystemTimeAsFileTime"),
                 "ntdll.dll": ("RtlQueryPerformanceCounter", "RtlFindExportedRoutineByName")}


def build(pack, out, llvm, bootstrap=None):
    pin = json.loads((ROOT / "app/windows-pack.json").read_bytes())["sha256"]
    require(hashlib.sha256(pack.read_bytes()).hexdigest() == pin, "Unexpected Windows pack")
    out.mkdir(parents=True, exist_ok=True)
    modules = {}
    with zipfile.ZipFile(pack) as archive:
        for name in dict.fromkeys(MODULES + (LOADER_MODULES if bootstrap else ())):
            raw = ((bootstrap / name).read_bytes() if bootstrap
                   else archive.read("arm64ec-windows/" + name))
            image, split, relocs, exports, imports = inspect(raw)
            target = out / ("PE-" + Path(name).stem + ".dylib")
            link(image, split, relocs, target, llvm)
            if name == "ntdll.dll":
                native = exports
            slots = {symbol: [slot, native[symbol]] for symbol, slot in imports.items()}
            modules[name] = dict(library=target.name, split=split, size=len(image), imports=slots,
                                 source=hashlib.sha256(raw).hexdigest(),
                                 header=struct.unpack_from("<I", image, 60)[0],
                                 rebases=sorted(relocs.items()), sha256=hashlib.sha256(target.read_bytes()).hexdigest())
            if name == "lsteamclient.dll":
                slot = imports["RtlImageNtHeader"]
                modules[name]["headerStub"] = import_stub(image, split, slot, relocs[slot])
            if bootstrap and name in GUEST_EXPORTS:
                modules[name]["guestExports"] = {symbol: exports[symbol] for symbol in GUEST_EXPORTS[name]}
            print(name, len(relocs), "rebases,", len(slots), "ntdll imports")
    checks = {key: native[key] for key in ("RtlComputeCrc32", "RtlCompareMemory", "RtlImageNtHeader", "RtlFillMemory",
                                            "RtlCreateHeap", "RtlAllocateHeap", "RtlFreeHeap", "RtlDestroyHeap")}
    (out / "signed-pe.json").write_text(json.dumps(dict(pack=pin, modules=modules, checks=checks)))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("pack", type=Path)
    parser.add_argument("out", type=Path)
    parser.add_argument("--bootstrap", type=Path)
    parser.add_argument("--llvm", type=Path, default=Path("C:/Program Files/LLVM/bin"))
    args = parser.parse_args()
    build(args.pack, args.out, args.llvm.resolve(), args.bootstrap)
