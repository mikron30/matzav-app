"""Generate a test-only StoreKit scheme from Flutter's current Runner scheme."""
from copy import deepcopy
from pathlib import Path
import xml.etree.ElementTree as ET

schemes = Path("ios/Runner.xcodeproj/xcshareddata/xcschemes")
runner = ET.parse(schemes / "Runner.xcscheme")
test_scheme = schemes / "RunnerStoreKitTests.xcscheme"
template = ET.parse(test_scheme)
configuration = template.find("./LaunchAction/StoreKitConfigurationFileReference")
if configuration is None:
    raise RuntimeError("Missing dedicated local StoreKit configuration")
launch = runner.find("./LaunchAction")
assert launch is not None
if launch.find("StoreKitConfigurationFileReference") is not None:
    raise RuntimeError("Production Runner scheme unexpectedly activates StoreKit testing")
launch.append(deepcopy(configuration))
for testable in runner.findall("./TestAction/Testables/TestableReference"):
    testable.set("parallelizable", "NO")
runner.write(test_scheme, encoding="UTF-8", xml_declaration=True)
print("Created local StoreKit test scheme preserving Flutter build pre-actions.")
