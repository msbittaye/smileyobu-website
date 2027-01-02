import 'i18n/material.dart';

/// Motorbike makes and models common in The Gambia and the region, and colours.
/// The choice is saved as plain text ("Honda CG 125", "Red"), so "Other" can hold anything.
class MotorbikeOptions {
  static const models = <String, List<String>>{
    'Honda': ['CG 125', 'ACE 125', 'CB 125F', 'XR 150L', 'Wave 110', 'Dio 110', 'Shine 125'],
    'Yamaha': ['Crux 110', 'YBR 125', 'Crypton 115', 'AG 100', 'XTZ 125', 'DT 125'],
    'Suzuki': ['AX 100', 'GN 125', 'EN 125', 'Hayate 110'],
    'TVS': ['HLX 125', 'HLX 150', 'Apache RTR 160', 'Star City 110'],
    'Bajaj': ['Boxer 150', 'Boxer BM 100', 'Pulsar 150', 'Discover 125', 'Platina 100'],
    'Haojue': ['HJ 125-7', 'DK 150', 'Express 125'],
    'Hero': ['Splendor', 'HF Deluxe', 'Hunk 150'],
    'Jincheng': ['AX 100', 'JC 125'],
    'Lifan': ['LF 125', 'LF 150'],
    'Qlink': ['X-Ranger 200'],
    'Kymco': ['Agility 125'],
    'Kawasaki': ['KLX 150'],
  };

  static const colours = <String, Color>{
    'Black': Color(0xFF111111),
    'White': Color(0xFFFFFFFF),
    'Red': Color(0xFFD32F2F),
    'Maroon': Color(0xFF7B1E1E),
    'Blue': Color(0xFF1E5BD6),
    'Navy blue': Color(0xFF1B2A4A),
    'Silver': Color(0xFFC0C0C0),
    'Grey': Color(0xFF808080),
    'Green': Color(0xFF2E7D32),
    'Yellow': Color(0xFFFDD835),
    'Orange': Color(0xFFF59E0B),
    'Brown': Color(0xFF6D4C41),
    'Gold': Color(0xFFC9A227),
    'Purple': Color(0xFF6A1B9A),
    'Pink': Color(0xFFE91E63),
  };
}

/// Make → model → (Other: type it). Reports the result as one text, e.g. "Honda CG 125".
class MotorbikeModelField extends StatefulWidget {
  const MotorbikeModelField({super.key, required this.initial, required this.onChanged, this.enabled = true,
    this.required = false});
  final String initial;
  final ValueChanged<String> onChanged;
  final bool enabled, required;
  @override
  State<MotorbikeModelField> createState() => _MotorbikeModelFieldState();
}

class _MotorbikeModelFieldState extends State<MotorbikeModelField> {
  String? make, model;
  final otherMake = TextEditingController(), otherModel = TextEditingController();

  @override
  void initState() {
    super.initState();
    final text = widget.initial.trim();
    if (text.isEmpty || text == 'null') return;
    for (final m in MotorbikeOptions.models.keys) {
      if (text.toLowerCase().startsWith('${m.toLowerCase()} ') || text.toLowerCase() == m.toLowerCase()) {
        make = m;
        final rest = text.substring(m.length).trim();
        if (rest.isEmpty) return;
        if (MotorbikeOptions.models[m]!.contains(rest)) {
          model = rest;
        } else {
          model = 'Other';
          otherModel.text = rest;
        }
        return;
      }
    }
    make = 'Other';
    otherMake.text = text;
  }

  @override
  void dispose() {
    otherMake.dispose();
    otherModel.dispose();
    super.dispose();
  }

  void _report() {
    final String value;
    if (make == null) {
      value = '';
    } else if (make == 'Other') {
      value = otherMake.text.trim();
    } else if (model == null) {
      value = make!;
    } else {
      value = '$make ${model == 'Other' ? otherModel.text.trim() : model}'.trim();
    }
    widget.onChanged(value);
  }

