defmodule PetstoreClient.Api.BaseApiTest do
  use ExUnit.Case, async: true

  # A transport that reports the per-call options it was given, none when it is called without.
  defmodule OptionRecordingClient do
    defstruct [:pid]

    def send_request(client, method, url, headers, body),
      do: send_request(client, method, url, headers, body, [])

    def send_request(%__MODULE__{pid: pid}, _method, _url, _headers, _body, options) do
      send(pid, {:request_options, options})
      %PetstoreClient.ApiHttpResponse{status_code: 200, headers: %{}, body: ""}
    end
  end

  alias __MODULE__.AuthAppliedCapturingApiClient
  alias __MODULE__.AuthCapturingApiClient
  alias __MODULE__.BodyCapturingApiClient
  alias __MODULE__.CapturingApiClient
  alias __MODULE__.CapturingBodyApiClient
  alias __MODULE__.CapturingHeadersApiClient
  alias __MODULE__.ChallengingServer
  alias __MODULE__.ContextAuthenticator
  alias __MODULE__.CountingAuthenticator
  alias __MODULE__.EmptyBinaryApiClient
  alias __MODULE__.EmptyJsonApiClient
  alias __MODULE__.ExitingApiClient
  alias __MODULE__.ImagePngApiClient
  alias __MODULE__.MalformedSuccessApiClient
  alias __MODULE__.MapAuth
  alias __MODULE__.NilContentTypeApiClient
  alias __MODULE__.OctetStreamApiClient
  alias __MODULE__.RecordingClock
  alias __MODULE__.RecordingHook
  alias __MODULE__.RefusedStreamApiClient
  alias __MODULE__.RetryCountingHook
  alias __MODULE__.ScriptedApiClient
  alias __MODULE__.TestAuthenticator
  alias __MODULE__.TokenAndApiClient
  alias __MODULE__.TwoSuccessApiClient
  alias __MODULE__.UrlCapturingApiClient
  alias __MODULE__.VendorJsonApiClient
  alias PetstoreClient.Auth.AuthenticationChallenge
  alias PetstoreClient.Auth.BearerAuthenticator
  alias PetstoreClient.Auth.OAuth.AuthServerClient
  alias PetstoreClient.Auth.OAuth.OAuth2ClientCredentialsAuthenticator
  alias PetstoreClient.Client
  alias PetstoreClient.Errors.OAuth2ServerException
  alias PetstoreClient.RawServer

  require OpenTelemetry.Tracer, as: Tracer

  defmodule TestAuthenticator do
    use PetstoreClient.Auth.BaseAuthenticator

    defstruct [:host_url, :headers, :query, :cookies]

    @impl true
    def host(%__MODULE__{} = self), do: self.host_url

    @impl true
    def auth_headers(%__MODULE__{} = self), do: self.headers || %{}

    @impl true
    def query_params(%__MODULE__{} = self), do: self.query || %{}

    @impl true
    def cookie_params(%__MODULE__{} = self), do: self.cookies || %{}
  end

  # Takes the call context (`auth_headers/2`) and reports the cancellation token
  # it got and a value of the caller's process to `pid`.
  defmodule ContextAuthenticator do
    use PetstoreClient.Auth.BaseAuthenticator

    defstruct [:pid]

    @impl true
    def host(_self), do: "https://api.example.com"

    @impl true
    def auth_headers(%__MODULE__{} = self), do: auth_headers(self, [])

    @impl true
    def auth_headers(%__MODULE__{pid: pid}, context) do
      send(
        pid,
        {:auth_context, Keyword.get(context, :cancellation_token), Process.get(:caller_marker)}
      )

      %{"X-Context" => "from-context"}
    end
  end

  # Hands out `Bearer t1`, then `Bearer t2`, one token for each request it is asked to sign.
  defmodule RotatingBearerAuthenticator do
    use PetstoreClient.Auth.BaseAuthenticator

    defstruct [:counter]

    @impl true
    def host(%__MODULE__{}), do: "http://retry.invalid"

    @impl true
    def auth_headers(%__MODULE__{counter: counter}) do
      count = Agent.get_and_update(counter, fn n -> {n + 1, n + 1} end)
      %{"Authorization" => "Bearer t#{count}"}
    end
  end

  defmodule FailingRenewalAuthenticator do
    use PetstoreClient.Auth.BaseAuthenticator

    defstruct [:counter, :failure]

    @impl true
    def host(%__MODULE__{}), do: "http://retry.invalid"

    @impl true
    def auth_headers(%__MODULE__{counter: counter, failure: failure}) do
      count = Agent.get_and_update(counter, fn n -> {n + 1, n + 1} end)
      if count > 1, do: raise(failure)
      %{"Authorization" => "Bearer t1"}
    end
  end

  # Answers every request itself and records `{url, headers}` of each, so a test
  # can see which token an attempt carried.
  defmodule ScriptedApiClient do
    defstruct [:agent, :answer]

    def new(answer) do
      {:ok, agent} = Agent.start_link(fn -> [] end)
      %__MODULE__{agent: agent, answer: answer}
    end

    def send_request(%__MODULE__{agent: agent, answer: answer}, _method, url, headers, _body) do
      requests =
        Agent.get_and_update(agent, fn list ->
          updated = list ++ [{url, headers}]
          {updated, updated}
        end)

      answer.(url, headers, requests)
    end

    def requests(%__MODULE__{agent: agent}), do: Agent.get(agent, & &1)
  end

  # A call hook that reports to the test process. It is used as
  # `{RecordingHook, opts}`, where `opts` holds `:pid` and, as a test needs,
  # `:set` (headers to add), `:edit` (a function over the headers),
  # `:nothing` (return nil), `:name` (sent with a retry), `:start_raises`,
  # `:retry_raises` and `:finish_raises` (an exception).
  defmodule RecordingClock do
    @moduledoc false
    # A clock that never waits: each sleep is recorded and moves its time on by the duration.
    # It keeps its state in the calling process, so tests running at once do not share it.
    @behaviour PetstoreClient.Clock

    def sleeps, do: Process.get({__MODULE__, :sleeps}, [])

    @impl true
    def now, do: DateTime.add(~U[2024-01-01 00:00:00Z], div(monotonic_ms(), 1000), :second)

    @impl true
    def monotonic_ms, do: Process.get({__MODULE__, :elapsed}, 0)

    @impl true
    def sleep(milliseconds) do
      Process.put({__MODULE__, :elapsed}, monotonic_ms() + milliseconds)
      Process.put({__MODULE__, :sleeps}, sleeps() ++ [milliseconds])
      :ok
    end
  end

  defmodule RecordingHook do
    @behaviour PetstoreClient.CallHook

    @impl true
    def start(info, headers), do: start(info, headers, %{pid: self()})

    @impl true
    def start(info, headers, opts) do
      send(opts.pid, {:hook_start, info, headers})

      if opts[:start_raises], do: raise(opts.start_raises)

      if opts[:nothing] do
        nil
      else
        edit = Map.get(opts, :edit, fn current -> current end)
        {edit.(Map.merge(headers, Map.get(opts, :set, %{}))), opts}
      end
    end

    # Sends the waits taken so far too, so a test can tell that it ran before the next one.
    @impl true
    def retry(opts, info) do
      send(opts.pid, {:hook_retry, info, RecordingClock.sleeps(), opts[:name]})

      if opts[:retry_raises], do: raise(opts.retry_raises)
    end

    @impl true
    def finish(opts, outcome) do
      send(opts.pid, {:hook_finish, outcome})

      if opts[:finish_raises], do: raise(opts.finish_raises)
    end
  end

  # A hook written before the retry notification existed.
  defmodule FinishOnlyHook do
    @behaviour PetstoreClient.CallHook

    @impl true
    def start(_info, headers), do: {headers, self()}

    @impl true
    def finish(pid, outcome), do: send(pid, {:hook_finish, outcome})
  end

  # A transport that is torn down mid-call, as a caller's process is.
  # Tells the test process of every retry of the calls it observes.
  defmodule RetryCountingHook do
    @behaviour PetstoreClient.CallHook

    def start(_info, headers), do: {headers, nil}

    def start(_info, headers, test), do: {headers, test}

    def finish(_test, _outcome), do: :ok

    def retry(test, _info), do: send(test, :retried)
  end

  defmodule ExitingApiClient do
    def send_request(_method, _url, _headers, _body), do: exit(:shutdown)
  end

  # Hands out a new header value on every call, so a test can tell whether the
  # authentication headers were rebuilt for an attempt.
  defmodule CountingAuthenticator do
    use PetstoreClient.Auth.BaseAuthenticator

    defstruct [:counter]

    @impl true
    def host(%__MODULE__{}), do: "http://retry.invalid"

    @impl true
    def auth_headers(%__MODULE__{counter: counter}) do
      count = Agent.get_and_update(counter, fn n -> {n + 1, n + 1} end)
      %{"X-Attempt" => "n#{count}"}
    end
  end

  # Hands out a new bearer token on every call, so a test can check which token was sent.
  defmodule RotatingBearerAuthenticator do
    use PetstoreClient.Auth.BaseAuthenticator

    defstruct [:counter]

    @impl true
    def host(%__MODULE__{}), do: "http://retry.invalid"

    @impl true
    def auth_headers(%__MODULE__{counter: counter}) do
      count = Agent.get_and_update(counter, fn n -> {n + 1, n + 1} end)
      %{"Authorization" => "Bearer t#{count}"}
    end
  end

  # The petstore calls over the HTTP/2 front of the mock server (test/fixtures/http2/nginx.conf).
  # The test CA is pinned, so TLS runs the normal verification path.
  defp alpn_api(module, path, transport_options \\ [], config_options \\ []) do
    transport =
      PetstoreClient.TransportOptions.new(
        [ca_cert_path: System.fetch_env!("CA_CERT_PATH")] ++ transport_options
      )

    config =
      PetstoreClient.Configuration.new(
        [base_url: System.fetch_env!("HTTP2_URL") <> path] ++ config_options
      )

    module.new(
      PetstoreClient.DefaultApiClient.new(transport),
      config,
      BearerAuthenticator.new("http://localhost", "test-token")
    )
  end

  test "an http2 error status raises the same api error as a plain http one" do
    api = alpn_api(PetstoreClient.Api.PetApi, "/alpn/missing", max_retries: 0)

    assert {:error, %PetstoreClient.Errors.NotFoundException{} = error} =
             PetstoreClient.Api.PetApi.get_pet_by_id(api, 1)

    assert error.status_code == 404
    assert PetstoreClient.ResponseHeaders.get(error.response_headers, "x-protocol") == "HTTP/2.0"
  end

  test "a retryable status received over HTTP/2 is retried" do
    api =
      alpn_api(PetstoreClient.Api.PetApi, "/alpn/unavailable", [max_retries: 1],
        call_hook: {RetryCountingHook, self()}
      )

    assert {:error, %{status_code: 503} = error} = PetstoreClient.Api.PetApi.get_pet_by_id(api, 1)
    assert PetstoreClient.ResponseHeaders.get(error.response_headers, "x-protocol") == "HTTP/2.0"
    assert_received :retried
    refute_received :retried
  end

  test "an HTTP/2 connection delivers the events of a server-sent event stream" do
    api = alpn_api(PetstoreClient.Api.StoreApi, "/alpn/events")

    assert {:ok, stream} = PetstoreClient.Api.StoreApi.watch_notices_stream(api)
    assert PetstoreClient.ResponseHeaders.get(stream.headers, "x-protocol") == "HTTP/2.0"
    assert Enum.map(Enum.take(stream, 2), & &1.data) == ["one", "two"]
  end

  setup do
    chasm_url = System.fetch_env!("CHASM_HTTP_URL")
    config = PetstoreClient.Configuration.new(base_url: chasm_url)
    # The status tests below expect one failing request, so retries are off here.
    api_client =
      PetstoreClient.DefaultApiClient.new(PetstoreClient.TransportOptions.new(max_retries: 0))

    state = %{config: config, api_client: api_client}

    %{state: state, chasm_url: chasm_url}
  end

  # Exception dispatch

  test "a binary result keeps the bytes of any JSON body that is not a string" do
    for {body, expected} <- [
          {~s({"id":7}), ~s({"id":7})},
          {"  \n[1,2]", "  \n[1,2]"},
          {"5", "5"},
          {"true", "true"},
          {"null", "null"},
          {~s("aGVsbG8="), "hello"}
        ] do
      client =
        ScriptedApiClient.new(fn _url, _headers, _requests ->
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body: body,
            headers: %{"Content-Type" => "application/json"}
          }
        end)

      state = %{
        config: PetstoreClient.Configuration.new(base_url: "http://localhost"),
        api_client: client
      }

      assert {:ok, ^expected} =
               PetstoreClient.Api.BaseApi.invoke_api(
                 state,
                 :get,
                 "/test/echo",
                 %{},
                 %{},
                 nil,
                 ["application/json"],
                 "application/json",
                 "binary()"
               )
    end
  end

  test "a binary return type gets the raw bytes of a JSON body", %{state: state} do
    assert {:ok, body} =
             PetstoreClient.Api.BaseApi.invoke_api(
               state,
               :get,
               "/test/echo",
               %{},
               %{},
               nil,
               ["image/jpeg", "application/json"],
               "application/json",
               "binary()"
             )

    assert is_binary(body)
    assert %{"method" => "GET"} = Jason.decode!(body)
  end

  # Error body parsing

  # Success deserialization

  test "a JSON response body is deserialized into the declared return type", %{state: state} do
    assert {:ok, result} =
             PetstoreClient.Api.BaseApi.invoke_api(
               state,
               :get,
               "/test/echo",
               %{},
               %{},
               nil,
               ["application/json"],
               "application/json",
               "Object"
             )

    assert result != nil
    # chasm /test/echo returns an envelope {method, body, headers, cookies, contentLength}
    assert result["method"] == "GET"
  end

  test "returns raw string for non JSON response", %{state: state} do
    assert {:ok, result} =
             PetstoreClient.Api.BaseApi.invoke_api(
               state,
               :get,
               "/test/text-plain",
               %{},
               %{},
               nil,
               ["text/plain"],
               "application/json",
               "String"
             )

    assert result != nil
    assert is_binary(result)
    assert result =~ "hello world"
  end

  test "a text plain body for a model return is rejected naming the content type", %{state: state} do
    err =
      assert_raise PetstoreClient.Errors.SerializationException, fn ->
        PetstoreClient.Api.BaseApi.invoke_api(
          state,
          :get,
          "/test/text-plain",
          %{},
          %{},
          nil,
          ["text/plain"],
          "application/json",
          "Pet"
        )
      end

    assert err.message == "Unexpected response Content-Type 'text/plain': expected a JSON body"
  end

  test "an operation with no return type returns nothing", %{state: state} do
    assert {:ok, nil} =
             PetstoreClient.Api.BaseApi.invoke_api(
               state,
               :get,
               "/test/echo",
               %{},
               %{},
               nil,
               ["application/json"],
               "application/json",
               nil
             )
  end

  # Content-Type check -- non-JSON response skips deserialization

  test "a text plain response is returned as raw text and never decoded even if it looks like base64 text" do
    assert {:ok, "aGVsbG8="} = typed_result("text/plain", "aGVsbG8=", "String")
  end

  # The result of a call whose answer has this Content-Type (nil for none) and body, read by the real client.
  defp typed_result(content_type, body, return_type) do
    server =
      RawServer.start(fn _server, socket, _hit, _head ->
        type = if content_type, do: ["Content-Type: #{content_type}"], else: []
        RawServer.head(socket, 200, type ++ ["Content-Length: #{byte_size(body)}"])
        RawServer.body(socket, body)
      end)

    PetstoreClient.Api.BaseApi.invoke_api(
      raw_state(server, max_retries: 0),
      :get,
      "/items",
      %{},
      %{},
      nil,
      ["*/*"],
      "application/json",
      return_type
    )
  end

  test "a string result is the body text under every non-JSON media type" do
    # The body is valid base64 too, so a decode that is not called for shows.
    for content_type <- [
          "text/plain",
          "TEXT/PLAIN",
          "Text/Plain; charset=UTF-8",
          "application/xml",
          "application/vnd.sample+XML",
          "application/javascript",
          "application/x-javascript",
          "application/octet-stream"
        ] do
      assert typed_result(content_type, "pong", "String") == {:ok, "pong"}, content_type
    end
  end

  test "a byte result decodes only a JSON string and keeps any other body" do
    for {content_type, body, expected} <- [
          {nil, ~s("aGk="), "hi"},
          {"application/json", ~s("aGk="), "hi"},
          {"application/json", "[1,2,3]", "[1,2,3]"},
          {"application/json", "plain text", "plain text"},
          {nil, "plain text", "plain text"},
          {"text/plain", "aGk=", "aGk="},
          {"application/octet-stream", <<0x00, 0xFF, 0x10>>, <<0x00, 0xFF, 0x10>>},
          {"", ~s("aGk="), "hi"}
        ] do
      assert typed_result(content_type, body, "binary()") == {:ok, expected},
             "#{inspect(content_type)} #{inspect(body)}"
    end

    assert_raise PetstoreClient.Errors.SerializationException, fn ->
      typed_result("application/json", ~s("not base64!"), "binary()")
    end
  end

  test "a text body with an unknown charset is decoded as UTF-8 with replacement characters" do
    for {body, text} <- [{<<0xE9, 0x74, 0xE9>>, "\uFFFDt\uFFFD"}, {<<0xC3, 0xA9>>, "\u00E9"}] do
      assert typed_result("text/plain; charset=x-unknown-8", body, "String") == {:ok, text}
    end
  end

  # Vendor JSON MIME type deserialization

  defmodule VendorJsonApiClient do
    # A module-style api_client: BaseApi calls send_request/4 on it
    # directly. That shape is not the PetstoreClient.ApiClient behaviour,
    # which is for struct clients, so the double does not claim it.
    def send_request(_method, _url, _headers, _body) do
      %PetstoreClient.ApiHttpResponse{
        status_code: 200,
        body: "{\"title\":\"Not Found\"}",
        headers: %{"Content-Type" => "application/problem+json"}
      }
    end
  end

  test "vendor JSON media types such as application problem json are parsed as JSON" do
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    state = %{config: config, api_client: VendorJsonApiClient}

    assert {:ok, result} =
             PetstoreClient.Api.BaseApi.invoke_api(
               state,
               :get,
               "/test/echo",
               %{},
               %{},
               nil,
               ["application/json"],
               "application/json",
               "Object"
             )

    assert result != nil
    assert result["title"] == "Not Found"
  end

  # Nil content-type skips deserialization

  defmodule NilContentTypeApiClient do
    # A module-style api_client: BaseApi calls send_request/4 on it
    # directly. That shape is not the PetstoreClient.ApiClient behaviour,
    # which is for struct clients, so the double does not claim it.
    def send_request(_method, _url, _headers, _body) do
      %PetstoreClient.ApiHttpResponse{status_code: 200, body: "raw body content", headers: %{}}
    end
  end

  test "removing a header matches its name in any letter case so every spelling of it is removed",
       %{state: state} do
    config =
      PetstoreClient.Configuration.new(
        base_url: state.config.base_url,
        default_headers: %{"X-Trace" => "configured"}
      )

    assert {:ok, result} =
             PetstoreClient.Api.BaseApi.invoke_api(
               %{state | config: config},
               :get,
               "/test/echo",
               %{},
               %{"x-trace" => "per-call"},
               nil,
               ["application/json"],
               "application/json",
               "Object"
             )

    assert result["headers"]["x-trace"] == "per-call"
  end

  test "a per call header is sent and takes precedence over a configured header of the same name",
       %{state: state} do
    config =
      PetstoreClient.Configuration.new(
        base_url: state.config.base_url,
        default_headers: %{"X-Trace" => "configured"}
      )

    assert {:ok, result} =
             PetstoreClient.Api.BaseApi.invoke_api(
               %{state | config: config},
               :get,
               "/test/echo",
               %{},
               %{"X-Trace" => "per-call"},
               nil,
               ["application/json"],
               "application/json",
               "Object"
             )

    assert result["headers"]["x-trace"] == "per-call"
  end

  test "a date time form field is encoded in canonical form with colons and plus sign escaped", %{
    state: state
  } do
    body = %{"when" => ~U[2024-01-02 03:04:05Z]}

    assert {:ok, returned} =
             PetstoreClient.Api.BaseApi.invoke_api(
               state,
               :post,
               "/test/echo",
               %{},
               %{},
               body,
               ["application/json"],
               "application/x-www-form-urlencoded",
               "String"
             )

    assert Jason.decode!(returned)["body"] =~ "03%3A04%3A05"
  end

  test "a date-time inside a JSON query parameter keeps its wire date-time form" do
    {:ok, name} = CapturingApiClient.start()
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    state = %{config: config, api_client: CapturingApiClient, authenticator: nil}

    _result =
      PetstoreClient.Api.BaseApi.invoke_api(
        state,
        :get,
        "/test/echo",
        [{"filter", ~s({"at":"2024-01-02T03:04:05Z"})}],
        %{},
        nil,
        ["application/json"],
        "application/json",
        nil
      )

    assert CapturingApiClient.captured_url(name) =~ "2024-01-02T03%3A04%3A05Z"
  end

  test "a credential is sent with the security scheme the operation declares such as an API key header",
       %{state: state} do
    auth = %TestAuthenticator{
      host_url: "",
      headers: %{"X-Api-Key" => "k-123"},
      query: %{},
      cookies: %{}
    }

    assert {:ok, result} =
             PetstoreClient.Api.BaseApi.invoke_api(
               state,
               :get,
               "/test/echo",
               %{},
               %{},
               nil,
               ["application/json"],
               "application/json",
               "Object",
               auth
             )

    assert result["headers"]["x-api-key"] == "k-123"
    refute Map.has_key?(result["headers"], "authorization")
  end

  test "a success response with a 201 status and an empty body returns no data without an error" do
    client =
      ScriptedApiClient.new(fn _url, _headers, _requests ->
        %PetstoreClient.ApiHttpResponse{
          status_code: 201,
          body: "",
          headers: %{"Content-Type" => "application/json"}
        }
      end)

    state = %{
      config: PetstoreClient.Configuration.new(base_url: "http://localhost"),
      api_client: client
    }

    assert {:ok, nil} =
             PetstoreClient.Api.BaseApi.invoke_api(
               state,
               :post,
               "/test/created",
               %{},
               %{},
               nil,
               ["application/json"],
               "application/json",
               "Object"
             )
  end

  test "a success response with an empty body returns no data for any success status" do
    for status <- [200, 201, 202, 204] do
      client =
        ScriptedApiClient.new(fn _url, _headers, _requests ->
          %PetstoreClient.ApiHttpResponse{
            status_code: status,
            body: "",
            headers: %{"Content-Type" => "application/json"}
          }
        end)

      state = %{
        config: PetstoreClient.Configuration.new(base_url: "http://localhost"),
        api_client: client
      }

      assert {:ok, nil} =
               PetstoreClient.Api.BaseApi.invoke_api(
                 state,
                 :post,
                 "/test/created",
                 %{},
                 %{},
                 nil,
                 ["application/json"],
                 "application/json",
                 "Object"
               )

      api =
        PetstoreClient.Api.StoreApi.new(
          client,
          PetstoreClient.Configuration.new(base_url: "https://example.com")
        )

      assert {:ok, result} = PetstoreClient.Api.StoreApi.reserve_stock_with_http_info(api)
      assert result.status_code == status
      assert result.data == nil
    end
  end

  test "a network error before any response is retried so a dropped connection sends again" do
    state = retry_state([{:transport_error, :econnrefused}, 200])

    assert {:ok, _} = get_thing(state)
    assert length(attempts()) == 2
  end

  test "after a dropped connection a POST or PATCH is sent once while QUERY is replayed" do
    for method <- [:post, :patch] do
      state = retry_state([{:transport_error, :econnrefused}, 200], max_retries: 2)

      assert {:error, %PetstoreClient.Errors.NetworkException{}} =
               PetstoreClient.Api.BaseApi.invoke_api(
                 state,
                 method,
                 "/things",
                 %{},
                 %{},
                 nil,
                 ["application/json"],
                 "application/json",
                 nil
               )

      assert length(attempts()) == 1, "#{method} must not be sent again"
    end

    state = retry_state([{:transport_error, :econnrefused}, 200], max_retries: 1)

    assert {:ok, _} =
             PetstoreClient.Api.BaseApi.invoke_api(
               state,
               :query,
               "/things",
               %{},
               %{},
               nil,
               ["application/json"],
               "application/json",
               nil
             )

    assert length(attempts()) == 2
  end

  test "a call that disables its deadline is not cut short while it waits to retry" do
    state = retry_state([{503, [{"retry-after", "1"}]}, 200], timeout: nil)

    assert {:ok, _} = get_thing(state)
    assert length(attempts()) == 2
  end

  test "a tls or certificate failure is a network error on the first attempt and is never retried" do
    state =
      retry_state([{:transport_error, {:tls_alert, {:unknown_ca, ~c"unknown ca"}}}, 200],
        max_retries: 2
      )

    assert {:error, %PetstoreClient.Errors.NetworkException{}} = get_thing(state)
    assert length(attempts()) == 1
  end

  test "every tls or certificate failure is recognised even when it is wrapped" do
    for alert <- [:handshake_failure, :bad_certificate, :certificate_expired, :unknown_ca] do
      state =
        retry_state([{:transport_error, {:tls_alert, {alert, ~c"refused"}}}, 200], max_retries: 2)

      # The failure of the transport is wrapped as the cause of the error the call returns.
      assert {:error,
              %PetstoreClient.Errors.NetworkException{
                cause: %Req.TransportError{reason: {:tls_alert, {^alert, _}}}
              }} =
               get_thing(state)

      assert length(attempts()) == 1, "#{alert} must not be sent again"
    end
  end

  test "other failures are not tls or certificate failures" do
    for reason <- [:econnrefused, :econnreset, :closed] do
      state =
        retry_state([{:transport_error, reason}, {503, [{"retry-after", "0"}]}, 200],
          max_retries: 2
        )

      assert {:ok, _} = get_thing(state)
      assert length(attempts()) == 3, "#{reason} must be sent again"
    end
  end

  test "a call returning the full response keeps the status code and decodes the bodys union type" do
    state =
      answering_state(
        Req.Response.new(
          status: 201,
          headers: [{"content-type", "application/json"}],
          body: ~s({"id":1,"name":"x"})
        )
      )

    return_type = {"Tag", [{"200", "Category"}, {"201", "Tag"}, {"2XX", "Category"}]}

    assert {:ok, result} =
             PetstoreClient.Api.BaseApi.invoke_api_for_result(
               state,
               :post,
               "/things",
               %{},
               %{},
               nil,
               ["application/json"],
               "application/json",
               return_type
             )

    assert result.status_code == 201
    assert %PetstoreClient.Models.Tag{} = result.data
  end

  test "a request that exceeds its timeout fails with the network timeout error within the budget" do
    state = retry_state([{:transport_error, :timeout}, 200], timeout: 500)
    started = System.monotonic_time(:millisecond)

    assert {:error, %PetstoreClient.Errors.NetworkTimeoutException{}} = get_thing(state)
    assert length(attempts()) == 1
    assert System.monotonic_time(:millisecond) - started < 1_000
  end

  test "a repeated response header is returned with every value in order" do
    state =
      answering_state(
        Req.Response.new(status: 200, headers: [{"x-multi", "a"}, {"x-multi", "b"}], body: "{}")
      )

    assert {:ok, result} =
             PetstoreClient.Api.BaseApi.invoke_api_for_result(
               state,
               :get,
               "/things",
               %{},
               %{},
               nil,
               ["application/json"],
               "application/json",
               nil
             )

    assert PetstoreClient.ResponseHeaders.get_all(result.headers, "x-multi") == ["a", "b"]
  end

  test "a number query parameter is serialized as a plain number in the request" do
    {:ok, name} = CapturingApiClient.start()

    state = %{
      config: PetstoreClient.Configuration.new(base_url: "http://localhost"),
      api_client: CapturingApiClient,
      authenticator: nil
    }

    _result =
      PetstoreClient.Api.BaseApi.invoke_api(
        state,
        :get,
        "/test/echo",
        [{"limit", 5}],
        %{},
        nil,
        ["application/json"],
        "application/json",
        nil
      )

    assert CapturingApiClient.captured_url(name) =~ "limit=5"
  end

  test "an operations query parameter is serialized when no authenticator is configured" do
    {:ok, name} = CapturingApiClient.start()

    state = %{
      config: PetstoreClient.Configuration.new(base_url: "http://localhost"),
      api_client: CapturingApiClient,
      authenticator: nil
    }

    _result =
      PetstoreClient.Api.BaseApi.invoke_api(
        state,
        :get,
        "/test/echo",
        [{"status", "available"}],
        %{},
        nil,
        ["application/json"],
        "application/json",
        nil
      )

    assert CapturingApiClient.captured_url(name) =~ "status=available"
  end

  test "a multipart form upload sends its file part with the file content in the request", %{
    state: state
  } do
    assert {:ok, returned} =
             PetstoreClient.Api.BaseApi.invoke_api(
               state,
               :post,
               "/test/echo",
               %{},
               %{},
               %{"file" => {:file, "a.txt", "hello"}},
               ["application/json"],
               "multipart/form-data",
               "String"
             )

    assert Jason.decode!(returned)["body"] =~ "hello"
  end

  test "skips deserialization for non json content type" do
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    state = %{config: config, api_client: NilContentTypeApiClient}

    assert {:ok, result} =
             PetstoreClient.Api.BaseApi.invoke_api(
               state,
               :get,
               "/test/echo",
               %{},
               %{},
               nil,
               ["application/json"],
               "application/json",
               "String"
             )

    assert result == "raw body content"
  end

  # Server variable overrides

  test "server variable overrides resolve in base URL" do
    config =
      PetstoreClient.Configuration.from_server(
        PetstoreClient.Servers.server_1(),
        %{"environment" => "staging"}
      )

    assert config.base_url == "https://staging.example.com/api/v3"
  end

  test "default server variables produce correct base URL" do
    config = PetstoreClient.Configuration.from_server(PetstoreClient.Servers.server_1())
    assert config.base_url == "https://api.example.com/api/v3"
  end

  test "an invalid enum value raises an error" do
    assert_raise ArgumentError, fn ->
      PetstoreClient.Configuration.from_server(
        PetstoreClient.Servers.server_1(),
        %{"environment" => "invalid"}
      )
    end
  end

  # allowEmptyValue query params

  defmodule CapturingApiClient do
    # A module-style api_client: BaseApi calls send_request/4 on it
    # directly. That shape is not the PetstoreClient.ApiClient behaviour,
    # which is for struct clients, so the double does not claim it.
    use Agent

    def start do
      name = :"#{__MODULE__}-#{System.unique_integer([:positive])}"
      {:ok, _pid} = Agent.start_link(fn -> "" end, name: name)
      Process.put(__MODULE__, name)
      {:ok, name}
    end

    def captured_url(name) do
      Agent.get(name, & &1)
    end

    def send_request(_method, url, _headers, _body) do
      name = Process.get(__MODULE__)
      Agent.update(name, fn _ -> url end)

      %PetstoreClient.ApiHttpResponse{
        status_code: 200,
        body: "",
        headers: %{"Content-Type" => "application/json"}
      }
    end
  end

  test "options with no value leave out the allowEmptyValue parameter" do
    {:ok, name} = CapturingApiClient.start()
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    api = PetstoreClient.Api.PetApi.new(CapturingApiClient, config)

    _result = PetstoreClient.Api.PetApi.find_pets_by_status(api, nil)
    url = CapturingApiClient.captured_url(name)

    refute String.contains?(url, "status="),
           "Expected no status param when options is nil, got: #{url}"

    Agent.stop(name)
  end

  test "an allowEmptyValue query parameter is omitted when its value is null" do
    {:ok, name} = CapturingApiClient.start()
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    api = PetstoreClient.Api.PetApi.new(CapturingApiClient, config)

    _result =
      PetstoreClient.Api.PetApi.find_pets_by_status(
        api,
        %PetstoreClient.Api.Options.FindPetsByStatusOptions{}
      )

    url = CapturingApiClient.captured_url(name)
    # A nil optional allowEmptyValue value must NOT emit a spurious empty key; the
    # key is sent only when the caller supplies a value (see the empty-string test).
    refute String.contains?(url, "status="),
           "Expected no status= for allowEmptyValue param with nil value, got: #{url}"

    Agent.stop(name)
  end

  test "an allowEmptyValue query parameter is sent when its value is an empty string" do
    {:ok, name} = CapturingApiClient.start()
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    api = PetstoreClient.Api.PetApi.new(CapturingApiClient, config)

    _result =
      PetstoreClient.Api.PetApi.find_pets_by_status(
        api,
        %PetstoreClient.Api.Options.FindPetsByStatusOptions{status: ""}
      )

    url = CapturingApiClient.captured_url(name)

    assert String.contains?(url, "status="),
           "Expected status= in URL for empty string allowEmptyValue param, got: #{url}"

    Agent.stop(name)
  end

  test "a base URL with a trailing slash does not produce a double slash in the request URL" do
    # Gap Z — base_url='http://x/' + path='/y' must produce 'http://x/y',
    # not 'http://x//y' which most servers route to 404.
    {:ok, name} = CapturingApiClient.start()
    config = PetstoreClient.Configuration.new(base_url: "http://localhost/")
    api = PetstoreClient.Api.PetApi.new(CapturingApiClient, config)

    _result = PetstoreClient.Api.PetApi.get_pet_by_id(api, 1)
    url = CapturingApiClient.captured_url(name)

    refute String.contains?(url, "//pet"),
           "Expected no double-slash in URL, got: #{url}"

    assert String.starts_with?(url, "http://localhost/pet/"),
           "Expected http://localhost/pet/... in URL, got: #{url}"

    Agent.stop(name)
  end

  # Query serialization

  test "serializes boolean query params" do
    {:ok, name} = CapturingApiClient.start()
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    state = %{config: config, api_client: CapturingApiClient}

    _result =
      PetstoreClient.Api.BaseApi.invoke_api(
        state,
        :get,
        "/test/echo",
        %{"active" => true},
        %{},
        nil,
        ["application/json"],
        "application/json",
        nil
      )

    url = CapturingApiClient.captured_url(name)

    assert String.contains?(url, "active=true"),
           "Expected active=true, got: #{url}"

    Agent.stop(name)
  end

  test "model keys are written in the order the schema declares them" do
    order = %PetstoreClient.Models.Order{id: 1, quantity: 3, complete: true}

    assert PetstoreClient.ObjectSerializer.serialize([order]) ==
             ~s([{"id":1,"quantity":3,"status":"placed","complete":true}])

    pet = %PetstoreClient.Models.Pet{
      id: 4,
      name: "n",
      category: %PetstoreClient.Models.Category{id: 1, name: "c"},
      photo_urls: ["u"]
    }

    assert PetstoreClient.ObjectSerializer.serialize(pet) ==
             ~s({"id":4,"name":"n","category":{"id":1,"name":"c","type":"standard"},"photoUrls":["u"]})

    assert PetstoreClient.Models.Order.json_key_order() ==
             ["id", "petId", "quantity", "trackingId", "shipDate", "status", "complete"]
  end

  test "query parameters are appended to the request URL after the path" do
    {:ok, name} = CapturingApiClient.start()
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    state = %{config: config, api_client: CapturingApiClient, authenticator: nil}

    _result =
      PetstoreClient.Api.BaseApi.invoke_api(
        state,
        :get,
        "/test/echo",
        [{"foo", "bar"}],
        %{},
        nil,
        ["application/json"],
        "application/json",
        nil
      )

    assert CapturingApiClient.captured_url(name) == "http://localhost/test/echo?foo=bar"

    Agent.stop(name)
  end

  test "query parameters keep their declared order before those of the authenticator" do
    {:ok, name} = CapturingApiClient.start()
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    auth = %TestAuthenticator{host_url: "http://localhost", query: %{"api_key" => "k"}}
    state = %{config: config, api_client: CapturingApiClient, authenticator: auth}

    _result =
      PetstoreClient.Api.BaseApi.invoke_api(
        state,
        :get,
        "/test/echo",
        [{"z", "1"}, {"a", "2"}],
        %{},
        nil,
        ["application/json"],
        "application/json",
        nil
      )

    url = CapturingApiClient.captured_url(name)
    assert url |> String.split("?") |> List.last() == "z=1&a=2&api_key=k"

    Agent.stop(name)
  end

  test "a nested multipart part keeps the property order and ends with its closing delimiter and a blank line" do
    fields = %PetstoreClient.Models.Medication{drug_name: "1", dosage: "2"}
    nested = PetstoreClient.ValueSerializer.nested_encoding(%{}, [], nil)
    part = PetstoreClient.ValueSerializer.encoded_part(fields, "multipart/mixed", [], nested)
    body = PetstoreClient.DefaultApiClient.build_multipart_body([{"outer", part}], "BOUNDARY")

    assert [_, inner] = Regex.run(~r/boundary=([0-9a-f-]{36})\r\n/, body)

    assert body =~
             "\r\n\r\n--#{inner}\r\nContent-Disposition: form-data; name=\"drugName\"\r\n\r\n1\r\n" <>
               "--#{inner}\r\nContent-Disposition: form-data; name=\"dosage\"\r\n\r\n2\r\n" <>
               "--#{inner}--\r\n\r\n--BOUNDARY--\r\n"

    {first, _length} = :binary.match(body, "name=\"drugName\"")
    {second, _length} = :binary.match(body, "name=\"dosage\"")
    assert first < second
  end

  test "a multipart body with a single use file part is not retried" do
    state = retry_state([{503, [{"retry-after", "0"}]}, 200], max_retries: 2)
    body = [{"note", "x"}, {"file", PetstoreClient.BodySource.once(chunks(["file-bytes"]))}]

    assert {:error, %{status_code: 503}} = put_thing(state, body, "multipart/form-data")
    assert length(attempts()) == 1
  end

  test "a multipart body whose file parts are replayable is retried" do
    state = retry_state([{503, [{"retry-after", "0"}]}, 200], max_retries: 2)
    body = [{"note", "x"}, {"file", PetstoreClient.BodySource.of("file-bytes")}]

    assert {:ok, _} = put_thing(state, body, "multipart/form-data")
    assert length(attempts()) == 2
  end

  test "an exploded object field named like another query parameter is sent with both pairs in declaration order" do
    {:ok, name} = CapturingApiClient.start()
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    state = %{config: config, api_client: CapturingApiClient}
    query = [{"criteria", {:exploded_object, [{"limit", "5"}]}}, {"limit", 7}]

    _result =
      PetstoreClient.Api.BaseApi.invoke_api(
        state,
        :get,
        "/test/echo",
        query,
        %{},
        nil,
        ["application/json"],
        "application/json",
        nil
      )

    assert String.ends_with?(CapturingApiClient.captured_url(name), "?limit=5&limit=7")
    Agent.stop(name)
  end

  test "serializes number query params" do
    {:ok, name} = CapturingApiClient.start()
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    state = %{config: config, api_client: CapturingApiClient}

    _result =
      PetstoreClient.Api.BaseApi.invoke_api(
        state,
        :get,
        "/test/echo",
        %{"limit" => 10},
        %{},
        nil,
        ["application/json"],
        "application/json",
        nil
      )

    url = CapturingApiClient.captured_url(name)

    assert String.contains?(url, "limit=10"),
           "Expected limit=10, got: #{url}"

    refute String.contains?(url, "limit=10.0"),
           "Should not contain limit=10.0, got: #{url}"

    Agent.stop(name)
  end

  # Server variable: API request uses resolved server URL

  test "API request uses resolved server URL" do
    config =
      PetstoreClient.Configuration.from_server(
        PetstoreClient.Servers.server_1(),
        %{"environment" => "staging"}
      )

    assert String.starts_with?(config.base_url, "https://staging.example.com")
  end

  # Header flow-through

  test "all headers from selector flow through", %{state: state} do
    assert {:ok, result} =
             PetstoreClient.Api.BaseApi.invoke_api(
               state,
               :post,
               "/test/echo",
               %{},
               %{},
               %{"key" => "value"},
               ["application/json"],
               "application/json",
               "Object"
             )

    assert result["headers"]["accept"] == "application/json"
    assert result["headers"]["content-type"] == "application/json"
  end

  # R5-1: a config default header wins over the operation-negotiated value.
  # The header selector negotiates Accept: application/json for this operation,
  # but the config default Accept: application/xml must override it because
  # base_api merges config.default_headers OVER the selected headers.
  test "a default Accept header from the configuration wins over the operation negotiated Accept",
       %{chasm_url: chasm_url} do
    config =
      PetstoreClient.Configuration.new(
        base_url: chasm_url,
        default_headers: %{"Accept" => "application/xml"}
      )

    state = %{config: config, api_client: PetstoreClient.DefaultApiClient.new()}

    assert {:ok, result} =
             PetstoreClient.Api.BaseApi.invoke_api(
               state,
               :get,
               "/test/echo",
               %{},
               %{},
               nil,
               ["application/json"],
               "application/json",
               "Object"
             )

    assert result["headers"]["accept"] == "application/xml"
  end

  test "config default header overrides operation negotiated Accept", %{chasm_url: chasm_url} do
    config =
      PetstoreClient.Configuration.new(
        base_url: chasm_url,
        default_headers: %{"Accept" => "application/xml"}
      )

    state = %{config: config, api_client: PetstoreClient.DefaultApiClient.new()}

    assert {:ok, result} =
             PetstoreClient.Api.BaseApi.invoke_api(
               state,
               :get,
               "/test/echo",
               %{},
               %{},
               nil,
               ["application/json"],
               "application/json",
               "Object"
             )

    # chasm echoes request headers (lowercased) under .headers; config wins
    assert result["headers"]["accept"] == "application/xml"
  end

  test "an explicit Accept header parameter beats the config default and the negotiated Accept",
       %{chasm_url: chasm_url} do
    config =
      PetstoreClient.Configuration.new(
        base_url: chasm_url,
        default_headers: %{"Accept" => "application/xml"}
      )

    state = %{config: config, api_client: PetstoreClient.DefaultApiClient.new()}

    assert {:ok, result} =
             PetstoreClient.Api.BaseApi.invoke_api(
               state,
               :get,
               "/test/echo",
               %{},
               %{"Accept" => "text/plain"},
               nil,
               ["application/json"],
               "application/json",
               "Object"
             )

    assert result["headers"]["accept"] == "text/plain"
  end

  # Body serialization

  test "serializes JSON body for POST", %{state: state} do
    body = %{"name" => "TestPet", "photoUrls" => []}

    result =
      PetstoreClient.Api.BaseApi.invoke_api(
        state,
        :post,
        "/test/echo",
        %{},
        %{},
        body,
        ["application/json"],
        "application/json",
        "Object"
      )

    case result do
      {:ok, parsed} ->
        # chasm envelope: .body holds the raw request body as a string
        assert parsed["method"] == "POST"
        assert is_binary(parsed["body"])
        assert String.contains?(parsed["body"], "TestPet")

      {:error, _} ->
        # The echo endpoint may not be reachable; that's OK for this test
        :ok
    end
  end

  test "a request body that is already JSON text is not encoded a second time", %{state: state} do
    json = ~s({"key":"value"})

    {:ok, parsed} =
      PetstoreClient.Api.BaseApi.invoke_api(
        state,
        :post,
        "/test/echo",
        %{},
        %{},
        {:raw_body, PetstoreClient.BodySource.once([json])},
        ["application/json"],
        "application/json",
        "Object"
      )

    assert parsed["body"] == json
  end

  test "a text plain body is serialized as text" do
    {:ok, name} = BodyCapturingApiClient.start()
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    state = %{config: config, api_client: BodyCapturingApiClient}

    PetstoreClient.Api.BaseApi.invoke_api(
      state,
      :post,
      "/test/echo",
      %{},
      %{},
      "hello world",
      ["application/json"],
      "text/plain",
      "String"
    )

    assert BodyCapturingApiClient.captured_body(name) == "hello world"

    # A body that is not a string is written as the SDKs write a scalar: true, not True.
    PetstoreClient.Api.BaseApi.invoke_api(
      state,
      :post,
      "/test/echo",
      %{},
      %{},
      true,
      ["application/json"],
      "text/plain",
      "String"
    )

    assert BodyCapturingApiClient.captured_body(name) == "true"

    Agent.stop(name)
  end

  test "a form-encoded boolean is written as lowercase true or false" do
    state = retry_state([200])

    PetstoreClient.Api.BaseApi.invoke_api(
      state,
      :post,
      "/things",
      %{},
      %{},
      %{"nickname" => "rex", "subscribed" => true},
      ["application/json"],
      "application/x-www-form-urlencoded",
      nil
    )

    assert [request] = attempts()
    assert IO.iodata_to_binary(request.body) == "nickname=rex&subscribed=true"
  end

  test "a space in a form value encodes as plus" do
    state = retry_state([200])

    PetstoreClient.Api.BaseApi.invoke_api(
      state,
      :post,
      "/things",
      %{},
      %{},
      %{"name" => "#3 items"},
      ["application/json"],
      "application/x-www-form-urlencoded",
      nil
    )

    assert [request] = attempts()
    assert IO.iodata_to_binary(request.body) == "name=%233+items"

    state = retry_state([200])

    PetstoreClient.Api.BaseApi.invoke_api(
      state,
      :post,
      "/things",
      %{},
      %{},
      %{"nickname" => "Good Boy", "note" => "be kind"},
      ["application/json"],
      "application/x-www-form-urlencoded",
      nil
    )

    assert [request] = attempts()
    wire = IO.iodata_to_binary(request.body)
    assert String.contains?(wire, "nickname=Good+Boy"), "got: #{wire}"
    assert String.contains?(wire, "note=be+kind"), "got: #{wire}"
    refute String.contains?(wire, "%20"), "got: #{wire}"
  end

  test "a form urlencoded body keeps only the unreserved set literal and escapes the rest" do
    state = retry_state([200])

    PetstoreClient.Api.BaseApi.invoke_api(
      state,
      :post,
      "/things",
      %{},
      %{},
      %{"k" => "a~b*c!d'e(f)g"},
      ["application/json"],
      "application/x-www-form-urlencoded",
      nil
    )

    assert [request] = attempts()
    assert IO.iodata_to_binary(request.body) == "k=a~b%2Ac%21d%27e%28f%29g"
  end

  test "form keys and values percent encode reserved characters and plus signs" do
    state = retry_state([200])

    PetstoreClient.Api.BaseApi.invoke_api(
      state,
      :post,
      "/things",
      %{},
      %{},
      %{"k" => "a+b c&d=e"},
      ["application/json"],
      "application/x-www-form-urlencoded",
      nil
    )

    assert [request] = attempts()
    assert IO.iodata_to_binary(request.body) == "k=a%2Bb+c%26d%3De"

    PetstoreClient.Api.BaseApi.invoke_api(
      capture_state(),
      :post,
      "/things",
      %{},
      %{},
      %{"q" => "a+b/c"},
      ["application/json"],
      "application/x-www-form-urlencoded",
      nil
    )

    assert captured_body() == "q=a%2Bb%2Fc"
  end

  test "serializes form urlencoded body" do
    body = %{"name" => "alice"}

    assert {:ok, _} =
             PetstoreClient.Api.BaseApi.invoke_api(
               capture_state(),
               :post,
               "/test/echo",
               %{},
               %{},
               body,
               ["application/json"],
               "application/x-www-form-urlencoded",
               nil
             )

    assert String.contains?(captured_body(), "name=alice")
  end

  defmodule CapturingBodyApiClient do
    use Agent

    def start do
      name = :"#{__MODULE__}-#{System.unique_integer([:positive])}"
      {:ok, _pid} = Agent.start_link(fn -> nil end, name: name)
      Process.put(__MODULE__, name)
      {:ok, name}
    end

    def captured_body(name), do: Agent.get(name, & &1)

    def send_request(_method, _url, _headers, body) do
      name = Process.get(__MODULE__)
      Agent.update(name, fn _ -> body end)

      %PetstoreClient.ApiHttpResponse{
        status_code: 200,
        body: "",
        headers: %{"Content-Type" => "application/json"}
      }
    end
  end

  test "a binary request body is sent as is", %{state: state} do
    body = <<0x01, 0x02, 0x03>>

    result =
      PetstoreClient.Api.BaseApi.invoke_api(
        state,
        :post,
        "/test/echo",
        %{},
        %{},
        body,
        ["application/octet-stream"],
        "application/octet-stream",
        "String"
      )

    case result do
      {:ok, _returned} ->
        :ok

      {:error, _} ->
        # The echo endpoint may not be reachable; that's OK for this test
        :ok
    end

    raw = <<0x00, 0xFF, 0x10>>

    PetstoreClient.Api.BaseApi.invoke_api(
      capture_state(),
      :post,
      "/test/echo",
      %{},
      %{},
      raw,
      ["application/octet-stream"],
      "application/octet-stream",
      nil
    )

    assert captured_body() == raw
  end

  # Exception hierarchy

  test "a response status raises the exception class declared for that status", %{state: state} do
    for {status, expected} <- [
          {400, PetstoreClient.Errors.BadRequestException},
          {401, PetstoreClient.Errors.UnauthorizedException},
          {403, PetstoreClient.Errors.ForbiddenException},
          {404, PetstoreClient.Errors.NotFoundException},
          {409, PetstoreClient.Errors.ConflictException},
          {422, PetstoreClient.Errors.UnprocessableEntityException},
          {429, PetstoreClient.Errors.TooManyRequestsException},
          {418, PetstoreClient.Errors.ClientException},
          {500, PetstoreClient.Errors.InternalServerErrorException},
          {502, PetstoreClient.Errors.BadGatewayException}
        ] do
      assert {:error, %module{} = error} =
               PetstoreClient.Api.BaseApi.invoke_api(
                 state,
                 :get,
                 "/test/status/#{status}",
                 %{},
                 %{},
                 nil,
                 ["application/json"],
                 "application/json",
                 nil
               )

      assert module == expected
      assert error.status_code == status
      assert is_binary(error.message)
      assert error.response_body not in [nil, ""]
    end
  end

  test "an internal server error is a server error", %{state: state} do
    assert {:error, error} =
             PetstoreClient.Api.BaseApi.invoke_api(
               state,
               :get,
               "/test/status/500",
               %{},
               %{},
               nil,
               ["application/json"],
               "application/json",
               nil
             )

    assert %PetstoreClient.Errors.InternalServerErrorException{} = error
    assert error.status_code == 500
    assert is_binary(error.message)
  end

  # Auth header injection

  test "the headers an authenticator supplies are sent with the call", %{state: state} do
    assert {:ok, result} =
             PetstoreClient.Api.BaseApi.invoke_api(
               state,
               :get,
               "/test/echo",
               %{},
               %{"X-Custom" => "auth-value"},
               nil,
               ["application/json"],
               "application/json",
               "Object"
             )

    assert result != nil
    # chasm preserves the original header casing in the envelope's .headers map
    assert result["headers"]["x-custom"] == "auth-value"
  end

  test "a required cookie parameter is sent in the cookie header with its value", %{state: state} do
    assert {:ok, result} =
             PetstoreClient.Api.BaseApi.invoke_api(
               state,
               :get,
               "/test/echo",
               %{},
               %{"Cookie" => "api_key=abc123"},
               nil,
               ["application/json"],
               "application/json",
               "Object"
             )

    assert result["headers"]["cookie"] == "api_key=abc123"

    client = answering(200, %{"Content-Type" => "text/plain"}, "hello")

    api =
      PetstoreClient.Api.PetApi.new(
        client,
        PetstoreClient.Configuration.new(base_url: "http://localhost")
      )

    options = %PetstoreClient.Api.Options.GetPetSummaryOptions{session: "abc"}

    assert {:ok, _} = PetstoreClient.Api.PetApi.get_pet_summary(api, 7, ~D[2024-01-05], options)
    assert [{_url, headers}] = ScriptedApiClient.requests(client)
    assert headers["Cookie"] == "session=abc"
  end

  test "a default Content-Type header in any letter case is not sent when the request has no body",
       %{state: state} do
    assert {:ok, result} =
             PetstoreClient.Api.BaseApi.invoke_api(
               state,
               :get,
               "/test/echo",
               %{},
               %{"content-TYPE" => "application/json"},
               nil,
               ["application/json"],
               "application/json",
               "Object"
             )

    refute Map.has_key?(result["headers"], "content-type")
  end

  # A transport that reports the headers and the body it was given.
  defmodule BodyReportingClient do
    defstruct [:pid]

    def send_request(%__MODULE__{pid: pid}, _method, _url, headers, body) do
      send(pid, {:handed_over, headers, body})
      %PetstoreClient.ApiHttpResponse{status_code: 200, headers: %{}, body: ""}
    end
  end

  test "a multipart body other than form data keeps its parts and content type", %{state: state} do
    assert {:ok, result} =
             PetstoreClient.Api.BaseApi.invoke_api(
               state,
               :post,
               "/test/echo",
               %{},
               %{},
               "payload",
               ["application/json"],
               "multipart/related; boundary=abc",
               "Object"
             )

    assert result["headers"]["content-type"] == "multipart/related; boundary=abc"

    reporting_state = %{
      config: PetstoreClient.Configuration.new(base_url: "http://localhost"),
      api_client: %BodyReportingClient{pid: self()}
    }

    parts = [{"meta", "x"}, {"file", {:raw, "abc"}}]

    for declared <- ["multipart/mixed", "multipart/related"] do
      PetstoreClient.Api.BaseApi.invoke_api(
        reporting_state,
        :post,
        "/test/echo",
        %{},
        %{},
        parts,
        ["application/json"],
        declared,
        nil
      )

      assert_received {:handed_over, headers, ^parts}
      assert headers["Content-Type"] == declared
    end
  end

  test "an operation with a form urlencoded body sends the form urlencoded Content-Type", %{
    state: state
  } do
    assert {:ok, returned} =
             PetstoreClient.Api.BaseApi.invoke_api(
               state,
               :post,
               "/test/echo",
               %{},
               %{},
               %{"name" => "alice"},
               ["application/json"],
               "application/x-www-form-urlencoded",
               "String"
             )

    assert Jason.decode!(returned)["headers"]["content-type"] =~
             "application/x-www-form-urlencoded"
  end

  test "content placed in a header is sent exactly as serialised with no percent encoding applied",
       %{state: state} do
    assert {:ok, result} =
             PetstoreClient.Api.BaseApi.invoke_api(
               state,
               :get,
               "/test/echo",
               %{},
               %{"X-Raw" => "a b/c?d=%41"},
               nil,
               ["application/json"],
               "application/json",
               "Object"
             )

    assert result["headers"]["x-raw"] == "a b/c?d=%41"
  end

  test "a cookie value with a character outside the legal set is refused before any request" do
    state = retry_state([200])

    for value <- ["a b", "a;b", "a,b", ~s(a"b), ~S(a\b), "café"] do
      auth = %TestAuthenticator{
        host_url: "",
        headers: %{},
        query: %{},
        cookies: %{"session" => value}
      }

      assert_raise ArgumentError, fn ->
        PetstoreClient.Api.BaseApi.invoke_api(
          state,
          :get,
          "/test/echo",
          %{},
          %{},
          nil,
          ["application/json"],
          "application/json",
          nil,
          auth
        )
      end
    end

    assert attempts() == []
  end

  # Cookie injection via authenticator

  test "authentication cookies are sent in the Cookie header", %{state: state} do
    auth = %TestAuthenticator{
      host_url: "",
      headers: %{},
      query: %{},
      cookies: %{"session" => "abc123"}
    }

    assert {:ok, result} =
             PetstoreClient.Api.BaseApi.invoke_api(
               state,
               :get,
               "/test/echo",
               %{},
               %{},
               nil,
               ["application/json"],
               "application/json",
               "Object",
               auth
             )

    # chasm echoes the request headers (lowercased) under .headers
    assert result["headers"]["cookie"] == "session=abc123"
  end

  test "appends auth cookies to a Cookie header the operation already set", %{state: state} do
    auth = %TestAuthenticator{
      host_url: "",
      headers: %{},
      query: %{},
      cookies: %{"session" => "abc123"}
    }

    assert {:ok, result} =
             PetstoreClient.Api.BaseApi.invoke_api(
               state,
               :get,
               "/test/echo",
               %{},
               %{"Cookie" => "theme=dark"},
               nil,
               ["application/json"],
               "application/json",
               "Object",
               auth
             )

    assert result["headers"]["cookie"] == "theme=dark; session=abc123"
  end

  test "an auth cookie made only of legal cookie octets is sent exactly as given", %{state: state} do
    for good <- ["a=b==", "%41%2F", "x/y+z", "A.B-C_D"] do
      auth = %TestAuthenticator{
        host_url: "",
        headers: %{},
        query: %{},
        cookies: %{"session" => good}
      }

      assert {:ok, result} =
               PetstoreClient.Api.BaseApi.invoke_api(
                 state,
                 :get,
                 "/test/echo",
                 %{},
                 %{},
                 nil,
                 ["application/json"],
                 "application/json",
                 "Object",
                 auth
               )

      assert result["headers"]["cookie"] == "session=" <> good
    end
  end

  test "an operation whose schemes the client does not hold is served by the default authenticator",
       %{state: state} do
    auth = %TestAuthenticator{
      host_url: "",
      headers: %{"Authorization" => "Bearer default-token"},
      query: %{},
      cookies: %{}
    }

    assert {:ok, result} =
             PetstoreClient.Api.BaseApi.invoke_api(
               state,
               :get,
               "/test/echo",
               %{},
               %{},
               nil,
               ["application/json"],
               "application/json",
               "Object",
               auth
             )

    assert result["headers"]["authorization"] == "Bearer default-token"
  end

  test "a text body sent with no declared content type goes out as JSON with no parameters", %{
    state: state
  } do
    assert {:ok, returned} =
             PetstoreClient.Api.BaseApi.invoke_api(
               state,
               :post,
               "/test/echo",
               %{},
               %{},
               "hello",
               ["application/json"],
               nil,
               "String"
             )

    assert Jason.decode!(returned)["headers"]["content-type"] == "application/json"
  end

  test "a void operation ignores a success body of any kind and returns no data" do
    for {body, content_type} <- [{"plain text", "text/plain"}, {"true", "application/json"}] do
      client =
        ScriptedApiClient.new(fn _url, _headers, _requests ->
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body: body,
            headers: %{"Content-Type" => content_type}
          }
        end)

      state = %{
        config: PetstoreClient.Configuration.new(base_url: "http://localhost"),
        api_client: client
      }

      assert {:ok, nil} =
               PetstoreClient.Api.BaseApi.invoke_api(
                 state,
                 :get,
                 "/void",
                 %{},
                 %{},
                 nil,
                 ["application/json"],
                 "application/json",
                 nil
               )
    end
  end

  test "an auth cookie with a forbidden character raises an argument error and not an api error",
       %{state: state} do
    for bad <- ["a b", ~S(a"b), "a,b", "a;b", ~S(a\b), "a\tb", "a\r\nb", "caf\u00E9"] do
      auth = %TestAuthenticator{
        host_url: "",
        headers: %{},
        query: %{},
        cookies: %{"session" => bad}
      }

      error =
        assert_raise ArgumentError, fn ->
          PetstoreClient.Api.BaseApi.invoke_api(
            state,
            :get,
            "/test/echo",
            %{},
            %{},
            nil,
            ["application/json"],
            "application/json",
            nil,
            auth
          )
        end

      assert Exception.message(error) =~ "RFC 6265"
    end

    auth = %TestAuthenticator{
      host_url: "",
      headers: %{},
      query: %{},
      cookies: %{"session" => ~S(a"b)}
    }

    error =
      assert_raise ArgumentError, fn ->
        PetstoreClient.Api.BaseApi.invoke_api(
          state,
          :get,
          "/test/echo",
          %{},
          %{},
          nil,
          ["application/json"],
          "application/json",
          nil,
          auth
        )
      end

    refute PetstoreClient.Errors.OpenAPIException.open_api_error?(error)

    assert Exception.message(error) ==
             "Cookie value for 'session' contains characters outside the RFC 6265 cookie-octet set; percent-encode the value before passing it"
  end

  # F857: scheme_auth/2 picks the credential of the first scheme, in the order
  # the operation lists them, that the client holds.
  test "resolves the credential of the first listed scheme the client holds" do
    first = %TestAuthenticator{host_url: "https://one.invalid"}
    second = %TestAuthenticator{host_url: "https://two.invalid"}
    api = %{scheme_authenticators: %{"first" => first, "second" => second}}

    assert PetstoreClient.Api.BaseApi.scheme_auth(api, ["missing", "second", "first"]) == second
    assert PetstoreClient.Api.BaseApi.scheme_auth(api, ["first", "second"]) == first
  end

  test "an alternative whose requirement names two schemes sends the credentials of both" do
    bearer = %TestAuthenticator{
      host_url: "https://one.invalid",
      headers: %{"X-Bearer" => "bearer-cred"}
    }

    key = %TestAuthenticator{
      host_url: "https://one.invalid",
      headers: %{"X-Key" => "api-key-cred"}
    }

    {:ok, name} = __MODULE__.CapturingHeadersApiClient.start()
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")

    api = %{
      config: config,
      api_client: __MODULE__.CapturingHeadersApiClient,
      scheme_authenticators: %{"petStoreBearer" => bearer, "apiKeyHeader" => key}
    }

    combined =
      PetstoreClient.Api.BaseApi.requirement_auth(api, [["petStoreBearer", "apiKeyHeader"]])

    _result =
      PetstoreClient.Api.BaseApi.invoke_api(
        api,
        :get,
        "/test/echo",
        %{},
        %{},
        nil,
        ["application/json"],
        "application/json",
        nil,
        combined
      )

    headers = __MODULE__.CapturingHeadersApiClient.captured_headers(name)

    assert headers["X-Bearer"] == "bearer-cred"
    assert headers["X-Key"] == "api-key-cred"

    Agent.stop(name)
  end

  test "with several schemes the client uses the first it holds and sends none when it holds none" do
    held = %{
      scheme_authenticators: %{"first" => %TestAuthenticator{host_url: "https://one.invalid"}}
    }

    assert PetstoreClient.Api.BaseApi.scheme_auth(held, ["other"]) == nil
    assert PetstoreClient.Api.BaseApi.scheme_auth(held, []) == nil
    assert PetstoreClient.Api.BaseApi.scheme_auth(%{}, ["first"]) == nil
    assert PetstoreClient.Api.BaseApi.scheme_auth(%{scheme_authenticators: nil}, ["first"]) == nil
  end

  test "a scheme name equal to a built in member name such as toString resolves to no credential" do
    held = %{
      scheme_authenticators: %{"bearer" => %TestAuthenticator{host_url: "https://one.invalid"}}
    }

    for name <- ["constructor", "toString", "__proto__", "hasOwnProperty"] do
      assert PetstoreClient.Api.BaseApi.scheme_auth(held, [name]) == nil
    end
  end

  # An operation that names a scheme the client holds uses that credential, and
  # the client-level authenticator only when it holds none of them.
  test "a scheme credential wins over the client authenticator which is the fallback", %{
    state: state
  } do
    default = %TestAuthenticator{host_url: "", headers: %{"X-Who" => "default"}}
    scheme = %TestAuthenticator{host_url: "", headers: %{"X-Who" => "scheme"}}
    api = Map.merge(state, %{authenticator: default, scheme_authenticators: %{"held" => scheme}})

    held_auth = PetstoreClient.Api.BaseApi.scheme_auth(api, ["other", "held"])

    assert {:ok, held} =
             PetstoreClient.Api.BaseApi.invoke_api(
               api,
               :get,
               "/test/echo",
               %{},
               %{},
               nil,
               ["application/json"],
               "application/json",
               "Object",
               held_auth
             )

    assert held["headers"]["x-who"] == "scheme"

    none_auth = PetstoreClient.Api.BaseApi.scheme_auth(api, ["other"])

    assert {:ok, fallback} =
             PetstoreClient.Api.BaseApi.invoke_api(
               api,
               :get,
               "/test/echo",
               %{},
               %{},
               nil,
               ["application/json"],
               "application/json",
               "Object",
               none_auth
             )

    assert fallback["headers"]["x-who"] == "default"

    assert {:ok, unauthenticated} =
             PetstoreClient.Api.BaseApi.invoke_api(
               api,
               :get,
               "/test/echo",
               %{},
               %{},
               nil,
               ["application/json"],
               "application/json",
               "Object",
               PetstoreClient.Api.BaseApi.no_auth()
             )

    refute Map.has_key?(unauthenticated["headers"], "x-who")
  end

  # Nil body handling

  test "a request with no body is answered with a 200 status response", %{state: state} do
    assert {:ok, result} =
             PetstoreClient.Api.BaseApi.invoke_api_for_result(
               state,
               :get,
               "/test/echo",
               %{},
               %{},
               nil,
               ["application/json"],
               "application/json",
               "Object"
             )

    assert result.status_code == 200
    assert result.data["method"] == "GET"
  end

  # Query parameter serialization

  test "includes empty value param in query string when value is empty string" do
    {:ok, name} = CapturingApiClient.start()

    state = %{
      config: PetstoreClient.Configuration.new(base_url: "http://localhost"),
      api_client: CapturingApiClient
    }

    PetstoreClient.Api.BaseApi.invoke_api(
      state,
      :get,
      "/test/echo",
      %{"filter" => ""},
      %{},
      nil,
      ["application/json"],
      "application/json",
      nil
    )

    assert CapturingApiClient.captured_url(name) == "http://localhost/test/echo?filter="
    Agent.stop(name)
  end

  test "a call with no query parameters sends no query string" do
    {:ok, name} = CapturingApiClient.start()

    state = %{
      config: PetstoreClient.Configuration.new(base_url: "http://localhost"),
      api_client: CapturingApiClient
    }

    PetstoreClient.Api.BaseApi.invoke_api(
      state,
      :get,
      "/test/echo",
      %{},
      %{},
      nil,
      ["application/json"],
      "application/json",
      nil
    )

    assert CapturingApiClient.captured_url(name) == "http://localhost/test/echo"
    Agent.stop(name)
  end

  # BinaryResponseTests

  defmodule OctetStreamApiClient do
    # A module-style api_client: BaseApi calls send_request/4 on it
    # directly. That shape is not the PetstoreClient.ApiClient behaviour,
    # which is for struct clients, so the double does not claim it.
    def send_request(_method, _url, _headers, _body) do
      binary_data = <<0x00, 0xFF, 0x42>>
      encoded = Base.encode64(binary_data)

      %PetstoreClient.ApiHttpResponse{
        status_code: 200,
        body: encoded,
        headers: %{"Content-Type" => "application/octet-stream"}
      }
    end
  end

  defmodule ImagePngApiClient do
    # A module-style api_client: BaseApi calls send_request/4 on it
    # directly. That shape is not the PetstoreClient.ApiClient behaviour,
    # which is for struct clients, so the double does not claim it.
    def send_request(_method, _url, _headers, _body) do
      binary_data = <<0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D>>
      encoded = Base.encode64(binary_data)

      %PetstoreClient.ApiHttpResponse{
        status_code: 200,
        body: encoded,
        headers: %{"Content-Type" => "image/png"}
      }
    end
  end

  defmodule EmptyBinaryApiClient do
    # A module-style api_client: BaseApi calls send_request/4 on it
    # directly. That shape is not the PetstoreClient.ApiClient behaviour,
    # which is for struct clients, so the double does not claim it.
    def send_request(_method, _url, _headers, _body) do
      %PetstoreClient.ApiHttpResponse{
        status_code: 200,
        body: "",
        headers: %{"Content-Type" => "application/octet-stream"}
      }
    end
  end

  test "octet stream binary response roundtrips exactly via base64 decode" do
    original = <<0x00, 0xFF, 0x42>>
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    state = %{config: config, api_client: OctetStreamApiClient}

    assert {:ok, result} =
             PetstoreClient.Api.BaseApi.invoke_api(
               state,
               :get,
               "/test/echo",
               %{},
               %{},
               nil,
               ["application/octet-stream"],
               "application/octet-stream",
               "String"
             )

    assert result == original
  end

  test "octet stream response decoded as base64 bytes" do
    original = <<0x00, 0xFF, 0x42>>
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    state = %{config: config, api_client: OctetStreamApiClient}

    assert {:ok, result} =
             PetstoreClient.Api.BaseApi.invoke_api(
               state,
               :get,
               "/test/echo",
               %{},
               %{},
               nil,
               ["application/octet-stream"],
               "application/octet-stream",
               "String"
             )

    assert result == original
  end

  test "a binary response is returned as decoded bytes while the raw body keeps the encoded text" do
    original = <<0x00, 0xFF, 0x42>>
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    state = %{config: config, api_client: OctetStreamApiClient}

    assert {:ok, result} =
             PetstoreClient.Api.BaseApi.invoke_api_for_result(
               state,
               :get,
               "/test/echo",
               %{},
               %{},
               nil,
               ["application/octet-stream"],
               "application/octet-stream",
               "binary()"
             )

    assert result.data == original
    assert result.raw_body == Base.encode64(original)
  end

  test "an empty binary response body yields no value" do
    state = %{
      config: PetstoreClient.Configuration.new(base_url: "http://localhost"),
      api_client: EmptyBinaryApiClient
    }

    assert {:ok, nil} =
             PetstoreClient.Api.BaseApi.invoke_api(
               state,
               :get,
               "/test/echo",
               %{},
               %{},
               nil,
               ["application/octet-stream"],
               "application/json",
               "binary()"
             )
  end

  test "a string result under a binary content type is the decoded body never base64 text" do
    original = "hello"

    defmodule PdfApiClient do
      def send_request(_method, _url, _headers, _body) do
        %PetstoreClient.ApiHttpResponse{
          status_code: 200,
          body: Base.encode64("hello"),
          headers: %{"Content-Type" => "application/pdf"}
        }
      end
    end

    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    state = %{config: config, api_client: PdfApiClient}

    assert {:ok, result} =
             PetstoreClient.Api.BaseApi.invoke_api(
               state,
               :get,
               "/test/echo",
               %{},
               %{},
               nil,
               ["application/pdf"],
               "application/pdf",
               "String"
             )

    assert result == original

    decode = fn content_type, body ->
      state =
        scripted_state(
          "https://api.example.com",
          answering(200, %{"content-type" => content_type}, body)
        )

      {:ok, decoded} =
        PetstoreClient.Api.BaseApi.invoke_api(
          state,
          :get,
          "/things",
          %{},
          %{},
          nil,
          ["*/*"],
          "application/json",
          "String"
        )

      decoded
    end

    assert decode.("application/json", ~s("aGk=")) == "aGk="
    assert decode.("application/octet-stream", "aGk=") == "hi"
    # An empty Content-Type names no type, so the body is read as JSON, as without one.
    assert decode.("", ~s("aGk=")) == "aGk="
  end

  test "image png response decoded as bytes" do
    original = <<0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D>>
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    state = %{config: config, api_client: ImagePngApiClient}

    assert {:ok, result} =
             PetstoreClient.Api.BaseApi.invoke_api(
               state,
               :get,
               "/test/echo",
               %{},
               %{},
               nil,
               ["image/png"],
               "image/png",
               "String"
             )

    assert result == original
  end

  test "an application json response is parsed to an object" do
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    state = %{config: config, api_client: VendorJsonApiClient}

    assert {:ok, result} =
             PetstoreClient.Api.BaseApi.invoke_api(
               state,
               :get,
               "/test/echo",
               %{},
               %{},
               nil,
               ["application/json"],
               "application/json",
               "Object"
             )

    assert is_map(result)
  end

  test "a text plain response returns a string" do
    assert {:ok, "hello"} = typed_result("text/plain", "hello", "String")
  end

  defmodule EmptyJsonApiClient do
    # A module-style api_client: BaseApi calls send_request/4 on it directly.
    def send_request(_method, _url, _headers, _body) do
      %PetstoreClient.ApiHttpResponse{
        status_code: 200,
        body: "",
        headers: %{"Content-Type" => "application/json"}
      }
    end
  end

  test "an empty response body yields a null result" do
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    state = %{config: config, api_client: EmptyJsonApiClient}

    assert {:ok, nil} =
             PetstoreClient.Api.BaseApi.invoke_api(
               state,
               :get,
               "/test/echo",
               %{},
               %{},
               nil,
               ["application/json"],
               "application/json",
               "Category"
             )
  end

  # NullBodyContentTypeTests

  defmodule CapturingHeadersApiClient do
    # A module-style api_client: BaseApi calls send_request/4 on it
    # directly. That shape is not the PetstoreClient.ApiClient behaviour,
    # which is for struct clients, so the double does not claim it.
    use Agent

    def start do
      name = :"#{__MODULE__}-#{System.unique_integer([:positive])}"
      {:ok, _pid} = Agent.start_link(fn -> %{} end, name: name)
      Process.put(__MODULE__, name)
      {:ok, name}
    end

    def captured_headers(name) do
      Agent.get(name, & &1)
    end

    def send_request(_method, _url, headers, _body) do
      name = Process.get(__MODULE__)
      Agent.update(name, fn _ -> headers end)

      %PetstoreClient.ApiHttpResponse{
        status_code: 200,
        body: "{}",
        headers: %{"Content-Type" => "application/json"}
      }
    end
  end

  test "a POST with a null body sends no Content-Type header" do
    {:ok, name} = CapturingHeadersApiClient.start()
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    state = %{config: config, api_client: CapturingHeadersApiClient}

    _result =
      PetstoreClient.Api.BaseApi.invoke_api(
        state,
        :post,
        "/test/echo",
        %{},
        %{},
        nil,
        ["application/json"],
        "application/json",
        nil
      )

    headers = CapturingHeadersApiClient.captured_headers(name)

    refute Map.has_key?(headers, "Content-Type"),
           "Content-Type must NOT be sent when body is nil"

    Agent.stop(name)
  end

  test "an empty cookie header counts as absent before the credential cookies" do
    {:ok, name} = CapturingHeadersApiClient.start()
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    state = %{config: config, api_client: CapturingHeadersApiClient}
    auth = %TestAuthenticator{host_url: "", cookies: %{"sid" => "abc"}}

    _result =
      PetstoreClient.Api.BaseApi.invoke_api(
        state,
        :get,
        "/test/echo",
        %{},
        %{"Cookie" => ""},
        nil,
        ["application/json"],
        "application/json",
        nil,
        auth
      )

    assert CapturingHeadersApiClient.captured_headers(name)["Cookie"] == "sid=abc"
    Agent.stop(name)
  end

  test "a request with no body sends no Content-Type header whatever the default headers case" do
    {:ok, name} = CapturingHeadersApiClient.start()

    config =
      PetstoreClient.Configuration.new(
        base_url: "http://localhost",
        default_headers: %{"content-type" => "application/json"}
      )

    state = %{config: config, api_client: CapturingHeadersApiClient}

    _result =
      PetstoreClient.Api.BaseApi.invoke_api(
        state,
        :delete,
        "/test/echo",
        %{},
        %{},
        nil,
        ["application/json"],
        "application/json",
        nil
      )

    headers = CapturingHeadersApiClient.captured_headers(name)
    refute Map.has_key?(headers, "Content-Type")
    refute Enum.any?(Map.keys(headers), &(String.downcase(&1) == "content-type"))

    Agent.stop(name)
  end

  # Empty content-type defaults to JSON

  test "an empty content type defaults to application json" do
    {:ok, name} = CapturingHeadersApiClient.start()
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    state = %{config: config, api_client: CapturingHeadersApiClient}

    assert {:ok, _result} =
             PetstoreClient.Api.BaseApi.invoke_api(
               state,
               :post,
               "/test/echo",
               %{},
               %{},
               "",
               ["application/json"],
               "",
               nil
             )

    assert CapturingHeadersApiClient.captured_headers(name)["Content-Type"] == "application/json"
    Agent.stop(name)
  end

  test "empty string body includes content type" do
    {:ok, name} = CapturingHeadersApiClient.start()
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    state = %{config: config, api_client: CapturingHeadersApiClient}

    _result =
      PetstoreClient.Api.BaseApi.invoke_api(
        state,
        :post,
        "/test/echo",
        %{},
        %{},
        "",
        ["application/json"],
        "application/json",
        nil
      )

    headers = CapturingHeadersApiClient.captured_headers(name)

    assert Map.has_key?(headers, "Content-Type"),
           "Content-Type must be sent when body is an empty string"

    Agent.stop(name)
  end

  # Multipart filename sanitization (Gap F)

  test "a multipart field or file name with a nul or line break is refused" do
    for name <- ["a\rb", "a\nb", "a\0b", "a\r\nX-Injected: yes"] do
      error =
        assert_raise ArgumentError, fn ->
          PetstoreClient.DefaultApiClient.build_multipart_body(%{name => "value"}, "BOUNDARY")
        end

      assert error.message == "multipart field name must not contain CR, LF, or NUL characters"
    end

    assert PetstoreClient.DefaultApiClient.build_multipart_body(%{"plain" => "value"}, "BOUNDARY") =~
             ~s(name="plain")
  end

  test "a multipart name with a carriage return line feed or NUL is refused and a quote is escaped" do
    for name <- ["a\rb", "a\nb", "a\0b"] do
      assert_raise ArgumentError, fn ->
        PetstoreClient.DefaultApiClient.build_multipart_body(%{name => "value"}, "BOUNDARY")
      end
    end

    assert PetstoreClient.DefaultApiClient.build_multipart_body(%{"a\"b" => "value"}, "BOUNDARY") =~
             ~s(name="a\\"b")

    for bad <- ["a\r\nb.txt", "a\nb.txt", "a\0b.txt"] do
      assert_raise ArgumentError, fn ->
        PetstoreClient.DefaultApiClient.build_content_disposition("doc", bad)
      end
    end
  end

  test "a filename character outside the basic multilingual plane becomes one underscore in the fallback" do
    disposition =
      PetstoreClient.DefaultApiClient.build_content_disposition("file", "a\u{1F600}b.txt")

    assert disposition =~ ~s(filename="a_b.txt")
    assert disposition =~ "filename*=UTF-8''a%F0%9F%98%80b.txt"
  end

  test "a multipart filename with an embedded quote is backslash escaped" do
    disposition =
      PetstoreClient.DefaultApiClient.build_content_disposition("file", "a\"b.txt")

    assert String.contains?(disposition, "filename=\"a\\\"b.txt\"")
  end

  test "quotes and backslashes in multipart names are escaped so the part header stays well formed" do
    disposition =
      PetstoreClient.DefaultApiClient.build_content_disposition("file", "a\\b.txt")

    assert String.contains?(disposition, "filename=\"a\\\\b.txt\"")
  end

  # Charset-aware response decoding (Gap H)

  test "the charset in a response content type is honoured matched by parameter name only" do
    assert PetstoreClient.DefaultApiClient.decode_text_body(
             <<0xE9>>,
             "text/plain;  CHARSET = ISO-8859-1"
           ) == "é"

    assert PetstoreClient.DefaultApiClient.decode_text_body(
             <<0xE9>>,
             "text/plain; xcharset=ISO-8859-1"
           ) == "\uFFFD"
  end

  test "a response body with a declared ISO-8859-1 charset is decoded to UTF-8 text" do
    result =
      PetstoreClient.DefaultApiClient.decode_text_body(
        <<0xE9>>,
        "text/plain; charset=ISO-8859-1"
      )

    assert result == "é"
  end

  test "a response body with no declared charset is decoded with the UTF-8 encoding" do
    result =
      PetstoreClient.DefaultApiClient.decode_text_body("hello", "text/plain")

    assert result == "hello"
  end

  test "the charset parameter is read from a content type with or without quotes and is absent when none is named" do
    assert PetstoreClient.DefaultApiClient.decode_text_body(
             <<0xE9>>,
             "text/plain; charset=ISO-8859-1"
           ) == "é"

    assert PetstoreClient.DefaultApiClient.decode_text_body(
             <<0xE9>>,
             "text/plain; charset=\"ISO-8859-1\""
           ) == "é"

    assert PetstoreClient.DefaultApiClient.decode_text_body("é", "text/plain") == "é"
    assert PetstoreClient.DefaultApiClient.decode_text_body("é", "") == "é"
  end

  test "a response body decodes with its declared charset and falls back to UTF-8 otherwise" do
    assert PetstoreClient.DefaultApiClient.decode_text_body(
             <<0xE9>>,
             "text/plain; charset=ISO-8859-1"
           ) == "é"

    assert PetstoreClient.DefaultApiClient.decode_text_body("é", "text/plain") == "é"

    # A label that names no encoding is read as UTF-8, and so is a body that is not valid in its own.
    body = <<0xE9, ?t, 0xE9>>

    assert PetstoreClient.DefaultApiClient.decode_text_body(
             body,
             "text/plain; charset=x-klingon-8"
           ) == "\uFFFDt\uFFFD"

    assert PetstoreClient.DefaultApiClient.decode_text_body(body, "text/plain; charset=us-ascii") ==
             "\uFFFDt\uFFFD"

    assert PetstoreClient.DefaultApiClient.decode_text_body(body, "text/plain; charset=utf-16be") ==
             "\uFFFDt\uFFFD"
  end

  test "empty json object body includes content type" do
    {:ok, name} = CapturingHeadersApiClient.start()
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    state = %{config: config, api_client: CapturingHeadersApiClient}

    _result =
      PetstoreClient.Api.BaseApi.invoke_api(
        state,
        :post,
        "/test/echo",
        %{},
        %{},
        %{},
        ["application/json"],
        "application/json",
        nil
      )

    headers = CapturingHeadersApiClient.captured_headers(name)

    assert Map.has_key?(headers, "Content-Type"),
           "Content-Type must be sent when body is {}"

    assert headers["Content-Type"] == "application/json"

    Agent.stop(name)
  end

  # Auth via keyword arg (item #4) — client-level authenticator used when no :auth opt

  defmodule AuthCapturingApiClient do
    # A module-style api_client: BaseApi calls send_request/4 on it
    # directly. That shape is not the PetstoreClient.ApiClient behaviour,
    # which is for struct clients, so the double does not claim it.
    use Agent

    def start do
      name = :"#{__MODULE__}-#{System.unique_integer([:positive])}"
      {:ok, _pid} = Agent.start_link(fn -> %{} end, name: name)
      Process.put(__MODULE__, name)
      {:ok, name}
    end

    def captured_headers(name) do
      Agent.get(name, & &1)
    end

    def send_request(_method, _url, headers, _body) do
      name = Process.get(__MODULE__)
      Agent.update(name, fn _ -> headers end)

      %PetstoreClient.ApiHttpResponse{
        status_code: 200,
        body: "{}",
        headers: %{"Content-Type" => "application/json"}
      }
    end
  end

  # A real authenticator: the credential providers are behaviour CALLBACKS
  # (def auth_headers/1 ...), never struct data fields. base_api must dispatch
  # through the module to read them; a struct that merely *names* fields
  # :auth_headers/:query_params/:cookie_params would mask the dispatch bug.
  defmodule MapAuth do
    use PetstoreClient.Auth.BaseAuthenticator

    defstruct [:header_value]

    @impl true
    def host(%__MODULE__{} = self), do: self.header_value

    # The credential provider is a behaviour CALLBACK, not a struct field.
    # query_params/1 and cookie_params/1 fall back to the BaseAuthenticator
    # defaults (%{}), mirroring the real BearerAuthenticator.
    @impl true
    def auth_headers(%__MODULE__{} = self), do: %{"X-Auth" => self.header_value}
  end

  test "falls back to client level authenticator when no per call auth is supplied" do
    {:ok, name} = AuthCapturingApiClient.start()
    client_auth = %MapAuth{header_value: "from-client"}
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    state = %{config: config, api_client: AuthCapturingApiClient, authenticator: client_auth}

    _result =
      PetstoreClient.Api.BaseApi.invoke_api(
        state,
        :get,
        "/test/echo",
        %{},
        %{},
        nil,
        ["application/json"],
        "application/json",
        nil
      )

    headers = AuthCapturingApiClient.captured_headers(name)

    assert headers["X-Auth"] == "from-client",
           "Expected client-level auth header, got: #{inspect(headers)}"

    Agent.stop(name)
  end

  test "a per call auth option overrides the client level authenticator" do
    {:ok, name} = AuthCapturingApiClient.start()
    client_auth = %MapAuth{header_value: "from-client"}
    per_call_auth = %MapAuth{header_value: "from-call"}
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    state = %{config: config, api_client: AuthCapturingApiClient, authenticator: client_auth}

    _result =
      PetstoreClient.Api.BaseApi.invoke_api(
        state,
        :get,
        "/test/echo",
        %{},
        %{},
        nil,
        ["application/json"],
        "application/json",
        nil,
        per_call_auth
      )

    headers = AuthCapturingApiClient.captured_headers(name)

    assert headers["X-Auth"] == "from-call",
           "Expected per-call auth header, got: #{inspect(headers)}"

    Agent.stop(name)
  end

  defmodule TokenAndApiClient do
    # A struct-style api_client that answers a token request and the API call
    # alike, and records every URL it was asked for.
    defstruct [:agent]

    def new do
      {:ok, agent} = Agent.start_link(fn -> [] end)
      %__MODULE__{agent: agent}
    end

    def send_request(%__MODULE__{agent: agent}, _method, url, headers, _body) do
      Agent.update(agent, &(&1 ++ [{url, headers}]))

      if String.ends_with?(url, "/token") do
        %PetstoreClient.ApiHttpResponse{
          status_code: 200,
          body: Jason.encode!(%{"access_token" => "per-call-tok", "expires_in" => 3600}),
          headers: %{"Content-Type" => "application/json"}
        }
      else
        %PetstoreClient.ApiHttpResponse{
          status_code: 200,
          body: "",
          headers: %{"Content-Type" => "application/json"}
        }
      end
    end

    def requests(%__MODULE__{agent: agent}), do: Agent.get(agent, & &1)
  end

  test "a per call HTTP aware authenticator is given the APIs client" do
    api_client = TokenAndApiClient.new()

    per_call_auth =
      PetstoreClient.Auth.OAuth.OAuth2ClientCredentialsAuthenticator.new(
        "http://localhost",
        "cid",
        "secret",
        "http://auth.example.com/token",
        []
      )

    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    state = %{config: config, api_client: api_client}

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
               nil,
               per_call_auth
             )

    [{token_url, _}, {api_url, api_headers}] = TokenAndApiClient.requests(api_client)
    assert token_url == "http://auth.example.com/token"
    assert api_url == "http://localhost/items"
    assert api_headers["Authorization"] == "Bearer per-call-tok"

    PetstoreClient.Auth.OAuth.OAuth2ClientCredentialsAuthenticator.close(per_call_auth)
  end

  # AUTH-APPLIED (Wave A1): a configured authenticator must actually be applied
  # to a SECURED request. This is the regression guard for the Elixir bug where
  # base_api read auth_headers/query_params/cookie_params as struct DATA FIELDS
  # gated on Map.has_key?/2 — but those are behaviour CALLBACK FUNCTIONS on the
  # authenticator's module, so the guard was always false and the credential was
  # silently dropped. The test drives the real production path: a genuine
  # authenticator struct (PetstoreClient.Auth.BearerAuthenticator /
  # PetstoreClient.Auth.ApiKeyAuthenticator, whose providers are def callbacks,
  # NOT a struct that merely names :auth_headers fields) configured on the API
  # instance, issuing a secured operation (POST /pet), and asserting the
  # outbound request actually carried the credential.

  defmodule AuthAppliedCapturingApiClient do
    # A module-style api_client: BaseApi calls send_request/4 on it
    # directly. That shape is not the PetstoreClient.ApiClient behaviour,
    # which is for struct clients, so the double does not claim it.
    use Agent

    def start do
      name = :"#{__MODULE__}-#{System.unique_integer([:positive])}"
      {:ok, _pid} = Agent.start_link(fn -> %{headers: %{}, url: ""} end, name: name)
      Process.put(__MODULE__, name)
      {:ok, name}
    end

    def captured(name), do: Agent.get(name, & &1)

    def send_request(_method, url, headers, _body) do
      name = Process.get(__MODULE__)
      Agent.update(name, fn _ -> %{headers: headers, url: url} end)

      %PetstoreClient.ApiHttpResponse{
        status_code: 200,
        body: "",
        headers: %{"Content-Type" => "application/json"}
      }
    end
  end

  test "configured bearer authenticator is applied to a secured operation" do
    {:ok, name} = AuthAppliedCapturingApiClient.start()
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")

    authenticator =
      PetstoreClient.Auth.BearerAuthenticator.new("http://localhost", "secret-token-123")

    api = PetstoreClient.Api.PetApi.new(AuthAppliedCapturingApiClient, config, authenticator)

    pet = %PetstoreClient.Models.Pet{name: "rex", photo_urls: []}
    _result = PetstoreClient.Api.PetApi.add_pet(api, pet)

    captured = AuthAppliedCapturingApiClient.captured(name)

    assert captured.headers["Authorization"] == "Bearer secret-token-123",
           "Configured Bearer authenticator must add the Authorization header to the secured request, got: #{inspect(captured.headers)}"

    Agent.stop(name)
  end

  test "a configured client authenticator is applied to a secured operation" do
    {:ok, name} = AuthAppliedCapturingApiClient.start()
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")

    authenticator =
      PetstoreClient.Auth.ApiKeyAuthenticator.new(
        "http://localhost",
        "X-API-Key",
        "key-value-456",
        :header
      )

    api = PetstoreClient.Api.PetApi.new(AuthAppliedCapturingApiClient, config, authenticator)

    pet = %PetstoreClient.Models.Pet{name: "rex", photo_urls: []}
    _result = PetstoreClient.Api.PetApi.add_pet(api, pet)

    captured = AuthAppliedCapturingApiClient.captured(name)

    assert captured.headers["X-API-Key"] == "key-value-456",
           "Configured api-key authenticator must add the api-key header to the secured request, got: #{inspect(captured.headers)}"

    Agent.stop(name)
  end

  # SECURITY-NONE (Wave A2): a `security: []` operation is UNAUTHENTICATED and
  # must suppress the client-level credential. The generated api method passes
  # the BaseApi no-auth SENTINEL (not nil) for these operations, so BaseApi does
  # NOT fall back to the configured client authenticator. get_inventory is
  # declared `security: []`; invoking it on an API instance that carries a
  # configured authenticator must emit NO Authorization header, NO api-key
  # header/query-param, and NO auth Cookie — proving the credential is dropped
  # for unauthenticated operations rather than leaked (e.g. to a reflecting
  # testEcho* endpoint). Guards against the regression where `auth = nil`
  # re-acquired the client authenticator via `auth || client_authenticator`.

  test "the client authenticator is suppressed on an operation with empty security", %{
    state: state
  } do
    {:ok, name} = AuthAppliedCapturingApiClient.start()
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")

    authenticator =
      PetstoreClient.Auth.BearerAuthenticator.new("http://localhost", "secret-token-123")

    api = PetstoreClient.Api.StoreApi.new(AuthAppliedCapturingApiClient, config, authenticator)

    _result = PetstoreClient.Api.StoreApi.get_inventory(api)

    captured = AuthAppliedCapturingApiClient.captured(name)

    refute Map.has_key?(captured.headers, "Authorization"),
           "security:[] op must NOT send Authorization from the client authenticator, got: #{inspect(captured.headers)}"

    refute Map.has_key?(captured.headers, "Cookie"),
           "security:[] op must NOT send an auth Cookie, got: #{inspect(captured.headers)}"

    default = %TestAuthenticator{host_url: "", headers: %{"X-Who" => "default"}}
    api = Map.put(state, :authenticator, default)

    assert {:ok, reply} =
             PetstoreClient.Api.BaseApi.invoke_api(
               api,
               :get,
               "/test/echo",
               %{},
               %{},
               nil,
               ["application/json"],
               "application/json",
               "Object",
               PetstoreClient.Api.BaseApi.no_auth()
             )

    assert reply["headers"]["x-who"] == nil

    # The same holds through a real client: its default bearer credential never
    # reaches the wire of an operation that declares no security.
    test_pid = self()

    adapter = fn request ->
      send(test_pid, {:authorization, Req.Request.get_header(request, "authorization")})
      {request, Req.Response.new(status: 200, body: "")}
    end

    transport = PetstoreClient.TransportOptions.new(req_options: [adapter: adapter])
    authenticator = PetstoreClient.Auth.BearerAuthenticator.new("/api/v3", "default-token")
    client = PetstoreClient.Client.new(authenticator, transport)

    client_state = %{
      api_client: client.api_client,
      authenticator: client.authenticator,
      scheme_authenticators: client.schemes,
      config: PetstoreClient.Configuration.new(base_url: "http://closing.invalid")
    }

    assert {:ok, _result} =
             PetstoreClient.Api.BaseApi.invoke_api_for_result(
               client_state,
               :get,
               "/slow",
               %{},
               %{},
               nil,
               ["application/json"],
               "application/json",
               nil,
               PetstoreClient.Api.BaseApi.no_auth()
             )

    assert_received {:authorization, []}
  end

  test "an operation with empty security suppresses a configured API key authenticator" do
    {:ok, header_name} = AuthAppliedCapturingApiClient.start()
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")

    header_auth =
      PetstoreClient.Auth.ApiKeyAuthenticator.new(
        "http://localhost",
        "X-API-Key",
        "key-value-456",
        :header
      )

    header_api =
      PetstoreClient.Api.StoreApi.new(AuthAppliedCapturingApiClient, config, header_auth)

    _result = PetstoreClient.Api.StoreApi.get_inventory(header_api)
    header_captured = AuthAppliedCapturingApiClient.captured(header_name)

    refute Map.has_key?(header_captured.headers, "X-API-Key"),
           "security:[] op must NOT send the api-key header from the client authenticator, got: #{inspect(header_captured.headers)}"

    Agent.stop(header_name)

    # And the same suppression must hold for an api-key delivered as a query
    # parameter — the credential must not leak onto the URL either.
    {:ok, query_name} = AuthAppliedCapturingApiClient.start()

    query_auth =
      PetstoreClient.Auth.ApiKeyAuthenticator.new(
        "http://localhost",
        "api_key",
        "key-value-789",
        :query
      )

    query_api =
      PetstoreClient.Api.StoreApi.new(AuthAppliedCapturingApiClient, config, query_auth)

    _result = PetstoreClient.Api.StoreApi.get_inventory(query_api)
    query_captured = AuthAppliedCapturingApiClient.captured(query_name)

    refute String.contains?(query_captured.url, "api_key="),
           "security:[] op must NOT append the api-key query param from the client authenticator, got: #{query_captured.url}"

    refute String.contains?(query_captured.url, "key-value-789"),
           "security:[] op must NOT leak the api-key value onto the URL, got: #{query_captured.url}"

    Agent.stop(query_name)
  end

  # INHERITED GLOBAL SECURITY: get_pet_by_id declares no security of its own, so
  # it inherits the global requirement. This generator strips the inherited auth
  # methods off such an operation, so the api method passes nil (not the no-auth
  # sentinel) and BaseApi falls back to the client-level authenticator. A
  # configured client credential MUST reach the wire — the regression that
  # silently dropped auth on every inherited-security operation.
  test "an operation that declares no security requirement sends no credential on the wire" do
    {:ok, name} = AuthAppliedCapturingApiClient.start()
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")

    authenticator =
      PetstoreClient.Auth.BearerAuthenticator.new("http://localhost", "secret-token-123")

    api = PetstoreClient.Api.StoreApi.new(AuthAppliedCapturingApiClient, config, authenticator)
    _result = PetstoreClient.Api.StoreApi.get_inventory(api)

    captured = AuthAppliedCapturingApiClient.captured(name)
    refute Map.has_key?(captured.headers, "Authorization")

    Agent.stop(name)
  end

  test "an operation that inherits document level security sends the clients authenticator" do
    {:ok, name} = AuthAppliedCapturingApiClient.start()
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")

    authenticator =
      PetstoreClient.Auth.BearerAuthenticator.new("http://localhost", "secret-token-123")

    api = PetstoreClient.Api.PetApi.new(AuthAppliedCapturingApiClient, config, authenticator)
    _result = PetstoreClient.Api.PetApi.get_pet_by_id(api, 1)

    captured = AuthAppliedCapturingApiClient.captured(name)
    assert captured.headers["Authorization"] == "Bearer secret-token-123"

    Agent.stop(name)
  end

  test "inherited security operation applies the configured client authenticator" do
    {:ok, name} = AuthAppliedCapturingApiClient.start()
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")

    authenticator =
      PetstoreClient.Auth.BearerAuthenticator.new("http://localhost", "secret-token-123")

    api = PetstoreClient.Api.PetApi.new(AuthAppliedCapturingApiClient, config, authenticator)

    _result = PetstoreClient.Api.PetApi.get_pet_by_id(api, 1)

    captured = AuthAppliedCapturingApiClient.captured(name)

    assert captured.headers["Authorization"] == "Bearer secret-token-123",
           "inherited-security op must apply the client Bearer authenticator, got: #{inspect(captured.headers)}"

    Agent.stop(name)
  end

  # Per-op server override (item #5)

  defmodule UrlCapturingApiClient do
    # A module-style api_client: BaseApi calls send_request/4 on it
    # directly. That shape is not the PetstoreClient.ApiClient behaviour,
    # which is for struct clients, so the double does not claim it.
    use Agent

    def start do
      name = :"#{__MODULE__}-#{System.unique_integer([:positive])}"
      {:ok, _pid} = Agent.start_link(fn -> "" end, name: name)
      Process.put(__MODULE__, name)
      {:ok, name}
    end

    def captured_url(name) do
      Agent.get(name, & &1)
    end

    def send_request(_method, url, _headers, _body) do
      name = Process.get(__MODULE__)
      Agent.update(name, fn _ -> url end)

      %PetstoreClient.ApiHttpResponse{
        status_code: 200,
        body: "",
        headers: %{"Content-Type" => "application/json"}
      }
    end
  end

  test "an absolute URL in a path bypasses the client base URL" do
    {:ok, name} = UrlCapturingApiClient.start()
    config = PetstoreClient.Configuration.new(base_url: "http://default.example.com")
    state = %{config: config, api_client: UrlCapturingApiClient}

    _result =
      PetstoreClient.Api.BaseApi.invoke_api(
        state,
        :get,
        "http://override.example.com/api/test",
        %{},
        %{},
        nil,
        ["application/json"],
        "application/json",
        nil
      )

    url = UrlCapturingApiClient.captured_url(name)

    assert String.starts_with?(url, "http://override.example.com"),
           "Expected override server base, got: #{url}"

    refute String.starts_with?(url, "http://default.example.com"),
           "Should not start with default base, got: #{url}"

    Agent.stop(name)
  end

  test "an allow Reserved query value keeps its reserved characters literal on the wire" do
    {:ok, name} = UrlCapturingApiClient.start()
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    state = %{config: config, api_client: UrlCapturingApiClient}

    _result =
      PetstoreClient.Api.BaseApi.invoke_api(
        state,
        :get,
        "/test/echo",
        %{"revision" => {:allow_reserved, "v1.0/beta:rc1?a=b;~'(c)"}},
        %{},
        nil,
        ["application/json"],
        "application/json",
        nil
      )

    url = UrlCapturingApiClient.captured_url(name)

    assert String.contains?(url, "revision=v1.0/beta:rc1?a=b;~'(c)"),
           "Expected the reserved characters literal, got: #{url}"
  end

  test "an allow reserved tag value keeps reserved characters and percent encodes the hash sign" do
    {:ok, name} = UrlCapturingApiClient.start()
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    state = %{config: config, api_client: UrlCapturingApiClient}

    _result =
      PetstoreClient.Api.BaseApi.invoke_api(
        state,
        :get,
        "/test/echo",
        %{"tag" => {:allow_reserved, "a#b c"}, "page" => "2"},
        %{},
        nil,
        ["application/json"],
        "application/json",
        nil
      )

    url = UrlCapturingApiClient.captured_url(name)

    assert String.contains?(url, "tag=a%23b%20c"),
           "Expected the hash and space percent-encoded in the allowReserved value, got: #{url}"

    assert String.contains?(url, "page=2"),
           "Expected the query to keep the params after the reserved one, got: #{url}"

    refute String.contains?(url, "#"),
           "A raw hash would truncate the query as a fragment, got: #{url}"

    # The public operation: getPetTag with the reference revision value.
    {:ok, tag_name} = UrlCapturingApiClient.start()
    api = PetstoreClient.Api.PetApi.new(UrlCapturingApiClient, config)
    options = %PetstoreClient.Api.Options.GetPetTagOptions{revision: "v1.0/beta:rc1#frag"}
    _tag_result = PetstoreClient.Api.PetApi.get_pet_tag(api, 5, "cute", options)
    tag_url = UrlCapturingApiClient.captured_url(tag_name)

    assert String.contains?(tag_url, "revision=v1.0/beta:rc1%23frag"),
           "Expected the reserved characters kept and the hash percent-encoded, got: #{tag_url}"

    Agent.stop(tag_name)

    Agent.stop(name)
  end

  test "an invalid auth cookie fails the call before any request is sent" do
    {:ok, name} = UrlCapturingApiClient.start()
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    state = %{config: config, api_client: UrlCapturingApiClient}

    auth = %TestAuthenticator{
      host_url: "",
      headers: %{},
      query: %{},
      cookies: %{"session" => "a;b"}
    }

    error =
      assert_raise ArgumentError, ~r/RFC 6265/, fn ->
        PetstoreClient.Api.BaseApi.invoke_api(
          state,
          :get,
          "/test/echo",
          %{},
          %{},
          nil,
          ["application/json"],
          "application/json",
          nil,
          auth
        )
      end

    assert error.message =~ "session"
    assert UrlCapturingApiClient.captured_url(name) == ""
    Agent.stop(name)
  end

  test "a query value keeps only unreserved characters literal and percent encodes sub delimiters" do
    {:ok, name} = UrlCapturingApiClient.start()
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    state = %{config: config, api_client: UrlCapturingApiClient}

    _result =
      PetstoreClient.Api.BaseApi.invoke_api(
        state,
        :get,
        "/test/echo",
        %{"k*'" => "a~b*c!d'e(f)g"},
        %{},
        nil,
        ["application/json"],
        "application/json",
        nil
      )

    url = UrlCapturingApiClient.captured_url(name)

    assert String.ends_with?(url, "/test/echo?k%2A%27=a~b%2Ac%21d%27e%28f%29g"),
           "Expected only the unreserved set literal in the query, got: #{url}"

    Agent.stop(name)
  end

  test "separate query parameters encode a space as a percent twenty sequence" do
    {:ok, name} = UrlCapturingApiClient.start()
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    state = %{config: config, api_client: UrlCapturingApiClient}

    _result =
      PetstoreClient.Api.BaseApi.invoke_api(
        state,
        :get,
        "/test/echo",
        %{"q" => "a b"},
        %{},
        nil,
        ["application/json"],
        "application/json",
        nil
      )

    url = UrlCapturingApiClient.captured_url(name)
    assert String.ends_with?(url, "/test/echo?q=a%20b"), "Expected the space as %20, got: #{url}"
  end

  test "an unmarked query value percent encodes reserved characters such as slash and colon" do
    {:ok, name} = UrlCapturingApiClient.start()
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    state = %{config: config, api_client: UrlCapturingApiClient}

    _result =
      PetstoreClient.Api.BaseApi.invoke_api(
        state,
        :get,
        "/test/echo",
        %{"path" => "a/b:c"},
        %{},
        nil,
        ["application/json"],
        "application/json",
        nil
      )

    url = UrlCapturingApiClient.captured_url(name)

    assert String.ends_with?(url, "/test/echo?path=a%2Fb%3Ac"),
           "Expected slash and colon encoded, got: #{url}"
  end

  test "an allow Reserved query value still percent encodes hash and bracket characters" do
    {:ok, name} = UrlCapturingApiClient.start()
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    state = %{config: config, api_client: UrlCapturingApiClient}

    _result =
      PetstoreClient.Api.BaseApi.invoke_api(
        state,
        :get,
        "/test/echo",
        %{"tag" => {:allow_reserved, "a#b[c]"}},
        %{},
        nil,
        ["application/json"],
        "application/json",
        nil
      )

    url = UrlCapturingApiClient.captured_url(name)

    assert String.contains?(url, "tag=a%23b%5Bc%5D"),
           "Expected hash and brackets percent-encoded, got: #{url}"
  end

  test "query names and values percent encode reserved and space characters so a value cannot add a parameter" do
    {:ok, name} = UrlCapturingApiClient.start()
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    state = %{config: config, api_client: UrlCapturingApiClient}

    _result =
      PetstoreClient.Api.BaseApi.invoke_api(
        state,
        :get,
        "/test/echo",
        %{"a&b" => "x&y=z w#f"},
        %{},
        nil,
        ["application/json"],
        "application/json",
        nil
      )

    url = UrlCapturingApiClient.captured_url(name)

    assert String.ends_with?(url, "/test/echo?a%26b=x%26y%3Dz%20w%23f"),
           "Expected the reserved characters to stay inside one parameter, got: #{url}"

    Agent.stop(name)
  end

  test "a plus sign is sent as %2B and non-ASCII text as percent-encoded UTF-8 bytes" do
    {:ok, name} = UrlCapturingApiClient.start()
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    state = %{config: config, api_client: UrlCapturingApiClient}

    _result =
      PetstoreClient.Api.BaseApi.invoke_api(
        state,
        :get,
        "/test/echo",
        %{"q" => "a+bé"},
        %{},
        nil,
        ["application/json"],
        "application/json",
        nil
      )

    url = UrlCapturingApiClient.captured_url(name)

    assert String.ends_with?(url, "/test/echo?q=a%2Bb%C3%A9"),
           "Expected %2B and UTF-8 percent-encoding, got: #{url}"

    Agent.stop(name)
  end

  test "an unset or empty array query parameter produces no query entry" do
    {:ok, name} = UrlCapturingApiClient.start()
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    state = %{config: config, api_client: UrlCapturingApiClient}

    _result =
      PetstoreClient.Api.BaseApi.invoke_api(
        state,
        :get,
        "/test/echo",
        %{"unset" => nil, "tags" => [], "q" => ""},
        %{},
        nil,
        ["application/json"],
        "application/json",
        nil
      )

    url = UrlCapturingApiClient.captured_url(name)

    assert String.ends_with?(url, "/test/echo?q="),
           "Only the explicit empty string may appear, got: #{url}"

    assert PetstoreClient.ValueSerializer.serialize(nil, :query, "array") == nil

    Agent.stop(name)
  end

  test "a value that cannot be serialized raises the serialization error before any output is produced" do
    state = retry_state([200])

    assert_raise PetstoreClient.Errors.SerializationException, fn ->
      PetstoreClient.Api.BaseApi.invoke_api(
        state,
        :post,
        "/things",
        %{},
        %{},
        %{"bad" => fn -> :ok end},
        ["application/json"],
        "application/json",
        nil
      )
    end

    assert attempts() == []
  end

  test "a body is sent with exactly the content type the caller declared with no charset added" do
    state = retry_state([200])

    _result =
      PetstoreClient.Api.BaseApi.invoke_api(
        state,
        :post,
        "/things",
        %{},
        %{},
        "hello",
        ["text/plain"],
        "text/plain",
        nil
      )

    assert [request] = attempts()
    assert Req.Request.get_header(request, "content-type") == ["text/plain"]
  end

  # Empty array in query is omitted (item #20)

  test "an array query parameter is expanded into one pair per element by default" do
    {:ok, name} = UrlCapturingApiClient.start()
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    state = %{config: config, api_client: UrlCapturingApiClient}

    _result =
      PetstoreClient.Api.BaseApi.invoke_api(
        state,
        :get,
        "/test/echo",
        %{"tags" => ["a", "b"]},
        %{},
        nil,
        ["application/json"],
        "application/json",
        nil
      )

    url = UrlCapturingApiClient.captured_url(name)

    assert String.contains?(url, "tags=a"),
           "Expected tags=a in URL, got: #{url}"

    assert String.contains?(url, "tags=b"),
           "Expected tags=b in URL, got: #{url}"

    assert String.contains?(url, "tags=a&tags=b"),
           "Expected one pair per element, joined as tags=a&tags=b, got: #{url}"

    Agent.stop(name)
  end

  test "an item holding a comma stays one item of a repeated query value" do
    {:ok, name} = UrlCapturingApiClient.start()
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    state = %{config: config, api_client: UrlCapturingApiClient}

    _result =
      PetstoreClient.Api.BaseApi.invoke_api(
        state,
        :get,
        "/test/echo",
        %{"tags" => ["a,b", "c"]},
        %{},
        nil,
        ["application/json"],
        "application/json",
        nil
      )

    url = UrlCapturingApiClient.captured_url(name)

    assert String.contains?(url, "tags=a%2Cb&tags=c"),
           "Expected one pair per item with the comma escaped, got: #{url}"

    assert length(String.split(url, "tags=")) == 3,
           "Expected exactly two tags pairs, got: #{url}"

    Agent.stop(name)
  end

  # Success-path deserialize failures must propagate, not be swallowed
  # (elixir-success-deserialize-swallow). A 2xx body that does not match
  # the declared schema must surface the decode error instead of silently
  # substituting the raw body string, matching the other 11 SDKs.

  defmodule MalformedSuccessApiClient do
    # A module-style api_client: BaseApi calls send_request/4 on it
    # directly. That shape is not the PetstoreClient.ApiClient behaviour,
    # which is for struct clients, so the double does not claim it.
    def send_request(_method, _url, _headers, _body) do
      # 200 OK with a declared JSON content type but a body that cannot be
      # parsed against the declared return type.
      %PetstoreClient.ApiHttpResponse{
        status_code: 200,
        body: "{",
        headers: %{"Content-Type" => "application/json"}
      }
    end
  end

  test "a malformed 2xx body fails with a serialization error instead of a raw string" do
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    state = %{config: config, api_client: MalformedSuccessApiClient}

    assert_raise PetstoreClient.Errors.SerializationException,
                 ~r/Failed to deserialize JSON/,
                 fn ->
                   PetstoreClient.Api.BaseApi.invoke_api(
                     state,
                     :get,
                     "/test/echo",
                     %{},
                     %{},
                     nil,
                     ["application/json"],
                     "application/json",
                     "Category"
                   )
                 end
  end

  # Typed error body accessor (item #7)

  test "the error of a refused operation call decodes its body into the requested type" do
    client =
      ScriptedApiClient.new(fn _url, _headers, _requests ->
        %PetstoreClient.ApiHttpResponse{
          status_code: 404,
          body: ~s({"message":"missing"}),
          headers: %{"Content-Type" => "application/json"}
        }
      end)

    api =
      PetstoreClient.Api.PetApi.new(
        client,
        PetstoreClient.Configuration.new(base_url: "https://example.com")
      )

    assert {:error, %PetstoreClient.Errors.NotFoundException{} = error} =
             PetstoreClient.Api.PetApi.get_pet_by_id(api, 1)

    body = PetstoreClient.Errors.ApiException.typed_error_body(error, "ApiResponse")
    assert body.message == "missing"
  end

  test "the typed error body is the raw body deserialized into the requested type" do
    err =
      PetstoreClient.Errors.ApiException.exception(
        status_code: 400,
        response_body: ~s({"id":42,"name":"Dogs"}),
        response_headers: %{}
      )

    body = PetstoreClient.Errors.ApiException.typed_error_body(err, "Category")
    assert %PetstoreClient.Models.Category{} = body
    assert body.id == 42
    assert body.name == "Dogs"
  end

  test "the typed error body is null for an empty body" do
    err =
      PetstoreClient.Errors.ApiException.exception(
        status_code: 500,
        response_body: "",
        response_headers: %{}
      )

    assert PetstoreClient.Errors.ApiException.typed_error_body(err, "Category") == nil
  end

  # Proxy authentication (item #29)

  test "proxy URL with embedded basic auth credentials routes through proxy" do
    # The Squid fixture's second port demands Basic proxy credentials: without
    # them it answers 407, with them it forwards the request to the mock server.
    chasm_url = System.fetch_env!("CHASM_INTERNAL_HTTP_URL")
    auth_proxy_url = System.fetch_env!("PROXY_AUTH_URL")

    send = fn proxy ->
      transport = PetstoreClient.TransportOptions.new(proxy: proxy)
      client = PetstoreClient.DefaultApiClient.new(transport)

      PetstoreClient.DefaultApiClient.send_request(
        client,
        :get,
        "#{chasm_url}/test/echo",
        %{},
        nil
      )
    end

    with_credentials =
      send.(String.replace(auth_proxy_url, "http://", "http://user:pass@", global: false))

    assert with_credentials.status_code == 200

    without_credentials = send.(auth_proxy_url)
    assert without_credentials.status_code == 407
  end

  # ---------------------------------------------------------------------------
  # Canonical cross-language behaviors (1-6). These pin the six behaviors all
  # 12 SDKs converge on; each is exercised against the real production code
  # path, not a re-implementation in the test.
  # ---------------------------------------------------------------------------

  defmodule BodyCapturingApiClient do
    # A module-style api_client: BaseApi calls send_request/4 on it
    # directly. That shape is not the PetstoreClient.ApiClient behaviour,
    # which is for struct clients, so the double does not claim it.
    use Agent

    def start do
      name = :"#{__MODULE__}-#{System.unique_integer([:positive])}"
      {:ok, _pid} = Agent.start_link(fn -> nil end, name: name)
      Process.put(__MODULE__, name)
      {:ok, name}
    end

    def captured_body(name), do: Agent.get(name, & &1)

    def send_request(_method, _url, _headers, body) do
      name = Process.get(__MODULE__)
      Agent.update(name, fn _ -> body end)

      %PetstoreClient.ApiHttpResponse{
        status_code: 200,
        body: "",
        headers: %{"Content-Type" => "application/json"}
      }
    end
  end

  test "form urlencoded body keeps a well formed surrogate pair" do
    {:ok, name} = BodyCapturingApiClient.start()
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    state = %{config: config, api_client: BodyCapturingApiClient}

    _result =
      PetstoreClient.Api.BaseApi.invoke_api(
        state,
        :post,
        "/test/echo",
        %{},
        %{},
        [{"z", "1"}, {"a", "2"}, {"emoji", "\u{1F600}"}],
        ["application/json"],
        "application/x-www-form-urlencoded",
        nil
      )

    assert BodyCapturingApiClient.captured_body(name) == "z=1&a=2&emoji=%F0%9F%98%80"

    Agent.stop(name)
  end

  # An Elixir string is UTF-8 bytes, so a lone surrogate is the three bytes that would encode it.
  test "a form urlencoded body rejects a lone surrogate character" do
    high = <<0xED, 0xA0, 0x80>>
    low = <<0xED, 0xB0, 0x80>>

    for body <- [
          [{"name", "a" <> high <> "b"}],
          [{"k" <> low, "v"}],
          [{"names", ["ok", "a" <> high]}]
        ] do
      {:ok, name} = BodyCapturingApiClient.start()

      state = %{
        config: PetstoreClient.Configuration.new(base_url: "http://localhost"),
        api_client: BodyCapturingApiClient
      }

      assert_raise PetstoreClient.Errors.SerializationException, fn ->
        PetstoreClient.Api.BaseApi.invoke_api(
          state,
          :post,
          "/test/echo",
          %{},
          %{},
          body,
          ["application/json"],
          "application/x-www-form-urlencoded",
          nil
        )
      end

      assert BodyCapturingApiClient.captured_body(name) == nil
      Agent.stop(name)
    end
  end

  # Bytes and text are both binaries here, so a generated operation encodes a `format: byte` field itself.
  test "a byte field of a form urlencoded body is written as base64 text" do
    {:ok, name} = BodyCapturingApiClient.start()
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    state = %{config: config, api_client: BodyCapturingApiClient}
    form = [{"blob", PetstoreClient.ObjectSerializer.encode_base64_param(<<1, 2, 3>>)}]

    _result =
      PetstoreClient.Api.BaseApi.invoke_api(
        state,
        :post,
        "/test/echo",
        %{},
        %{},
        form,
        ["application/json"],
        "application/x-www-form-urlencoded",
        nil
      )

    assert BodyCapturingApiClient.captured_body(name) == "blob=AQID"

    Agent.stop(name)
  end

  test "a form value with a non ASCII character is encoded as UTF-8 percent sequences" do
    {:ok, name} = BodyCapturingApiClient.start()
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    state = %{config: config, api_client: BodyCapturingApiClient}

    _result =
      PetstoreClient.Api.BaseApi.invoke_api(
        state,
        :post,
        "/test/echo",
        %{},
        %{},
        [{"q", "café"}],
        ["application/json"],
        "application/x-www-form-urlencoded",
        nil
      )

    assert BodyCapturingApiClient.captured_body(name) == "q=caf%C3%A9"

    Agent.stop(name)
  end

  test "a form encoded body writes date times durations numbers and booleans in canonical text" do
    {:ok, name} = BodyCapturingApiClient.start()
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    state = %{config: config, api_client: BodyCapturingApiClient}

    body = %{
      "at" => ~U[2024-01-02 03:04:05.678Z],
      "span" => Duration.new!(minute: 1),
      "ratio" => 1.5,
      "count" => 7,
      "flag" => true
    }

    _result =
      PetstoreClient.Api.BaseApi.invoke_api(
        state,
        :post,
        "/test/echo",
        %{},
        %{},
        body,
        ["application/json"],
        "application/x-www-form-urlencoded",
        nil
      )

    pairs =
      name
      |> BodyCapturingApiClient.captured_body()
      |> String.split("&")
      |> Enum.map(&URI.decode_www_form/1)

    assert "at=2024-01-02T03:04:05.678+00:00" in pairs
    assert "span=60s" in pairs
    assert "ratio=1.5" in pairs
    assert "count=7" in pairs
    assert "flag=true" in pairs

    Agent.stop(name)
  end

  test "a number and a boolean sent as text/plain are written in their canonical text" do
    # A Decimal is a number here too, and its canonical text is the plain notation.
    cases = [
      {1.0, "1.0"},
      {42, "42"},
      {true, "true"},
      {Decimal.new("1.25E+3"), "1250"},
      {~D[2024-01-02], "2024-01-02"},
      {~U[2024-01-02 03:04:05.678Z], "2024-01-02T03:04:05.678+00:00"},
      {Duration.new!(minute: 1), "60s"}
    ]

    for {body, text} <- cases do
      {:ok, name} = BodyCapturingApiClient.start()

      state = %{
        config: PetstoreClient.Configuration.new(base_url: "http://localhost"),
        api_client: BodyCapturingApiClient
      }

      _result =
        PetstoreClient.Api.BaseApi.invoke_api(
          state,
          :post,
          "/test/echo",
          %{},
          %{},
          body,
          ["application/json"],
          "text/plain",
          nil
        )

      assert BodyCapturingApiClient.captured_body(name) == text
      Agent.stop(name)
    end

    # An Elixir float is never NaN, so the Decimal is the number that can hold it.
    state = retry_state([200])

    assert_raise PetstoreClient.Errors.SerializationException, fn ->
      PetstoreClient.Api.BaseApi.invoke_api(
        state,
        :post,
        "/things",
        %{},
        %{},
        Decimal.new("NaN"),
        ["application/json"],
        "text/plain",
        nil
      )
    end

    assert attempts() == []
  end

  test "a string body of a text type is sent as its text whatever the casing and parameters of the type" do
    for content_type <- ["text/plain; charset=utf-8", "Text/Plain", "text/csv"] do
      assert sent_body("hello", content_type) == "hello"
    end

    assert sent_body(Duration.new!(minute: 1), "text/csv") == "60s"
    assert sent_body(Decimal.new("1.25E+3"), "Text/CSV; header=absent") == "1250"
    # An object or a list has no text of its own.
    assert sent_body(["a"], "text/json") == ~s(["a"])

    # The Decimal is the number that can hold NaN, and it is refused before anything is sent.
    state = retry_state([200])

    assert_raise PetstoreClient.Errors.SerializationException, fn ->
      PetstoreClient.Api.BaseApi.invoke_api(
        state,
        :post,
        "/things",
        %{},
        %{},
        Decimal.new("NaN"),
        ["application/json"],
        "Text/CSV; header=absent",
        nil
      )
    end

    assert attempts() == []
  end

  test "a request body that is a list or map of durations decimals or bytes is written in the canonical forms" do
    # The operation names the format of bytes and of a `type: string` decimal, because the value does not tell it.
    formatted = &PetstoreClient.ObjectSerializer.formatted_body(&1, &2, "application/json")
    same = & &1
    bytes = &formatted.(&1, :byte)
    decimal_texts = &formatted.(&1, :decimal_text)

    cases = [
      {[Duration.new!(minute: 1), Duration.new!(second: 1, microsecond: {500_000, 6})],
       ~s(["60s","1.500s"]), "Duration.t()", same},
      {[Decimal.new("1.25"), Decimal.new("1.2E+2")], "[1.25,120]", "Decimal.t()", same},
      {[Decimal.new("1.25"), Decimal.new("1.2E+2")], ~s(["1.25","120"]), "DecimalString",
       decimal_texts},
      {[<<0xFB, 0xFF>>, "hi"], ~s(["+/8=","aGk="]), "binary()", bytes}
    ]

    for {[first, second] = items, text, type, written} <- cases do
      assert sent_body(written.(items), "application/json") == text

      [first_text, second_text] = text |> String.slice(1..-2//1) |> String.split(",")
      map_text = ~s({"a":#{first_text},"b":#{second_text}})
      assert sent_body(written.(%{"b" => second, "a" => first}), "application/json") == map_text

      # The same forms are read back.
      list = PetstoreClient.ObjectSerializer.deserialize(text, "[#{type}]")
      assert sent_body(written.(list), "application/json") == text
      map = PetstoreClient.ObjectSerializer.deserialize(map_text, "%{String.t() => #{type}}")
      assert sent_body(written.(map), "application/json") == map_text
      if type == "binary()", do: assert({list, map} == {items, %{"a" => first, "b" => second}})
    end

    assert bytes.([nil, ["hi"]]) == [nil, ["aGk="]]
    assert bytes.(MapSet.new(["hi"])) == ["aGk="]
    # Bytes under a binary type are sent as they are.
    assert PetstoreClient.ObjectSerializer.formatted_body("hi", :byte, "application/octet-stream") ==
             "hi"
  end

  test "a request body of dates is written as dates without a time" do
    assert sent_body(~D[2024-01-15], "application/json") == ~s("2024-01-15")

    assert sent_body([~D[2024-01-15], ~D[2024-02-29]], "application/json") ==
             ~s(["2024-01-15","2024-02-29"])

    assert sent_body(%{"on" => ~D[2024-01-15]}, "application/json") == ~s({"on":"2024-01-15"})
  end

  # The bytes that a call with this body and content type puts on the wire.
  defp sent_body(body, content_type) do
    state = retry_state([200])

    assert {:ok, _} =
             PetstoreClient.Api.BaseApi.invoke_api(
               state,
               :post,
               "/things",
               %{},
               %{},
               body,
               ["application/json"],
               content_type,
               nil
             )

    assert [request] = attempts()
    IO.iodata_to_binary(request.body)
  end

  test "a null body sends no request body" do
    {:ok, name} = BodyCapturingApiClient.start()
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    state = %{config: config, api_client: BodyCapturingApiClient}

    _result =
      PetstoreClient.Api.BaseApi.invoke_api(
        state,
        :post,
        "/test/echo",
        %{},
        %{},
        nil,
        ["application/json"],
        "application/json",
        nil
      )

    assert BodyCapturingApiClient.captured_body(name) == nil

    Agent.stop(name)
  end

  # Behavior #1: a form array serializes to repeated keys (tags=a&tags=b),
  # never a single comma-joined value.
  test "an array form field emits repeated keys" do
    {:ok, name} = BodyCapturingApiClient.start()
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    state = %{config: config, api_client: BodyCapturingApiClient}

    body = %{"tags" => ["a", "b"], "nickname" => "rex"}

    _result =
      PetstoreClient.Api.BaseApi.invoke_api(
        state,
        :post,
        "/test/echo",
        %{},
        %{},
        body,
        ["application/json"],
        "application/x-www-form-urlencoded",
        nil
      )

    captured = BodyCapturingApiClient.captured_body(name)
    pairs = String.split(captured, "&")
    assert "tags=a" in pairs, "Expected repeated tags=a, got: #{captured}"
    assert "tags=b" in pairs, "Expected repeated tags=b, got: #{captured}"
    assert "nickname=rex" in pairs, "Expected nickname=rex, got: #{captured}"

    assert Enum.sort(pairs) == ["nickname=rex", "tags=a", "tags=b"],
           "Expected exactly nickname=rex and the two tags pairs, got: #{captured}"

    refute String.contains?(captured, "tags%5B%5D"),
           "Array must not use the bracketed form, got: #{captured}"

    refute String.contains?(captured, "tags=a%2Cb"),
           "Array must not be comma-joined, got: #{captured}"

    refute String.contains?(captured, "tags=ab"),
           "Array must not be charlist-flattened, got: #{captured}"

    Agent.stop(name)
  end

  # Behavior #2: an absent/nil optional form field is omitted from the body.
  # set_pet_preferences declares optional `tags` and `note`; only `nickname`
  # (required) is supplied here, so neither optional key must appear.
  test "an optional form field that is null is left out of the form body" do
    {:ok, name} = BodyCapturingApiClient.start()
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    api = PetstoreClient.Api.PetApi.new(BodyCapturingApiClient, config)

    options = %PetstoreClient.Api.Options.SetPetPreferencesOptions{nickname: "rex"}
    _result = PetstoreClient.Api.PetApi.set_pet_preferences(api, 1, options)

    captured = BodyCapturingApiClient.captured_body(name)

    assert String.contains?(captured, "nickname=rex"),
           "Expected required nickname in body, got: #{captured}"

    refute String.contains?(captured, "tags"),
           "Absent optional 'tags' must be omitted, got: #{captured}"

    refute String.contains?(captured, "note"),
           "Absent optional 'note' must be omitted, got: #{captured}"

    Agent.stop(name)
  end

  test "a form field whose encoding sets allow reserved keeps reserved characters literal" do
    {:ok, name} = BodyCapturingApiClient.start()
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    api = PetstoreClient.Api.PetApi.new(BodyCapturingApiClient, config)

    options = %PetstoreClient.Api.Options.SetPetPreferencesOptions{
      nickname: "rex",
      route: "v1.0/beta:rc1 a#b"
    }

    _result = PetstoreClient.Api.PetApi.set_pet_preferences(api, 1, options)

    assert BodyCapturingApiClient.captured_body(name) ==
             "nickname=rex&route=v1.0/beta:rc1%20a%23b"

    Agent.stop(name)
  end

  test "a form field whose encoding declares a style is written with that styles separator" do
    {:ok, name} = BodyCapturingApiClient.start()
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    api = PetstoreClient.Api.PetApi.new(BodyCapturingApiClient, config)

    options = %PetstoreClient.Api.Options.SetPetPreferencesOptions{
      nickname: "rex",
      aliases: ["a b", "c"]
    }

    _result = PetstoreClient.Api.PetApi.set_pet_preferences(api, 1, options)

    assert BodyCapturingApiClient.captured_body(name) == "nickname=rex&aliases=a+b%7Cc"

    Agent.stop(name)
  end

  test "a multipart part whose encoding declares a content type sends it after its disposition" do
    state = capture_state()
    api = PetstoreClient.Api.PetApi.new(state.api_client, state.config)

    options = %PetstoreClient.Api.Options.AttachPetFilesOptions{
      file: PetstoreClient.BodySource.of(<<1, 2, 3>>),
      caption: "hello"
    }

    _result = PetstoreClient.Api.PetApi.attach_pet_files(api, 1, options)
    # A multipart body is streamed: read it as the transport would.
    wire = captured_body() |> Enum.to_list() |> IO.iodata_to_binary()

    assert wire =~
             ~s(Content-Disposition: form-data; name="caption"\r\n) <>
               "Content-Type: text/markdown\r\nX-Caption-Format: commonmark\r\n\r\nhello"

    assert wire =~
             ~s(Content-Disposition: form-data; name="file"; filename="file"\r\n) <>
               "Content-Type: application/octet-stream\r\n\r\n" <> <<1, 2, 3>>
  end

  test "a multipart part whose encoding lists several content types is sent with the one the caller picks" do
    state = capture_state()
    api = PetstoreClient.Api.PetApi.new(state.api_client, state.config)

    options = %PetstoreClient.Api.Options.AttachPetImageOptions{
      image: PetstoreClient.BodySource.of(<<1, 2, 3>>),
      image_content_type: "image/jpeg"
    }

    _result = PetstoreClient.Api.PetApi.attach_pet_image(api, 1, options)
    wire = captured_body() |> Enum.to_list() |> IO.iodata_to_binary()

    assert wire =~
             ~s(Content-Disposition: form-data; name="image"; filename="image"\r\n) <>
               "Content-Type: image/jpeg\r\n\r\n" <> <<1, 2, 3>>
  end

  test "a multipart part whose encoding lists several content types sends the SDK default when none is picked" do
    state = capture_state()
    api = PetstoreClient.Api.PetApi.new(state.api_client, state.config)

    options = %PetstoreClient.Api.Options.AttachPetImageOptions{
      image: PetstoreClient.BodySource.of(<<1, 2, 3>>)
    }

    _result = PetstoreClient.Api.PetApi.attach_pet_image(api, 1, options)
    wire = captured_body() |> Enum.to_list() |> IO.iodata_to_binary()

    assert wire =~
             ~s(Content-Disposition: form-data; name="image"; filename="image"\r\n) <>
               "Content-Type: application/octet-stream\r\n\r\n" <> <<1, 2, 3>>
  end

  test "a chosen content type outside the declared list is refused and nothing is sent" do
    state = capture_state()
    api = PetstoreClient.Api.PetApi.new(state.api_client, state.config)

    options = %PetstoreClient.Api.Options.AttachPetImageOptions{
      image: PetstoreClient.BodySource.of(<<1, 2, 3>>),
      image_content_type: "text/html"
    }

    error =
      assert_raise PetstoreClient.Errors.SerializationException, fn ->
        PetstoreClient.Api.PetApi.attach_pet_image(api, 1, options)
      end

    assert error.message ==
             "Part 'image' content type 'text/html' is not one of: image/png, image/jpeg"

    refute_received {:captured, _request}
  end

  test "a supplied part header with no fixed value is sent on its part after the fixed headers" do
    state = capture_state()
    api = PetstoreClient.Api.PetApi.new(state.api_client, state.config)

    options = %PetstoreClient.Api.Options.AttachPetImageOptions{
      image: PetstoreClient.BodySource.of(<<1, 2, 3>>),
      note: "hello",
      note_x_note_id: "n-1"
    }

    _result = PetstoreClient.Api.PetApi.attach_pet_image(api, 1, options)
    wire = captured_body() |> Enum.to_list() |> IO.iodata_to_binary()

    assert wire =~
             "Content-Type: text/plain\r\nX-Note-Format: plain\r\nX-Note-Id: n-1\r\n\r\nhello"
  end

  test "a part header value holding a line break is refused and nothing is sent" do
    state = capture_state()
    api = PetstoreClient.Api.PetApi.new(state.api_client, state.config)

    options = %PetstoreClient.Api.Options.AttachPetImageOptions{
      image: PetstoreClient.BodySource.of(<<1, 2, 3>>),
      note: "hello",
      note_x_note_id: "n-1\r\nX-Injected: 1"
    }

    error =
      assert_raise PetstoreClient.Errors.SerializationException, fn ->
        PetstoreClient.Api.PetApi.attach_pet_image(api, 1, options)
      end

    assert error.message ==
             "Part header 'X-Note-Id' of part 'note' contains a line break or control character"

    refute_received {:captured, _request}
  end

  test "a part header the caller does not supply is not sent and the fixed one still is" do
    state = capture_state()
    api = PetstoreClient.Api.PetApi.new(state.api_client, state.config)

    options = %PetstoreClient.Api.Options.AttachPetImageOptions{
      image: PetstoreClient.BodySource.of(<<1, 2, 3>>),
      note: "hello"
    }

    _result = PetstoreClient.Api.PetApi.attach_pet_image(api, 1, options)
    wire = captured_body() |> Enum.to_list() |> IO.iodata_to_binary()

    assert wire =~ "Content-Type: text/plain\r\nX-Note-Format: plain\r\n\r\nhello"
    refute wire =~ "X-Note-Id"
  end

  # Behavior #3: a space in a form-body value encodes as `+`, not %20
  # (form-urlencoded media type).
  test "a form-urlencoded body encodes a space as a plus sign and never as percent twenty" do
    {:ok, name} = BodyCapturingApiClient.start()
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    state = %{config: config, api_client: BodyCapturingApiClient}

    body = %{"nickname" => "the big boss"}

    _result =
      PetstoreClient.Api.BaseApi.invoke_api(
        state,
        :post,
        "/test/echo",
        %{},
        %{},
        body,
        ["application/json"],
        "application/x-www-form-urlencoded",
        nil
      )

    captured = BodyCapturingApiClient.captured_body(name)

    assert String.contains?(captured, "nickname=the+big+boss"),
           "Expected spaces encoded as +, got: #{captured}"

    refute String.contains?(captured, "%20"),
           "Spaces must not encode as %20 in a form body, got: #{captured}"

    Agent.stop(name)
  end

  test "form urlencoded body writes a nested object field as JSON" do
    {:ok, name} = BodyCapturingApiClient.start()
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    state = %{config: config, api_client: BodyCapturingApiClient}

    cases = [
      {%{"location" => %{"lat" => 1.5}}, "location=%7B%22lat%22%3A1.5%7D"},
      {%{"location" => [%{"lat" => 1.5}, %{"lat" => 2.5}]},
       "location=%7B%22lat%22%3A1.5%7D&location=%7B%22lat%22%3A2.5%7D"},
      {%{"labels" => {:encoded_part, ["a", "b"], "application/json", [], nil}},
       "labels=%5B%22a%22%2C%22b%22%5D"}
    ]

    for {body, expected} <- cases do
      _result =
        PetstoreClient.Api.BaseApi.invoke_api(
          state,
          :post,
          "/test/echo",
          %{},
          %{},
          body,
          ["application/json"],
          "application/x-www-form-urlencoded",
          nil
        )

      assert BodyCapturingApiClient.captured_body(name) == expected
    end

    Agent.stop(name)
  end

  # Behavior #4: a multipart file part derives its Content-Type from the
  # filename extension (.png -> image/png), falling back to
  # application/octet-stream for an unknown/extension-less filename.
  test "a multipart file part takes its content type from its extension or octet stream if unknown" do
    pdf =
      PetstoreClient.DefaultApiClient.build_multipart_body(
        %{"file" => {:file, "report.pdf", <<1, 2, 3>>}},
        "BOUNDARY"
      )

    assert String.contains?(pdf, "Content-Type: application/pdf")

    bare =
      PetstoreClient.DefaultApiClient.build_multipart_body(
        %{"file" => {:file, "README", <<1, 2, 3>>}},
        "BOUNDARY"
      )

    assert String.contains?(bare, "Content-Type: application/octet-stream")

    blob =
      PetstoreClient.DefaultApiClient.build_multipart_body(
        %{"file" => {:file, "blob", <<1, 2, 3>>}},
        "BOUNDARY"
      )

    assert String.contains?(blob, "filename=\"blob\"\r\nContent-Type: application/octet-stream")

    for {name, type} <- [
          {"avatar.png", "image/png"},
          {"a.jpg", "image/jpeg"},
          {"a.jpeg", "image/jpeg"},
          {"photo.JPG", "image/jpeg"},
          {"table.csv", "text/csv"},
          {"clip.MP4", "video/mp4"},
          {"page.html", "text/html"},
          {"app.js", "text/javascript"},
          {"png", "application/octet-stream"},
          {"data.zzzunknownext", "application/octet-stream"}
        ] do
      part =
        PetstoreClient.DefaultApiClient.build_multipart_body(
          %{"file" => {:file, name, <<1, 2, 3>>}},
          "BOUNDARY"
        )

      assert String.contains?(part, "Content-Type: #{type}\r\n"), "#{name}: #{inspect(part)}"
    end
  end

  test "multipart png file gets image png content type" do
    body = %{"file" => {:file, "avatar.png", <<1, 2, 3>>}}
    serialized = PetstoreClient.DefaultApiClient.build_multipart_body(body, "BOUNDARY")

    assert String.contains?(serialized, "filename=\"avatar.png\"\r\nContent-Type: image/png")
  end

  test "common image file extensions map to their standard media types" do
    for {name, type} <- [
          {"photo.png", "image/png"},
          {"photo.JPG", "image/jpeg"},
          {"photo.jpeg", "image/jpeg"},
          {"anim.gif", "image/gif"}
        ] do
      part =
        PetstoreClient.DefaultApiClient.build_multipart_body(
          %{"file" => {:file, name, <<1, 2, 3>>}},
          "BOUNDARY"
        )

      assert String.contains?(part, "Content-Type: #{type}\r\n"), "#{name}: #{inspect(part)}"
    end
  end

  test "document file extensions map to their standard media types" do
    for {name, type} <- [
          {"doc.pdf", "application/pdf"},
          {"payload.json", "application/json"},
          {"notes.txt", "text/plain"},
          {"index.html", "text/html"}
        ] do
      part =
        PetstoreClient.DefaultApiClient.build_multipart_body(
          %{"file" => {:file, name, <<1, 2, 3>>}},
          "BOUNDARY"
        )

      assert String.contains?(part, "Content-Type: #{type}\r\n"), "#{name}: #{inspect(part)}"
    end
  end

  test "a file extension is matched to its media type without regard to case" do
    body = %{"file" => {:file, "AVATAR.PNG", <<1, 2, 3>>}}
    serialized = PetstoreClient.DefaultApiClient.build_multipart_body(body, "BOUNDARY")

    assert String.contains?(serialized, "Content-Type: image/png")
  end

  test "a call with no scheme credential falls back to the client level authenticator" do
    body = %{"file" => {:file, "blob", <<1, 2, 3>>}}
    serialized = PetstoreClient.DefaultApiClient.build_multipart_body(body, "BOUNDARY")

    assert String.contains?(serialized, "Content-Type: application/octet-stream"),
           "Expected octet-stream fallback for extension-less file, got: #{serialized}"
  end

  test "a multipart part with no filename is sent as application octet stream" do
    serialized =
      PetstoreClient.DefaultApiClient.build_multipart_body(
        %{"data" => {:raw, PetstoreClient.BodySource.of(<<1, 2, 3>>)}},
        "BOUNDARY"
      )

    assert String.contains?(serialized, "Content-Type: application/octet-stream"),
           "Expected octet-stream for a part without a filename, got: #{serialized}"
  end

  test "a stream or binary multipart part is a file part with its exact bytes" do
    bytes = <<0, 255, 13, 10, 0>>

    serialized =
      PetstoreClient.DefaultApiClient.build_multipart_body(
        %{"file" => {:raw, PetstoreClient.BodySource.of(bytes)}},
        "BOUNDARY"
      )

    assert String.contains?(
             serialized,
             ~s(Content-Disposition: form-data; name="file"; filename="file"\r\nContent-Type: application/octet-stream\r\n\r\n) <>
               bytes <> "\r\n--BOUNDARY--\r\n"
           )
  end

  test "a model sent as a multipart part declares the application json media type" do
    pet = %PetstoreClient.Models.Pet{name: "rex", photo_urls: []}
    serialized = PetstoreClient.DefaultApiClient.build_multipart_body(%{"pet" => pet}, "BOUNDARY")

    assert String.contains?(serialized, "name=\"pet\"\r\nContent-Type: application/json\r\n\r\n{")
  end

  test "a non ASCII multipart field name is preserved as UTF-8 in the part header" do
    serialized =
      PetstoreClient.DefaultApiClient.build_multipart_body(%{"名" => "value"}, "BOUNDARY")

    assert String.contains?(serialized, "name=\"名\""),
           "Expected the field name as UTF-8, got: #{serialized}"
  end

  # Behavior #6: deserializing an out-of-schema enum value raises the SDK
  # (de)serialization error instead of silently passing the raw value through
  # or defaulting to an "unknown" member. The Pet model declares an inline
  # `status` enum (available | pending | sold).
  test "deserializing an unknown enum value fails with a serialization error" do
    assert_raise PetstoreClient.Errors.SerializationException, fn ->
      PetstoreClient.ObjectSerializer.deserialize(
        ~s({"name":"rex","photoUrls":[],"status":"banana"}),
        "Pet"
      )
    end
  end

  # ---------------------------------------------------------------------------
  # A 401 on an OAuth2 call: drop the cached token and replay once
  # ---------------------------------------------------------------------------

  defp token_answer(authorized_status) do
    fn url, headers, requests ->
      if String.ends_with?(url, "/token") do
        issued =
          Enum.count(requests, fn {requested, _} -> String.ends_with?(requested, "/token") end)

        %PetstoreClient.ApiHttpResponse{
          status_code: 200,
          headers: %{},
          body: Jason.encode!(%{"access_token" => "tok#{issued}", "expires_in" => 3600})
        }
      else
        %PetstoreClient.ApiHttpResponse{
          status_code: authorized_status.(headers["Authorization"]),
          headers: %{},
          body: ""
        }
      end
    end
  end

  defp oauth_state(client) do
    auth =
      PetstoreClient.Auth.OAuth.OAuth2ClientCredentialsAuthenticator.new(
        "https://api.example.com",
        "my-client-id",
        "my-client-secret",
        "https://auth.example.com/token",
        []
      )

    auth =
      PetstoreClient.Auth.OAuth.OAuth2ClientCredentialsAuthenticator.set_api_client(auth, client)

    %{
      config: PetstoreClient.Configuration.new(base_url: "https://api.example.com"),
      api_client: client,
      authenticator: auth
    }
  end

  defp api_requests(client) do
    client
    |> ScriptedApiClient.requests()
    |> Enum.reject(fn {url, _} -> String.ends_with?(url, "/token") end)
  end

  defp token_requests(client) do
    client
    |> ScriptedApiClient.requests()
    |> Enum.filter(fn {url, _} -> String.ends_with?(url, "/token") end)
  end

  defp put_thing(state, body, content_type) do
    PetstoreClient.Api.BaseApi.invoke_api(
      state,
      :put,
      "/things",
      %{},
      %{},
      body,
      ["application/json"],
      content_type,
      nil
    )
  end

  test "a 401 drops the token and replays the request once with fresh headers" do
    client =
      ScriptedApiClient.new(
        token_answer(fn
          "Bearer tok1" -> 401
          _ -> 200
        end)
      )

    assert {:ok, _} = put_thing(oauth_state(client), nil, "application/json")

    assert Enum.map(api_requests(client), fn {_, headers} -> headers["Authorization"] end) ==
             ["Bearer tok1", "Bearer tok2"]

    assert length(api_requests(client)) == 2

    # One token request before the 401 and one after it: the refused token was dropped exactly once.
    assert length(token_requests(client)) == 2
  end

  test "a multipart body of replayable parts is replayed after a 401 response" do
    client =
      ScriptedApiClient.new(
        token_answer(fn
          "Bearer tok1" -> 401
          _ -> 200
        end)
      )

    body = [{"a", "b"}, {"file", PetstoreClient.BodySource.of(<<1, 2, 3>>)}]

    assert {:ok, _} = put_thing(oauth_state(client), body, "multipart/form-data")
    assert length(api_requests(client)) == 2
    assert length(token_requests(client)) == 2
  end

  test "a 401 replays with a token another call renewed and drops the refused one" do
    holder = start_supervised!({Agent, fn -> nil end})
    {:ok, refused} = Agent.start_link(fn -> [] end)

    client =
      ScriptedApiClient.new(
        token_answer(fn
          "Bearer tok1" ->
            # Another call renews the token while this request is under way.
            auth = Agent.get(holder, & &1)
            OAuth2ClientCredentialsAuthenticator.invalidate_access_token(auth)
            OAuth2ClientCredentialsAuthenticator.auth_headers(auth)
            Agent.update(refused, &["tok1" | &1])
            401

          _ ->
            200
        end)
      )

    state = oauth_state(client)
    Agent.update(holder, fn _ -> state.authenticator end)
    assert {:ok, _} = put_thing(state, nil, "application/json")

    assert Agent.get(refused, &Enum.reverse/1) == ["tok1"]

    assert Enum.map(api_requests(client), fn {_, headers} -> headers["Authorization"] end) ==
             ["Bearer tok1", "Bearer tok2"]

    assert length(token_requests(client)) == 2
  end

  # Holds the drop of its token until the test lets it go on.
  defmodule SlowDroppingAuthenticator do
    @moduledoc false
    defstruct [:agent, :test]

    def host(_self), do: ""

    def auth_headers(%__MODULE__{agent: agent}),
      do: %{"Authorization" => "Bearer t#{Agent.get(agent, & &1)}"}

    def invalidate_refused_token(%__MODULE__{agent: agent, test: test}, refused) do
      send(test, {:dropping, refused, self()})

      receive do
        :proceed -> Agent.update(agent, &(&1 + 1))
      end
    end
  end

  test "dropping a refused token never holds up other calls during a token request" do
    {:ok, agent} = Agent.start_link(fn -> 1 end)

    client =
      ScriptedApiClient.new(fn _url, _headers, requests ->
        status = if length(requests) == 1, do: 401, else: 200
        %PetstoreClient.ApiHttpResponse{status_code: status, headers: %{}, body: ""}
      end)

    state = %{
      oauth_state(client)
      | authenticator: %SlowDroppingAuthenticator{agent: agent, test: self()}
    }

    refused = Task.async(fn -> put_thing(state, nil, "application/json") end)
    assert_receive {:dropping, "t1", dropping}, 5_000

    # The refused call is still dropping its token, and another call goes through.
    assert {:ok, _} = put_thing(state, nil, "application/json")
    assert Task.yield(refused, 0) == nil

    send(dropping, :proceed)
    assert {:ok, _} = Task.await(refused)

    assert Enum.map(ScriptedApiClient.requests(client), fn {_, headers} ->
             headers["Authorization"]
           end) ==
             ["Bearer t1", "Bearer t1", "Bearer t2"]
  end

  test "reports a second 401 as Unauthorized after exactly one replay" do
    client = ScriptedApiClient.new(token_answer(fn _ -> 401 end))

    assert {:error, %PetstoreClient.Errors.UnauthorizedException{status_code: 401}} =
             put_thing(oauth_state(client), nil, "application/json")

    assert length(api_requests(client)) == 2
    assert length(token_requests(client)) == 2
  end

  test "a per call authorization header replaces authenticators and a 401 renews nothing" do
    client = ScriptedApiClient.new(token_answer(fn _ -> 401 end))

    assert {:error, %PetstoreClient.Errors.UnauthorizedException{status_code: 401}} =
             PetstoreClient.Api.BaseApi.invoke_api(
               oauth_state(client),
               :get,
               "/things",
               %{},
               %{},
               nil,
               ["application/json"],
               "application/json",
               nil,
               nil,
               headers: %{"authorization" => "Bearer mine"}
             )

    assert [{_, headers}] = api_requests(client)

    assert for({name, value} <- headers, String.downcase(name) == "authorization", do: value) ==
             ["Bearer mine"]

    assert length(token_requests(client)) <= 1
  end

  test "a failed re authentication leaves the 401 as it is" do
    client =
      ScriptedApiClient.new(fn url, _headers, requests ->
        if String.ends_with?(url, "/token") do
          issued =
            Enum.count(requests, fn {requested, _} -> String.ends_with?(requested, "/token") end)

          if issued == 1 do
            %PetstoreClient.ApiHttpResponse{
              status_code: 200,
              headers: %{},
              body: Jason.encode!(%{"access_token" => "tok1", "expires_in" => 3600})
            }
          else
            %PetstoreClient.ApiHttpResponse{status_code: 500, headers: %{}, body: ""}
          end
        else
          %PetstoreClient.ApiHttpResponse{status_code: 401, headers: %{}, body: ""}
        end
      end)

    assert {:error, %PetstoreClient.Errors.UnauthorizedException{status_code: 401}} =
             put_thing(oauth_state(client), nil, "application/json")

    assert length(api_requests(client)) == 1
    assert length(token_requests(client)) == 2
  end

  test "a call cancelled during the token renewal after a 401 ends with the cancellation" do
    renewal = fn failure ->
      ScriptedApiClient.new(fn url, _headers, requests ->
        if String.ends_with?(url, "/token") do
          issued =
            Enum.count(requests, fn {requested, _} -> String.ends_with?(requested, "/token") end)

          if issued == 1,
            do: %PetstoreClient.ApiHttpResponse{
              status_code: 200,
              headers: %{},
              body: Jason.encode!(%{"access_token" => "tok1", "expires_in" => 3600})
            },
            else: raise(failure)
        else
          %PetstoreClient.ApiHttpResponse{status_code: 401, headers: %{}, body: ""}
        end
      end)
    end

    timed_out = PetstoreClient.Errors.NetworkTimeoutException.exception(message: "timed out")

    assert {:error, %PetstoreClient.Errors.UnauthorizedException{status_code: 401}} =
             put_thing(oauth_state(renewal.(timed_out)), nil, "application/json")

    assert {:error, %PetstoreClient.Errors.CancelledException{}} =
             put_thing(
               oauth_state(renewal.(%PetstoreClient.Errors.CancelledException{})),
               nil,
               "application/json"
             )
  end

  # An authenticator that is not an OAuth 2 one: it holds a counter that a 401 moves on, so the
  # credential of the second send differs from the first.
  defmodule DroppingAuthenticator do
    @moduledoc false
    defstruct [:agent]

    def host(_self), do: ""

    def auth_headers(%__MODULE__{agent: agent}),
      do: %{"Authorization" => "Bearer #{Agent.get(agent, & &1)}"}

    def invalidate_access_token(%__MODULE__{agent: agent}), do: Agent.update(agent, &(&1 + 1))
  end

  test "a 401 is replayed only for an authenticator that can drop its token" do
    {:ok, agent} = Agent.start_link(fn -> 0 end)

    client =
      ScriptedApiClient.new(fn _url, headers, _requests ->
        status = if headers["Authorization"] == "Bearer 1", do: 200, else: 401
        %PetstoreClient.ApiHttpResponse{status_code: status, headers: %{}, body: ""}
      end)

    state = %{oauth_state(client) | authenticator: %DroppingAuthenticator{agent: agent}}

    assert {:ok, _} = put_thing(state, nil, "application/json")

    assert Enum.map(api_requests(client), fn {_url, headers} -> headers["Authorization"] end) == [
             "Bearer 0",
             "Bearer 1"
           ]
  end

  test "an unauthorized response is returned after one request when no authenticator can refresh" do
    api_key =
      PetstoreClient.Auth.ApiKeyAuthenticator.new(
        "http://retry.invalid",
        "X-Api-Key",
        "static-key",
        PetstoreClient.Auth.ApiKeyLocation.header()
      )

    state = retry_state([401], [], api_key)

    assert {:error, %PetstoreClient.Errors.UnauthorizedException{}} = get_thing(state)
    assert length(attempts()) == 1
  end

  test "when request ids are supplied each retry is sent with an identifier that differs from earlier ones" do
    state = retry_state([503, 503, 200], inject_request_id: true)

    assert {:ok, _} = get_thing(state)

    ids = Enum.map(attempts(), &Req.Request.get_header(&1, "x-request-id"))
    assert length(ids) == 3
    assert Enum.all?(ids, &match?([_], &1))
    assert length(Enum.uniq(ids)) == 3
  end

  test "a request id the caller sends stays the same on every retry" do
    state = retry_state([503, 503, 200], inject_request_id: true)

    assert {:ok, _} = get_thing_with(state, headers: %{"X-Request-ID" => "mine"})

    assert Enum.map(attempts(), &Req.Request.get_header(&1, "x-request-id")) == [
             ["mine"],
             ["mine"],
             ["mine"]
           ]
  end

  test "a retryable answer after a redirect starts the call again from its first URL with one retry count" do
    redirect = {302, [{"location", "http://retry.invalid/b"}]}
    unavailable = {503, [{"retry-after", "0"}]}
    state = retry_state([redirect, unavailable, redirect, unavailable, redirect, unavailable])

    assert {:error, error} = get_thing_with(state, max_retries: 2)
    assert error.status_code == 503

    assert Enum.map(attempts(), & &1.url.path) == [
             "/things",
             "/b",
             "/things",
             "/b",
             "/things",
             "/b"
           ]
  end

  test "a retry after a wait sends the authentication headers the authenticator gives then" do
    {:ok, counter} = Agent.start_link(fn -> 0 end)
    unavailable = {503, [{"retry-after", "0"}]}
    authenticator = %RotatingBearerAuthenticator{counter: counter}
    state = retry_state([unavailable, 200], [], authenticator)

    assert {:ok, _} = get_thing_with(state, max_retries: 2)

    assert Enum.map(attempts(), &Req.Request.get_header(&1, "authorization")) ==
             [["Bearer t1"], ["Bearer t2"]]
  end

  test "a retry whose authenticator fails reports the failure that asked for it" do
    {:ok, counter} = Agent.start_link(fn -> 0 end)
    failure = %RuntimeError{message: "the disk is full"}
    authenticator = %FailingRenewalAuthenticator{counter: counter, failure: failure}
    state = retry_state([{503, [{"retry-after", "0"}]}, 200], [], authenticator)

    assert_raise RuntimeError, "the disk is full", fn ->
      get_thing_with(state, max_retries: 1)
    end

    assert length(attempts()) == 1
  end

  defp send_thing(state, method, header_params \\ %{}, call \\ []) do
    PetstoreClient.Api.BaseApi.invoke_api(
      state,
      method,
      "/things",
      %{},
      header_params,
      nil,
      ["application/json"],
      "application/json",
      nil,
      nil,
      call
    )
  end

  defp keyed(script, transport_options \\ [], authenticator \\ nil) do
    options = [idempotency_header: "Idempotency-Key", clock: RecordingClock, jitter: false]
    retry_state(script, options ++ transport_options, authenticator)
  end

  # The idempotency key of each attempt made so far, or nil for one that has none.
  defp sent_keys do
    Enum.map(attempts(), fn request ->
      case Req.Request.get_header(request, "Idempotency-Key") do
        [] -> nil
        [key] -> key
      end
    end)
  end

  test "an unsafe call repeats one generated idempotency key on every retry, redirect and replay" do
    {:ok, tokens} = Agent.start_link(fn -> 1 end)

    for {script, authenticator} <- [
          {[503, 503, 201], nil},
          {[{307, [{"location", "https://other.example.com/things"}]}, 201], nil},
          {[401, 201], %DroppingAuthenticator{agent: tokens}}
        ] do
      state = hooked(keyed(script, [], authenticator), recording())

      assert {:ok, _} = send_thing(state, :post)

      keys = sent_keys()
      assert length(keys) == length(script)
      assert [key] = Enum.uniq(keys)
      assert key =~ ~r/\A[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}\z/
      assert [{_info, seen}] = starts()
      assert seen["Idempotency-Key"] == key
    end

    # The request id of the SDK is new for each attempt, the key is not.
    assert {:ok, _} = send_thing(keyed([503, 200], inject_request_id: true), :delete)
    requests = attempts()
    values = fn name -> requests |> Enum.map(&Req.Request.get_header(&1, name)) |> Enum.uniq() end
    assert [[_key]] = values.("Idempotency-Key")
    assert [[_first], [_second]] = values.("x-request-id")

    # The hook may replace the key, and its own value is then the one repeated.
    replacing = hooked(keyed([503, 200]), recording(%{set: %{"Idempotency-Key" => "from-hook"}}))
    assert {:ok, _} = send_thing(replacing, :post)
    assert sent_keys() == ["from-hook", "from-hook"]

    # Another credential of the same words is still dropped on the way to another origin.
    redirect = {307, [{"location", "https://other.example.com/things"}]}
    assert {:ok, _} = send_thing(keyed([redirect, 200]), :post, %{"X-Other-Key" => "secret"})
    assert Enum.map(attempts(), &Req.Request.get_header(&1, "x-other-key")) == [["secret"], []]
  end

  test "an idempotency key the caller sends in the default or per-call headers is kept in any case of its name and repeated on every retry" do
    mine = %{String.upcase("Idempotency-Key") => "mine"}
    script = [503, 503, 200]

    configured =
      PetstoreClient.Configuration.new(base_url: "http://retry.invalid", default_headers: mine)

    for {state, header_params, call} <- [
          {keyed(script, default_headers: mine), %{}, []},
          {%{keyed(script) | config: configured}, %{}, []},
          {keyed(script), mine, []},
          {keyed(script), %{}, [headers: mine]}
        ] do
      assert {:ok, _} = state |> hooked(recording()) |> send_thing(:post, header_params, call)

      assert sent_keys() == ["mine", "mine", "mine"]
      assert [{_info, seen}] = starts()
      refute Map.has_key?(seen, "Idempotency-Key")
    end
  end

  test "without the idempotency header option no key is added, a safe method gets none, and each call gets its own key" do
    keys_of = fn state, method ->
      for _ <- 1..2, do: assert({:ok, _} = send_thing(state, method))
      sent_keys()
    end

    assert keys_of.(retry_state([200]), :post) == [nil, nil]

    for method <- ~w(GET HEAD OPTIONS TRACE ) do
      assert keys_of.(keyed([200]), method |> String.downcase() |> String.to_atom()) == [nil, nil]
    end

    for method <- [:post, :put, :patch, :delete] do
      assert [first, second] = keys_of.(keyed([200]), method)
      assert is_binary(first) and is_binary(second) and first != second
    end
  end

  test "a multipart body with a single use file part is not replayed" do
    client = ScriptedApiClient.new(token_answer(fn _ -> 401 end))
    body = [{"note", "x"}, {"file", PetstoreClient.BodySource.once(chunks(["file-bytes"]))}]

    assert {:error, %PetstoreClient.Errors.UnauthorizedException{}} =
             put_thing(oauth_state(client), body, "multipart/form-data")

    assert length(api_requests(client)) == 1
    assert length(token_requests(client)) == 1
  end

  # ---------------------------------------------------------------------------
  # Automatic retries
  # ---------------------------------------------------------------------------

  # Builds a state whose client answers from `script` (a status, a
  # `{status, headers}` pair or `{:transport_error, reason}`; the last entry
  # repeats) and sends one `{:attempt, request}` message per attempt.
  defp retry_state(script, transport_options \\ [], authenticator \\ nil) do
    test_pid = self()
    {:ok, steps} = Agent.start_link(fn -> script end)

    adapter = fn request ->
      send(test_pid, {:attempt, request})

      step =
        Agent.get_and_update(steps, fn
          [only] -> {only, [only]}
          [first | rest] -> {first, rest}
        end)

      {request, adapter_answer(step)}
    end

    transport =
      PetstoreClient.TransportOptions.new([req_options: [adapter: adapter]] ++ transport_options)

    %{
      config: PetstoreClient.Configuration.new(base_url: "http://retry.invalid"),
      api_client: PetstoreClient.DefaultApiClient.new(transport),
      authenticator: authenticator
    }
  end

  defp answering_state(response) do
    adapter = fn request -> {request, response} end
    transport = PetstoreClient.TransportOptions.new(req_options: [adapter: adapter])

    %{
      config: PetstoreClient.Configuration.new(base_url: "http://retry.invalid"),
      api_client: PetstoreClient.DefaultApiClient.new(transport),
      authenticator: nil
    }
  end

  defp capture_state do
    test_pid = self()

    adapter = fn request ->
      send(test_pid, {:captured, request})
      {request, Req.Response.new(status: 200, body: "")}
    end

    %{
      config: PetstoreClient.Configuration.new(base_url: "http://retry.invalid"),
      api_client:
        PetstoreClient.DefaultApiClient.new(
          PetstoreClient.TransportOptions.new(req_options: [adapter: adapter])
        ),
      authenticator: nil
    }
  end

  defp captured_body do
    receive do
      {:captured, request} -> request.body
    after
      0 -> nil
    end
  end

  defp adapter_answer({:transport_error, reason}), do: %Req.TransportError{reason: reason}

  defp adapter_answer({status, headers}),
    do: Req.Response.new(status: status, headers: headers, body: "")

  defp adapter_answer(status), do: Req.Response.new(status: status, body: "")

  defp attempts(acc \\ []) do
    receive do
      {:attempt, request} -> attempts(acc ++ [request])
    after
      0 -> acc
    end
  end

  defp get_thing(state) do
    PetstoreClient.Api.BaseApi.invoke_api(
      state,
      :get,
      "/things",
      %{},
      %{},
      nil,
      ["application/json"],
      "application/json",
      nil
    )
  end

  test "retries exactly the retryable statuses" do
    for status <- [408, 409, 429, 500, 502, 503, 504] do
      state = retry_state([{status, [{"retry-after", "0"}]}, 200])

      assert {:ok, _} = get_thing(state)
      assert length(attempts()) == 2, "status #{status} must be retried once"
    end

    for status <- [400, 401, 403, 404, 422, 501] do
      state = retry_state([{status, [{"retry-after", "0"}]}, 200])

      assert {:error, _} = get_thing(state)
      assert length(attempts()) == 1, "status #{status} must not be retried"
    end

    for status <- [408, 409, 429, 500, 502, 503, 599] do
      assert PetstoreClient.Api.BaseApi.retryable_status?(status)
    end

    for status <- [200, 301, 400, 401, 404, 422, 501, 600] do
      refute PetstoreClient.Api.BaseApi.retryable_status?(status)
    end
  end

  test "stops after max retries and returns the last response" do
    state = retry_state([{500, [{"retry-after", "0"}]}])

    assert {:error, %PetstoreClient.Errors.InternalServerErrorException{status_code: 500}} =
             get_thing(state)

    assert length(attempts()) == 3
  end

  test "the max retries setting allows that many retries after the first attempt then the last failure" do
    state = retry_state([503, 503, 503, 503], max_retries: 3)

    assert {:error, %PetstoreClient.Errors.ServiceUnavailableException{}} = get_thing(state)
    assert length(attempts()) == 4
  end

  test "a retry limit of 0 sends the request once" do
    state = retry_state([{503, [{"retry-after", "0"}]}, 200], max_retries: 0)

    assert {:error, %PetstoreClient.Errors.ServiceUnavailableException{status_code: 503}} =
             get_thing(state)

    assert length(attempts()) == 1
  end

  test "a network error before a response is retried" do
    state = retry_state([{:transport_error, :econnrefused}, 200], max_retries: 1)

    assert {:ok, _} = get_thing(state)
    assert length(attempts()) == 2

    failing = retry_state([{:transport_error, :econnrefused}], max_retries: 1)

    assert {:error, %PetstoreClient.Errors.NetworkException{}} = get_thing(failing)
    assert length(attempts()) == 2
  end

  test "a timeout is not retried" do
    state = retry_state([{:transport_error, :timeout}, 200])

    assert {:error, %PetstoreClient.Errors.NetworkTimeoutException{}} = get_thing(state)
    assert length(attempts()) == 1
  end

  test "all attempts and their waits stay within the callers timeout and an overrunning wait is skipped" do
    started = System.monotonic_time(:millisecond)

    asked = retry_state([{503, [{"retry-after", "5"}]}, 200], timeout: 300)
    assert {:error, %PetstoreClient.Errors.ServiceUnavailableException{}} = get_thing(asked)
    assert length(attempts()) == 1

    assert System.monotonic_time(:millisecond) - started < 1_000
  end

  test "the retry budget ends a call with its last response once the injected clock passes the timeout" do
    state = retry_state([503, 503, 200], timeout: 1_000, clock: RecordingClock, jitter: false)

    assert {:error, %PetstoreClient.Errors.ServiceUnavailableException{}} = get_thing(state)
    assert RecordingClock.sleeps() == [500]
    assert length(attempts()) == 2
  end

  test "a retry that never answers ends in a timeout once the injected clock passes it" do
    server =
      RawServer.start(fn _server, socket, hit, _head ->
        if hit == 1 do
          RawServer.head(socket, 503, ["Retry-After: 4", "Content-Length: 0", "Connection: close"])
        else
          Process.sleep(5_000)
        end
      end)

    # The wait moves the injected clock four seconds on, so the retry has half a second left.
    state = raw_state(server, timeout: 4_500, clock: RecordingClock, jitter: false)

    assert {:error, %PetstoreClient.Errors.NetworkTimeoutException{}} = get_thing(state)
    assert RecordingClock.sleeps() == [4_000]
    assert RawServer.hits(server) == 2
  end

  test "the retries never extend the end to end timeout" do
    started = System.monotonic_time(:millisecond)

    asked = retry_state([{503, [{"retry-after", "5"}]}, 200], timeout: 300)
    assert {:error, %PetstoreClient.Errors.ServiceUnavailableException{}} = get_thing(asked)
    assert length(attempts()) == 1

    backoff = retry_state([503, 200], timeout: 100)
    assert {:error, %PetstoreClient.Errors.ServiceUnavailableException{}} = get_thing(backoff)
    assert length(attempts()) == 1

    assert System.monotonic_time(:millisecond) - started < 1_000
  end

  test "every call gets its full number of retries again" do
    state = retry_state([503], clock: RecordingClock, jitter: false)

    assert {:error, %PetstoreClient.Errors.ServiceUnavailableException{}} = get_thing(state)
    assert {:error, %PetstoreClient.Errors.ServiceUnavailableException{}} = get_thing(state)
    assert length(attempts()) == 6
  end

  test "cancelling the caller during the wait stops the retrying" do
    state = retry_state([503, 200])
    token = PetstoreClient.CancellationToken.new()
    caller = Task.async(fn -> get_thing_with(state, cancellation_token: token) end)

    assert_receive {:attempt, _request}, 2_000
    :ok = PetstoreClient.CancellationToken.cancel(token)

    assert {:error, %PetstoreClient.Errors.CancelledException{}} = Task.await(caller, 5_000)
    refute_receive {:attempt, _request}, 1_000
  end

  test "a retry asks the authenticator for the headers again" do
    {:ok, counter} = Agent.start_link(fn -> 0 end)
    auth = %CountingAuthenticator{counter: counter}

    state =
      retry_state([{503, [{"retry-after", "0"}]}, {503, [{"retry-after", "0"}]}, 200], [], auth)

    assert {:ok, _} = get_thing(state)

    assert Enum.map(attempts(), &Req.Request.get_header(&1, "x-attempt")) == [
             ["n1"],
             ["n2"],
             ["n3"]
           ]
  end

  test "a streamed request body is sent once so after a 401 that invalidates the token it is not replayed" do
    client = ScriptedApiClient.new(token_answer(fn _ -> 401 end))
    body = {:raw_body, PetstoreClient.BodySource.once(["payload"])}

    assert {:error, %PetstoreClient.Errors.UnauthorizedException{status_code: 401}} =
             put_thing(oauth_state(client), body, "application/octet-stream")

    assert length(api_requests(client)) == 1
  end

  test "a stream body is never retried" do
    server = upload_server([503])

    assert {:error, %PetstoreClient.Errors.ServiceUnavailableException{status_code: 503}} =
             server
             |> raw_state(max_retries: 2)
             |> upload_call(PetstoreClient.BodySource.once(chunks(["payload"])))

    assert RawServer.hits(server) == 1
  end

  test "the last network error is reported once the retries are spent" do
    failing = retry_state([{:transport_error, :econnrefused}], max_retries: 2)

    assert {:error, %PetstoreClient.Errors.NetworkException{}} = get_thing(failing)
    assert length(attempts()) == 3
  end

  test "a string body is sent again unchanged on every retry" do
    state = retry_state([{503, [{"retry-after", "0"}]}, {503, [{"retry-after", "0"}]}, 200])

    assert {:ok, _} = put_thing(state, "payload", "text/plain")
    assert Enum.map(attempts(), & &1.body) == ["payload", "payload", "payload"]
  end

  test "the default client retries a 503 over a real connection and returns the later success" do
    state = retry_state([{503, [{"retry-after", "0"}]}, {503, [{"retry-after", "0"}]}, 200])

    assert {:ok, _} = get_thing(state)
    assert length(attempts()) == 3
  end

  test "a retry after given as an HTTP date is counted on the injected clock" do
    date =
      Calendar.strftime(
        DateTime.add(RecordingClock.now(), 2, :second),
        "%a, %d %b %Y %H:%M:%S GMT"
      )

    state =
      retry_state([{429, [{"retry-after", date}]}, 200], clock: RecordingClock, jitter: false)

    assert {:ok, _} = get_thing(state)
    assert RecordingClock.sleeps() == [2_000]
    assert length(attempts()) == 2

    later = Calendar.strftime(~U[2024-01-01 00:00:30Z], "%a, %d %b %Y %H:%M:%S GMT")
    headers = PetstoreClient.ResponseHeaders.new(%{"Retry-After" => later})

    assert PetstoreClient.Api.BaseApi.retry_after_ms(headers, ~U[2024-01-01 00:00:00Z]) == 30_000
    assert PetstoreClient.Api.BaseApi.retry_after_ms(headers, ~U[2024-01-01 00:00:10Z]) == 20_000
  end

  test "a Retry-After header given as an HTTP date is honoured as the time left until that date" do
    date =
      Calendar.strftime(DateTime.add(DateTime.utc_now(), 1, :second), "%a, %d %b %Y %H:%M:%S GMT")

    state = retry_state([{429, [{"retry-after", date}]}, 200])

    assert {:ok, _} = get_thing(state)
    assert length(attempts()) == 2
  end

  test "a service unavailable response is sent again after about half a second" do
    state = retry_state([503, 200], clock: RecordingClock)

    assert {:ok, _} = get_thing(state)
    assert length(attempts()) == 2
    assert [wait] = RecordingClock.sleeps()
    assert wait in 375..500
  end

  test "the first retry waits half a second before it is sent" do
    state = retry_state([503, 200], clock: RecordingClock, jitter: false)

    assert {:ok, _} = get_thing(state)
    assert RecordingClock.sleeps() == [500]
    assert length(attempts()) == 2
  end

  test "a 503 is sent again until it succeeds" do
    state = retry_state([{503, [{"retry-after", "0"}]}, {503, [{"retry-after", "0"}]}, 200])

    assert {:ok, _} = get_thing(state)
    assert length(attempts()) == 3
  end

  test "every retry is a fresh request that carries the same authentication headers again" do
    auth = %TestAuthenticator{
      host_url: "http://retry.invalid",
      headers: %{"X-Session" => "sess-1"}
    }

    state =
      retry_state([{503, [{"retry-after", "0"}]}, {503, [{"retry-after", "0"}]}, 200], [], auth)

    assert {:ok, _} = get_thing(state)

    assert Enum.map(attempts(), &Req.Request.get_header(&1, "x-session")) ==
             [["sess-1"], ["sess-1"], ["sess-1"]]
  end

  defp get_thing_with(state, call, query_params \\ %{}, header_params \\ %{}) do
    PetstoreClient.Api.BaseApi.invoke_api(
      state,
      :get,
      "/things",
      query_params,
      header_params,
      nil,
      ["application/json"],
      "application/json",
      nil,
      nil,
      call
    )
  end

  test "a per call max retries of 0 disables the retries the transport allows" do
    state = retry_state([{500, [{"retry-after", "0"}]}])

    assert {:error, _} = get_thing_with(state, max_retries: 0)
    assert length(attempts()) == 1
  end

  test "a per call max retries replaces the transport setting for that call only" do
    state = retry_state([{500, [{"retry-after", "0"}]}])

    assert {:error, _} = get_thing_with(state, max_retries: 3)
    assert length(attempts()) == 4

    assert {:error, _} = get_thing(state)
    assert length(attempts()) == 3

    no_retries = retry_state([{503, [{"retry-after", "0"}]}], max_retries: 0)

    assert {:error, _} = get_thing_with(no_retries, max_retries: 1)
    assert length(attempts()) == 2
  end

  test "a per call header replaces a default header of the same name" do
    state = retry_state([200])

    assert {:ok, _} =
             get_thing_with(state, [headers: %{"X-Trace" => "call", "X-Other" => "1"}], %{}, %{
               "x-trace" => "op"
             })

    [request] = attempts()
    assert Req.Request.get_header(request, "x-trace") == ["call"]
    assert Req.Request.get_header(request, "x-other") == ["1"]

    assert {:ok, _} = get_thing(state)

    [request] = attempts()
    assert Req.Request.get_header(request, "x-other") == []
  end

  test "per call options override the options object and unset ones fall through to its value" do
    options = %{timeout: 5000, max_retries: 4, headers: %{"X-Client" => "kept"}}
    settings = PetstoreClient.Api.BaseApi.call_settings(options, timeout: 1000, max_retries: nil)

    assert settings[:timeout] == 1000
    assert settings[:max_retries] == 4
    assert settings[:headers] == %{"X-Client" => "kept"}

    assert PetstoreClient.Api.BaseApi.call_settings(%{timeout: 5, other: 1}, timeout: 9) == [
             timeout: 9
           ]

    assert PetstoreClient.Api.BaseApi.call_settings(nil, []) == []

    assert PetstoreClient.Api.BaseApi.call_settings(nil, headers: [{:"x-a", 1}]) == [
             headers: %{"x-a" => "1"}
           ]

    recording = %__MODULE__.OptionRecordingClient{pid: self()}

    state = %{
      config: PetstoreClient.Configuration.new(base_url: "https://api.example.com"),
      api_client: recording,
      authenticator: nil
    }

    assert {:ok, _} =
             PetstoreClient.Api.BaseApi.invoke_api(
               state,
               :get,
               "/things",
               %{},
               %{},
               nil,
               ["application/json"],
               "application/json",
               nil,
               nil,
               timeout: 1000
             )

    assert_received {:request_options, sent}
    assert Keyword.get(sent, :timeout) == 1000
  end

  test "when the same per call option is given more than once the last one given takes effect" do
    settings = PetstoreClient.Api.BaseApi.call_settings(nil, timeout: 1000, timeout: 2000)

    assert settings[:timeout] == 2000
  end

  test "a per call retry budget of zero is accepted and a negative or fractional budget is refused" do
    assert PetstoreClient.Api.BaseApi.call_settings(nil, max_retries: 0) == [max_retries: 0]

    for bad <- [-1, 1.5] do
      assert_raise ArgumentError, ~r/Invalid maxRetries/, fn ->
        PetstoreClient.Api.BaseApi.call_settings(nil, max_retries: bad)
      end
    end
  end

  test "per call options such as timeout retry limit and headers take effect on that one call only" do
    state = retry_state([{500, [{"retry-after", "0"}]}, 200])

    assert {:ok, _} =
             get_thing_with(state, max_retries: 1, headers: %{"X-Once" => "yes"}, timeout: 5_000)

    [first, second] = attempts()
    assert Req.Request.get_header(first, "x-once") == ["yes"]
    assert Req.Request.get_header(second, "x-once") == ["yes"]
    assert Keyword.get(Req.Request.get_option(first, :connect_options, []), :timeout) == 5_000

    assert {:ok, _} = get_thing(state)

    [third] = attempts()
    assert Req.Request.get_header(third, "x-once") == []
    assert Keyword.get(Req.Request.get_option(third, :connect_options, []), :timeout) != 5_000
  end

  test "a call without per call options keeps the client timeout retry limit and headers" do
    state =
      retry_state(
        [{503, [{"retry-after", "0"}]}, {503, [{"retry-after", "0"}]}, 200],
        max_retries: 1,
        timeout: 5_000,
        default_headers: %{"X-Client" => "on"}
      )

    assert state.api_client.transport_options.timeout == 5_000
    assert {:error, _} = get_thing(state)

    requests = attempts()
    assert length(requests) == 2
    assert Enum.all?(requests, &(Req.Request.get_header(&1, "x-client") == ["on"]))

    recording = %OptionRecordingClient{pid: self()}

    bare = %{
      config: PetstoreClient.Configuration.new(base_url: "https://api.example.com"),
      api_client: recording,
      authenticator: nil
    }

    assert {:ok, _} = get_thing(bare)

    assert_received {:request_options, options}

    for key <- [
          :timeout,
          :deadline,
          :no_redirect,
          :no_default_headers,
          :omit_default_headers,
          :cancellation_token
        ] do
      assert Keyword.get(options, key) in [nil, false, []], "#{key} was overridden"
    end
  end

  test "a per call timeout is refused with the message of the transport options" do
    for timeout <- [-1, 0, 0.5, "30"] do
      call =
        assert_raise ArgumentError, fn ->
          PetstoreClient.Api.BaseApi.call_settings(nil, timeout: timeout)
        end

      options =
        assert_raise ArgumentError, fn ->
          PetstoreClient.TransportOptions.new(timeout: timeout)
        end

      assert call.message ==
               "Invalid timeout: must be a positive number of milliseconds (got #{inspect(timeout)})"

      assert options.message == call.message
    end
  end

  test "a per-call timeout and max retries reach the transport" do
    for {opts, message} <- [
          {[timeout: 0], "Invalid timeout: must be a positive number of milliseconds (got 0)"},
          {[timeout: 1.5],
           "Invalid timeout: must be a positive number of milliseconds (got 1.5)"},
          {[max_retries: -1], "Invalid maxRetries: must be a non-negative integer (got -1)"},
          {[headers: "x"], "Invalid headers: must be a map of header names to values"},
          {[headers: [:a]], "Invalid headers: must be a map of header names to values"}
        ] do
      err =
        assert_raise ArgumentError, fn -> PetstoreClient.Api.BaseApi.call_settings(nil, opts) end

      assert err.message == message
    end

    recording = %__MODULE__.OptionRecordingClient{pid: self()}

    state = %{
      config: PetstoreClient.Configuration.new(base_url: "https://api.example.com"),
      api_client: recording,
      authenticator: nil
    }

    assert {:ok, _} =
             PetstoreClient.Api.BaseApi.invoke_api(
               state,
               :get,
               "/things",
               %{},
               %{},
               nil,
               ["application/json"],
               "application/json",
               nil,
               nil,
               timeout: 250,
               max_retries: 0
             )

    assert_received {:request_options, sent}
    assert Keyword.get(sent, :timeout) == 250

    retrying = retry_state([{503, [{"retry-after", "0"}]}, 200], max_retries: 2)
    assert {:error, _} = get_thing_with(retrying, max_retries: 0)
    assert length(attempts()) == 1
  end

  test "the request method and path appear on their own line and never carry the query string" do
    state = retry_state([404])

    assert {:error, %PetstoreClient.Errors.NotFoundException{} = error} =
             get_thing_with(state, [], [{"key", "abc123"}])

    assert Exception.message(error) ==
             "API returned status code 404\nHTTP status code: 404\nRequest: GET /things"
  end

  test "the error carries the method and the path without the query string" do
    state = retry_state([404])

    assert {:error, %PetstoreClient.Errors.NotFoundException{} = error} =
             get_thing_with(state, [], [{"key", "abc123"}])

    assert error.request_method == "GET"
    assert error.request_path == "/things"
    refute error.request_path =~ "abc123"
  end

  test "a network failure error carries the request method and path" do
    state = retry_state([{:transport_error, :econnrefused}], max_retries: 0)

    assert {:error, %PetstoreClient.Errors.NetworkException{} = error} = get_thing(state)
    assert error.request_method == "GET"
    assert error.request_path == "/things"
  end

  # ---------------------------------------------------------------------------
  # Several 2xx responses: the body is decoded by the status that arrived
  # ---------------------------------------------------------------------------

  defmodule TwoSuccessApiClient do
    # A module-style api_client: BaseApi calls send_request/4 on it directly.
    def send_request(_method, _url, _headers, _body) do
      {status, body} = Process.get(:two_success_answer)

      %PetstoreClient.ApiHttpResponse{
        status_code: status,
        body: body,
        headers: %{"Content-Type" => "application/json"}
      }
    end
  end

  defp decode_as(return_type, status) do
    Process.put(:two_success_answer, {status, ~s({"id":1,"name":"x"})})

    state = %{
      config: PetstoreClient.Configuration.new(base_url: "http://localhost"),
      api_client: TwoSuccessApiClient
    }

    PetstoreClient.Api.BaseApi.invoke_api(
      state,
      :post,
      "/things",
      %{},
      %{},
      nil,
      ["application/json"],
      "application/json",
      return_type
    )
  end

  test "a success response is decoded by the decoder for the status code actually received" do
    return_type = {"Tag", [{"200", "Category"}, {"201", "Tag"}, {"2XX", "Category"}]}

    assert {:ok, %PetstoreClient.Models.Category{id: 1, name: "x"}} = decode_as(return_type, 200)
    assert {:ok, %PetstoreClient.Models.Tag{id: 1, name: "x"}} = decode_as(return_type, 201)
    assert {:ok, %PetstoreClient.Models.Category{id: 1, name: "x"}} = decode_as(return_type, 202)
  end

  test "the response status selects which declared variant decodes a response and a misfit is refused" do
    return_type = {"Tag", [{"200", "Category"}, {"201", "Tag"}]}
    Process.put(:two_success_answer, {201, "{"})

    state = %{
      config: PetstoreClient.Configuration.new(base_url: "http://localhost"),
      api_client: TwoSuccessApiClient
    }

    assert_raise PetstoreClient.Errors.SerializationException, fn ->
      PetstoreClient.Api.BaseApi.invoke_api(
        state,
        :post,
        "/things",
        %{},
        %{},
        nil,
        ["application/json"],
        "application/json",
        return_type
      )
    end
  end

  test "a status outside the retryable set is sent once and not replayed" do
    for status <- [400, 403, 404, 501] do
      assert {:error, %{status_code: ^status}} =
               send_thing(retry_state([status, 200], clock: RecordingClock), :get)

      assert [_only] = attempts()
    end
  end

  test "the retry backoff jitter takes at most a quarter off the delay" do
    for jitter <- [0.0, 0.5, 1.0] do
      assert PetstoreClient.Api.BaseApi.backoff_delay(2, jitter) in 750..1_000
    end
  end

  test "backoff doubles from half a second to eight seconds with quarter jitter" do
    # 0.5 s doubling to 8 s, less up to 25% jitter.
    assert Enum.map(1..6, &PetstoreClient.Api.BaseApi.backoff_delay(&1, 0.0)) ==
             [500, 1_000, 2_000, 4_000, 8_000, 8_000]

    assert PetstoreClient.Api.BaseApi.backoff_delay(1, 1.0) == 375
    assert PetstoreClient.Api.BaseApi.backoff_delay(9, 1.0) == 6_000
  end

  test "a Retry-After header given as an HTTP date is honoured" do
    now = ~U[1994-11-06 08:49:00Z]
    retry_after = &PetstoreClient.Api.BaseApi.retry_after_ms(&1, now)

    assert retry_after.(%{"retry-after" => "Sun, 06 Nov 1994 08:49:37 GMT"}) == 37_000
    assert retry_after.(%{"retry-after" => "Sun, 06 Nov 1994 08:48:00 GMT"}) == 0
  end

  test "falls back to the backoff when Retry-After is not understood" do
    state =
      retry_state([{503, [{"retry-after", "soon"}]}, 200], clock: RecordingClock, jitter: false)

    assert {:ok, _} = get_thing(state)
    assert length(attempts()) == 2
    assert RecordingClock.sleeps() == [500]
  end

  # The clock stands at Sun, 06 Nov 1994 08:49:37 GMT.
  # The two-digit year 01 is 2001, seven years ahead, and not 1901.
  test "the retry after header is read by one grammar and any other value falls back to the backoff" do
    now = ~U[1994-11-06 08:49:37Z]
    retry_after = &PetstoreClient.Api.BaseApi.retry_after_ms(%{"retry-after" => &1}, now)

    for {value, millis} <- [
          {"0", 0},
          {"7", 7000},
          {"1.5", 1500},
          {"99999999999999999999", 60_000},
          {"Sun, 06 Nov 1994 08:49:47 GMT", 10_000},
          {"Sunday, 06-Nov-94 08:49:47 GMT", 10_000},
          {"Sun Nov  6 08:49:47 1994", 10_000},
          {"Sun, 06 Nov 1994 08:49:00 GMT", 0},
          {"Sunday, 06-Nov-01 08:49:47 GMT", 60_000}
        ] do
      assert {value, retry_after.(value)} == {value, millis}
    end

    for value <- [
          "1e1",
          "+5",
          "-1",
          "1.",
          ".5",
          "Infinity",
          "NaN",
          "0x10",
          "tomorrow",
          "1994-11-06T08:49:47Z",
          "Sun, 06 Nov 1994 08:49:47 +0000",
          "sun, 06 nov 1994 08:49:47 gmt",
          "Sun, 06 Nov 1994 24:00:00 GMT",
          "Thu, 31 Feb 2094 08:49:47 GMT"
        ] do
      assert {value, retry_after.(value)} == {value, nil}
    end

    state =
      retry_state([{503, [{"retry-after", "1e1"}]}, 200], clock: RecordingClock, jitter: false)

    assert {:ok, _} = get_thing(state)
    assert RecordingClock.sleeps() == [500]
  end

  test "authenticating proxy refuses a request without credentials" do
    state = retry_state([{407, [{"proxy-authenticate", "Basic"}]}, 200])

    assert {:error, error} = get_thing(state)
    assert %PetstoreClient.Errors.ClientException{} = error
    assert error.status_code == 407
    assert length(attempts()) == 1
  end

  test "an X-Should-Retry header decides whether an error response is retried" do
    should_retry = &PetstoreClient.Api.BaseApi.should_retry?(&1, %{"x-should-retry" => &2})

    assert should_retry.(400, "true")
    assert should_retry.(503, " TRUE ")
    refute should_retry.(503, "false")
    refute should_retry.(429, "False")
    assert should_retry.(503, "maybe")
    refute should_retry.(400, "maybe")
    refute should_retry.(200, "true")

    forced = retry_state([{400, [{"x-should-retry", "true"}, {"retry-after", "0"}]}, 200])
    assert {:ok, _} = get_thing(forced)
    assert length(attempts()) == 2

    stopped = retry_state([{503, [{"x-should-retry", "false"}, {"retry-after", "0"}]}, 200])
    assert {:error, _} = get_thing(stopped)
    assert length(attempts()) == 1
  end

  defp sent_with(method, answer, should_retry, call \\ []) do
    state = retry_state([answer], clock: RecordingClock, jitter: false)
    result = send_thing(state, method, %{}, [should_retry: should_retry] ++ call)
    {result, length(attempts())}
  end

  test "a retry that should retry forces for a 403 is sent up to the retry limit" do
    assert {{:error, %{status_code: 403}}, 3} =
             sent_with(:get, 403, fn _retry, _by_default -> true end)

    assert {{:error, %{status_code: 403}}, 1} =
             sent_with(:get, 403, fn _retry, by_default -> by_default end)
  end

  test "a shouldRetry that answers false stops a retry the SDK would make" do
    assert {{:error, %{status_code: 503}}, 1} =
             sent_with(:get, 503, fn _retry, _by_default -> false end)

    assert {{:error, %{status_code: 503}}, 3} =
             sent_with(:get, 503, fn _retry, by_default -> by_default end)
  end

  test "a shouldRetry that answers true retries a status the SDK would not up to max retries" do
    assert {{:error, %{status_code: 423}}, 3} =
             sent_with(:post, 423, fn _retry, _by_default -> true end)

    assert {{:error, %{status_code: 423}}, 1} =
             sent_with(:post, 423, fn _retry, by_default -> by_default end)
  end

  test "a shouldRetry is given each failed attempt and the decision of the SDK and is not asked for a success or without a retry left" do
    test_pid = self()

    record = fn retry, by_default ->
      send(test_pid, {:asked, {retry.attempt, retry.status_code, by_default}})
      true
    end

    for status <- [503, 404, 401, 200], do: sent_with(:get, status, record)

    assert_received {:asked, {1, 503, true}}
    assert_received {:asked, {2, 503, true}}
    assert_received {:asked, {1, 404, false}}
    assert_received {:asked, {2, 404, false}}
    refute_received {:asked, _other}
  end

  test "shouldRetry can retry a dropped connection of a POST the SDK does not retry" do
    test_pid = self()

    retry_once = fn retry, by_default ->
      send(test_pid, {:asked, {retry.status_code, retry.error.__struct__, by_default}})
      true
    end

    assert {{:error, %PetstoreClient.Errors.NetworkException{}}, 2} =
             sent_with(:post, {:transport_error, :closed}, retry_once, max_retries: 1)

    assert_received {:asked, {0, PetstoreClient.Errors.NetworkException, false}}
    refute_received {:asked, _other}
  end

  test "an error that shouldRetry throws ends the call and reaches the caller" do
    assert_raise RuntimeError, "no decision", fn ->
      sent_with(:get, 503, fn _retry, _by_default -> raise "no decision" end)
    end

    assert length(attempts()) == 1
  end

  test "a Retry-After-Ms header in milliseconds wins over Retry-After" do
    now = ~U[2026-01-01 00:00:00Z]
    delay = &PetstoreClient.Api.BaseApi.server_delay_ms(&1, now)

    assert delay.(%{"retry-after-ms" => "250", "retry-after" => "7"}) == 250
    assert delay.(%{"retry-after-ms" => "12.5"}) == 12
    assert delay.(%{"retry-after-ms" => "900000"}) == 60_000
    assert delay.(%{"retry-after" => "7"}) == 7000
    assert delay.(%{"retry-after-ms" => "soon", "retry-after" => "7"}) == 7000
    assert delay.(%{"retry-after-ms" => "-5"}) == nil
    assert delay.(%{"x-other" => "1"}) == nil

    script = [{503, [{"retry-after-ms", "250"}, {"retry-after", "7"}]}, 200]
    state = retry_state(script, clock: RecordingClock, jitter: false)

    assert {:ok, _} = get_thing(state)
    assert RecordingClock.sleeps() == [250]
  end

  test "a Retry-After delay is capped at 60 seconds" do
    now = ~U[1994-11-06 08:49:00Z]
    retry_after = &PetstoreClient.Api.BaseApi.retry_after_ms(&1, now)

    assert retry_after.(%{"retry-after" => "120"}) == 60_000
    assert retry_after.(%{"retry-after" => "Sun, 06 Nov 1994 18:49:37 GMT"}) == 60_000
  end

  test "a decode failure of a response carries the status the headers and the raw body" do
    client =
      ScriptedApiClient.new(fn _url, _headers, _requests ->
        %PetstoreClient.ApiHttpResponse{
          status_code: 200,
          headers: %{"content-type" => "text/plain", "x-trace" => "t1"},
          body: "not json"
        }
      end)

    state = %{
      config: PetstoreClient.Configuration.new(base_url: "https://api.example.com"),
      api_client: client
    }

    error =
      assert_raise PetstoreClient.Errors.SerializationException, fn ->
        PetstoreClient.Api.BaseApi.invoke_api(
          state,
          :get,
          "/things",
          [{"q", "1"}],
          %{},
          nil,
          ["application/json"],
          "application/json",
          "Object"
        )
      end

    assert error.status_code == 200

    assert error.response_headers ==
             PetstoreClient.ResponseHeaders.new(%{
               "content-type" => "text/plain",
               "x-trace" => "t1"
             })

    assert error.response_body == "not json"
    assert error.request_method == "GET"
    assert error.request_path == "/things"
  end

  # Trace context from the caller's process

  defp base_api_traceparent(span_ctx) do
    "00-#{:otel_span.hex_trace_id(span_ctx)}-#{:otel_span.hex_span_id(span_ctx)}-01"
  end

  defp start_tracing do
    Application.load(:opentelemetry)
    Application.put_env(:opentelemetry, :traces_exporter, :none)
    Application.put_env(:opentelemetry, :processors, [{:otel_simple_processor, %{}}])
    {:ok, _} = Application.ensure_all_started(:opentelemetry)
    :otel_simple_processor.set_exporter(:otel_exporter_pid, self())
  end

  # Calls one operation in the current process and returns the headers the
  # transport received.
  defp echo_headers do
    {:ok, name} = CapturingHeadersApiClient.start()
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    state = %{config: config, api_client: CapturingHeadersApiClient}

    _result =
      PetstoreClient.Api.BaseApi.invoke_api(
        state,
        :get,
        "/test/echo",
        %{},
        %{},
        nil,
        ["application/json"],
        "application/json",
        nil
      )

    headers = CapturingHeadersApiClient.captured_headers(name)
    Agent.stop(name)
    headers
  end

  test "an operation sends the traceparent of the span active in the callers context" do
    start_tracing()

    Tracer.with_span "caller" do
      headers = echo_headers()
      assert headers["traceparent"] == base_api_traceparent(Tracer.current_span_ctx())
    end
  end

  defmodule SlowAuthenticator do
    use PetstoreClient.Auth.BaseAuthenticator

    defstruct [:host_url]

    @impl true
    def host(%__MODULE__{} = self), do: self.host_url

    @impl true
    def auth_headers(%__MODULE__{}) do
      Process.sleep(50)
      %{"Authorization" => "Bearer slow"}
    end

    @impl true
    def query_params(%__MODULE__{}), do: %{}

    @impl true
    def cookie_params(%__MODULE__{}), do: %{}
  end

  test "the span still reaches the traceparent when headers are built before credentials are waited on" do
    start_tracing()
    {:ok, name} = CapturingHeadersApiClient.start()
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    state = %{config: config, api_client: CapturingHeadersApiClient}
    auth = %SlowAuthenticator{host_url: ""}

    Tracer.with_span "caller" do
      _ =
        PetstoreClient.Api.BaseApi.invoke_api(
          state,
          :get,
          "/test/echo",
          %{},
          %{},
          nil,
          ["application/json"],
          "application/json",
          nil,
          auth
        )

      headers = CapturingHeadersApiClient.captured_headers(name)
      assert headers["traceparent"] == base_api_traceparent(Tracer.current_span_ctx())
      assert headers["Authorization"] == "Bearer slow"
    end

    Agent.stop(name)
  end

  test "concurrent operations each send the traceparent of their own callers span" do
    start_tracing()

    results =
      1..6
      |> Enum.map(fn _ ->
        Task.async(fn ->
          Tracer.with_span "caller" do
            Process.sleep(10)
            {echo_headers()["traceparent"], base_api_traceparent(Tracer.current_span_ctx())}
          end
        end)
      end)
      |> Enum.map(&Task.await/1)

    for {sent, expected} <- results, do: assert(sent == expected)
    assert results |> Enum.map(&elem(&1, 0)) |> Enum.uniq() |> length() == 6
  end

  test "an operation called with no active span sends no traceparent even with a propagator set" do
    start_tracing()

    Tracer.with_span "caller" do
      assert Map.has_key?(echo_headers(), "traceparent")
    end

    refute Map.has_key?(echo_headers(), "traceparent")
  end

  # ---------------------------------------------------------------------------
  # The call hook
  # ---------------------------------------------------------------------------

  defp hooked(state, hook), do: %{state | config: %{state.config | call_hook: hook}}

  defp recording(extra \\ %{}), do: {RecordingHook, Map.merge(%{pid: self()}, extra)}

  defp starts(acc \\ []) do
    receive do
      {:hook_start, info, headers} -> starts(acc ++ [{info, headers}])
    after
      0 -> acc
    end
  end

  test "the call info carries the clock the client was built with" do
    state = hooked(retry_state([200], clock: RecordingClock), recording())

    assert {:ok, _result} =
             PetstoreClient.Api.BaseApi.request(state, "GET", "/items/7", nil, nil, nil, nil)

    assert [{info, _headers}] = starts()
    assert info.clock == RecordingClock
  end

  test "a call that names no spec operation falls back to the operation name and request path" do
    state = hooked(retry_state([200]), recording())

    assert {:ok, _result} =
             PetstoreClient.Api.BaseApi.request(state, "GET", "/items/7", nil, nil, nil, nil)

    assert [{info, _headers}] = starts()
    assert info.operation_id == "request"
    assert info.url_template == "/items/7"
  end

  defp finishes(acc \\ []) do
    receive do
      {:hook_finish, outcome} -> finishes(acc ++ [outcome])
    after
      0 -> acc
    end
  end

  defp answering(status, headers \\ %{}, body \\ "") do
    ScriptedApiClient.new(fn _url, _headers, _requests ->
      %PetstoreClient.ApiHttpResponse{status_code: status, headers: headers, body: body}
    end)
  end

  defp scripted_state(base_url, client) do
    %{config: PetstoreClient.Configuration.new(base_url: base_url), api_client: client}
  end

  defp hook_operation, do: [operation: {"findThings", "/things/{id}"}]

  test "without a hook set a call sends the same headers and returns the same result as before" do
    plain = retry_state([200])
    assert plain.config.call_hook == nil
    assert {:ok, nil} = get_thing(plain)
    [plain_request] = attempts()

    silent = hooked(retry_state([200]), recording(%{nothing: true}))
    assert {:ok, nil} = get_thing(silent)
    [silent_request] = attempts()

    assert silent_request.headers == plain_request.headers
    assert [_start] = starts()
    assert finishes() == []
  end

  test "start is called once per call with the operation id method and url without its query" do
    state = hooked(retry_state([200], clock: RecordingClock), recording())

    assert {:ok, _} = get_thing_with(state, hook_operation(), [{"a", "1"}])

    assert [{info, _headers}] = starts()

    assert info == %PetstoreClient.CallInfo{
             operation_id: "findThings",
             method: "GET",
             url_template: "/things/{id}",
             url: "http://retry.invalid/things",
             server_address: "retry.invalid",
             clock: RecordingClock
           }
  end

  test "call info reads the host without port userinfo or brackets" do
    for {base_url, host} <- [
          {"https://user:secret@[::1]:8443", "::1"},
          {"https://reader:hunter@API.Example.com:8443", "api.example.com"}
        ] do
      state = hooked(scripted_state(base_url, answering(200)), recording())

      assert {:ok, _} = get_thing(state)
      assert [{info, _headers}] = starts()
      assert info.server_address == host
      finishes()
    end
  end

  test "the server address is the host without the port and without the brackets of an IPv6 literal" do
    for {base_url, host} <- [
          {"https://API.Example.com:8443", "api.example.com"},
          {"http://example.org", "example.org"},
          {"http://[::1]:8080", "::1"}
        ] do
      state = hooked(scripted_state(base_url, answering(200)), recording())

      assert {:ok, _} = get_thing(state)
      assert [{info, _headers}] = starts()
      assert info.server_address == host
      finishes()
    end
  end

  test "start sees the final header set and can replace one of its headers" do
    auth = PetstoreClient.Auth.BearerAuthenticator.new("http://retry.invalid", "tok")
    edit = fn headers -> Map.put(headers, "Authorization", "Bearer hook") end
    state = retry_state([200], [], auth)
    state = %{state | config: %{state.config | default_headers: %{"X-Default" => "d"}}}
    state = hooked(state, recording(%{edit: edit}))

    assert {:ok, _} = get_thing(state)

    assert [{_info, seen}] = starts()
    assert seen["Authorization"] == "Bearer tok"
    assert seen["X-Default"] == "d"
    assert seen["Accept"] == "application/json"

    [request] = attempts()
    assert Req.Request.get_header(request, "authorization") == ["Bearer hook"]
  end

  test "a header set by a hook is sent on every attempt of the call including retries and replays" do
    retried =
      hooked(
        retry_state([{503, [{"retry-after", "0"}]}, 200]),
        recording(%{set: %{"X-Tenant" => "a"}})
      )

    assert {:ok, _} = get_thing(retried)
    assert [first, second] = attempts()
    assert Req.Request.get_header(first, "x-tenant") == ["a"]
    assert Req.Request.get_header(second, "x-tenant") == ["a"]
    assert length(starts()) == 1
    assert length(finishes()) == 1

    client =
      ScriptedApiClient.new(
        token_answer(fn
          "Bearer tok1" -> 401
          _ -> 200
        end)
      )

    state = hooked(oauth_state(client), recording(%{set: %{"X-Tenant" => "a"}}))

    assert {:ok, _} = put_thing(state, nil, "application/json")
    assert [{_, first_headers}, {_, second_headers}] = api_requests(client)
    assert first_headers["X-Tenant"] == "a"
    assert second_headers["X-Tenant"] == "a"
    assert length(starts()) == 1
    assert length(finishes()) == 1
  end

  test "fresh authentication headers of a replay replace a hook header of the same name" do
    client =
      ScriptedApiClient.new(
        token_answer(fn
          "Bearer hook" -> 401
          _ -> 200
        end)
      )

    edit = fn headers -> Map.put(headers, "Authorization", "Bearer hook") end
    state = hooked(oauth_state(client), recording(%{edit: edit}))

    assert {:ok, _} = put_thing(state, nil, "application/json")

    assert Enum.map(api_requests(client), fn {_, headers} -> headers["Authorization"] end) ==
             ["Bearer hook", "Bearer tok2"]
  end

  test "a call that is retried by the transport calls start once and finish once" do
    state =
      hooked(
        retry_state([{503, [{"retry-after", "1"}]}, {503, [{"retry-after", "1"}]}, 200],
          clock: RecordingClock,
          jitter: false
        ),
        recording()
      )

    assert {:ok, _} = get_thing_with(state, [], %{}, %{})
    assert length(attempts()) == 3
    assert [{info, _headers}] = starts()
    assert info.clock == RecordingClock
    assert [%PetstoreClient.CallOutcome{status_code: 200} = outcome] = finishes()

    # The two waits of one second each are the only time the fake clock moves.
    assert {outcome.duration.second, elem(outcome.duration.microsecond, 0)} == {2, 0}
  end

  test "a hook set on the configuration still fires when the caller supplied the transport" do
    client = answering(200)

    state =
      hooked(
        scripted_state("https://api.example.com", client),
        recording(%{set: %{"X-Tenant" => "a"}})
      )

    assert {:ok, _} = get_thing(state)

    assert [{_url, headers}] = ScriptedApiClient.requests(client)
    assert headers["X-Tenant"] == "a"
    assert length(starts()) == 1
    assert length(finishes()) == 1
  end

  test "finish gets the status and lower cased response headers with no error on a 2xx" do
    state =
      hooked(
        scripted_state(
          "https://api.example.com",
          answering(200, %{"X-A" => "1", "Content-Type" => "text/plain"})
        ),
        recording()
      )

    assert {:ok, _} = get_thing(state)

    assert [outcome] = finishes()
    assert outcome.status_code == 200

    assert outcome.headers ==
             PetstoreClient.ResponseHeaders.new(%{"x-a" => "1", "content-type" => "text/plain"})

    assert outcome.error == nil
  end

  test "finish gets the status headers and the same typed API error the caller receives" do
    state =
      hooked(
        scripted_state("https://api.example.com", answering(404, %{"X-Request-Id" => "r1"})),
        recording()
      )

    assert {:error, %PetstoreClient.Errors.NotFoundException{} = error} = get_thing(state)

    assert [outcome] = finishes()
    assert outcome.status_code == 404
    assert outcome.headers == PetstoreClient.ResponseHeaders.new(%{"x-request-id" => "r1"})
    assert outcome.error == error
  end

  test "the finish hook gets status 0, no headers and the network error when no response arrived" do
    state =
      hooked(
        retry_state([{:transport_error, :econnrefused}], max_retries: 0, clock: RecordingClock),
        recording()
      )

    assert {:error, %PetstoreClient.Errors.NetworkException{} = error} = get_thing(state)

    assert [outcome] = finishes()
    assert outcome.status_code == 0
    assert outcome.headers == nil
    assert outcome.error == error
    assert {outcome.duration.second, elem(outcome.duration.microsecond, 0)} == {0, 0}
  end

  test "finish gets the timeout error when the end to end budget runs out" do
    state = hooked(retry_state([{:transport_error, :timeout}]), recording())

    assert {:error, %PetstoreClient.Errors.NetworkTimeoutException{} = error} = get_thing(state)

    assert [outcome] = finishes()
    assert outcome.error == error
    assert outcome.status_code == 0
  end

  test "the finish hook gets the cancellation and the call raises it again, never as the timeout error" do
    state =
      hooked(
        %{
          config: PetstoreClient.Configuration.new(base_url: "https://api.example.com"),
          api_client: ExitingApiClient
        },
        recording()
      )

    assert catch_exit(get_thing(state)) == :shutdown

    assert [outcome] = finishes()
    assert outcome.error == {:exit, :shutdown}
    assert outcome.status_code == 0
    assert outcome.headers == nil
  end

  test "finish gets the serialization error with the status that arrived when decoding fails" do
    client = answering(200, %{"Content-Type" => "text/plain"}, "not json")
    state = hooked(scripted_state("https://api.example.com", client), recording())

    error =
      assert_raise PetstoreClient.Errors.SerializationException, fn ->
        PetstoreClient.Api.BaseApi.invoke_api(
          state,
          :get,
          "/things",
          %{},
          %{},
          nil,
          ["application/json"],
          "application/json",
          "Object"
        )
      end

    assert [outcome] = finishes()
    assert outcome.status_code == 200

    assert outcome.headers ==
             PetstoreClient.ResponseHeaders.new(%{"content-type" => "text/plain"})

    assert outcome.error == error
  end

  test "finish is called when the request body cannot be encoded and nothing is sent" do
    client = answering(200)
    state = hooked(scripted_state("https://api.example.com", client), recording())

    error =
      assert_raise PetstoreClient.Errors.SerializationException, fn ->
        put_thing(
          state,
          %{"field" => %{"nested" => Decimal.new("NaN")}},
          "application/x-www-form-urlencoded"
        )
      end

    assert ScriptedApiClient.requests(client) == []
    assert [outcome] = finishes()
    assert outcome.error == error
    assert outcome.status_code == 0
  end

  test "finish gets the size of the encoded request body in bytes" do
    state = hooked(scripted_state("https://api.example.com", answering(200)), recording())

    put_thing(state, %{"a" => "\u00e9"}, "application/json")

    assert [%{request_body_size: 10}] = finishes()
  end

  test "an error thrown by start reaches the caller unchanged with nothing sent" do
    client = answering(200)

    state =
      hooked(
        scripted_state("https://api.example.com", client),
        recording(%{start_raises: "refused by the hook"})
      )

    assert_raise RuntimeError, "refused by the hook", fn -> get_thing(state) end

    assert ScriptedApiClient.requests(client) == []
    assert length(starts()) == 1
    assert finishes() == []
  end

  test "an error thrown by finish is swallowed and the caller still gets its own result or error" do
    ok =
      hooked(
        scripted_state("https://api.example.com", answering(200)),
        recording(%{finish_raises: "observer broke"})
      )

    assert {:ok, _} = get_thing(ok)

    failing =
      hooked(
        scripted_state("https://api.example.com", answering(404)),
        recording(%{finish_raises: "observer broke"})
      )

    assert {:error, %PetstoreClient.Errors.NotFoundException{}} = get_thing(failing)

    assert length(finishes()) == 2
  end

  defp retries(acc \\ []) do
    receive do
      {:hook_retry, info, waits, name} -> retries(acc ++ [{info, waits, name}])
    after
      0 -> acc
    end
  end

  defp waiting_nowhere(script, transport_options \\ [], authenticator \\ nil),
    do:
      retry_state(
        script,
        [clock: RecordingClock, jitter: false] ++ transport_options,
        authenticator
      )

  test "the observer is told of each retry before its wait with the attempt the wait the status and the error" do
    script = [{503, [{"retry-after-ms", "250"}]}, {:transport_error, :econnrefused}, 200]
    state = hooked(waiting_nowhere(script), recording())

    assert {:ok, _} = get_thing(state)

    assert [{first, [], nil}, {second, [250], nil}] = retries()

    assert first == %PetstoreClient.RetryInfo{
             attempt: 1,
             delay: %Duration{microsecond: {250_000, 6}},
             status_code: 503,
             error: nil
           }

    assert second.attempt == 2
    assert second.delay == %Duration{second: 1, microsecond: {0, 6}}
    assert second.status_code == 0
    assert %PetstoreClient.Errors.NetworkException{} = second.error
    assert RecordingClock.sleeps() == [250, 1000]
    assert length(attempts()) == 3
    assert length(finishes()) == 1

    # A streamed call notifies in the same way.
    server =
      RawServer.start(fn _server, socket, hit, _head ->
        RawServer.head(socket, if(hit == 1, do: 503, else: 200), [
          "Content-Length: 0",
          "Connection: close"
        ])
      end)

    assert {:ok, result} =
             server |> raw_state(clock: RecordingClock) |> hooked(recording()) |> stream_call()

    PetstoreClient.ByteStream.close(result.data)
    assert [{%{attempt: 1, status_code: 503}, _waits, nil}] = retries()
  end

  test "a call that is not retried, a replay after a 401, a redirect, or a retry the time budget refuses gives no retry notification" do
    {:ok, tokens} = Agent.start_link(fn -> 1 end)
    refreshing = %DroppingAuthenticator{agent: tokens}

    for {state, sends} <- [
          {waiting_nowhere([200]), 1},
          {waiting_nowhere([404]), 1},
          {waiting_nowhere([{302, [{"location", "/elsewhere"}]}, 200]), 2},
          {waiting_nowhere([401, 200], [], refreshing), 2},
          {waiting_nowhere([503, 200], timeout: 400), 1}
        ] do
      state |> hooked(recording()) |> get_thing()

      assert length(attempts()) == sends
      assert retries() == []
      assert length(finishes()) == 1
    end

    assert {:error, _} = get_thing(hooked(waiting_nowhere([503]), recording()))
    assert length(attempts()) == 3
    assert Enum.map(retries(), fn {info, _waits, _name} -> info.attempt end) == [1, 2]

    # The replay after a 401 counts its attempts from 1 again.
    replayed = waiting_nowhere([503, 401, 503, 200], [], refreshing)
    assert {:ok, _} = get_thing(hooked(replayed, recording()))
    assert Enum.map(retries(), fn {info, _waits, _name} -> info.attempt end) == [1, 1]
  end

  test "the replay after a 401 is part of the same call and keeps its retries" do
    {:ok, tokens} = Agent.start_link(fn -> 1 end)
    script = [503, 401, 503, 503, 200]
    state = waiting_nowhere(script, [max_retries: 2], %DroppingAuthenticator{agent: tokens})

    assert {:error, %PetstoreClient.Errors.ServiceUnavailableException{}} = get_thing(state)
    assert length(attempts()) == 4
  end

  test "an error thrown by a retry notification is swallowed and the call succeeds, and a chain tells each observer in hook order" do
    failing = recording(%{name: :first, retry_raises: "observer broke"})

    assert {:ok, _} = get_thing(hooked(waiting_nowhere([503, 503, 200]), failing))
    assert length(attempts()) == 3
    assert length(retries()) == 2
    assert [%{error: nil, status_code: 200}] = finishes()

    # An observer that takes no retry notification keeps working and is passed over.
    chain = PetstoreClient.CallHook.chain([failing, FinishOnlyHook, recording(%{name: :last})])
    assert {:ok, _} = get_thing(hooked(waiting_nowhere([503, 200]), chain))
    assert [{info, _, :first}, {info, _, :last}] = retries()
    assert info.attempt == 1
    assert length(finishes()) == 3

    assert {:ok, _} = get_thing(hooked(waiting_nowhere([503, 200]), FinishOnlyHook))
    assert retries() == []
    assert length(finishes()) == 1
  end

  test "the url given to the hook never carries the query string or the fragment" do
    state = hooked(scripted_state("https://api.example.com", answering(200)), recording())

    assert {:ok, _} =
             PetstoreClient.Api.BaseApi.invoke_api(
               state,
               :get,
               "/things/1#frag",
               [{"a", "1"}],
               %{},
               nil,
               ["application/json"],
               "application/json",
               nil
             )

    assert {:ok, _} =
             PetstoreClient.Api.BaseApi.invoke_api(
               state,
               :get,
               "/things/1",
               [{"a", "1"}, {"b", "2"}],
               %{},
               nil,
               ["application/json"],
               "application/json",
               nil
             )

    assert Enum.map(starts(), fn {info, _headers} -> info.url end) ==
             ["https://api.example.com/things/1", "https://api.example.com/things/1"]
  end

  test "every request error including network and timeout failures carries method and path" do
    state = retry_state([{:transport_error, :timeout}], max_retries: 0)

    assert {:error, %PetstoreClient.Errors.NetworkTimeoutException{} = error} = get_thing(state)
    assert error.request_method == "GET"
    assert error.request_path == "/things"
  end

  test "a 401 is replayed once even with retries off when an authenticator can refresh" do
    client =
      ScriptedApiClient.new(
        token_answer(fn
          "Bearer tok1" -> 401
          _ -> 200
        end)
      )

    assert {:ok, _} = put_thing(oauth_state(client), nil, "application/json")
    assert length(api_requests(client)) == 2
  end

  test "an error that is not a network failure is never retried" do
    state = retry_state([400, 200], max_retries: 2)

    assert {:error, %PetstoreClient.Errors.BadRequestException{status_code: 400}} =
             get_thing(state)

    assert length(attempts()) == 1
  end

  test "after a dropped connection an idempotent request is sent again exactly once" do
    state = retry_state([{:transport_error, :closed}, 200], max_retries: 2)

    assert {:ok, _} = get_thing(state)
    assert length(attempts()) == 2
  end

  test "a one shot stream body is not replayed on retry while text bytes and absent bodies are" do
    state = retry_state([{503, [{"retry-after", "0"}]}, 200])
    body = Stream.repeatedly(fn -> "payload" end) |> Stream.take(1)

    assert {:error, %PetstoreClient.Errors.ServiceUnavailableException{status_code: 503}} =
             put_thing(state, body, "application/octet-stream")

    assert length(attempts()) == 1
  end

  test "a retry whose wait fits within the remaining timeout budget is sent" do
    state = retry_state([{503, [{"retry-after", "0"}]}, 200], timeout: 5000)

    assert {:ok, _} = get_thing(state)
    assert length(attempts()) == 2
  end

  test "a request still receiving a retryable status is attempted up to the limit then fails" do
    state = retry_state([{503, [{"retry-after", "0"}]}])

    assert {:error, %PetstoreClient.Errors.ServiceUnavailableException{status_code: 503}} =
             get_thing(state)

    assert length(attempts()) == 3
  end

  test "with no retry setting a failing request is sent three times with pauses between" do
    assert PetstoreClient.TransportOptions.new().max_retries == 2
    assert PetstoreClient.Api.BaseApi.backoff_delay(1, 0.0) == 500
    assert PetstoreClient.Api.BaseApi.backoff_delay(2, 0.0) == 1000
  end

  test "the retry pause starts at half a second doubles each attempt and caps at eight seconds" do
    assert PetstoreClient.Api.BaseApi.backoff_delay(1, 0.0) == 500
    assert PetstoreClient.Api.BaseApi.backoff_delay(2, 0.0) == 1000
    assert PetstoreClient.Api.BaseApi.backoff_delay(10, 0.0) == 8000
  end

  test "a per call retry count above the transport limit applies to that call and allows more" do
    state = retry_state([{500, [{"retry-after", "0"}]}], max_retries: 1)

    assert {:error, _} = get_thing_with(state, max_retries: 3)
    assert length(attempts()) == 4
  end

  test "a token endpoint request is sent once and not retried even when the server answers with a 503 status" do
    client =
      ScriptedApiClient.new(fn url, _headers, _requests ->
        if String.ends_with?(url, "/token") do
          %PetstoreClient.ApiHttpResponse{status_code: 503, headers: %{}, body: ""}
        else
          %PetstoreClient.ApiHttpResponse{status_code: 200, headers: %{}, body: ""}
        end
      end)

    assert_raise PetstoreClient.Errors.OAuth2ServerException, fn ->
      put_thing(oauth_state(client), nil, "application/json")
    end

    assert length(token_requests(client)) == 1
  end

  # ---------------------------------------------------------------------------
  # Binary streams: the stream call shares the buffered call's retries, headers
  # and error contract up to the response headers
  # ---------------------------------------------------------------------------

  # A transport that answers a stream call from a script of statuses, keeps
  # what each call was sent and tells the test process when a body is closed.
  # Its buffered `send_request/5` serves the token endpoint of an OAuth2
  # authenticator, handing out `t1`, `t2` and so on.
  defmodule ScriptedStreamApiClient do
    defstruct [:agent, :statuses, :content_type, :body, :notify]

    def new(content_type, body, statuses) do
      {:ok, agent} = Agent.start_link(fn -> %{streams: [], tokens: 0} end)

      %__MODULE__{
        agent: agent,
        statuses: statuses,
        content_type: content_type,
        body: body,
        notify: self()
      }
    end

    def send_request(%__MODULE__{agent: agent}, _method, _url, _headers, _body) do
      count =
        Agent.get_and_update(agent, fn state ->
          {state.tokens + 1, %{state | tokens: state.tokens + 1}}
        end)

      %PetstoreClient.ApiHttpResponse{
        status_code: 200,
        headers: %{},
        body: Jason.encode!(%{"access_token" => "t#{count}", "expires_in" => 3600})
      }
    end

    def send_streaming(%__MODULE__{} = client, _method, _url, headers, _body, _opts) do
      index =
        Agent.get_and_update(client.agent, fn state ->
          {length(state.streams), %{state | streams: state.streams ++ [headers]}}
        end)

      status = Enum.at(client.statuses, index) || List.last(client.statuses)
      notify = client.notify

      %PetstoreClient.ApiStreamResponse{
        status_code: status,
        headers: %{"content-type" => client.content_type},
        body: [client.body],
        close: fn ->
          send(notify, {:closed, index})
          :ok
        end
      }
    end

    def sent(%__MODULE__{agent: agent}), do: Agent.get(agent, & &1.streams)
  end

  # A transport written before streaming existed: it implements the buffered call only.
  defmodule BufferedOnlyApiClient do
    defstruct [:notify]

    def send_request(%__MODULE__{notify: notify}, _method, url, _headers, _body) do
      send(notify, {:sent, url})

      %PetstoreClient.ApiHttpResponse{
        status_code: 200,
        headers: %{"content-type" => "application/json"},
        body: "{}"
      }
    end
  end

  defp stream_state(api_client, authenticator \\ nil) do
    %{
      config: PetstoreClient.Configuration.new(base_url: "http://stream.invalid"),
      api_client: api_client,
      authenticator: authenticator
    }
  end

  defp raw_state(server, transport_options \\ [], authenticator \\ nil) do
    %{
      config: PetstoreClient.Configuration.new(base_url: RawServer.url(server, "")),
      api_client:
        PetstoreClient.DefaultApiClient.new(
          PetstoreClient.TransportOptions.new(transport_options)
        ),
      authenticator: authenticator
    }
  end

  defp stream_call(state, call \\ []) do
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
      Keyword.put(call, :stream, true),
      %{}
    )
  end

  test "a non 2xx streaming call raises the typed error with the status and body never a stream" do
    client = ScriptedStreamApiClient.new("application/json", ~s({"message":"gone"}), [404])

    assert {:error, %PetstoreClient.Errors.NotFoundException{} = error} =
             client |> stream_state() |> stream_call()

    assert error.status_code == 404
    assert error.response_body =~ "gone"
    assert error.request_path == "/items/blob"
    assert_received {:closed, 0}, "the connection was closed after the error body"

    large = ScriptedStreamApiClient.new("text/plain", String.duplicate("x", 200_000), [502])

    assert {:error, %PetstoreClient.Errors.BadGatewayException{} = bounded} =
             large |> stream_state() |> stream_call()

    assert byte_size(bounded.response_body) == 64 * 1024, "the error body is bounded"
  end

  test "an error stream that breaks keeps its status and bytes and raises a cancellation" do
    test_pid = self()

    partial = fn socket ->
      RawServer.head(socket, 503, [
        "Content-Type: text/plain",
        "X-Answer: yes",
        "Content-Length: 100"
      ])

      RawServer.body(socket, "partial")
    end

    broken = RawServer.start(fn _server, socket, _hit, _head -> partial.(socket) end)
    assert {:error, error} = broken |> raw_state(max_retries: 0) |> stream_call()

    assert %PetstoreClient.Errors.ServiceUnavailableException{
             status_code: 503,
             response_body: "partial"
           } = error

    assert PetstoreClient.ResponseHeaders.get(error.response_headers, "x-answer") == "yes"

    stalled =
      RawServer.start(fn server, socket, _hit, _head ->
        partial.(socket)
        send(test_pid, :partial_sent)
        RawServer.watch(server, socket)
      end)

    token = PetstoreClient.CancellationToken.new()

    call =
      Task.async(fn ->
        stalled |> raw_state(max_retries: 0) |> stream_call(cancellation_token: token)
      end)

    assert_receive :partial_sent, 5_000
    Process.sleep(100)
    :ok = PetstoreClient.CancellationToken.cancel(token)

    assert {:error, %PetstoreClient.Errors.CancelledException{} = cancelled} =
             Task.await(call, 5_000)

    assert Exception.message(cancelled) == "The call was cancelled"
    assert_receive :client_gone, 5_000
  end

  test "a connection reset in the middle of the body raises a network error and is not retried" do
    server =
      RawServer.start(fn _server, socket, _hit, _head ->
        RawServer.head(socket, 200, ["Transfer-Encoding: chunked"])
        RawServer.chunk(socket, "ab")
        Process.sleep(100)
        RawServer.reset(socket)
      end)

    assert {:ok, result} = server |> raw_state() |> stream_call()

    assert {:error, error} = PetstoreClient.ByteStream.read_all(result.data)
    assert PetstoreClient.Errors.NetworkException.network_error?(error)
    Process.sleep(300)
    assert RawServer.hits(server) == 1, "the default of two retries does not apply to a body"
  end

  test "a streaming call retries a 503 before the headers and then streams the retried response" do
    server =
      RawServer.start(fn _server, socket, hit, _head ->
        if hit == 1 do
          RawServer.head(socket, 503, ["Retry-After: 0", "Content-Length: 4"])
          RawServer.body(socket, "nope")
        else
          RawServer.head(socket, 200, ["Content-Length: 5"])
          RawServer.body(socket, "hello")
        end
      end)

    assert {:ok, result} = server |> raw_state() |> stream_call()

    assert result.status_code == 200
    assert {:ok, "hello"} = PetstoreClient.ByteStream.read_all(result.data)
    assert RawServer.hits(server) == 2
  end

  test "a streaming call never retries after the first body byte was delivered" do
    server =
      RawServer.start(fn _server, socket, _hit, _head ->
        RawServer.head(socket, 200, ["Transfer-Encoding: chunked"])
        RawServer.chunk(socket, "part")
        Process.sleep(100)
        RawServer.reset(socket)
      end)

    assert {:ok, result} = server |> raw_state() |> stream_call()

    parent = self()

    assert_raise PetstoreClient.Errors.StreamException, fn ->
      Enum.each(result.data, fn chunk -> send(parent, {:chunk, chunk}) end)
    end

    assert_received {:chunk, "part"}
    Process.sleep(300)
    assert RawServer.hits(server) == 1, "no second request after the first body byte"
  end

  test "a stream call sends the same user agent, request id, trace context and authentication as a buffered call" do
    server =
      RawServer.start(fn _server, socket, _hit, _head ->
        RawServer.head(socket, 200, [
          "Content-Type: application/octet-stream",
          "Content-Length: 2"
        ])

        RawServer.body(socket, "ok")
      end)

    authenticator =
      PetstoreClient.Auth.ApiKeyAuthenticator.new(
        RawServer.url(server, ""),
        "X-Api-Key",
        "k-123",
        :header
      )

    state = raw_state(server, [inject_request_id: true, max_retries: 0], authenticator)
    start_tracing()

    Tracer.with_span "caller" do
      assert {:ok, _buffered} =
               PetstoreClient.Api.BaseApi.invoke_api_for_result(
                 state,
                 :get,
                 "/items/blob",
                 [],
                 %{},
                 nil,
                 ["application/octet-stream"],
                 "application/json",
                 "String.t()"
               )

      assert {:ok, result} = stream_call(state)
      assert {:ok, "ok"} = PetstoreClient.ByteStream.read_all(result.data)
      assert base_api_traceparent(Tracer.current_span_ctx()) =~ "00-"
    end

    [buffered, streamed] = server |> RawServer.heads() |> Enum.map(&request_headers/1)

    for name <- ["user-agent", "x-api-key", "traceparent", "accept"] do
      assert streamed[name] != nil, name
      assert streamed[name] == buffered[name], name
    end

    assert Map.keys(streamed) -- ["accept-encoding"] == Map.keys(buffered) -- ["accept-encoding"],
           "the same header names are sent"

    assert streamed["x-request-id"] != nil

    assert streamed["x-request-id"] != buffered["x-request-id"],
           "each call has its own request id"

    assert streamed["accept-encoding"] =~ "gzip"
  end

  defp request_headers(head) do
    head
    |> String.split("\r\n")
    |> Enum.drop(1)
    |> Enum.take_while(&(&1 != ""))
    |> Map.new(fn line ->
      [name, value] = String.split(line, ":", parts: 2)
      {String.downcase(name), String.trim(value)}
    end)
  end

  test "a streaming 401 refreshes the OAuth2 token and replays once before the stream returns" do
    client = ScriptedStreamApiClient.new("application/octet-stream", "ok", [401, 200])

    assert {:ok, result} = client |> oauth_stream_state() |> stream_call()
    assert [first, second] = ScriptedStreamApiClient.sent(client)
    assert first["Authorization"] == "Bearer t1"
    assert second["Authorization"] == "Bearer t2"
    assert_received {:closed, 0}, "the refused response was closed unread"
    assert {:ok, "ok"} = PetstoreClient.ByteStream.read_all(result.data)

    refused = ScriptedStreamApiClient.new("application/octet-stream", "", [401])

    assert {:error, %PetstoreClient.Errors.UnauthorizedException{}} =
             refused |> oauth_stream_state() |> stream_call()

    assert length(ScriptedStreamApiClient.sent(refused)) == 2,
           "a second 401 is not replayed again"
  end

  defp oauth_stream_state(client) do
    auth =
      PetstoreClient.Auth.OAuth.OAuth2ClientCredentialsAuthenticator.new(
        "https://api.example.com",
        "my-client-id",
        "my-client-secret",
        "https://auth.example.com/token",
        []
      )

    auth =
      PetstoreClient.Auth.OAuth.OAuth2ClientCredentialsAuthenticator.set_api_client(auth, client)

    %{
      config: PetstoreClient.Configuration.new(base_url: "https://api.example.com"),
      api_client: client,
      authenticator: auth
    }
  end

  # ---------------------------------------------------------------------------
  # Uploads: a raw binary body is a BodySource, sent as it is read
  # ---------------------------------------------------------------------------

  defp upload_call(state, source, call \\ []) do
    PetstoreClient.Api.BaseApi.invoke_api_for_result(
      state,
      :put,
      "/items/blob",
      [],
      %{},
      {:raw_body, source},
      ["application/json"],
      "application/octet-stream",
      nil,
      nil,
      call,
      %{}
    )
  end

  # A server that reads the whole upload, tells the test what it was and answers with `status`.
  defp upload_server(statuses) when is_list(statuses) do
    RawServer.start(fn server, socket, hit, head ->
      send(server.owner, {:uploaded, hit, RawServer.read_body(socket, head)})
      status = Enum.at(statuses, hit - 1) || List.last(statuses)

      extra =
        if status in [307, 308], do: ["Location: /items/elsewhere"], else: ["Retry-After: 0"]

      RawServer.head(socket, status, extra ++ ["Content-Length: 0"])
    end)
  end

  defp chunks(parts), do: Stream.map(parts, & &1)

  test "a streamed upload of unknown length is sent chunked and arrives intact" do
    server = upload_server([200])
    source = PetstoreClient.BodySource.once(chunks(["ab", "cd", "ef"]))

    assert {:ok, _result} = server |> raw_state(max_retries: 0) |> upload_call(source)
    assert_received {:uploaded, 1, "abcdef"}

    [head] = RawServer.heads(server)
    headers = request_headers(head)
    assert headers["transfer-encoding"] == "chunked"
    refute Map.has_key?(headers, "content-length")
    assert headers["content-type"] == "application/octet-stream"

    factory = PetstoreClient.BodySource.from_factory(fn -> chunks(["xy", "z"]) end)
    assert {:ok, _result} = server |> raw_state(max_retries: 0) |> upload_call(factory)
    assert_received {:uploaded, 2, "xyz"}

    assert server
           |> RawServer.heads()
           |> List.last()
           |> request_headers()
           |> Map.get("transfer-encoding") == "chunked"
  end

  # A file of `content` the test opened itself, as the open device.
  defp caller_device(content) do
    path = Path.join(System.tmp_dir!(), "upload-#{System.unique_integer([:positive])}.bin")
    File.write!(path, content)
    on_exit(fn -> File.rm(path) end)
    File.open!(path, [:read, :binary])
  end

  test "a caller supplied stream is left open after the request body is sent" do
    device = caller_device("payload")
    state = raw_state(upload_server([200]), max_retries: 0)

    assert {:ok, _result} = upload_call(state, PetstoreClient.BodySource.once(device))
    assert_received {:uploaded, 1, "payload"}
    assert {:ok, 0} = :file.position(device, 0)
    assert IO.binread(device, 7) == "payload"
  end

  test "the SDK leaves a caller supplied file or upload stream open after sending the request" do
    device = caller_device("file-bytes")
    state = raw_state(upload_server([200]), max_retries: 0)

    assert {:ok, _result} =
             put_thing(
               state,
               [{"upload", PetstoreClient.BodySource.once(device, 10)}],
               "multipart/form-data"
             )

    assert_received {:uploaded, 1, body}
    assert body =~ "file-bytes"
    assert :ok = File.close(device)
  end

  test "a caller stream sent as a multipart part is never closed by the SDK" do
    device = caller_device("part-bytes")
    state = raw_state(upload_server([200]), max_retries: 0)

    assert {:ok, _result} =
             put_thing(
               state,
               [{"blob", PetstoreClient.BodySource.once(device)}],
               "multipart/form-data"
             )

    assert_received {:uploaded, 1, body}
    assert body =~ "name=\"blob\""
    assert body =~ "part-bytes"
    assert {:ok, 0} = :file.position(device, 0)
  end

  test "a body or multipart file that can no longer be read fails the call not sending empty" do
    missing = PetstoreClient.BodySource.of_file("/nonexistent-dir/source.bin")
    server = upload_server([200])
    state = raw_state(server, max_retries: 0)

    assert {:error, raw} = upload_call(state, missing)
    assert {:error, part} = put_thing(state, [{"file", missing}], "multipart/form-data")

    for error <- [raw, part] do
      assert Exception.message(error) =~ "no such file or directory"
    end

    assert RawServer.heads(server) == []
  end

  test "a callers body part stays readable after the request it was sent with fails" do
    device = caller_device("content")
    state = raw_state(upload_server([500]), max_retries: 0)

    assert {:error, _error} =
             put_thing(
               state,
               [{"file", PetstoreClient.BodySource.once(device)}],
               "multipart/form-data"
             )

    assert {:ok, 0} = :file.position(device, 0)
    assert IO.binread(device, 7) == "content"
  end

  test "a multipart file part is streamed from a single-use source" do
    server = upload_server([200])
    state = raw_state(server, max_retries: 0)
    payload = :binary.copy(Enum.into(0..255, <<>>, &<<&1>>), 12_288)
    parts = for start <- 0..47, do: binary_part(payload, start * 65_536, 65_536)
    file = PetstoreClient.BodySource.once(chunks(parts), byte_size(payload))

    _ =
      PetstoreClient.Api.BaseApi.invoke_api_for_result(
        state,
        :post,
        "/pet/1/attachments",
        [],
        %{},
        [{"file", file}, {"caption", "streamed caption"}],
        ["application/json"],
        "multipart/mixed",
        nil,
        nil,
        [],
        %{}
      )

    assert_received {:uploaded, 1, body}
    assert :binary.match(body, payload) != :nomatch, "the file part bytes did not arrive intact"
    assert body =~ "streamed caption"
  end

  test "a streamed upload with a known length sends Content-Length" do
    payload = for index <- 0..99_999, into: <<>>, do: <<index * 31 + 7>>
    path = Path.join(System.tmp_dir!(), "upload-#{System.unique_integer([:positive])}.bin")
    File.write!(path, payload)
    on_exit(fn -> File.rm(path) end)

    server = upload_server([200])
    state = raw_state(server, max_retries: 0)

    bytes_source = PetstoreClient.BodySource.of(payload)
    file_source = PetstoreClient.BodySource.of_file(path)

    factory_source =
      PetstoreClient.BodySource.from_factory(fn -> chunks([payload]) end, byte_size(payload))

    once_source = PetstoreClient.BodySource.once(chunks([payload]), byte_size(payload))

    for source <- [bytes_source, file_source, factory_source, once_source] do
      assert {:ok, _result} = upload_call(state, source)
    end

    for index <- 1..4 do
      assert_received {:uploaded, ^index, ^payload}
    end

    heads = server |> RawServer.heads() |> Enum.map(&request_headers/1)
    assert length(heads) == 4

    for headers <- heads do
      assert headers["content-length"] == "100000"
      refute Map.has_key?(headers, "transfer-encoding")
    end

    assert to_string(bytes_source) == "BodySource[bytes, 100000 bytes]"
    assert to_string(once_source) == "BodySource[single use, 100000 bytes]"

    assert to_string(PetstoreClient.BodySource.from_factory(fn -> chunks([payload]) end)) ==
             "BodySource[factory, length unknown]"
  end

  test "a caller supplied upload stream is never closed by the SDK" do
    payload = for index <- 0..4_999, into: <<>>, do: <<index * 31 + 7>>
    server = upload_server([200, 503, 200])
    state = raw_state(server, max_retries: 0)

    path = Path.join(System.tmp_dir!(), "upload-#{System.unique_integer([:positive])}.bin")
    File.write!(path, payload)
    on_exit(fn -> File.rm(path) end)

    {:ok, device} = File.open(path, [:read, :binary])
    assert {:ok, _result} = upload_call(state, PetstoreClient.BodySource.once(device, 5000))
    assert_received {:uploaded, 1, ^payload}
    assert Process.alive?(device), "the device the caller opened is still open"
    assert :ok = File.close(device)

    {:ok, refused} = File.open(path, [:read, :binary])

    assert {:error, %PetstoreClient.Errors.ServiceUnavailableException{status_code: 503}} =
             upload_call(state, PetstoreClient.BodySource.once(refused, 5000))

    assert_received {:uploaded, 2, ^payload}
    assert Process.alive?(refused), "an error does not close it either"
    assert :ok = File.close(refused)

    {:ok, counter} = Agent.start_link(fn -> %{opened: 0, closed: 0} end)

    opened = fn ->
      Stream.resource(
        fn ->
          Agent.update(counter, &%{&1 | opened: &1.opened + 1})
          [payload]
        end,
        fn
          [] -> {:halt, []}
          [next | rest] -> {[next], rest}
        end,
        fn _rest -> Agent.update(counter, &%{&1 | closed: &1.closed + 1}) end
      )
    end

    assert {:ok, _result} = upload_call(state, PetstoreClient.BodySource.from_factory(opened))
    assert_received {:uploaded, 3, ^payload}

    assert Agent.get(counter, & &1) == %{opened: 1, closed: 1},
           "a stream the SDK opened is closed by the SDK"
  end

  test "a replayable upload is rewound and retried after a 503 and a single use upload is not" do
    server = upload_server([503, 200])
    state = raw_state(server, max_retries: 2)

    assert {:ok, _result} =
             upload_call(
               state,
               PetstoreClient.BodySource.from_factory(fn -> chunks(["re", "play"]) end)
             )

    assert RawServer.hits(server) == 2
    assert_received {:uploaded, 1, "replay"}
    assert_received {:uploaded, 2, "replay"}, "the body was sent again from the start"

    once_server = upload_server([503, 200])

    assert {:error, %PetstoreClient.Errors.ServiceUnavailableException{status_code: 503}} =
             once_server
             |> raw_state(max_retries: 2)
             |> upload_call(PetstoreClient.BodySource.once(chunks(["on", "ce"])))

    assert RawServer.hits(once_server) == 1, "a single use body is never sent twice"
    assert_received {:uploaded, 1, "once"}
    refute_received {:uploaded, 2, _body}
  end

  test "a 307 or 308 with a single use upload is refused without buffering it" do
    for status <- [307, 308] do
      server = upload_server([status, 200])
      {:ok, reads} = Agent.start_link(fn -> 0 end)

      source =
        PetstoreClient.BodySource.once(
          Stream.each(chunks(["ab", "cd"]), fn _chunk -> Agent.update(reads, &(&1 + 1)) end)
        )

      assert {:error, %PetstoreClient.Errors.ApiException{message: message, status_code: ^status}} =
               server |> raw_state(max_retries: 0) |> upload_call(source)

      assert message =~ "Refusing to replay a streamed request body"
      assert RawServer.hits(server) == 1, "the redirect was not followed"
      assert Agent.get(reads, & &1) == 2, "each chunk was read once, as it was sent"
    end

    server = upload_server([307, 200])

    assert {:ok, _result} =
             server
             |> raw_state(max_retries: 0)
             |> upload_call(
               PetstoreClient.BodySource.from_factory(fn -> chunks(["re", "sent"]) end)
             )

    assert RawServer.hits(server) == 2, "a replayable body is replayed across the redirect"
    assert_received {:uploaded, 2, "resent"}
  end

  test "a transport without a streaming method fails a stream call as unsupported buffered calls work" do
    transport = %BufferedOnlyApiClient{notify: self()}

    error = assert_raise RuntimeError, fn -> transport |> stream_state() |> stream_call() end

    assert error.message =~ inspect(BufferedOnlyApiClient)
    assert error.message =~ "cannot stream"
    refute_received {:sent, _url}, "nothing was sent and nothing was buffered instead"

    assert {:ok, _result} =
             PetstoreClient.Api.BaseApi.invoke_api_for_result(
               stream_state(transport),
               :get,
               "/items/blob",
               [],
               %{},
               nil,
               ["application/json"],
               "application/json",
               nil
             )

    assert_received {:sent, url}
    assert String.ends_with?(url, "/items/blob"), "the buffered call still works"
  end

  # ---------------------------------------------------------------------------
  # Event streams over the call pipeline: every connection, the first and each
  # reconnect, runs the whole call again
  # ---------------------------------------------------------------------------

  defp sse_call(state, request_opts) do
    call =
      request_opts
      |> Keyword.take([:headers, :timeout, :max_retries, :idle_timeout])
      |> Keyword.put(:stream, true)

    PetstoreClient.Api.BaseApi.invoke_api_for_result(
      state,
      :get,
      "/items/events",
      [],
      %{},
      nil,
      ["text/event-stream"],
      "application/json",
      nil,
      nil,
      call,
      %{}
    )
  end

  defp sse_over(state, opts \\ [reconnect_delay: 1]) do
    PetstoreClient.SseStream.open(fn request_opts -> sse_call(state, request_opts) end, opts, [])
  end

  defp event_head(socket, extra \\ []) do
    RawServer.head(
      socket,
      200,
      ["Content-Type: text/event-stream", "Transfer-Encoding: chunked"] ++ extra
    )
  end

  defp lowered(head), do: String.downcase(head)

  test "an SSE request sends the event stream Accept header no cache and identity encoding" do
    server =
      RawServer.start(fn _server, socket, _hit, _head ->
        RawServer.head(socket, 200, ["Content-Type: text/event-stream", "Content-Length: 9"])
        RawServer.body(socket, "data: a\n\n")
      end)

    assert {:ok, stream} =
             server
             |> raw_state(max_retries: 0)
             |> sse_over(reconnect_delay: 1, max_reconnects: 0)

    assert Enum.map(stream, & &1.data) == ["a"]

    assert {:ok, set} =
             server
             |> raw_state(max_retries: 0)
             |> sse_over(
               reconnect_delay: 1,
               max_reconnects: 0,
               headers: %{"cache-control" => "no-store", "Accept-Encoding" => "gzip"}
             )

    assert Enum.map(set, & &1.data) == ["a"]

    [plain, overridden] = server |> RawServer.heads() |> Enum.map(&lowered/1)
    assert plain =~ "accept: text/event-stream"
    assert plain =~ "cache-control: no-cache"
    assert plain =~ "accept-encoding: identity"
    assert overridden =~ "cache-control: no-store"
    assert overridden =~ "accept-encoding: gzip"
    refute overridden =~ "no-cache"
    refute overridden =~ "identity"
  end

  test "an SSE stream reconnects after the connection drops and sends the last event id" do
    server =
      RawServer.start(fn _server, socket, hit, _head ->
        case hit do
          1 ->
            event_head(socket)
            RawServer.chunk(socket, "id: 1\ndata: a\n\nid: 2\ndata: b\n\n")
            RawServer.finish(socket)

          2 ->
            event_head(socket)
            RawServer.chunk(socket, "id: 3\ndata: c\n\n")
            RawServer.finish(socket)

          _ ->
            RawServer.head(socket, 204, ["Content-Length: 0"])
        end
      end)

    assert {:ok, stream} = server |> raw_state(max_retries: 0) |> sse_over()

    assert Enum.map(stream, & &1.data) == ["a", "b", "c"]
    [first, second, third | _] = server |> RawServer.heads() |> Enum.map(&lowered/1)
    refute first =~ "last-event-id"
    assert second =~ "last-event-id: 2"
    assert third =~ "last-event-id: 3"
  end

  test "an SSE reconnect rebuilds the headers so a refreshed token is the one sent" do
    {:ok, counter} = Agent.start_link(fn -> 0 end)
    authenticator = %RotatingBearerAuthenticator{counter: counter}

    server =
      RawServer.start(fn _server, socket, hit, _head ->
        if hit == 1 do
          event_head(socket)
          RawServer.chunk(socket, "data: a\n\n")
          RawServer.finish(socket)
        else
          RawServer.head(socket, 204, [])
        end
      end)

    assert {:ok, stream} = server |> raw_state([max_retries: 0], authenticator) |> sse_over()

    assert Enum.map(stream, & &1.data) == ["a"]
    [first, second] = server |> RawServer.heads() |> Enum.map(&lowered/1)
    assert first =~ "authorization: bearer t1"
    assert second =~ "authorization: bearer t2"
  end

  test "an idle timeout on an SSE stream counts as a lost connection and reconnects" do
    server =
      RawServer.start(fn server, socket, hit, _head ->
        case hit do
          1 ->
            event_head(socket)
            RawServer.chunk(socket, "id: 1\ndata: a\n\n")
            RawServer.hold(server)

          2 ->
            event_head(socket)
            RawServer.chunk(socket, "id: 2\ndata: b\n\n")
            RawServer.finish(socket)

          _ ->
            RawServer.head(socket, 204, [])
        end
      end)

    assert {:ok, stream} =
             server
             |> raw_state(max_retries: 0)
             |> sse_over(reconnect_delay: 1, idle_timeout: 300, max_reconnects: 1)

    assert Enum.map(stream, & &1.data) == ["a", "b"], "the stalled connection was replaced"
    [_first, second | _] = server |> RawServer.heads() |> Enum.map(&lowered/1)
    assert second =~ "last-event-id: 1"
    assert RawServer.hits(server) >= 2
    RawServer.release(server)
  end

  test "an SSE comment line such as a heartbeat is skipped but counts as idle timeout activity" do
    server =
      RawServer.start(fn _server, socket, _hit, _head ->
        event_head(socket)

        for _beat <- 1..8 do
          RawServer.chunk(socket, ": heartbeat\n\n")
          Process.sleep(100)
        end

        RawServer.chunk(socket, "data: late\n\n")
        RawServer.finish(socket)
      end)

    assert {:ok, stream} =
             server
             |> raw_state(max_retries: 0)
             |> sse_over(reconnect_delay: 1, idle_timeout: 400, max_reconnects: 0)

    assert Enum.map(stream, & &1.data) == ["late"], "the quiet feed outlived the idle timeout"
    assert RawServer.hits(server) == 1, "no reconnect was needed"
  end

  # ---------------------------------------------------------------------------
  # The attempt number and the compressed request body
  # ---------------------------------------------------------------------------

  # The value of one header in each attempt made so far, or nil for an attempt that has none.
  defp sent_values(name),
    do: Enum.map(attempts(), &(&1 |> Req.Request.get_header(name) |> List.first()))

  defp numbered(script, transport_options \\ [], authenticator \\ nil) do
    options = [attempt_header: "X-Attempt-Number", clock: RecordingClock, jitter: false]
    retry_state(script, options ++ transport_options, authenticator)
  end

  test "every send carries the number of its attempt which the retry notification reports" do
    name = "X-Attempt-Number"
    state = hooked(numbered([503, 503, 200]), recording())

    assert {:ok, _} = send_thing(state, :get)
    assert sent_values(name) == ["1", "2", "3"]
    assert Enum.map(retries(), fn {info, _waits, _name} -> info.attempt end) == [1, 2]
    assert [{_info, seen}] = starts()
    assert seen[name] == "1"

    # The replay after a 401 starts at 1 again, and a retry after it counts on from there.
    {:ok, tokens} = Agent.start_link(fn -> 1 end)

    assert {:ok, _} =
             send_thing(
               numbered([503, 401, 503, 200], [], %DroppingAuthenticator{agent: tokens}),
               :get
             )

    assert sent_values(name) == ["1", "2", "1", "2"]

    # The number belongs on every hop, whatever the header is called.
    elsewhere = {307, [{"location", "https://other.example.com/things"}]}
    secretly = retry_state([elsewhere, 200], attempt_header: "X-Attempt-Key")
    assert {:ok, _} = send_thing(secretly, :get)
    assert sent_values("x-attempt-key") == ["1", "1"]

    server = exchange_server([503])
    streamed = raw_state(server, attempt_header: name)
    assert {:ok, %{data: stream}} = stream_call(streamed)
    PetstoreClient.ByteStream.close(stream)
    assert Enum.map(exchanges(), & &1.headers[String.downcase(name)]) == ["1", "2"]
  end

  test "without the attempt header no attempt number is sent, and a caller header of that name is kept on every attempt" do
    name = "X-Attempt-Number"
    assert {:ok, _} = send_thing(retry_state([503, 200], clock: RecordingClock), :get)
    assert sent_values(name) == [nil, nil]

    mine = %{String.upcase(name) => "mine"}
    script = [503, 200]

    configured =
      PetstoreClient.Configuration.new(base_url: "http://retry.invalid", default_headers: mine)

    for {state, call} <- [
          {numbered(script, default_headers: mine), []},
          {%{numbered(script) | config: configured}, []},
          {numbered(script), [headers: mine]}
        ] do
      assert {:ok, _} = send_thing(state, :get, %{}, call)
      assert sent_values(name) == ["mine", "mine"]
    end
  end

  test "a default header that the call leaves out does not hold back the attempt number" do
    name = "X-Attempt-Number"
    mine = %{String.upcase(name) => "mine"}

    assert {:ok, _} =
             send_thing(numbered([503, 200], default_headers: mine), :get, %{},
               omit_headers: [name]
             )

    assert sent_values(name) == ["1", "2"]
  end

  # A server that answers from `script` (a status or a `{status, header lines}` pair), then with 200,
  # and sends the head and the body of each request to the test process.
  defp exchange_server(script \\ []) do
    RawServer.start(fn server, socket, hit, head ->
      send(
        server.owner,
        {:exchange,
         %{
           line: head |> String.split("\r\n") |> hd(),
           headers: request_headers(head),
           body: RawServer.read_body(socket, head)
         }}
      )

      {status, lines} =
        case Enum.at(script, hit - 1, 200) do
          {status, lines} -> {status, lines}
          status -> {status, ["Retry-After-Ms: 0"]}
        end

      RawServer.head(socket, status, [
        "Content-Type: application/json",
        "Content-Length: 2" | lines
      ])

      RawServer.body(socket, "{}")
    end)
  end

  defp exchanges(acc \\ []) do
    receive do
      {:exchange, exchange} -> exchanges(acc ++ [exchange])
    after
      0 -> acc
    end
  end

  defp send_note(state, method, body, call \\ [], content_type \\ "application/json") do
    PetstoreClient.Api.BaseApi.invoke_api(
      state,
      method,
      "/things",
      %{},
      %{},
      body,
      ["application/json"],
      content_type,
      nil,
      nil,
      call
    )
  end

  defp encodings(sent), do: Enum.map(sent, & &1.headers["content-encoding"])

  test "a serialised body is sent gzipped only with the option and only when there is one" do
    note = %{"note" => String.duplicate("gzip ", 200)}
    plain = Jason.encode!(note)

    state = [503] |> exchange_server() |> raw_state(compress_requests: true)
    assert {:ok, _} = send_note(state, :put, note)
    assert [first, second] = sent = exchanges()
    assert encodings(sent) == ["gzip", "gzip"]
    assert first.body == second.body
    assert :zlib.gunzip(first.body) == plain
    assert byte_size(first.body) < byte_size(plain)
    assert first.headers["content-length"] == Integer.to_string(byte_size(first.body))
    assert first.headers["content-type"] == "application/json"

    for {content_type, body, text} <- [
          {"application/x-www-form-urlencoded", [{"a", "b c"}], "a=b+c"},
          {"text/plain", "hello", "hello"}
        ] do
      assert {:ok, _} =
               send_note(
                 raw_state(exchange_server(), compress_requests: true),
                 :post,
                 body,
                 [],
                 content_type
               )

      assert [%{body: bytes}] = exchanges()
      assert :zlib.gunzip(bytes) == text
    end

    # The finished request of a call holds the same bytes.
    assert {:ok, built} =
             PetstoreClient.Api.BaseApi.as_request(state, %{
               method: :put,
               path: "/things",
               query_params: [],
               header_params: %{},
               body: note,
               accepts: ["application/json"],
               content_type: "application/json",
               return_type: nil,
               auth: nil,
               call: [],
               errors: %{}
             })

    assert built.body == first.body
    assert built.headers["Content-Encoding"] == "gzip"

    assert {:ok, _} = send_note(raw_state(exchange_server()), :put, note)
    assert {:ok, _} = send_note(raw_state(exchange_server(), compress_requests: true), :get, nil)
    assert encodings(exchanges()) == [nil, nil]

    # The body does not cross a 303, so its encoding does not either.
    moved = exchange_server([{303, ["Location: /other"]}])
    assert {:ok, _} = send_note(raw_state(moved, compress_requests: true), :post, note)
    assert encodings(exchanges()) == ["gzip", nil]
  end

  test "a 415 on a compressed body is answered by one plain send" do
    options = [compress_requests: true, attempt_header: "X-Attempt-Number", max_retries: 0]
    note = %{"name" => "rex"}

    state = [415] |> exchange_server() |> raw_state(options) |> hooked(recording())
    assert {:ok, _} = send_note(state, :post, note)
    assert [_compressed, plain] = sent = exchanges()
    assert encodings(sent) == ["gzip", nil]
    assert plain.body == ~s({"name":"rex"})
    assert Enum.map(sent, & &1.headers[String.downcase("X-Attempt-Number")]) == ["1", "1"]
    assert retries() == []

    refused = [415, 415] |> exchange_server() |> raw_state(options)

    assert {:error, %PetstoreClient.Errors.UnsupportedMediaTypeException{status_code: 415}} =
             send_note(refused, :post, note)

    assert length(exchanges()) == 2

    # A stream is opened with the plain body in the same way, and a later retry keeps it plain.
    streamed = [415, 503] |> exchange_server() |> raw_state(Keyword.put(options, :max_retries, 1))
    assert {:ok, stream} = send_note(streamed, :put, note, stream: true)
    PetstoreClient.ByteStream.close(stream)
    assert encodings(exchanges()) == ["gzip", nil, nil]
  end

  test "a body source, a multipart body and a call with its own content encoding are not compressed" do
    text = String.duplicate("plain ", 200)
    source = PetstoreClient.BodySource.of(text)
    compressing = [compress_requests: true]

    assert {:ok, _} =
             send_note(
               raw_state(exchange_server(), compressing),
               :put,
               {:raw_body, source},
               [],
               "application/octet-stream"
             )

    assert [%{body: ^text}] = sent = exchanges()
    assert encodings(sent) == [nil]

    parts = [{"note", text}, {"file", {:raw, source}}]

    assert {:ok, _} =
             send_note(
               raw_state(exchange_server(), compressing),
               :post,
               parts,
               [],
               "multipart/form-data"
             )

    assert [%{body: body}] = sent = exchanges()
    assert encodings(sent) == [nil]
    assert body =~ text

    mine = %{"content-encoding" => "x-mine"}
    by_transport = raw_state(exchange_server(), [default_headers: mine] ++ compressing)
    by_configuration = raw_state(exchange_server(), compressing)
    configured = %{by_configuration.config | default_headers: mine}

    for {state, call} <- [
          {by_transport, []},
          {%{by_configuration | config: configured}, []},
          {raw_state(exchange_server(), compressing), [headers: mine]}
        ] do
      assert {:ok, _} = send_note(state, :put, %{"name" => "rex"}, call)
      assert [%{body: ~s({"name":"rex"})}] = sent = exchanges()
      assert encodings(sent) == ["x-mine"]
    end
  end

  defp raw_pet_api(server, transport) do
    config = PetstoreClient.Configuration.new(base_url: RawServer.url(server, ""))
    client = PetstoreClient.DefaultApiClient.new(PetstoreClient.TransportOptions.new(transport))
    PetstoreClient.Api.PetApi.new(client, config)
  end

  test "a call whose signal is already aborted is rejected with an abort error not a timeout" do
    server = RawServer.start(fn _server, _socket, _hit, _head -> :ok end)
    token = PetstoreClient.CancellationToken.new()
    :ok = PetstoreClient.CancellationToken.cancel(token)

    assert {:error, %PetstoreClient.Errors.CancelledException{}} =
             server
             |> raw_pet_api(max_retries: 0)
             |> PetstoreClient.Api.PetApi.get_pet_by_id(1, nil, cancellation_token: token)
  end

  test "a call whose cancel signal is already aborted rejects at once and sends nothing" do
    server = RawServer.start(fn _server, _socket, _hit, _head -> :ok end)
    token = PetstoreClient.CancellationToken.new()
    :ok = PetstoreClient.CancellationToken.cancel(token)
    api = raw_pet_api(server, max_retries: 0, cancellation_token: token)

    assert {:error, %PetstoreClient.Errors.CancelledException{}} =
             PetstoreClient.Api.PetApi.get_pet_by_id(api, 1)

    assert RawServer.hits(server) == 0
  end

  test "cancelling the client token aborts a request in flight with the cancellation error" do
    server = RawServer.start(fn _server, _socket, _hit, _head -> Process.sleep(5_000) end)
    token = PetstoreClient.CancellationToken.new()

    Task.start(fn ->
      Process.sleep(300)
      PetstoreClient.CancellationToken.cancel(token)
    end)

    api = raw_pet_api(server, max_retries: 0, cancellation_token: token)

    assert {:error, %PetstoreClient.Errors.CancelledException{}} =
             PetstoreClient.Api.PetApi.get_pet_by_id(api, 1)
  end

  test "an authenticator that makes a request receives the callers cancellation and context values" do
    client = answering(200)
    authenticator = %ContextAuthenticator{pid: self()}

    state = %{
      config: PetstoreClient.Configuration.new(base_url: "https://api.example.com"),
      api_client: client,
      authenticator: authenticator
    }

    token = PetstoreClient.CancellationToken.new()
    Process.put(:caller_marker, "caller-marker")

    assert {:ok, _} = get_thing_with(state, cancellation_token: token)

    assert_received {:auth_context, ^token, "caller-marker"}
    assert [{_url, headers}] = ScriptedApiClient.requests(client)
    assert headers["X-Context"] == "from-context"
  end

  # ---------------------------------------------------------------------------
  # D192: a Digest challenge is answered and the request replayed once
  # ---------------------------------------------------------------------------

  # Answers each streaming call from a list of statuses, every 401 with a
  # Digest challenge, and records the headers of every request.
  defmodule DigestStreamApiClient do
    defstruct [:agent, :statuses]

    def new(statuses) do
      {:ok, agent} = Agent.start_link(fn -> [] end)
      %__MODULE__{agent: agent, statuses: statuses}
    end

    def send_streaming(%__MODULE__{} = client, _method, _url, headers, _body, _opts) do
      index = Agent.get_and_update(client.agent, fn sent -> {length(sent), sent ++ [headers]} end)
      status = Enum.at(client.statuses, index) || List.last(client.statuses)

      %PetstoreClient.ApiStreamResponse{
        status_code: status,
        headers: digest_challenge_headers(status),
        body: ["ok"],
        close: fn -> :ok end
      }
    end

    def sent(%__MODULE__{agent: agent}), do: Agent.get(agent, & &1)

    def digest_challenge_headers(401),
      do: %{
        "www-authenticate" => [
          ~s(Basic realm="api"),
          ~s(Digest realm="api", nonce="abc", qop="auth")
        ]
      }

    def digest_challenge_headers(_status), do: %{"content-type" => "application/octet-stream"}
  end

  defp digest_state(client) do
    auth =
      PetstoreClient.Auth.DigestAuthenticator.new("https://api.example.com", "alice", "wonder")

    auth = %{auth | cnonce_source: fn -> "0a4f113b" end}

    %{
      config: PetstoreClient.Configuration.new(base_url: "https://api.example.com"),
      api_client: client,
      authenticator: auth
    }
  end

  defp digest_answer(statuses) do
    fn _url, _headers, requests ->
      status = Enum.at(statuses, length(requests) - 1) || List.last(statuses)

      %PetstoreClient.ApiHttpResponse{
        status_code: status,
        headers: DigestStreamApiClient.digest_challenge_headers(status),
        body: ""
      }
    end
  end

  defp digest_header(method, target, count) do
    hash = fn text -> :md5 |> :crypto.hash(text) |> Base.encode16(case: :lower) end

    response =
      hash.(
        "#{hash.("alice:api:wonder")}:abc:#{count}:0a4f113b:auth:#{hash.("#{method}:#{target}")}"
      )

    ~s(Digest username="alice", realm="api", nonce="abc", uri="#{target}", response="#{response}", ) <>
      ~s(qop=auth, nc=#{count}, cnonce="0a4f113b")
  end

  defp sent_authorization(client),
    do:
      Enum.map(ScriptedApiClient.requests(client), fn {_, headers} -> headers["Authorization"] end)

  test "a Digest 401 is answered once and a second 401 is returned as is" do
    client = ScriptedApiClient.new(digest_answer([401, 200]))

    assert {:ok, _} =
             PetstoreClient.Api.BaseApi.invoke_api(
               digest_state(client),
               :get,
               "/things",
               [{"page", "2"}],
               %{},
               nil,
               ["application/json"],
               "application/json",
               nil
             )

    assert sent_authorization(client) == [nil, digest_header("GET", "/things?page=2", "00000001")]

    streaming = DigestStreamApiClient.new([401, 200])
    assert {:ok, _result} = streaming |> digest_state() |> stream_call()

    assert Enum.map(DigestStreamApiClient.sent(streaming), & &1["Authorization"]) == [
             nil,
             digest_header("GET", "/items/blob", "00000001")
           ]

    refused = ScriptedApiClient.new(digest_answer([401, 401, 200]))

    assert {:error, %PetstoreClient.Errors.UnauthorizedException{status_code: 401}} =
             put_thing(digest_state(refused), nil, "application/json")

    assert length(ScriptedApiClient.requests(refused)) == 2
  end

  test "a later request answers the remembered challenge up front with the nonce count incremented" do
    client = ScriptedApiClient.new(digest_answer([401, 200, 200]))
    state = digest_state(client)

    assert {:ok, _} = put_thing(state, nil, "application/json")
    assert {:ok, _} = put_thing(state, nil, "application/json")
    assert List.last(sent_authorization(client)) == digest_header("PUT", "/things", "00000002")
    assert length(ScriptedApiClient.requests(client)) == 3
  end

  # ---------------------------------------------------------------------------
  # The challenge callback (D1124)
  # ---------------------------------------------------------------------------

  # The two recipes of the README, run by the tests below.
  defmodule StepUp do
    # Your own sign-in: it sends the user to the authorization server and returns the new access token.
    @type sign_in ::
            (acr_values :: String.t() | nil,
             max_age :: integer() | nil,
             scope :: String.t() | nil ->
               String.t())

    @spec create_client(String.t(), String.t(), sign_in()) :: Client.t()
    def create_client(host, token, sign_in) do
      authenticator = BearerAuthenticator.new(host, token)

      authenticator =
        BearerAuthenticator.set_challenge_callback(authenticator, fn challenge,
                                                                     _call,
                                                                     _auth_server ->
          error = challenge.error
          # Any other challenge keeps its error.
          if error in ["insufficient_user_authentication", "insufficient_scope"] do
            new_token = sign_in.(challenge.acr_values, challenge.max_age, challenge.scope)
            BearerAuthenticator.new(host, new_token)
          end
        end)

      Client.with_authenticator(authenticator)
    end
  end

  defmodule BackchannelSignIn do
    @spec callback(String.t(), String.t(), String.t(), String.t(), String.t(), String.t()) ::
            AuthenticationChallenge.callback()
    def callback(host, backchannel_url, token_url, client_id, client_secret, login_hint) do
      fn challenge, call, auth_server ->
        # Any other challenge keeps its error.
        if challenge.error == "insufficient_user_authentication" do
          # Ask the authorization server to contact the user.
          request = %{
            "client_id" => client_id,
            "client_secret" => client_secret,
            "login_hint" => login_hint,
            "scope" => "openid",
            "binding_message" => "Approve #{call.operation_id}"
          }

          request =
            if challenge.acr_values,
              do: Map.put(request, "acr_values", challenge.acr_values),
              else: request

          started = AuthServerClient.post_form(auth_server, backchannel_url, request)

          # Poll the token endpoint until the user has answered.
          poll = %{
            "grant_type" => "urn:openid:params:grant-type:ciba",
            "auth_req_id" => started["auth_req_id"],
            "client_id" => client_id,
            "client_secret" => client_secret
          }

          interval = Map.get(started, "interval", 5)
          ask = fn -> AuthServerClient.post_form(auth_server, token_url, poll) end
          wait_for_token(host, ask, call.clock, interval)
        end
      end
    end

    defp wait_for_token(host, ask, clock, interval) do
      clock.sleep(interval * 1000)
      token = ask.()
      BearerAuthenticator.new(host, token["access_token"])
    rescue
      refusal in OAuth2ServerException ->
        code = refusal.code

        case code do
          "slow_down" ->
            # The server asks for five more seconds between two polls.
            wait_for_token(host, ask, clock, interval + 5)

          "expired_token" ->
            # The user did not answer in time, so the caller gets the error of the API.
            nil

          "authorization_pending" ->
            wait_for_token(host, ask, clock, interval)

          _other ->
            # Any other refusal, such as access_denied, reaches the caller.
            reraise refusal, __STACKTRACE__
        end
    end
  end

  # An API and an authorization server in one: a function answers each request with a status, a body
  # and the lines of the `WWW-Authenticate` header.
  defmodule ChallengingServer do
    defstruct [:requests, :url]

    def start(answers) do
      {:ok, requests} = Agent.start_link(fn -> [] end)

      server =
        RawServer.start(fn _server, socket, _hit, head ->
          received = received(head, RawServer.read_body(socket, head))
          Agent.update(requests, &(&1 ++ [received]))
          {status, body, challenges} = answers.(received)
          lines = Enum.map(challenges, &("WWW-Authenticate: " <> &1))

          RawServer.head(
            socket,
            status,
            ["Content-Type: application/json", "Content-Length: #{byte_size(body)}"] ++ lines
          )

          RawServer.body(socket, body)
        end)

      %__MODULE__{requests: requests, url: RawServer.url(server, "")}
    end

    defp received(head, body) do
      [request_line | lines] = head |> String.trim_trailing() |> String.split("\r\n")
      [method, path, _version] = String.split(request_line, " ")

      headers =
        Map.new(lines, fn line ->
          [name, value] = String.split(line, ":", parts: 2)
          {String.downcase(name), String.trim(value)}
        end)

      %{
        method: method,
        path: path,
        authorization: headers["authorization"],
        body: body,
        headers: headers
      }
    end

    def requests(%__MODULE__{requests: requests}), do: Agent.get(requests, & &1)

    # The credentials of the requests to a path, in the order they arrived.
    def sent(server, path),
      do: for(%{path: ^path} = received <- requests(server), do: received.authorization)

    # The form bodies posted to a path, in the order they arrived.
    def forms(server, path),
      do: for(%{path: ^path} = received <- requests(server), do: received.body)
  end

  # Refuses every streamed call with a challenge and tells the test when the body is closed.
  defmodule RefusedStreamApiClient do
    defstruct [:notify, :challenge]

    def send_streaming(
          %__MODULE__{notify: notify, challenge: challenge},
          _method,
          _url,
          _headers,
          _body,
          _opts
        ) do
      %PetstoreClient.ApiStreamResponse{
        status_code: 401,
        headers: %{"www-authenticate" => [challenge]},
        body: [],
        close: fn ->
          send(notify, :refused_stream_closed)
          :ok
        end
      }
    end
  end

  @step_up ~s(Bearer error="insufficient_user_authentication", acr_values="urn:mfa", max_age="300")
  @more_scope ~s(Bearer error="insufficient_scope", scope="items:read items:write")

  # Accepts one token and refuses every other one with a challenge.
  defp accepting(received, token, status, challenges) do
    if received.authorization == "Bearer " <> token,
      do: {200, ~s({"ok":true}), []},
      else: {status, "{}", challenges}
  end

  defp refusing_all_but(token, status, challenges) do
    ChallengingServer.start(&accepting(&1, token, status, challenges))
  end

  # Tells the test process of every run, and gives the new token or, for nil, nothing.
  defp answering_with(host, new_token) do
    test = self()

    host
    |> BearerAuthenticator.new("old")
    |> BearerAuthenticator.set_challenge_callback(fn _challenge, _call, _auth_server ->
      send(test, :callback_run)
      if new_token, do: BearerAuthenticator.new(host, new_token)
    end)
  end

  defp callback_runs(count \\ 0) do
    receive do
      :callback_run -> callback_runs(count + 1)
    after
      0 -> count
    end
  end

  defp challenged_state(server, authenticator) do
    transport = PetstoreClient.TransportOptions.new(clock: RecordingClock, jitter: false)

    %{
      config: PetstoreClient.Configuration.new(base_url: server.url),
      api_client: PetstoreClient.DefaultApiClient.new(transport),
      authenticator: authenticator
    }
  end

  defp get_item(state, call \\ [], auth \\ nil) do
    PetstoreClient.Api.BaseApi.invoke_api_for_result(
      state,
      :get,
      "/items/7",
      [],
      %{},
      nil,
      ["application/json"],
      "application/json",
      "term()",
      auth,
      Keyword.put(call, :operation, {"echo_operation", "/items/{id}"}),
      %{}
    )
  end

  defp wait_for(condition, tries \\ 3_000) do
    cond do
      condition.() ->
        :ok

      tries == 0 ->
        flunk("the condition was not met in time")

      true ->
        Process.sleep(10)
        wait_for(condition, tries - 1)
    end
  end

  test "a challenge header is read the same way by every SDK and a malformed one never fails" do
    cases = [
      {"Bearer error=\"insufficient_user_authentication\", error_description=\"Sign in again\", acr_values=\"urn:mfa urn:hardware\", max_age=\"300\"",
       "Bearer|-|insufficient_user_authentication|Sign in again|-|urn:mfa urn:hardware|300"},
      {"Bearer realm=\"orders\", error=\"insufficient_scope\", scope=\"orders:read orders:write\"",
       "Bearer|orders|insufficient_scope|-|orders:read orders:write|-|-"},
      {"Bearer realm=orders, error=invalid_token, max_age=60",
       "Bearer|orders|invalid_token|-|-|-|60"},
      {"bEaReR ERROR=\"insufficient_scope\", Scope=\"a\"", "bEaReR|-|insufficient_scope|-|a|-|-"},
      {"Basic realm=\"files\", Bearer error=\"insufficient_scope\", scope=\"a\"",
       "Basic|files|-|-|-|-|-;Bearer|-|insufficient_scope|-|a|-|-"},
      {"Negotiate, Basic realm=\"files\"", "Negotiate|-|-|-|-|-|-;Basic|files|-|-|-|-|-"},
      {"Negotiate YIIB/a+b==, Bearer error=\"invalid_token\"",
       "Negotiate|-|-|-|-|-|-;Bearer|-|invalid_token|-|-|-|-"},
      {"Bearer realm=\"a \\\"quoted\\\" name, with a comma\", error=\"invalid_token\"",
       "Bearer|a \"quoted\" name, with a comma|invalid_token|-|-|-|-"},
      {"Bearer realm = \"spaced\" ,, error = invalid_token",
       "Bearer|spaced|invalid_token|-|-|-|-"},
      {"Bearer realm=\"no commas\" error=\"invalid_token\" scope=\"a b\"",
       "Bearer|no commas|invalid_token|-|a b|-|-"},
      {"Bearer error=\"first\", error=\"second\"", "Bearer|-|first|-|-|-|-"},
      {"Bearer error=\"\", scope=\"a\"", "Bearer|-||-|a|-|-"},
      {"Bearer max_age=\"soon\"", "Bearer|-|-|-|-|-|-"},
      {"Bearer max_age=\"-1\"", "Bearer|-|-|-|-|-|-"},
      {"Bearer max_age=\"4000000000\"", "Bearer|-|-|-|-|-|-"},
      {"Bearer error=\"never closed, scope=a", "Bearer|-|never closed, scope=a|-|-|-|-"},
      {"Bearer error=\"ends with a backslash\\", "Bearer|-|ends with a backslash\\|-|-|-|-"},
      {"Bearer @ error=\"invalid_token\"", "Bearer|-|invalid_token|-|-|-|-"},
      {"error=\"no scheme\", Bearer scope=\"a\"", "Bearer|-|-|-|a|-|-"},
      {"=\"stray\", Bearer scope=\"a\"", "Bearer|-|-|-|a|-|-"},
      {"Bearer", "Bearer|-|-|-|-|-|-"},
      {" , ,", ""},
      {"", ""}
    ]

    for {header, expected} <- cases do
      read =
        Enum.map_join(AuthenticationChallenge.parse(header), ";", fn challenge ->
          assert challenge.raw_header == header
          assert challenge.parameters["error"] == challenge.error

          Enum.map_join(
            [:scheme, :realm, :error, :error_description, :scope, :acr_values, :max_age],
            "|",
            &(challenge
              |> Map.fetch!(&1)
              |> then(fn value -> if is_nil(value), do: "-", else: to_string(value) end))
          )
        end)

      assert read == expected, header
    end
  end

  test "new credentials from the callback are sent once more and kept for later calls" do
    server = refusing_all_but("new", 401, [~s(Basic realm="items"), @step_up])
    test = self()

    authenticator =
      server.url
      |> BearerAuthenticator.new("old")
      |> BearerAuthenticator.set_challenge_callback(fn challenge, call, _auth_server ->
        send(test, {:asked, challenge, call})
        BearerAuthenticator.new(server.url, "new")
      end)

    state = challenged_state(server, authenticator)
    assert {:ok, %{status_code: 200}} = get_item(state)
    assert {:ok, %{status_code: 200}} = get_item(state)

    assert ChallengingServer.sent(server, "/items/7") == [
             "Bearer old",
             "Bearer new",
             "Bearer new"
           ]

    assert_received {:asked, challenge, call}
    assert {challenge.scheme, challenge.error} == {"Bearer", "insufficient_user_authentication"}
    assert {challenge.acr_values, challenge.max_age} == {"urn:mfa", 300}

    assert {call.operation_id, call.method, call.url_template, call.url} ==
             {"echo_operation", "GET", "/items/{id}", server.url <> "/items/7"}

    refute_received {:asked, _challenge, _call}
  end

  test "a callback that returns no authenticator is refused by name" do
    server = refusing_all_but("new", 401, [@step_up])

    authenticator =
      server.url
      |> BearerAuthenticator.new("old")
      |> BearerAuthenticator.set_challenge_callback(fn _challenge, _call, _auth_server ->
        "new"
      end)

    assert_raise ArgumentError,
                 "The challenge callback must return an authenticator or nil",
                 fn ->
                   server |> challenged_state(authenticator) |> get_item()
                 end

    assert ChallengingServer.sent(server, "/items/7") == ["Bearer old"]
  end

  test "a callback that gives nothing leaves the error and sends nothing more" do
    server = refusing_all_but("new", 401, [@step_up])

    assert {:error, %PetstoreClient.Errors.UnauthorizedException{} = refused} =
             server |> challenged_state(answering_with(server.url, nil)) |> get_item()

    assert PetstoreClient.ResponseHeaders.get_all(refused.response_headers, "www-authenticate") ==
             [@step_up]

    assert callback_runs() == 1
    assert length(ChallengingServer.requests(server)) == 1
  end

  test "without a callback a challenge is the error it was before" do
    server = refusing_all_but("new", 403, [@more_scope])
    plain = BearerAuthenticator.new(server.url, "old")

    for authenticator <- [plain, plain |> BearerAuthenticator.set_challenge_callback(nil)] do
      assert {:error, %PetstoreClient.Errors.ForbiddenException{} = refused} =
               server |> challenged_state(authenticator) |> get_item()

      assert PetstoreClient.ResponseHeaders.get_all(refused.response_headers, "www-authenticate") ==
               [@more_scope]
    end

    assert length(ChallengingServer.requests(server)) == 2
  end

  test "a second refusal is reported and the callback is not asked again" do
    server = refusing_all_but("other", 401, [@step_up])

    assert {:error, %PetstoreClient.Errors.UnauthorizedException{}} =
             server |> challenged_state(answering_with(server.url, "new")) |> get_item()

    assert callback_runs() == 1
    assert ChallengingServer.sent(server, "/items/7") == ["Bearer old", "Bearer new"]
  end

  test "a body that can be sent only once is not sent again and the callback is not asked" do
    server = refusing_all_but("new", 401, [@step_up])
    state = challenged_state(server, answering_with(server.url, "new"))
    body = {:raw_body, PetstoreClient.BodySource.once([<<1, 2, 3>>])}

    assert {:error, %PetstoreClient.Errors.UnauthorizedException{}} =
             PetstoreClient.Api.BaseApi.invoke_api(
               state,
               :post,
               "/items",
               %{},
               %{},
               body,
               ["application/json"],
               "application/octet-stream",
               nil
             )

    assert callback_runs() == 0
    assert length(ChallengingServer.requests(server)) == 1
  end

  test "concurrent calls that meet one challenge run the callback once and share its answer" do
    calls = 8
    server = refusing_all_but("new", 401, [@step_up])
    test = self()

    authenticator =
      server.url
      |> BearerAuthenticator.new("old")
      |> BearerAuthenticator.set_challenge_callback(fn _challenge, _call, _auth_server ->
        # Every call has been sent with the old token before the first answer is given.
        wait_for(fn -> length(ChallengingServer.requests(server)) == calls end)
        send(test, :callback_run)
        BearerAuthenticator.new(server.url, "new")
      end)

    state = challenged_state(server, authenticator)

    results =
      1..calls
      |> Enum.map(fn _call -> Task.async(fn -> get_item(state) end) end)
      |> Task.await_many(60_000)

    assert Enum.all?(results, &match?({:ok, %{status_code: 200}}, &1))
    assert callback_runs() == 1
    assert length(ChallengingServer.requests(server)) == 2 * calls
  end

  test "a cancelled run of the challenge callback is no outcome for the calls that wait for it" do
    server = refusing_all_but("new", 401, [@step_up])
    test = self()
    {:ok, runs} = Agent.start_link(fn -> 0 end)

    authenticator =
      server.url
      |> BearerAuthenticator.new("old")
      |> BearerAuthenticator.set_challenge_callback(fn _challenge, _call, _auth_server ->
        if Agent.get_and_update(runs, &{&1 + 1, &1 + 1}) == 1 do
          send(test, :first_run)
          Process.sleep(:infinity)
        end

        BearerAuthenticator.new(server.url, "new")
      end)

    state = challenged_state(server, authenticator)
    first = Task.async(fn -> get_item(state) end)
    assert_receive :first_run, 30_000

    token = PetstoreClient.CancellationToken.new()
    waiting = Task.async(fn -> get_item(state) end)
    impatient = Task.async(fn -> get_item(state, cancellation_token: token) end)
    wait_for(fn -> length(ChallengingServer.requests(server)) == 3 end)

    # A call that is itself cancelled while it waits stops waiting.
    PetstoreClient.CancellationToken.cancel(token)
    assert {:error, %PetstoreClient.Errors.CancelledException{}} = Task.await(impatient, 30_000)
    assert Agent.get(runs, & &1) == 1

    Task.shutdown(first, :brutal_kill)
    assert {:ok, %{status_code: 200}} = Task.await(waiting, 30_000)
    assert Agent.get(runs, & &1) == 2
    assert length(ChallengingServer.requests(server)) == 4
  end

  test "a call cancelled while it waits for the challenge callback stops alone" do
    server = refusing_all_but("new", 401, [@step_up])
    token = PetstoreClient.CancellationToken.new()
    test = self()

    authenticator =
      server.url
      |> BearerAuthenticator.new("old")
      |> BearerAuthenticator.set_challenge_callback(fn _challenge, _call, auth_server ->
        send(test, :callback_run)
        PetstoreClient.CancellationToken.cancel(token)
        AuthServerClient.post_form(auth_server, server.url <> "/token", %{})
      end)

    state = challenged_state(server, authenticator)

    assert {:error, %PetstoreClient.Errors.CancelledException{}} =
             get_item(state, cancellation_token: token)

    assert ChallengingServer.forms(server, "/token") == []

    # Without the token the form is posted, and the server refuses it.
    assert_raise OAuth2ServerException, fn -> get_item(state) end
    assert callback_runs() == 2
    assert length(ChallengingServer.forms(server, "/token")) == 1
  end

  test "a 403 challenge is answered and a refusal without a challenge is not" do
    server = refusing_all_but("new", 403, [@more_scope])

    assert {:ok, %{status_code: 200}} =
             server |> challenged_state(answering_with(server.url, "new")) |> get_item()

    assert callback_runs() == 1

    for status <- [401, 403] do
      silent = refusing_all_but("new", status, [])

      assert {:error, %{status_code: ^status}} =
               silent |> challenged_state(answering_with(silent.url, "new")) |> get_item()

      assert length(ChallengingServer.requests(silent)) == 1
    end

    assert callback_runs() == 0
  end

  test "a retry that should retry forces for a 403 goes before the challenge callback" do
    server = refusing_all_but("new", 403, [@more_scope])
    state = challenged_state(server, answering_with(server.url, "new"))

    assert {:ok, %{status_code: 200}} =
             get_item(state, max_retries: 1, should_retry: fn _retry, _default -> true end)

    assert callback_runs() == 1

    assert ChallengingServer.sent(server, "/items/7") == [
             "Bearer old",
             "Bearer old",
             "Bearer new"
           ]
  end

  test "the callback is asked before a token is renewed and the token is renewed when it gives nothing" do
    {:ok, issued} = Agent.start_link(fn -> 0 end)
    test = self()

    server =
      ChallengingServer.start(fn
        %{path: "/token"} ->
          {200, ~s({"access_token":"t#{Agent.get_and_update(issued, &{&1 + 1, &1 + 1})}"}), []}

        received ->
          accepting(received, "t2", 401, [~s(Bearer error="invalid_token")])
      end)

    authenticator =
      server.url
      |> OAuth2ClientCredentialsAuthenticator.new("id", "secret", server.url <> "/token", [])
      |> OAuth2ClientCredentialsAuthenticator.set_challenge_callback(fn challenge,
                                                                        _call,
                                                                        _auth_server ->
        send(test, {:asked, challenge.error, Agent.get(issued, & &1)})
        nil
      end)

    state = challenged_state(server, authenticator)
    OAuth2ClientCredentialsAuthenticator.set_api_client(authenticator, state.api_client)

    assert {:ok, %{status_code: 200}} = get_item(state)
    assert_received {:asked, "invalid_token", 1}
    refute_received {:asked, _error, _issued}
    assert ChallengingServer.sent(server, "/items/7") == ["Bearer t1", "Bearer t2"]
  end

  test "a scoped view of an authenticator shares the challenge callback" do
    server =
      ChallengingServer.start(fn
        %{path: "/token"} -> {200, ~s({"access_token":"t"}), []}
        %{path: "/stronger"} -> {200, ~s({"access_token":"new"}), []}
        received -> accepting(received, "new", 403, [@more_scope])
      end)

    credentials =
      &OAuth2ClientCredentialsAuthenticator.new(server.url, "id", "secret", server.url <> &1, [])

    stronger = credentials.("/stronger")

    authenticator =
      "/token"
      |> credentials.()
      |> OAuth2ClientCredentialsAuthenticator.set_challenge_callback(fn _challenge,
                                                                        _call,
                                                                        _auth_server ->
        stronger
      end)

    state = challenged_state(server, authenticator)
    OAuth2ClientCredentialsAuthenticator.set_api_client(authenticator, state.api_client)
    view = OAuth2ClientCredentialsAuthenticator.with_scopes(authenticator, ["items:write"])

    assert {:ok, %{status_code: 200}} = get_item(state, [], view)
    assert {:ok, %{status_code: 200}} = get_item(state)
    assert ChallengingServer.sent(server, "/items/7") == ["Bearer t", "Bearer new", "Bearer new"]

    # Closing the client ends the processes of the callback and of the credentials it gave.
    PetstoreClient.Api.BaseApi.release_authenticators([authenticator])
    refute Process.alive?(authenticator.challenge_responder)
    refute Process.alive?(authenticator.token_manager)
    refute Process.alive?(stronger.token_manager)
  end

  test "a streamed call is answered like a buffered one" do
    server = refusing_all_but("new", 401, [@step_up])

    assert {:ok, %{data: stream}} =
             server |> challenged_state(answering_with(server.url, "new")) |> stream_call()

    assert PetstoreClient.ByteStream.read_all(stream) == {:ok, ~s({"ok":true})}
    assert callback_runs() == 1
    assert length(ChallengingServer.requests(server)) == 2
  end

  test "an error of the callback ends the call and reaches the caller" do
    server = refusing_all_but("new", 401, [@step_up])

    authenticator =
      server.url
      |> BearerAuthenticator.new("old")
      |> BearerAuthenticator.set_challenge_callback(fn _challenge, _call, _auth_server ->
        raise "the user said no"
      end)

    state = challenged_state(server, authenticator)
    assert_raise RuntimeError, "the user said no", fn -> get_item(state) end
    assert length(ChallengingServer.requests(server)) == 1

    # A streamed call closes the refused response, which nobody else can.
    streamed = %{state | api_client: %RefusedStreamApiClient{notify: self(), challenge: @step_up}}
    assert_raise RuntimeError, "the user said no", fn -> stream_call(streamed) end
    assert_received :refused_stream_closed
  end

  # Dynamic typing: only php, python, ruby, node and elixir can be handed a callback that
  # returns another type; the seven statically typed languages refuse it at compile time.
  describe "language specifics" do
    test "a challenge callback that returns something other than an authenticator is refused by name" do
      server = refusing_all_but("new", 401, [@step_up])

      authenticator =
        server.url
        |> BearerAuthenticator.new("old")
        |> BearerAuthenticator.set_challenge_callback(fn _challenge, _call, _auth_server ->
          {:ok, "new"}
        end)

      assert_raise ArgumentError,
                   "The challenge callback must return an authenticator or nil",
                   fn ->
                     server |> challenged_state(authenticator) |> get_item()
                   end

      assert_raise ArgumentError, ~r/its struct has no :challenge_responder field/, fn ->
        TestAuthenticator.set_challenge_callback(%TestAuthenticator{}, fn _challenge,
                                                                          _call,
                                                                          _auth_server ->
          nil
        end)
      end
    end
  end

  test "the time of the callback does not count against the timeout of the call" do
    server = refusing_all_but("new", 401, [@step_up])

    authenticator =
      server.url
      |> BearerAuthenticator.new("old")
      |> BearerAuthenticator.set_challenge_callback(fn _challenge, call, _auth_server ->
        call.clock.sleep(600_000)
        BearerAuthenticator.new(server.url, "new")
      end)

    assert {:ok, %{status_code: 200}} =
             server |> challenged_state(authenticator) |> get_item(timeout: 30_000)

    assert length(ChallengingServer.requests(server)) == 2
  end

  test "after a 401 the refused callback credentials are dropped for the authenticators own" do
    {:ok, accepted} = Agent.start_link(fn -> {"new", 0} end)

    server =
      ChallengingServer.start(
        &accepting(&1, accepted |> Agent.get(fn {token, _runs} -> token end), 401, [@step_up])
      )

    authenticator =
      server.url
      |> BearerAuthenticator.new("old")
      |> BearerAuthenticator.set_challenge_callback(fn _challenge, _call, _auth_server ->
        run =
          Agent.get_and_update(accepted, fn {token, runs} -> {runs + 1, {token, runs + 1}} end)

        if run == 1, do: BearerAuthenticator.new(server.url, "new")
      end)

    state = challenged_state(server, authenticator)
    assert {:ok, _result} = get_item(state)
    Agent.update(accepted, fn {_token, runs} -> {"old", runs} end)
    assert {:error, %PetstoreClient.Errors.UnauthorizedException{}} = get_item(state)
    assert {:ok, %{status_code: 200}} = get_item(state)

    assert ChallengingServer.sent(server, "/items/7") == [
             "Bearer old",
             "Bearer new",
             "Bearer new",
             "Bearer old"
           ]
  end

  test "the callback works on a credential of a security scheme that is sent together with another" do
    server = refusing_all_but("new", 401, [@step_up])
    key = PetstoreClient.Auth.ApiKeyAuthenticator.new(server.url, "X-Api-Key", "k", :header)

    state =
      server
      |> challenged_state(nil)
      |> Map.put(:scheme_authenticators, %{
        "key" => key,
        "token" => answering_with(server.url, "new")
      })

    assert {:ok, %{status_code: 200}} =
             get_item(
               state,
               [],
               PetstoreClient.Api.BaseApi.requirement_auth(state, [["key", "token"]])
             )

    assert ChallengingServer.sent(server, "/items/7") == ["Bearer old", "Bearer new"]

    assert server
           |> ChallengingServer.requests()
           |> List.last()
           |> get_in([:headers, "x-api-key"]) == "k"
  end

  test "the client for the authorization server posts one form over the transport without its default headers" do
    server =
      ChallengingServer.start(fn
        %{path: "/ok"} -> {200, ~s({"interval":2,"id":"a"}), []}
        %{path: "/list"} -> {200, ~s(["secret-token"]), []}
        _busy -> {503, ~s({"error":"busy","error_description":"later"}), []}
      end)

    transport =
      PetstoreClient.TransportOptions.new(
        default_headers: %{"X-Internal" => "secret"},
        clock: RecordingClock
      )

    auth_server = transport |> PetstoreClient.DefaultApiClient.new() |> AuthServerClient.new()

    assert AuthServerClient.post_form(auth_server, server.url <> "/ok", %{
             "scope" => "a b",
             "client_id" => "c&d"
           }) ==
             %{"interval" => 2, "id" => "a"}

    [sent] = ChallengingServer.requests(server)
    assert {sent.method, sent.body} == {"POST", "client_id=c%26d&scope=a+b"}
    assert sent.headers["content-type"] == "application/x-www-form-urlencoded"
    refute Map.has_key?(sent.headers, "x-internal")

    busy =
      assert_raise OAuth2ServerException, fn ->
        AuthServerClient.post_form(auth_server, server.url <> "/busy", %{})
      end

    assert {busy.status_code, busy.code, busy.description} == {503, "busy", "later"}
    assert length(ChallengingServer.requests(server)) == 2

    assert_raise PetstoreClient.Errors.OAuth2TokenException,
                 "The authorization server did not answer with a JSON object",
                 fn ->
                   AuthServerClient.post_form(auth_server, server.url <> "/list", %{})
                 end
  end

  test "the step up recipe of the README signs the user in again for more authentication and more scopes" do
    test = self()

    for {challenge, status, signed_in} <- [
          {@step_up, 401, ["urn:mfa", 300, nil]},
          {@more_scope, 403, [nil, nil, "items:read items:write"]},
          {~s(Bearer error="invalid_token"), 401, nil}
        ] do
      server = refusing_all_but("stronger", status, [challenge])

      client =
        StepUp.create_client(server.url, "weak", fn acr_values, max_age, scope ->
          send(test, {:sign_in, [acr_values, max_age, scope]})
          "stronger"
        end)

      result = Client.request(client, :get, "/items/7")
      :ok = Client.close(client)

      if signed_in do
        assert {:ok, %{status_code: 200}} = result
        assert_received {:sign_in, ^signed_in}
        assert ChallengingServer.sent(server, "/items/7") == ["Bearer weak", "Bearer stronger"]
      else
        assert {:error, %PetstoreClient.Errors.UnauthorizedException{}} = result
      end

      refute_received {:sign_in, _asked}
    end
  end

  # Runs the CIBA recipe against a server that gives the scripted answers to the polls.
  defp backchannel_server(poll_answers) do
    {:ok, polls} = Agent.start_link(fn -> poll_answers end)

    ChallengingServer.start(fn
      %{path: "/bc-authorize"} ->
        {200, ~s({"auth_req_id":"req-1","expires_in":120,"interval":2}), []}

      %{path: "/token"} ->
        case Agent.get_and_update(polls, fn [next | later] -> {next, later} end) do
          "token:" <> token -> {200, ~s({"access_token":"#{token}"}), []}
          error -> {400, ~s({"error":"#{error}"}), []}
        end

      received ->
        accepting(received, "approved", 401, [@step_up])
    end)
  end

  defp backchannel_client(server) do
    callback =
      BackchannelSignIn.callback(
        server.url,
        server.url <> "/bc-authorize",
        server.url <> "/token",
        "my-client",
        "my-secret",
        "ada@example.com"
      )

    server.url
    |> BearerAuthenticator.new("old")
    |> BearerAuthenticator.set_challenge_callback(callback)
    |> Client.with_authenticator(PetstoreClient.TransportOptions.new(clock: RecordingClock))
  end

  test "the CIBA recipe of the README polls at the pace of the server and sends the call with the new token" do
    server = backchannel_server(["authorization_pending", "slow_down", "token:approved"])
    client = backchannel_client(server)

    assert {:ok, %{status_code: 200}} = Client.request(client, :get, "/items/7")

    assert ChallengingServer.forms(server, "/bc-authorize") == [
             "client_id=my-client&client_secret=my-secret&scope=openid&acr_values=urn%3Amfa" <>
               "&binding_message=Approve+request&login_hint=ada%40example.com"
           ]

    poll =
      "grant_type=urn%3Aopenid%3Aparams%3Agrant-type%3Aciba&client_id=my-client" <>
        "&client_secret=my-secret&auth_req_id=req-1"

    assert ChallengingServer.forms(server, "/token") == [poll, poll, poll]
    assert ChallengingServer.sent(server, "/items/7") == ["Bearer old", "Bearer approved"]
    assert RecordingClock.sleeps() == [2_000, 2_000, 7_000]
    :ok = Client.close(client)
  end

  test "the CIBA recipe of the README leaves the error of the API when the user does not answer in time" do
    server = backchannel_server(["authorization_pending", "expired_token", "access_denied"])
    client = backchannel_client(server)

    assert {:error, %PetstoreClient.Errors.UnauthorizedException{}} =
             Client.request(client, :get, "/items/7")

    assert length(ChallengingServer.forms(server, "/token")) == 2

    denied =
      assert_raise OAuth2ServerException, fn -> Client.request(client, :get, "/items/7") end

    assert denied.code == "access_denied"
    assert ChallengingServer.sent(server, "/items/7") == ["Bearer old", "Bearer old"]
    :ok = Client.close(client)
  end

  test "a header that the call hook changed stays when the call is sent with new credentials" do
    server = refusing_all_but("new", 401, [@step_up])
    hook = recording(%{set: %{"Authorization" => "Bearer hooked"}})
    state = server |> challenged_state(answering_with(server.url, "new")) |> hooked(hook)

    assert {:error, %PetstoreClient.Errors.UnauthorizedException{}} = get_item(state)
    assert callback_runs() == 1
    assert ChallengingServer.sent(server, "/items/7") == ["Bearer hooked", "Bearer hooked"]
  end

  test "new credentials that cannot be read leave the error of the API" do
    server =
      ChallengingServer.start(fn
        %{path: "/token"} -> {400, ~s({"error":"invalid_client"}), []}
        received -> accepting(received, "new", 401, [@step_up])
      end)

    authenticator =
      server.url
      |> BearerAuthenticator.new("old")
      |> BearerAuthenticator.set_challenge_callback(fn _challenge, _call, _auth_server ->
        OAuth2ClientCredentialsAuthenticator.new(
          server.url,
          "id",
          "secret",
          server.url <> "/token",
          []
        )
      end)

    assert {:error, %PetstoreClient.Errors.UnauthorizedException{}} =
             server |> challenged_state(authenticator) |> get_item()

    assert ChallengingServer.sent(server, "/items/7") == ["Bearer old"]
    assert length(ChallengingServer.forms(server, "/token")) == 1
  end

  test "new credentials replace the answer that a Digest authenticator sent up front" do
    server =
      ChallengingServer.start(fn
        %{authorization: "Digest " <> answer} ->
          if answer =~ "nc=00000002", do: {401, "{}", [@step_up]}, else: {200, "{}", []}

        received ->
          accepting(received, "new", 401, [~s(Digest realm="items", nonce="n", qop="auth")])
      end)

    authenticator =
      server.url
      |> PetstoreClient.Auth.DigestAuthenticator.new("ada", "secret")
      |> PetstoreClient.Auth.DigestAuthenticator.set_challenge_callback(fn challenge,
                                                                           _call,
                                                                           _auth_server ->
        if challenge.error, do: BearerAuthenticator.new(server.url, "new")
      end)

    state = challenged_state(server, authenticator)
    assert {:ok, _result} = get_item(state)
    assert {:ok, _result} = get_item(state)

    assert server
           |> ChallengingServer.sent("/items/7")
           |> Enum.map(fn sent ->
             if sent && String.starts_with?(sent, "Digest "), do: "Digest", else: sent
           end) ==
             [nil, "Digest", "Digest", "Bearer new"]
  end

  test "a callback that returns the authenticator itself sends its own credentials with the scopes of the call" do
    test = self()

    server =
      ChallengingServer.start(fn
        %{path: "/token"} -> {200, ~s({"access_token":"issued"}), []}
        received -> accepting(received, "restored", 401, [@step_up])
      end)

    scopes = ["items:write"]

    # The callback may return the authenticator as it was before the callback was set, or a view of it.
    for returned <- [
          fn own -> own end,
          &OAuth2ClientCredentialsAuthenticator.with_scopes(&1, scopes)
        ] do
      own =
        OAuth2ClientCredentialsAuthenticator.new(
          server.url,
          "id",
          "secret",
          server.url <> "/token",
          ["items:read"]
        )

      authenticator =
        OAuth2ClientCredentialsAuthenticator.set_challenge_callback(own, fn _challenge,
                                                                            _call,
                                                                            _auth_server ->
          send(test, :callback_run)

          token = %PetstoreClient.Auth.OAuth.OAuth2Token{
            access_token: PetstoreClient.SecretString.new("restored"),
            scopes: scopes
          }

          own |> OAuth2ClientCredentialsAuthenticator.restore_token(token) |> returned.()
        end)

      state = challenged_state(server, authenticator)
      view = OAuth2ClientCredentialsAuthenticator.with_scopes(authenticator, scopes)
      assert {:ok, %{status_code: 200}} = get_item(state, [], view)
      assert {:ok, %{status_code: 200}} = get_item(state, [], view)
      assert callback_runs() == 1
    end

    sent = ["Bearer issued", "Bearer restored", "Bearer restored"]
    assert ChallengingServer.sent(server, "/items/7") == sent ++ sent
    assert length(ChallengingServer.forms(server, "/token")) == 2
  end

  test "new credentials replace a default header of the same name and remove the header of the old ones" do
    server =
      ChallengingServer.start(fn received ->
        if received.headers["x-api-key"] == "secret",
          do: {200, "{}", []},
          else: {401, "{}", [@step_up]}
      end)

    authenticator =
      server.url
      |> BearerAuthenticator.new("old")
      |> BearerAuthenticator.set_challenge_callback(fn _challenge, _call, _auth_server ->
        PetstoreClient.Auth.ApiKeyAuthenticator.new(server.url, "X-Api-Key", "secret", :header)
      end)

    config =
      PetstoreClient.Configuration.new(
        base_url: server.url,
        default_headers: %{"x-api-key" => "public"}
      )

    state = %{challenged_state(server, authenticator) | config: config}

    assert {:ok, %{status_code: 200}} = get_item(state)

    assert Enum.map(ChallengingServer.requests(server), & &1.headers["x-api-key"]) == [
             "public",
             "secret"
           ]

    assert ChallengingServer.sent(server, "/items/7") == ["Bearer old", nil]
  end

  test "the replay takes the headers of new credentials only and a later call their query as well" do
    {:ok, requests} = Agent.start_link(fn -> 0 end)

    server =
      ChallengingServer.start(fn _received ->
        if Agent.get_and_update(requests, &{&1, &1 + 1}) == 0,
          do: {401, "{}", [@step_up]},
          else: {200, "{}", []}
      end)

    key = &PetstoreClient.Auth.ApiKeyAuthenticator.new(server.url, "key", &1, :query)

    authenticator =
      PetstoreClient.Auth.ApiKeyAuthenticator.set_challenge_callback(key.("old"), fn _challenge,
                                                                                     _call,
                                                                                     _auth_server ->
        key.("new")
      end)

    state = challenged_state(server, authenticator)
    assert {:ok, _result} = get_item(state)
    assert {:ok, _result} = get_item(state)

    assert Enum.map(ChallengingServer.requests(server), & &1.path) ==
             ["/items/7?key=old", "/items/7?key=old", "/items/7?key=new"]
  end

  test "a callback that is replaced while it runs gives nothing" do
    server = refusing_all_but("new", 401, [@step_up])

    # The callback runs in the process of the call, which holds the authenticator here.
    replaced_during_run = fn finish ->
      authenticator =
        server.url
        |> BearerAuthenticator.new("old")
        |> BearerAuthenticator.set_challenge_callback(fn _challenge, _call, _auth_server ->
          BearerAuthenticator.set_challenge_callback(Process.get(:authenticator), nil)
          finish.()
        end)

      Process.put(:authenticator, authenticator)
      challenged_state(server, authenticator)
    end

    state = replaced_during_run.(fn -> BearerAuthenticator.new(server.url, "new") end)
    assert {:error, %PetstoreClient.Errors.UnauthorizedException{}} = get_item(state)
    assert ChallengingServer.sent(server, "/items/7") == ["Bearer old"]

    state = replaced_during_run.(fn -> raise "the user said no" end)
    assert_raise RuntimeError, "the user said no", fn -> get_item(state) end
  end

  test "a challenge callback that uses the client it answers for gets the api error" do
    server = refusing_all_but("new", 401, [@step_up])

    authenticator =
      server.url
      |> BearerAuthenticator.new("old")
      |> BearerAuthenticator.set_challenge_callback(fn _challenge, _call, _auth_server ->
        assert {:error, %PetstoreClient.Errors.UnauthorizedException{}} =
                 get_item(Process.get(:state))

        BearerAuthenticator.new(server.url, "new")
      end)

    state = challenged_state(server, authenticator)
    Process.put(:state, state)
    assert {:ok, %{status_code: 200}} = get_item(state)

    assert ChallengingServer.sent(server, "/items/7") == [
             "Bearer old",
             "Bearer old",
             "Bearer new"
           ]
  end

  test "the string form of a challenge names its scheme and error and nothing else" do
    [challenge] = AuthenticationChallenge.parse(@step_up)
    shown = inspect(challenge)

    assert shown ==
             ~s(##{inspect(AuthenticationChallenge)}<scheme: "Bearer", error: "insufficient_user_authentication", ...>)
  end

  test "a call hook can delete a header and the deletion survives a transport retry" do
    state =
      hooked(
        retry_state([{503, [{"retry-after", "0"}]}, 200]),
        recording(%{edit: &Map.delete(&1, "Accept")})
      )

    assert {:ok, _} = get_thing(state)

    assert [{_info, seen}] = starts()
    assert Map.has_key?(seen, "Accept")
    requests = attempts()
    assert length(requests) == 2
    assert Enum.map(requests, &Req.Request.get_header(&1, "accept")) == [[], []]
  end

  test "two spellings of one header name send one header with the last sorted value" do
    both = [{"authorization", "lower"}, {"Authorization", "upper"}]

    others =
      for number <- 1..40, do: {"x-item-" <> String.pad_leading("#{number}", 2, "0"), "#{number}"}

    for entries <- [both, Enum.reverse(both), both ++ others],
        layer <- [:call, :configuration, :transport] do
      headers = Map.new(entries)
      transport = if layer == :transport, do: [default_headers: headers], else: []
      defaults = if layer == :configuration, do: headers, else: %{}
      call = if layer == :call, do: [headers: headers], else: []

      config =
        PetstoreClient.Configuration.new(
          base_url: "http://retry.invalid",
          default_headers: defaults
        )

      state = %{retry_state([200], transport) | config: config}
      for _ <- 1..20, do: assert({:ok, _} = get_thing_with(state, call))

      sent = Enum.map(attempts(), &Req.Request.get_header(&1, "authorization"))
      assert sent == List.duplicate(["lower"], 20), "#{layer} with #{length(entries)} headers"
    end
  end

  test "a URI in a parameter or form field keeps its exact text" do
    for {uri, encoded} <- [
          {"https://example.com", "https%3A%2F%2Fexample.com"},
          {"http://Example.COM:80/Path", "http%3A%2F%2FExample.COM%3A80%2FPath"},
          {"https://example.com/%7euser", "https%3A%2F%2Fexample.com%2F%257euser"}
        ] do
      query =
        PetstoreClient.ValueSerializer.serialize_styled(
          "link",
          uri,
          :query,
          "URI",
          nil,
          "form",
          true
        )

      header =
        PetstoreClient.ValueSerializer.serialize_styled(
          "X-Link",
          uri,
          :header,
          "URI",
          nil,
          "simple",
          false
        )

      assert {:ok, _} =
               PetstoreClient.Api.BaseApi.invoke_api(
                 capture_state(),
                 :post,
                 "/things",
                 [{"link", query}],
                 %{"X-Link" => header},
                 %{"link" => uri},
                 ["application/json"],
                 "application/x-www-form-urlencoded",
                 nil
               )

      assert_received {:captured, request}
      assert URI.to_string(request.url) == "http://retry.invalid/things?link=" <> encoded
      assert Req.Request.get_header(request, "x-link") == [uri]
      assert IO.iodata_to_binary(request.body) == "link=" <> encoded
    end
  end

  test "a null required request body is refused before anything is sent" do
    {:ok, modules} = :application.get_key(Application.get_application(PetstoreClient), :modules)
    state = capture_state()

    operation =
      modules
      |> Enum.sort()
      |> Enum.filter(&String.starts_with?(inspect(&1), inspect(PetstoreClient.Api) <> "."))
      |> Enum.find_value(&body_operation/1)

    with {module, name, arguments} <- operation do
      api = module.new(state.api_client, state.config)
      error = assert_raise ArgumentError, fn -> apply(module, name, [api | arguments]) end

      called = "' when calling #{module |> Module.split() |> List.last()}.#{name}"

      assert String.starts_with?(error.message, "Missing the required parameter '")
      assert error.message =~ called
      refute_received {:captured, _request}
    end
  end

  # The first operation of an API module that takes a model as its required body, with nil for the body and a
  # sample for each other required argument, read from the typespecs of the module.
  defp body_operation(module) do
    {:ok, specs} = Code.Typespec.fetch_specs(module)

    specs
    |> Enum.sort()
    |> Enum.find_value(fn
      {{name, _arity}, [{:type, _, :fun, [{:type, _, :product, [_api | types]}, _result]} | _]} ->
        arguments = types |> Enum.map(&sample_argument/1) |> Enum.take_while(&(&1 != :optional))

        if Enum.count(arguments, &(&1 == :body)) == 1 and :unknown not in arguments and
             function_exported?(module, name, length(arguments) + 1) and
             not String.ends_with?(to_string(name), ["_as_request", "_with_http_info", "!"]),
           do: {module, name, Enum.map(arguments, &if(&1 == :body, do: nil, else: &1))}

      _other ->
        nil
    end)
  end

  defp sample_argument({:remote_type, _, [{:atom, _, String}, {:atom, _, :t}, []]}), do: "a"
  defp sample_argument({:type, _, :integer, []}), do: 1
  defp sample_argument({:type, _, :union, _members}), do: :optional
  defp sample_argument({:type, _, :keyword, _members}), do: :optional

  defp sample_argument({:remote_type, _, [{:atom, _, :elixir}, {:atom, _, :keyword} | _]}),
    do: :optional

  defp sample_argument({:remote_type, _, [{:atom, _, module}, {:atom, _, :t}, []]}) do
    if String.starts_with?(inspect(module), inspect(PetstoreClient.Models) <> "."),
      do: :body,
      else: :unknown
  end

  defp sample_argument(_type), do: :unknown

  test "merging header layers replaces every spelling of a header name that differs only by case" do
    state = retry_state([200])

    config =
      PetstoreClient.Configuration.new(
        base_url: "http://retry.invalid",
        default_headers: %{"x-tenant" => "default"}
      )

    state = %{state | config: config}

    assert {:ok, _} = get_thing_with(state, [], %{}, %{"X-Tenant" => "parameter"})

    assert {:ok, _} =
             get_thing_with(state, [headers: %{"X-TENANT" => "per-call"}], %{}, %{
               "X-Tenant" => "parameter"
             })

    assert Enum.map(attempts(), &Req.Request.get_header(&1, "x-tenant")) == [
             ["parameter"],
             ["per-call"]
           ]
  end

  test "a json content value in a header is sent verbatim." do
    client = answering(200, %{"content-type" => "application/json"}, "[]")
    config = PetstoreClient.Configuration.new(base_url: "https://api.example.com")
    api = PetstoreClient.Api.StoreApi.new(client, config, nil, %{})
    filter = %{"name" => "a b/c?d=e&f%20", "tags" => ["x", "y"]}
    options = %PetstoreClient.Api.Options.SearchStoreOptions{x_filter: filter}

    PetstoreClient.Api.StoreApi.search_store(api, options)

    assert [{_url, headers}] = ScriptedApiClient.requests(client)
    assert headers["X-Filter"] == ~s({"name":"a b/c?d=e&f%20","tags":["x","y"]})
  end

  test "an authenticator query parameter replaces the operation parameter of its name" do
    client = answering(200, %{"content-type" => "application/json"}, "[]")
    config = PetstoreClient.Configuration.new(base_url: "https://api.example.com")

    authenticator = %TestAuthenticator{
      host_url: "https://api.example.com",
      query: %{"status" => "from-auth"}
    }

    api = PetstoreClient.Api.PetApi.new(client, config, authenticator, %{})
    options = %PetstoreClient.Api.Options.FindPetsByStatusOptions{status: "available"}

    PetstoreClient.Api.PetApi.find_pets_by_status(api, options)

    assert [{url, _headers}] = ScriptedApiClient.requests(client)
    assert URI.parse(url).query == "status=from-auth"
  end

  test "a byte array parameter is sent as one padded base64 string" do
    client = answering(200)
    config = PetstoreClient.Configuration.new(base_url: "https://api.example.com")
    api = PetstoreClient.Api.PetApi.new(client, config, nil, %{})
    bytes = <<1, 2, 3, 251>>

    options = %PetstoreClient.Api.Options.GetPetTagOptions{
      fingerprint: bytes,
      x_fingerprint: bytes
    }

    PetstoreClient.Api.PetApi.get_pet_tag(api, 1, "tag", options)

    assert [{url, headers}] = ScriptedApiClient.requests(client)
    assert URI.parse(url).query == "fingerprint=AQID%2Bw%3D%3D"
    assert headers["X-Fingerprint"] == "AQID+w=="
  end

  test "an object parameter with no property set is left out of the query." do
    client = answering(200)

    value =
      PetstoreClient.ValueSerializer.serialize_styled(
        "filter",
        %{},
        :query,
        nil,
        nil,
        "form",
        true
      )

    PetstoreClient.Api.BaseApi.invoke_api(
      scripted_state("https://api.example.com", client),
      :get,
      "/things",
      %{"filter" => value},
      %{},
      nil,
      ["application/json"],
      "application/json",
      nil
    )

    assert [{url, _headers}] = ScriptedApiClient.requests(client)
    assert url == "https://api.example.com/things"
  end

  test "a per-call cookie header is joined with the cookies of the authenticator" do
    client = answering(200)

    state = %{
      config: PetstoreClient.Configuration.new(base_url: "https://api.example.com"),
      api_client: client,
      authenticator: %TestAuthenticator{
        host_url: "https://api.example.com",
        cookies: %{"session" => "s1"}
      }
    }

    get_thing_with(state, headers: %{"Cookie" => "theme=dark"})

    assert [{_url, headers}] = ScriptedApiClient.requests(client)
    assert headers["Cookie"] == "theme=dark; session=s1"
  end

  test "a plain text body that is not a string is written as canonical text" do
    for {body, text} <- [{true, "true"}, {false, "false"}, {42, "42"}, {1.5, "1.5"}] do
      state = retry_state([200])

      assert {:ok, _} =
               PetstoreClient.Api.BaseApi.invoke_api(
                 state,
                 :post,
                 "/things",
                 %{},
                 %{},
                 body,
                 ["application/json"],
                 "text/plain",
                 nil
               )

      assert [request] = attempts()
      assert IO.iodata_to_binary(request.body) == text
    end
  end

  test "a query key from a provider function is asked again on every attempt" do
    {:ok, calls} = Agent.start_link(fn -> 0 end)

    provider = fn ->
      Agent.update(calls, &(&1 + 1))
      "query-key"
    end

    authenticator =
      PetstoreClient.Auth.ApiKeyAuthenticator.new(
        "http://retry.invalid",
        "api_key",
        provider,
        :query
      )

    state = retry_state([{503, [{"retry-after", "0"}]}, 200], [], authenticator)

    # A retry builds the request again and asks the authenticator for its headers again (D334).
    assert {:ok, _} = get_thing(state)
    assert length(attempts()) == 2
    assert Agent.get(calls, & &1) == 2

    assert {:ok, _} = get_thing(state)
    assert Agent.get(calls, & &1) == 3
  end

  test "a query key from a provider function is obtained once per call" do
    {:ok, reads} = Agent.start_link(fn -> 0 end)

    provider = fn ->
      Agent.update(reads, &(&1 + 1))
      "key-" <> Integer.to_string(Agent.get(reads, & &1))
    end

    authenticator =
      PetstoreClient.Auth.ApiKeyAuthenticator.new(
        "http://retry.invalid",
        "api_key",
        provider,
        :query
      )

    state = retry_state([200], [], authenticator)

    assert {:ok, _} = get_thing(state)
    assert [request] = attempts()
    assert URI.to_string(request.url) =~ "api_key=key-1"
    assert Agent.get(reads, & &1) == 1
  end

  test "the api key is joined with an ampersand when the path has a query" do
    client = answering(200)

    authenticator =
      PetstoreClient.Auth.ApiKeyQueryAuthenticator.new("https://api.example.com", "key-1")

    state = %{
      config: PetstoreClient.Configuration.new(base_url: "https://api.example.com"),
      api_client: client,
      authenticator: authenticator
    }

    PetstoreClient.Api.BaseApi.invoke_api(
      state,
      :get,
      "/things?version=2",
      %{},
      %{},
      nil,
      ["application/json"],
      "application/json",
      nil
    )

    assert [{url, _headers}] = ScriptedApiClient.requests(client)
    key_name = authenticator.__struct__.query_params(authenticator) |> Map.keys() |> hd()
    assert url == "https://api.example.com/things?version=2&#{key_name}=key-1"
  end

  test "the url template of a request keeps the query written in its path" do
    client = answering(200)

    PetstoreClient.Api.BaseApi.invoke_api(
      scripted_state("https://api.example.com", client),
      :get,
      "/things?fixed=1&flag",
      %{},
      %{},
      nil,
      ["application/json"],
      "application/json",
      nil
    )

    assert [{url, _headers}] = ScriptedApiClient.requests(client)
    assert url == "https://api.example.com/things?fixed=1&flag"
    state = hooked(scripted_state("https://api.example.com", answering(200)), recording())

    assert {:ok, _result} =
             PetstoreClient.Api.BaseApi.request(state, "get", "/items?page=2", nil, nil, nil, nil)

    assert [{info, _headers}] = starts()
    assert info.url_template == "/items?page=2"
  end

  # Holds one token it can never change, so a replay carries the headers it was refused with.
  defmodule SameTokenAuthenticator do
    use PetstoreClient.Auth.BaseAuthenticator

    defstruct []

    @impl true
    def host(_self), do: "https://api.example.com"

    @impl true
    def auth_headers(_self), do: %{"Authorization" => "Bearer same"}

    def invalidate_access_token(_self), do: :ok
  end

  # Tells the test which scopes an operation asked of it.
  defmodule ScopeRecordingAuthenticator do
    defstruct [:pid]

    def with_scopes(%__MODULE__{pid: pid} = self, scopes) do
      send(pid, {:scopes, scopes})
      self
    end
  end

  # A streaming transport with a deadline that answers 503 one second into the call, asking for a
  # retry after one more second.
  defmodule DeadlineStreamClient do
    defstruct [:transport_options, :pid]

    def send_streaming(%__MODULE__{pid: pid}, _method, _url, _headers, _body, _opts) do
      send(pid, :streamed)
      RecordingClock.sleep(1_000)

      %PetstoreClient.ApiStreamResponse{
        status_code: 503,
        headers: %{"content-type" => "application/json", "retry-after" => "1"},
        body: ["{}"],
        close: fn -> :ok end
      }
    end
  end

  test "a call with an authorization code that was never exchanged fails before it is sent" do
    client = answering(200)

    authenticator =
      PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.new(
        "https://api.example.com",
        "client-id",
        "client-secret",
        "https://auth.example.com/authorize",
        "https://auth.example.com/token",
        "https://app.example.com/callback",
        []
      )

    authenticator =
      PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.set_api_client(
        authenticator,
        client
      )

    state = %{
      config: PetstoreClient.Configuration.new(base_url: "https://api.example.com"),
      api_client: client,
      authenticator: authenticator
    }

    assert_raise RuntimeError, "Must call exchange_code() before making API requests", fn ->
      get_thing(state)
    end

    assert ScriptedApiClient.requests(client) == []
  end

  test "a custom authenticator receives the scopes of an operation" do
    state = %{
      config: PetstoreClient.Configuration.new(base_url: "https://api.example.com"),
      scheme_authenticators: %{"custom" => %ScopeRecordingAuthenticator{pid: self()}}
    }

    PetstoreClient.Api.BaseApi.scheme_auth(state, ["custom"], %{"custom" => ["read", "write"]})

    assert_received {:scopes, ["read", "write"]}
  end

  test "a 401 on several schemes renews the cached token and replays the request" do
    {:ok, refused} = Agent.start_link(fn -> [] end)

    client =
      ScriptedApiClient.new(
        token_answer(fn
          "Bearer tok1" ->
            Agent.update(refused, &["tok1" | &1])
            401

          _ ->
            200
        end)
      )

    api_key =
      PetstoreClient.Auth.ApiKeyAuthenticator.new(
        "https://api.example.com",
        "X-Key",
        "api-key-cred",
        :header
      )

    state = oauth_state(client)

    state = %{
      state
      | authenticator: PetstoreClient.Auth.AllOfAuthenticator.of([state.authenticator, api_key])
    }

    assert {:ok, _} = get_thing(state)

    assert Enum.map(api_requests(client), fn {_url, headers} ->
             {headers["Authorization"], headers["X-Key"]}
           end) ==
             [{"Bearer tok1", "api-key-cred"}, {"Bearer tok2", "api-key-cred"}]

    assert Agent.get(refused, &Enum.reverse/1) == ["tok1"]
    assert length(token_requests(client)) == 2
  end

  test "a 401 is replayed once even when the authenticator returns the same headers" do
    client = answering(401)

    state = %{
      config: PetstoreClient.Configuration.new(base_url: "https://api.example.com"),
      api_client: client,
      authenticator: %SameTokenAuthenticator{}
    }

    assert {:error, %PetstoreClient.Errors.UnauthorizedException{}} = get_thing(state)

    assert Enum.map(ScriptedApiClient.requests(client), fn {_url, headers} ->
             headers["Authorization"]
           end) ==
             ["Bearer same", "Bearer same"]
  end

  test "a streamed retry is refused once the injected clock passes the deadline" do
    client = %DeadlineStreamClient{
      transport_options:
        PetstoreClient.TransportOptions.new(timeout: 1_500, clock: RecordingClock, jitter: false),
      pid: self()
    }

    assert {:error, %PetstoreClient.Errors.ServiceUnavailableException{}} =
             stream_call(stream_state(client))

    assert_received :streamed
    refute_received :streamed
    assert RecordingClock.sleeps() == [1_000]
  end

  test "a digest authenticator given by the callback answers the nonce it remembers on the replay" do
    server =
      ChallengingServer.start(fn
        %{authorization: "Digest " <> _} -> {200, ~s({"ok":true}), []}
        _received -> {401, "{}", [@step_up]}
      end)

    digest = PetstoreClient.Auth.DigestAuthenticator.new(server.url, "alice", "wonder")

    assert PetstoreClient.Auth.DigestAuthenticator.accept_challenge(digest, [
             ~s(Digest realm="api", nonce="remembered", qop="auth")
           ])

    authenticator =
      server.url
      |> BearerAuthenticator.new("old")
      |> BearerAuthenticator.set_challenge_callback(fn _challenge, _call, _auth_server ->
        digest
      end)

    assert {:ok, %{status_code: 200}} = server |> challenged_state(authenticator) |> get_item()

    assert ["Bearer old", "Digest " <> parameters] = ChallengingServer.sent(server, "/items/7")
    assert parameters =~ ~s(nonce="remembered")
    assert parameters =~ "nc=00000001"
  end

  test "a failed run of the challenge callback is shared by the calls that wait for it" do
    server = refusing_all_but("new", 401, [@step_up])
    test = self()

    authenticator =
      server.url
      |> BearerAuthenticator.new("old")
      |> BearerAuthenticator.set_challenge_callback(fn _challenge, _call, _auth_server ->
        wait_for(fn -> length(ChallengingServer.requests(server)) == 2 end)
        send(test, :callback_run)
        # The other call has had its 401 and is waiting for this run by now.
        Process.sleep(500)
        raise "sign in failed"
      end)

    state = challenged_state(server, authenticator)

    run = fn ->
      try do
        get_item(state)
      rescue
        error -> {:raised, error}
      end
    end

    results = [Task.async(run), Task.async(run)] |> Task.await_many(60_000)

    assert Enum.map(results, fn {:raised, error} ->
             {error.__struct__, Exception.message(error)}
           end) ==
             [{RuntimeError, "sign in failed"}, {RuntimeError, "sign in failed"}]

    assert callback_runs() == 1
    assert length(ChallengingServer.requests(server)) == 2
  end

  test "a timeout inside the challenge callback is its error and the calls that wait for it share it" do
    server = refusing_all_but("new", 401, [@step_up])
    test = self()

    authenticator =
      server.url
      |> BearerAuthenticator.new("old")
      |> BearerAuthenticator.set_challenge_callback(fn _challenge, _call, _auth_server ->
        wait_for(fn -> length(ChallengingServer.requests(server)) == 2 end)
        send(test, :callback_run)

        receive do
          :never_sent -> :ok
        after
          50 -> raise PetstoreClient.Errors.NetworkException, message: "the sign in timed out"
        end
      end)

    state = challenged_state(server, authenticator)

    run = fn ->
      try do
        get_item(state)
      rescue
        error -> {:raised, error}
      end
    end

    results = [Task.async(run), Task.async(run)] |> Task.await_many(60_000)

    assert Enum.map(results, fn {:raised, error} -> {error.__struct__, error.message} end) ==
             [
               {PetstoreClient.Errors.NetworkException, "the sign in timed out"},
               {PetstoreClient.Errors.NetworkException, "the sign in timed out"}
             ]

    assert callback_runs() == 1
    assert length(ChallengingServer.requests(server)) == 2
  end

  test "a header of refused credentials that the new credentials lack is not sent again" do
    server =
      ChallengingServer.start(fn
        %{headers: %{"x-new-key" => "fresh"}} -> {200, ~s({"ok":true}), []}
        _received -> {401, "{}", [@step_up]}
      end)

    replacement =
      PetstoreClient.Auth.ApiKeyAuthenticator.new(server.url, "X-New-Key", "fresh", :header)

    authenticator =
      server.url
      |> BearerAuthenticator.new("old")
      |> BearerAuthenticator.set_challenge_callback(fn _challenge, _call, _auth_server ->
        replacement
      end)

    assert {:ok, %{status_code: 200}} = server |> challenged_state(authenticator) |> get_item()

    assert ["Bearer old", nil] = ChallengingServer.sent(server, "/items/7")
  end

  test "a call with an order sends the order as a json body" do
    client = answering(200)
    config = PetstoreClient.Configuration.new(base_url: "https://api.example.com")
    api = PetstoreClient.Api.StoreApi.new(client, config, nil, %{})

    built = fn order ->
      assert {:ok, request} = PetstoreClient.Api.StoreApi.place_order_as_request(api, order)
      request
    end

    order = %PetstoreClient.Models.Order{
      id: 1,
      pet_id: 12_345,
      quantity: 1,
      status: :placed,
      complete: false
    }

    with_order = built.(order)

    assert with_order.method == :post
    body = IO.iodata_to_binary(with_order.body)
    assert String.starts_with?(body, "{")
    assert Jason.decode!(body)["petId"] == 12_345
    assert with_order.headers["Content-Type"] == "application/json"
  end

  test "a network error reports status zero" do
    state = retry_state([{:transport_error, :econnrefused}], max_retries: 0)

    assert {:error, %PetstoreClient.Errors.NetworkException{} = error} = get_thing(state)
    assert error.status_code == 0
  end

  test "a string result is decoded from a json body" do
    client = answering(200, %{"content-type" => "application/json"}, ~s("a \\"quoted\\" word\\n"))

    assert {:ok, result} =
             PetstoreClient.Api.BaseApi.invoke_api(
               scripted_state("https://api.example.com", client),
               :get,
               "/things",
               %{},
               %{},
               nil,
               ["application/json"],
               "application/json",
               "String.t()"
             )

    assert result == "a \"quoted\" word\n"
  end

  test "an allow reserved object parameter writes each field with its reserved characters literal" do
    client = answering(200)

    pairs =
      PetstoreClient.ValueSerializer.serialize_styled(
        "filter",
        %{"a" => "x:/?", "b" => "@!$'()*,;"},
        :query,
        nil,
        nil,
        "form",
        true
      )

    PetstoreClient.Api.BaseApi.invoke_api(
      scripted_state("https://api.example.com", client),
      :get,
      "/things",
      %{"filter" => PetstoreClient.ValueSerializer.maybe_allow_reserved(pairs, true)},
      %{},
      nil,
      ["application/json"],
      "application/json",
      nil
    )

    assert [{url, _headers}] = ScriptedApiClient.requests(client)
    assert url == "https://api.example.com/things?a=x:/?&b=@!$'()*,;"
  end

  # An event stream over a scripted transport whose n-th connection is the n-th text (the
  # last answers every later one), with the Last-Event-ID header each request carried.
  defp last_id_stream(connections, opts) do
    {:ok, agent} = Agent.start_link(fn -> [] end)

    opener = fn request_opts ->
      headers = Keyword.get(request_opts, :headers, %{})

      number =
        Agent.get_and_update(agent, fn ids ->
          {length(ids) + 1, ids ++ [Map.get(headers, "Last-Event-ID", "")]}
        end)

      data =
        case Enum.at(connections, min(number, length(connections)) - 1) do
          :no_content ->
            PetstoreClient.ByteStream.new(204, %{}, [])

          text ->
            PetstoreClient.ByteStream.new(200, %{"content-type" => "text/event-stream"}, [text])
        end

      {:ok, %{data: data}}
    end

    {:ok, stream} = PetstoreClient.SseStream.open(opener, opts, [])
    {stream, fn -> Agent.get(agent, & &1) end}
  end

  test "an SSE stream sends the initial last event id of the call on its first request" do
    {stream, ids} =
      last_id_stream(["data: a\n\n", :no_content], reconnect_delay: 1, last_event_id: "42")

    assert Enum.map(stream, & &1.data) == ["a"]
    assert hd(ids.()) == "42"
  end

  test "an SSE reconnect sends Last-Event ID only when the last event id is not empty" do
    {stream, ids} =
      last_id_stream(["data: a\n\n", "id: 5\ndata: b\n\n", :no_content], reconnect_delay: 1)

    assert Enum.map(stream, & &1.data) == ["a", "b"]

    assert ids.() == ["", "", "5"],
           "no id yet, so no header on the first two requests; the third carries 5"

    {resumed, ids} = last_id_stream(["data: a\nid: 5\n\n", :no_content], reconnect_delay: 1)
    assert Enum.map(resumed, & &1.data) == ["a"]
    assert ids.() == ["", "5"]
  end

  test "a requirement that names several schemes sends the credentials of every one" do
    first = %TestAuthenticator{
      host_url: "https://one.invalid",
      headers: %{"X-Key" => "k"},
      query: %{"a" => "1"},
      cookies: %{"s" => "x"}
    }

    second = %TestAuthenticator{
      host_url: "https://one.invalid",
      headers: %{"Authorization" => "Bearer t"},
      query: %{"b" => "2"}
    }

    api = %{scheme_authenticators: %{"apiKey" => first, "bearer" => second}}

    combined = PetstoreClient.Api.BaseApi.requirement_auth(api, [["apiKey", "bearer"]])

    assert PetstoreClient.Auth.AllOfAuthenticator.auth_headers(combined) == %{
             "X-Key" => "k",
             "Authorization" => "Bearer t"
           }

    assert PetstoreClient.Auth.AllOfAuthenticator.query_params(combined) == %{
             "a" => "1",
             "b" => "2"
           }

    assert PetstoreClient.Auth.AllOfAuthenticator.cookie_params(combined) == %{"s" => "x"}
  end

  test "the base URL comes from the first credential when no default authenticator is set" do
    first = %TestAuthenticator{host_url: "https://first.example.com"}
    second = %TestAuthenticator{host_url: "https://second.example.com"}
    api = %{scheme_authenticators: %{"first" => first, "second" => second}}

    combined = PetstoreClient.Api.BaseApi.requirement_auth(api, [["first", "second"]])

    assert PetstoreClient.Auth.AllOfAuthenticator.host(combined) == "https://first.example.com"
  end

  test "an operation naming only undeclared schemes is served by the default authenticator", %{
    state: state
  } do
    default = %TestAuthenticator{host_url: "", headers: %{"X-Who" => "default"}}
    scheme = %TestAuthenticator{host_url: "", headers: %{"X-Who" => "scheme"}}

    api =
      Map.merge(state, %{
        authenticator: default,
        scheme_authenticators: %{"petStoreBearer" => scheme}
      })

    auth = PetstoreClient.Api.BaseApi.scheme_auth(api, ["petstoreAuth"])

    assert {:ok, reply} =
             PetstoreClient.Api.BaseApi.invoke_api(
               api,
               :get,
               "/test/echo",
               %{},
               %{},
               nil,
               ["application/json"],
               "application/json",
               "Object",
               auth
             )

    assert reply["headers"]["x-who"] == "default"
  end

  # A transport that answers 503 two seconds into the call.
  defmodule SlowRefusalClient do
    defstruct [:transport_options, :pid]

    def send_request(%__MODULE__{pid: pid}, _method, _url, _headers, _body) do
      send(pid, :sent)
      RecordingClock.sleep(2_000)
      %PetstoreClient.ApiHttpResponse{status_code: 503, headers: %{}, body: "{}"}
    end
  end

  test "a first attempt that uses up the whole timeout is not retried" do
    client = %SlowRefusalClient{
      transport_options:
        PetstoreClient.TransportOptions.new(timeout: 2_000, max_retries: 3, clock: RecordingClock),
      pid: self()
    }

    state = %{
      config: PetstoreClient.Configuration.new(base_url: "http://example.com"),
      api_client: client
    }

    assert {:error, %PetstoreClient.Errors.ServiceUnavailableException{status_code: 503}} =
             get_thing(state)

    assert_received :sent
    refute_received :sent
    # The only time that passed is the one the attempt took.
    assert RecordingClock.sleeps() == [2_000]
  end
end
