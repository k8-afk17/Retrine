#!/usr/bin/env python3
"""The fork's own SideStore source (custom branch only).

SideStore offers an update only when the installed app's CFBundleVersion differs from the source's buildVersion, and
every Retrine IPA keeps Spotify's, so a new Retrine on the same Spotify read as the installed one ("OPEN").

  sidestore-source.py patch  <repo>               makes an upstream checkout's runtime checks accept that suffix
  sidestore-source.py bump   <ipa> <tag> <run>    appends ".<release>.<run>" to CFBundleVersion, prints the new value
  sidestore-source.py record <ipa> <tag> <url> <entitlements.plist> <notes.md> <source.json> <icon-url>

The runtime checks that pin Spotify's build (WireGuard, Pixie) compare only the part before the first ".".
"""
import datetime
import hashlib
import json
import os
import plistlib
import re
import subprocess
import sys
import tempfile
import zipfile

KEEP = 3  # versions listed; build-ipa.yml deletes the Dropbox files of older ones
NEWS_KEEP = 10


def app_plist(names):
    found = [n for n in names if re.fullmatch(r"Payload/[^/]+\.app/Info\.plist", n)]
    if len(found) != 1:
        raise SystemExit(f"expected one app Info.plist, found {found}")
    return found[0]


def release_number(tag):
    match = re.fullmatch(r"v(\d+)\.(\d+)\.(\d+)", tag)
    if not match or any(int(part) > 99 for part in match.groups()[1:]):
        raise SystemExit(f"not a release tag: {tag}")
    major, minor, patch = map(int, match.groups())
    return major * 10000 + minor * 100 + patch


# The same change as custom's own (SGWGAdmission.m, TargetAdmission.h), for building upstream's code as it is.
PATCHES = {
    "tweak/Sources/Shared/WireGuard/SGWGAdmission.m": (
        '    NSString *build = [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleVersion"];\n',
        '    NSString *build = [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleVersion"];\n'
        '    if ([build isKindOfClass:NSString.class]) build = [build componentsSeparatedByString:@"."].firstObject;\n'),
    "NativeDownloads/src/TargetAdmission.h": (
        '![info[@"CFBundleVersion"] isEqual:@SAPProfileBuild]',
        '![([info[@"CFBundleVersion"] isKindOfClass:NSString.class]?[info[@"CFBundleVersion"] '
        'componentsSeparatedByString:@"."].firstObject:info[@"CFBundleVersion"]) isEqual:@SAPProfileBuild]'),
}


def patch(repo):
    for path, (old, new) in PATCHES.items():
        full = os.path.join(repo, path)
        with open(full, encoding="utf-8") as f:
            text = f.read()
        if "componentsSeparatedByString:@\".\"]" in text:
            print(f"{path}: already accepts the suffix")
            continue
        if text.count(old) != 1:
            raise SystemExit(f"{path}: the CFBundleVersion check changed upstream; update PATCHES")
        with open(full, "w", encoding="utf-8") as f:
            f.write(text.replace(old, new))
        print(f"{path}: patched")


def bump(ipa, tag, run):
    with zipfile.ZipFile(ipa) as archive:
        names = archive.namelist()
        main = app_plist(names)
        info = plistlib.loads(archive.read(main))
        base = str(info["CFBundleVersion"])
        if not base.isdigit():
            raise SystemExit(f"CFBundleVersion {base} is not Spotify's plain build number")
        new = f"{base}.{release_number(tag)}.{int(run)}"
        # Extensions must carry their app's build; NO_PLUGINS builds have none.
        plists = [main] + [n for n in names if re.fullmatch(r"Payload/[^/]+\.app/PlugIns/[^/]+\.appex/Info\.plist", n)]
        contents = {n: plistlib.loads(archive.read(n)) for n in plists}
    with tempfile.TemporaryDirectory() as work:
        for name, plist in contents.items():
            if str(plist.get("CFBundleVersion")) == base:
                plist["CFBundleVersion"] = new
            os.makedirs(os.path.join(work, os.path.dirname(name)), exist_ok=True)
            with open(os.path.join(work, name), "wb") as f:
                plistlib.dump(plist, f, fmt=plistlib.FMT_BINARY)
        subprocess.run(["zip", "-q", os.path.abspath(ipa), *plists], cwd=work, check=True)
    print(new)


def record(ipa, tag, url, entitlements_path, notes_path, source_path, icon_url):
    with zipfile.ZipFile(ipa) as archive:
        info = plistlib.loads(archive.read(app_plist(archive.namelist())))
    with open(entitlements_path, "rb") as f:
        entitlements = plistlib.load(f)
    digest = hashlib.sha256()
    with open(ipa, "rb") as f:
        for block in iter(lambda: f.read(1 << 20), b""):
            digest.update(block)
    with open(notes_path, encoding="utf-8") as f:
        notes = f.read().strip() or f"Retrine {tag[1:]}"
    bundle = info["CFBundleIdentifier"]
    version = {
        "version": info["CFBundleShortVersionString"],
        "buildVersion": str(info["CFBundleVersion"]),
        "marketingVersion": tag[1:],
        "date": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "localizedDescription": notes,
        "downloadURL": url,
        "size": os.path.getsize(ipa),
        "sha256": digest.hexdigest(),
        "minOSVersion": info.get("MinimumOSVersion", "16.1"),
    }
    try:
        with open(source_path, encoding="utf-8") as f:
            source = json.load(f)
    except FileNotFoundError:
        source = {"name": "Retrine (custom)", "identifier": "io.github.retrine.custom", "apps": [], "news": []}
    app = next((a for a in source["apps"] if a.get("bundleIdentifier") == bundle), None)
    if app is None:
        app = {"name": "Retrine (custom)", "bundleIdentifier": bundle, "developerName": "Retrine",
               "subtitle": "Spotify with Retrine, built from the custom branch", "versions": []}
        source["apps"].append(app)
    app["iconURL"] = icon_url
    app["localizedDescription"] = "Retrine built from the custom branch for each upstream release."
    app["appPermissions"] = {
        "entitlements": sorted(entitlements),
        "privacy": {k: v for k, v in info.items() if k.startswith("NS") and k.endswith("UsageDescription")},
    }
    app["versions"] = [version] + [v for v in app["versions"] if v.get("buildVersion") != version["buildVersion"]][:KEEP - 1]
    # One NEWS item per release, never per rebuild: SideStore shows an identifier once.
    news = source.setdefault("news", [])
    identifier = f"retrine-{tag[1:]}"
    if not any(n.get("identifier") == identifier for n in news):
        news.append({"identifier": identifier, "title": f"Retrine {tag[1:]}", "date": version["date"],
                     "caption": notes[:300], "url": f"https://github.com/oneulddu/Retrine/releases/tag/{tag}",
                     "appID": bundle, "notify": True})
    source["news"] = news[-NEWS_KEEP:]
    with open(source_path, "w", encoding="utf-8") as f:
        json.dump(source, f, ensure_ascii=False, indent=2)
        f.write("\n")


if __name__ == "__main__":
    command, *args = sys.argv[1:]
    {"patch": patch, "bump": bump, "record": record}[command](*args)
