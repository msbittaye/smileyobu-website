import 'package:latlong2/latlong.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'i18n/material.dart';
import 'local_request_service.dart';
import 'saved_places.dart';
import 'supabase/delivery_server.dart';

/// First page: two big buttons, and Home and Work in one tap (owner and tester, 29 Dec).
class HomeStart extends StatelessWidget {
  const HomeStart({super.key, required this.places, required this.onSend, required this.onBring,
      required this.onSendFrom, required this.onBringTo});
  final List<SavedPlace> places;
  final VoidCallback onSend, onBring;
  final ValueChanged<SavedPlace> onSendFrom, onBringTo;

  static SavedPlace? named(List<SavedPlace> places, String label) {
    for (final p in places) { if (p.label == label) return p; }
    return null;
  }

  Widget _big(BuildContext context, {required bool filled, required IconData icon, required String title,
      required String text, required VoidCallback onTap}) {
    const orange = Color(0xFFF59E0B), navy = Color(0xFF1B2A4A);
    final scheme = Theme.of(context).colorScheme;
    return Expanded(child: Material(
      color: filled ? orange : scheme.surface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18), side: const BorderSide(color: orange, width: 2)),
      clipBehavior: Clip.antiAlias,
      child: InkWell(onTap: onTap, child: Padding(padding: const EdgeInsets.fromLTRB(12, 18, 12, 18), child: Column(
        mainAxisAlignment: MainAxisAlignment.center, children: [
          Icon(icon, size: 46, color: filled ? navy : orange),
          const SizedBox(height: 10),
          Text(title, textAlign: TextAlign.center, style: TextStyle(fontSize: 19, height: 1.15, fontWeight: FontWeight.w800,
            color: filled ? navy : scheme.onSurface)),
          const SizedBox(height: 4),
          Text(text, textAlign: TextAlign.center, style: TextStyle(fontSize: 13,
            color: filled ? navy : scheme.onSurfaceVariant)),
        ]))),
    ));
  }

  Future<void> _open(BuildContext context, SavedPlace place) async {
    final choice = await showModalBottomSheet<String>(context: context, showDragHandle: true, builder: (sheet) => SafeArea(
      child: Padding(padding: const EdgeInsets.fromLTRB(16, 0, 16, 16), child: Column(mainAxisSize: MainAxisSize.min, children: [
        ListTile(leading: Icon(savedPlaceIcon(place.label)),
          title: Text(place.label, style: const TextStyle(fontSize: 19, fontWeight: FontWeight.bold)),
          subtitle: place.placeName.isEmpty ? null : Text(place.placeName)),
        ListTile(leading: const Icon(Icons.south_west, size: 30, color: Color(0xFFB45309)),
          title: const Text('Bring something here', style: TextStyle(fontSize: 17)),
          onTap: () => Navigator.pop(sheet, 'bring')),
        ListTile(leading: const Icon(Icons.north_east, size: 30, color: Color(0xFFB45309)),
          title: const Text('Send something from here', style: TextStyle(fontSize: 17)),
          onTap: () => Navigator.pop(sheet, 'send')),
        ListTile(leading: const Icon(Icons.edit_outlined), title: const Text('Change this place'),
          onTap: () => Navigator.pop(sheet, 'edit')),
      ]))));
    if (choice == 'bring') return onBringTo(place);
    if (choice == 'send') return onSendFrom(place);
    if (choice == 'edit' && context.mounted) {
      await Navigator.push(context, MaterialPageRoute<void>(builder: (_) => SavedPlaceEditor(existing: place)));
    }
  }

  Widget _place(BuildContext context, String label) {
    final place = named(places, label);
    final scheme = Theme.of(context).colorScheme;
    return Expanded(child: OutlinedButton(
      style: OutlinedButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14))),
      onPressed: () => place != null ? _open(context, place) : Navigator.push(context,
        MaterialPageRoute<void>(builder: (_) => SavedPlaceEditor(suggestedLabel: label))),
      child: Row(children: [
        Icon(savedPlaceIcon(label), size: 28, color: place == null ? scheme.outline : const Color(0xFFB45309)),
        const SizedBox(width: 10),
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(label, style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: scheme.onSurface)),
          if (place == null) Text('Tap to add', style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
        ])),
      ]),
    ));
  }

  @override
  Widget build(BuildContext context) {
    final others = places.where((p) => p.label != 'Home' && p.label != 'Work').toList();
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      IntrinsicHeight(child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        _big(context, filled: true, icon: Icons.north_east, title: 'Send something',
          text: 'We collect it from you', onTap: onSend),
        const SizedBox(width: 12),
        _big(context, filled: false, icon: Icons.south_west, title: 'Bring it to me',
          text: 'From a shop, restaurant or person', onTap: onBring),
      ])),
      const SizedBox(height: 12),
      Row(children: [_place(context, 'Home'), const SizedBox(width: 12), _place(context, 'Work')]),
      if (others.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 8), child: Wrap(spacing: 8, runSpacing: 6, children: [
        for (final p in others) ActionChip(avatar: Icon(savedPlaceIcon(p.label), size: 18), label: Text(p.label),
          onPressed: () => _open(context, p)),
      ])),
    ]);
  }
}

