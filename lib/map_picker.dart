import 'i18n/material.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'reverse_geocoding_service.dart';
import 'sy_map.dart';

class MapPicker extends StatefulWidget {
  final LatLng? initial;
  /// The name the customer typed, when its place is not known yet.
  final String place;
  const MapPicker({super.key, this.initial, this.place = '', this.auto = true});
  /// Start with a pin where the phone is now. Never for a drop-off: people confirmed their own place by mistake.
  final bool auto;
  @override
  State<MapPicker> createState() => _MapPickerState();
}

class _MapPickerState extends State<MapPicker> {
  final mapController = SyMapController();
  /// Null until the customer sets it: a pin that already stands somewhere is confirmed by mistake.
  LatLng? pin;
  late final LatLng start = widget.initial ?? const LatLng(13.4200, -16.6800);
  bool locating = false;
  String? message;
  List<String> favourites = [];
  List<String> recentSelections = [];
  Map<String, String> recentTimes = {};
  Map<String, String> recentNames = {};

  // Around 11 metres: avoid almost identical GPS fixes filling the history.
  String nearbyKey(LatLng p) =>
      '${p.latitude.toStringAsFixed(4)},${p.longitude.toStringAsFixed(4)}';

  List<String> distinctRecent(List<String> values) {
    final seen = <String>{};
    return values.where((v) {
      final p = decode(v);
      return p != null && seen.add(nearbyKey(p));
    }).take(5).toList();
  }

  String encode(LatLng p) => '${p.latitude.toStringAsFixed(6)},${p.longitude.toStringAsFixed(6)}';
  LatLng? decode(String value) {
    final parts = value.split(',');
    if (parts.length != 2) return null;
    final lat = double.tryParse(parts[0]);
    final lon = double.tryParse(parts[1]);
    if (lat == null || lon == null || lat < -90 || lat > 90 || lon < -180 || lon > 180) return null;
    return LatLng(lat, lon);
  }

