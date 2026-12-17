# Changelog

## 0.1.0

The logbook entries agent_loop writes, moved from `is_airlock_api` 0.43.0.

- `ActionProposedByAgentLoop.read` reads a proposal of an `Action<O>` from
  `is_action_vocabulary`, keyed `"action"`, at a `PlaceInTrajectory`;
  `proposal(at:)` writes one.
- `Received`, `Rejected` and `PlaceInTrajectory`
  (with `ProposedForThePost`, written `[step, "post", action]`).
- `ModelRequestPiece`, `TextFromPieces`, `ModelRequestFromPieces` and
  `HistorySummaryAsked`.
- Each kind is a `SenderWritableKind` from `is_logbook_vocabulary`.
- Every `toJson` returns a checked_json `JsonObject`, and every `fromJson`
  reads one strictly, refusing with a `JsonFieldException` at the bad part's
  path. A value only some inputs make is built by a factory that returns
  null for the rest: `ModelRequestPiece.of` (text JSON can carry),
  `TextFromPieces.of` (one piece or more), `HistorySummaryAsked.at` (a step
  from 0).
