import 'package:is_model_vocabulary/is_model_vocabulary.dart' show ToolName;
import 'package:is_tool_definition_vocabulary/is_tool_definition_vocabulary.dart'
    show AirlockProgramName, Input, OneActionTool;
import 'package:is_tool_expression_vocabulary/is_tool_expression_vocabulary.dart'
    show Literal, Text;

/// A given tool named [name] whose one proposal is a fetch. The loop reads
/// only its name, description and input, so its proposal's input is a
/// constant the tests never run.
OneActionTool givenTool(
  String name, {
  Input<Object?>? input,
  String description = 'Lists the channel folder.',
}) => OneActionTool.of(
  name: ToolName.of(name),
  description: description,
  input: input ?? Input.none,
  program: AirlockProgramName.parse('fetch')!,
  programInput: Literal(Text('https://graph.microsoft.com/v1.0/drives')),
);
