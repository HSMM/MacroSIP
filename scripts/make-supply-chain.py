#!/usr/bin/env python3
"""Supply-chain artifacts for MacroSIP releases: CycloneDX 1.6 SBOM, THIRD_PARTY_NOTICES.txt, and SHA256SUMS.

Reads pinned versions, source URLs, SHA-256 digests, git revisions, and PJSIP patches directly from
scripts/build-pjsip.sh, scripts/pjsip-patches/*.patch, and Package.resolved so the SBOM and third-party
notices never drift from what is actually compiled and bundled into MacroSIP.app.

Usage:
  scripts/make-supply-chain.py --write-notices
      Write THIRD_PARTY_NOTICES.txt at the repository root from the current pinned versions.

  scripts/make-supply-chain.py --check
      Verify that THIRD_PARTY_NOTICES.txt matches the pinned dependencies and validate the CycloneDX 1.6 SBOM.

  scripts/make-supply-chain.py --release <version> <out-dir> [<asset> ...]
      Verify --check, write <out-dir>/MacroSIP-<version>.cdx.json and <out-dir>/THIRD_PARTY_NOTICES.txt,
      and write <out-dir>/SHA256SUMS covering every passed <asset> plus the generated SBOM and notices.
"""
from __future__ import annotations

import argparse
import datetime as dt
import hashlib
import json
import re
import sys
import uuid
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
BUILD_PJSIP = ROOT / "scripts" / "build-pjsip.sh"
PATCH_DIR = ROOT / "scripts" / "pjsip-patches"
PACKAGE_RESOLVED = ROOT / "Package.resolved"
PRODUCT_SWIFT = ROOT / "Sources" / "MacroSIPCore" / "Product.swift"
NOTICES_PATH = ROOT / "THIRD_PARTY_NOTICES.txt"

SBOM_NAMESPACE = uuid.UUID("7b8c9d4e-4316-4f25-8f25-5c7b0a4455ff")


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def sha256_normalized_text(path: Path) -> str:
    text = path.read_text(encoding="utf-8").replace("\r\n", "\n")
    return hashlib.sha256(text.encode("utf-8")).hexdigest()


def parse_shell_vars(text: str) -> dict[str, str]:
    raw: dict[str, str] = {}
    for m in re.finditer(r'^([A-Z0-9_]+)="([^"]*)"\s*$', text, re.M):
        key, val = m.group(1), m.group(2)
        val = re.sub(r"\$\{([A-Z0-9_]+)\}", lambda sub: raw.get(sub.group(1), sub.group(0)), val)
        raw[key] = val
    return raw


def load_recipe() -> dict:
    sh = parse_shell_vars(BUILD_PJSIP.read_text(encoding="utf-8"))
    required = [
        "PJ_VERSION", "PJ_URL", "PJ_SHA256",
        "OPENSSL_VERSION", "OPENSSL_URL", "OPENSSL_SHA256",
        "OPUS_VERSION", "OPUS_URL", "OPUS_SHA256",
        "MIN_MACOS",
    ]
    for k in required:
        if k not in sh or not sh[k]:
            raise ValueError(f"missing {k} in {BUILD_PJSIP}")
    for k in ("PJ_SHA256", "OPENSSL_SHA256", "OPUS_SHA256"):
        if not re.fullmatch(r"[0-9a-f]{64}", sh[k]):
            raise ValueError(f"invalid SHA-256 in {k}: {sh[k]!r}")

    resolved = json.loads(PACKAGE_RESOLVED.read_text(encoding="utf-8"))
    pins = {p["identity"]: p for p in resolved.get("pins", [])}
    if "sparkle" not in pins:
        raise ValueError("sparkle pin missing from Package.resolved")
    sp = pins["sparkle"]
    sp_version = sp["state"]["version"]
    sp_revision = sp["state"]["revision"]
    sp_location = sp["location"]
    if not re.fullmatch(r"[0-9a-f]{40}", sp_revision):
        raise ValueError(f"invalid Sparkle revision: {sp_revision!r}")

    prod = PRODUCT_SWIFT.read_text(encoding="utf-8")
    m = re.search(r'fallbackVersion\s*=\s*"([^"]+)"', prod)
    fallback_version = m.group(1) if m else "0.0.0"

    patches = []
    if PATCH_DIR.is_dir():
        for p in sorted(PATCH_DIR.glob("*.patch")):
            patches.append({
                "name": p.name,
                "path": f"scripts/pjsip-patches/{p.name}",
                "sha256": sha256_normalized_text(p),
            })

    return {
        "fallback_version": fallback_version,
        "min_macos": sh["MIN_MACOS"],
        "pjsip": {
            "version": sh["PJ_VERSION"],
            "url": sh["PJ_URL"],
            "sha256": sh["PJ_SHA256"],
            "patches": patches,
        },
        "openssl": {
            "version": sh["OPENSSL_VERSION"],
            "url": sh["OPENSSL_URL"],
            "sha256": sh["OPENSSL_SHA256"],
        },
        "opus": {
            "version": sh["OPUS_VERSION"],
            "url": sh["OPUS_URL"],
            "sha256": sh["OPUS_SHA256"],
        },
        "sparkle": {
            "version": sp_version,
            "url": sp_location,
            "revision": sp_revision,
        },
    }


