#!/usr/bin/env python3
import sys
import unittest
from pathlib import Path
from urllib.request import urlopen

_CI_ROOT = Path(__file__).resolve().parent.parent
if str(_CI_ROOT) not in sys.path:
    sys.path.insert(0, str(_CI_ROOT))

from libcxx_nothrow_lcxx_override import apply_nothrow_lcxx_override_patch


class LibcxxNothrowLcxxOverrideTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        url = "https://raw.githubusercontent.com/llvm/llvm-project/llvmorg-18.1.0/libcxx/src/new.cpp"
        cls.sample = urlopen(url, timeout=60).read().decode("utf-8")

    def test_applies_four_nothrow_sites(self) -> None:
        out, count = apply_nothrow_lcxx_override_patch(self.sample)
        self.assertEqual(count, 4)
        lines = [
            line
            for line in out.splitlines()
            if "const std::nothrow_t&)" in line and "_LIBCPP_MAKE_OVERRIDABLE" in line
        ]
        self.assertEqual(len(lines), 4)


if __name__ == "__main__":
    unittest.main()