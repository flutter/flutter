"""Apply nothrow operator new __lcxx_override fix to engine libc++ new.cpp."""

from __future__ import annotations

import argparse
import re
import sys
from pathlib import Path

_REPO_ROOT = Path(__file__).resolve().parents[4]
_DEFAULT_NEW_CPP = (
    _REPO_ROOT / "engine/src/flutter/third_party/libcxx/src/new.cpp"
)

_REPLACEMENTS: tuple[tuple[re.Pattern[str], str], ...] = (
    (
        re.compile(
            r"(?<!\w)_LIBCPP_WEAK void\* operator new\("
            r"size_t size, const std::nothrow_t&\)",
        ),
        "_LIBCPP_MAKE_OVERRIDABLE_FUNCTION_DETECTABLE _LIBCPP_WEAK void* operator new("
        "size_t size, const std::nothrow_t&)",
    ),
    (
        re.compile(
            r"(?<!\w)_LIBCPP_WEAK void\* operator new\[\]\("
            r"size_t size, const std::nothrow_t&\)",
        ),
        "_LIBCPP_MAKE_OVERRIDABLE_FUNCTION_DETECTABLE _LIBCPP_WEAK void* operator new[]("
        "size_t size, const std::nothrow_t&)",
    ),
    (
        re.compile(
            r"(?<!\w)_LIBCPP_WEAK void\* operator new\("
            r"size_t size, std::align_val_t alignment, const std::nothrow_t&\)",
        ),
        "_LIBCPP_MAKE_OVERRIDABLE_FUNCTION_DETECTABLE _LIBCPP_WEAK void* operator new("
        "size_t size, std::align_val_t alignment, const std::nothrow_t&)",
    ),
    (
        re.compile(
            r"(?<!\w)_LIBCPP_WEAK void\* operator new\[\]\("
            r"size_t size, std::align_val_t alignment, const std::nothrow_t&\)",
        ),
        "_LIBCPP_MAKE_OVERRIDABLE_FUNCTION_DETECTABLE _LIBCPP_WEAK void* operator new[]("
        "size_t size, std::align_val_t alignment, const std::nothrow_t&)",
    ),
)


def apply_nothrow_lcxx_override_patch(text: str) -> tuple[str, int]:
    """Return patched source and the number of nothrow sites rewritten.

    A tree that already has the four detectable nothrow overloads is left
    unchanged so the gclient hook can run after every sync.
    """
    already = 0
    for _, repl in _REPLACEMENTS:
        if repl in text:
            already += 1
    if already == len(_REPLACEMENTS):
        return text, 0

    changed = 0
    for pattern, repl in _REPLACEMENTS:
        text, n = pattern.subn(repl, text, count=1)
        changed += n
    if changed != len(_REPLACEMENTS):
        raise ValueError(
            f"expected {len(_REPLACEMENTS)} nothrow operator new sites, patched {changed}",
        )
    return text, changed


def patch_new_cpp(path: Path) -> int:
    if not path.is_file():
        print(f"skipping libc++ nothrow patch; missing {path}")
        return 0
    original = path.read_text(encoding="utf-8")
    patched, changed = apply_nothrow_lcxx_override_patch(original)
    if changed:
        path.write_text(patched, encoding="utf-8")
        print(f"patched {changed} nothrow operator new sites in {path}")
    else:
        print(f"libc++ nothrow operator new already patched in {path}")
    return 0


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "new_cpp",
        nargs="?",
        type=Path,
        default=_DEFAULT_NEW_CPP,
        help="path to third_party/libcxx/src/new.cpp",
    )
    args = parser.parse_args(argv)
    try:
        return patch_new_cpp(args.new_cpp)
    except ValueError as error:
        print(error, file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