def render_notices(recipe: dict) -> str:
    pj = recipe["pjsip"]
    ossl = recipe["openssl"]
    opus = recipe["opus"]
    sp = recipe["sparkle"]
    patch_names = ", ".join(p["name"] for p in pj["patches"]) or "none"

    return f"""MacroSIP — Third-Party Software Notices and Licenses
====================================================

MacroSIP is licensed under the GNU General Public License version 2 or (at your
option) any later version (GPL-2.0-or-later); see LICENSE in the MacroSIP
repository (https://github.com/HSMM/MacroSIP).

This file lists the third-party open-source components statically linked or
bundled in MacroSIP.app, together with their copyright notices and license
terms. Generated from scripts/build-pjsip.sh and Package.resolved by
scripts/make-supply-chain.py.

Summary of Bundled Components
-----------------------------
1. PJSIP (pjproject) {pj['version']} — GPL-2.0-or-later
   Source: {pj['url']}
   SHA-256: {pj['sha256']}
   Local patches: {patch_names}
   Bundled PJSIP third_party libraries statically linked into MacroSIP:
   - libsrtp 2.5.0 (BSD-3-Clause, Cisco Systems, Inc.)
   - WebRTC Audio Processing / AEC (BSD-3-Clause, The WebRTC project authors)
   - Speex codec (BSD-3-Clause, Xiph.org Foundation)
   - GSM 06.10 codec 1.0.12 (TU Berlin permissive notice)
   - iLBC codec (RFC 3951 / The Internet Society / Global IP Sound)
   - ITU-T G.722.1 (Siren7 / Siren14) Release 2.1 (Polycom, Inc.)
   - libresample 1.7 (LGPL-2.1-or-later, Free Software Foundation / CCRMA)
2. OpenSSL {ossl['version']} — Apache-2.0
   Source: {ossl['url']}
   SHA-256: {ossl['sha256']}
3. Opus {opus['version']} — BSD-3-Clause
   Source: {opus['url']}
   SHA-256: {opus['sha256']}
4. Sparkle {sp['version']} — MIT (with bspatch BSD-2-Clause, sais-lite MIT, ed25519 Zlib)
   Source: {sp['url']}
   Revision: {sp['revision']}

Note: MacroSIP also dynamically links against macOS system frameworks and
/usr/lib/libldap.dylib provided by Apple as part of macOS (>= {recipe['min_macos']}).

================================================================================
1. PJSIP (pjproject) {pj['version']}
================================================================================

Copyright (C) 2008-2026 Teluu Inc. (http://www.teluu.com)
Copyright (C) 2003-2008 Benny Prijono <benny@prijono.org>

PJSIP is free software; you can redistribute it and/or modify it under the
terms of the GNU General Public License as published by the Free Software
Foundation; either version 2 of the License, or (at your option) any later
version.

PJSIP is distributed in the hope that it will be useful, but WITHOUT ANY
WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
A PARTICULAR PURPOSE. See the GNU General Public License for more details.

--------------------------------------------------------------------------------
1a. libSRTP 2.5.0 (pjproject/third_party/srtp) — BSD-3-Clause
--------------------------------------------------------------------------------

Copyright (c) 2001-2017 Cisco Systems, Inc.
All rights reserved.

Redistribution and use in source and binary forms, with or without
modification, are permitted provided that the following conditions
are met:

  Redistributions of source code must retain the above copyright
  notice, this list of conditions and the following disclaimer.

  Redistributions in binary form must reproduce the above
  copyright notice, this list of conditions and the following
  disclaimer in the documentation and/or other materials provided
  with the distribution.

  Neither the name of the Cisco Systems, Inc. nor the names of its
  contributors may be used to endorse or promote products derived
  from this software without specific prior written permission.

THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS
"AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT
LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS
FOR A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE
COPYRIGHT HOLDERS OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT,
INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES
(INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR
SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION)
HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT,
STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE)
ARISING IN ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED
OF THE POSSIBILITY OF SUCH DAMAGE.

--------------------------------------------------------------------------------
1b. WebRTC Audio Processing / AEC (pjproject/third_party/webrtc) — BSD-3-Clause
--------------------------------------------------------------------------------

Copyright (c) 2011, The WebRTC project authors. All rights reserved.

Redistribution and use in source and binary forms, with or without
modification, are permitted provided that the following conditions are
met:

  * Redistributions of source code must retain the above copyright
    notice, this list of conditions and the following disclaimer.

  * Redistributions in binary form must reproduce the above copyright
    notice, this list of conditions and the following disclaimer in
    the documentation and/or other materials provided with the
    distribution.

  * Neither the name of Google nor the names of its contributors may
    be used to endorse or promote products derived from this software
    without specific prior written permission.

THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS
"AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT
LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR
A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT
HOLDER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL,
SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT
LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY
THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
(INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.

--------------------------------------------------------------------------------
1c. Speex Codec (pjproject/third_party/speex) — BSD-3-Clause
--------------------------------------------------------------------------------

Copyright 2002-2008 Xiph.org Foundation
Copyright 2002-2008 Jean-Marc Valin
Copyright 2005-2007 Analog Devices Inc.
Copyright 2005-2008 Commonwealth Scientific and Industrial Research Organisation (CSIRO)
Copyright 1993, 2002, 2006 David Rowe
Copyright 2003 EpicGames
Copyright 1992-1994 Jutta Degener, Carsten Bormann

Redistribution and use in source and binary forms, with or without
modification, are permitted provided that the following conditions
are met:

- Redistributions of source code must retain the above copyright
notice, this list of conditions and the following disclaimer.

- Redistributions in binary form must reproduce the above copyright
notice, this list of conditions and the following disclaimer in the
documentation and/or other materials provided with the distribution.

- Neither the name of the Xiph.org Foundation nor the names of its
contributors may be used to endorse or promote products derived from
this software without specific prior written permission.

THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS
``AS IS'' AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT
LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR
A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE FOUNDATION OR
CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL,
EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO,
PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR
PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF
LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING
NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF THIS
SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.

--------------------------------------------------------------------------------
1d. GSM 06.10 1.0.12 (pjproject/third_party/gsm)
--------------------------------------------------------------------------------

Copyright 1992, 1993, 1994 by Jutta Degener and Carsten Bormann,
Technische Universitaet Berlin

Permission to use, copy, modify, and distribute this software for any purpose
with or without fee is hereby granted, provided that this notice is not removed
and that neither the authors nor the Technische Universitaet Berlin are deemed
to have made any representations as to the suitability of this software for any
purpose nor are held responsible for any defects of this software. THERE IS
ABSOLUTELY NO WARRANTY FOR THIS SOFTWARE.

--------------------------------------------------------------------------------
1e. iLBC Speech Coder (pjproject/third_party/ilbc)
--------------------------------------------------------------------------------

iLBC Speech Coder ANSI-C Source Code (RFC 3951).
Copyright (C) The Internet Society (2004). All Rights Reserved.

--------------------------------------------------------------------------------
1f. ITU-T G.722.1 / Annex C Release 2.1 (pjproject/third_party/g7221)
--------------------------------------------------------------------------------

ITU-T G.722.1 (2005-05) - Fixed point implementation for main body and Annex C
Software Release 2.1 (2008-06).
Copyright (c) 2004 Polycom, Inc. All rights reserved.

--------------------------------------------------------------------------------
1g. libresample 1.7 (pjproject/third_party/resample) — LGPL-2.1-or-later
--------------------------------------------------------------------------------

Sampling-rate conversion and FIR digital filter design library (CCRMA,
Stanford University; SNDLIB portions Copyright 2000 Bill Schottstaedt).
Distributed under the GNU Lesser General Public License, Version 2.1
(February 1999) or later; full text at https://www.gnu.org/licenses/old-licenses/lgpl-2.1.txt.

================================================================================
2. OpenSSL {ossl['version']} — Apache License 2.0
================================================================================

Copyright (c) 1998-2026 The OpenSSL Project Authors. All rights reserved.
Copyright (c) 1995-1998 Eric A. Young, Tim J. Hudson. All rights reserved.

Licensed under the Apache License, Version 2.0 (the "License"); you may not use
OpenSSL except in compliance with the License. You may obtain a copy of the
License at:

    https://www.apache.org/licenses/LICENSE-2.0

Unless required by applicable law or agreed to in writing, software distributed
under the License is distributed on an "AS IS" BASIS, WITHOUT WARRANTIES OR
CONDITIONS OF ANY KIND, either express or implied. See the License for the
specific language governing permissions and limitations under the License.

(Note: MacroSIP is licensed under GPL-2.0-or-later, allowing redistribution of
the combined work with Apache-2.0 components under the terms of GPLv3 as
permitted by the "or any later version" clause of MacroSIP and PJSIP.)

================================================================================
3. Opus {opus['version']} — BSD-3-Clause
================================================================================

Copyright 2001-2023 Xiph.Org, Skype Limited, Octasic,
                    Jean-Marc Valin, Timothy B. Terriberry,
                    CSIRO, Gregory Maxwell, Mark Borgerding,
                    Erik de Castro Lopo, Mozilla, Amazon

Redistribution and use in source and binary forms, with or without
modification, are permitted provided that the following conditions
are met:

- Redistributions of source code must retain the above copyright
notice, this list of conditions and the following disclaimer.

- Redistributions in binary form must reproduce the above copyright
notice, this list of conditions and the following disclaimer in the
documentation and/or other materials provided with the distribution.

- Neither the name of Internet Society, IETF or IETF Trust, nor the
names of specific contributors, may be used to endorse or promote
products derived from this software without specific prior written
permission.

THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS
``AS IS'' AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT
LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR
A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT OWNER
OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL,
EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO,
PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR
PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF
LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING
NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF THIS
SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.

Opus is subject to the royalty-free patent licenses specified at:
- Xiph.Org Foundation: https://datatracker.ietf.org/ipr/1524/
- Microsoft Corporation: https://datatracker.ietf.org/ipr/1914/
- Broadcom Corporation: https://datatracker.ietf.org/ipr/1526/

================================================================================
4. Sparkle {sp['version']} — MIT License (and embedded external licenses)
================================================================================

Copyright (c) 2006-2013 Andy Matuschak.
Copyright (c) 2009-2013 Elgato Systems GmbH.
Copyright (c) 2011-2014 Kornel Lesinski.
Copyright (c) 2015-2017 Mayur Pawashe.
Copyright (c) 2014 C.W. Betts.
Copyright (c) 2014 Petroules Corporation.
Copyright (c) 2014 Big Nerd Ranch.
All rights reserved.

Permission is hereby granted, free of charge, to any person obtaining a copy of
this software and associated documentation files (the "Software"), to deal in
the Software without restriction, including without limitation the rights to
use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of
the Software, and to permit persons to whom the Software is furnished to do so,
subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS
FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR
COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER
IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN
CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.

Sparkle External Licenses:
--------------------------

1) bspatch.c and bsdiff.c, from bsdiff 4.3 <http://www.daemonology.net/bsdiff/>:
Copyright 2003-2005 Colin Percival. All rights reserved.
Redistribution and use in source and binary forms, with or without modification,
are permitted providing that the copyright notice, this list of conditions and
the following disclaimer are retained in source and binary redistributions.
THIS SOFTWARE IS PROVIDED BY THE AUTHOR ``AS IS'' AND ANY EXPRESS OR IMPLIED
WARRANTIES ARE DISCLAIMED.

2) sais.c and sais.h, from sais-lite (2010/08/07):
Copyright (c) 2008-2010 Yuta Mori. All Rights Reserved.
Licensed under the MIT License.

3) Portable C implementation of Ed25519 <https://github.com/orlp/ed25519>:
Copyright (c) 2015 Orson Peters <orsonpeters@gmail.com>.
Licensed under the zlib/libpng-style permissive license.

4) SUSignatureVerifier.m:
Copyright (c) 2011 Mark Hamlin. All rights reserved.
Licensed under the BSD 2-Clause License.
"""


