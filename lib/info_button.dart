import 'i18n/material.dart';

/// Small ⓘ button that shows an explanation only when tapped, so screens
/// stay uncluttered.
class InfoButton extends StatelessWidget {
  const InfoButton(this.message, {super.key, this.title = 'More information'});
  final String message;
  final String title;

  @override
  Widget build(BuildContext context) => IconButton(
    icon: const Icon(Icons.info_outline, size: 20),
    tooltip: tr('More information'),
    visualDensity: VisualDensity.compact,
    onPressed: () => showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (sheet) => SafeArea(child: Padding(
        padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(title, style: Theme.of(sheet).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          Text(message, style: Theme.of(sheet).textTheme.bodyLarge),
        ]),
      )),
    ),
  );
}

/// A heading followed by an ⓘ button.
class InfoHeading extends StatelessWidget {
  const InfoHeading(this.text, {super.key, required this.info, this.style});
  final String text;
  final String info;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) => Row(children: [
    Flexible(child: Text(text, style: style ?? const TextStyle(fontWeight: FontWeight.bold))),
    InfoButton(info, title: text),
  ]);
}
