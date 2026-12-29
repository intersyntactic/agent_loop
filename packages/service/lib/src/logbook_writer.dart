/// Appends entries to one logbook, over `is_logbook_client`'s write socket
/// client: one connection, one request — a kind, the entry before it in
/// its chain, and its bytes — one line back.
///
/// Returns an [ObjectId] or throws a [LogbookWriteFailure], rather than
/// `is_logbook_client`'s own result-returning [WriteResult], so a chain's
/// append either moves its tip or fails.
library;

import 'package:is_content_id/is_content_id.dart' show ObjectId;
import 'package:is_logbook_client/is_logbook_client.dart' as client;
import 'package:is_logbook_vocabulary/is_logbook_vocabulary.dart'
    show SenderWritableKind;

/// Either the entry's fate is unknown, so resending it blindly could write
/// it twice ([LogbookWriteUncertain]), or nothing was added at all, so
/// resending is safe ([LogbookWriteRefused]).
sealed class LogbookWriteFailure implements Exception {
  const LogbookWriteFailure(this.why);

  final String why;

  @override
  String toString() => '$runtimeType: $why';
}

/// The entry may or may not be in: the socket couldn't be reached, closed
/// before answering, answered something unreadable, or the write failed
/// partway. Read the chain's tip before sending it again.
final class LogbookWriteUncertain extends LogbookWriteFailure {
  const LogbookWriteUncertain(super.why);
}

/// Nothing was added: the service answered `refused` outright, or named a
/// different [tip] than the one the entry followed. Safe to send again,
/// naming [tip] if the service gave one.
final class LogbookWriteRefused extends LogbookWriteFailure {
  const LogbookWriteRefused(super.why, {this.tip});

  final ObjectId? tip;
}

/// Appends entries to one logbook, over the Unix socket its service
/// listens on.
final class LogbookWriter {
  LogbookWriter(this.socketPath) : _client = client.LogbookWriter(socketPath);

  final String socketPath;
  final client.LogbookWriter _client;

  /// Sends [rest] as an entry of [kind], after [previous] in its chain (or
  /// starting a chain when it is null), and returns the id the service
  /// gave it — the same id whether this is the first send or a safe resend
  /// of exactly these bytes after a [LogbookWriteUncertain] ([Written] and
  /// [client.AlreadyRecorded] both name it). Throws [LogbookWriteRefused]
  /// if nothing was added — the tip named has moved on, or the kind isn't
  /// allowed for this sender — safe to send again; [LogbookWriteUncertain]
  /// if the entry's fate isn't known — the socket couldn't be reached or
  /// closed before answering, or the write failed partway — where
  /// resending the same bytes is safe (0.2.0's own guarantee: the same
  /// bytes are always the same entry).
  Future<ObjectId> append(
    SenderWritableKind kind,
    ObjectId? previous,
    List<int> rest,
  ) async => (await appendOrFind(kind, previous, rest)).entry;

  /// As [append], and whether the service already held exactly this entry
  /// ([alreadyRecorded]) rather than adding it now. An entry already held
  /// may sit anywhere on its chain, so it says nothing about the chain's
  /// tip.
  Future<({ObjectId entry, bool alreadyRecorded})> appendOrFind(
    SenderWritableKind kind,
    ObjectId? previous,
    List<int> rest,
  ) async {
    final result = await _client.write(kind, rest, previous: previous);
    return switch (result) {
      client.Written(:final entry) => (entry: entry, alreadyRecorded: false),
      client.AlreadyRecorded(:final entry) => (
        entry: entry,
        alreadyRecorded: true,
      ),
      client.NotTip(:final tip) => throw LogbookWriteRefused(
        'not the tip, which is ${tip.hex}',
        tip: tip,
      ),
      client.WriteRefused(:final why) => throw LogbookWriteRefused(why),
      client.WriteFailed(:final why) => throw LogbookWriteUncertain(why),
      client.Unanswered(:final why) => throw LogbookWriteUncertain(
        _whyUnanswered(why),
      ),
    };
  }
}

/// [why] a write went unanswered, when it is that no answer came; an answer
/// that doesn't read is quoted in it, so that goes unquoted.
String _whyUnanswered(String why) =>
    _noAnswerCame.hasMatch(why) ? why : "an answer that doesn't read";

final _noAnswerCame = RegExp(
  r'^(closed before answering$|no answer within |socket: )',
);
