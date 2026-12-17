import 'package:checked_json/checked_json.dart' show JsonValue;
import 'package:is_model_vocabulary/is_model_vocabulary.dart' show ToolName;
import 'package:is_tool_definition_vocabulary/is_tool_definition_vocabulary.dart'
    show ActionName, Input, OneActionTool;
import 'package:is_tool_expression_vocabulary/is_tool_expression_vocabulary.dart'
    show Expression, parseDecoded;

/// The fetch a given tool proposes when its expression refers to no field:
/// a fetch action's own input, as TEL writes a record.
const listChannelFolder = {
  'origin': 'https://graph.microsoft.com',
  'path': '/v1.0/drives/b!xyz/items/01F/children',
  'account': 'enspyr-test',
  'keep': 'text',
};

/// A given tool named [name] that proposes [action] (a fetch unless
/// named) with the input [proposes] works out to.
OneActionTool givenTool(
  String name, {
  Input<Object?>? input,
  String description = 'Lists the channel folder.',
  String action = 'fetch',
  Expression? proposes,
}) => OneActionTool.of(
  name: ToolName.of(name),
  description: description,
  input: input ?? Input.none,
  action: ActionName.parse(action)!,
  actionInput:
      proposes ??
      parseDecoded(
        JsonValue.parse({
          'recordOf': {'entries': listChannelFolder},
        }),
      ),
);
