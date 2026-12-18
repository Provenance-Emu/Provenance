#!/usr/bin/env python3
"""Distribute an uploaded TestFlight build to external beta groups.

`xcodebuild -exportArchive` with `destination=upload` (and `altool
--upload-app`) only puts a build into App Store Connect. Internal groups with
"automatic distribution" pick it up; external groups -- the public TestFlight
links -- never do. Every nightly therefore reached only the Internal group,
and the public links kept serving whichever build someone last assigned by
hand, until it expired 90 days later (iCube: builds from 2026-06-10 expired
2026-09-08; Provenance's Public group was on an 2026-08-18 build).

This script closes that gap after the upload:

  1. wait for the build (by CFBundleVersion + platform) to finish processing;
  2. mark it exempt from export-compliance if the binary did not declare it
     (`ITSAppUsesNonExemptEncryption` missing leaves the build stuck on
     "Missing Compliance", which blocks external distribution);
  3. set the "What to Test" text;
  4. add it to the requested external beta groups (default: every external
     group with a public link enabled);
  5. submit it for Beta App Review unless a submission already exists;
  6. for an IOS build, make sure the Internal group(s) and the target groups
     have "Test iPhone and iPad apps on Apple silicon Macs" turned on. The Mac
     app IS the iOS binary running as "Designed for iPad" (Catalyst was
     dropped in #3660), and TestFlight only offers it on a Mac to groups with
     that per-group setting on, so without it no Mac tester sees any build.

Environment:
  ASC_API_KEY_ID, ASC_API_ISSUER_ID, ASC_API_KEY_CONTENT (raw .p8 or base64)
  BUNDLE_ID          e.g. com.joemattiello.iCube
  BUILD_NUMBER       the CFBundleVersion the archive was uploaded with
  PLATFORM           IOS | TV_OS | MAC_OS | VISION_OS   (default IOS)
  GROUPS             comma-separated beta group names; empty = all external
                     groups that have a public link enabled
  WHATS_NEW          optional "What to Test" text
  TIMEOUT_MINUTES    how long to wait for processing (default 60)
  REVIEW_WAIT_MINUTES  how long to keep retrying the review submission while
                     another build of the same version is in review (default 20)
  SUBMIT_FOR_REVIEW  true|false (default true)
  MAC_TESTING        true|false (default true) -- IOS builds only: turn on
                     iosBuildsAvailableForAppleSiliconMac for the groups above
  DRY_RUN            true|false (default false) -- read-only, prints the plan

Exit status is non-zero when the build never appears, fails processing, or a
requested group does not exist. Adding a build that is already in a group is
treated as success, so re-running is safe.
"""

from __future__ import annotations

import base64
import json
import os
import socket
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

API = "https://api.appstoreconnect.apple.com"


def env(name: str, default: str | None = None) -> str:
    value = os.environ.get(name, "")
    if value == "" and default is None:
        sys.exit(f"::error::{name} is not set")
    return value if value != "" else default  # type: ignore[return-value]


def truthy(value: str) -> bool:
    return value.strip().lower() in {"1", "true", "yes", "on"}


def key_pem() -> str:
    content = env("ASC_API_KEY_CONTENT")
    if "BEGIN PRIVATE KEY" in content:
        return content
    try:
        decoded = base64.b64decode(content).decode()
    except Exception as exc:  # noqa: BLE001
        sys.exit(f"::error::ASC_API_KEY_CONTENT is neither a .p8 nor base64: {exc}")
    if "BEGIN PRIVATE KEY" not in decoded:
        sys.exit("::error::decoded ASC_API_KEY_CONTENT is not a PEM private key")
    return decoded


def make_token() -> str:
    import jwt  # PyJWT + cryptography, installed by action.yml

    now = int(time.time())
    return jwt.encode(
        {"iss": env("ASC_API_ISSUER_ID"), "iat": now, "exp": now + 19 * 60,
         "aud": "appstoreconnect-v1"},
        key_pem(), algorithm="ES256",
        headers={"kid": env("ASC_API_KEY_ID"), "typ": "JWT"},
    )


# BetaGroup attribute behind "Test iPhone and iPad apps on Apple silicon Macs".
MAC_ATTR = "iosBuildsAvailableForAppleSiliconMac"

NETWORK_ATTEMPTS = 6  # ~5 minutes of backoff before a network error ends the run


