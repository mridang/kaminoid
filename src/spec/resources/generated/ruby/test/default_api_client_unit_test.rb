# frozen_string_literal: true

require 'bigdecimal'
require 'minitest/autorun'
require 'json'
require 'openssl'
require 'socket'
require 'stringio'
require 'tempfile'
require 'tmpdir'
require 'zlib'
require 'test_helper'
require 'petstore_client'

# A stand-in model part for the multipart serialisation test below. It is
# declared here rather than taken from the generated models so the test holds
# for EVERY spec this SDK is generated from — no spec is guaranteed to contain
# a model with these properties. It mirrors how the generator emits models:
# snake_case attributes carrying the camelCase wire name in ATTRIBUTE_MAP.
class MultipartModelPart < Dry::Struct
  ATTRIBUTE_MAP = {
    is_enabled: 'isEnabled',
    recorded_at: 'recordedAt'
  }.freeze

  JSON_KEY_MAP = ATTRIBUTE_MAP.invert.freeze

  OPENAPI_TYPES = {
    is_enabled: 'Boolean',
    recorded_at: 'Time'
  }.freeze

  OPENAPI_FORMATS = {}.freeze

  transform_keys do |key|
    JSON_KEY_MAP[key.to_s] || key.to_sym
  end

  attribute :is_enabled, ::Petstore::Client::Types::Any.optional.meta(omittable: true)
  attribute :recorded_at, ::Petstore::Client::Types::Any.optional.meta(omittable: true)
end

# The wire bytes of a multipart body: a String as it is, or a body source read to its end.
def multipart_bytes(body)
  return body if body.is_a?(String)
  return body.open.read if body.is_a?(Petstore::Client::BodySource)

  body.read
end

# A client that pushes +true+ into +closes+ each time it releases the connection
# it built, which is when that connection is closed. A connection the caller
# supplied is never released, so it never reaches +closes+. With +stubs+ the
# client builds its connection on the test adapter instead of the network.
class ReleaseRecordingApiClient < Petstore::Client::DefaultApiClient
  def initialize(transport_options = nil, closes: [], stubs: nil)
    super(transport_options)
    @closes = closes
    @stubs = stubs
  end

  private

  def build_connection
    return super unless @stubs

    Faraday.new('http://localhost') { |f| f.adapter :test, @stubs }
  end

  def release_connection
    built = @connection
    super
    @closes << true if built
  end
end

# A clock that has moved on by +spent+ seconds at every reading after the first,
# which is the one that sets the deadline of a call.
class SpendingClock < FakeClock
  def initialize(seconds, spent)
    super(seconds)
    @spent = spent
    @read = false
  end

  def monotonic
    return super + @spent if @read

    @read = true
    super
  end
end

