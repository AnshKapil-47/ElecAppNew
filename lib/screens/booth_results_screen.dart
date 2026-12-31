import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show Clipboard;

import '../l10n/app_text.dart';
import '../services/app_services.dart';
import '../services/booths.dart';
import '../services/mobile_numbers.dart';
import '../services/vote_report.dart';
import '../services/voted_marks.dart';
import '../widgets/formatters.dart';
import '../widgets/voted_button.dart' show votedGreen;

/// "1 Jan 2027, 14:05" (phone time).
String formatDateTime(int ms) {
  const months = [
    'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', //
    'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'
  ];
  final d = DateTime.fromMillisecondsSinceEpoch(ms);
  String two(int n) => n.toString().padLeft(2, '0');
  return '${d.day} ${months[d.month - 1]} ${d.year}, ${two(d.hour)}:${two(d.minute)}';
}

/// "12.5%"; never "0%" when somebody is marked or "100%" when somebody is missing.
String formatShare(int marked, int total) {
  if (total <= 0 || marked <= 0) return '0%';
  if (marked >= total) return '100%';
  return '${(marked * 100 / total).clamp(0.1, 99.9).toStringAsFixed(1)}%';
}

/// Voters marked as voted, booth by booth: this phone's marks and the reports of the other phones.
class BoothResultsScreen extends StatefulWidget {
  const BoothResultsScreen({super.key});

  @override
  State<BoothResultsScreen> createState() => _BoothResultsScreenState();
}

