import 'package:is_model_vocabulary/is_model_vocabulary.dart' show ToolName;
import 'package:is_tool_definition_vocabulary/is_tool_definition_vocabulary.dart'
    show AirlockProgramName, Input, OneActionTool;
import 'package:is_tool_expression_vocabulary/is_tool_expression_vocabulary.dart'
    show Expression, parseDecoded;

/// The fetch a given tool proposes when its expression refers to no field:
/// the airlock's own fetch input, as TEL writes a record.
const listChannelFolder = {
  'origin': 'https://graph.microsoft.com',
  'path': '/v1.0/drives/b!xyz/items/01F/children',
  'signIn': 'enspyr-test',
  'keep': 'text',
};

/// A given tool named [name] that proposes [program] (a fetch unless
/// named) with the input [proposes] works out to.
OneActionTool givenTool(
  String name, {
  Input<Object?>? input,
  String description = 'Lists the channel folder.',
  String program = 'fetch',
  Expression? proposes,
}) => OneActionTool.of(
  name: ToolName.of(name),
  description: description,
  input: input ?? Input.none,
  program: AirlockProgramName.parse(program)!,
  programInput:
      proposes ??
      parseDecoded({
        'recordOf': {'entries': listChannelFolder},
      }),
);