/// Two big choices when food can be ordered (owner, 31 Dec 2026): packages, and food.
class HomeChoice extends StatelessWidget {
  const HomeChoice({super.key, required this.onPackages, required this.onFood});
  final VoidCallback onPackages, onFood;

  Widget _big({required Color back, required IconData icon, required String title, required String text, required VoidCallback onTap}) {
    const navy = Color(0xFF1B2A4A);
    return Material(color: back, borderRadius: BorderRadius.circular(18), clipBehavior: Clip.antiAlias,
      child: InkWell(onTap: onTap, child: Padding(padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 24), child: Row(children: [
        Icon(icon, size: 58, color: navy),
        const SizedBox(width: 18),
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(title, style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w800, color: navy)),
          Text(text, style: const TextStyle(fontSize: 15, color: navy)),
        ])),
        const Icon(Icons.chevron_right, size: 32, color: navy),
      ]))));
  }

  @override
  Widget build(BuildContext context) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
    _big(back: const Color(0xFFF59E0B), icon: Icons.two_wheeler, title: 'Packages', text: 'Send something, or have it brought to you', onTap: onPackages),
    const SizedBox(height: 14),
    _big(back: const Color(0xFFBFE3CC), icon: Icons.restaurant, title: 'Order food', text: 'From restaurants near you', onTap: onFood),
  ]);
}

class PackagesPage extends StatelessWidget {
  const PackagesPage({super.key, required this.start});
  final Widget start;
  @override
  Widget build(BuildContext context) => Scaffold(appBar: AppBar(title: const Text('Packages')),
    body: ListView(padding: const EdgeInsets.all(16), children: [start]));
}

/// After a delivery to or from the customer himself: "Is this your home?" Asked once for each place,
/// and only while Home or Work is still empty.
class AskHome {
  static String get _key => 'smileyobu_asked_places_v1_${DeliveryServer.currentUserId ?? 'guest'}';
  /// About 100 m: the same place.
  static String _id(LatLng p) => '${p.latitude.toStringAsFixed(3)},${p.longitude.toStringAsFixed(3)}';

