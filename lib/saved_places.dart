import 'dart:async';
import 'dart:convert';

import 'info_button.dart';
import 'i18n/material.dart';
import 'package:latlong2/latlong.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'current_location.dart';
import 'local_request_service.dart';
import 'map_picker.dart';
import 'reverse_geocoding_service.dart';
import 'supabase/delivery_server.dart';
import 'supabase/spectrum_supabase.dart';

/// A named place the customer uses often (Home, Work, Shop…).
class SavedPlace {
  const SavedPlace({required this.id, required this.label, required this.point, this.landmarks = '', this.placeName = ''});
  final String id;
  final String label;
  final LatLng point;
  final String landmarks;
  final String placeName;

  Map<String, dynamic> toJson() => {
    'id': id, 'label': label, 'lat': point.latitude, 'lng': point.longitude,
    'landmarks': landmarks, 'placeName': placeName,
  };

  static SavedPlace? fromJson(Object? json) {
    if (json is! Map) return null;
    final lat = json['lat'], lng = json['lng'];
    if (lat is! num || lng is! num) return null;
    return SavedPlace(
      id: '${json['id'] ?? DateTime.now().microsecondsSinceEpoch}',
      label: '${json['label'] ?? 'Saved place'}',
      point: LatLng(lat.toDouble(), lng.toDouble()),
      landmarks: '${json['landmarks'] ?? ''}',
      placeName: '${json['placeName'] ?? ''}',
    );
  }
}

/// Saved places belong to the customer's account (SQL 053). This phone keeps a copy for each
/// account, so they also work without internet; changes are sent as soon as there is a connection.
class SavedPlacesStore {
  /// Before 25 Dec 2026: one list for everybody on this phone. Still used when nobody is signed in.
  static const storageKey = 'spectrum_saved_places_v1';
  static const maxPlaces = 10;
  static final ValueNotifier<int> changes = ValueNotifier<int>(0);

  static String _key(String user) => 'spectrum_saved_places_v2_$user';

  /// 'places': the list, 'pending': ids not on the server yet, 'deleted': ids still to delete there.
  static Future<({List<SavedPlace> places, Set<String> pending, Set<String> deleted})> _read(String? me) async {
    final prefs = await SharedPreferences.getInstance();
    try {
      if (me == null) return (places: _places(jsonDecode(prefs.getString(storageKey) ?? '[]')), pending: <String>{}, deleted: <String>{});
      final raw = prefs.getString(_key(me));
      if (raw != null) {
        final data = jsonDecode(raw) as Map;
        Set<String> ids(Object? v) => v is List ? v.map((e) => '$e').toSet() : <String>{};
        return (places: _places(data['places']), pending: ids(data['pending']), deleted: ids(data['deleted']));
      }
      return await _takeOldList(prefs, me);
    } catch (_) {
      return (places: <SavedPlace>[], pending: <String>{}, deleted: <String>{});
    }
  }

  static List<SavedPlace> _places(Object? json) =>
      json is List ? json.map(SavedPlace.fromJson).whereType<SavedPlace>().toList() : <SavedPlace>[];

  /// The old list goes once to the account that books on this phone, never to another account.
  static Future<({List<SavedPlace> places, Set<String> pending, Set<String> deleted})> _takeOldList(
      SharedPreferences prefs, String me) async {
    final none = (places: <SavedPlace>[], pending: <String>{}, deleted: <String>{});
    final old = _places(jsonDecode(prefs.getString(storageKey) ?? '[]'));
    if (old.isEmpty) return none;
    final booked = (await LocalRequestService.recent()).any((r) => r['authenticatedUserId'] == me);
    if (!booked) return none;
    final pending = {for (final p in old) p.id};
    await _put(me, old, pending, <String>{});
    await prefs.remove(storageKey);
    return (places: old, pending: pending, deleted: <String>{});
  }

  static Future<void> _put(String? me, List<SavedPlace> places, Set<String> pending, Set<String> deleted) async {
    final prefs = await SharedPreferences.getInstance();
    final list = places.map((p) => p.toJson()).toList();
    await prefs.setString(me == null ? storageKey : _key(me), jsonEncode(me == null ? list
        : {'places': list, 'pending': pending.toList(), 'deleted': deleted.toList()}));
  }

