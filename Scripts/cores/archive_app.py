"""Locate the application in a signed or unsigned Xcode archive."""
from pathlib import Path
import plistlib


def archived_application(archive: Path) -> Path:
    products = archive / "Products"
    with (archive / "Info.plist").open("rb") as info:
        metadata = plistlib.load(info)
    apps = sorted(path for path in (products / "Applications").glob("*.app") if path.is_dir())
    if len(apps) != 1:
        raise SystemExit(f"Expected exactly one archived app in {products}/Applications, found {len(apps)}")
    properties = metadata.get("ApplicationProperties", {})
    if "ApplicationPath" in properties:
        declared = properties["ApplicationPath"]
        if declared != apps[0].relative_to(products).as_posix():
            raise SystemExit(f"Archive ApplicationPath {declared!r} differs from {apps[0]}")
    return apps[0]
