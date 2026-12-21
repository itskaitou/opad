#!/usr/bin/env bash
# Fails when a public OPad tree still holds personal-build code or private names.
#
#   scripts/verify-public-clean.sh [DIR]     (default: the repo root)
#
# The built-in list covers code that only the personal build carries. Extra private names (people, hosts,
# team IDs) are read one per line from $OPAD_PRIVATE_PATTERNS, or from scripts/private-patterns.local
# when it exists; that file is gitignored, so the names never land in Git. Matching ignores case.
# Exit 0 and "0 hits" when clean.
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
dir="${1:-$(cd "$here/.." && pwd)}"
private="${OPAD_PRIVATE_PATTERNS:-$here/private-patterns.local}"
[ -d "$dir" ] || { echo "no such tree: $dir" >&2; exit 2; }

python3 -I - "$dir" "$private" <<'PY'
import os, re, sys

root, private = sys.argv[1], sys.argv[2]
patterns = ["TelemetryClient", "TelemetryModel", "TelemetryDiff", "TelemetryConfig", "TelemetryTransport",
            "TelemetryInstrumentation", "AgentLink", "OPAD_PERSONAL", "AppIconPersonal",
            "CaptureBoardClient", "input-boards", "PocketTile", "FileShareConfig", "/v1/pocket",
            "FleetPresenceConfig", "HostCaptureTransport", "OPadShare",
            "DictationLearning", "DictationLearnController", "opadDictationLearn",
            "ChiakiCore", "PS5RemotePlay", "build-chiaki-xcframework", "opad_chiaki", "libchiaki"]
if os.path.isfile(private):
    patterns += [line.strip() for line in open(private, encoding="utf-8") if line.strip() and not line.startswith("#")]
# Words that merely contain a pattern: a country in the emoji names, the public repo's owner.
allowed = ["somali", "itskaitou"]

rx = re.compile("|".join(re.escape(p) for p in patterns), re.I)
allow = re.compile("|".join(re.escape(a) for a in allowed), re.I)
skip_dirs = {".git", "DerivedData", ".build", "build", "xcuserdata", "target"}
self_paths = {os.path.join("scripts", "verify-public-clean.sh"), os.path.join("scripts", "private-patterns.local")}

hits = 0
for base, dirs, files in os.walk(root):
    dirs[:] = sorted(d for d in dirs if d not in skip_dirs)
    for name in sorted(files):
        path = os.path.join(base, name)
        rel = os.path.relpath(path, root)
        if rel in self_paths:
            continue
        for found in rx.finditer(rel):
            print(f"{rel}: file name matches"); hits += 1
        try:
            data = open(path, "rb").read()
        except OSError:
            continue
        text = data.decode("utf-8", "ignore")
        for n, line in enumerate(text.splitlines(), 1):
            masked = allow.sub(lambda m: "_" * len(m.group()), line)
            if rx.search(masked):
                print(f"{rel}:{n}: {line.strip()[:160]}"); hits += 1
print(f"{hits} hits ({len(patterns)} patterns)")
sys.exit(1 if hits else 0)
PY