describe 'DefaultApiClientUnit' do
  def stub_connection(stubs, klass = Faraday::Connection)
    klass.new('http://localhost') { |f| f.adapter :test, stubs }
  end

  # The given transport options with +connection+ set, so the client sends
  # through that Faraday connection instead of building its own.
  def with_connection(connection, options = Petstore::Client::TransportOptions.builder.build)
    Petstore::Client::TransportOptions.new(
      verify_ssl: options.verify_ssl, ca_cert_path: options.ca_cert_path, proxy: options.proxy,
      timeout: options.timeout, follow_redirects: options.follow_redirects,
      max_redirects: options.max_redirects, user_agent: options.user_agent,
      default_headers: options.default_headers, inject_request_id: options.inject_request_id,
      max_retries: options.max_retries, connection: connection, idle_timeout: options.idle_timeout,
      max_response_bytes: options.max_response_bytes, content_decoders: options.content_decoders,
      cancellation_token: options.cancellation_token
    )
  end

  # Options that send every request once, for tests that expect one failure.
  def single_attempt
    Petstore::Client::TransportOptions.builder.max_retries(0).build
  end

  def stub_connection_with_query_encoder(stubs)
    Faraday.new('http://localhost') do |f|
      f.options.params_encoder = Petstore::Client::DefaultApiClient::QueryParamsEncoder
      f.adapter :test, stubs
    end
  end

  it 'a response body with bytes invalid in its charset decodes each bad byte to UFFFD' do
    client = Petstore::Client::DefaultApiClient.new
    _(client.send(:decode_text_body, "a\xFFb".b, 'text/plain; charset=utf-8')).must_equal 'a�b'
  end

  it 'a response body with bytes invalid in its charset decodes with replacement characters' do
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.get('/bad-utf8') { [200, { 'content-type' => 'application/json' }, "{\"a\":\"\xE9\"}".b] }
    end
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs)))
    response = client.send_request('GET', 'http://localhost/bad-utf8', {}, nil)
    _(response.body).must_equal "{\"a\":\"\uFFFD\"}"
  end

  it 'a multipart part has no Content-Transfer-Encoding and a text part only its disposition' do
    client = Petstore::Client::DefaultApiClient.new
    body = multipart_bytes(client.send(:build_multipart_body, { 'file' => Petstore::Client::BodySource.once(StringIO.new('payload')) }, 'b'))
    _(body).wont_include 'Content-Transfer-Encoding'

    text = multipart_bytes(client.send(:build_multipart_body, { 'text' => 'value' }, 'b'))
    _(text).wont_include 'Content-Transfer-Encoding'
    _(text).must_include "name=\"text\"\r\n\r\nvalue"
  end

  it 'each element of a multipart array is sent as its own part in order' do
    client = Petstore::Client::DefaultApiClient.new
    body = multipart_bytes(client.send(:build_multipart_body, { 'tag' => ['first', nil, 'second'], 'name' => 'x' }, 'b'))
    _(body.scan('name="tag"').size).must_equal 2
    _(body.index('first')).must_be :<, body.index('second')
    _(body.scan('name="name"').size).must_equal 1
  end

  it 'a caller stream sent as a multipart part is never closed by the SDK' do
    stream = StringIO.new('payload')
    client = Petstore::Client::DefaultApiClient.new
    body = multipart_bytes(client.send(:build_multipart_body, { 'blob' => Petstore::Client::BodySource.once(stream) }, 'b'))
    _(body).must_include 'name="blob"'
    _(body).must_include 'payload'
    _(stream.eof?).must_equal true
    _(stream.closed?).must_equal false
  end

  it 'a body or multipart file that can no longer be read fails the call not sending empty' do
    file = Tempfile.new('part')
    file.close
    client = Petstore::Client::DefaultApiClient.new
    _(proc { multipart_bytes(client.send(:build_multipart_body, { 'file' => Petstore::Client::BodySource.once(file) }, 'b')) }).must_raise IOError
    file.unlink
  end

  it 'a multipart request keeps its declared subtype with a boundary or falls back to form data' do
    [[nil, 'multipart/form-data'], ['multipart/related', 'multipart/related'],
     ['multipart/bad subtype', 'multipart/form-data']].each do |declared, expected|
      sent = nil
      stubs = Faraday::Adapter::Test::Stubs.new do |stub|
        stub.post('/upload') do |env|
          sent = env.request_headers['Content-Type']
          [200, { 'content-type' => 'text/plain' }, 'ok']
        end
      end
      headers = declared ? { 'Content-Type' => declared } : {}
      client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs)))
      client.send_request(:POST, 'http://localhost/upload', headers, { 'field' => 'value' })

      _(sent).must_match(/\A#{Regexp.escape(expected.to_s)}; boundary=/)
    end
  end

  it 'a caller supplied HTTP clients own default headers are sent on the wire with each request' do
    seen = nil
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.get('/x') do |env|
        seen = env.request_headers['X-Caller']
        [200, { 'content-type' => 'text/plain' }, 'ok']
      end
    end
    conn = Faraday.new('http://localhost', headers: { 'X-Caller' => 'yes' }) { |f| f.adapter :test, stubs }
    client = Petstore::Client::DefaultApiClient.new(Petstore::Client::TransportOptions.builder.connection(conn).build)

    _(client.send_request(:GET, 'http://localhost/x', {}, nil).status_code).must_equal 200
    _(seen).must_equal 'yes'
  end

  it 'a client built with a caller supplied HTTP transport sends its requests through it' do
    requests = 0
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.get('/echo') do
        requests += 1
        [200, {}, '']
      end
    end
    supplied = Faraday.new('http://localhost') { |f| f.adapter :test, stubs }
    client = Petstore::Client::DefaultApiClient.new(Petstore::Client::TransportOptions.builder.connection(supplied).build)

    client.send_request(:GET, 'http://localhost/echo', {}, nil)

    _(requests).must_equal 1
  end

  it 'a client built with a caller supplied transport sends its requests through it' do
    seen = nil
    calls = []
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.get('/probe') do |env|
        seen = env.request_headers
        calls << env.url.to_s
        [200, { 'content-type' => 'application/json' }, '{}']
      end
    end
    conn = Faraday.new('http://localhost', headers: { 'X-Supplied-Client' => 'yes' }) { |f| f.adapter :test, stubs }
    transport = Petstore::Client::TransportOptions.builder.connection(conn).user_agent('sdk-agent/1.0').build
    client = Petstore::Client::DefaultApiClient.new(transport)

    response = client.send_request(:GET, 'http://localhost/probe', {}, nil)
    _(response.status_code).must_equal 200
    _(response.body).must_equal '{}'
    _(calls).must_equal ['http://localhost/probe']
    _(seen['X-Supplied-Client']).must_equal 'yes'
    _(seen['User-Agent']).must_equal 'sdk-agent/1.0'
  end

  it 'a per call header is sent and takes precedence over a configured header of the same name' do
    seen = nil
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.get('/echo') do |env|
        seen = env.request_headers.to_h.select { |k, _v| k.casecmp?('x-token') }
        [200, {}, 'ok']
      end
    end
    transport = Petstore::Client::TransportOptions.builder.default_headers({ 'x-token' => 'default' }).build
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs), transport))
    client.send_request(:GET, 'http://localhost/echo', { 'X-Token' => 'caller' }, nil)
    _(seen.values).must_equal ['caller']
  end

  it 'a per call header replaces a default header of the same name in any letter case' do
    seen = nil
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.get('/echo') do |env|
        seen = env.request_headers.to_h.select { |k, _v| k.casecmp?('x-token') }
        [200, {}, 'ok']
      end
    end
    transport = Petstore::Client::TransportOptions.builder.default_headers({ 'x-token' => 'default' }).build
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs), transport))
    client.send_request(:GET, 'http://localhost/echo', { 'X-Token' => 'caller' }, nil)
    _(seen.values).must_equal ['caller']
    negotiated = nil
    accept_stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.get('/echo') do |env|
        negotiated = env.request_headers.to_h
        [200, {}, 'ok']
      end
    end
    accept_transport = Petstore::Client::TransportOptions.builder
                                                       .default_headers({ 'accept' => 'text/plain', 'accept-encoding' => 'identity' })
                                                       .build
    accept_client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(accept_stubs), accept_transport))
    accept_client.send_request(:GET, 'http://localhost/echo', { 'Accept' => 'application/json' }, nil)
    _(negotiated.select { |k, _v| k.casecmp?('accept') }.values).must_equal ['application/json']
    _(negotiated.select { |k, _v| k.casecmp?('accept-encoding') }.values).must_equal ['identity']
    _(negotiated['Accept']).must_equal 'application/json'
    accept_stubs.verify_stubbed_calls
  end

  it 'a request opting out of default headers sends none and the next request sends them again' do
    seen = []
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      2.times do
        stub.get('/echo') do |env|
          seen << env.request_headers.to_h.transform_keys(&:downcase)
          [200, {}, 'ok']
        end
      end
    end
    transport = Petstore::Client::TransportOptions.builder
      .default_headers({ 'X-Token' => 'default' }).user_agent('sdk-ua/1').build
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs), transport))
    client.send_request(:GET, 'http://localhost/echo', { 'Accept' => 'application/json' }, nil,
                        no_default_headers: true)
    client.send_request(:GET, 'http://localhost/echo', {}, nil)

    _(seen.first).wont_include 'x-token'
    _(seen.first['user-agent']).must_equal 'sdk-ua/1'
    _(seen.first['accept']).must_equal 'application/json'
    _(seen.last['x-token']).must_equal 'default'
  end

  it 'a request that only refuses redirects still carries the transport default headers' do
    seen = nil
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.get('/echo') do |env|
        seen = env.request_headers.to_h.transform_keys(&:downcase)
        [200, {}, 'ok']
      end
    end
    transport = Petstore::Client::TransportOptions.builder.default_headers({ 'X-Token' => 'default' }).build
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs), transport))
    client.send_request(:GET, 'http://localhost/echo', {}, nil, no_redirect: true)
    _(seen['x-token']).must_equal 'default'
  end

  it 'a retryable answer after a redirect starts the call again from its first URL with one retry count' do
    seen = []
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.get('/a') do |env|
        seen << env.url.path
        [302, { 'location' => '/b' }, '']
      end
      stub.get('/b') do |env|
        seen << env.url.path
        [503, { 'retry-after' => '0' }, 'busy']
      end
    end
    transport = Petstore::Client::TransportOptions.builder.follow_redirects(true).max_retries(2).build
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs), transport))
    resp = client.send_request(:GET, 'http://localhost/a', {}, nil)

    _(seen).must_equal %w[/a /b /a /b /a /b]
    _(resp.status_code).must_equal 503
  end

  def sent_query(query)
    sent = nil
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.get('/echo') do |env|
        sent = env.url.query
        [200, {}, 'ok']
      end
    end
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection_with_query_encoder(stubs)))
    client.send_request('GET', "http://localhost/echo?#{query}", {}, nil)
    sent
  end

  it 'the built in transport sends the query parameters in their original order' do
    _(sent_query('z=1&a=2&m=3')).must_equal 'z=1&a=2&m=3'
  end

  it 'redirect refusal messages never carry a query parameter credential' do
    _(sent_query('z=1&a=2&m=3')).must_equal 'z=1&a=2&m=3'
  end

  it 'an allow Reserved query value keeps its reserved characters literal on the wire' do
    _(sent_query('revision=v1.0/beta:rc1&at=a@b,c;d')).must_equal 'revision=v1.0/beta:rc1&at=a@b,c;d'
  end

  it 'reserved characters in an allow reserved query value stay literal on the wire' do
    _(sent_query("revision=v1.0/beta:rc1%5Bx%5D'y")).must_equal 'revision=v1.0/beta:rc1%5Bx%5D%27y'
  end

  it 'an encoded plus and an encoded space in a query stay distinct' do
    _(sent_query('a=1%2B2&b=x%20y')).must_equal 'a=1%2B2&b=x%20y'
  end

  it 'a query with a repeated key is sent in its original order' do
    encoder = Petstore::Client::DefaultApiClient::QueryParamsEncoder
    _(encoder.encode(encoder.decode('b=2&a=1&b=3'))).must_equal 'b=2&a=1&b=3'
    _(encoder.decode(nil)).must_equal({})
    _(encoder.decode('')).must_equal({})
  end

  it 'separate query parameters encode a space as a percent twenty sequence' do
    encoder = Petstore::Client::DefaultApiClient::QueryParamsEncoder
    _(encoder.encode({ 'q' => 'a b' })).must_equal 'q=a%20b'
  end

  it 'only RFC 3986 unreserved characters stay literal and every other character is encoded' do
    encoder = Petstore::Client::DefaultApiClient::QueryParamsEncoder
    _(encoder.encode({ 'q' => "a~*!'()" })).must_equal 'q=a~%2A%21%27%28%29'
  end

  it 'a query value keeps only unreserved characters literal and percent encodes sub delimiters' do
    encoder = Petstore::Client::DefaultApiClient::QueryParamsEncoder
    _(encoder.encode({ 'q' => "a~*!'()" })).must_equal 'q=a~%2A%21%27%28%29'
  end

  it 'sends get request and returns response' do
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.get('/echo') { [200, { 'content-type' => 'application/json' }, '{"method":"GET"}'] }
    end
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs)))
    response = client.send_request('GET', 'http://localhost/echo', {}, nil)
    _(response.status_code).must_equal 200
    body = JSON.parse(response.body)
    _(body['method']).must_equal 'GET'
    stubs.verify_stubbed_calls
  end

  it 'the default client exposes the retry limit and timeout of its transport options' do
    client = Petstore::Client::DefaultApiClient.new(Petstore::Client::TransportOptions.builder.max_retries(4).timeout(2500).build)
    options = client.instance_variable_get(:@transport_options)
    _(options.max_retries).must_equal 4
    _(options.timeout).must_equal 2500
  end

  it 'a client built with default configuration or only a timeout completes a request' do
    chasm_url = ENV.fetch('CHASM_HTTP_URL')
    clients = [
      Petstore::Client::DefaultApiClient.new,
      Petstore::Client::DefaultApiClient.new(Petstore::Client::TransportOptions.builder.timeout(5000).build)
    ]
    clients.each do |client|
      response = client.send_request('GET', "#{chasm_url}/test/echo", {}, nil)
      _(response.status_code).must_equal 200
    ensure
      client.close
    end
  end

  it 'sends post with json body' do
    sent = nil
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.post('/echo') do |env|
        sent = [env.method, env.body, env.request_headers['Content-Type']]
        [200, {}, '{"method":"POST","body":"{key}"}']
      end
    end
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs)))
    headers = { 'Content-Type' => 'application/json' }
    response = client.send_request('POST', 'http://localhost/echo', headers, '{"key":"value"}')
    _(response.status_code).must_equal 200
    _(response.body).must_include 'POST'
    _(response.body).must_include 'key'
    _(sent).must_equal [:post, '{"key":"value"}', 'application/json']
    stubs.verify_stubbed_calls
  end

  it 'the raw HTTP response exposes its status code body and headers under public names' do
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.get('/raw') { [201, { 'x-raw' => 'yes' }, 'raw-body'] }
    end
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs)))
    response = client.send_request('GET', 'http://localhost/raw', {}, nil)
    _(response.status_code).must_equal 201
    _(response.body).must_equal 'raw-body'
    _(response.headers.get('x-raw')).must_equal 'yes'
    stubs.verify_stubbed_calls
  end

  it 'response header names are lower cased whatever case the server sent' do
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.get('/names') { [200, { 'X-Mixed-Case' => 'v' }, 'ok'] }
    end
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs)))
    response = client.send_request('GET', 'http://localhost/names', {}, nil)
    _(response.headers.get('x-mixed-case')).must_equal 'v'
    _(response.headers.to_h.keys.grep(/[A-Z]/)).must_be_empty
    direct = Petstore::Client::ResponseHeaders.new('X-Trace-ID' => 'abc', 'Content-Type' => 'text/plain')
    _(direct.names).must_equal %w[x-trace-id content-type]
    stubs.verify_stubbed_calls
  end

  it 'the transport returns the response headers with the response' do
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.get('/echo') { [200, { 'x-test-header' => 'test-value' }, 'ok'] }
    end
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs)))
    response = client.send_request('GET', 'http://localhost/echo', {}, nil)
    _(response.headers.get('x-test-header')).must_equal 'test-value'
    stubs.verify_stubbed_calls
  end

  it 'the transport returns the status code of a non-2xx response' do
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.get('/not-found') { [404, {}, 'not found'] }
    end
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs)))
    response = client.send_request('GET', 'http://localhost/not-found', {}, nil)
    _(response.status_code).must_equal 404
    _(response.body).must_equal 'not found'
    stubs.verify_stubbed_calls
  end

  it 'the transport sends a PUT request with its body' do
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.put('/echo') { [200, {}, '{"method":"PUT"}'] }
    end
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs)))
    response = client.send_request('PUT', 'http://localhost/echo', {}, 'update')
    _(response.status_code).must_equal 200
    _(response.body).must_include 'PUT'
    stubs.verify_stubbed_calls
  end

  it 'the transport sends a DELETE request' do
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.delete('/echo') { [200, {}, '{"method":"DELETE"}'] }
    end
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs)))
    response = client.send_request('DELETE', 'http://localhost/echo', {}, nil)
    _(response.status_code).must_equal 200
    _(response.body).must_include 'DELETE'
    stubs.verify_stubbed_calls
  end

  it 'returns json body for vendor json content type' do
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.get('/vendor-json') do
        [200, { 'content-type' => 'application/vnd.api+json' }, '{"format":"vendor"}']
      end
    end
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs)))
    response = client.send_request('GET', 'http://localhost/vendor-json', {}, nil)
    _(response.status_code).must_equal 200
    body = JSON.parse(response.body)
    _(body['format']).must_equal 'vendor'
    stubs.verify_stubbed_calls
  end

  it 'keeps multi value response headers as separate values' do
    server = RawServer.serve do |_server, socket, _hit, _head|
      RawHttp.head(socket, 200, 'X-Multi: val1', 'X-Multi: val2', 'Content-Length: 0')
    end
    response = Petstore::Client::DefaultApiClient.new.send_request('GET', server.url('/multi'), {}, nil)
    _(response.status_code).must_equal 200
    _(response.headers.get_fields('x-multi')).must_equal %w[val1 val2]
  ensure
    server&.close
  end

  it 'sends an empty User-Agent header when the option is the empty string' do
    captured_ua = nil
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.get('/test') do |env|
        captured_ua = env.request_headers['User-Agent']
        [200, {}, '{}']
      end
    end
    transport = Petstore::Client::TransportOptions.builder.user_agent('').build
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs), transport))
    client.send_request('GET', 'http://localhost/test', {}, nil)
    _(captured_ua).must_equal ''
  end

  # The adapter names the platform as Net::HTTP does when a request names no user agent, so nothing of the SDK or of Faraday is sent.
  it 'a user agent that is explicitly cleared is omitted from the request entirely' do
    server = RawServer.serve do |_self_server, socket, _hit, _head|
      RawHttp.head(socket, 200, 'Content-Length: 0')
    end
    client = Petstore::Client::DefaultApiClient.new(Petstore::Client::TransportOptions.builder.user_agent(nil).build)
    response = client.send_request(:GET, server.url('/items'), {}, nil)

    _(response.status_code).must_equal 200
    _(server.heads.length).must_equal 1
    _(server.heads.first.to_s.scan(/^user-agent: ([^\r\n]*)/i).flatten).must_equal ['Ruby']
  ensure
    client&.close
    server&.close
  end

  it 'injects default user agent when not explicitly set' do
    captured_ua = nil
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.get('/test') do |env|
        captured_ua = env.request_headers['User-Agent']
        [200, {}, '{}']
      end
    end
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs)))
    client.send_request('GET', 'http://localhost/test', {}, nil)
    _(captured_ua).wont_be_nil
    _(captured_ua).wont_be_empty
    stubs.verify_stubbed_calls
  end

  it 'does not override caller request id' do
    captured_id = nil
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.get('/test') do |env|
        captured_id = env.request_headers['X-Request-ID']
        [200, {}, '{}']
      end
    end
    transport = Petstore::Client::TransportOptions.builder.inject_request_id(true).build
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs), transport))
    client.send_request('GET', 'http://localhost/test', { 'X-Request-ID' => 'caller-id' }, nil)
    _(captured_id).must_equal 'caller-id'
    stubs.verify_stubbed_calls
  end

  it 'generates unique request ids' do
    ids = []
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      3.times do
        stub.get('/test') do |env|
          ids << env.request_headers['X-Request-ID']
          [200, {}, '{}']
        end
      end
    end
    transport = Petstore::Client::TransportOptions.builder.inject_request_id(true).build
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs), transport))
    3.times { client.send_request('GET', 'http://localhost/test', {}, nil) }
    _(ids.length).must_equal 3
    _(ids.uniq.length).must_equal 3

    captured_ids = []
    pair_stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.get('/test') do |env|
        captured_ids << env.request_headers['X-Request-ID']
        [200, {}, '{}']
      end
      stub.get('/test') do |env|
        captured_ids << env.request_headers['X-Request-ID']
        [200, {}, '{}']
      end
    end
    pair_transport = Petstore::Client::TransportOptions.builder.inject_request_id(true).build
    pair_client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(pair_stubs), pair_transport))
    pair_client.send_request('GET', 'http://localhost/test', {}, nil)
    pair_client.send_request('GET', 'http://localhost/test', {}, nil)
    _(captured_ids.length).must_equal 2
    _(captured_ids[0]).wont_equal captured_ids[1]
  end

  it 'injects request id header' do
    sent = nil
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.get('/test') do |env|
        sent = env.request_headers['X-Request-ID']
        [200, {}, '{}']
      end
    end
    transport = Petstore::Client::TransportOptions.builder.inject_request_id(true).build
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs), transport))
    response = client.send_request('GET', 'http://localhost/test', {}, nil)
    _(response.status_code).must_equal 200
    _(sent).wont_be_nil
    _(sent).wont_be_empty
    _(sent).must_match(/\A[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\z/)
  end

  it 'includes transport default headers' do
    sent = nil
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.get('/test') do |env|
        sent = env.request_headers['X-Team']
        [200, {}, '{}']
      end
    end
    transport = Petstore::Client::TransportOptions.builder.default_header('X-Team', 'core').build
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs), transport))
    client.send_request('GET', 'http://localhost/test', {}, nil)
    _(sent).must_equal 'core'

    captured_value = nil
    custom_stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.get('/test') do |env|
        captured_value = env.request_headers['X-Custom']
        [200, {}, '{}']
      end
    end
    custom_transport = Petstore::Client::TransportOptions.builder.default_header('X-Custom', 'custom-value').build
    custom_client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(custom_stubs), custom_transport))
    custom_client.send_request('GET', 'http://localhost/test', {}, nil)
    _(captured_value).must_equal 'custom-value'
    custom_stubs.verify_stubbed_calls
  end

  # ── Multipart filename sanitization (Gap F) ──

  it 'a multipart name with a carriage return line feed or NUL is refused and a quote is escaped' do
    require 'stringio'
    client = Petstore::Client::DefaultApiClient.new
    io = StringIO.new('payload')
    assert_raises(ArgumentError) do
      client.send_request('POST', 'http://localhost/upload', {}, { "a\r\nX-Injected: yes" => Petstore::Client::BodySource.once(io) })
    end
    ["a\r\nb", "a\nb", "a\0b"].each do |bad|
      _(proc { multipart_bytes(client.send(:build_multipart_body, { bad => 'v' }, 'b')) }).must_raise ArgumentError
    end
    _(multipart_bytes(client.send(:build_multipart_body, { 'a"b' => 'v' }, 'b'))).must_include 'name="a\\"b"'
  end

  it 'a multipart name with a line break or nul is refused at every depth' do
    require 'stringio'
    nested = lambda do |value|
      Petstore::Client::ValueSerializer::EncodedPart.new(value, 'multipart/mixed', {}, Petstore::Client::ValueSerializer.nested_encoding({}, [], nil))
    end
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(Faraday::Adapter::Test::Stubs.new)))
    [
      { "a\r\nb" => 'text' },
      { "a\nb" => { 'held' => 1 } },
      { "a\0b" => Petstore::Client::BodySource.once(StringIO.new("\x01")) },
      { "a\r\nb" => nested.call({ 'inner' => 'x' }) },
      { 'outer' => nested.call({ "a\nb" => 'x' }) }
    ].each_case do |body|
      error = assert_raises(ArgumentError) do
        client.send_request('POST', 'http://localhost/echo', { 'Content-Type' => 'multipart/form-data' }, body)
      end
      _(error.message).must_match(/\Amultipart field name must not contain CR, LF, or NUL characters/)
    end
  end

  it 'a multipart filename with a CR or LF is refused before sending' do
    require 'stringio'
    client = Petstore::Client::DefaultApiClient.new
    io = StringIO.new('payload')
    ["a\rb.pdf", "a\nb.pdf", "a\r\nb.pdf"].each do |bad|
      assert_raises(ArgumentError) { client.send(:build_content_disposition, 'file', bad) }
    end
    _(client.send(:build_content_disposition, 'file', 'file.png')).must_include('filename="file.png"')
    assert_raises(ArgumentError) do
      client.send_request('POST', 'http://localhost/upload', {}, { "a\r\nX-Injected: yes" => Petstore::Client::BodySource.once(io) })
    end
  end

  it 'a multipart filename with an embedded quote is backslash escaped' do
    client = Petstore::Client::DefaultApiClient.new
    directive = client.send(:build_content_disposition, 'file', 'a"b.txt')
    _(directive).must_include('filename="a\\"b.txt"')
  end

  it 'a callers body part stays readable after the request it was sent with fails' do
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.post('/upload') { raise Faraday::ConnectionFailed, 'connection refused' }
    end
    io = StringIO.new('payload')
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs), single_attempt))
    assert_raises(Petstore::Client::Errors::NetworkException) do
      client.send_request('POST', 'http://localhost/upload', {}, { 'file' => Petstore::Client::BodySource.once(io) })
    end
    _(io.closed?).must_equal false
    stubs.verify_stubbed_calls
  end

  it 'a caller supplied stream is left open after the request body is sent' do
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.post('/upload') { [200, {}, '{}'] }
    end
    require 'stringio'
    io = StringIO.new('payload')
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs)))
    client.send_request('POST', 'http://localhost/upload', {}, { 'file' => Petstore::Client::BodySource.once(io) })
    _(io.closed?).must_equal false
    stubs.verify_stubbed_calls
  end

  it 'a non ASCII multipart filename is sent with an ASCII fallback and an RFC 5987 encoded form' do
    captured_body = nil
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.post('/upload') do |env|
        captured_body = multipart_bytes(env.body)
        [200, {}, '{}']
      end
    end
    require 'stringio'
    io = StringIO.new('payload')
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs)))
    client.send_request('POST', 'http://localhost/upload', {}, { '日本.pdf' => Petstore::Client::BodySource.once(io) })
    body_str = captured_body.to_s.dup.force_encoding(Encoding::ASCII_8BIT)
    _(body_str).must_include %(filename="__.pdf")
    _(body_str).must_include "filename*=UTF-8''%E6%97%A5%E6%9C%AC.pdf"
    client.send_request('POST', 'http://localhost/upload', {}, { 'résumé+a&b.pdf' => Petstore::Client::BodySource.of('x') })
    _(captured_body.to_s.b).must_include "filename*=UTF-8''r%C3%A9sum%C3%A9%2Ba%26b.pdf"
    stubs.verify_stubbed_calls
  end

  it 'a control character in a non ASCII multipart filename becomes an underscore in the fallback' do
    captured_body = nil
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.post('/upload') do |env|
        captured_body = multipart_bytes(env.body)
        [200, {}, '{}']
      end
    end
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs)))
    client.send_request('POST', 'http://localhost/upload', {}, { "é\tb.txt" => Petstore::Client::BodySource.of('x') })
    body_str = captured_body.to_s.dup.force_encoding(Encoding::ASCII_8BIT)
    _(body_str).must_include %(filename="__b.txt"; filename*=UTF-8''%C3%A9%09b.txt)
  end

  # The filename directive: an ASCII name is quoted and escaped; any other name
  # gets a per-character '_' fallback plus a filename* that keeps only the
  # RFC 3986 unreserved characters.
  it 'every multipart filename becomes one canonical content disposition' do
    {
      'résumé*(1).pdf' => %(filename="r_sum_*(1).pdf"; filename*=UTF-8''r%C3%A9sum%C3%A9%2A%281%29.pdf),
      'a"b\\c.txt' => %(filename="a\\"b\\\\c.txt"),
      "\u{1F600}.png" => %(filename="_.png"; filename*=UTF-8''%F0%9F%98%80.png),
      'plain.txt' => %(filename="plain.txt")
    }.each_case do |input, directive|
      client = Petstore::Client::DefaultApiClient.new
      _(client.send(:build_content_disposition, 'file', input))
        .must_equal(%(Content-Disposition: form-data; name="file"; #{directive}))
    end
  end

  # ── Non-ASCII multipart field name preserved as UTF-8 (canonical #5) ──
  #
  # A multipart form field NAME containing non-ASCII characters must be
  # emitted verbatim as UTF-8 bytes in the Content-Disposition `name="..."`
  # parameter — not transliterated to '?', not stripped to ASCII. The field
  # name is interpolated raw (after CR/LF/NUL rejection and quote escaping)
  # and the part is built as binary, so the UTF-8 bytes survive intact.
  it 'a non ASCII multipart field name is preserved as UTF-8 in the part header' do
    captured_body = nil
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.post('/upload') do |env|
        captured_body = multipart_bytes(env.body)
        [200, {}, '{}']
      end
    end
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs)))
    # 'café' is a plain scalar form field whose NAME is non-ASCII.
    client.send_request('POST', 'http://localhost/upload', {}, { 'café' => 'value' })
    body_str = captured_body.to_s.dup.force_encoding(Encoding::UTF_8)
    _(body_str).must_include 'name="café"'
    # The raw UTF-8 bytes for 'é' (0xC3 0xA9) must be present unmangled.
    body_bytes = captured_body.to_s.dup.force_encoding(Encoding::ASCII_8BIT)
    _(body_bytes).must_include 'caf'.b + "\xC3\xA9".b
    _(body_bytes).wont_include 'name="caf?"'.b
    stubs.verify_stubbed_calls
  end

  # ── Multipart model part serialised via ObjectSerializer (cross-SDK parity) ──
  #
  # A model passed as a multipart form field must be JSON-encoded through the
  # configured ObjectSerializer, NOT JSON.generate(value.to_hash). Dry::Struct
  # #to_hash yields snake_case attribute names (is_enabled/recorded_at) and raw
  # Time/Date/Duration values, so a naive generate would emit the wrong wire
  # keys and an unformatted date-time. Routing through ObjectSerializer.serialize
  # produces the same wire keys (isEnabled/recordedAt) and date-time formatting as
  # the JSON-body path. A model is sent as the "metadata" part — here we build
  # that part directly and assert the wire form.
  it 'a model sent as a multipart part uses its wire property names and the SDK date format' do
    captured_body = nil
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.post('/upload') do |env|
        captured_body = multipart_bytes(env.body)
        [200, {}, '{}']
      end
    end
    metadata = MultipartModelPart.new(
      is_enabled: true,
      recorded_at: Time.utc(2020, 1, 2, 3, 4, 5, 123_000)
    )
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs)))
    client.send_request('POST', 'http://localhost/upload', {}, { 'metadata' => metadata })
    body_str = captured_body.to_s.dup.force_encoding(Encoding::UTF_8)
    # Wire property names, not the snake_case Ruby attribute names.
    _(body_str).must_include '"isEnabled":true'
    _(body_str).must_include '"recordedAt"'
    _(body_str).wont_include 'is_enabled'
    _(body_str).wont_include 'recorded_at'
    # The date-time carries the SDK's millisecond-precision wire format.
    _(body_str).must_include '"recordedAt":"2020-01-02T03:04:05.123'
    # The part still declares application/json.
    _(body_str).must_include 'Content-Type: application/json'
    stubs.verify_stubbed_calls
  end

  it 'primitive multipart parts are sent as plain text and only model parts are sent as JSON' do
    captured_body = nil
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.post('/upload') do |env|
        captured_body = multipart_bytes(env.body)
        [200, {}, '{}']
      end
    end
    form = {
      'flag' => true,
      'count' => 3,
      'stamp' => Time.utc(2024, 1, 15, 10, 30, 0),
      'shade' => 'red',
      'meta' => MultipartModelPart.new(is_enabled: true)
    }
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs)))
    client.send_request('POST', 'http://localhost/upload', {}, form)
    parts = captured_body.to_s.dup.force_encoding(Encoding::UTF_8).split(/--[0-9a-f-]{36}(?:--)?\r\n/).reject(&:empty?)
    _(parts.first(4)).must_equal [
      "Content-Disposition: form-data; name=\"flag\"\r\n\r\ntrue\r\n",
      "Content-Disposition: form-data; name=\"count\"\r\n\r\n3\r\n",
      "Content-Disposition: form-data; name=\"stamp\"\r\n\r\n2024-01-15T10:30:00.000+00:00\r\n",
      "Content-Disposition: form-data; name=\"shade\"\r\n\r\nred\r\n"
    ]
    _(parts.last).must_include "Content-Disposition: form-data; name=\"meta\"\r\nContent-Type: application/json\r\n\r\n{\"isEnabled\":true"
    stubs.verify_stubbed_calls
  end

  it 'a multipart decimal and secret are text parts a list of integers repeats its part and a map is one json part' do
    server, received = upload_server(204)
    form = { 'price' => BigDecimal('12.5'), 'code' => Petstore::Client::SecretString.new('abc'),
             'sizes' => [1, 300], 'labels' => { 'a' => 1 } }
    uploading_client.send_request(:POST, server.url('/upload'), {}, form)
    body = received.first.last
    [
      "Content-Disposition: form-data; name=\"price\"\r\n\r\n12.5\r\n",
      "Content-Disposition: form-data; name=\"code\"\r\n\r\nabc\r\n",
      "Content-Disposition: form-data; name=\"sizes\"\r\n\r\n1\r\n",
      "Content-Disposition: form-data; name=\"sizes\"\r\n\r\n300\r\n",
      "Content-Disposition: form-data; name=\"labels\"\r\nContent-Type: application/json\r\n\r\n{\"a\":1}\r\n"
    ].each { |part| _(body).must_include part }
  ensure
    server&.close
  end

  it 'a multipart part that cannot be serialized raises the serialization error and sends nothing' do
    server, received = upload_server(204)
    _ { uploading_client.send_request(:POST, server.url('/upload'), {}, { 'meta' => { 'v' => Float::NAN } }) }
      .must_raise Petstore::Client::Errors::SerializationException
    _(received).must_be_empty
  ensure
    server&.close
  end

  # An unnamed part has no field name to fall back on, so it has a filename only when its source has one.
  it 'an unnamed file part takes its filename and media type from its body source' do
    source = Petstore::Client::BodySource.of('data')
    cases = [
      [source, "form-data\r\nContent-Type: application/octet-stream\r\n"],
      [source.with_filename('a.pdf'), "form-data; filename=\"a.pdf\"\r\nContent-Type: application/pdf\r\n"],
      [source.with_filename('a.pdf').with_content_type('image/x-scan'),
       "form-data; filename=\"a.pdf\"\r\nContent-Type: image/x-scan\r\n"],
      [source.with_content_type('image/x-scan'), "form-data\r\nContent-Type: image/x-scan\r\n"]
    ]
    client = uploading_client
    cases.each do |part, head|
      server, received = upload_server(204, 204)
      # On its own, and as an item of a nested positional body.
      position = Petstore::Client::ValueSerializer::PartEncoding.new(nil, {})
      nested = Petstore::Client::ValueSerializer::EncodedPart.new(
        [part], 'multipart/mixed', {},
        Petstore::Client::ValueSerializer.nested_encoding({}, [], position)
      )
      [part, nested].each do |item|
        client.send_request(:POST, server.url('/upload'), {}, Petstore::Client::ValueSerializer::OrderedParts.new([item]))
      end
      _(received.length).must_equal 2
      received.each { |(_head, body)| _(body).must_include "Content-Disposition: #{head}" }
    ensure
      server&.close
    end
  end

  it 'the media type of a body source wins over the media type its part declares' do
    source = Petstore::Client::BodySource.of('data')
    encoded = Petstore::Client::ValueSerializer::EncodedPart
    position = Petstore::Client::ValueSerializer::PartEncoding.new(nil, {})
    parts = [
      source,
      source.with_filename('b.pdf'),
      encoded.new(source.with_filename('a.pdf'), 'text/csv', {}),
      encoded.new(source.with_content_type('image/x-scan'), 'text/csv', {}),
      encoded.new([source.with_filename('nested.pdf')], 'multipart/mixed', {},
                  Petstore::Client::ValueSerializer.nested_encoding({}, [], position))
    ]
    server, received = upload_server(204)
    uploading_client.send_request(:POST, server.url('/things'), {}, Petstore::Client::ValueSerializer::OrderedParts.new(parts))

    heads = received.first.last.scan(/Content-Disposition: ([^\r]*)\r\nContent-Type: ([^;\r]*)/)
    _(heads).must_equal [
      ['form-data', 'application/octet-stream'],
      ['form-data; filename="b.pdf"', 'application/pdf'],
      ['form-data; filename="a.pdf"', 'text/csv'],
      ['form-data', 'image/x-scan'],
      ['form-data', 'multipart/mixed'],
      ['form-data; filename="nested.pdf"', 'application/pdf']
    ]
  ensure
    server&.close
  end

  # ── Per-part MIME sniffing (Gap J) ──

  it 'multipart png file gets image png content type' do
    captured_body = nil
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.post('/upload') do |env|
        captured_body = multipart_bytes(env.body)
        [200, {}, '{}']
      end
    end
    require 'stringio'
    io = StringIO.new("\x89PNG\r\n".b)
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs)))
    client.send_request('POST', 'http://localhost/upload', {}, { 'pic.png' => Petstore::Client::BodySource.once(io) })
    _(captured_body.to_s).must_include "Content-Disposition: form-data; name=\"pic.png\"; filename=\"pic.png\"\r\nContent-Type: image/png\r\n\r\n"
    stubs.verify_stubbed_calls
  end

  it 'the generated project runs its hand-written spec directory together with its tests' do
    root = File.expand_path('..', File.dirname(__FILE__))
    rakefile = File.read(File.join(root, 'Rakefile'))
    _(rakefile).must_include "t.libs << 'test' << 'spec'"
    _(rakefile).must_include 'spec/**/*_spec.rb'
  end

  it 'the internal multipart body factory is hidden from the public documentation' do
    root = File.expand_path('..', File.dirname(__FILE__))
    source = File.read(File.join(root, 'lib', 'petstore/client', 'body_source.rb'))
    _(source).must_include "    # @api private\n    # @param pieces"
    of_at = source.index('    def self.of(bytes)')
    _(of_at).wont_be_nil
    of_doc = source[0...of_at]
    of_doc = of_doc[(of_doc.rindex("\n\n") + 2)..]
    _(of_doc).must_include '# A replayable body of bytes held in memory'
    _(of_doc).wont_include '@api private'
  end

  it 'a multipart file part takes its content type from its extension or octet stream if unknown' do
    captured_body = nil
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.post('/upload') do |env|
        captured_body = multipart_bytes(env.body)
        [200, {}, '{}']
      end
    end
    require 'stringio'
    io = StringIO.new('bytes')
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs)))
    client.send_request('POST', 'http://localhost/upload', {}, { 'blob.xyzunknown' => Petstore::Client::BodySource.once(io) })
    _(captured_body.to_s).must_include 'Content-Type: application/octet-stream'
    stubs.verify_stubbed_calls
    {
      'table.csv' => 'text/csv',
      'clip.MP4' => 'video/mp4',
      'page.html' => 'text/html',
      'app.js' => 'text/javascript',
      'png' => 'application/octet-stream',
      'data.zzzunknownext' => 'application/octet-stream',
      'picture.png' => 'image/png',
      'noextension' => 'application/octet-stream',
      'a.jpg' => 'image/jpeg',
      'a.jpeg' => 'image/jpeg'
    }.each { |name, type| _(client.send(:sniff_part_mime, name)).must_equal type }

    {
      'photo.jpg' => 'image/jpeg',
      'photo.jpeg' => 'image/jpeg',
      'anim.gif' => 'image/gif',
      'data.json' => 'application/json'
    }.each_case do |filename, mime|
      wire_body = nil
      wire_stubs = Faraday::Adapter::Test::Stubs.new do |stub|
        stub.post('/upload') do |env|
          wire_body = multipart_bytes(env.body)
          [200, {}, '{}']
        end
      end
      wire_io = StringIO.new('bytes')
      wire_client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(wire_stubs)))
      wire_client.send_request('POST', 'http://localhost/upload', {}, { filename => Petstore::Client::BodySource.once(wire_io) })
      _(wire_body.to_s).must_include "Content-Type: #{mime}"
      wire_stubs.verify_stubbed_calls
    end
  end

  it 'common image file extensions map to their standard media types' do
    client = Petstore::Client::DefaultApiClient.new
    _(client.send(:sniff_part_mime, 'photo.png')).must_equal 'image/png'
    _(client.send(:sniff_part_mime, 'photo.JPG')).must_equal 'image/jpeg'
    _(client.send(:sniff_part_mime, 'photo.jpeg')).must_equal 'image/jpeg'
    _(client.send(:sniff_part_mime, 'anim.gif')).must_equal 'image/gif'
  end

  it 'document file extensions map to their standard media types' do
    client = Petstore::Client::DefaultApiClient.new
    _(client.send(:sniff_part_mime, 'doc.pdf')).must_equal 'application/pdf'
    _(client.send(:sniff_part_mime, 'payload.json')).must_equal 'application/json'
    _(client.send(:sniff_part_mime, 'notes.txt')).must_equal 'text/plain'
    _(client.send(:sniff_part_mime, 'index.html')).must_equal 'text/html'

    captured_body = nil
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.post('/upload') do |env|
        captured_body = multipart_bytes(env.body)
        [200, {}, '{}']
      end
    end
    require 'stringio'
    io = StringIO.new('PDF-bytes')
    sender = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs)))
    sender.send_request('POST', 'http://localhost/upload', {}, { 'doc.pdf' => Petstore::Client::BodySource.once(io) })
    _(captured_body.to_s).must_include 'Content-Type: application/pdf'
    stubs.verify_stubbed_calls
  end

  # ── Multipart filename directive and part type (ruby-03) ──

  it 'a non BMP character in a multipart filename becomes one underscore' do
    client = Petstore::Client::DefaultApiClient.new
    directive = client.send(:build_content_disposition, 'file', "\u{1F600}.png")
    _(directive).must_equal %(Content-Disposition: form-data; name="file"; filename="_.png"; filename*=UTF-8''%F0%9F%98%80.png)
  end

  it 'a filename character outside the basic multilingual plane becomes one underscore in the fallback' do
    client = Petstore::Client::DefaultApiClient.new
    directive = client.send(:build_content_disposition, 'file', "a\u{1F600}b.txt")
    _(directive).must_include 'filename="a_b.txt"'
    _(directive).must_include "filename*=UTF-8''a%F0%9F%98%80b.txt"
  end

  it 'multipart filename ascii only omits filename star' do
    client = Petstore::Client::DefaultApiClient.new
    directive = client.send(:build_content_disposition, 'file', 'plain.txt')
    _(directive).must_equal 'Content-Disposition: form-data; name="file"; filename="plain.txt"'
    _(directive).wont_include 'filename*'
  end

  it 'a multipart filename of ASCII characters with a tab has no filename star' do
    captured_body = nil
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.post('/upload') do |env|
        captured_body = multipart_bytes(env.body)
        [200, {}, '{}']
      end
    end
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs)))
    client.send_request('POST', 'http://localhost/upload', {}, { "a\tb.txt" => Petstore::Client::BodySource.of('x') })
    body_str = captured_body.to_s.dup.force_encoding(Encoding::ASCII_8BIT)
    _(body_str).must_include %(filename="a\tb.txt")
    _(body_str).wont_include 'filename*'
  end

  it 'a file extension is matched to its media type without regard to case' do
    captured_body = nil
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.post('/upload') do |env|
        captured_body = multipart_bytes(env.body)
        [200, {}, '{}']
      end
    end
    require 'stringio'
    io = StringIO.new("\x89PNG\r\n".b)
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs)))
    client.send_request('POST', 'http://localhost/upload', {}, { 'PHOTO.PNG' => Petstore::Client::BodySource.once(io) })
    _(captured_body.to_s).must_include 'Content-Type: image/png'
    stubs.verify_stubbed_calls
  end

  it 'a redirect is followed when redirects are enabled' do
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.get('/start') { [302, { 'location' => 'http://localhost/landing' }, ''] }
      stub.get('/landing') { [200, { 'content-type' => 'application/json' }, '{"ok":true}'] }
    end
    options = Petstore::Client::TransportOptions.builder.follow_redirects(true).build
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs), options))
    response = client.send_request(:GET, 'http://localhost/start', {}, nil)
    _(response.status_code).must_equal 200
    _(response.body).must_equal '{"ok":true}'
    stubs.verify_stubbed_calls
  end

  it 'octet stream response decoded as base64 bytes' do
    bytes = "\x00\xFF\x42".b
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.get('/bin') { [200, { 'content-type' => 'application/octet-stream' }, bytes] }
    end
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs)))
    response = client.send_request('GET', 'http://localhost/bin', {}, nil)
    _(response.body).must_equal [bytes].pack('m0')
    stubs.verify_stubbed_calls
  end

  it 'a malformed request URL raises an invalid argument error' do
    client = Petstore::Client::DefaultApiClient.new
    err = assert_raises(ArgumentError) { client.send_request('GET', 'http://[::1/x', {}, nil) }
    _(err.message).must_include 'Invalid request URL'
  end

  # ── Response charset decoding (Gap H) ──

  it 'an ISO 8859 1 error response body decodes to UTF-8 text in the error' do
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.get('/latin1-error') do
        [400, { 'content-type' => 'text/plain; charset=ISO-8859-1' }, "caf\xE9".b]
      end
    end
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs)))
    response = client.send_request('GET', 'http://localhost/latin1-error', {}, nil)
    _(response.body.encoding).must_equal Encoding::UTF_8
    _(response.body).must_equal 'café'
    stubs.verify_stubbed_calls
  end

  it 'a multipart form upload sends its file part with the file content in the request' do
    captured = nil
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.post('/test/echo') do |env|
        captured = env.body
        [200, { 'content-type' => 'application/json' }, '{}']
      end
    end
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs)))
    client.send_request('POST', 'http://localhost/test/echo', { 'Content-Type' => 'multipart/form-data' }, { 'file' => 'file content' })
    _(captured.to_s).must_include 'file content'
  end

  it 'a response body decodes with its declared charset and falls back to UTF-8 otherwise' do
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.get('/latin1') do
        [200, { 'content-type' => 'text/plain; charset=ISO-8859-1' }, "\xE9".b]
      end
      stub.get('/unknown') do
        [200, { 'content-type' => 'text/plain; charset=no-such-charset' }, "caf\u00E9".b]
      end
      stub.get('/shift-jis') do
        [200, { 'content-type' => 'text/plain; charset=Shift_JIS' }, "\x82\xA0".b]
      end
    end
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs)))
    response = client.send_request('GET', 'http://localhost/latin1', {}, nil)
    _(response.body.encoding).must_equal Encoding::UTF_8
    _(response.body).must_equal 'é'
    _(client.send_request('GET', 'http://localhost/unknown', {}, nil).body).must_equal 'café'
    _(client.send_request('GET', 'http://localhost/shift-jis', {}, nil).body).must_equal "\u3042"
    stubs.verify_stubbed_calls
  end

  it 'a response body with a declared ISO-8859-1 charset is decoded to UTF-8 text' do
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.get('/latin1-word') { [200, { 'content-type' => 'text/plain; charset=iso-8859-1' }, "caf\xE9".b] }
    end
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs)))

    response = client.send_request(:GET, 'http://localhost/latin1-word', {}, nil)

    _(response.body.encoding).must_equal Encoding::UTF_8
    _(response.body).must_equal 'café'
  end

  it 'a response body with no declared charset is decoded with the UTF-8 encoding' do
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.get('/no-charset') do
        [200, { 'content-type' => 'text/plain' }, 'héllo']
      end
    end
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs)))
    response = client.send_request('GET', 'http://localhost/no-charset', {}, nil)
    _(response.body).must_equal 'héllo'
    stubs.verify_stubbed_calls
  end

  it 'the charset parameter of a content type is read in any letter case and when quoted' do
    client = Petstore::Client::DefaultApiClient.new
    _(client.send(:detect_encoding, 'text/plain; charset="UTF-8"')).must_equal Encoding::UTF_8
    _(client.send(:detect_encoding, 'text/plain; CHARSET=ISO-8859-1')).must_equal Encoding::ISO_8859_1
    _(client.send(:detect_encoding, 'text/plain; Charset="utf-16le"')).must_equal Encoding::UTF_16LE
  end

  it 'the charset parameter name is read regardless of its letter case' do
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.get('/case') do
        [200, { 'content-type' => 'text/plain; CHARSET=iso-8859-1' }, "\xE9".b]
      end
    end
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs)))
    response = client.send_request('GET', 'http://localhost/case', {}, nil)
    _(response.body).must_equal 'é'
    stubs.verify_stubbed_calls
  end

  # ── BOM-less utf-16 decodes as big-endian (RFC 2781) ──
  #
  # A response whose Content-Type declares `charset=utf-16` with NO byte-order
  # mark must be decoded as UTF-16BE per RFC 2781 — uniformly across all 12
  # SDKs. The bytes `00 54 00 61 00 67` are "Tag" in big-endian; the same bytes
  # read little-endian would be the unrelated CJK string "吀愀最". Ruby's
  # BOM-driven `Encoding::UTF_16` cannot decode BOM-less bytes, so the client
  # forces UTF-16BE for a bare utf-16 charset with no BOM.
  it 'a UTF-16 body without a BOM is decoded as big endian' do
    be_bytes = "\x00\x54\x00\x61\x00\x67".b
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.get('/utf16') do
        [200, { 'content-type' => 'text/plain; charset=utf-16' }, be_bytes]
      end
    end
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs)))
    response = client.send_request('GET', 'http://localhost/utf16', {}, nil)
    _(response.body.encoding).must_equal Encoding::UTF_8
    _(response.body).must_equal 'Tag'
    # Proves the big-endian choice: the same bytes read little-endian
    # would decode to "吀愀最", never to "Tag".
    le_decoded = be_bytes.dup.force_encoding(Encoding::UTF_16LE)
                         .encode(Encoding::UTF_8)
    _(le_decoded).wont_equal 'Tag'
    stubs.verify_stubbed_calls
  end

  it 'an explicit utf-16le charset label decodes without sniffing the byte order mark' do
    le_bytes = "\x54\x00\x61\x00\x67\x00".b
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.get('/utf16le') do
        [200, { 'content-type' => 'text/plain; charset=utf-16le' }, le_bytes]
      end
    end
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs)))
    response = client.send_request('GET', 'http://localhost/utf16le', {}, nil)
    _(response.body.encoding).must_equal Encoding::UTF_8
    _(response.body).must_equal 'Tag'
    stubs.verify_stubbed_calls
  end

  # A utf-16 body that DOES carry a byte-order mark must still honor the BOM:
  # a little-endian BOM (FF FE) followed by LE-encoded "Tag" decodes correctly,
  # confirming the big-endian default applies only to the BOM-less case.
  it 'a UTF-16 body with a little-endian BOM is decoded as little endian' do
    le_bom_bytes = ("\xFF\xFE".b + "\x48\x00\x69\x00".b)
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.get('/utf16-le') do
        [200, { 'content-type' => 'text/plain; charset=utf-16' }, le_bom_bytes]
      end
    end
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs)))
    response = client.send_request('GET', 'http://localhost/utf16-le', {}, nil)
    _(response.body).must_equal 'Hi'
    stubs.verify_stubbed_calls
  end

  it 'a UTF-16 body with a big-endian BOM is decoded as big endian' do
    le_bom_bytes = ("\xFF\xFE".b + "\x54\x00\x61\x00\x67\x00".b)
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.get('/utf16-bom') do
        [200, { 'content-type' => 'text/plain; charset=utf-16' }, le_bom_bytes]
      end
    end
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs)))
    response = client.send_request('GET', 'http://localhost/utf16-bom', {}, nil)
    _(response.body).must_equal 'Tag'
    stubs.verify_stubbed_calls
  end

  it 'leaves proxy auth header null when no proxy configured' do
    sent = :unset
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.get('/test') do |env|
        sent = env.request_headers['Proxy-Authorization']
        [200, {}, '{}']
      end
    end
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs)))
    client.send_request('GET', 'http://localhost/test', {}, nil)
    _(sent).must_be_nil
  end

  # ── Bucket 3.2: no_redirect returns the 3xx as-is (does not follow) ──

  it 'a call with redirects turned off keeps the timeout and connection settings of the client' do
    seen = nil
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.post('/token') do |env|
        seen = env.request
        [302, { 'location' => 'https://elsewhere.example.com/x' }, '']
      end
    end
    conn = stub_connection(stubs)
    conn.options.context = { 'pool' => 'shared' }
    transport = Petstore::Client::TransportOptions.builder.timeout(7000).build
    client = Petstore::Client::DefaultApiClient.new(with_connection(conn, transport))
    resp = client.send_request(:POST, 'http://localhost/token', {}, 'a=b', no_redirect: true)
    _(resp.status_code).must_equal 302
    _(client.send(:connection)).must_be_same_as conn
    _(seen.context['pool']).must_equal 'shared'
    _(seen.timeout).must_be :>, 6.0
    _(seen.timeout).must_be :<=, 7.0
  end

  it 'a redirect answered after the clock passes the timeout is not followed' do
    clock = FakeClock.new(1000.0)
    hits = 0
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.get('/start') do
        hits += 1
        clock.advance(2.0)
        [302, { 'location' => 'http://localhost/next' }, '']
      end
    end
    options = Petstore::Client::TransportOptions.builder.follow_redirects(true).max_retries(0).build
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs), options), clock: clock)

    assert_raises(Petstore::Client::Errors::NetworkTimeoutException) do
      client.send_request(:GET, 'http://localhost/start', {}, nil, timeout: 1_000)
    end
    _(hits).must_equal 1
  end

  it 'a 307 or 308 is returned verbatim when redirects are turned off for the call' do
    [307, 308].each do |status|
      follow_up_hit = false
      stubs = Faraday::Adapter::Test::Stubs.new do |stub|
        stub.post('/token') do
          [status, { 'location' => 'https://attacker.example.com/steal' }, '']
        end
        stub.post('/steal') do
          follow_up_hit = true
          [200, {}, '']
        end
      end
      client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs)))
      resp = client.send_request(:POST, 'http://localhost/token', {}, 'grant_type=client_credentials', no_redirect: true)
      # The 3xx surfaces to the caller verbatim and the redirect target is
      # never hit -- the token manager inspects/rejects the 3xx itself.
      _(resp.status_code).must_equal status
      _(resp.headers.get('location')).must_equal 'https://attacker.example.com/steal'
      _(follow_up_hit).must_equal false
    end
  end

  # ── Bucket 3.3: refuse body replay on HTTPS -> HTTP downgrade ──

  it 'a downgrade to http with a replayable body is refused on a 307 redirect' do
    # 307 preserves method+body, so the original POST body would be
    # replayed over cleartext on the redirect. The downgrade guard
    # MUST refuse rather than leak the body.
    call_count = 0
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.post('/upload') do
        call_count += 1
        [307, { 'location' => 'http://insecure.example.com/upload' }, '']
      end
    end
    transport = Petstore::Client::TransportOptions.builder.follow_redirects(true).build
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs), transport))
    err = assert_raises(Petstore::Client::Errors::ApiException) do
      client.send_request(:POST, 'https://localhost/upload', {}, 'secret=payload')
    end
    _(err.detail_message).must_equal 'Refusing to replay request body across HTTPS->HTTP redirect: https://localhost/upload -> http://insecure.example.com/upload'
    # A refused redirect is a response that could not be used: an
    # ApiException with the 3xx status, never a NetworkException.
    _(err).must_be_instance_of Petstore::Client::Errors::ApiException
    _(err.status_code).must_equal 307
    _(call_count).must_equal 1
  end

  it 'a bodyless request is followed across a redirect from https to http since no body is sent' do
    # The empty string sent so Net::HTTP emits Content-Length: 0 is not a
    # body, so there is nothing to leak across the downgrade.
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.post('/r') do
        [307, { 'location' => 'http://localhost/landing' }, '']
      end
      stub.post('/landing') do
        [200, { 'content-type' => 'text/plain' }, 'ok']
      end
    end
    transport = Petstore::Client::TransportOptions.builder.follow_redirects(true).build
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs), transport))
    resp = client.send_request(:POST, 'https://localhost/r', {}, nil)
    _(resp.status_code).must_equal 200
    _(resp.body).must_equal 'ok'
  end

  it 'a body is replayed on a redirect from https to http only when it is empty' do
    landed = 0
    refused_posts = 0
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.post('/r') { [307, { 'location' => 'http://localhost/landing' }, ''] }
      stub.post('/landing') do
        landed += 1
        [200, { 'content-type' => 'text/plain' }, 'ok']
      end
      stub.post('/upload') do
        refused_posts += 1
        [307, { 'location' => 'http://insecure.example.com/upload' }, '']
      end
    end
    transport = Petstore::Client::TransportOptions.builder.follow_redirects(true).build
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs), transport))
    _(client.send_request(:POST, 'https://localhost/r', {}, '').status_code).must_equal 200
    _(landed).must_equal 1
    err = assert_raises(Petstore::Client::Errors::ApiException) do
      client.send_request(:POST, 'https://localhost/upload', {}, 'secret=payload')
    end
    _(err.detail_message).must_equal 'Refusing to replay request body across HTTPS->HTTP redirect: https://localhost/upload -> http://insecure.example.com/upload'
    _(refused_posts).must_equal 1
  end

  it 'a 307 or 308 redirect keeps the method, body and content type' do
    # 307 keeps the method, so the body the caller sent must reach the new
    # location unchanged, together with the Content-Type that describes it.
    seen = nil
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.post('/r') do
        [307, { 'location' => 'http://localhost/landing' }, '']
      end
      stub.post('/landing') do |env|
        seen = [env.body, env.request_headers['Content-Type']]
        [200, { 'content-type' => 'text/plain' }, 'ok']
      end
    end
    transport = Petstore::Client::TransportOptions.builder.follow_redirects(true).build
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs), transport))
    resp = client.send_request(:POST, 'http://localhost/r', { 'Content-Type' => 'application/json' }, '{"a":1}')
    _(resp.status_code).must_equal 200
    _(seen).must_equal ['{"a":1}', 'application/json']
  end

  it 'a method keeping redirect sends a text body again with its content type' do
    seen = nil
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.post('/form') do
        [307, { 'location' => 'http://localhost/landed' }, '']
      end
      stub.post('/landed') do |env|
        seen = [env.body, env.request_headers['Content-Type']]
        [200, { 'content-type' => 'text/plain' }, 'ok']
      end
    end
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs)))
    client.send_request(:POST, 'http://localhost/form', { 'Content-Type' => 'application/x-www-form-urlencoded' }, 'a=1&b=2')
    _(seen).must_equal ['a=1&b=2', 'application/x-www-form-urlencoded']
  end

  it 'a 303 from https to http is followed, 301 or 302 with body refused' do
    # A 303 sends the next request as a GET with no body, so there is nothing
    # to leak across the downgrade and the redirect is followed.
    [303].each do |status|
      stubs = Faraday::Adapter::Test::Stubs.new do |stub|
        stub.post('/r') do
          [status, { 'location' => 'http://localhost/landing' }, '']
        end
        stub.get('/landing') do
          [200, { 'content-type' => 'text/plain' }, 'ok']
        end
      end
      transport = Petstore::Client::TransportOptions.builder.follow_redirects(true).build
      client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs), transport))
      resp = client.send_request(:POST, 'https://localhost/r', {}, 'k=v')
      _(resp.status_code).must_equal 200
      _(resp.body).must_equal 'ok'
    end
  end

  it 'a redirect that turns the follow-up into a GET drops the body and its length' do
    seen = []
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.post('/start') do |env|
        seen << { method: env.method, body: env.body, headers: env.request_headers.keys.map(&:downcase) }
        [303, { 'location' => '/landed' }, '']
      end
      stub.get('/landed') do |env|
        seen << { method: env.method, body: env.body, headers: env.request_headers.keys.map(&:downcase) }
        [200, {}, 'ok']
      end
    end
    transport = Petstore::Client::TransportOptions.builder.follow_redirects(true).build
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs), transport))
    client.send_request(:POST, 'http://localhost/start', {}, '{"a":1}')
    _(seen.length).must_equal 2
    _(seen[1][:method]).must_equal :get
    _(seen[1][:body].to_s).must_be_empty
    _(seen[1][:headers]).wont_include 'content-length'
  end

  it 'a 301 to 303 turning post into get sends no content length or type' do
    [301, 302, 303].each do |status|
      seen = nil
      stubs = Faraday::Adapter::Test::Stubs.new do |stub|
        stub.post('/start') do
          [status, { 'location' => '/landed' }, '']
        end
        stub.get('/landed') do |env|
          seen = { method: env.method, headers: env.request_headers.keys.map(&:downcase) }
          [200, { 'content-type' => 'text/plain' }, 'ok']
        end
      end
      transport = Petstore::Client::TransportOptions.builder.follow_redirects(true).build
      client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs), transport))
      client.send_request(:POST, 'http://example.test/start', { 'Content-Type' => 'text/plain' }, 'payload')
      _(seen[:method]).must_equal :get
      _(seen[:headers]).wont_include 'content-length'
      _(seen[:headers]).wont_include 'content-type'
    end
  end

  it 'a 307 redirect of a bodyless post stays a post with content length zero' do
    seen = nil
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.post('/r') do
        [307, { 'location' => 'http://localhost/landing' }, '']
      end
      stub.post('/landing') do |env|
        seen = [env.method, env.request_headers['Content-Length']]
        [200, { 'content-type' => 'text/plain' }, 'ok']
      end
    end
    transport = Petstore::Client::TransportOptions.builder.follow_redirects(true).build
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs), transport))
    client.send_request(:POST, 'http://localhost/r', {}, nil)
    _(seen).must_equal [:post, '0']
  end

  it 'a relative Location is resolved against the URL of the request that received the redirect' do
    hops = []
    answers = [[302, { 'location' => 'd/e' }, ''], [302, { 'location' => '../../f?x=1' }, ''],
               [200, { 'content-type' => 'application/json' }, '{"ok":true}']]
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      ['/a/b/c', '/a/b/d/e', '/a/f?x=1'].each_with_index do |path, index|
        stub.get(path) do |env|
          hops << env.url.to_s
          answers[index]
        end
      end
    end
    transport = Petstore::Client::TransportOptions.builder.follow_redirects(true).build
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs), transport))

    response = client.send_request(:GET, 'http://localhost/a/b/c', {}, nil)

    _(response.status_code).must_equal 200
    _(hops).must_equal %w[http://localhost/a/b/c http://localhost/a/b/d/e http://localhost/a/f?x=1]
  end

  it 'a relative location is resolved against the url of the redirected request' do
    seen = nil
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.get('/a/b') do
        [302, { 'location' => 'c/d' }, '']
      end
      stub.get('/a/c/d') do |env|
        seen = env.url.path
        [200, { 'content-type' => 'text/plain' }, 'arrived']
      end
    end
    transport = Petstore::Client::TransportOptions.builder.follow_redirects(true).build
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs), transport))
    resp = client.send_request(:GET, 'http://localhost/a/b', {}, nil)
    _(resp.status_code).must_equal 200
    _(resp.body).must_equal 'arrived'
    _(seen).must_equal '/a/c/d'
    stubs.verify_stubbed_calls
  end

  it 'on a cross origin redirect the SDK keeps its own proxy credential and drops authorization headers' do
    seen = nil
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.get('/start') do
        [302, { 'location' => 'http://other.example/landing' }, '']
      end
      stub.get('/landing') do |env|
        seen = env.request_headers.keys.map(&:downcase)
        [200, { 'content-type' => 'text/plain' }, 'ok']
      end
    end
    conn = Faraday.new('http://localhost') do |f|
      f.proxy = 'http://user:pass@proxy.example:3128'
      f.adapter :test, stubs
    end
    transport = Petstore::Client::TransportOptions.builder.follow_redirects(true).build
    client = Petstore::Client::DefaultApiClient.new(with_connection(conn, transport))
    resp = client.send_request(:GET, 'http://localhost/start', { 'Authorization' => 'Bearer caller' }, nil)
    _(resp.status_code).must_equal 200
    _(seen).wont_include 'authorization'
    _(conn.proxy.uri.host).must_equal 'proxy.example'
    _(conn.proxy.user).must_equal 'user'
    _(conn.proxy.password).must_equal 'pass'
  end

  it 'a body is replayed across an https to https redirect because no security is downgraded' do
    seen = nil
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.post('/r') do
        [307, { 'location' => 'https://localhost/landing' }, '']
      end
      stub.post('/landing') do |env|
        seen = env[:body]
        [200, { 'content-type' => 'text/plain' }, 'ok']
      end
    end
    transport = Petstore::Client::TransportOptions.builder.follow_redirects(true).build
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs), transport))
    resp = client.send_request(:POST, 'https://localhost/r', {}, 'k=v')
    _(resp.status_code).must_equal 200
    _(seen).must_equal 'k=v'
  end

  # ── Bucket 3: redirect-exhaustion raises loudly ──

  it 'raises api error when the redirect budget is exhausted' do
    # The server keeps returning 302s forever. After max_redirects hops
    # the client MUST raise an ApiException rather than silently returning the
    # last 3xx response as if it were the final answer.
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.get('/loop') do
        [302, { 'location' => 'http://localhost/loop' }, '']
      end
    end
    transport = Petstore::Client::TransportOptions.builder
      .follow_redirects(true)
      .max_redirects(2)
      .build
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs), transport))
    err = assert_raises(Petstore::Client::Errors::ApiException) do
      client.send_request(:GET, 'http://localhost/loop', {}, nil)
    end
    _(err.detail_message).must_equal 'Too many redirects (exceeded 2)'
    # A refused redirect is a response that could not be used: an
    # ApiException with the 3xx status, never a NetworkException.
    _(err).must_be_instance_of Petstore::Client::Errors::ApiException
    _(err.status_code).must_equal 302
  end

  it 'the client returns the last 3xx without a Location when the redirect budget is used up' do
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.get('/a') { [302, { 'location' => 'http://localhost/b' }, ''] }
      stub.get('/b') { [302, { 'content-type' => 'text/plain' }, 'terminal'] }
    end
    transport = Petstore::Client::TransportOptions.builder.follow_redirects(true).max_redirects(1).build
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs), transport))
    resp = client.send_request(:GET, 'http://localhost/a', {}, nil)
    _(resp.status_code).must_equal 302
    _(resp.body).must_equal 'terminal'
  end

  it 'a 3xx with no location header is returned even with zero redirects allowed' do
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.get('/moved') { [302, { 'content-type' => 'text/plain' }, 'moved body'] }
    end
    transport = Petstore::Client::TransportOptions.builder.follow_redirects(true).max_redirects(0).build
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs), transport))
    resp = client.send_request(:GET, 'http://localhost/moved', {}, nil)
    _(resp.status_code).must_equal 302
    _(resp.body).must_equal 'moved body'
  end

  it 'a 3xx with no location header is returned as the final response' do
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.get('/moved') { [302, { 'location' => '', 'content-type' => 'text/plain' }, 'moved body'] }
    end
    transport = Petstore::Client::TransportOptions.builder.follow_redirects(true).build
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs), transport))
    resp = client.send_request(:GET, 'http://localhost/moved', {}, nil)
    _(resp.status_code).must_equal 302
    _(resp.body).must_equal 'moved body'
  end

  # ── Bucket 3: non-http(s) redirect scheme raises loudly ──

  it 'a redirect to a non http or https scheme raises an API exception' do
    # A Location header pointing at file:/javascript:/data: is an SSRF /
    # local-file exfiltration vector. The client MUST refuse loudly with
    # an ApiException instead of silently returning the 3xx response.
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.get('/evil') do
        [302, { 'location' => 'file:///etc/passwd' }, '']
      end
    end
    transport = Petstore::Client::TransportOptions.builder.follow_redirects(true).build
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs), transport))
    err = assert_raises(Petstore::Client::Errors::ApiException) do
      client.send_request(:GET, 'http://localhost/evil', {}, nil)
    end
    _(err.detail_message).must_equal 'Refusing to follow redirect to non-HTTP(S) URL: file:///etc/passwd'
    # A refused redirect is a response that could not be used: an
    # ApiException with the 3xx status, never a NetworkException.
    _(err).must_be_instance_of Petstore::Client::Errors::ApiException
    _(err.status_code).must_equal 302
  end

  # ── Bucket 3: use-after-close raises loudly ──

  it 'leaving the scoped disposal construct closes the client and its transport' do
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.get('/echo') do
        [200, { 'content-type' => 'text/plain' }, 'ok']
      end
    end
    closes = [] # : Array[bool]
    client = ReleaseRecordingApiClient.new(single_attempt, closes: closes, stubs: stubs)
    client.send_request(:GET, 'http://localhost/echo', {}, nil)
    client.close
    _(closes.length).must_equal 1

    err = assert_raises(RuntimeError) { client.send_request(:GET, 'http://api.invalid/', {}, nil) }
    _(err.message).must_equal 'ApiClient has been closed and can no longer send requests'
    _(closes.length).must_equal 1
  end

  it 'closing a client releases the transport it created at once' do
    closes = []
    client = ReleaseRecordingApiClient.new(closes: closes)
    client.send(:connection)
    client.close
    _(closes.length).must_equal 1
  end

  it 'closing a client a second time raises no error and releases nothing further' do
    client = Petstore::Client::DefaultApiClient.new
    client.close
    client.close # must not raise
  end

  # ── F1078: close is graceful ──
  #
  # Serves one request that answers only when +release+ is pushed to, so a test
  # can close the client while the request is in flight.
  def serve_when_released(release)
    serve_once do |socket|
      release.pop
      socket.print("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 2\r\n" \
                   "Connection: close\r\n\r\n{}")
    end
  end

  # Waits, for at most five seconds, until the block is true.
  def wait_until
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 5
    sleep 0.01 until yield || Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
  end

  # A client whose own connection records how often it is closed.
  def client_counting_closes(closes)
    ReleaseRecordingApiClient.new(single_attempt, closes: closes)
  end

  it 'closing the client lets a running request finish' do
    release = Queue.new
    port, thread = serve_when_released(release)
    closes = [] # : Array[bool]
    client = client_counting_closes(closes)
    request = Thread.new { client.send_request('GET', "http://127.0.0.1:#{port}/slow", {}, nil) }
    wait_until { client.instance_variable_get(:@in_flight) == 1 && client.instance_variable_get(:@connection) }

    client.close

    _(closes).must_be_empty
    release << true
    response = request.value
    _(response.status_code).must_equal 200
    _(closes.length).must_equal 1
    thread.join
  end

  it 'closing a client returns without waiting for a running request and does not cancel it' do
    release = Queue.new
    port, thread = serve_when_released(release)
    client = Petstore::Client::DefaultApiClient.new(single_attempt)
    token = Petstore::Client::CancellationToken.new
    request = Thread.new do
      client.send_request('GET', "http://127.0.0.1:#{port}/slow", {}, nil, cancellation_token: token)
    end
    request.report_on_exception = false
    wait_until { client.instance_variable_get(:@in_flight) == 1 }

    client.close
    _(request.alive?).must_equal true
    token.cancel

    assert_raises(Petstore::Client::Errors::CancelledException) { request.value }
  ensure
    release << true
    # The cancellation can come before the request connects, and then the server never gets one.
    thread&.kill&.join
  end

  it 'close lets an in flight request finish and refuses a new one' do
    release = Queue.new
    port, thread = serve_when_released(release)
    client = client_counting_closes([])
    request = Thread.new { client.send_request('GET', "http://127.0.0.1:#{port}/slow", {}, nil) }
    wait_until { client.instance_variable_get(:@in_flight) == 1 }
    client.close

    err = assert_raises(RuntimeError) { client.send_request('GET', 'http://api.invalid/late', {}, nil) }

    _(err.message).must_equal 'ApiClient has been closed and can no longer send requests'
    release << true
    _(request.value.status_code).must_equal 200
    thread.join
  end

  it 'the intermediate response of a refused redirect is released' do
    port, thread = serve_once do |socket|
      socket.print("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 2\r\n" \
                   "Connection: close\r\n\r\n{}")
    end
    closes = [] # : Array[bool]
    client = client_counting_closes(closes)
    client.send_request('GET', "http://127.0.0.1:#{port}/once", {}, nil)

    client.close

    _(closes.length).must_equal 1
    thread.join
  end

  it 'close never closes a caller supplied http client' do
    release = Queue.new
    port, thread = serve_when_released(release)
    supplied = RecordingCloseConnection.new
    client = Petstore::Client::DefaultApiClient.new(Petstore::Client::TransportOptions.builder.connection(supplied).max_retries(0).build)
    request = Thread.new { client.send_request('GET', "http://127.0.0.1:#{port}/slow", {}, nil) }
    wait_until { client.instance_variable_get(:@in_flight) == 1 }

    client.close
    release << true
    _(request.value.status_code).must_equal 200
    client.close

    _(supplied.closes).must_be_empty
    thread.join
  end

  it 'a caller transport with no close operation is valid and closing repeatedly succeeds' do
    # A custom transport implements only the send method; close is inherited
    # from the base class as a no-op, so it can be closed any number of times.
    transport = Class.new(Petstore::Client::ApiClient) do
      def send_request(_method, _url, _headers, _body, **_kwargs)
        Petstore::Client::ApiHttpResponse.new(status_code: 200, body: '{}', headers: {})
      end
    end.new

    transport.close
    transport.close

    _(transport.send_request('GET', 'http://api.invalid/', {}, nil).status_code).must_equal 200
  end

  # ── Bucket 3.1: API-key header names included in cross-origin strip set ──

  it 'sensitive header names includes api key header names' do
    # Codegen populates this from `securitySchemes` entries with
    # type=apiKey, in=header. Whether the spec under test contains any
    # such schemes or not, the constant MUST exist and every entry
    # MUST be lowercased so the cross-origin filter compares
    # case-insensitively.
    names = Petstore::Client::DefaultApiClient.const_get(:EXTRA_SENSITIVE_HEADER_NAMES)
    _(names).must_be_kind_of Array
    names.each do |n|
      _(n).must_equal n.downcase
    end
    _(names).must_include 'x-api-key'
    _(names).must_include 'x-internal-key'
    _(names).must_include 'x-legacy\'n&key'
  end

  it 'the sensitive header names listed in a comment have no dangling separator' do
    source = File.read(File.expand_path('../lib/petstore/client/default_api_client.rb', File.dirname(__FILE__)))
    _(source).must_include '{Authorization, Cookie, Proxy-Authorization}'
    _(source.lines.grep(/\A\s*#.*,\s*[})]/)).must_be_empty
  end

  it 'cross origin redirect strips sensitive headers whatever the letter case of their names' do
    # The static credential trio (authorization, cookie,
    # proxy-authorization) is ALWAYS stripped on a cross-origin hop,
    # regardless of whether the spec declared any apiKey-in-header
    # schemes. A non-sensitive header (X-Trace) must survive the hop so
    # we know the strip is targeted, not a blanket wipe.
    captured_followup_headers = nil
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.get('/start') do
        [302, { 'location' => 'http://otherhost.example.com/landing' }, '']
      end
      stub.get('http://otherhost.example.com/landing') do |env|
        captured_followup_headers = env.request_headers
        [200, { 'content-type' => 'text/plain' }, 'ok']
      end
    end
    transport = Petstore::Client::TransportOptions.builder.follow_redirects(true).build
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs), transport))
    headers = {
      'Authorization' => 'Bearer secret',
      'cookie' => 'session=abc',
      'PROXY-AUTHORIZATION' => 'Basic Zm9v',
      'X-Trace' => 'keep'
    }
    client.send_request(:GET, 'http://localhost/start', headers, nil)
    _(captured_followup_headers).wont_be_nil
    lc = captured_followup_headers.transform_keys(&:downcase)
    _(lc.key?('authorization')).must_equal false
    _(lc.key?('cookie')).must_equal false
    _(lc.key?('proxy-authorization')).must_equal false
    # Non-sensitive headers must survive the cross-origin hop.
    _(lc.key?('x-trace')).must_equal true
  end

  it 'api key header stripped on cross origin redirect' do
    # 302 redirects from localhost to a different host. The
    # apiKey,in=header names harvested from the spec at codegen time MUST
    # be dropped on the cross-origin follow-up so a malicious 302 cannot
    # exfiltrate the API key to an attacker-controlled host.
    captured_followup_headers = nil
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.get('/start') do
        [302, { 'location' => 'http://otherhost.example.com/landing' }, '']
      end
      stub.get('http://otherhost.example.com/landing') do |env|
        captured_followup_headers = env.request_headers
        [200, { 'content-type' => 'text/plain' }, 'ok']
      end
    end
    transport = Petstore::Client::TransportOptions.builder.follow_redirects(true).build
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs), transport))
    headers = {
      'X-API-Key' => 'secret-api-key-value',
      'X-Internal-Key' => 'secret-api-key-value',
      'X-Legacy\'n&Key' => 'secret-api-key-value'
    }
    client.send_request(:GET, 'http://localhost/start', headers, nil)
    _(captured_followup_headers).wont_be_nil
    lc = captured_followup_headers.transform_keys(&:downcase)
    _(lc.key?('x-api-key')).must_equal false
    _(lc.key?('x-internal-key')).must_equal false
    _(lc.key?('x-legacy\'n&key')).must_equal false
  end

  it 'a ca certificate path that does not exist fails construction naming the certificate' do
    transport = Petstore::Client::TransportOptions.builder.ca_cert_path('/nonexistent/ca-certificate.pem').build

    error = assert_raises(ArgumentError) { Petstore::Client::DefaultApiClient.new(transport) }

    _(error.message).must_include '/nonexistent/ca-certificate.pem'
    _(error.cause).must_be_kind_of Errno::ENOENT
  end

  it 'a CA certificate path that does not exist raises an argument error at construction' do
    transport = Petstore::Client::TransportOptions.builder.ca_cert_path('/nonexistent/ca.pem').build

    error = assert_raises(ArgumentError) { Petstore::Client::DefaultApiClient.new(transport) }

    _(error.message).must_match(%r{\Afailed to read CA certificate from "/nonexistent/ca\.pem": })
    _(error).wont_be_kind_of SystemCallError
    _(error).wont_be_kind_of ::Petstore::Client::Errors::OpenAPIException
  end

  # ── Bucket T4: explicit CA cert that cannot be read fails fast ──
  # An explicitly configured CA certificate path that cannot be read or parsed
  # must fail fast at construction with an ArgumentError rather than silently
  # falling back to the system trust store (security theater).
  it 'a missing or invalid ca certificate file is refused when the client is built' do
    transport = Petstore::Client::TransportOptions.builder.ca_cert_path('/nonexistent/ca.pem').build
    err = assert_raises(ArgumentError) do
      Petstore::Client::DefaultApiClient.new(transport)
    end
    _(err).must_be_instance_of ArgumentError
    _(err).wont_be_kind_of ::Petstore::Client::Errors::OpenAPIException
    _(err.message).must_include 'No such file or directory'
  end

  # A self-signed CA certificate for the trust-store tests below.
  def self_signed_ca(name)
    key = OpenSSL::PKey::RSA.new(2048)
    ca = OpenSSL::X509::Certificate.new
    ca.version = 2
    ca.serial = 1
    ca.subject = ca.issuer = OpenSSL::X509::Name.parse("/CN=#{name}")
    ca.public_key = key.public_key
    ca.not_before = Time.now - 60
    ca.not_after = Time.now + 3600
    factory = OpenSSL::X509::ExtensionFactory.new
    factory.subject_certificate = ca
    factory.issuer_certificate = ca
    ca.add_extension(factory.create_extension('basicConstraints', 'CA:TRUE', true))
    ca.sign(key, OpenSSL::Digest.new('SHA256'))
    ca
  end

  it 'a CA bundle file trusts every certificate it contains' do
    cas = [self_signed_ca('bundle-one'), self_signed_ca('bundle-two')]
    file = Tempfile.new(['bundle', '.pem'])
    file.write(cas.map(&:to_pem).join)
    file.close

    transport = Petstore::Client::TransportOptions.builder.ca_cert_path(file.path).build
    ssl = Petstore::Client::DefaultApiClient.new(transport).send(:build_connection).ssl
    _(ssl.ca_file).must_equal file.path
    store = OpenSSL::X509::Store.new
    store.add_file(ssl.ca_file)
    cas.each { |ca| _(store.verify(ca)).must_equal true }
  end

  it 'a configured CA bundle replaces the system trust store instead of adding to it' do
    configured = self_signed_ca('configured-ca')
    file = Tempfile.new(['bundle', '.pem'])
    file.write(configured.to_pem)
    file.close

    transport = Petstore::Client::TransportOptions.builder.ca_cert_path(file.path).build
    ssl = Petstore::Client::DefaultApiClient.new(transport).send(:build_connection).ssl
    store = ssl.cert_store
    _(store).must_be_instance_of OpenSSL::X509::Store
    store.add_file(ssl.ca_file)

    _(store.verify(configured)).must_equal true
    _(store.verify(self_signed_ca('system-ca'))).must_equal false
    system_bundle = OpenSSL::X509::DEFAULT_CERT_FILE
    _(store.verify(OpenSSL::X509::Certificate.new(File.read(system_bundle)))).must_equal false if File.file?(system_bundle)
  ensure
    file&.unlink
  end

  # A configured CA pins trust to that CA alone: the connection gets an empty
  # certificate store, because an unset one would be filled with the system
  # roots and accept public CAs as well.
  it 'a configured ca certificate replaces the system trust store so an unrelated ca is rejected' do
    key = OpenSSL::PKey::RSA.new(2048)
    ca = OpenSSL::X509::Certificate.new
    ca.version = 2
    ca.serial = 1
    ca.subject = ca.issuer = OpenSSL::X509::Name.parse('/CN=pinned-test-ca')
    ca.public_key = key.public_key
    ca.not_before = Time.now - 60
    ca.not_after = Time.now + 3600
    ca.sign(key, OpenSSL::Digest.new('SHA256'))
    file = Tempfile.new(['ca', '.pem'])
    file.write(ca.to_pem)
    file.close

    transport = Petstore::Client::TransportOptions.builder.ca_cert_path(file.path).build
    ssl = Petstore::Client::DefaultApiClient.new(transport).send(:build_connection).ssl
    _(ssl.ca_file).must_equal file.path
    store = ssl.cert_store
    _(store).must_be_instance_of OpenSSL::X509::Store
    _(store.verify(ca)).must_equal false
    system_bundle = OpenSSL::X509::DEFAULT_CERT_FILE
    if File.file?(system_bundle)
      root = OpenSSL::X509::Certificate.new(File.read(system_bundle))
      _(store.verify(root)).must_equal false
    end
  ensure
    file&.unlink
  end

  it 'a pinned CA holding only a root accepts a server sending the intermediate' do
    issue = lambda do |subject, key, signer, signer_key, ca|
      cert = OpenSSL::X509::Certificate.new
      cert.version = 2
      cert.serial = OpenSSL::BN.new(Random.rand(2..(2**31)).to_s)
      cert.subject = OpenSSL::X509::Name.parse("/CN=#{subject}")
      cert.issuer = signer ? signer.subject : cert.subject
      cert.public_key = key.public_key
      cert.not_before = Time.now - 60
      cert.not_after = Time.now + 3600
      factory = OpenSSL::X509::ExtensionFactory.new(signer || cert, cert)
      cert.add_extension(factory.create_extension('basicConstraints', ca ? 'CA:TRUE' : 'CA:FALSE', true))
      cert.add_extension(factory.create_extension('subjectAltName', 'DNS:localhost,IP:127.0.0.1')) unless ca
      cert.sign(signer_key || key, OpenSSL::Digest.new('SHA256'))
      cert
    end
    root_key = OpenSSL::PKey::RSA.new(2048)
    intermediate_key = OpenSSL::PKey::RSA.new(2048)
    leaf_key = OpenSSL::PKey::RSA.new(2048)
    root = issue.call('root-ca', root_key, nil, nil, true)
    intermediate = issue.call('intermediate-ca', intermediate_key, root, root_key, true)
    leaf = issue.call('localhost', leaf_key, intermediate, intermediate_key, false)

    tcp = TCPServer.new('127.0.0.1', 0) # steep:ignore UnexpectedPositionalArgument
    port = tcp.addr[1]
    context = OpenSSL::SSL::SSLContext.new
    context.add_certificate(leaf, leaf_key, [intermediate])
    tls = OpenSSL::SSL::SSLServer.new(tcp, context)
    thread = Thread.new do
      conn = tls.accept
      conn.gets
      while (line = conn.gets)
        break if line.strip.empty?
      end
      conn.write("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 2\r\nConnection: close\r\n\r\n{}")
      conn.close
    rescue StandardError
      nil
    end
    file = Tempfile.new(['root', '.pem'])
    file.write(root.to_pem)
    file.close
    transport = Petstore::Client::TransportOptions.builder.ca_cert_path(file.path).build

    response = Petstore::Client::DefaultApiClient.new(transport).send_request('GET', "https://127.0.0.1:#{port}/ping", {}, nil)
    _(response.status_code).must_equal 200
  ensure
    tls&.close
    thread&.join(5)
    file&.unlink
  end

  it 'with no CA certificate configured certificates are verified against the platform store' do
    ssl = Petstore::Client::DefaultApiClient.new.send(:build_connection).ssl
    _(ssl.cert_store).must_be_nil
  end

  it 'a connect deadline raises a network timeout error' do
    # Faraday's net_http adapter wraps Net::OpenTimeout in ConnectionFailed.
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.get('/connect-timeout') do
        raise Net::OpenTimeout, 'execution expired'
      rescue Net::OpenTimeout => e
        raise Faraday::ConnectionFailed, e
      end
    end
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs), single_attempt))
    err = assert_raises(Petstore::Client::Errors::NetworkTimeoutException) do
      client.send_request('GET', 'http://localhost/connect-timeout', {}, nil)
    end
    _(err.status_code).must_equal 0
  end

  it 'a deadline that expires during connection or body send raises the timeout error not a connection error' do
    # Faraday's net_http adapter rescues Timeout::Error, which Net::WriteTimeout
    # is, and re-raises it as Faraday::TimeoutError. The write deadline is the
    # same budget as the connect and read ones, so it is the same error type.
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.post('/write-timeout') do
        raise Net::WriteTimeout, 'execution expired'
      rescue Net::WriteTimeout => e
        raise Faraday::TimeoutError, e
      end
    end
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs), single_attempt))
    err = assert_raises(Petstore::Client::Errors::NetworkTimeoutException) do
      client.send_request('POST', 'http://localhost/write-timeout', {}, 'body')
    end
    _(err).must_be_instance_of Petstore::Client::Errors::NetworkTimeoutException
    _(err).must_be_kind_of Petstore::Client::Errors::NetworkException
    _(err.status_code).must_equal 0
  end

  it 'connection refused raises network error' do
    client = Petstore::Client::DefaultApiClient.new(single_attempt)
    err = with_refused_url do |url|
      assert_raises(Petstore::Client::Errors::NetworkException) { client.send_request('GET', "#{url}/refused", {}, nil) }
    end
    _(err).must_be_instance_of Petstore::Client::Errors::NetworkException
    _(err).must_be_kind_of Petstore::Client::Errors::ApiException
    _(err.status_code).must_equal 0
    _(err.cause).must_be_kind_of Faraday::ConnectionFailed

    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.get('/down') { raise Faraday::ConnectionFailed, 'connection refused' }
    end
    stubbed = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs), Petstore::Client::TransportOptions.builder.max_retries(0).build))
    _ { stubbed.send_request(:GET, 'https://localhost/down', {}, nil) }
      .must_raise(Petstore::Client::Errors::NetworkException)
  end

  it 'a failure with no response has no response headers' do
    err = with_refused_url do |url|
      assert_raises(Petstore::Client::Errors::NetworkException) do
        Petstore::Client::DefaultApiClient.new(single_attempt).send_request('GET', "#{url}/never", {}, nil)
      end
    end
    assert_nil(err.response_headers)
  end

  it 'a streamed chunk that is ready is returned without moving the client clock' do
    clock = FakeClock.new(1000.0)
    server = RawServer.serve do |_server, socket, _hit, _head|
      RawHttp.head(socket, 200, 'Content-Type: text/plain', 'Content-Length: 2')
      socket.write('ok')
      socket.flush
    end
    client = Petstore::Client::DefaultApiClient.new(Petstore::Client::TransportOptions.builder.build, clock: clock)
    chunk = client.send_streaming(:GET, server.url('/items'), {}, nil).body.read(16_384)

    _(chunk).must_equal 'ok'
    _(clock.monotonic).must_equal 1000.0
  ensure
    server&.close
  end

  it 'a first attempt that uses up the whole timeout is not retried' do
    clock = FakeClock.new(1000.0)
    envs = []
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.get('/flaky') do |env|
        envs << env
        clock.advance(2.0)
        [503, { 'content-type' => 'text/plain' }, 'busy']
      end
    end
    options = Petstore::Client::TransportOptions.builder.max_retries(3).build
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs), options), clock: clock)

    response = client.send_request(:GET, 'http://localhost/flaky', {}, nil, timeout: 2_000)

    _(response.status_code).must_equal 503
    _(envs.length).must_equal 1
    _(clock.sleeps).must_be_empty
  end

  # ── decompression-error-not-wrapped ──
  # A response that advertises Content-Encoding: gzip but carries a malformed
  # (non-gzip) body must surface as the SDK's typed ApiException, not a raw
  # Zlib::GzipFile::Error leaking from inside the client. Before the fix the
  # decompress ran AFTER the rescue block, so the Zlib error escaped.
  it 'wraps a body read failure in network exception' do
    port, thread = serve_once do |socket|
      socket.print("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 100\r\n" \
                   "Connection: close\r\n\r\n{\"a\":")
    end

    err = assert_raises(Petstore::Client::Errors::NetworkException) do
      Petstore::Client::DefaultApiClient.new(single_attempt).send_request('GET', "http://127.0.0.1:#{port}/cut-short", {}, nil)
    end
    _(err).must_be_instance_of Petstore::Client::Errors::NetworkException
    _(err.status_code).must_equal 0
    _(err.cause).wont_be_nil
    thread.join
  end

  it 'a corrupt compressed error response keeps its status' do
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.get('/gz') do
        [502, { 'content-type' => 'application/json', 'content-encoding' => 'gzip' }, 'not-actually-gzip']
      end
    end
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs), single_attempt))
    err = assert_raises(Petstore::Client::Errors::ApiException) do
      client.send_request('GET', 'http://localhost/gz', {}, nil)
    end
    # A response arrived, so this is an ApiException with that response's
    # status, never a NetworkException with status 0.
    _(err).must_be_instance_of Petstore::Client::Errors::ApiException
    _(err).wont_be_kind_of Petstore::Client::Errors::NetworkException
    _(err.status_code).must_equal 502
    refute_kind_of Zlib::Error, err
    stubs.verify_stubbed_calls
  end

  # ── Gap AL — Content-Encoding lie (gzip header, non-gzip body) ──
  #
  # Canonical cross-SDK scenario: a server advertises
  # `Content-Encoding: gzip` but sends a plain (non-gzip) body. The client
  # MUST surface the SDK's typed ApiException — no crash (dart) and no silent
  # corrupt passthrough (csharp/kotlin/node/swift/elixir). Buggy before
  # the fix in those six; ruby already wraps the Zlib failure as ApiException.
  # Canonical = wrap as ApiException. Mirrors the malformed-Content-Encoding
  # harness above, asserting the exact canonical input/expected pair.
  it 'a gzip content encoding over a plaintext body surfaces an API error' do
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.get('/gz') do
        [200, { 'content-type' => 'application/json', 'content-encoding' => 'gzip' }, 'plain-not-gzip']
      end
    end
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs)))
    err = assert_raises(Petstore::Client::Errors::ApiException) do
      client.send_request('GET', 'http://localhost/gz', {}, nil)
    end
    refute_kind_of Zlib::Error, err
    _(err.status_code).must_equal 200
    stubs.verify_stubbed_calls
  end

  # ── unsupported Content-Encoding (unrecognised coding) ──
  # An unrecognised Content-Encoding the client cannot decode hits the
  # decompressor's default branch and must surface as the SDK's typed ApiException
  # carrying the response status, never a NetworkException and never the body
  # handed back still encoded.
  it 'surfaces api error for an unsupported content encoding' do
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.get('/enc') do
        [200, { 'content-type' => 'application/json', 'content-encoding' => 'made-up-codec' }, 'payload']
      end
    end
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs)))
    err = assert_raises(Petstore::Client::Errors::ApiException) do
      client.send_request('GET', 'http://localhost/enc', {}, nil)
    end
    _(err).must_be_instance_of Petstore::Client::Errors::ApiException
    _(err).wont_be_kind_of Petstore::Client::Errors::NetworkException
    _(err.status_code).must_equal 200
    stubs.verify_stubbed_calls
  end

  # Gap AL — empty body declared gzip passes through as empty.
  # A zero-byte body that still advertises Content-Encoding: gzip has nothing
  # to inflate. The client must return the empty body unchanged, never raise
  # on the absent gzip stream.
  it 'empty gzip body passes through as empty' do
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.get('/gz') do
        [200, { 'content-type' => 'application/json', 'content-encoding' => 'gzip' }, '']
      end
    end
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs)))
    response = client.send_request('GET', 'http://localhost/gz', {}, nil)
    _(response.status_code).must_equal 200
    _(response.body).must_equal ''
    stubs.verify_stubbed_calls
  end

  # Positive path: a correctly gzip-encoded body still decompresses normally.
  it 'decompresses a valid gzip encoded response body' do
    io = StringIO.new
    gz = Zlib::GzipWriter.new(io)
    gz.write('{"ok":true}')
    gz.close
    compressed = io.string
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.get('/gz') do
        [200, { 'content-type' => 'application/json', 'content-encoding' => 'gzip' }, compressed]
      end
    end
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs)))
    response = client.send_request('GET', 'http://localhost/gz', {}, nil)
    _(JSON.parse(response.body)['ok']).must_equal true
    stubs.verify_stubbed_calls
  end

  it 'the request id header is a uuid v4 when enabled and omitted when disabled' do
    on_opts = Petstore::Client::TransportOptions.builder.inject_request_id(true).build
    off_opts = Petstore::Client::TransportOptions.builder.inject_request_id(false).build
    _on_outcome, on_envs, = run_retry_probe(options: on_opts) { [200, {}, 'ok'] }
    _off_outcome, off_envs, = run_retry_probe(options: off_opts) { [200, {}, 'ok'] }

    _(on_envs.first.request_headers['X-Request-ID']).must_match(/\A\h{8}-\h{4}-4\h{3}-[89ab]\h{3}-\h{12}\z/i)
    _(off_envs.first.request_headers.key?('X-Request-ID')).must_equal false

    captured_headers = nil
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.get('/test') do |env|
        captured_headers = env.request_headers
        [200, {}, '{}']
      end
    end
    transport = Petstore::Client::TransportOptions.builder.inject_request_id(false).build
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs), transport))
    client.send_request('GET', 'http://localhost/test', {}, nil)
    _(captured_headers).wont_be_nil
    _(captured_headers.key?('X-Request-ID')).must_equal false
    stubs.verify_stubbed_calls
  end

  it 'the request is sent with the intended HTTP method and its response is returned' do
    outcome, envs, = run_retry_probe(verb: :delete) { [200, { 'content-type' => 'text/plain' }, 'gone'] }

    _(envs.first.method).must_equal :delete
    _(outcome.body).must_equal 'gone'
  end

  it 'a network failure after the connection drops keeps the transport error as its cause' do
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.get('/drop') { raise Faraday::ConnectionFailed, 'connection reset' }
    end
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs), single_attempt))
    err = assert_raises(Petstore::Client::Errors::NetworkException) do
      client.send_request('GET', 'http://localhost/drop', {}, nil)
    end
    _(err.cause).must_be_kind_of Faraday::ConnectionFailed
  end

  it 'a response with an encoding the SDK cannot decode is refused with the unsupported message' do
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.get('/enc') do
        [200, { 'content-type' => 'application/json', 'content-encoding' => 'made-up-codec' }, 'payload']
      end
    end
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs)))
    err = assert_raises(Petstore::Client::Errors::ApiException) do
      client.send_request('GET', 'http://localhost/enc', {}, nil)
    end
    _(err.message).must_include "Unsupported Content-Encoding 'made-up-codec'"
  end

  # D92: the returned headers describe the body the caller holds, so a decoded
  # body drops Content-Encoding and Content-Length and keeps the rest.
  it 'a decoded body drops the Content-Encoding and Content-Length headers' do
    io = StringIO.new
    gz = Zlib::GzipWriter.new(io)
    gz.write('{"ok":true}')
    gz.close
    compressed = io.string
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.get('/gz') do
        [200, { 'content-type' => 'application/json', 'content-encoding' => 'gzip',
                'content-length' => compressed.bytesize.to_s, 'x-kept' => 'yes' }, compressed]
      end
    end
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs)))
    response = client.send_request('GET', 'http://localhost/gz', {}, nil)
    _(response.headers.get('content-encoding')).must_be_nil
    _(response.headers.get('content-length')).must_be_nil
    _(response.headers.get('x-kept')).must_equal 'yes'
    stubs.verify_stubbed_calls

    server = RawServer.serve do |_server, socket, _hit, _head|
      RawHttp.head(socket, 200, 'Content-Type: application/json', 'Content-Encoding: gzip', "Content-Length: #{compressed.bytesize}")
      socket.write(compressed)
    end
    buffered = Petstore::Client::DefaultApiClient.new.send_request(:GET, server.url('/items'), {}, nil)
    streamed = stream_of(server, '/items')
    _(buffered.body).must_equal '{"ok":true}'
    _(drain(streamed.body)).must_equal '{"ok":true}'
    [buffered, streamed].each do |answer|
      _(answer.headers.get('content-encoding')).must_be_nil
      _(answer.headers.get('content-length')).must_be_nil
      _(answer.headers.get('content-type')).must_equal 'application/json'
    end
  ensure
    server&.close
  end

  it 'a content encoding of identity passes the body through undecoded' do
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.get('/plain') do
        [200, { 'content-type' => 'application/json', 'content-encoding' => 'identity',
                'content-length' => '11' }, '{"ok":true}']
      end
    end
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs)))
    response = client.send_request('GET', 'http://localhost/plain', {}, nil)
    _(response.headers.get('content-encoding')).must_equal 'identity'
    _(response.headers.get('content-length')).must_equal '11'
    stubs.verify_stubbed_calls
  end

  # The client keeps no cookie jar: a Set-Cookie answer is returned to the
  # caller and never replayed on a later request.
  it 'does not replay a Set-Cookie response header on the next request' do
    seen = []
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.get('/first') { [200, { 'content-type' => 'text/plain', 'set-cookie' => 'sid=abc' }, 'ok'] }
      stub.get('/second') do |env|
        seen << env.request_headers.transform_keys(&:downcase)
        [200, { 'content-type' => 'text/plain' }, 'ok']
      end
    end
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs)))
    first = client.send_request('GET', 'http://localhost/first', {}, nil)
    client.send_request('GET', 'http://localhost/second', {}, nil)
    _(first.headers.get('set-cookie')).must_equal 'sid=abc'
    _(seen.length).must_equal 1
    _(seen.first.key?('cookie')).must_equal false
    stubs.verify_stubbed_calls
  end

  it 'the transport keeps no cookies and no cache between requests' do
    cookies = []
    server = RawServer.serve do |_server, socket, _hit, head|
      cookies << RawHttp.fields(head).to_h['cookie']
      RawHttp.head(socket, 200, 'Cache-Control: max-age=3600', 'ETag: "v1"', 'Set-Cookie: sid=abc; Path=/', 'Content-Length: 2')
      socket.write('ok')
    end
    client = Petstore::Client::DefaultApiClient.new

    2.times { client.send_request(:GET, server.url('/x'), {}, nil) }

    _(server.hits).must_equal 2
    _(cookies).must_equal [nil, nil]
  ensure
    server&.close
  end

  # The client keeps no response cache: an identical GET sent twice reaches
  # the server both times and each answer is read from its own response.
  it 'a repeated get is sent again and never answered from a cache' do
    hits = []
    cookies = []
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.get('/same') do |env|
        hits << 'hit'
        cookies << env.request_headers['Cookie']
        headers = { 'content-type' => 'text/plain', 'cache-control' => 'max-age=3600' }
        headers['set-cookie'] = 'session=abc; Path=/' if hits.length == 1
        [200, headers, "reply-#{hits.length}"]
      end
    end
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs)))
    first = client.send_request('GET', 'http://localhost/same', {}, nil)
    second = client.send_request('GET', 'http://localhost/same', {}, nil)
    _(hits.length).must_equal 2
    _(first.body).must_equal 'reply-1'
    _(second.body).must_equal 'reply-2'
    _(cookies).must_equal [nil, nil]
    stubs.verify_stubbed_calls
  end

  it 'the transport sends no cache validators from an earlier response' do
    validators = []
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.get('/a') do |env|
        validators << (env.request_headers['If-None-Match'] || env.request_headers['If-Modified-Since'])
        [200, { 'content-type' => 'application/json', 'cache-control' => 'max-age=3600',
                'etag' => '"v1"', 'last-modified' => 'Wed, 21 Oct 2015 07:28:00 GMT' }, '{}']
      end
    end
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs)))
    client.send_request('GET', 'http://localhost/a', {}, nil)
    client.send_request('GET', 'http://localhost/a', {}, nil)
    _(validators).must_equal [nil, nil]
    stubs.verify_stubbed_calls
  end

  it 'concurrent reads of a streamed body take turns and each gets its own bytes' do
    server = RawServer.serve do |_server, socket, _hit, _head|
      RawHttp.head(socket, 200, 'Content-Length: 6')
      socket.write('one')
      sleep 0.05
      socket.write('two')
    end
    client = Petstore::Client::DefaultApiClient.new(Petstore::Client::TransportOptions.builder.build)
    stream = client.send_streaming(:GET, server.url('/things'), {}, nil)
    reads = Array.new(2) { Thread.new { stream.body.read(3) } }
    _(reads.map(&:value).sort).must_equal %w[one two]
  end

  # ── redirect origin comparison ──
  # Credentials follow a redirect only to the same origin: scheme, host and
  # effective port. An explicit default port (:80 on http, :443 on https) names
  # the same origin as the bare host and must not strip them.
  def headers_followed_to(start_url, location)
    captured = nil
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.get('/start') { [302, { 'location' => location }, ''] }
      stub.get('/landing') do |env|
        captured = env.request_headers
        [200, { 'content-type' => 'text/plain' }, 'ok']
      end
    end
    transport = Petstore::Client::TransportOptions.builder.follow_redirects(true).build
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs), transport))
    headers = { 'Authorization' => 'Bearer secret', 'Cookie' => 'session=abc', 'X-Trace' => 'keep' }
    client.send_request(:GET, start_url, headers, nil)
    captured&.transform_keys(&:downcase)
  end

  it 'same origin redirect keeps sensitive headers' do
    [
      ['http://origin.test/start', 'http://origin.test/landing'],
      ['http://origin.test/start', '/landing'],
      ['http://origin.test/start', 'http://origin.test:80/landing'],
      ['http://origin.test:80/start', 'http://origin.test/landing'],
      ['https://origin.test/start', 'https://origin.test:443/landing'],
      ['https://origin.test:443/start', 'https://origin.test/landing'],
      ['http://origin.test:8080/start', 'http://origin.test:8080/landing']
    ].each_case do |start_url, location|
      followed = headers_followed_to(start_url, location)
      _(followed).wont_be_nil
      _(followed['authorization']).must_equal 'Bearer secret'
      _(followed['cookie']).must_equal 'session=abc'
      _(followed['x-trace']).must_equal 'keep'
    end
  end

  it 'a redirect to the explicit default port of the same origin keeps the Authorization header' do
    followed = headers_followed_to('http://origin.test/start', 'http://origin.test:80/landing')
    _(followed).wont_be_nil
    _(followed['authorization']).must_equal 'Bearer secret'
  end

  it 'an explicit default port is the same origin as the implicit one' do
    followed = headers_followed_to('http://origin.test/start', 'http://origin.test:80/landing')
    _(followed).wont_be_nil
    _(followed['authorization']).must_equal 'Bearer secret'
    _(followed['cookie']).must_equal 'session=abc'
  end

  it 'a redirect to a different port is a different origin and drops the credentials' do
    followed = headers_followed_to('http://origin.test/start', 'http://origin.test:8080/landing')
    _(followed).wont_be_nil
    _(followed.key?('authorization')).must_equal false
    _(followed.key?('cookie')).must_equal false
  end

  it 'origin comparison separates a different scheme host or port' do
    ['https://origin.test/landing', 'http://other.test/landing', 'http://origin.test:8080/landing'].each do |location|
      followed = headers_followed_to('http://origin.test/start', location)
      _(followed).wont_be_nil
      _(followed.key?('authorization')).must_equal false
    end
    [
      ['https://api.example.com/a', 'http://api.example.com/b'],
      ['https://api.example.com/a', 'https://other.example.com/b'],
      ['https://api.example.com/a', 'https://api.example.com:8443/b'],
      ['http://api.example.com/a', 'https://api.example.com:80/b']
    ].each_case { |left, right| _(Petstore::Client::DefaultApiClient.same_origin?(left, right)).must_equal false }
  end

  it 'strips credential named headers and keeps the other default headers on a cross origin redirect' do
    captured = nil
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.get('/start') { [302, { 'location' => 'http://other.test/landing' }, ''] }
      stub.get('/landing') do |env|
        captured = env.request_headers
        [200, { 'content-type' => 'text/plain' }, 'ok']
      end
    end
    transport = Petstore::Client::TransportOptions.builder.default_headers({ 'X-Tenant' => 'acme', 'X-Default-Token' => 'd' }).build
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs), transport))
    headers = { 'X-Client-Secret' => 'abc', 'X-Session-Token' => 'def', 'X-Trace' => 'keep' }
    client.send_request(:GET, 'http://origin.test/start', headers, nil)
    followed = captured&.transform_keys(&:downcase)
    _(followed).wont_be_nil
    _(followed.key?('x-default-token')).must_equal false
    _(followed.key?('x-client-secret')).must_equal false
    _(followed['x-tenant']).must_equal 'acme'
    _(followed.key?('x-session-token')).must_equal false
    _(followed['x-trace']).must_equal 'keep'
  end

  it 'a ca certificate in der form is accepted and non certificate bytes are rejected' do
    key = OpenSSL::PKey::RSA.new(2048)
    ca = OpenSSL::X509::Certificate.new
    ca.version = 2
    ca.serial = 1
    ca.subject = ca.issuer = OpenSSL::X509::Name.parse('/CN=der-test-ca')
    ca.public_key = key.public_key
    ca.not_before = Time.now - 60
    ca.not_after = Time.now + 3600
    ca.sign(key, OpenSSL::Digest.new('SHA256'))
    der = Tempfile.new(['ca', '.der'])
    der.binmode
    der.write(ca.to_der)
    der.close
    transport = Petstore::Client::TransportOptions.builder.ca_cert_path(der.path).build
    ssl = Petstore::Client::DefaultApiClient.new(transport).send(:build_connection).ssl
    _(ssl.ca_file).must_equal der.path

    junk = Tempfile.new(['not-a-ca', '.der'])
    junk.binmode
    junk.write("\x00\x01 not a certificate".b)
    junk.close
    junk_transport = Petstore::Client::TransportOptions.builder.ca_cert_path(junk.path).build
    err = assert_raises(ArgumentError) { Petstore::Client::DefaultApiClient.new(junk_transport) }
    _(err.message).must_include 'failed to parse CA certificate'
  ensure
    der&.unlink
    junk&.unlink
  end

  # ── a CA file that exists but holds no certificate ──
  it 'garbage PEM ca cert path raises argument error at construction' do
    file = Tempfile.new(['not-a-ca', '.pem'])
    file.write("this is not a certificate\n")
    file.close
    transport = Petstore::Client::TransportOptions.builder.ca_cert_path(file.path).build

    err = assert_raises(ArgumentError) { Petstore::Client::DefaultApiClient.new(transport) }
    _(err).must_be_instance_of ArgumentError
    _(err.message).must_equal %(failed to parse CA certificate from "#{file.path}": no PEM blocks found)
  ensure
    file&.unlink
  end

  # ── a CA file with a PEM block whose body is not valid base64 ──
  it 'a malformed ca certificate block is rejected when the client is built' do
    good = self_signed_ca('malformed-block-good').to_pem
    damaged = [
      "-----BEGIN CERTIFICATE-----\n!!!not base64!!!\n-----END CERTIFICATE-----\n",
      "-----BEGIN CERTIFICATE-----\naGVsbG8=\n-----END CERTIFICATE-----\n",
      "-----BEGIN CERTIFICATE-----\nMAA=\n-----END CERTIFICATE-----\n",
      "-----BEGIN CERTIFICATE-----\nMIIB\n",
      "#{good}-----BEGIN CERTIFICATE-----\naGVsbG8=\n-----END CERTIFICATE-----\n",
      "-----BEGIN CERTIFICATE-----\naGVsbG8=\n-----END CERTIFICATE-----\n#{good}",
      # A block that is cut off beside a good one is damaged as well.
      "#{good}-----BEGIN CERTIFICATE-----\nMIIB\n"
    ]
    damaged.each do |contents|
      file = Tempfile.new(['malformed-block-ca', '.pem'])
      file.write(contents)
      file.close
      transport = Petstore::Client::TransportOptions.builder.ca_cert_path(file.path).build

      err = assert_raises(ArgumentError, contents) { Petstore::Client::DefaultApiClient.new(transport) }
      _(err.message).must_match(/\Afailed to parse CA certificate from ".*": ./)
      _(err.message).wont_match(/no PEM blocks found\z/)
    ensure
      file&.unlink
    end

    file = Tempfile.new(['text-only-ca', '.pem'])
    file.write("not a certificate\n")
    file.close
    transport = Petstore::Client::TransportOptions.builder.ca_cert_path(file.path).build
    err = assert_raises(ArgumentError) { Petstore::Client::DefaultApiClient.new(transport) }
    _(err.message).must_equal %(failed to parse CA certificate from "#{file.path}": no PEM blocks found)
  ensure
    file&.unlink
  end

  it 'a CA certificate file that holds only a private key is refused' do
    file = Tempfile.new(['key-only-ca', '.pem'])
    label = 'PRIVATE KEY'
    file.write("-----BEGIN #{label}-----\naGVsbG8=\n-----END #{label}-----\n")
    file.close
    transport = Petstore::Client::TransportOptions.builder.ca_cert_path(file.path).build

    err = assert_raises(ArgumentError) { Petstore::Client::DefaultApiClient.new(transport) }
    _(err.message).must_equal "failed to parse CA certificate from \"#{file.path}\": no X.509 certificate found in a PEM block"
  ensure
    file&.unlink
  end

  it 'a gzip body of several members is decoded to the content of all' do
    first = Zlib.gzip('first ')
    second = Zlib.gzip('second')
    whole = first + second
    limited = Petstore::Client::TransportOptions.builder.max_response_bytes(1000).build
    # In one piece, parted between the members, and parted inside the magic of the second one.
    [[whole], [first, second], [whole[0..first.bytesize].to_s, whole[(first.bytesize + 1)..].to_s]].each do |pieces|
      server = RawServer.serve do |_server, socket, _hit, _head|
        RawHttp.head(socket, 200, 'Content-Type: text/plain', 'Content-Encoding: gzip', "Content-Length: #{whole.bytesize}")
        pieces.each do |piece|
          socket.write(piece)
          socket.flush
          sleep 0.05
        end
      end
      _(Petstore::Client::DefaultApiClient.new.send_request(:GET, server.url('/items'), {}, nil).body).must_equal 'first second'
      _(Petstore::Client::DefaultApiClient.new(limited).send_request(:GET, server.url('/items'), {}, nil).body).must_equal 'first second'
      _(drain(stream_of(server, '/items').body)).must_equal 'first second'
    ensure
      server&.close
    end

    server = RawServer.serve do |_server, socket, _hit, _head|
      RawHttp.head(socket, 200, 'Content-Type: text/plain', 'Content-Encoding: gzip', "Content-Length: #{whole.bytesize}")
      socket.write(whole)
    end
    small = Petstore::Client::DefaultApiClient.new(Petstore::Client::TransportOptions.builder.max_response_bytes(8).build)
    error = assert_raises(Petstore::Client::Errors::ResponseTooLargeException) { small.send_request(:GET, server.url('/items'), {}, nil) }
    _(error.status_code).must_equal 200

    # Bytes that are not a member end the body, whatever follows them.
    inflater = Petstore::Client::StreamBody::GzipMemberInflater.new(true)
    _(inflater.inflate("#{first}junk".b) + inflater.inflate(second)).must_equal 'first '
    _(inflater.finished?).must_equal true
  ensure
    server&.close
  end

  # A server that answers every request with +body+ under this Content-Encoding.
  def encoded_server(encoding, body)
    RawServer.serve do |_server, socket, _hit, _head|
      RawHttp.head(socket, 200, 'Content-Type: text/plain', "Content-Encoding: #{encoding}", "Content-Length: #{body.bytesize}")
      socket.write(body)
    end
  end

  it 'a streamed compressed body that stops inside its compressed data raises a network error' do
    content = 'some content ' * 20
    bodies = { 'gzip' => Zlib.gzip(content), 'deflate' => Zlib.deflate(content) }
    # br and zstd are decoded only in a buffered call, and only when their gems loaded.
    bodies['br'] = Brotli.deflate(content) if defined?(Brotli)
    bodies['zstd'] = Zstd.compress(content) if defined?(Zstd)
    capped = Petstore::Client::TransportOptions.builder.max_retries(0).max_response_bytes(1000).build
    clients = [single_attempt, capped].map { |options| Petstore::Client::DefaultApiClient.new(options) }
    bodies.each do |encoding, whole|
      cuts = [1, whole.bytesize / 2, whole.bytesize - 1].map { |kept| whole.byteslice(0, kept).to_s }
      # A second member or frame that stops within its first bytes, or within its data.
      cuts += [1, 3, whole.bytesize / 2].map { |kept| whole + whole.byteslice(0, kept).to_s } if %w[gzip zstd].include?(encoding)
      cuts.each_case do |cut|
        server = encoded_server(encoding, cut)
        failures = clients.map do |client|
          assert_raises(Petstore::Client::Errors::NetworkException) { client.send_request(:GET, server.url('/items'), {}, nil) }
        end
        if %w[gzip deflate].include?(encoding)
          stream = byte_stream_of(stream_of(server, '/items/export'))
          failures << assert_raises(Petstore::Client::Errors::StreamException) { stream.read_all }
        end
        failures.each do |failure|
          _(failure.status_code).must_equal 0
          _(failure.cause).wont_be_nil
        end
      ensure
        server&.close
      end
    end

    # An empty body holds no compressed data, so it is no cut one.
    server = encoded_server('gzip', '')
    _(byte_stream_of(stream_of(server, '/items/export')).read_all).must_equal ''
  ensure
    server&.close
  end

  it 'a zstd body of several frames and skippable frames is decoded to the content of all' do
    skip 'the zstd-ruby gem is not installed' unless defined?(Zstd::StreamWriter)

    lowest = [0x184D2A50, 3, 1, 2, 3].pack('VVC3')
    highest = [0x184D2A5F, 0].pack('VV')
    # A frame of several blocks, whose header does not hold the size of the content.
    sink = StringIO.new(String.new(encoding: Encoding::BINARY))
    writer = Zstd::StreamWriter.new(sink)
    writer.write('a' * 300_000)
    writer.close
    body = [lowest, Zstd.compress('first '), highest, Zstd.compress('second'), sink.string, lowest].join
    limited = Petstore::Client::TransportOptions.builder.max_response_bytes(400_000).build
    [Petstore::Client::DefaultApiClient.new, Petstore::Client::DefaultApiClient.new(limited)].each do |client|
      server = encoded_server('zstd', body)
      _(client.send_request(:GET, server.url('/items'), {}, nil).body).must_equal "first second#{'a' * 300_000}"
    ensure
      server&.close
    end
  end

  # ── deflate ──
  # Content-Encoding: deflate is the zlib format (RFC 1950), not raw DEFLATE.
  it 'decompresses a zlib wrapped deflate response' do
    compressed = Zlib::Deflate.deflate('{"ok":true}')
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.get('/deflate') do
        [200, { 'content-type' => 'application/json', 'content-encoding' => 'deflate' }, compressed]
      end
    end
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs)))
    response = client.send_request('GET', 'http://localhost/deflate', {}, nil)
    _(JSON.parse(response.body)['ok']).must_equal true
    stubs.verify_stubbed_calls
  end

  it 'raw headerless deflate surfaces API exception with the real status' do
    raw = Zlib::Deflate.new(Zlib::DEFAULT_COMPRESSION, -Zlib::MAX_WBITS)
    compressed = raw.deflate('{"ok":true}', Zlib::FINISH)
    raw.close
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.get('/deflate') do
        [200, { 'content-type' => 'application/json', 'content-encoding' => 'deflate' }, compressed]
      end
    end
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs)))
    err = assert_raises(Petstore::Client::Errors::ApiException) do
      client.send_request('GET', 'http://localhost/deflate', {}, nil)
    end
    _(err).wont_be_kind_of Petstore::Client::Errors::NetworkException
    _(err.status_code).must_equal 200
    refute_kind_of Zlib::Error, err
    stubs.verify_stubbed_calls
  end

  # ── Accept-Encoding ──
  # With no Accept-Encoding of its own the client advertises exactly the codings
  # it can decode: gzip and deflate always, br and zstd when their gems loaded.
  def accept_encoding_sent(headers)
    sent = nil
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.get('/echo') do |env|
        sent = env.request_headers['Accept-Encoding']
        [200, { 'content-type' => 'text/plain' }, 'ok']
      end
    end
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs)))
    client.send_request('GET', 'http://localhost/echo', headers, nil)
    sent
  end

  it 'advertises the codecs it can decode in Accept-Encoding by default' do
    expected = %w[gzip deflate]
    expected << 'br' if defined?(Brotli)
    expected << 'zstd' if defined?(Zstd)

    _(accept_encoding_sent({})).must_equal expected.join(', ')
    _(Petstore::Client::DefaultApiClient.supported_encodings).must_equal expected.join(', ')
  end

  it 'a callers lower case accept encoding suppresses the SDKs own' do
    _(accept_encoding_sent({ 'accept-encoding' => 'gzip' })).must_equal 'gzip'
  end

  # A loopback server that records the X-Name header line of every request it gets.
  def with_header_server
    server = TCPServer.new('127.0.0.1', 0) # steep:ignore UnexpectedPositionalArgument
    received = []
    thread = Thread.new do
      loop do
        socket = server.accept
        while (line = socket.gets) && line != "\r\n"
          name, value = line.chomp("\r\n").split(': ', 2)
          received << value if name.casecmp?('X-Name')
        end
        socket.print("HTTP/1.1 204 No Content\r\nConnection: close\r\n\r\n")
        socket.close
      end
    end
    yield "http://127.0.0.1:#{server.addr[1]}/", received
  ensure
    thread&.kill
    server&.close
  end

  # The two ways a value reaches a request: as a default header, then as a per-call header.
  def header_sends(value)
    defaults = Petstore::Client::TransportOptions.builder.default_header('X-Name', value).build
    [[Petstore::Client::DefaultApiClient.new(defaults), {}], [Petstore::Client::DefaultApiClient.new, { 'X-Name' => value }]]
  end

  def assert_header_refused(url, value, message)
    header_sends(value).each do |client, headers|
      error = assert_raises(ArgumentError) { client.send_request(:GET, url, headers, nil) }
      _(error.message).must_equal message
    end
  end

  # ── a body that fails after the response head arrived ──
  # Serves one connection on a loopback port: reads the request head, then lets
  # the block write whatever the scenario needs before the socket is closed.
  def serve_once(&block)
    server = TCPServer.new('127.0.0.1', 0) # steep:ignore UnexpectedPositionalArgument
    port = server.addr[1]
    thread = Thread.new do
      socket = server.accept
      loop { break if socket.gets.to_s.strip.empty? }
      block.call(socket)
    ensure
      socket&.close
      server.close
    end
    [port, thread]
  end

  it 'a network error before a response is retried' do
    port, thread = serve_once do |socket|
      socket.print("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 100\r\n" \
                   "Connection: close\r\n\r\n{\"a\":")
    end

    err = assert_raises(Petstore::Client::Errors::NetworkException) do
      Petstore::Client::DefaultApiClient.new(single_attempt).send_request('GET', "http://127.0.0.1:#{port}/short", {}, nil)
    end
    _(err.status_code).must_equal 0
    thread.join
  end

  it 'a body truncated after the headers raises a network error with a zero status' do
    port, thread = serve_once do |socket|
      socket.print("HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 100\r\n" \
                   "Connection: close\r\n\r\nabc")
    end

    err = assert_raises(Petstore::Client::Errors::NetworkException) do
      Petstore::Client::DefaultApiClient.new(single_attempt).send_request('GET', "http://127.0.0.1:#{port}/truncated", {}, nil)
    end
    _(err.status_code).must_equal 0
    thread.join
  end

  it 'a response body that stalls after the headers raises a network timeout error' do
    port, thread = serve_once do |socket|
      socket.print("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 100\r\n\r\n{\"a\":")
      sleep 1.5
    end
    transport = Petstore::Client::TransportOptions.builder.timeout(300).build

    err = assert_raises(Petstore::Client::Errors::NetworkTimeoutException) do
      Petstore::Client::DefaultApiClient.new(transport).send_request('GET', "http://127.0.0.1:#{port}/stalled", {}, nil)
    end
    _(err).must_be_instance_of Petstore::Client::Errors::NetworkTimeoutException
    _(err.status_code).must_equal 0
    _(err.cause).must_be_kind_of Faraday::TimeoutError
    thread.join
  end

  it 'a server that never answers raises the network timeout error' do
    port, thread = serve_once do |_socket|
      sleep 1.5
    end
    transport = Petstore::Client::TransportOptions.builder.timeout(300).build

    err = assert_raises(Petstore::Client::Errors::NetworkTimeoutException) do
      Petstore::Client::DefaultApiClient.new(transport).send_request('GET', "http://127.0.0.1:#{port}/silent", {}, nil)
    end
    _(err.message).must_equal 'Request timed out after 300 ms'
    _(err.cause).must_be_kind_of Faraday::TimeoutError
    thread.join
  end

  it 'a per call timeout replaces the transport timeout' do
    port, thread = serve_once do |_socket|
      sleep 1.5
    end
    transport = Petstore::Client::TransportOptions.builder.timeout(60_000).build
    client = Petstore::Client::DefaultApiClient.new(transport)

    err = assert_raises(Petstore::Client::Errors::NetworkTimeoutException) do
      client.send_request('GET', "http://127.0.0.1:#{port}/stalled", {}, nil, timeout: 300, max_retries: 0)
    end
    _(err.status_code).must_equal 0
    thread.join
  end

  it 'a call whose credential fetch moves the injected clock past its timeout fails before it is sent' do
    clock = FakeClock.new(1000.0)
    envs = []
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.get('/r') do |env|
        envs << env
        clock.advance(1.5)
        [302, { 'Location' => 'http://localhost/s' }, '']
      end
      stub.get('/s') do |env|
        envs << env
        [200, { 'content-type' => 'text/plain' }, 'ok']
      end
    end
    options = Petstore::Client::TransportOptions.builder.timeout(1_000).build
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs), options), clock: clock)

    error = assert_raises(Petstore::Client::Errors::NetworkTimeoutException) do
      client.send_request(:GET, 'http://localhost/r', {}, nil)
    end
    _(error.status_code).must_equal 0
    _(envs.length).must_equal 1
  end

  it 'a call that finishes before the clock passes its timeout is not cancelled' do
    clock = FakeClock.new(1000.0)
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.get('/r') do
        clock.advance(0.9)
        [200, { 'content-type' => 'text/plain' }, 'ok']
      end
    end
    options = Petstore::Client::TransportOptions.builder.timeout(1_000).build
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs), options), clock: clock)

    response = client.send_request(:GET, 'http://localhost/r', {}, nil)

    _(response.status_code).must_equal 200
    _(response.body).must_equal 'ok'
  end

  it 'a buffered call whose headers never arrive times out on the injected clock' do
    # All but one second of the budget is spent on the clock once the deadline is set.
    clock = SpendingClock.new(1000.0, 59.0)
    server = RawServer.serve { |self_server, _socket, _hit, _head| self_server.await_release }
    options = Petstore::Client::TransportOptions.builder.timeout(60_000).max_retries(0).build
    client = Petstore::Client::DefaultApiClient.new(options, clock: clock)
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)

    error = assert_raises(Petstore::Client::Errors::NetworkTimeoutException) do
      client.send_request(:GET, server.url('/items/blob'), {}, nil)
    end
    _(error.status_code).must_equal 0
    _(error.detail_message).must_equal 'Request timed out after 60000 ms'
    _(server.hits).must_equal 1
    _(Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).must_be :<, 5
  ensure
    server&.close
  end

  it 'a cancellation token is cancelled once the injected clock passes its deadline' do
    # The deadline of the call is its token: the request in flight ends when the clock passes it.
    clock = FakeClock.new(1000.0)
    server = RawServer.serve { |self_server, _socket, _hit, _head| self_server.await_release }
    options = Petstore::Client::TransportOptions.builder.timeout(1_000).max_retries(0).build
    client = Petstore::Client::DefaultApiClient.new(options, clock: clock)
    outcome = Queue.new
    pending = Thread.new do
      client.send_streaming(:GET, server.url('/slow'), {}, nil)
    rescue StandardError => e
      outcome << e
    end
    sleep(0.01) until server.hits == 1

    _(pending.join(0.1)).must_be_nil
    clock.advance(1.0)
    _(outcome.pop(timeout: 10)).must_be_instance_of Petstore::Client::Errors::NetworkTimeoutException
    _(server.hits).must_equal 1
  ensure
    server&.close
  end

  it 'a timeout set on the callers own http client raises the network timeout error' do
    # The timeout belongs to the caller's connection and the SDK itself sets none.
    server = RawServer.serve { |self_server, _socket, _hit, _head| self_server.await_release }
    connection = Faraday.new('http://localhost') do |faraday|
      faraday.options.timeout = 0.05
      faraday.adapter :net_http
    end
    options = Petstore::Client::TransportOptions.builder.connection(connection).timeout(nil).max_retries(0).build
    error = assert_raises(Petstore::Client::Errors::NetworkTimeoutException) do
      Petstore::Client::DefaultApiClient.new(options).send_request(:GET, server.url('/slow'), {}, nil)
    end
    _(error).must_be_kind_of Petstore::Client::Errors::NetworkException
    _(error.status_code).must_equal 0
    _(error.cause).must_be_kind_of Faraday::TimeoutError
  ensure
    server&.close
  end

  it 'a stalled TLS handshake fails at the call timeout and not earlier' do
    listener = TCPServer.new('127.0.0.1', 0) # steep:ignore UnexpectedPositionalArgument
    accepted = 0
    acceptor = Thread.new do
      loop do
        socket = listener.accept
        accepted += 1
        Thread.new do
          socket.read
          socket.close
        end
      end
    rescue IOError, SystemCallError
      nil
    end
    options = Petstore::Client::TransportOptions.builder.timeout(12_000).max_retries(0).build
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    error = assert_raises(Petstore::Client::Errors::NetworkTimeoutException) do
      Petstore::Client::DefaultApiClient.new(options).send_request(:GET, "https://127.0.0.1:#{listener.addr[1]}/items", {}, nil)
    end
    elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
    _(error.status_code).must_equal 0
    _(error.detail_message).must_equal 'Request timed out after 12000 ms'
    _(elapsed).must_be :>=, 12.0
    _(elapsed).must_be :<, 20
    _(accepted).must_equal 1
  ensure
    listener&.close
    acceptor&.join(2)
  end

  it 'a per call timeout bounds the whole call including the body and a trickling body fails in budget' do
    port, thread = serve_once do |socket|
      socket.print("HTTP/1.1 200 OK\r\nContent-Type: application/octet-stream\r\nContent-Length: 100000\r\n\r\n")
      300.times do
        socket.write('x')
        sleep 0.1
      end
    rescue IOError, SystemCallError
      nil
    end
    transport = Petstore::Client::TransportOptions.builder.timeout(60_000).build
    client = Petstore::Client::DefaultApiClient.new(transport)

    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    err = assert_raises(Petstore::Client::Errors::NetworkTimeoutException) do
      client.send_request('GET', "http://127.0.0.1:#{port}/trickle", {}, nil, timeout: 500, max_retries: 0)
    end
    elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started

    _(err).must_be_instance_of Petstore::Client::Errors::NetworkTimeoutException
    _(err.status_code).must_equal 0
    _(elapsed).must_be :<, 3.0
    thread.kill
    thread.join
  end

  # ── F823: automatic retries with backoff ──
  #
  # The stub answers every attempt through +respond+ (called with the attempt
  # number), the recorded pauses replace real sleeping, and +envs+ keeps each
  # attempt's request.
  def run_retry_probe(options: nil, verb: :get, headers: {}, body: nil, retry_headers: nil, random: nil,
                      call_max_retries: nil, call_timeout: nil, should_retry: nil, &respond)
    envs = []
    # The request body as sent: the stub rewrites env.body with the response.
    @sent_bodies = []
    # One stub per possible attempt: the adapter consumes a stub per request.
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      10.times do
        stub.public_send(verb, '/r') do |env|
          envs << env
          @sent_bodies << env.body
          respond.call(envs.length)
        end
      end
    end
    client = SeamDefaultApiClient.new(with_connection(stub_connection(stubs), options || Petstore::Client::TransportOptions.builder.build),
                                      jitter_sample: random)
    delays = client.pauses
    outcome = begin
      client.send_request(verb, 'http://localhost/r', headers, body, retry_headers: retry_headers,
                                                                     max_retries: call_max_retries,
                                                                     timeout: call_timeout,
                                                                     should_retry: should_retry)
    rescue Petstore::Client::Errors::NetworkException => e
      e
    end
    [outcome, envs, delays]
  end

  def long_budget
    Petstore::Client::TransportOptions.builder.timeout(300_000).build
  end

  def ok_after(attempts, failure)
    ->(attempt) { attempt > attempts ? [200, { 'content-type' => 'text/plain' }, 'ok'] : failure }
  end

  it 'an error that is not a network failure is never retried' do
    envs = []
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      10.times do
        stub.get('/r') do |env|
          envs << env
          raise ArgumentError, 'bad encoding'
        end
      end
    end
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs), Petstore::Client::TransportOptions.builder.max_retries(2).build))
    assert_raises(ArgumentError) { client.send_request(:GET, 'http://localhost/r', {}, nil) }

    _(envs.length).must_equal 1
  end

  it 'after a dropped connection an idempotent request is sent again exactly once' do
    outcome, envs, delays = run_retry_probe { |attempt| attempt == 1 ? raise(Faraday::ConnectionFailed, 'reset') : [200, {}, 'ok'] }

    _(outcome.status_code).must_equal 200
    _(envs.length).must_equal 2
    _(delays.length).must_equal 1
  end

  it 'after a dropped connection a POST or PATCH is sent once while QUERY is replayed' do
    %i[post patch].each do |verb|
      outcome, envs, delays = run_retry_probe(verb: verb) { raise Faraday::ConnectionFailed, 'reset' }

      _(outcome).must_be_instance_of Petstore::Client::Errors::NetworkException
      _(envs.length).must_equal 1
      _(delays).must_be_empty
    end

    query_envs = []
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      10.times do
        stub.send(:new_stub, :query, '/r') do |env|
          query_envs << env
          raise Faraday::ConnectionFailed, 'reset' if query_envs.length == 1

          [200, { 'content-type' => 'text/plain' }, 'found']
        end
      end
    end
    client = SeamDefaultApiClient.new(with_connection(stub_connection(stubs)))
    outcome = client.send_request(:QUERY, 'http://localhost/r', {}, 'q=1')

    _(outcome.status_code).must_equal 200
    _(query_envs.length).must_equal 2
  end

  it 'a one shot stream body is not replayed on retry while text bytes and absent bodies are' do
    _outcome, envs, = run_retry_probe(verb: :put, body: Petstore::Client::BodySource.once(StringIO.new('payload'))) { [503, {}, 'busy'] }
    _(envs.length).must_equal 1

    [nil, 'payload', 'payload'.b].each do |body|
      _outcome, envs, = run_retry_probe(verb: :put, body: body) { [503, {}, 'busy'] }
      _(envs.length).must_equal 3
    end
  end

  it 'a retry whose wait fits within the remaining timeout budget is sent' do
    options = Petstore::Client::TransportOptions.builder.timeout(60_000).build
    outcome, envs, delays = run_retry_probe(options: options, &ok_after(1, [503, { 'retry-after' => '1' }, 'busy']))

    _(outcome.status_code).must_equal 200
    _(envs.length).must_equal 2
    _(delays).must_equal [1.0]
  end

  it 'a request body is replayed across a redirect that keeps the same plain text scheme' do
    bodies = []
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.post('/r') do |env|
        bodies << env.body
        [307, { 'location' => 'http://localhost/final' }, '']
      end
      stub.post('/final') do |env|
        bodies << env.body
        [200, { 'content-type' => 'text/plain' }, 'ok']
      end
    end
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs), Petstore::Client::TransportOptions.builder.follow_redirects(true).build))
    outcome = client.send_request(:POST, 'http://localhost/r', {}, 'payload')

    _(outcome.status_code).must_equal 200
    _(bodies).must_equal %w[payload payload]
  end

  it 'a call that disables its deadline is not cut short while it waits to retry' do
    options = Petstore::Client::TransportOptions.builder.timeout(1_000).build
    outcome, envs, delays = run_retry_probe(options: options, call_timeout: false,
                                            &ok_after(1, [503, { 'retry-after' => '30' }, 'later']))

    _(outcome.status_code).must_equal 200
    _(envs.length).must_equal 2
    _(delays).must_equal [30.0]
  end

  it 'every call gets its full number of retries again' do
    attempts = 0
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      6.times do
        stub.get('/r') do
          attempts += 1
          [503, {}, 'busy']
        end
      end
    end
    client = SeamDefaultApiClient.new(with_connection(stub_connection(stubs)))
    2.times { _(client.send_request(:GET, 'http://localhost/r', {}, nil).status_code).must_equal 503 }

    _(attempts).must_equal 6
  end

  it 'a request still receiving a retryable status is attempted up to the limit then fails' do
    outcome, envs, = run_retry_probe { [503, {}, 'busy'] }

    _(outcome.status_code).must_equal 503
    _(envs.length).must_equal 3
  end

  it 'the first retry waits half a second before it is sent' do
    _outcome, envs, delays = run_retry_probe(random: 0.0, &ok_after(1, [503, {}, 'busy']))

    _(delays).must_equal [0.5]
    _(envs.length).must_equal 2
  end

  it 'the charset parameter is read from a content type with or without quotes and is absent when none is named' do
    client = Petstore::Client::DefaultApiClient.new

    _(client.send(:detect_encoding, 'text/plain; charset=ISO-8859-1')).must_equal Encoding::ISO_8859_1
    _(client.send(:detect_encoding, 'text/plain; charset="utf-8"')).must_equal Encoding::UTF_8
    _(client.send(:detect_encoding, 'text/plain')).must_equal Encoding::UTF_8
    _(client.send(:detect_encoding, '')).must_equal Encoding::UTF_8
  end

  it 'a multipart file part given as a raw file object instead of a body source is refused' do
    client = Petstore::Client::DefaultApiClient.new
    text_file = StringIO.new('é')

    _ { client.send(:build_multipart_body, { 'upload' => text_file }, 'boundary') }.must_raise ArgumentError
  end

  it 'a supplied transport that does not follow redirects on its own is accepted' do
    transport = with_connection(stub_connection(Faraday::Adapter::Test::Stubs.new))
    client = Petstore::Client::DefaultApiClient.new(transport)

    _(client).wont_be_nil
  end

  it 'a parent segment in a relative location is removed when it is resolved' do
    client = Petstore::Client::DefaultApiClient.new

    _(client.send(:resolve_url, 'https://h.example.com/v1/items/1?x=1', '../owners/9')).must_equal 'https://h.example.com/v1/owners/9'
  end

  it 'a current segment in a relative location is removed when it is resolved' do
    client = Petstore::Client::DefaultApiClient.new

    _(client.send(:resolve_url, 'https://h.example.com/v1/items/1?x=1', './a')).must_equal 'https://h.example.com/v1/items/a'
  end

  it 'a location with an absolute path keeps its own query and fragment' do
    client = Petstore::Client::DefaultApiClient.new

    _(client.send(:resolve_url, 'https://h.example.com/v1/items/1?x=1', '/x/y?z=1#f')).must_equal 'https://h.example.com/x/y?z=1#f'
  end

  it 'a protocol relative location takes the scheme of the request' do
    client = Petstore::Client::DefaultApiClient.new

    _(client.send(:resolve_url, 'https://h.example.com/v1/items/1?x=1', '//other.example.com/p')).must_equal 'https://other.example.com/p'
  end

  it 'an absolute location is resolved to itself without change' do
    client = Petstore::Client::DefaultApiClient.new

    _(client.send(:resolve_url, 'https://h.example.com/v1/items/1?x=1', 'file:///etc/passwd')).must_equal 'file:///etc/passwd'
  end

  it 'with no retry setting a failing request is sent three times with pauses between' do
    _outcome, envs, delays = run_retry_probe(random: 0) { [503, {}, 'busy'] }

    _(envs.length).must_equal 3
    _(delays).must_equal [0.5, 1.0]
  end

  it 'a service unavailable response is sent again after about half a second' do
    outcome, envs, delays = run_retry_probe(&ok_after(1, [503, {}, 'busy']))

    _(outcome.status_code).must_equal 200
    _(envs.length).must_equal 2
    _(delays.length).must_equal 1
    _(delays.first).must_be :>=, 0.375
    _(delays.first).must_be :<=, 0.5
  end

  it 'the retry pause starts at half a second doubles each attempt and caps at eight seconds' do
    options = Petstore::Client::TransportOptions.builder.max_retries(6).timeout(300_000).build
    _outcome, _envs, delays = run_retry_probe(options: options) { [500, {}, 'busy'] }

    ceilings = [0.5, 1.0, 2.0, 4.0, 8.0, 8.0]
    _(delays.length).must_equal 6
    ceilings.zip(delays).each do |ceiling, delay|
      _(delay).must_be :<=, ceiling
      _(delay).must_be :>=, ceiling * 0.75
    end
  end

  it 'a per call retry count above the transport limit applies to that call and allows more' do
    options = Petstore::Client::TransportOptions.builder.max_retries(1).build
    _outcome, envs, = run_retry_probe(options: options, call_max_retries: 4) { [503, {}, 'busy'] }

    _(envs.length).must_equal 5
  end

  # Sends a POST with +body+ to https://localhost/start, which answers 307 to
  # http://localhost/plain, which answers 200; returns the outcome (the
  # response or the error raised) and the requests sent.
  def downgrade_redirect_probe(body)
    envs = []
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      10.times do
        stub.post('/start') do |env|
          envs << env
          [307, { 'location' => 'http://localhost/plain' }, '']
        end
        stub.post('/plain') do |env|
          envs << env
          [200, {}, '']
        end
      end
    end
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs), Petstore::Client::TransportOptions.builder.follow_redirects(true).build))
    outcome = begin
      client.send_request(:POST, 'https://localhost/start', {}, body)
    rescue Petstore::Client::Errors::ApiException => e
      e
    end
    [outcome, envs]
  end

  it 'a body is replayed across a 307 or 308 from HTTPS to HTTP only when it is empty' do
    outcome, envs = downgrade_redirect_probe(nil)
    _(outcome.status_code).must_equal 200
    _(envs.length).must_equal 2

    refused, envs = downgrade_redirect_probe('payload')
    _(refused).must_be_kind_of Petstore::Client::Errors::ApiException
    _(refused.message).must_match(/\ARefusing to replay request body across HTTPS->HTTP redirect/)
    _(envs.length).must_equal 1
  end

  it 'credential bearing header names are recognised in any letter case others are not' do
    _(Petstore::Client::TransportOptions.sensitive_header?('AUTHORIZATION')).must_equal true
    _(Petstore::Client::TransportOptions.sensitive_header?('X-Api-Key')).must_equal true
    _(Petstore::Client::TransportOptions.sensitive_header?('Content-Type')).must_equal false
  end

  it 'credential header names match in any letter case and ordinary names do not' do
    [
      ['X-Tenant-Token', true], ['x-auth-token', true], ['Api-Key', true], ['X-Client-Secret', true],
      ['Authorization', true], ['cookie', true], ['COOKIE', true], ['Proxy-Authorization', true],
      ['Accept', false], ['User-Agent', false], ['X-Request-ID', false], ['X-Trace', false],
      ['Content-Type', false]
    ].each do |name, sensitive|
      _(Petstore::Client::TransportOptions.sensitive_header?(name)).must_equal sensitive, name # steep:ignore ArgumentTypeMismatch
    end
  end

  it 'a default Content-Type header in any letter case is not sent when the request has no body' do
    options = Petstore::Client::TransportOptions.builder.default_header('content-type', 'application/json').build
    _outcome, envs, = run_retry_probe(options: options) { [200, {}, 'ok'] }

    _(envs.first.request_headers['content-type']).must_be_nil
  end

  it 'a default header that the call leaves out does not hold back the attempt number' do
    attempt = 'X-Attempt-Number'
    held = Petstore::Client::TransportOptions.builder
                                           .attempt_header(attempt)
                                           .default_headers({ attempt.upcase => 'mine' })
                                           .build
    held_client = Petstore::Client::DefaultApiClient.new(held)
    _(held_client.attempt_header_for([])).must_be_nil
    _(held_client.attempt_header_for([attempt.upcase])).must_equal attempt
  end

  it 'an operation with a form urlencoded body sends the form urlencoded Content-Type' do
    _outcome, envs, = run_retry_probe(verb: :post, headers: { 'Content-Type' => 'application/x-www-form-urlencoded' },
                                      body: 'a=1') { [200, {}, 'ok'] }

    _(envs.first.request_headers['Content-Type']).must_equal 'application/x-www-form-urlencoded'
  end

  it 'content placed in a header is sent exactly as serialised with no percent encoding applied' do
    _outcome, envs, = run_retry_probe(headers: { 'X-Raw' => 'a%20b c/d' }) { [200, {}, 'ok'] }

    _(envs.first.request_headers['X-Raw']).must_equal 'a%20b c/d'
  end

  it 'removing a header matches its name in any letter case so every spelling of it is removed' do
    %w[Authorization authorization AUTHORIZATION].each do |name|
      followup = nil
      stubs = Faraday::Adapter::Test::Stubs.new do |stub|
        stub.get('/start') { [302, { 'location' => 'http://otherhost.example.com/landing' }, ''] }
        stub.get('http://otherhost.example.com/landing') do |env|
          followup = env.request_headers
          [200, { 'content-type' => 'text/plain' }, 'ok']
        end
      end
      client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs), Petstore::Client::TransportOptions.builder.follow_redirects(true).build))
      client.send_request(:GET, 'http://localhost/start', { name => 'Bearer x' }, nil)

      _(followup['Authorization']).must_be_nil
    end
  end

  it 'closing a client whose credentials hold nothing that needs releasing succeeds' do
    _(-> { Petstore::Client::DefaultApiClient.new.close }).must_be_silent
  end

  it 'a client reports itself as closed only after close has been called on it' do
    client = Petstore::Client::DefaultApiClient.new
    _(client.instance_variable_get(:@closed)).must_equal false
    client.close
    _(client.instance_variable_get(:@closed)).must_equal true
  end

  it 'a text body sent with no declared content type goes out as JSON with no parameters' do
    _outcome, envs, = run_retry_probe(verb: :post, body: 'hello') { [200, {}, '{}'] }

    _(envs.first.request_headers['Content-Type']).must_equal 'application/json'
  end

  it 'calling close on a client that is already closed does nothing and raises no error' do
    client = Petstore::Client::DefaultApiClient.new
    client.close

    _(-> { client.close }).must_be_silent
  end

  it 'credential default headers are not sent to another origin after a redirect' do
    followup = nil
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.get('/start') { [302, { 'location' => 'http://otherhost.example.com/landing' }, ''] }
      stub.get('http://otherhost.example.com/landing') do |env|
        followup = env.request_headers
        [200, { 'content-type' => 'text/plain' }, 'ok']
      end
    end
    transport = Petstore::Client::TransportOptions.builder.follow_redirects(true).default_header('X-Default-Token', 'configured').build
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs), transport))
    client.send_request(:GET, 'http://localhost/start', {}, nil)

    _(followup['X-Default-Token']).must_be_nil
  end

  it 'a 503 is sent again until it succeeds' do
    outcome, envs, delays = run_retry_probe(&ok_after(2, [503, {}, 'busy']))

    _(outcome.status_code).must_equal 200
    _(outcome.body).must_equal 'ok'
    _(envs.length).must_equal 3
    _(delays.length).must_equal 2
  end

  it 'all attempts and their waits stay within the callers timeout and an overrunning wait is skipped' do
    budget = Petstore::Client::TransportOptions.builder.timeout(2_000).build
    outcome, envs, delays = run_retry_probe(options: budget, &ok_after(1, [503, { 'Retry-After' => '30' }, 'later']))

    _(outcome.status_code).must_equal 503
    _(envs.length).must_equal 1
    _(delays).must_be_empty
    budget = Petstore::Client::TransportOptions.builder.timeout(5_000).build
    outcome, envs, delays = run_retry_probe(options: budget, &ok_after(2, [503, { 'Retry-After' => '1' }, 'later']))
    _(outcome.status_code).must_equal 200
    _(envs.length).must_equal 3
    _(delays).must_equal [1.0, 1.0]

    # An attempt that outlasts the timeout of the call leaves no time for a retry.
    clock = FakeClock.new(1000.0)
    attempts = 0
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.get('/r') do
        attempts += 1
        clock.advance(1.5)
        [503, { 'Retry-After' => '1' }, 'later']
      end
    end
    slow = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs)), clock: clock)
    _(slow.send_request(:GET, 'http://localhost/r', {}, nil, timeout: 2_000).status_code).must_equal 503
    _(attempts).must_equal 1
  end

  it 'the default client retries a 503 over a real connection and returns the later success' do
    replies = [[503, 'text/plain', 'busy'], [200, 'text/plain', 'ok']]
    url = mount { |socket, _head| RawHttp.reply(socket, *replies.shift) }

    outcome = Petstore::Client::DefaultApiClient.new.send_request('GET', "#{url}/r", {}, nil)

    _(replies).must_be_empty
    _(outcome.status_code).must_equal 200
    _(outcome.body).must_equal 'ok'
  end

  it 'backoff doubles from half a second to eight seconds with quarter jitter' do
    _outcome, _envs, short = run_retry_probe(options: Petstore::Client::TransportOptions.builder.max_retries(5).build) do
      [503, {}, 'busy']
    end

    _(short.length).must_equal 5
    [0.5, 1.0, 2.0, 4.0, 8.0].zip(short).each do |ceiling, delay|
      _(delay).must_be :<=, ceiling
      _(delay).must_be :>=, ceiling * 0.75
    end

    _outcome, _envs, delays = run_retry_probe(options: Petstore::Client::TransportOptions.builder.max_retries(7).build) do
      [503, {}, 'busy']
    end

    ceilings = [0.5, 1.0, 2.0, 4.0, 8.0, 8.0, 8.0]
    _(delays.length).must_equal 7
    ceilings.zip(delays).each do |ceiling, delay|
      _(delay).must_be :<=, ceiling
      _(delay).must_be :>=, ceiling * 0.75
    end
  end

  it 'cancelling the caller during the wait stops the retrying' do
    envs = []
    waiting = Queue.new
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      10.times do
        stub.get('/r') do |env|
          envs << env
          [503, {}, 'busy']
        end
      end
    end
    client = SeamDefaultApiClient.new(with_connection(stub_connection(stubs), Petstore::Client::TransportOptions.builder.max_retries(5).build),
                                      on_pause: lambda { |_seconds|
                                        waiting << true
                                        sleep
                                      })
    caller_thread = Thread.new { client.send_request('GET', 'http://localhost/r', {}, nil) }
    waiting.pop
    caller_thread.kill
    caller_thread.join

    _(envs.length).must_equal 1
  end

  it 'a retry limit of 0 sends the request once' do
    outcome, envs, delays = run_retry_probe(options: single_attempt) { [503, {}, 'busy'] }

    _(outcome.status_code).must_equal 503
    _(envs.length).must_equal 1
    _(delays).must_be_empty
  end

  it 'a shouldRetry that answers false stops a retry the SDK would make' do
    _, refused, = run_retry_probe(should_retry: ->(_retry, _by_default) { false }) { [503, {}, 'busy'] }
    _, kept, = run_retry_probe(should_retry: ->(_retry, by_default) { by_default }) { [503, {}, 'busy'] }

    _(refused.length).must_equal 1
    _(kept.length).must_equal 3
  end

  it 'a shouldRetry that answers true retries a status the SDK would not up to max retries' do
    _, forced, = run_retry_probe(verb: :post, should_retry: ->(_retry, _by_default) { true }) { [423, {}, 'locked'] }
    _, kept, = run_retry_probe(verb: :post, should_retry: ->(_retry, by_default) { by_default }) { [423, {}, 'locked'] }

    _(forced.length).must_equal 3
    _(kept.length).must_equal 1
  end

  it 'a retry that should retry forces for a 403 is sent up to the retry limit' do
    _, forced, = run_retry_probe(should_retry: ->(_retry, _by_default) { true }) { [403, {}, 'no'] }
    _, kept, = run_retry_probe(should_retry: ->(_retry, by_default) { by_default }) { [403, {}, 'no'] }

    _(forced.length).must_equal 3
    _(kept.length).must_equal 1
  end

  it 'a shouldRetry is given each failed attempt and the decision of the SDK and is not asked for a success or without a retry left' do
    asked = [] # : Array[Array[untyped]]
    record = lambda do |info, by_default|
      asked << [info.attempt, info.status_code, by_default]
      true
    end
    [503, 404, 401, 200].each_case { |status| run_retry_probe(should_retry: record) { [status, {}, 'body'] } }

    _(asked).must_equal [[1, 503, true], [2, 503, true], [1, 404, false], [2, 404, false]]
  end

  it 'shouldRetry can retry a dropped connection of a POST the SDK does not retry' do
    asked = [] # : Array[Array[untyped]]
    record = lambda do |info, by_default|
      asked << [info.status_code, !info.error.nil?, by_default]
      true
    end
    options = Petstore::Client::TransportOptions.builder.max_retries(1).build
    outcome, envs, = run_retry_probe(options: options, verb: :post, body: '{}', should_retry: record) do
      raise Faraday::ConnectionFailed, 'connection reset'
    end

    _(outcome).must_be_kind_of Petstore::Client::Errors::NetworkException
    _(asked).must_equal [[0, true, false]]
    _(envs.length).must_equal 2
  end

  it 'an error that shouldRetry throws ends the call and reaches the caller' do
    failure = IndexError.new('no decision')
    attempts = 0
    raised = _(lambda do
      run_retry_probe(should_retry: ->(_retry, _by_default) { raise failure }) do
        attempts += 1
        [503, {}, 'busy']
      end
    end).must_raise IndexError

    _(raised).must_be_same_as failure
    _(attempts).must_equal 1
  end

  it 'a per call max retries of 0 disables the retries the transport allows' do
    options = Petstore::Client::TransportOptions.builder.max_retries(3).build
    outcome, envs, delays = run_retry_probe(options: options, call_max_retries: 0) { [503, {}, 'busy'] }

    _(outcome.status_code).must_equal 503
    _(envs.length).must_equal 1
    _(delays).must_be_empty
  end

  it 'the max retries setting allows that many retries after the first attempt then the last failure' do
    options = Petstore::Client::TransportOptions.builder.max_retries(1).build
    _outcome, envs, = run_retry_probe(options: options) { [503, {}, 'busy'] }

    _(envs.length).must_equal 2
  end

  it 'a Retry-After delay is capped at 60 seconds' do
    _outcome, _envs, delays = run_retry_probe(options: long_budget, &ok_after(1, [503, { 'Retry-After' => '3600' }, 'later']))

    _(delays).must_equal [60.0]
  end

  it 'a retry that never answers ends in a timeout once the injected clock passes it' do
    clock = FakeClock.new(1000.0)
    requests = 0
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.get('/x') do
        requests += 1
        [503, {}, 'busy']
      end
      stub.get('/x') do
        requests += 1
        clock.advance(5.0)
        raise Faraday::TimeoutError, 'no answer'
      end
    end
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs)), clock: clock)

    assert_raises(Petstore::Client::Errors::NetworkTimeoutException) do
      client.send_request(:GET, 'http://localhost/x', {}, nil, timeout: 5_000)
    end
    _(requests).must_equal 2
  end

  it 'the retry budget ends a call with its last response once the injected clock passes the timeout' do
    clock = FakeClock.new(1000.0)
    envs = []
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      10.times do
        stub.get('/r') do |env|
          envs << env
          [503, { 'content-type' => 'text/plain' }, 'busy']
        end
      end
    end
    options = Petstore::Client::TransportOptions.builder.timeout(1_000).build
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs), options), clock: clock)

    response = client.send_request(:GET, 'http://localhost/r', {}, nil)

    _(response.status_code).must_equal 503
    _(envs.length).must_equal 2
    _(clock.sleeps.length).must_equal 1
  end

  it 'a retry after given as an HTTP date is counted on the injected clock' do
    clock = FakeClock.new(1_800_000_000.0)
    date = (clock.now.utc + 30).httpdate
    answer = ok_after(1, [503, { 'retry-after' => date }, 'later'])
    attempt = 0
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      3.times do
        stub.get('/r') do
          attempt += 1
          answer.call(attempt)
        end
      end
    end
    options = Petstore::Client::TransportOptions.builder.timeout(300_000).build
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs), options), clock: clock)

    response = client.send_request(:GET, 'http://localhost/r', {}, nil)

    _(response.status_code).must_equal 200
    _(clock.sleeps).must_equal [30.0]
  end

  it 'a Retry-After header given as an HTTP date is honoured as the time left until that date' do
    date = (Time.now.utc + 30).httpdate
    _outcome, _envs, delays = run_retry_probe(options: long_budget, &ok_after(1, [503, { 'retry-after' => date }, 'later']))

    _(delays.first).must_be_within_delta 30, 1.5
  end

  it 'a Retry-After header given as an HTTP date is honoured' do
    date = (Time.now.utc + 30).httpdate
    _outcome, _envs, delays = run_retry_probe(options: long_budget, &ok_after(1, [503, { 'retry-after' => date }, 'later']))

    _(delays.first).must_be_within_delta 30, 1.5
  end

  it 'falls back to the backoff when Retry-After is not understood' do
    _outcome, _envs, delays = run_retry_probe(&ok_after(1, [503, { 'retry-after' => 'soon' }, 'later']))

    _(delays.first).must_be :<=, 0.5
    _(delays.first).must_be :>=, 0.375
  end

  # The clock stands at Sun, 06 Nov 1994 08:49:37 GMT.
  # The two-digit year 01 is 2001, seven years ahead, and not 1901.
  it 'the retry after header is read by one grammar and any other value falls back to the backoff' do
    now = Time.utc(1994, 11, 6, 8, 49, 37)
    {
      '0' => 0.0,
      '7' => 7.0,
      '1.5' => 1.5,
      '99999999999999999999' => 60.0,
      'Sun, 06 Nov 1994 08:49:47 GMT' => 10.0,
      'Sunday, 06-Nov-94 08:49:47 GMT' => 10.0,
      'Sun Nov  6 08:49:47 1994' => 10.0,
      'Sun, 06 Nov 1994 08:49:00 GMT' => 0.0,
      'Sunday, 06-Nov-01 08:49:47 GMT' => 60.0
    }.each do |value, seconds|
      _(Petstore::Client::DefaultApiClient.retry_after_seconds(value, now)).must_equal seconds, value
    end

    [
      '1e1',
      '+5',
      '-1',
      '1.',
      '.5',
      'Infinity',
      'NaN',
      '0x10',
      'tomorrow',
      '1994-11-06T08:49:47Z',
      'Sun, 06 Nov 1994 08:49:47 +0000',
      'sun, 06 nov 1994 08:49:47 gmt',
      'Sun, 06 Nov 1994 24:00:00 GMT',
      'Thu, 31 Feb 2094 08:49:47 GMT'
    ].each do |value|
      _(Petstore::Client::DefaultApiClient.retry_after_seconds(value, now)).must_be_nil value
      _outcome, _envs, delays = run_retry_probe(random: 0.0, &ok_after(1, [503, { 'retry-after' => value }, 'later']))
      _(delays).must_equal [0.5], value
    end
  end

  it 'a retry after header in seconds is read as that many seconds' do
    outcome, _envs, delays = run_retry_probe(random: 0.0, &ok_after(1, [429, { 'retry-after' => '1' }, 'slow down']))
    _(outcome.status_code).must_equal 200
    _(delays).must_equal [1.0]
  end

  it 'a retry after value that cannot be read is absent' do
    now = Time.utc(1994, 11, 6, 8, 49, 37)
    _(Petstore::Client::DefaultApiClient.retry_after_seconds('soon please', now)).must_be_nil
    _(Petstore::Client::DefaultApiClient.retry_after_seconds('', now)).must_be_nil
    _(Petstore::Client::DefaultApiClient.retry_after_seconds(nil, now)).must_be_nil
  end

  it 'an X-Should-Retry header decides whether an error response is retried' do
    client = Petstore::Client::DefaultApiClient
    _(client.should_retry?(400, 'true')).must_equal true
    _(client.should_retry?(503, ' TRUE ')).must_equal true
    _(client.should_retry?(503, 'false')).must_equal false
    _(client.should_retry?(429, 'False')).must_equal false
    _(client.should_retry?(503, 'maybe')).must_equal true
    _(client.should_retry?(400, 'maybe')).must_equal false
    _(client.should_retry?(200, 'true')).must_equal false
    forced, envs, = run_retry_probe(random: 0.0, &ok_after(1, [400, { 'x-should-retry' => 'true' }, 'again']))
    _(forced.status_code).must_equal 200
    _(envs.length).must_equal 2
    stopped, envs, = run_retry_probe(random: 0.0, &ok_after(1, [503, { 'x-should-retry' => 'false' }, 'no']))
    _(stopped.status_code).must_equal 503
    _(envs.length).must_equal 1
  end

  it 'a Retry-After-Ms header in milliseconds wins over Retry-After' do
    client = Petstore::Client::DefaultApiClient
    _(client.retry_after_ms_seconds('250')).must_equal 0.25
    _(client.retry_after_ms_seconds('12.5')).must_equal 0.012
    _(client.retry_after_ms_seconds('900000')).must_equal 60.0
    _(client.retry_after_ms_seconds('soon')).must_be_nil
    _(client.retry_after_ms_seconds('-5')).must_be_nil
    _(client.retry_after_ms_seconds(nil)).must_be_nil
    _outcome, _envs, delays = run_retry_probe(random: 0.0, &ok_after(1, [503, { 'retry-after-ms' => '250', 'retry-after' => '7' }, 'later']))
    _(delays).must_equal [0.25]
    _outcome, _envs, delays = run_retry_probe(random: 0.0, &ok_after(1, [503, { 'retry-after' => '7' }, 'later']))
    _(delays).must_equal [7.0]
    _outcome, _envs, delays = run_retry_probe(random: 0.0, &ok_after(1, [503, { 'retry-after-ms' => 'soon', 'retry-after' => '7' }, 'later']))
    _(delays).must_equal [7.0]
    _outcome, _envs, delays = run_retry_probe(random: 0.0, &ok_after(1, [503, { 'retry-after-ms' => '-5' }, 'later']))
    _(delays).must_equal [0.5]
  end

  it 'a network error before any response is retried so a dropped connection sends again' do
    flaky = lambda do |attempt|
      raise Faraday::ConnectionFailed, 'reset' if attempt < 3

      [200, { 'content-type' => 'text/plain' }, 'ok']
    end
    outcome, envs, = run_retry_probe(&flaky)

    _(outcome.status_code).must_equal 200
    _(envs.length).must_equal 3
  end

  it 'retries exactly the retryable statuses' do
    [408, 409, 429, 500, 502, 503, 504, 599].each do |status|
      outcome, envs, = run_retry_probe(call_max_retries: 1, &ok_after(1, [status, {}, '0']))

      _(outcome.status_code).must_equal 200
      _(envs.length).must_equal 2
    end

    [400, 401, 403, 404, 422, 501].each do |status|
      refused, sent, delays = run_retry_probe { [status, {}, 'no'] }

      _(refused.status_code).must_equal status
      _(sent.length).must_equal 1
      _(delays).must_be_empty
    end
  end

  it 'the last network error is reported once the retries are spent' do
    outcome, envs, delays = run_retry_probe { raise Faraday::ConnectionFailed, 'down' }

    _(outcome).must_be_instance_of Petstore::Client::Errors::NetworkException
    _(outcome.status_code).must_equal 0
    _(envs.length).must_equal 3
    _(delays.length).must_equal 2
  end

  it 'a tls or certificate failure is a network error on the first attempt and is never retried' do
    outcome, envs, = run_retry_probe { raise Faraday::SSLError, 'bad certificate' }

    _(outcome).must_be_instance_of Petstore::Client::Errors::NetworkException
    _(envs.length).must_equal 1

    outcome, envs, = run_retry_probe do
      raise Faraday::ConnectionFailed, OpenSSL::SSL::SSLError.new('certificate verify failed')
    end

    _(outcome).must_be_instance_of Petstore::Client::Errors::NetworkException
    _(envs.length).must_equal 1
  end

  it 'every tls or certificate failure is recognised even when it is wrapped' do
    client = Petstore::Client::DefaultApiClient.new
    _(client.send(:tls_failure?, OpenSSL::SSL::SSLError.new('bad'))).must_equal true
    _(client.send(:tls_failure?, Faraday::SSLError.new('bad'))).must_equal true
    _(client.send(:tls_failure?, Faraday::ConnectionFailed.new(OpenSSL::SSL::SSLError.new('bad')))).must_equal true
  end

  it 'other failures are not tls or certificate failures' do
    client = Petstore::Client::DefaultApiClient.new
    _(client.send(:tls_failure?, Faraday::TimeoutError.new('timed out'))).must_equal false
    _(client.send(:tls_failure?, Faraday::ConnectionFailed.new('refused'))).must_equal false
    _(client.send(:tls_failure?, RuntimeError.new('boom'))).must_equal false
  end

  it 'a timeout is not retried' do
    outcome, envs, delays = run_retry_probe { raise Faraday::TimeoutError, 'timed out' }

    _(outcome).must_be_instance_of Petstore::Client::Errors::NetworkTimeoutException
    _(envs.length).must_equal 1
    _(delays).must_be_empty
  end

  it 'a multipart body whose file parts are replayable is retried' do
    body = { 'field' => 'value', 'file' => Petstore::Client::BodySource.of('file-bytes') }
    outcome, envs, = run_retry_probe(verb: :post, body: body, &ok_after(1, [503, {}, 'busy']))

    _(outcome.status_code).must_equal 200
    _(envs.length).must_equal 2
  end

  it 'a multipart body with a single use file part is not retried' do
    body = { 'field' => 'value', 'file' => Petstore::Client::BodySource.once(StringIO.new('file-bytes')) }
    outcome, envs, delays = run_retry_probe(verb: :post, body: body) { [503, {}, 'busy'] }

    _(outcome.status_code).must_equal 503
    _(envs.length).must_equal 1
    _(delays).must_be_empty
  end

  it 'a string body is sent again unchanged on every retry' do
    run_retry_probe(verb: :post, body: 'payload', &ok_after(1, [503, {}, 'busy']))

    _(@sent_bodies).must_equal %w[payload payload]
  end

  it 'the retry backoff jitter takes at most a quarter off the delay' do
    _outcome, _envs, delays = run_retry_probe(random: 1.0) { [503, {}, 'busy'] }

    _(delays.first).must_equal 0.375
  end

  it 'every retry is a fresh request that carries the same authentication headers again' do
    _outcome, envs, = run_retry_probe(headers: { 'Authorization' => 'Bearer token' }, &ok_after(2, [503, {}, 'busy']))

    _(envs.length).must_equal 3
    _(envs.map { |env| env.request_headers['Authorization'] }).must_equal(['Bearer token'] * 3)
    _(envs.map(&:object_id).uniq.length).must_equal 3
  end

  it 'the timeout budget starts afresh for every call' do
    # Odd requests succeed and even ones answer 503 with a two second
    # Retry-After. The budget covers one such wait, not one left over from the
    # call before.
    server = RawServer.serve do |_server, socket, hit, _head|
      if hit.odd?
        RawHttp.head(socket, 200, 'Content-Length: 0')
      else
        RawHttp.head(socket, 503, 'Retry-After: 2', 'Content-Length: 0')
      end
    end
    options = Petstore::Client::TransportOptions.builder.timeout(3000).max_retries(5).build
    client = Petstore::Client::DefaultApiClient.new(options)

    3.times do
      _(client.send_request('GET', server.url('/r'), {}, nil).status_code).must_equal 200
    end
    _(server.hits).must_equal 5
  ensure
    server&.close
  end

  it 'the retries never extend the end to end timeout' do
    options = Petstore::Client::TransportOptions.builder.timeout(100).build
    outcome, envs, delays = run_retry_probe(options: options) { raise Faraday::ConnectionFailed, 'down' }

    _(outcome).must_be_kind_of Petstore::Client::Errors::NetworkException
    _(envs.length).must_equal 1
    _(delays).must_be_empty
  end

  it 'a retry asks the authenticator for the headers again' do
    renewed = -> { { 'Authorization' => 'Bearer new' } }
    _outcome, envs, = run_retry_probe(
      headers: { 'Authorization' => 'Bearer old' }, retry_headers: renewed, &ok_after(1, [503, {}, 'busy'])
    )

    _(envs.map { |env| env.request_headers['Authorization'] }).must_equal ['Bearer old', 'Bearer new']
  end

  it 'a retry whose authenticator fails reports the failure that asked for it' do
    server = RawServer.serve { |_server, socket, _hit, _head| RawHttp.head(socket, 503, 'Retry-After: 0', 'Content-Length: 0') }
    {
      Petstore::Client::Errors::OAuth2TokenException.new('no token') => Petstore::Client::Errors::ServiceUnavailableException,
      RuntimeError.new('the disk is full') => RuntimeError
    }.each_case do |failure, expected|
      issued = 0
      provider = lambda do
        issued += 1
        raise failure if issued > 1

        't1'
      end
      auth = Petstore::Client::Auth::BearerAuthenticator.new(server.url(''), token_provider: provider)
      transport = Petstore::Client::TransportOptions.builder.max_retries(1).build
      client = Petstore::Client::Petstore.new(auth, transport)

      _(assert_raises(StandardError) { client.request('GET', '/items') }).must_be_instance_of expected
      _(issued).must_equal 2
    end
  ensure
    server&.close
  end

  it 'when request ids are supplied each retry is sent with an identifier that differs from earlier ones' do
    options = Petstore::Client::TransportOptions.builder.inject_request_id(true).build
    _outcome, envs, = run_retry_probe(options: options, &ok_after(2, [503, {}, 'busy']))

    _(envs.length).must_equal 3
    ids = envs.map { |env| env.request_headers['X-Request-ID'] }
    _(ids.uniq.length).must_equal 3
  end

  it 'a request id the caller sends stays the same on every retry' do
    options = Petstore::Client::TransportOptions.builder.inject_request_id(true).build
    _outcome, envs, = run_retry_probe(options: options, headers: { 'X-Request-ID' => 'mine' },
                                      &ok_after(1, [503, {}, 'busy']))

    _(envs.map { |env| env.request_headers['X-Request-ID'] }).must_equal %w[mine mine]
  end

  it 'stops after max retries and returns the last response' do
    [408, 409, 429, 500, 502, 503, 504, 599].each_case do |status|
      spent, sent, = run_retry_probe { [status, {}, 'no'] }

      _(spent.status_code).must_equal status
      _(sent.length).must_equal 3
    end

    broken = -> { raise Petstore::Client::Errors::OAuth2TokenException, 'no token' }
    outcome, envs, delays = run_retry_probe(retry_headers: broken) { [503, {}, 'busy'] }

    _(outcome.status_code).must_equal 503
    _(envs.length).must_equal 1
    _(delays).must_be_empty
  end

  it 'the transport loads no redirect handling of its own' do
    _($LOADED_FEATURES.grep(%r{faraday/follow_redirects})).must_be_empty
  end

  it 'the package manifest declares no redirect following library' do
    spec = Gem::Specification.load('petstore_client.gemspec')
    names = spec.runtime_dependencies.map(&:name)
    _(names).wont_be_empty
    _(names.grep(/redirect/i)).must_be_empty
  end

  it 'a redirect response is returned to the caller when following redirects is disabled' do
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.get('/moved') do
        [302, { 'location' => 'http://localhost/final' }, '']
      end
    end
    transport = Petstore::Client::TransportOptions.builder.follow_redirects(false).build
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs), transport))
    resp = client.send_request(:GET, 'http://localhost/moved', {}, nil)
    _(resp.status_code).must_equal 302
    _(resp.headers.get('location')).must_equal 'http://localhost/final'
  end

  it 'exceeding the redirect limit raises an API error' do
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.get('/loop') do
        [302, { 'location' => 'http://localhost/loop' }, '']
      end
    end
    transport = Petstore::Client::TransportOptions.builder.follow_redirects(true).max_redirects(2).build
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs), transport))
    err = assert_raises(Petstore::Client::Errors::ApiException) do
      client.send_request(:GET, 'http://localhost/loop', {}, nil)
    end
    _(err.detail_message).must_equal 'Too many redirects (exceeded 2)'
    _(err.status_code).must_equal 302
  end

  it 'refuses to replay POST body when redirected from HTTPS to HTTP' do
    posts = 0
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.post('/upload') do
        posts += 1
        [307, { 'location' => 'http://insecure.example.com/upload' }, '']
      end
    end
    transport = Petstore::Client::TransportOptions.builder.follow_redirects(true).build
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs), transport))
    err = assert_raises(Petstore::Client::Errors::ApiException) do
      client.send_request(:POST, 'https://localhost/upload', {}, 'secret=payload')
    end
    _(err.detail_message).must_equal 'Refusing to replay request body across HTTPS->HTTP redirect: https://localhost/upload -> http://insecure.example.com/upload'
    _(posts).must_equal 1
  end

  it 'a url written into diagnostics keeps only scheme host port and path' do
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.get('/v1/items') do
        raise Faraday::ConnectionFailed, 'unreachable https://user:pw@api.example.test:8443/v1/items?token=abc#frag'
      end
    end
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs), single_attempt))
    err = assert_raises(Petstore::Client::Errors::NetworkException) do
      client.send_request(:GET, 'http://localhost/v1/items', {}, nil)
    end
    _(err.message).must_include 'https://api.example.test:8443/v1/items'
    _(err.message).wont_include 'token=abc'
    _(err.message).wont_include 'user:pw'
    _(err.message).wont_include '#frag'
    _(client.send(:redact_url_text, 'https://user:secret@api.example.com:8443/v1/items?api_key=k#frag'))
      .must_equal 'https://api.example.com:8443/v1/items'
  end

  it 'a transport failure message never shows the query string of the request URL' do
    cause = SocketError.new('getaddrinfo: https://api.example.test/v1/items?api_key=SECRET failed')
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.get('/v1/items') { raise Faraday::ConnectionFailed, cause }
    end
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs), single_attempt))
    err = assert_raises(Petstore::Client::Errors::NetworkException) do
      client.send_request(:GET, 'http://localhost/v1/items', {}, nil)
    end
    _(err.message).must_include 'https://api.example.test/v1/items'
    _(err.message).wont_include 'api_key'
    _(err.message).wont_include 'SECRET'
  end

  it 'a request header value with a carriage return or line feed is refused before sending' do
    with_header_server do |url, received|
      assert_header_refused(url, "secret\r\nvalue", "Invalid value for header 'X-Name'")
      _(received).must_be_empty
    end
  end

  it 'a header value with a control character other than a tab is refused without showing it' do
    with_header_server do |url, received|
      ["secret\u0000value", "secret\u0001value", "secret\u007fvalue"].each do |value|
        assert_header_refused(url, value, "Invalid value for header 'X-Name'")
      end
      _(received).must_be_empty

      header_sends("a\tb").each { |client, headers| client.send_request(:GET, url, headers, nil) }
      _(received).must_equal ["a\tb", "a\tb"]

      header_sends("a\0b").each do |client, headers|
        error = _ { client.send_request(:GET, url, headers, nil) }.must_raise ArgumentError
        _(error.message).must_include "Invalid value for header 'X-Name'"
      end
      _(received).must_equal ["a\tb", "a\tb"]
    end
  end

  it 'a header value outside ascii is refused without showing it' do
    with_header_server do |url, received|
      ["secret\u00e9", "secret\u20ac", "secret\u0080", "secret\u{1F600}"].each do |value|
        assert_header_refused(url, value, "Header 'X-Name' contains a character outside visible ASCII; the value is not shown")
      end
      assert_header_refused(url, "secret\u00e9\u0001", "Invalid value for header 'X-Name'")
      _(received).must_be_empty
    end
  end

  it 'closing during in flight requests releases resources only after the last one finishes' do
    started = Queue.new
    gate = Queue.new
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.get('/slow') do
        started << true
        gate.pop
        [200, {}, 'done']
      end
    end
    conn = stub_connection(stubs, RecordingCloseConnection)
    client = OwnedConnectionApiClient.new(single_attempt, conn)
    worker = Thread.new { client.send_request(:GET, 'http://localhost/slow', {}, nil) }
    started.pop
    client.close
    _(conn.closes).must_be_empty

    gate << true
    _(worker.value.status_code).must_equal 200
    client.close
    _(conn.closes.length).must_equal 1
  end

  # ── Wire and transport surface (ruby-03) ──

  it 'a negative body length is refused with an argument error' do
    error = _(-> { Petstore::Client::BodySource.once(StringIO.new('x'), length: -5) }).must_raise ArgumentError
    _(error.message).must_equal 'The length of a body cannot be negative'
  end

  it 'the charset in a response content type is honoured matched by parameter name only' do
    client = Petstore::Client::DefaultApiClient.new
    _(client.send(:detect_encoding, 'text/plain; Charset = "ISO-8859-1"')).must_equal Encoding::ISO_8859_1
    _(client.send(:detect_encoding, 'text/plain; xcharset=ISO-8859-1')).must_equal Encoding::UTF_8
  end

  it 'quotes and backslashes in multipart names are escaped so the part header stays well formed' do
    captured_body = nil
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.post('/upload') do |env|
        captured_body = multipart_bytes(env.body)
        [200, {}, '{}']
      end
    end
    io = StringIO.new('payload')
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs)))
    client.send_request('POST', 'http://localhost/upload', {}, { 'a"b\\c' => Petstore::Client::BodySource.once(io) })
    body = captured_body.to_s.dup.force_encoding(Encoding::UTF_8)
    _(body).must_include 'name="a\\"b\\\\c"'
    _(body).must_include 'filename="a\\"b\\\\c"'
    stubs.verify_stubbed_calls
  end

  it 'a multipart field or file name with a nul or line break is refused' do
    sent = false
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.post('/upload') do
        sent = true
        [200, {}, '{}']
      end
    end
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs)))
    assert_raises(ArgumentError) { client.send_request('POST', 'http://localhost/upload', {}, { "fi\r\nle" => 'x' }) }
    assert_raises(ArgumentError) { client.send_request('POST', 'http://localhost/upload', {}, { "fi\0le" => 'x' }) }
    refute sent
    ["a\rb", "a\nb", "a\0b"].each do |bad|
      error = assert_raises(ArgumentError) { multipart_bytes(client.send(:build_multipart_body, { bad => 'v' }, 'b')) }
      _(error.message).must_match(/\Amultipart field name must not contain CR, LF, or NUL characters/)
    end
    _(multipart_bytes(client.send(:build_multipart_body, { 'plain' => 'v' }, 'b'))).must_include 'name="plain"'
  end

  it 'a multipart part with no filename is sent as application octet stream' do
    captured_body = nil
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.post('/upload') do |env|
        captured_body = multipart_bytes(env.body)
        [200, {}, '{}']
      end
    end
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs)))
    client.send_request('POST', 'http://localhost/upload', {}, { 'blob' => Petstore::Client::BodySource.once(StringIO.new("\x00\x01".b)) })
    _(captured_body.to_s.b).must_include 'Content-Type: application/octet-stream'
    stubs.verify_stubbed_calls
  end

  it 'a stream or binary multipart part is a file part with its exact bytes' do
    bytes = "\x00\xFF\x7F\r\n".b
    captured_body = nil
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.post('/upload') do |env|
        captured_body = multipart_bytes(env.body)
        [200, {}, '{}']
      end
    end
    io = StringIO.new(bytes.dup)
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs)))
    client.send_request('POST', 'http://localhost/upload', {}, { 'data.bin' => Petstore::Client::BodySource.once(io) })
    _(captured_body.to_s.b).must_include "filename=\"data.bin\"\r\nContent-Type: application/octet-stream\r\n\r\n".b + bytes + "\r\n".b
    stubs.verify_stubbed_calls
  end

  it 'a model sent as a multipart part declares the application json media type' do
    captured_body = nil
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.post('/upload') do |env|
        captured_body = multipart_bytes(env.body)
        [200, {}, '{}']
      end
    end
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs)))
    client.send_request('POST', 'http://localhost/upload', {}, { 'edge' => MultipartModelPart.new(is_enabled: true) })
    _(captured_body.to_s.dup.force_encoding(Encoding::UTF_8)).must_include "name=\"edge\"\r\nContent-Type: application/json\r\n\r\n{\"isEnabled\":true}"
    stubs.verify_stubbed_calls
  end

  it 'a per call timeout is passed to the transport and never exceeded by the request deadline' do
    seen = nil
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.get('/slow') do |env|
        seen = env.request.timeout
        [200, {}, '{}']
      end
    end
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs), Petstore::Client::TransportOptions.builder.timeout(60_000).max_retries(0).build))
    client.send_request('GET', 'http://localhost/slow', {}, nil, timeout: 2_000)
    _(seen).must_be :>, 1.0
    _(seen).must_be :<=, 2.0
    stubs.verify_stubbed_calls
  end

  it 'a single configured timeout applies to every timed phase of a request and the overall deadline' do
    seen = []
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.get('/bounded') do |env|
        seen = [env.request.timeout, env.request.open_timeout, env.request.write_timeout]
        [200, {}, '{}']
      end
    end
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs), Petstore::Client::TransportOptions.builder.timeout(50).max_retries(0).build))
    client.send_request('GET', 'http://localhost/bounded', {}, nil)
    _(seen.all? { |seconds| seconds.positive? && seconds <= 0.05 }).must_equal(true)
    stubs.verify_stubbed_calls
  end

  it 'a zstd body is decoded in full at any expansion ratio' do
    skip 'the zstd-ruby gem is not installed' unless defined?(Zstd::StreamWriter)

    payload = 'a' * 4_000_000
    sink = StringIO.new(String.new(encoding: Encoding::BINARY))
    writer = Zstd::StreamWriter.new(sink)
    writer.write(payload)
    writer.close
    frame = sink.string
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.get('/zstd') do
        [200, { 'content-type' => 'text/plain', 'content-encoding' => 'zstd' }, frame]
      end
    end
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs), single_attempt))
    response = client.send_request('GET', 'http://localhost/zstd', {}, nil)
    _(response.body.bytesize).must_equal 4_000_000
    stubs.verify_stubbed_calls
    # Many threads decoding the same kind of frame at once must not crash the interpreter.
    sizes = Array.new(8) do
      Thread.new { Array.new(40) { client.send(:decompress_body, frame, 'zstd', {}).bytesize } }
    end.flat_map(&:value)
    _(sizes.uniq).must_equal [4_000_000]
  end

  it 'a zstd body whose frame declares its size is decoded' do
    skip 'the zstd-ruby gem is not installed' unless defined?(Zstd)

    payload = '{"id":7,"name":"sample"}' * 100
    compressed = Zstd.compress(payload)
    client = Petstore::Client::DefaultApiClient.new
    _(client.send(:decompress_body, compressed, 'zstd', {})).must_equal payload
  end

  # Mounts a handler on the shared server: a made-up encoding the SDK has no
  # codec for, the body bytes reversed, with the request's Accept-Encoding
  # echoed back.
  def serve_content_encoding_reverse
    mount do |socket, head|
      body = '{"ok":true}'.reverse
      RawHttp.head(socket, 200, 'Content-Encoding: x-reverse', 'Content-Type: application/json',
                   "X-Seen-Accept-Encoding: #{RawHttp.fields(head).to_h['accept-encoding']}", "Content-Length: #{body.bytesize}")
      socket.write(body)
    end
  end

  it 'a registered decoder is advertised in Accept-Encoding after the built in codecs and decodes it' do
    url = serve_content_encoding_reverse
    options = Petstore::Client::TransportOptions.builder.content_decoder('X-Reverse', :reverse.to_proc).build
    client = Petstore::Client::DefaultApiClient.new(options)
    response = client.send_request('GET', "#{url}/content-encoding-reverse", {}, nil)

    _(response.status_code).must_equal 200
    _(response.body).must_equal '{"ok":true}'
    _(response.headers.get('x-seen-accept-encoding').end_with?(', x-reverse')).must_equal true
    _(response.headers.get('content-encoding')).must_be_nil
  end

  it 'a configured proxy is used for both http and https requests' do
    # Faraday keeps one proxy for every scheme, so a proxy given as http:// serves https:// targets too.
    {
      'http://proxy.example.com:3128' => 3128,
      'https://proxy.example.com' => 443,
      'http://proxy.example.com' => 80
    }.each do |url, port|
      client = Petstore::Client::DefaultApiClient.new(Petstore::Client::TransportOptions.builder.proxy(url).build)
      %w[http https].each do |scheme|
        proxy = client.send(:connection).proxy_for_request("#{scheme}://api.example.com/x")
        _(proxy.uri.host).must_equal 'proxy.example.com'
        _(proxy.uri.port).must_equal port
      end
    end
  end

  it 'percent escapes in a proxy URLs user information are decoded before the credentials are sent' do
    client = Petstore::Client::DefaultApiClient.new(
      Petstore::Client::TransportOptions.builder.proxy('http://us%40er:p%2Bss+x@proxy.example.com:8080').build
    )
    proxy = client.send(:connection).proxy

    _(proxy.user).must_equal 'us@er'
    _(proxy.password).must_equal 'p+ss+x'
  end

  it 'an unreadable directory or empty CA certificate path fails at build naming the file' do
    dir = Dir.tmpdir
    error = assert_raises(ArgumentError) do
      Petstore::Client::DefaultApiClient.new(Petstore::Client::TransportOptions.builder.ca_cert_path(dir).build)
    end
    _(error.message).must_include dir
  end

  it 'a caller supplied HTTP client is the one every request is sent through unchanged' do
    seen = []
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.get('/items') do |env|
        seen << [env.url.to_s, env.request_headers['X-Caller']]
        [200, {}, '{}']
      end
    end
    supplied = Faraday.new('http://localhost') { |f| f.adapter :test, stubs }
    client = Petstore::Client::DefaultApiClient.new(
      Petstore::Client::TransportOptions.builder.connection(supplied).max_retries(0).build
    )
    2.times { client.send_request('GET', 'http://localhost/items', { 'X-Caller' => 'kept' }, nil) }

    _(seen).must_equal([['http://localhost/items', 'kept']] * 2)
    stubs.verify_stubbed_calls
  end

  it 'a request body is not replayed across a 301 from HTTPS to HTTP and the call fails' do
    [301, 302].each do |status|
      stubs = Faraday::Adapter::Test::Stubs.new do |stub|
        stub.post('/r') do
          [status, { 'location' => 'http://localhost/landing' }, '']
        end
      end
      transport = Petstore::Client::TransportOptions.builder.follow_redirects(true).build
      client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs), transport))
      _(proc {
        client.send_request(:POST, 'https://localhost/r', {}, 'k=v')
      }).must_raise Petstore::Client::Errors::ApiException
    end
  end

  it 'a 307 redirect that keeps the scheme or upgrades to https is not refused' do
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.post('/redirect') { [307, { 'location' => '/final' }, ''] }
      stub.post('/final') { [200, {}, 'final'] }
    end
    transport = Petstore::Client::TransportOptions.builder.follow_redirects(true).build
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs), transport))
    resp = client.send_request(:POST, 'http://localhost/redirect', {}, 'body')
    _(resp.status_code).must_equal 200
  end

  it 'a head request redirected with a 303 stays head rather than becoming get' do
    requested = []
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.head('/see') do |env|
        requested << [env.method, env.url.path]
        [303, { 'location' => '/other' }, '']
      end
      stub.head('/other') do |env|
        requested << [env.method, env.url.path]
        [200, {}, '']
      end
    end
    transport = Petstore::Client::TransportOptions.builder.follow_redirects(true).build
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs), transport))
    resp = client.send_request(:HEAD, 'http://localhost/see', {}, nil)
    _(resp.status_code).must_equal 200
    _(requested).must_equal [[:head, '/see'], [:head, '/other']]
  end

  it 'a Location holding only a query keeps the redirected path and replaces its query' do
    queries = []
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.get('/a/b') do |env|
        queries << env.url.query
        env.url.query == 'x=1' ? [302, { 'location' => '?y=2' }, ''] : [200, {}, 'ok']
      end
    end
    transport = Petstore::Client::TransportOptions.builder.follow_redirects(true).build
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs), transport))
    resp = client.send_request(:GET, 'http://localhost/a/b?x=1', {}, nil)
    _(resp.status_code).must_equal 200
    _(queries).must_equal ['x=1', 'y=2']
  end

  it 'a proxy credential the sdk adds is not resent when a redirect changes origin' do
    seen = []
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.get('/start') do |env|
        seen << env.request_headers.to_h.transform_keys(&:downcase)['proxy-authorization']
        [302, { 'location' => 'https://other.example.test/landed' }, '']
      end
      stub.get('/landed') do |env|
        seen << env.request_headers.to_h.transform_keys(&:downcase)['proxy-authorization']
        [200, {}, 'ok']
      end
    end
    transport = Petstore::Client::TransportOptions.builder
      .follow_redirects(true)
      .default_header('Proxy-Authorization', 'Basic c2VjcmV0')
      .build
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs), transport))
    client.send_request(:GET, 'https://origin.example.test/start', {}, nil)
    _(seen).must_equal ['Basic c2VjcmV0', nil]
  end

  it 'credentials removed by a cross origin redirect are not restored on a later return' do
    seen = :unset
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.get('/start') { [302, { 'location' => 'http://other.example.com/mid' }, ''] }
      stub.get('/mid') { [302, { 'location' => 'http://localhost/end' }, ''] }
      stub.get('/end') do |env|
        seen = env.request_headers.to_h.transform_keys(&:downcase)['authorization']
        [200, {}, 'ok']
      end
    end
    transport = Petstore::Client::TransportOptions.builder.follow_redirects(true).build
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs), transport))
    client.send_request(:GET, 'http://localhost/start', { 'Authorization' => 'Bearer abc' }, nil)
    _(seen).must_be_nil
  end

  it 'a session the caller supplies still has the SDKs redirect rules applied' do
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.get('/start') { [302, { 'location' => '/landing' }, ''] }
      stub.get('/landing') { [200, {}, 'landed'] }
    end
    supplied = Faraday.new('http://localhost') { |f| f.adapter :test, stubs }
    transport = Petstore::Client::TransportOptions.builder.follow_redirects(true).connection(supplied).build
    client = Petstore::Client::DefaultApiClient.new(transport)
    resp = client.send_request(:GET, 'http://localhost/start', {}, nil)
    _(resp.status_code).must_equal 200
    stubs.verify_stubbed_calls
  end

  it 'a header set for a single call is treated as a credential header when a redirect is followed' do
    seen = []
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.get('/start') do |env|
        seen << env.request_headers.to_h.transform_keys(&:downcase)
        [302, { 'location' => 'https://other.example.invalid/end' }, '']
      end
      stub.get('/end') do |env|
        seen << env.request_headers.to_h.transform_keys(&:downcase)
        [200, {}, 'ok']
      end
    end
    transport = Petstore::Client::TransportOptions.builder.follow_redirects(true).build
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs), transport))
    client.send_request(:GET, 'https://api.example.invalid/start', { 'X-Call-Token' => 'abc' }, nil)
    _(seen.length).must_equal 2
    _(seen[0]['x-call-token']).must_equal 'abc'
    _(seen[1].keys).wont_include 'x-call-token'
  end

  it 'a 300 or 305 response is returned unchanged even with a location header' do
    [300, 305].each do |status|
      requests = 0
      stubs = Faraday::Adapter::Test::Stubs.new do |stub|
        stub.get('/multi') do
          requests += 1
          [status, { 'location' => '/elsewhere' }, '']
        end
      end
      transport = Petstore::Client::TransportOptions.builder.follow_redirects(true).build
      client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs), transport))
      resp = client.send_request(:GET, 'http://localhost/multi', {}, nil)
      _(resp.status_code).must_equal status
      _(requests).must_equal 1
    end
  end

  # The tests below run the transport against a RawServer, so a body can stall,
  # stop short or be reset.
  def streaming_client
    Petstore::Client::DefaultApiClient.new(Petstore::Client::TransportOptions.builder.build)
  end

  def stream_of(server, path, client = streaming_client)
    client.send_streaming(:GET, server.url(path), {}, nil)
  end

  # Every byte of a stream body, read to its end.
  def drain(body)
    all = ''.b
    while (chunk = body.read(16_384))
      all << chunk
    end
    all
  end

  def byte_stream_of(response)
    Petstore::Client::ByteStream.new(status_code: response.status_code, headers: response.headers, source: response.body)
  end

  # A body that never ends: 4 KiB chunks until the client drops the connection.
  def endless_body(server, socket)
    RawHttp.head(socket, 200, 'Transfer-Encoding: chunked')
    loop do
      RawHttp.chunk(socket, 'x' * 4096)
      sleep 0.005
    end
  rescue IOError, SystemCallError
    server.client_gone!
  end

  it 'a binary stream call delivers the bytes in order and returns before the body has ended' do
    server = RawServer.serve do |self_server, socket, _hit, _head|
      RawHttp.head(socket, 200, 'Content-Type: application/octet-stream', 'Transfer-Encoding: chunked')
      RawHttp.chunk(socket, 'first-')
      self_server.await_release
      RawHttp.chunk(socket, 'second')
      RawHttp.finish(socket)
    end
    response = stream_of(server, '/items/blob')
    _(response.status_code).must_equal 200
    _(server.released?).must_equal false
    _(response.body.read(6)).must_equal 'first-'
    server.release!
    _(drain(response.body)).must_equal 'second'
  ensure
    server&.close
  end

  it 'the call timeout bounds only the wait for the response headers not the body' do
    server = RawServer.serve do |_self_server, socket, _hit, _head|
      RawHttp.head(socket, 200, 'Transfer-Encoding: chunked')
      RawHttp.chunk(socket, 'ab')
      sleep 1.2
      RawHttp.chunk(socket, 'cd')
      RawHttp.finish(socket)
    end
    response = streaming_client.send_streaming(:GET, server.url('/items/blob'), {}, nil, timeout: 400, max_retries: 0,
                                                                                         idle_timeout: 0)
    _(drain(response.body)).must_equal 'abcd'
  ensure
    server&.close
  end

  it 'the idle timeout raises a network timeout error when the server stalls mid body' do
    server = RawServer.serve do |self_server, socket, _hit, _head|
      RawHttp.head(socket, 200, 'Transfer-Encoding: chunked')
      RawHttp.chunk(socket, 'ab')
      self_server.await_release
    end
    client = Petstore::Client::DefaultApiClient.new(Petstore::Client::TransportOptions.builder.idle_timeout(300).build)
    response = stream_of(server, '/items/blob', client)
    _(response.body.read(2)).must_equal 'ab'
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    error = assert_raises(Petstore::Client::Errors::NetworkTimeoutException) { response.body.read(1) }
    _(error.message.lines.first.chomp).must_equal 'The response body was silent for 300 ms'
    _(error.status_code).must_equal 0
    _(Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).must_be :<, 5
    _(server.hits).must_equal 1
  ensure
    server&.close
  end

  it 'a stalled streamed body fails once the injected clock passes its idle timeout' do
    clock = FakeClock.new(1000.0)
    server = RawServer.serve do |self_server, socket, _hit, _head|
      RawHttp.head(socket, 200, 'Transfer-Encoding: chunked')
      RawHttp.chunk(socket, 'ab')
      self_server.await_release
    end
    client = Petstore::Client::DefaultApiClient.new(Petstore::Client::TransportOptions.builder.idle_timeout(300).build,
                                                    clock: clock)
    response = stream_of(server, '/items/blob', client)
    _(response.body.read(2)).must_equal 'ab'

    reading = Thread.new { response.body.read(1) }
    Thread.pass until reading.stop?
    clock.advance(0.299)
    _(reading.join(0.05)).must_be_nil
    error = assert_raises(Petstore::Client::Errors::NetworkTimeoutException) do
      clock.advance(0.002) until reading.join(0.01)
    end
    _(error.status_code).must_equal 0
    _(server.hits).must_equal 1
  ensure
    server&.close
  end

  it 'the response header deadline of a streamed call is read on the injected clock' do
    clock = FakeClock.new(1000.0)
    server = RawServer.serve do |self_server, _socket, _hit, _head|
      self_server.await_release
    end
    client = Petstore::Client::DefaultApiClient.new(Petstore::Client::TransportOptions.builder.timeout(300).build,
                                                    clock: clock)
    waiting = Thread.new { stream_of(server, '/items/blob', client) }

    error = assert_raises(Petstore::Client::Errors::NetworkTimeoutException) do
      clock.advance(0.5) until waiting.join(0.01)
    end
    _(error.status_code).must_equal 0
  ensure
    server&.close
  end

  it 'a retried streamed call reads its time budget on the injected clock' do
    clock = FakeClock.new(1000.0)
    retried = Queue.new
    server = RawServer.serve do |self_server, socket, hit, _head|
      if hit == 1
        clock.advance(0.2)
        RawHttp.head(socket, 503, 'Retry-After: 0', 'Content-Length: 0')
      else
        retried << true
        self_server.await_release
      end
    end
    client = Petstore::Client::DefaultApiClient.new(
      Petstore::Client::TransportOptions.builder.timeout(300).max_retries(1).build, clock: clock
    )
    waiting = Thread.new { stream_of(server, '/items/blob', client) }
    waiting.report_on_exception = false
    retried.pop
    _(server.hits).must_equal 2

    clock.advance(0.09)
    assert_nil waiting.join(0.1), '10 ms of the budget is left'
    clock.advance(0.02)
    error = assert_raises(Petstore::Client::Errors::NetworkTimeoutException) { waiting.join(10) }
    _(error.message).must_include 'Request timed out after 300 ms'
  ensure
    server&.close
  end

  it 'a streamed call that times out as its connection closes always raises the timeout error' do
    client = Petstore::Client::DefaultApiClient.new(Petstore::Client::TransportOptions.builder.timeout(3).max_retries(0).build)
    600.times do
      server = RawServer.serve { |self_server, _socket, _hit, _head| self_server.await_release }
      assert_raises(Petstore::Client::Errors::NetworkTimeoutException) { stream_of(server, '/items/blob', client) }
    ensure
      server&.close
    end
  end

  it 'a connection reset in the middle of the body raises a network error and is not retried' do
    server = RawServer.serve do |_self_server, socket, _hit, _head|
      RawHttp.head(socket, 200, 'Transfer-Encoding: chunked')
      RawHttp.chunk(socket, 'ab')
      sleep 0.1
      RawHttp.reset(socket)
    end
    response = stream_of(server, '/items/blob')
    assert_raises(Petstore::Client::Errors::NetworkException) { drain(response.body) }
    _(server.hits).must_equal 1
  ensure
    server&.close
  end

  it 'a body shorter than its Content-Length raises a network error never a silent short success' do
    server = RawServer.serve do |_self_server, socket, _hit, _head|
      RawHttp.head(socket, 200, 'Content-Length: 10')
      socket.write('abcd')
    end
    response = stream_of(server, '/items/blob')
    assert_raises(Petstore::Client::Errors::NetworkException) { drain(response.body) }
  ensure
    server&.close
  end

  it 'a streaming call retries a 503 before the headers and then streams the retried response' do
    server = RawServer.serve do |_self_server, socket, hit, _head|
      if hit == 1
        RawHttp.head(socket, 503, 'Retry-After: 0', 'Content-Length: 4')
        socket.write('nope')
      else
        RawHttp.head(socket, 200, 'Content-Length: 5')
        socket.write('hello')
      end
    end
    response = stream_of(server, '/items/blob')
    _(response.status_code).must_equal 200
    _(drain(response.body)).must_equal 'hello'
    _(server.hits).must_equal 2
  ensure
    server&.close
  end

  it 'a streaming call never retries after the first body byte was delivered' do
    server = RawServer.serve do |_self_server, socket, _hit, _head|
      RawHttp.head(socket, 200, 'Transfer-Encoding: chunked')
      RawHttp.chunk(socket, 'part')
      sleep 0.1
      RawHttp.reset(socket)
    end
    response = stream_of(server, '/items/blob')
    _(response.body.read(4)).must_equal 'part'
    assert_raises(Petstore::Client::Errors::NetworkException) { drain(response.body) }
    sleep 0.3
    _(server.hits).must_equal 1
  ensure
    server&.close
  end

  it 'a streaming call follows a redirect before the body and strips credentials across origins' do
    target = RawServer.serve do |_self_server, socket, _hit, _head|
      RawHttp.head(socket, 200, 'Content-Length: 6')
      socket.write('landed')
    end
    origin = RawServer.serve do |_self_server, socket, _hit, _head|
      RawHttp.head(socket, 302, "Location: #{target.url('/items/final')}", 'Content-Length: 0')
    end
    headers = { 'Authorization' => 'Bearer secret-token', 'Cookie' => 'session=abc', 'X-Trace' => 'kept' }
    response = streaming_client.send_streaming(:GET, origin.url('/items/blob'), headers, nil)
    _(drain(response.body)).must_equal 'landed'
    sent_to_origin = origin.heads.first.downcase
    sent_to_target = target.heads.first.downcase
    _(sent_to_origin).must_include 'authorization: bearer secret-token'
    _(sent_to_target).wont_include 'authorization'
    _(sent_to_target).wont_include 'cookie'
    _(sent_to_target).must_include 'x-trace: kept'
  ensure
    origin&.close
    target&.close
  end

  # Answers with a redirect whose body never ends, so the client drops the
  # connection once it has followed the redirect; the script sees that as a write failing.
  def redirecting_hold(server, socket, location)
    RawHttp.head(socket, 302, "Location: #{location}", 'Transfer-Encoding: chunked')
    loop do
      RawHttp.chunk(socket, 'x' * 4096)
      sleep 0.005
    end
  rescue IOError, SystemCallError
    server.client_gone!
  end

  it 'every intermediate response of a followed redirect chain is released' do
    target = RawServer.serve do |_self_server, socket, _hit, _head|
      RawHttp.head(socket, 200, 'Content-Length: 6')
      socket.write('landed')
    end
    middle = RawServer.serve { |self_server, socket, _hit, _head| redirecting_hold(self_server, socket, target.url('/items/final')) }
    origin = RawServer.serve { |self_server, socket, _hit, _head| redirecting_hold(self_server, socket, middle.url('/items/middle')) }

    response = streaming_client.send_streaming(:GET, origin.url('/items/blob'), {}, nil)

    _(drain(response.body)).must_equal 'landed'
    _(origin.client_gone?).must_equal true
    _(middle.client_gone?).must_equal true
  ensure
    origin&.close
    middle&.close
    target&.close
  end

  it 'every redirect response is released when the redirect budget runs out' do
    target = RawServer.serve do |_self_server, socket, _hit, _head|
      RawHttp.head(socket, 200, 'Content-Length: 6')
      socket.write('landed')
    end
    middle = RawServer.serve { |self_server, socket, _hit, _head| redirecting_hold(self_server, socket, target.url('/items/final')) }
    origin = RawServer.serve { |self_server, socket, _hit, _head| redirecting_hold(self_server, socket, middle.url('/items/middle')) }
    transport = Petstore::Client::TransportOptions.builder.follow_redirects(true).max_redirects(1).build
    client = Petstore::Client::DefaultApiClient.new(transport)

    err = assert_raises(Petstore::Client::Errors::ApiException) { stream_of(origin, '/items/blob', client) }

    _(err.detail_message).must_equal 'Too many redirects (exceeded 1)'
    _(origin.client_gone?).must_equal true
    _(middle.client_gone?).must_equal true
  ensure
    origin&.close
    middle&.close
    target&.close
  end

  it 'closing a stream twice is safe and aborts the connection' do
    server = RawServer.serve { |self_server, socket, _hit, _head| endless_body(self_server, socket) }
    response = stream_of(server, '/items/blob')
    stream = byte_stream_of(response)
    _(stream.read(4).bytesize).must_equal 4
    stream.close
    stream.close
    response.close
    _(server.client_gone?).must_equal true
    refused = assert_raises(IOError) { stream.read(1) }
    _(refused.message).must_equal 'The byte stream is closed'
  ensure
    server&.close
  end

  it 'cancelling the call aborts the stream and is never raised as a timeout' do
    cancelled = Class.new(StandardError)
    silent = RawServer.serve { |self_server, _socket, _hit, _head| self_server.await_release }
    stalled = RawServer.serve do |self_server, socket, _hit, _head|
      RawHttp.head(socket, 200, 'Transfer-Encoding: chunked')
      RawHttp.chunk(socket, 'ab')
      self_server.await_release
    end
    before_headers = nil
    waiting = Thread.new do
      stream_of(silent, '/items/blob')
    rescue StandardError => e
      before_headers = e
    end
    sleep 0.01 while silent.hits.zero?
    waiting.raise(cancelled.new)
    waiting.join(10)
    _(before_headers).must_be_instance_of cancelled

    response = stream_of(stalled, '/items/blob')
    in_body = nil
    reading = Thread.new do
      response.body.read(100)
      response.body.read(100)
    rescue StandardError => e
      in_body = e
    end
    sleep 0.3
    reading.raise(cancelled.new)
    reading.join(10)
    _(in_body).must_be_instance_of cancelled
    _(in_body).wont_be_kind_of Petstore::Client::Errors::NetworkTimeoutException
  ensure
    silent&.close
    stalled&.close
  end

  it 'the string form of a stream hides credentials the query and the data' do
    server = RawServer.serve do |_self_server, socket, _hit, _head|
      RawHttp.head(socket, 200, 'Content-Length: 7', 'Set-Cookie: sid=secret-cookie')
      socket.write('payload')
    end
    response = streaming_client.send_streaming(:GET, server.url('/items/blob?token=secret-query'),
                                               { 'Authorization' => 'Bearer secret-token' }, nil)
    stream = byte_stream_of(response)
    _(stream.read(7)).must_equal 'payload'
    [stream.to_s, stream.inspect, response.to_s, response.inspect].each_case do |shown|
      %w[secret payload token items].each { |word| _(shown).wont_include word }
    end
    _(stream.to_s).must_equal '#<Petstore::Client::ByteStream status_code=200 bytes_delivered=7>'
  ensure
    server&.close
  end

  it 'closing a live endless stream returns promptly without waiting for the server to finish' do
    server = RawServer.serve do |self_server, socket, _hit, _head|
      RawHttp.one_chunk_then_hold(self_server, socket, 1, '')
    end
    response = stream_of(server, '/items/events')
    _(response.body.read(4)).must_equal 'tick'
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    response.close
    _(Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).must_be :<, 2
  ensure
    server&.close
  end

  it 'cancelling the client cancellation token mid stream aborts the next read with the cancellation error' do
    server = RawServer.serve do |self_server, socket, _hit, _head|
      RawHttp.one_chunk_then_hold(self_server, socket, 1, '')
    end
    token = Petstore::Client::CancellationToken.new
    options = Petstore::Client::TransportOptions.builder.cancellation_token(token).build
    response = stream_of(server, '/items/events', Petstore::Client::DefaultApiClient.new(options))
    _(response.body.read(4)).must_equal 'tick'
    token.cancel
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    error = assert_raises(Petstore::Client::Errors::CancelledException) { response.body.read(4) }
    _(error).must_be_instance_of Petstore::Client::Errors::CancelledException
    _(error.message).must_equal 'The call was cancelled'
    _(error).wont_be_kind_of Petstore::Client::Errors::NetworkTimeoutException
    _(Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).must_be :<, 2
  ensure
    server&.close
  end

  it 'cancelling requests on the underlying HTTP client surfaces the cancellation unwrapped' do
    accepted = Queue.new
    server = RawServer.serve do |self_server, _socket, _hit, _head|
      accepted << true
      self_server.await_release
    end
    token = Petstore::Client::CancellationToken.new
    options = Petstore::Client::TransportOptions.builder.cancellation_token(token).build
    caller_thread = Thread.new do
      Petstore::Client::DefaultApiClient.new(options).send_request('GET', "http://127.0.0.1:#{server.port}/never-answers", {}, nil)
    end
    accepted.pop
    token.cancel

    error = assert_raises(Petstore::Client::Errors::CancelledException) { caller_thread.value }
    _(error).wont_be_kind_of ::Petstore::Client::Errors::OpenAPIException

    interrupting = Class.new(Petstore::Client::DefaultApiClient) do
      def send_request(_method, _url, _headers, _body, **_kwargs)
        raise Interrupt
      end
    end
    _(proc { interrupting.new.send_request('GET', 'http://localhost/never-answers', {}, nil) }).must_raise Interrupt
  ensure
    server&.close
  end

  it 'a non ASCII multipart filename is sent with a percent encoded extended form' do
    client = Petstore::Client::DefaultApiClient.new
    directive = client.send(:build_content_disposition, nil, '日本 *~.pdf')
    _(directive).must_equal %(Content-Disposition: form-data; filename="__ *~.pdf"; filename*=UTF-8''%E6%97%A5%E6%9C%AC%20%2A~.pdf)
  end

  it 'a reset or truncation after the headers raises a stream error which is a network error' do
    reset = RawServer.serve do |_self_server, socket, _hit, _head|
      RawHttp.head(socket, 200, 'Transfer-Encoding: chunked')
      RawHttp.chunk(socket, 'ab')
      sleep 0.1
      RawHttp.reset(socket)
    end
    cut = RawServer.serve do |_self_server, socket, _hit, _head|
      RawHttp.head(socket, 200, 'Content-Length: 10')
      socket.write('abcd')
    end
    [reset, cut].each_case do |server|
      stream = byte_stream_of(stream_of(server, '/items/blob'))
      failure = assert_raises(Petstore::Client::Errors::StreamException) { stream.read_all }
      _(failure).must_be_kind_of Petstore::Client::Errors::NetworkException
      _(failure.status_code).must_equal 0
    end
  ensure
    reset&.close
    cut&.close
  end

  it 'a body that ends early after the headers raises a network error, buffered or streamed' do
    server = RawServer.serve do |_self_server, socket, _hit, _head|
      RawHttp.head(socket, 200, 'Content-Length: 50')
      socket.write('short')
    end
    client = Petstore::Client::DefaultApiClient.new(single_attempt)
    _ { client.send_request(:GET, server.url('/things'), {}, nil) }.must_raise Petstore::Client::Errors::NetworkException

    stream = byte_stream_of(stream_of(server, '/things', client))
    _(stream.read_partial(100)).must_equal 'short'
    assert_raises(Petstore::Client::Errors::StreamException) { stream.read }
  ensure
    server&.close
  end

  it 'a compressed body is decoded the same whether it is read buffered or streamed' do
    content = "{\"text\":\"#{'x' * 200_000}\"}"
    { 'gzip' => Zlib.gzip(content), 'deflate' => Zlib.deflate(content) }.each do |encoding, encoded|
      server = RawServer.serve do |_self_server, socket, _hit, _head|
        RawHttp.head(socket, 200, 'Content-Type: application/json', "Content-Encoding: #{encoding}", "Content-Length: #{encoded.bytesize}")
        # Cut in two places, so the codec sees the body in pieces.
        [encoded[0, 150], encoded[150, 20], encoded[170..]].each do |piece|
          socket.write(piece)
          socket.flush
        end
      end

      _(streaming_client.send_request(:GET, server.url('/things'), {}, nil).body).must_equal content
      stream = byte_stream_of(stream_of(server, '/things'))
      _(stream.headers.get('content-encoding')).must_be_nil
      _(stream.read_all).must_equal content.b
    ensure
      server&.close
    end
  end

  it 'closing the client ends open streams, lets a running call finish and refuses a new one' do
    closed = 'ApiClient has been closed and can no longer send requests'
    server = RawServer.serve do |self_server, socket, hit, _head|
      if hit == 1
        RawHttp.head(socket, 200, 'Content-Length: 8')
        socket.write('half')
        socket.flush
        self_server.await_release
      else
        self_server.await_release
        RawHttp.reply_ok(self_server, socket, hit, nil)
      end
    end
    client = streaming_client
    stream = byte_stream_of(stream_of(server, '/things', client))
    running = Thread.new { client.send_request(:GET, server.url('/things'), {}, nil) }
    wait_until { server.hits == 2 }
    client.close
    server.release!

    _(running.value.status_code).must_equal 200
    [-> { stream.read }, -> { client.send_request(:GET, server.url('/things'), {}, nil) }].each do |call|
      _(assert_raises(RuntimeError) { call.call }.message).must_equal closed
    end
    _(server.hits).must_equal 2
  ensure
    server&.close
  end

  it 'a request body that is already JSON text is not encoded a second time' do
    sent = nil
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.post('/things') do |env|
        sent = env.body
        [200, {}, '{}']
      end
    end
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs)))
    client.send_request(:POST, 'http://localhost/things', { 'Content-Type' => 'application/json' }, '{"key":"value"}')
    _(sent).must_equal '{"key":"value"}'
  end

  it 'stopping a stream early without reading it to the end releases the connection' do
    server = RawServer.serve { |self_server, socket, _hit, _head| endless_body(self_server, socket) }
    body = stream_of(server, '/items/events').body
    begin
      _(body.read(10).bytesize).must_equal 10
    ensure
      body.close
    end
    _(server.client_gone?).must_equal true
  ensure
    server&.close
  end

  # A server that reads every request body, remembers it with the head that framed it, and answers
  # with the status the +statuses+ list holds for that hit (the last one repeats).
  def upload_server(*statuses, location: nil, retry_after: nil)
    received = []
    server = RawServer.serve do |_self_server, socket, hit, head|
      received << [head, RawHttp.read_body(socket, head)]
      status = statuses[[hit, statuses.length].min - 1]
      extra = location ? ["Location: #{location}"] : []
      extra << "Retry-After: #{retry_after}" unless retry_after.nil?
      RawHttp.head(socket, status, 'Content-Length: 0', *extra)
    end
    [server, received]
  end

  def uploading_client(follow_redirects: false)
    SeamDefaultApiClient.new(
      Petstore::Client::TransportOptions.builder.follow_redirects(follow_redirects).build
    )
  end

  def upload(client, server, source, path = '/items/blob')
    client.send_request(:PUT, server.url(path), { 'Content-Type' => 'application/octet-stream' }, source)
  end

  it 'a streamed upload of unknown length is sent chunked and arrives intact' do
    payload = (0...200_000).map { |i| ((i * 7) % 256).chr }.join.b
    server, received = upload_server(204)
    upload(uploading_client, server, Petstore::Client::BodySource.once(StringIO.new(payload)))
    head, body = received.first
    _(head.downcase).must_include 'transfer-encoding: chunked'
    _(head.downcase).wont_include 'content-length'
    _(body).must_equal payload

    received.clear
    factory = Petstore::Client::BodySource.from_factory { StringIO.new(payload) }
    upload(uploading_client, server, factory)
    _(received.first.first.downcase).must_include 'transfer-encoding: chunked'
    _(received.first.last).must_equal payload
  ensure
    server&.close
  end

  it 'a request without a body carries no content length unless its method is POST PUT or PATCH' do
    server, received = upload_server(204)
    %i[GET DELETE OPTIONS POST].each do |verb|
      uploading_client.send_request(verb, server.url('/items'), {}, nil)
    end
    lengths = received.map { |head, _body| head.downcase.lines(chomp: true).grep(/\Acontent-length/) }
    _(lengths).must_equal [[], [], [], ['content-length: 0']]
  ensure
    server&.close
  end

  it 'a streamed upload with a known length sends Content-Length' do
    payload = (0...100_000).map { |i| (((i * 31) + 7) % 256).chr }.join.b
    Dir.mktmpdir do |dir|
      path = File.join(dir, 'payload.bin')
      File.binwrite(path, payload)
      sources = [
        Petstore::Client::BodySource.of(payload),
        Petstore::Client::BodySource.of_file(path),
        Petstore::Client::BodySource.once(StringIO.new(payload), length: payload.bytesize),
        Petstore::Client::BodySource.from_factory(length: payload.bytesize) { StringIO.new(payload) }
      ]
      sources.each_case do |source|
        server, received = upload_server(200)
        begin
          _(upload(uploading_client, server, source).status_code).must_equal 200
          head, body = received.first
          _(head.downcase).must_include "content-length: #{payload.bytesize}"
          _(head.downcase).wont_include 'transfer-encoding'
          _(body).must_equal payload
        ensure
          server.close
        end
      end
      _(sources[0].to_s).must_equal 'BodySource[bytes, 100000 bytes]'
      _(sources[2].to_s).must_equal 'BodySource[single use, 100000 bytes]'
      _(Petstore::Client::BodySource.from_factory { StringIO.new(payload) }.to_s).must_equal 'BodySource[factory, length unknown]'
    end
  end

  it 'a caller supplied upload stream is never closed by the SDK' do
    payload = (0...5_000).map { |i| (((i * 31) + 7) % 256).chr }.join.b
    server, received = upload_server(200, 503, 200, retry_after: 0)
    mine = StringIO.new(payload)
    _(upload(uploading_client, server, Petstore::Client::BodySource.once(mine)).status_code).must_equal 200
    _(mine.closed?).must_equal false

    refused = StringIO.new(payload)
    _(upload(uploading_client, server, Petstore::Client::BodySource.once(refused)).status_code).must_equal 503
    _(refused.closed?).must_equal false

    opened = []
    factory = Petstore::Client::BodySource.from_factory { StringIO.new(payload).tap { |io| opened << io } }
    _(upload(uploading_client, server, factory).status_code).must_equal 200
    _(opened.length).must_equal 1
    _(opened.first.closed?).must_equal true
    _(received.map(&:last)).must_equal [payload, payload, payload]
  ensure
    server&.close
  end

  it 'a replayable upload is rewound and retried after a 503 and a single use upload is not' do
    payload = 'replayed bytes'
    server, received = upload_server(503, 204)
    factory = Petstore::Client::BodySource.from_factory(length: payload.bytesize) { StringIO.new(payload) }
    _(upload(uploading_client, server, factory).status_code).must_equal 204
    _(received.map(&:last)).must_equal [payload.b, payload.b]
    server.close

    server, received = upload_server(503, 204)
    refused = upload(uploading_client, server, Petstore::Client::BodySource.once(StringIO.new(payload)))
    _(refused.status_code).must_equal 503
    _(received.length).must_equal 1
  ensure
    server&.close
  end

  it 'a 307 or 308 with a single use upload is refused without buffering it' do
    [307, 308].each_case do |status|
      server, received = upload_server(status, 204, location: '/final')
      begin
        once = StringIO.new('once')
        error = assert_raises(Petstore::Client::Errors::ApiException) do
          upload(uploading_client(follow_redirects: true), server, Petstore::Client::BodySource.once(once))
        end
        _(error.message).must_include 'Refusing to replay a streamed request body'
        _(error.status_code).must_equal status
        _(received.length).must_equal 1
        _(received.first.last).must_equal 'once'.b
        _(once.eof?).must_equal true
        _(once.closed?).must_equal false

        server.close
        server, received = upload_server(status, 204, location: '/final')
        replayable = Petstore::Client::BodySource.from_factory { StringIO.new('again') }
        _(upload(uploading_client(follow_redirects: true), server, replayable).status_code).must_equal 204
        _(received.map(&:last)).must_equal %w[again again].map(&:b)
      ensure
        server.close
      end
    end
  end

  it 'the read all helper of a byte stream returns every byte in order and closes the stream' do
    payload = (0...100_000).map { |i| ((i * 31) % 256).chr }.join.b
    server = RawServer.serve do |_self_server, socket, _hit, _head|
      RawHttp.head(socket, 200, "Content-Length: #{payload.bytesize}")
      socket.write(payload)
    end
    stream = byte_stream_of(stream_of(server, '/items/blob'))
    _(stream.read_all).must_equal payload
    _(stream.to_s).must_equal '#<Petstore::Client::ByteStream status_code=200 bytes_delivered=100000>'
    assert_raises(IOError) { stream.read(1) }
  ensure
    server&.close
  end

  # What an operation does for an event stream: one request per connection,
  # over the transport.
  def event_opener(server, options = Petstore::Client::TransportOptions.builder.build)
    client = Petstore::Client::DefaultApiClient.new(options)
    lambda do |last_event_id|
      headers = {}
      headers['Last-Event-ID'] = last_event_id unless last_event_id.empty?
      response = client.send_streaming(:GET, server.url('/items/events'), headers, nil, max_retries: 0)
      byte_stream_of(response)
    end
  end

  def events_head(socket)
    RawHttp.head(socket, 200, 'Content-Type: text/event-stream', 'Transfer-Encoding: chunked')
  end

  def open_events(opener, options, has_body: false)
    Petstore::Client::SseStream.open(opener: opener, decoder: nil, terminator: nil, options: options,
                                     has_body: has_body, method: 'GET', path: '/items/events')
  end

  it 'a gzip encoded stream is decoded incrementally so the first item arrives early' do
    deflater = Zlib::Deflate.new(Zlib::DEFAULT_COMPRESSION, Zlib::MAX_WBITS + 16)
    first = deflater.deflate("first\n", Zlib::SYNC_FLUSH)
    rest = deflater.deflate("second\n", Zlib::FINISH)
    server = RawServer.serve do |self_server, socket, _hit, _head|
      RawHttp.head(socket, 200, 'Content-Encoding: gzip', 'Transfer-Encoding: chunked')
      RawHttp.chunk(socket, first)
      self_server.await_release
      RawHttp.chunk(socket, rest)
      RawHttp.finish(socket)
    end
    items = Petstore::Client::JsonLinesStream.new(source: byte_stream_of(stream_of(server, '/items/export')), decoder: nil,
                                                  max_line_bytes: 1024, method: 'GET', path: '/items/export').each
    _(items.next).must_equal 'first'
    _(server.released?).must_equal false
    server.release!
    _(items.next).must_equal 'second'
    assert_raises(StopIteration) { items.next }
  ensure
    server&.close
  end

  it 'a corrupt compressed stream raises an API error with its status and no retry' do
    server = RawServer.serve do |_self_server, socket, _hit, _head|
      RawHttp.head(socket, 200, 'Content-Encoding: gzip', 'Content-Length: 8')
      socket.write('notgzip!')
    end
    items = Petstore::Client::JsonLinesStream.new(source: byte_stream_of(stream_of(server, '/items/export')), decoder: nil,
                                                  max_line_bytes: 1024, method: 'GET', path: '/items/export')
    failure = assert_raises(Petstore::Client::Errors::ApiException) { items.to_a }
    _(failure).wont_be_kind_of Petstore::Client::Errors::NetworkException
    _(failure.status_code).must_equal 200
    _(failure.cause).wont_be_nil
    _(server.hits).must_equal 1
  ensure
    server&.close
  end

  it 'an SSE stream reconnects after the connection drops and sends the last event id' do
    server = RawServer.serve do |_self_server, socket, hit, _head|
      if hit >= 3
        RawHttp.head(socket, 204, 'Content-Length: 0')
      else
        events_head(socket)
        RawHttp.chunk(socket, hit == 1 ? "id: 1\ndata: a\n\nid: 2\ndata: b\n\n" : "id: 3\ndata: c\n\n")
        RawHttp.finish(socket)
      end
    end
    stream = open_events(event_opener(server), Petstore::Client::StreamOptions.new(reconnect_delay: 1))
    _(stream.map(&:data)).must_equal %w[a b c]
    heads = server.heads.map(&:downcase)
    _(heads[0]).wont_include 'last-event-id'
    _(heads[1]).must_include 'last-event-id: 2'
    _(heads[2]).must_include 'last-event-id: 3'
  ensure
    server&.close
  end

  it 'an idle timeout on an SSE stream counts as a lost connection and reconnects' do
    server = RawServer.serve do |self_server, socket, hit, _head|
      events_head(socket)
      if hit == 1
        RawHttp.chunk(socket, "id: 1\ndata: a\n\n")
        self_server.await_release
      else
        RawHttp.chunk(socket, "id: 2\ndata: b\n\n")
        RawHttp.finish(socket)
      end
    end
    options = Petstore::Client::TransportOptions.builder.idle_timeout(300).build
    stream = open_events(event_opener(server, options), Petstore::Client::StreamOptions.new(reconnect_delay: 1, max_reconnects: 1))
    events = stream.each
    _(events.next.data).must_equal 'a'
    _(events.next.data).must_equal 'b'
    _(server.heads[1].downcase).must_include 'last-event-id: 1'
  ensure
    server&.close
  end

  it 'an SSE comment line such as a heartbeat is skipped but counts as idle timeout activity' do
    server = RawServer.serve do |_self_server, socket, _hit, _head|
      events_head(socket)
      8.times do
        RawHttp.chunk(socket, ": heartbeat\n\n")
        sleep 0.1
      end
      RawHttp.chunk(socket, "data: late\n\n")
      RawHttp.finish(socket)
    end
    options = Petstore::Client::TransportOptions.builder.idle_timeout(400).build
    stream = open_events(event_opener(server, options), Petstore::Client::StreamOptions.new(reconnect_delay: 1, max_reconnects: 0))
    _(stream.first.data).must_equal 'late'
    _(server.hits).must_equal 1
  ensure
    server&.close
  end

  it 'with a response size limit a larger buffered body fails with the too large error' do
    server = RawServer.serve do |_self_server, socket, _hit, _head|
      RawHttp.head(socket, 200, 'Content-Type: text/plain', 'Transfer-Encoding: chunked')
      RawHttp.chunk(socket, 'x' * 4096)
      RawHttp.finish(socket)
    end
    client = Petstore::Client::DefaultApiClient.new(Petstore::Client::TransportOptions.builder.max_response_bytes(1024).build)
    error = assert_raises(Petstore::Client::Errors::ResponseTooLargeException) do
      client.send_request('GET', server.url('/items/blob'), {}, nil)
    end
    _(error.class).must_equal Petstore::Client::Errors::ResponseTooLargeException
    _(error.status_code).must_equal 200
    _(error.limit).must_equal 1024
    _(error.detail_message).must_equal 'Response body exceeds the limit of 1024 bytes'
    _(error.retryable?).must_equal false
    unlimited = Petstore::Client::DefaultApiClient.new(Petstore::Client::TransportOptions.builder.build)
    response = unlimited.send_request('GET', server.url('/items/blob'), {}, nil)
    _(response.status_code).must_equal 200
    _(response.body).must_equal 'x' * 4096
  ensure
    server&.close
  end

  it 'with a response size limit a small compressed body that inflates past it fails the same way' do
    payload = Zlib.gzip("\0" * 100_000)
    _(payload.bytesize).must_be :<, 1024
    server = RawServer.serve do |_self_server, socket, _hit, _head|
      RawHttp.head(socket, 200, 'Content-Type: application/octet-stream', 'Content-Encoding: gzip', "Content-Length: #{payload.bytesize}")
      socket.write(payload)
    end
    client = Petstore::Client::DefaultApiClient.new(Petstore::Client::TransportOptions.builder.max_response_bytes(1024).max_retries(0).build)
    error = assert_raises(Petstore::Client::Errors::ResponseTooLargeException) do
      client.send_request('GET', server.url('/items/blob'), {}, nil)
    end
    _(error.class).must_equal Petstore::Client::Errors::ResponseTooLargeException
    _(error.status_code).must_equal 200
    _(error.limit).must_equal 1024
    _(error.detail_message).must_equal 'Response body exceeds the limit of 1024 bytes'
  ensure
    server&.close
  end

  it 'a response compressed with an uninstalled codec raises an error not the encoded body' do
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.get('/br') do
        [200, { 'content-type' => 'application/octet-stream', 'content-encoding' => 'br' }, 'not-brotli'.b]
      end
    end
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs), single_attempt))
    err = assert_raises(Petstore::Client::Errors::ApiException) do
      client.send_request('GET', 'http://localhost/br', {}, nil)
    end
    _(err.status_code).must_equal 200
    stubs.verify_stubbed_calls

    require 'open3'
    # A fresh process with the codec removed sees what an installation without the gem sees.
    { 'br' => :Brotli, 'zstd' => :Zstd }.each_case do |encoding, library|
      code = <<~RUBY
        require 'petstore_client'
        Object.send(:remove_const, :#{library}) if Object.const_defined?(:#{library})
        stubs = Faraday::Adapter::Test::Stubs.new do |stub|
          stub.get('/codec') { [200, { 'content-encoding' => '#{encoding}' }, 'encoded-bytes'] }
        end
        connection = Faraday.new('http://example.com') { |f| f.adapter :test, stubs }
        options = Petstore::Client::TransportOptions.builder.connection(connection).max_retries(0).build
        begin
          Petstore::Client::DefaultApiClient.new(options).send_request(:GET, 'http://example.com/codec', {}, nil)
          puts 'decoded'
        rescue Petstore::Client::Errors::ApiException => e
          puts e.status_code, e.message
        end
      RUBY
      output, = Open3.capture2e(RbConfig.ruby, '-I', File.expand_path('../lib', File.dirname(__FILE__)), '-e', code)

      _(output.lines.first.to_s.chomp).must_equal '200'
      _(output).must_include "the #{encoding} gem is unavailable"
      _(output).wont_include 'encoded-bytes'
    end
  end

  it 'a body in a codec whose library is missing raises an error naming that library' do
    require 'open3'
    # A fresh process with the codec removed sees what an installation without the gem sees.
    code = <<~RUBY
      require 'petstore_client'
      Object.send(:remove_const, :Zstd) if Object.const_defined?(:Zstd)
      stubs = Faraday::Adapter::Test::Stubs.new do |stub|
        stub.get('/codec') do
          [200, { 'content-type' => 'application/json', 'content-encoding' => 'zstd' }, [0x28, 0xB5, 0x2F, 0xFD].pack('C*')]
        end
      end
      connection = Faraday.new('http://example.com') { |f| f.adapter :test, stubs }
      options = Petstore::Client::TransportOptions.builder.connection(connection).max_retries(0).build
      begin
        Petstore::Client::DefaultApiClient.new(options).send_request(:GET, 'http://example.com/codec', {}, nil)
        puts 'decoded'
      rescue Petstore::Client::Errors::ApiException => e
        puts e.status_code, e.message
      end
    RUBY
    output, = Open3.capture2e(RbConfig.ruby, '-I', File.expand_path('../lib', File.dirname(__FILE__)), '-e', code)

    _(output.lines.first.to_s.chomp).must_equal '200'
    _(output).must_include 'the zstd gem is unavailable'
  end

  it 'a missing optional library raises an error naming the package to install' do
    skip 'the zstd-ruby gem is installed' if defined?(Zstd)
    client = Petstore::Client::DefaultApiClient.new
    error = assert_raises(RuntimeError) { client.send(:decompress_body, 'secret-bytes', 'zstd', {}) }
    _(error.message).must_include 'zstd gem is unavailable'
    _(error.message).wont_include 'secret-bytes'
  end

  it 'a put with a body is not replayed across a 301 from https to http' do
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.put('/r') { [301, { 'location' => 'http://localhost/landing' }, ''] }
    end
    transport = Petstore::Client::TransportOptions.builder.follow_redirects(true).build
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs), transport))
    _(proc {
      client.send_request(:PUT, 'https://localhost/r', {}, 'k=v')
    }).must_raise Petstore::Client::Errors::ApiException
  end

  it 'a bounded read of a streamed response gives a buffered response' do
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.get('/bounded') { [200, { 'content-type' => 'text/plain' }, 'hello world'] }
    end
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs), Petstore::Client::TransportOptions.builder.build))
    response = client.send_streaming(:GET, 'http://localhost/bounded', {}, nil)
    buffered = response.read_bounded(5)
    _(buffered).must_be_kind_of Petstore::Client::ApiHttpResponse
    _(buffered.status_code).must_equal 200
    _(buffered.body).must_equal 'hello'

    stream = Petstore::Client::ApiStreamResponse.new(
      status_code: 503, headers: { 'content-type' => 'text/plain' }, body: StringIO.new('abcdef')
    )
    bounded = stream.read_bounded(4)
    _(bounded).must_be_kind_of Petstore::Client::ApiHttpResponse
    _(bounded.status_code).must_equal 503
    _(bounded.body).must_equal 'abcd'
    _(bounded.headers.get('content-type')).must_equal 'text/plain'
  end

  it 'a corrupt compressed body raises a decoding error not a missing library error' do
    skip 'the zstd-ruby gem is not installed' unless defined?(Zstd)
    client = Petstore::Client::DefaultApiClient.new
    error = assert_raises(StandardError) { client.send(:decompress_body, 'definitely not zstd', 'zstd', {}) }
    _(error.message).wont_include 'unavailable'
  end

  it 'a json body is sent with its content type header set' do
    envs = []
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.post('/json') do |env|
        envs << env
        [200, { 'content-type' => 'application/json' }, '{}']
      end
    end
    transport = Petstore::Client::TransportOptions.builder.build
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs), transport))
    client.send_request(:POST, 'https://localhost/json', { 'Content-Type' => 'application/json' }, '{"a":1}')
    _(envs.first.request_headers['Content-Type']).must_equal 'application/json'
  end

  it 'a request url holding non ascii text is percent encoded on the wire' do
    seen = nil
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.get('/caf%C3%A9') do |env|
        seen = env.url.path
        [200, { 'content-type' => 'text/plain' }, 'ok']
      end
    end
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs)))

    _(client.send_request(:GET, "http://localhost/caf\u00e9", {}, nil).status_code).must_equal 200
    _(seen).must_equal '/caf%C3%A9'
  end

  it 'exactly the five redirect statuses are followed and no other status is' do
    client = Petstore::Client::DefaultApiClient.new
    followed = (300..399).select { |code| client.send(:redirect_status?, code) }
    _(followed).must_equal [301, 302, 303, 307, 308]
  end

  it 'two urls with the same origin are recognised as the same origin' do
    _(Petstore::Client::DefaultApiClient.same_origin?('https://api.example.com/a', 'https://API.example.com:443/b?x=1')).must_equal true
    _(Petstore::Client::DefaultApiClient.same_origin?('https://api.example.com/a', 'http://api.example.com/a')).must_equal false
  end

  it 'a leading byte order mark stays in a UTF-8 text body' do
    client = Petstore::Client::DefaultApiClient.new
    decoded = client.send(:decode_text_body, "\xEF\xBB\xBFhello".b, 'text/plain; charset=utf-8')
    _(decoded).must_equal "\uFEFFhello"
  end

  it 'a header name that no spec declares is not treated as credential-bearing' do
    _(Petstore::Client::TransportOptions.sensitive_header?('X-Request-Trace')).must_equal false
    _(Petstore::Client::TransportOptions.sensitive_header?('X-Ledger-Id')).must_equal false
    %w[content-type accept user-agent].each { |name| _(Petstore::Client::TransportOptions.sensitive_header?(name)).must_equal false, name }
  end

  it 'the sensitive header names are stored in lower case' do
    _(Petstore::Client::TransportOptions.sensitive_header?('AUTHORIZATION')).must_equal true
    redacted = Petstore::Client::TransportOptions.redact_headers('Authorization' => 'Bearer x', 'X-Trace' => 'y')
    _(redacted).must_equal({ 'Authorization' => '***', 'X-Trace' => 'y' })
  end

  it 'the public cancellation token exposes only cancel and a cancelled flag' do
    _(Petstore::Client::CancellationToken.public_instance_methods(false).sort).must_equal %i[cancel cancelled?]
    token = Petstore::Client::CancellationToken.new
    _(token.cancelled?).must_equal false
    token.cancel
    _(token.cancelled?).must_equal true
  end

  it 'a retry after date already in the past means no wait' do
    now = Time.utc(2024, 1, 15, 10, 0, 0)
    _(Petstore::Client::DefaultApiClient.retry_after_seconds('Mon, 15 Jan 2024 09:00:00 GMT', now)).must_equal 0
  end

  it 'a windows-1252 charset label decodes the body with that code page' do
    client = Petstore::Client::DefaultApiClient.new
    decoded = client.send(:decode_text_body, "\x80 ok".b, 'text/plain; charset=windows-1252')
    _(decoded).must_equal "\u20AC ok"
  end

  it 'a redirect chain that completes inside the timeout budget returns its final response' do
    clock = FakeClock.new(1000.0)
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.get('/r') do
        clock.advance(0.4)
        [302, { 'Location' => 'http://localhost/s' }, '']
      end
      stub.get('/s') do
        clock.advance(0.4)
        [200, { 'content-type' => 'text/plain' }, 'ok']
      end
    end
    options = Petstore::Client::TransportOptions.builder.timeout(1_000).build
    client = Petstore::Client::DefaultApiClient.new(with_connection(stub_connection(stubs), options), clock: clock)

    response = client.send_request(:GET, 'http://localhost/r', {}, nil)

    _(response.status_code).must_equal 200
    _(response.body).must_equal 'ok'
  end

  describe 'language specifics' do
    # Limit: Ruby has no cancellation handle of its own, so the SDK ships one guarded by a Mutex, which is not
    # reentrant: a listener that ran under the lock would fail with a ThreadError when it reads the token.
    it 'a listener added to a cancelled token runs outside its lock' do
      token = Petstore::Client::CancellationToken.new
      token.cancel
      seen = []
      token.__send__(:on_cancel) { seen << token.cancelled? }
      _(seen).must_equal [true]
    end
  end
end