  static Future<List<SavedPlace>> load() async {
    final me = DeliveryServer.currentUserId;
    final now = await _read(me);
    if (me != null) unawaited(_syncIfNeeded(me, now.pending.isNotEmpty || now.deleted.isNotEmpty));
    return now.places;
  }

  /// Changes that are not in the account yet (no internet).
  static Future<bool> waiting() async {
    final me = DeliveryServer.currentUserId;
    if (me == null) return false;
    final now = await _read(me);
    return now.pending.isNotEmpty || now.deleted.isNotEmpty;
  }

  /// Adds or replaces (same id) a place. Only one "Home" and one "Work".
  static Future<void> save(SavedPlace place) async {
    final me = DeliveryServer.currentUserId;
    final now = await _read(me);
    final unique = place.label == 'Home' || place.label == 'Work';
    final others = now.places.where((p) => p.id != place.id && !(unique && p.label == place.label)).toList();
    if (others.length >= maxPlaces) throw StateError('You can save up to $maxPlaces places. Delete one first.');
    final gone = {for (final p in now.places) p.id}..removeAll({place.id, for (final p in others) p.id});
    await _put(me, [place, ...others], {...now.pending.difference(gone), place.id}, {...now.deleted, ...gone}..remove(place.id));
    changes.value++;
    if (me != null) unawaited(sync());
  }

  static Future<void> delete(String id) async {
    final me = DeliveryServer.currentUserId;
    final now = await _read(me);
    await _put(me, now.places.where((p) => p.id != id).toList(), now.pending.difference({id}), {...now.deleted, id});
    changes.value++;
    if (me != null) unawaited(sync());
  }

  // ---- The account ----
  static String? _syncedFor, _triedFor;
  static DateTime? _syncedAt, _triedAt;
  static Future<void>? _running;

  /// After signing in, when something is still to be sent, and now and then for changes from another phone.
  static Future<void> _syncIfNeeded(String me, bool toSend) async {
    bool recent(DateTime? t, Duration d) => t != null && DateTime.now().difference(t) < d;
    if (_triedFor == me && recent(_triedAt, const Duration(seconds: 20))) return;
    if (!toSend && _syncedFor == me && recent(_syncedAt, const Duration(minutes: 5))) return;
    await sync();
  }

  static Future<void> sync() => _running ??= _sync().whenComplete(() => _running = null);

  static Future<void> _sync() async {
    final me = DeliveryServer.currentUserId;
    if (me == null) return;
    _triedFor = me;
    _triedAt = DateTime.now();
    try {
      // Again when the customer changed something meanwhile.
      for (var round = 0; round < 3; round++) {
        final before = await _read(me);
        final sent = <String, String>{};
        for (final p in before.places.where((p) => before.pending.contains(p.id))) {
          await _call('save_my_place', {'p': p.toJson()});
          sent[p.id] = jsonEncode(p.toJson());
        }
        for (final id in before.deleted) {
          await _call('delete_my_place', {'p_id': id});
        }
        final server = _places(await _call('my_places', const {}));
        if (DeliveryServer.currentUserId != me) return; // somebody else signed in meanwhile
        final now = await _read(me);
        final open = now.places.where((p) => now.pending.contains(p.id) && sent[p.id] != jsonEncode(p.toJson())).toList();
        final deleted = now.deleted.difference(before.deleted);
        final openIds = {for (final p in open) p.id};
        final places = [
          ...open,
          for (final p in server) if (!openIds.contains(p.id) && !deleted.contains(p.id)) p,
        ];
        String text(List<SavedPlace> l) => jsonEncode([for (final p in l) p.toJson()]);
        final changed = text(places) != text(now.places) || now.pending.isNotEmpty || now.deleted.isNotEmpty;
        if (changed) {
          await _put(me, places, openIds, deleted);
          changes.value++;
        }
        if (openIds.isEmpty && deleted.isEmpty) break;
      }
      _syncedFor = me;
      _syncedAt = DateTime.now();
    } catch (e) {
      debugPrint('Saved places not synced: $e'); // kept on this phone; tried again later
    }
  }

