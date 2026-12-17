import 'dart:convert' show jsonEncode, utf8;

import 'package:checked_json/checked_json.dart'
    show JsonFieldException, JsonObject, WantedPhrase;
import 'package:is_content_id/is_content_id.dart' show ObjectId;

/// The loop's own record, written on its chain just before it proposes the
/// summary call: [step]'s model call summarizes [upTo] and every event
/// before it. Written first, so a loop replaying the logbook tells that
/// call from an answer whether or not it ever came back, and proposes it
/// at the same step if it never went out.
final class HistorySummaryAsked {
  const HistorySummaryAsked({required this.step, required this.upTo});

  static const shapeName = 'HistorySummaryAsked';

  /// The logbook kind its entry is written as.
  static const kind = 'history-summary-asked';

  /// Counted from 0: the number a place in the trajectory calls `step`.
  final int step;
  final ObjectId upTo;

  Map<String, Object?> toJson() => {
    'shape': shapeName,
    'step': step,
    'upTo': upTo.hex,
  };

  /// Its entry's body, as a [kind] entry carries it.
  List<int> encode() => utf8.encode(jsonEncode(toJson()));

  /// A [kind] entry's [body] as one; null when it doesn't read as one.
  static HistorySummaryAsked? decode(List<int> body) {
    try {
      return fromJson(JsonObject.decode(utf8.decode(body)).asUncheckedMap());
    } on FormatException {
      return null;
    }
  }

  /// [node] as one, exactly as [toJson] wrote it; null for any other node,
  /// and for one with a field [toJson] doesn't write.
  static HistorySummaryAsked? fromJson(Map<String, Object?> node) {
    final json = JsonObject.parse(node);
    if (json == null) return null;
    try {
      return json.strictly((r) {
        // wire-ok: a node's shape name, read once here
        if (r.raw('shape') != shapeName) return null;
        final step = r.integer('step');
        final upTo = r.parsed(
          'upTo',
          ObjectId.parse,
          const WantedPhrase('an object id'),
        );
        return step >= 0 ? HistorySummaryAsked(step: step, upTo: upTo) : null;
      });
    } on JsonFieldException {
      return null;
    }
  }
}
