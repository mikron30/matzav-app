"""Run the car display/phone policy on a plain JDK, no Android or Firebase."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
src = root / 'android/app/src/debug/java/com/mikron30/matzav/car/CarStatusPolicy.java'
test = r"""
import com.mikron30.matzav.car.CarStatusPolicy;
public final class CarStatusCheck {
  static void eq(Object expected, Object value) {
    if (!java.util.Objects.equals(expected, value))
      throw new AssertionError("expected " + expected + " got " + value);
  }
  public static void main(String[] args) {
    eq("meeting", CarStatusPolicy.effectiveActivity("meeting", 101L, "home", 5L, 200L, 100));
    eq("home", CarStatusPolicy.effectiveActivity("meeting", 100L, "home", null, null, 100));
    eq("abroad", CarStatusPolicy.effectiveActivity("meeting", 100L, "home", 100L, 200L, 100));
    eq("onCall", CarStatusPolicy.effectiveActivity("onCall", null, null, 100L, 200L, 100));
    eq("sleeping", CarStatusPolicy.effectiveActivity("sleeping", null, null, 100L, 200L, 100));
    eq("driving", CarStatusPolicy.effectiveActivity("driving", null, null, 100L, 200L, 200));
    eq(null, CarStatusPolicy.effectiveActivity(null, null, null, null, null, 100));
    eq("doNotDisturb", CarStatusPolicy.effectiveAvailability("doNotDisturb", 101L, "freeToTalk", 100));
    eq("freeToTalk", CarStatusPolicy.effectiveAvailability("doNotDisturb", 100L, "freeToTalk", 100));
    eq(null, CarStatusPolicy.effectiveAvailability("doNotDisturb", 100L, null, 100));
    eq("freeToTalk", CarStatusPolicy.effectiveAvailability("canTalk", null, null, 100));
    eq("freeToTalk", CarStatusPolicy.effectiveAvailability("doNotDisturb", 100L, "canTalk", 100));
    eq("פנוי לשיחה", CarStatusPolicy.availabilityLabel("canTalk"));
    eq("זמינות לא ידועה", CarStatusPolicy.availabilityLabel(null));
    eq("מצב לא זמין", CarStatusPolicy.activityLabel("unrecognized"));
    eq("+972501234567", CarStatusPolicy.dialable("+972 50-123-4567"));
    eq("0501234567", CarStatusPolicy.dialable("(050) 123-4567"));
    for (String invalid : new String[] {null, "", "100", "tel:0501234567", "*123456789#", "0501234567,99", "1234567890123456"})
      eq(null, CarStatusPolicy.dialable(invalid));
    System.out.println("24 car status and dialing regression checks passed");
  }
}
"""
with tempfile.TemporaryDirectory() as tmp:
    path = Path(tmp) / 'CarStatusCheck.java'
    path.write_text(test, encoding='utf-8')
    subprocess.run(['java', '-m', 'jdk.compiler/com.sun.tools.javac.Main', '-encoding', 'UTF-8', '-d', tmp, str(src), str(path)], check=True)
    subprocess.run(['java', '-cp', tmp, 'CarStatusCheck'], check=True)
