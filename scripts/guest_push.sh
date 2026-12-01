#!/bin/bash
# SPDX-FileCopyrightText: 2026 HEARTU2
# SPDX-License-Identifier: GPL-3.0-only
# Push a file into a running guest that has the developer shell.
#
# Uses base64 in small `echo` chunks (heredocs are unreliable through the
# emulated interactive shell) and decodes with the guest's openssl.
#
# Usage: scripts/guest_push.sh <local-file> <remote-path> [version]
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"

LOCAL="$1"
REMOTE="$2"
VERSION="${3:-2.2.4}"
TMP="/tmp/.push.$$.b64"
B64="$(base64 < "$LOCAL" | tr -d '\n')"

{
  echo "rm -f $TMP"
  i=0
  while [ -n "$B64" ]; do
    echo "echo '${B64:0:400}' >> $TMP"
    B64="${B64:400}"
    i=$((i+1))
  done
  echo "openssl base64 -d -in $TMP -out $REMOTE"
  echo "chmod 755 $REMOTE"
  echo "rm -f $TMP"
  echo "wc -c < $REMOTE"
} | "$ROOT/webos" shell "$VERSION" | tr -d '\r' | tail -3