class _BoothResultsScreenState extends State<BoothResultsScreen> {
  VotedMarks? _marks;
  ({BoothIndex index, List<int> perBooth, int total})? _results;
  bool _failed = false;
  bool _mostFirst = false;
  bool _busy = false;
  int _run = 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_marks != null) return;
    _marks = AppScope.of(context).voted..addListener(_load);
    _load();
  }

  @override
  void dispose() {
    _marks?.removeListener(_load);
    super.dispose();
  }

  Future<void> _load() async {
    final run = ++_run;
    try {
      final r = await _marks!.results();
      if (mounted && run == _run) {
        setState(() {
          _results = r;
          _failed = false;
        });
      }
    } catch (e) {
      if (kDebugMode) debugPrint('Booth results failed: $e');
      if (mounted && run == _run) setState(() => _failed = true);
    }
  }

  void _say(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _explain(String title, String text) => showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          key: const ValueKey('report-message'),
          title: Text(title),
          content: Text(text),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx), child: const Text('OK'))
          ],
        ),
      );

  /// One job at a time; a refused report is explained in a dialog.
  Future<void> _do(String failure, Future<void> Function() job) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await job();
    } on ReportException catch (e) {
      if (mounted) await _explain(failure, e.message);
    } catch (e) {
      if (kDebugMode) debugPrint('$failure: $e');
      if (mounted) await _explain(failure, 'Something went wrong. Please try again.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Asks for the worker's name; null = cancelled.
  Future<String?> _askName(String? old) {
    var text = old ?? '';
    return showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, set) => AlertDialog(
          title: const Text('Your name'),
          content: TextFormField(
            key: const ValueKey('worker-name'),
            initialValue: text,
            autofocus: true,
            maxLength: 40,
            textCapitalization: TextCapitalization.words,
            decoration: const InputDecoration(
                labelText: 'Name', helperText: 'Shown with your report'),
            onChanged: (v) => set(() => text = v),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
            FilledButton(
                key: const ValueKey('worker-name-ok'),
                onPressed: text.trim().isEmpty
                    ? null
                    : () => Navigator.pop(ctx, text.trim()),
                child: const Text('Save')),
          ],
        ),
      ),
    );
  }

  Future<void> _send() => _do('Could not make the report', () async {
        final marks = _marks!;
        final output = AppScope.of(context).slipOutput;
        if ((await marks.workerName() ?? '').isEmpty) {
          if (!mounted) return;
          final name = await _askName(null);
          if (name == null) return;
          await marks.setWorkerName(name);
        }
        await output.shareText(await marks.myReport());
      });

  Future<void> _changeName() => _do('Could not save the name', () async {
        final old = await _marks!.workerName();
        if (!mounted) return;
        final name = await _askName(old);
        if (name == null) return;
        await _marks!.setWorkerName(name);
        _say('Your reports are sent as "$name".');
      });

  Future<void> _add() => _do('Report not added', () async {
        final text = (await Clipboard.getData(Clipboard.kTextPlain))?.text ?? '';
        final (:report, :replaced) = await _marks!.addReport(text);
        final n = formatCount(report.count);
        _say(replaced
            ? 'Report from ${report.name} updated: $n marked.'
            : 'Report from ${report.name} added: $n marked.');
      });

  Future<void> _remove(PhoneReport r) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Remove the report from ${r.name}?'),
        content: const Text('Its marks are no longer counted on this phone.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(
              key: const ValueKey('remove-report-yes'),
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Remove')),
        ],
      ),
    );
    if (ok == true) {
      await _do('Could not remove the report', () => _marks!.removeReport(r));
    }
  }

  @override
  Widget build(BuildContext context) {
    final r = _results;
    return Scaffold(
      appBar: AppBar(
        title: Text('${tr.boothResults} / Booth results'),
        actions: [
          PopupMenuButton<int>(
            onSelected: (_) => _changeName(),
            itemBuilder: (_) =>
                const [PopupMenuItem(value: 1, child: Text('Change my name'))],
          ),
        ],
      ),
      body: SafeArea(
        child: r == null
            ? Center(
                child: _failed
                    ? Column(mainAxisSize: MainAxisSize.min, children: [
                        const Text('The booths could not be counted.'),
                        TextButton(onPressed: _load, child: const Text('Try again')),
                      ])
                    : const CircularProgressIndicator())
            : _content(context, r.index, r.perBooth, r.total),
      ),
    );
  }

  Widget _content(BuildContext context, BoothIndex index, List<int> perBooth, int total) {
    final booths = index.booths;
    final order = [for (var i = 0; i < booths.length; i++) i];
    int byNumber(int a, int b) =>
        (booths[a].number ?? 1 << 40).compareTo(booths[b].number ?? 1 << 40);
    order.sort((a, b) {
      final d = _mostFirst ? perBooth[b].compareTo(perBooth[a]) : 0;
      return d != 0 ? d : byNumber(a, b);
    });
    final voters = booths.fold(0, (n, b) => n + b.total);
    return CustomScrollView(
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(14, 14, 14, 0),
          sliver: SliverList.list(children: [
            _summary(context, total, voters),
            const SizedBox(height: 12),
            _reportButtons(),
            _phones(context),
            const SizedBox(height: 14),
            SegmentedButton<bool>(
              key: const ValueKey('booth-sort'),
              showSelectedIcon: false,
              segments: const [
                ButtonSegment(value: false, label: Text('Booth number')),
                ButtonSegment(value: true, label: Text('Most votes')),
              ],
              selected: {_mostFirst},
              onSelectionChanged: (v) => setState(() => _mostFirst = v.first),
            ),
            const SizedBox(height: 10),
          ]),
        ),
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(14, 0, 14, 20),
          sliver: SliverList.builder(
            itemCount: order.length,
            itemBuilder: (context, i) =>
                _BoothRow(booth: booths[order[i]], marked: perBooth[order[i]]),
          ),
        ),
      ],
    );
  }

  Widget _summary(BuildContext context, int total, int voters) {
    final text = Theme.of(context).textTheme;
    return _Panel(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('${tr.voted} / Voted', style: text.titleSmall),
        Text(formatCount(total),
            key: const ValueKey('voted-total'),
            style: text.displaySmall?.copyWith(fontWeight: FontWeight.w800)),
        Text('of ${formatCount(voters)} voters (${formatShare(total, voters)})'),
        const SizedBox(height: 8),
        _ShareBar(marked: total, total: voters),
        const SizedBox(height: 10),
        Text("${tr.ownCount}\nWorkers' own count, not an official result.",
            key: const ValueKey('own-count'), style: text.bodySmall),
      ]),
    );
  }

  Widget _reportButtons() => Row(children: [
        Expanded(
          child: FilledButton.icon(
            key: const ValueKey('send-report'),
            onPressed: _busy || !_marks!.ready ? null : _send,
            icon: const Icon(Icons.send, size: 18),
            label: const Text('Send my report', textAlign: TextAlign.center),
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: OutlinedButton.icon(
            key: const ValueKey('add-report'),
            onPressed: _busy || !_marks!.ready ? null : _add,
            icon: const Icon(Icons.content_paste, size: 18),
            label: const Text('Add a report', textAlign: TextAlign.center),
          ),
        ),
      ]);

  Widget _phones(BuildContext context) {
    final marks = _marks!;
    final small = Theme.of(context).textTheme.bodySmall;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Padding(
        padding: const EdgeInsets.only(top: 6, bottom: 6),
        child: Text(
            'To add a report: copy the WhatsApp message of the worker, then tap "Add a report".',
            style: small),
      ),
      _Panel(
        padding: const EdgeInsets.fromLTRB(14, 4, 4, 4),
        child: Column(children: [
          _PhoneRow(
              name: 'This phone', detail: '${formatCount(marks.count)} marked'),
          for (final r in marks.reports) ...[
            const Divider(height: 1),
            _PhoneRow(
              key: ValueKey('phone-${r.phoneId}'),
              name: r.name,
              detail: '${formatCount(r.count)} marked • ${formatDateTime(r.createdAt)}',
              warning: marks.isCurrent(r)
                  ? null
                  : 'Not counted: made with an older version of the voter data. '
                      'Ask for a new report.',
              onRemove: _busy ? null : () => _remove(r),
              removable: true,
            ),
          ],
        ]),
      ),
    ]);
  }
}

