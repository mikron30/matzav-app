from pathlib import Path
import xml.etree.ElementTree as ET
ns = "{http://schemas.android.com/apk/res/android}"
manifests = [p for p in Path("build/app/intermediates").rglob("AndroidManifest.xml")
             if "release" in str(p).lower() and "merged" in str(p).lower()]
for p in manifests:
    root = ET.parse(p).getroot()
    app = root.find("application")
    if app is None:
        continue
    car = [s for s in app.findall("service")
           if s.get(ns + "name", "").endswith("MatzavCarAppService")]
    if not car:
        continue
    assert root.get("package") == "com.mikron30.matzav"
    assert any(m.get(ns + "name") == "com.google.android.gms.car.application"
               for m in app.findall("meta-data"))
    assert any(c.get(ns + "name") == "androidx.car.app.category.CALLING"
               for c in car[0].findall("intent-filter/category"))
    assert app.get(ns + "debuggable", "false") != "true"
    print("Verified internal car candidate:", p)
    break
else:
    raise SystemExit("Car service not merged into release")