  static Future<Object?> _call(String name, Map<String, dynamic> params) async =>
      await SpectrumSupabase.client.rpc(name, params: params).timeout(const Duration(seconds: 15));
}

IconData savedPlaceIcon(String label) => switch (label) {
  'Home' => Icons.home_outlined,
  'Work' => Icons.work_outline,
  'Shop' => Icons.storefront_outlined,
  _ => Icons.star_outline,
};

/// Create or edit one saved place.
class SavedPlaceEditor extends StatefulWidget {
  const SavedPlaceEditor({super.key, this.existing, this.suggestedLabel, this.found});
  final SavedPlace? existing;
  final String? suggestedLabel;
  /// A place from a delivery that gets a name now.
  final SavedPlace? found;
  @override
  State<SavedPlaceEditor> createState() => _SavedPlaceEditorState();
}

class _SavedPlaceEditorState extends State<SavedPlaceEditor> {
  static const labels = ['Home', 'Work', 'Shop', 'Other'];
  late String label = _initialLabel();
  late final customLabel = TextEditingController(
    text: widget.existing != null && !labels.contains(widget.existing!.label) ? widget.existing!.label : '');
  late final landmarks = TextEditingController(text: (widget.existing ?? widget.found)?.landmarks ?? '');
  late LatLng? point = (widget.existing ?? widget.found)?.point;
  String placeName = '';
  bool locating = false;
  bool saving = false;
  String? message;

  String _initialLabel() {
    final value = widget.existing?.label ?? widget.suggestedLabel ?? 'Home';
    return labels.contains(value) ? value : 'Other';
  }

  @override
  void initState() {
    super.initState();
    placeName = (widget.existing ?? widget.found)?.placeName ?? '';
  }

  @override
  void dispose() {
    customLabel.dispose();
    landmarks.dispose();
    super.dispose();
  }

  Future<void> _setPoint(LatLng value) async {
    setState(() { point = value; placeName = ''; message = null; });
    final name = await ReverseGeocodingService.describe(value);
    if (mounted && point == value) setState(() => placeName = name ?? '');
  }

  Future<void> _useCurrent() async {
    setState(() { locating = true; message = 'Finding your current location…'; });
    try {
      final value = await CurrentLocation.get();
      if (!mounted) return;
      await _setPoint(value);
    } catch (e) {
      if (mounted) setState(() => message = e is StateError ? e.message : 'Could not find your location.');
    } finally {
      if (mounted) setState(() => locating = false);
    }
  }

  Future<void> _pickOnMap() async {
    final value = await Navigator.push<LatLng>(context, MaterialPageRoute(builder: (_) => MapPicker(initial: point)));
    if (value != null && mounted) await _setPoint(value);
  }

