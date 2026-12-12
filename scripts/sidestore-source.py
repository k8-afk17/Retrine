#!/usr/bin/env python3
"""The fork's own SideStore source (custom branch only).

SideStore offers an update only when the source's `version` is a higher semantic version than the installed app's
CFBundleShortVersionString (buildVersion plays no part), and it installs only an IPA whose short version equals the
source's. Every Retrine IPA keeps Spotify's, so a new Retrine on the same Spotify read as the installed one ("OPEN").
So the published IPA declares major.minor.(patch*100000+run), 9.2.2 -> 9.2.200024, which grows with every build and every
Spotify version, keeps Spotify's own values under RetrineSpotifyVersion/RetrineSpotifyBuild, and the app puts them back
when it starts (RESTORE below), before Spotify or Retrine reads them.

  sidestore-source.py patch  <repo>               adds RESTORE to an upstream checkout, and its runtime checks read Spotify's own values
  sidestore-source.py bump   <ipa> <tag> <run>    raises the declared version and build, prints the new short version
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
    match = re.fullmatch(r"v(\d+)\.(\d+)\.(\d+)(?:-[0-9A-Za-z.]+)?", tag)  # a beta keeps its release's number
    if not match or any(int(part) > 99 for part in match.groups()[1:]):
        raise SystemExit(f"not a release tag: {tag}")
    major, minor, patch = map(int, match.groups())
    return major * 10000 + minor * 100 + patch


# Runs in spotifyglass.dylib's +load, before any of its constructors (Logos %ctor) and so before Retrine reads a version.
RESTORE_PATH = "tweak/Sources/Core/SGSideStoreVersion.m"
RESTORE = r"""#import <Foundation/Foundation.h>

// A build from the fork's SideStore source declares a higher version so SideStore offers it as an update
// (scripts/sidestore-source.py); Spotify, Retrine and Pixie get Spotify's own version and build back here.
@interface SGSideStoreVersion : NSObject
@end

