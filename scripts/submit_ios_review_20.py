import hashlib
import json
import subprocess

APP_ID = "6814134567"
BUILD_NUMBER = "20"
VERSION = ("1.0", "1.0.0")

def command(*args):
    return json.loads(subprocess.check_output(
        ["app-store-connect", *args, "--json", "--log-stream", "stderr"], text=True
    ))

def resources(result):
    if isinstance(result, list):
        return result
    return result["data"]

def only(rows, label):
    if len(rows) != 1:
        raise SystemExit(f"Expected one {label}; found {len(rows)}. No further changes made.")
    return rows[0]

def related(resource, key):
    return ((resource.get("relationships") or {}).get(key) or {}).get("data") or {}

def version_state(r):
    a = r["attributes"]
    return a.get("appStoreState") or a.get("appVersionState")

build = only(resources(command("builds", "list", "--app-id", APP_ID,
    "--platform", "IOS", "--build-version-number", BUILD_NUMBER,
    "--processing-state", "VALID", "--not-expired")), "processed iOS Build 20")
versions = resources(command("apps", "app-store-versions", APP_ID, "--platform", "IOS"))
version = only([r for r in versions if r["attributes"]["versionString"] in VERSION], "iOS version 1.0")
reviews = [r for r in resources(command("apps", "list-review-submissions", APP_ID, "--platform", "IOS"))
    if r["attributes"]["state"] in ("UNRESOLVED_ISSUES", "READY_FOR_REVIEW", "WAITING_FOR_REVIEW", "IN_REVIEW")]
review = only([r for r in reviews if hashlib.sha256(r["id"].encode()).hexdigest() == "6def587d4b7bd18a982f889a8162ca763bf0367e522d8dc45f6f7bc259121366"], "approved existing iOS review submission")
review_state = review["attributes"]["state"]
linked_version = related(review, "appStoreVersionForReview").get("id")
if not linked_version:
    items = resources(command("review-submissions", "items", review["id"]))
    only(items, "item on the approved iOS review")
    ids = {related(i, "appStoreVersion").get("id") for i in items} - {None}
    if len(ids) == 1:
        linked_version = ids.pop()
if linked_version is not None and linked_version != version["id"]:
    raise SystemExit("The existing review could not be matched to the exact iOS version. No changes made.")

if review_state in ("WAITING_FOR_REVIEW", "IN_REVIEW"):
    if related(version, "build").get("id") != build["id"]:
        raise SystemExit("A review is already active; Build 20 could not be verified as its build. No changes made.")
    print(f"Build {BUILD_NUMBER} already submitted: {review_state}")
    raise SystemExit(0)

if version_state(version) not in ("REJECTED", "METADATA_REJECTED", "DEVELOPER_REJECTED",
        "PREPARE_FOR_SUBMISSION", "READY_FOR_REVIEW"):
    raise SystemExit(f"Unexpected version state {version_state(version)}. No changes made.")
if related(version, "build").get("id") != build["id"]:
    command("app-store-versions", "modify", version["id"], "--build-id", build["id"])
print(f"Selected processed Build {BUILD_NUMBER} for the existing iOS version.", flush=True)
command("review-submissions", "confirm", review["id"])
confirmed = command("review-submissions", "get", review["id"])
if isinstance(confirmed.get("data"), dict):
    confirmed = confirmed["data"]
state = confirmed["attributes"]["state"]
if state not in ("WAITING_FOR_REVIEW", "IN_REVIEW", "COMPLETING"):
    raise SystemExit(f"Submission was not verified: {state}")
print(f"Build {BUILD_NUMBER} App Review state: {state}")
