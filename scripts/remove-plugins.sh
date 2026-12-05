#!/usr/bin/env bash
# Remove every PlugIns/ directory and .appex bundle from an IPA, before signing, except the named ones.
# Adapted from SUB2-8687/vitrine (GPL-3).
# Usage: bash scripts/remove-plugins.sh <app.ipa> [kept extension name ...]
#   e.g. bash scripts/remove-plugins.sh out/retrine.ipa SpotifyGlassLiveActivity
set -euo pipefail

IPA="${1:-}"
[ -n "$IPA" ] && [ -f "$IPA" ] || { echo "usage: $0 <app.ipa> [kept extension name ...]" >&2; exit 1; }
shift
python3 -B - "$IPA" "$@" <<'PY'
from pathlib import Path
import re
import subprocess
import sys
import zipfile

ipa = Path(sys.argv[1]).resolve()
keep = {name + ".appex" for name in sys.argv[2:]}
for name in keep:
    if not re.fullmatch(r"[A-Za-z0-9_.-]+\.appex", name):
        sys.exit(f"not an extension name: {name[:-len('.appex')]}")

def kept(name):
    # Payload/X.app/PlugIns/<kept>.appex/..., and PlugIns/ itself while anything stays in it.
    parts = name.split("/")
    return bool(keep) and len(parts) >= 4 and parts[2] == "PlugIns" and (
        parts[3] in keep or (parts[3] == "" and len(parts) == 4))

def scan():
    with zipfile.ZipFile(ipa) as archive:
        names = archive.namelist()
    if not any(re.fullmatch(r"Payload/[^/]+\.app/Info\.plist", n) for n in names):
        raise ValueError("IPA has no Payload/*.app/Info.plist")
    plugins = [n for n in names if any(
        part == "PlugIns" or part.endswith(".appex") for part in n.split("/"))]
    present = {n.split("/")[3] for n in plugins if len(n.split("/")) > 4 and n.split("/")[2] == "PlugIns"}
    return [n for n in plugins if not kept(n)], present

members, present = scan()
missing = sorted(keep - present)
if missing:
    sys.exit(f"asked to keep extensions this IPA does not have: {', '.join(missing)}")
if not members:
    print("    no app extensions to remove in this IPA")
    sys.exit(0)
bundles = sorted({n[:n.index(".appex") + len(".appex")] for n in members if ".appex" in n})
print(f"==> removing app extensions from {ipa.name}", flush=True)
for bundle in bundles:
    print(f"    removed: {bundle}", flush=True)
for name in sorted(keep):
    print(f"    kept: {name}", flush=True)
# Literal archive member names avoid shell globs, argument limits and masked zip failures.
subprocess.run(["zip", "-q", "-d", "-nw", str(ipa), "-@"],
               input="\n".join(members) + "\n", text=True, check=True)
left, present = scan()
if left or present != keep:
    sys.exit("app extensions left after removal do not match the kept list")
print("    done: only the kept extensions are left" if keep else "    done: no PlugIns/ and no .appex left")
PY
