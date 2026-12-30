import 'package:flutter_test/flutter_test.dart';
import 'package:matzav_app/models/status_models.dart';
import 'package:matzav_app/services/status_timer_service.dart';

void main() {
  test('availability picker exposes exactly two statuses', () {
    expect(AvailabilityStatus.values, [
      AvailabilityStatus.freeToTalk,
      AvailabilityStatus.doNotDisturb,
    ]);
    expect(AvailabilityStatus.values.map((s) => s.label), [
      'פנוי לשיחה',
      'נא לא להפריע',
    ]);
  });

  test('legacy and missing callable values read as free', () {
    for (final value in ['canTalk', 'freeToTalk', null, 'unknown']) {
      expect(availabilityFromString(value), AvailabilityStatus.freeToTalk);
    }
    expect(availabilityFromString('doNotDisturb'), AvailabilityStatus.doNotDisturb);
  });

  test('legacy friend availability and timer restore are green', () {
    expect(StatusTimerService.effectiveAvailability({'availability': 'canTalk'}),
        AvailabilityStatus.freeToTalk);
    final expired = DateTime.now().subtract(const Duration(minutes: 1));
    expect(StatusTimerService.effectiveAvailability({
      'availability': 'doNotDisturb',
      'availabilityTimerEndsAt': expired,
      'availabilityTimerPrevious': 'canTalk',
    }), AvailabilityStatus.freeToTalk);
  });

  test('active DND timer and untimed DND remain red', () {
    final future = DateTime.now().add(const Duration(minutes: 1));
    expect(StatusTimerService.effectiveAvailability({
      'availability': 'doNotDisturb',
      'availabilityTimerEndsAt': future,
      'availabilityTimerPrevious': 'canTalk',
    }), AvailabilityStatus.doNotDisturb);
    expect(StatusTimerService.effectiveAvailability({'availability': 'doNotDisturb'}),
        AvailabilityStatus.doNotDisturb);
  });
}
