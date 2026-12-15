import hashlib
import json
import re
from urllib.error import HTTPError, URLError
from urllib.parse import quote, urlencode
from urllib.request import Request, urlopen

from codemagic.tools.app_store_connect.app_store_connect import AppStoreConnect

APP = "6814134567"
REVIEW_HASH = "6def587d4b7bd18a982f889a8162ca763bf0367e522d8dc45f6f7bc259121366"
BUILD = "21"
VERSIONS = {"1.0", "1.0.0"}
original_from_args = AppStoreConnect.from_cli_args

def one(resources, label):
    if len(resources) != 1:
        raise SystemExit(f"Could not uniquely match {label}; stopped.")
    return resources[0]

def link(obj, name):
    return ((obj.get("relationships") or {}).get(name) or {}).get("data") or {}

def safe_id(obj):
    return quote(obj["id"], safe="")

def handle(cls, args):
    cli = original_from_args(args)
    headers = {**cli.api_client.generate_auth_headers(), "Content-Type": "application/json"}

    def call(label, path, params=None, body=None):
        url = "https://api.appstoreconnect.apple.com/v1/" + path
        if params:
            url += "?" + urlencode(params)
        req = Request(url, headers=headers, method="PATCH" if body is not None else "GET",
                      data=json.dumps(body).encode() if body is not None else None)
        try:
            with urlopen(req, timeout=25) as response:
                raw = response.read()
                return json.loads(raw) if raw else {}
        except HTTPError as err:
            try:
                codes = [e.get("code", "") for e in json.load(err).get("errors", [])]
                codes = [c for c in codes if re.fullmatch(r"[A-Z0-9_.]{1,80}", c)]
            except Exception:
                codes = []
            raise SystemExit(f"{label}: Apple HTTP {err.code} {' '.join(codes)}") from None
        except URLError:
            raise SystemExit(f"{label}: could not verify the response; check App Store Connect.") from None

    def rows(doc):
        if (doc.get("links") or {}).get("next"):
            raise SystemExit("Unexpected pagination; stopped to avoid guessing.")
        return doc["data"]

    app = call("App identity", "apps/" + APP, {"fields[apps]": "bundleId"})["data"]
    if app["attributes"]["bundleId"] != "com.mikron30.matzav":
        raise SystemExit("App does not match.")
    builds = call("Build lookup", "builds", {
        "filter[app]": APP, "filter[version]": BUILD,
        "filter[preReleaseVersion.platform]": "IOS", "filter[processingState]": "VALID",
        "filter[expired]": "false", "include": "preReleaseVersion",
    })
    build = one(rows(builds), "processed iOS Build 21")
    pre = one([r for r in builds.get("included", []) if r["type"] == "preReleaseVersions"
               and r["id"] == link(build, "preReleaseVersion").get("id")], "build version")
    if pre["attributes"]["version"] not in VERSIONS:
        raise SystemExit("Build marketing version does not match.")
    docs = call("App Store version lookup", "apps/" + APP + "/appStoreVersions",
                {"filter[platform]": "IOS", "filter[versionString]": "1.0,1.0.0", "include": "build"})
    version = one(rows(docs), "App Store iOS version 1.0")
    if version["attributes"]["versionString"] not in VERSIONS:
        raise SystemExit("App Store version does not match.")
    reviews = call("Review lookup", "apps/" + APP + "/reviewSubmissions",
                   {"filter[platform]": "IOS", "limit": 100})
    review = one([r for r in rows(reviews)
                  if hashlib.sha256(r["id"].encode()).hexdigest() == REVIEW_HASH], "authorized existing review")
    stage = review["attributes"]["state"]
    rid = safe_id(review)
    version_id = safe_id(version)
    selected = link(version, "build").get("id")
    if stage in {"WAITING_FOR_REVIEW", "IN_REVIEW", "COMPLETING", "COMPLETE"}:
        if selected != build["id"]:
            raise SystemExit("App Review is not editable and does not reference Build 21.")
        print("Verified Build 21 review state:", stage, flush=True)
        raise SystemExit(0)
    if stage not in {"UNRESOLVED_ISSUES", "READY_FOR_REVIEW"}:
        raise SystemExit("Unexpected review state: " + stage)
    items_doc = call("Review items", f"reviewSubmissions/{rid}/items", {"include": "appStoreVersion"})
    item = one(rows(items_doc), "item in the authorized review")
    linked_version = (link(item, "appStoreVersion").get("id")
                      or link(review, "appStoreVersionForReview").get("id"))
    if linked_version != version["id"]:
        included = [i["id"] for i in items_doc.get("included", []) if i["type"] == "appStoreVersions"]
        if linked_version is not None or included != [version["id"]]:
            raise SystemExit("Review item could not be matched safely to the iOS version.")
    if selected != build["id"]:
        call("Select Build 21", f"appStoreVersions/{version_id}/relationships/build",
             body={"data": {"type": "builds", "id": build["id"]}})
    current = call("Verify selected build", f"appStoreVersions/{version_id}/build")["data"]
    if current["id"] != build["id"]:
        raise SystemExit("Build 21 selection was not confirmed.")
    print("Verified exact Build 21 selection.", flush=True)
    if stage == "UNRESOLVED_ISSUES":
        call("Update the existing review item after changing its build",
             "reviewSubmissionItems/" + safe_id(item),
             body={"data": {"type": "reviewSubmissionItems", "id": item["id"],
                            "attributes": {"resolved": True}}})
    call("Resubmit the existing review", f"reviewSubmissions/{rid}",
         body={"data": {"type": "reviewSubmissions", "id": review["id"],
                        "attributes": {"submitted": True}}})
    confirmed = call("Verify App Review status", f"reviewSubmissions/{rid}")["data"]["attributes"]["state"]
    if confirmed not in {"WAITING_FOR_REVIEW", "IN_REVIEW", "COMPLETING"}:
        raise SystemExit("Submission not verified. Apple state: " + confirmed)
    print("Verified Build 21 review state:", confirmed, flush=True)
    print("Existing release mode:", version["attributes"].get("releaseType"), flush=True)
    raise SystemExit(0)

AppStoreConnect.from_cli_args = classmethod(handle)
AppStoreConnect.invoke_cli()
