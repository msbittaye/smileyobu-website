import 'dart:math';

import 'info_button.dart';
import 'missing_dialog.dart';
import 'i18n/material.dart';
import 'package:latlong2/latlong.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'contact_button.dart';
import 'english_name.dart';
import 'finance_widgets.dart';
import 'google_maps_service.dart';
import 'main.dart';
import 'reverse_geocoding_service.dart';
import 'supabase/spectrum_supabase.dart';
import 'sy_map.dart';

/// Several drop-offs in one booking (up to 3 from one pickup). The server (SQL 046) decides the
/// price and whether the places fit in one trip; the app only shows what it answers.
class TripRules {
  static const maxDropOffs = 3;
  static const payment = 'One payment for the whole trip: online now, or in cash at the pickup. '
      'Paid online, we look for a rider as soon as the payment is confirmed. '
      'The people receiving the packages pay nothing.';

  /// Records on this phone: one per drop-off, sharing 'tripId'. The whole price is on drop-off 1.
  static bool isTrip(Map<String, dynamic> r) => r['tripId'] != null;
  static int stop(Map<String, dynamic> r) => (r['tripStop'] as num?)?.toInt() ?? 1;
  static int count(Map<String, dynamic> r) => (r['tripCount'] as num?)?.toInt() ?? 1;
  static bool isFollower(Map<String, dynamic> r) => isTrip(r) && stop(r) > 1;
  static String label(Map<String, dynamic> r) => 'Drop-off ${stop(r)} of ${count(r)}';
}

/// Drop-off 2 or 3 while booking (drop-off 1 is the normal destination form).
class ExtraDrop {
  ExtraDrop();
  final Place place = Place();
  String name = '';

  Map<String, dynamic> toJson() => {'name': name, 'place': place.toJson()};

  static ExtraDrop? fromJson(Object? json) {
    if (json is! Map) return null;
    final d = ExtraDrop()..name = '${json['name'] ?? ''}';
    d.place.restore(json['place']);
    return d;
  }

  /// What the customer entered, for the list (the street name is looked up for a pin).
  String get entered {
    if (place.label.trim().isNotEmpty) return place.label.trim();
    if (place.settlementLabel.trim().isNotEmpty) return place.settlementLabel.trim();
    if (place.settlement.trim().isNotEmpty) return place.settlement.trim();
    return place.reference.trim();
  }
}

/// A reason the customer can read ("These places are in different directions…").
class TripProblem implements Exception {
  const TripProblem(this.message);
  final String message;
  @override
  String toString() => message;
}

/// One drop-off in riding order. [index] = its position in the customer's list (0 = first one entered).
class TripLeg {
  const TripLeg({required this.index, required this.km, required this.directKm, required this.fee});
  final int index;
  final double km, directKm, fee;
}

/// The best order, distances and price of a trip.
class TripPlan {
  const TripPlan({required this.pickup, required this.drops, required this.legs, required this.km,
      required this.total, required this.road});
  final LatLng pickup;
  /// In the order the customer entered them.
  final List<LatLng> drops;
  /// In the order the rider rides.
  final List<TripLeg> legs;
  final double km, total;
  final List<LatLng> road;
}

class TripServer {
  static Map<String, dynamic> _places(LatLng pickup, List<Map<String, dynamic>> stops) => {
    'pickup_lat': pickup.latitude, 'pickup_lng': pickup.longitude, 'stops': stops,
  };

  static Map<String, dynamic> _stop(LatLng p, double km, double directKm) => {
    'destination_lat': p.latitude, 'destination_lng': p.longitude, 'leg_km': km, 'direct_km': directKm,
  };

  /// Best order (maps function) and price (server). Throws [TripProblem].
  static Future<TripPlan> plan(LatLng pickup, List<LatLng> drops) async {
    final route = await GoogleMapsService.trip(pickup, drops);
    if (route == null || route.stops.length != drops.length) {
      throw const TripProblem('We could not measure the route. Check your internet connection and try again.');
    }
    final Map<String, dynamic> price;
    try {
      final res = await SpectrumSupabase.client.rpc('trip_quote', params: {
        'p': _places(pickup, [for (final s in route.stops) _stop(drops[s.index], s.km, s.directKm)]),
      }).timeout(const Duration(seconds: 15));
      price = Map<String, dynamic>.from(res as Map);
    } catch (e) {
      throw TripProblem(friendly(e));
    }
    final fees = price['leg_fees_gmd'] is List ? price['leg_fees_gmd'] as List : const [];
    final kms = price['leg_kms'] is List ? price['leg_kms'] as List : const [];
    final total = price['total_gmd'];
    if (fees.length != drops.length || kms.length != drops.length || total is! num) {
      throw const TripProblem('The price could not be calculated. Please try again.');
    }
    return TripPlan(
      pickup: pickup, drops: drops, road: route.points,
      km: (price['total_km'] as num?)?.toDouble() ?? route.km,
      total: total.toDouble(),
      legs: [
        for (var i = 0; i < drops.length; i++) TripLeg(
          index: route.stops[i].index, km: (kms[i] as num).toDouble(),
          directKm: route.stops[i].directKm, fee: (fees[i] as num).toDouble()),
      ],
    );
  }

