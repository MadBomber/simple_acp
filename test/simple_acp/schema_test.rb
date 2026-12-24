# frozen_string_literal: true

require "test_helper"

class SchemaTest < AcpTest
  SCHEMA = JSON.parse(File.read(File.join(SimpleAcp::Schema::DIRECTORY, "v1.json")))

  def test_every_method_in_the_schema_has_a_route
    methods = SCHEMA["$defs"].values.filter_map { it["x-method"] }.uniq
    assert_equal methods.sort, V1.routes.keys.sort
    assert_operator methods.size, :>, 25
  end

  def test_every_definition_with_properties_is_a_class
    names = SCHEMA["$defs"].select { |_, node| node["properties"] }.keys.grep_v(SimpleAcp::Schema::Compiler::ENVELOPES)
    assert_empty names.reject { V1.const_defined?(it, false) }
  end

  def test_requests_have_responses_and_notifications_do_not
    assert_equal V1::PromptResponse, V1.routes["session/prompt"].response
    assert_predicate V1.routes["session/cancel"], :notification?
    assert_equal :client, V1.routes["fs/read_text_file"].side
  end

  def test_wire_names_round_trip
    wire = { "sessionId" => "s", "prompt" => [{ "type" => "text", "text" => "hi" }] }
    request = V1::PromptRequest.from_wire(wire)
    assert_equal "s", request.session_id
    assert_instance_of V1::ContentBlock::Text, request.prompt.first
    assert_equal wire, request.to_wire
  end

  def test_unknown_fields_survive
    wire = { "type" => "text", "text" => "x", "later" => { "a" => 1 } }
    block = V1::ContentBlock.from_wire(wire)
    assert_equal({ "later" => { "a" => 1 } }, block.extra)
    assert_equal wire, block.to_wire
  end

  def test_meta_round_trips
    block = V1::TextContent.new(text: "x", meta: { trace: 1 })
    assert_equal({ "text" => "x", "_meta" => { "trace" => 1 } }, block.to_wire)
  end

  def test_missing_and_mistyped_fields_are_named
    error = assert_raises(SimpleAcp::InvalidParams) { V1::PromptRequest.from_wire({ "prompt" => [] }) }
    assert_match(/PromptRequest: missing sessionId/, error.message)
    error = assert_raises(SimpleAcp::InvalidParams) { V1::PromptRequest.new(session_id: "s", prompt: [{ type: :text, text: 1 }]) }
    assert_match(/prompt\[0\]/, error.message)
  end

  def test_unknown_field_from_ruby_is_an_error
    error = assert_raises(SimpleAcp::InvalidParams) { V1::TextContent.new(text: "x", txet: 1) }
    assert_match(/unknown field txet/, error.message)
  end

  def test_enums_check_values_and_list_them
    assert_equal "end_turn", V1::StopReason::END_TURN
    assert_equal "refusal", V1::PromptResponse.new(stop_reason: :refusal).stop_reason
    assert_raises(SimpleAcp::InvalidParams) { V1::PromptResponse.new(stop_reason: :bored) }
  end

  def test_open_enums_accept_unknown_strings
    assert_equal "loud", V1::Notice.new(title: "t", severity: "loud").severity
  end

  def test_defaults_come_from_the_schema
    response = V1::InitializeResponse.from_wire({ "protocolVersion" => 1 })
    refute response.agent_capabilities.load_session
    refute response.agent_capabilities.prompt_capabilities.image
    assert_equal [], response.auth_methods
    refute response.given?(:auth_methods)
  end

  def test_lenient_fields_fall_back_and_bad_items_are_skipped
    update = V1::ToolCallUpdate.from_wire({ "toolCallId" => "1", "kind" => "nonsense", "content" => [{ "type" => "bad" }] })
    assert_nil update.kind
    assert_equal [], update.content
  end

  def test_unions_with_and_without_a_tag
    assert_instance_of V1::McpServer::Stdio, V1::McpServer.new(name: "a", command: "b", args: [], env: [])
    assert_instance_of V1::McpServer::Http, V1::McpServer.new(type: :http, name: "a", url: "u", headers: [])
    assert_operator V1::McpServer, :===, V1::McpServer.new(name: "a", command: "b")
    error = assert_raises(SimpleAcp::InvalidParams) { V1::ContentBlock.new(type: :smell) }
    assert_match(/one of text, image/, error.message)
  end

  def test_unknown_state_is_kept
    state = V1::StateUpdate.from_wire({ "state" => "dreaming", "x" => 1 })
    assert_instance_of V1::StateUpdate::Other, state
    assert_equal({ "state" => "dreaming", "x" => 1 }, state.to_wire)
  end

  def test_models_are_frozen_values
    one = V1::TextContent.new(text: "a")
    assert_predicate one, :frozen?
    assert_equal one, V1::TextContent.new(text: "a")
    assert_equal 1, [one, V1::TextContent.new(text: "a")].uniq.size
    assert_equal "b", one.with(text: "b").text
    one => { text: }
    assert_equal "a", text
  end

  def test_explicit_null_is_sent
    assert_equal({ "toolCallId" => "1", "title" => nil }, V1::ToolCallUpdate.new(tool_call_id: "1", title: nil).to_wire)
  end
end
