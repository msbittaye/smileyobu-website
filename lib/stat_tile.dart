import 'i18n/material.dart';

/// Colours for statistic cards: dark text on a light tint, in both themes.
class StatColors {
  static const yellow = (Color(0xFF806000), Color(0xFFFFF1B8));
  static const blue = (Color(0xFF1656A0), Color(0xFFDCEBFF));
  static const orange = (Color(0xFFA34A16), Color(0xFFFFE4D0));
  static const red = (Color(0xFFB42318), Color(0xFFFFE1E1));
  static const green = (Color(0xFF187344), Color(0xFFD9F3E3));
  static const teal = (Color(0xFF0E6B73), Color(0xFFD5F2F4));
}

/// A coloured statistic card: icon, big number, label. Tappable when [onTap] is given.
class StatTile extends StatelessWidget {
  const StatTile({super.key, required this.label, required this.value, required this.icon,
    required this.colors, this.onTap});
  final String label, value;
  final IconData icon;
  final (Color, Color) colors;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final fg = colors.$1;
    return Card(
      color: colors.$2,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(padding: const EdgeInsets.all(12), child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Row(children: [
              Icon(icon, color: fg, size: 24),
              const Spacer(),
              if (onTap != null) Icon(Icons.chevron_right, color: fg, size: 22),
            ]),
            Text(value, style: TextStyle(color: fg, fontSize: 25, fontWeight: FontWeight.bold, height: 1.2)),
            Text(label, maxLines: 1, overflow: TextOverflow.ellipsis,
              style: TextStyle(color: fg, fontWeight: FontWeight.bold, fontSize: 14)),
          ],
        )),
      ),
    );
  }
}

/// Two columns of [StatTile]s whose height grows with the phone's text size.
class StatGrid extends StatelessWidget {
  const StatGrid({super.key, required this.tiles});
  final List<Widget> tiles;

  @override
  Widget build(BuildContext context) {
    final scaler = MediaQuery.textScalerOf(context);
    // Padding + icon + number + one line of label, with a little room to spare.
    final height = 24 + 24 + scaler.scale(25) * 1.2 + scaler.scale(14) * 1.5 + 16;
    return GridView(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 2, crossAxisSpacing: 8, mainAxisSpacing: 8, mainAxisExtent: height),
      children: tiles,
    );
  }
}