  /// Books the trip. [common] = sender, pickup, parcel and payment; [stops] = the recipients in
  /// riding order. Sending the same [tripId] again does not book twice. Returns the trip.
  static Future<Map<String, dynamic>> create(String tripId, TripPlan plan,
      Map<String, dynamic> common, List<Map<String, dynamic>> stops) async {
    try {
      final res = await SpectrumSupabase.client.rpc('create_trip', params: {
        'p': {
          ...common,
          ..._places(plan.pickup, [
            for (var i = 0; i < plan.legs.length; i++)
              {..._stop(plan.drops[plan.legs[i].index], plan.legs[i].km, plan.legs[i].directKm), ...stops[i]},
          ]),
          'trip_id': tripId,
          'fee_gmd': plan.total,
        },
      }).timeout(const Duration(seconds: 25));
      final trip = Map<String, dynamic>.from(res as Map);
      if (trip['stops'] is! List || trip['lead_id'] == null) throw const TripProblem('The booking was not confirmed. Please try again.');
      return trip;
    } on TripProblem {
      rethrow;
    } catch (e) {
      throw TripProblem(friendly(e));
    }
  }

  static String friendly(Object e) {
    if (e is PostgrestException) {
      if (e.code == 'PGRST202' || e.message.contains('schema cache')) {
        return 'Something is not ready on our side. Please try again later or contact SmileYobu.';
      }
      return e.message;
    }
    return 'No answer from the server. Check your internet connection and try again – you will not be booked twice.';
  }

  static String newId() {
    final r = Random.secure();
    final b = List<int>.generate(16, (_) => r.nextInt(256));
    b[6] = (b[6] & 0x0f) | 0x40;
    b[8] = (b[8] & 0x3f) | 0x80;
    final h = b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();
    return '${h.substring(0, 8)}-${h.substring(8, 12)}-${h.substring(12, 16)}-${h.substring(16, 20)}-${h.substring(20)}';
  }
}

/// Recipient and place of drop-off 2 or 3, on its own page. Returns the drop-off when complete.
class DropOffPage extends StatefulWidget {
  const DropOffPage({super.key, required this.number, required this.check, this.initial});
  final int number;
  final ExtraDrop? initial;
  /// Checks the place, phone and delivery area: null = fine, '' = already explained on the page.
  final Future<String?> Function(BuildContext context, Place place) check;
  @override
  State<DropOffPage> createState() => _DropOffPageState();
}

class _DropOffPageState extends State<DropOffPage> {
  /// A copy, so "back" leaves the booking as it was.
  late final ExtraDrop drop = ExtraDrop.fromJson(widget.initial?.toJson()) ?? ExtraDrop();
  late final TextEditingController name = TextEditingController(text: drop.name);
  String error = '';
  bool busy = false;

  @override
  void dispose() {
    name.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final missing = <String>[if (!SpectrumNameGuide.valid(EnglishName.of(name))) 'Please enter the receiver’s name.'];
    setState(() { busy = true; error = ''; });
    String? problem;
    try {
      problem = await widget.check(context, drop.place);
    } catch (_) {
      problem = 'The place could not be checked. Please try again.';
    }
    if (!mounted) return;
    if (problem != null || missing.isNotEmpty) {
      setState(() => busy = false);
      if (problem != null) missing.add(problem); // '' = already explained in a window
      return showMissing(context, missing);
    }
    drop.name = EnglishName.of(name);
    Navigator.pop(context, drop);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text('Drop-off ${widget.number}')),
    body: SafeArea(child: SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const Text('Who is receiving this package?', style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
        const SizedBox(height: 10),
        TextField(controller: name, textCapitalization: TextCapitalization.words,
          decoration: const InputDecoration(labelText: 'Full name of the person receiving the package *', border: OutlineInputBorder())),
        EnglishName(name),
        ContactButton(name: name, place: drop.place, onChanged: () => setState(() => error = '')),
        const SizedBox(height: 16),
        PlaceForm(key: const ValueKey('extra-drop'), title: 'Where should we deliver this package?',
          place: drop.place, isPickup: false,
          onChanged: () { if (error.isNotEmpty && mounted) setState(() => error = ''); }),
        if (error.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 12),
          child: Text(error, style: const TextStyle(color: Colors.red))),
        const SizedBox(height: 20),
        FilledButton(onPressed: busy ? null : _save, child: Text(busy ? 'Checking…' : 'Save this drop-off')),
      ]),
    )),
  );
}

/// Booking step 2: the extra drop-offs and "Add another drop-off".
class ExtraDropsSection extends StatelessWidget {
  const ExtraDropsSection({super.key, required this.drops, required this.onAdd, required this.onEdit, required this.onRemove});
  final List<ExtraDrop> drops;
  final VoidCallback onAdd;
  final ValueChanged<int> onEdit, onRemove;

