import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';

/// One-tap current position. Throws [StateError] with a message for the user.
class CurrentLocation {
  static Future<LatLng> get() async {
    if (!await Geolocator.isLocationServiceEnabled()) {
      throw StateError('Please turn on Location in your phone settings.');
    }
    var permission = await Geolocator.checkPermission();
    if (permission == LocationPermission.denied) {
      permission = await Geolocator.requestPermission();
    }
    if (permission == LocationPermission.denied || permission == LocationPermission.deniedForever) {
      throw StateError('SmileYobu does not have permission to use your location.');
    }
    final position = await Geolocator.getCurrentPosition(
      locationSettings: const LocationSettings(accuracy: LocationAccuracy.high, timeLimit: Duration(seconds: 20)),
    );
    return LatLng(position.latitude, position.longitude);
  }
}
