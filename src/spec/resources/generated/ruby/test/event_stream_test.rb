# frozen_string_literal: true

require 'minitest/autorun'
require 'stringio'
require 'test_helper'
require 'petstore_client'

# Opens an event stream whose n-th connection (from 1) is the n-th entry:
# a text, a ByteStream or an error to raise. The last entry answers every
# later connection too.
class EventStreamScript
  attr_reader :last_ids

  def initialize(owner, *connections)
    @owner = owner
    @connections = connections
    @last_ids = []
  end

  def call(last_event_id)
    @last_ids << last_event_id
    entry = @connections[[@last_ids.length, @connections.length].min - 1]
    raise entry if entry.is_a?(Exception)
    return entry if entry.is_a?(Petstore::Client::ByteStream)

    @owner.bytes(entry)
  end
end

# A source that hands out one of the chunks per read.
class EventStreamChunks
  def initialize(chunks)
    @chunks = chunks.dup
  end

  def read(*)
    @chunks.shift
  end

  def close
    @chunks.clear
  end
end

# The line splitter, the server-sent events parser and the two stream types
# over canned bytes.
describe 'Petstore::Client::EventStream' do
  parallelize_me!

  def bytes(text, status: 200, headers: { 'content-type' => 'text/event-stream' })
    Petstore::Client::ByteStream.new(status_code: status, headers: headers, source: StringIO.new(text))
  end

  def no_content
    bytes('', status: 204, headers: {})
  end

  def chunked(chunks)
    Petstore::Client::ByteStream.new(status_code: 200, headers: { 'content-type' => 'text/event-stream' },
                                     source: EventStreamChunks.new(chunks))
  end

  def parse_body(body)
    parser = Petstore::Client::EventStream::SseParser.new(body, 1024, nil)
    events = []
    while (event = parser.next_event)
      events << event
    end
    events
  end

  # Parses the text whole and one byte at a time, which must give the same events.
  def parse(text)
    events = parse_body(bytes(text))
    _(parse_body(chunked(text.b.each_char.to_a))).must_equal events
    events
  end

  def records(text)
    Petstore::Client::JsonLinesStream.new(source: bytes(text), decoder: nil, max_line_bytes: 1024, method: 'GET',
                                          path: '/items', record_separated: true).to_a
  end

  def parts(text, content_type: 'multipart/mixed; boundary=XYZ')
    Petstore::Client::JsonLinesStream.new(source: bytes(text, headers: { 'content-type' => content_type }), decoder: nil,
                                          max_line_bytes: 1024, method: 'GET', path: '/items').to_a
  end

  def lines(text)
    Petstore::Client::JsonLinesStream.new(source: bytes(text), decoder: nil, max_line_bytes: 1024, method: 'GET',
                                          path: '/items').to_a
  end

  def script(*connections)
    EventStreamScript.new(self, *connections)
  end

  def fast
    Petstore::Client::StreamOptions.new(reconnect_delay: 1)
  end

  def sse(opener, options, decoder: nil, terminator: nil, has_body: false, single_use_body: false)
    Petstore::Client::SseStream.open(opener: opener, decoder: decoder, terminator: terminator, options: options,
                                     has_body: has_body, single_use_body: single_use_body, method: 'GET',
                                     path: '/events')
  end

  def data_of(stream)
    stream.map(&:data)
  end

  def number
    lambda do |text|
      Integer(text, 10)
    rescue ArgumentError => e
      raise Petstore::Client::Errors::SerializationException.new('not a number', e)
    end
  end

  # bhv: streaming002
  it 'a JSON Lines stream yields one decoded item per line and skips blank lines' do
    _(lines("a\n\n  \nb\nc\n")).must_equal %w[a b c]
  end

  # bhv: streaming003
  it 'a JSON Lines stream accepts CRLF line ends and a last line without a newline' do
    _(lines("a\r\nb\r\nc")).must_equal %w[a b c]

    split = Petstore::Client::JsonLinesStream.new(source: chunked(["a\r", "\nb\r", "\n", 'c']), decoder: nil,
                                                  max_line_bytes: 1024, method: 'GET', path: '/items')
    _(split.to_a).must_equal %w[a b c]
  end

  # bhv: streaming004
  it 'a JSON Lines line that does not decode raises a serialization error naming its line' do
    stream = Petstore::Client::JsonLinesStream.new(source: bytes("1\n2\nnope\n4\n"), decoder: number, max_line_bytes: 1024,
                                                   method: 'GET', path: '/items')
    items = []
    failure = assert_raises(Petstore::Client::Errors::SerializationException) { stream.each { |item| items << item } }
    _(items).must_equal [1, 2]
    _(failure.message).must_include 'Line 3 of the JSON Lines response does not decode: '
    _(failure.status_code).must_equal 200
    _(failure.request_path).must_equal '/items'
    _(stream.to_a).must_equal []
    _(stream.to_s).must_include 'lines_read=3'
  end

  # bhv: streaming034
  it 'a JSON sequence stream yields one decoded item per record' do
    _(records("\u001e{\"a\":1}\n\u001e{\"b\":2}\n")).must_equal ['{"a":1}', '{"b":2}']
  end

  # bhv: streaming035
  it 'a JSON sequence record may span several lines' do
    _(records("\u001e{\"a\":\n1}\n\u001e[2,\n3]\n")).must_equal ["{\"a\":\n1}", "[2,\n3]"]
  end

  # bhv: streaming036
  it 'an empty JSON sequence record is skipped' do
    _(records("\u001e\n\u001e{\"a\":1}\n\u001e  \n")).must_equal ['{"a":1}']
  end

  # bhv: streaming037
  it 'a JSON sequence record that does not decode names its record number and ends the stream' do
    stream = Petstore::Client::JsonLinesStream.new(source: bytes("\u001e1\n\u001e2\n\u001enope\n\u001e4\n"), decoder: number,
                                                   max_line_bytes: 1024, method: 'GET', path: '/items', record_separated: true)
    items = []
    failure = assert_raises(Petstore::Client::Errors::SerializationException) { stream.each { |item| items << item } }
    _(items).must_equal [1, 2]
    _(failure.message).must_include 'Record 3 of the JSON sequence response does not decode: '
    _(stream.to_a).must_equal []
  end

  # bhv: streaming038
  it 'a JSON sequence body with no record separator is a serialization error naming the first record' do
    failure = assert_raises(Petstore::Client::Errors::SerializationException) { records("{\"a\":1}\n") }
    _(failure.message).must_include 'Record 1'
  end

  # bhv: streaming039
  it 'a multipart/mixed stream yields one decoded item per part and ignores the preamble and the epilogue' do
    body = "preamble\r\n--XYZ\r\nContent-Type: application/json\r\n\r\na\r\n--XYZ\r\n\r\nb\r\n--XYZ--\r\nepilogue\r\n"
    _(parts(body)).must_equal %w[a b]
  end

  # bhv: merged275
  it 'the first boundary parameter of a multipart mixed response is used and a lone quote stays in the boundary' do
    both = "--A\n\na\n--A--\n--B\n\nb\n--B--\n"
    _(parts(both, content_type: 'multipart/mixed; boundary=A; boundary=B')).must_equal %w[a]
    _(parts("--\"A\n\na\n--\"A--\n", content_type: 'multipart/mixed; boundary="A')).must_equal %w[a]
    _(parts("--\"\n\na\n--\"--\n", content_type: 'multipart/mixed; boundary="')).must_equal %w[a]
    _(parts("--X\"Y\n\na\n--X\"Y--\n", content_type: 'multipart/mixed; boundary=X"Y')).must_equal %w[a]
  end

  # bhv: streaming040
  it 'a multipart part may span several lines' do
    _(parts("--XYZ\n\n{\"a\":\n1}\n--XYZ--\n")).must_equal ["{\"a\":\n1}"]
  end

  # bhv: streaming041
  it 'an empty multipart part is skipped' do
    _(parts("--XYZ\n\n\n--XYZ\n\na\n--XYZ\n\n  \n--XYZ--\n")).must_equal %w[a]
  end

  # bhv: streaming042
  it 'a multipart part that does not decode names its part number and ends the stream' do
    body = "--XYZ\n\n1\n--XYZ\n\n2\n--XYZ\n\nnope\n--XYZ\n\n4\n--XYZ--\n"
    stream = Petstore::Client::JsonLinesStream.new(
      source: bytes(body, headers: { 'content-type' => 'multipart/mixed; boundary="XYZ"' }), decoder: number,
      max_line_bytes: 1024, method: 'GET', path: '/items'
    )
    items = []
    failure = assert_raises(Petstore::Client::Errors::SerializationException) { stream.each { |item| items << item } }
    _(items).must_equal [1, 2]
    _(failure.message).must_include 'Part 3'
    _(stream.to_a).must_equal []
  end

  # bhv: streaming043
  it 'a multipart body whose last part has no closing delimiter is still decoded' do
    _(parts("--XYZ\n\na\n--XYZ\n\nb")).must_equal %w[a b]
    _(parts("--XYZ\n\na\n--XYZ\n\nb\n")).must_equal %w[a b]
  end

  # bhv: streaming044
  it 'a multipart/mixed response with no boundary is a serialization error' do
    stream = Petstore::Client::JsonLinesStream.new(
      source: bytes("--XYZ\n\na\n--XYZ--\n", headers: { 'content-type' => 'multipart/mixed' }), decoder: nil,
      max_line_bytes: 1024, method: 'GET', path: '/items'
    )
    failure = assert_raises(Petstore::Client::Errors::SerializationException) { stream.to_a }
    _(failure.message).must_include 'no boundary'
    _(stream.to_a).must_equal []
  end

  # bhv: streaming045
  it 'a JSON stream is read in the framing of its response content type' do
    stream = Petstore::Client::JsonLinesStream.new(source: bytes("1\n2\n", headers: { 'content-type' => 'application/jsonl' }),
                                                   decoder: nil, max_line_bytes: 1024, method: 'GET', path: '/items',
                                                   record_separated: true)
    _(stream.to_a).must_equal %w[1 2]
    _(parts("\u001e1\n\u001e2\n", content_type: 'application/json-seq; charset=utf-8')).must_equal %w[1 2]
  end

  # bhv: streaming801
  it 'a null item of a json lines or json sequence stream raises the serialization error naming its line or record' do
    decoder = ->(text) { JSON.parse(text) }
    lines_stream = Petstore::Client::JsonLinesStream.new(source: bytes("{\"a\":1}\nnull\n{\"b\":2}\n"), decoder: decoder,
                                                         max_line_bytes: 1024, method: 'GET', path: '/items')
    items = []
    failure = assert_raises(Petstore::Client::Errors::SerializationException) { lines_stream.each { |item| items << item } }
    _(items).must_equal [{ 'a' => 1 }]
    _(failure.message).must_equal 'Line 2 of the JSON Lines response does not decode: the item is null'
    _(lines_stream.to_a).must_equal []

    sequence = Petstore::Client::JsonLinesStream.new(source: bytes("\u001e{\"a\":1}\n\u001enull\n\u001e{\"b\":2}\n"), decoder: decoder,
                                                     max_line_bytes: 1024, method: 'GET', path: '/items',
                                                     record_separated: true)
    items = []
    failure = assert_raises(Petstore::Client::Errors::SerializationException) { sequence.each { |item| items << item } }
    _(items).must_equal [{ 'a' => 1 }]
    _(failure.message).must_equal 'Record 2 of the JSON sequence response does not decode: the item is null'
    _(sequence.to_a).must_equal []
  end

  # bhv: streaming005
  it 'a line or event longer than the limit raises a serialization error and ends the stream' do
    line_stream = Petstore::Client::JsonLinesStream.new(source: bytes("ok\n#{'x' * 50}\nlater\n"), decoder: nil,
                                                        max_line_bytes: 10, method: 'GET', path: '/items')
    items = []
    long_line = assert_raises(Petstore::Client::Errors::SerializationException) { line_stream.each { |item| items << item } }
    _(long_line.message).must_include 'Line 2 of the JSON Lines response is too long: A line is longer than 10 bytes'
    _(items).must_equal ['ok']
    _(line_stream.to_a).must_equal []

    events = sse(script("data: #{'y' * 50}\n\n"), Petstore::Client::StreamOptions.new(max_event_bytes: 10))
    long_event = assert_raises(Petstore::Client::Errors::SerializationException) { events.to_a }
    _(long_event.message).must_include 'An event of the stream is too long: A line is longer than 10 bytes'
    _(events.to_a).must_equal []
  end

  # bhv: sse001
  it 'an SSE stream yields the id event data and retry of each event with message as default' do
    events = parse("id: 7\nevent: tick\nretry: 250\ndata: one\n\ndata: two\n\n")
    _(events.size).must_equal 2
    _(events[0]).must_equal Petstore::Client::EventStream::RawEvent.new(id: '7', event: 'tick', data: 'one', retry: 250)
    _(events[1].event).must_equal 'message'
    _(events[1].data).must_equal 'two'
    _(events[1].id).must_equal '7'
    _(events[1].retry).must_equal 250

    stream = sse(script("id: 7\nevent: tick\nretry: 250\ndata: one\n\n"), fast)
    event = stream.first
    stream.close
    _(event.id).must_equal '7'
    _(event.event).must_equal 'tick'
    _(event.data).must_equal 'one'
    _(event.retry).must_equal 250
    _(event.raw).must_equal 'one'
  end

  # bhv: sse002
  it 'an SSE stream joins consecutive data lines with a newline and skips comment lines' do
    events = parse(": a comment\ndata: one\n: another\ndata: two\n\n")
    _(events.size).must_equal 1
    _(events[0].data).must_equal "one\ntwo"
  end

  # bhv: sse003
  it 'an SSE stream drops a leading byte order mark and accepts CR LF and CRLF line ends' do
    ["\n", "\r", "\r\n"].each_case do |ending|
      events = parse("﻿data: a#{ending}data:  b#{ending}#{ending}")
      _(events.size).must_equal 1
      _(events[0].data).must_equal "a\n b"
    end
    _(parse("data:x\n\n")[0].data).must_equal 'x'
    _(parse("\uFEFFdata: caf\u00e9\r\ndata: b\r\n\r\n")[0].data).must_equal "caf\u00e9\nb"
  end

  # bhv: sse004
  it 'an SSE event with an empty data buffer is not delivered but its id is kept' do
    parser = Petstore::Client::EventStream::SseParser.new(bytes("id: 9\n\n"), 1024, nil)
    _(parser.next_event).must_be_nil
    _(parser.last_event_id).must_equal '9'
  end

  # bhv: sse005
  it 'an SSE data payload that does not decode raises a serialization error and ends the stream' do
    stream = sse(script("data: 1\n\ndata: oops\n\ndata: 3\n\n"), fast, decoder: number)
    seen = []
    assert_raises(Petstore::Client::Errors::SerializationException) { stream.each { |event| seen << event.data } }
    _(seen).must_equal [1]
    _(stream.to_a).must_equal []
  end

  # bhv: sse008
  it 'an SSE reconnect waits the server retry value else a delay that doubles up to a cap' do
    wait = Petstore::Client::SseStream.method(:reconnect_wait_ms)
    _(wait.call(3, 1000, 250, nil, 0.0)).must_equal 250
    _(wait.call(1, 1000, nil, nil, 0.0)).must_equal 1000
    _(wait.call(2, 1000, nil, nil, 0.0)).must_equal 2000
    _(wait.call(3, 1000, nil, nil, 0.0)).must_equal 4000
    _(wait.call(10, 1000, nil, nil, 0.0)).must_equal 30_000
    _(wait.call(1, 1000, nil, nil, 1.0)).must_equal 750
    _(wait.call(1, 1000, nil, 5000, 0.0)).must_equal 5000
  end

  # bhv: sse009
  it 'an SSE GET stream stops after five consecutive failed reconnects by default and raises the last failure' do
    connections = script('')
    stream = sse(connections, fast)
    assert_raises(Petstore::Client::Errors::StreamException) { stream.to_a }
    _(connections.last_ids.length).must_equal 6
  end

  # bhv: sse010
  it 'an SSE reconnect counter resets after an event is received' do
    connections = script("data: a\n\n", "data: b\n\n", "data: c\n\n", '')
    stream = sse(connections, Petstore::Client::StreamOptions.new(reconnect_delay: 1, max_reconnects: 1))
    seen = []
    assert_raises(Petstore::Client::Errors::StreamException) { stream.each { |event| seen << event.data } }
    _(seen).must_equal %w[a b c]
  end

  # bhv: sse011
  it 'an SSE stream does not reconnect after a 204, a 4xx status or a response that is not text/event-stream' do
    none = script(no_content)
    _(data_of(sse(none, fast))).must_equal []
    _(none.last_ids.length).must_equal 1

    refused = script("data: a\n\n", Petstore::Client::Errors::ApiException.new(status_code: 404, message: 'missing',
                                                                               response_headers: {}, response_body: '{}'))
    failure = assert_raises(Petstore::Client::Errors::ApiException) { data_of(sse(refused, fast)) }
    _(failure.status_code).must_equal 404

    wrong_type = script("data: a\n\n", bytes('', headers: { 'content-type' => 'text/html' }))
    refused_type = assert_raises(Petstore::Client::Errors::SerializationException) { data_of(sse(wrong_type, fast)) }
    _(refused_type.message).must_equal "Unexpected response Content-Type 'text/html' for /events: expected text/event-stream"
    _(wrong_type.last_ids.length).must_equal 2
  end

  # bhv: sse030
  it 'a max reconnects below minus one is refused before any request is sent' do
    values = [-2, -5, 1.5] # : Array[untyped]
    values.each do |value|
      connections = script("data: a\n\n")
      refusal = assert_raises(ArgumentError) do
        sse(connections, Petstore::Client::StreamOptions.new(max_reconnects: value))
      end
      _(refusal.message).must_equal "Invalid maxReconnects: must be -1 or more (got #{value})"
      _(connections.last_ids).must_equal []
    end
  end

  # bhv: sse031
  it 'a negative reconnect delay is refused before any request is sent' do
    [-1].each do |value|
      connections = script("data: a\n\n")
      refusal = assert_raises(ArgumentError) do
        sse(connections, Petstore::Client::StreamOptions.new(reconnect_delay: value))
      end
      _(refusal.message).must_equal "Invalid reconnectDelay: must not be negative (got #{value})"
      _(connections.last_ids).must_equal []
    end
  end

  # bhv: sse032
  it 'a max event bytes of zero or below is refused before any request is sent' do
    values = [0, -1, 1.5] # : Array[untyped]
    values.each do |value|
      connections = script("data: a\n\n")
      refusal = assert_raises(ArgumentError) do
        sse(connections, Petstore::Client::StreamOptions.new(max_event_bytes: value))
      end
      _(refusal.message).must_equal "Invalid maxEventBytes: must be positive (got #{value})"
      _(connections.last_ids).must_equal []
    end
  end

  # bhv: sse033
  it 'an event stream reconnect reads the retry after header by the same grammar' do
    { '1.5' => 1501, 'Sunday, 06-Nov-94 08:49:47 GMT' => 1, '1e1' => 3 }.each do |value, millis|
      busy = Petstore::Client::Errors::ApiException.new(status_code: 503, message: 'busy',
                                                        response_headers: { 'retry-after' => value }, response_body: '{}')
      clock = FakeClock.new
      stream = Petstore::Client::SseStream.open(opener: script("data: a\n\n", busy, no_content), decoder: nil, terminator: nil,
                                                options: fast, has_body: false, method: 'GET', path: '/events',
                                                clock: clock, jitter: false)

      _(data_of(stream)).must_equal ['a']
      _((clock.sleeps.sum * 1000).round).must_equal millis, value
    end
  end

  # bhv: sse014
  it 'an SSE retry field that is not digits and an id containing NUL are ignored' do
    parser = Petstore::Client::EventStream::SseParser.new(bytes("retry: 12x\nid: a\0b\ndata: x\n\n"), 1024, nil)
    event = parser.next_event
    _(event.data).must_equal 'x'
    _(event.id).must_be_nil
    _(parser.server_retry).must_be_nil
  end

  # bhv: sse016
  it 'an SSE request with a body is reconnected only when reconnect is on never a single use body' do
    off = script("data: a\n\n", "data: b\n\n")
    _(data_of(sse(off, fast, has_body: true))).must_equal ['a']
    _(off.last_ids.length).must_equal 1

    on = script("data: a\n\n", "data: b\n\n", no_content)
    reconnecting = Petstore::Client::StreamOptions.new(reconnect_delay: 1, max_reconnects: 2)
    _(data_of(sse(on, reconnecting, has_body: true))).must_equal %w[a b]

    once = script("data: a\n\n", "data: b\n\n", no_content)
    persistent = Petstore::Client::StreamOptions.new(reconnect_delay: 1, max_reconnects: 5)
    _(data_of(sse(once, persistent, has_body: true, single_use_body: true))).must_equal ['a']
    _(once.last_ids.length).must_equal 1
  end

  # bhv: sse017
  it 'an SSE event with an id and no data is not dispatched but updates the last event id' do
    connections = script("data: a\nid: 1\n\nid: 2\n\n", "data: b\nid: 3\n\n", no_content)
    _(data_of(sse(connections, fast))).must_equal %w[a b]
    _(connections.last_ids.first(2)).must_equal ['', '2']
  end

  # bhv: sse019
  it 'an SSE event cut off by the end of the connection is discarded' do
    events = parse("data: whole\n\ndata: cut off\n")
    _(events.size).must_equal 1
    _(events[0].data).must_equal 'whole'
    _(parse('data: no newline at all')).must_be_empty
  end

  # bhv: sse021
  it 'the configured SSE terminator ends the stream and is not delivered' do
    stream = sse(script("data: a\n\ndata: [DONE]\n\ndata: b\n\n"), fast, terminator: '[DONE]')
    _(data_of(stream)).must_equal ['a']
    _(stream.to_s).must_include 'events_delivered=1 '
  end

  # bhv: sse022
  it 'an SSE error event raises the API error with the status and data and is not reconnected' do
    connections = script("event: update\ndata: fine\n\nevent: error\ndata: {\"why\":\"bad\"}\n\n", "data: again\n\n")
    events = sse(connections, fast).each
    _(events.next.event).must_equal 'update'
    failure = assert_raises(Petstore::Client::Errors::ApiException) { events.next }
    _(failure.status_code).must_equal 200
    _(failure.response_body).must_equal '{"why":"bad"}'
    _(connections.last_ids.length).must_equal 1
    assert_raises(StopIteration) { events.next }
  end

  # bhv: sse023
  it 'an unknown SSE field is ignored' do
    events = parse("mystery: 1\ndata: x\nanother\n\n")
    _(events.size).must_equal 1
    _(events[0].data).must_equal 'x'
  end

  # bhv: merged127
  it 'an event stream exposes the id of the last event it read' do
    connections = script("data: a\nid: 1\n\ndata: b\n\ndata: c\nid: 7\n\nid: 9\n\n", no_content)
    stream = sse(connections, fast)
    _(stream.last_event_id).must_equal ''
    events = stream.each
    _(events.next.data).must_equal 'a'
    _(stream.last_event_id).must_equal '1'
    _(events.next.data).must_equal 'b'
    _(stream.last_event_id).must_equal '1'
    _(events.next.data).must_equal 'c'
    _(stream.last_event_id).must_equal '7'
    assert_raises(StopIteration) { events.next }
    _(stream.last_event_id).must_equal '9'

    resumed = sse(script("data: c\n\n"), Petstore::Client::StreamOptions.new(reconnect_delay: 1, last_event_id: '3'))
    _(resumed.last_event_id).must_equal '3'
    resumed.close
  end

  # bhv: merged128
  it 'an event stream read after it was closed ends with no items' do
    connections = script("data: a\n\ndata: b\n\n")
    stream = sse(connections, fast)
    stream.close
    _(stream.to_a).must_equal []
    _(connections.last_ids.length).must_equal 1

    lines_stream = Petstore::Client::JsonLinesStream.new(source: bytes("a\nb\n"), decoder: nil, max_line_bytes: 1024,
                                                         method: 'GET', path: '/items')
    lines_stream.close
    _(lines_stream.to_a).must_equal []
  end

  # bhv: merged335
  it 'the text form of an event shows its name and id and never its data' do
    event = Petstore::Client::ServerSentEvent.new(id: '7', event: 'tick', data: 'secret-payload', retry: 250,
                                                  raw: 'secret-payload')

    _(event.to_s).must_equal '#<Petstore::Client::ServerSentEvent event=tick id=7>'
    _(event.inspect).must_equal event.to_s
    _(event.to_s).wont_include 'secret-payload'
  end

  # bhv: merged337
  it 'the text form of a stream counts the items it has delivered' do
    raw = bytes('abc')
    _(raw.to_s).must_equal '#<Petstore::Client::ByteStream status_code=200 bytes_delivered=0>'
    raw.read_all
    _(raw.to_s).must_equal '#<Petstore::Client::ByteStream status_code=200 bytes_delivered=3>'

    lines_stream = Petstore::Client::JsonLinesStream.new(source: bytes("a\nb\n"), decoder: nil, max_line_bytes: 1024,
                                                         method: 'GET', path: '/items')
    _(lines_stream.to_s).must_equal '#<Petstore::Client::JsonLinesStream status_code=200 lines_read=0>'
    items = lines_stream.each
    items.next
    _(lines_stream.to_s).must_equal '#<Petstore::Client::JsonLinesStream status_code=200 lines_read=1>'
    items.next
    _(lines_stream.to_s).must_equal '#<Petstore::Client::JsonLinesStream status_code=200 lines_read=2>'

    options = Petstore::Client::StreamOptions.new(reconnect_delay: 1, last_event_id: '3', max_reconnects: 0)
    stream = sse(script("id: 7\ndata: a\n\ndata: b\n\n"), options)
    shown = '#<Petstore::Client::SseStream status_code=200 events_delivered=%d last_event_id=%s>'
    _(stream.to_s).must_equal format(shown, 0, '3')
    events = stream.each
    events.next
    _(stream.to_s).must_equal format(shown, 1, '7')
    events.next
    _(stream.to_s).must_equal format(shown, 2, '7')
    stream.close
  end

  # bhv: streaming047
  it 'closing an SSE stream ends a read that is in progress' do
    stream = sse(script("data: a\n\ndata: b\n\n"), fast)
    seen = []
    stream.each do |event|
      seen << event.data
      stream.close
    end
    _(seen).must_equal %w[a]
    stream.close

    connections = script("data: c\n\n")
    holder = nil
    opener = lambda do |last_event_id|
      holder&.close
      connections.call(last_event_id)
    end
    holder = sse(opener, fast)
    _(data_of(holder)).must_equal %w[c]
    _(connections.last_ids.length).must_equal 2
  end
end