class Client:
    def __init__(self) -> None:
        self._token = make_token()
        self._minted = time.time()

    def _headers(self) -> dict[str, str]:
        if time.time() - self._minted > 15 * 60:
            self._token = make_token()
            self._minted = time.time()
        return {"Authorization": f"Bearer {self._token}",
                "Content-Type": "application/json"}

    def call(self, method: str, path: str, body: dict | None = None,
             **query: str) -> dict:
        url = API + path + (("?" + urllib.parse.urlencode(query)) if query else "")
        data = json.dumps(body).encode() if body is not None else None
        # A DNS blip or a 5xx used to end a release that had waited an hour for
        # processing. GETs retry on any network error, 429 or 5xx; writes retry
        # only when the request never reached Apple (DNS / refused connection),
        # so a group assignment or review submission is never sent twice.
        for attempt in range(1, NETWORK_ATTEMPTS + 1):
            req = urllib.request.Request(url, data=data, method=method,
                                         headers=self._headers())
            try:
                with urllib.request.urlopen(req, timeout=60) as resp:
                    raw = resp.read()
                    return json.loads(raw) if raw else {}
            except urllib.error.HTTPError as exc:
                detail = exc.read().decode(errors="replace")
                retryable = method == "GET" and (exc.code == 429 or exc.code >= 500)
                if not retryable or attempt == NETWORK_ATTEMPTS:
                    raise ApiError(exc.code, detail) from None
                reason = f"HTTP {exc.code}"
            except (urllib.error.URLError, TimeoutError, ConnectionError) as exc:
                cause = getattr(exc, "reason", exc)
                never_sent = isinstance(cause, (socket.gaierror, ConnectionRefusedError))
                if (method != "GET" and not never_sent) or attempt == NETWORK_ATTEMPTS:
                    raise
                reason = str(cause)
            delay = min(10 * 2 ** (attempt - 1), 120)
            print(f"{method} {path}: {reason}; retry {attempt}/{NETWORK_ATTEMPTS - 1} in {delay}s",
                  flush=True)
            time.sleep(delay)
        raise AssertionError("unreachable")

    def get(self, path: str, **query: str) -> dict:
        return self.call("GET", path, **query)


class ApiError(Exception):
    def __init__(self, status: int, detail: str) -> None:
        super().__init__(f"HTTP {status}: {detail[:600]}")
        self.status = status
        self.detail = detail


def find_app(client: Client, bundle_id: str) -> str:
    apps = client.get("/v1/apps", **{"filter[bundleId]": bundle_id,
                                     "fields[apps]": "bundleId"})["data"]
    if not apps:
        sys.exit(f"::error::no app with bundle id {bundle_id} visible to this key")
    return apps[0]["id"]


def find_build(client: Client, app_id: str, build_number: str,
               platform: str) -> dict | None:
    result = client.get(
        "/v1/builds",
        **{"filter[app]": app_id, "filter[version]": build_number,
           "filter[preReleaseVersion.platform]": platform,
           "fields[builds]": "version,processingState,usesNonExemptEncryption,"
                             "expired,betaGroups,betaAppReviewSubmission",
           "include": "betaGroups,betaAppReviewSubmission",
           "fields[betaGroups]": "name",
           "fields[betaAppReviewSubmissions]": "betaReviewState",
           "limit": "5"})
    if not result["data"]:
        return None
    build = result["data"][0]
    included = {(i["type"], i["id"]): i for i in result.get("included", [])}
    build["_groups"] = {included[("betaGroups", g["id"])]["attributes"]["name"]
                        for g in build["relationships"]["betaGroups"]["data"]
                        if ("betaGroups", g["id"]) in included}
    submission = build["relationships"].get("betaAppReviewSubmission", {}).get("data")
    build["_review"] = (included[("betaAppReviewSubmissions", submission["id"])]
                        ["attributes"]["betaReviewState"] if submission else None)
    return build


def wait_for_build(client: Client, app_id: str, build_number: str,
                   platform: str, timeout_minutes: int) -> dict:
    deadline = time.time() + timeout_minutes * 60
    delay = 30
    while True:
        build = find_build(client, app_id, build_number, platform)
        state = build["attributes"]["processingState"] if build else "NOT_YET_VISIBLE"
        if state == "VALID":
            return build
        if state in {"FAILED", "INVALID"}:
            sys.exit(f"::error::build {build_number} ({platform}) finished processing as {state}")
        if time.time() > deadline:
            sys.exit(f"::error::build {build_number} ({platform}) still {state} after "
                     f"{timeout_minutes} min -- giving up (it will stay Internal-only)")
        print(f"build {build_number} ({platform}): {state}; retrying in {delay}s", flush=True)
        time.sleep(delay)
        delay = min(delay + 15, 120)


