import 'package:flutter_test/flutter_test.dart';
import 'package:spectrum_delivery/location_services.dart';
import 'package:spectrum_delivery/validators.dart';

void main() {
  test('A Plus Code is understood in every usual way of writing', () {
    for (final code in ['98GW+HWM', '98GW +HWM', '98GW+ HWM', '98gw + hwm', '98Gw+hWm', '98GW+HWM, Banjulinding']) {
      final place = PlusCodeDecoder.decode(code);
      expect(place, isNotNull, reason: code);
      expect(place!.latitude, closeTo(13.3764, 0.001), reason: code);
      expect(place.longitude, closeTo(-16.6527, 0.001), reason: code);
    }
  });
  test('Other text is not a Plus Code', () {
    for (final text in ['', 'Serekunda', 'A+B shop', '98GWHWM']) {
      expect(LocationValidators.validPlusCode(text), isFalse, reason: text);
      expect(PlusCodeDecoder.decode(text), isNull, reason: text);
    }
  });
  test('GPS coordinates', () {
    expect(LocationValidators.validCoordinates('13.4549, -16.5790'), isTrue);
    expect(LocationValidators.validCoordinates('13.4549'), isFalse);
    expect(LocationValidators.validCoordinates('95, -16.5790'), isFalse);
  });
}