  @override
  Widget build(BuildContext context) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
    const Divider(height: 32),
    for (var i = 0; i < drops.length; i++) Card(child: ListTile(
      leading: CircleAvatar(child: Text('${i + 2}')),
      title: Text(drops[i].name, style: const TextStyle(fontWeight: FontWeight.w600)),
      subtitle: TripPlaceName(entered: drops[i].entered, point: drops[i].place.point),
      onTap: () => onEdit(i),
      trailing: IconButton(tooltip: tr('Remove this drop-off'), icon: const Icon(Icons.close), onPressed: () => onRemove(i)),
    )),
    if (drops.length < TripRules.maxDropOffs - 1) Row(children: [
      Expanded(child: OutlinedButton.icon(
        key: const ValueKey('add-drop-off'),
        onPressed: onAdd,
        icon: const Icon(Icons.add_location_alt_outlined),
        label: const Text('Add another drop-off'),
      )),
      InfoButton('Sending packages to more than one place? Up to ${TripRules.maxDropOffs} drop-offs in one booking. '
          'The order does not matter: we choose the shortest way. ${TripRules.payment}', title: 'Several drop-offs'),
    ]),
  ]);
}

/// The place in words: what was typed, or the street/area name of a map pin.
class TripPlaceName extends StatelessWidget {
  const TripPlaceName({super.key, required this.entered, this.point});
  final String entered;
  final LatLng? point;

  @override
  Widget build(BuildContext context) {
    final p = point;
    final onlyNumbers = !RegExp(r'[A-Za-z]').hasMatch(entered);
    if (p == null || !onlyNumbers) return Text(entered, maxLines: 2, overflow: TextOverflow.ellipsis);
    return FutureBuilder<String?>(
      future: ReverseGeocodingService.describe(p),
      builder: (context, snapshot) => Text(
        (snapshot.data ?? '').trim().isNotEmpty ? snapshot.data!.trim()
            : snapshot.connectionState == ConnectionState.done ? 'Map pin' : 'Finding the place name…',
        maxLines: 2, overflow: TextOverflow.ellipsis),
    );
  }
}

/// The whole trip on a map: pickup and the drop-offs numbered in riding order.
class TripRouteMap extends StatelessWidget {
  const TripRouteMap({super.key, required this.plan, this.height = 180});
  final TripPlan plan;
  final double height;

  static const _numbers = [Icons.looks_one, Icons.looks_two, Icons.looks_3];

  @override
  Widget build(BuildContext context) {
    final stops = [for (final l in plan.legs) plan.drops[l.index]];
    final all = [plan.pickup, ...stops];
    return ClipRRect(
      borderRadius: BorderRadius.circular(14),
      child: SizedBox(height: height, child: IgnorePointer(child: SyMap(
        key: ValueKey(all.join('|')),
        center: plan.pickup, zoom: 13, interactive: false,
        fitPoints: [...all, ...plan.road],
        lines: [plan.road.length > 1 ? SyLine(plan.road, width: 4) : SyLine(all, width: 3, dotted: true)],
        markers: [
          SyMarker(plan.pickup, Icons.radio_button_checked, const Color(0xFFB45309), id: 'pickup'),
          for (var i = 0; i < stops.length; i++)
            SyMarker(stops[i], _numbers[i.clamp(0, 2)], const Color(0xFFB42318), id: 'drop${i + 1}'),
        ],
      ))),
    );
  }
}

/// Summary step: pickup, drop-offs in riding order with their part of the price, and the total.
class TripSummaryCard extends StatelessWidget {
  const TripSummaryCard({super.key, required this.plan, required this.pickup, required this.names,
      required this.places, required this.parcel});
  final TripPlan plan;
  final Widget pickup;
  /// Recipients and places in the order the customer entered them.
  final List<String> names;
  final List<Widget> places;
  final String parcel;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final label = t.labelLarge?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant);
    return Card(child: Padding(padding: const EdgeInsets.all(16), child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text('PICKUP', style: label),
        const SizedBox(height: 4),
        pickup,
        const SizedBox(height: 14),
        Text('${plan.legs.length} DROP-OFFS – SHORTEST ORDER', style: label),
        for (var i = 0; i < plan.legs.length; i++) Padding(
          padding: const EdgeInsets.only(top: 10),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            CircleAvatar(radius: 14, child: Text('${i + 1}')),
            const SizedBox(width: 10),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(names[plan.legs[i].index], style: const TextStyle(fontWeight: FontWeight.w600)),
              places[plan.legs[i].index],
              Text('${plan.legs[i].km.toStringAsFixed(1)} km from ${i == 0 ? 'the pickup' : 'drop-off $i'}', style: t.bodySmall),
            ])),
            const SizedBox(width: 8),
            Text(gmd(plan.legs[i].fee), style: const TextStyle(fontWeight: FontWeight.w600)),
          ]),
        ),
        const SizedBox(height: 14),
        Text('PACKAGES', style: label),
        const SizedBox(height: 4),
        Text(parcel),
        const Divider(height: 28),
        Row(children: [
          Expanded(child: Text('Whole trip · ${plan.km.toStringAsFixed(1)} km', style: t.titleMedium)),
          Text(gmd(plan.total), style: t.headlineSmall?.copyWith(fontWeight: FontWeight.bold)),
        ]),
      ],
    )));
  }
}
