# Copyright 2013 The Flutter Authors. All rights reserved.
# Use of this source code is governed by a BSD-style license that can be
# found in the LICENSE file.
"""Compares the golden PNGs two backends rendered for the same tests.

Both directories come from impeller_golden_tests runs with different
--gtest_filter backends. Images are matched by test name, so the file suffix
naming the backend (_D3D12, _Vulkan, _OpenGLES, ...) is swapped.

Usage:
  compare_golden_directories.py <dir_a> <suffix_a> <dir_b> <suffix_b>
                                [--diff-dir DIR] [--top N] [--threshold T]

Needs Pillow and numpy.
"""

import argparse
import os
import sys

import numpy as np
from PIL import Image


def load(path):
  return np.asarray(Image.open(path).convert('RGBA')).astype(np.int16)


def main():
  parser = argparse.ArgumentParser()
  parser.add_argument('dir_a')
  parser.add_argument('suffix_a')
  parser.add_argument('dir_b')
  parser.add_argument('suffix_b')
  parser.add_argument('--diff-dir', default=None,
                      help='Write an amplified per pixel difference image '
                      'for every pair above 0.5%% differing pixels.')
  parser.add_argument('--top', type=int, default=25)
  parser.add_argument('--threshold', type=int, default=8,
                      help='Per channel delta, out of 255, below which a '
                      'pixel counts as matching.')
  args = parser.parse_args()
  if args.diff_dir:
    os.makedirs(args.diff_dir, exist_ok=True)

  rows = []
  missing = []
  size_mismatch = []
  for name in sorted(os.listdir(args.dir_a)):
    if not name.endswith('.png') or ('_' + args.suffix_a) not in name:
      continue
    other = name.replace('_' + args.suffix_a, '_' + args.suffix_b)
    other_path = os.path.join(args.dir_b, other)
    if not os.path.exists(other_path):
      missing.append(name)
      continue
    a = load(os.path.join(args.dir_a, name))
    b = load(other_path)
    if a.shape != b.shape:
      size_mismatch.append((name, a.shape, b.shape))
      continue
    diff = np.abs(a - b)
    per_pixel_max = diff.max(axis=2)
    differing = float((per_pixel_max > args.threshold).mean() * 100.0)
    rows.append((differing, float(diff.mean()), int(diff.max()), name))
    if args.diff_dir and differing > 0.5:
      amplified = np.clip(per_pixel_max * 4, 0, 255).astype(np.uint8)
      Image.fromarray(amplified).save(os.path.join(args.diff_dir, name))

  rows.sort(reverse=True)
  print('compared %d images, %d missing in %s, %d size mismatches' %
        (len(rows), len(missing), args.dir_b, len(size_mismatch)))
  identical = sum(1 for r in rows if r[0] == 0.0)
  close = sum(1 for r in rows if r[0] <= 0.5)
  print('within threshold everywhere: %d, under 0.5%% of pixels differing: %d'
        % (identical, close))
  print('%8s %8s %5s  %s' % ('diff%', 'meanabs', 'max', 'image'))
  for differing, mean_abs, max_delta, name in rows[:args.top]:
    print('%8.3f %8.3f %5d  %s' % (differing, mean_abs, max_delta, name))
  for name in missing[:10]:
    print('missing:', name)
  for name, shape_a, shape_b in size_mismatch[:10]:
    print('size mismatch:', name, shape_a, shape_b)
  return 0


if __name__ == '__main__':
  sys.exit(main())
