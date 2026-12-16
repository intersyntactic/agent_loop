# is_agent_loop_entries

The logbook entries agent_loop writes on its trajectory's chain, as types and
their JSON. Only agent_loop writes these kinds; the flight director reads a
proposal and decides it, and a driver carries an allowed one out.

- **`Action<O>`**: a sealed set of the actions the loop may propose, each case
  carrying its own input and giving back `O`: `ReadAction`, `ReadBytesAction`,
  `WriteAction`, `RunAction`, `MakeWebRequestsAction`, `FetchAction`,
  `PostAction` and `AskTheModelAction`. `reach` is what the action would do,
  as the flight rules decide it.
- **`ActionProposedByAgentLoop`**: an action proposed at a `PlaceInTrajectory`.
  `ActionProposedByAgentLoop.read` checks an entry's body and returns the
  proposal or `Rejected` with why, never a throw.
- **`ModelRequestPiece`** and **`ModelRequestFromPieces`**: what a step sends
  the model, written before it is sent.
- **`HistorySummaryAsked`**: the record that the loop asked for a summary.

```dart
final action = WriteAction(FileText(RelativePath('notes.md'), 'hello'));
final body = action.proposal(at: ProposedForAnIntent.at(0, 0, 0));

switch (ActionProposedByAgentLoop.read(body)) {
  case ActionProposedByAgentLoop(:final action):
    // action.open hands it over with its own output type.
    print(action.reach);
  case Rejected(:final why):
    print(why);
}
```
