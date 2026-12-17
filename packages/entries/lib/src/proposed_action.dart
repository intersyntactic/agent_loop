part of 'entries.dart';

/// The body of an [ActionProposedByAgentLoop.kind] logbook entry proposing
/// an action at a place in its trajectory.
extension ProposalOfAction<O extends Object> on Action<O> {
  /// The body of an [ActionProposedByAgentLoop.kind] logbook entry
  /// proposing this at [at].
  String proposal({required PlaceInTrajectory at}) =>
      jsonEncode(toJson().withFields({'place': at.toJson()}));
}

/// What an [ActionProposedByAgentLoop.kind] logbook entry came to, once
/// read: an [ActionProposedByAgentLoop] to consider, or [Rejected].
sealed class Received {}

/// An action an agent loop proposes, not yet decided, read from a [kind]
/// entry and checked.
///
/// It names no trajectory: the flight director takes the path from the
/// chain the entry is on, whose entries the logbook service takes only from
/// that path's loop user. So a loop cannot claim another path, since there
/// is no claim to make.
///
/// What leaves the loop is a proposal; the flight director decides it, and
/// only a driver carries an action out.
final class ActionProposedByAgentLoop implements Received {
  ActionProposedByAgentLoop._(this.place, this.action);

  /// The entry's kind in the logbook.
  static final kind = Kind.parse('action-proposed-by-agent-loop')!;

  /// [body], a [kind] logbook entry's body, read as a proposal, or
  /// [Rejected] with why it is not one; never a throw, so the loop that
  /// wrote it is answered. Every part is checked here, as its type's own
  /// reader checks it, since a loop is not to be trusted to have gone
  /// through it.
  static Received read(String body) {
    final JsonObject json;
    try {
      json = JsonObject.decode(body);
    } on FormatException {
      return const Rejected('not a proposal');
    }
    if (json.raw('action') is! String ||
        json.keys.any((k) => !_proposalKeys.contains(k))) {
      return const Rejected('not a proposal');
    }
    final place = PlaceInTrajectory.parse(json.raw('place'));
    switch (Action.read(json)) {
      case NotAnAction(:final why):
        return Rejected(why);
      case final Action<Object> action:
        if (place == null) return const Rejected('not a place');
        return ActionProposedByAgentLoop._(place, action);
    }
  }

  static const _proposalKeys = {'place', 'action', 'executable', 'input'};

  /// Where in its trajectory the loop proposed it.
  final PlaceInTrajectory place;

  /// What it proposes, as a type: a reader tells a model call from a web
  /// request by it, as `action: AskTheModelAction()` in a pattern, and
  /// carries it out typed with [Action.open].
  final Action<Object> action;
}

/// An [ActionProposedByAgentLoop.kind] logbook entry that is not a
/// proposal, because [why]. The flight director keeps its refusal of the
/// undecided entry and the outcome extending it, so the loop that wrote it
/// is answered and no other path is stalled.
final class Rejected implements Received {
  const Rejected(this.why);

  final String why;
}
