/// An outcome entry's body as the loop reads it: the proposal it names, and
/// its result when that reads, so an outcome holding text JSON here can't
/// carry still ends its call rather than being skipped.
library;

import 'package:checked_json/checked_json.dart'
    show JsonObject, JsonString, JsonValue;
import 'package:is_node_vocabulary/is_node_vocabulary.dart' show EntryId;
import 'package:is_outcome_vocabulary/is_outcome_vocabulary.dart'
    show readOutcomeOfProposedAction;

/// What an outcome entry says of the proposal it names: [ReadableOutcome]
/// or [UnreadableOutcome].
sealed class OutcomeBody {
  const OutcomeBody(this.proposed);

  /// The proposal the outcome answers.
  final EntryId proposed;
}

/// An outcome whose [result] reads as JSON, for the proposal's own action
/// to decode.
final class ReadableOutcome extends OutcomeBody {
  const ReadableOutcome(super.proposed, this.result);

  final JsonValue result;
}

/// An outcome that names its proposal but whose result JSON here refuses,
/// such as a fetched page holding U+FFFE or a lone surrogate. The action
/// may have run, so it ends the call as an outcome that doesn't read.
final class UnreadableOutcome extends OutcomeBody {
  const UnreadableOutcome(super.proposed);
}

/// [body], an outcome entry's, as the outcome of the proposal it names;
/// null when it names none, as for an entry that is not an outcome of a
/// proposal.
///
/// The proposal is read again, with refused characters replaced, only to
/// learn which call to end: the result itself is never used that way.
OutcomeBody? readOutcomeBody(String body) {
  if (readOutcomeOfProposedAction(body) case (:final proposed, :final result)) {
    return ReadableOutcome(proposed, result);
  }
  final JsonValue json;
  try {
    json = JsonValue.decodeReplacingNonInterchangeCharacters(body);
  } on FormatException {
    return null;
  }
  if (json case final JsonObject object
      when object.keys.length == 2 && object.has('result')) {
    if (object.valueOrNull('proposed') case JsonString(:final value)) {
      if (EntryId.parse(value) case final proposed?) {
        return UnreadableOutcome(proposed);
      }
    }
  }
  return null;
}