def build_cyclonedx_sbom(
    recipe: dict,
    version: str,
    dmg_sha256: str | None = None,
    timestamp: str | None = None,
) -> dict:
    pj = recipe["pjsip"]
    ossl = recipe["openssl"]
    opus = recipe["opus"]
    sp = recipe["sparkle"]

    ts = timestamp or dt.datetime.now(dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    serial = uuid.uuid5(SBOM_NAMESPACE, f"MacroSIP:{version}:{pj['sha256']}:{ossl['sha256']}:{opus['sha256']}:{sp['revision']}")

    root_component: dict = {
        "type": "application",
        "bom-ref": f"pkg:github/HSMM/MacroSIP@{version}",
        "name": "MacroSIP",
        "version": version,
        "description": "Native MicroSIP-style SIP softphone for macOS (Apple Silicon & Intel) — Swift, SwiftUI, and PJSIP",
        "purl": f"pkg:github/HSMM/MacroSIP@{version}",
        "licenses": [{"license": {"id": "GPL-2.0-or-later"}}],
        "externalReferences": [
            {"type": "vcs", "url": "https://github.com/HSMM/MacroSIP"},
            {"type": "documentation", "url": "https://hsmm.github.io/MacroSIP/wiki/"},
            {"type": "issue-tracker", "url": "https://github.com/HSMM/MacroSIP/issues"},
        ],
    }
    if dmg_sha256:
        root_component["hashes"] = [{"alg": "SHA-256", "content": dmg_sha256}]

    pjsip_component: dict = {
        "type": "library",
        "bom-ref": f"pkg:github/pjsip/pjproject@{pj['version']}",
        "name": "pjproject",
        "version": pj["version"],
        "description": "PJSIP open-source SIP, media, and NAT traversal library (static universal arm64 + x86_64)",
        "scope": "required",
        "purl": f"pkg:github/pjsip/pjproject@{pj['version']}",
        "hashes": [{"alg": "SHA-256", "content": pj["sha256"]}],
        "licenses": [{"license": {"id": "GPL-2.0-or-later"}}],
        "externalReferences": [{"type": "distribution", "url": pj["url"]}],
    }
    if pj["patches"]:
        pjsip_component["pedigree"] = {
            "patches": [
                {
                    "type": "unofficial",
                    "diff": {"url": f"https://github.com/HSMM/MacroSIP/blob/main/{p['path']}"},
                    "resolves": [{"type": "defect", "name": p["name"], "description": f"SHA-256 {p['sha256']}"}],
                }
                for p in pj["patches"]
            ]
        }

    pjsip_subcomponents = [
        {
            "type": "library",
            "bom-ref": "pkg:generic/pjproject-libsrtp@2.5.0",
            "name": "libsrtp",
            "version": "2.5.0",
            "description": "Cisco libSRTP bundled in pjproject/third_party/srtp",
            "scope": "required",
            "purl": "pkg:generic/pjproject-libsrtp@2.5.0",
            "licenses": [{"license": {"id": "BSD-3-Clause"}}],
        },
        {
            "type": "library",
            "bom-ref": "pkg:generic/pjproject-webrtc-aec@90",
            "name": "webrtc-audio-processing",
            "version": "90",
            "description": "WebRTC acoustic echo cancellation bundled in pjproject/third_party/webrtc",
            "scope": "required",
            "purl": "pkg:generic/pjproject-webrtc-aec@90",
            "licenses": [{"license": {"id": "BSD-3-Clause"}}],
        },
        {
            "type": "library",
            "bom-ref": "pkg:generic/pjproject-speex@1.2",
            "name": "speex",
            "version": "1.2",
            "description": "Speex narrowband/wideband/ultra-wideband codec bundled in pjproject/third_party/speex",
            "scope": "required",
            "purl": "pkg:generic/pjproject-speex@1.2",
            "licenses": [{"license": {"id": "BSD-3-Clause"}}],
        },
        {
            "type": "library",
            "bom-ref": "pkg:generic/pjproject-gsm@1.0.12",
            "name": "gsm",
            "version": "1.0.12",
            "description": "TU Berlin GSM 06.10 codec bundled in pjproject/third_party/gsm",
            "scope": "required",
            "purl": "pkg:generic/pjproject-gsm@1.0.12",
            "licenses": [{"license": {"name": "TU-Berlin-2.0"}}],
        },
        {
            "type": "library",
            "bom-ref": "pkg:generic/pjproject-ilbc@2004",
            "name": "ilbc",
            "version": "2004",
            "description": "iLBC RFC 3951 codec bundled in pjproject/third_party/ilbc",
            "scope": "required",
            "purl": "pkg:generic/pjproject-ilbc@2004",
            "licenses": [{"license": {"name": "IETF RFC 3951 Reference Implementation Notice"}}],
        },
        {
            "type": "library",
            "bom-ref": "pkg:generic/pjproject-g7221@2.1",
            "name": "g7221",
            "version": "2.1",
            "description": "Polycom ITU-T G.722.1 (Siren7/Siren14) codec bundled in pjproject/third_party/g7221",
            "scope": "required",
            "purl": "pkg:generic/pjproject-g7221@2.1",
            "licenses": [{"license": {"name": "Polycom ITU-T G.722.1 Software License"}}],
        },
        {
            "type": "library",
            "bom-ref": "pkg:generic/pjproject-libresample@1.7",
            "name": "libresample",
            "version": "1.7",
            "description": "CCRMA sampling-rate conversion library bundled in pjproject/third_party/resample",
            "scope": "required",
            "purl": "pkg:generic/pjproject-libresample@1.7",
            "licenses": [{"license": {"id": "LGPL-2.1-or-later"}}],
        },
    ]

    components = [
        pjsip_component,
        *pjsip_subcomponents,
        {
            "type": "library",
            "bom-ref": f"pkg:github/openssl/openssl@{ossl['version']}",
            "name": "openssl",
            "version": ossl["version"],
            "description": "OpenSSL TLS 1.2/1.3 & crypto static libraries (libssl.a, libcrypto.a)",
            "scope": "required",
            "purl": f"pkg:github/openssl/openssl@{ossl['version']}",
            "hashes": [{"alg": "SHA-256", "content": ossl["sha256"]}],
            "licenses": [{"license": {"id": "Apache-2.0"}}],
            "externalReferences": [{"type": "distribution", "url": ossl["url"]}],
        },
        {
            "type": "library",
            "bom-ref": f"pkg:generic/opus@{opus['version']}",
            "name": "opus",
            "version": opus["version"],
            "description": "Xiph.Org libopus static audio codec library (libopus.a)",
            "scope": "required",
            "purl": f"pkg:generic/opus@{opus['version']}?download_url={opus['url']}",
            "hashes": [{"alg": "SHA-256", "content": opus["sha256"]}],
            "licenses": [{"license": {"id": "BSD-3-Clause"}}],
            "externalReferences": [{"type": "distribution", "url": opus["url"]}],
        },
        {
            "type": "framework",
            "bom-ref": f"pkg:swift/github.com/sparkle-project/Sparkle@{sp['version']}",
            "name": "Sparkle",
            "version": sp["version"],
            "description": f"Sparkle macOS in-app update framework (git revision {sp['revision']})",
            "scope": "required",
            "purl": f"pkg:swift/github.com/sparkle-project/Sparkle@{sp['version']}",
            "licenses": [{"license": {"id": "MIT"}}],
            "externalReferences": [{"type": "vcs", "url": f"{sp['url']}@{sp['revision']}"}],
        },
    ]

    pjsip_dep_refs = [
        c["bom-ref"] for c in pjsip_subcomponents
    ] + [
        f"pkg:github/openssl/openssl@{ossl['version']}",
        f"pkg:generic/opus@{opus['version']}",
    ]

    dependencies = [
        {
            "ref": root_component["bom-ref"],
            "dependsOn": [
                pjsip_component["bom-ref"],
                f"pkg:github/openssl/openssl@{ossl['version']}",
                f"pkg:generic/opus@{opus['version']}",
                f"pkg:swift/github.com/sparkle-project/Sparkle@{sp['version']}",
            ],
        },
        {
            "ref": pjsip_component["bom-ref"],
            "dependsOn": pjsip_dep_refs,
        },
        *[
            {"ref": c["bom-ref"], "dependsOn": []}
            for c in components
            if c["bom-ref"] != pjsip_component["bom-ref"]
        ],
    ]

    return {
        "bomFormat": "CycloneDX",
        "specVersion": "1.6",
        "serialNumber": f"urn:uuid:{serial}",
        "version": 1,
        "metadata": {
            "timestamp": ts,
            "tools": {
                "components": [
                    {
                        "type": "application",
                        "name": "make-supply-chain.py",
                        "version": "1.0.0",
                    }
                ]
            },
            "component": root_component,
        },
        "components": components,
        "dependencies": dependencies,
    }


def validate_sbom(sbom: dict, recipe: dict) -> None:
    if sbom.get("bomFormat") != "CycloneDX" or sbom.get("specVersion") != "1.6":
        raise ValueError("SBOM is not CycloneDX 1.6")
    if not str(sbom.get("serialNumber", "")).startswith("urn:uuid:"):
        raise ValueError("SBOM serialNumber must be urn:uuid:...")
    root_ref = sbom["metadata"]["component"]["bom-ref"]
    comp_refs = [c["bom-ref"] for c in sbom["components"]]
    if len(comp_refs) != len(set(comp_refs)):
        raise ValueError("duplicate bom-ref in SBOM components")
    all_refs = {root_ref, *comp_refs}
    dep_refs = {d["ref"] for d in sbom["dependencies"]}
    if dep_refs != all_refs:
        raise ValueError(f"SBOM dependencies refs mismatch: {dep_refs ^ all_refs}")
    for d in sbom["dependencies"]:
        unknown = set(d["dependsOn"]) - all_refs
        if unknown:
            raise ValueError(f"SBOM dependency references unknown bom-ref: {unknown}")
    by_name = {c["name"]: c for c in sbom["components"]}
    for key, name in [("pjsip", "pjproject"), ("openssl", "openssl"), ("opus", "opus"), ("sparkle", "Sparkle")]:
        if by_name[name]["version"] != recipe[key]["version"]:
            raise ValueError(f"SBOM {name} version mismatch")


def check_all() -> dict:
    recipe = load_recipe()
    expected = render_notices(recipe)
    if not NOTICES_PATH.is_file():
        raise ValueError(f"{NOTICES_PATH} is missing (run scripts/make-supply-chain.py --write-notices)")
    actual = NOTICES_PATH.read_text(encoding="utf-8").replace("\r\n", "\n")
    if actual != expected:
        raise ValueError(
            f"{NOTICES_PATH.name} is out of sync with scripts/build-pjsip.sh or Package.resolved "
            "(run: python3 scripts/make-supply-chain.py --write-notices)"
        )
    sbom = build_cyclonedx_sbom(recipe, version=recipe["fallback_version"], timestamp="2026-01-01T00:00:00Z")
    validate_sbom(sbom, recipe)
    return recipe


def build_release(version: str, out_dir: Path, assets: list[Path]) -> dict[str, Path]:
    recipe = check_all()
    out_dir.mkdir(parents=True, exist_ok=True)

    for asset in assets:
        if not asset.is_file():
            raise FileNotFoundError(f"release asset not found: {asset}")

    dmg_sha = None
    expected_dmg_name = f"MacroSIP-{version}.dmg"
    for asset in assets:
        if asset.name == expected_dmg_name:
            dmg_sha = sha256_file(asset)
            break

    sbom = build_cyclonedx_sbom(recipe, version=version, dmg_sha256=dmg_sha)
    validate_sbom(sbom, recipe)

    sbom_path = out_dir / f"MacroSIP-{version}.cdx.json"
    sbom_path.write_text(json.dumps(sbom, indent=2, ensure_ascii=False) + "\n", encoding="utf-8", newline="\n")

    notices_out = out_dir / "THIRD_PARTY_NOTICES.txt"
    notices_out.write_text(render_notices(recipe), encoding="utf-8", newline="\n")

    to_hash: dict[str, Path] = {}
    for p in [*assets, sbom_path, notices_out]:
        if p.name in to_hash and to_hash[p.name].resolve() != p.resolve():
            raise ValueError(f"duplicate asset basename in SHA256SUMS: {p.name}")
        to_hash[p.name] = p

    sums_lines = [f"{sha256_file(to_hash[name])}  {name}" for name in sorted(to_hash)]
    sums_path = out_dir / "SHA256SUMS"
    sums_path.write_text("\n".join(sums_lines) + "\n", encoding="utf-8", newline="\n")

    return {"sbom": sbom_path, "notices": notices_out, "sha256sums": sums_path}


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Generate and verify MacroSIP supply-chain release artifacts.")
    group = parser.add_mutually_exclusive_group(required=True)
    group.add_argument("--write-notices", action="store_true", help="Write THIRD_PARTY_NOTICES.txt at repo root")
    group.add_argument("--check", action="store_true", help="Verify THIRD_PARTY_NOTICES.txt and CycloneDX SBOM")
    group.add_argument("--release", nargs=2, metavar=("VERSION", "OUT_DIR"),
                       help="Generate CycloneDX SBOM, THIRD_PARTY_NOTICES.txt, and SHA256SUMS into OUT_DIR")
    parser.add_argument("assets", nargs="*", help="Additional release asset files to include in SHA256SUMS")
    args = parser.parse_args(argv)

    try:
        if args.write_notices:
            recipe = load_recipe()
            NOTICES_PATH.write_text(render_notices(recipe), encoding="utf-8", newline="\n")
            print(f"wrote {NOTICES_PATH}")
            return 0
        if args.check:
            recipe = check_all()
            print(
                f"supply-chain ok: PJSIP {recipe['pjsip']['version']}, "
                f"OpenSSL {recipe['openssl']['version']}, "
                f"Opus {recipe['opus']['version']}, "
                f"Sparkle {recipe['sparkle']['version']}"
            )
            return 0
        version, out_dir = args.release
        written = build_release(version, Path(out_dir), [Path(a) for a in args.assets])
        for kind, path in written.items():
            print(f"{kind}: {path}")
        return 0
    except Exception as exc:
        print(f"error: {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
