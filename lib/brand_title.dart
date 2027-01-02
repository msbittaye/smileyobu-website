import 'i18n/material.dart';

/// "SmileYobu" in the brand colours ("Smile" in the text colour, "Yobu" in
/// orange), optionally followed by a section name such as "Dispatch".
class BrandTitle extends StatelessWidget {
  const BrandTitle({super.key, this.suffix, this.fontSize = 22});
  final String? suffix;
  final double fontSize;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final text = Theme.of(context).colorScheme.onSurface;
    return Text.rich(
      TextSpan(children: [
        TextSpan(text: 'Smile', style: TextStyle(fontWeight: FontWeight.w800, color: text)),
        TextSpan(text: 'Yobu', style: TextStyle(fontWeight: FontWeight.w600,
          // Darker orange on light backgrounds keeps the text readable.
          color: dark ? const Color(0xFFF59E0B) : const Color(0xFFB45309))),
        if (suffix != null) TextSpan(text: ' $suffix', style: TextStyle(fontWeight: FontWeight.w500, color: text)),
      ]),
      style: TextStyle(fontSize: fontSize, height: 1.1),
      overflow: TextOverflow.ellipsis,
      semanticsLabel: suffix == null ? 'SmileYobu' : 'SmileYobu $suffix',
    );
  }
}
