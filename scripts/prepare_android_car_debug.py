"""Create missing debug-only Google Services build config from tracked FlutterFire
client public options. Does not export credentials or invent OAuth client IDs.
For Google sign-in use the project's official google-services.json and registered
debug signing certificate; email sign-in needs no Google OAuth config.
"""
from pathlib import Path
import json
import re
root = Path(__file__).resolve().parents[1]
app = root / "android/app"
target = app / "src/debug/google-services.json"
if (app / "google-services.json").exists() or target.exists():
    print("Existing Firebase config retained")
else:
    source = (root / "lib/firebase_options.dart").read_text()
    block = re.search(r"static const FirebaseOptions android = FirebaseOptions\((.*?)\);", source, re.S).group(1)
    fields = dict(re.findall(r"(\w+):\s*'([^']+)'", block))
    data = {
        "project_info": {
            "project_number": fields["messagingSenderId"],
            "project_id": fields["projectId"],
            "storage_bucket": fields["storageBucket"],
        },
        "client": [{
            "client_info": {
                "mobilesdk_app_id": fields["appId"],
                "android_client_info": {"package_name": "com.mikron30.matzav"},
            },
            "api_key": [{"current_key": fields["apiKey"]}],
            "oauth_client": [],
            "services": {"appinvite_service": {"other_platform_oauth_client": []}},
        }],
        "configuration_version": "1",
    }
    target.write_text(json.dumps(data, indent=2) + "\n")
    print("Created debug-only Firebase configuration from existing FlutterFire options; Google OAuth SHA/client not verified")
