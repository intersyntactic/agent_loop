/// Every kind of logbook entry the loop writes on its trajectory's chain.
/// The logbook's sender table must grant each of these to the loop's user,
/// or the write is refused and the loop exits.
library;

import 'package:is_agent_loop_entries/is_agent_loop_entries.dart'
    show
        ActionProposedByAgentLoop,
        HistorySummaryAsked,
        ModelRequestFromPieces,
        ModelRequestPiece,
        RefusalNoticeAsked;
import 'package:is_logbook_vocabulary/is_logbook_vocabulary.dart'
    show SenderWritableKind;

/// A kind of entry [TrajectoryChain.appendEntry] can write. No other kind
/// can reach the logbook from the loop.
enum KindTheLoopWrites {
  modelRequestPiece,
  modelRequest,
  actionProposed,
  historySummaryAsked,
  refusalNoticeAsked;

  /// The kind as the logbook writes it, from the entries package that
  /// defines it.
  SenderWritableKind get kind => switch (this) {
    modelRequestPiece => ModelRequestPiece.kind,
    modelRequest => ModelRequestFromPieces.kind,
    actionProposed => ActionProposedByAgentLoop.kind,
    historySummaryAsked => HistorySummaryAsked.kind,
    refusalNoticeAsked => RefusalNoticeAsked.kind,
  };

  /// The kind as the logbook and its sender table spell it.
  String get wireName => kind.name;
}
