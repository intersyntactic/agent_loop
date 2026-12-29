/// How the loop's process ends, as a sysexits code, so its service manager
/// restarts it only when a restart can help.
///
/// Only [tempFail] is worth restarting: the others either come back the
/// same way (a bug, a bad history, a refused permission) or belong to
/// trajectory_runner, which starts live loops again itself when it
/// returns.
library;

import 'package:is_logbook_client/is_logbook_client.dart'
    show
        ReadBroken,
        ReadFailed,
        ReadFailure,
        ReadRefused,
        ReadUnreachable,
        ReadUnreadableEntry;

import 'logbook_writer.dart';
import 'proposes_at_next_place.dart' show EntryUnreadable, OutcomeUnreadable;
import 'trajectory_chain.dart' show NoTrajectoryAssigned, NotALoopUser;

/// One way the loop's process ends, and the exit code it ends with.
enum LoopExit {
  /// The command line was wrong.
  usage(64),

  /// A logbook feed the loop follows ended or couldn't be reached, or
  /// no trajectory is assigned to this loop user: trajectory_runner's to
  /// restart, not the service manager's.
  unavailable(69),

  /// A bug, or a history the loop can't read: a restart replays the same
  /// history into the same failure.
  software(70),

  /// A logbook write whose fate is unknown: a restart reads the chain's
  /// tip again and carries on from what landed. Or an outcome of the
  /// loop's own proposal that doesn't read: a restart's replay reads it as
  /// that action having ended, and carries on.
  tempFail(75),

  /// The logbook refused what this loop user sent, or the process doesn't
  /// run as a loop user at all: a restart fails the same way.
  config(78);

  const LoopExit(this.code);

  /// The process's exit code.
  final int code;

  /// How a loop that failed with [error] ends.
  static LoopExit forFailure(Object error) => switch (error) {
    FeedEnded() || NoTrajectoryAssigned() => unavailable,
    ReadFailure() => switch (error) {
      ReadUnreachable() => unavailable,
      // The service failed at a read it had accepted, on its own side
      // (disk, I/O); that can clear once it recovers or restarts.
      ReadFailed() => unavailable,
      ReadRefused() => config,
      // An entry the service holds can't be read; it never skips one, so
      // every replay meets it again until a person repairs it.
      ReadUnreadableEntry() || ReadBroken() => software,
    },
    LogbookWriteUncertain() || OutcomeUnreadable() => tempFail,
    // A tip named means another writer moved this loop's own chain: two
    // loops on one trajectory, not a permission.
    LogbookWriteRefused(tip: _?) => software,
    LogbookWriteRefused() || NotALoopUser() => config,
    _ => software,
  };
}

/// What the program's log says of [error], a failure that ended it: the whole
/// of one whose message only names entries, users and sockets. Any other goes
/// as its type, since a message can quote the value it refuses, and that can
/// be text from an entry.
String withoutQuotedText(Object error) => switch (error) {
  FeedEnded() ||
  NoTrajectoryAssigned() ||
  NotALoopUser() ||
  LogbookWriteFailure() ||
  OutcomeUnreadable() ||
  EntryUnreadable() => '$error',
  ReadFailure() => switch (error) {
    // Can quote the line it couldn't read, which may be part of an entry, so
    // only the entry it names, if any, is kept.
    ReadBroken(:final why) => [
      'ReadBroken',
      ?_entryNamedFirst.stringMatch(why),
    ].join(': '),
    ReadUnreachable() ||
    ReadFailed() ||
    ReadRefused() ||
    ReadUnreadableEntry() => '$error',
  },
  _ => '${error.runtimeType}',
};

final _entryNamedFirst = RegExp(r'^entry [0-9a-f]{64}\b');

/// A logbook feed the loop follows ended: the logbook's read side, or
/// trajectory_runner's feed in front of it, went away.
final class FeedEnded implements Exception {
  const FeedEnded(this.feed);

  /// Which feed ended, for the log.
  final String feed;

  @override
  String toString() => 'FeedEnded: $feed ended';
}
