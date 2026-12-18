"""Check the version fields Apple requires in frameworks embedded in a device archive."""
import argparse
import plistlib
from pathlib import Path

from archive_app import archived_application


def check_versions(app: Path) -> None:
    errors = []
    for framework in sorted(app.rglob("Frameworks/*.framework")):
        info_path = framework / "Info.plist"
        if not info_path.is_file():
            info_path = framework / "Resources/Info.plist"
        try:
            with info_path.open("rb") as handle:
                info = plistlib.load(handle)
        except (OSError, plistlib.InvalidFileException) as error:
            errors.append(f"{framework.relative_to(app)}: {error}")
            continue
        for key in ("CFBundleShortVersionString", "CFBundleVersion"):
            value = info.get(key)
            if not isinstance(value, str) or not value.strip():
                errors.append(f"{framework.relative_to(app)}: missing or empty {key}")
    if errors:
        raise SystemExit("\n".join(errors))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("archive", type=Path)
    check_versions(archived_application(parser.parse_args().archive))
