"""Apply nothrow operator new __lcxx_override fix to engine libc++ new.cpp."""

from __future__ import annotations

import re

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
    changed = 0
    for pattern, repl in _REPLACEMENTS:
        text, n = pattern.subn(repl, text, count=1)
        changed += n
    if changed != len(_REPLACEMENTS):
        raise ValueError(
            f"expected {len(_REPLACEMENTS)} nothrow operator new sites, patched {changed}",
        )
    return text, changed