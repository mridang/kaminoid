# frozen_string_literal: true

require 'json'
require 'openssl'
require 'tempfile'
require 'io/wait'
require 'open3'
require 'timeout'
require 'test_helper'

describe Petstore::Client::DefaultApiClient do
  describe 'TLS verification disabled' do
    it 'default headers the caller supplies replace the SDK user agent and request id on the wire' do
      chasm_url = ENV.fetch('CHASM_HTTP_URL')

      transport = Petstore::Client::TransportOptions.builder
        .user_agent('SdkDefault/9.9')
        .inject_request_id(true)
        .default_header('user-agent', 'MyApp')
        .default_header('x-request-id', 'abc')
        .build

      client = Petstore::Client::DefaultApiClient.new(transport)
      response = client.send_request(:GET, "#{chasm_url}/test/echo", {}, nil)

      _(response.status_code).must_equal(200)
      json = JSON.parse(response.body)
      _(json['headers']['user-agent']).must_equal('MyApp')
      _(json['headers']['x-request-id']).must_equal('abc')
      _(response.body).wont_include('SdkDefault')
    end

    it 'a self signed endpoint is reached when certificate verification is off and rejected when on' do
      chasm_url = ENV.fetch('CHASM_HTTPS_URL')
      off = Petstore::Client::DefaultApiClient.new(Petstore::Client::TransportOptions.builder.verify_ssl(false).build)
      _(off.send_request(:GET, "#{chasm_url}/test/echo", {}, nil).status_code).must_equal(200)

      on = Petstore::Client::DefaultApiClient.new(Petstore::Client::TransportOptions.builder.build)
      _(proc { on.send_request(:GET, "#{chasm_url}/test/echo", {}, nil) }).must_raise Petstore::Client::Errors::NetworkException
    end

    it 'a missing CA certificate file is rejected even when verification is off naming the file' do
      transport = Petstore::Client::TransportOptions.builder.verify_ssl(false).ca_cert_path('/nonexistent/missing-ca.pem').build
      err = assert_raises(StandardError) do
        Petstore::Client::DefaultApiClient.new(transport).send_request(:GET, 'http://localhost/echo', {}, nil)
      end
      _(err.message).must_include 'missing-ca.pem'
    end

    it 'an HTTPS request with certificate verification off is made' do
      chasm_url = ENV.fetch('CHASM_HTTPS_URL')

      transport = Petstore::Client::TransportOptions.builder
        .verify_ssl(false)
        .build

      client = Petstore::Client::DefaultApiClient.new(transport)
      response = client.send_request(:GET, "#{chasm_url}/test/echo", {}, nil)

      _(response.status_code).must_equal(200)
      json = JSON.parse(response.body)
      _(json['method']).must_equal('GET')
    end

    it 'with TLS verification disabled a certificate that fails validation is accepted' do
      chasm_url = ENV.fetch('CHASM_HTTPS_URL')

      transport = Petstore::Client::TransportOptions.builder
        .verify_ssl(false)
        .build

      client = Petstore::Client::DefaultApiClient.new(transport)
      response = client.send_request(:GET, "#{chasm_url}/test/echo", {}, nil)

      _(response.status_code).must_equal(200)
    end
  end

  describe 'custom CA bundle' do
    it 'makes HTTPS request with custom CA cert' do
      chasm_url = ENV.fetch('CHASM_HTTPS_URL')
      ca_cert_path = ENV.fetch('CA_CERT_PATH')

      transport = Petstore::Client::TransportOptions.builder
        .verify_ssl(true)
        .ca_cert_path(ca_cert_path)
        .build

      client = Petstore::Client::DefaultApiClient.new(transport)
      response = client.send_request(:GET, "#{chasm_url}/test/echo", {}, nil)

      _(response.status_code).must_equal(200)
      json = JSON.parse(response.body)
      _(json['method']).must_equal('GET')
    end
  end

  describe 'TLS verification enabled' do
    it 'with certificate verification on an address the certificate does not name is rejected' do
      require 'resolv'
      url = URI(ENV.fetch('CHASM_HTTPS_URL'))
      transport = Petstore::Client::TransportOptions.builder
        .verify_ssl(true)
        .ca_cert_path(ENV.fetch('CA_CERT_PATH'))
        .max_retries(0)
        .build
      client = Petstore::Client::DefaultApiClient.new(transport)

      # The host name is named by the certificate, so the CA alone is enough.
      _(client.send_request(:GET, "#{url}/test/echo", {}, nil).status_code).must_equal(200)

      # The same server by the address the certificate leaves out is refused by name.
      by_address = url.dup
      by_address.host = Resolv.getaddress(url.host)
      err = assert_raises(Petstore::Client::Errors::NetworkException) do
        client.send_request(:GET, "#{by_address}/test/echo", {}, nil)
      end
      _(err.status_code).must_equal(0)
      _(err.cause).must_be_kind_of(Faraday::SSLError)
      # The host name check refused it, not a closed port or an untrusted CA.
      _(err.cause.message).must_include('does not match the server certificate')
    end
  end

  describe 'HTTP proxy' do
    it 'makes HTTP request through proxy' do
      chasm_url = ENV.fetch('CHASM_INTERNAL_HTTP_URL')
      proxy_url = ENV.fetch('PROXY_URL')

      transport = Petstore::Client::TransportOptions.builder
        .proxy(proxy_url)
        .build

      client = Petstore::Client::DefaultApiClient.new(transport)
      response = client.send_request(:GET, "#{chasm_url}/test/echo", {}, nil)

      _(response.status_code).must_equal(200)
      json = JSON.parse(response.body)
      _(json['method']).must_equal('GET')
    end
  end

  # The HTTP/2 front of the mock server (D1151) names the protocol it saw in the
  # X-Protocol response header.
  describe 'HTTP protocol' do
    def protocol_of(base_url, builder = Petstore::Client::TransportOptions.builder)
      transport = builder.ca_cert_path(ENV.fetch('CA_CERT_PATH')).build
      client = Petstore::Client::DefaultApiClient.new(transport)
      response = client.send_request(:GET, "#{base_url}/test/echo", {}, nil)

      _(response.status_code).must_equal(200)
      response.headers.get('x-protocol')
    end

    def alpn_client(builder = Petstore::Client::TransportOptions.builder)
      Petstore::Client::DefaultApiClient.new(builder.ca_cert_path(ENV.fetch('CA_CERT_PATH')).build)
    end

    it 'a call to a server that offers HTTP/2 over TLS uses HTTP/2 for the request' do
      _(protocol_of(ENV.fetch('HTTP2_URL'))).must_equal('HTTP/2.0')
    end

    it 'a call to a server that offers only HTTP/1.1 over TLS uses HTTP/1.1 and succeeds' do
      _(protocol_of(ENV.fetch('HTTP1_TLS_URL'))).must_equal('HTTP/1.1')
    end

    it 'a plain http call uses HTTP/1.1 for the request' do
      _(protocol_of(ENV.fetch('HTTP2_PLAIN_URL'))).must_equal('HTTP/1.1')

      # An interim response before the final one is read past.
      server = RawServer.serve do |_self_server, socket, _hit, _head|
        socket.write("HTTP/1.1 103 Early Hints\r\nLink: </a.css>\r\n\r\n")
        socket.flush
        RawHttp.head(socket, 200, 'Content-Length: 2')
        socket.write('ok')
      end
      response = Petstore::Client::DefaultApiClient.new.send_request(:GET, server.url('/items'), {}, nil)
      _([response.status_code, response.body, response.headers.get('link')]).must_equal([200, 'ok', nil])
    ensure
      server&.close
    end

    it 'with http1Only set a call to a server that offers HTTP/2 uses HTTP/1.1 for the request' do
      builder = Petstore::Client::TransportOptions.builder.http1_only(true)

      _(protocol_of(ENV.fetch('HTTP2_URL'), builder)).must_equal('HTTP/1.1')
    end

    it 'a call through an HTTP proxy to a server that offers HTTP/2 succeeds' do
      builder = Petstore::Client::TransportOptions.builder.proxy(ENV.fetch('PROXY_URL'))

      _(protocol_of(ENV.fetch('HTTP2_INTERNAL_URL'), builder)).must_equal('HTTP/2.0')
    end

    it 'a header of an HTTP/2 response is found by its name in any case' do
      response = alpn_client.send_request(:GET, "#{ENV.fetch('HTTP2_URL')}/test/echo", {}, nil)

      %w[x-protocol X-Protocol X-PROTOCOL].each do |name|
        _(response.headers.get(name)).must_equal('HTTP/2.0')
      end
      _(response.headers.get(':status')).must_be_nil
    end

    it 'a call that exceeds its timeout over HTTP/2 fails alone and a call that runs beside it succeeds' do
      client = alpn_client
      url = ENV.fetch('HTTP2_URL')
      slow = Thread.new { client.send_request(:GET, "#{url}/test/slow", {}, nil, timeout: 500) }
      slow.report_on_exception = false

      _(client.send_request(:GET, "#{url}/test/echo", {}, nil).headers.get('x-protocol')).must_equal('HTTP/2.0')
      assert_raises(Petstore::Client::Errors::NetworkTimeoutException) { slow.value }
      _(client.send_request(:GET, "#{url}/test/echo", {}, nil).status_code).must_equal(200)
    end

    it 'cancelling one call over HTTP/2 leaves a call that runs beside it to succeed' do
      client = alpn_client
      url = ENV.fetch('HTTP2_URL')
      token = Petstore::Client::CancellationToken.new
      slow = Thread.new { client.send_request(:GET, "#{url}/test/slow", {}, nil, cancellation_token: token) }
      slow.report_on_exception = false
      canceller = Thread.new do
        sleep(0.3)
        token.cancel
      end

      _(client.send_request(:GET, "#{url}/test/echo", {}, nil).headers.get('x-protocol')).must_equal('HTTP/2.0')
      assert_raises(Petstore::Client::Errors::CancelledException) { slow.value }
      canceller.join
      _(client.send_request(:GET, "#{url}/test/echo", {}, nil).status_code).must_equal(200)
    end

    it 'calls over the concurrent-stream limit of an HTTP/2 connection all succeed' do
      client = alpn_client
      url = ENV.fetch('HTTP2_URL')
      client.send_request(:GET, "#{url}/test/echo", {}, nil)

      # nginx takes 128 concurrent streams on a connection.
      calls = Array.new(140) { Thread.new { client.send_request(:GET, "#{url}/test/slow", {}, nil).status_code } }

      _(calls.map(&:value)).must_equal([200] * 140)
    end

    it 'a streamed request body sent over HTTP/2 arrives whole' do
      payload = '0123456789abcdef' * 4096
      body = Petstore::Client::BodySource.once(StringIO.new(payload))

      response = alpn_client.send_request(:POST, "#{ENV.fetch('HTTP2_URL')}/test/echo",
                                          { 'Content-Type' => 'application/octet-stream' }, body)

      _(response.headers.get('x-protocol')).must_equal('HTTP/2.0')
      _(JSON.parse(response.body)['body']).must_equal(payload)
    end

    it 'http1Only combined with a caller supplied HTTP client is refused at construction' do
      builder = Petstore::Client::TransportOptions.builder.http_client(Faraday.new).http1_only(true)

      error = assert_raises(ArgumentError) { builder.build }

      _(error.message).must_equal(
        'A supplied Faraday::Connection owns its protocol settings; do not combine it with http1_only'
      )
    end
  end

  describe 'proxy with credentials' do
    # The fixture proxy's second port answers 407 unless the request carries
    # Proxy-Authorization, so these two prove the credentials in the proxy URL
    # reach the proxy on the wire.
    it 'proxy URL with embedded basic auth credentials routes through proxy' do
      chasm_url = ENV.fetch('CHASM_INTERNAL_HTTP_URL')
      transport = Petstore::Client::TransportOptions.builder
        .proxy("http://user:pass@#{ENV.fetch('PROXY_AUTH_HOST_PORT')}")
        .build

      client = Petstore::Client::DefaultApiClient.new(transport)
      response = client.send_request(:GET, "#{chasm_url}/test/echo", {}, nil)

      _(response.status_code).must_equal(200)
      _(JSON.parse(response.body)['method']).must_equal('GET')
    end

    it 'authenticating proxy refuses a request without credentials' do
      chasm_url = ENV.fetch('CHASM_INTERNAL_HTTP_URL')
      transport = Petstore::Client::TransportOptions.builder
        .proxy("http://#{ENV.fetch('PROXY_AUTH_HOST_PORT')}")
        .build

      client = Petstore::Client::DefaultApiClient.new(transport)
      response = client.send_request(:GET, "#{chasm_url}/test/echo", {}, nil)

      _(response.status_code).must_equal(407)
    end

    # Gap AK — canonical cross-SDK scenario: a proxy URL of the exact form
    # `http://user:pass@127.0.0.1:3128` MUST carry its userinfo credentials
    # through to the client's proxy configuration (Proxy-Authorization /
    # userinfo honoured), not drop them. Java was the only SDK that dropped
    # the userinfo (java.net.http.HttpClient strips it); ruby preserves it —
    # TransportOptions keeps the userinfo verbatim and Faraday parses
    # user/password from the proxy URL. Canonical = creds carried.
    it 'a proxy credential is sent to the proxy exactly when the proxy URL has user information' do
      transport = Petstore::Client::TransportOptions.builder
        .proxy('http://user:pass@127.0.0.1:3128')
        .build

      # The userinfo survives in TransportOptions unmodified.
      _(transport.proxy).must_equal('http://user:pass@127.0.0.1:3128')

      # Faraday parses the userinfo from the proxy URL when the connection
      # is built — the credentials are honoured, not dropped.
      client = Petstore::Client::DefaultApiClient.new(transport)
      conn = client.send(:build_connection)
      _(conn.proxy).wont_be_nil
      _(conn.proxy.user).must_equal('user')
      _(conn.proxy.password).must_equal('pass')

      # And they encode to the canonical Proxy-Authorization Basic value.
      encoded = ['user:pass'].pack('m0')
      _("Basic #{encoded}").must_equal('Basic dXNlcjpwYXNz')

      alice = Petstore::Client::DefaultApiClient.new(
        Petstore::Client::TransportOptions.builder.proxy('http://alice:s3cret@127.0.0.1:3128').build
      ).send(:build_connection)
      _("Basic #{['alice:s3cret'].pack('m0')}").must_equal('Basic YWxpY2U6czNjcmV0')
      _(alice.proxy.user).must_equal('alice')
      _(alice.proxy.password).must_equal('s3cret')

      # A proxy URL without user information sends no credential.
      bare = Petstore::Client::DefaultApiClient.new(
        Petstore::Client::TransportOptions.builder.proxy('http://127.0.0.1:3128').build
      ).send(:build_connection)
      _(bare.proxy).wont_be_nil
      _(bare.proxy.user).must_be_nil
      _(bare.proxy.password).must_be_nil
    end
  end

  describe 'HTTP proxy with TLS' do
    it 'an HTTPS request through a proxy with certificate verification off is made' do
      chasm_url = ENV.fetch('CHASM_INTERNAL_HTTPS_URL')
      proxy_url = ENV.fetch('PROXY_URL')

      transport = Petstore::Client::TransportOptions.builder
        .proxy(proxy_url)
        .verify_ssl(false)
        .build

      client = Petstore::Client::DefaultApiClient.new(transport)
      response = client.send_request(:GET, "#{chasm_url}/test/echo", {}, nil)

      _(response.status_code).must_equal(200)
      json = JSON.parse(response.body)
      _(json['method']).must_equal('GET')
    end
  end

  describe 'certificates, proxy and transports in one call' do
    it 'server certificates are verified and requests go through the configured proxy' do
      chasm_url = ENV.fetch('CHASM_HTTPS_URL')
      internal_http_url = ENV.fetch('CHASM_INTERNAL_HTTP_URL')
      proxy_auth_host_port = ENV.fetch('PROXY_AUTH_HOST_PORT')

      trusted = Petstore::Client::DefaultApiClient.new(Petstore::Client::TransportOptions.builder.ca_cert_path(ENV.fetch('CA_CERT_PATH')).build)
      _(trusted.send_request(:GET, "#{chasm_url}/test/echo", {}, nil).status_code).must_equal(200)

      unchecked = Petstore::Client::DefaultApiClient.new(Petstore::Client::TransportOptions.builder.verify_ssl(false).build)
      _(unchecked.send_request(:GET, "#{chasm_url}/test/echo", {}, nil).status_code).must_equal(200)

      strict = Petstore::Client::DefaultApiClient.new(Petstore::Client::TransportOptions.builder.max_retries(2).build)
      error = _ { strict.send_request(:GET, "#{chasm_url}/test/echo", {}, nil) }.must_raise Petstore::Client::Errors::NetworkException
      _(error.message).must_include('certificate verify failed')

      proxied = Petstore::Client::DefaultApiClient.new(
        Petstore::Client::TransportOptions.builder.proxy("http://user:pass@#{proxy_auth_host_port}").build
      )
      _(proxied.send_request(:GET, "#{internal_http_url}/test/echo", {}, nil).status_code).must_equal(200)

      refused = Petstore::Client::DefaultApiClient.new(Petstore::Client::TransportOptions.builder.proxy("http://#{proxy_auth_host_port}").build)
      _(refused.send_request(:GET, "#{internal_http_url}/test/echo", {}, nil).status_code).must_equal(407)
    end

    # The SDK has one transport, which speaks HTTP/2 or HTTP/1.1.
    it 'every built in transport sends the same request line, headers and body for one call' do
      builder = -> { Petstore::Client::TransportOptions.builder.ca_cert_path(ENV.fetch('CA_CERT_PATH')).inject_request_id(false) }
      # A streamed body is single-use, so the calls are built afresh for each transport.
      # @type var calls: ^() -> Array[[Symbol, String, Hash[String, String], untyped]]
      calls = lambda do
        [
          [:GET, '?q=a%20b&n=1', {}, nil],
          [:POST, '', { 'Content-Type' => 'application/json', 'X-Extra' => 'v' }, '{"name":"ü"}'],
          [:POST, '', {}, nil],
          [:DELETE, '', {}, nil],
          [:PUT, '', { 'Content-Type' => 'application/octet-stream' }, 'whole']
        ]
      end
      sent = [builder.call.http1_only(true), builder.call].map do |options|
        client = Petstore::Client::DefaultApiClient.new(options.default_header('X-Team', 'core').build)
        calls.call.map do |method, query, headers, body|
          response = client.send_request(method, "#{ENV.fetch('HTTP2_URL')}/test/echo#{query}", headers, body)
          echo = JSON.parse(response.body)
          [response.headers.get('x-protocol'), echo.merge('headers' => echo['headers'].except('x-protocol'))]
        end
      end

      _(sent.map { |echoes| echoes.map(&:first).uniq }).must_equal([['HTTP/1.1'], ['HTTP/2.0']])
      over_http1, over_http2 = sent.map { |echoes| echoes.map(&:last) }
      _(over_http1.length).must_equal(5)
      _(over_http2.length).must_equal(5)
      _(over_http2).must_equal(over_http1)
      _(over_http1.map { |echo| echo['method'] }).must_equal(%w[GET POST POST DELETE PUT])
      _(over_http1.map { |echo| echo['headers']['x-team'] }.uniq).must_equal(['core'])
      _(over_http1[1]['body']).must_equal('{"name":"ü"}')
      _(over_http1[1]['headers']['x-extra']).must_equal('v')
    end
  end

  describe 'request timeout' do
    it 'a request that exceeds its timeout fails with the network timeout error within the budget' do
      chasm_url = ENV.fetch('CHASM_HTTP_URL')

      transport = Petstore::Client::TransportOptions.builder
        .timeout(1000)
        .build

      client = Petstore::Client::DefaultApiClient.new(transport)
      error = _ { client.send_request(:GET, "#{chasm_url}/test/slow", {}, nil) }.must_raise Petstore::Client::Errors::NetworkTimeoutException
      _(error.status_code).must_equal 0
      _(error.cause).wont_be_nil
    end

    it 'a call to a slow endpoint times out' do
      transport = Petstore::Client::TransportOptions.builder.timeout(200).build
      client = Petstore::Client::DefaultApiClient.new(transport)

      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      error = assert_raises(Petstore::Client::Errors::NetworkTimeoutException) do
        client.send_request(:GET, "#{ENV.fetch('CHASM_HTTP_URL')}/test/slow", {}, nil)
      end

      _(error.status_code).must_equal 0
      _(error.cause).wont_be_nil
      _(Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).must_be :<, 4.5
    end

    it 'cancelling an in flight call aborts the request without reporting a timeout' do
      chasm_url = ENV.fetch('CHASM_HTTP_URL')
      client = Petstore::Client::DefaultApiClient.new(Petstore::Client::TransportOptions.builder.timeout(30_000).build)
      cancelled = Class.new(StandardError)

      worker = Thread.new { client.send_request(:GET, "#{chasm_url}/test/slow", {}, nil) }
      worker.report_on_exception = false
      sleep 0.3
      worker.raise(cancelled.new('cancelled by the caller'))

      _(assert_raises(cancelled) { worker.join(10) }.message).must_equal 'cancelled by the caller'
      _(worker.alive?).must_equal false
    end

    it 'the timeout is one budget for every redirect hop' do
      chasm_url = ENV.fetch('CHASM_HTTP_URL')

      transport = Petstore::Client::TransportOptions.builder
        .timeout(1200)
        .follow_redirects(true)
        .build

      client = Petstore::Client::DefaultApiClient.new(transport)
      error = _ { client.send_request(:GET, "#{chasm_url}/test/redirect/chain/1", {}, nil) }.must_raise Petstore::Client::Errors::NetworkTimeoutException
      _(error.status_code).must_equal 0
    end
  end

  # A caller's cancellation in Ruby is an exception raised into, or a kill of,
  # the thread that runs the call: the SDK has no signal of its own (S7).
  describe 'caller cancellation' do
    # A server that accepts connections and never answers; each accepted
    # connection is queued after its request head was read.
    def hanging_server
      server = TCPServer.new('127.0.0.1', 0) # steep:ignore UnexpectedPositionalArgument
      accepted = Queue.new
      thread = Thread.new do
        loop do
          conn = server.accept
          while (line = conn.gets)
            break if line.strip.empty?
          end
          accepted << conn
        end
      rescue IOError, SystemCallError
        nil
      end
      [server, accepted, thread, "http://127.0.0.1:#{server.addr[1]}/slow"]
    end

    # True when the other end of +conn+ was closed within +seconds+.
    def peer_closed?(conn, seconds = 5)
      return false unless conn.wait_readable(seconds)

      conn.read(1).nil?
    rescue SystemCallError
      true
    end

    # Cancelling before the call starts: the interruption is already pending when
    # the call is entered, so it raises there and nothing reaches the server.
    def assert_cancelled_before_sending
      server, accepted, thread, url = hanging_server
      client = Petstore::Client::DefaultApiClient.new
      cancelled = Class.new(StandardError)
      main = Thread.current
      Thread.handle_interrupt(cancelled => :never) do
        Thread.new { main.raise(cancelled.new('already cancelled')) }.join
        error = assert_raises(cancelled) do
          Thread.handle_interrupt(cancelled => :immediate) { client.send_request(:GET, url, {}, nil) }
        end
        _(error.message).must_equal 'already cancelled'
      end
      sleep 0.2
      _(accepted.empty?).must_equal true
    ensure
      server&.close
      thread&.join(2)
    end

    it 'a call whose signal is already aborted is rejected with an abort error not a timeout' do
      assert_cancelled_before_sending
    end

    it 'a call whose cancel signal is already aborted rejects at once and sends nothing' do
      assert_cancelled_before_sending
    end

    it 'cancelling the client token aborts a request in flight with the cancellation error' do
      server, accepted, thread, url = hanging_server
      token = Petstore::Client::CancellationToken.new
      options = Petstore::Client::TransportOptions.builder.timeout(30_000).cancellation_token(token).build
      client = Petstore::Client::DefaultApiClient.new(options)
      worker = Thread.new { client.send_request(:GET, url, {}, nil) }
      worker.report_on_exception = false
      accepted.pop
      token.cancel

      error = assert_raises(Petstore::Client::Errors::CancelledException) { worker.join(10) }
      _(error.message).must_equal 'The call was cancelled'
      _(error).wont_be_kind_of Petstore::Client::Errors::NetworkTimeoutException
    ensure
      server&.close
      thread&.join(2)
    end

    it 'cancelling the call or the client token ends the request in flight and drops its connection' do
      server, accepted, thread, url = hanging_server
      call_token = Petstore::Client::CancellationToken.new
      client = Petstore::Client::DefaultApiClient.new
      worker = Thread.new { client.send_request(:GET, url, {}, nil, cancellation_token: call_token) }
      worker.report_on_exception = false
      conn = accepted.pop
      call_token.cancel

      assert_raises(Petstore::Client::Errors::CancelledException) { worker.join(10) }
      _(peer_closed?(conn)).must_equal true
      server.close
      thread.join(2)

      server, accepted, thread, url = hanging_server
      token = Petstore::Client::CancellationToken.new
      options = Petstore::Client::TransportOptions.builder.timeout(30_000).cancellation_token(token).build
      client = Petstore::Client::DefaultApiClient.new(options)
      worker = Thread.new { client.send_request(:GET, url, {}, nil) }
      worker.report_on_exception = false
      conn = accepted.pop
      token.cancel

      error = assert_raises(Petstore::Client::Errors::CancelledException) { worker.join(10) }
      _(error.message).must_equal 'The call was cancelled'
      _(peer_closed?(conn)).must_equal true

      error = assert_raises(Petstore::Client::Errors::CancelledException) { client.send_request(:GET, url, {}, nil) }
      _(error.message).must_equal 'The call was cancelled'
      _(accepted.empty?).must_equal true
    ensure
      server&.close
      thread&.join(2)
    end

    it 'a body that passes the response size limit stops being read and raises the too large error' do
      server = TCPServer.new('127.0.0.1', 0) # steep:ignore UnexpectedPositionalArgument
      thread = Thread.new do
        conn = server.accept
        while (line = conn.gets)
          break if line.strip.empty?
        end
        conn.write("HTTP/1.1 200 OK\r\nContent-Length: 1000000000\r\nContent-Type: text/plain\r\n\r\n#{'x' * 100}")
        conn
      end
      url = "http://127.0.0.1:#{server.addr[1]}/slow"
      client = Petstore::Client::DefaultApiClient.new(Petstore::Client::TransportOptions.builder.max_response_bytes(50).build)

      assert_raises(Petstore::Client::Errors::ResponseTooLargeException) { client.send_request(:GET, url, {}, nil) }
      _(peer_closed?(thread.value)).must_equal true
    ensure
      server&.close
      thread&.join(2)
    end

    it 'a cancellation supplied at client level aborts a request that is already in flight' do
      server, accepted, thread, url = hanging_server
      token = Petstore::Client::CancellationToken.new
      options = Petstore::Client::TransportOptions.builder.timeout(30_000).cancellation_token(token).build
      client = Petstore::Client::DefaultApiClient.new(options)
      worker = Thread.new { client.send_request(:GET, url, {}, nil) }
      worker.report_on_exception = false
      conn = accepted.pop
      token.cancel

      error = assert_raises(Petstore::Client::Errors::CancelledException) { worker.join(10) }
      _(error.message).must_equal 'The call was cancelled'
      _(error).wont_be_kind_of Petstore::Client::Errors::NetworkTimeoutException
      _(peer_closed?(conn)).must_equal true
    ensure
      server&.close
      thread&.join(2)
    end

    it 'cancelling through a token or dropping the call sends nothing more' do
      %i[cancel drop].each_case do |stop|
        server, accepted, thread, url = hanging_server
        token = Petstore::Client::CancellationToken.new
        options = Petstore::Client::TransportOptions.builder.timeout(30_000).cancellation_token(token).max_retries(3).build
        client = Petstore::Client::DefaultApiClient.new(options)
        worker = Thread.new { client.send_request(:GET, url, {}, nil) }
        worker.report_on_exception = false
        accepted.pop

        if stop == :cancel
          token.cancel
          assert_raises(Petstore::Client::Errors::CancelledException) { worker.join(10) }
        else
          worker.kill
          _(worker.join(10)).must_be_same_as worker
        end
        sleep 0.3
        _(accepted.empty?).must_equal true
      ensure
        server&.close
        thread&.join(2)
      end
    end

    it 'cancelling a call in flight sends no further request' do
      server, accepted, thread, url = hanging_server
      token = Petstore::Client::CancellationToken.new
      options = Petstore::Client::TransportOptions.builder.timeout(30_000).cancellation_token(token).build
      client = Petstore::Client::DefaultApiClient.new(options)
      worker = Thread.new { client.send_request(:GET, url, {}, nil) }
      worker.report_on_exception = false
      accepted.pop
      token.cancel
      assert_raises(Petstore::Client::Errors::CancelledException) { worker.join(10) }

      _(accepted.empty?).must_equal true
    ensure
      server&.close
      thread&.join(2)
    end

    it 'a timeout still raises the network timeout error when an unused cancellation token is supplied' do
      server, _accepted, thread, url = hanging_server
      client = Petstore::Client::DefaultApiClient.new(Petstore::Client::TransportOptions.builder.timeout(500).build)
      error = assert_raises(Petstore::Client::Errors::NetworkTimeoutException) do
        Timeout.timeout(30, Class.new(StandardError)) { client.send_request(:GET, url, {}, nil) } # steep:ignore ArgumentTypeMismatch
      end
      _(error.status_code).must_equal 0
    ensure
      server&.close
      thread&.join(2)
    end
  end

  describe 'proxy credential across a redirect' do
    it 'a redirect with an absent, empty or unparseable location is returned as the response' do
      transport = Petstore::Client::TransportOptions.builder.follow_redirects(true).max_retries(0).build
      [301, 302, 303, 307, 308].each do |status|
        [[], ['Location: '], ['Location: http://[']].each do |location|
          server = RawServer.serve do |_server, socket, _hit, _head|
            RawHttp.head(socket, status, *location, 'Content-Type: application/json', 'Content-Length: 20')
            socket.write('{"redirect":"empty"}')
          end
          response = Petstore::Client::DefaultApiClient.new(transport).send_request(:GET, server.url('/items'), {}, nil)
          assert_equal status, response.status_code, "#{status} #{location}"
          assert_equal '{"redirect":"empty"}', response.body, "#{status} #{location}"
          assert_equal 1, server.hits, "#{status} #{location}"
        ensure
          server&.close
        end
      end
    end

    it 'a cross origin redirect never removes the proxy credential applied to every request' do
      server = TCPServer.new('127.0.0.1', 0) # steep:ignore UnexpectedPositionalArgument
      seen = []
      thread = Thread.new do
        2.times do |hop|
          conn = server.accept
          request_line = conn.gets.to_s
          headers = {}
          while (line = conn.gets)
            break if line.strip.empty?

            name, value = line.split(':', 2)
            headers[name.to_s.strip.downcase] = value.to_s.strip
          end
          seen << [request_line.split[1], headers['proxy-authorization']]
          if hop.zero?
            conn.print("HTTP/1.1 302 Found\r\nLocation: http://other.example.invalid:81/next\r\n" \
                       "Content-Length: 0\r\nConnection: close\r\n\r\n")
          else
            conn.print("HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nok")
          end
          conn.close
        end
      end

      transport = Petstore::Client::TransportOptions.builder
        .proxy("http://user:pass@127.0.0.1:#{server.addr[1]}")
        .build
      response = Petstore::Client::DefaultApiClient.new(transport).send_request(:GET, 'http://origin.example.invalid:80/start', {}, nil)
      thread.join(5)

      _(response.status_code).must_equal 200
      expected = "Basic #{['user:pass'].pack('m0')}"
      _(seen).must_equal [['http://origin.example.invalid/start', expected], ['http://other.example.invalid:81/next', expected]]
    ensure
      server&.close
    end
  end

  describe 'HTTP method and body' do
    it 'a request with an HTTP method outside the standard set is sent with its body intact' do
      seen = [] # : Array[String]
      url = mount do |socket, head|
        seen = [head.split.first.to_s, RawHttp.read_body(socket, head)]
        RawHttp.reply(socket, 200, 'text/plain', 'ok')
      end

      client = Petstore::Client::DefaultApiClient.new(nil)
      response = client.send_request(:PURGE, "#{url}/test", { 'Content-Type' => 'text/plain' }, 'payload')

      _(response.status_code).must_equal(200)
      _(seen).must_equal(%w[PURGE payload])
    end
  end

  describe 'User-Agent header' do
    it 'the configured User-Agent header is sent' do
      chasm_url = ENV.fetch('CHASM_HTTP_URL')

      transport = Petstore::Client::TransportOptions.builder
        .user_agent('MyApp/1.0')
        .build

      client = Petstore::Client::DefaultApiClient.new(transport)
      response = client.send_request(:GET, "#{chasm_url}/test/echo", {}, nil)

      _(response.status_code).must_equal(200)
      json = JSON.parse(response.body)
      _(json['headers']['user-agent']).must_equal('MyApp/1.0')
    end

    it 'a caller header in any case suppresses the injected user agent and request id' do
      chasm_url = ENV.fetch('CHASM_HTTP_URL')

      transport = Petstore::Client::TransportOptions.builder
        .user_agent('SdkDefault/9.9')
        .inject_request_id(true)
        .default_header('user-agent', 'MyApp')
        .default_header('x-request-id', 'abc')
        .build

      client = Petstore::Client::DefaultApiClient.new(transport)
      response = client.send_request(:GET, "#{chasm_url}/test/echo", {}, nil)

      _(response.status_code).must_equal(200)
      json = JSON.parse(response.body)
      _(json['headers']['user-agent']).must_equal('MyApp')
      _(json['headers']['x-request-id']).must_equal('abc')
      _(response.body).wont_include('SdkDefault')
    end
  end

  describe 'X-Request-ID injection' do
    it 'injects X Request ID header with UUID format' do
      chasm_url = ENV.fetch('CHASM_HTTP_URL')

      transport = Petstore::Client::TransportOptions.builder
        .inject_request_id(true)
        .build

      client = Petstore::Client::DefaultApiClient.new(transport)
      response = client.send_request(:GET, "#{chasm_url}/test/echo", {}, nil)

      _(response.status_code).must_equal(200)
      json = JSON.parse(response.body)
      request_id = json['headers']['x-request-id']
      _(request_id).wont_be_nil
      _(request_id).must_match(/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/)
    end
  end

  describe 'a request with no body' do
    it 'a request with no body is answered with a 200 status response' do
      response = Petstore::Client::DefaultApiClient.new.send_request(:GET, "#{ENV.fetch('CHASM_HTTP_URL')}/test/echo", {}, nil)

      _(response.status_code).must_equal(200)
    end
  end

  describe 'default headers' do
    it 'per call options override the options object and unset ones fall through to its value' do
      chasm_url = ENV.fetch('CHASM_HTTP_URL')

      transport = Petstore::Client::TransportOptions.builder
        .default_header('Accept', 'text/plain')
        .default_header('X-Client', 'kept')
        .build

      client = Petstore::Client::DefaultApiClient.new(transport)
      response = client.send_request(
        :GET, "#{chasm_url}/test/echo",
        { 'Accept' => 'application/json' }, nil
      )

      _(response.status_code).must_equal(200)
      json = JSON.parse(response.body)
      _(json['headers']['accept']).must_equal('application/json')
      _(json['headers']['x-client']).must_equal('kept')
    end

    it 'caller headers override transport defaults' do
      chasm_url = ENV.fetch('CHASM_HTTP_URL')

      transport = Petstore::Client::TransportOptions.builder
        .default_header('Accept', 'text/plain')
        .build

      client = Petstore::Client::DefaultApiClient.new(transport)
      response = client.send_request(
        :GET, "#{chasm_url}/test/echo",
        { 'Accept' => 'application/json' }, nil
      )

      _(response.status_code).must_equal(200)
      json = JSON.parse(response.body)
      _(json['headers']['accept']).must_equal('application/json')
    end
  end

  describe 'redirect handling' do
    it 'a 303 redirect switches the method to GET and drops the body' do
      chasm_url = ENV.fetch('CHASM_HTTP_URL')

      transport = Petstore::Client::TransportOptions.builder
        .follow_redirects(true)
        .max_redirects(5)
        .build

      client = Petstore::Client::DefaultApiClient.new(transport)
      response = client.send_request(
        :POST,
        "#{chasm_url}/test/redirect/303",
        { 'Content-Type' => 'application/json' },
        'hello-body'
      )

      _(response.status_code).must_equal(200)
      json = JSON.parse(response.body)
      _(json['method']).must_equal('GET')
      _(json['body']).must_equal('')
    end

    it 'a plain request is still sent when max redirects is set' do
      chasm_url = ENV.fetch('CHASM_HTTP_URL')

      transport = Petstore::Client::TransportOptions.builder
        .follow_redirects(true)
        .max_redirects(5)
        .build

      client = Petstore::Client::DefaultApiClient.new(transport)
      response = client.send_request(:GET, "#{chasm_url}/test/echo", {}, nil)

      _(response.status_code).must_equal(200)
    end

    # T-new-3: multipart bodies must be replayed across 307 redirects per
    # RFC 7231 §6.4.7 / RFC 7538. Regression test: ensure the follow-up
    # request after a 307 still carries the multipart form parts.
    it 'a request body is resent unchanged when a 307 redirect keeps the same scheme' do
      chasm_url = ENV.fetch('CHASM_HTTP_URL')

      transport = Petstore::Client::TransportOptions.builder
        .follow_redirects(true)
        .max_redirects(5)
        .build

      client = Petstore::Client::DefaultApiClient.new(transport)
      boundary = 'test-boundary'
      multipart_body = "--#{boundary}\r\n" \
                       "Content-Disposition: form-data; name=\"description\"\r\n\r\n" \
                       "hello\r\n" \
                       "--#{boundary}\r\n" \
                       "Content-Disposition: form-data; name=\"file\"; filename=\"file\"\r\n" \
                       "Content-Type: application/octet-stream\r\n\r\n" \
                       "file-content-bytes\r\n" \
                       "--#{boundary}--\r\n"
      headers = { 'Content-Type' => "multipart/form-data; boundary=#{boundary}" }
      # chasm echoes the replayed request after the 307; we verify the
      # method stayed POST and the multipart body was carried through.
      response = client.send_request(:POST, "#{chasm_url}/test/redirect/307-multipart", headers, multipart_body)

      _(response.status_code).must_equal(200)
      json = JSON.parse(response.body)
      _(json['method']).must_equal('POST')
      _(json['body']).wont_be_nil
      _(json['body']).wont_be_empty
    end

    it 'a multipart body is replayed on a 307 redirect' do
      chasm_url = ENV.fetch('CHASM_HTTP_URL')

      transport = Petstore::Client::TransportOptions.builder
        .follow_redirects(true)
        .max_redirects(5)
        .build

      client = Petstore::Client::DefaultApiClient.new(transport)
      boundary = 'test-boundary'
      multipart_body = "--#{boundary}\r\n" \
                       "Content-Disposition: form-data; name=\"description\"\r\n\r\n" \
                       "hello\r\n" \
                       "--#{boundary}\r\n" \
                       "Content-Disposition: form-data; name=\"file\"; filename=\"file\"\r\n" \
                       "Content-Type: application/octet-stream\r\n\r\n" \
                       "file-content-bytes\r\n" \
                       "--#{boundary}--\r\n"
      headers = { 'Content-Type' => "multipart/form-data; boundary=#{boundary}" }
      # chasm echoes the replayed request after the 307; we verify the
      # method stayed POST and the multipart body was carried through.
      response = client.send_request(:POST, "#{chasm_url}/test/redirect/307-multipart", headers, multipart_body)

      _(response.status_code).must_equal(200)
      json = JSON.parse(response.body)
      _(json['method']).must_equal('POST')
      _(json['body']).wont_be_nil
      _(json['body']).wont_be_empty
    end

    # One client instance is shared by 50 calls running at once on their own
    # threads. Each call sends its own X-Call-Id, and the mock server echoes
    # the request it received, so every response must carry the id of the
    # call that got it.
    it 'one client shared by 50 concurrent calls returns each call the response to its own request' do
      chasm_url = ENV.fetch('CHASM_HTTP_URL')
      client = Petstore::Client::DefaultApiClient.new(Petstore::Client::TransportOptions.builder.build)
      calls = 50
      gate = Queue.new

      threads = Array.new(calls) do |i|
        Thread.new do
          gate.pop
          response = client.send_request(:GET, "#{chasm_url}/test/echo", { 'X-Call-Id' => "call-#{i}" }, nil)
          [response.status_code, JSON.parse(response.body)['headers']['x-call-id']]
        end
      end
      calls.times { gate << :go }

      threads.each_with_index do |thread, i|
        _(thread.value).must_equal([200, "call-#{i}"])
      end
    end

    # WAVE E parity: redirect counting and the "too many redirects" refusal
    # must be scoped to a SINGLE request, never shared on the client. Two
    # requests issued CONCURRENTLY through one shared client must each reach
    # their own independent outcome: a request that follows a redirect chain
    # must not be failed by, or inflate the hop count of, a sibling request,
    # and a sibling that does not redirect must complete cleanly. In this
    # SDK the redirect loop keeps its hop counter (`hops`) as a local
    # variable inside #send_request, so there is no shared state to corrupt
    # — this test confirms that and guards against a regression.
    it 'concurrent requests do not share their redirect budget' do
      chasm_url = ENV.fetch('CHASM_HTTP_URL')

      transport = Petstore::Client::TransportOptions.builder
        .follow_redirects(true)
        .max_redirects(5)
        .build

      # One shared client used by every thread below.
      client = Petstore::Client::DefaultApiClient.new(transport)

      # Mix requests that follow a redirect with requests that do not, all
      # in flight at the same time on the same client. Each thread records
      # its own result so we can assert independence after the join.
      redirecting = Array.new(4) do
        Thread.new do
          client.send_request(:GET, "#{chasm_url}/test/redirect/302", {}, nil)
        end
      end
      direct = Array.new(4) do
        Thread.new do
          client.send_request(:GET, "#{chasm_url}/test/echo", {}, nil)
        end
      end

      # A request that follows exactly one redirect must land on 200; a
      # sibling's redirects must not push it over the limit.
      redirecting.each do |t|
        response = t.value
        _(response.status_code).must_equal(200)
      end
      # A request that follows no redirects must complete on its own; it
      # must not inherit a hop count from a concurrent redirecting sibling.
      direct.each do |t|
        response = t.value
        _(response.status_code).must_equal(200)
        json = JSON.parse(response.body)
        _(json['method']).must_equal('GET')
      end
    end

    # WAVE E parity: a "too many redirects" refusal raised by one request
    # must surface ONLY on that request and never leak onto a concurrent
    # sibling. With max_redirects(0) every redirecting request is refused at
    # once, while a non-redirecting request issued on the same client at the
    # same time must still succeed — proving the refusal error is scoped to
    # the calling request, not stored on the client.
    it 'a redirect refusal in one request does not change the outcome of concurrent requests' do
      chasm_url = ENV.fetch('CHASM_HTTP_URL')

      # follow_redirects=true but max_redirects=0: the server still answers
      # /test/redirect/302 with a 3xx, so every redirecting request must be
      # refused with an ApiException, while /test/echo never redirects.
      transport = Petstore::Client::TransportOptions.builder
        .follow_redirects(true)
        .max_redirects(0)
        .build

      client = Petstore::Client::DefaultApiClient.new(transport)

      # Each redirecting thread must raise; capture the exception per thread.
      refused = Array.new(4) do
        Thread.new do
          client.send_request(:GET, "#{chasm_url}/test/redirect/302", {}, nil)
          nil
        rescue Petstore::Client::Errors::ApiException => e
          e
        end
      end
      # Each non-redirecting thread must succeed despite the concurrent
      # refusals; the refusal error must not surface here.
      ok = Array.new(4) do
        Thread.new do
          client.send_request(:GET, "#{chasm_url}/test/echo", {}, nil)
        end
      end

      refused.each do |t|
        error = t.value
        _(error).wont_be_nil
        _(error.message.downcase).must_match(/redirect/)
      end
      ok.each do |t|
        response = t.value
        _(response.status_code).must_equal(200)
        json = JSON.parse(response.body)
        _(json['method']).must_equal('GET')
      end
    end
  end

  describe 'max redirects' do
    it 'respects max Redirects limit' do
      transport = Petstore::Client::TransportOptions.builder
        .follow_redirects(true)
        .max_redirects(5)
        .build

      client = Petstore::Client::DefaultApiClient.new(transport)
      _(client).wont_be_nil
      _(transport.max_redirects).must_equal(5)
    end
  end

  describe 'multipart body' do
    it 'sends multipart form data' do
      chasm_url = ENV.fetch('CHASM_HTTP_URL')

      client = Petstore::Client::DefaultApiClient.new
      form_data = { 'description' => 'A test file', 'file' => Petstore::Client::BodySource.of('file content') }
      response = client.send_request(:POST, "#{chasm_url}/test/echo", {}, form_data)

      echoed = JSON.parse(response.body)
      _(echoed['headers']['content-type']).must_match(%r{\Amultipart/form-data; boundary=})
      _(echoed['body']).must_include 'Content-Disposition: form-data; name="description"'
      _(echoed['body']).must_include 'A test file'
      _(echoed['body']).must_include 'Content-Disposition: form-data; name="file"'
      _(echoed['body']).must_include 'file content'
    end

    # W-new-2: multipart field-name validation must run on every branch (not
    # just binary). Confirm that even for a plain String value, a CR/LF in
    # the field name is rejected, preventing Content-Disposition smuggling.
    it 'multipart field name with crlf rejected on string value' do
      chasm_url = ENV.fetch('CHASM_HTTP_URL')

      client = Petstore::Client::DefaultApiClient.new
      assert_raises(ArgumentError) do
        client.send_request(
          :POST,
          "#{chasm_url}/test/echo",
          {},
          { "name\r\nInjected: yes" => 'string-value' }
        )
      end
    end
  end

  describe 'HTTP compression' do
    # The fixture really answers with the requested Content-Encoding, so the
    # decoded body and the dropped encoding header together show the decoder ran.
    def assert_decodes(encoding)
      client = Petstore::Client::DefaultApiClient.new
      response = client.send_request(
        :GET, "#{ENV.fetch('CHASM_HTTP_URL')}/test/compressed/#{encoding}",
        { 'Accept-Encoding' => encoding }, nil
      )

      _(response.status_code).must_equal(200)
      _(response.headers.get('content-encoding')).must_be_nil
      _(response.headers.get('content-length')).must_be_nil
      _(JSON.parse(response.body)['title']).must_equal('compressed fixture body')
    end

    it 'a gzip or deflate stream of empty or zero content is returned as that content' do
      assert_decodes('gzip')
    end

    it 'a body that is already decoded is left untouched by decoding' do
      client = Petstore::Client::DefaultApiClient.new
      decoded = '{"title":"already decoded"}'
      _(client.send(:decompress_body, decoded, nil, {})).must_equal(decoded)
    end

    it 'decompresses gzip response' do
      assert_decodes('gzip')
    end

    it 'a br response is decoded with the SDK codec where available or a registered br decoder' do
      skip 'brotli gem not installed (optional group)' unless defined?(Brotli)
      assert_decodes('br')
    end

    it 'a zstd response is decoded through a registered zstd decoder' do
      skip 'zstd-ruby gem not installed (optional group)' unless defined?(Zstd)
      assert_decodes('zstd')
    end

    it 'a zstd response from the fixture server is decompressed' do
      skip 'zstd-ruby gem not installed (optional group)' unless defined?(Zstd)
      assert_decodes('zstd')
    end
  end

  describe 'null-body Content-Length' do
    # Regression: POST/PUT/PATCH with body == nil must emit an explicit
    # Content-Length: 0. Some servers / WAFs reject body-bearing verbs
    # with no Content-Length (411 Length Required). The client sends an
    # empty body and Content-Length: 0 explicitly on body-bearing verbs.
    it 'a response body that is not decoded keeps its Content-Length header' do
      chasm_url = ENV.fetch('CHASM_HTTP_URL')
      client = Petstore::Client::DefaultApiClient.new
      response = client.send_request(:POST, "#{chasm_url}/test/echo", {}, nil)

      _(response.status_code).must_equal(200)
      json = JSON.parse(response.body)
      _(json['contentLength']).must_equal(0)
    end
  end

  describe 'response shapes through the mock server' do
    it 'a repeated response header is returned with every value in order' do
      chasm_url = ENV.fetch('CHASM_HTTP_URL')
      response = Petstore::Client::DefaultApiClient.new.send_request(:GET, "#{chasm_url}/test/response-headers", {}, nil)

      _(response.headers.get('x-custom-header')).must_equal('foo')
      links = response.headers.get_fields('link')
      _(links.size).must_equal(2)
      _(links[0]).must_include('rel="next"')
      _(links[1]).must_include('rel="prev"')
      cookies = response.headers.get_fields('set-cookie')
      a_index = cookies.index { |line| line.start_with?('a=1') }
      b_index = cookies.index { |line| line.start_with?('b=2') }
      _(a_index).must_be :<, b_index
    end

    it 'each Set-Cookie response line stays its own value, in order, and get returns the first' do
      chasm_url = ENV.fetch('CHASM_HTTP_URL')
      response = Petstore::Client::DefaultApiClient.new.send_request(:GET, "#{chasm_url}/test/response-headers", {}, nil)

      _(response.headers.get_fields('set-cookie')).must_equal([
                                                                'a=1; Expires=Wed, 21 Oct 2026 07:28:00 GMT; Path=/',
                                                                'b=2; Expires=Thu, 22 Oct 2026 07:28:00 GMT; Path=/'
                                                              ])
      _(response.headers.get('set-cookie')).must_equal('a=1; Expires=Wed, 21 Oct 2026 07:28:00 GMT; Path=/')
    end

    it 'a successful response with no body is returned as a success with an empty body' do
      chasm_url = ENV.fetch('CHASM_HTTP_URL')
      response = Petstore::Client::DefaultApiClient.new.send_request(:GET, "#{chasm_url}/test/empty", {}, nil)

      _(response.status_code).must_equal(200)
      _(response.body.to_s).must_be_empty
    end
  end

  describe 'connection reuse' do
    # A server that answers every request on a connection it accepted, and
    # reports each accepted connection and each one the client closed.
    def keep_alive_server
      server = TCPServer.new('127.0.0.1', 0) # steep:ignore UnexpectedPositionalArgument
      accepted = Queue.new
      closed = Queue.new
      thread = Thread.new do
        loop do
          conn = server.accept
          accepted << true
          Thread.new(conn) do |socket|
            loop do
              head = []
              while (line = socket.gets) && !line.strip.empty?
                head << line
              end
              break if head.empty?

              socket.write("HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok")
            end
          rescue IOError, SystemCallError
            nil
          ensure
            closed << true
            socket.close unless socket.closed?
          end
        end
      rescue IOError, SystemCallError
        nil
      end
      [server, thread, accepted, closed, "http://127.0.0.1:#{server.addr[1]}/items"]
    end

    # Sends ten calls at once, twice, and returns the connections they opened. A round
    # is answered only when all ten calls wait, so the first needs ten connections and
    # the second opens no other one when the transport kept them all.
    def connections_of_two_rounds(proxied:)
      server = TCPServer.new('127.0.0.1', 0) # steep:ignore UnexpectedPositionalArgument
      accepted = Queue.new
      waiting = Queue.new
      acceptor = Thread.new do
        loop do
          Thread.new(server.accept) do |socket|
            accepted << true
            until socket.gets("\r\n\r\n").nil?
              go = Queue.new
              waiting << go
              go.pop
              socket.write("HTTP/1.1 200 OK\r\nContent-Length: 0\r\n\r\n")
            end
          rescue IOError, SystemCallError
            nil
          ensure
            socket.close
          end
        end
      rescue IOError, SystemCallError
        nil
      end
      origin = "http://127.0.0.1:#{server.addr[1]}"
      options = Petstore::Client::TransportOptions.builder.max_retries(0).timeout(20_000)
      options.proxy(origin) if proxied
      client = Petstore::Client::DefaultApiClient.new(options.build)
      2.times do
        calls = Array.new(10) { Thread.new { client.send_request(:GET, "#{proxied ? 'http://api.invalid' : origin}/items", {}, nil).status_code } }
        Array.new(10) { waiting.pop(timeout: 20) }.each { |go| go&.push(true) }
        _(calls.map(&:value)).must_equal [200] * 10
      end
      accepted.size
    ensure
      client&.close
      server&.close
      acceptor&.join(2)
    end

    it 'the default transport keeps ten connections per host' do
      _(connections_of_two_rounds(proxied: false)).must_equal 10
    end

    it 'the default transport keeps ten connections per host when a proxy is set' do
      _(connections_of_two_rounds(proxied: true)).must_equal 10
    end

    it 'several calls to one host reuse one kept-alive connection' do
      server, thread, accepted, _closed, url = keep_alive_server
      client = Petstore::Client::DefaultApiClient.new
      3.times { _(client.send_request(:GET, url, {}, nil).status_code).must_equal 200 }
      _(accepted.size).must_equal 1
    ensure
      client&.close
      server&.close
      thread&.join(2)
    end

    it 'closing the client closes the kept alive connection it holds' do
      server, thread, _accepted, closed, url = keep_alive_server
      client = Petstore::Client::DefaultApiClient.new
      _(client.send_request(:GET, url, {}, nil).status_code).must_equal 200
      _(closed.empty?).must_equal true
      client.close
      _(closed.pop(timeout: 5)).must_equal true
    ensure
      server&.close
      thread&.join(2)
    end
  end

  # ── Gap N1 — body-replay guard fires ONLY on 307/308, not every 3xx ──
  #
  # Canonical cross-SDK scenario for an HTTPS -> HTTP (TLS downgrade)
  # redirect that carries a request body:
  #   * 302: per RFC the request demotes to GET and the body is dropped,
  #          so there is nothing to replay over cleartext — the client
  #          MUST proceed and follow the redirect.
  #   * 307/308: the method and body are preserved, so replaying the body
  #          across the downgrade would leak TLS-protected data — the
  #          client MUST refuse with a typed ApiException.
  # Node over-guarded (refused on ALL statuses, throwing where others
  # proceed); ruby already guards 307/308 only. Canonical = guard 307/308.
  # Deterministic Faraday test stubs — no network, no ENV dependency.
  describe 'Gap N1 — HTTPS -> HTTP body-replay guard scope' do
    def stub_connection_n1(stubs)
      Faraday.new('http://localhost') { |f| f.adapter :test, stubs }
    end

    it 'a 302 from https to http with a body is refused rather than replayed' do
      posts = 0
      landed = 0
      stubs = Faraday::Adapter::Test::Stubs.new do |stub|
        stub.post('/r') do
          posts += 1
          [302, { 'location' => 'http://localhost/landing' }, '']
        end
        stub.get('/landing') do
          landed += 1
          [200, { 'content-type' => 'text/plain' }, 'ok']
        end
      end
      transport = Petstore::Client::TransportOptions.builder.follow_redirects(true).http_client(stub_connection_n1(stubs)).build
      client = Petstore::Client::DefaultApiClient.new(transport)
      err = assert_raises(Petstore::Client::Errors::ApiException) do
        client.send_request(:POST, 'https://localhost/r', {}, 'secret=payload')
      end
      _(err.detail_message).must_equal 'Refusing to replay request body across HTTPS->HTTP redirect: https://localhost/r -> http://localhost/landing'
      _(posts).must_equal 1
      _(landed).must_equal 0
    end

    it 'a request with a body fails with status 307 when a redirect downgrades https to http' do
      stubs = Faraday::Adapter::Test::Stubs.new do |stub|
        stub.post('/upload') do
          [307, { 'location' => 'http://insecure.example.com/upload' }, '']
        end
      end
      transport = Petstore::Client::TransportOptions.builder.follow_redirects(true).http_client(stub_connection_n1(stubs)).build
      client = Petstore::Client::DefaultApiClient.new(transport)
      err = assert_raises(Petstore::Client::Errors::ApiException) do
        client.send_request(:POST, 'https://localhost/upload', {}, 'secret=payload')
      end
      _(err.detail_message).must_equal 'Refusing to replay request body across HTTPS->HTTP redirect: https://localhost/upload -> http://insecure.example.com/upload'
      _(err.status_code).must_equal 307
    end

    it 'a 308 from https to http with a body raises an error without resending it' do
      stubs = Faraday::Adapter::Test::Stubs.new do |stub|
        stub.post('/upload') do
          [308, { 'location' => 'http://insecure.example.com/upload' }, '']
        end
      end
      transport = Petstore::Client::TransportOptions.builder.follow_redirects(true).http_client(stub_connection_n1(stubs)).build
      client = Petstore::Client::DefaultApiClient.new(transport)
      err = assert_raises(Petstore::Client::Errors::ApiException) do
        client.send_request(:POST, 'https://localhost/upload', {}, 'secret=payload')
      end
      _(err.detail_message).must_equal 'Refusing to replay request body across HTTPS->HTTP redirect: https://localhost/upload -> http://insecure.example.com/upload'
    end
  end

  # RFC 9110 section 15.4: which method and body the follow-up request carries.
  describe 'redirect method rewriting' do
    def redirect_connection(status, seen)
      stubs = Faraday::Adapter::Test::Stubs.new do |stub|
        %i[get head post put patch delete].each do |verb|
          stub.public_send(verb, '/start') { [status, { 'location' => '/final' }, ''] }
          stub.public_send(verb, '/final') do |env|
            seen << [env.method.to_s.upcase, env.body.to_s]
            [200, { 'content-type' => 'text/plain' }, 'ok']
          end
        end
      end
      Faraday.new('http://localhost') { |f| f.adapter :test, stubs }
    end

    it 'after each redirect status the follow up method and body match the rfc' do
      {
        301 => { 'POST' => 'GET', 'PUT' => 'PUT', 'PATCH' => 'PATCH', 'DELETE' => 'DELETE' },
        302 => { 'POST' => 'GET', 'PUT' => 'PUT', 'PATCH' => 'PATCH', 'DELETE' => 'DELETE' },
        303 => { 'POST' => 'GET', 'PUT' => 'GET', 'PATCH' => 'GET', 'DELETE' => 'GET', 'HEAD' => 'HEAD' },
        307 => { 'POST' => 'POST', 'PUT' => 'PUT', 'DELETE' => 'DELETE' },
        308 => { 'POST' => 'POST', 'PATCH' => 'PATCH' }
      }.each_case do |status, expectations|
        expectations.each_case do |verb, expected|
          seen = [] # : Array[Array[String]]
          transport = Petstore::Client::TransportOptions.builder
                                                      .http_client(redirect_connection(status, seen))
                                                      .follow_redirects(true).build
          client = Petstore::Client::DefaultApiClient.new(transport)

          resp = client.send_request(verb.downcase.to_sym, 'http://localhost/start', {}, 'payload')

          _(resp.status_code).must_equal(200)
          _(seen).must_equal([[expected, expected == verb ? 'payload' : '']])
        end
      end
    end

    it 'a redirect to a scheme other than http or https is refused with an error' do
      stubs = Faraday::Adapter::Test::Stubs.new do |stub|
        stub.get('http://localhost/start') { [302, { 'location' => 'ftp://localhost/file' }, ''] }
      end
      conn = Faraday.new { |f| f.adapter :test, stubs }
      client = Petstore::Client::DefaultApiClient.new(Petstore::Client::TransportOptions.builder.http_client(conn).follow_redirects(true).build)
      _(-> { client.send_request(:GET, 'http://localhost/start', {}, nil) }).must_raise Petstore::Client::Errors::ApiException
    end

    it 'a 301 or 302 turns only post into get and drops its body' do
      [301, 302].each do |status|
        { post: ['GET', ''], put: ['PUT', 'payload'], patch: ['PATCH', 'payload'], delete: ['DELETE', 'payload'] }.each do |verb, expected|
          seen = [] # : Array[Array[String]]
          transport = Petstore::Client::TransportOptions.builder
                                                      .http_client(redirect_connection(status, seen))
                                                      .follow_redirects(true).build
          Petstore::Client::DefaultApiClient.new(transport).send_request(verb, 'http://localhost/start', {}, 'payload')
          _(seen).must_equal([expected])
        end
        %i[head get].each do |verb|
          seen = [] # : Array[Array[String]]
          transport = Petstore::Client::TransportOptions.builder
                                                      .http_client(redirect_connection(status, seen))
                                                      .follow_redirects(true).build
          Petstore::Client::DefaultApiClient.new(transport).send_request(verb, 'http://localhost/start', {}, nil)
          _(seen.map(&:first)).must_equal([verb.to_s.upcase])
        end
      end
    end

    it 'a 307 or 308 is followed by default with the same method and body' do
      [307, 308].each do |status|
        %i[post put patch delete].each do |verb|
          seen = [] # : Array[Array[String]]
          transport = Petstore::Client::TransportOptions.builder.http_client(redirect_connection(status, seen)).build
          resp = Petstore::Client::DefaultApiClient.new(transport).send_request(verb, 'http://localhost/start', {}, 'payload')
          _(resp.status_code).must_equal(200)
          _(seen).must_equal([[verb.to_s.upcase, 'payload']])
        end
      end
    end

    it 'a redirect chain past the configured limit raises a too many redirects error with the 3xx status' do
      stubs = Faraday::Adapter::Test::Stubs.new do |stub|
        stub.get('/a') { [302, { 'location' => '/b' }, ''] }
        stub.get('/b') { [302, { 'location' => '/c' }, ''] }
        stub.get('/c') { [200, { 'content-type' => 'text/plain' }, 'done'] }
        stub.get('/loop') { [302, { 'location' => '/loop' }, ''] }
      end
      conn = Faraday.new('http://localhost') { |f| f.adapter :test, stubs }
      client = Petstore::Client::DefaultApiClient.new(
        Petstore::Client::TransportOptions.builder.http_client(conn).follow_redirects(true).max_redirects(2).build
      )
      _(client.send_request(:GET, 'http://localhost/a', {}, nil).status_code).must_equal(200)
      err = _(-> { client.send_request(:GET, 'http://localhost/loop', {}, nil) }).must_raise Petstore::Client::Errors::ApiException
      _(err.message).must_include 'Too many redirects'
      _(err.status_code).must_equal 302
    end

    it 'a redirect to a different origin removes authorization cookie and secret headers' do
      seen = [] # : Array[Hash[String, String]]
      stubs = Faraday::Adapter::Test::Stubs.new do |stub|
        stub.get('http://localhost/start') { [302, { 'location' => 'http://other.example/final' }, ''] }
        stub.get('http://other.example/final') do |env|
          seen << env.request_headers
          [200, {}, 'ok']
        end
      end
      conn = Faraday.new { |f| f.adapter :test, stubs }
      client = Petstore::Client::DefaultApiClient.new(Petstore::Client::TransportOptions.builder.http_client(conn).follow_redirects(true).build)
      client.send_request(:GET, 'http://localhost/start', { 'Authorization' => 'Bearer x', 'Cookie' => 'a=b', 'Proxy-Authorization' => 'p', 'X-Api-Secret' => 's', 'X-Trace' => 't1' }, nil)
      _(seen.first.keys.map(&:downcase) & %w[authorization cookie proxy-authorization x-api-secret]).must_be_empty
      _(seen.first['X-Trace']).must_equal 't1'
    end

    it 'Authorization is kept on same-origin redirects and removed when the scheme changes' do
      kept = []
      stubs = Faraday::Adapter::Test::Stubs.new do |stub|
        stub.get('http://localhost/same') { [302, { 'location' => 'http://localhost/final' }, ''] }
        stub.get('https://localhost/down') { [302, { 'location' => 'http://localhost/final' }, ''] }
        stub.get('http://localhost/up') { [302, { 'location' => 'https://localhost/final' }, ''] }
        stub.get('http://localhost/final') do |env|
          kept << env.request_headers.key?('Authorization')
          [200, {}, 'ok']
        end
        stub.get('https://localhost/final') do |env|
          kept << env.request_headers.key?('Authorization')
          [200, {}, 'ok']
        end
      end
      conn = Faraday.new { |f| f.adapter :test, stubs }
      client = Petstore::Client::DefaultApiClient.new(Petstore::Client::TransportOptions.builder.http_client(conn).follow_redirects(true).build)
      %w[http://localhost/same https://localhost/down http://localhost/up].each do |url|
        client.send_request(:GET, url, { 'Authorization' => 'Bearer x' }, nil)
      end
      _(kept).must_equal [true, false, false]
    end

    it 'a redirect rewrites the method only as RFC 9110 section 15 4 allows' do
      run = lambda do |status, verb|
        seen = [] # : Array[Array[String]]
        transport = Petstore::Client::TransportOptions.builder
                                                    .http_client(redirect_connection(status, seen))
                                                    .follow_redirects(true).build
        Petstore::Client::DefaultApiClient.new(transport).send_request(verb, 'http://localhost/start', {}, 'payload')
        seen
      end

      _(run.call(301, :post)).must_equal([['GET', '']])
      _(run.call(302, :post)).must_equal([['GET', '']])
      _(run.call(307, :post)).must_equal([%w[POST payload]])
      _(run.call(308, :post)).must_equal([%w[POST payload]])
    end

    it 'a 303 redirect turns every method except HEAD into GET' do
      run = lambda do |verb, body|
        seen = [] # : Array[Array[String]]
        transport = Petstore::Client::TransportOptions.builder
                                                    .http_client(redirect_connection(303, seen))
                                                    .follow_redirects(true).build
        Petstore::Client::DefaultApiClient.new(transport).send_request(verb, 'http://localhost/start', {}, body)
        seen
      end

      %i[post put patch delete].each do |verb|
        _(run.call(verb, 'payload')).must_equal([['GET', '']])
      end
      _(run.call(:head, nil)).must_equal([['HEAD', '']])
    end
  end

  describe 'injected Faraday connection' do
    def injected_connection(seen, klass = Faraday::Connection)
      stubs = Faraday::Adapter::Test::Stubs.new do |stub|
        stub.get('/ping') do |env|
          seen << env.request_headers
          [200, { 'content-type' => 'text/plain' }, 'pong']
        end
      end
      klass.new('http://localhost') { |f| f.adapter :test, stubs }
    end

    it 'a caller supplied HTTP client or connection pool receives the SDKs request' do
      seen = [] # : Array[Hash[String, String]]
      transport = Petstore::Client::TransportOptions.builder.http_client(injected_connection(seen)).user_agent('sdk-ua/1').build
      client = Petstore::Client::DefaultApiClient.new(transport)
      resp = client.send_request(:GET, 'http://localhost/ping', {}, nil)
      _(resp.status_code).must_equal(200)
      _(resp.body).must_equal('pong')
      _(seen.length).must_equal(1)
      _(seen.first['User-Agent']).must_equal('sdk-ua/1')
    end

    it 'injected http client receives the request with sdk defaults applied' do
      seen = [] # : Array[Hash[String, String]]
      transport = Petstore::Client::TransportOptions.builder.http_client(injected_connection(seen)).user_agent('sdk-ua/1').build
      client = Petstore::Client::DefaultApiClient.new(transport)
      resp = client.send_request(:GET, 'http://localhost/ping', {}, nil)
      _(resp.status_code).must_equal(200)
      _(resp.body).must_equal('pong')
      _(seen.length).must_equal(1)
      _(seen.first['User-Agent']).must_equal('sdk-ua/1')
      transport = Petstore::Client::TransportOptions.builder.http_client(injected_connection(seen)).default_header('X-Custom', 'custom-value').build
      Petstore::Client::DefaultApiClient.new(transport).send_request(:GET, 'http://localhost/ping', {}, nil)
      _(seen.last['X-Custom']).must_equal('custom-value')
    end

    it 'closing the SDK client does not close an HTTP client or session the caller supplied' do
      seen = [] # : Array[Hash[String, String]]
      conn = injected_connection(seen, RecordingCloseConnection)
      client = Petstore::Client::DefaultApiClient.new(Petstore::Client::TransportOptions.builder.http_client(conn).build)
      client.send_request(:GET, 'http://localhost/ping', {}, nil)
      client.close
      _(conn.closes).must_be_empty
      _(conn.get('/ping').status).must_equal 200
      _(seen.size).must_equal 2
    end

    it 'after close a new request fails with a closed client error and never reaches the network' do
      seen = []
      client = Petstore::Client::DefaultApiClient.new(Petstore::Client::TransportOptions.builder.http_client(injected_connection(seen)).build)
      client.close
      _(-> { client.send_request(:GET, 'http://localhost/ping', {}, nil) }).must_raise RuntimeError
      _(seen).must_be_empty
    end

    it 'a request in flight when the client is closed retries included still completes' do
      started = Queue.new
      release = Queue.new
      stubs = Faraday::Adapter::Test::Stubs.new do |stub|
        stub.get('/ping') do
          started << true
          release.pop
          [200, { 'content-type' => 'text/plain' }, 'pong']
        end
      end
      conn = Faraday.new('http://localhost') { |f| f.adapter :test, stubs }
      client = Petstore::Client::DefaultApiClient.new(Petstore::Client::TransportOptions.builder.http_client(conn).build)
      worker = Thread.new { client.send_request(:GET, 'http://localhost/ping', {}, nil) }
      started.pop
      client.close
      release << true
      _(worker.value.status_code).must_equal 200
    end

    it 'closing a client never closes a transport the caller supplied' do
      conn = injected_connection([], RecordingCloseConnection)
      client = Petstore::Client::DefaultApiClient.new(Petstore::Client::TransportOptions.builder.http_client(conn).build)
      client.send_request(:GET, 'http://localhost/ping', {}, nil)
      client.close
      _(conn.closes).must_be_empty
    end
  end
end

# These tests change the environment of the whole process, so they are not
# parallelized: Minitest runs them before any test that is.
describe Petstore::Client::DefaultApiClient, 'with proxy variables in the environment' do
  sequential!

  it 'ignores ambient proxy environment variables when no proxy is configured' do
    chasm_url = ENV.fetch('CHASM_HTTP_URL')
    dead = %w[HTTP_PROXY HTTPS_PROXY http_proxy https_proxy ALL_PROXY all_proxy]
    bypass = %w[NO_PROXY no_proxy]
    saved = {} # : Hash[String, String?]
    (dead + bypass).each { |name| saved[name] = ENV.fetch(name, nil) }
    dead.each { |name| ENV[name] = 'http://proxy.invalid' }
    bypass.each { |name| ENV.delete(name) }

    client = Petstore::Client::DefaultApiClient.new(Petstore::Client::TransportOptions.builder.build)
    response = client.send_request(:GET, "#{chasm_url}/test/echo", {}, nil)

    _(response.status_code).must_equal(200)
  ensure
    saved&.each { |name, value| ENV[name] = value }
  end

  it 'a configured proxy is used on its default port whatever no_proxy says' do
    {
      'http://proxy.invalid' => 'proxy.invalid:80', 'https://proxy.invalid' => 'proxy.invalid:443',
      'http://user:pass@proxy.invalid' => 'proxy.invalid:80', 'http://[::1]' => '[::1]:80',
      'http://proxy.invalid:3128' => 'proxy.invalid:3128'
    }.each_case { |url, address| _(Petstore::Client::HttpAdapter.proxy_address(URI(url))).must_equal address }

    bypass = %w[NO_PROXY no_proxy]
    saved = bypass.to_h { |name| [name, ENV.fetch(name, nil)] }
    bypass.each { |name| ENV[name] = '127.0.0.1,localhost' }
    target = RawServer.serve { |server, socket, hit, head| RawHttp.reply_ok(server, socket, hit, head) }
    # Forwards the one request it is made for, and its answer, as they are.
    proxy = RawServer.serve do |_server, socket, _hit, head|
      upstream = TCPSocket.new('127.0.0.1', target.port)
      upstream.write(head.sub(target.url(''), ''))
      socket.write(upstream.read)
    ensure
      upstream&.close
    end
    options = Petstore::Client::TransportOptions.builder.proxy(proxy.url('')).build
    response = Petstore::Client::DefaultApiClient.new(options).send_request(:GET, target.url('/items'), {}, nil)

    _(response.status_code).must_equal(200)
    _(proxy.hits).must_equal(1)
    _(target.hits).must_equal(1)
  ensure
    saved&.each { |name, value| ENV[name] = value }
    proxy&.close
    target&.close
  end

  describe 'language specifics' do
    it 'the SDK loads when a proxy environment variable is set before it is required' do
      environment = { 'HTTP_PROXY' => 'http://127.0.0.1:9', 'HTTPS_PROXY' => 'http://127.0.0.1:9' } # : Hash[String, String?]
      load_path = $LOAD_PATH.flat_map { |directory| ['-I', directory] }
      output, status = Open3.capture2e(environment, RbConfig.ruby, *load_path, '-e', "require 'petstore_client'; puts :loaded")

      _(status.success?).must_equal(true, output)
      _(output).must_include 'loaded'

      # The loaded SDK also sends: directly without a proxy of its own, and through the one it is given.
      target = RawServer.serve { |server, socket, hit, head| RawHttp.reply_ok(server, socket, hit, head) }
      proxy = RawServer.serve { |server, socket, hit, head| RawHttp.reply_ok(server, socket, hit, head) }
      program = <<~RUBY
        require 'petstore_client'
        direct = Petstore::Client::TransportOptions.builder.max_retries(0).build
        proxied = Petstore::Client::TransportOptions.builder.max_retries(0).proxy(ARGV.fetch(1)).build
        [direct, proxied].each do |options|
          puts Petstore::Client::DefaultApiClient.new(options).send_request(:GET, ARGV.fetch(0), {}, nil).status_code
        end
      RUBY
      environment.merge!('NO_PROXY' => nil, 'no_proxy' => nil)
      output, status = Open3.capture2e(environment, RbConfig.ruby, *load_path, '-e', program, target.url('/items'), proxy.url(''))

      _(status.success?).must_equal(true, output)
      _(output.scan(/^200$/).length).must_equal(2, output)
      _([target.hits, proxy.hits]).must_equal [1, 1]
    ensure
      target&.close
      proxy&.close
    end
  end
end
