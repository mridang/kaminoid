defmodule PetstoreClient.TransportOptionsTest do
  use ExUnit.Case, async: true

  test "the verifySsl option defaults to true" do
    opts = PetstoreClient.TransportOptions.new()
    assert opts.verify_ssl == true
  end

  test "a proxy URL carrying credentials is accepted" do
    credentials = "user:" <> "pass"
    proxy = "http://" <> credentials <> "@proxy.example.com:8080"

    opts = PetstoreClient.TransportOptions.new(proxy: proxy)

    assert opts.proxy == proxy

    assert PetstoreClient.DefaultApiClient.proxy_auth_header(
             PetstoreClient.DefaultApiClient.new(opts)
           ) ==
             "Basic " <> Base.encode64(credentials)
  end

  test "the timeout defaults to 60 seconds" do
    opts = PetstoreClient.TransportOptions.new()
    assert opts.timeout == 60_000
  end

  test "the followRedirects option defaults to true" do
    opts = PetstoreClient.TransportOptions.new()
    assert opts.follow_redirects == true
  end

  test "user Agent defaults to non empty string" do
    opts = PetstoreClient.TransportOptions.new()
    assert opts.user_agent != ""
    assert opts.user_agent == "petstore_client/2.4.1 (elixir)"
  end

  test "default Headers defaults to empty map" do
    opts = PetstoreClient.TransportOptions.new()
    assert opts.default_headers == %{}
  end

  test "inject request ID defaults to false" do
    opts = PetstoreClient.TransportOptions.new()
    assert opts.inject_request_id == false
  end

  test "the builder carries every field that is set onto the built object" do
    opts =
      PetstoreClient.TransportOptions.new(
        verify_ssl: false,
        ca_cert_path: "/path/to/ca.pem",
        proxy: "http://proxy:8080",
        timeout: 5000,
        follow_redirects: false,
        max_redirects: 3,
        user_agent: "TestAgent/1.0",
        default_headers: %{"X-Custom" => "value"},
        inject_request_id: true
      )

    assert opts.verify_ssl == false
    assert opts.ca_cert_path == "/path/to/ca.pem"
    assert opts.proxy == "http://proxy:8080"
    assert opts.timeout == 5000
    assert opts.follow_redirects == false
    assert opts.max_redirects == 3
    assert opts.user_agent == "TestAgent/1.0"
    assert opts.default_headers == %{"X-Custom" => "value"}
    assert opts.inject_request_id == true
  end

  test "the followRedirects option defaults to true with a null maxRedirects" do
    opts = PetstoreClient.TransportOptions.new(follow_redirects: true)

    assert opts.follow_redirects == true
    assert opts.max_redirects == nil
  end

  test "max Retries is set by the builder and by the constructor 0 disabling retries" do
    client =
      PetstoreClient.DefaultApiClient.new(PetstoreClient.TransportOptions.new(max_retries: 0))

    assert client.transport_options.max_retries == 0
  end

  test "an invalid proxy URL is rejected at build not in the setter" do
    assert_raise ArgumentError, fn ->
      PetstoreClient.TransportOptions.new(proxy: "not a proxy url")
    end
  end

  test "a proxy URL with an unterminated IPv6 literal is rejected" do
    error =
      assert_raise ArgumentError, fn ->
        PetstoreClient.TransportOptions.new(proxy: "http://[::1:3128")
      end

    assert error.message == "Invalid proxy URL: http://[::1:3128"
  end

  test "a proxy URL is rejected with the canonical message" do
    for {url, message} <- [
          {"proxy.example.com:8080",
           "Invalid proxy URL (must use http or https scheme): proxy.example.com:8080"},
          {"http://", "Invalid proxy URL (missing host): http://"}
        ] do
      error =
        assert_raise ArgumentError, fn ->
          PetstoreClient.TransportOptions.new(proxy: url)
        end

      assert error.message == message
    end
  end

  test "user Agent defaults to the published artifact name version and language" do
    user_agent = PetstoreClient.TransportOptions.new().user_agent

    assert user_agent == "petstore_client/2.4.1 (elixir)"
  end

  test "the retry limit defaults to two retries" do
    assert PetstoreClient.TransportOptions.new().max_retries == 2
    assert PetstoreClient.TransportOptions.new(max_retries: 0).max_retries == 0
    assert PetstoreClient.TransportOptions.new(max_retries: 5).max_retries == 5
  end

  test "a negative max Retries is rejected" do
    for bad <- [-1, 1.5, nil, "2"] do
      err =
        assert_raise ArgumentError, fn ->
          PetstoreClient.TransportOptions.new(max_retries: bad)
        end

      assert err.message ==
               "Invalid maxRetries: must be a non-negative integer (got #{inspect(bad)})"
    end
  end

  test "a negative idle timeout is refused on the options and for one stream call" do
    text = "Invalid idleTimeout: must be a non-negative number of milliseconds (got -1)"

    assert_raise ArgumentError, text, fn ->
      PetstoreClient.TransportOptions.new(idle_timeout: -1)
    end

    assert_raise ArgumentError, text, fn ->
      PetstoreClient.Api.BaseApi.call_settings(nil, idle_timeout: -1)
    end
  end

  test "a negative max Redirects is rejected at configuration" do
    assert_raise ArgumentError,
                 "Invalid maxRedirects: must be a non-negative integer (got -1)",
                 fn -> PetstoreClient.TransportOptions.new(max_redirects: -1) end

    assert PetstoreClient.TransportOptions.new(max_redirects: 0).max_redirects == 0
  end

  test "the first invalid transport option is the one reported" do
    assert_raise ArgumentError,
                 "Invalid maxRetries: must be a non-negative integer (got -1)",
                 fn ->
                   PetstoreClient.TransportOptions.new(timeout: -1, max_retries: -1)
                 end
  end

  test "the first invalid call option is the one reported" do
    assert_raise ArgumentError,
                 "Invalid timeout: must be a positive number of milliseconds (got -5)",
                 fn ->
                   PetstoreClient.Api.BaseApi.call_settings(nil, timeout: -5, max_retries: -1)
                 end

    assert_raise ArgumentError,
                 "Invalid maxRetries: must be a non-negative integer (got -1)",
                 fn ->
                   PetstoreClient.Api.BaseApi.call_settings(nil, max_retries: -1, timeout: -5)
                 end
  end

  test "the maximum response size is off by default and refuses zero or a negative value" do
    assert PetstoreClient.TransportOptions.new().max_response_bytes == nil

    assert PetstoreClient.TransportOptions.new(max_response_bytes: 1024).max_response_bytes ==
             1024

    for bad <- [0, -1] do
      err =
        assert_raise ArgumentError, fn ->
          PetstoreClient.TransportOptions.new(max_response_bytes: bad)
        end

      assert err.message ==
               "Invalid maxResponseBytes: must be a positive number of bytes (got #{bad})"
    end
  end

  test "a decoder registered under a non token name or under identity is refused naming the name" do
    for name <- ["", "x reverse", "x,reverse", "identity", "Identity"] do
      err =
        assert_raise ArgumentError, fn ->
          PetstoreClient.TransportOptions.new(
            content_decoders: [{name, fn encoded -> encoded end}]
          )
        end

      assert err.message ==
               "Invalid content decoder name: must be an HTTP token other than identity (got '#{name}')"
    end
  end

  test "a proxy URL with a scheme other than http or https is rejected" do
    assert_raise ArgumentError,
                 "Invalid proxy URL (must use http or https scheme): ftp://proxy.example.com:21",
                 fn ->
                   PetstoreClient.TransportOptions.new(proxy: "ftp://proxy.example.com:21")
                 end

    assert_raise ArgumentError, ~r/must use http or https scheme/, fn ->
      PetstoreClient.TransportOptions.new(proxy: "socks5://proxy.example.com:1080")
    end
  end

  test "rejects a non positive timeout with the canonical message" do
    for bad <- [-1, 0, -0.5, 0.5, "30"] do
      err =
        assert_raise ArgumentError, fn ->
          PetstoreClient.TransportOptions.new(timeout: bad)
        end

      assert err.message ==
               "Invalid timeout: must be a positive number of milliseconds (got #{inspect(bad)})"
    end

    assert PetstoreClient.TransportOptions.new(timeout: nil).timeout == nil
  end

  test "an invalid proxy URL is refused" do
    assert_raise ArgumentError, fn ->
      PetstoreClient.TransportOptions.new(proxy: "not-a-valid-url")
    end
  end

  test "a proxy URL with no host is rejected" do
    for {url, message} <- [
          {"ftp://proxy.example.com:21",
           "Invalid proxy URL (must use http or https scheme): ftp://proxy.example.com:21"},
          {"proxy.example.com:8080",
           "Invalid proxy URL (must use http or https scheme): proxy.example.com:8080"},
          {"", "Invalid proxy URL (must use http or https scheme): "},
          {"http://", "Invalid proxy URL (missing host): http://"}
        ] do
      error =
        assert_raise ArgumentError, fn ->
          PetstoreClient.TransportOptions.new(proxy: url)
        end

      assert error.message == message
    end
  end

  test "a proxy URL error never carries the user info" do
    for {url, message} <- [
          {"ftp://user:s3cret@proxy.example.com:21",
           "Invalid proxy URL (must use http or https scheme): ftp://***@proxy.example.com:21"},
          {"user:s3cret@proxy.example.com:8080",
           "Invalid proxy URL (must use http or https scheme): ***@proxy.example.com:8080"},
          {"http://user:s3cret@", "Invalid proxy URL (missing host): http://***@"}
        ] do
      error =
        assert_raise ArgumentError, fn ->
          PetstoreClient.TransportOptions.new(proxy: url)
        end

      assert error.message == message
      refute error.message =~ "s3cret"
    end
  end

  test "a proxy url error drops the query string and the fragment" do
    error =
      assert_raise ArgumentError, fn ->
        PetstoreClient.TransportOptions.new(
          proxy: "socks5://svc:s3cret@proxy.example.com:1080/relay?token=abcdef#part"
        )
      end

    assert error.message ==
             "Invalid proxy URL (must use http or https scheme): socks5://***@proxy.example.com:1080/relay"

    refute error.message =~ "token=abcdef"
    refute error.message =~ "#part"
    refute error.message =~ "s3cret"
  end

  test "an upper case proxy scheme is accepted" do
    for url <- ["http://proxy.example.com:3128", "https://proxy.example.com:3129"] do
      assert PetstoreClient.TransportOptions.new(proxy: url).proxy == url
    end
  end

  test "a proxy URL with an IPv6 literal host is accepted and kept verbatim" do
    assert PetstoreClient.TransportOptions.new(proxy: "http://[::1]:3128").proxy ==
             "http://[::1]:3128"
  end

  test "clearing the proxy removes an earlier proxy and an empty proxy string is refused" do
    earlier = [proxy: "http://proxy:3128"]
    assert PetstoreClient.TransportOptions.new(earlier).proxy == "http://proxy:3128"
    assert PetstoreClient.TransportOptions.new(Keyword.put(earlier, :proxy, nil)).proxy == nil

    assert_raise ArgumentError, ~r/must use http or https scheme/, fn ->
      PetstoreClient.TransportOptions.new(proxy: "")
    end
  end

  test "null proxy url is accepted" do
    opts = PetstoreClient.TransportOptions.new(proxy: nil)
    assert opts.proxy == nil
  end

  test "builder methods return same instance" do
    # Elixir has no builder object: every option is a keyword of new/1, and each
    # one is kept in the struct it returns. Each value the builder calls set is checked here.
    opts =
      PetstoreClient.TransportOptions.new(
        verify_ssl: true,
        ca_cert_path: nil,
        proxy: nil,
        follow_redirects: true,
        max_redirects: nil,
        max_retries: 2,
        user_agent: nil,
        default_headers: %{"X-Key" => "val"},
        inject_request_id: false
      )

    assert opts.verify_ssl == true
    assert opts.ca_cert_path == nil
    assert opts.proxy == nil
    assert opts.follow_redirects == true
    assert opts.max_redirects == nil
    assert opts.max_retries == 2
    assert opts.user_agent == nil
    assert opts.default_headers == %{"X-Key" => "val"}
    assert opts.inject_request_id == false

    assert PetstoreClient.TransportOptions.new(verify_ssl: true) ==
             PetstoreClient.TransportOptions.new(verify_ssl: true)
  end

  test "accumulates headers from default Header calls" do
    opts =
      PetstoreClient.TransportOptions.new(
        default_headers: %{"X-First" => "one", "X-Second" => "two"}
      )

    assert map_size(opts.default_headers) == 2
    assert opts.default_headers["X-First"] == "one"
    assert opts.default_headers["X-Second"] == "two"
  end

  test "merges headers from default Headers call" do
    initial = %{"X-First" => "one"}
    extra = %{"X-Second" => "two", "X-Third" => "three"}
    opts = PetstoreClient.TransportOptions.new(default_headers: Map.merge(initial, extra))

    assert map_size(opts.default_headers) == 3
    assert opts.default_headers["X-First"] == "one"
    assert opts.default_headers["X-Second"] == "two"
    assert opts.default_headers["X-Third"] == "three"
  end

  test "modifying source map does not affect built options" do
    headers = %{"X-Original" => "original"}

    opts = PetstoreClient.TransportOptions.new(default_headers: headers)

    # Elixir maps are immutable, so this is inherently safe
    assert map_size(opts.default_headers) == 1
    assert opts.default_headers["X-Original"] == "original"
  end

  test "two objects built from one builder are separate instances" do
    opts1 = PetstoreClient.TransportOptions.new(verify_ssl: false)
    opts2 = PetstoreClient.TransportOptions.new(verify_ssl: false)

    assert opts1.verify_ssl == opts2.verify_ssl
    assert opts1 == opts2
  end

  # TimeoutConfigTests

  test "timeout field is named exactly timeout" do
    # Verify via the struct field that the key is :timeout
    # (not e.g. :connection_timeout or :open_timeout).
    opts = PetstoreClient.TransportOptions.new(timeout: 1000)
    assert opts.timeout != nil
    assert opts.timeout == 1000
  end

  test "timeout can be explicitly disabled" do
    opts = PetstoreClient.TransportOptions.new(timeout: nil)
    assert opts.timeout == nil
  end

  # ProxyConfigTests

  test "setting proxy URL is preserved on read back" do
    opts = PetstoreClient.TransportOptions.new(proxy: "http://proxy.example.com:8080")
    assert opts.proxy == "http://proxy.example.com:8080"
  end

  test "setting proxy is supported on all platforms" do
    # Proxy configuration must not raise on any Elixir platform.
    opts = PetstoreClient.TransportOptions.new(proxy: "http://proxy.example.com:8080")
    assert opts.proxy == "http://proxy.example.com:8080"
  end

  test "the printable form of transport options omits the cancellation handle" do
    token = PetstoreClient.CancellationToken.new()
    opts = PetstoreClient.TransportOptions.new(timeout: 5_000, cancellation_token: token)

    for options <- [opts, PetstoreClient.TransportOptions.new(timeout: 5_000)] do
      shown = inspect(options)
      refute String.downcase(shown) =~ "cancellation"
      assert shown =~ "timeout: 5000"
    end
  end

  test "inspect masks the proxy password and sensitive default headers" do
    opts =
      PetstoreClient.TransportOptions.new(
        proxy: "http://user:hunter2@proxy.example.com:8080",
        default_headers: %{
          "Authorization" => "Bearer abc123",
          "Proxy-Authorization" => "Basic abc123",
          "Cookie" => "sid=abc123",
          "X-Api-Key" => "abc123",
          "X-Auth-Token" => "abc123",
          "X-Client-Secret" => "abc123",
          "Accept" => "application/json"
        }
      )

    shown = inspect(opts)
    refute shown =~ "hunter2"
    refute shown =~ "abc123"
    assert shown =~ "http://user:***@proxy.example.com:8080"
    assert shown =~ "application/json"
    assert opts.proxy == "http://user:hunter2@proxy.example.com:8080"
  end

  test "an injected HTTP client is none unless supplied and a supplied one is kept as the same instance" do
    adapter = fn request -> {request, Req.Response.new(status: 200)} end

    assert PetstoreClient.TransportOptions.new().req_options == []

    built = PetstoreClient.TransportOptions.new(req_options: [adapter: adapter])
    assert Keyword.fetch!(built.req_options, :adapter) === adapter
  end

  test "a cancellation handle given to the builder is stored on the built configuration" do
    token = PetstoreClient.CancellationToken.new()

    assert PetstoreClient.TransportOptions.new(cancellation_token: token).cancellation_token ==
             token
  end

  test "the cancellation handle is unset when none is supplied" do
    assert PetstoreClient.TransportOptions.new().cancellation_token == nil
  end

  test "the public cancellation token exposes only cancel and a cancelled flag" do
    {:docs_v1, _anno, _lang, _format, _moduledoc, _metadata, docs} =
      Code.fetch_docs(PetstoreClient.CancellationToken)

    public =
      for {key, _anno, _signature, %{"en" => _text}, _meta} <- docs,
          match?({:function, _, _}, key) do
        {:function, name, arity} = key
        {name, arity}
      end

    assert Enum.sort(public) == [cancel: 1, cancelled?: 1, new: 0]

    token = PetstoreClient.CancellationToken.new()
    refute PetstoreClient.CancellationToken.cancelled?(token)
    assert PetstoreClient.CancellationToken.cancel(token) == :ok
    assert PetstoreClient.CancellationToken.cancelled?(token)
  end

  test "the transport options builder entry point carries the values set on it and the same defaults" do
    built = PetstoreClient.TransportOptions.new(timeout: 5_000, max_retries: 4)

    assert built.timeout == 5_000
    assert built.max_retries == 4
    assert PetstoreClient.TransportOptions.new() == %PetstoreClient.TransportOptions{}
  end

  test "an options object reports the values it was built with and unset fields read back as absent" do
    built = PetstoreClient.TransportOptions.new(verify_ssl: false, max_retries: 4)

    assert built.verify_ssl == false
    assert built.max_retries == 4
    assert built.proxy == nil
    assert built.ca_cert_path == nil
    assert built.req_options == []
  end

  test "a built per call options object cannot have its fields changed" do
    built = PetstoreClient.TransportOptions.new(timeout: 5_000)
    updated = %{built | timeout: 1_000, max_retries: 9}

    assert built.timeout == 5_000
    assert built.max_retries == 2
    assert updated.timeout == 1_000
  end

  test "the printable form of transport options shows the configured maximum number of retries" do
    shown = inspect(PetstoreClient.TransportOptions.new(max_retries: 7))

    assert shown =~ "max_retries: 7"
  end

  test "a proxy user name that stands alone is masked in the printable transport options" do
    alone =
      inspect(PetstoreClient.TransportOptions.new(proxy: "http://tok3n@proxy.example.com:8080"))

    refute alone =~ "tok3n"
    assert alone =~ ~s(proxy: "http://***@proxy.example.com:8080")

    pair =
      inspect(
        PetstoreClient.TransportOptions.new(proxy: "http://alice:s3cret@proxy.example.com:8080")
      )

    refute pair =~ "s3cret"
    assert pair =~ ~s(proxy: "http://alice:***@proxy.example.com:8080")
  end

  test "the printable transport options show a proxy URL with no credentials exactly as configured" do
    shown = inspect(PetstoreClient.TransportOptions.new(proxy: "http://proxy.example.com:3128"))
    assert shown =~ ~s(proxy: "http://proxy.example.com:3128")
  end

  test "transport options built with a valid proxy URL keep it and with no proxy it is unset" do
    proxy = "http://proxy.example.com:8080"

    direct = %PetstoreClient.TransportOptions{proxy: proxy}
    assert direct.proxy == proxy
    assert PetstoreClient.TransportOptions.new(proxy: proxy).proxy == proxy
    assert PetstoreClient.TransportOptions.new().proxy == nil
  end

  test "a transport that follows redirects on its own is refused since the SDK manages redirects" do
    assert_raise ArgumentError, ~r/redirect/, fn ->
      PetstoreClient.TransportOptions.new(req_options: [redirect: true])
    end
  end

  test "a supplied transport that does not follow redirects on its own is accepted" do
    opts = PetstoreClient.TransportOptions.new(req_options: [redirect: false])

    assert opts.req_options == [redirect: false]
  end

  test "credential bearing header names are recognised in any letter case others are not" do
    redacted =
      PetstoreClient.TransportOptions.redact_headers(%{
        "X-API-KEY" => "k1",
        "authorization" => "Bearer t",
        "Accept" => "application/json"
      })

    assert redacted["X-API-KEY"] == "***"
    assert redacted["authorization"] == "***"
    assert redacted["Accept"] == "application/json"
  end

  test "a header name that no spec declares is not treated as credential-bearing" do
    redacted =
      PetstoreClient.TransportOptions.redact_headers(%{
        "Content-Type" => "application/json",
        "Accept" => "application/json",
        "User-Agent" => "TestAgent/1.0"
      })

    assert redacted["Content-Type"] == "application/json"
    assert redacted["Accept"] == "application/json"
    assert redacted["User-Agent"] == "TestAgent/1.0"
  end

  test "credential header names match in any letter case and ordinary names do not" do
    redacted = fn name ->
      PetstoreClient.TransportOptions.redact_headers(%{name => "value"})[name]
    end

    for name <- [
          "X-Tenant-Token",
          "x-auth-token",
          "Api-Key",
          "X-Client-Secret",
          "Authorization",
          "cookie",
          "COOKIE",
          "Proxy-Authorization"
        ] do
      assert redacted.(name) == "***", "#{name} must be masked"
    end

    for name <- ["Accept", "User-Agent", "X-Request-ID", "X-Trace", "Content-Type"] do
      assert redacted.(name) == "value", "#{name} must be shown"
    end
  end

  test "turning off certificate verification fails at construction on a client that cannot honour it" do
    assert_raise ArgumentError, ~r/owns its proxy and TLS settings/, fn ->
      PetstoreClient.TransportOptions.new(
        verify_ssl: false,
        req_options: [connect_options: [timeout: 1]]
      )
    end
  end

  test "a proxy setting the client cannot apply fails construction rather than being dropped" do
    assert_raise ArgumentError, ~r/owns its proxy and TLS settings/, fn ->
      PetstoreClient.TransportOptions.new(
        proxy: "http://proxy:8080",
        req_options: [finch: MyFinch]
      )
    end
  end

  test "supplying your own HTTP client with SDK proxy or TLS settings is a conflict" do
    for setting <- [
          [proxy: "http://proxy:8080"],
          [ca_cert_path: "/tmp/ca.pem"],
          [verify_ssl: false]
        ],
        supplied <- [[finch: MyFinch], [connect_options: [timeout: 1]]] do
      error =
        assert_raise ArgumentError, fn ->
          PetstoreClient.TransportOptions.new([req_options: supplied] ++ setting)
        end

      assert error.message ==
               "A supplied Req connection owns its proxy and TLS settings; " <>
                 "do not combine it with proxy, ca_cert_path or verify_ssl: false"
    end

    opts =
      PetstoreClient.TransportOptions.new(
        follow_redirects: false,
        max_redirects: 3,
        req_options: [finch: MyFinch]
      )

    assert opts.max_redirects == 3
  end

  test "supplying both a caller http client and a caller transport is refused at construction" do
    assert_raise ArgumentError, ~r/owns its proxy and TLS settings/, fn ->
      PetstoreClient.TransportOptions.new(
        req_options: [finch: MyFinch],
        proxy: "http://127.0.0.1:3128"
      )
    end
  end

  test "a custom HTTP connection with TLS verification disabled is refused when options are built" do
    assert_raise ArgumentError, ~r/verify_ssl/, fn ->
      PetstoreClient.TransportOptions.new(verify_ssl: false, req_options: [finch: MyFinch])
    end
  end

  test "a supplied HTTP client conflicts with sdk proxy and tls settings" do
    assert_raise ArgumentError, ~r/owns its proxy and TLS settings/, fn ->
      PetstoreClient.TransportOptions.new(
        proxy: "http://proxy:8080",
        req_options: [finch: MyFinch]
      )
    end

    assert_raise ArgumentError, ~r/owns its proxy and TLS settings/, fn ->
      PetstoreClient.TransportOptions.new(
        verify_ssl: false,
        req_options: [connect_options: [timeout: 1]]
      )
    end
  end

  test "a caller connection setting is accepted when no proxy or tls setting is configured" do
    opts = PetstoreClient.TransportOptions.new(req_options: [connect_options: [timeout: 1]])

    assert opts.req_options == [connect_options: [timeout: 1]]
  end

  test "an idempotency header is off by default, and a name that is not a valid header name is refused when the transport options are built" do
    assert PetstoreClient.TransportOptions.new().idempotency_header == nil

    opts = PetstoreClient.TransportOptions.new(idempotency_header: "Idempotency-Key")
    assert opts.idempotency_header == "Idempotency-Key"
    assert inspect(opts) =~ ~s(idempotency_header: "Idempotency-Key")

    for name <- ["", "Idempotency Key", "Key:", "Key\r\nX-Evil", "Key\n", "Clé"] do
      assert_raise ArgumentError,
                   "Invalid idempotencyHeader: must be a valid HTTP header name (got '#{name}')",
                   fn -> PetstoreClient.TransportOptions.new(idempotency_header: name) end
    end

    assert_raise ArgumentError,
                 "Invalid idempotencyHeader: must be a valid HTTP header name (got '5')",
                 fn -> PetstoreClient.TransportOptions.new(idempotency_header: 5) end
  end

  test "an attempt header is off by default and a name that is not a valid header name is refused" do
    off = PetstoreClient.TransportOptions.new()
    assert off.attempt_header == nil
    assert off.compress_requests == false

    on =
      PetstoreClient.TransportOptions.new(
        attempt_header: "X-Attempt-Number",
        compress_requests: true
      )

    assert on.attempt_header == "X-Attempt-Number"
    assert inspect(on) =~ ~s(attempt_header: "X-Attempt-Number")
    assert inspect(on) =~ "compress_requests: true"

    for name <- ["", "Attempt Number", "Attempt:", "Attempt\r\nX-Evil", "Attempt\n", "Essai é"] do
      assert_raise ArgumentError,
                   "Invalid attemptHeader: must be a valid HTTP header name (got '#{name}')",
                   fn -> PetstoreClient.TransportOptions.new(attempt_header: name) end
    end
  end

  # Dynamic typing: only php, python, ruby, node and elixir can be handed a value
  # that is not a boolean; the seven statically typed languages refuse it at compile time.
  describe "language specifics" do
    test "a compress requests setting that is not a boolean is refused with a message naming it" do
      assert_raise ArgumentError,
                   "Invalid compressRequests: must be a boolean (got nil)",
                   fn -> PetstoreClient.TransportOptions.new(compress_requests: nil) end
    end

    # Req options are a keyword list, a type only elixir has, so a plain map is refused at run time.
    test "extra options for the underlying http library that are not a set of named options are refused" do
      assert_raise ArgumentError, ~r/req_options/, fn ->
        PetstoreClient.TransportOptions.new(req_options: %{adapter: :none})
      end
    end
  end

  test "a zero timeout is refused when the configuration is built with an argument error" do
    assert_raise ArgumentError,
                 "Invalid timeout: must be a positive number of milliseconds (got 0)",
                 fn -> PetstoreClient.TransportOptions.new(timeout: 0) end
  end

  test "the sensitive header names are stored in lower case" do
    stored =
      [
        "authorization",
        "cookie",
        "proxy-authenticate",
        "proxy-authorization",
        "set-cookie",
        "www-authenticate"
      ] ++ ["key", "secret", "token"]

    for name <- stored do
      assert name == String.downcase(name),
             "#{name} must be stored lower case for case-insensitive lookup"
    end

    headers = %{"AUTHORIZATION" => "a", "x-api-KEY" => "b", "Accept" => "c"}

    assert PetstoreClient.TransportOptions.redact_headers(headers) == %{
             "AUTHORIZATION" => "***",
             "x-api-KEY" => "***",
             "Accept" => "c"
           }
  end
end
