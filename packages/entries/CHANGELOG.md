# Changelog

## 0.6.0

- `RefusalNoticeAsked`, a new entry of kind `refusal-notice-asked`: the loop
  asks for the conversation to be told that a post of its own was not sent,
  or that a model call brought back no answer. It holds that proposal's entry
  id and no words. The flight director answers it, in an outcome naming this
  entry.
- An action that waits on a person's yes has two more kinds of
  `PlaceInTrajectory`: `ProposedForAnApprovalCard`, its card, written
  `[step, intent, action, "approval-card"]`, and `ProposedAgainAfterVerdict`,
  each later proposal, written `[step, intent, action, "again", time]`. For
  a post, `intent` is `"post"`. Both hold the place the action was first
  proposed at, a new sealed `FirstProposalOfAnAction` that
  `ProposedForAnIntent` and `ProposedForThePost` extend, so a model call has
  neither. An exhaustive switch over `PlaceInTrajectory` needs the new cases.
- On `is_action_vocabulary` ^0.6.0, whose `PostApprovalCardAction` a loop
  may propose, `is_outcome_vocabulary` ^0.6.0 and `is_logbook_vocabulary`
  ^0.12.0. The actions `ActionProposedByAgentLoop.read` reads are those of
  `is_program_request_vocabulary` ^0.9.0, `is_web_request_vocabulary` ^0.15.0
  and `is_file_request_vocabulary` ^0.10.0.

## 0.5.0

- On the r4.1 docx-on-files vocabularies: `is_action_vocabulary` ^0.4.1,
  `is_program_request_vocabulary` ^0.8.0, `is_web_request_vocabulary`
  ^0.14.0 and `is_conversation_vocabulary` ^0.14.1. An action this loop
  proposes may be a program run naming its `executable`, whose stdin may
  be a fetched file, and a web request's body is text or a built file
  named by its sha256. `ActionProposedByAgentLoop.read` reads them as
  those vocabularies do; the entries' own types are unchanged.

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
