import json
import os
import re
import time
from urllib.error import HTTPError, URLError
from urllib.parse import quote, urlencode
from urllib.request import Request, urlopen

import jwt

def required(name):
    value = os.environ.get(name, "").strip()
    if not value:
        raise SystemExit("Missing required Codemagic configuration: " + name)
    return value

APP = "6814134567"
EMAIL = required("MATZAV_TF_BUILD21_RECIPIENT").casefold()
KEY = required("APP_STORE_CONNECT_PRIVATE_KEY").replace(chr(92) + "n", "\n")
if not KEY.startswith("-----BEGIN"):
    raise SystemExit("App Store Connect integration did not supply an API signing key.")
now = int(time.time())
try:
    token = jwt.encode(
        {"iss": required("APP_STORE_CONNECT_ISSUER_ID"), "iat": now,
         "exp": now + 300, "aud": "appstoreconnect-v1"},
        KEY, algorithm="ES256",
        headers={"kid": required("APP_STORE_CONNECT_KEY_IDENTIFIER")},
    )
except Exception:
    raise SystemExit("App Store Connect API authentication could not be initialized.") from None

def request(label, path, params=None, body=None):
    url = "https://api.appstoreconnect.apple.com/v1/" + path
    if params:
        url += "?" + urlencode(params)
    req = Request(url, data=json.dumps(body).encode() if body is not None else None,
                  headers={"Authorization": "Bearer " + token, "Content-Type": "application/json"})
    try:
        with urlopen(req, timeout=30) as response:
            raw = response.read()
            return json.loads(raw) if raw else {}
    except HTTPError as e:
        try:
            codes = [str(err.get("code", "")) for err in json.loads(e.read()).get("errors", [])]
            codes = [code for code in codes if re.fullmatch(r"[A-Z0-9_.]{1,80}", code)]
        except Exception:
            codes = []
        raise SystemExit(label + " HTTP " + str(e.code) + " " + ", ".join(codes)) from None
    except URLError:
        raise SystemExit(label + " did not return a verified result.") from None

def rows(label, path, params=None):
    result = request(label, path, params)
    if (result.get("links") or {}).get("next"):
        raise SystemExit(label + " could not be verified unambiguously. No further changes.")
    return result["data"]

app = request("App identity", "apps/" + APP, {"fields[apps]": "bundleId"})["data"]
if app["attributes"]["bundleId"] != "com.mikron30.matzav":
    raise SystemExit("App identity did not match. No changes.")
builds = rows("Build lookup", "builds", {
    "filter[app]": APP, "filter[version]": "21",
    "filter[preReleaseVersion.platform]": "IOS", "filter[processingState]": "VALID",
    "filter[expired]": "false", "filter[preReleaseVersion.version]": "1.0.0",
})
if len(builds) != 1:
    raise SystemExit("Exact processed iOS Build 21 not found. No changes.")
build_id = quote(builds[0]["id"], safe="")
testers = rows("Tester lookup", "betaTesters", {
    "filter[email]": EMAIL, "fields[betaTesters]": "email,inviteType,state",
})
testers = [t for t in testers if (t["attributes"].get("email") or "").casefold() == EMAIL]
if len(testers) != 1:
    raise SystemExit("No unique existing TestFlight account confirmed for the requested recipient. No changes.")
tester = testers[0]
tester_id = tester["id"]
apps = rows("Tester app membership", f"betaTesters/{quote(tester_id, safe='')}/apps",
            {"fields[apps]": "bundleId", "limit": 200})
if APP not in {a["id"] for a in apps}:
    raise SystemExit("Recipient is not already a TestFlight tester for this app. No changes.")

state = request("Build availability", f"builds/{build_id}/buildBetaDetail")["data"]["attributes"]
path = f"builds/{build_id}/individualTesters"
def confirmed():
    return tester_id in {t["id"] for t in rows("Verify independent tester assignment", path,
        {"fields[betaTesters]": "state", "limit": 200})}

if confirmed():
    print("Exact recipient already assigned to Build 21.")
else:
    request("Individual TestFlight assignment", f"builds/{build_id}/relationships/individualTesters",
            body={"data": [{"type": "betaTesters", "id": tester_id}]})
    if not confirmed():
        raise SystemExit("Apple accepted the assignment request, but the relationship was not confirmed.")
    print("Verified: Build 21 assigned to exact existing TestFlight recipient.")
attrs = tester["attributes"]
print("Tester invite type:", attrs.get("inviteType"))
print("Tester state:", attrs.get("state"))
print("Build test state:", state.get("internalBuildState"), state.get("externalBuildState"))