@implementation SGSideStoreVersion
+ (void)load {
    @autoreleasepool {
        NSDictionary *info = NSBundle.mainBundle.infoDictionary;
        NSString *version = info[@"RetrineSpotifyVersion"], *build = info[@"RetrineSpotifyBuild"];
        if (![version isKindOfClass:NSString.class] || ![build isKindOfClass:NSString.class]) return;
        NSString *declared = info[@"CFBundleShortVersionString"];
        @try {
            [(NSMutableDictionary *)info setObject:version forKey:@"CFBundleShortVersionString"];
            [(NSMutableDictionary *)info setObject:build forKey:@"CFBundleVersion"];
            NSLog(@"[spotifyglass] sidestore version: %@ restored to %@ (%@), reads %@",
                  declared, version, build, [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"]);
        } @catch (NSException *exception) {
            NSLog(@"[spotifyglass] sidestore version: could not restore %@: %@", version, exception.reason);
        }
    }
}
@end
"""

# The same change as custom's own (SGWGAdmission.m, TargetAdmission.h), for building upstream's code as it is. Pixie's
# check reads Spotify's own values first too, in case its dylib starts before spotifyglass.dylib.
PATCHES = {
    "tweak/Sources/Shared/WireGuard/SGWGAdmission.m": (
        '    NSString *build = [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleVersion"];\n',
        '    NSString *build = [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleVersion"];\n'
        '    if ([build isKindOfClass:NSString.class]) build = [build componentsSeparatedByString:@"."].firstObject;\n'),
    "NativeDownloads/src/TargetAdmission.h": (
        'if(![info[@"CFBundleShortVersionString"] isEqual:@SAPProfileVersion]||\n'
        '       ![info[@"CFBundleVersion"] isEqual:@SAPProfileBuild])return NO;',
        'if(![(info[@"RetrineSpotifyVersion"]?:info[@"CFBundleShortVersionString"]) isEqual:@SAPProfileVersion]||\n'
        '       ![(info[@"RetrineSpotifyBuild"]?:info[@"CFBundleVersion"]) isEqual:@SAPProfileBuild])return NO;'),
}


def patch(repo):
    with open(os.path.join(repo, RESTORE_PATH), "w", encoding="utf-8") as f:
        f.write(RESTORE)
    print(f"{RESTORE_PATH}: added")
    for path, (old, new) in PATCHES.items():
        full = os.path.join(repo, path)
        with open(full, encoding="utf-8") as f:
            text = f.read()
        if new in text or ("RetrineSpotify" not in new and "componentsSeparatedByString:@\".\"]" in text):
            print(f"{path}: already accepts the suffix")
            continue
        if text.count(old) != 1:
            raise SystemExit(f"{path}: the CFBundleVersion check changed upstream; update PATCHES")
        with open(full, "w", encoding="utf-8") as f:
            f.write(text.replace(old, new))
        print(f"{path}: patched")


def declared_version(version, run):
    parts = version.split(".")
    if len(parts) != 3 or not all(p.isdigit() for p in parts) or not 0 < int(run) < 100000:
        raise SystemExit(f"cannot raise {version} for run {run}")
    major, minor, patch = map(int, parts)
    return f"{major}.{minor}.{patch * 100000 + int(run)}"


def bump(ipa, tag, run):
    with zipfile.ZipFile(ipa) as archive:
        names = archive.namelist()
        main = app_plist(names)
        info = plistlib.loads(archive.read(main))
        base = str(info["CFBundleVersion"])
        if not base.isdigit() or "RetrineSpotifyVersion" in info:
            raise SystemExit(f"CFBundleVersion {base} is not Spotify's plain build number")
        spotify = info["CFBundleShortVersionString"]
        short = declared_version(spotify, run)
        new = f"{base}.{release_number(tag)}.{int(run)}"
        # Extensions must carry their app's build; NO_PLUGINS builds have none.
        plists = [main] + [n for n in names if re.fullmatch(r"Payload/[^/]+\.app/PlugIns/[^/]+\.appex/Info\.plist", n)]
        contents = {n: plistlib.loads(archive.read(n)) for n in plists}
    with tempfile.TemporaryDirectory() as work:
        for name, plist in contents.items():
            if str(plist.get("CFBundleVersion")) == base:
                plist["CFBundleVersion"] = new
            if plist.get("CFBundleShortVersionString") == spotify:
                plist["CFBundleShortVersionString"] = short
        contents[main]["RetrineSpotifyVersion"] = spotify
        contents[main]["RetrineSpotifyBuild"] = base
        for name, plist in contents.items():
            os.makedirs(os.path.join(work, os.path.dirname(name)), exist_ok=True)
            with open(os.path.join(work, name), "wb") as f:
                plistlib.dump(plist, f, fmt=plistlib.FMT_BINARY)
        subprocess.run(["zip", "-q", os.path.abspath(ipa), *plists], cwd=work, check=True)
    print(short)


def news_caption(notes, limit=8):
    """Release Please notes as SideStore shows text: one "• " line per change, links and commit refs taken out."""
    items = []
    for line in notes.splitlines():
        line = line.strip()
        if not line.startswith(("* ", "- ")):
            continue
        line = re.sub(r"\s*\(\[[0-9a-f]{7,40}\]\([^)]*\)\)", "", line[2:])  # ([abc1234](commit url))
        line = re.sub(r"\[([^\]]+)\]\([^)]*\)", r"\1", line).replace("**", "").strip()
        if line:
            items.append(f"• {line}")
    more = len(items) - limit
    return "\n".join(items[:limit] + ([f"• 외 {more}개"] if more > 0 else [])) or notes.strip()[:300]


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
                     "caption": news_caption(notes), "url": f"https://github.com/oneulddu/Retrine/releases/tag/{tag}",
                     "appID": bundle, "notify": True})
    source["news"] = news[-NEWS_KEEP:]
    with open(source_path, "w", encoding="utf-8") as f:
        json.dump(source, f, ensure_ascii=False, indent=2)
        f.write("\n")


if __name__ == "__main__":
    command, *args = sys.argv[1:]
    {"patch": patch, "bump": bump, "record": record}[command](*args)
