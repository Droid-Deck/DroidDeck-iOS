"""Check linked ARM64EC inputs against the exact local Windows pack."""
import json
import struct
from pathlib import Path
import sys
import unittest
import zipfile

if __name__ == "__main__":
    from signed_pe import GUEST_EXPORTS, LOADER_MODULES, inspect, import_stub, verify_macho


@unittest.skipUnless(__name__ == "__main__", "requires a local Windows pack and linked images")
class SignedImages(unittest.TestCase):
    def test_x86_guest_exports(self):
        if not bootstrap:
            self.skipTest("requires signed Wine runtime")
        for dll, names in GUEST_EXPORTS.items():
            _, split, _, exports, _ = inspect((bootstrap / dll).read_bytes())
            entries = index["modules"][dll]["guestExports"]
            self.assertEqual(set(entries), set(names))
            for name in names:
                self.assertEqual(entries[name], exports[name])
                self.assertTrue(65536 <= entries[name] < split and not entries[name] % 4)

    def test_bootstrap_dependencies(self):
        expected = {"ntdll.dll", "steam.exe", "lsteamclient.dll"}
        if bootstrap:
            expected.update(LOADER_MODULES)
        self.assertEqual(set(index["modules"]), expected)
        if not bootstrap:
            return
        import pefile
        self.assertEqual(LOADER_MODULES[:2], ("kernelbase.dll", "kernel32.dll"))
        self.assertEqual(len(LOADER_MODULES), len(set(LOADER_MODULES)))
        for name in LOADER_MODULES:
            with self.subTest(name=name):
                raw = (bootstrap / name).read_bytes()
                pe = pefile.PE(data=raw)
                image, split, relocs, _, _ = inspect(raw)
                offset = pe.DIRECTORY_ENTRY_LOAD_CONFIG.struct.CHPEMetadataPointer - pe.OPTIONAL_HEADER.ImageBase
                aux = struct.unpack_from("<24I", image, offset)[11]
                iat = pe.OPTIONAL_HEADER.DATA_DIRECTORY[12].VirtualAddress
                tsd = next(s.address for s in pe.DIRECTORY_ENTRY_EXPORT.symbols if s.name == b"ios_teb_tsd_offset")
                self.assertTrue(split <= tsd <= len(image) - 4)
                module = index["modules"][name]
                for lib in pe.DIRECTORY_ENTRY_IMPORT:
                    self.assertGreaterEqual(lib.struct.FirstThunk, module["split"])
                    self.assertLessEqual(lib.struct.FirstThunk + 8 * (1 + len(lib.imports)), module["size"])
                    for item in lib.imports:
                        self.assertIn(aux + item.address - pe.OPTIONAL_HEADER.ImageBase - iat, relocs)

    def test_steam_import_graph(self):
        if not bootstrap:
            self.skipTest("requires signed Wine runtime")
        import pefile
        pending = {"steam.exe": (bootstrap / "steam.exe").read_bytes()}
        pending["imm32.dll"] = (bootstrap / "imm32.dll").read_bytes()  # user32 loads this during process attach
        pending["cryptbase.dll"] = (bootstrap / "cryptbase.dll").read_bytes()
        pending["lsteamclient.dll"] = (bootstrap / "lsteamclient.dll").read_bytes()
        exports = {}
        imports = []
        while pending:
            name, data = pending.popitem()
            pe = pefile.PE(data=data, fast_load=True)
            pe.parse_data_directories(directories=[0, 1])
            table = getattr(pe, "DIRECTORY_ENTRY_EXPORT", None)
            exports[name] = {key: symbol.forwarder for symbol in (table.symbols if table else []) if symbol.address
                             for key in (symbol.name, symbol.ordinal) if key is not None}
            for lib in getattr(pe, "DIRECTORY_ENTRY_IMPORT", []):
                dependency = lib.dll.decode().lower()
                self.assertIn(dependency, ("ntdll.dll", *LOADER_MODULES), name)
                if dependency not in exports and dependency not in pending:
                    pending[dependency] = (bootstrap / dependency).read_bytes()
                imports.extend((name, dependency, item.name or item.ordinal) for item in lib.imports)
        self.assertEqual(set(exports), {"steam.exe", "ntdll.dll", *LOADER_MODULES})
        self.assertEqual(len(imports), 6696)
        for source, dependency, symbol in imports:
            seen = set()
            while True:
                self.assertNotIn((dependency, symbol), seen)
                seen.add((dependency, symbol))
                self.assertIn(dependency, exports, source)
                self.assertIn(symbol, exports[dependency], (source, dependency, symbol))
                forward = exports[dependency][symbol]
                if not forward:
                    break
                target, symbol = forward.rsplit(b".", 1)
                dependency = target.decode().lower() + ".dll"
                if symbol.startswith(b"#"):
                    symbol = int(symbol[1:])

    def test_steam_runtime_imports(self):
        if not bootstrap:
            self.skipTest("requires signed Wine runtime")
        import pefile
        steam = pefile.PE(data=(bootstrap / "steam.exe").read_bytes())
        runtime = next(lib for lib in steam.DIRECTORY_ENTRY_IMPORT if lib.dll.lower() == b"ucrtbase.dll")
        image, split, _, exports, _ = inspect((bootstrap / "ucrtbase.dll").read_bytes())
        self.assertEqual(len(runtime.imports), 32)
        for item in runtime.imports:
            self.assertTrue(65536 <= exports[item.name.decode()] < split <= len(image))

    def test_modules(self):
        with zipfile.ZipFile(pack) as archive:
            for name, module in index["modules"].items():
                with self.subTest(name=name):
                    raw = ((bootstrap / name).read_bytes() if bootstrap
                           else archive.read("arm64ec-windows/" + name))
                    data, split, relocs, _, imports = inspect(raw)
                    self.assertEqual(module["rebases"], [list(pair) for pair in sorted(relocs.items())])
                    self.assertEqual(imports, {s: pair[0] for s, pair in module["imports"].items()})
                    binary = (out / module["library"]).read_bytes()
                    verify_macho(binary, data, split)
                    changed = bytearray(data)
                    changed[65536] ^= 1
                    with self.assertRaisesRegex(ValueError, "Executable bytes"):
                        verify_macho(binary, changed, split)
                    with self.assertRaisesRegex(ValueError, "layout"):
                        verify_macho(binary, data, split + 16384)

    def test_import(self):
        with zipfile.ZipFile(pack) as archive:
            raw = (bootstrap / "lsteamclient.dll").read_bytes() if bootstrap else archive.read("arm64ec-windows/lsteamclient.dll")
            image, split, relocs, _, imports = inspect(raw)
        slot = imports["RtlImageNtHeader"]
        stub = import_stub(image, split, slot, relocs[slot])
        self.assertEqual(stub, index["modules"]["lsteamclient.dll"]["headerStub"])
        for position in (0, 4, 8):
            changed = bytearray(image)
            changed[stub + position] ^= 1
            with self.assertRaisesRegex(ValueError, "ADRP/LDR/BR"):
                import_stub(changed, split, slot, relocs[slot])
        with self.assertRaisesRegex(ValueError, "ADRP/LDR/BR"):
            import_stub(image, split, slot + 8, relocs[slot])

    def test_mixed_code_page(self):
        import pefile
        with zipfile.ZipFile(pack) as archive:
            raw = bytearray(archive.read("arm64ec-windows/ntdll.dll"))
        pe = pefile.PE(data=bytes(raw))
        metadata = pe.DIRECTORY_ENTRY_LOAD_CONFIG.struct.CHPEMetadataPointer - pe.OPTIONAL_HEADER.ImageBase
        offset = pe.get_offset_from_rva(pe.get_dword_at_rva(metadata + 4))
        struct.pack_into("<II", raw, offset + 8, 0x10002, 4)
        with self.assertRaisesRegex(ValueError, "page classification"):
            inspect(bytes(raw))


if __name__ == "__main__":
    if len(sys.argv) not in (3, 4):
        sys.exit("usage: test_signed_pe.py PACK IMAGES [BOOTSTRAP]")
    pack, out = map(Path, sys.argv[1:3])
    bootstrap = Path(sys.argv[3]) if len(sys.argv) == 4 else None
    index = json.loads((out / "signed-pe.json").read_bytes())
    unittest.main(argv=sys.argv[:1])
