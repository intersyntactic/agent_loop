import 'dart:convert' show jsonEncode, utf8;

import 'package:checked_json/checked_json.dart'
    show JsonFieldException, JsonObject, WantedPhrase;
import 'package:is_logbook_vocabulary/is_logbook_vocabulary.dart' show Kind;
import 'package:is_node_vocabulary/is_node_vocabulary.dart' show EntryId;

/// The loop asks for the conversation to be told that its proposal
/// [proposed] came to nothing: a post of which nothing was sent, or a model
/// call that brought back no answer. It holds no words. The flight director
/// answers it with one of its own fixed sentences, or denies it, in an outcome
/// naming this entry.
///
/// Written once for each such proposal, on the trajectory's chain.
final class RefusalNoticeAsked {
  const RefusalNoticeAsked(this.proposed);

  static const shapeName = 'RefusalNoticeAsked';

  /// The logbook kind its entry is written as.
  static final kind = Kind.parse('refusal-notice-asked')!;

  /// The entry of the proposal, an `ActionProposedByAgentLoop`.
  final EntryId proposed;

  JsonObject toJson() =>
      JsonObject.of({'shape': shapeName, 'proposed': proposed.hex});

  /// Its entry's body, as a [kind] entry carries it.
  List<int> encode() => utf8.encode(jsonEncode(toJson()));

  /// A [kind] entry's [body] as one; null when it doesn't read as one.
  static RefusalNoticeAsked? decode(List<int> body) {
    try {
      return fromJson(JsonObject.decode(utf8.decode(body)));
    } on FormatException {
      return null;
    }
  }

  /// [json] as one, exactly as [toJson] wrote it; null for any other node,
  /// and for one with a field [toJson] doesn't write.
  static RefusalNoticeAsked? fromJson(JsonObject json) {
    try {
      return json.strictly((r) {
        // wire-ok: a node's shape name, read once here
        if (r.raw('shape') != shapeName) return null;
        return RefusalNoticeAsked(
          r.parsed(
            'proposed',
            EntryId.parse,
            const WantedPhrase('an entry id'),
          ),
        );
      });
    } on JsonFieldException {
      return null;
    }
  }
}
