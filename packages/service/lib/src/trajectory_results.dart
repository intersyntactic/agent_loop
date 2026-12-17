/// The feed of [ReturnedResult]s a [TrajectoryProposalLink] waits on: every
/// [Kind.outcomeOfProposedAction] entry the deck chief's own feed hands
/// this loop, read once.
///
/// Built with [Stream.expand] rather than `async*`, for the same reason as
/// [followTrajectoryHistory]: `expand` passes a cancel straight through to
/// [LogbookReader.subscribe], which an `async*` wrapper would not.
library;

import 'dart:convert' show utf8;

import 'package:is_logbook_client/is_logbook_client.dart'
    show Entry, LogbookReader;
import 'package:is_logbook_vocabulary/is_logbook_vocabulary.dart' show Kind;
import 'package:is_node_vocabulary/is_node_vocabulary.dart' show EntryId;

import 'outcome_body.dart';
import 'trajectory_proposal_link.dart';

/// Every [Kind.outcomeOfProposedAction] entry [reader] is fed: the proposal
/// it names, read through [readOutcomeBody], its whole body as
/// text, and the entry's own id, as the [EntryId] a later proposal's
/// `drawnFrom` names; an entry whose body is
/// not JSON, or names no proposal, is skipped rather than thrown, since the
/// flight director writes nothing else under this kind. One whose result
/// JSON here refuses still names its proposal, so it is handed on, and its
/// call ends as an outcome that doesn't read.
Stream<ReturnedResult> followResults(LogbookReader reader) =>
    reader.subscribe(kinds: {Kind.outcomeOfProposedAction}).expand((item) {
      if (item is! Entry) return const [];
      final body = utf8.decode(item.body, allowMalformed: true);
      return switch (readOutcomeBody(body)) {
        null => const [],
        ReadableOutcome(:final proposed) ||
        UnreadableOutcome(
          :final proposed,
        ) => [(proposed: proposed, resultEntry: item.entryId, body: body)],
      };
    });