def list_groups(client: Client, app_id: str) -> list[dict]:
    """Every beta group of the app, following links.next past the first 200."""
    page = client.get(f"/v1/apps/{app_id}/betaGroups",
                      **{"fields[betaGroups]": "name,isInternalGroup,publicLinkEnabled,"
                                               + MAC_ATTR,
                         "limit": "200"})
    groups = list(page["data"])
    while (nxt := (page.get("links") or {}).get("next")):
        if not nxt.startswith(API):
            sys.exit(f"::error::unexpected beta group page link: {nxt}")
        page = client.get(nxt[len(API):])
        groups.extend(page["data"])
    return groups


def choose_groups(groups: list[dict], wanted: str, internal_only: bool = False) -> list[dict]:
    if internal_only:
        groups = [g for g in groups if g["attributes"]["isInternalGroup"]]
    if wanted.strip():
        names = [n.strip() for n in wanted.split(",") if n.strip()]
        by_name = {g["attributes"]["name"]: g for g in groups}
        missing = [n for n in names if n not in by_name]
        if missing:
            sys.exit(f"::error::beta group(s) not found: {missing}; "
                     f"available: {sorted(by_name)}")
        return [by_name[n] for n in names]
    if internal_only:
        return groups
    return [g for g in groups
            if not g["attributes"]["isInternalGroup"]
            and g["attributes"]["publicLinkEnabled"]]


def groups_missing_mac(groups: list[dict], targets: list[dict]) -> list[dict]:
    """Internal groups plus the target groups whose iOS builds are hidden from
    Apple silicon Macs. Each group appears once."""
    seen: set[str] = set()
    out = []
    for g in [*(g for g in groups if g["attributes"]["isInternalGroup"]), *targets]:
        if g["id"] in seen:
            continue
        seen.add(g["id"])
        if not g["attributes"].get(MAC_ATTR):
            out.append(g)
    return out


def enable_mac_testing(client: Client, groups: list[dict]) -> None:
    """Turns on "Test iPhone and iPad apps on Apple silicon Macs" per group.
    A refusal or a network error is a warning, not a failure: the upload and group assignment
    already succeeded, and the setting can be turned on by hand."""
    for group in groups:
        name = group["attributes"]["name"]
        try:
            client.call("PATCH", f"/v1/betaGroups/{group['id']}",
                        {"data": {"type": "betaGroups", "id": group["id"],
                                  "attributes": {MAC_ATTR: True}}})
            print(f"enabled Apple silicon Mac testing for {name!r}")
        except (ApiError, urllib.error.URLError, TimeoutError, ConnectionError) as exc:
            reason = (f"HTTP {exc.status}): {exc.detail[:300]}" if isinstance(exc, ApiError)
                      else f"{type(exc).__name__}): {exc}")
            print(f"::warning::could not enable Apple silicon Mac testing for {name!r} "
                  f"({reason}. Turn it on in App Store Connect: "
                  f"TestFlight > {name} > Settings > Test iPhone and iPad apps on Apple silicon Macs.")


REVIEW_BUSY_CODE = "ANOTHER_BUILD_IN_REVIEW"
REVIEW_RETRY_SECONDS = 120


def submit_for_review(client: Client, build_id: str, wait_minutes: int) -> bool:
    """Submits the build for Beta App Review. False when Apple still refuses it
    because another build of the same version is in review after `wait_minutes`.

    Only one build per version may be in beta review at a time, so the second
    platform of one release (or a release cut soon after another) is refused
    with a 422 until the first review ends. That is a wait, not a failure: the
    build is uploaded and in its groups, and can be submitted later.
    """
    deadline = time.time() + wait_minutes * 60
    while True:
        try:
            client.call("POST", "/v1/betaAppReviewSubmissions",
                        {"data": {"type": "betaAppReviewSubmissions",
                                  "relationships": {"build": {"data": {"type": "builds", "id": build_id}}}}})
            return True
        except ApiError as exc:
            if REVIEW_BUSY_CODE not in exc.detail:
                raise
        if time.time() + REVIEW_RETRY_SECONDS > deadline:
            return False
        print(f"another build of this version is in Beta App Review; "
              f"retrying in {REVIEW_RETRY_SECONDS}s", flush=True)
        time.sleep(REVIEW_RETRY_SECONDS)


