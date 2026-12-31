/// The logbook entries agent_loop writes on its trajectory's chain, as
/// types and their JSON: the model request and its pieces, the record that
/// it asked for a summary, each action it proposes, at its place in the
/// trajectory, and its request that the conversation be told one came to
/// nothing. The actions themselves are `is_action_vocabulary`'s.
///
/// Only agent_loop writes these kinds. The flight director reads a
/// proposal and decides it; a driver carries an allowed one out.
library;

export 'src/entries.dart';
export 'src/history_summary_asked.dart';
export 'src/refusal_notice_asked.dart';
