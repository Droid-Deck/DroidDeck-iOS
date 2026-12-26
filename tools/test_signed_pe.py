"""Check linked ARM64EC inputs against the exact local Windows pack."""
import json
import struct
from pathlib import Path
import sys
import unittest
import zipfile

if __name__ == "__main__":
    from signed_pe import inspect, import_stub, verify_macho


@unittest.skipUnless(__name__ == "__main__", "requires a local Windows pack and linked images")
class SignedImages(unittest.TestCase):
    def test_bootstrap_dependencies(self):
        expected = {"ntdll.dll", "steam.exe", "lsteamclient.dll"}
        if bootstrap:
            expected.update(("kernelbase.dll", "kernel32.dll", "ucrtbase.dll"))
        self.assertEqual(set(index["modules"]), expected)
        if not bootstrap:
            return
        import pefile
        for name, dependencies in (("kernelbase.dll", {"ntdll.dll"}),
                                   ("kernel32.dll", {"kernelbase.dll", "ntdll.dll"}),
                                   ("ucrtbase.dll", {"kernel32.dll", "ntdll.dll"})):
            with self.subTest(name=name):
                raw = (bootstrap / name).read_bytes()
                pe = pefile.PE(data=raw)
                image, split, relocs, _, _ = inspect(raw)
                offset = pe.DIRECTORY_ENTRY_LOAD_CONFIG.struct.CHPEMetadataPointer - pe.OPTIONAL_HEADER.ImageBase
                aux = struct.unpack_from("<24I", image, offset)[11]
                iat = pe.OPTIONAL_HEADER.DATA_DIRECTORY[12].VirtualAddress
                tsd = next(s.address for s in pe.DIRECTORY_ENTRY_EXPORT.symbols if s.name == b"ios_teb_tsd_offset")
                self.assertTrue(split <= tsd <= len(image) - 4)
                self.assertEqual({lib.dll.decode().lower() for lib in pe.DIRECTORY_ENTRY_IMPORT}, dependencies)
                module = index["modules"][name]
                for lib in pe.DIRECTORY_ENTRY_IMPORT:
                    self.assertGreaterEqual(lib.struct.FirstThunk, module["split"])
                    self.assertLessEqual(lib.struct.FirstThunk + 8 * (1 + len(lib.imports)), module["size"])
                    for item in lib.imports:
                        self.assertIn(aux + item.address - pe.OPTIONAL_HEADER.ImageBase - iat, relocs)

    def test_steam_runtime_imports(self):
        if not bootstrap:
            self.skipTest("requires signed Wine runtime")
        import pefile
        with zipfile.ZipFile(pack) as archive:
            steam = pefile.PE(data=archive.read("arm64ec-windows/steam.exe"))
        runtime = next(lib for lib in steam.DIRECTORY_ENTRY_IMPORT if lib.dll.lower() == b"ucrtbase.dll")
        image, split, _, exports, _ = inspect((bootstrap / "ucrtbase.dll").read_bytes())
        self.assertEqual(len(runtime.imports), 32)
        for item in runtime.imports:
            self.assertTrue(65536 <= exports[item.name.decode()] < split <= len(image))

    def test_modules(self):
        with zipfile.ZipFile(pack) as archive:
            for name, module in index["modules"].items():
                with self.subTest(name=name):
                    raw = ((bootstrap / name).read_bytes() if bootstrap and name in {"ntdll.dll", "kernelbase.dll", "kernel32.dll", "ucrtbase.dll"}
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
            image, split, relocs, _, imports = inspect(archive.read("arm64ec-windows/lsteamclient.dll"))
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


if __name__ == "__main__":
    pack, out = map(Path, sys.argv[1:3])
    bootstrap = Path(sys.argv[3]) if len(sys.argv) == 4 else None
    index = json.loads((out / "signed-pe.json").read_bytes())
    unittest.main(argv=sys.argv[:1])
