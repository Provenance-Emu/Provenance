import hashlib
import sys
import unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "generators"))
import scrape_skin_catalog as catalog


class BackfillTests(unittest.TestCase):
    def test_only_eligible_legacy_downloads_are_added(self):
        visible = {"id": "canonical", "downloadURL": "https://example.org/visible"}
        held = {"id": "legacy-id", "downloadURL": "https://example.org/held"}
        extra = {"id": "legacy-extra", "downloadURL": "https://example.org/extra"}
        snapshot = {"skins": [visible], "heldDownloadURLHashes": [
            hashlib.sha256(held["downloadURL"].encode()).hexdigest()
        ]}

        def scrape(dry_run):
            return [held, extra, dict(visible, id="duplicate")]

        with patch.object(catalog, "_get_json", return_value=snapshot), patch.dict(
            catalog.LEGACY_SCRAPERS, {"fixture": scrape}, clear=True
        ):
            rows = catalog.run_scrapers("all", skip_validation=True)["skins"]
        self.assertEqual([row["id"] for row in rows], ["canonical", "legacy-extra"])

    def test_missing_hold_data_cannot_replace_seed(self):
        with patch.object(catalog, "_get_json", return_value={"skins": [{"downloadURL": "x"}]}):
            with self.assertRaisesRegex(SystemExit, "canonical download holds"):
                catalog.run_scrapers("all", skip_validation=True)


if __name__ == "__main__":
    unittest.main()
