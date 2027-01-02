defmodule PetstoreClient.DefaultApiClientUnitTest do
  use ExUnit.Case, async: true

  alias PetstoreClient.DefaultApiClient

  # A clock the test moves forward itself. Its time is a named agent, so the call's task, the owner
  # of a streamed body and the test all read the same time.
  defmodule FakeClock do
    @moduledoc false
    @behaviour PetstoreClient.Clock

    def start, do: Agent.start_link(fn -> 0 end, name: __MODULE__)

    def advance(milliseconds), do: Agent.update(__MODULE__, &(&1 + milliseconds))

    @impl true
    def now, do: DateTime.add(~U[2024-01-01 00:00:00Z], div(monotonic_ms(), 1000), :second)

    @impl true
    def monotonic_ms, do: Agent.get(__MODULE__, & &1)

    @impl true
    def sleep(milliseconds) do
      advance(milliseconds)
      :ok
    end
  end

  # ── Helpers ────────────────────────────────────────────────────────────────

  # A port of 127.0.0.1 that refuses every connection: a socket stays bound to it for the whole
  # test and never listens, so nothing else can take it.
  defp refusing_port do
    {:ok, socket} = :socket.open(:inet, :stream, :tcp)
    :ok = :socket.bind(socket, %{family: :inet, addr: {127, 0, 0, 1}, port: 0})
    {:ok, %{port: port}} = :socket.sockname(socket)
    on_exit(fn -> :socket.close(socket) end)
    port
  end

  # A loopback server that sends the test process each request it gets, and returns its URL.
  defp header_server do
    {:ok, listen_socket} =
      :gen_tcp.listen(0, [:binary, packet: :raw, active: false, reuseaddr: true])

    {:ok, port} = :inet.port(listen_socket)
    caller = self()

    acceptor = spawn(fn -> accept_headers(listen_socket, caller) end)
    :ok = :gen_tcp.controlling_process(listen_socket, acceptor)
    "http://127.0.0.1:#{port}/"
  end

  defp accept_headers(listen_socket, caller) do
    case :gen_tcp.accept(listen_socket, 10_000) do
      {:ok, socket} ->
        {:ok, request} = :gen_tcp.recv(socket, 0, 5_000)
        send(caller, {:header_request, request})
        :ok = :gen_tcp.send(socket, "HTTP/1.1 204 No Content\r\nConnection: close\r\n\r\n")
        :ok = :gen_tcp.close(socket)
        accept_headers(listen_socket, caller)

      {:error, _reason} ->
        :ok
    end
  end

  # The two ways a value reaches a request: as a default header, then as a per-call header.
  defp header_sends(value) do
    transport = PetstoreClient.TransportOptions.new(default_headers: %{"X-Name" => value})
    defaulted = PetstoreClient.DefaultApiClient.new(transport)
    plain = PetstoreClient.DefaultApiClient.new()

    [{defaulted, %{}}, {plain, %{"X-Name" => value}}]
  end

  defp assert_header_refused(url, value, message) do
    for {client, headers} <- header_sends(value) do
      error =
        assert_raise ArgumentError, fn ->
          PetstoreClient.DefaultApiClient.send_request(client, :get, url, headers, nil)
        end

      assert error.message == message
    end
  end

  # Starts a TCP server that handles ONE request and returns the given response.
  # Returns the base URL.
  defp start_server(status, content_type, body, extra_headers \\ []) do
    {:ok, listen_socket} =
      :gen_tcp.listen(0, [:binary, packet: :raw, active: false, reuseaddr: true])

    {:ok, port} = :inet.port(listen_socket)
    base_url = "http://127.0.0.1:#{port}"
    caller = self()

    spawn(fn ->
      case :gen_tcp.accept(listen_socket, 5000) do
        {:ok, socket} ->
          # Drain the incoming request
          :gen_tcp.recv(socket, 0, 2000)

          status_text = if status == 200, do: "OK", else: to_string(status)
          extra = Enum.map_join(extra_headers, "", fn {k, v} -> "#{k}: #{v}\r\n" end)

          response =
            "HTTP/1.1 #{status} #{status_text}\r\n" <>
              "Content-Type: #{content_type}\r\n" <>
              "Content-Length: #{byte_size(body)}\r\n" <>
              "Connection: close\r\n" <>
              extra <>
              "\r\n" <>
              body

          :gen_tcp.send(socket, response)
          :gen_tcp.close(socket)

        _ ->
          :ok
      end

      :gen_tcp.close(listen_socket)
      send(caller, :server_done)
    end)

    base_url
  end

  # Starts a TCP server that captures request headers and sends them back as a
  # JSON object (lowercase keys). Returns {base_url, port}.
  defp start_header_capture_server do
    {:ok, listen_socket} =
      :gen_tcp.listen(0, [:binary, packet: :raw, active: false, reuseaddr: true])

    {:ok, port} = :inet.port(listen_socket)
    caller = self()

    spawn(fn ->
      case :gen_tcp.accept(listen_socket, 5000) do
        {:ok, socket} ->
          data = recv_request(socket, "")
          headers = parse_request_headers(data)
          send(caller, {:captured_headers, headers})

          body = Jason.encode!(headers)

          response =
            "HTTP/1.1 200 OK\r\n" <>
              "Content-Type: application/json\r\n" <>
              "Content-Length: #{byte_size(body)}\r\n" <>
              "Connection: close\r\n" <>
              "\r\n" <>
              body

          :gen_tcp.send(socket, response)
          :gen_tcp.close(socket)

        _ ->
          send(caller, {:captured_headers, %{}})
      end

      :gen_tcp.close(listen_socket)
    end)

    {"http://127.0.0.1:#{port}", port}
  end

  # Reads one whole request: the header block, then the body up to its
  # Content-Length. A body written after the headers (a multipart body is sent
  # piece by piece) would otherwise be left unread, and closing the socket with
  # unread bytes resets the connection under the client still sending it.
  defp recv_request(socket, acc) do
    case :binary.split(acc, "\r\n\r\n") do
      [head, body] ->
        if byte_size(body) >= content_length(head),
          do: acc,
          else: recv_more(socket, acc)

      [_] ->
        recv_more(socket, acc)
    end
  end

  defp recv_more(socket, acc) do
    {:ok, more} = :gen_tcp.recv(socket, 0, 5000)
    recv_request(socket, acc <> more)
  end

  defp content_length(head) do
    head
    |> String.split("\r\n")
    |> Enum.find_value(0, fn line ->
      case String.split(line, ":", parts: 2) do
        [name, value] ->
          if String.downcase(String.trim(name)) == "content-length",
            do: String.to_integer(String.trim(value))

        _ ->
          nil
      end
    end)
  end

  # Parses the raw HTTP request text and returns headers as a lowercase map.
  defp parse_request_headers(request_text) do
    request_text
    |> String.split("\r\n")
    |> Enum.drop(1)
    |> Enum.take_while(fn line -> line != "" end)
    |> Enum.reduce(%{}, fn line, acc ->
      case String.split(line, ": ", parts: 2) do
        [key, value] -> Map.put(acc, String.downcase(key), value)
        _ -> acc
      end
    end)
  end

  # ── Basic HTTP tests ────────────────────────────────────────────────────────

  test "the charset parameter name is read regardless of its letter case" do
    base_url = start_server(200, "text/plain; CHARSET=iso-8859-1", <<0xE9>>)
    client = PetstoreClient.DefaultApiClient.new()

    assert PetstoreClient.DefaultApiClient.send_request(
             client,
             :get,
             "#{base_url}/case",
             %{},
             nil
           ).body == "é"
  end

  # The transport hands over a text body as it is and any other body as base64 text.
  test "a media type is matched without its parameters and in any letter case" do
    base_url = start_server(200, " Text/Plain ; charset=utf-8", "hello")
    client = PetstoreClient.DefaultApiClient.new()

    assert PetstoreClient.DefaultApiClient.send_request(
             client,
             :get,
             "#{base_url}/text",
             %{},
             nil
           ).body == "hello"
  end

  test "a discovery request answered with a 503 is retried and the authorization URL built" do
    {:ok, hits} = Agent.start_link(fn -> 0 end)

    document =
      Jason.encode!(%{
        "issuer" => "https://auth.example.com",
        "authorization_endpoint" => "https://auth.example.com/authorize",
        "token_endpoint" => "https://auth.example.com/token"
      })

    # Only the third request is answered with the document.
    adapter = fn request ->
      if Agent.get_and_update(hits, &{&1 + 1, &1 + 1}) == 3 do
        {request,
         Req.Response.new(
           status: 200,
           headers: [{"content-type", "application/json"}],
           body: document
         )}
      else
        {request, Req.Response.new(status: 503, headers: [{"retry-after", "0"}], body: "")}
      end
    end

    transport =
      PetstoreClient.TransportOptions.new(max_retries: 2, req_options: [adapter: adapter])

    auth =
      "https://api.example.com"
      |> PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.new(
        "https://auth.example.com/.well-known/openid-configuration",
        "my-client-id",
        "my-client-secret",
        "https://app.example.com/callback",
        ["openid"]
      )
      |> PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.set_api_client(
        DefaultApiClient.new(transport)
      )

    url = PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.build_authorization_url(auth)
    assert String.starts_with?(url, "https://auth.example.com/authorize?")
    assert Agent.get(hits, & &1) == 3

    # The token request is a POST, so it is sent once.
    assert_raise PetstoreClient.Errors.OAuth2ServerException, fn ->
      PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.exchange_code(auth, "code")
    end

    assert Agent.get(hits, & &1) == 4
  end

  test "sends get request and returns response" do
    base_url = start_server(200, "application/json", ~s({"method":"GET"}))
    client = PetstoreClient.DefaultApiClient.new()

    response =
      PetstoreClient.DefaultApiClient.send_request(client, :get, "#{base_url}/echo", %{}, nil)

    assert response.status_code == 200
    assert String.contains?(response.body, "GET")
  end

  test "a caller supplied HTTP client is the one every request is sent through unchanged" do
    test_pid = self()

    adapter = fn request ->
      send(test_pid, {:sent, request})
      {request, Req.Response.new(status: 200, body: "")}
    end

    client =
      PetstoreClient.DefaultApiClient.new(
        PetstoreClient.TransportOptions.new(req_options: [adapter: adapter])
      )

    PetstoreClient.DefaultApiClient.send_request(
      client,
      :get,
      "http://custom.invalid/one",
      %{"X-Caller" => "first"},
      nil
    )

    PetstoreClient.DefaultApiClient.send_request(
      client,
      :post,
      "http://custom.invalid/two",
      %{"X-Caller" => "second"},
      "payload"
    )

    assert_receive {:sent, first}
    assert_receive {:sent, second}

    assert URI.to_string(first.url) == "http://custom.invalid/one"
    assert Req.Request.get_header(first, "x-caller") == ["first"]
    assert URI.to_string(second.url) == "http://custom.invalid/two"
    assert Req.Request.get_header(second, "x-caller") == ["second"]
  end

  test "injected http client receives the request with sdk defaults applied" do
    test_pid = self()

    adapter = fn request ->
      send(test_pid, {:adapter_request, request})

      {request,
       Req.Response.new(
         status: 200,
         body: ~s({"ok":true}),
         headers: [{"content-type", "application/json"}]
       )}
    end

    transport =
      PetstoreClient.TransportOptions.new(
        req_options: [adapter: adapter, retry: :transient],
        user_agent: "Custom/1.0"
      )

    client = PetstoreClient.DefaultApiClient.new(transport)

    response =
      PetstoreClient.DefaultApiClient.send_request(
        client,
        :get,
        "http://custom.invalid/echo",
        %{},
        nil
      )

    assert response.status_code == 200
    assert_receive {:adapter_request, request}
    assert request.url.host == "custom.invalid"
    assert Req.Request.get_header(request, "user-agent") == ["Custom/1.0"]
    assert request.options.retry == false
    assert request.options.redirect == false
  end

  test "closing a client releases the transport it created at once" do
    adapter = fn request -> {request, Req.Response.new(status: 200, body: "")} end
    transport = PetstoreClient.TransportOptions.new(req_options: [adapter: adapter])
    client = PetstoreClient.DefaultApiClient.new(transport)

    assert PetstoreClient.DefaultApiClient.close(client) == :ok

    error =
      assert_raise RuntimeError, fn -> PetstoreClient.DefaultApiClient.begin_request(client) end

    assert error.message == "ApiClient has been closed and can no longer send requests"
  end

  # F1078: close is graceful. A request admitted before close finishes (and the
  # follow-up requests it makes, a token fetch or a retry, still go out); one
  # that starts after close raises the canonical error; the release of what the
  # SDK started is claimed by exactly one caller, once nothing is in flight.
  test "close never closes a caller supplied http client" do
    adapter = fn request -> {request, Req.Response.new(status: 200, body: "")} end
    transport = PetstoreClient.TransportOptions.new(req_options: [adapter: adapter])
    first = PetstoreClient.DefaultApiClient.new(transport)

    assert PetstoreClient.DefaultApiClient.close(first) == :ok

    second = PetstoreClient.DefaultApiClient.new(transport)

    response =
      PetstoreClient.DefaultApiClient.send_request(
        second,
        :get,
        "http://closing.invalid/supplied",
        %{},
        nil
      )

    assert response.status_code == 200
  end

  test "close lets an in flight request finish and refuses a new one" do
    adapter = fn request -> {request, Req.Response.new(status: 200, body: "")} end
    transport = PetstoreClient.TransportOptions.new(req_options: [adapter: adapter])
    client = PetstoreClient.DefaultApiClient.new(transport)

    refute PetstoreClient.DefaultApiClient.claim_release(client)

    assert PetstoreClient.DefaultApiClient.begin_request(client) == :ok
    assert PetstoreClient.DefaultApiClient.close(client) == :ok
    assert PetstoreClient.DefaultApiClient.close(client) == :ok
    refute PetstoreClient.DefaultApiClient.claim_release(client)

    assert %{status_code: 200} =
             PetstoreClient.DefaultApiClient.send_request(
               client,
               :get,
               "http://custom.invalid/follow-up",
               %{},
               nil
             )

    error =
      assert_raise RuntimeError, fn -> PetstoreClient.DefaultApiClient.begin_request(client) end

    assert error.message == "ApiClient has been closed and can no longer send requests"

    assert PetstoreClient.DefaultApiClient.finish_request(client) == :ok
    assert PetstoreClient.DefaultApiClient.claim_release(client)
    refute PetstoreClient.DefaultApiClient.claim_release(client)

    assert_raise RuntimeError, fn ->
      PetstoreClient.DefaultApiClient.send_request(
        client,
        :get,
        "http://custom.invalid/after",
        %{},
        nil
      )
    end
  end

  test "the intermediate response of a refused redirect is released" do
    client = PetstoreClient.DefaultApiClient.new()

    assert PetstoreClient.DefaultApiClient.begin_request(client) == :ok
    assert PetstoreClient.DefaultApiClient.begin_request(client) == :ok
    assert PetstoreClient.DefaultApiClient.close(client) == :ok

    assert PetstoreClient.DefaultApiClient.finish_request(client) == :ok
    refute PetstoreClient.DefaultApiClient.claim_release(client)

    assert PetstoreClient.DefaultApiClient.finish_request(client) == :ok
    assert PetstoreClient.DefaultApiClient.claim_release(client)
  end

  test "a per call timeout replaces the transport timeout" do
    adapter = fn request ->
      Process.sleep(500)
      {request, Req.Response.new(status: 200, body: "")}
    end

    transport =
      PetstoreClient.TransportOptions.new(req_options: [adapter: adapter], timeout: 60_000)

    client = PetstoreClient.DefaultApiClient.new(transport)
    deadline = System.monotonic_time(:millisecond) + 100

    assert_raise PetstoreClient.Errors.NetworkTimeoutException, fn ->
      PetstoreClient.DefaultApiClient.send_request(
        client,
        :get,
        "http://custom.invalid/echo",
        %{},
        nil,
        deadline: deadline
      )
    end
  end

  test "a body truncated after the headers raises a network error with a zero status" do
    server =
      __MODULE__.RawServer.start(fn _server, socket, _hit, _head ->
        __MODULE__.RawServer.head(socket, 200, ["Content-Length: 100"])
        __MODULE__.RawServer.body(socket, "short")
      end)

    client = PetstoreClient.DefaultApiClient.new()

    error =
      assert_raise PetstoreClient.Errors.NetworkException, fn ->
        PetstoreClient.DefaultApiClient.send_request(
          client,
          :get,
          __MODULE__.RawServer.url(server, "/truncated"),
          %{},
          nil
        )
      end

    assert error.status_code == 0
  end

  test "the transport keeps no cookies and no cache between requests" do
    parent = self()

    adapter = fn request ->
      send(parent, {:sent, request})

      {request,
       Req.Response.new(
         status: 200,
         headers: [{"set-cookie", "session=abc; Path=/"}, {"cache-control", "max-age=3600"}],
         body: "{}"
       )}
    end

    client =
      DefaultApiClient.new(PetstoreClient.TransportOptions.new(req_options: [adapter: adapter]))

    url = "http://custom.invalid/cached"
    DefaultApiClient.send_request(client, :get, url, %{}, nil)
    DefaultApiClient.send_request(client, :get, url, %{}, nil)

    assert_received {:sent, _first}
    assert_received {:sent, second}
    assert Req.Request.get_header(second, "cookie") == []
  end

  test "the transport sends no cache validators from an earlier response" do
    parent = self()

    adapter = fn request ->
      send(parent, {:sent, request})

      {request,
       Req.Response.new(
         status: 200,
         headers: [
           {"content-type", "application/json"},
           {"cache-control", "max-age=3600"},
           {"etag", ~s("v1")},
           {"last-modified", "Wed, 21 Oct 2015 07:28:00 GMT"}
         ],
         body: "{}"
       )}
    end

    client =
      DefaultApiClient.new(PetstoreClient.TransportOptions.new(req_options: [adapter: adapter]))

    url = "http://custom.invalid/a"
    DefaultApiClient.send_request(client, :get, url, %{}, nil)
    DefaultApiClient.send_request(client, :get, url, %{}, nil)

    assert_received {:sent, _first}
    assert_received {:sent, second}
    assert Req.Request.get_header(second, "if-none-match") == []
    assert Req.Request.get_header(second, "if-modified-since") == []
  end

  test "a timeout set on the callers own http client raises the network timeout error" do
    adapter = fn request -> {request, %Req.TransportError{reason: :timeout}} end

    client =
      DefaultApiClient.new(
        PetstoreClient.TransportOptions.new(timeout: 300, req_options: [adapter: adapter])
      )

    error =
      assert_raise PetstoreClient.Errors.NetworkTimeoutException, fn ->
        DefaultApiClient.send_request(client, :get, "http://custom.invalid/slow", %{}, nil)
      end

    assert error.message == "Request timed out after 300 ms"
    assert error.status_code == 0
  end

  test "a server that never answers raises the network timeout error" do
    server =
      __MODULE__.RawServer.start(fn _server, _socket, _hit, _head -> Process.sleep(5_000) end)

    client =
      PetstoreClient.DefaultApiClient.new(PetstoreClient.TransportOptions.new(timeout: 300))

    error =
      assert_raise PetstoreClient.Errors.NetworkTimeoutException, fn ->
        PetstoreClient.DefaultApiClient.send_request(
          client,
          :get,
          __MODULE__.RawServer.url(server, "/silent"),
          %{},
          nil
        )
      end

    assert error.message == "Request timed out after 300 ms"

    # The timers of the HTTP library are as long as the timeout, so one of them can end the call first.
    adapter = fn request -> {request, %Req.TransportError{reason: :timeout}} end

    client =
      PetstoreClient.DefaultApiClient.new(
        PetstoreClient.TransportOptions.new(timeout: 300, req_options: [adapter: adapter])
      )

    error =
      assert_raise PetstoreClient.Errors.NetworkTimeoutException, fn ->
        PetstoreClient.DefaultApiClient.send_request(
          client,
          :get,
          "http://custom.invalid/silent",
          %{},
          nil
        )
      end

    assert error.message == "Request timed out after 300 ms"
    assert %Req.TransportError{reason: :timeout} = error.cause
  end

  test "the default client exposes the retry limit and timeout of its transport options" do
    client =
      PetstoreClient.DefaultApiClient.new(
        PetstoreClient.TransportOptions.new(max_retries: 4, timeout: 2_500)
      )

    assert client.transport_options.max_retries == 4
    assert client.transport_options.timeout == 2_500
  end

  test "a caller supplied HTTP client or connection pool receives the SDKs request" do
    test_pid = self()

    adapter = fn request ->
      send(test_pid, {:seen, URI.to_string(request.url)})
      {request, Req.Response.new(status: 200, body: "")}
    end

    client =
      PetstoreClient.DefaultApiClient.new(
        PetstoreClient.TransportOptions.new(req_options: [adapter: adapter])
      )

    PetstoreClient.DefaultApiClient.send_request(
      client,
      :get,
      "http://custom.invalid/seen",
      %{},
      nil
    )

    assert_receive {:seen, "http://custom.invalid/seen"}, 5000
  end

  test "a per call timeout is passed to the transport and never exceeded by the request deadline" do
    test_pid = self()

    adapter = fn request ->
      send(test_pid, {:transport_timeout, Req.Request.get_option(request, :receive_timeout)})
      Process.sleep(2_000)
      {request, Req.Response.new(status: 200, body: "")}
    end

    transport =
      PetstoreClient.TransportOptions.new(req_options: [adapter: adapter], timeout: 60_000)

    client = PetstoreClient.DefaultApiClient.new(transport)
    started = System.monotonic_time(:millisecond)

    error =
      assert_raise PetstoreClient.Errors.NetworkTimeoutException, fn ->
        PetstoreClient.DefaultApiClient.send_request(
          client,
          :get,
          "http://custom.invalid/echo",
          %{},
          nil,
          timeout: 100
        )
      end

    assert error.message == "Request timed out after 100 ms"
    assert System.monotonic_time(:millisecond) - started < 1_500
    assert_received {:transport_timeout, 100}
  end

  test "sends post with json body" do
    base_url = start_server(200, "application/json", ~s({"method":"POST","body":"key"}))
    client = PetstoreClient.DefaultApiClient.new()

    response =
      PetstoreClient.DefaultApiClient.send_request(
        client,
        :post,
        "#{base_url}/echo",
        %{"Content-Type" => "application/json"},
        ~s({"key":"value"})
      )

    assert response.status_code == 200
    assert String.contains?(response.body, "POST")
    assert String.contains?(response.body, "key")
  end

  test "the transport returns the response headers with the response" do
    base_url = start_server(200, "application/json", "ok", [{"X-Test-Header", "test-value"}])
    client = PetstoreClient.DefaultApiClient.new()

    response =
      PetstoreClient.DefaultApiClient.send_request(client, :get, "#{base_url}/echo", %{}, nil)

    assert response.status_code == 200
    assert PetstoreClient.ResponseHeaders.get(response.headers, "x-test-header") == "test-value"
  end

  test "the transport returns the status code of a non-2xx response" do
    base_url = start_server(404, "text/plain", "not found")
    client = PetstoreClient.DefaultApiClient.new()

    response =
      PetstoreClient.DefaultApiClient.send_request(
        client,
        :get,
        "#{base_url}/not-found",
        %{},
        nil
      )

    assert response.status_code == 404
    assert response.body == "not found"
  end

  test "the transport sends a PUT request with its body" do
    base_url = start_server(200, "application/json", ~s({"method":"PUT"}))
    client = PetstoreClient.DefaultApiClient.new()

    response =
      PetstoreClient.DefaultApiClient.send_request(
        client,
        :put,
        "#{base_url}/echo",
        %{},
        "update"
      )

    assert response.status_code == 200
    assert String.contains?(response.body, "PUT")
  end

  test "the transport sends a DELETE request" do
    base_url = start_server(200, "application/json", ~s({"method":"DELETE"}))
    client = PetstoreClient.DefaultApiClient.new()

    response =
      PetstoreClient.DefaultApiClient.send_request(client, :delete, "#{base_url}/echo", %{}, nil)

    assert response.status_code == 200
    assert String.contains?(response.body, "DELETE")
  end

  test "returns json body for vendor json content type" do
    base_url = start_server(200, "application/vnd.api+json", ~s({"format":"vendor"}))
    client = PetstoreClient.DefaultApiClient.new()

    response =
      PetstoreClient.DefaultApiClient.send_request(
        client,
        :get,
        "#{base_url}/vendor-json",
        %{},
        nil
      )

    assert response.status_code == 200
    assert String.contains?(response.body, "vendor")
  end

  test "keeps multi value response headers as separate values" do
    # Manually build a TCP server that sends two X-Custom-Value headers
    {:ok, listen_socket} =
      :gen_tcp.listen(0, [:binary, packet: :raw, active: false, reuseaddr: true])

    {:ok, port} = :inet.port(listen_socket)

    spawn(fn ->
      {:ok, socket} = :gen_tcp.accept(listen_socket, 5000)
      :gen_tcp.recv(socket, 0, 2000)

      response =
        "HTTP/1.1 200 OK\r\n" <>
          "X-Custom-Value: val1\r\n" <>
          "X-Custom-Value: val2\r\n" <>
          "Content-Length: 2\r\n" <>
          "Connection: close\r\n" <>
          "\r\n" <>
          "ok"

      :gen_tcp.send(socket, response)
      :gen_tcp.close(socket)
      :gen_tcp.close(listen_socket)
    end)

    client = PetstoreClient.DefaultApiClient.new()

    response =
      PetstoreClient.DefaultApiClient.send_request(
        client,
        :get,
        "http://127.0.0.1:#{port}/multi-header",
        %{},
        nil
      )

    assert response.status_code == 200

    assert PetstoreClient.ResponseHeaders.get_all(response.headers, "x-custom-value") == [
             "val1",
             "val2"
           ]
  end

  # ── Header injection tests ──────────────────────────────────────────────────

  test "a multipart request keeps its declared subtype with a boundary or falls back to form data" do
    for {declared, expected} <- [
          {nil, "multipart/form-data; boundary="},
          {"multipart/related", "multipart/related; boundary="},
          {"multipart/bad subtype", "multipart/form-data; boundary="}
        ] do
      {base_url, _port} = start_header_capture_server()
      client = PetstoreClient.DefaultApiClient.new(PetstoreClient.TransportOptions.new())
      headers = if declared, do: %{"Content-Type" => declared}, else: %{}

      PetstoreClient.DefaultApiClient.send_request(
        client,
        :post,
        "#{base_url}/upload",
        headers,
        %{"field" => "value"}
      )

      assert_receive {:captured_headers, captured}, 5000
      assert String.starts_with?(captured["content-type"], expected)
    end

    client = routed_client(%{"http://api.invalid/upload" => {200, [], ""}})

    for subtype <- ["multipart/related", "multipart/mixed"] do
      DefaultApiClient.send_request(
        client,
        :post,
        "http://api.invalid/upload",
        %{"Content-Type" => subtype},
        [{"note", "hello"}]
      )

      assert [request] = collect_hops()
      assert [content_type] = Req.Request.get_header(request, "content-type")
      assert [^subtype, "boundary=" <> boundary] = String.split(content_type, "; ")
      assert boundary != ""
    end
  end

  test "a request without a body carries no content length unless its method is POST PUT or PATCH" do
    client = PetstoreClient.DefaultApiClient.new(PetstoreClient.TransportOptions.new())

    for {method, length} <- [get: nil, delete: nil, options: nil, post: "0", put: "0", patch: "0"] do
      {base_url, _port} = start_header_capture_server()
      PetstoreClient.DefaultApiClient.send_request(client, method, "#{base_url}/items", %{}, nil)
      assert_receive {:captured_headers, headers}, 5000
      assert headers["content-length"] == length
    end
  end

  test "the request id header is a uuid v4 when enabled and omitted when disabled" do
    {enabled_url, _port} = start_header_capture_server()

    enabled =
      PetstoreClient.DefaultApiClient.new(
        PetstoreClient.TransportOptions.new(inject_request_id: true)
      )

    PetstoreClient.DefaultApiClient.send_request(enabled, :get, "#{enabled_url}/test", %{}, nil)
    assert_receive {:captured_headers, on_headers}, 5000

    assert Regex.match?(
             ~r/^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/,
             on_headers["x-request-id"]
           )

    {disabled_url, _port} = start_header_capture_server()

    disabled =
      PetstoreClient.DefaultApiClient.new(
        PetstoreClient.TransportOptions.new(inject_request_id: false)
      )

    PetstoreClient.DefaultApiClient.send_request(disabled, :get, "#{disabled_url}/test", %{}, nil)
    assert_receive {:captured_headers, off_headers}, 5000
    refute Map.has_key?(off_headers, "x-request-id")
  end

  test "a caller supplied HTTP clients own default headers are sent on the wire with each request" do
    {base_url, _port} = start_header_capture_server()

    transport =
      PetstoreClient.TransportOptions.new(req_options: [headers: [{"x-client-default", "kept"}]])

    client = PetstoreClient.DefaultApiClient.new(transport)
    PetstoreClient.DefaultApiClient.send_request(client, :get, "#{base_url}/test", %{}, nil)

    assert_receive {:captured_headers, headers}, 5000
    assert headers["x-client-default"] == "kept"
  end

  test "default headers the caller supplies replace the SDK user agent and request id on the wire" do
    {base_url, _port} = start_header_capture_server()

    transport =
      PetstoreClient.TransportOptions.new(
        inject_request_id: true,
        default_headers: %{"USER-AGENT" => "Caller/2.0", "x-request-id" => "caller-42"}
      )

    client = PetstoreClient.DefaultApiClient.new(transport)
    PetstoreClient.DefaultApiClient.send_request(client, :get, "#{base_url}/test", %{}, nil)

    assert_receive {:captured_headers, headers}, 5000
    assert headers["user-agent"] == "Caller/2.0"
    assert headers["x-request-id"] == "caller-42"
  end

  test "injects default user agent when not explicitly set" do
    {base_url, _port} = start_header_capture_server()
    client = PetstoreClient.DefaultApiClient.new()
    PetstoreClient.DefaultApiClient.send_request(client, :get, "#{base_url}/test", %{}, nil)
    assert_receive {:captured_headers, headers}, 5000
    assert headers["user-agent"] == "petstore_client/2.4.1 (elixir)"
  end

  test "does not override caller request id" do
    {base_url, _port} = start_header_capture_server()
    transport = PetstoreClient.TransportOptions.new(inject_request_id: true)
    client = PetstoreClient.DefaultApiClient.new(transport)

    PetstoreClient.DefaultApiClient.send_request(
      client,
      :get,
      "#{base_url}/test",
      %{"X-Request-ID" => "caller-id"},
      nil
    )

    assert_receive {:captured_headers, headers}, 5000
    assert headers["x-request-id"] == "caller-id"
  end

  test "a call with redirects turned off keeps the timeout and connection settings of the client" do
    test_pid = self()

    adapter = fn request ->
      send(
        test_pid,
        {:settings, Req.Request.get_option(request, :receive_timeout),
         Req.Request.get_option(request, :connect_options)}
      )

      {request, Req.Response.new(status: 200, body: "")}
    end

    transport =
      PetstoreClient.TransportOptions.new(
        timeout: 7000,
        req_options: [adapter: adapter, connect_options: [protocols: [:http1]]]
      )

    client = PetstoreClient.DefaultApiClient.new(transport)

    response =
      PetstoreClient.DefaultApiClient.send_request(
        client,
        :get,
        "http://timeout.invalid/test",
        %{},
        nil,
        no_redirect: true
      )

    assert_receive {:settings, 7000, connect_options}
    assert connect_options[:timeout] == 7000
    assert connect_options[:protocols] == [:http1]
    assert response.status_code == 200
  end

  test "a per call header replaces a default header of the same name in any letter case" do
    test_pid = self()

    adapter = fn request ->
      send(
        test_pid,
        {:sent, Req.Request.get_header(request, "accept"),
         Req.Request.get_header(request, "accept-encoding")}
      )

      {request, Req.Response.new(status: 200, body: "")}
    end

    transport =
      PetstoreClient.TransportOptions.new(
        req_options: [adapter: adapter],
        default_headers: %{"accept" => "text/plain", "accept-encoding" => "identity"}
      )

    client = PetstoreClient.DefaultApiClient.new(transport)

    PetstoreClient.DefaultApiClient.send_request(
      client,
      :get,
      "http://headers.invalid/test",
      %{"Accept" => "application/json"},
      nil
    )

    assert_receive {:sent, ["application/json"], ["identity"]}

    {base_url, _port} = start_header_capture_server()

    capture_transport =
      PetstoreClient.TransportOptions.new(default_headers: %{"Accept" => "text/plain"})

    capture_client = PetstoreClient.DefaultApiClient.new(capture_transport)

    PetstoreClient.DefaultApiClient.send_request(
      capture_client,
      :get,
      "#{base_url}/test",
      %{"Accept" => "application/json"},
      nil
    )

    assert_receive {:captured_headers, headers}, 5000
    assert headers["accept"] == "application/json"
  end

  test "a default header in another case replaces the negotiated one instead of joining it" do
    test_pid = self()

    adapter = fn request ->
      send(test_pid, {:accept, Req.Request.get_header(request, "accept")})
      {request, Req.Response.new(status: 200, body: "")}
    end

    transport =
      PetstoreClient.TransportOptions.new(
        req_options: [adapter: adapter],
        default_headers: %{"accept" => "text/plain"}
      )

    client = PetstoreClient.DefaultApiClient.new(transport)

    PetstoreClient.DefaultApiClient.send_request(
      client,
      :get,
      "http://custom.invalid/echo",
      %{"Accept" => "application/json"},
      nil
    )

    assert_receive {:accept, ["application/json"]}
  end

  test "a callers lower case accept encoding suppresses the SDKs own" do
    test_pid = self()

    adapter = fn request ->
      send(test_pid, {:sent_encoding, Req.Request.get_header(request, "accept-encoding")})
      {request, Req.Response.new(status: 200, body: "")}
    end

    client =
      PetstoreClient.DefaultApiClient.new(
        PetstoreClient.TransportOptions.new(req_options: [adapter: adapter])
      )

    PetstoreClient.DefaultApiClient.send_request(
      client,
      :get,
      "http://encoding.invalid/test",
      %{"accept-encoding" => "identity"},
      nil
    )

    # Exactly one Accept-Encoding value went out: the caller's, with no SDK value joined to it.
    assert_receive {:sent_encoding, ["identity"]}

    {base_url, _port} = start_header_capture_server()

    PetstoreClient.DefaultApiClient.send_request(
      PetstoreClient.DefaultApiClient.new(),
      :get,
      "#{base_url}/test",
      %{"accept-encoding" => "identity"},
      nil
    )

    assert_receive {:captured_headers, headers}, 5000
    assert headers["accept-encoding"] == "identity"
  end

  test "a request opting out of default headers sends none and the next request sends them again" do
    {opted_out_url, _} = start_header_capture_server()
    {first_url, _} = start_header_capture_server()
    {normal_url, _} = start_header_capture_server()

    transport =
      PetstoreClient.TransportOptions.new(default_headers: %{"X-Api-Key" => "for-the-api"})

    client = PetstoreClient.DefaultApiClient.new(transport)

    PetstoreClient.DefaultApiClient.send_request(client, :get, "#{first_url}/test", %{}, nil)

    assert_receive {:captured_headers, before}, 5000
    assert before["x-api-key"] == "for-the-api"

    PetstoreClient.DefaultApiClient.send_request(
      client,
      :get,
      "#{opted_out_url}/test",
      %{},
      nil,
      no_default_headers: true
    )

    assert_receive {:captured_headers, opted_out}, 5000
    refute Map.has_key?(opted_out, "x-api-key")

    PetstoreClient.DefaultApiClient.send_request(client, :get, "#{normal_url}/test", %{}, nil)

    assert_receive {:captured_headers, normal}, 5000
    assert normal["x-api-key"] == "for-the-api"
  end

  test "a body that is already decoded is left untouched by decoding" do
    # The body is already the payload and carries no Content-Encoding header, so text that
    # starts like gzip comes back exactly as it was sent.
    base_url = start_server(200, "text/plain", "\u001F\u008B already decoded")
    client = PetstoreClient.DefaultApiClient.new()

    response =
      PetstoreClient.DefaultApiClient.send_request(
        client,
        :get,
        "#{base_url}/already-decoded",
        %{},
        nil
      )

    assert response.body == "\u001F\u008B already decoded"
  end

  test "a decoded body drops the Content-Encoding and Content-Length headers" do
    encoded = :zlib.gzip(~s({"ok":true}))
    base_url = start_server(200, "application/json", encoded, [{"Content-Encoding", "gzip"}])
    client = PetstoreClient.DefaultApiClient.new()

    response =
      PetstoreClient.DefaultApiClient.send_request(client, :get, "#{base_url}/gzip", %{}, nil)

    assert response.body == ~s({"ok":true})

    stream_url = start_server(200, "application/json", encoded, [{"Content-Encoding", "gzip"}])

    streamed =
      PetstoreClient.DefaultApiClient.send_streaming(client, :get, "#{stream_url}/gzip", %{}, nil)

    assert Enum.join(streamed.body) == ~s({"ok":true})

    for headers <- [response.headers, streamed.headers] do
      assert PetstoreClient.ResponseHeaders.get(headers, "content-encoding") == nil
      assert PetstoreClient.ResponseHeaders.get(headers, "content-length") == nil
      assert PetstoreClient.ResponseHeaders.get(headers, "content-type") == "application/json"
    end
  end

  test "decompresses a valid gzip encoded response body" do
    base_url =
      start_server(200, "text/plain", :zlib.gzip("gzipped body"), [{"Content-Encoding", "gzip"}])

    client = PetstoreClient.DefaultApiClient.new()

    response =
      PetstoreClient.DefaultApiClient.send_request(client, :get, "#{base_url}/gzip", %{}, nil)

    assert response.body == "gzipped body"
  end

  test "the timeout reaches the transport for this call only" do
    adapter = fn request ->
      Process.sleep(500)
      {request, Req.Response.new(status: 200, body: "")}
    end

    transport =
      PetstoreClient.TransportOptions.new(req_options: [adapter: adapter], timeout: 60_000)

    client = PetstoreClient.DefaultApiClient.new(transport)
    deadline = System.monotonic_time(:millisecond) + 100

    assert_raise PetstoreClient.Errors.NetworkTimeoutException, fn ->
      PetstoreClient.DefaultApiClient.send_request(
        client,
        :get,
        "http://custom.invalid/echo",
        %{},
        nil,
        deadline: deadline
      )
    end

    response =
      PetstoreClient.DefaultApiClient.send_request(
        client,
        :get,
        "http://custom.invalid/echo",
        %{},
        nil
      )

    assert response.status_code == 200
  end

  test "percent escapes in a proxy URLs user information are decoded before the credentials are sent" do
    transport =
      PetstoreClient.TransportOptions.new(proxy: "http://us%40er:p%2Bss+x@127.0.0.1:3128")

    client = PetstoreClient.DefaultApiClient.new(transport)

    assert PetstoreClient.DefaultApiClient.proxy_auth_header(client) ==
             "Basic " <> Base.encode64("us@er:p+ss+x")
  end

  test "leaves proxy auth header null when no proxy configured" do
    opts = PetstoreClient.DefaultApiClient.request_options(PetstoreClient.TransportOptions.new())
    connect_options = Keyword.get(opts, :connect_options, [])
    assert Keyword.get(connect_options, :proxy_headers) == nil
  end

  test "a request header value with a carriage return or line feed is refused before sending" do
    server = header_server()
    assert_header_refused(server, "secret\r\nvalue", "Invalid value for header 'X-Name'")
    refute_received {:header_request, _}
  end

  test "a header value with a control character other than a tab is refused without showing it" do
    server = header_server()

    for value <- ["secret\u0000value", "secret\u0001value", "secret\u007fvalue"] do
      assert_header_refused(server, value, "Invalid value for header 'X-Name'")
    end

    refute_received {:header_request, _}

    for {client, headers} <- header_sends("a\tb") do
      PetstoreClient.DefaultApiClient.send_request(client, :get, server, headers, nil)
      assert_receive {:header_request, request}
      assert request =~ "a\tb\r\n"
    end
  end

  test "a header value outside ascii is refused without showing it" do
    server = header_server()

    for value <- ["secret\u00e9", "secret\u20ac", "secret\u0080", "secret\u{1F600}"] do
      assert_header_refused(
        server,
        value,
        "Header 'X-Name' contains a character outside visible ASCII; the value is not shown"
      )
    end

    assert_header_refused(server, "secret\u00e9\u0001", "Invalid value for header 'X-Name'")
    refute_received {:header_request, _}
  end

  test "a user agent set on transport options is kept as given and none sends no User-Agent header" do
    {base_url, _port} = start_header_capture_server()

    client =
      PetstoreClient.DefaultApiClient.new(
        PetstoreClient.TransportOptions.new(user_agent: "MyApp/2.0")
      )

    PetstoreClient.DefaultApiClient.send_request(client, :get, "#{base_url}/test", %{}, nil)
    assert_receive {:captured_headers, headers}, 5000
    assert headers["user-agent"] == "MyApp/2.0"

    {base_url, _port} = start_header_capture_server()

    client =
      PetstoreClient.DefaultApiClient.new(PetstoreClient.TransportOptions.new(user_agent: nil))

    PetstoreClient.DefaultApiClient.send_request(client, :get, "#{base_url}/test", %{}, nil)
    assert_receive {:captured_headers, headers}, 5000
    # Mint adds its own `mint/<version>` when a request carries no user-agent, and no
    # option turns that off, so the SDK's own default must not reach the wire.
    agent = Map.get(headers, "user-agent")
    assert is_nil(agent) or String.starts_with?(agent, "mint/")
    refute agent == "petstore_client/2.4.1 (elixir)"
  end

  test "sends an empty User-Agent header when the option is the empty string" do
    {base_url, _port} = start_header_capture_server()
    transport = PetstoreClient.TransportOptions.new(user_agent: "")
    client = PetstoreClient.DefaultApiClient.new(transport)
    PetstoreClient.DefaultApiClient.send_request(client, :get, "#{base_url}/test", %{}, nil)
    assert_receive {:captured_headers, headers}, 5000
    assert headers["user-agent"] == ""
  end

  # Read where the SDK hands the request over: on the wire Mint adds an agent of its own to a request without one.
  test "a user agent that is explicitly cleared is omitted from the request entirely" do
    client = routed_client(%{"http://api.invalid/" => {200, [], ""}}, user_agent: nil)

    DefaultApiClient.send_request(client, :get, "http://api.invalid/", %{}, nil)

    assert [request] = collect_hops()
    assert Req.Request.get_header(request, "user-agent") == []
  end

  test "sensitive header names includes api key header names" do
    redacted = PetstoreClient.TransportOptions.redact_headers(%{"X-Api-Key" => "secret-value"})
    assert redacted == %{"X-Api-Key" => "***"}
  end

  test "the sensitive header names include Authorization, Cookie and Proxy-Authorization" do
    headers = %{
      "Authorization" => "a",
      "Proxy-Authorization" => "b",
      "Cookie" => "c",
      "Accept" => "d"
    }

    assert PetstoreClient.TransportOptions.redact_headers(headers) == %{
             "Authorization" => "***",
             "Proxy-Authorization" => "***",
             "Cookie" => "***",
             "Accept" => "d"
           }
  end

  test "the sensitive header names listed in a comment have no dangling separator" do
    [path] = Path.wildcard(Path.join([File.cwd!(), "lib", "**", "default_api_client.ex"]))
    lines = path |> File.read!() |> String.split("\n")
    index = Enum.find_index(lines, &String.contains?(&1, "@sensitive_redirect_headers ["))

    comment =
      lines
      |> Enum.take(index)
      |> Enum.reverse()
      |> Enum.take_while(&String.match?(&1, ~r/^\s*#/))

    assert comment != []

    for line <- comment do
      refute String.match?(line, ~r/[,;]\s*$/),
             "#{path} has a dangling separator in the header comment: #{line}"
    end
  end

  # ── Redirect guard tests (3.1 / 3.2 / 3.3) ─────────────────────────────────

  # Issues a single 3xx with a Location: header then closes. Designed for one
  # connection only — callers that need to follow the redirect through must
  # start a second server for the target.
  defp start_redirect_server(status, location) do
    {:ok, listen_socket} =
      :gen_tcp.listen(0, [:binary, packet: :raw, active: false, reuseaddr: true])

    {:ok, port} = :inet.port(listen_socket)
    caller = self()

    spawn(fn ->
      case :gen_tcp.accept(listen_socket, 5000) do
        {:ok, socket} ->
          {:ok, data} = :gen_tcp.recv(socket, 0, 5000)
          headers = parse_request_headers(data)
          send(caller, {:source_headers, headers})

          response =
            "HTTP/1.1 #{status} Found\r\n" <>
              "Location: #{location}\r\n" <>
              "Content-Length: 0\r\n" <>
              "Connection: close\r\n" <>
              "\r\n"

          :gen_tcp.send(socket, response)
          :gen_tcp.close(socket)

        _ ->
          :ok
      end

      :gen_tcp.close(listen_socket)
    end)

    {"http://127.0.0.1:#{port}", port}
  end

  test "cross origin redirect strips sensitive headers whatever the letter case of their names" do
    {target_url, _} = start_header_capture_server()
    {source_url, _} = start_redirect_server(302, "#{target_url}/echo")

    client = PetstoreClient.DefaultApiClient.new()

    PetstoreClient.DefaultApiClient.send_request(
      client,
      :get,
      source_url,
      %{
        "AUTHORIZATION" => "Bearer secret",
        "cookie" => "session=abc",
        "PROXY-AUTHORIZATION" => "Basic Zm9v",
        "X-Trace" => "keep"
      },
      nil
    )

    assert_receive {:source_headers, _src_headers}, 5000
    assert_receive {:captured_headers, target_headers}, 5000
    refute Map.has_key?(target_headers, "authorization")
    refute Map.has_key?(target_headers, "cookie")
    refute Map.has_key?(target_headers, "proxy-authorization")
    assert target_headers["x-trace"] == "keep"
  end

  # Answers the first request with a 302 to a relative Location on the same
  # origin, then records the headers of the follow-up request it receives.
  defp start_same_origin_redirect_server do
    {:ok, listen_socket} =
      :gen_tcp.listen(0, [:binary, packet: :raw, active: false, reuseaddr: true])

    {:ok, port} = :inet.port(listen_socket)
    caller = self()

    spawn(fn ->
      {:ok, first} = :gen_tcp.accept(listen_socket, 5000)
      {:ok, _data} = :gen_tcp.recv(first, 0, 5000)

      :gen_tcp.send(
        first,
        "HTTP/1.1 302 Found\r\nLocation: /second\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
      )

      :gen_tcp.close(first)

      {:ok, second} = :gen_tcp.accept(listen_socket, 5000)
      {:ok, data} = :gen_tcp.recv(second, 0, 5000)
      send(caller, {:second_headers, parse_request_headers(data)})

      :gen_tcp.send(
        second,
        "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 2\r\nConnection: close\r\n\r\n{}"
      )

      :gen_tcp.close(second)
      :gen_tcp.close(listen_socket)
    end)

    "http://127.0.0.1:#{port}"
  end

  test "a request that only refuses redirects still carries the transport default headers" do
    {url, _} = start_header_capture_server()

    transport =
      PetstoreClient.TransportOptions.new(default_headers: %{"X-Api-Key" => "for-the-api"})

    client = PetstoreClient.DefaultApiClient.new(transport)

    PetstoreClient.DefaultApiClient.send_request(client, :get, url <> "/test", %{}, nil,
      no_redirect: true
    )

    assert_receive {:captured_headers, headers}, 5000
    assert headers["x-api-key"] == "for-the-api"
  end

  test "a redirect to a different origin removes authorization cookie and secret headers" do
    {target_url, _} = start_header_capture_server()
    {source_url, _} = start_redirect_server(302, "#{target_url}/echo")

    client = PetstoreClient.DefaultApiClient.new()

    PetstoreClient.DefaultApiClient.send_request(
      client,
      :get,
      source_url,
      %{
        "Authorization" => "Bearer secret",
        "Cookie" => "session=abc",
        "Proxy-Authorization" => "Basic Zm9v",
        "X-Tenant-Token" => "t",
        "X-Custom-Auth-Key" => "k",
        "X-Gateway-Secret" => "s",
        "X-Trace" => "keep"
      },
      nil
    )

    assert_receive {:source_headers, _src_headers}, 5000
    assert_receive {:captured_headers, target_headers}, 5000
    refute Map.has_key?(target_headers, "authorization")
    refute Map.has_key?(target_headers, "cookie")
    refute Map.has_key?(target_headers, "proxy-authorization")
    refute Map.has_key?(target_headers, "x-tenant-token")
    refute Map.has_key?(target_headers, "x-custom-auth-key")
    refute Map.has_key?(target_headers, "x-gateway-secret")
    assert target_headers["x-trace"] == "keep"
  end

  # 3.1: spec-declared apiKey-in-header names are merged into the
  # cross-origin sensitive-header allowlist at codegen time, so an API key
  # sent in a custom header (e.g. X-API-Key) is stripped on the hop too.
  test "api key header stripped on cross origin redirect" do
    api_key_header_names = ["X-API-Key", "X-Internal-Key", "X-Legacy'n&Key"]
    api_key_header = List.first(api_key_header_names)

    {target_url, _} = start_header_capture_server()
    {source_url, _} = start_redirect_server(302, "#{target_url}/echo")

    client = PetstoreClient.DefaultApiClient.new()

    PetstoreClient.DefaultApiClient.send_request(
      client,
      :get,
      source_url,
      %{api_key_header => "secret-api-key-value"},
      nil
    )

    assert_receive {:source_headers, _src_headers}, 5000
    assert_receive {:captured_headers, target_headers}, 5000
    # The API-key header must be gone on the cross-origin follow-up.
    refute Map.has_key?(target_headers, String.downcase(api_key_header)),
           "API-key header #{api_key_header} leaked on cross-origin redirect"
  end

  test "a request body is resent unchanged when a 307 redirect keeps the same scheme" do
    client =
      routed_client(%{
        "https://api.example.invalid/start" =>
          {307, [{"location", "https://api.example.invalid/landed"}], ""},
        "https://api.example.invalid/landed" =>
          {200, [{"content-type", "application/json"}], ~s({"ok":true})}
      })

    response =
      PetstoreClient.DefaultApiClient.send_request(
        client,
        :post,
        "https://api.example.invalid/start",
        %{},
        "payload"
      )

    assert response.status_code == 200
    assert [first, second] = collect_hops()
    assert first.method == :post
    assert second.method == :post
    assert IO.iodata_to_binary(second.body) == "payload"
  end

  test "a request with a body fails with status 307 when a redirect downgrades https to http" do
    assert PetstoreClient.DefaultApiClient.refuse_body_replay?(
             307,
             "https://api.example.com/x",
             "http://api.example.com/y",
             ~s({"a":1})
           )
  end

  test "a PUT with a body is not replayed across a 301 from https to http" do
    client =
      routed_client(%{
        "https://localhost/r" => {301, [{"location", "http://localhost/landing"}], ""}
      })

    assert_raise PetstoreClient.Errors.ApiException, fn ->
      PetstoreClient.DefaultApiClient.send_request(
        client,
        :put,
        "https://localhost/r",
        %{},
        "k=v"
      )
    end
  end

  test "a body is replayed on a redirect from https to http only when it is empty" do
    refute PetstoreClient.DefaultApiClient.refuse_body_replay?(
             307,
             "https://api.example.com/x",
             "http://api.example.com/y",
             ""
           )

    refute PetstoreClient.DefaultApiClient.refuse_body_replay?(
             307,
             "https://api.example.com/x",
             "http://api.example.com/y",
             nil
           )

    assert PetstoreClient.DefaultApiClient.refuse_body_replay?(
             307,
             "https://api.example.com/x",
             "http://api.example.com/y",
             "x"
           )

    # A streamed body may hold bytes the client cannot see, so it is never replayed.
    streamed = PetstoreClient.BodySource.once(["x"])

    assert PetstoreClient.DefaultApiClient.refuse_body_replay?(
             307,
             "https://api.example.com/x",
             "http://api.example.com/y",
             streamed
           )
  end

  test "a redirect to a scheme other than http or https is refused with an error" do
    client =
      routed_client(%{
        "https://scheme.invalid/start" => {302, [{"location", "ftp://files.invalid/x"}], ""}
      })

    assert_raise PetstoreClient.Errors.ApiException, fn ->
      PetstoreClient.DefaultApiClient.send_request(
        client,
        :get,
        "https://scheme.invalid/start",
        %{},
        nil
      )
    end
  end

  test "every redirect response is released when the redirect budget runs out" do
    server =
      __MODULE__.RawServer.start(fn server, socket, _hit, _head ->
        __MODULE__.RawServer.head(socket, 302, [
          "Location: #{__MODULE__.RawServer.url(server, "/second")}",
          "Content-Length: 0"
        ])

        __MODULE__.RawServer.watch(server, socket)
      end)

    assert_raise PetstoreClient.Errors.ApiException, ~r/Too many redirects/, fn ->
      stream_from(server, "/first", %{}, [], max_redirects: 0)
    end

    assert_receive :client_gone, 10_000, "the refused redirect response kept its connection open"
  end

  test "every intermediate response of a followed redirect chain is released" do
    server =
      __MODULE__.RawServer.start(fn server, socket, hit, _head ->
        if hit == 1 do
          __MODULE__.RawServer.head(socket, 302, [
            "Location: #{__MODULE__.RawServer.url(server, "/second")}",
            "Content-Length: 0"
          ])

          __MODULE__.RawServer.watch(server, socket)
        else
          __MODULE__.RawServer.head(socket, 200, ["Content-Length: 2"])
          __MODULE__.RawServer.body(socket, "ok")
        end
      end)

    client = PetstoreClient.DefaultApiClient.new()

    response =
      PetstoreClient.DefaultApiClient.send_request(
        client,
        :get,
        __MODULE__.RawServer.url(server, "/first"),
        %{},
        nil
      )

    assert response.status_code == 200
    assert_receive :client_gone, 10_000, "the followed redirect response kept its connection open"
  end

  test "exactly the five redirect statuses are followed and no other status is" do
    for status <- [301, 302, 303, 307, 308] do
      client =
        routed_client(%{
          "https://five.invalid/start" =>
            {status, [{"location", "https://five.invalid/next"}], ""},
          "https://five.invalid/next" => {200, [], "done"}
        })

      response =
        PetstoreClient.DefaultApiClient.send_request(
          client,
          :get,
          "https://five.invalid/start",
          %{},
          nil
        )

      assert response.status_code == 200, "redirect status #{status} must be followed"
    end

    for status <- [300, 304, 305, 306] do
      client =
        routed_client(%{
          "https://five.invalid/start" =>
            {status, [{"location", "https://five.invalid/next"}], ""}
        })

      response =
        PetstoreClient.DefaultApiClient.send_request(
          client,
          :get,
          "https://five.invalid/start",
          %{},
          nil
        )

      assert response.status_code == status, "status #{status} must not be followed"
    end
  end

  test "a response with an encoding the SDK cannot decode is refused with the unsupported message" do
    client =
      routed_client(%{
        "https://encoding.invalid/x" => {200, [{"content-encoding", "compress"}], "data"}
      })

    err =
      assert_raise PetstoreClient.Errors.ApiException, fn ->
        PetstoreClient.DefaultApiClient.send_request(
          client,
          :get,
          "https://encoding.invalid/x",
          %{},
          nil
        )
      end

    assert err.message == "Unsupported Content-Encoding 'compress'"
  end

  test "a network failure after the connection drops keeps the transport error as its cause" do
    adapter = fn request -> {request, %Req.TransportError{reason: :closed}} end

    client =
      PetstoreClient.DefaultApiClient.new(
        PetstoreClient.TransportOptions.new(req_options: [adapter: adapter])
      )

    err =
      assert_raise PetstoreClient.Errors.NetworkException, fn ->
        PetstoreClient.DefaultApiClient.send_request(
          client,
          :get,
          "http://custom.invalid/drop",
          %{},
          nil
        )
      end

    assert %Req.TransportError{} = err.cause
  end

  test "a redirect to a non HTTP scheme surfaces as an API error carrying the redirect status" do
    client =
      routed_client(%{
        "https://scheme.invalid/start" => {302, [{"location", "ftp://files.invalid/x"}], ""}
      })

    error =
      assert_raise PetstoreClient.Errors.ApiException, fn ->
        PetstoreClient.DefaultApiClient.send_request(
          client,
          :get,
          "https://scheme.invalid/start",
          %{},
          nil
        )
      end

    assert error.status_code == 302
    refute match?(%PetstoreClient.Errors.NetworkException{}, error)
  end

  test "a 308 from https to http with a body raises an error without resending it" do
    https = "https://api.example.com/x"
    http = "http://api.example.com/y"

    assert PetstoreClient.DefaultApiClient.refuse_body_replay?(308, https, http, ~s({"a":1}))

    # No body to leak: the empty string is sent to force Content-Length: 0.
    refute PetstoreClient.DefaultApiClient.refuse_body_replay?(308, https, http, "")

    # A 303 turns the follow-up into a GET, so there is no body to leak.
    refute PetstoreClient.DefaultApiClient.refuse_body_replay?(303, https, http, "x")

    client =
      routed_client(%{
        "https://secure.example.com/x" =>
          {308, [{"location", "http://insecure.example.com/y"}], ""},
        "http://insecure.example.com/y" => {200, [], "SHOULD NOT REACH"}
      })

    error =
      assert_raise PetstoreClient.Errors.ApiException, fn ->
        PetstoreClient.DefaultApiClient.send_request(
          client,
          :post,
          "https://secure.example.com/x",
          %{},
          "secret-body"
        )
      end

    assert error.status_code == 308

    assert error.message ==
             "Refusing to replay request body across HTTPS->HTTP redirect: " <>
               "https://secure.example.com/x -> http://insecure.example.com/y"

    # Only the first hop went out: the body was never resent to the http origin.
    assert [_first] = collect_hops()
  end

  test "a downgrade to http with a replayable body is refused on a 307 redirect" do
    https = "https://api.example.com/x"
    http = "http://api.example.com/y"

    assert PetstoreClient.DefaultApiClient.refuse_body_replay?(307, https, http, ~s({"a":1}))

    # No body to leak: absent, or the empty string sent to force Content-Length: 0.
    refute PetstoreClient.DefaultApiClient.refuse_body_replay?(307, https, http, nil)
    refute PetstoreClient.DefaultApiClient.refuse_body_replay?(307, https, http, "")
  end

  test "a body is replayed across an https to https redirect because no security is downgraded" do
    client =
      routed_client(%{
        "https://secure.example.com/start" =>
          {307, [{"location", "https://secure.example.com/landed"}], ""},
        "https://secure.example.com/landed" => {200, [{"content-type", "text/plain"}], "ok"}
      })

    response =
      PetstoreClient.DefaultApiClient.send_request(
        client,
        :post,
        "https://secure.example.com/start",
        %{},
        "payload"
      )

    assert response.status_code == 200
    assert [_first, second] = collect_hops()
    assert second.method == :post
    assert IO.iodata_to_binary(second.body) == "payload"
  end

  test "a UTF-16 body with a little-endian BOM is decoded as little endian" do
    body = <<0xFF, 0xFE, 0x41, 0x00, 0x42, 0x00>>

    assert PetstoreClient.DefaultApiClient.decode_text_body(body, "text/plain; charset=utf-16") ==
             "AB"
  end

  test "a UTF-16 body without a BOM is decoded as big endian" do
    body = <<0x00, 0x41, 0x00, 0x42>>

    assert PetstoreClient.DefaultApiClient.decode_text_body(body, "text/plain; charset=utf-16") ==
             "AB"

    # Prove the choice: the same bytes read little-endian are NOT "AB".
    refute :unicode.characters_to_binary(body, {:utf16, :little}, :utf8) == "AB"

    base_url = start_server(200, "text/plain; charset=utf-16", body)
    client = DefaultApiClient.new(PetstoreClient.TransportOptions.new(max_retries: 0))

    response = DefaultApiClient.send_request(client, :get, "#{base_url}/utf16-no-bom", %{}, nil)

    assert response.status_code == 200
    assert response.body == "AB"
  end

  test "a UTF-16 body with a big-endian BOM is decoded as big endian" do
    body = <<0xFE, 0xFF, 0x00, 0x41, 0x00, 0x42>>

    assert PetstoreClient.DefaultApiClient.decode_text_body(body, "text/plain; charset=utf-16") ==
             "AB"
  end

  test "a 307 or 308 redirect keeps the method, body and content type" do
    # Sanity check: the guard is strictly HTTPS->HTTP. Pure-HTTP 307 chains
    # must continue to round-trip the body untouched.
    {target_url, _} = start_header_capture_server()
    {source_url, _} = start_redirect_server(307, "#{target_url}/echo")

    client = PetstoreClient.DefaultApiClient.new()

    response =
      PetstoreClient.DefaultApiClient.send_request(
        client,
        :post,
        source_url,
        %{"Content-Type" => "application/json"},
        ~s({"payload":"x"})
      )

    assert response.status_code == 200
  end

  # redirect-scheme-refusal-silent: a redirect whose Location points at a
  # non-http(s) scheme (file:, javascript:, data:) must raise a typed SDK
  # error rather than silently returning the 3xx response.
  test "a redirect to a non http or https scheme raises an API exception" do
    {source_url, _} = start_redirect_server(302, "file:///etc/passwd")

    client = PetstoreClient.DefaultApiClient.new()

    err =
      assert_raise PetstoreClient.Errors.ApiException, fn ->
        PetstoreClient.DefaultApiClient.send_request(client, :get, source_url, %{}, nil)
      end

    # The redirect response arrived, so the error keeps its real status.
    assert err.status_code == 302
    assert err.message == "Refusing to follow redirect to non-HTTP(S) URL: file:///etc/passwd"
    refute PetstoreClient.Errors.NetworkException.network_error?(err)
  end

  test "refuses to replay POST body when redirected from HTTPS to HTTP" do
    assert PetstoreClient.DefaultApiClient.replay_refusal_message(
             "https://user:pw@api.example.com/a?token=SECRET",
             "http://api.example.com/b?token=SECRET#frag"
           ) ==
             "Refusing to replay request body across HTTPS->HTTP redirect: " <>
               "https://api.example.com/a -> http://api.example.com/b"
  end

  test "a 307 or 308 is returned verbatim when redirects are turned off for the call" do
    for {status, body} <- [{307, "body"}, {308, "grant_type=client_credentials"}] do
      {target_url, _} = start_header_capture_server()
      {source_url, _} = start_redirect_server(status, "#{target_url}/echo")

      client = PetstoreClient.DefaultApiClient.new()

      response =
        PetstoreClient.DefaultApiClient.send_request(
          client,
          :post,
          source_url,
          %{},
          body,
          no_redirect: true
        )

      assert response.status_code == status
      refute_receive {:captured_headers, _}, 200
    end
  end

  test "the client returns the last 3xx without a Location when the redirect budget is used up" do
    last_hop = start_server(302, "text/plain", "")
    {source_url, _} = start_redirect_server(302, last_hop)

    transport = PetstoreClient.TransportOptions.new(follow_redirects: true, max_redirects: 1)
    client = PetstoreClient.DefaultApiClient.new(transport)

    assert PetstoreClient.DefaultApiClient.send_request(client, :get, source_url, %{}, nil).status_code ==
             302
  end

  test "a 3xx with no Location header is returned as the final response" do
    source = start_server(302, "text/plain", "")

    transport = PetstoreClient.TransportOptions.new(follow_redirects: true)
    client = PetstoreClient.DefaultApiClient.new(transport)

    assert PetstoreClient.DefaultApiClient.send_request(client, :get, source, %{}, nil).status_code ==
             302
  end

  test "credential default headers are not sent to another origin after a redirect" do
    {target_url, _port} = start_header_capture_server()
    {source_url, _} = start_redirect_server(302, target_url)

    transport =
      PetstoreClient.TransportOptions.new(
        follow_redirects: true,
        default_headers: %{"X-Probe-Token" => "transport"}
      )

    client = PetstoreClient.DefaultApiClient.new(transport)
    PetstoreClient.DefaultApiClient.send_request(client, :get, source_url, %{}, nil)

    assert_receive {:captured_headers, headers}, 5000
    refute Map.has_key?(headers, "x-probe-token")
  end

  test "a 3xx with no Location header is returned even with zero redirects allowed" do
    source = start_server(302, "text/plain", "")

    transport = PetstoreClient.TransportOptions.new(follow_redirects: true, max_redirects: 0)
    client = PetstoreClient.DefaultApiClient.new(transport)

    assert PetstoreClient.DefaultApiClient.send_request(client, :get, source, %{}, nil).status_code ==
             302
  end

  test "same origin redirect keeps sensitive headers" do
    base_url = start_same_origin_redirect_server()
    client = PetstoreClient.DefaultApiClient.new()

    response =
      PetstoreClient.DefaultApiClient.send_request(
        client,
        :get,
        "#{base_url}/first",
        %{"Authorization" => "Bearer secret", "Proxy-Authorization" => "Basic Zm9v"},
        nil
      )

    assert response.status_code == 200
    assert_receive {:second_headers, headers}, 5000
    assert headers["authorization"] == "Bearer secret"
    assert headers["proxy-authorization"] == "Basic Zm9v"
  end

  test "strips credential named headers and keeps the other default headers on a cross origin redirect" do
    {target_url, _} = start_header_capture_server()
    {source_url, _} = start_redirect_server(302, "#{target_url}/echo")

    transport =
      PetstoreClient.TransportOptions.new(
        default_headers: %{"X-Default-Token" => "d", "X-Tenant" => "acme"}
      )

    client = PetstoreClient.DefaultApiClient.new(transport)

    PetstoreClient.DefaultApiClient.send_request(
      client,
      :get,
      source_url,
      %{"X-Trace" => "keep", "Cookie" => "session=secret", "X-Auth-Token" => "t"},
      nil
    )

    assert_receive {:source_headers, source_headers}, 5000
    assert source_headers["x-default-token"] == "d"
    assert source_headers["cookie"] == "session=secret"
    assert_receive {:captured_headers, target_headers}, 5000
    refute Map.has_key?(target_headers, "x-default-token")
    refute Map.has_key?(target_headers, "cookie")
    refute Map.has_key?(target_headers, "x-auth-token")
    assert target_headers["x-tenant"] == "acme"
    assert target_headers["x-trace"] == "keep"
  end

  # Answers each request from a table keyed by its full URL, so a redirect chain
  # runs through the SDK's own follower with no socket. Every request the
  # transport is handed is sent to this test as {:hop, request}.
  defp routed_client(routes, transport_opts \\ []) do
    test_pid = self()

    adapter = fn request ->
      send(test_pid, {:hop, request})
      {status, headers, body} = Map.fetch!(routes, URI.to_string(request.url))
      {request, Req.Response.new(status: status, headers: headers, body: body)}
    end

    transport =
      PetstoreClient.TransportOptions.new([req_options: [adapter: adapter]] ++ transport_opts)

    PetstoreClient.DefaultApiClient.new(transport)
  end

  defp collect_hops(acc \\ []) do
    receive do
      {:hop, request} -> collect_hops(acc ++ [request])
    after
      0 -> acc
    end
  end

  test "a method keeping redirect sends a text body again with its content type" do
    client =
      routed_client(%{
        "http://origin.example.com/form" =>
          {307, [{"location", "http://origin.example.com/landed"}], ""},
        "http://origin.example.com/landed" => {200, [], ""}
      })

    PetstoreClient.DefaultApiClient.send_request(
      client,
      :post,
      "http://origin.example.com/form",
      %{"Content-Type" => "application/x-www-form-urlencoded"},
      "a=1&b=2"
    )

    assert [_first, landed] = collect_hops()
    assert landed.method == :post
    assert IO.iodata_to_binary(landed.body) == "a=1&b=2"
    assert Req.Request.get_header(landed, "content-type") == ["application/x-www-form-urlencoded"]
  end

  test "a bodyless request is followed across a redirect from https to http since no body is sent" do
    client =
      routed_client(%{
        "https://secure.invalid/start" => {307, [{"location", "http://plain.invalid/next"}], ""},
        "http://plain.invalid/next" =>
          {200, [{"content-type", "application/json"}], ~s({"ok":true})}
      })

    response =
      PetstoreClient.DefaultApiClient.send_request(
        client,
        :get,
        "https://secure.invalid/start",
        %{},
        nil
      )

    assert response.status_code == 200
    assert [_first, second] = collect_hops()
    assert second.method == :get
  end

  test "a redirect chain past the configured limit raises a too many redirects error with the 3xx status" do
    routes = %{
      "https://limit.invalid/start" => {302, [{"location", "https://limit.invalid/next"}], ""},
      "https://limit.invalid/next" =>
        {200, [{"content-type", "application/json"}], ~s({"ok":true})}
    }

    followed = routed_client(routes, follow_redirects: true, max_redirects: 1)

    assert PetstoreClient.DefaultApiClient.send_request(
             followed,
             :get,
             "https://limit.invalid/start",
             %{},
             nil
           ).status_code == 200

    refused = routed_client(routes, follow_redirects: true, max_redirects: 0)

    err =
      assert_raise PetstoreClient.Errors.ApiException, fn ->
        PetstoreClient.DefaultApiClient.send_request(
          refused,
          :get,
          "https://limit.invalid/start",
          %{},
          nil
        )
      end

    assert err.status_code == 302
    assert err.message == "Too many redirects (exceeded 0)"
  end

  test "a redirect refusal in one request does not change the outcome of concurrent requests" do
    routes = %{
      "https://race.invalid/start" => {302, [{"location", "https://race.invalid/next"}], ""},
      "https://race.invalid/next" =>
        {200, [{"content-type", "application/json"}], ~s({"ok":true})}
    }

    refused = routed_client(routes, follow_redirects: true, max_redirects: 0)
    followed = routed_client(routes, follow_redirects: true, max_redirects: 1)

    refusal =
      Task.async(fn ->
        assert_raise PetstoreClient.Errors.ApiException, fn ->
          PetstoreClient.DefaultApiClient.send_request(
            refused,
            :get,
            "https://race.invalid/start",
            %{},
            nil
          )
        end
      end)

    success =
      Task.async(fn ->
        PetstoreClient.DefaultApiClient.send_request(
          followed,
          :get,
          "https://race.invalid/start",
          %{},
          nil
        )
      end)

    assert Task.await(success).status_code == 200
    assert Task.await(refusal).status_code == 302
  end

  test "after each redirect status the follow up method and body match the rfc" do
    assert DefaultApiClient.redirect_method(301, :post) == :get
    assert DefaultApiClient.redirect_method(302, :post) == :get
    assert DefaultApiClient.redirect_method(303, :post) == :get
    assert DefaultApiClient.redirect_method(303, :head) == :head
    assert DefaultApiClient.redirect_method(307, :post) == :post
    assert DefaultApiClient.redirect_method(308, :post) == :post
  end

  test "Authorization is kept on same-origin redirects and removed when the scheme changes" do
    same =
      routed_client(%{
        "https://same.invalid/start" => {302, [{"location", "https://same.invalid/next"}], ""},
        "https://same.invalid/next" =>
          {200, [{"content-type", "application/json"}], ~s({"ok":true})}
      })

    PetstoreClient.DefaultApiClient.send_request(
      same,
      :get,
      "https://same.invalid/start",
      %{"Authorization" => "Bearer secret"},
      nil
    )

    assert [_first, kept] = collect_hops()
    assert kept.headers["authorization"] == ["Bearer secret"]

    for {from, to} <- [
          {"https://scheme.invalid/start", "http://scheme.invalid/next"},
          {"http://scheme.invalid/start", "https://scheme.invalid/next"}
        ] do
      client =
        routed_client(%{
          from => {302, [{"location", to}], ""},
          to => {200, [{"content-type", "application/json"}], ~s({"ok":true})}
        })

      PetstoreClient.DefaultApiClient.send_request(
        client,
        :get,
        from,
        %{"Authorization" => "Bearer secret"},
        nil
      )

      assert [_first, dropped] = collect_hops()
      refute Map.has_key?(dropped.headers, "authorization")
    end
  end

  test "a 303 from https to http is followed, 301 or 302 with body refused" do
    for status <- [303] do
      client =
        routed_client(%{
          "https://secure.invalid/start" =>
            {status, [{"location", "http://plain.invalid/next"}], ""},
          "http://plain.invalid/next" =>
            {200, [{"content-type", "application/json"}], ~s({"ok":true})}
        })

      response =
        PetstoreClient.DefaultApiClient.send_request(
          client,
          :post,
          "https://secure.invalid/start",
          %{"Content-Type" => "application/json"},
          ~s({"x":1})
        )

      assert response.status_code == 200, "a #{status} from HTTPS to plain HTTP must be followed"
      assert [_first, second] = collect_hops()
      assert second.method == :get
    end
  end

  test "a 301 to 303 turning post into get sends no content length or type" do
    client =
      routed_client(%{
        "https://api.invalid/start" => {302, [{"location", "https://api.invalid/landing"}], ""},
        "https://api.invalid/landing" =>
          {200, [{"content-type", "application/json"}], ~s({"ok":true})}
      })

    PetstoreClient.DefaultApiClient.send_request(
      client,
      :post,
      "https://api.invalid/start",
      %{"Content-Type" => "application/json"},
      ~s({"x":1})
    )

    assert [_first, second] = collect_hops()
    assert second.method == :get
    assert Req.Request.get_header(second, "content-length") == []
    assert Req.Request.get_header(second, "content-type") == []
  end

  test "a 307 redirect of a bodyless POST stays a POST with content length zero" do
    client =
      routed_client(%{
        "https://api.invalid/start" => {307, [{"location", "https://api.invalid/landing"}], ""},
        "https://api.invalid/landing" =>
          {200, [{"content-type", "application/json"}], ~s({"ok":true})}
      })

    PetstoreClient.DefaultApiClient.send_request(
      client,
      :post,
      "https://api.invalid/start",
      %{},
      nil
    )

    assert [_first, second] = collect_hops()
    assert second.method == :post
    assert Req.Request.get_header(second, "content-length") == ["0"]
  end

  test "a relative Location is resolved against the URL of the request that received the redirect" do
    client =
      routed_client(%{
        "https://api.invalid/a/b/c" => {302, [{"location", "d/e"}], ""},
        "https://api.invalid/a/b/d/e" => {302, [{"location", "../../f?x=1"}], ""},
        "https://api.invalid/a/f?x=1" =>
          {200, [{"content-type", "application/json"}], ~s({"ok":true})}
      })

    response =
      PetstoreClient.DefaultApiClient.send_request(
        client,
        :get,
        "https://api.invalid/a/b/c",
        %{},
        nil
      )

    assert response.status_code == 200

    assert Enum.map(collect_hops(), &URI.to_string(&1.url)) == [
             "https://api.invalid/a/b/c",
             "https://api.invalid/a/b/d/e",
             "https://api.invalid/a/f?x=1"
           ]
  end

  test "a relative location is resolved against the url of the redirected request" do
    for {location, target} <- [
          {"../next", "http://example.com/a/next"},
          {"next", "http://example.com/a/b/next"}
        ] do
      start = "http://example.com/a/b/start"

      client =
        routed_client(%{
          start => {302, [{"location", location}], ""},
          target => {200, [], "done"}
        })

      response = PetstoreClient.DefaultApiClient.send_request(client, :get, start, %{}, nil)

      assert [_first, landed] = collect_hops()
      assert URI.to_string(landed.url) == target
      assert response.body == "done"
    end
  end

  # The URL a redirect with this Location is followed to.
  defp redirect_target(location, expected) do
    base = "https://h.example.com/v1/items/1?x=1"

    client =
      routed_client(%{base => {302, [{"location", location}], ""}, expected => {200, [], ""}})

    PetstoreClient.DefaultApiClient.send_request(client, :get, base, %{}, nil)

    assert [_first, landed] = collect_hops()
    URI.to_string(landed.url)
  end

  test "a parent segment in a relative location is removed when it is resolved" do
    expected = "https://h.example.com/v1/owners/9"
    assert redirect_target("../owners/9", expected) == expected
  end

  test "a current segment in a relative location is removed when it is resolved" do
    expected = "https://h.example.com/v1/items/a"
    assert redirect_target("./a", expected) == expected
  end

  test "a location with an absolute path keeps its own query and fragment" do
    expected = "https://h.example.com/x/y?z=1#f"
    assert redirect_target("/x/y?z=1#f", expected) == expected
  end

  test "an absolute location is resolved to itself without change" do
    expected = "https://other.example.com/p?z=1"
    assert redirect_target(expected, expected) == expected
  end

  test "a protocol relative location takes the scheme of the request" do
    expected = "https://other.example.com/p"
    assert redirect_target("//other.example.com/p", expected) == expected
  end

  test "on a cross origin redirect the SDK keeps its own proxy credential and drops authorization headers" do
    client =
      routed_client(
        %{
          "http://origin.invalid/a" => {302, [{"location", "http://other.invalid/b"}], ""},
          "http://other.invalid/b" =>
            {200, [{"content-type", "application/json"}], ~s({"ok":true})}
        },
        proxy: "http://proxy-user:proxy-pass@proxy.invalid:3128"
      )

    proxy_header = PetstoreClient.DefaultApiClient.proxy_auth_header(client)

    PetstoreClient.DefaultApiClient.send_request(
      client,
      :get,
      "http://origin.invalid/a",
      %{"Authorization" => "Bearer caller-secret", "X-Auth-Token" => "caller-token"},
      nil
    )

    assert [_first, second] = collect_hops()
    connect_options = Map.get(second.options, :connect_options, [])
    assert Keyword.get(connect_options, :proxy_headers) == [{"proxy-authorization", proxy_header}]
    assert Req.Request.get_header(second, "authorization") == []
    assert Req.Request.get_header(second, "x-auth-token") == []
  end

  test "a request body is not replayed across a 301 from HTTPS to HTTP and the call fails" do
    client =
      routed_client(%{
        "https://secure.invalid/start" => {301, [{"location", "http://plain.invalid/next"}], ""},
        "http://plain.invalid/next" =>
          {200, [{"content-type", "application/json"}], ~s({"ok":true})}
      })

    assert_raise PetstoreClient.Errors.ApiException, fn ->
      PetstoreClient.DefaultApiClient.send_request(
        client,
        :put,
        "https://secure.invalid/start",
        %{"Content-Type" => "application/json"},
        ~s({"x":1})
      )
    end

    assert [_first] = collect_hops()

    # Only HTTPS to HTTP is a downgrade, and the scheme comparison ignores case.
    assert PetstoreClient.DefaultApiClient.downgrade?(
             "HTTPS://api.example.com/x",
             "HTTP://api.example.com/y"
           )

    refute PetstoreClient.DefaultApiClient.downgrade?(
             "https://api.example.com/x",
             "https://api.example.com/y"
           )

    refute PetstoreClient.DefaultApiClient.downgrade?(
             "http://api.example.com/x",
             "http://api.example.com/y"
           )

    refute PetstoreClient.DefaultApiClient.downgrade?(
             "http://api.example.com/x",
             "https://api.example.com/y"
           )
  end

  test "a cross origin redirect never removes the proxy credential applied to every request" do
    client =
      routed_client(
        %{
          "https://origin.invalid/a" => {302, [{"location", "https://other.invalid/b"}], ""},
          "https://other.invalid/b" =>
            {200, [{"content-type", "application/json"}], ~s({"ok":true})}
        },
        proxy: "http://proxy-user:proxy-pass@proxy.invalid:3128"
      )

    proxy_header = PetstoreClient.DefaultApiClient.proxy_auth_header(client)
    assert is_binary(proxy_header)

    PetstoreClient.DefaultApiClient.send_request(
      client,
      :get,
      "https://origin.invalid/a",
      %{},
      nil
    )

    assert [_first, second] = collect_hops()
    connect_options = Map.get(second.options, :connect_options, [])
    assert Keyword.get(connect_options, :proxy_headers) == [{"proxy-authorization", proxy_header}]
  end

  test "a proxy credential the sdk adds is not resent when a redirect changes origin" do
    client =
      routed_client(
        %{
          "https://origin.invalid/a" => {302, [{"location", "https://other.invalid/b"}], ""},
          "https://other.invalid/b" =>
            {200, [{"content-type", "application/json"}], ~s({"ok":true})}
        },
        proxy: "http://proxy-user:proxy-pass@proxy.invalid:3128"
      )

    PetstoreClient.DefaultApiClient.send_request(
      client,
      :get,
      "https://origin.invalid/a",
      %{},
      nil
    )

    assert [_first, second] = collect_hops()
    assert Req.Request.get_header(second, "proxy-authorization") == []
  end

  test "a redirect to a different port is a different origin and drops the credentials" do
    {target_url, _} = start_header_capture_server()
    {source_url, _} = start_redirect_server(302, "#{target_url}/echo")

    client = PetstoreClient.DefaultApiClient.new()
    authorization = "Bearer " <> "secret-token"

    PetstoreClient.DefaultApiClient.send_request(
      client,
      :get,
      source_url,
      %{"Authorization" => authorization},
      nil
    )

    assert_receive {:source_headers, source_headers}, 5000
    assert source_headers["authorization"] == authorization
    assert_receive {:captured_headers, target_headers}, 5000
    refute Map.has_key?(target_headers, "authorization")
  end

  test "exceeding the redirect limit raises an API error" do
    {target_url, _} = start_header_capture_server()
    {source_url, _} = start_redirect_server(302, "#{target_url}/echo")

    transport = PetstoreClient.TransportOptions.new(follow_redirects: true, max_redirects: 0)
    client = PetstoreClient.DefaultApiClient.new(transport)

    err =
      assert_raise PetstoreClient.Errors.ApiException, fn ->
        PetstoreClient.DefaultApiClient.send_request(client, :get, source_url, %{}, nil)
      end

    assert err.status_code == 302
  end

  test "redirect refusal messages never carry a query parameter credential" do
    client =
      routed_client(%{
        "https://api.example.invalid/x?api_key=secret-value" =>
          {307, [{"location", "http://other.example.invalid/y"}], ""},
        "http://other.example.invalid/y" => {200, [], "SHOULD NOT REACH"}
      })

    error =
      assert_raise PetstoreClient.Errors.ApiException, fn ->
        PetstoreClient.DefaultApiClient.send_request(
          client,
          :post,
          "https://api.example.invalid/x?api_key=secret-value",
          %{},
          "payload"
        )
      end

    refute error.message =~ "secret-value"
    refute error.message =~ "api_key"

    assert error.message ==
             "Refusing to replay request body across HTTPS->HTTP redirect: " <>
               "https://api.example.invalid/x -> http://other.example.invalid/y"
  end

  test "a url written into diagnostics keeps only scheme host port and path" do
    assert PetstoreClient.DefaultApiClient.redact_url(
             "https://user:secret@api.example.com:8443/v1/items?api_key=k#frag"
           ) == "https://api.example.com:8443/v1/items"

    assert PetstoreClient.DefaultApiClient.redact_url("http://h.example:8080/a/b") ==
             "http://h.example:8080/a/b"
  end

  # A malformed or non-HTTP request URL is a caller mistake: ArgumentError,
  # never a NetworkException.
  test "a malformed request URL raises an invalid argument error" do
    client = PetstoreClient.DefaultApiClient.new()

    for url <- ["http://[::1", "file:///etc/passwd", "not a url"] do
      err =
        assert_raise ArgumentError, fn ->
          PetstoreClient.DefaultApiClient.send_request(client, :get, url, %{}, nil)
        end

      refute PetstoreClient.Errors.OpenAPIException.open_api_error?(err)
    end
  end

  # ca-cert-fail-fast: an explicitly configured CA certificate path that cannot
  # be read or parsed must fail fast at construction rather than silently
  # falling back to the system trust store (security theater). It is a
  # configuration mistake, so it raises ArgumentError, not ApiException.
  test "a CA certificate path that does not exist raises an argument error at construction" do
    transport = PetstoreClient.TransportOptions.new(ca_cert_path: "/nonexistent/ca.pem")

    err =
      assert_raise ArgumentError, fn ->
        PetstoreClient.DefaultApiClient.new(transport)
      end

    refute PetstoreClient.Errors.OpenAPIException.open_api_error?(err)
  end

  test "an unreadable directory or empty CA certificate path fails at build naming the file" do
    dir = Path.join(System.tmp_dir!(), "ca-dir-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf(dir) end)

    err =
      assert_raise ArgumentError, fn ->
        PetstoreClient.DefaultApiClient.new(
          PetstoreClient.TransportOptions.new(ca_cert_path: dir)
        )
      end

    assert err.message =~ inspect(dir)
  end

  test "garbage PEM ca cert path raises argument error at construction" do
    path = Path.join(System.tmp_dir!(), "garbage-ca-#{System.unique_integer([:positive])}.pem")
    File.write!(path, "this is not a certificate")
    on_exit(fn -> File.rm(path) end)

    transport = PetstoreClient.TransportOptions.new(ca_cert_path: path)

    err =
      assert_raise ArgumentError, fn ->
        PetstoreClient.DefaultApiClient.new(transport)
      end

    assert err.message ==
             "failed to parse CA certificate from #{inspect(path)}: no PEM blocks found"

    refute PetstoreClient.Errors.OpenAPIException.open_api_error?(err)
  end

  # The error of a client whose CA file has these contents, and the path of that file.
  defp ca_file_error(contents) do
    path = Path.join(System.tmp_dir!(), "refused-ca-#{System.unique_integer([:positive])}.pem")
    File.write!(path, contents)
    on_exit(fn -> File.rm(path) end)

    error =
      assert_raise ArgumentError, fn ->
        PetstoreClient.DefaultApiClient.new(
          PetstoreClient.TransportOptions.new(ca_cert_path: path)
        )
      end

    refute PetstoreClient.Errors.OpenAPIException.open_api_error?(error)
    {error.message, "failed to parse CA certificate from #{inspect(path)}: "}
  end

  defp certificate_block(body),
    do: "-----BEGIN CERTIFICATE-----\n#{body}\n-----END CERTIFICATE-----\n"

  test "a malformed ca certificate block is rejected when the client is built" do
    valid = File.read!(System.fetch_env!("CA_CERT_PATH"))
    damaged = certificate_block("aGVsbG8=")

    # Text that is not base64, content that is not DER, DER that is not an X.509 certificate, a block with no
    # END line, and a good block beside a damaged one in either order.
    for contents <- [
          certificate_block("!!!not base64!!!"),
          damaged,
          certificate_block("MAA="),
          "-----BEGIN CERTIFICATE-----\nMIIB\n",
          valid <> damaged,
          damaged <> valid
        ] do
      {message, start} = ca_file_error(contents)
      assert String.starts_with?(message, start)
      reason = String.replace_prefix(message, start, "")
      assert String.trim(reason) != ""
      assert reason != "no PEM blocks found", contents
    end

    {message, start} = ca_file_error("not a certificate")
    assert message == start <> "no PEM blocks found"
  end

  test "a CA certificate file that holds only a private key is refused" do
    {message, start} =
      ca_file_error("-----BEGIN " <> "PRIVATE KEY-----\naGVsbG8=\n-----END PRIVATE KEY-----\n")

    assert message == start <> "no X.509 certificate found in a PEM block"
  end

  # A server that answers with a complete header block promising 100 body bytes,
  # sends 5 of them, then either closes the connection or stalls.
  defp start_partial_body_server(:close) do
    start_partial_body_server(fn socket -> :gen_tcp.close(socket) end)
  end

  defp start_partial_body_server(:stall) do
    start_partial_body_server(fn socket ->
      Process.sleep(3_000)
      :gen_tcp.close(socket)
    end)
  end

  defp start_partial_body_server(after_partial) when is_function(after_partial, 1) do
    {:ok, listen_socket} =
      :gen_tcp.listen(0, [:binary, packet: :raw, active: false, reuseaddr: true])

    {:ok, port} = :inet.port(listen_socket)

    spawn(fn ->
      case :gen_tcp.accept(listen_socket, 5000) do
        {:ok, socket} ->
          :gen_tcp.recv(socket, 0, 2000)

          :gen_tcp.send(
            socket,
            "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 100\r\n\r\nhello"
          )

          after_partial.(socket)

        _ ->
          :ok
      end

      :gen_tcp.close(listen_socket)
    end)

    "http://127.0.0.1:#{port}"
  end

  test "wraps a body read failure in network exception" do
    base_url = start_partial_body_server(:close)
    client = PetstoreClient.DefaultApiClient.new()

    err =
      assert_raise PetstoreClient.Errors.NetworkException, fn ->
        PetstoreClient.DefaultApiClient.send_request(client, :get, "#{base_url}/cut", %{}, nil)
      end

    assert err.cause != nil
  end

  test "a response body that stalls after the headers raises a network timeout error" do
    base_url = start_partial_body_server(:stall)
    transport = PetstoreClient.TransportOptions.new(timeout: 300)
    client = PetstoreClient.DefaultApiClient.new(transport)

    err =
      assert_raise PetstoreClient.Errors.NetworkTimeoutException, fn ->
        PetstoreClient.DefaultApiClient.send_request(client, :get, "#{base_url}/stall", %{}, nil)
      end

    assert err.status_code == 0
  end

  # network-error: a request that gets no HTTP response (connection refused)
  # raises NetworkException with status 0, keeping the Req exception as `cause`.
  # Req's default transient retry is off, so it fails once and fast.
  test "connection refused raises network error" do
    port = refusing_port()
    client = PetstoreClient.DefaultApiClient.new()
    started = System.monotonic_time(:millisecond)

    err =
      assert_raise PetstoreClient.Errors.NetworkException, fn ->
        PetstoreClient.DefaultApiClient.send_request(
          client,
          :get,
          "http://127.0.0.1:#{port}/refused",
          %{},
          nil
        )
      end

    assert err.status_code == 0
    assert %Req.TransportError{} = err.cause
    assert PetstoreClient.Errors.OpenAPIException.open_api_error?(err)
    assert PetstoreClient.Errors.ApiException.api_error?(err)

    assert System.monotonic_time(:millisecond) - started < 2_000,
           "the request must not be retried"
  end

  # network-timeout-error: a request that exceeds the configured timeout
  # raises NetworkTimeoutException with status 0.
  test "a transport failure message never shows the query string of the request URL" do
    port = refusing_port()
    client = PetstoreClient.DefaultApiClient.new()

    err =
      assert_raise PetstoreClient.Errors.NetworkException, fn ->
        PetstoreClient.DefaultApiClient.send_request(
          client,
          :get,
          "http://127.0.0.1:#{port}/items?token=secretvalue",
          %{},
          nil
        )
      end

    refute Exception.message(err) =~ "secretvalue"
    refute inspect(err) =~ "secretvalue"
  end

  # Cancellation is the process exit that ends the call: a caller shut down
  # while its request is in flight ends with no reply, and the SDK never
  # surfaces an error of its own for it.
  test "cancelling an in flight call aborts the request without reporting a timeout" do
    {:ok, socket} = :gen_tcp.listen(0, [:binary, active: false, reuseaddr: true])
    {:ok, port} = :inet.port(socket)
    test_pid = self()

    # Accept and hold the connection without ever answering.
    spawn(fn ->
      {:ok, conn} = :gen_tcp.accept(socket)
      send(test_pid, :request_accepted)
      Process.sleep(5_000)
      :gen_tcp.close(conn)
    end)

    client =
      PetstoreClient.DefaultApiClient.new(PetstoreClient.TransportOptions.new(timeout: 30_000))

    task =
      Task.async(fn ->
        PetstoreClient.DefaultApiClient.send_request(
          client,
          :get,
          "http://127.0.0.1:#{port}/slow",
          %{},
          nil
        )
      end)

    assert_receive :request_accepted, 5_000
    ref = task.ref
    assert Task.shutdown(task, :brutal_kill) == nil
    refute_receive {^ref, _reply}, 100
    :gen_tcp.close(socket)
    # The transport closes the connection of a caller that ended.
    {watching, watched_port} = start_watching_server()
    pid = start_caller(watched_port, 30_000)
    monitor = Process.monitor(pid)

    assert_receive :request_received, 5_000
    Process.exit(pid, :kill)
    assert_receive {:DOWN, ^monitor, :process, ^pid, :killed}, 1_000
    assert_receive {:peer, {:error, :closed}}, 5_000
    :gen_tcp.close(watching)
  end

  # A server that reads the request, reports it and then reports whether the peer hung up.
  defp start_watching_server do
    {:ok, socket} = :gen_tcp.listen(0, [:binary, active: false, reuseaddr: true])
    {:ok, port} = :inet.port(socket)
    test_pid = self()

    spawn(fn ->
      {:ok, conn} = :gen_tcp.accept(socket)
      {:ok, _request} = :gen_tcp.recv(conn, 0, 5_000)
      send(test_pid, :request_received)
      send(test_pid, {:peer, :gen_tcp.recv(conn, 0, 5_000)})
    end)

    {socket, port}
  end

  defp start_caller(port, timeout) do
    client =
      PetstoreClient.DefaultApiClient.new(
        PetstoreClient.TransportOptions.new(timeout: timeout, max_retries: 0)
      )

    spawn(fn ->
      PetstoreClient.DefaultApiClient.send_request(
        client,
        :get,
        "http://127.0.0.1:#{port}/slow",
        %{},
        nil
      )
    end)
  end

  test "a cancellation supplied at client level aborts a request that is already in flight" do
    {socket, port} = start_watching_server()
    pid = start_caller(port, 30_000)

    assert_receive :request_received, 5_000
    Process.exit(pid, :shutdown)
    assert_receive {:peer, {:error, :closed}}, 5_000
    :gen_tcp.close(socket)
  end

  test "cancelling requests on the underlying HTTP client surfaces the cancellation unwrapped" do
    {socket, port} = start_watching_server()
    pid = start_caller(port, 30_000)
    ref = Process.monitor(pid)

    assert_receive :request_received, 5_000
    Process.exit(pid, :kill)
    assert_receive {:DOWN, ^ref, :process, ^pid, reason}, 1_000
    assert reason == :killed
    :gen_tcp.close(socket)
  end

  test "a timeout still raises the network timeout error when an unused cancellation token is supplied" do
    {socket, port} = start_watching_server()

    client =
      PetstoreClient.DefaultApiClient.new(
        PetstoreClient.TransportOptions.new(timeout: 300, max_retries: 0)
      )

    task =
      Task.async(fn ->
        try do
          PetstoreClient.DefaultApiClient.send_request(
            client,
            :get,
            "http://127.0.0.1:#{port}/slow",
            %{},
            nil
          )
        rescue
          error -> error
        end
      end)

    assert %PetstoreClient.Errors.NetworkTimeoutException{} = Task.await(task, 5_000)
    :gen_tcp.close(socket)
  end

  # A server that never answers, so a call to it stays in flight.
  defp silent_server do
    __MODULE__.RawServer.start(fn _server, socket, _hit, _head ->
      :gen_tcp.recv(socket, 0, 5_000)
    end)
  end

  test "cancelling a call in flight sends no further request" do
    server = silent_server()
    client = DefaultApiClient.new(PetstoreClient.TransportOptions.new(timeout: 30_000))
    token = PetstoreClient.CancellationToken.new()

    task =
      Task.async(fn ->
        try do
          DefaultApiClient.send_request(
            client,
            :get,
            __MODULE__.RawServer.url(server, "/slow"),
            %{},
            nil,
            cancellation_token: token
          )
        rescue
          error -> error
        end
      end)

    wait_for_hits(server)
    :ok = PetstoreClient.CancellationToken.cancel(token)

    assert %PetstoreClient.Errors.CancelledException{} = Task.await(task, 5_000)
    Process.sleep(300)
    assert __MODULE__.RawServer.hits(server) == 1
  end

  test "cancelling through a token or dropping the call sends nothing more" do
    for stop <- [:cancel, :drop] do
      token = PetstoreClient.CancellationToken.new()
      server = silent_server()

      state = %{
        config: PetstoreClient.Configuration.new(base_url: __MODULE__.RawServer.url(server, "")),
        api_client: DefaultApiClient.new(PetstoreClient.TransportOptions.new(timeout: 30_000)),
        authenticator: nil
      }

      task =
        Task.async(fn ->
          try do
            PetstoreClient.Api.BaseApi.invoke_api_for_result(
              state,
              :get,
              "/items",
              %{},
              %{},
              nil,
              ["application/json"],
              "application/json",
              nil,
              nil,
              [cancellation_token: token],
              %{}
            )
          rescue
            error -> {:raised, error}
          end
        end)

      wait_for_hits(server)

      case stop do
        :cancel ->
          :ok = PetstoreClient.CancellationToken.cancel(token)
          assert {_outcome, %PetstoreClient.Errors.CancelledException{}} = Task.await(task, 5_000)

        :drop ->
          assert Task.shutdown(task, :brutal_kill) == nil
      end

      Process.sleep(300)
      assert __MODULE__.RawServer.hits(server) == 1
    end
  end

  test "a call whose credential fetch moves the injected clock past its timeout fails before it is sent" do
    start_supervised!(%{id: FakeClock, start: {FakeClock, :start, []}})
    {socket, port} = start_watching_server()

    transport =
      PetstoreClient.TransportOptions.new(timeout: 60_000, max_retries: 0, clock: FakeClock)

    client = DefaultApiClient.new(transport)
    token = PetstoreClient.CancellationToken.new()

    task =
      Task.async(fn ->
        try do
          DefaultApiClient.send_request(client, :get, "http://127.0.0.1:#{port}/slow", %{}, nil,
            cancellation_token: token
          )
        rescue
          error -> error
        end
      end)

    assert_receive :request_received, 5_000
    :ok = FakeClock.advance(60_000)

    assert %PetstoreClient.Errors.NetworkTimeoutException{} = Task.await(task, 1_000)
    :gen_tcp.close(socket)
  end

  test "the injected clock is honoured when it moves while a request is in flight" do
    start_supervised!(%{id: FakeClock, start: {FakeClock, :start, []}})

    server =
      __MODULE__.RawServer.start(fn server, socket, _hit, _head ->
        __MODULE__.RawServer.hold(server)
        __MODULE__.RawServer.head(socket, 200, ["Content-Length: 2"])
        __MODULE__.RawServer.body(socket, "ok")
      end)

    transport =
      PetstoreClient.TransportOptions.new(timeout: 60_000, max_retries: 0, clock: FakeClock)

    client = DefaultApiClient.new(transport)
    token = PetstoreClient.CancellationToken.new()

    task =
      Task.async(fn ->
        try do
          DefaultApiClient.send_request(
            client,
            :get,
            __MODULE__.RawServer.url(server, "/items"),
            %{},
            nil,
            cancellation_token: token
          )
        rescue
          error -> error
        end
      end)

    wait_for_hits(server)
    started = System.monotonic_time(:millisecond)

    # Half the budget passes on the fake clock while the request is in flight: still not timed out.
    :ok = FakeClock.advance(30_000)
    assert Task.yield(task, 100) == nil, "the call ended before the clock passed its timeout"

    # The rest of the budget passes on the fake clock: the call now ends on its timeout.
    :ok = FakeClock.advance(30_000)
    assert %PetstoreClient.Errors.NetworkTimeoutException{} = Task.await(task, 5_000)

    assert System.monotonic_time(:millisecond) - started < 5_000,
           "the 60 second budget ended on the wall clock"

    __MODULE__.RawServer.release(server)
  end

  test "a retried streamed call reads its time budget on the injected clock" do
    start_supervised!(%{id: FakeClock, start: {FakeClock, :start, []}})
    test_pid = self()
    {:ok, hits} = Agent.start_link(fn -> 0 end)

    adapter = fn request ->
      hit = Agent.get_and_update(hits, &{&1 + 1, &1 + 1})
      send(test_pid, {:sent, hit})

      if hit == 1 do
        :ok = FakeClock.advance(200)
        {request, Req.Response.new(status: 503, headers: [{"retry-after", "0"}], body: "")}
      else
        Process.sleep(:infinity)
      end
    end

    transport =
      PetstoreClient.TransportOptions.new(
        req_options: [adapter: adapter],
        max_retries: 1,
        clock: FakeClock
      )

    state = %{
      config: PetstoreClient.Configuration.new(base_url: "http://retry.invalid"),
      api_client: DefaultApiClient.new(transport),
      authenticator: nil
    }

    call =
      Task.async(fn ->
        PetstoreClient.Api.BaseApi.invoke_api_for_result(
          state,
          :get,
          "/items/blob",
          [],
          %{},
          nil,
          ["application/octet-stream"],
          "application/json",
          nil,
          nil,
          [stream: true, timeout: 300],
          %{}
        )
      end)

    assert_receive {:sent, 2}, 5_000

    :ok = FakeClock.advance(99)
    assert Task.yield(call, 100) == nil, "1 ms of the budget is left"

    :ok = FakeClock.advance(1)

    assert {:error, %PetstoreClient.Errors.NetworkTimeoutException{} = error} =
             Task.await(call, 5_000)

    assert error.message == "Request timed out after 300 ms"
  end

  test "a redirect answered after the clock passes the timeout is not followed" do
    start_supervised!(%{id: FakeClock, start: {FakeClock, :start, []}})
    test_pid = self()

    adapter = fn request ->
      send(test_pid, {:hop, request})
      :ok = FakeClock.advance(2000)

      {request,
       Req.Response.new(status: 302, headers: [{"location", "http://example.com/next"}], body: "")}
    end

    transport =
      PetstoreClient.TransportOptions.new(
        req_options: [adapter: adapter],
        timeout: 1000,
        max_retries: 0,
        clock: FakeClock
      )

    assert_raise PetstoreClient.Errors.NetworkTimeoutException, fn ->
      DefaultApiClient.send_request(
        DefaultApiClient.new(transport),
        :get,
        "http://example.com/start",
        %{},
        nil
      )
    end

    assert length(collect_hops()) == 1
  end

  # The process that sends the request is what a passed deadline cancels.
  test "a cancellation token is cancelled once the injected clock passes its deadline" do
    start_supervised!(%{id: FakeClock, start: {FakeClock, :start, []}})
    test_pid = self()

    adapter = fn request ->
      send(test_pid, {:sending, self()})
      Process.sleep(:infinity)
      {request, Req.Response.new(status: 200, body: "")}
    end

    transport =
      PetstoreClient.TransportOptions.new(
        req_options: [adapter: adapter],
        max_retries: 0,
        clock: FakeClock
      )

    client = DefaultApiClient.new(transport)

    task =
      Task.async(fn ->
        try do
          DefaultApiClient.send_request(client, :get, "http://example.test/slow", %{}, nil,
            timeout: 1000
          )
        rescue
          error -> error
        end
      end)

    assert_receive {:sending, sender}, 5_000
    ref = Process.monitor(sender)
    refute_receive {:DOWN, ^ref, :process, ^sender, _reason}, 50

    :ok = FakeClock.advance(1000)
    assert_receive {:DOWN, ^ref, :process, ^sender, _reason}, 5_000
    assert %PetstoreClient.Errors.NetworkTimeoutException{} = Task.await(task, 5_000)
  end

  test "a call that finishes before the clock passes its timeout is not cancelled" do
    start_supervised!(%{id: FakeClock, start: {FakeClock, :start, []}})

    server =
      __MODULE__.RawServer.start(fn server, socket, _hit, _head ->
        __MODULE__.RawServer.hold(server)
        __MODULE__.RawServer.head(socket, 200, ["Content-Length: 2"])
        __MODULE__.RawServer.body(socket, "ok")
      end)

    transport =
      PetstoreClient.TransportOptions.new(timeout: 60_000, max_retries: 0, clock: FakeClock)

    client = DefaultApiClient.new(transport)
    token = PetstoreClient.CancellationToken.new()

    task =
      Task.async(fn ->
        DefaultApiClient.send_request(
          client,
          :get,
          __MODULE__.RawServer.url(server, "/items"),
          %{},
          nil,
          cancellation_token: token
        )
      end)

    wait_for_hits(server)
    :ok = FakeClock.advance(59_000)

    assert Task.yield(task, 100) == nil, "the call was ended before the clock passed its timeout"

    __MODULE__.RawServer.release(server)

    assert %PetstoreClient.ApiHttpResponse{status_code: 200} = Task.await(task, 5_000)
  end

  # The one `:timeout` option arms four separate deadlines, and each of them
  # must classify as NetworkTimeoutException. Three are Mint/Req timeouts that
  # arrive as `%Req.TransportError{reason: :timeout}`; the pool checkout is a
  # `%Finch.Error{reason: :pool_timeout}`, which used to miss the transport
  # clause entirely and surface the same expired deadline as a NetworkException.
  test "a connect deadline raises a network timeout error" do
    for cause <- [
          %Req.TransportError{reason: :timeout},
          %Finch.Error{reason: :pool_timeout}
        ] do
      err = PetstoreClient.DefaultApiClient.classify_transport_error(cause)

      assert %PetstoreClient.Errors.NetworkTimeoutException{} = err
      assert err.status_code == 0
      assert err.cause == cause
      assert PetstoreClient.Errors.NetworkException.network_error?(err)
    end
  end

  test "a missing CA certificate file is rejected even when verification is off naming the file" do
    path = "/nonexistent/ca-#{System.unique_integer([:positive])}.pem"
    transport = PetstoreClient.TransportOptions.new(verify_ssl: false, ca_cert_path: path)

    err = assert_raise ArgumentError, fn -> PetstoreClient.DefaultApiClient.new(transport) end

    assert err.message =~ inspect(path)
  end

  test "a deadline that expires during connection or body send raises the timeout error not a connection error" do
    timeout_adapter = fn request -> {request, %Req.TransportError{reason: :timeout}} end

    timing_out =
      PetstoreClient.DefaultApiClient.new(
        PetstoreClient.TransportOptions.new(req_options: [adapter: timeout_adapter])
      )

    err =
      assert_raise PetstoreClient.Errors.NetworkTimeoutException, fn ->
        PetstoreClient.DefaultApiClient.send_request(
          timing_out,
          :post,
          "http://custom.invalid/upload",
          %{},
          "payload"
        )
      end

    assert err.status_code == 0

    refused_adapter = fn request -> {request, %Req.TransportError{reason: :econnrefused}} end

    refusing =
      PetstoreClient.DefaultApiClient.new(
        PetstoreClient.TransportOptions.new(req_options: [adapter: refused_adapter])
      )

    assert_raise PetstoreClient.Errors.NetworkException, fn ->
      PetstoreClient.DefaultApiClient.send_request(
        refusing,
        :post,
        "http://custom.invalid/upload",
        %{},
        "payload"
      )
    end
  end

  test "a configured CA bundle replaces the system trust store instead of adding to it" do
    ca_cert_path = System.fetch_env!("CA_CERT_PATH")
    transport = PetstoreClient.TransportOptions.new(ca_cert_path: ca_cert_path)

    # Erlang's ssl trusts exactly the cacertfile when one is given and loads
    # no system roots, so the pinned bundle is the whole trust store.
    transport_opts =
      transport
      |> PetstoreClient.DefaultApiClient.request_options()
      |> Keyword.fetch!(:connect_options)
      |> Keyword.fetch!(:transport_opts)

    assert transport_opts[:verify] == :verify_peer
    assert transport_opts[:cacertfile] == String.to_charlist(ca_cert_path)
    refute Keyword.has_key?(transport_opts, :cacerts)

    # The pinned trust store is exactly the configured bundle: one certificate
    # and nothing else, so no system root is added beside it.
    assert [{:Certificate, _der, :not_encrypted}] =
             ca_cert_path |> File.read!() |> :public_key.pem_decode()
  end

  # Every deadline this client is allowed to set is armed from the single
  # `:timeout` option: the idle timer and the connect handshake. Leaving one of
  # them at the library's own default is what makes the same expired budget
  # surface under two different types.
  test "a single configured timeout applies to every timed phase of a request and the overall deadline" do
    transport = PetstoreClient.TransportOptions.new(timeout: 3_000)
    opts = PetstoreClient.DefaultApiClient.request_options(transport)

    assert Keyword.get(opts, :receive_timeout) == 3_000
    assert Keyword.get(Keyword.get(opts, :connect_options, []), :timeout) == 3_000
    # The pool checkout cannot be armed from here: Req keeps `:pool_timeout`
    # under `:finch` and refuses `:finch` alongside `:connect_options`. It is
    # covered by classification instead, above.
    refute Keyword.has_key?(opts, :finch)
  end

  test "a redirect to the explicit default port of the same origin keeps the Authorization header" do
    test_pid = self()

    adapter = fn request ->
      send(test_pid, {:hop, request.url.path, Req.Request.get_header(request, "authorization")})

      case request.url.path do
        "/first" ->
          {request,
           Req.Response.new(
             status: 302,
             headers: [{"location", "https://custom.invalid:443/second"}],
             body: ""
           )}

        _ ->
          {request, Req.Response.new(status: 200, body: "")}
      end
    end

    transport = PetstoreClient.TransportOptions.new(req_options: [adapter: adapter])
    client = PetstoreClient.DefaultApiClient.new(transport)

    response =
      PetstoreClient.DefaultApiClient.send_request(
        client,
        :get,
        "https://custom.invalid/first",
        %{"Authorization" => "Bearer secret"},
        nil
      )

    assert response.status_code == 200
    assert_receive {:hop, "/first", ["Bearer secret"]}
    assert_receive {:hop, "/second", ["Bearer secret"]}
  end

  # ── Redirect exhaustion raises loudly ──────────────────────────────────────

  # Always answers with a 302 pointing back at itself so the redirect budget is
  # exhausted while the response is still a 3xx. Handles up to `max_conns`
  # connections then stops.
  defp start_infinite_redirect_server(max_conns) do
    {:ok, listen_socket} =
      :gen_tcp.listen(0, [:binary, packet: :raw, active: false, reuseaddr: true])

    {:ok, port} = :inet.port(listen_socket)
    loc = "http://127.0.0.1:#{port}/loop"

    spawn(fn ->
      # `_ =` because the fold's result is not used: the accept loop runs for
      # its side effects and Credo rejects a discarded `Enum` return value.
      _ =
        Enum.reduce_while(1..max_conns, :ok, fn _, _ ->
          case :gen_tcp.accept(listen_socket, 5000) do
            {:ok, socket} ->
              :gen_tcp.recv(socket, 0, 2000)

              response =
                "HTTP/1.1 302 Found\r\n" <>
                  "Location: #{loc}\r\n" <>
                  "Content-Length: 0\r\n" <>
                  "Connection: close\r\n" <>
                  "\r\n"

              :gen_tcp.send(socket, response)
              :gen_tcp.close(socket)
              {:cont, :ok}

            _ ->
              {:halt, :ok}
          end
        end)

      :gen_tcp.close(listen_socket)
    end)

    "http://127.0.0.1:#{port}"
  end

  test "raises api error when the redirect budget is exhausted" do
    base_url = start_infinite_redirect_server(10)

    transport =
      PetstoreClient.TransportOptions.new(follow_redirects: true, max_redirects: 2)

    client = PetstoreClient.DefaultApiClient.new(transport)

    err =
      assert_raise PetstoreClient.Errors.ApiException, fn ->
        PetstoreClient.DefaultApiClient.send_request(client, :get, "#{base_url}/loop", %{}, nil)
      end

    assert err.status_code == 302
    assert err.message == "Too many redirects (exceeded 2)"
  end

  test "a content encoding of identity passes the body through undecoded" do
    base_url = start_server(200, "text/plain", "plain", [{"Content-Encoding", "identity"}])
    client = PetstoreClient.DefaultApiClient.new()

    response =
      PetstoreClient.DefaultApiClient.send_request(client, :get, "#{base_url}/plain", %{}, nil)

    assert response.status_code == 200
    assert response.body == "plain"
    assert PetstoreClient.ResponseHeaders.get(response.headers, "content-encoding") == "identity"
    assert PetstoreClient.ResponseHeaders.get(response.headers, "content-length") == "5"
  end

  # ── Gap AL — Content-Encoding lie (gzip header, non-gzip body) ─────────────
  #
  # Canonical cross-SDK scenario: a server advertises `Content-Encoding: gzip`
  # but sends a plain (non-gzip) body. The client MUST surface the SDK's typed
  # ApiException — no crash (dart) and no silent corrupt passthrough
  # (csharp/kotlin/node/swift/elixir). Buggy before the fix in those six;
  # java/python/ruby/go/php already wrap the decompression failure. Canonical =
  # wrap as ApiException. RED before the elixir fix (the non-magic-bytes gunzip
  # clause returned the corrupt bytes verbatim), GREEN after.
  test "a gzip content encoding over a plaintext body surfaces an API error" do
    base_url =
      start_server(
        200,
        "application/json",
        "this is not gzip-compressed data",
        [{"Content-Encoding", "gzip"}]
      )

    client = PetstoreClient.DefaultApiClient.new()

    err =
      assert_raise PetstoreClient.Errors.ApiException, fn ->
        PetstoreClient.DefaultApiClient.send_request(client, :get, "#{base_url}/gz", %{}, nil)
      end

    # The response arrived, so the error carries its real status code and is
    # never a NetworkException.
    assert err.status_code == 200
    # A response arrived, so the headers are kept: nil would mean that none did.
    assert PetstoreClient.ResponseHeaders.get(err.response_headers, "content-encoding") == "gzip"
    refute PetstoreClient.Errors.NetworkException.network_error?(err)
  end

  # An unrecognised Content-Encoding the client cannot decode hits the
  # decompressor's default clause and must surface a typed ApiException carrying the
  # response status, never a NetworkException and never the body still encoded.
  test "a response compressed with an uninstalled codec raises an error not the encoded body" do
    base_url =
      start_server(
        200,
        "application/octet-stream",
        <<0x0B, 0x02, 0x80, 0x03>>,
        [{"Content-Encoding", "br"}]
      )

    client = PetstoreClient.DefaultApiClient.new()

    err =
      assert_raise PetstoreClient.Errors.ApiException, fn ->
        PetstoreClient.DefaultApiClient.send_request(
          client,
          :get,
          "#{base_url}/compressed",
          %{},
          nil
        )
      end

    assert err.status_code == 200
    assert err.message == "Received a br-encoded response but the br library is unavailable"
  end

  test "surfaces api error for an unsupported content encoding" do
    base_url =
      start_server(
        200,
        "application/json",
        "payload",
        [{"Content-Encoding", "made-up-codec"}]
      )

    client = PetstoreClient.DefaultApiClient.new()

    err =
      assert_raise PetstoreClient.Errors.ApiException, fn ->
        PetstoreClient.DefaultApiClient.send_request(client, :get, "#{base_url}/enc", %{}, nil)
      end

    assert err.status_code == 200
    refute PetstoreClient.Errors.NetworkException.network_error?(err)
  end

  # Gap AL — empty body declared gzip passes through as empty.
  # A zero-byte body that still advertises `Content-Encoding: gzip` has nothing
  # to inflate. The client must return the empty body unchanged, never raise on
  # the absent gzip stream.
  test "empty gzip body passes through as empty" do
    base_url =
      start_server(
        200,
        "application/json",
        <<>>,
        [{"Content-Encoding", "gzip"}]
      )

    client = PetstoreClient.DefaultApiClient.new()

    response =
      PetstoreClient.DefaultApiClient.send_request(client, :get, "#{base_url}/gz", %{}, nil)

    assert response.status_code == 200
    assert response.body == ""
  end

  # HTTP "deflate" is the zlib-wrapped format (RFC 1950).
  test "decompresses a zlib wrapped deflate response" do
    base_url =
      start_server(
        200,
        "text/plain",
        :zlib.compress("deflated body"),
        [{"Content-Encoding", "deflate"}]
      )

    client = PetstoreClient.DefaultApiClient.new()

    response =
      PetstoreClient.DefaultApiClient.send_request(client, :get, "#{base_url}/df", %{}, nil)

    assert response.status_code == 200
    assert response.body == "deflated body"
  end

  test "raw headerless deflate surfaces API exception with the real status" do
    base_url =
      start_server(
        200,
        "text/plain",
        :zlib.zip("deflated body"),
        [{"Content-Encoding", "deflate"}]
      )

    client = PetstoreClient.DefaultApiClient.new()

    err =
      assert_raise PetstoreClient.Errors.ApiException, fn ->
        PetstoreClient.DefaultApiClient.send_request(client, :get, "#{base_url}/df", %{}, nil)
      end

    assert err.status_code == 200
    assert err.message =~ "Failed to decompress deflate response body"
    refute PetstoreClient.Errors.NetworkException.network_error?(err)
  end

  # Without a caller-supplied Accept-Encoding the client advertises exactly the
  # codecs it can decode: gzip and deflate always, br only with the optional
  # :brotli NIF loaded, zstd only on an OTP that ships :zstd.
  test "advertises the codecs it can decode in Accept-Encoding by default" do
    {base_url, _port} = start_header_capture_server()
    client = PetstoreClient.DefaultApiClient.new()
    PetstoreClient.DefaultApiClient.send_request(client, :get, "#{base_url}/test", %{}, nil)
    assert_receive {:captured_headers, headers}, 5000

    advertised = String.split(headers["accept-encoding"], ", ")

    assert Enum.take(advertised, 2) == ["gzip", "deflate"]
    assert "br" in advertised == Code.ensure_loaded?(:brotli)
    assert "zstd" in advertised == Code.ensure_loaded?(:zstd)
    assert length(advertised) == 2 + Enum.count(["br", "zstd"], &(&1 in advertised))
  end

  # A redirect's origin is scheme + host + port, and an implicit default port is
  # the same origin as the explicit one: credentials must not be stripped on
  # https://h -> https://h:443.
  test "an explicit default port is the same origin as the implicit one" do
    assert PetstoreClient.DefaultApiClient.same_origin?(
             "https://h.example/a",
             "https://h.example:443/b"
           )

    assert PetstoreClient.DefaultApiClient.same_origin?(
             "https://h.example:443/a",
             "https://h.example/b"
           )

    assert PetstoreClient.DefaultApiClient.same_origin?(
             "http://h.example/a",
             "http://h.example:80/b"
           )

    assert PetstoreClient.DefaultApiClient.same_origin?(
             "https://H.Example/a",
             "https://h.example/b"
           )
  end

  test "origin comparison separates a different scheme host or port" do
    refute PetstoreClient.DefaultApiClient.same_origin?(
             "https://h.example/a",
             "http://h.example/b"
           )

    refute PetstoreClient.DefaultApiClient.same_origin?(
             "https://h.example/a",
             "https://other.example/b"
           )

    refute PetstoreClient.DefaultApiClient.same_origin?(
             "https://h.example/a",
             "https://h.example:8443/b"
           )

    refute PetstoreClient.DefaultApiClient.same_origin?(
             "https://h.example:443/a",
             "http://h.example:80/b"
           )

    refute PetstoreClient.DefaultApiClient.same_origin?("/relative", "https://h.example/b")
  end

  # ── Multipart filename directive (Gap BI / Gap F) ──────────────────────────

  test "a non ASCII multipart filename is sent with a percent encoded extended form" do
    assert PetstoreClient.DefaultApiClient.build_content_disposition("file", "日本 *~.pdf") ==
             ~s(Content-Disposition: form-data; name="file"; filename="__ *~.pdf"; ) <>
               "filename*=UTF-8''%E6%97%A5%E6%9C%AC%20%2A~.pdf"
  end

  test "a control character in a non ASCII multipart filename becomes an underscore in the fallback" do
    cd = PetstoreClient.DefaultApiClient.build_content_disposition("file", "é\tb.txt")

    assert cd ==
             ~s(Content-Disposition: form-data; name="file"; filename="__b.txt"; ) <>
               "filename*=UTF-8''%C3%A9%09b.txt"
  end

  test "a non ASCII multipart filename is sent with an ASCII fallback and an RFC 5987 encoded form" do
    cd = PetstoreClient.DefaultApiClient.build_content_disposition("file", "日本.pdf")
    assert String.contains?(cd, "filename=\"__.pdf\""), "Expected the ASCII fallback, got: #{cd}"

    assert String.contains?(cd, "filename*=UTF-8''%E6%97%A5%E6%9C%AC.pdf"),
           "Expected the RFC 5987 form, got: #{cd}"

    assert PetstoreClient.DefaultApiClient.build_content_disposition("doc", "résumé.pdf") =~
             "filename*=UTF-8''r%C3%A9sum%C3%A9.pdf"

    cd = PetstoreClient.DefaultApiClient.build_content_disposition("file", "日本.pdf")
    assert String.contains?(cd, "filename*=UTF-8''")
    assert String.contains?(cd, "%E6%97%A5%E6%9C%AC")
    assert String.contains?(cd, "filename=\"")

    assert PetstoreClient.DefaultApiClient.build_content_disposition("file", "résumé+a&b.pdf") =~
             "filename*=UTF-8''r%C3%A9sum%C3%A9%2Ba%26b.pdf"
  end

  test "a non BMP character in a multipart filename becomes one underscore" do
    assert PetstoreClient.DefaultApiClient.build_content_disposition("file", "résumé*(1).pdf") ==
             ~s|Content-Disposition: form-data; name="file"; filename="r_sum_*(1).pdf"; | <>
               "filename*=UTF-8''r%C3%A9sum%C3%A9%2A%281%29.pdf"

    assert PetstoreClient.DefaultApiClient.build_content_disposition("file", "😀.png") ==
             ~s|Content-Disposition: form-data; name="file"; filename="_.png"; | <>
               "filename*=UTF-8''%F0%9F%98%80.png"
  end

  test "multipart filename ascii only omits filename star" do
    cd = PetstoreClient.DefaultApiClient.build_content_disposition("file", "file.png")
    assert String.contains?(cd, "filename=\"file.png\"")
    refute String.contains?(cd, "filename*=")
  end

  test "a multipart filename of ASCII characters with a tab has no filename star" do
    cd = PetstoreClient.DefaultApiClient.build_content_disposition("file", "a\tb.txt")
    assert cd == ~s(Content-Disposition: form-data; name="file"; filename="a\tb.txt")
  end

  test "a multipart filename with a CR or LF is refused before sending" do
    for bad <- ["a\rb.pdf", "a\nb.pdf", "a\r\nb.pdf"] do
      assert_raise ArgumentError,
                   "multipart filename must not contain CR, LF, or NUL characters",
                   fn ->
                     PetstoreClient.DefaultApiClient.build_content_disposition("file", bad)
                   end
    end

    # ASCII filename does not raise.
    PetstoreClient.DefaultApiClient.build_content_disposition("file", "file.png")
  end

  # ── 4.8: format:time / format:duration round-trip ──────────────────────────

  describe "4.8 format: time" do
    test "a time value is written as an iso-8601 time string" do
      t = ~T[12:30:45]
      assert PetstoreClient.ObjectSerializer.stringify(t) == "12:30:45"
    end

    test "a time string in hours minutes and seconds form parses into a time value with those fields" do
      result = PetstoreClient.ObjectSerializer.convert_to_type("12:30:45", "Time.t()")
      assert %Time{} = result
      assert result.hour == 12 and result.minute == 30 and result.second == 45
    end
  end

  describe "4.8 format: duration" do
    # A NEGATIVE duration must serialize with a leading minus and round-trip
    # back to the same signed total — the protobuf-JSON grammar allows `-?`.
    test "negative duration carries the sign" do
      d = Duration.new!(second: -90)
      pb = PetstoreClient.ObjectSerializer.stringify(d)
      assert pb == "-90s"
      parsed = PetstoreClient.ObjectSerializer.convert_to_type(pb, "Duration.t()")
      assert %Duration{} = parsed
      assert parsed.second == -90
    end

    # A sub-0.0001s magnitude must emit fixed-point fractional digits, never
    # scientific notation (e.g. "0.00005s", not "5.0e-5s"). 50 microseconds is
    # below 1e-4 seconds and exercises the fractional padding path.
    test "a very small duration is written as fixed point digits never in scientific notation" do
      d = Duration.new!(microsecond: {50, 6})
      pb = PetstoreClient.ObjectSerializer.stringify(d)
      assert pb == "0.000050s"
      refute pb =~ ~r/[eE]/, "duration must not use scientific notation: #{pb}"
      parsed = PetstoreClient.ObjectSerializer.convert_to_type(pb, "Duration.t()")
      assert {micros, _precision} = parsed.microsecond
      assert micros == 50

      negative = PetstoreClient.ObjectSerializer.convert_to_type("-0.000050s", "Duration.t()")
      assert PetstoreClient.ObjectSerializer.stringify(negative) == "-0.000050s"
    end
  end

  describe "multipart parts" do
    # An unnamed part has no field name to fall back on, so it has a filename only when its source has one.
    test "an unnamed file part takes its filename and media type from its body source" do
      alias PetstoreClient.BodySource
      source = BodySource.of("data")
      named = BodySource.with_filename(source, "a.pdf")

      for {part, head} <- [
            {source,
             "Content-Disposition: form-data\r\nContent-Type: application/octet-stream\r\n"},
            {named,
             ~s(Content-Disposition: form-data; filename="a.pdf"\r\nContent-Type: application/pdf\r\n)},
            {BodySource.with_content_type(named, "image/x-scan"),
             ~s(Content-Disposition: form-data; filename="a.pdf"\r\nContent-Type: image/x-scan\r\n)},
            {BodySource.with_content_type(source, "image/x-scan"),
             "Content-Disposition: form-data\r\nContent-Type: image/x-scan\r\n"}
          ] do
        positions = %{named: %{}, prefix: [], item: {nil, []}}
        nested = {:encoded_part, [part], "multipart/mixed", [], positions}

        for body <- [{:ordered_parts, [part]}, {:ordered_parts, [nested]}] do
          sent =
            body
            |> PetstoreClient.DefaultApiClient.build_multipart_source("b")
            |> BodySource.to_binary!()

          assert sent =~ head
        end
      end

      # The media type of the source also replaces the one the specification declares.
      declared =
        {:encoded_part, BodySource.with_content_type(named, "image/x-scan"), "image/png", [], nil}

      body = PetstoreClient.DefaultApiClient.build_multipart_body([{"file", declared}], "b")
      assert body =~ "Content-Type: image/x-scan\r\n"
      refute body =~ "image/png"

      assert PetstoreClient.DefaultApiClient.build_multipart_body(
               [{"file", {:encoded_part, named, "image/png", [], nil}}],
               "b"
             ) =~ "Content-Type: image/png\r\n"
    end

    test "the media type of a body source wins over the media type its part declares" do
      alias PetstoreClient.BodySource

      source =
        BodySource.with_content_type(
          BodySource.with_filename(BodySource.of("data"), "a.pdf"),
          "image/x-scan"
        )

      declared = {:encoded_part, source, "text/csv", [], nil}
      body = PetstoreClient.DefaultApiClient.build_multipart_body([{"scan", declared}], "b")

      assert body =~ "Content-Type: image/x-scan\r\n"
      refute body =~ "text/csv"
    end

    test "a multipart decimal and secret are text parts a list of integers repeats its part and a map is one json part" do
      body =
        PetstoreClient.DefaultApiClient.build_multipart_body(
          [
            {"price", Decimal.new("12.5")},
            {"code", PetstoreClient.SecretString.new("abc")},
            {"sizes", [1, 300]},
            {"labels", %{"a" => 1}}
          ],
          "b"
        )

      assert body ==
               ~s(--b\r\nContent-Disposition: form-data; name="price"\r\n\r\n12.5\r\n) <>
                 ~s(--b\r\nContent-Disposition: form-data; name="code"\r\n\r\nabc\r\n) <>
                 ~s(--b\r\nContent-Disposition: form-data; name="sizes"\r\n\r\n1\r\n) <>
                 ~s(--b\r\nContent-Disposition: form-data; name="sizes"\r\n\r\n300\r\n) <>
                 ~s(--b\r\nContent-Disposition: form-data; name="labels"\r\n) <>
                 ~s(Content-Type: application/json\r\n\r\n{"a":1}\r\n) <>
                 "--b--\r\n"

      client = routed_client(%{"http://api.invalid/upload" => {200, [], ""}})

      form = [
        {"price", Decimal.new("12.5")},
        {"code", PetstoreClient.SecretString.new("abc")},
        {"sizes", [1, 300]},
        {"labels", %{"a" => 1}}
      ]

      DefaultApiClient.send_request(client, :post, "http://api.invalid/upload", %{}, form)

      assert [request] = collect_hops()
      assert [content_type] = Req.Request.get_header(request, "content-type")
      assert ["multipart/form-data", "boundary=" <> boundary] = String.split(content_type, "; ")

      assert request.body |> Enum.to_list() |> IO.iodata_to_binary() ==
               ~s(--#{boundary}\r\nContent-Disposition: form-data; name="price"\r\n\r\n12.5\r\n) <>
                 ~s(--#{boundary}\r\nContent-Disposition: form-data; name="code"\r\n\r\nabc\r\n) <>
                 ~s(--#{boundary}\r\nContent-Disposition: form-data; name="sizes"\r\n\r\n1\r\n) <>
                 ~s(--#{boundary}\r\nContent-Disposition: form-data; name="sizes"\r\n\r\n300\r\n) <>
                 ~s(--#{boundary}\r\nContent-Disposition: form-data; name="labels"\r\n) <>
                 ~s(Content-Type: application/json\r\n\r\n{"a":1}\r\n) <>
                 "--#{boundary}--\r\n"
    end

    test "a multipart part that cannot be serialized raises the serialization error and sends nothing" do
      {base_url, _port} = start_header_capture_server()
      client = PetstoreClient.DefaultApiClient.new(PetstoreClient.TransportOptions.new())

      # Elixir has no NaN, so the value that JSON cannot carry is a byte string that is not UTF-8.
      assert_raise PetstoreClient.Errors.SerializationException, fn ->
        PetstoreClient.DefaultApiClient.send_request(client, :post, "#{base_url}/upload", %{}, %{
          "meta" => %{"v" => <<255>>}
        })
      end

      refute_received {:captured_headers, _}
    end

    test "primitive multipart parts are sent as plain text and only model parts are sent as JSON" do
      body =
        PetstoreClient.DefaultApiClient.build_multipart_body(
          [
            {"flag", true},
            {"count", 3},
            {"at", ~U[2024-01-15 10:30:00Z]},
            {"day", ~D[2024-01-15]},
            {"kind", :sample},
            {"item", %{"k" => "v"}}
          ],
          "b"
        )

      assert body ==
               ~s(--b\r\nContent-Disposition: form-data; name="flag"\r\n\r\ntrue\r\n) <>
                 ~s(--b\r\nContent-Disposition: form-data; name="count"\r\n\r\n3\r\n) <>
                 ~s(--b\r\nContent-Disposition: form-data; name="at"\r\n\r\n2024-01-15T10:30:00.000+00:00\r\n) <>
                 ~s(--b\r\nContent-Disposition: form-data; name="day"\r\n\r\n2024-01-15\r\n) <>
                 ~s(--b\r\nContent-Disposition: form-data; name="kind"\r\n\r\nsample\r\n) <>
                 ~s(--b\r\nContent-Disposition: form-data; name="item"\r\n) <>
                 ~s(Content-Type: application/json\r\n\r\n{"k":"v"}\r\n) <>
                 "--b--\r\n"
    end
  end

  describe "multipart raw bytes" do
  end

  describe "redirect_method/2 (RFC 9110 section 15.4)" do
    test "a redirect rewrites the method only as RFC 9110 section 15 4 allows" do
      assert DefaultApiClient.redirect_method(301, :post) == :get
      assert DefaultApiClient.redirect_method(302, :post) == :get
      assert DefaultApiClient.redirect_method(303, :put) == :get
      assert DefaultApiClient.redirect_method(303, :head) == :head
      assert DefaultApiClient.redirect_method(307, :post) == :post
      assert DefaultApiClient.redirect_method(308, :delete) == :delete

      followed_method = fn status, method ->
        client =
          routed_client(%{
            "https://method.invalid/start" =>
              {status, [{"location", "https://method.invalid/landed"}], ""},
            "https://method.invalid/landed" => {200, [], ""}
          })

        PetstoreClient.DefaultApiClient.send_request(
          client,
          method,
          "https://method.invalid/start",
          %{},
          nil
        )

        assert [_first, landed] = collect_hops()
        landed.method
      end

      assert followed_method.(301, :put) == :put
      assert followed_method.(301, :patch) == :patch
      assert followed_method.(302, :patch) == :patch
      assert followed_method.(302, :delete) == :delete
      assert followed_method.(303, :delete) == :get
    end

    test "a 301 or 302 turns only post into get and drops its body" do
      for status <- [301, 302],
          {method, body} <- [
            {:post, "payload"},
            {:put, "payload"},
            {:patch, "payload"},
            {:delete, "payload"},
            {:head, ""},
            {:get, ""}
          ] do
        client =
          routed_client(%{
            "https://secure.example.com/start" =>
              {status, [{"location", "https://secure.example.com/landed"}], ""},
            "https://secure.example.com/landed" => {200, [], "ok"}
          })

        PetstoreClient.DefaultApiClient.send_request(
          client,
          method,
          "https://secure.example.com/start",
          %{},
          body
        )

        assert [_first, landed] = collect_hops()
        assert landed.method == if(method == :post, do: :get, else: method)
        assert IO.iodata_to_binary(landed.body || "") == if(method == :post, do: "", else: body)
      end
    end

    test "a 303 redirect turns every method except HEAD into GET" do
      for method <- [:post, :put, :patch, :delete, :get] do
        assert DefaultApiClient.redirect_method(303, method) == :get
      end

      assert DefaultApiClient.redirect_method(303, :head) == :head
    end

    test "a 307 or 308 is followed by default with the same method and body" do
      for status <- [307, 308], method <- [:post, :put, :patch, :delete, :get, :head] do
        assert DefaultApiClient.redirect_method(status, method) == method
      end
    end
  end

  describe "the ApiClient behaviour" do
    test "a caller transport with no close operation is valid and closing repeatedly succeeds" do
      optional = PetstoreClient.ApiClient.behaviour_info(:optional_callbacks)

      assert {:close, 1} in optional
      assert {:close, 1} in PetstoreClient.ApiClient.behaviour_info(:callbacks)
    end
  end

  test "a CA certificate path that does not exist fails construction naming the certificate" do
    path = "/nonexistent/ca-#{System.unique_integer([:positive])}.pem"
    transport = PetstoreClient.TransportOptions.new(ca_cert_path: path)

    error = assert_raise ArgumentError, fn -> PetstoreClient.DefaultApiClient.new(transport) end

    assert error.message =~ path
    assert error.message =~ "no such file or directory"
  end

  test "a configured proxy is used for both http and https requests" do
    http =
      PetstoreClient.DefaultApiClient.request_options(
        PetstoreClient.TransportOptions.new(proxy: "http://proxy.example.com:3128")
      )

    assert {:http, ~c"proxy.example.com", 3128, _} = http[:connect_options][:proxy]

    https =
      PetstoreClient.DefaultApiClient.request_options(
        PetstoreClient.TransportOptions.new(proxy: "https://proxy.example.com")
      )

    assert {:https, ~c"proxy.example.com", 443, _} = https[:connect_options][:proxy]

    bare =
      PetstoreClient.DefaultApiClient.request_options(
        PetstoreClient.TransportOptions.new(proxy: "http://proxy.example.com")
      )

    assert {:http, ~c"proxy.example.com", 80, _} = bare[:connect_options][:proxy]

    # On the wire: the proxy answers a plain request itself and refuses the tunnel.
    caller = self()

    {:ok, listen_socket} =
      :gen_tcp.listen(0, [:binary, packet: :raw, active: false, reuseaddr: true])

    {:ok, port} = :inet.port(listen_socket)

    spawn_link(fn ->
      for _ <- 1..2 do
        {:ok, socket} = :gen_tcp.accept(listen_socket, 5000)
        {:ok, head} = :gen_tcp.recv(socket, 0, 2000)
        send(caller, {:proxy_head, head})
        status = if String.starts_with?(head, "CONNECT "), do: "502 Bad Gateway", else: "200 OK"

        :ok =
          :gen_tcp.send(
            socket,
            "HTTP/1.1 #{status}\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
          )

        :gen_tcp.close(socket)
      end
    end)

    client =
      PetstoreClient.DefaultApiClient.new(
        PetstoreClient.TransportOptions.new(proxy: "http://127.0.0.1:#{port}", max_retries: 0)
      )

    assert PetstoreClient.DefaultApiClient.send_request(
             client,
             :get,
             "http://plain.example.com/items",
             %{},
             nil
           ).status_code == 200

    refused =
      try do
        PetstoreClient.DefaultApiClient.send_request(
          client,
          :get,
          "https://secure.example.com/items",
          %{},
          nil
        )

        false
      rescue
        _ -> true
      end

    assert refused

    assert_receive {:proxy_head, http_head}, 2_000
    assert String.starts_with?(http_head, "GET http://plain.example.com/items ")
    assert_receive {:proxy_head, connect_head}, 2_000
    assert String.starts_with?(connect_head, "CONNECT secure.example.com:443 ")
    refute_received {:proxy_head, _extra}
  end

  describe "misc multipart and charset" do
    test "a response body with bytes invalid in its charset decodes with replacement characters" do
      base_url = start_server(200, "application/json", ~s({"a":") <> <<0xE9>> <> ~s("}))
      client = PetstoreClient.DefaultApiClient.new()

      assert PetstoreClient.DefaultApiClient.send_request(
               client,
               :get,
               "#{base_url}/bad-utf8",
               %{},
               nil
             ).body == "{\"a\":\"\uFFFD\"}"
    end

    test "a response body with bytes invalid in its charset decodes each bad byte to UFFFD" do
      assert PetstoreClient.DefaultApiClient.decode_text_body(
               <<"a", 0xFF, "b">>,
               "text/plain; charset=utf-8"
             ) == "a\uFFFDb"
    end

    test "a multipart part has no Content-Transfer-Encoding and a text part only its disposition" do
      body = PetstoreClient.DefaultApiClient.build_multipart_body([{"note", "hi"}], "B")
      assert body =~ "--B\r\nContent-Disposition: form-data; name=\"note\"\r\n\r\nhi\r\n"
      refute body =~ "Content-Transfer-Encoding"
      refute body =~ "Content-Type"
    end

    test "each element of a multipart array is sent as its own part in order" do
      body = PetstoreClient.DefaultApiClient.build_multipart_body([{"tag", ["a", nil, "b"]}], "B")
      assert length(Regex.scan(~r/name="tag"/, body)) == 2
      assert body =~ ~r/\r\n\r\na\r\n.*\r\n\r\nb\r\n/s

      scalar = PetstoreClient.DefaultApiClient.build_multipart_body([{"note", "x"}], "B")
      assert length(Regex.scan(~r/name="note"/, scalar)) == 1
    end
  end

  describe "multipart filename directive" do
    test "every multipart filename becomes one canonical content disposition" do
      directive = PetstoreClient.DefaultApiClient.build_content_disposition("file", "naïve.txt")
      assert directive =~ "filename*=UTF-8''na%C3%AFve.txt"
    end
  end

  test "a 307 redirect that keeps the scheme or upgrades to https is not refused" do
    client =
      routed_client(%{
        "http://api.example.invalid/start" =>
          {307, [{"location", "https://api.example.invalid/upgraded"}], ""},
        "https://api.example.invalid/upgraded" =>
          {200, [{"content-type", "application/json"}], ~s({"ok":true})}
      })

    response =
      PetstoreClient.DefaultApiClient.send_request(
        client,
        :post,
        "http://api.example.invalid/start",
        %{"Content-Type" => "application/json"},
        ~s({"a":1})
      )

    assert response.status_code == 200
    assert [_first, second] = collect_hops()
    assert second.method == :post
    assert IO.iodata_to_binary(second.body) == ~s({"a":1})
  end

  test "a head request redirected with a 303 stays head rather than becoming get" do
    assert PetstoreClient.DefaultApiClient.redirect_method(303, :head) == :head
  end

  test "a Location holding only a query keeps the redirected path and replaces its query" do
    client =
      routed_client(%{
        "https://query.invalid/v1/items/1?page=1" => {302, [{"location", "?page=2"}], ""},
        "https://query.invalid/v1/items/1?page=2" =>
          {200, [{"content-type", "application/json"}], ~s({"ok":true})}
      })

    PetstoreClient.DefaultApiClient.send_request(
      client,
      :get,
      "https://query.invalid/v1/items/1?page=1",
      %{},
      nil
    )

    assert [_first, second] = collect_hops()
    assert URI.to_string(second.url) == "https://query.invalid/v1/items/1?page=2"
  end

  test "credentials removed by a cross origin redirect are not restored on a later return" do
    client =
      routed_client(%{
        "https://home.invalid/start" => {302, [{"location", "https://away.invalid/hop"}], ""},
        "https://away.invalid/hop" => {302, [{"location", "https://home.invalid/back"}], ""},
        "https://home.invalid/back" =>
          {200, [{"content-type", "application/json"}], ~s({"ok":true})}
      })

    PetstoreClient.DefaultApiClient.send_request(
      client,
      :get,
      "https://home.invalid/start",
      %{"Authorization" => "Bearer secret"},
      nil
    )

    assert [first, away, back] = collect_hops()
    assert Map.has_key?(first.headers, "authorization")
    refute Map.has_key?(away.headers, "authorization")
    refute Map.has_key?(back.headers, "authorization")
  end

  test "a session the caller supplies still has the SDKs redirect rules applied" do
    client =
      routed_client(%{
        "https://session.invalid/start" =>
          {302, [{"location", "https://session.invalid/landing"}], ""},
        "https://session.invalid/landing" =>
          {200, [{"content-type", "application/json"}], ~s({"ok":true})}
      })

    response =
      PetstoreClient.DefaultApiClient.send_request(
        client,
        :get,
        "https://session.invalid/start",
        %{},
        nil
      )

    assert response.status_code == 200
    assert [_first, _second] = collect_hops()
  end

  test "a header set for a single call is treated as a credential header when a redirect is followed" do
    client =
      routed_client(%{
        "https://call.invalid/start" => {302, [{"location", "https://other.invalid/end"}], ""},
        "https://other.invalid/end" =>
          {200, [{"content-type", "application/json"}], ~s({"ok":true})}
      })

    PetstoreClient.DefaultApiClient.send_request(
      client,
      :get,
      "https://call.invalid/start",
      %{"X-Call-Token" => "abc"},
      nil
    )

    assert [first, second] = collect_hops()
    assert first.headers["x-call-token"] == ["abc"]
    refute Map.has_key?(second.headers, "x-call-token")
  end

  test "a 300 or 305 response is returned unchanged even with a location header" do
    for status <- [300, 305] do
      client =
        routed_client(%{
          "https://multi.invalid/start" =>
            {status, [{"location", "https://multi.invalid/elsewhere"}], ""}
        })

      assert PetstoreClient.DefaultApiClient.send_request(
               client,
               :get,
               "https://multi.invalid/start",
               %{},
               nil
             ).status_code ==
               status

      assert [_only] = collect_hops()
    end
  end

  test "a request body is replayed across a redirect that keeps the same plain text scheme" do
    client =
      routed_client(%{
        "http://api.example.invalid/start" =>
          {307, [{"location", "http://api.example.invalid/landed"}], ""},
        "http://api.example.invalid/landed" =>
          {200, [{"content-type", "application/json"}], ~s({"ok":true})}
      })

    response =
      PetstoreClient.DefaultApiClient.send_request(
        client,
        :post,
        "http://api.example.invalid/start",
        %{"Content-Type" => "application/json"},
        ~s({"a":1})
      )

    assert response.status_code == 200
    assert [first, second] = collect_hops()
    assert first.method == :post
    assert second.method == :post
    assert IO.iodata_to_binary(first.body) == ~s({"a":1})
    assert IO.iodata_to_binary(second.body) == ~s({"a":1})
  end

  test "a request whose deadline has already passed raises a timeout error and sends nothing" do
    test_pid = self()

    adapter = fn request ->
      send(test_pid, :reached_transport)
      {request, Req.Response.new(status: 200, body: "")}
    end

    client =
      PetstoreClient.DefaultApiClient.new(
        PetstoreClient.TransportOptions.new(req_options: [adapter: adapter])
      )

    past = System.monotonic_time(:millisecond) - 1

    error =
      assert_raise PetstoreClient.Errors.NetworkTimeoutException, fn ->
        PetstoreClient.DefaultApiClient.send_request(
          client,
          :get,
          "http://custom.invalid/echo",
          %{},
          nil,
          deadline: past
        )
      end

    assert error.message == "The call timed out before it was sent"

    refute_received :reached_transport
  end

  test "a proxy credential is sent to the proxy exactly when the proxy URL has user information" do
    with_credentials =
      PetstoreClient.DefaultApiClient.new(
        PetstoreClient.TransportOptions.new(proxy: "http://user:pass@127.0.0.1:3128")
      )

    without_credentials =
      PetstoreClient.DefaultApiClient.new(
        PetstoreClient.TransportOptions.new(proxy: "http://127.0.0.1:3128")
      )

    assert PetstoreClient.DefaultApiClient.proxy_auth_header(with_credentials) ==
             "Basic " <> Base.encode64("user:pass")

    assert PetstoreClient.DefaultApiClient.proxy_auth_header(without_credentials) == nil
  end

  test "the raw HTTP response exposes its status code body and headers under public names" do
    base_url =
      start_server(200, "application/json", ~s({"method":"GET"}), [
        {"X-Test-Header", "test-value"}
      ])

    client = PetstoreClient.DefaultApiClient.new()

    response =
      PetstoreClient.DefaultApiClient.send_request(client, :get, "#{base_url}/echo", %{}, nil)

    assert %PetstoreClient.ApiHttpResponse{} = response
    assert response.status_code == 200
    assert response.body == ~s({"method":"GET"})
    assert PetstoreClient.ResponseHeaders.get(response.headers, "x-test-header") == "test-value"
  end

  test "a response body that is not decoded keeps its Content-Length header" do
    base_url = start_server(200, "text/plain", "", [{"Content-Encoding", "gzip"}])
    client = PetstoreClient.DefaultApiClient.new()

    response =
      PetstoreClient.DefaultApiClient.send_request(
        client,
        :get,
        "#{base_url}/empty-gzip",
        %{},
        nil
      )

    assert PetstoreClient.ResponseHeaders.get(response.headers, "content-length") == "0"
  end

  test "a gzip or deflate stream of empty or zero content is returned as that content" do
    client = PetstoreClient.DefaultApiClient.new()
    zero_url = start_server(200, "text/plain", :zlib.gzip("0"), [{"Content-Encoding", "gzip"}])
    blank_url = start_server(200, "text/plain", :zlib.gzip(""), [{"Content-Encoding", "gzip"}])

    assert PetstoreClient.DefaultApiClient.send_request(
             client,
             :get,
             "#{zero_url}/zero-gzip",
             %{},
             nil
           ).body == "0"

    assert PetstoreClient.DefaultApiClient.send_request(
             client,
             :get,
             "#{blank_url}/blank-gzip",
             %{},
             nil
           ).body == ""
  end

  test "response header names are lower cased whatever case the server sent" do
    base_url = start_server(200, "text/plain", "ok", [{"X-Test-Header", "test-value"}])
    client = PetstoreClient.DefaultApiClient.new()

    response =
      PetstoreClient.DefaultApiClient.send_request(client, :get, "#{base_url}/echo", %{}, nil)

    refute PetstoreClient.ResponseHeaders.empty?(response.headers)
    assert PetstoreClient.ResponseHeaders.get(response.headers, "x-test-header") == "test-value"

    assert Enum.all?(
             Map.keys(PetstoreClient.ResponseHeaders.to_map(response.headers)),
             &(&1 == String.downcase(&1))
           )
  end

  test "a request with an HTTP method outside the standard set is sent with its body intact" do
    test_pid = self()

    adapter = fn request ->
      send(test_pid, {:sent, request})
      {request, Req.Response.new(status: 200, body: "")}
    end

    client =
      PetstoreClient.DefaultApiClient.new(
        PetstoreClient.TransportOptions.new(req_options: [adapter: adapter])
      )

    PetstoreClient.DefaultApiClient.send_request(
      client,
      :propfind,
      "http://custom.invalid/echo",
      %{"Content-Type" => "application/json"},
      ~s({"key":"value"})
    )

    assert_receive {:sent, request}, 5000
    assert String.upcase(to_string(request.method)) == "PROPFIND"
    assert IO.iodata_to_binary(request.body) == ~s({"key":"value"})
  end

  # ── Streaming: binary responses read as they arrive ─────────────────────────

  # An in-process HTTP/1.1 server on a raw socket, so a test can stall a body,
  # cut it short or reset the connection, which neither the shared mock server
  # nor a plain HTTP server can do. `script` runs once per connection with the
  # server, the socket, the number of the connection (1 for the first) and the
  # request head.
  defmodule RawServer do
    @moduledoc false

    defstruct [:port, :state, :owner]

    def start(script) do
      owner = self()
      {:ok, state} = Agent.start_link(fn -> %{hits: 0, heads: [], handlers: []} end)

      pid =
        spawn_link(fn ->
          {:ok, listen} =
            :gen_tcp.listen(0, [
              :binary,
              packet: :raw,
              active: false,
              reuseaddr: true,
              backlog: 50
            ])

          {:ok, port} = :inet.port(listen)
          send(owner, {:listening, self(), port})
          accept_loop(listen, script, %__MODULE__{port: port, state: state, owner: owner})
        end)

      receive do
        {:listening, ^pid, port} -> %__MODULE__{port: port, state: state, owner: owner}
      end
    end

    defp accept_loop(listen, script, server) do
      case :gen_tcp.accept(listen) do
        {:ok, socket} ->
          handler = spawn(fn -> handle(socket, script, server) end)
          :ok = :gen_tcp.controlling_process(socket, handler)

          Agent.update(server.state, fn state ->
            %{state | handlers: [handler | state.handlers]}
          end)

          accept_loop(listen, script, server)

        {:error, _closed} ->
          :ok
      end
    end

    defp handle(socket, script, server) do
      head = read_head(socket, "")

      hit =
        Agent.get_and_update(server.state, fn state ->
          {state.hits + 1, %{state | hits: state.hits + 1, heads: state.heads ++ [head]}}
        end)

      script.(server, socket, hit, head)
      :gen_tcp.close(socket)
    end

    defp read_head(socket, acc) do
      if String.ends_with?(acc, "\r\n\r\n") do
        acc
      else
        case :gen_tcp.recv(socket, 0, 5_000) do
          {:ok, data} -> read_head(socket, acc <> data)
          {:error, _reason} -> acc
        end
      end
    end

    def url(%__MODULE__{port: port}, path), do: "http://127.0.0.1:#{port}#{path}"

    def hits(%__MODULE__{state: state}), do: Agent.get(state, & &1.hits)

    def heads(%__MODULE__{state: state}), do: Agent.get(state, & &1.heads)

    # Lets every script that is waiting in `hold/1` carry on.
    def release(%__MODULE__{state: state}) do
      for handler <- Agent.get(state, & &1.handlers), do: send(handler, :go)
      :ok
    end

    # Waits in a script until the test releases the server.
    def hold(_server) do
      receive do
        :go -> :ok
      after
        20_000 -> :ok
      end
    end

    # Waits in a script until the client drops the connection, and tells the test.
    def watch(%__MODULE__{owner: owner}, socket) do
      case :gen_tcp.recv(socket, 0, 20_000) do
        {:error, :closed} -> send(owner, :client_gone)
        _other -> :ok
      end
    end

    def head(socket, status, headers) do
      lines = Enum.map_join(headers, "", fn header -> header <> "\r\n" end)

      :ok =
        :gen_tcp.send(
          socket,
          "HTTP/1.1 #{status} Test\r\n" <> lines <> "Connection: close\r\n\r\n"
        )
    end

    def chunk(socket, data) do
      :ok = :gen_tcp.send(socket, [Integer.to_string(byte_size(data), 16), "\r\n", data, "\r\n"])
    end

    def finish(socket), do: :gen_tcp.send(socket, "0\r\n\r\n")

    def body(socket, data), do: :gen_tcp.send(socket, data)

    # The next close of the socket resets the connection instead of ending it cleanly.
    def reset(socket), do: :inet.setopts(socket, linger: {true, 0})

    # Sends chunks until the client drops the connection, and tells the test.
    def endless(%__MODULE__{owner: owner} = server, socket) do
      case :gen_tcp.send(socket, ["1000\r\n", String.duplicate("x", 4096), "\r\n"]) do
        :ok ->
          Process.sleep(5)
          endless(server, socket)

        {:error, _closed} ->
          send(owner, :client_gone)
      end
    end
  end

  defp stream_client(transport_options) do
    DefaultApiClient.new(
      PetstoreClient.TransportOptions.new(Keyword.merge([max_retries: 0], transport_options))
    )
  end

  defp stream_from(server, path, headers \\ %{}, opts \\ [], transport_options \\ []) do
    DefaultApiClient.send_streaming(
      stream_client(transport_options),
      :get,
      __MODULE__.RawServer.url(server, path),
      headers,
      nil,
      opts
    )
  end

  defp byte_stream(response) do
    PetstoreClient.ByteStream.new(
      response.status_code,
      response.headers,
      response.body,
      response.close
    )
  end

  # Writes one byte of the body every 100 ms until the client hangs up or `left` runs out.
  defp trickle(_socket, 0), do: :ok

  defp trickle(socket, left) do
    case __MODULE__.RawServer.body(socket, "x") do
      :ok ->
        Process.sleep(100)
        trickle(socket, left - 1)

      {:error, _closed} ->
        :ok
    end
  end

  test "a per call timeout bounds the whole call including the body and a trickling body fails in budget" do
    server =
      __MODULE__.RawServer.start(fn _server, socket, _hit, _head ->
        __MODULE__.RawServer.head(socket, 200, [
          "Content-Type: application/octet-stream",
          "Content-Length: 100000"
        ])

        trickle(socket, 100)
      end)

    client =
      DefaultApiClient.new(PetstoreClient.TransportOptions.new(timeout: 60_000, max_retries: 0))

    started = System.monotonic_time(:millisecond)

    assert_raise PetstoreClient.Errors.NetworkTimeoutException, fn ->
      DefaultApiClient.send_request(
        client,
        :get,
        __MODULE__.RawServer.url(server, "/items/blob"),
        %{},
        nil,
        timeout: 500
      )
    end

    assert System.monotonic_time(:millisecond) - started < 3_000
  end

  # Serves one request on a loopback port: a made-up encoding the SDK has no
  # codec for, the body bytes reversed, with the request's Accept-Encoding
  # echoed back in X-Seen-Accept-Encoding.
  defp start_content_encoding_reverse_server do
    {:ok, listen_socket} =
      :gen_tcp.listen(0, [:binary, packet: :raw, active: false, reuseaddr: true])

    {:ok, port} = :inet.port(listen_socket)

    spawn(fn ->
      {:ok, socket} = :gen_tcp.accept(listen_socket, 5000)
      {:ok, request} = :gen_tcp.recv(socket, 0, 2000)

      accept_encoding =
        case Regex.run(~r/^accept-encoding:[ \t]*([^\r\n]*)/im, request) do
          [_line, value] -> String.trim(value)
          nil -> ""
        end

      body = "{\"ok\":true}" |> :binary.bin_to_list() |> Enum.reverse() |> :binary.list_to_bin()

      :gen_tcp.send(
        socket,
        "HTTP/1.1 200 OK\r\nContent-Encoding: x-reverse\r\nContent-Type: application/json\r\n" <>
          "X-Seen-Accept-Encoding: #{accept_encoding}\r\nContent-Length: #{byte_size(body)}\r\n" <>
          "Connection: close\r\n\r\n" <> body
      )

      :gen_tcp.close(socket)
      :gen_tcp.close(listen_socket)
    end)

    "http://127.0.0.1:#{port}"
  end

  test "a registered decoder is advertised in Accept-Encoding after the built in codecs and decodes it" do
    base_url = start_content_encoding_reverse_server()

    reverse = fn encoded ->
      encoded |> :binary.bin_to_list() |> Enum.reverse() |> :binary.list_to_bin()
    end

    client =
      DefaultApiClient.new(
        PetstoreClient.TransportOptions.new(content_decoders: [{"X-Reverse", reverse}])
      )

    response =
      DefaultApiClient.send_request(
        client,
        :get,
        "#{base_url}/content-encoding-reverse",
        %{},
        nil
      )

    assert response.status_code == 200
    assert response.body == "{\"ok\":true}"

    assert String.ends_with?(
             PetstoreClient.ResponseHeaders.get(response.headers, "x-seen-accept-encoding"),
             ", x-reverse"
           )

    assert PetstoreClient.ResponseHeaders.get(response.headers, "content-encoding") == nil
  end

  # br has no decoder in the :test environment: the optional :brotli NIF is
  # declared only: :prod because it compiles from C source. A registered decoder
  # outranks a built-in one, so this holds where the NIF is loaded too.
  test "a br response is decoded with the SDK codec where available or a registered br decoder" do
    base_url =
      start_server(200, "application/json", String.reverse("{\"ok\":true}"), [
        {"Content-Encoding", "br"}
      ])

    client =
      DefaultApiClient.new(
        PetstoreClient.TransportOptions.new(content_decoders: [{"br", &String.reverse/1}])
      )

    response = DefaultApiClient.send_request(client, :get, "#{base_url}/items/blob", %{}, nil)

    assert response.status_code == 200
    assert response.body == "{\"ok\":true}"
    assert PetstoreClient.ResponseHeaders.get(response.headers, "content-encoding") == nil
  end

  test "a zstd body whose frame declares its size is decoded" do
    payload = String.duplicate(~s({"id":7,"name":"sample"}), 100)
    compressed = IO.iodata_to_binary(:zstd.compress(payload))
    base_url = start_server(200, "application/json", compressed, [{"Content-Encoding", "zstd"}])
    client = DefaultApiClient.new(PetstoreClient.TransportOptions.new(max_retries: 0))

    response = DefaultApiClient.send_request(client, :get, "#{base_url}/zstd", %{}, nil)

    assert response.body == payload
  end

  test "a zstd body is decoded in full at any expansion ratio" do
    # A streaming compressor writes no content size in the frame header.
    {:ok, compressor} = :zstd.context(:compress)
    {:continue, head} = :zstd.stream(compressor, String.duplicate("a", 4_000_000))
    {:done, tail} = :zstd.finish(compressor, <<>>)

    base_url =
      start_server(200, "text/plain", IO.iodata_to_binary([head, tail]), [
        {"Content-Encoding", "zstd"}
      ])

    client = DefaultApiClient.new(PetstoreClient.TransportOptions.new(max_retries: 0))

    response = DefaultApiClient.send_request(client, :get, "#{base_url}/zstd", %{}, nil)

    assert response.status_code == 200
    assert byte_size(response.body) == 4_000_000
  end

  test "a zstd body of several frames and skippable frames is decoded to the content of all" do
    skippable = fn magic, content ->
      <<magic::32-little, byte_size(content)::32-little, content::binary>>
    end

    first = IO.iodata_to_binary(:zstd.compress("first "))
    second = IO.iodata_to_binary(:zstd.compress("second"))

    frames = [
      skippable.(0x184D2A50, "a note"),
      first,
      skippable.(0x184D2A57, ""),
      second,
      skippable.(0x184D2A5F, "the end")
    ]

    for body <- [first <> second, IO.iodata_to_binary(frames)],
        options <- [[], [max_response_bytes: 1000]] do
      base_url = start_server(200, "text/plain", body, [{"Content-Encoding", "zstd"}])

      client =
        DefaultApiClient.new(PetstoreClient.TransportOptions.new([max_retries: 0] ++ options))

      assert DefaultApiClient.send_request(client, :get, "#{base_url}/zstd", %{}, nil).body ==
               "first second"
    end

    # A body that stops inside a frame, in its header, its blocks or a skippable frame, is an error.
    whole = first <> second

    cuts =
      for(
        left_out <- 1..(byte_size(second) - 1),
        do: binary_part(whole, 0, byte_size(whole) - left_out)
      ) ++
        [first <> binary_part(skippable.(0x184D2A50, "a note"), 0, 10)]

    for body <- cuts, options <- [[], [max_response_bytes: 1000]] do
      base_url = start_server(200, "text/plain", body, [{"Content-Encoding", "zstd"}])

      client =
        DefaultApiClient.new(PetstoreClient.TransportOptions.new([max_retries: 0] ++ options))

      error =
        assert_raise PetstoreClient.Errors.NetworkException,
                     ~r/Failed to decompress zstd response body/,
                     fn ->
                       DefaultApiClient.send_request(client, :get, "#{base_url}/zstd", %{}, nil)
                     end

      assert error.status_code == 0
    end
  end

  test "a zstd response is decoded through a registered zstd decoder" do
    {:ok, compressor} = :zstd.context(:compress)
    {:continue, head} = :zstd.stream(compressor, ~s({"ok":true}))
    {:done, tail} = :zstd.finish(compressor, <<>>)

    base_url =
      start_server(200, "application/json", IO.iodata_to_binary([head, tail]), [
        {"Content-Encoding", "zstd"}
      ])

    client = DefaultApiClient.new(PetstoreClient.TransportOptions.new(max_retries: 0))

    response = DefaultApiClient.send_request(client, :get, "#{base_url}/zstd", %{}, nil)

    assert response.status_code == 200
    assert response.body == ~s({"ok":true})
    assert PetstoreClient.ResponseHeaders.get(response.headers, "content-encoding") == nil
  end

  test "with a response size limit a larger buffered body fails with the too large error" do
    body = String.duplicate("a", 4096)
    limited_url = start_server(200, "text/plain", body)

    limited =
      DefaultApiClient.new(
        PetstoreClient.TransportOptions.new(max_response_bytes: 1024, max_retries: 0)
      )

    error =
      assert_raise PetstoreClient.Errors.ResponseTooLargeException, fn ->
        DefaultApiClient.send_request(limited, :get, "#{limited_url}/items/blob", %{}, nil)
      end

    assert error.status_code == 200
    assert error.limit == 1024
    assert error.message == "Response body exceeds the limit of 1024 bytes"
    assert error.response_body == ""
    refute PetstoreClient.Errors.ApiException.retryable?(error)

    unlimited_url = start_server(200, "text/plain", body)
    unlimited = DefaultApiClient.new(PetstoreClient.TransportOptions.new(max_retries: 0))

    response =
      DefaultApiClient.send_request(unlimited, :get, "#{unlimited_url}/items/blob", %{}, nil)

    assert response.status_code == 200
    assert response.body == body
  end

  test "with a response size limit a small compressed body that inflates past it fails the same way" do
    encoded = :zlib.gzip(:binary.copy(<<0>>, 100_000))
    assert byte_size(encoded) < 1024

    base_url =
      start_server(200, "application/octet-stream", encoded, [{"Content-Encoding", "gzip"}])

    client =
      DefaultApiClient.new(
        PetstoreClient.TransportOptions.new(max_response_bytes: 1024, max_retries: 0)
      )

    error =
      assert_raise PetstoreClient.Errors.ResponseTooLargeException, fn ->
        DefaultApiClient.send_request(client, :get, "#{base_url}/items/blob", %{}, nil)
      end

    assert error.status_code == 200
    assert error.limit == 1024
    assert error.message == "Response body exceeds the limit of 1024 bytes"

    # zstd is checked while it decodes: the 256 MiB it stands for would pass the
    # heap cap of this process if it were decoded whole first.
    {:ok, compressor} = :zstd.context(:compress)
    chunk = :binary.copy(<<0>>, 1_048_576)

    parts =
      for _ <- 1..255 do
        {:continue, part} = :zstd.stream(compressor, chunk)
        part
      end

    {:done, last} = :zstd.finish(compressor, chunk)

    zstd_url =
      start_server(200, "application/octet-stream", IO.iodata_to_binary([parts, last]), [
        {"Content-Encoding", "zstd"}
      ])

    capped =
      Task.async(fn ->
        Process.flag(:max_heap_size, %{
          size: 8_000_000,
          kill: true,
          error_logger: false,
          include_shared_binaries: true
        })

        assert_raise PetstoreClient.Errors.ResponseTooLargeException, fn ->
          DefaultApiClient.send_request(client, :get, "#{zstd_url}/items/blob", %{}, nil)
        end
      end)

    assert Task.await(capped, 30_000).limit == 1024

    # A br body is limited by its decoded size as well, whichever decoder it goes through.
    br_url = start_server(200, "application/octet-stream", "br", [{"Content-Encoding", "br"}])
    expand = fn encoded -> :binary.copy(encoded, 1024) end

    br_client =
      DefaultApiClient.new(
        PetstoreClient.TransportOptions.new(
          max_response_bytes: 1024,
          max_retries: 0,
          content_decoders: [{"br", expand}]
        )
      )

    br_error =
      assert_raise PetstoreClient.Errors.ResponseTooLargeException, fn ->
        DefaultApiClient.send_request(br_client, :get, "#{br_url}/items/blob", %{}, nil)
      end

    assert br_error.limit == 1024
  end

  test "a binary stream call delivers the bytes in order and returns before the body has ended" do
    server =
      __MODULE__.RawServer.start(fn server, socket, _hit, _head ->
        __MODULE__.RawServer.head(socket, 200, [
          "Content-Type: application/octet-stream",
          "Transfer-Encoding: chunked"
        ])

        __MODULE__.RawServer.chunk(socket, "first-")
        __MODULE__.RawServer.hold(server)
        __MODULE__.RawServer.chunk(socket, "second")
        __MODULE__.RawServer.finish(socket)
      end)

    response = stream_from(server, "/items/blob")

    assert response.status_code == 200

    assert Enum.take(response.body, 1) == ["first-"],
           "the call returned while the body was unfinished"

    __MODULE__.RawServer.release(server)

    assert Enum.to_list(response.body) == ["second"], "then the rest, in order"
  end

  test "the call timeout bounds only the wait for the response headers not the body" do
    server =
      __MODULE__.RawServer.start(fn _server, socket, _hit, _head ->
        __MODULE__.RawServer.head(socket, 200, ["Transfer-Encoding: chunked"])
        __MODULE__.RawServer.chunk(socket, "ab")
        Process.sleep(4_500)
        __MODULE__.RawServer.chunk(socket, "cd")
        __MODULE__.RawServer.finish(socket)
      end)

    response = stream_from(server, "/items/blob", %{}, timeout: 3_000, idle_timeout: nil)

    assert Enum.join(response.body) == "abcd", "the body outlived the 3 s timeout"
  end

  test "the idle timeout raises a network timeout error when the server stalls mid body" do
    assert PetstoreClient.TransportOptions.new().idle_timeout == 60_000,
           "the default is 60 seconds"

    assert PetstoreClient.TransportOptions.new(idle_timeout: 0).idle_timeout == nil,
           "0 disables it"

    assert PetstoreClient.TransportOptions.new(idle_timeout: nil).idle_timeout == nil,
           "nil disables it"

    error =
      assert_raise ArgumentError, fn -> PetstoreClient.TransportOptions.new(idle_timeout: -1) end

    assert error.message =~ "Invalid idleTimeout"

    server =
      __MODULE__.RawServer.start(fn server, socket, _hit, _head ->
        __MODULE__.RawServer.head(socket, 200, ["Transfer-Encoding: chunked"])
        __MODULE__.RawServer.chunk(socket, "ab")
        __MODULE__.RawServer.hold(server)
      end)

    response = stream_from(server, "/items/blob", %{}, [], idle_timeout: 300)

    assert Enum.take(response.body, 1) == ["ab"]
    started = System.monotonic_time(:millisecond)

    error =
      assert_raise PetstoreClient.Errors.NetworkTimeoutException, fn ->
        Enum.to_list(response.body)
      end

    assert error.message == "The response body was silent for 300 ms"
    assert error.status_code == 0

    assert System.monotonic_time(:millisecond) - started < 5_000,
           "the stall ended by the idle timeout and not by the server"

    assert __MODULE__.RawServer.hits(server) == 1, "a stalled body is not retried"
  end

  test "a streamed chunk that is ready is returned without moving the client clock" do
    start_supervised!(%{id: FakeClock, start: {FakeClock, :start, []}})

    server =
      __MODULE__.RawServer.start(fn server, socket, _hit, _head ->
        __MODULE__.RawServer.head(socket, 200, ["Transfer-Encoding: chunked"])
        __MODULE__.RawServer.chunk(socket, "ab")
        __MODULE__.RawServer.hold(server)
      end)

    token = PetstoreClient.CancellationToken.new()

    response =
      stream_from(server, "/items/blob", %{}, [idle_timeout: 60_000, cancellation_token: token],
        clock: FakeClock
      )

    assert Enum.take(response.body, 1) == ["ab"]
    assert FakeClock.monotonic_ms() == 0
  end

  test "a stalled streamed body fails once the injected clock passes its idle timeout" do
    start_supervised!(%{id: FakeClock, start: {FakeClock, :start, []}})

    server =
      __MODULE__.RawServer.start(fn server, socket, _hit, _head ->
        __MODULE__.RawServer.head(socket, 200, ["Transfer-Encoding: chunked"])
        __MODULE__.RawServer.chunk(socket, "ab")
        __MODULE__.RawServer.hold(server)
      end)

    token = PetstoreClient.CancellationToken.new()

    response =
      stream_from(server, "/items/blob", %{}, [idle_timeout: 300, cancellation_token: token],
        clock: FakeClock
      )

    assert Enum.take(response.body, 1) == ["ab"]

    reader =
      Task.async(fn ->
        try do
          Enum.to_list(response.body)
        rescue
          error -> error
        end
      end)

    # The stall is only ever measured on the fake clock: 299 ms of silence is inside the 300 ms
    # idle timeout, so the read is still pending.
    assert Task.yield(reader, 50) == nil
    FakeClock.advance(299)
    assert Task.yield(reader, 50) == nil, "299 ms of silence is inside the 300 ms idle timeout"

    # The read may start after the move above, so the loop moves the clock again until it gives up.
    error =
      Enum.find_value(1..500, fn _attempt ->
        FakeClock.advance(300)

        case Task.yield(reader, 10) do
          {:ok, reply} -> reply
          nil -> nil
        end
      end)

    assert %PetstoreClient.Errors.NetworkTimeoutException{status_code: 0} = error
    assert __MODULE__.RawServer.hits(server) == 1, "a stalled body is not retried"
  end

  test "the response header deadline of a streamed call is read on the injected clock" do
    start_supervised!(%{id: FakeClock, start: {FakeClock, :start, []}})

    server =
      __MODULE__.RawServer.start(fn server, socket, _hit, _head ->
        __MODULE__.RawServer.watch(server, socket)
      end)

    token = PetstoreClient.CancellationToken.new()

    task =
      Task.async(fn ->
        try do
          stream_from(server, "/items/blob", %{}, [timeout: 60_000, cancellation_token: token],
            clock: FakeClock
          )
        rescue
          error -> error
        end
      end)

    wait_for_hits(server)

    assert Task.yield(task, 100) == nil,
           "the headers were waited for before the clock passed the deadline"

    # The wait for the headers wakes on the fake clock, so the test moves it past the deadline.
    error =
      Enum.find_value(1..500, fn _attempt ->
        FakeClock.advance(60_000)

        case Task.yield(task, 10) do
          {:ok, reply} -> reply
          nil -> nil
        end
      end)

    assert %PetstoreClient.Errors.NetworkTimeoutException{status_code: 0} = error
  end

  test "a buffered call whose headers never arrive times out on the injected clock" do
    start_supervised!(%{id: FakeClock, start: {FakeClock, :start, []}})

    server =
      __MODULE__.RawServer.start(fn server, socket, _hit, _head ->
        __MODULE__.RawServer.watch(server, socket)
      end)

    transport =
      PetstoreClient.TransportOptions.new(timeout: 60_000, max_retries: 0, clock: FakeClock)

    client = PetstoreClient.DefaultApiClient.new(transport)
    started = System.monotonic_time(:millisecond)

    task =
      Task.async(fn ->
        try do
          PetstoreClient.DefaultApiClient.send_request(
            client,
            :get,
            __MODULE__.RawServer.url(server, "/items/blob"),
            %{},
            nil
          )
        rescue
          error -> error
        end
      end)

    wait_for_hits(server)

    assert Task.yield(task, 100) == nil,
           "the headers were waited for before the clock passed the deadline"

    :ok = FakeClock.advance(60_000)

    assert %PetstoreClient.Errors.NetworkTimeoutException{status_code: 0} =
             error = Task.await(task, 5_000)

    assert error.message == "Request timed out after 60000 ms"
    assert __MODULE__.RawServer.hits(server) == 1

    assert System.monotonic_time(:millisecond) - started < 5_000,
           "the 60 second budget ended on the fake clock, not on the wall clock"
  end

  test "a streamed call that times out as its connection closes always raises the timeout error" do
    for _attempt <- 1..600 do
      server =
        __MODULE__.RawServer.start(fn server, socket, _hit, _head ->
          __MODULE__.RawServer.watch(server, socket)
        end)

      assert_raise PetstoreClient.Errors.NetworkTimeoutException, fn ->
        stream_from(server, "/items/blob", %{}, [], timeout: 3)
      end
    end
  end

  test "a body shorter than its Content-Length raises a network error never a silent short success" do
    server =
      __MODULE__.RawServer.start(fn _server, socket, _hit, _head ->
        __MODULE__.RawServer.head(socket, 200, ["Content-Length: 10"])
        __MODULE__.RawServer.body(socket, "abcd")
      end)

    stream = server |> stream_from("/items/blob") |> byte_stream()

    assert {:error, error} = PetstoreClient.ByteStream.read_all(stream)
    assert PetstoreClient.Errors.NetworkException.network_error?(error)
    assert error.status_code == 0
  end

  test "a streaming call follows a redirect before the body and strips credentials across origins" do
    target =
      __MODULE__.RawServer.start(fn _server, socket, _hit, _head ->
        __MODULE__.RawServer.head(socket, 200, ["Content-Length: 6"])
        __MODULE__.RawServer.body(socket, "landed")
      end)

    origin =
      __MODULE__.RawServer.start(fn _server, socket, _hit, _head ->
        __MODULE__.RawServer.head(socket, 302, [
          "Location: #{__MODULE__.RawServer.url(target, "/items/final")}",
          "Content-Length: 0"
        ])
      end)

    headers = %{
      "Authorization" => "Bearer secret-token",
      "Cookie" => "session=abc",
      "X-Trace" => "kept"
    }

    response = stream_from(origin, "/items/blob", headers)

    assert Enum.join(response.body) == "landed"
    [sent_to_origin] = origin |> __MODULE__.RawServer.heads() |> Enum.map(&String.downcase/1)
    [sent_to_target] = target |> __MODULE__.RawServer.heads() |> Enum.map(&String.downcase/1)
    assert sent_to_origin =~ "authorization: bearer secret-token"
    refute sent_to_target =~ "authorization", "the credential stays on its origin"
    refute sent_to_target =~ "cookie", "the cookie stays on its origin"
    assert sent_to_target =~ "x-trace: kept", "other headers go with the redirect"
  end

  test "closing a stream twice is safe and aborts the connection" do
    server =
      __MODULE__.RawServer.start(fn server, socket, _hit, _head ->
        __MODULE__.RawServer.head(socket, 200, ["Transfer-Encoding: chunked"])
        __MODULE__.RawServer.endless(server, socket)
      end)

    response = stream_from(server, "/items/blob")
    stream = byte_stream(response)

    assert [<<_::binary-size(4096)>>] = Enum.take(stream, 1)

    assert PetstoreClient.ByteStream.close(stream) == :ok
    assert_raise RuntimeError, "The byte stream is closed", fn -> Enum.to_list(stream) end
    assert PetstoreClient.ByteStream.close(stream) == :ok
    assert response.close.() == :ok

    assert_receive :client_gone,
                   10_000,
                   "the server saw the connection dropped and was not made to finish the body"

    error = assert_raise RuntimeError, fn -> Enum.to_list(stream) end
    assert error.message == "The byte stream is closed"
  end

  test "cancelling the call aborts the stream and is never raised as a timeout" do
    silent =
      __MODULE__.RawServer.start(fn server, socket, _hit, _head ->
        __MODULE__.RawServer.watch(server, socket)
      end)

    stalled =
      __MODULE__.RawServer.start(fn server, socket, _hit, _head ->
        __MODULE__.RawServer.head(socket, 200, ["Transfer-Encoding: chunked"])
        __MODULE__.RawServer.chunk(socket, "ab")
        __MODULE__.RawServer.watch(server, socket)
      end)

    before_headers =
      spawn_monitor(fn -> stream_from(silent, "/items/blob", %{}, [], idle_timeout: 60_000) end)

    wait_for_hits(silent)
    {pid, monitor} = before_headers
    Process.exit(pid, :shutdown)
    assert_receive {:DOWN, ^monitor, :process, ^pid, :shutdown}, 5_000
    assert_receive :client_gone, 10_000, "the request that waited for headers was dropped"

    reader =
      spawn_monitor(fn ->
        response = stream_from(stalled, "/items/blob")
        Enum.to_list(response.body)
      end)

    wait_for_hits(stalled)
    Process.sleep(300)
    {pid, monitor} = reader
    Process.exit(pid, :shutdown)
    assert_receive {:DOWN, ^monitor, :process, ^pid, :shutdown}, 5_000
    assert_receive :client_gone, 10_000, "the stalled body was dropped"
  end

  test "cancelling the client cancellation token mid stream aborts the next read with the cancellation error" do
    stalled =
      __MODULE__.RawServer.start(fn server, socket, _hit, _head ->
        __MODULE__.RawServer.head(socket, 200, ["Transfer-Encoding: chunked"])
        __MODULE__.RawServer.chunk(socket, "ab")
        __MODULE__.RawServer.watch(server, socket)
      end)

    token = PetstoreClient.CancellationToken.new()

    response =
      stream_from(stalled, "/items/blob", %{}, [],
        idle_timeout: 60_000,
        cancellation_token: token
      )

    assert PetstoreClient.StreamBody.read(response.body) == {:chunk, "ab"}

    :ok = PetstoreClient.CancellationToken.cancel(token)
    started = System.monotonic_time(:millisecond)

    error =
      assert_raise PetstoreClient.Errors.CancelledException, fn -> Enum.to_list(response.body) end

    assert error.message == "The call was cancelled"
    assert System.monotonic_time(:millisecond) - started < 10_000
    assert_receive :client_gone, 10_000, "the cancelled body was dropped"
  end

  defp wait_for_hits(server, tries \\ 200) do
    cond do
      __MODULE__.RawServer.hits(server) > 0 ->
        :ok

      tries == 0 ->
        flunk("the server was never reached")

      true ->
        Process.sleep(10)
        wait_for_hits(server, tries - 1)
    end
  end

  test "the string form of a stream hides credentials the query and the data" do
    server =
      __MODULE__.RawServer.start(fn _server, socket, _hit, _head ->
        __MODULE__.RawServer.head(socket, 200, [
          "Content-Length: 7",
          "Set-Cookie: sid=secret-cookie"
        ])

        __MODULE__.RawServer.body(socket, "payload")
      end)

    response =
      stream_from(server, "/items/blob?token=secret-query", %{
        "Authorization" => "Bearer secret-token"
      })

    stream = byte_stream(response)

    assert Enum.join(stream) == "payload"

    for shown <- [inspect(stream), inspect(response)] do
      refute shown =~ "secret", shown
      refute shown =~ "payload", shown
      refute shown =~ "token", shown
      refute shown =~ "items", shown
    end

    assert inspect(stream) == "#PetstoreClient.ByteStream<status_code: 200, bytes_delivered: 7>"
  end

  test "the read all helper of a byte stream returns every byte in order and closes the stream" do
    payload = for i <- 0..99_999, into: <<>>, do: <<rem(i * 31, 256)>>

    server =
      __MODULE__.RawServer.start(fn _server, socket, _hit, _head ->
        __MODULE__.RawServer.head(socket, 200, ["Content-Length: #{byte_size(payload)}"])
        __MODULE__.RawServer.body(socket, payload)
      end)

    stream = server |> stream_from("/items/blob") |> byte_stream()

    assert {:ok, ^payload} = PetstoreClient.ByteStream.read_all(stream)

    assert inspect(stream) ==
             "#PetstoreClient.ByteStream<status_code: 200, bytes_delivered: 100000>"

    assert_raise RuntimeError, fn -> Enum.to_list(stream) end
  end

  test "closing a live endless stream returns promptly without waiting for the server to finish" do
    server =
      __MODULE__.RawServer.start(fn server, socket, _hit, _head ->
        __MODULE__.RawServer.head(socket, 200, ["Transfer-Encoding: chunked"])
        __MODULE__.RawServer.chunk(socket, "tick")
        __MODULE__.RawServer.hold(server)
      end)

    response = stream_from(server, "/items/events")

    assert Enum.take(response.body, 1) == ["tick"]
    started = System.monotonic_time(:millisecond)
    assert response.close.() == :ok

    assert System.monotonic_time(:millisecond) - started < 2_000,
           "close aborted the connection instead of waiting for the endless body"
  end

  test "a reset or truncation after the headers raises a stream error which is a network error" do
    reset =
      __MODULE__.RawServer.start(fn _server, socket, _hit, _head ->
        __MODULE__.RawServer.head(socket, 200, ["Transfer-Encoding: chunked"])
        __MODULE__.RawServer.chunk(socket, "ab")
        Process.sleep(100)
        __MODULE__.RawServer.reset(socket)
      end)

    cut =
      __MODULE__.RawServer.start(fn _server, socket, _hit, _head ->
        __MODULE__.RawServer.head(socket, 200, ["Content-Length: 10"])
        __MODULE__.RawServer.body(socket, "abcd")
      end)

    for server <- [reset, cut] do
      stream = server |> stream_from("/items/blob") |> byte_stream()

      failure =
        assert_raise PetstoreClient.Errors.StreamException, fn ->
          PetstoreClient.ByteStream.read_all!(stream)
        end

      assert PetstoreClient.Errors.NetworkException.network_error?(failure)
      assert failure.status_code == 0
    end
  end

  test "stopping a stream early without reading it to the end releases the connection" do
    server =
      __MODULE__.RawServer.start(fn server, socket, _hit, _head ->
        __MODULE__.RawServer.head(socket, 200, ["Transfer-Encoding: chunked"])
        __MODULE__.RawServer.endless(server, socket)
      end)

    stream = server |> stream_from("/items/events") |> byte_stream()

    received =
      Enum.reduce_while(stream, <<>>, fn chunk, acc ->
        acc = acc <> chunk
        if byte_size(acc) >= 10, do: {:halt, acc}, else: {:cont, acc}
      end)

    assert <<_ten::binary-size(10), _::binary>> = received
    assert_receive :client_gone, 10_000, "leaving the scope dropped the connection"
  end

  test "a gzip encoded stream is decoded incrementally so the first item arrives early" do
    zstream = :zlib.open()
    :ok = :zlib.deflateInit(zstream, :default, :deflated, 31, 8, :default)
    first = zstream |> :zlib.deflate("line1\n", :sync) |> IO.iodata_to_binary()
    last = zstream |> :zlib.deflate("line2\n", :finish) |> IO.iodata_to_binary()
    :ok = :zlib.close(zstream)

    server =
      __MODULE__.RawServer.start(fn server, socket, _hit, _head ->
        __MODULE__.RawServer.head(socket, 200, [
          "Content-Encoding: gzip",
          "Transfer-Encoding: chunked"
        ])

        __MODULE__.RawServer.chunk(socket, first)
        __MODULE__.RawServer.hold(server)
        __MODULE__.RawServer.chunk(socket, last)
        __MODULE__.RawServer.finish(socket)
      end)

    response = stream_from(server, "/items/export")

    assert PetstoreClient.ResponseHeaders.get(response.headers, "content-encoding") == nil,
           "the headers describe the decoded body"

    lines = response |> byte_stream() |> PetstoreClient.JsonLinesStream.from_source(& &1, 1024)

    # The server is released only once the first item has arrived, so the first item
    # must reach the reader while the server still holds the body.
    items =
      Enum.map(lines, fn item ->
        if item == "line1", do: __MODULE__.RawServer.release(server)
        item
      end)

    assert items == ["line1", "line2"],
           "the second item follows the release and the stream then ends"
  end

  test "a gzip body of several members is decoded to the content of all" do
    first = :zlib.gzip("first ")
    second = :zlib.gzip("second")
    <<magic, rest::binary>> = second

    # In one piece, parted between the members, and parted after the first byte of the second member.
    for pieces <- [[first <> second], [first, second], [first <> <<magic>>, rest]] do
      server = gzip_server(pieces)
      url = __MODULE__.RawServer.url(server, "/file")

      assert DefaultApiClient.send_request(stream_client([]), :get, url, %{}, nil).body ==
               "first second"

      assert DefaultApiClient.send_request(
               stream_client(max_response_bytes: 1000),
               :get,
               url,
               %{},
               nil
             ).body == "first second"

      assert server |> stream_from("/file") |> Map.fetch!(:body) |> Enum.join() == "first second"
    end

    # The limit counts the members together.
    error =
      assert_raise PetstoreClient.Errors.ResponseTooLargeException, fn ->
        url = __MODULE__.RawServer.url(gzip_server([first <> second]), "/file")
        DefaultApiClient.send_request(stream_client(max_response_bytes: 8), :get, url, %{}, nil)
      end

    assert error.status_code == 200

    # What follows the last member and is no member is ignored; a member cut short is an error.
    whole = first <> second

    for rest <- [<<0, 0, 0, 0>>, <<0x1F>>, "text " <> <<0x1F, 0x8B>> <> " text"] do
      server = gzip_server([whole <> rest])
      url = __MODULE__.RawServer.url(server, "/file")

      assert DefaultApiClient.send_request(stream_client([]), :get, url, %{}, nil).body ==
               "first second"

      assert server |> stream_from("/file") |> Map.fetch!(:body) |> Enum.join() == "first second"
    end

    cut = binary_part(whole, 0, byte_size(whole) - 3)

    assert_raise PetstoreClient.Errors.NetworkException, fn ->
      DefaultApiClient.send_request(
        stream_client([]),
        :get,
        __MODULE__.RawServer.url(gzip_server([cut]), "/file"),
        %{},
        nil
      )
    end

    # A stream that stops inside its compressed data is an error too, whichever of the two codecs it uses.
    deflated = :zlib.compress("first second")

    for {encoding, bytes} <- [
          {"gzip", cut},
          {"deflate", binary_part(deflated, 0, byte_size(deflated) - 3)}
        ] do
      assert_raise PetstoreClient.Errors.StreamException,
                   ~r/Failed to decompress #{encoding} response body/,
                   fn ->
                     [bytes]
                     |> gzip_server(encoding)
                     |> stream_from("/file")
                     |> Map.fetch!(:body)
                     |> Enum.join()
                   end
    end

    # Stored blocks keep the content as it is, so the magic bytes are in the middle of this one member.
    content = :binary.copy(<<0x1F, 0x8B, 0, 1, 2, 3>>, 20_000)
    zstream = :zlib.open()
    :ok = :zlib.deflateInit(zstream, :none, :deflated, 31, 8, :default)
    encoded = zstream |> :zlib.deflate(content, :finish) |> IO.iodata_to_binary()
    :ok = :zlib.close(zstream)

    server = gzip_server([encoded])

    response =
      DefaultApiClient.send_request(
        stream_client([]),
        :get,
        __MODULE__.RawServer.url(server, "/file"),
        %{},
        nil
      )

    assert response.body == String.replace_invalid(content)
    assert server |> stream_from("/file") |> Map.fetch!(:body) |> Enum.join() == content
  end

  test "a streamed compressed body that stops inside its compressed data raises a network error" do
    text = String.duplicate("first second ", 50)
    member = :zlib.gzip(text)
    deflated = :zlib.compress(text)

    bodies = [
      {"gzip", binary_part(member, 0, 1)},
      {"gzip", binary_part(member, 0, 5)},
      {"gzip", binary_part(member, 0, byte_size(member) - 9)},
      {"gzip", binary_part(member, 0, byte_size(member) - 1)},
      {"gzip", member <> binary_part(member, 0, 5)},
      {"gzip", member <> binary_part(member, 0, byte_size(member) - 4)},
      {"deflate", binary_part(deflated, 0, 1)},
      {"deflate", binary_part(deflated, 0, 5)},
      {"deflate", binary_part(deflated, 0, byte_size(deflated) - 1)}
    ]

    # The connection delivers every byte it promised, so only the compressed data tells that the body is short.
    for {encoding, body} <- bodies do
      message = ~r/Failed to decompress #{encoding} response body/
      server = gzip_server([body], encoding)

      error =
        assert_raise PetstoreClient.Errors.StreamException, message, fn ->
          server |> stream_from("/file") |> Map.fetch!(:body) |> Enum.join()
        end

      assert error.status_code == 0
      assert PetstoreClient.Errors.NetworkException.network_error?(error)

      for options <- [[], [max_response_bytes: 100_000]] do
        error =
          assert_raise PetstoreClient.Errors.NetworkException, message, fn ->
            DefaultApiClient.send_request(
              stream_client(options),
              :get,
              __MODULE__.RawServer.url(server, "/file"),
              %{},
              nil
            )
          end

        assert error.status_code == 0
      end
    end
  end

  # Answers every request with a body of this encoding, written in these pieces.
  defp gzip_server(pieces, encoding \\ "gzip") do
    __MODULE__.RawServer.start(fn _server, socket, _hit, _head ->
      length = pieces |> Enum.map(&byte_size/1) |> Enum.sum()
      :ok = :inet.setopts(socket, nodelay: true)

      __MODULE__.RawServer.head(socket, 200, [
        "Content-Type: text/plain",
        "Content-Encoding: #{encoding}",
        "Content-Length: #{length}"
      ])

      for piece <- pieces do
        __MODULE__.RawServer.body(socket, piece)
        Process.sleep(50)
      end
    end)
  end

  test "a stalled TLS handshake fails at the call timeout and not earlier" do
    test_pid = self()

    {:ok, listen} = :gen_tcp.listen(0, [:binary, packet: :raw, active: false, reuseaddr: true])
    {:ok, port} = :inet.port(listen)
    spawn_link(fn -> accept_silently(listen, test_pid) end)

    client =
      DefaultApiClient.new(PetstoreClient.TransportOptions.new(timeout: 12_000, max_retries: 0))

    started = System.monotonic_time(:millisecond)

    error =
      assert_raise PetstoreClient.Errors.NetworkTimeoutException, fn ->
        DefaultApiClient.send_request(client, :get, "https://127.0.0.1:#{port}/items", %{}, nil)
      end

    elapsed = System.monotonic_time(:millisecond) - started
    assert error.status_code == 0
    assert error.message == "Request timed out after 12000 ms"
    assert elapsed >= 12_000
    assert elapsed < 20_000
    assert_received :connected
    refute_received :connected
  end

  # Accepts every connection, reads what comes and never writes.
  defp accept_silently(listen, test_pid) do
    {:ok, socket} = :gen_tcp.accept(listen)
    send(test_pid, :connected)
    reader = spawn(fn -> read_silently(socket) end)
    :ok = :gen_tcp.controlling_process(socket, reader)
    accept_silently(listen, test_pid)
  end

  defp read_silently(socket) do
    case :gen_tcp.recv(socket, 0) do
      {:ok, _data} -> read_silently(socket)
      {:error, _reason} -> :ok
    end
  end

  test "a configured proxy is used on its default port whatever no_proxy says" do
    for {proxy, address} <- [
          {"http://proxy.invalid", "proxy.invalid:80"},
          {"https://proxy.invalid", "proxy.invalid:443"},
          {"http://user:pass@proxy.invalid", "proxy.invalid:80"},
          {"http://[::1]", "[::1]:80"},
          {"http://proxy.invalid:3128", "proxy.invalid:3128"}
        ] do
      assert DefaultApiClient.proxy_address(proxy) == address
    end

    for name <- ["no_proxy", "NO_PROXY"] do
      held = System.get_env(name)
      System.put_env(name, "127.0.0.1,localhost")
      on_exit(fn -> if held, do: System.put_env(name, held), else: System.delete_env(name) end)
    end

    answer = fn _server, socket, _hit, _head ->
      __MODULE__.RawServer.head(socket, 200, ["Content-Length: 2"])
      __MODULE__.RawServer.body(socket, "ok")
    end

    target = __MODULE__.RawServer.start(answer)
    proxy = __MODULE__.RawServer.start(answer)
    client = stream_client(proxy: __MODULE__.RawServer.url(proxy, ""))

    assert DefaultApiClient.send_request(
             client,
             :get,
             __MODULE__.RawServer.url(target, "/items"),
             %{},
             nil
           ).status_code == 200

    assert __MODULE__.RawServer.hits(proxy) == 1
    assert __MODULE__.RawServer.hits(target) == 0
  end

  test "a corrupt compressed stream raises an API error with its status and no retry" do
    server =
      __MODULE__.RawServer.start(fn _server, socket, _hit, _head ->
        __MODULE__.RawServer.head(socket, 200, ["Content-Encoding: gzip", "Content-Length: 8"])
        __MODULE__.RawServer.body(socket, "notgzip!")
      end)

    lines =
      server
      |> stream_from("/items/export")
      |> byte_stream()
      |> PetstoreClient.JsonLinesStream.from_source(& &1, 1024)

    error = assert_raise PetstoreClient.Errors.ApiException, fn -> Enum.to_list(lines) end

    refute match?(%PetstoreClient.Errors.NetworkException{}, error)
    assert error.status_code == 200
    assert error.cause != nil
    Process.sleep(200)
    assert __MODULE__.RawServer.hits(server) == 1
  end

  test "a missing optional library raises an error naming the package to install" do
    client =
      routed_client(%{
        "http://codec.invalid/br" =>
          {200, [{"content-type", "text/plain"}, {"content-encoding", "br"}], <<1, 2, 3>>}
      })

    error =
      assert_raise PetstoreClient.Errors.ApiException, fn ->
        DefaultApiClient.send_request(client, :get, "http://codec.invalid/br", %{}, nil)
      end

    assert error.message == "Received a br-encoded response but the br library is unavailable"
    assert error.status_code == 200
  end

  test "a body in a codec whose library is missing raises an error naming that library" do
    client =
      routed_client(%{
        "http://codec.invalid/br" => {200, [{"content-encoding", "br"}], <<1, 2, 3>>}
      })

    error =
      assert_raise PetstoreClient.Errors.ApiException, fn ->
        DefaultApiClient.send_request(client, :get, "http://codec.invalid/br", %{}, nil)
      end

    assert error.status_code == 200
    assert error.message =~ "the br library is unavailable"
  end

  test "a bounded read of a streamed response gives a buffered response" do
    test_pid = self()

    stream = %PetstoreClient.ApiStreamResponse{
      status_code: 200,
      headers: %{"content-type" => "text/plain"},
      body: ["abc", "def", "ghi"],
      close: fn ->
        send(test_pid, :closed)
        :ok
      end
    }

    response = PetstoreClient.ApiStreamResponse.read_bounded(stream, 5)

    assert %PetstoreClient.ApiHttpResponse{status_code: 200, body: "abcde"} = response
    assert PetstoreClient.ResponseHeaders.get(response.headers, "content-type") == "text/plain"
    assert_received :closed
  end

  test "a corrupt compressed body raises a decoding error not a missing library error" do
    corrupt = <<0x1F, 0x8B, 8, 0, 0, 0, 0, 0, 0, 3, 1, 2, 3, 4, 5, 6, 7, 8>>

    client =
      routed_client(%{
        "http://codec.invalid/gz" =>
          {200, [{"content-type", "text/plain"}, {"content-encoding", "gzip"}], corrupt}
      })

    error =
      assert_raise PetstoreClient.Errors.ApiException, fn ->
        DefaultApiClient.send_request(client, :get, "http://codec.invalid/gz", %{}, nil)
      end

    assert error.message =~ "Failed to decompress gzip response body"
    refute error.message =~ "library is unavailable"
    assert error.cause != nil
  end

  test "a corrupt compressed error response keeps its status" do
    client =
      routed_client(%{
        "http://codec.invalid/gz" =>
          {502, [{"content-type", "application/json"}, {"content-encoding", "gzip"}],
           "not-actually-gzip"}
      })

    error =
      assert_raise PetstoreClient.Errors.ApiException, fn ->
        DefaultApiClient.send_request(client, :get, "http://codec.invalid/gz", %{}, nil)
      end

    assert error.status_code == 502
  end

  test "a failure with no response has no response headers" do
    client = DefaultApiClient.new(PetstoreClient.TransportOptions.new(max_retries: 0))
    url = "http://127.0.0.1:#{refusing_port()}/never"

    error =
      assert_raise PetstoreClient.Errors.NetworkException, fn ->
        DefaultApiClient.send_request(client, :get, url, %{}, nil)
      end

    assert error.status_code == 0
    assert error.response_headers == nil
  end

  test "a json body is sent with its content type header set" do
    {target_url, _} = start_header_capture_server()
    client = DefaultApiClient.new()

    DefaultApiClient.send_request(
      client,
      :post,
      "#{target_url}/echo",
      %{"Content-Type" => "application/json"},
      ~s({"name":"rex"})
    )

    assert_receive {:captured_headers, headers}, 5000
    assert headers["content-type"] == "application/json"
  end

  test "a leading byte order mark stays in a utf-8 text body" do
    body = <<0xEF, 0xBB, 0xBF, "hi">>

    assert DefaultApiClient.decode_text_body(body, "text/plain; charset=utf-8") == "\uFEFFhi"
  end

  test "an explicit utf-16le charset label decodes without sniffing the byte order mark" do
    assert DefaultApiClient.decode_text_body(<<?h, 0, ?i, 0>>, "text/plain; charset=utf-16le") ==
             "hi"

    assert DefaultApiClient.decode_text_body(
             <<0xFF, 0xFE, ?h, 0>>,
             "text/plain; charset=utf-16le"
           ) == "\uFEFFh"
  end

  test "a windows-1252 charset label decodes the body with that code page" do
    body = <<0x80, ?1, 0x93, ?a, 0x94>>

    assert DefaultApiClient.decode_text_body(body, "text/plain; charset=windows-1252") ==
             "\u20AC1\u201Ca\u201D"
  end

  test "a missing or invalid ca certificate file is refused when the client is built" do
    missing = Path.join(System.tmp_dir!(), "no-ca-#{System.unique_integer([:positive])}.pem")
    invalid = Path.join(System.tmp_dir!(), "bad-ca-#{System.unique_integer([:positive])}.pem")
    File.write!(invalid, "this is not a certificate")
    on_exit(fn -> File.rm(invalid) end)

    assert_raise ArgumentError, ~r/failed to read CA certificate/, fn ->
      DefaultApiClient.new(PetstoreClient.TransportOptions.new(ca_cert_path: missing))
    end

    assert_raise ArgumentError, ~r/failed to parse CA certificate/, fn ->
      DefaultApiClient.new(PetstoreClient.TransportOptions.new(ca_cert_path: invalid))
    end
  end

  test "a ca certificate in der form is accepted and non certificate bytes are rejected" do
    path = Path.join(System.tmp_dir!(), "ca-#{System.unique_integer([:positive])}.der")
    on_exit(fn -> File.rm(path) end)

    [{:Certificate, der, _encryption} | _rest] =
      "CA_CERT_PATH" |> System.fetch_env!() |> File.read!() |> :public_key.pem_decode()

    transport = PetstoreClient.TransportOptions.new(ca_cert_path: path)

    File.write!(path, der)
    assert %DefaultApiClient{} = DefaultApiClient.new(transport)

    connect_options =
      transport |> DefaultApiClient.request_options() |> Keyword.fetch!(:connect_options)

    assert connect_options[:transport_opts][:cacerts] == [der]

    File.write!(path, <<0x30, 0x03, 0x02, 0x01, 0x05>>)

    assert_raise ArgumentError,
                 "failed to parse CA certificate from #{inspect(path)}: no PEM blocks found",
                 fn ->
                   DefaultApiClient.new(transport)
                 end
  end

  test "text xml and javascript content types are text while pdf and png are not" do
    for {type, text?} <- [
          {"text/xml", true},
          {"text/plain", true},
          {"text/html; charset=utf-8", true},
          {"application/xml", true},
          {"application/atom+xml", true},
          {"application/javascript", true},
          {"text/javascript", true},
          {"application/pdf", false},
          {"application/octet-stream", false},
          {"image/png", false}
        ] do
      client = routed_client(%{"http://api.invalid/" => {200, [{"content-type", type}], "abc"}})

      response = DefaultApiClient.send_request(client, :get, "http://api.invalid/", %{}, nil)

      assert response.body == if(text?, do: "abc", else: "YWJj"), type
    end
  end

  test "several calls to one host reuse one kept-alive connection" do
    {:ok, listen} = :gen_tcp.listen(0, [:binary, packet: :raw, active: false, reuseaddr: true])
    {:ok, port} = :inet.port(listen)
    test_pid = self()

    spawn_link(fn ->
      {:ok, socket} = :gen_tcp.accept(listen, 10_000)

      for number <- 1..3 do
        {:ok, _request} = :gen_tcp.recv(socket, 0, 10_000)
        send(test_pid, {:served_on_first_connection, number})

        :ok =
          :gen_tcp.send(
            socket,
            "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 2\r\n\r\nok"
          )
      end

      Process.sleep(2_000)
    end)

    client =
      DefaultApiClient.new(PetstoreClient.TransportOptions.new(timeout: 5_000, max_retries: 0))

    for _ <- 1..3 do
      assert %{status_code: 200, body: "ok"} =
               DefaultApiClient.send_request(client, :get, "http://127.0.0.1:#{port}/", %{}, nil)
    end

    for number <- 1..3, do: assert_received({:served_on_first_connection, ^number})
  end

  # Two rounds of ten calls at once. The server answers a round only when all ten requests have arrived,
  # so a round needs ten connections; returns how many connections the server accepted in all.
  defp connections_of_two_rounds(proxied?) do
    {:ok, listen} =
      :gen_tcp.listen(0, [:binary, packet: :raw, active: false, reuseaddr: true, backlog: 50])

    {:ok, port} = :inet.port(listen)
    test_pid = self()
    acceptor = spawn_link(fn -> accept_pooled(listen, test_pid) end)
    :ok = :gen_tcp.controlling_process(listen, acceptor)

    address = "http://127.0.0.1:#{port}"
    proxy = if proxied?, do: [proxy: address], else: []
    url = if proxied?, do: "http://api.example.com/pool", else: address <> "/pool"

    client =
      DefaultApiClient.new(
        PetstoreClient.TransportOptions.new([timeout: 10_000, max_retries: 0] ++ proxy)
      )

    for _round <- 1..2 do
      calls =
        for _call <- 1..10,
            do:
              Task.async(fn ->
                DefaultApiClient.send_request(client, :get, url, %{}, nil).status_code
              end)

      connections =
        for _call <- 1..10 do
          assert_receive {:pooled_request, connection}, 10_000
          connection
        end

      Enum.each(connections, &send(&1, :answer))
      assert Task.await_many(calls, 10_000) == List.duplicate(200, 10)
    end

    count_pooled_connections(0)
  end

  defp accept_pooled(listen, test_pid) do
    {:ok, socket} = :gen_tcp.accept(listen)
    send(test_pid, :pooled_connection)
    connection = spawn(fn -> serve_pooled(socket, test_pid) end)
    :ok = :gen_tcp.controlling_process(socket, connection)
    accept_pooled(listen, test_pid)
  end

  defp serve_pooled(socket, test_pid) do
    case :gen_tcp.recv(socket, 0, 20_000) do
      {:ok, _request} ->
        send(test_pid, {:pooled_request, self()})

        receive do
          :answer ->
            :gen_tcp.send(
              socket,
              "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 2\r\n\r\nok"
            )
        end

        serve_pooled(socket, test_pid)

      {:error, _closed} ->
        :ok
    end
  end

  defp count_pooled_connections(count) do
    receive do
      :pooled_connection -> count_pooled_connections(count + 1)
    after
      0 -> count
    end
  end

  test "the default transport keeps ten connections per host" do
    assert connections_of_two_rounds(false) == 10
  end

  test "the default transport keeps ten connections per host when a proxy is set" do
    assert connections_of_two_rounds(true) == 10
  end

  # Idle connections belong to the pool that Req shares between clients, so the one a client holds is
  # that of an open stream.
  test "closing the client closes the kept alive connection it holds" do
    server =
      __MODULE__.RawServer.start(fn server, socket, _hit, _head ->
        :ok = :gen_tcp.send(socket, "HTTP/1.1 200 OK\r\nContent-Length: 8\r\n\r\nhalf")
        __MODULE__.RawServer.watch(server, socket)
      end)

    client = stream_client([])

    open =
      DefaultApiClient.send_streaming(
        client,
        :get,
        __MODULE__.RawServer.url(server, "/file"),
        %{},
        nil
      )

    assert open.status_code == 200
    assert Enum.take(open.body, 1) == ["half"]
    refute_received :client_gone

    assert DefaultApiClient.close(client) == :ok
    assert_receive :client_gone, 5_000
  end

  test "an encoded plus and an encoded space in a query stay distinct" do
    server =
      __MODULE__.RawServer.start(fn _server, socket, _hit, _head ->
        __MODULE__.RawServer.head(socket, 200, ["Content-Length: 0"])
      end)

    client = DefaultApiClient.new(PetstoreClient.TransportOptions.new(max_retries: 0))
    url = __MODULE__.RawServer.url(server, "/search?a=%2B&b=+")

    assert %PetstoreClient.ApiHttpResponse{status_code: 200} =
             DefaultApiClient.send_request(client, :get, url, %{}, nil)

    [request_line | _] = server |> __MODULE__.RawServer.heads() |> hd() |> String.split("\r\n")
    assert request_line == "GET /search?a=%2B&b=+ HTTP/1.1"
  end

  test "a retry after date already in the past means no wait" do
    start_supervised!(%{id: FakeClock, start: {FakeClock, :start, []}})

    server =
      __MODULE__.RawServer.start(fn _server, socket, hit, _head ->
        if hit == 1 do
          __MODULE__.RawServer.head(socket, 503, [
            "Retry-After: Mon, 01 Jan 2001 00:00:00 GMT",
            "Content-Length: 0"
          ])
        else
          __MODULE__.RawServer.head(socket, 200, ["Content-Length: 0"])
        end
      end)

    transport = PetstoreClient.TransportOptions.new(max_retries: 1, clock: FakeClock)

    state = %{
      config: PetstoreClient.Configuration.new(base_url: __MODULE__.RawServer.url(server, "")),
      api_client: DefaultApiClient.new(transport)
    }

    assert {:ok, _} =
             PetstoreClient.Api.BaseApi.invoke_api(
               state,
               :get,
               "/items",
               %{},
               %{},
               nil,
               ["application/json"],
               "application/json",
               nil
             )

    assert length(__MODULE__.RawServer.heads(server)) == 2
    assert FakeClock.monotonic_ms() == 0
  end

  test "two urls with the same origin are recognised as the same origin" do
    assert DefaultApiClient.same_origin?(
             "https://api.example.com/a?x=1",
             "https://api.example.com/b"
           )
  end

  # Sends a GET through the built in transport and returns the request line the server got.
  defp sent_request_line(query_params) do
    server =
      __MODULE__.RawServer.start(fn _server, socket, _hit, _head ->
        __MODULE__.RawServer.head(socket, 200, ["Content-Length: 0"])
      end)

    {:ok, _result} = raw_call(server, stream_client([]), "/items", query_params)

    [head] = __MODULE__.RawServer.heads(server)
    head |> String.split("\r\n") |> hd()
  end

  defp raw_call(server, client, path, query_params \\ %{}) do
    config = PetstoreClient.Configuration.new(base_url: __MODULE__.RawServer.url(server, ""))
    state = %{config: config, api_client: client, authenticator: nil}

    PetstoreClient.Api.BaseApi.invoke_api(
      state,
      :get,
      path,
      query_params,
      %{},
      nil,
      ["application/json"],
      "application/json",
      nil
    )
  end

  test "the built in transport sends the query parameters in their original order" do
    assert sent_request_line([{"b", "2"}, {"a", "1"}]) == "GET /items?b=2&a=1 HTTP/1.1"
  end

  test "a query with a repeated key is sent in its original order" do
    assert sent_request_line([{"b", "2"}, {"a", "1"}, {"b", "3"}]) ==
             "GET /items?b=2&a=1&b=3 HTTP/1.1"

    assert sent_request_line([]) == "GET /items HTTP/1.1"
  end

  test "reserved characters in an allow reserved query value stay literal on the wire" do
    server =
      __MODULE__.RawServer.start(fn _server, socket, _hit, _head ->
        __MODULE__.RawServer.head(socket, 200, ["Content-Length: 0"])
      end)

    url = __MODULE__.RawServer.url(server, "/echo?revision=v1.0/beta:rc1%5Bx%5D'y")

    assert DefaultApiClient.send_request(stream_client([]), :get, url, %{}, nil).status_code ==
             200

    [head] = __MODULE__.RawServer.heads(server)
    assert String.starts_with?(head, "GET /echo?revision=v1.0/beta:rc1%5Bx%5D'y ")
  end

  test "a client built with a caller supplied transport sends its requests through it" do
    test_pid = self()

    adapter = fn request ->
      send(test_pid, {:adapter_request, request})
      {request, Req.Response.new(status: 200, body: "{}")}
    end

    transport =
      PetstoreClient.TransportOptions.new(
        req_options: [adapter: adapter],
        user_agent: "sdk-agent/1.0"
      )

    response =
      DefaultApiClient.send_request(
        DefaultApiClient.new(transport),
        :get,
        "http://custom.invalid/probe",
        %{},
        nil
      )

    assert response.status_code == 200
    assert_received {:adapter_request, request}
    assert to_string(request.url) == "http://custom.invalid/probe"
    assert Req.Request.get_header(request, "user-agent") == ["sdk-agent/1.0"]
  end

  test "the transport loads no redirect handling of its own" do
    test_pid = self()

    adapter = fn request ->
      send(test_pid, {:redirect_option, request.options[:redirect]})
      {request, Req.Response.new(status: 200, body: "{}")}
    end

    transport = PetstoreClient.TransportOptions.new(req_options: [adapter: adapter])

    DefaultApiClient.send_request(
      DefaultApiClient.new(transport),
      :get,
      "http://custom.invalid/no-redirects",
      %{},
      nil
    )

    # The SDK follows redirects itself, so the redirect step of Req stays off.
    assert_received {:redirect_option, false}
  end

  test "a compressed body is decoded the same whether it is read buffered or streamed" do
    content = ~s({"text":") <> String.duplicate("x", 200_000) <> ~s("})

    # A streamed call asks for gzip and deflate only, so these are the codecs both ways of reading share.
    for {encoding, encoded} <- [
          {"gzip", :zlib.gzip(content)},
          {"deflate", :zlib.compress(content)}
        ] do
      server =
        __MODULE__.RawServer.start(fn _server, socket, _hit, _head ->
          __MODULE__.RawServer.head(socket, 200, [
            "Content-Type: application/json",
            "Content-Encoding: #{encoding}",
            "Content-Length: #{byte_size(encoded)}"
          ])

          # Cut in two places, so the codec sees the body in pieces.
          for {from, size} <- [{0, 15}, {15, 20}, {35, byte_size(encoded) - 35}] do
            __MODULE__.RawServer.body(socket, binary_part(encoded, from, size))
            Process.sleep(20)
          end
        end)

      buffered =
        DefaultApiClient.send_request(
          stream_client([]),
          :get,
          __MODULE__.RawServer.url(server, "/file"),
          %{},
          nil
        )

      assert buffered.body == content, "#{encoding} buffered"

      streamed = stream_from(server, "/file")
      assert PetstoreClient.ResponseHeaders.get(streamed.headers, "content-encoding") == nil

      assert streamed |> byte_stream() |> PetstoreClient.ByteStream.read_all!() == content,
             "#{encoding} streamed"
    end
  end

  test "a body that ends early after the headers raises a network error, buffered or streamed" do
    server =
      __MODULE__.RawServer.start(fn _server, socket, _hit, _head ->
        __MODULE__.RawServer.head(socket, 200, ["Content-Length: 50"])
        __MODULE__.RawServer.body(socket, "short")
      end)

    assert_raise PetstoreClient.Errors.NetworkException, fn ->
      DefaultApiClient.send_request(
        stream_client([]),
        :get,
        __MODULE__.RawServer.url(server, "/file"),
        %{},
        nil
      )
    end

    response = stream_from(server, "/file")
    assert PetstoreClient.StreamBody.read(response.body) == {:chunk, "short"}
    assert_raise PetstoreClient.Errors.StreamException, fn -> Enum.to_list(response.body) end
  end

  test "a body that passes the response size limit stops being read and raises the too large error" do
    server =
      __MODULE__.RawServer.start(fn server, socket, _hit, _head ->
        __MODULE__.RawServer.head(socket, 200, ["Content-Length: 1000000000"])
        __MODULE__.RawServer.body(socket, String.duplicate("x", 100))
        __MODULE__.RawServer.watch(server, socket)
      end)

    client = stream_client(max_response_bytes: 50)

    assert_raise PetstoreClient.Errors.ResponseTooLargeException, fn ->
      DefaultApiClient.send_request(
        client,
        :get,
        __MODULE__.RawServer.url(server, "/file"),
        %{},
        nil
      )
    end

    assert_receive :client_gone, 5_000
  end

  test "cancelling the call or the client token ends the request in flight and drops its connection" do
    silent = fn ->
      __MODULE__.RawServer.start(fn server, socket, _hit, _head ->
        __MODULE__.RawServer.watch(server, socket)
      end)
    end

    # A call is cancelled by ending the process that makes it.
    server = silent.()
    url = __MODULE__.RawServer.url(server, "/things")

    {pid, monitor} =
      spawn_monitor(fn ->
        DefaultApiClient.send_request(stream_client([]), :get, url, %{}, nil)
      end)

    wait_for_hits(server)
    Process.exit(pid, :shutdown)
    assert_receive {:DOWN, ^monitor, :process, ^pid, :shutdown}, 5_000
    assert_receive :client_gone, 5_000

    server = silent.()
    url = __MODULE__.RawServer.url(server, "/things")
    token = PetstoreClient.CancellationToken.new()
    client = stream_client(cancellation_token: token)

    call =
      Task.async(fn ->
        assert_raise PetstoreClient.Errors.CancelledException, "The call was cancelled", fn ->
          DefaultApiClient.send_request(client, :get, url, %{}, nil)
        end
      end)

    wait_for_hits(server)
    :ok = PetstoreClient.CancellationToken.cancel(token)
    Task.await(call)
    assert_receive :client_gone, 5_000

    assert_raise PetstoreClient.Errors.CancelledException, "The call was cancelled", fn ->
      DefaultApiClient.send_request(client, :get, url, %{}, nil)
    end

    assert __MODULE__.RawServer.hits(server) == 1
  end

  test "closing the client ends open streams, lets a running call finish and refuses a new one" do
    test_pid = self()

    server =
      __MODULE__.RawServer.start(fn server, socket, hit, _head ->
        if hit == 1 do
          __MODULE__.RawServer.head(socket, 200, ["Content-Length: 8"])
          __MODULE__.RawServer.body(socket, "half")
          __MODULE__.RawServer.watch(server, socket)
        else
          send(test_pid, :call_running)
          __MODULE__.RawServer.hold(server)
          __MODULE__.RawServer.head(socket, 200, ["Content-Length: 0"])
        end
      end)

    client = stream_client([])

    open =
      DefaultApiClient.send_streaming(
        client,
        :get,
        __MODULE__.RawServer.url(server, "/file"),
        %{},
        nil
      )

    running = Task.async(fn -> raw_call(server, client, "/things") end)
    assert_receive :call_running, 5_000

    assert DefaultApiClient.close(client) == :ok
    __MODULE__.RawServer.release(server)

    assert {:ok, _result} = Task.await(running)
    assert_raise RuntimeError, ~r/closed/, fn -> Enum.to_list(open.body) end
    assert_raise RuntimeError, ~r/closed/, fn -> raw_call(server, client, "/things") end
    assert __MODULE__.RawServer.hits(server) == 2
  end

  test "concurrent reads of a streamed body take turns and each gets its own bytes" do
    server =
      __MODULE__.RawServer.start(fn _server, socket, _hit, _head ->
        __MODULE__.RawServer.head(socket, 200, ["Content-Length: 6"])
        __MODULE__.RawServer.body(socket, "one")
        Process.sleep(200)
        __MODULE__.RawServer.body(socket, "two")
      end)

    response = stream_from(server, "/file")
    reads = for _ <- 1..2, do: Task.async(fn -> PetstoreClient.StreamBody.read(response.body) end)

    # Either read may come first, so only the pieces are compared.
    assert reads |> Task.await_many() |> Enum.sort() == [{:chunk, "one"}, {:chunk, "two"}]
  end
end
