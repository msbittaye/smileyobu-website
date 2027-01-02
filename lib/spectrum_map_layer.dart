import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:vector_map_tiles/vector_map_tiles.dart';

/// Base map for every map in the app.
///
/// Uses OpenFreeMap: free, no account or API key, commercial use allowed,
/// built from OpenStreetMap data. The style address can be changed at build
/// time without a code change, e.g.
/// --dart-define=SPECTRUM_MAP_STYLE=https://tiles.openfreemap.org/styles/bright
class SpectrumMapStyle {
  static const styleUrl = String.fromEnvironment(
    'SPECTRUM_MAP_STYLE',
    defaultValue: 'https://tiles.openfreemap.org/styles/liberty',
  );
  static const attribution = 'OpenFreeMap © OpenMapTiles · Data © OpenStreetMap contributors';

  static Future<Style>? _cached;

  /// Loads the map style once and shares it between all maps.
  static Future<Style> load() async {
    try {
      return await (_cached ??= StyleReader(uri: styleUrl).read());
    } catch (_) {
      _cached = null; // Allow a retry next time a map opens.
      rethrow;
    }
  }
}

/// Place this first in a FlutterMap's children.
class SpectrumBaseLayer extends StatefulWidget {
  const SpectrumBaseLayer({super.key});
  @override
  State<SpectrumBaseLayer> createState() => _SpectrumBaseLayerState();
}

class _SpectrumBaseLayerState extends State<SpectrumBaseLayer> {
  late final Future<Style> style = SpectrumMapStyle.load();

  @override
  Widget build(BuildContext context) => FutureBuilder<Style>(
    future: style,
    builder: (context, snapshot) {
      final loaded = snapshot.data;
      if (loaded != null) {
        return VectorTileLayer(
          theme: loaded.theme,
          sprites: loaded.sprites,
          tileProviders: loaded.providers,
        );
      }
      if (snapshot.hasError) {
        // Fallback for development if OpenFreeMap cannot be reached.
        return TileLayer(
          urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
          userAgentPackageName: 'com.example.spectrum_delivery',
        );
      }
      return const SizedBox.shrink();
    },
  );
}

/// Attribution required by OpenFreeMap and OpenStreetMap.
class SpectrumMapAttribution extends StatelessWidget {
  const SpectrumMapAttribution({super.key});
  @override
  Widget build(BuildContext context) =>
      const RichAttributionWidget(attributions: [TextSourceAttribution(SpectrumMapStyle.attribution)]);
}
