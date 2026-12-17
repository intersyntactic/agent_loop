/// How the loop proposes an action: as an [ActionProposedByAgentLoop]
/// logbook entry at its place in the trajectory, answered by the airlock's
/// `outcomeOfProposedActionKind` entry naming it.
library;

import 'package:is_airlock_api/is_airlock_api.dart'
    show
        PlaceInTrajectory,
        Program,
        ProposedForAnIntent,
        ProposedForTheModelCall,
        ProposedForTheReply,
        ProposesActions,
        readOutcomeOfProposedAction;
import 'package:checked_json/checked_json.dart' show JsonValue;
import 'package:is_outcome_vocabulary/is_outcome_vocabulary.dart' show Outcome;
import 'package:is_shapes/is_shapes.dart' show EntryId;

/// Writes proposals to the logbook and reads back the airlock's answers.
abstract interface class ProposesActionsThroughTheLogbook {
  /// Writes [program] run on [input], proposed at [at], as an
  /// [ActionProposedByAgentLoop] logbook entry on the loop's trajectory's
  /// chain, and gives the id the logbook gave it: the hash of the whole
  /// entry as the logbook keeps it, never of the proposal alone. The body is
  /// built here from the same [at], so it can't name another place.
  Future<EntryId> writeProposal<I, O extends Object>(
    Program<I, O> program,
    I input, {
    required PlaceInTrajectory at,
  });

  /// The body of the `outcomeOfProposedActionKind` logbook entry that names
  /// [proposed], once the airlock has kept it.
  Future<String> outcomeNaming(EntryId proposed);
}

/// Proposes each action through [ProposesActionsThroughTheLogbook] at the
/// next place of one model call, one intent or one reply, counting from 0.
///
/// A place depends only on what was proposed before it here, so a loop that
/// restarts proposes the same actions at the same places.
final class ProposesAtNextPlace implements ProposesActions {
  ProposesAtNextPlace._(this._link, this._placeOf);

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
  }) {
    final only = ProposedForTheModelCall.at(step);
    return ProposesAtNextPlace._(link, (n) => n == 0 ? only : null);
  }

  /// Every action of [step]'s reply, numbered from 0.
  factory ProposesAtNextPlace.forTheReply(
    ProposesActionsThroughTheLogbook link, {
    required int step,
  }) => ProposesAtNextPlace._(link, (n) => ProposedForTheReply.at(step, n));

  final ProposesActionsThroughTheLogbook _link;

  /// The place of the [n]th action proposed here, or null when it has none.
  final PlaceInTrajectory? Function(int n) _placeOf;
  int _proposed = 0;

  /// The outcome the airlock wrote to the logbook. An answer that is not
  /// one, or that names another proposal, throws a [FormatException] and
  /// ends the call: whether the action reached the world is then not known
  /// here, and the airlock's entries in the logbook say.
  @override
  Future<Outcome<O>> propose<I, O extends Object>(
    Program<I, O> program,
    I input,
  ) async {
    final place =
        _placeOf(_proposed++) ??
        (throw StateError(
          'the model call carries one action, not ${program.name} as well',
        ));
    final proposed = await _link.writeProposal(program, input, at: place);
    return switch (readOutcomeOfProposedAction(
      await _link.outcomeNaming(proposed),
    )) {
      (proposed: final named, :final result) when named == proposed => _decoded(
        program,
        proposed,
        result,
      ),
      (proposed: final named, result: _) => throw FormatException(
        'the outcome for $proposed names $named',
      ),
      null => throw FormatException('no outcome for $proposed'),
    };
  }
}

/// [result], the outcome the airlock wrote for [proposed], read as
/// [program]'s; throws [OutcomeUnreadable] when it doesn't read.
Outcome<O> _decoded<I, O extends Object>(
  Program<I, O> program,
  EntryId proposed,
  JsonValue result,
) {
  try {
    return program.outcomeFromJson(result);
  } on FormatException catch (e) {
    throw OutcomeUnreadable(proposed, e);
  }
}

/// The airlock's outcome for this loop's own proposal [proposed] names it
/// but doesn't read as its program's. A replay reads that outcome as the
/// action having ended (refused, failed, or a reply that may not have
/// arrived), so unlike an unreadable admission, a restart gets past it.
final class OutcomeUnreadable implements Exception {
  const OutcomeUnreadable(this.proposed, this.cause);

  final EntryId proposed;
  final FormatException cause;

  @override
  String toString() =>
      'OutcomeUnreadable: the outcome for ${proposed.hex} does not read: '
      '${cause.message}';
}
