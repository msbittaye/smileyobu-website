import 'payment_choice.dart';
import 'english_name.dart';
import 'phone_box.dart';
import 'info_button.dart';
import 'missing_dialog.dart';
import 'i18n/material.dart';
import 'legal_links.dart';

import 'next_services.dart';
import 'saved_places.dart';
import 'version_line.dart';
import 'supabase/customer_auth_service.dart';
import 'supabase/dispatch_server.dart';

/// [setup] = first-time profile completion after sign-in: it cannot be
/// skipped, and the name is locked once saved. Otherwise the customer's
/// profile page. Pops with the saved name and phone.
class ProfilePage extends StatefulWidget {
  const ProfilePage({super.key, this.setup = false, this.embedded = false, this.onSaved, this.header});
  /// Shown at the top of the profile (the "Use the app as" switch).
  final Widget? header;
  final bool setup;
  /// True when shown as a tab of the home screen: saving stays on the page.
  final bool embedded;
  final void Function(String name, String phone)? onSaved;
  @override
  State<ProfilePage> createState() => _ProfilePageState();
}

class _ProfilePageState extends State<ProfilePage> {
  final auth = CustomerAuthService();
  final name = TextEditingController();
  final phone = TextEditingController();
  final emailController = TextEditingController();
  OwnProfile? profile;
  bool loading = true;
  bool saving = false;
  bool termsAccepted = false, privacyAccepted = false;
  bool homeSaved = false;
  String? error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    name.dispose();
    phone.dispose();
    emailController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final value = await auth.loadProfileDetails();
      final places = await SavedPlacesStore.load();
      if (!mounted) return;
      setState(() {
        profile = value;
        name.text = value?.fullName ?? '';
        phone.text = value?.phone ?? '';
        emailController.text = value?.email ?? '';
        homeSaved = places.any((p) => p.label == 'Home');
      });
    } catch (e) {
      if (mounted) setState(() => error = 'Could not load your profile: $e');
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  bool get nameLocked => profile?.nameLocked ?? false;

  List<String> _validate() {
    final full = EnglishName.of(name), number = phone.text.trim();
    return [
      if (!CustomerAuthService.isRealName(full)) 'Please enter your full name.'
      else if (!nameLocked && full.split(RegExp(r'\s+')).length < 2) 'Please enter your first name and surname.',
      if (number.isEmpty) 'Please enter your telephone number so riders can reach you.'
      else if (!PhoneRule.valid(number)) 'Please enter a valid telephone number. ${PhoneRule.gambianHint} For another country, choose its code.',
      if (widget.setup && !termsAccepted) 'Please agree to the terms of service to continue.',
      if (widget.setup && !privacyAccepted) 'Please agree to the privacy policy to continue.',
    ];
  }

  Future<bool> _confirmName() async {
    final ok = await showDialog<bool>(context: context, builder: (dialogContext) => AlertDialog(
      title: const Text('Is your name correct?'),
      content: Text('"${EnglishName.of(name)}"\n\nYou will not be able to change your name in the app later. '
          'If it ever needs correcting, SmileYobu support can do it for you.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Edit')),
        FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('Yes, it is correct')),
      ],
    ));
    return ok == true;
  }

  Future<void> _save() async {
    if (saving) return;
    final missing = _validate();
    if (missing.isNotEmpty) return showMissing(context, missing);
    if (widget.setup && !nameLocked && !await _confirmName()) return;
    if (!mounted) return;
    setState(() { saving = true; error = null; });
    try {
      final savedName = nameLocked ? (profile?.fullName ?? EnglishName.of(name)) : EnglishName.of(name);
      final warning = await auth.updateOwnProfile(fullName: savedName, phone: PhoneRule.tidy(phone.text), acceptTerms: widget.setup);
      if (!mounted) return;
      if (warning != null) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(warning)));
      widget.onSaved?.call(savedName.trim(), PhoneRule.tidy(phone.text));
      if (widget.embedded) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Profile saved.')));
        await _load();
      } else {
        Navigator.pop(context, (name: savedName.trim(), phone: PhoneRule.tidy(phone.text)));
      }
    } catch (e) {
      if (mounted) {
        setState(() => error = e is ArgumentError ? '${e.message}' : e is StateError ? e.message : 'Could not save: $e');
      }
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  Future<void> _requestDeletion() async {
    final messenger = ScaffoldMessenger.of(context);
    final ok = await showDialog<bool>(context: context, builder: (dialogContext) => AlertDialog(
      title: const Text('Delete your account?'),
      content: const Text('SmileYobu will delete your account and personal details within 30 days. '
          'Records of deliveries and payments are kept as long as the law requires.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Keep my account')),
        FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('Request deletion')),
      ],
    ));
    if (ok != true) return;
    try {
      await auth.requestAccountDeletion();
      messenger.showSnackBar(const SnackBar(content: Text('Your deletion request has been recorded.')));
      await _load();
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text('Could not send the request: $e')));
    }
  }

  Future<void> _addHome() async {
    await Navigator.push(context, MaterialPageRoute(builder: (_) => const SavedPlaceEditor(suggestedLabel: 'Home')));
    final places = await SavedPlacesStore.load();
    if (mounted) setState(() => homeSaved = places.any((p) => p.label == 'Home'));
  }

  Future<void> _signOut() async {
    await auth.signOut();
    if (mounted) Navigator.of(context).popUntil((r) => r.isFirst);
  }

  /// One agreement: the tick and a button that opens the whole text on the website.
  Widget _agree(String text, String read, String page, bool value, ValueChanged<bool> onChanged) => Card(
    margin: EdgeInsets.zero,
    child: Padding(padding: const EdgeInsets.fromLTRB(4, 4, 12, 8), child: Column(
      crossAxisAlignment: CrossAxisAlignment.start, children: [
        CheckboxListTile(
          contentPadding: EdgeInsets.zero,
          controlAffinity: ListTileControlAffinity.leading,
          value: value,
          onChanged: (v) => onChanged(v ?? false),
          title: Text(text),
        ),
        Padding(padding: const EdgeInsetsDirectional.only(start: 12), child: OutlinedButton.icon(
          onPressed: () => LegalLinks.open(context, page),
          icon: const Icon(Icons.open_in_new, size: 18), label: Text(read))),
      ])));

  Widget _heading(String text) => Padding(
    padding: const EdgeInsets.only(top: 20, bottom: 8),
    child: Text(text, style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold)),
  );

  @override
  Widget build(BuildContext context) {
    final setup = widget.setup;
    final body = loading
        ? const Center(child: CircularProgressIndicator())
        : ListView(padding: const EdgeInsets.all(20), children: [
            if (!setup && widget.header != null) widget.header!,
            if (setup) ...[
              Text('Welcome to SmileYobu', style: Theme.of(context).textTheme.headlineSmall),
              const SizedBox(height: 6),
              const Text('Before your first delivery, please complete your profile. '
                  'Your details are filled in automatically whenever you send or receive a package.'),
            ],
            _heading('Personal details'),
            TextField(
              controller: name,
              readOnly: nameLocked,
              textCapitalization: TextCapitalization.words,
              decoration: InputDecoration(
                labelText: 'Full name *',
                helperText: nameLocked
                    ? 'Your name is locked. Contact SmileYobu support if it needs correcting.'
                    : 'Enter your first name and surname as on your ID. It cannot be changed later.',
                helperMaxLines: 2,
                suffixIcon: nameLocked ? const Icon(Icons.lock_outline) : null,
                border: const OutlineInputBorder(),
              ),
            ),
            if (!nameLocked) EnglishName(name),
            if (emailController.text.isNotEmpty) ...[
              const SizedBox(height: 12),
              TextField(
                controller: emailController,
                readOnly: true,
                decoration: const InputDecoration(labelText: 'Email (used to sign in)',
                  border: OutlineInputBorder(), suffixIcon: Icon(Icons.lock_outline)),
              ),
            ],
            _heading('Contact'),
            PhoneBox(controller: phone, label: 'Telephone number *', onChanged: (_) => setState(() {}),
              hint: 'Riders use this number to reach you. You can change it at any time.'),
            // Saved places are for sending parcels; riders and Dispatch do not need them.
            // The usual way to pay is chosen first when booking (customers only).
            if (!setup && !DispatchServer.staffOnly) ...[
              _heading('Payment'),
              const PaymentDefaultTile(),
            ],
            _heading('Language'),
            const LanguageChoice(),
            if (!DispatchServer.staffOnly) _heading('Saved places'),
            if (DispatchServer.staffOnly) const SizedBox.shrink()
            else if (setup) ...[
              Row(children: [
                Expanded(child: OutlinedButton.icon(
                  icon: Icon(homeSaved ? Icons.check_circle_outline : Icons.home_outlined),
                  label: Text(homeSaved ? 'Home address saved – change' : 'Add my home address'),
                  onPressed: _addHome,
                )),
                const InfoButton('Optional: save your home address to choose it with one tap when booking.', title: 'Home address'),
              ]),
            ] else
              const SavedPlacesSection(),
            if (setup) ...[
              const SizedBox(height: 16),
              _agree('I have read and agree to the terms of service.', 'Read the terms of service', 'terms.html',
                termsAccepted, (v) => setState(() => termsAccepted = v)),
              const SizedBox(height: 8),
              _agree('I have read and agree to the privacy policy.', 'Read the privacy policy', 'privacy.html',
                privacyAccepted, (v) => setState(() => privacyAccepted = v)),
            ],
            if (error != null) Padding(padding: const EdgeInsets.only(top: 12),
              child: Text(error!, style: TextStyle(color: Theme.of(context).colorScheme.error))),
            const SizedBox(height: 16),
            FilledButton(onPressed: saving ? null : _save,
              child: Text(saving ? 'Saving…' : setup ? 'Save and continue' : 'Save changes')),
            // Ask what to offer next (instead of "coming soon" buttons).
            if (!setup && !DispatchServer.staffOnly) const NextServicesCard(),
            if (!setup) ...[
              _heading('Account'),
              if (profile?.deletionRequested ?? false)
                const Text('You have asked for your account to be deleted. SmileYobu will contact you.')
              else
                OutlinedButton.icon(
                  icon: const Icon(Icons.person_remove_outlined),
                  label: const Text('Request account deletion'),
                  onPressed: _requestDeletion,
                ),
              const LegalLinks(footer: true),
              const Center(child: VersionLine(check: true)),
            ],
            if (setup) TextButton(onPressed: _signOut, child: const Text('Not you? Sign out')),
          ]);
    return PopScope(
      canPop: !setup,
      child: Scaffold(
        appBar: AppBar(
          title: Text(setup ? 'Complete your profile' : 'My profile'),
          automaticallyImplyLeading: !setup && !widget.embedded,
        ),
        body: body,
      ),
    );
  }
}
