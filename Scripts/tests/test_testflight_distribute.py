"""TestFlight distribution must keep iOS builds testable on Apple silicon Macs."""

import importlib.util
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[2] / ".github" / "actions" / "testflight-distribute" / "distribute.py"
SPEC = importlib.util.spec_from_file_location("distribute", SCRIPT)
distribute = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(distribute)


def group(group_id, name, internal=False, public=False, mac=False):
    return {"id": group_id, "attributes": {"name": name, "isInternalGroup": internal,
                                           "publicLinkEnabled": public,
                                           "iosBuildsAvailableForAppleSiliconMac": mac}}


class FakeClient:
    def __init__(self, refuse=(), fail=None):
        self.calls = []
        self.refuse = set(refuse)
        self.fail = fail or {}

    def call(self, method, path, body=None, **query):
        self.calls.append((method, path, body))
        if path in self.refuse:
            raise distribute.ApiError(403, "forbidden")
        if path in self.fail:
            raise self.fail[path]
        return {}


class AppleSiliconMacTests(unittest.TestCase):
    def setUp(self):
        self.groups = [group("1", "Internal", internal=True),
                       group("2", "Public", public=True),
                       group("3", "Private external"),
                       group("4", "Already on", public=True, mac=True)]
        self.targets = distribute.choose_groups(self.groups, "")

    def names(self, groups):
        return [g["attributes"]["name"] for g in groups]

    def test_covers_internal_and_target_groups_that_are_off(self):
        missing = distribute.groups_missing_mac(self.groups, self.targets)
        self.assertEqual(self.names(missing), ["Internal", "Public"])

    def test_catalyst_group_stages(self):
        internal = distribute.choose_groups(self.groups, "", internal_only=True)
        self.assertEqual(self.names(internal), ["Internal"])
        self.assertEqual(self.names(self.targets), ["Public", "Already on"])

    def test_internal_mode_rejects_an_external_group_name(self):
        with self.assertRaises(SystemExit):
            distribute.choose_groups(self.groups, "Public", internal_only=True)

    def test_lists_a_group_once_when_it_is_also_a_target(self):
        targets = distribute.choose_groups(self.groups, "Internal,Public")
        missing = distribute.groups_missing_mac(self.groups, targets)
        self.assertEqual(self.names(missing), ["Internal", "Public"])

    def test_patches_each_group_and_warns_instead_of_failing(self):
        client = FakeClient(refuse={"/v1/betaGroups/2"})
        distribute.enable_mac_testing(client, distribute.groups_missing_mac(self.groups, self.targets))
        self.assertEqual([c[1] for c in client.calls], ["/v1/betaGroups/1", "/v1/betaGroups/2"])
        body = client.calls[0][2]["data"]
        self.assertEqual(body["type"], "betaGroups")
        self.assertEqual(body["attributes"], {"iosBuildsAvailableForAppleSiliconMac": True})

    def test_network_errors_warn_instead_of_failing(self):
        import urllib.error
        client = FakeClient(fail={"/v1/betaGroups/1": TimeoutError("timed out"),
                                  "/v1/betaGroups/2": urllib.error.URLError("dns")})
        distribute.enable_mac_testing(client, distribute.groups_missing_mac(self.groups, self.targets))
        self.assertEqual([c[1] for c in client.calls], ["/v1/betaGroups/1", "/v1/betaGroups/2"])

    def test_list_groups_follows_pages(self):
        page2 = distribute.API + "/v1/apps/9/betaGroups?cursor=abc&limit=200"

        class PagedClient:
            def __init__(self):
                self.paths = []

            def get(self, path, **query):
                self.paths.append(path)
                if path == "/v1/apps/9/betaGroups":
                    return {"data": [group("1", "Public", public=True)],
                            "links": {"next": page2}}
                return {"data": [group("2", "Late internal", internal=True)], "links": {}}

        client = PagedClient()
        groups = distribute.list_groups(client, "9")
        self.assertEqual(self.names(groups), ["Public", "Late internal"])
        self.assertEqual(client.paths[1], "/v1/apps/9/betaGroups?cursor=abc&limit=200")
        missing = distribute.groups_missing_mac(groups, distribute.choose_groups(groups, ""))
        self.assertEqual(self.names(missing), ["Late internal", "Public"])


if __name__ == "__main__":
    unittest.main()