def main() -> None:
    bundle_id = env("BUNDLE_ID")
    build_number = env("BUILD_NUMBER")
    platform = env("PLATFORM", "IOS").upper()
    wanted = env("GROUPS", "")
    whats_new = env("WHATS_NEW", "")
    timeout_minutes = int(env("TIMEOUT_MINUTES", "60"))
    review_wait_minutes = int(env("REVIEW_WAIT_MINUTES", "20"))
    internal_only = truthy(env("INTERNAL_ONLY", "false"))
    submit = not internal_only and truthy(env("SUBMIT_FOR_REVIEW", "true"))
    dry_run = truthy(env("DRY_RUN", "false"))
    mac_testing = truthy(env("MAC_TESTING", "true"))

    client = Client()
    app_id = find_app(client, bundle_id)
    build = wait_for_build(client, app_id, build_number, platform, timeout_minutes)
    build_id = build["id"]
    attrs = build["attributes"]
    print(f"build {build_number} ({platform}) is {attrs['processingState']}: id={build_id} "
          f"groups={sorted(build['_groups'])} review={build['_review']} "
          f"nonExemptEncryption={attrs.get('usesNonExemptEncryption')}")

    groups = list_groups(client, app_id)
    targets = choose_groups(groups, wanted, internal_only)
    if (internal_only or platform == "MAC_OS") and not targets:
        audience = "internal" if internal_only else "public"
        sys.exit(f"::error::No {audience} TestFlight groups are configured for this app")
    plan = [g for g in targets if g["attributes"]["name"] not in build["_groups"]]
    mac_off = groups_missing_mac(groups, targets) if mac_testing and platform == "IOS" else []
    print("target groups:", [g["attributes"]["name"] for g in targets])
    print("to add:", [g["attributes"]["name"] for g in plan] or "nothing (already assigned)")
    if platform == "IOS":
        print("Apple silicon Mac testing off for:",
              [g["attributes"]["name"] for g in mac_off] or "none")
    if dry_run:
        print("DRY_RUN=true -- no changes made")
        return

    if attrs.get("usesNonExemptEncryption") is None:
        client.call("PATCH", f"/v1/builds/{build_id}",
                    {"data": {"type": "builds", "id": build_id,
                              "attributes": {"usesNonExemptEncryption": False}}})
        print("set usesNonExemptEncryption=false (binary did not declare it)")

    if whats_new:
        locs = client.get(f"/v1/builds/{build_id}/betaBuildLocalizations",
                          **{"fields[betaBuildLocalizations]": "locale,whatsNew"})["data"]
        if locs:
            client.call("PATCH", f"/v1/betaBuildLocalizations/{locs[0]['id']}",
                        {"data": {"type": "betaBuildLocalizations", "id": locs[0]["id"],
                                  "attributes": {"whatsNew": whats_new[:4000]}}})
        else:
            client.call("POST", "/v1/betaBuildLocalizations",
                        {"data": {"type": "betaBuildLocalizations",
                                  "attributes": {"locale": "en-US", "whatsNew": whats_new[:4000]},
                                  "relationships": {"build": {"data": {"type": "builds", "id": build_id}}}}})
        print("set What to Test")

    for group in plan:
        name = group["attributes"]["name"]
        try:
            client.call("POST", f"/v1/betaGroups/{group['id']}/relationships/builds",
                        {"data": [{"type": "builds", "id": build_id}]})
            print(f"added to {name!r}")
        except ApiError as exc:
            if exc.status == 409 or "already" in exc.detail.lower():
                print(f"already in {name!r}")
            else:
                raise

    if mac_off:
        enable_mac_testing(client, mac_off)

    review_pending = False
    if submit and build["_review"] is None:
        try:
            if submit_for_review(client, build_id, review_wait_minutes):
                print("submitted for Beta App Review")
            else:
                review_pending = True
                print(f"::warning::build {build_number} ({platform}) is in its groups but was not "
                      f"submitted for Beta App Review: another build of this version was still in "
                      f"review after {review_wait_minutes} min. Submit it in App Store Connect, or "
                      f"re-run this step, once that review ends.")
        except ApiError as exc:
            # ASC may have auto-submitted when the first external group was
            # attached; a duplicate submission is a 409, not a failure.
            if exc.status == 409 or "already" in exc.detail.lower():
                print("Beta App Review submission already exists")
            else:
                raise
    elif submit:
        print(f"Beta App Review state already {build['_review']}")

    summary = os.environ.get("GITHUB_STEP_SUMMARY")
    if summary:
        with open(summary, "a", encoding="utf-8") as fh:
            fh.write(f"### TestFlight distribution\n\n`{bundle_id}` build `{build_number}` "
                     f"({platform}) → {', '.join(g['attributes']['name'] for g in targets) or 'no groups'}\n")


if __name__ == "__main__":
    main()
