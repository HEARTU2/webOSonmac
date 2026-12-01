#!/bin/bash
# SPDX-FileCopyrightText: 2026 HEARTU2
# SPDX-License-Identifier: GPL-3.0-only
# Real qemu-img fixture lifecycle; no vendor image, boot or existing user data.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
if [ "${1:-}" != --no-build ]; then "$ROOT/scripts/build-app.sh" >&2; fi
# Standard output carries only the test report.
"$ROOT/scripts/build-selftest.sh" >&2
"$ROOT/app/build/selftest/webos-selftest" --runtime-self-test