  @override
  void initState() {
    super.initState();
    pin = widget.initial;
    loadSaved();
    // A typed name is not where the phone is now: then no pin at the current position.
    if (widget.initial == null && widget.place.isEmpty && widget.auto) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) useCurrentLocation();
      });
    }
  }

  Future<void> loadSaved() async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    setState(() {
      favourites = prefs.getStringList('spectrum_favourite_locations') ?? [];
      recentSelections = distinctRecent(prefs.getStringList('spectrum_recent_selections') ?? []);
      recentTimes = {for (final v in recentSelections) v: prefs.getString('spectrum_recent_time_$v') ?? ''};
      recentNames = {for (final v in recentSelections) v: prefs.getString('spectrum_recent_name_$v') ?? ''};
    });
  }

  Future<void> saveFavourite() async {
    final chosen = pin;
    if (chosen == null) return;
    final value = encode(chosen);
    final prefs = await SharedPreferences.getInstance();
    final updated = [value, ...favourites.where((x) => x != value)];
    await prefs.setStringList('spectrum_favourite_locations', updated);
    if (mounted) setState(() => favourites = updated);
  }

  Future<void> removeFavourite(String value) async {
    final prefs = await SharedPreferences.getInstance();
    final updated = favourites.where((x) => x != value).toList();
    await prefs.setStringList('spectrum_favourite_locations', updated);
    if (mounted) setState(() => favourites = updated);
  }

  Future<void> confirm() async {
    final chosen = pin;
    if (chosen == null) return;
    final value = encode(chosen);
    final prefs = await SharedPreferences.getInstance();
    final updated = distinctRecent([value, ...recentSelections]);
    final now = DateTime.now().toIso8601String();
    await prefs.setString('spectrum_recent_time_$value', now);
    await prefs.setStringList('spectrum_recent_selections', updated);
    // Save a successful description for future visits without delaying confirmation.
    ReverseGeocodingService.describe(chosen).then((name) async {
      if (name != null && name.isNotEmpty) {
        await prefs.setString('spectrum_recent_name_$value', name);
      }
    });
    if (!mounted) return;
    setState(() { recentSelections = updated; recentTimes[value] = now; });
    Navigator.pop(context, chosen);
  }

  Future<void> useCurrentLocation() async {
    setState(() { locating = true; message = null; });
    try {
      final enabled = await Geolocator.isLocationServiceEnabled();
      if (!enabled) throw Exception('Please turn on Location in your phone settings.');
      var permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
      }
      if (permission == LocationPermission.denied || permission == LocationPermission.deniedForever) {
        throw Exception('Location permission is unavailable. You can still select the pin manually.');
      }
      final position = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(accuracy: LocationAccuracy.high,
          timeLimit: Duration(seconds: 20)),
      );
      if (!mounted) return;
      final point = LatLng(position.latitude, position.longitude);
      setState(() { pin = point; message = 'Current position found. Move the pin if needed.'; });
      mapController.move(point, 17);
    } catch (e) {
      if (mounted) setState(() => message = e.toString().replaceFirst('Exception: ', ''));
    } finally {
      if (mounted) setState(() => locating = false);
    }
  }

  Widget recentTitle(String value, LatLng point) {
    final saved = recentNames[value];
    if (saved != null && saved.isNotEmpty) {
      return Text(saved, maxLines: 2, overflow: TextOverflow.ellipsis);
    }
    return FutureBuilder<String?>(
      future: ReverseGeocodingService.describe(point),
      builder: (context, snapshot) {
        final name = snapshot.data;
        if (name == null || name.isEmpty) return Text(value.replaceFirst(',', ', '));
        return Text(name, maxLines: 2, overflow: TextOverflow.ellipsis);
      },
    );
  }

  Widget savedGroup(String title, List<String> values, {bool removable = false}) {
    if (values.isEmpty) return const SizedBox.shrink();
    return ExpansionTile(
      initiallyExpanded: false,
      title: Text('$title (${values.length})'),
      children: [SizedBox(
        height: values.length > 2 ? 132 : values.length * 66.0,
        child: ListView.builder(
          shrinkWrap: true,
          itemCount: values.length,
          itemBuilder: (context, index) {
            final value = values[index];
            final point = decode(value);
            if (point == null) return const SizedBox.shrink();
            return ListTile(
              dense: true,
              title: recentTitle(value, point),
              leading: Icon(removable ? Icons.star : Icons.history),
              onTap: () { setState(() => pin = point); mapController.move(point, 16); },
              trailing: removable ? IconButton(
                tooltip: tr('Remove favourite'), icon: const Icon(Icons.close),
                onPressed: () => removeFavourite(value),
              ) : null,
            );
          },
        ),
      )],
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Select location on map')),
    body: Column(children: [
      Padding(padding: const EdgeInsets.all(8), child: pin == null && widget.place.isNotEmpty
        ? Text('Where is ${widget.place}? Tap the map to set the pin.', style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600))
        : Text(pin == null ? 'Tap the place on the map.' : 'Is the red pin right? Tap the map to move it.',
            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600))),
      Expanded(child: Stack(children: [
        SyMap(
          controller: mapController,
          center: start, zoom: widget.initial == null ? 11 : 14,
          onTap: (point) => setState(() { pin = point; message = null; }),
          markers: [if (pin != null) SyMarker(pin!, Icons.location_pin, Colors.red, id: 'pin')],
        ),
        Positioned(right: 12, top: 12, child: FloatingActionButton.small(
          heroTag: 'current_location', tooltip: tr('Use my current location'),
          onPressed: locating ? null : useCurrentLocation,
          child: locating ? const Padding(padding: EdgeInsets.all(12),
            child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.my_location),
        )),
      ])),
      if (message != null) Padding(padding: const EdgeInsets.symmetric(horizontal: 12), child: Text(message!)),
      savedGroup('Favourites', favourites, removable: true),
      savedGroup('Recent places', recentSelections),
      Padding(padding: const EdgeInsets.all(12), child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextButton.icon(onPressed: pin == null ? null : saveFavourite, icon: const Icon(Icons.star_border),
            label: const Text('Save this location as a favourite')),
          FilledButton(onPressed: pin == null ? null : confirm, child: const Text('Confirm this location')),
        ],
      )),
    ]),
  );
}
