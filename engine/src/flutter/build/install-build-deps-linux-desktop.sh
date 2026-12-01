#!/bin/bash
# Copyright 2013 The Flutter Authors. All rights reserved.
# Use of this source code is governed by a BSD-style license that can be
# found in the LICENSE file.

# Installs the dependencies necessary to build the Linux Flutter shell, beyond
# those installed by install-build-deps.sh.

set -e

if command -v zypper > /dev/null 2>&1; then
  sudo zypper install -y freetype2-devel Mesa-libGL-devel libX11-devel \
                         libXcursor-devel libXinerama-devel libXrandr-devel \
                         libXxf86vm-devel
else
  sudo apt -y install libfreetype6-dev \
                      libgl-dev        \
                      libx11-dev       \
                      libxcursor-dev   \
                      libxinerama-dev  \
                      libxrandr-dev    \
                      libxxf86vm-dev
fi
