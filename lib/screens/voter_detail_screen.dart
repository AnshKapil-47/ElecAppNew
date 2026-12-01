import 'package:flutter/material.dart';

import '../models/voter.dart';
import '../services/app_services.dart';
import '../services/mobile_numbers.dart';
import '../widgets/branding.dart';
import '../widgets/mobile_dialog.dart';
import '../widgets/voter_tile.dart';
import '../widgets/whatsapp_action.dart';
import '../services/voter_repository.dart';
import 'family_screen.dart';
import 'slip_screen.dart';

/// All `show_in_detail` fields of one voter, with Family and Print Slip buttons.
///
/// Nothing here can be selected or copied: voter data stays in the app.
class VoterDetailScreen extends StatefulWidget {
  const VoterDetailScreen({super.key, required this.voter});

  final Voter voter;

  @override
  State<VoterDetailScreen> createState() => _VoterDetailScreenState();
}

class _VoterDetailScreenState extends State<VoterDetailScreen> {
  MobileInfo _mobile = MobileInfo.none;
  bool _sending = false;
  bool _chatOpened = false;
  bool _started = false;

  Voter get voter => widget.voter;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    _loadMobile();
  }

  Future<void> _loadMobile() async {
    try {
      final mobiles = AppScope.of(context).mobiles;
      final info = await mobiles.lookup(voter);
      final opened = info.number != null && await mobiles.chatOpened(info.number!);
      if (mounted) {
        setState(() {
          _mobile = info;
          _chatOpened = opened;
        });
      }
    } catch (_) {
      // numbers are an extra: the page works without them
    }
  }

  Future<void> _editMobile() async {
    final mobiles = AppScope.of(context).mobiles;
    final edit = await showMobileDialog(context,
        initial: _mobile.number,
        canRemove: _mobile.added,
        overridesData: _mobile.inData);
    if (edit == null || !mounted) return;
    try {
      final info = switch (edit) {
        MobileSave(:final number) => await mobiles.save(voter, number),
        MobileRemove() => await mobiles.remove(voter),
      };
      final opened = info.number != null && await mobiles.chatOpened(info.number!);
      if (mounted) {
        setState(() {
          _mobile = info;
          _chatOpened = opened;
        });
      }
    } catch (e) {
      debugPrint('Saving the mobile number failed: $e');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Could not save the mobile number.')));
      }
    }
  }

  Future<void> _afterSend() async {
    // The chat may just have been marked as opened.
    final n = _mobile.number;
    if (n == null) return;
    final opened = await AppScope.of(context).mobiles.chatOpened(n);
    if (mounted) setState(() => _chatOpened = opened);
  }

  Future<void> _whatsApp() async {
    final number = _mobile.number;
    if (number == null || _sending) return;
    setState(() => _sending = true);
    try {
      await sendWhatsAppSlip(context, voter, number);
      if (mounted) await _afterSend();
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Future<void> _whatsAppImage() async {
    final number = _mobile.number;
    if (number == null || _sending) return;
    setState(() => _sending = true);
    try {
      await sendWhatsAppSlipImage(context, voter, number);
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final repo = AppScope.of(context).repository;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final title = repo.titleColumn == null ? '' : voter.text(repo.titleColumn!);
    final subtitle =
        repo.subtitleColumn == null ? '' : voter.text(repo.subtitleColumn!).trim();
    final voterId = voter.text('voter_id').trim();
    final ageGender = ageGenderText(voter);
    final familyColumn = repo.familyColumn;
    final hasFamily = familyColumn != null && voter.text(familyColumn).isNotEmpty;
    final groups = detailGroups(repo, voter);
    final mobiles = AppScope.of(context).mobiles;

    return Scaffold(
      appBar: AppBar(title: const Text('Voter details')),
      body: Column(
        children: [
          Expanded(
            child: ListView(
              padding: const EdgeInsets.all(14),
              children: [
                if (title.isNotEmpty)
                  Container(
                    padding: const EdgeInsets.all(18),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(20),
                      gradient: LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: [scheme.primary, scheme.primary.withValues(alpha: 0.78)],
                      ),
                    ),
                    child: Row(
                      children: [
                        CircleAvatar(
                          radius: 30,
                          backgroundColor: scheme.onPrimary,
                          child: Text(initialOf(title),
                              style: TextStyle(
                                  fontSize: 28,
                                  fontWeight: FontWeight.w700,
                                  color: scheme.primary)),
                        ),
                        const SizedBox(width: 16),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(title,
                                  style: theme.textTheme.headlineSmall?.copyWith(
                                      fontWeight: FontWeight.bold,
                                      color: scheme.onPrimary)),
                              if (subtitle.isNotEmpty)
                                Text(subtitle,
                                    style: theme.textTheme.titleSmall?.copyWith(
                                        color: scheme.onPrimary.withValues(alpha: 0.9),
                                        letterSpacing: 0.3)),
                              if (voterId.isNotEmpty) ...[
                                const SizedBox(height: 10),
                                Row(children: [
                                  VoterIdBadge(voterId, large: true),
                                  const Spacer(),
                                  if (ageGender.isNotEmpty)
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                          horizontal: 10, vertical: 5),
                                      decoration: BoxDecoration(
                                        color: Colors.white,
                                        borderRadius: BorderRadius.circular(12),
                                      ),
                                      child: Text(ageGender,
                                          style: TextStyle(
                                              fontWeight: FontWeight.w800,
                                              color: genderColor(voter))),
                                    ),
                                ]),
                              ],
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                for (final g in groups) ...[
                  const SizedBox(height: 12),
                  _GroupCard(group: g),
                ],
                if (groups.isEmpty)
                  const Padding(
                    padding: EdgeInsets.all(16),
                    child: Text('No fields are set to show here.'),
                  ),
                const SizedBox(height: 10),
                _MobileCard(
                  info: _mobile,
                  chatOpened: _chatOpened,
                  canEdit: mobiles.canEdit,
                  onEdit: _editMobile,
                ),
              ],
            ),
          ),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 8, 14, 12),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      if (hasFamily) ...[
                        Expanded(
                          child: FilledButton.tonalIcon(
                            key: const ValueKey('detail-family'),
                            onPressed: () => Navigator.of(context).push(
                                MaterialPageRoute<void>(
                                    builder: (_) => FamilyScreen(voter: voter))),
                            icon: const Icon(Icons.family_restroom),
                            label: const Text('Family'),
                            style: FilledButton.styleFrom(
                                foregroundColor: actionFamilyColor,
                                backgroundColor:
                                    actionFamilyColor.withValues(alpha: 0.12),
                                minimumSize: const Size.fromHeight(52)),
                          ),
                        ),
                        const SizedBox(width: 12),
                      ],
                      Expanded(
                        child: FilledButton.icon(
                          onPressed: () => Navigator.of(context).push(
                              MaterialPageRoute<void>(
                                  builder: (_) => SlipScreen(voters: [voter]))),
                          icon: const Icon(Icons.print),
                          label: const Text('Print Slip'),
                          style: FilledButton.styleFrom(
                              backgroundColor: actionPrintColor,
                              foregroundColor: Colors.white,
                              minimumSize: const Size.fromHeight(52)),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      key: const ValueKey('whatsapp-slip'),
                      onPressed:
                          _mobile.hasNumber && !_sending ? _whatsApp : null,
                      icon: _sending
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(
                                  strokeWidth: 2, color: Colors.white))
                          : const Icon(Icons.chat),
                      label: const Text('WhatsApp Slip'),
                      style: FilledButton.styleFrom(
                          backgroundColor: whatsAppGreen,
                          foregroundColor: Colors.white,
                          disabledBackgroundColor:
                              whatsAppGreen.withValues(alpha: 0.25),
                          minimumSize: const Size.fromHeight(52)),
                    ),
                  ),
                  if (_mobile.hasNumber)
                    TextButton.icon(
                      key: const ValueKey('whatsapp-image'),
                      onPressed: _sending ? null : _whatsAppImage,
                      icon: const Icon(Icons.image_outlined, size: 18),
                      label: const Text('Send slip image again'),
                    ),
                  if (!_mobile.hasNumber)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Text('Add mobile number first',
                          key: const ValueKey('whatsapp-hint'),
                          style: theme.textTheme.bodySmall
                              ?.copyWith(color: scheme.onSurfaceVariant)),
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// The mobile number row: the number with an edit icon (and an "added" marker for
/// numbers added on this device), or an "Add mobile number" button.
class _MobileCard extends StatelessWidget {
  const _MobileCard(
      {required this.info,
      required this.canEdit,
      required this.onEdit,
      required this.chatOpened});
  final MobileInfo info;
  final bool chatOpened;
  final bool canEdit;
  final VoidCallback onEdit;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Card(
      clipBehavior: Clip.antiAlias,
      color: Colors.white,
      child: Container(
        decoration: const BoxDecoration(
            border: Border(left: BorderSide(color: whatsAppGreen, width: 5))),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: Row(
          key: const ValueKey('mobile-row'),
          children: [
            Expanded(
              flex: 3,
              child: Text('Mobile',
                  style: theme.textTheme.bodyMedium
                      ?.copyWith(color: scheme.onSurfaceVariant)),
            ),
            const SizedBox(width: 12),
            Expanded(
              flex: 8,
              child: info.hasNumber
                  ? Row(
                      children: [
                        Flexible(
                          child: Text('+91 ${info.number}',
                              key: const ValueKey('mobile-number'),
                              style: theme.textTheme.bodyLarge
                                  ?.copyWith(fontWeight: FontWeight.w600)),
                        ),
                        if (info.added) ...[
                          const SizedBox(width: 8),
                          Container(
                            key: const ValueKey('mobile-added'),
                            padding: const EdgeInsets.symmetric(
                                horizontal: 7, vertical: 2),
                            decoration: BoxDecoration(
                              color: scheme.primaryContainer,
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Text('added',
                                style: theme.textTheme.labelSmall?.copyWith(
                                    color: scheme.onPrimaryContainer,
                                    fontWeight: FontWeight.w700)),
                          ),
                        ],
                        if (chatOpened) ...[
                          const SizedBox(width: 8),
                          Tooltip(
                            message: 'WhatsApp chat opened',
                            child: Icon(Icons.chat,
                                key: const ValueKey('chat-opened'),
                                size: 16,
                                color: whatsAppGreen),
                          ),
                        ],
                        if (canEdit)
                          IconButton(
                            key: const ValueKey('mobile-edit'),
                            tooltip: 'Edit mobile number',
                            icon: const Icon(Icons.edit, size: 20),
                            visualDensity: VisualDensity.compact,
                            onPressed: onEdit,
                          ),
                      ],
                    )
                  : (canEdit
                      ? Align(
                          alignment: Alignment.centerLeft,
                          child: OutlinedButton.icon(
                            key: const ValueKey('mobile-add'),
                            onPressed: onEdit,
                            icon: const Icon(Icons.add_call, size: 18),
                            label: const Text('Add mobile number'),
                          ),
                        )
                      : Text('—', style: theme.textTheme.bodyLarge)),
            ),
          ],
        ),
      ),
    );
  }
}

/// One titled card of the detail screen.
class DetailGroup {
  const DetailGroup(this.title, this.rows);
  final String title;
  final List<(String label, String value)> rows;
}

String _both(String hi, String en) {
  hi = hi.trim();
  en = en.trim();
  if (hi.isEmpty) return en;
  return en.isEmpty || en == hi ? hi : '$hi ($en)';
}

String _slash(String hi, String en) {
  hi = hi.trim();
  en = en.trim();
  if (hi.isEmpty) return en;
  return en.isEmpty || en == hi ? hi : '$hi / $en';
}

/// The detail screen's groups (Voter, Address, Booth). Empty values are left
/// out, and so are fields whose `app_config` row has show_in_detail = 0.
List<DetailGroup> detailGroups(VoterRepository repo, Voter v) {
  String label(String column) => repo.configOf(column)?.label ?? column;
  bool shown(String column) => repo.inDetail(column);
  final used = <String>{};

  List<(String, String)> plain(List<String> columns) {
    final out = <(String, String)>[];
    for (final c in columns) {
      used.add(c);
      final value = v.text(c).trim();
      if (shown(c) && value.isNotEmpty) out.add((label(c), value));
    }
    return out;
  }

  final voter = <(String, String)>[];
  used.addAll(['name_hi', 'name_en']);
  if (shown('name_hi') || shown('name_en')) {
    final n = _both(v.text('name_hi'), v.text('name_en'));
    if (n.isNotEmpty) voter.add((label('name_hi'), n));
  }
  used.addAll(['relation_type', 'relation_type_en', 'relative_name_hi', 'relative_name_en']);
  if (shown('relation_type') || shown('relative_name_hi')) {
    final rel = _slash(v.text('relation_type'), v.text('relation_type_en'));
    final who = _both(v.text('relative_name_hi'), v.text('relative_name_en'));
    final text = [rel, who].where((e) => e.isNotEmpty).join(' : ');
    if (text.isNotEmpty) voter.add((label('relation_type'), text));
  }
  voter.addAll(plain(['age']));
  used.addAll(['gender', 'gender_en']);
  if (shown('gender') || shown('gender_en')) {
    final g = _slash(v.text('gender'), v.text('gender_en'));
    if (g.isNotEmpty) voter.add((label('gender'), g));
  }
  voter.addAll(plain(['voter_id']));

  final address = plain(
      ['house_no', 'section', 'town', 'police_station', 'tehsil', 'district', 'pin_code']);

  final booth = plain(['ward_no', 'part_no', 'serial_no']);
  used.addAll(['ps_no', 'polling_station']);
  if (shown('ps_no') || shown('polling_station')) {
    final b = [v.text('ps_no').trim(), v.text('polling_station').trim()]
        .where((e) => e.isNotEmpty)
        .join(' — ');
    if (b.isNotEmpty) booth.add((label('polling_station'), b));
  }

  // Columns a later file adds are still shown (never the family id, the mobile
  // number - it has its own row - or an internal id).
  used.addAll(['id', 'family_id', repo.mobileColumn ?? 'mobile']);
  final other = plain([
    for (final c in repo.detailColumns)
      if (!used.contains(c.columnName)) c.columnName
  ]);

  return [
    if (voter.isNotEmpty) DetailGroup('मतदाता / Voter', voter),
    if (address.isNotEmpty) DetailGroup('पता / Address', address),
    if (booth.isNotEmpty) DetailGroup('मतदान केंद्र / Booth', booth),
    if (other.isNotEmpty) DetailGroup('Other', other),
  ];
}

/// Each section has its own accent: voter = theme colour, address = teal,
/// booth = orange, other = grey.
Color _accentOf(String title, ColorScheme scheme) {
  if (title.contains('Voter')) return scheme.primary;
  if (title.contains('Address')) return const Color(0xFF00796B);
  if (title.contains('Booth')) return const Color(0xFFE65100);
  return const Color(0xFF546E7A);
}

class _GroupCard extends StatelessWidget {
  const _GroupCard({required this.group});
  final DetailGroup group;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final accent = _accentOf(group.title, scheme);
    final tint = Color.alphaBlend(accent.withValues(alpha: 0.14), Colors.white);
    return Card(
      key: ValueKey('group-${group.title}'),
      clipBehavior: Clip.antiAlias,
      color: Colors.white,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: double.infinity,
            decoration: BoxDecoration(
              color: tint,
              border: Border(left: BorderSide(color: accent, width: 5)),
            ),
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Text(group.title,
                style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w800, color: readableOn(accent, tint))),
          ),
          for (final (i, r) in group.rows.indexed) ...[
            if (i > 0) Divider(height: 1, color: scheme.outlineVariant),
            _DetailRow(label: r.$1, value: r.$2, shaded: i.isOdd, accent: accent),
          ],
        ],
      ),
    );
  }
}

class _DetailRow extends StatelessWidget {
  const _DetailRow(
      {required this.label,
      required this.value,
      required this.shaded,
      required this.accent});
  final Color accent;
  final String label;
  final String value;
  final bool shaded;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      color: shaded
          ? accent.withValues(alpha: 0.06)
          : null,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            flex: 4,
            child: Text(label,
                style: theme.textTheme.bodyMedium
                    ?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
          ),
          const SizedBox(width: 12),
          Expanded(
            flex: 6,
            // Plain Text, not SelectableText: no long-press selection or copy.
            child: Text(
              value.isEmpty ? '—' : value,
              style: theme.textTheme.bodyLarge
                  ?.copyWith(fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ),
    );
  }
}
