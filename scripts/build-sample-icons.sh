#!/bin/bash
# SPDX-FileCopyrightText: 2026 HEARTU2
# SPDX-License-Identifier: GPL-3.0-only
# Give the sample webOS applications the project icon at the size webOS expects.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
for APP in hello-webos hello-enyo; do
  sips -z 64 64 "$ROOT/app/Resources/AppIcon.png" --out "$ROOT/guest/apps/$APP/icon.png" >/dev/null
  echo "wrote guest/apps/$APP/icon.png"
done