  @override
  Widget build(BuildContext context) {
    final star = widget.required ? ' *' : '';
    final list = make == null || make == 'Other' ? const <String>[] : MotorbikeOptions.models[make]!;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      DropdownButtonFormField<String>(
        initialValue: make,
        isExpanded: true,
        decoration: InputDecoration(labelText: 'Make$star', border: const OutlineInputBorder()),
        items: [...MotorbikeOptions.models.keys, 'Other']
            .map((m) => DropdownMenuItem(value: m, child: Text(m))).toList(),
        onChanged: !widget.enabled ? null : (v) => setState(() {
          make = v;
          model = null;
          otherModel.clear();
          _report();
        }),
      ),
      const SizedBox(height: 10),
      if (make == 'Other')
        TextField(
          controller: otherMake, enabled: widget.enabled, textCapitalization: TextCapitalization.words,
          onChanged: (_) => _report(),
          decoration: InputDecoration(labelText: 'Make and model (please specify)$star', border: const OutlineInputBorder()),
        )
      else if (make != null) ...[
        DropdownButtonFormField<String>(
          key: ValueKey('model-$make'),
          initialValue: model,
          isExpanded: true,
          decoration: InputDecoration(labelText: 'Model$star', border: const OutlineInputBorder()),
          items: [...list, 'Other'].map((m) => DropdownMenuItem(value: m, child: Text(m))).toList(),
          onChanged: !widget.enabled ? null : (v) => setState(() {
            model = v;
            if (v != 'Other') otherModel.clear();
            _report();
          }),
        ),
        if (model == 'Other') Padding(
          padding: const EdgeInsets.only(top: 10),
          child: TextField(
            controller: otherModel, enabled: widget.enabled, textCapitalization: TextCapitalization.characters,
            onChanged: (_) => _report(),
            decoration: InputDecoration(labelText: 'Model (please specify)$star', border: const OutlineInputBorder()),
          ),
        ),
      ],
    ]);
  }
}

/// Colour with a small swatch beside each name; "Other" lets you type it.
class MotorbikeColourField extends StatefulWidget {
  const MotorbikeColourField({super.key, required this.initial, required this.onChanged, this.enabled = true,
    this.required = false});
  final String initial;
  final ValueChanged<String> onChanged;
  final bool enabled, required;
  @override
  State<MotorbikeColourField> createState() => _MotorbikeColourFieldState();
}

class _MotorbikeColourFieldState extends State<MotorbikeColourField> {
  String? choice;
  final other = TextEditingController();

  @override
  void initState() {
    super.initState();
    final text = widget.initial.trim();
    if (text.isEmpty || text == 'null') return;
    final match = MotorbikeOptions.colours.keys.where((c) => c.toLowerCase() == text.toLowerCase());
    if (match.isNotEmpty) {
      choice = match.first;
    } else {
      choice = 'Other';
      other.text = text;
    }
  }

  @override
  void dispose() {
    other.dispose();
    super.dispose();
  }

  static Widget swatch(Color c) => Container(
    width: 22, height: 22,
    decoration: BoxDecoration(color: c, shape: BoxShape.circle, border: Border.all(color: const Color(0xFF9AA0A6))),
  );

  @override
  Widget build(BuildContext context) {
    final star = widget.required ? ' *' : '';
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      DropdownButtonFormField<String>(
        initialValue: choice,
        isExpanded: true,
        decoration: InputDecoration(labelText: 'Colour$star', border: const OutlineInputBorder()),
        items: [
          for (final e in MotorbikeOptions.colours.entries) DropdownMenuItem(value: e.key, child: Row(children: [
            swatch(e.value), const SizedBox(width: 10), Text(e.key),
          ])),
          const DropdownMenuItem(value: 'Other', child: Row(children: [
            Icon(Icons.palette_outlined, size: 22), SizedBox(width: 10), Text('Other / two colours'),
          ])),
        ],
        onChanged: !widget.enabled ? null : (v) => setState(() {
          choice = v;
          if (v != 'Other') other.clear();
          widget.onChanged(v == 'Other' ? other.text.trim() : (v ?? ''));
        }),
      ),
      if (choice == 'Other') Padding(
        padding: const EdgeInsets.only(top: 10),
        child: TextField(
          controller: other, enabled: widget.enabled, textCapitalization: TextCapitalization.sentences,
          onChanged: (v) => widget.onChanged(v.trim()),
          decoration: InputDecoration(labelText: 'Colour (e.g. Red and black)$star', border: const OutlineInputBorder()),
        ),
      ),
    ]);
  }
}
