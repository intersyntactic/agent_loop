// Proves which exit code each way the loop fails ends with, so the service
// manager restarts only a write whose fate is unknown.
import 'package:is_agent_loop_service/is_agent_loop_service.dart';
import 'package:is_content_id/is_content_id.dart' show ObjectId;
import 'package:is_logbook_client/is_logbook_client.dart'
    show
        ReadBroken,
        ReadFailed,
        ReadRefused,
        ReadUnreachable,
        ReadUnreadableEntry,
        Unreadable;
import 'package:is_trajectory_os_user_vocabulary/is_trajectory_os_user_vocabulary.dart'
    show LoopUser;
import 'package:is_node_vocabulary/is_node_vocabulary.dart' show EntryId;
import 'package:test/test.dart';

void main() {
  final tip = ObjectId.parse('ab' * 32)!;

  final cases = <String, (Object, LoopExit)>{
    'a feed that ended': (const FeedEnded('the history'), LoopExit.unavailable),
    'no trajectory assigned': (
      NoTrajectoryAssigned(LoopUser.parse('acme-loop-1')!),
      LoopExit.unavailable,
    ),
    'a process user that is not a loop user': (
      const NotALoopUser('nick'),
      LoopExit.config,
    ),
    'an unreachable read socket': (
      const ReadUnreachable('socket: gone'),
      LoopExit.unavailable,
    ),
    'a read the service refused': (
      const ReadRefused('not a reader'),
      LoopExit.config,
    ),
    'a read that does not check': (
      const ReadBroken('bad frame'),
      LoopExit.software,
    ),
    'a read the service accepted but failed at': (
      const ReadFailed('the read could not be recorded'),
      LoopExit.unavailable,
    ),
    'an entry the logbook holds but cannot read': (
      ReadUnreadableEntry(tip, Unreadable.corrupt),
      LoopExit.software,
    ),
    'a write of unknown fate': (
      const LogbookWriteUncertain('closed before answering'),
      LoopExit.tempFail,
    ),
    'a write the service refused': (
      const LogbookWriteRefused('kind not allowed'),
      LoopExit.config,
    ),
    "a write after another writer moved the loop's chain": (
      LogbookWriteRefused('not the tip', tip: tip),
      LoopExit.software,
    ),
    "an outcome of the loop's own proposal that does not read": (
      OutcomeUnreadable(
        EntryId.parse('cd' * 32)!,
        const FormatException('kind is not one of ran, nothingRan'),
      ),
      LoopExit.tempFail,
    ),
    'an unreadable history': (
      const FormatException('not a turn envelope'),
      LoopExit.software,
    ),
    'a broken assumption': (StateError('unresolved Action'), LoopExit.software),
  };

  for (final MapEntry(key: what, value: (error, ending)) in cases.entries) {
    test('$what ends ${ending.name} (${ending.code})', () {
      expect(LoopExit.forFailure(error), ending);
    });
  }

  group('the log says of the failure that ended the loop', () {
    const text = 'what a person wrote';

    test('only the type of one whose message may quote an entry', () {
      for (final (error, said) in [
        (const FormatException(text, text), 'FormatException'),
        (const ReadBroken('not an entry frame: $text'), 'ReadBroken'),
        (ArgumentError.value(text), 'ArgumentError'),
      ]) {
        expect(withoutQuotedText(error), said);
      }
    });

    test('which entry the logbook sent broken, and none of what it sent', () {
      final entry = 'ab' * 32;
      expect(
        withoutQuotedText(ReadBroken('entry $entry: its header is not $text')),
        'ReadBroken: entry $entry',
      );
    });

    test('which outcome did not read, and not why', () {
      final outcome = EntryId.parse('cd' * 32)!;
      expect(
        withoutQuotedText(
          OutcomeUnreadable(outcome, const FormatException(text)),
        ),
        allOf(contains(outcome.hex), isNot(contains(text))),
      );
    });

    test('the whole of one that only names entries, users or sockets', () {
      for (final error in [
        const FeedEnded('the history'),
        const EntryUnreadable('admission ab does not read'),
        const LogbookWriteRefused('not-owner'),
        const ReadUnreachable('socket: gone'),
      ]) {
        expect(withoutQuotedText(error), '$error');
      }
    });
  });

  test("each ending's code is its sysexits code", () {
    expect([for (final e in LoopExit.values) e.code], [64, 69, 70, 75, 78]);
  });
}
