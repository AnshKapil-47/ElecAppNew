import 'package:flutter/material.dart';

import '../models/voter.dart';
import '../services/app_services.dart';
import '../services/mobile_numbers.dart';
import '../widgets/formatters.dart';
import '../widgets/voter_tile.dart';
import '../widgets/whatsapp_action.dart';
import 'slip_screen.dart';
import 'voter_detail_screen.dart';

/// Everyone with the same family id as [voter], in data order. Large households
/// (a hostel with hundreds of people) load 50 at a time.
class FamilyScreen extends StatefulWidget {
  const FamilyScreen({super.key, required this.voter, this.pageSize = 50});

  /// The voter the user came from (highlighted in the list).
  final Voter voter;
  final int pageSize;

  @override
  State<FamilyScreen> createState() => _FamilyScreenState();
}

class _FamilyScreenState extends State<FamilyScreen> {
  final _members = <Voter>[];
  final _scroll = ScrollController();
  Map<int, MobileInfo> _mobiles = const {};
  int _total = 0;
  bool _loading = true;
  bool _loadingMore = false;
  Object? _error;
  int? _sendingRow;
  bool _started = false;

  String get _familyId {
    final fam = AppScope.of(context).repository.familyColumn;
    return fam == null ? '' : widget.voter.text(fam);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    _scroll.addListener(() {
      if (_scroll.position.extentAfter < 500) _loadMore();
    });
    _first();
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _first() async {
    final repo = AppScope.of(context).repository;
    try {
      final id = _familyId;
      if (id.isEmpty) {
        _members.add(widget.voter);
        _total = 1;
      } else {
        _total = await repo.familyCount(id);
        _members.addAll(await repo.familyPage(id, limit: widget.pageSize));
        if (_members.isEmpty) {
          _members.add(widget.voter);
          _total = 1;
        }
      }
      if (mounted) setState(() => _loading = false);
      _loadMobiles(_members);
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = e;
          _loading = false;
        });
      }
    }
  }

  Future<void> _loadMore() async {
    if (_loading || _loadingMore || _members.length >= _total) return;
    setState(() => _loadingMore = true);
    try {
      final page = await AppScope.of(context)
          .repository
          .familyPage(_familyId, limit: widget.pageSize, offset: _members.length);
      if (!mounted) return;
      setState(() {
        _members.addAll(page);
        if (page.isEmpty) _total = _members.length;
        _loadingMore = false;
      });
      _loadMobiles(page);
    } catch (_) {
      if (mounted) setState(() => _loadingMore = false);
    }
  }

  Future<void> _loadMobiles(List<Voter> members) async {
    try {
      final m = await AppScope.of(context).mobiles.lookupAll(members);
      if (mounted) setState(() => _mobiles = {..._mobiles, ...m});
    } catch (_) {
      // numbers are an extra: the list works without them
    }
  }

  Future<void> _whatsApp(Voter v, String number) async {
    if (_sendingRow != null) return;
    setState(() => _sendingRow = v.rowId);
    try {
      await sendWhatsAppSlip(context, v, number);
    } finally {
      if (mounted) setState(() => _sendingRow = null);
    }
  }

  /// The small WhatsApp button of a member that has a number.
  Widget? _whatsAppButton(Voter v) {
    final number = _mobiles[v.rowId]?.number;
    if (number == null) return null;
    final sending = _sendingRow == v.rowId;
    return IconButton(
      key: ValueKey('whatsapp-${v.rowId}'),
      tooltip: 'WhatsApp slip',
      visualDensity: VisualDensity.compact,
      onPressed: _sendingRow != null ? null : () => _whatsApp(v, number),
      icon: sending
          ? const SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(strokeWidth: 2, color: whatsAppGreen))
          : const Icon(Icons.chat, color: whatsAppGreen),
    );
  }

  /// All slips of the family (also the members not loaded yet).
  Future<void> _printAll() async {
    final repo = AppScope.of(context).repository;
    var all = List<Voter>.of(_members);
    if (_members.length < _total) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text('Print ${formatCount(_total)} slips?'),
          content: const Text('This is a very large family.'),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Cancel')),
            FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('Continue')),
          ],
        ),
      );
      if (ok != true || !mounted) return;
      all = await repo.familyMembers(_familyId);
      if (!mounted) return;
    }
    await Navigator.of(context).push(
        MaterialPageRoute<void>(builder: (_) => SlipScreen(voters: all)));
  }

  @override
  Widget build(BuildContext context) {
    final repo = AppScope.of(context).repository;
    final theme = Theme.of(context);
    Widget body;
    if (_error != null) {
      body = Center(
          child: Padding(
        padding: const EdgeInsets.all(24),
        child: Text('Could not load the family: $_error'),
      ));
    } else if (_loading) {
      body = const Center(child: CircularProgressIndicator());
    } else {
      final famCol = repo.familyColumn;
      final famLabel = famCol == null
          ? ''
          : repo.configOf(famCol)?.label ?? famCol;
      final famValue = famCol == null ? '' : widget.voter.text(famCol);
      body = Column(
        children: [
          Container(
            margin: const EdgeInsets.fromLTRB(12, 12, 12, 4),
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
            decoration: BoxDecoration(
              color: theme.colorScheme.primaryContainer,
              borderRadius: BorderRadius.circular(18),
            ),
            child: Row(
              children: [
                // member count badge
                Container(
                  key: const ValueKey('member-badge'),
                  constraints: const BoxConstraints(minWidth: 46),
                  height: 46,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: theme.colorScheme.primary,
                    borderRadius: BorderRadius.circular(23),
                  ),
                  child: Text(formatCount(_total),
                      style: TextStyle(
                          fontSize: 20,
                          fontWeight: FontWeight.w800,
                          color: theme.colorScheme.onPrimary)),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Text(
                    '${formatCount(_total)} ${_total == 1 ? 'member' : 'members'}'
                    '${famValue.isEmpty ? '' : ' · $famLabel: $famValue'}',
                    style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                        color: theme.colorScheme.onPrimaryContainer),
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: ListView.builder(
              controller: _scroll,
              padding: const EdgeInsets.only(top: 2, bottom: 8),
              itemCount: _members.length + (_members.length < _total ? 1 : 0),
              itemBuilder: (context, i) {
                if (i >= _members.length) {
                  return const Padding(
                    padding: EdgeInsets.all(16),
                    child: Center(
                        child: SizedBox(
                            width: 24,
                            height: 24,
                            child: CircularProgressIndicator(strokeWidth: 2))),
                  );
                }
                final v = _members[i];
                return VoterTile(
                  voter: v,
                  titleColumn: repo.titleColumn,
                  subtitleColumn: repo.subtitleColumn,
                  highlight: v.rowId == widget.voter.rowId,
                  trailing: _whatsAppButton(v),
                  onTap: () async {
                    await Navigator.of(context).push(MaterialPageRoute<void>(
                        builder: (_) => VoterDetailScreen(voter: v)));
                    // a number may have been added or changed there
                    if (mounted) _loadMobiles(_members);
                  },
                );
              },
            ),
          ),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
              child: FilledButton.icon(
                onPressed: _members.isEmpty ? null : _printAll,
                icon: const Icon(Icons.print),
                label: const Text('Print all slips'),
                style: FilledButton.styleFrom(
                    minimumSize: const Size.fromHeight(48)),
              ),
            ),
          ),
        ],
      );
    }
    return Scaffold(appBar: AppBar(title: const Text('Family')), body: body);
  }
}
