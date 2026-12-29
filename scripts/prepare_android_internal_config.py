"""Restore real local Firebase Android config from CI variable without logging it."""
import base64
import json
import os
from pathlib import Path

p = Path("android/app/google-services.json")
if not p.is_file():
    encoded = os.environ.get("MATZAV_GOOGLE_SERVICES_JSON", "")
    if not encoded:
        raise SystemExit("Missing real Android google-services.json")
    try:
        contents = base64.b64decode(encoded, validate=True)
        config = json.loads(contents)
    except (ValueError, TypeError):
        raise SystemExit("Invalid encoded Android Firebase config") from None
else:
    contents = p.read_bytes()
    config = json.loads(contents)
clients = [c for c in config.get("client", [])
           if c.get("client_info", {}).get("android_client_info", {}).get("package_name")
           == "com.mikron30.matzav"]
if not clients:
    raise SystemExit("Firebase config does not belong to Matzav")
if not any(o.get("client_type") == 3 for c in clients for o in c.get("oauth_client", [])):
    raise SystemExit("Firebase config lacks the web OAuth client required for Google sign-in")
p.write_bytes(contents)
print("Validated real Matzav Android Firebase configuration.")
