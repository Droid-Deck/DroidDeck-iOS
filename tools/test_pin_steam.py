import unittest

from pin_steam import packages


class SteamPackagesTest(unittest.TestCase):
    def setUp(self):
        self.raw = b'"osx" { "version" "123" "bins_osx" { "file" "bins_osx.zip.abc" "size" "42" "sha2" "' + b"a" * 64 + b'" } }'

    def test_matching_build(self):
        self.assertEqual(packages(self.raw, b"123"), {"bins_osx": ["bins_osx.zip.abc", "a" * 64, 42]})

    def test_wrong_build(self):
        for raw in (b"", self.raw):
            with self.assertRaises(ValueError):
                packages(raw, b"124")

    def test_invalid_package(self):
        for bad in (b"../bins_osx.zip.abc", b"https://example.com", b"other.zip.abc"):
            self.assertFalse(packages(self.raw.replace(b"bins_osx.zip.abc", bad), b"123"))
        self.assertFalse(packages(self.raw.replace(b"a" * 64, b"bad"), b"123"))


if __name__ == "__main__":
    unittest.main()
