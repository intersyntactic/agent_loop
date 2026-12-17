# Changelog

## 0.4.0

- On `is_action_vocabulary` ^0.4.0, the round that renames a sign-in to an
  `Account` (`is_account_vocabulary`). An action names `account` where it
  said `signIn`, and `ActionProposedByAgentLoop.read` refuses `signIn`. The
  entries' own types are unchanged.

## 0.3.0

- On `is_action_vocabulary` ^0.3.0 and `is_file_request_vocabulary` ^0.9.0,
  which are on `is_trajectory_os_user_vocabulary` ^0.4.0: every OS user name
  starts with its agency. No type here names an OS user, so the entries,
  their JSON and what `ActionProposedByAgentLoop.read` accepts are unchanged.

## 0.2.0

- On `is_action_vocabulary` ^0.2.0, `is_program_request_vocabulary` ^0.7.0
  and `is_file_request_vocabulary` ^0.8.0, the round that moves to
  `is_trajectory_os_user_vocabulary`. A run's `Args` and `ProgramName` now
  refuse text JSON can't carry when they are built. The JSON is unchanged.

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
