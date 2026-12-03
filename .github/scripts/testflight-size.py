"""Record logical file bytes from an existing Release archive and export."""

import argparse
import collections
import json
import pathlib
import plistlib
import subprocess

GROUPS = (
    "Main executable", "Assets.car", "Widget extension", "Share extension",
    "Model catalog", "SwiftMath resources", "Third-party notices", "Other files",
)


def group(relative, executable):
    root = relative.parts[0]
    if root == "PlugIns" and len(relative.parts) > 2:
        return {
            "MoonreadWidgets.appex": "Widget extension",
            "MoonreadShare.appex": "Share extension",
        }.get(relative.parts[1], "Other files")
    if len(relative.parts) == 1 and root == executable:
        return "Main executable"
    if root.startswith("SwiftMath_") and root.endswith(".bundle"):
        return "SwiftMath resources"
    if relative.name == "AIModelCatalog.json":
        return "Model catalog"
    return {
        "Assets.car": "Assets.car",
        "ThirdPartyNotices.txt": "Third-party notices",
    }.get(root, "Other files")


def measure(app, export, sha):
    info = plistlib.loads((app / "Info.plist").read_bytes())
    groups = collections.Counter(dict.fromkeys(GROUPS, 0))
    for path in app.rglob("*"):
        if not path.is_symlink() and path.is_file():
            groups[group(path.relative_to(app), info["CFBundleExecutable"])] += path.stat().st_size
    ipas = list(export.glob("*.ipa"))
    return {
        "sourceSHA": sha,
        "version": info["CFBundleShortVersionString"],
        "build": info["CFBundleVersion"],
        "xcode": subprocess.check_output(["xcodebuild", "-version"], text=True).strip().replace("\n", " / "),
        "appBytes": sum(groups.values()),
        "ipaBytes": ipas[0].stat().st_size if len(ipas) == 1 else None,
        "groups": dict(groups),
    }


def summary(current, previous):
    def size(value):
        return " unavailable" if value is None else f" {value:,} bytes"

    yield "\n### Release package size\n"
    yield f'`{current["sourceSHA"]}` · {current["version"]} ({current["build"]}) · {current["xcode"]}\n'
    yield f'Archive app:{size(current["appBytes"])}. Exported IPA:{size(current["ipaBytes"])}.\n'
    yield "Local package bytes. App Store device-specific download and installation estimates are reported separately.\n"
    if previous is None:
        yield "No earlier size record for a different commit. This run establishes the baseline.\n"
    else:
        yield f'Total app change from prior successful TestFlight run: {current["appBytes"] - previous["appBytes"]:+,} bytes.\n'
    yield "| Part | Archive bytes | Change |\n| --- | ---: | ---: |"
    deltas = {part: current["groups"][part] - previous["groups"][part] for part in GROUPS} if previous else {}
    for part in sorted(GROUPS, key=lambda part: (-deltas.get(part, current["groups"][part]), part)):
        delta = f"{deltas[part]:+,}" if previous else "—"
        yield f'| {part} | {current["groups"][part]:,} | {delta} |'


def main():
    parser = argparse.ArgumentParser()
    for name in ("app", "export", "out", "summary", "baseline"):
        parser.add_argument(f"--{name}", type=pathlib.Path, required=True)
    parser.add_argument("--sha", required=True)
    args = parser.parse_args()
    current = measure(args.app, args.export, args.sha)
    previous = None
    if args.baseline.is_file():
        try:
            candidate = json.loads(args.baseline.read_text())
            if type(candidate["appBytes"]) is int and all(type(candidate["groups"][key]) is int for key in GROUPS):
                previous = candidate
        except (ValueError, TypeError, KeyError):
            pass
    args.out.write_text(json.dumps(current, indent=2) + "\n")
    with args.summary.open("a") as output:
        output.write("\n".join(summary(current, previous)) + "\n")


if __name__ == "__main__":
    main()
