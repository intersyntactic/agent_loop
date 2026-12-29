/// How the loop proposes an action: as an [ActionProposedByAgentLoop]
/// logbook entry at its place in the trajectory, answered by the flight
/// director's `Kind.outcomeOfProposedAction` entry naming it.
library;

import 'package:checked_json/checked_json.dart' show JsonValue;
import 'package:is_action_vocabulary/is_action_vocabulary.dart' show Action;
import 'package:is_agent_loop_entries/is_agent_loop_entries.dart'
    show
        FirstProposalOfAnAction,
        PlaceInTrajectory,
        ProposedAgainAfterVerdict,
        ProposedForAnApprovalCard,
        ProposedForAnIntent,
        ProposedForTheModelCall,
        ProposedForThePost;
import 'package:is_outcome_vocabulary/is_outcome_vocabulary.dart' show Outcome;
import 'package:is_tool_call_handler/is_tool_call_handler.dart'
    show CarriesOutActions;

import 'outcome_body.dart';

import 'package:is_node_vocabulary/is_node_vocabulary.dart' show EntryId;

/// Writes proposals to the logbook and reads back the flight director's
/// answers.
abstract interface class ProposesActionsThroughTheLogbook {
  /// Writes [action], proposed at [at], as an
  /// [ActionProposedByAgentLoop] logbook entry on the loop's trajectory's
  /// chain, and gives the id the logbook gave it: the hash of the whole
  /// entry as the logbook keeps it, never of the proposal alone. The body is
  /// built here from the same [at], so it can't name another place.
  Future<EntryId> writeProposal(
    Action<Object> action, {
    required PlaceInTrajectory at,
  });

  /// The body of the `Kind.outcomeOfProposedAction` logbook entry that
  /// names [proposed], once the flight director has kept it.
  Future<String> outcomeNaming(EntryId proposed);
}

/// Proposes each action through [ProposesActionsThroughTheLogbook] at the
/// next place of one model call, one intent, one post, one approval card or
/// one proposal after a verdict, counting from 0.
///
/// A place depends only on what was proposed before it here, so a loop that
/// restarts proposes the same actions at the same places.
final class ProposesAtNextPlace implements CarriesOutActions {
  ProposesAtNextPlace._(this._link, this._placeOf);

  /// One action, at [only].
  ProposesAtNextPlace._only(this._link, PlaceInTrajectory only)
    : _placeOf = ((n) => n == 0 ? only : null);

  /// Every action of [intent] in [step], numbered from 0.
  factory ProposesAtNextPlace.forIntent(
    ProposesActionsThroughTheLogbook link, {
    required int step,
    required int intent,
  }) => ProposesAtNextPlace._(
    link,
    (n) => ProposedForAnIntent.at(step, intent, n),
  );

  /// The one action of [step]'s model call.
  factory ProposesAtNextPlace.forTheModelCall(
    ProposesActionsThroughTheLogbook link, {
    required int step,
  }) => ProposesAtNextPlace._only(link, ProposedForTheModelCall.at(step));

  /// The approval card for the action first proposed at [first].
  factory ProposesAtNextPlace.forTheApprovalCard(
    ProposesActionsThroughTheLogbook link, {
    required FirstProposalOfAnAction first,
  }) => ProposesAtNextPlace._only(link, ProposedForAnApprovalCard.of(first));

  /// The one action proposed again at [place].
  factory ProposesAtNextPlace.afterVerdict(
    ProposesActionsThroughTheLogbook link, {
    required ProposedAgainAfterVerdict place,
  }) => ProposesAtNextPlace._only(link, place);

  /// Every action of [step]'s post, numbered from 0.
  factory ProposesAtNextPlace.forThePost(
    ProposesActionsThroughTheLogbook link, {
    required int step,
  }) => ProposesAtNextPlace._(link, (n) => ProposedForThePost.at(step, n));

  final ProposesActionsThroughTheLogbook _link;

  /// The place of the [n]th action proposed here, or null when it has none.
  final PlaceInTrajectory? Function(int n) _placeOf;
  int _proposed = 0;

  /// The outcome the flight director wrote to the logbook for this very
  /// proposal, never one built here or read for another: anything else
  /// would bypass its decision. An answer that is not one, or that names
  /// another proposal, throws a [FormatException] and ends the call:
  /// whether the action reached the world is then not known here, and the
  /// flight director's entries in the logbook say.
  @override
  Future<Outcome<O>> carryOut<O extends Object>(Action<O> action) async {
    final place =
        _placeOf(_proposed++) ??
        (throw StateError(
          'this place carries one action, not '
          '${action.actionCase.wire} as well',
        ));
    final proposed = await _link.writeProposal(action, at: place);
    return switch (readOutcomeBody(await _link.outcomeNaming(proposed))) {
      ReadableOutcome(proposed: final named, :final result)
          when named == proposed =>
        _decoded(action, proposed, result),
      UnreadableOutcome(proposed: final named) when named == proposed =>
        throw OutcomeUnreadable(
          proposed,
          const FormatException('its result holds what JSON here refuses'),
        ),
      ReadableOutcome(proposed: final named) ||
      UnreadableOutcome(
        proposed: final named,
      ) => throw EntryUnreadable('the outcome for $proposed names $named'),
      null => throw EntryUnreadable('no outcome for $proposed'),
    };
  }
}

/// [result], the outcome the flight director wrote for [proposed], read as
/// [action]'s; throws [OutcomeUnreadable] when it doesn't read.
Outcome<O> _decoded<O extends Object>(
  Action<O> action,
  EntryId proposed,
  JsonValue result,
) {
  try {
    return action.outcomeFromJson(result);
  } on FormatException catch (e) {
    throw OutcomeUnreadable(proposed, e);
  }
}

/// An entry the loop can't go on without doesn't read as it should. Its
/// [message] names the entry and never quotes what a person, the model, a
/// tool or a platform wrote in it, so the program's log can hold it.
final class EntryUnreadable extends FormatException {
  const EntryUnreadable(super.message);
}

/// The flight director's outcome for this loop's own proposal [proposed]
/// names it but doesn't read as its action's. A replay reads that outcome
/// as the action having ended (refused, failed, or a post that may not have
/// arrived), so unlike an unreadable admission, a restart gets past it.
final class OutcomeUnreadable implements Exception {
  const OutcomeUnreadable(this.proposed, this.cause);

  final EntryId proposed;
  final FormatException cause;

  /// Leaves out [cause], which may quote the outcome.
  @override
  String toString() =>
      'OutcomeUnreadable: the outcome for ${proposed.hex} does not read';
}
