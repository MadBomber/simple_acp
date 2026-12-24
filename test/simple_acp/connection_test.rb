# frozen_string_literal: true

require "test_helper"

class ConnectionTest < AcpTest
  # Answers requests with a block and records notifications.
  class Handler
    attr_reader :notifications

    def initialize(&block)
      @block         = block
      @notifications = []
    end

    def receive_request(call) = -> { @block.call(call) }
    def receive_notification(method, params) = @notifications << [method, params]
  end

  def setup
    @near, @far = SimpleAcp::Transport.pair
    @errors = []
  end

  def teardown = [@near, @far].each(&:close)

  def open(transport, handler = Handler.new { {} })
    SimpleAcp::Connection.new(transport, handler, on_error: ->(e, _) { @errors << e }).start
  end

  def say(line) = @far.write(line)
  def hear = JSON.parse(@far.read)

  def test_requests_and_answers
    open(@far, Handler.new { |call| { "echo" => call.params } })
    assert_equal({ "echo" => { "a" => 1 } }, open(@near).request("x", { "a" => 1 }))
  end

  def test_answers_may_arrive_out_of_order
    open(@far, Handler.new { |call| sleep(call.params["wait"]) && { "n" => call.params["wait"] } })
    near = open(@near)
    answers = [0.1, 0.0].map { |wait| Thread.new { near.request("x", { "wait" => wait })["n"] } }.map(&:value)
    assert_equal [0.1, 0.0], answers
  end

  def test_protocol_errors_cross_with_their_details
    open(@far, Handler.new { raise SimpleAcp::ResourceNotFound.new("Gone", data: { "details" => "file x" }) })
    error = assert_raises(SimpleAcp::ResourceNotFound) { open(@near).request("x") }
    assert_equal(-32_002, error.code)
    assert_match(/Gone.*file x/, error.detailed_message)
  end

  def test_unexpected_errors_do_not_leak
    open(@far, Handler.new { raise "password is hunter2" })
    error = assert_raises(SimpleAcp::InternalError) { open(@near).request("x") }
    refute_match(/hunter2/, error.detailed_message)
    assert_match(/hunter2/, @errors.first.message)
  end

  def test_bad_input_is_answered_and_survived
    open(@near)
    ["{nope", "[1]", "\xff\xfe"].zip([-32_700, -32_600, -32_700]).each do |line, code|
      say line
      assert_equal code, hear.dig("error", "code")
    end
    say '{"jsonrpc":"2.0","id":7,"method":"x"}'
    assert_equal 7, hear["id"]
  end

  def test_string_ids_are_echoed
    open(@near)
    say '{"jsonrpc":"2.0","id":"abc","method":"x"}'
    assert_equal "abc", hear["id"]
  end

  def test_timeout_cancels_the_request
    near = open(@near)
    waiting = Thread.new { near.request("slow", {}, timeout: 0.05) }
    waiting.report_on_exception = false
    id = hear["id"]
    assert_equal({ "requestId" => id }, hear["params"])
    assert_raises(SimpleAcp::TimeoutError) { waiting.value }
  end

  def test_cancelling_a_scope_wakes_the_caller
    near  = open(@near)
    scope = SimpleAcp::CancelScope.new
    waiting = Thread.new { near.request("slow", {}, scope:) }
    waiting.report_on_exception = false
    hear
    scope.cancel
    assert_raises(SimpleAcp::Cancelled) { waiting.value }
    assert_equal "$/cancel_request", hear["method"]
  end

  def test_the_other_side_can_cancel_a_call
    open(@near, Handler.new { |call| sleep 0.005 until call.scope.cancelled?; call.scope.check! })
    say '{"jsonrpc":"2.0","id":1,"method":"x"}'
    say '{"jsonrpc":"2.0","method":"$/cancel_request","params":{"requestId":1}}'
    assert_equal(-32_800, hear.dig("error", "code"))
  end

  def test_disconnecting_wakes_every_caller
    near = open(@near)
    waiting = Thread.new { near.request("slow") }
    waiting.report_on_exception = false
    hear
    @far.close
    assert_raises(SimpleAcp::ConnectionClosed) { waiting.value }
    assert_raises(SimpleAcp::ConnectionClosed) { near.request("late") }
  end

  def test_notifications_are_handled_before_the_answer_that_follows_them
    seen = []
    slow = Object.new
    slow.define_singleton_method(:receive_notification) { |_, params| sleep 0.002; seen << params["n"] }
    near = open(@near, slow)
    work = Thread.new { near.request("x") && seen.dup }
    id = hear["id"]
    20.times { say JSON.generate(jsonrpc: "2.0", method: "note", params: { n: it }) }
    say JSON.generate(jsonrpc: "2.0", id:, result: {})
    assert_equal (0...20).to_a, work.value
  end

  def test_a_notification_handler_may_make_requests
    near = nil
    answer = Thread::Queue.new
    caller = Object.new
    caller.define_singleton_method(:receive_notification) { |_, _| answer << near.request("inner") }
    near = open(@near, caller)
    say '{"jsonrpc":"2.0","method":"note"}'
    say JSON.generate(jsonrpc: "2.0", id: hear["id"], result: { ok: true })
    assert_equal({ "ok" => true }, answer.pop)
  end

  def test_many_threads_at_once
    open(@far, Handler.new { |call| { "n" => call.params["n"] } })
    near = open(@near)
    results = 8.times.map { |t| Thread.new { 50.times.map { |i| near.request("x", { "n" => (t * 100) + i })["n"] } } }
    assert_equal 8.times.flat_map { |t| 50.times.map { |i| (t * 100) + i } }, results.flat_map(&:value)
  end
end
