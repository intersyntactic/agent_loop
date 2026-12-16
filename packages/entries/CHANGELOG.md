# Changelog

## 0.1.0

The logbook entries agent_loop writes, moved from `is_airlock_api` 0.43.0.

- `Action<O>`, a sealed set whose cases carry their own input: `ReadAction`,
  `ReadBytesAction`, `WriteAction`, `RunAction`, `MakeWebRequestsAction`,
  `FetchAction`, `PostAction` and `AskTheModelAction`, with `ActionCase` their
  wire names. `Action.read` reads a case and input as an `Action` or
  `NotAnAction`; `Action.open` hands an `Action<Object>` over with its own
  output type.
- `ActionProposedByAgentLoop`, `Received`, `Rejected` and `PlaceInTrajectory`
  (with `ProposedForThePost`, written `[step, "post", action]`).
- `ModelRequestPiece`, `TextFromPieces`, `ModelRequestFromPieces` and
  `HistorySummaryAsked`.
- `reachToJson` and `reachFromJson`, for the flight director.