  Future<void> _save() async {
    final chosen = point;
    final name = label == 'Other' ? customLabel.text.trim() : label;
    if (chosen == null) { setState(() => message = 'Choose the location first.'); return; }
    if (name.isEmpty) { setState(() => message = 'Give this place a name, e.g. "Mum\'s house".'); return; }
    setState(() { saving = true; message = null; });
    try {
      final place = SavedPlace(
        id: widget.existing?.id ?? DateTime.now().microsecondsSinceEpoch.toString(),
        label: name, point: chosen, landmarks: landmarks.text.trim(), placeName: placeName);
      await SavedPlacesStore.save(place);
      if (mounted) Navigator.pop(context, place);
    } catch (e) {
      if (mounted) setState(() => message = e is StateError ? e.message : 'Could not save: $e');
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final chosen = point;
    return Scaffold(
      appBar: AppBar(title: Text(widget.existing == null ? 'Add a saved place' : 'Edit saved place')),
      body: ListView(padding: const EdgeInsets.all(20), children: [
        Wrap(spacing: 8, children: [
          for (final l in labels) ChoiceChip(
            avatar: Icon(savedPlaceIcon(l), size: 18),
            label: Text(l), selected: label == l,
            onSelected: (_) => setState(() => label = l)),
        ]),
        if (label == 'Other') ...[
          const SizedBox(height: 12),
          TextField(controller: customLabel, maxLength: 30, textCapitalization: TextCapitalization.sentences,
            decoration: const InputDecoration(labelText: 'Name of this place', hintText: "e.g. Mum's house",
              border: OutlineInputBorder())),
        ],
        const SizedBox(height: 16),
        const Text('Location', style: TextStyle(fontWeight: FontWeight.bold)),
        const SizedBox(height: 6),
        if (chosen != null) Card(child: ListTile(
          leading: const Icon(Icons.place_outlined),
          title: Text(placeName.isEmpty ? 'Selected location' : placeName),
          subtitle: Text('${chosen.latitude.toStringAsFixed(5)}, ${chosen.longitude.toStringAsFixed(5)}'),
        )),
        if (locating) const LinearProgressIndicator(),
        OutlinedButton.icon(onPressed: locating ? null : _useCurrent,
          icon: const Icon(Icons.my_location), label: const Text('Use my current location')),
        const SizedBox(height: 8),
        OutlinedButton.icon(onPressed: _pickOnMap,
          icon: const Icon(Icons.map_outlined), label: Text(chosen == null ? 'Pick on the map' : 'Adjust on the map')),
        const SizedBox(height: 16),
        TextField(controller: landmarks, minLines: 1, maxLines: 4, maxLength: 200,
          decoration: const InputDecoration(labelText: 'Landmarks to help the rider (optional)',
            hintText: 'e.g. Blue gate opposite the pharmacy', border: OutlineInputBorder())),
        if (message != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text(message!)),
        const SizedBox(height: 12),
        FilledButton(onPressed: saving ? null : _save, child: Text(saving ? 'Saving…' : 'Save place')),
      ]),
    );
  }
}

/// List of saved places with add, edit and delete, for the profile page.
class SavedPlacesSection extends StatefulWidget {
  const SavedPlacesSection({super.key});
  @override
  State<SavedPlacesSection> createState() => _SavedPlacesSectionState();
}

class _SavedPlacesSectionState extends State<SavedPlacesSection> {
  List<SavedPlace> places = const [];
  bool waiting = false;

  @override
  void initState() {
    super.initState();
    SavedPlacesStore.changes.addListener(_load);
    _load();
  }

  @override
  void dispose() {
    SavedPlacesStore.changes.removeListener(_load);
    super.dispose();
  }

  Future<void> _load() async {
    final value = await SavedPlacesStore.load();
    final toSend = await SavedPlacesStore.waiting();
    if (mounted) setState(() { places = value; waiting = toSend; });
  }

  void _open([SavedPlace? existing]) => Navigator.push(context,
    MaterialPageRoute(builder: (_) => SavedPlaceEditor(existing: existing)));

  @override
  Widget build(BuildContext context) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
    if (places.isEmpty) const Row(children: [
      Flexible(child: Text('No saved places yet.')),
      InfoButton('Save Home or Work to choose them with one tap when booking.', title: 'Saved places'),
    ]),
    for (final p in places) Card(child: ListTile(
      leading: Icon(savedPlaceIcon(p.label)),
      title: Text(p.label),
      subtitle: Text([if (p.placeName.isNotEmpty) p.placeName, if (p.landmarks.isNotEmpty) p.landmarks].join(' · ')),
      onTap: () => _open(p),
      trailing: IconButton(tooltip: tr('Delete'), icon: const Icon(Icons.delete_outline),
        onPressed: () => SavedPlacesStore.delete(p.id)),
    )),
    if (DeliveryServer.signedIn && places.isNotEmpty) Text(
      waiting ? 'Not in your account yet. This happens by itself when there is internet.'
          : 'Saved in your account: you will find them on every phone you sign in on.',
      style: Theme.of(context).textTheme.bodySmall),
    const SizedBox(height: 6),
    OutlinedButton.icon(onPressed: () => _open(), icon: const Icon(Icons.add_location_alt_outlined),
      label: const Text('Add a saved place')),
  ]);
}
