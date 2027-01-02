import 'i18n/material.dart';

/// "Why?" – the same question everywhere (Dispatch, customer and rider): choose one or more
/// reasons, or "Other" and say what it is. Returns the reasons as one text, e.g.
/// "No rider available · Other: the shop is closed", or null when the user goes back.
class ReasonDialog extends StatefulWidget {
  const ReasonDialog({super.key, required this.title, required this.options, required this.confirm,
      required this.back, this.header, this.note});
  final String title, confirm, back;
  /// Without "Other": it is always added at the end.
  final List<String> options;
  final Widget? header;
  final Widget? note;

  /// The server keeps 300 characters, so at most 4 reasons.
  static const maxReasons = 4;
  static const separator = ' · ';

  static const dispatchCancel = <String>[
    'Customer asked us to cancel',
    'No rider available',
    'Customer cannot be reached',
    'Not paid',
    'Wrong address, phone or package details',
    'Package not allowed or too big',
    'Rider or motorbike problem',
    'Unsafe or outside our delivery area',
    'Duplicate booking',
    'Test booking',
  ];

  static const customerCancel = <String>[
    'I no longer need this delivery',
    'I entered wrong details (address, phone or package)',
    'The rider is taking too long',
    'The rider is not getting closer',
    'The rider asked me to cancel',
    'The rider asked me to pay outside the app',
    'Price disagreement with the rider',
    'I found another way to send it',
    'The price is too high',
  ];

  /// Reporting the other person in the chat.
  static const chatReport = <String>[
    'Rude or threatening messages',
    'Sexual or unwanted messages',
    'Asked for money outside the app',
    'Lies or misleading information',
    'Unsafe behaviour',
  ];

  /// Dispatch: a rider gets no more offers for now.
  static const riderSuspend = <String>[
    'Cash not handed in',
    'Documents expired',
    'Complaints from customers',
    'Unsafe riding',
    'Accident or illness',
    'On holiday or not available',
  ];

  /// Dispatch: a rider has stopped for good.
  static const riderRemove = <String>[
    'The rider wants to stop',
    'The rider cannot be reached',
    'Broke the rider terms',
    'Moved away',
    'SmileYobu motorbike given back',
  ];

  static const riderDecline = <String>[
    'Too far from pickup',
    'Motorcycle or bicycle problem',
    'Package too large',
    'Not available for this delivery',
  ];

  @override
  State<ReasonDialog> createState() => _ReasonDialogState();
}

class _ReasonDialogState extends State<ReasonDialog> {
  final Set<String> chosen = {};
  bool other = false;
  final details = TextEditingController();

  int get count => chosen.length + (other ? 1 : 0);
  bool get full => count >= ReasonDialog.maxReasons;
  bool get ready => count > 0 && (!other || details.text.trim().isNotEmpty);

  /// In the order of the list, "Other" last.
  String get result => [
    for (final o in widget.options) if (chosen.contains(o)) o,
    if (other) 'Other: ${details.text.trim()}',
  ].join(ReasonDialog.separator);

  @override
  void dispose() {
    details.dispose();
    super.dispose();
  }

  Widget _option(String text, bool selected, ValueChanged<bool> onChanged) => CheckboxListTile(
    contentPadding: EdgeInsets.zero, dense: true, visualDensity: VisualDensity.compact,
    controlAffinity: ListTileControlAffinity.leading,
    title: Text(text, style: const TextStyle(fontSize: 15)),
    value: selected,
    onChanged: full && !selected ? null : (v) => setState(() => onChanged(v ?? false)),
  );

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.title),
    content: SizedBox(width: double.maxFinite, child: SingleChildScrollView(child: Column(
      mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (widget.header != null) ...[widget.header!, const SizedBox(height: 12)],
        Text(full ? 'You have chosen ${ReasonDialog.maxReasons} reasons (the maximum).' : 'Choose one or more reasons.',
          style: Theme.of(context).textTheme.bodySmall),
        for (final o in widget.options)
          _option(o, chosen.contains(o), (v) => v ? chosen.add(o) : chosen.remove(o)),
        _option('Other (please specify)', other, (v) => other = v),
        if (other) Padding(
          padding: const EdgeInsets.only(top: 6),
          child: TextField(
            controller: details, maxLength: 120, minLines: 1, maxLines: 4, autofocus: true,
            textCapitalization: TextCapitalization.sentences,
            onChanged: (_) => setState(() {}),
            decoration: const InputDecoration(labelText: 'Please specify *', border: OutlineInputBorder()),
          ),
        ),
        if (widget.note != null) ...[const SizedBox(height: 6), widget.note!],
      ],
    ))),
    actions: [
      TextButton(onPressed: () => Navigator.pop(context), child: Text(widget.back)),
      FilledButton(onPressed: ready ? () => Navigator.pop(context, result) : null, child: Text(widget.confirm)),
    ],
  );
}
