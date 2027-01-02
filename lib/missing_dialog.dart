import 'i18n/material.dart';

/// A window in the middle of the screen with everything that is still missing or wrong, all at once.
/// Lines in one text (separated by a new line) become separate points.
Future<void> showMissing(BuildContext context, List<String> problems) async {
  final points = [for (final p in problems) for (final line in p.split('\n')) if (line.trim().isNotEmpty) line.trim()];
  if (points.isEmpty) return;
  await showDialog<void>(context: context, builder: (dialog) => AlertDialog(
    icon: const Icon(Icons.error_outline, size: 40, color: Color(0xFFB45309)),
    title: const Text('Something is missing', textAlign: TextAlign.center),
    content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
      for (final p in points) Padding(padding: const EdgeInsets.symmetric(vertical: 5), child: Row(
        crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Padding(padding: EdgeInsets.only(top: 1), child: Icon(Icons.arrow_right, size: 24, color: Color(0xFFB45309))),
          const SizedBox(width: 4),
          Expanded(child: Text(p, style: const TextStyle(fontSize: 16))),
        ])),
    ])),
    actions: [FilledButton(onPressed: () => Navigator.pop(dialog), child: const Text('OK'))],
  ));
}
