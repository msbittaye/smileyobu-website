import 'dart:async';

import 'i18n/material.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';

import 'location_services.dart' show RoutingService;
import 'rider_position.dart';
import 'rider_trip.dart';
import 'sy_map.dart';

/// Rider's active delivery: a full-screen map with the rider (live GPS), the pickup, the drop-off
/// and the road route from the rider to where they are going now.
class RiderLiveMap extends StatefulWidget {
  const RiderLiveMap({super.key, required this.pickup, required this.drop, required this.toPickup,
      this.bottomPadding = 0, this.controller, this.trip});
  final LatLng? pickup, drop;
  /// True while going to the pickup (or returning the parcel), false while going to the drop-off.
  final bool toPickup;
  final double bottomPadding;
  final SyMapController? controller;
  /// Several drop-offs: all of them are shown, numbered; finished ones in grey.
  final RiderTrip? trip;

  @override
  State<RiderLiveMap> createState() => _RiderLiveMapState();
}

class _RiderLiveMapState extends State<RiderLiveMap> {
  LatLng? me;
  List<LatLng>? road;
  LatLng? _routeFrom;
  LatLng? _routeTo;
  StreamSubscription<Position>? _gps;
  static const _distance = Distance();

  LatLng? get target => widget.toPickup ? widget.pickup : widget.drop;

  @override
  void initState() {
    super.initState();
    _start();
  }

  Future<void> _start() async {
    try {
      final last = await Geolocator.getLastKnownPosition();
      if (last != null && mounted) _moved(LatLng(last.latitude, last.longitude));
      _gps = RiderPosition.stream().listen((p) => _moved(LatLng(p.latitude, p.longitude)), onError: (_) {});
    } catch (_) {
      // No GPS permission: the map still shows the pickup, the drop-off and the route between them.
      _route();
    }
  }

  void _moved(LatLng p) {
    if (!mounted) return;
    setState(() => me = p);
    _route();
  }

  /// A new road route only when the rider has moved 300 m or the destination changed (saves map costs).
  Future<void> _route() async {
    final to = target;
    final from = me ?? (widget.toPickup ? null : widget.pickup);
    if (to == null || from == null) return;
    final same = _routeTo == to && _routeFrom != null && _distance.as(LengthUnit.Meter, _routeFrom!, from) < 300;
    if (same) return;
    _routeFrom = from;
    _routeTo = to;
    final points = await RoutingService.routePoints(from, to);
    if (mounted) setState(() => road = points);
  }

  @override
  void didUpdateWidget(covariant RiderLiveMap oldWidget) {
    super.didUpdateWidget(oldWidget);
    final before = oldWidget.toPickup ? oldWidget.pickup : oldWidget.drop;
    final now = target;
    if (before != now) {
      road = null;
      _route();
      // The next drop-off: show it.
      if (now != null) widget.controller?.move(now, 14);
    }
  }

  @override
  void dispose() {
    _gps?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final to = target;
    final start = me ?? widget.pickup ?? widget.drop ?? const LatLng(13.4549, -16.5790);
    return SyMap(
      center: start,
      zoom: 15,
      controller: widget.controller,
      bottomPadding: widget.bottomPadding,
      fitPoints: [if (me != null) me!, if (to != null) to, if (me == null && widget.pickup != null) widget.pickup!,
                  if (me == null && widget.drop != null) widget.drop!],
      lines: [
        if (road != null) SyLine(road!, width: 7)
        else if (to != null && me != null) SyLine([me!, to], width: 3, dotted: true),
      ],
      markers: [
        if (widget.pickup != null) SyMarker(widget.pickup!, Icons.radio_button_checked, const Color(0xFFB45309), id: 'pickup'),
        if (widget.trip != null)
          for (final s in widget.trip!.stops)
            if (RiderTrip.point(s) != null)
              SyMarker(RiderTrip.point(s)!, RiderTrip.number(s['stop']),
                RiderTrip.closed(s) ? Colors.grey
                    : '${s['delivery_id']}' == widget.trip!.currentId ? const Color(0xFFB42318) : const Color(0xFF1B2A4A),
                id: 'stop${s['stop']}'),
        if (widget.trip == null && widget.drop != null) SyMarker(widget.drop!, Icons.place, const Color(0xFF1B2A4A), id: 'drop'),
        if (me != null) SyMarker(me!, Icons.two_wheeler, const Color(0xFF187344), id: 'me', round: true),
      ],
    );
  }
}
