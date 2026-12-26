#!/usr/bin/env python3
import sys
import unittest
from pathlib import Path

_CI_ROOT = Path(__file__).resolve().parent.parent
if str(_CI_ROOT) not in sys.path:
    sys.path.insert(0, str(_CI_ROOT))

from libcxx_nothrow_lcxx_override import apply_nothrow_lcxx_override_patch

# Local fixture: the four nothrow operator new signatures from libc++ new.cpp.
# Kept in-process so the test does not fetch sources over the network.
_SAMPLE = """
_LIBCPP_MAKE_OVERRIDABLE_FUNCTION_DETECTABLE _LIBCPP_WEAK void* operator new(size_t size) {
  return nullptr;
}

_LIBCPP_WEAK void* operator new(size_t size, const std::nothrow_t&) noexcept {
  return nullptr;
}

_LIBCPP_MAKE_OVERRIDABLE_FUNCTION_DETECTABLE _LIBCPP_WEAK void* operator new[](size_t size) {
  return nullptr;
}

_LIBCPP_WEAK void* operator new[](size_t size, const std::nothrow_t&) noexcept {
  return nullptr;
}

_LIBCPP_MAKE_OVERRIDABLE_FUNCTION_DETECTABLE _LIBCPP_WEAK void* operator new(
    size_t size, std::align_val_t alignment) {
  return nullptr;
}

_LIBCPP_WEAK void* operator new(size_t size, std::align_val_t alignment, const std::nothrow_t&) noexcept {
  return nullptr;
}

_LIBCPP_MAKE_OVERRIDABLE_FUNCTION_DETECTABLE _LIBCPP_WEAK void* operator new[](
    size_t size, std::align_val_t alignment) {
  return nullptr;
}

_LIBCPP_WEAK void* operator new[](size_t size, std::align_val_t alignment, const std::nothrow_t&) noexcept {
  return nullptr;
}
"""


class LibcxxNothrowLcxxOverrideTest(unittest.TestCase):
    def test_applies_four_nothrow_sites(self) -> None:
        out, count = apply_nothrow_lcxx_override_patch(_SAMPLE)
        self.assertEqual(count, 4)
        lines = [
            line
            for line in out.splitlines()
            if "const std::nothrow_t&)" in line and "_LIBCPP_MAKE_OVERRIDABLE" in line
        ]
        self.assertEqual(len(lines), 4)

    def test_is_idempotent(self) -> None:
        patched, first = apply_nothrow_lcxx_override_patch(_SAMPLE)
        self.assertEqual(first, 4)
        again, second = apply_nothrow_lcxx_override_patch(patched)
        self.assertEqual(second, 0)
        self.assertEqual(again, patched)


if __name__ == "__main__":
    unittest.main()
