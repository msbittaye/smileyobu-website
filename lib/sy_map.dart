import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart' as gm;
import 'package:latlong2/latlong.dart';

/// One map widget for the whole app, drawn by the Google Maps SDK
/// (free and unlimited for map display in mobile apps).
class SyMarker {
  const SyMarker(this.point, this.icon, this.color, {this.id, this.round = false, this.title, this.onTap});
  final LatLng point;
  final IconData icon;
  final Color color;
  final String? id;
  /// Round badge (navy circle, orange icon) – used for the rider.
  final bool round;
  /// Name shown above the marker when it is tapped.
  final String? title;
  final VoidCallback? onTap;
}

class SyLine {
  const SyLine(this.points, {this.color = const Color(0xFF1656A0), this.width = 5, this.dotted = false});
  final List<LatLng> points;
  final Color color;
  final int width;
  final bool dotted;
}

class SyMapController {
  gm.GoogleMapController? _c;
  Future<void> move(LatLng p, double zoom) async =>
      _c?.animateCamera(gm.CameraUpdate.newLatLngZoom(gm.LatLng(p.latitude, p.longitude), zoom));
}

class SyMap extends StatefulWidget {
  const SyMap({
    super.key,
    required this.center,
    this.zoom = 15,
    this.markers = const [],
    this.lines = const [],
    this.fitPoints = const [],
    this.interactive = true,
    this.onTap,
    this.controller,
    this.bottomPadding = 0,
  });
  final LatLng center;
  final double zoom;
  final List<SyMarker> markers;
  final List<SyLine> lines;
  /// When given (2+ points), the map opens zoomed to show all of them.
  final List<LatLng> fitPoints;
  final bool interactive;
  final ValueChanged<LatLng>? onTap;
  final SyMapController? controller;
  /// Space at the bottom covered by a panel, so Google keeps markers and its logo visible.
  final double bottomPadding;

  @override
  State<SyMap> createState() => _SyMapState();
}

class _SyMapState extends State<SyMap> {
  static final Map<String, gm.BitmapDescriptor> _icons = {};
  final Set<String> _loading = {};

  static gm.LatLng _g(LatLng p) => gm.LatLng(p.latitude, p.longitude);
  static String _key(SyMarker m) => '${m.icon.codePoint}-${m.color.toARGB32()}-${m.round}';

  /// Draws a Material icon into a marker picture once, then reuses it.
  Future<void> _makeIcon(SyMarker m) async {
    final key = _key(m);
    if (_icons.containsKey(key) || !_loading.add(key)) return;
    const size = 96.0;
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    if (m.round) {
      canvas.drawCircle(const Offset(size / 2, size / 2), size / 2 - 4, Paint()..color = Colors.white);
      canvas.drawCircle(const Offset(size / 2, size / 2), size / 2 - 10, Paint()..color = const Color(0xFF1B2A4A));
    }
    final tp = TextPainter(textDirection: TextDirection.ltr)
      ..text = TextSpan(text: String.fromCharCode(m.icon.codePoint), style: TextStyle(
        fontSize: m.round ? size * 0.55 : size * 0.9, fontFamily: m.icon.fontFamily,
        package: m.icon.fontPackage, color: m.round ? const Color(0xFFF59E0B) : m.color))
      ..layout();
    tp.paint(canvas, Offset((size - tp.width) / 2, (size - tp.height) / 2));
    final image = await recorder.endRecording().toImage(size.toInt(), size.toInt());
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    if (bytes == null) return;
    _icons[key] = gm.BitmapDescriptor.bytes(bytes.buffer.asUint8List(), width: m.round ? 40 : 38);
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final markers = <gm.Marker>{};
    var i = 0;
    for (final m in widget.markers) {
      final icon = _icons[_key(m)];
      if (icon == null) unawaited(_makeIcon(m));
      markers.add(gm.Marker(
        markerId: gm.MarkerId(m.id ?? 'm${i++}'),
        position: _g(m.point),
        icon: icon ?? gm.BitmapDescriptor.defaultMarker,
        anchor: m.round ? const Offset(0.5, 0.5) : const Offset(0.5, 0.9),
        infoWindow: m.title == null ? gm.InfoWindow.noText : gm.InfoWindow(title: m.title),
        onTap: m.onTap,
      ));
    }
    final lines = <gm.Polyline>{
      for (var j = 0; j < widget.lines.length; j++)
        if (widget.lines[j].points.length > 1)
          gm.Polyline(
            polylineId: gm.PolylineId('l$j'),
            points: widget.lines[j].points.map(_g).toList(),
            color: widget.lines[j].color,
            width: widget.lines[j].width,
            patterns: widget.lines[j].dotted ? [gm.PatternItem.dot, gm.PatternItem.gap(10)] : const [],
          ),
    };
    return gm.GoogleMap(
      initialCameraPosition: gm.CameraPosition(target: _g(widget.center), zoom: widget.zoom),
      markers: markers,
      polylines: lines,
      onTap: widget.onTap == null ? null : (p) => widget.onTap!(LatLng(p.latitude, p.longitude)),
      onMapCreated: (c) async {
        widget.controller?._c = c;
        final fit = widget.fitPoints;
        if (fit.length > 1) {
          var s = fit.first.latitude, n = s, w = fit.first.longitude, e = w;
          for (final p in fit) {
            if (p.latitude < s) s = p.latitude;
            if (p.latitude > n) n = p.latitude;
            if (p.longitude < w) w = p.longitude;
            if (p.longitude > e) e = p.longitude;
          }
          await Future<void>.delayed(const Duration(milliseconds: 300));
          try {
            await c.moveCamera(gm.CameraUpdate.newLatLngBounds(
              gm.LatLngBounds(southwest: gm.LatLng(s, w), northeast: gm.LatLng(n, e)), 48));
          } catch (_) {}
        }
      },
      myLocationButtonEnabled: false,
      mapToolbarEnabled: false,
      zoomControlsEnabled: false,
      compassEnabled: false,
      buildingsEnabled: true,
      scrollGesturesEnabled: widget.interactive,
      zoomGesturesEnabled: widget.interactive,
      rotateGesturesEnabled: false,
      tiltGesturesEnabled: false,
      liteModeEnabled: false,
      // Full-screen map: nothing important behind the clock, the camera or the buttons at the top.
      padding: EdgeInsets.only(bottom: widget.bottomPadding,
        top: widget.bottomPadding > 0 ? MediaQuery.paddingOf(context).top + 56 : 0),
    );
  }
}
