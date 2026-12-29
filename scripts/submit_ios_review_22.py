import hashlib
import json
import re
from urllib.error import HTTPError, URLError
from urllib.parse import quote, urlencode
from urllib.request import Request, urlopen

from codemagic.tools.app_store_connect.app_store_connect import AppStoreConnect

APP = "6814134567"
REVIEW_HASH = "6def587d4b7bd18a982f889a8162ca763bf0367e522d8dc45f6f7bc259121366"
BUILD = "22"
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

    def call(label, path, params=None, body=None, api="v1"):
        url = "https://api.appstoreconnect.apple.com/" + api + "/" + path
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
    build = one(rows(builds), "processed iOS Build 22")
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
    print("Verified target review state:", stage, flush=True)
    rid = safe_id(review)
    version_id = safe_id(version)
    selected = link(version, "build").get("id")
    if stage in {"WAITING_FOR_REVIEW", "IN_REVIEW", "COMPLETING", "COMPLETE"}:
        if selected != build["id"]:
            raise SystemExit("App Review is not editable and does not reference Build 22.")
        print("Verified Build 22 review state:", stage, flush=True)
        raise SystemExit(0)
    if stage not in {"UNRESOLVED_ISSUES", "READY_FOR_REVIEW"}:
        raise SystemExit("Unexpected review state: " + stage)
    items_doc = call("Review items", f"reviewSubmissions/{rid}/items", {"include": "appStoreVersion"})
    review_items = rows(items_doc)
    premium = one([p for p in rows(call("Premium IAP lookup", "apps/" + APP + "/inAppPurchasesV2", {"limit": 200}))
                   if p.get("attributes", {}).get("productId") == "matzav_premium"], "existing matzav_premium")
    iap = premium["attributes"]
    if iap.get("inAppPurchaseType") != "NON_CONSUMABLE":
        raise SystemExit("Premium product type does not match.")
    iap_state = iap.get("state")
    print("Verified Premium IAP state:", iap_state, flush=True)
    iap_in_review = False
    if len(review_items) == 1:
        item = review_items[0]
    else:
        # Only allow a single existing Premium IAP item besides the app version.
        items_doc = call("Review item details", f"reviewSubmissions/{rid}/items",
                         {"include": "appStoreVersion,inAppPurchaseVersion"})
        review_items = rows(items_doc)
        item = one([r for r in review_items if link(r, "appStoreVersion").get("id") == version["id"]],
                   "app version item in the authorized review")
        other = one([r for r in review_items if r["id"] != item["id"]], "only other review item")
        premium_versions = rows(call("Premium version lookup", f"inAppPurchases/{safe_id(premium)}/versions",
                                     api="v2"))
        match = one([p for p in premium_versions
                     if p["id"] == link(other, "inAppPurchaseVersion").get("id")],
                    "exact existing Premium version in review")
        print("Premium version already in same review:", match["attributes"].get("state"), flush=True)
        if match["attributes"].get("state") not in {"READY_FOR_REVIEW", "WAITING_FOR_REVIEW", "IN_REVIEW", "APPROVED"}:
            raise SystemExit("The existing Premium review item needs attention; no changes made.")
        iap_in_review = True
    if iap_state not in {"APPROVED", "PENDING_BINARY_APPROVAL"} and not (
        iap_in_review and iap_state in {"READY_TO_SUBMIT", "WAITING_FOR_REVIEW", "IN_REVIEW"}
    ):
        raise SystemExit("Premium has not been approved or associated with the current submission; verify and include first IAP via App Store Connect UI. No changes made.")
    linked_version = (link(item, "appStoreVersion").get("id")
                      or link(review, "appStoreVersionForReview").get("id"))
    if linked_version != version["id"]:
        included = [i["id"] for i in items_doc.get("included", []) if i["type"] == "appStoreVersions"]
        if linked_version is not None or included != [version["id"]]:
            raise SystemExit("Review item could not be matched safely to the iOS version.")
    if selected != build["id"]:
        call("Select Build 22", f"appStoreVersions/{version_id}/relationships/build",
             body={"data": {"type": "builds", "id": build["id"]}})
    current = call("Verify selected build", f"appStoreVersions/{version_id}/build")["data"]
    if current["id"] != build["id"]:
        raise SystemExit("Build 22 selection was not confirmed.")
    print("Verified exact Build 22 selection.", flush=True)
    print("Existing release mode:", version["attributes"].get("releaseType"), flush=True)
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
    final_build = call("Verify submitted build", f"appStoreVersions/{version_id}/build")["data"]
    if final_build["id"] != build["id"]:
        raise SystemExit("Submitted build verification failed.")
    print("Verified Build 22 review state:", confirmed, flush=True)
    print("Existing release mode:", version["attributes"].get("releaseType"), flush=True)
    raise SystemExit(0)

AppStoreConnect.from_cli_args = classmethod(handle)
AppStoreConnect.invoke_cli()