class _Panel extends StatelessWidget {
  const _Panel({required this.child, this.padding = const EdgeInsets.all(14)});
  final Widget child;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) => Material(
        color: Colors.white,
        elevation: 1,
        shadowColor: Colors.black38,
        surfaceTintColor: Colors.transparent,
        borderRadius: BorderRadius.circular(14),
        child: Padding(
            padding: padding, child: SizedBox(width: double.infinity, child: child)),
      );
}

class _PhoneRow extends StatelessWidget {
  const _PhoneRow(
      {super.key,
      required this.name,
      required this.detail,
      this.warning,
      this.onRemove,
      this.removable = false});
  final String name;
  final String detail;
  final String? warning;
  final VoidCallback? onRemove;
  final bool removable;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 48),
      child: Row(children: [
        const Icon(Icons.smartphone, size: 20),
        const SizedBox(width: 10),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(name, style: const TextStyle(fontWeight: FontWeight.w700)),
            Text(detail, style: theme.textTheme.bodySmall),
            if (warning != null)
              Text(warning!,
                  style: theme.textTheme.bodySmall
                      ?.copyWith(color: theme.colorScheme.error)),
          ]),
        ),
        if (removable)
          IconButton(
              tooltip: 'Remove',
              onPressed: onRemove,
              icon: const Icon(Icons.delete_outline)),
      ]),
    );
  }
}

/// How much of the whole: one green bar on a pale green track.
class _ShareBar extends StatelessWidget {
  const _ShareBar({required this.marked, required this.total});
  final int marked;
  final int total;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
        child: LinearProgressIndicator(
          value: total <= 0 ? 0 : (marked / total).clamp(0.0, 1.0),
          minHeight: 8,
          color: votedGreen,
          backgroundColor: const Color(0xFFDDEBDD),
          borderRadius: BorderRadius.circular(4),
        ),
      );
}

class _BoothRow extends StatelessWidget {
  const _BoothRow({required this.booth, required this.marked});
  final Booth booth;
  final int marked;

  @override
  Widget build(BuildContext context) {
    final name = booth.name;
    return Padding(
      key: ValueKey('booth-${booth.number}'),
      padding: const EdgeInsets.only(bottom: 8),
      child: _Panel(
        padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(
              booth.number == null
                  ? (name.isEmpty ? 'No booth number' : name)
                  : '${booth.number}${name.isEmpty ? '' : ' — $name'}',
              style: const TextStyle(fontWeight: FontWeight.w700)),
          const SizedBox(height: 4),
          Row(children: [
            Expanded(
                child: Text('${formatCount(marked)} / ${formatCount(booth.total)}')),
            Text(formatShare(marked, booth.total),
                style: const TextStyle(fontWeight: FontWeight.w700)),
          ]),
          const SizedBox(height: 6),
          _ShareBar(marked: marked, total: booth.total),
        ]),
      ),
    );
  }
}
