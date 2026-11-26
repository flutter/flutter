#!/usr/bin/env bash
# Cross-compile the Linux ARM64 engine and its SDK artifacts from x86_64 Linux.

set -euo pipefail

usage() {
  cat <<'EOF'
Usage: ./build-arm64.sh [debug|profile|release|all]
                        [--target-sysroot=PATH] [--jobs=N]
                        [--gn-only|--dry-run]

Debug is the default. Use all for the three Linux desktop engine modes.
With no override, use the synced ARM64 sysroot under engine/src/build/linux.
A custom sysroot must supply ARM64 GTK3, GTK4, and their development dependencies.
--gn-only configures the selected build without running Ninja.
--dry-run prints commands without configuring or building anything.
EOF
}

mode=debug
sysroot=''
configure_only=false
dry_run=false
ninja_args=()

for arg in "$@"; do
  case "$arg" in
    debug|debug-unoptimized|profile|release|all) mode="$arg" ;;
    --target-sysroot=*) sysroot="${arg#*=}" ;;
    --jobs=*)
      jobs="${arg#*=}"
      if [[ ! "$jobs" =~ ^[1-9][0-9]*$ ]]; then
        echo "--jobs requires a positive integer." >&2
        exit 2
      fi
      ninja_args=(-j "$jobs")
      ;;
    --gn-only) configure_only=true ;;
    --dry-run) dry_run=true ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown argument: $arg" >&2; usage >&2; exit 2 ;;
  esac
done

repo_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
if [ -n "$sysroot" ]; then
  sysroot="$(realpath -m -- "$sysroot")"
fi
cd -- "$repo_dir"

target_sysroot="${sysroot:-engine/src/build/linux/debian_bullseye_arm64-sysroot}"
if [ "$dry_run" = false ]; then
  if [ "$(uname -s)" != Linux ] || [ "$(uname -m)" != x86_64 ]; then
    echo "This helper cross-compiles from an x86_64 Linux host." >&2
    exit 1
  fi
  if [ ! -d "$target_sysroot/usr" ]; then
    echo "ARM64 sysroot missing: $target_sysroot" >&2
    echo "Run gclient sync or supply --target-sysroot=PATH." >&2
    exit 1
  fi
  for arch in x64 arm64; do
    if [ ! -x "engine/src/flutter/prebuilts/linux-$arch/dart-sdk/bin/dart" ]; then
      echo "Missing the Linux $arch Dart SDK prebuilt. Run gclient sync." >&2
      exit 1
    fi
  done
fi

run() {
  if [ "$dry_run" = true ]; then
    printf '%q ' "$@"
    printf '\n'
  else
    "$@"
  fi
}

build() {
  local runtime_mode="$1"
  local out_dir="linux_${runtime_mode}_arm64"
  local gn_args=(
    --target-os=linux
    --linux-cpu=arm64
    --runtime-mode="$runtime_mode"
    --enable-fontconfig
    --build-engine-artifacts
    --prebuilt-dart-sdk
    --no-enable-unittests
  )
  if [ "$runtime_mode" = release ]; then
    gn_args+=(--thin-lto)
  else
    gn_args+=(--unoptimized --no-lto)
    out_dir="linux_${runtime_mode}_unopt_arm64"
  fi
  if [ -n "$sysroot" ]; then
    gn_args+=(--target-sysroot="$sysroot")
    # The bundled sysroot flattens package metadata. Debian-style custom
    # sysroots typically keep it under their architecture-specific libdir.
    if [ -f "$sysroot/usr/lib/aarch64-linux-gnu/pkgconfig/gtk4.pc" ] &&
       [ ! -f "$sysroot/usr/lib/pkgconfig/gtk4.pc" ]; then
      gn_args+=('--gn-args=system_libdir="lib/aarch64-linux-gnu"')
    fi
  fi

  run env -u PKG_CONFIG_PATH \
    VPYTHON_BYPASS="manually managed python not supported by chrome operations" \
    python3 engine/src/flutter/tools/gn "${gn_args[@]}" --target-dir="$out_dir"
  if [ "$configure_only" = true ]; then
    return
  fi

  local targets=(flutter/shell/platform/linux:flutter_gtk
                 flutter/build/archives:flutter_patched_sdk)
  if [ "$runtime_mode" = debug ]; then
    targets+=(flutter/build/archives:artifacts
              flutter/build/archives:dart_sdk_archive
              flutter/tools/font_subset)
  fi
  run ninja -C "engine/src/out/$out_dir" "${ninja_args[@]}" "${targets[@]}"
  if [ "$dry_run" = false ]; then
    printf 'ARM64 archives: %s\n' "engine/src/out/$out_dir/zip_archives"
  fi
}

case "$mode" in
  all)
    for build_mode in debug profile release; do
      build "$build_mode"
    done
    ;;
  debug-unoptimized) build debug ;;
  *) build "$mode" ;;
esac
