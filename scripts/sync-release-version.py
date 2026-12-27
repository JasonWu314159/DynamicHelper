#!/usr/bin/env python3
"""Validate and sync only the DynamicHelper target's Xcode version settings."""
import argparse
import json
import os
from pathlib import Path
import re
import stat
import subprocess
import tempfile


VERSION_RE = r"(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)"
BUILD_RE = r"[1-9][0-9]*"


def version_key(value):
    if not re.fullmatch(VERSION_RE, value):
        raise ValueError(f"Expected a three-part version, got {value!r}")
    return tuple(map(int, value.split(".")))


def build_key(value):
    if not re.fullmatch(BUILD_RE, value):
        raise ValueError(f"Expected a positive integer build, got {value!r}")
    return int(value)


def configurations(project):
    data = json.loads(subprocess.check_output(
        ["/usr/bin/plutil", "-convert", "json", "-o", "-", "-"], input=project
    ))
    objects = data["objects"]
    targets = [obj for obj in objects.values() if obj.get("isa") == "PBXNativeTarget"
               and obj.get("name") == "DynamicHelper"
               and obj.get("productType") == "com.apple.product-type.application"]
    if len(targets) != 1:
        raise ValueError("Expected exactly one DynamicHelper app target")
    ids = objects[targets[0]["buildConfigurationList"]]["buildConfigurations"]
    configs = {objects[i]["name"]: (i, objects[i]["buildSettings"]) for i in ids}
    if set(configs) != {"Debug", "Release"} or len(ids) != 2:
        raise ValueError("Expected Debug and Release app configurations")
    return configs


def updated_project(original, version, build):
    new_version, new_build = version_key(version), build_key(build)
    configs = configurations(original)
    for name, (_, settings) in configs.items():
        old_version = str(settings["MARKETING_VERSION"])
        old_build = str(settings["CURRENT_PROJECT_VERSION"])
        if new_version <= version_key(old_version) or new_build <= build_key(old_build):
            raise ValueError(
                f"{name} is already {old_version} (build {old_build}); "
                "both release version and build must increase."
            )

    text = original.decode("utf-8")
    # Retain Xcode's comments and formatting; modify only the two identified
    # application build configurations, never project-wide or other targets.
    for name, (config_id, _) in configs.items():
        pattern = rf"(?ms)^([\t ]*){re.escape(config_id)}[^\n]* = \{{\n.*?^\1\}};"
        matches = list(re.finditer(pattern, text))
        if len(matches) != 1:
            raise ValueError(f"Could not locate unique {name} configuration in project text")
        match = matches[0]
        block = match.group()
        for key, value in (("MARKETING_VERSION", version), ("CURRENT_PROJECT_VERSION", build)):
            block, count = re.subn(rf"(?m)^([\t ]*{key}[\t ]*=[\t ]*)[^;\n]+;",
                                   lambda m: m.group(1) + value + ";", block)
            if count != 1:
                raise ValueError(f"Could not locate unique {key} in {name}")
        text = text[:match.start()] + block + text[match.end():]
    result = text.encode("utf-8")
    actual = configurations(result)
    for name, (_, settings) in actual.items():
        if (str(settings["MARKETING_VERSION"]), str(settings["CURRENT_PROJECT_VERSION"])) != (version, build):
            raise ValueError(f"Verification failed for {name}")
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("mode", choices=["check", "next", "write"])
    parser.add_argument("project", type=Path)
    parser.add_argument("version")
    parser.add_argument("build", nargs="?")
    args = parser.parse_args()
    try:
        original = args.project.read_bytes()
        if args.mode == "next":
            if args.build is not None:
                raise ValueError("Next build is calculated automatically; do not supply a build")
            builds = [build_key(str(settings["CURRENT_PROJECT_VERSION"]))
                      for _, settings in configurations(original).values()]
            build = str(max(builds) + 1)
            updated_project(original, args.version, build)
            print(build)
            return
        if args.build is None:
            raise ValueError("Check and write require an explicit build")
        updated = updated_project(original, args.version, args.build)
        if args.mode == "write":
            fd, temporary = tempfile.mkstemp(prefix=".release-version-", dir=args.project.parent)
            try:
                with os.fdopen(fd, "wb") as file:
                    file.write(updated)
                os.chmod(temporary, stat.S_IMODE(args.project.stat().st_mode))
                if args.project.read_bytes() != original:
                    raise ValueError("Project changed during version sync; refusing to overwrite edits")
                os.replace(temporary, args.project)
            finally:
                if os.path.exists(temporary):
                    os.unlink(temporary)
            print(f"Xcode Debug and Release versions updated to {args.version} (build {args.build}).")
    except (ValueError, KeyError, OSError, subprocess.CalledProcessError) as error:
        parser.exit(1, f"Version sync failed: {error}\n")


if __name__ == "__main__":
    main()
