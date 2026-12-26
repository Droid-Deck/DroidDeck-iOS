import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "app"))
from web_runtime import FILES, select


class WebRuntimeTest(unittest.TestCase):
    def setUp(self):
        self.files = {"release/www/data/TinyCore15Wine11-web.zip": b"wine"}
        for target in ("st", "st-jit", "mt", "mt-jit"):
            for name in FILES:
                self.files[f"release/www/{target}/{name}"] = (
                    bytes.fromhex("0061736d01000000") +
                    b"id=canvas var FS= FS.write( rootfs IDBFS Showing Window " + target.encode()
                )

    def test_target(self):
        for target in ("st", "st-jit", "mt", "mt-jit"):
            packed = select(self.files, self.files.__getitem__, target)
            self.assertEqual(packed["wine.zip"], b"wine")
            for name in FILES:
                self.assertEqual(packed[name], self.files[f"release/www/{target}/{name}"])
        self.assertEqual(select(self.files, self.files.__getitem__)["boxedwine.js"],
                         self.files["release/www/st-jit/boxedwine.js"])

    def test_invalid_target(self):
        with self.assertRaises(ValueError):
            select(self.files, self.files.__getitem__, "../st")

    def test_changed_guest_bridge(self):
        self.files["release/www/st/boxedwine.js"] = b"var FS="
        with self.assertRaisesRegex(ValueError, "FS.write"):
            select(self.files, self.files.__getitem__, "st")


if __name__ == "__main__":
    unittest.main()
