#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 HEARTU2
# SPDX-License-Identifier: GPL-3.0-only
"""Inspect a built/mounted .app; no modifications, no network, JSON evidence."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parent / 'tools'))
from check import FIRMWARE, upstream_text  # noqa: E402
import fetch  # noqa: E402
import licences  # noqa: E402

# Any account's home folder, so a build path cannot reach a published artifact.
HOME_PATH = re.compile(rb"/Users/(?!Shared/)[^/\0]+/")
# The bundled tools, their versions, licences and licence texts.
COMPONENTS = fetch.load(fetch.SOURCES)
# The only exception: files of the bundled Python that hold such a path as upstream
# wrote it, and only while they are the very files that sources.json pins.
UPSTREAM = {'Contents/Resources/Tools/' + name: digest
            for name, digest in upstream_text(COMPONENTS).items()}


def inspect(app):
    app = app.resolve(strict=True)
    problems = []
    files = []
    def check(condition, message):
        if not condition: problems.append(message)
    plist_path = app / 'Contents/Info.plist'
    with plist_path.open('rb') as stream: info = plistlib.load(stream)
    check(info.get('CFBundleIdentifier') == 'io.github.heartu2.webosonmac', 'unexpected bundle identifier')
    check(info.get('CFBundleShortVersionString') == '0.2.0', 'unexpected candidate version')
    runtime = app / 'Contents/Resources/Runtime'
    required = ['webos', 'configs/versions.json', 'scripts/make-devshell-image.sh',
                'scripts/guest_image.py', 'scripts/patch-touchpanel.py', 'scripts/overlay-guard.py',
                'scripts/patch-vgabios.py', 'guest/build/touchinject',
                'guest/build/libwebos_touchshim.so', 'guest/touchinject.c', 'guest/touchshim.c']
    for name in required: check((runtime / name).is_file(), 'missing runtime resource: ' + name)
    check((app/'Contents/Resources/THIRD_PARTY_NOTICES.md').is_file(), 'missing third-party notices')
    check((app/'Contents/Resources/LICENSE').is_file(), 'missing licence text')
    # An app that carries other projects' tools must carry their licence material.
    problems += ['licence material: ' + problem
                 for problem in licences.app_problems(app, COMPONENTS)]
    forbidden = {'.qcow2','.vmdk','.ova','.iso','.img','.bin','.raw','.zip','.ipk','.pem','.key','.pid','.sock'}
    # The only exception: the emulator's own firmware, where bundled tools keep it.
    firmware = {'Contents/Resources/Tools/share/qemu/' + name for name in FIRMWARE}
    for path in sorted(app.rglob('*')):
        relative = path.relative_to(app).as_posix()
        if path.is_symlink():
            check(False, 'unexpected bundle symlink: ' + relative)
            continue
        if not path.is_file(): continue
        check(path.suffix.lower() not in forbidden or relative in firmware, 'forbidden image/private/generated payload: ' + relative)
        check(not any(part in {'images','state','logs','third_party','.git','__pycache__'} for part in path.relative_to(app).parts), 'development data in bundle: ' + relative)
        data = path.read_bytes()
        digest = hashlib.sha256(data).hexdigest()
        check(UPSTREAM.get(relative) == digest or not HOME_PATH.search(data), 'personal build path in payload: ' + relative)
        files.append({'path':relative,'bytes':len(data),'sha256':digest})
    exe = app/'Contents/MacOS'/info['CFBundleExecutable']
    arch = subprocess.run(['/usr/bin/lipo','-archs',str(exe)],capture_output=True,text=True)
    check(arch.returncode == 0 and arch.stdout.strip() == 'arm64', 'frontend must be arm64 Mach-O')
    linked = subprocess.run(['/usr/bin/otool','-L',str(exe)],capture_output=True,text=True)
    check(linked.returncode == 0, 'otool dependency inspection failed')
    for line in linked.stdout.splitlines()[1:]:
        dependency = line.strip().split(' (')[0]
        check(dependency.startswith(('/System/Library/','/usr/lib/')), 'unbundled frontend library: ' + dependency)
    signature = subprocess.run(['/usr/bin/codesign','--verify','--deep','--strict',str(app)],capture_output=True,text=True)
    check(signature.returncode == 0, 'invalid application signature: ' + signature.stderr.strip())
    return {'schema':1,'app':str(app),'version':info.get('CFBundleShortVersionString'),
            'classification':'artifact-inspection-only','passed':not problems,'problems':problems,
            'architecture':arch.stdout.strip(),'frontend_dependencies':linked.stdout.splitlines()[1:],
            'files':files,'total_payload_bytes':sum(item['bytes'] for item in files)}


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('app',type=Path);parser.add_argument('--output',type=Path)
    args=parser.parse_args()
    result=inspect(args.app)
    rendered=json.dumps(result,indent=2)+'\n'
    if args.output: args.output.write_text(rendered)
    print(json.dumps({key:result[key] for key in ['passed','version','problems','total_payload_bytes']},indent=2))
    return 0 if result['passed'] else 1
if __name__=='__main__': sys.exit(main())
