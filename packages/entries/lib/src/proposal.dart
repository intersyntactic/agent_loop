part of 'entries.dart';

// An agent loop writes an [ActionProposedByAgentLoop] logbook entry on its
// trajectory's chain, which the logbook service takes only from that path's
// loop user. The flight director reads it, decides, and keeps its decision
// and then a `Kind.outcomeOfProposedAction` logbook entry naming the
// proposal, with what the action came to. The deck chief hands that entry
// to the path's loop. The flight director has no door of its own.

/// Where in its trajectory a loop proposed an action. A trajectory is a run
/// of steps, each one model call and what it caused, or one flight director
/// ruling on a settings choice and the post that tells the person, with no
/// model call; a place names the [step], counted across the whole
/// trajectory, and within it either the model call, an action of one of the
/// intents the model's output holds, or an action of the post the loop makes
/// from the model's final text or from the ruling. A turn, a user's message
/// through to the agent's last post in answer, may take several steps; a
/// place never counts turns. Each is fixed by what the logbook already
/// holds, never by the order things ran in, so a loop that restarts
/// proposes the same actions at the same places, and a place the logbook
/// already answers is one it need not propose again.
///
/// Written `[step, "model-call"]`, `[step, intent, action]` or
/// `[step, "post", action]`, in that order within a step.
sealed class PlaceInTrajectory implements Comparable<PlaceInTrajectory> {
  const PlaceInTrajectory._(this.step);

  /// [json], as [toJson] writes it, read back; null when it is not one.
  static PlaceInTrajectory? parse(Object? json) => switch (json) {
    [final int step, ProposedForTheModelCall._wire] when step >= 0 =>
      ProposedForTheModelCall._(step),
    [final int step, final int intent, final int action]
        when step >= 0 && intent >= 0 && action >= 0 =>
      ProposedForAnIntent._(step, intent, action),
    [final int step, ProposedForThePost._wire, final int action]
        when step >= 0 && action >= 0 =>
      ProposedForThePost._(step, action),
    _ => null,
  };

  /// Counted from 0.
  final int step;

  Object? toJson();

  /// Where this sits within its step: model call, intents, post.
  (int, int, int) get _withinStep;

  @override
  int compareTo(PlaceInTrajectory other) {
    final (a1, a2, a3) = _withinStep;
    final (b1, b2, b3) = other._withinStep;
    for (final c in [
      step.compareTo(other.step),
      a1.compareTo(b1),
      a2.compareTo(b2),
      a3.compareTo(b3),
    ]) {
      if (c != 0) return c;
    }
    return 0;
  }
}

/// The place of [step]'s model call, which no intent draws: one action, the
/// first of the step.
final class ProposedForTheModelCall extends PlaceInTrajectory {
  const ProposedForTheModelCall._(super.step) : super._();

  /// Counted from 0.
  factory ProposedForTheModelCall.at(int step) => step >= 0
      ? ProposedForTheModelCall._(step)
      : throw ArgumentError('a step is counted from 0: $step');

  static const _wire = 'model-call';

  @override
  Object? toJson() => [step, _wire];

  @override
  (int, int, int) get _withinStep => (0, 0, 0);

  @override
  bool operator ==(Object other) =>
      other is ProposedForTheModelCall && other.step == step;

  @override
  int get hashCode => Object.hash(step, _wire);

  @override
  String toString() => '$step.$_wire';
}

/// The place of [action] of [step]'s post, which the loop makes from the
/// model's final text, or from a flight director ruling at a step with no
/// model call, and no intent draws, such as running the program that builds the
/// message and then sending what it built; the last of the step.
final class ProposedForThePost extends PlaceInTrajectory {
  const ProposedForThePost._(super.step, this.action) : super._();

  /// Both counted from 0.
  factory ProposedForThePost.at(int step, int action) =>
      step >= 0 && action >= 0
      ? ProposedForThePost._(step, action)
      : throw ArgumentError('a place is counted from 0: $step, $action');

  static const _wire = 'post';

  final int action;

  @override
  Object? toJson() => [step, _wire, action];

  @override
  (int, int, int) get _withinStep => (2, 0, action);

  @override
  bool operator ==(Object other) =>
      other is ProposedForThePost &&
      other.step == step &&
      other.action == action;

  @override
  int get hashCode => Object.hash(step, _wire, action);

  @override
  String toString() => '$step.$_wire.$action';
}

/// The place of [action] of [intent] in [step]: the intent is a tool call
/// the model's output holds, by its place in that output, and the action is
/// one the tool's propose expressions propose, in the order they propose
/// them.
final class ProposedForAnIntent extends PlaceInTrajectory {
  const ProposedForAnIntent._(super.step, this.intent, this.action) : super._();

  /// All three counted from 0.
  factory ProposedForAnIntent.at(int step, int intent, int action) =>
      step >= 0 && intent >= 0 && action >= 0
      ? ProposedForAnIntent._(step, intent, action)
      : throw ArgumentError(
          'a place is counted from 0: $step, $intent, $action',
        );

  final int intent;
  final int action;

  @override
  Object? toJson() => [step, intent, action];

  @override
  (int, int, int) get _withinStep => (1, intent, action);

  @override
  bool operator ==(Object other) =>
      other is ProposedForAnIntent &&
      other.step == step &&
      other.intent == intent &&
      other.action == action;

  @override
  int get hashCode => Object.hash(step, intent, action);

  @override
  String toString() => '$step.$intent.$action';
}
