import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter/material.dart';

import '../models/voter.dart';
import '../services/app_services.dart';
import '../services/voted_marks.dart';

/// The green of everything "Voted" (white text on it is readable).
const votedGreen = Color(0xFF2E7D32);

/// Marks or unmarks [voters]; a problem is shown as a message.
Future<void> _change(ScaffoldMessengerState messenger, Future<void> Function() job) async {
  try {
    await job();
  } catch (e) {
    if (kDebugMode) debugPrint('Saving the Voted mark failed: $e');
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(
          const SnackBar(content: Text('Could not save the "Voted" mark.')));
  }
}

/// "Mark as voted" (outlined) <-> "✓ Voted" (solid green) for one voter, or "Mark all as voted"
/// for several. Marking is one tap; removing a mark asks first.
class VotedButton extends StatelessWidget {
  const VotedButton({super.key, required this.voters, this.height = 40});

  final List<Voter> voters;
  final double height;

  Future<void> _tap(BuildContext context, VotedMarks marks, bool all) async {
    final messenger = ScaffoldMessenger.of(context);
    if (all) {
      final n = voters.length;
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          key: const ValueKey('unmark-voted'),
          title: Text(n == 1 ? 'Remove the "Voted" mark?' : 'Remove all $n "Voted" marks?'),
          content: Text(n == 1
              ? voters.first.names().first
              : 'All $n voters on this screen will be shown as not voted.'),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Cancel')),
            FilledButton(
                key: const ValueKey('unmark-yes'),
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('Remove')),
          ],
        ),
      );
      if (ok == true) await _change(messenger, () => marks.unmark(voters));
    } else {
      await _change(messenger, () => marks.mark(voters));
    }
  }

  @override
  Widget build(BuildContext context) {
    final marks = AppScope.of(context).voted;
    return ListenableBuilder(
      listenable: marks,
      builder: (context, _) {
        final n = voters.length;
        final marked = marks.countOf(voters);
        final all = n > 0 && marked == n;
        final text = switch ((n, all)) {
          (1, true) => '✓ Voted',
          (1, false) => 'Mark as voted',
          (_, true) => '✓ All $n voted',
          _ => 'Mark all as voted${marked == 0 ? '' : ' ($marked of $n marked)'}',
        };
        final onTap = marks.ready && n > 0 ? () => _tap(context, marks, all) : null;
        final shape = RoundedRectangleBorder(borderRadius: BorderRadius.circular(10));
        final size = Size.fromHeight(height);
        final label = Text(text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontWeight: FontWeight.w800));
        return all
            ? FilledButton(
                key: const ValueKey('voted-on'),
                onPressed: onTap,
                style: FilledButton.styleFrom(
                    backgroundColor: votedGreen,
                    foregroundColor: Colors.white,
                    disabledBackgroundColor: votedGreen,
                    disabledForegroundColor: Colors.white,
                    minimumSize: size,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    shape: shape),
                child: label)
            : OutlinedButton.icon(
                key: const ValueKey('voted-off'),
                onPressed: onTap,
                icon: const Icon(Icons.how_to_vote_outlined, size: 18),
                style: OutlinedButton.styleFrom(
                    backgroundColor: Colors.white,
                    foregroundColor: votedGreen,
                    iconColor: votedGreen,
                    side: const BorderSide(color: votedGreen, width: 1.3),
                    minimumSize: size,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    shape: shape),
                label: label);
      },
    );
  }
}

/// The one-tap "Mark voted" of the message after a successful print; null when everybody is marked
/// already. It keeps working when the slip screen has closed (the Print button of a card).
SnackBarAction? markVotedAction(
    ScaffoldMessengerState messenger, VotedMarks marks, List<Voter> voters) {
  if (!marks.ready || marks.countOf(voters) == voters.length) return null;
  return SnackBarAction(
    label: voters.length == 1 ? 'Mark voted' : 'Mark all voted',
    onPressed: () => _change(messenger, () => marks.mark(voters)),
  );
}
