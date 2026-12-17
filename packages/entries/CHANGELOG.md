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