  static Future<SavedPlace?> find(List<Map<String, dynamic>> deliveries, List<SavedPlace> places) async {
    if (!DeliveryServer.signedIn || places.length >= SavedPlacesStore.maxPlaces) return null;
    if (HomeStart.named(places, 'Home') != null && HomeStart.named(places, 'Work') != null) return null;
    final asked = (await SharedPreferences.getInstance()).getStringList(_key) ?? const <String>[];
    final since = DateTime.now().subtract(const Duration(days: 14));
    for (final r in deliveries) {
      if (r['cancelled'] == true || r['outcome'] == 'returned' || r['status'] != LocalRequestService.stages.last) continue;
      if ((DateTime.tryParse('${r['completedAt'] ?? r['createdAt'] ?? ''}') ?? DateTime(2000)).isBefore(since)) continue;
      for (final (who, lat, lng, name, note) in const [
        ('recipientChoice', 'dropLat', 'dropLng', 'destination', 'destinationLandmarks'),
        ('senderChoice', 'pickupLat', 'pickupLng', 'pickup', 'pickupLandmarks'),
      ]) {
        final a = r[lat], b = r[lng];
        if (r[who] != 'Myself' || a is! num || b is! num) continue;
        final point = LatLng(a.toDouble(), b.toDouble());
        if (asked.contains(_id(point)) || places.any((p) => const Distance()(p.point, point) < 100)) continue;
        return SavedPlace(id: DateTime.now().microsecondsSinceEpoch.toString(), label: '', point: point,
          landmarks: '${r[note] ?? ''}'.trim(), placeName: '${r[name] ?? ''}'.trim());
      }
    }
    return null;
  }

  static Future<void> done(LatLng point) async {
    final prefs = await SharedPreferences.getInstance();
    final asked = prefs.getStringList(_key) ?? const <String>[];
    await prefs.setStringList(_key, [_id(point), ...asked.where((x) => x != _id(point)).take(30)]);
  }
}

class AskHomeCard extends StatelessWidget {
  const AskHomeCard({super.key, required this.found, required this.places, required this.onDone});
  final SavedPlace found;
  final List<SavedPlace> places;
  final VoidCallback onDone;

  Future<void> _save(BuildContext context, String label) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      await SavedPlacesStore.save(SavedPlace(id: found.id, label: label, point: found.point,
        landmarks: found.landmarks, placeName: found.placeName));
      await AskHome.done(found.point);
      messenger.showSnackBar(SnackBar(content: Text('$label saved. Next time it is one tap.')));
      onDone();
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(e is StateError ? e.message : 'Could not save. Please try again.')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final home = HomeStart.named(places, 'Home') == null, work = HomeStart.named(places, 'Work') == null;
    const dark = Color(0xFF2B2100);
    return Card(color: const Color(0xFFFFF1B8), child: Padding(padding: const EdgeInsets.all(14), child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Icon(home ? Icons.home_outlined : Icons.work_outline, size: 34, color: const Color(0xFFB45309)),
          const SizedBox(width: 10),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(home ? 'Is this your home?' : 'Is this your work?',
              style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: dark)),
            if (found.placeName.isNotEmpty) Text(found.placeName, maxLines: 2, overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: dark)),
          ])),
        ]),
        const SizedBox(height: 10),
        if (home) FilledButton.icon(onPressed: () => _save(context, 'Home'),
          icon: const Icon(Icons.home_outlined), label: const Text('Yes, save as Home')),
        if (home && work) const SizedBox(height: 10),
        if (work) (home ? OutlinedButton.icon(style: OutlinedButton.styleFrom(foregroundColor: dark),
            onPressed: () => _save(context, 'Work'), icon: const Icon(Icons.work_outline), label: const Text('It is my work'))
          : FilledButton.icon(onPressed: () => _save(context, 'Work'),
            icon: const Icon(Icons.work_outline), label: const Text('Yes, save as Work'))),
        Wrap(alignment: WrapAlignment.spaceBetween, children: [
          TextButton(style: TextButton.styleFrom(foregroundColor: dark), onPressed: () async {
            final saved = await Navigator.push<SavedPlace>(context, MaterialPageRoute(
              builder: (_) => SavedPlaceEditor(suggestedLabel: 'Other', found: found)));
            if (saved == null) return;
            await AskHome.done(found.point);
            onDone();
          }, child: const Text('Another name')),
          TextButton(style: TextButton.styleFrom(foregroundColor: dark), onPressed: () async {
            await AskHome.done(found.point);
            onDone();
          }, child: const Text('Not now')),
        ]),
      ])));
  }
}
