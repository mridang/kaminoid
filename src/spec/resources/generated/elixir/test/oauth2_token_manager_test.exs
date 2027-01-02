defmodule PetstoreClient.Auth.OAuth.OAuth2TokenManagerTest do
  use ExUnit.Case, async: true

  # A clock the test moves forward itself. Its state is the named agent `FakeClock`, started per
  # test, so the module is not run concurrently.
  defmodule FakeClock do
    @behaviour PetstoreClient.Clock

    def start do
      Agent.start_link(fn -> %{elapsed_ms: 0, wall_step_ms: 0, pauses: []} end, name: __MODULE__)
    end

    def reset,
      do: Agent.update(__MODULE__, fn _ -> %{elapsed_ms: 0, wall_step_ms: 0, pauses: []} end)

    def advance(milliseconds) do
      Agent.update(__MODULE__, &%{&1 | elapsed_ms: &1.elapsed_ms + milliseconds})
    end

    # Steps the wall clock alone, as an operator or a time service does; the monotonic reading stays.
    def step_wall(milliseconds) do
      Agent.update(__MODULE__, &%{&1 | wall_step_ms: &1.wall_step_ms + milliseconds})
    end

    def pauses, do: Agent.get(__MODULE__, & &1.pauses)

    @impl true
    def now do
      state = Agent.get(__MODULE__, & &1)

      DateTime.add(
        ~U[2024-01-01 00:00:00Z],
        div(state.elapsed_ms + state.wall_step_ms, 1000),
        :second
      )
    end

    @impl true
    def monotonic_ms, do: Agent.get(__MODULE__, & &1.elapsed_ms)

    @impl true
    def sleep(milliseconds) do
      Agent.update(__MODULE__, fn state ->
        %{
          state
          | elapsed_ms: state.elapsed_ms + milliseconds,
            pauses: state.pauses ++ [div(milliseconds, 1000)]
        }
      end)

      :ok
    end
  end

  defmodule FakeApiClient do
    defstruct [:agent, clock: nil]

    def new(responses) do
      {:ok, agent} =
        Agent.start_link(fn ->
          %{
            responses: responses,
            last_url: nil,
            last_body: nil,
            last_headers: nil,
            bodies: [],
            call_count: 0
          }
        end)

      %__MODULE__{agent: agent}
    end

    # A queued exception is raised instead of answered, to simulate a
    # transport failure.
    def send_request(%__MODULE__{agent: agent}, _method, url, headers, body) do
      response =
        Agent.get_and_update(agent, fn state ->
          [response | rest] = state.responses

          new_state = %{
            state
            | responses: rest,
              last_url: url,
              last_body: body,
              last_headers: headers,
              bodies: state.bodies ++ [body],
              call_count: state.call_count + 1
          }

          {response, new_state}
        end)

      if is_exception(response), do: raise(response), else: response
    end

    def last_url(%__MODULE__{agent: agent}), do: Agent.get(agent, & &1.last_url)
    def last_body(%__MODULE__{agent: agent}), do: Agent.get(agent, & &1.last_body)
    def last_headers(%__MODULE__{agent: agent}), do: Agent.get(agent, & &1.last_headers)
    def bodies(%__MODULE__{agent: agent}), do: Agent.get(agent, & &1.bodies)
    def call_count(%__MODULE__{agent: agent}), do: Agent.get(agent, & &1.call_count)
  end

  defmodule CountingApiClient do
    @moduledoc """
    Always returns the same access-token response, but counts calls. Used to
    assert single-flight refresh under concurrent load.
    """

    defstruct [:agent]

    def new do
      {:ok, agent} = Agent.start_link(fn -> 0 end)
      %__MODULE__{agent: agent}
    end

    def send_request(%__MODULE__{agent: agent}, _method, _url, _headers, _body) do
      Agent.update(agent, &(&1 + 1))
      # Simulate a slow OP so concurrent callers genuinely race.
      Process.sleep(50)

      %PetstoreClient.ApiHttpResponse{
        status_code: 200,
        body: Jason.encode!(%{"access_token" => "shared-tok", "expires_in" => 3600})
      }
    end

    def call_count(%__MODULE__{agent: agent}), do: Agent.get(agent, & &1)
  end

  defmodule NumberingCountingApiClient do
    @moduledoc """
    Hands out tok1, tok2, ... on successive calls and counts them, so the
    single-flight refetch test can assert how many round-trips occurred.
    """

    defstruct [:agent]

    def new do
      {:ok, agent} = Agent.start_link(fn -> 0 end)
      %__MODULE__{agent: agent}
    end

    def send_request(%__MODULE__{agent: agent}, _method, _url, _headers, _body) do
      n = Agent.get_and_update(agent, fn count -> {count + 1, count + 1} end)
      # Simulate a slow OP so concurrent callers genuinely race.
      Process.sleep(50)

      %PetstoreClient.ApiHttpResponse{
        status_code: 200,
        body: Jason.encode!(%{"access_token" => "tok#{n}", "expires_in" => 3600})
      }
    end

    def call_count(%__MODULE__{agent: agent}), do: Agent.get(agent, & &1)
  end

  defmodule HeldApiClient do
    @moduledoc """
    A token endpoint that says when a request arrived and answers it when the
    test says so.
    """

    defstruct [:test]

    def send_request(%__MODULE__{test: test}, _method, _url, _headers, _body) do
      send(test, {:token_request, self()})

      receive do
        {:answer, session} ->
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body:
              Jason.encode!(%{
                "access_token" => session <> "-tok",
                "refresh_token" => session <> "-ref"
              })
          }

        :fail ->
          %PetstoreClient.ApiHttpResponse{
            status_code: 400,
            body: Jason.encode!(%{"error" => "invalid_grant"})
          }
      end
    end
  end

  defmodule ExpiringHeldApiClient do
    defstruct [:test]

    def send_request(%__MODULE__{test: test}, _method, _url, _headers, _body) do
      send(test, {:token_request, self()})

      session =
        receive do
          {:answer, session} -> session
        end

      %PetstoreClient.ApiHttpResponse{
        status_code: 200,
        body: Jason.encode!(%{"access_token" => session <> "-tok", "expires_in" => 3600})
      }
    end
  end

  defmodule NoRedirectCapturingClient do
    @moduledoc """
    Exports `send_request/6` so the token manager exercises its
    `function_exported?(mod, :send_request, 6)` branch and propagates the
    `no_redirect: true` option. Captures the received options for assertion.
    """

    defstruct [:opts_agent]

    def new(opts_agent), do: %__MODULE__{opts_agent: opts_agent}

    def send_request(%__MODULE__{opts_agent: opts_agent}, _method, _url, _headers, _body, opts) do
      Agent.update(opts_agent, fn _ -> opts end)

      %PetstoreClient.ApiHttpResponse{
        status_code: 200,
        body: Jason.encode!(%{"access_token" => "tok", "expires_in" => 3600})
      }
    end
  end

  # A token manager that sends its token requests over the wire through the
  # SDK's own transport.
  defp token_manager_on_wire do
    {:ok, manager} = PetstoreClient.Auth.OAuth.OAuth2TokenManager.start_link()

    client =
      PetstoreClient.DefaultApiClient.new(
        PetstoreClient.TransportOptions.new(max_retries: 0, timeout: 30_000)
      )

    :ok = PetstoreClient.Auth.OAuth.OAuth2TokenManager.set_api_client(manager, client)
    manager
  end

  # A token endpoint on a local socket. The n-th request gets the n-th action:
  # `{:reply, body}` answers 200 with the JSON body, `:hold` never answers and
  # reports `{:token_peer, n, result}` once the client drops the connection.
  # Each request is reported to the test as `{:token_request, n}`.
  defp start_token_server(actions) do
    owner = self()
    {:ok, listen} = :gen_tcp.listen(0, [:binary, packet: :raw, active: false, reuseaddr: true])
    {:ok, port} = :inet.port(listen)
    spawn_link(fn -> serve_tokens(listen, owner, actions, 1) end)
    {listen, "http://127.0.0.1:#{port}/token"}
  end

  defp serve_tokens(listen, owner, actions, n) do
    case :gen_tcp.accept(listen) do
      {:ok, socket} ->
        action = Enum.at(actions, n - 1, :hold)
        handler = spawn(fn -> answer_token(socket, owner, n, action) end)
        :ok = :gen_tcp.controlling_process(socket, handler)
        serve_tokens(listen, owner, actions, n + 1)

      {:error, _closed} ->
        :ok
    end
  end

  defp answer_token(socket, owner, n, action) do
    :ok = read_token_request(socket, "")
    send(owner, {:token_request, n})

    case action do
      {:reply, body} ->
        :gen_tcp.send(
          socket,
          "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: #{byte_size(body)}\r\nConnection: close\r\n\r\n" <>
            body
        )

        :gen_tcp.close(socket)

      :hold ->
        watch_token_peer(socket, owner, n)
    end
  end

  # Reads the whole request (the head and a body of its Content-Length), so the
  # answer is never sent over unread bytes.
  defp read_token_request(socket, acc) do
    case String.split(acc, "\r\n\r\n", parts: 2) do
      [head, body] ->
        if byte_size(body) >= content_length(head), do: :ok, else: read_more(socket, acc)

      [_partial] ->
        read_more(socket, acc)
    end
  end

  defp read_more(socket, acc) do
    {:ok, data} = :gen_tcp.recv(socket, 0, 5_000)
    read_token_request(socket, acc <> data)
  end

  defp content_length(head) do
    case Regex.run(~r/content-length:\s*(\d+)/i, head) do
      [_line, length] -> String.to_integer(length)
      nil -> 0
    end
  end

  defp watch_token_peer(socket, owner, n) do
    case :gen_tcp.recv(socket, 0, 10_000) do
      {:ok, _more} -> watch_token_peer(socket, owner, n)
      result -> send(owner, {:token_peer, n, result})
    end
  end

  describe "OAuth2TokenManager" do
    test "extracts access token from response" do
      fake_client =
        FakeApiClient.new([
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body: Jason.encode!(%{"access_token" => "tok123", "expires_in" => 3600})
          }
        ])

      {:ok, manager} = PetstoreClient.Auth.OAuth.OAuth2TokenManager.start_link()
      PetstoreClient.Auth.OAuth.OAuth2TokenManager.set_api_client(manager, fake_client)

      token =
        PetstoreClient.Auth.OAuth.OAuth2TokenManager.get_access_token(
          manager,
          "https://auth.example.com/token",
          %{"grant_type" => "client_credentials"}
        )

      assert token == "tok123"
    end

    test "the token manager stores the refresh token from a token response" do
      fake_client =
        FakeApiClient.new([
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body:
              Jason.encode!(%{
                "access_token" => "tok1",
                "refresh_token" => "ref1",
                "expires_in" => 3600
              })
          }
        ])

      {:ok, manager} = PetstoreClient.Auth.OAuth.OAuth2TokenManager.start_link()
      PetstoreClient.Auth.OAuth.OAuth2TokenManager.set_api_client(manager, fake_client)

      PetstoreClient.Auth.OAuth.OAuth2TokenManager.get_access_token(
        manager,
        "https://auth.example.com/token",
        %{"grant_type" => "authorization_code"}
      )

      assert PetstoreClient.Auth.OAuth.OAuth2TokenManager.refresh_token(manager) == "ref1"
    end

    test "returns cached token when not expired" do
      fake_client =
        FakeApiClient.new([
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body: Jason.encode!(%{"access_token" => "tok1", "expires_in" => 3600})
          }
        ])

      {:ok, manager} = PetstoreClient.Auth.OAuth.OAuth2TokenManager.start_link()
      PetstoreClient.Auth.OAuth.OAuth2TokenManager.set_api_client(manager, fake_client)

      params = %{"grant_type" => "client_credentials"}
      token_url = "https://auth.example.com/token"

      first =
        PetstoreClient.Auth.OAuth.OAuth2TokenManager.get_access_token(manager, token_url, params)

      second =
        PetstoreClient.Auth.OAuth.OAuth2TokenManager.get_access_token(manager, token_url, params)

      assert first == "tok1"
      assert second == "tok1"
    end

    test "set access token bypasses endpoint" do
      {:ok, manager} = PetstoreClient.Auth.OAuth.OAuth2TokenManager.start_link()
      PetstoreClient.Auth.OAuth.OAuth2TokenManager.set_access_token(manager, "manual-token")

      token =
        PetstoreClient.Auth.OAuth.OAuth2TokenManager.get_access_token(
          manager,
          "https://auth.example.com/token",
          %{}
        )

      assert token == "manual-token"
    end

    test "replacing the access token while others read headers is race free and each read sees one token" do
      first = String.duplicate("a", 512)
      second = String.duplicate("b", 512)
      final = String.duplicate("c", 512)
      url = "https://auth.example.com/token"

      {:ok, manager} = PetstoreClient.Auth.OAuth.OAuth2TokenManager.start_link()
      PetstoreClient.Auth.OAuth.OAuth2TokenManager.set_access_token(manager, first)

      readers =
        for _ <- 1..20 do
          Task.async(fn ->
            for _ <- 1..50 do
              PetstoreClient.Auth.OAuth.OAuth2TokenManager.get_access_token(manager, url, %{})
            end
          end)
        end

      writer =
        Task.async(fn ->
          for i <- 1..200 do
            PetstoreClient.Auth.OAuth.OAuth2TokenManager.set_access_token(
              manager,
              Enum.at([first, second], rem(i, 2))
            )
          end
        end)

      Task.await(writer, 5_000)
      reads = readers |> Enum.flat_map(&Task.await(&1, 5_000))

      assert Enum.all?(reads, &(&1 in [first, second]))

      PetstoreClient.Auth.OAuth.OAuth2TokenManager.set_access_token(manager, final)

      assert PetstoreClient.Auth.OAuth.OAuth2TokenManager.get_access_token(manager, url, %{}) ==
               final
    end

    test "invalidate access token forces refetch" do
      fake_client =
        FakeApiClient.new([
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body: Jason.encode!(%{"access_token" => "tok1", "expires_in" => 3600})
          },
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body: Jason.encode!(%{"access_token" => "tok2", "expires_in" => 3600})
          }
        ])

      {:ok, manager} = PetstoreClient.Auth.OAuth.OAuth2TokenManager.start_link()
      PetstoreClient.Auth.OAuth.OAuth2TokenManager.set_api_client(manager, fake_client)

      params = %{"grant_type" => "client_credentials"}
      token_url = "https://auth.example.com/token"

      first =
        PetstoreClient.Auth.OAuth.OAuth2TokenManager.get_access_token(manager, token_url, params)

      PetstoreClient.Auth.OAuth.OAuth2TokenManager.invalidate_access_token(manager)

      second =
        PetstoreClient.Auth.OAuth.OAuth2TokenManager.get_access_token(manager, token_url, params)

      assert first == "tok1"
      assert second == "tok2"
      assert FakeApiClient.call_count(fake_client) == 2
    end

    test "a call without an injected api client raises an error" do
      {:ok, manager} = PetstoreClient.Auth.OAuth.OAuth2TokenManager.start_link()

      err =
        assert_raise RuntimeError, fn ->
          PetstoreClient.Auth.OAuth.OAuth2TokenManager.get_access_token(
            manager,
            "https://auth.example.com/token",
            %{"grant_type" => "client_credentials"}
          )
        end

      # A wrong call order is not an SDK error.
      refute PetstoreClient.Errors.OpenAPIException.open_api_error?(err)
    end

    test "only the refused token is dropped and a newer one is kept" do
      alias PetstoreClient.Auth.OAuth.OAuth2TokenManager

      {:ok, manager} = OAuth2TokenManager.start_link()
      OAuth2TokenManager.set_api_client(manager, NumberingCountingApiClient.new())
      url = "http://localhost:8080/oauth/token"

      served =
        for refused <- ["none", "older", "tok1", "tok1"] do
          OAuth2TokenManager.invalidate_refused_token(manager, refused)

          OAuth2TokenManager.get_access_token(manager, url, %{
            "grant_type" => "client_credentials"
          })
        end

      assert served == ["tok1", "tok1", "tok2", "tok2"]
    end

    test "single flight refresh coalesces concurrent callers" do
      counting_client = CountingApiClient.new()

      {:ok, manager} = PetstoreClient.Auth.OAuth.OAuth2TokenManager.start_link()
      PetstoreClient.Auth.OAuth.OAuth2TokenManager.set_api_client(manager, counting_client)

      params = %{"grant_type" => "client_credentials"}
      token_url = "https://auth.example.com/token"

      tokens =
        1..10
        |> Enum.map(fn _ ->
          Task.async(fn ->
            PetstoreClient.Auth.OAuth.OAuth2TokenManager.get_access_token(
              manager,
              token_url,
              params
            )
          end)
        end)
        |> Enum.map(&Task.await(&1, 5_000))

      assert Enum.all?(tokens, &(&1 == "shared-tok"))
      assert CountingApiClient.call_count(counting_client) == 1
    end

    test "a call waits as long as the token request in flight takes" do
      alias PetstoreClient.Auth.OAuth.OAuth2TokenManager

      {:ok, manager} = OAuth2TokenManager.start_link()
      OAuth2TokenManager.set_api_client(manager, %HeldApiClient{test: self()})
      url = "http://localhost:8080/oauth/token"
      params = %{"grant_type" => "client_credentials"}

      fetch = Task.async(fn -> OAuth2TokenManager.get_access_token(manager, url, params) end)
      assert_receive {:token_request, agent}

      calls = [
        &OAuth2TokenManager.exchanged?/1,
        &OAuth2TokenManager.refresh_token/1,
        &OAuth2TokenManager.code_verifier/1,
        &OAuth2TokenManager.mark_exchanged/1,
        &is_binary(OAuth2TokenManager.begin_pkce(&1)),
        &is_pid(OAuth2TokenManager.for_scopes(&1, ["read"])),
        &OAuth2TokenManager.invalidate_access_token/1,
        &OAuth2TokenManager.set_access_token(&1, "manual-tok")
      ]

      waiting = for call <- calls, do: Task.async(fn -> call.(manager) end)

      # An Agent call gives up after 5000 ms unless it is told otherwise.
      Process.sleep(5_500)
      send(agent, {:answer, "slow"})

      assert Task.await(fetch) == "slow-tok"
      results = Task.await_many(waiting)
      assert length(results) == length(calls)
      assert Enum.at(results, 1) == "slow-ref"
    end

    test "an invalidate during a refresh keeps the new token with its expiry" do
      alias PetstoreClient.Auth.OAuth.OAuth2TokenManager

      {:ok, manager} = OAuth2TokenManager.start_link()
      OAuth2TokenManager.set_api_client(manager, %ExpiringHeldApiClient{test: self()})
      test_pid = self()
      OAuth2TokenManager.set_token_listener(manager, &send(test_pid, {:saved, &1}))
      url = "http://localhost:8080/oauth/token"
      params = %{"grant_type" => "client_credentials"}

      refresh = Task.async(fn -> OAuth2TokenManager.get_access_token(manager, url, params) end)
      assert_receive {:token_request, held}

      invalidate = Task.async(fn -> OAuth2TokenManager.invalidate_access_token(manager) end)
      send(held, {:answer, "slow"})

      assert Task.await(refresh) == "slow-tok"
      assert_receive {:saved, %PetstoreClient.Auth.OAuth.OAuth2Token{expires_at: %DateTime{}}}
      assert Task.await(invalidate) == :ok
    end

    test "an exchange waits for a refresh in flight and its session is kept" do
      alias PetstoreClient.Auth.OAuth.OAuth2TokenManager

      {:ok, manager} = OAuth2TokenManager.start_link()
      OAuth2TokenManager.set_api_client(manager, %HeldApiClient{test: self()})
      url = "https://auth.example.com/token"
      params = %{"grant_type" => "client_credentials"}

      refresh = Task.async(fn -> OAuth2TokenManager.get_access_token(manager, url, params) end)
      assert_receive {:token_request, first}

      login =
        Task.async(fn ->
          OAuth2TokenManager.exchange(manager, url, %{"grant_type" => "authorization_code"})
        end)

      refute_receive {:token_request, _}, 50
      send(first, {:answer, "old"})
      assert Task.await(refresh) == "old-tok"

      assert_receive {:token_request, second}
      send(second, {:answer, "new"})
      assert Task.await(login) == "new-tok"

      # Exactly two token requests were made: the exchange did not trigger a third.
      refute_receive {:token_request, _}, 50
      assert OAuth2TokenManager.get_access_token(manager, url, params) == "new-tok"
      assert OAuth2TokenManager.refresh_token(manager) == "new-ref"
    end

    test "a call that waited for a failed exchange is served the kept session" do
      alias PetstoreClient.Auth.OAuth.OAuth2TokenManager

      {:ok, manager} = OAuth2TokenManager.start_link()
      OAuth2TokenManager.set_api_client(manager, %HeldApiClient{test: self()})
      url = "http://localhost:8080/oauth/token"

      login =
        Task.async(fn ->
          OAuth2TokenManager.exchange(manager, url, %{
            "grant_type" => "authorization_code",
            "code" => "one"
          })
        end)

      assert_receive {:token_request, first}
      send(first, {:answer, "a1"})
      assert Task.await(login) == "a1-tok"

      failed =
        Task.async(fn ->
          try do
            OAuth2TokenManager.exchange(manager, url, %{
              "grant_type" => "authorization_code",
              "code" => "bad"
            })
          rescue
            error -> error
          end
        end)

      assert_receive {:token_request, bad}

      waited =
        Task.async(fn ->
          OAuth2TokenManager.get_access_token(manager, url, %{
            "grant_type" => "authorization_code"
          })
        end)

      refute_receive {:token_request, _}, 50
      send(bad, :fail)

      assert %PetstoreClient.Errors.OAuth2ServerException{} = Task.await(failed)
      assert Task.await(waited) == "a1-tok"
      refute_receive {:token_request, _}, 50
    end

    test "a call that waited for a failed exchange with no session fetches its own token" do
      alias PetstoreClient.Auth.OAuth.OAuth2TokenManager

      {:ok, manager} = OAuth2TokenManager.start_link()
      OAuth2TokenManager.set_api_client(manager, %HeldApiClient{test: self()})
      url = "http://localhost:8080/oauth/token"

      login =
        Task.async(fn ->
          try do
            OAuth2TokenManager.exchange(manager, url, %{
              "grant_type" => "authorization_code",
              "code" => "bad"
            })
          rescue
            error -> error
          end
        end)

      assert_receive {:token_request, bad}

      waited =
        Task.async(fn ->
          OAuth2TokenManager.get_access_token(manager, url, %{
            "grant_type" => "client_credentials"
          })
        end)

      refute_receive {:token_request, _}, 50
      send(bad, :fail)

      assert %PetstoreClient.Errors.OAuth2ServerException{} = Task.await(login)
      assert_receive {:token_request, fetch}
      send(fetch, {:answer, "fetched"})
      assert Task.await(waited) == "fetched-tok"
    end

    test "two exchanges at the same time run one after the other" do
      alias PetstoreClient.Auth.OAuth.OAuth2TokenManager

      {:ok, manager} = OAuth2TokenManager.start_link()
      OAuth2TokenManager.set_api_client(manager, %HeldApiClient{test: self()})
      url = "http://localhost:8080/oauth/token"

      first =
        Task.async(fn ->
          OAuth2TokenManager.exchange(manager, url, %{
            "grant_type" => "authorization_code",
            "code" => "a"
          })
        end)

      assert_receive {:token_request, first_pid}

      second =
        Task.async(fn ->
          OAuth2TokenManager.exchange(manager, url, %{
            "grant_type" => "authorization_code",
            "code" => "b"
          })
        end)

      refute_receive {:token_request, _}, 50
      send(first_pid, {:answer, "one"})
      assert_receive {:token_request, second_pid}
      send(second_pid, {:answer, "two"})

      assert Task.await(first) == "one-tok"
      assert Task.await(second) == "two-tok"
    end

    test "a token with a very short expires_in is not refetched on every call" do
      # Gap CM: short-lived token (expires_in < buffer) must produce exactly
      # ONE network call from a single get_access_token invocation.
      fake_client =
        FakeApiClient.new([
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body: Jason.encode!(%{"access_token" => "short", "expires_in" => 10})
          }
        ])

      {:ok, manager} = PetstoreClient.Auth.OAuth.OAuth2TokenManager.start_link()
      PetstoreClient.Auth.OAuth.OAuth2TokenManager.set_api_client(manager, fake_client)

      token =
        PetstoreClient.Auth.OAuth.OAuth2TokenManager.get_access_token(
          manager,
          "https://auth.example.com/token",
          %{"grant_type" => "client_credentials"}
        )

      assert token == "short"
      assert FakeApiClient.call_count(fake_client) == 1
    end

    test "expires in of zero is stale at once" do
      fake_client =
        FakeApiClient.new([
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body: Jason.encode!(%{"access_token" => "edge1", "expires_in" => 0})
          },
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body: Jason.encode!(%{"access_token" => "edge2", "expires_in" => 0})
          }
        ])

      {:ok, manager} = PetstoreClient.Auth.OAuth.OAuth2TokenManager.start_link()
      PetstoreClient.Auth.OAuth.OAuth2TokenManager.set_api_client(manager, fake_client)

      params = %{"grant_type" => "client_credentials"}
      token_url = "https://auth.example.com/token"

      first =
        PetstoreClient.Auth.OAuth.OAuth2TokenManager.get_access_token(manager, token_url, params)

      second =
        PetstoreClient.Auth.OAuth.OAuth2TokenManager.get_access_token(manager, token_url, params)

      assert first == "edge1"
      assert second == "edge2"
      assert FakeApiClient.call_count(fake_client) == 2
    end

    test "the expiry clock never goes backwards between two reads" do
      first = PetstoreClient.Clock.System.monotonic_ms()
      second = PetstoreClient.Clock.System.monotonic_ms()

      assert is_integer(first)
      assert second >= first
    end

    # The Erlang runtime keeps the wall clock and the monotonic clock apart, and token expiry reads the second.
    test "the default clock stays near the wall clock and never steps back" do
      clock = PetstoreClient.Clock.for_client(nil)
      first = clock.monotonic_ms()
      now = clock.now()
      second = clock.monotonic_ms()

      assert second >= first
      assert abs(DateTime.to_unix(now, :millisecond) - System.os_time(:millisecond)) < 1_000
    end

    test "an injected clock decides when a cached token expires" do
      start_supervised!(%{id: FakeClock, start: {FakeClock, :start, []}})

      fake_client = %{
        FakeApiClient.new([
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body: Jason.encode!(%{"access_token" => "first", "expires_in" => 60})
          },
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body: Jason.encode!(%{"access_token" => "second", "expires_in" => 60})
          }
        ])
        | clock: FakeClock
      }

      {:ok, manager} = PetstoreClient.Auth.OAuth.OAuth2TokenManager.start_link()
      PetstoreClient.Auth.OAuth.OAuth2TokenManager.set_api_client(manager, fake_client)
      params = %{"grant_type" => "client_credentials"}
      token_url = "https://auth.example.com/token"

      assert PetstoreClient.Auth.OAuth.OAuth2TokenManager.get_access_token(
               manager,
               token_url,
               params
             ) == "first"

      assert FakeApiClient.call_count(fake_client) == 1, "the first call fetches a token"

      FakeClock.advance(29_000)

      assert PetstoreClient.Auth.OAuth.OAuth2TokenManager.get_access_token(
               manager,
               token_url,
               params
             ) == "first"

      assert FakeApiClient.call_count(fake_client) == 1, "the token is cached for 30 s"

      FakeClock.advance(2_000)

      assert PetstoreClient.Auth.OAuth.OAuth2TokenManager.get_access_token(
               manager,
               token_url,
               params
             ) == "second"

      assert FakeApiClient.call_count(fake_client) == 2, "the token expired after 30 s"
    end

    test "a cached token expires by elapsed time, so a step of the wall clock changes nothing" do
      start_supervised!(%{id: FakeClock, start: {FakeClock, :start, []}})

      fake_client = %{
        FakeApiClient.new([
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body: Jason.encode!(%{"access_token" => "first", "expires_in" => 60})
          },
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body: Jason.encode!(%{"access_token" => "second", "expires_in" => 60})
          }
        ])
        | clock: FakeClock
      }

      {:ok, manager} = PetstoreClient.Auth.OAuth.OAuth2TokenManager.start_link()
      PetstoreClient.Auth.OAuth.OAuth2TokenManager.set_api_client(manager, fake_client)
      params = %{"grant_type" => "client_credentials"}
      token_url = "https://auth.example.com/token"

      assert PetstoreClient.Auth.OAuth.OAuth2TokenManager.get_access_token(
               manager,
               token_url,
               params
             ) == "first"

      FakeClock.step_wall(3_600_000)
      FakeClock.advance(1_000)

      assert PetstoreClient.Auth.OAuth.OAuth2TokenManager.get_access_token(
               manager,
               token_url,
               params
             ) == "first"

      assert FakeApiClient.call_count(fake_client) == 1

      FakeClock.step_wall(-3_600_000)
      FakeClock.advance(30_000)

      assert PetstoreClient.Auth.OAuth.OAuth2TokenManager.get_access_token(
               manager,
               token_url,
               params
             ) == "second"

      assert FakeApiClient.call_count(fake_client) == 2
    end

    test "a token with a 60 second lifetime is reused and not fetched on every call" do
      for expires_in <- [31, 60, 90, 120] do
        fake_client =
          FakeApiClient.new([
            %PetstoreClient.ApiHttpResponse{
              status_code: 200,
              body: Jason.encode!(%{"access_token" => "reused", "expires_in" => expires_in})
            }
          ])

        {:ok, manager} = PetstoreClient.Auth.OAuth.OAuth2TokenManager.start_link()
        PetstoreClient.Auth.OAuth.OAuth2TokenManager.set_api_client(manager, fake_client)

        params = %{"grant_type" => "client_credentials"}
        token_url = "https://auth.example.com/token"

        assert PetstoreClient.Auth.OAuth.OAuth2TokenManager.get_access_token(
                 manager,
                 token_url,
                 params
               ) == "reused",
               "expires_in #{expires_in}"

        assert PetstoreClient.Auth.OAuth.OAuth2TokenManager.get_access_token(
                 manager,
                 token_url,
                 params
               ) == "reused",
               "expires_in #{expires_in}"

        assert FakeApiClient.call_count(fake_client) == 1, "expires_in #{expires_in}"
      end
    end

    test "token request is a form post accepting json" do
      fake_client =
        FakeApiClient.new([
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body: Jason.encode!(%{"access_token" => "tok", "expires_in" => 3600})
          }
        ])

      {:ok, manager} = PetstoreClient.Auth.OAuth.OAuth2TokenManager.start_link()
      PetstoreClient.Auth.OAuth.OAuth2TokenManager.set_api_client(manager, fake_client)

      assert PetstoreClient.Auth.OAuth.OAuth2TokenManager.get_access_token(
               manager,
               "https://auth.example.com/token",
               %{"grant_type" => "client_credentials"}
             ) == "tok"

      headers = FakeApiClient.last_headers(fake_client)
      assert headers["Content-Type"] == "application/x-www-form-urlencoded"
      assert headers["Accept"] == "application/json"
    end

    test "a 2xx token response that is not JSON raises the OAuth2 token error" do
      fake_client =
        FakeApiClient.new([
          %PetstoreClient.ApiHttpResponse{status_code: 200, body: "<html>not json</html>"}
        ])

      {:ok, manager} = PetstoreClient.Auth.OAuth.OAuth2TokenManager.start_link()
      PetstoreClient.Auth.OAuth.OAuth2TokenManager.set_api_client(manager, fake_client)

      err =
        assert_raise PetstoreClient.Errors.OAuth2TokenException, fn ->
          PetstoreClient.Auth.OAuth.OAuth2TokenManager.get_access_token(
            manager,
            "https://auth.example.com/token",
            %{"grant_type" => "client_credentials"}
          )
        end

      assert err.message == "Token response is not valid JSON"
    end

    test "a 2xx token response not holding a json object is refused without echoing it" do
      # A form-encoded 2xx answer carries the token itself; the parser's own message would quote it.
      token = "gho_" <> "SECRET123"

      fake_client =
        FakeApiClient.new([
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body: "access_token=#{token}&token_type=bearer"
          }
        ])

      {:ok, manager} = PetstoreClient.Auth.OAuth.OAuth2TokenManager.start_link()
      PetstoreClient.Auth.OAuth.OAuth2TokenManager.set_api_client(manager, fake_client)

      err =
        assert_raise PetstoreClient.Errors.OAuth2TokenException, fn ->
          PetstoreClient.Auth.OAuth.OAuth2TokenManager.get_access_token(
            manager,
            "https://auth.example.com/token",
            %{"grant_type" => "client_credentials"}
          )
        end

      assert err.message == "Token response is not valid JSON"
      refute err.message =~ token
      assert Map.get(err, :cause) == nil
    end

    test "expires in applies one margin capped at half the lifetime" do
      for {expires_in, margin_ms} <- [{60, 30_000}, {3600, 60_000}] do
        fake_client =
          FakeApiClient.new([
            %PetstoreClient.ApiHttpResponse{
              status_code: 200,
              body: Jason.encode!(%{"access_token" => "margin", "expires_in" => expires_in})
            }
          ])

        {:ok, manager} = PetstoreClient.Auth.OAuth.OAuth2TokenManager.start_link()
        PetstoreClient.Auth.OAuth.OAuth2TokenManager.set_api_client(manager, fake_client)

        started = System.monotonic_time(:millisecond)

        assert PetstoreClient.Auth.OAuth.OAuth2TokenManager.get_access_token(
                 manager,
                 "https://auth.example.com/token",
                 %{"grant_type" => "client_credentials"}
               ) == "margin"

        expected = started + expires_in * 1000 - margin_ms
        assert abs(Agent.get(manager, & &1.token_expiry) - expected) <= 5_000
      end
    end

    test "ignores non string refresh token" do
      for bad <- [["list"], %{"key" => "value"}, true] do
        fake_client =
          FakeApiClient.new([
            %PetstoreClient.ApiHttpResponse{
              status_code: 200,
              body:
                Jason.encode!(%{
                  "access_token" => "tok1",
                  "refresh_token" => bad,
                  "expires_in" => 3600
                })
            }
          ])

        {:ok, manager} = PetstoreClient.Auth.OAuth.OAuth2TokenManager.start_link()
        PetstoreClient.Auth.OAuth.OAuth2TokenManager.set_api_client(manager, fake_client)

        assert PetstoreClient.Auth.OAuth.OAuth2TokenManager.get_access_token(
                 manager,
                 "https://auth.example.com/token",
                 %{"grant_type" => "client_credentials"}
               ) == "tok1"

        assert PetstoreClient.Auth.OAuth.OAuth2TokenManager.refresh_token(manager) == nil
      end
    end

    test "token type other than bearer is refused without echoing it" do
      fake_client =
        FakeApiClient.new([
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body: Jason.encode!(%{"access_token" => "tok", "token_type" => "unusual-type-marker"})
          }
        ])

      {:ok, manager} = PetstoreClient.Auth.OAuth.OAuth2TokenManager.start_link()
      PetstoreClient.Auth.OAuth.OAuth2TokenManager.set_api_client(manager, fake_client)

      err =
        assert_raise PetstoreClient.Errors.OAuth2TokenException, fn ->
          PetstoreClient.Auth.OAuth.OAuth2TokenManager.get_access_token(
            manager,
            "https://auth.example.com/token",
            %{"grant_type" => "client_credentials"}
          )
        end

      assert err.message == "Unsupported token_type in token response"
      refute err.message =~ "unusual-type-marker"
    end

    test "a token response with an empty or non string access token or a non object body is refused" do
      for body <- [~s({"access_token":""}), ~s({"access_token":5})] do
        fake_client =
          FakeApiClient.new([%PetstoreClient.ApiHttpResponse{status_code: 200, body: body}])

        {:ok, manager} = PetstoreClient.Auth.OAuth.OAuth2TokenManager.start_link()
        PetstoreClient.Auth.OAuth.OAuth2TokenManager.set_api_client(manager, fake_client)

        err =
          assert_raise PetstoreClient.Errors.OAuth2TokenException, fn ->
            PetstoreClient.Auth.OAuth.OAuth2TokenManager.get_access_token(
              manager,
              "https://auth.example.com/token",
              %{"grant_type" => "client_credentials"}
            )
          end

        assert err.message == "Token response missing or empty access_token field"
      end
    end

    test "unusable token response has the canonical message and no cause" do
      for {body, message} <- [
            {"not json", "Token response is not valid JSON"},
            {"[1, 2]", "Token response is not a JSON object"},
            {Jason.encode!(%{"refresh_token" => "x"}),
             "Token response missing or empty access_token field"}
          ] do
        fake_client =
          FakeApiClient.new([%PetstoreClient.ApiHttpResponse{status_code: 200, body: body}])

        {:ok, manager} = PetstoreClient.Auth.OAuth.OAuth2TokenManager.start_link()
        PetstoreClient.Auth.OAuth.OAuth2TokenManager.set_api_client(manager, fake_client)

        err =
          assert_raise PetstoreClient.Errors.OAuth2TokenException, fn ->
            PetstoreClient.Auth.OAuth.OAuth2TokenManager.get_access_token(
              manager,
              "https://auth.example.com/token",
              %{"grant_type" => "client_credentials"}
            )
          end

        assert err.message == message
        assert Map.get(err, :cause) == nil
      end
    end

    test "an expires in beyond one year is clamped to one year" do
      fake_client =
        FakeApiClient.new([
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body:
              Jason.encode!(%{"access_token" => "forever", "expires_in" => 99_999_999_999_999})
          }
        ])

      {:ok, manager} = PetstoreClient.Auth.OAuth.OAuth2TokenManager.start_link()
      PetstoreClient.Auth.OAuth.OAuth2TokenManager.set_api_client(manager, fake_client)

      params = %{"grant_type" => "client_credentials"}
      token_url = "https://auth.example.com/token"
      before = System.monotonic_time(:millisecond)

      assert PetstoreClient.Auth.OAuth.OAuth2TokenManager.get_access_token(
               manager,
               token_url,
               params
             ) == "forever"

      assert PetstoreClient.Auth.OAuth.OAuth2TokenManager.get_access_token(
               manager,
               token_url,
               params
             ) == "forever"

      assert FakeApiClient.call_count(fake_client) == 1

      expiry = Agent.get(manager, & &1.token_expiry)
      assert expiry <= before + 31_536_000 * 1000 + 5_000
      assert expiry > before + 31_536_000 * 1000 - 120_000
    end

    test "refresh token empty string preserves existing" do
      # Gap A3 (RFC 6749 §6): an empty refresh_token in a refresh response
      # MUST NOT clobber the cached refresh_token.
      fake_client =
        FakeApiClient.new([
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body:
              Jason.encode!(%{
                "access_token" => "old_access",
                "refresh_token" => "old_refresh",
                "expires_in" => 0
              })
          },
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body:
              Jason.encode!(%{
                "access_token" => "new_access",
                "expires_in" => 3600,
                "refresh_token" => ""
              })
          }
        ])

      {:ok, manager} = PetstoreClient.Auth.OAuth.OAuth2TokenManager.start_link()
      PetstoreClient.Auth.OAuth.OAuth2TokenManager.set_api_client(manager, fake_client)

      params = %{"grant_type" => "authorization_code"}
      token_url = "https://auth.example.com/token"

      PetstoreClient.Auth.OAuth.OAuth2TokenManager.get_access_token(manager, token_url, params)
      assert PetstoreClient.Auth.OAuth.OAuth2TokenManager.refresh_token(manager) == "old_refresh"

      # Second call: access token near-expiry triggers refresh; the response
      # contains an empty refresh_token which must not clobber the cached value.
      PetstoreClient.Auth.OAuth.OAuth2TokenManager.get_access_token(manager, token_url, params)
      assert PetstoreClient.Auth.OAuth.OAuth2TokenManager.refresh_token(manager) == "old_refresh"
    end

    test "a rejected unreachable or malformed refresh falls back to the original grant" do
      fake_client =
        FakeApiClient.new([
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body:
              Jason.encode!(%{
                "access_token" => "tok1",
                "refresh_token" => "ref1",
                "expires_in" => 0
              })
          },
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body: "not json"
          },
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body: Jason.encode!(%{"access_token" => "tok3", "expires_in" => 3600})
          }
        ])

      {:ok, manager} = PetstoreClient.Auth.OAuth.OAuth2TokenManager.start_link()
      PetstoreClient.Auth.OAuth.OAuth2TokenManager.set_api_client(manager, fake_client)

      params = %{"grant_type" => "password", "client_id" => "cid", "client_secret" => "sec"}
      token_url = "https://auth.example.com/token"

      assert PetstoreClient.Auth.OAuth.OAuth2TokenManager.get_access_token(
               manager,
               token_url,
               params
             ) == "tok1"

      assert PetstoreClient.Auth.OAuth.OAuth2TokenManager.get_access_token(
               manager,
               token_url,
               params
             ) == "tok3"

      assert [first, _refresh, retry] = FakeApiClient.bodies(fake_client)
      assert URI.decode_query(first)["grant_type"] == "password"
      assert URI.decode_query(retry) == params
    end

    test "a request that needs a new token uses the refresh grant first when a refresh token is held" do
      fake_client =
        FakeApiClient.new([
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body:
              Jason.encode!(%{
                "access_token" => "tok1",
                "refresh_token" => "ref1",
                "expires_in" => 0
              })
          },
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body: Jason.encode!(%{"access_token" => "tok2", "expires_in" => 3600})
          }
        ])

      {:ok, manager} = PetstoreClient.Auth.OAuth.OAuth2TokenManager.start_link()
      PetstoreClient.Auth.OAuth.OAuth2TokenManager.set_api_client(manager, fake_client)

      params = %{"grant_type" => "password", "client_id" => "cid", "client_secret" => "sec"}
      token_url = "https://auth.example.com/token"

      assert PetstoreClient.Auth.OAuth.OAuth2TokenManager.get_access_token(
               manager,
               token_url,
               params
             ) == "tok1"

      assert PetstoreClient.Auth.OAuth.OAuth2TokenManager.get_access_token(
               manager,
               token_url,
               params
             ) == "tok2"

      assert [_first, refresh] = FakeApiClient.bodies(fake_client)
      assert URI.decode_query(refresh)["grant_type"] == "refresh_token"
    end

    test "refresh grant carries the refresh token and the client credentials only" do
      fake_client =
        FakeApiClient.new([
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body:
              Jason.encode!(%{
                "access_token" => "tok1",
                "refresh_token" => "ref1",
                "expires_in" => 0
              })
          },
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body: Jason.encode!(%{"access_token" => "tok2", "expires_in" => 3600})
          }
        ])

      {:ok, manager} = PetstoreClient.Auth.OAuth.OAuth2TokenManager.start_link()
      PetstoreClient.Auth.OAuth.OAuth2TokenManager.set_api_client(manager, fake_client)

      params = %{"grant_type" => "password", "client_id" => "cid", "client_secret" => "sec"}
      token_url = "https://auth.example.com/token"

      assert PetstoreClient.Auth.OAuth.OAuth2TokenManager.get_access_token(
               manager,
               token_url,
               params
             ) == "tok1"

      assert PetstoreClient.Auth.OAuth.OAuth2TokenManager.get_access_token(
               manager,
               token_url,
               params
             ) == "tok2"

      assert [_first, refresh] = FakeApiClient.bodies(fake_client)

      assert URI.decode_query(refresh) == %{
               "grant_type" => "refresh_token",
               "refresh_token" => "ref1",
               "client_id" => "cid",
               "client_secret" => "sec"
             }
    end

    test "failed refresh falls back to the original grant" do
      fake_client =
        FakeApiClient.new([
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body:
              Jason.encode!(%{
                "access_token" => "tok1",
                "refresh_token" => "ref1",
                "expires_in" => 0
              })
          },
          %PetstoreClient.ApiHttpResponse{
            status_code: 400,
            body: Jason.encode!(%{"error" => "invalid_grant"})
          },
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body: Jason.encode!(%{"access_token" => "tok3", "expires_in" => 3600})
          }
        ])

      {:ok, manager} = PetstoreClient.Auth.OAuth.OAuth2TokenManager.start_link()
      PetstoreClient.Auth.OAuth.OAuth2TokenManager.set_api_client(manager, fake_client)

      params = %{"grant_type" => "password", "client_id" => "cid", "client_secret" => "sec"}
      token_url = "https://auth.example.com/token"

      assert PetstoreClient.Auth.OAuth.OAuth2TokenManager.get_access_token(
               manager,
               token_url,
               params
             ) == "tok1"

      assert PetstoreClient.Auth.OAuth.OAuth2TokenManager.get_access_token(
               manager,
               token_url,
               params
             ) == "tok3"

      assert [first, refresh, retry] = FakeApiClient.bodies(fake_client)
      assert URI.decode_query(first)["grant_type"] == "password"
      assert URI.decode_query(refresh)["grant_type"] == "refresh_token"
      assert URI.decode_query(retry) == params
    end

    test "when refresh and the fallback grant both fail the caller gets the fallback grants error" do
      fake_client =
        FakeApiClient.new([
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body:
              Jason.encode!(%{
                "access_token" => "tok1",
                "refresh_token" => "ref1",
                "expires_in" => 0
              })
          },
          %PetstoreClient.ApiHttpResponse{
            status_code: 400,
            body: Jason.encode!(%{"error" => "invalid_grant"})
          },
          %PetstoreClient.ApiHttpResponse{
            status_code: 401,
            body: Jason.encode!(%{"error" => "invalid_client"})
          }
        ])

      {:ok, manager} = PetstoreClient.Auth.OAuth.OAuth2TokenManager.start_link()
      PetstoreClient.Auth.OAuth.OAuth2TokenManager.set_api_client(manager, fake_client)

      params = %{"grant_type" => "password"}
      token_url = "https://auth.example.com/token"

      PetstoreClient.Auth.OAuth.OAuth2TokenManager.get_access_token(manager, token_url, params)

      error =
        assert_raise PetstoreClient.Errors.OAuth2ServerException, fn ->
          PetstoreClient.Auth.OAuth.OAuth2TokenManager.get_access_token(
            manager,
            token_url,
            params
          )
        end

      assert error.status_code == 401
      assert error.code == "invalid_client"
    end

    test "cancelling a call stops the token request it started" do
      {listen, token_url} = start_token_server([:hold])
      manager = token_manager_on_wire()
      token = PetstoreClient.CancellationToken.new()

      params = %{
        "grant_type" => "client_credentials",
        "client_id" => "cid",
        "client_secret" => "sec"
      }

      task =
        Task.async(fn ->
          try do
            PetstoreClient.Auth.OAuth.OAuth2TokenManager.get_access_token(
              manager,
              token_url,
              params,
              %{},
              cancellation_token: token
            )
          rescue
            error -> error
          end
        end)

      assert_receive {:token_request, 1}, 5_000
      :ok = PetstoreClient.CancellationToken.cancel(token)

      assert %PetstoreClient.Errors.CancelledException{} = Task.await(task, 1_000)
      assert_receive {:token_peer, 1, {:error, :closed}}, 5_000
      :gen_tcp.close(listen)
    end

    test "a call waiting for a token request leaves when its own cancellation fires" do
      {listen, token_url} = start_token_server([:hold])
      manager = token_manager_on_wire()

      params = %{
        "grant_type" => "client_credentials",
        "client_id" => "cid",
        "client_secret" => "sec"
      }

      own = PetstoreClient.CancellationToken.new()

      first =
        Task.async(fn ->
          PetstoreClient.Auth.OAuth.OAuth2TokenManager.get_access_token(
            manager,
            token_url,
            params
          )
        end)

      assert_receive {:token_request, 1}, 5_000

      joined =
        Task.async(fn ->
          try do
            PetstoreClient.Auth.OAuth.OAuth2TokenManager.get_access_token(
              manager,
              token_url,
              params,
              %{},
              cancellation_token: own
            )
          rescue
            error -> error
          end
        end)

      Process.sleep(100)
      :ok = PetstoreClient.CancellationToken.cancel(own)

      assert %PetstoreClient.Errors.CancelledException{} = Task.await(joined, 1_000)
      refute_receive {:token_request, 2}, 100
      assert Task.yield(first, 0) == nil

      Task.shutdown(first, :brutal_kill)
      :gen_tcp.close(listen)
    end

    test "a call cancelled while it waits for a token raises the cancellation error" do
      alias PetstoreClient.Auth.OAuth.OAuth2TokenManager
      alias PetstoreClient.RawServer

      test_pid = self()

      server =
        RawServer.start(fn server, socket, _hit, _head ->
          send(test_pid, :token_requested)
          RawServer.hold(server)
          body = ~s({"access_token":"fresh","expires_in":3600})

          RawServer.head(socket, 200, [
            "Content-Type: application/json",
            "Content-Length: #{byte_size(body)}"
          ])

          RawServer.body(socket, body)
        end)

      manager = token_manager_on_wire()

      params = %{
        "grant_type" => "client_credentials",
        "client_id" => "cid",
        "client_secret" => "sec"
      }

      access_token = fn token ->
        Task.async(fn ->
          try do
            OAuth2TokenManager.get_access_token(
              manager,
              RawServer.url(server, "/token"),
              params,
              %{},
              cancellation_token: token
            )
          rescue
            error -> error
          end
        end)
      end

      own = PetstoreClient.CancellationToken.new()
      first = access_token.(PetstoreClient.CancellationToken.new())
      assert_receive :token_requested, 5_000
      second = access_token.(own)
      assert Task.yield(second, 100) == nil

      :ok = PetstoreClient.CancellationToken.cancel(own)
      assert %PetstoreClient.Errors.CancelledException{} = error = Task.await(second, 5_000)
      assert Exception.message(error) == "The call was cancelled"

      RawServer.release(server)
      assert Task.await(first, 5_000) == "fresh"
      assert RawServer.hits(server) == 1
    end

    test "a cancelled token refresh is rethrown and the original grant is not run as a fallback" do
      first =
        Jason.encode!(%{"access_token" => "tok1", "refresh_token" => "ref1", "expires_in" => 0})

      {listen, token_url} = start_token_server([{:reply, first}, :hold])
      manager = token_manager_on_wire()

      params = %{
        "grant_type" => "password",
        "username" => "u",
        "password" => "p",
        "client_id" => "cid"
      }

      assert PetstoreClient.Auth.OAuth.OAuth2TokenManager.get_access_token(
               manager,
               token_url,
               params
             ) == "tok1"

      token = PetstoreClient.CancellationToken.new()

      task =
        Task.async(fn ->
          try do
            PetstoreClient.Auth.OAuth.OAuth2TokenManager.get_access_token(
              manager,
              token_url,
              params,
              %{},
              cancellation_token: token
            )
          rescue
            error -> error
          end
        end)

      assert_receive {:token_request, 2}, 5_000
      :ok = PetstoreClient.CancellationToken.cancel(token)

      assert %PetstoreClient.Errors.CancelledException{} = Task.await(task, 1_000)
      refute_receive {:token_request, 3}, 300
      :gen_tcp.close(listen)
    end

    test "the refresh grant goes to the refresh url" do
      fake_client =
        FakeApiClient.new([
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body:
              Jason.encode!(%{
                "access_token" => "tok1",
                "refresh_token" => "ref1",
                "expires_in" => 0
              })
          },
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body: Jason.encode!(%{"access_token" => "tok2", "expires_in" => 3600})
          }
        ])

      {:ok, manager} = PetstoreClient.Auth.OAuth.OAuth2TokenManager.start_link()
      PetstoreClient.Auth.OAuth.OAuth2TokenManager.set_api_client(manager, fake_client)

      params = %{"grant_type" => "password"}
      token_url = "https://auth.example.com/token"
      opts = [refresh_url: "https://auth.example.com/refresh"]

      PetstoreClient.Auth.OAuth.OAuth2TokenManager.get_access_token(
        manager,
        token_url,
        params,
        %{},
        opts
      )

      assert FakeApiClient.last_url(fake_client) == token_url

      assert PetstoreClient.Auth.OAuth.OAuth2TokenManager.get_access_token(
               manager,
               token_url,
               params,
               %{},
               opts
             ) == "tok2"

      assert FakeApiClient.last_url(fake_client) == "https://auth.example.com/refresh"
    end

    test "refresh grant in the params is posted exactly once" do
      fake_client =
        FakeApiClient.new([
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body:
              Jason.encode!(%{
                "access_token" => "tok1",
                "refresh_token" => "ref1",
                "expires_in" => 0
              })
          },
          %PetstoreClient.ApiHttpResponse{
            status_code: 400,
            body: Jason.encode!(%{"error" => "invalid_grant"})
          }
        ])

      {:ok, manager} = PetstoreClient.Auth.OAuth.OAuth2TokenManager.start_link()
      PetstoreClient.Auth.OAuth.OAuth2TokenManager.set_api_client(manager, fake_client)

      token_url = "https://auth.example.com/token"

      PetstoreClient.Auth.OAuth.OAuth2TokenManager.get_access_token(manager, token_url, %{
        "grant_type" => "password"
      })

      assert_raise PetstoreClient.Errors.OAuth2ServerException, fn ->
        PetstoreClient.Auth.OAuth.OAuth2TokenManager.get_access_token(manager, token_url, %{
          "grant_type" => "refresh_token",
          "refresh_token" => "ref1"
        })
      end

      assert FakeApiClient.call_count(fake_client) == 2
    end

    test "the token request body is serialised with its parameters in one fixed key order" do
      fake_client =
        FakeApiClient.new([
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body: Jason.encode!(%{"access_token" => "tok1"})
          }
        ])

      {:ok, manager} = PetstoreClient.Auth.OAuth.OAuth2TokenManager.start_link()
      PetstoreClient.Auth.OAuth.OAuth2TokenManager.set_api_client(manager, fake_client)

      params = %{
        "scope" => "a b",
        "zeta" => "z",
        "client_secret" => "sec",
        "alpha" => "x",
        "client_id" => "cid",
        "grant_type" => "client_credentials"
      }

      PetstoreClient.Auth.OAuth.OAuth2TokenManager.get_access_token(
        manager,
        "https://auth.example.com/token",
        params
      )

      assert FakeApiClient.last_body(fake_client) ==
               "grant_type=client_credentials&client_id=cid&client_secret=sec&scope=a+b&alpha=x&zeta=z"
    end

    test "exchange bypasses the cached token and the refresh token" do
      fake_client =
        FakeApiClient.new([
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body:
              Jason.encode!(%{
                "access_token" => "tok1",
                "refresh_token" => "ref1",
                "expires_in" => 3600
              })
          },
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body: Jason.encode!(%{"access_token" => "tok2"})
          }
        ])

      {:ok, manager} = PetstoreClient.Auth.OAuth.OAuth2TokenManager.start_link()
      PetstoreClient.Auth.OAuth.OAuth2TokenManager.set_api_client(manager, fake_client)

      token_url = "https://auth.example.com/token"
      params = %{"grant_type" => "authorization_code", "code" => "b"}

      assert PetstoreClient.Auth.OAuth.OAuth2TokenManager.exchange(manager, token_url, %{
               "grant_type" => "password"
             }) ==
               "tok1"

      assert PetstoreClient.Auth.OAuth.OAuth2TokenManager.exchange(manager, token_url, params) ==
               "tok2"

      assert URI.decode_query(FakeApiClient.last_body(fake_client)) == params
      assert PetstoreClient.Auth.OAuth.OAuth2TokenManager.refresh_token(manager) == nil
      assert PetstoreClient.Auth.OAuth.OAuth2TokenManager.exchanged?(manager)
    end

    test "failed exchange restores the previous session" do
      fake_client =
        FakeApiClient.new([
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body:
              Jason.encode!(%{
                "access_token" => "tok1",
                "refresh_token" => "ref1",
                "expires_in" => 3600
              })
          },
          %PetstoreClient.ApiHttpResponse{
            status_code: 400,
            body: Jason.encode!(%{"error" => "invalid_grant"})
          }
        ])

      {:ok, manager} = PetstoreClient.Auth.OAuth.OAuth2TokenManager.start_link()
      PetstoreClient.Auth.OAuth.OAuth2TokenManager.set_api_client(manager, fake_client)

      token_url = "https://auth.example.com/token"

      PetstoreClient.Auth.OAuth.OAuth2TokenManager.exchange(manager, token_url, %{
        "grant_type" => "authorization_code"
      })

      assert_raise PetstoreClient.Errors.OAuth2ServerException, fn ->
        PetstoreClient.Auth.OAuth.OAuth2TokenManager.exchange(manager, token_url, %{
          "grant_type" => "authorization_code"
        })
      end

      assert FakeApiClient.call_count(fake_client) == 2
      assert PetstoreClient.Auth.OAuth.OAuth2TokenManager.refresh_token(manager) == "ref1"

      assert PetstoreClient.Auth.OAuth.OAuth2TokenManager.get_access_token(
               manager,
               token_url,
               %{}
             ) == "tok1"
    end

    test "token without expires in is cached indefinitely" do
      fake_client =
        FakeApiClient.new([
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body: Jason.encode!(%{"access_token" => "forever"})
          }
        ])

      {:ok, manager} = PetstoreClient.Auth.OAuth.OAuth2TokenManager.start_link()
      PetstoreClient.Auth.OAuth.OAuth2TokenManager.set_api_client(manager, fake_client)

      params = %{"grant_type" => "client_credentials"}
      token_url = "https://auth.example.com/token"

      assert PetstoreClient.Auth.OAuth.OAuth2TokenManager.get_access_token(
               manager,
               token_url,
               params
             ) == "forever"

      assert PetstoreClient.Auth.OAuth.OAuth2TokenManager.get_access_token(
               manager,
               token_url,
               params
             ) == "forever"

      assert FakeApiClient.call_count(fake_client) == 1
    end

    test "a refresh response without expires in clears the stale expiry" do
      fake_client =
        FakeApiClient.new([
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body:
              Jason.encode!(%{
                "access_token" => "tok1",
                "refresh_token" => "ref1",
                "expires_in" => 0
              })
          },
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body: Jason.encode!(%{"access_token" => "tok2"})
          }
        ])

      {:ok, manager} = PetstoreClient.Auth.OAuth.OAuth2TokenManager.start_link()
      PetstoreClient.Auth.OAuth.OAuth2TokenManager.set_api_client(manager, fake_client)

      params = %{"grant_type" => "password"}
      token_url = "https://auth.example.com/token"

      assert PetstoreClient.Auth.OAuth.OAuth2TokenManager.get_access_token(
               manager,
               token_url,
               params
             ) == "tok1"

      assert PetstoreClient.Auth.OAuth.OAuth2TokenManager.get_access_token(
               manager,
               token_url,
               params
             ) == "tok2"

      # The refresh answer named no lifetime, so the lapsed expiry of the first
      # token is cleared and the second token is reused, not refreshed per call.
      assert PetstoreClient.Auth.OAuth.OAuth2TokenManager.get_access_token(
               manager,
               token_url,
               params
             ) == "tok2"

      assert FakeApiClient.call_count(fake_client) == 2
    end

    test "non string refresh token is ignored" do
      fake_client =
        FakeApiClient.new([
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body:
              Jason.encode!(%{
                "access_token" => "tok1",
                "refresh_token" => 12_345,
                "expires_in" => 3600
              })
          }
        ])

      {:ok, manager} = PetstoreClient.Auth.OAuth.OAuth2TokenManager.start_link()
      PetstoreClient.Auth.OAuth.OAuth2TokenManager.set_api_client(manager, fake_client)

      assert PetstoreClient.Auth.OAuth.OAuth2TokenManager.get_access_token(
               manager,
               "https://auth.example.com/token",
               %{"grant_type" => "client_credentials"}
             ) == "tok1"

      assert PetstoreClient.Auth.OAuth.OAuth2TokenManager.refresh_token(manager) == nil
    end

    test "expires in as json string is accepted" do
      # D1: RFC 6749 §5.1 — providers like Salesforce send expires_in as a
      # quoted string. The manager must accept it and cache the token; a
      # second call within the buffer window must serve from cache.
      fake_client =
        FakeApiClient.new([
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body: Jason.encode!(%{"access_token" => "str-tok", "expires_in" => "3600"})
          }
        ])

      {:ok, manager} = PetstoreClient.Auth.OAuth.OAuth2TokenManager.start_link()
      PetstoreClient.Auth.OAuth.OAuth2TokenManager.set_api_client(manager, fake_client)

      params = %{"grant_type" => "client_credentials"}
      token_url = "https://auth.example.com/token"

      first =
        PetstoreClient.Auth.OAuth.OAuth2TokenManager.get_access_token(manager, token_url, params)

      second =
        PetstoreClient.Auth.OAuth.OAuth2TokenManager.get_access_token(manager, token_url, params)

      assert first == "str-tok"
      assert second == "str-tok"
      assert FakeApiClient.call_count(fake_client) == 1
    end

    test "a padded decimal expires in string is accepted as a lifetime" do
      fake_client =
        FakeApiClient.new([
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body: Jason.encode!(%{"access_token" => "pad-tok", "expires_in" => " 3600.5\n"})
          }
        ])

      {:ok, manager} = PetstoreClient.Auth.OAuth.OAuth2TokenManager.start_link()
      PetstoreClient.Auth.OAuth.OAuth2TokenManager.set_api_client(manager, fake_client)

      params = %{"grant_type" => "client_credentials"}
      token_url = "https://auth.example.com/token"

      first =
        PetstoreClient.Auth.OAuth.OAuth2TokenManager.get_access_token(manager, token_url, params)

      second =
        PetstoreClient.Auth.OAuth.OAuth2TokenManager.get_access_token(manager, token_url, params)

      assert first == "pad-tok"
      assert second == "pad-tok"
      assert FakeApiClient.call_count(fake_client) == 1
    end

    test "an expires in string outside the plain decimal grammar leaves the token stale" do
      for raw <- [
            "0x1000",
            "1e4",
            "1e3",
            "1_000_000",
            "3_600",
            "3600d",
            "+5",
            "-5",
            "5.",
            "abc",
            ""
          ] do
        fake_client =
          FakeApiClient.new([
            %PetstoreClient.ApiHttpResponse{
              status_code: 200,
              body: Jason.encode!(%{"access_token" => "odd1", "expires_in" => raw})
            },
            %PetstoreClient.ApiHttpResponse{
              status_code: 200,
              body: Jason.encode!(%{"access_token" => "odd2", "expires_in" => 3600})
            }
          ])

        {:ok, manager} = PetstoreClient.Auth.OAuth.OAuth2TokenManager.start_link()
        PetstoreClient.Auth.OAuth.OAuth2TokenManager.set_api_client(manager, fake_client)

        params = %{"grant_type" => "client_credentials"}
        token_url = "https://auth.example.com/token"

        assert PetstoreClient.Auth.OAuth.OAuth2TokenManager.get_access_token(
                 manager,
                 token_url,
                 params
               ) == "odd1"

        assert PetstoreClient.Auth.OAuth.OAuth2TokenManager.get_access_token(
                 manager,
                 token_url,
                 params
               ) == "odd2",
               "expires_in #{inspect(raw)} is not a plain decimal number, so the token must be stale"
      end
    end

    test "expires in as float is floored" do
      # D1: some providers send expires_in as a JSON float (e.g. 3600.5).
      # The manager must floor it and cache the token.
      fake_client =
        FakeApiClient.new([
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body: Jason.encode!(%{"access_token" => "flt-tok", "expires_in" => 3600.5})
          }
        ])

      {:ok, manager} = PetstoreClient.Auth.OAuth.OAuth2TokenManager.start_link()
      PetstoreClient.Auth.OAuth.OAuth2TokenManager.set_api_client(manager, fake_client)

      params = %{"grant_type" => "client_credentials"}
      token_url = "https://auth.example.com/token"

      first =
        PetstoreClient.Auth.OAuth.OAuth2TokenManager.get_access_token(manager, token_url, params)

      second =
        PetstoreClient.Auth.OAuth.OAuth2TokenManager.get_access_token(manager, token_url, params)

      assert first == "flt-tok"
      assert second == "flt-tok"
      assert FakeApiClient.call_count(fake_client) == 1
    end

    test "a token whose lifetime is not a finite number is not cached so the next call fetches one" do
      fake_client =
        FakeApiClient.new([
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body: ~s({"access_token":"inf1","expires_in":"Infinity"})
          },
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body: ~s({"access_token":"inf2","expires_in":"Infinity"})
          }
        ])

      {:ok, manager} = PetstoreClient.Auth.OAuth.OAuth2TokenManager.start_link()
      PetstoreClient.Auth.OAuth.OAuth2TokenManager.set_api_client(manager, fake_client)

      params = %{"grant_type" => "client_credentials"}
      token_url = "https://auth.example.com/token"

      first =
        PetstoreClient.Auth.OAuth.OAuth2TokenManager.get_access_token(manager, token_url, params)

      second =
        PetstoreClient.Auth.OAuth.OAuth2TokenManager.get_access_token(manager, token_url, params)

      assert first == "inf1"
      assert second == "inf2"
      assert FakeApiClient.call_count(fake_client) == 2
    end

    test "a token response with a negative lifetime is not cached" do
      # D1: a negative expires_in (e.g. -1) must mark the token as
      # immediately stale so the very next call refetches.
      fake_client =
        FakeApiClient.new([
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body: Jason.encode!(%{"access_token" => "neg1", "expires_in" => -1})
          },
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body: Jason.encode!(%{"access_token" => "neg2", "expires_in" => 3600})
          }
        ])

      {:ok, manager} = PetstoreClient.Auth.OAuth.OAuth2TokenManager.start_link()
      PetstoreClient.Auth.OAuth.OAuth2TokenManager.set_api_client(manager, fake_client)

      params = %{"grant_type" => "client_credentials"}
      token_url = "https://auth.example.com/token"

      first =
        PetstoreClient.Auth.OAuth.OAuth2TokenManager.get_access_token(manager, token_url, params)

      second =
        PetstoreClient.Auth.OAuth.OAuth2TokenManager.get_access_token(manager, token_url, params)

      assert first == "neg1"
      assert second == "neg2"
      assert FakeApiClient.call_count(fake_client) == 2
    end

    test "a failed token request raises an error" do
      fake_client =
        FakeApiClient.new([
          %PetstoreClient.ApiHttpResponse{
            status_code: 401,
            body: Jason.encode!(%{"error" => "invalid_client"})
          }
        ])

      {:ok, manager} = PetstoreClient.Auth.OAuth.OAuth2TokenManager.start_link()
      PetstoreClient.Auth.OAuth.OAuth2TokenManager.set_api_client(manager, fake_client)

      # Group B fix: token endpoint 4xx responses now raise the typed
      # OAuth2ServerException (RFC 6749 §5.2), not a generic RuntimeError.
      assert_raise PetstoreClient.Errors.OAuth2ServerException, fn ->
        PetstoreClient.Auth.OAuth.OAuth2TokenManager.get_access_token(
          manager,
          "https://auth.example.com/token",
          %{"grant_type" => "client_credentials"}
        )
      end
    end

    test "a token error keeps a valid error code when its optional fields are malformed" do
      malformed =
        Jason.encode!(%{
          "error" => "invalid_grant",
          "error_description" => 42,
          "error_uri" => ["x"]
        })

      non_string = Jason.encode!(%{"error" => 7, "error_description" => "x"})

      for {body, code} <- [{malformed, "invalid_grant"}, {non_string, nil}] do
        {:ok, manager} = PetstoreClient.Auth.OAuth.OAuth2TokenManager.start_link()

        PetstoreClient.Auth.OAuth.OAuth2TokenManager.set_api_client(
          manager,
          FakeApiClient.new([
            %PetstoreClient.ApiHttpResponse{status_code: 400, body: body}
          ])
        )

        error =
          assert_raise PetstoreClient.Errors.OAuth2ServerException, fn ->
            PetstoreClient.Auth.OAuth.OAuth2TokenManager.get_access_token(
              manager,
              "https://auth.example.com/token",
              %{"grant_type" => "client_credentials"}
            )
          end

        assert error.code == code
        assert error.description == nil
        assert error.uri == nil
        assert error.raw_body == body
      end
    end

    test "a token response without an access token raises the typed token error" do
      # A 2xx response whose body omits access_token must surface as the typed
      # OAuth2TokenException, not silently cache an empty token.
      fake_client =
        FakeApiClient.new([
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body: Jason.encode!(%{"refresh_token" => "x"})
          }
        ])

      {:ok, manager} = PetstoreClient.Auth.OAuth.OAuth2TokenManager.start_link()
      PetstoreClient.Auth.OAuth.OAuth2TokenManager.set_api_client(manager, fake_client)

      assert_raise PetstoreClient.Errors.OAuth2TokenException, fn ->
        PetstoreClient.Auth.OAuth.OAuth2TokenManager.get_access_token(
          manager,
          "https://auth.example.com/token",
          %{"grant_type" => "client_credentials"}
        )
      end
    end

    test "token post requests no redirect from transport" do
      # Gap 3.2: the token POST must opt out of redirect following at the
      # transport layer. The manager passes no_redirect: true to clients that
      # export send_request/6; this fake captures the propagated options.
      {:ok, opts_agent} = Agent.start_link(fn -> nil end)
      client = NoRedirectCapturingClient.new(opts_agent)

      {:ok, manager} = PetstoreClient.Auth.OAuth.OAuth2TokenManager.start_link()
      PetstoreClient.Auth.OAuth.OAuth2TokenManager.set_api_client(manager, client)

      PetstoreClient.Auth.OAuth.OAuth2TokenManager.get_access_token(
        manager,
        "https://auth.example.com/token",
        %{"grant_type" => "client_credentials"}
      )

      captured = Agent.get(opts_agent, & &1)
      assert Keyword.get(captured, :no_redirect) == true
    end

    # ── 3.2: OAuth2 token redirect refusal ────────────────────────────────
    # RFC 6749 §3.2 forbids redirects at the token endpoint, so the manager
    # must refuse the whole 300-399 range, not only the body-preserving
    # 307/308, rather than replay the credential-bearing POST. Like any non-2xx
    # answer, the refusal is an OAuth2ServerException carrying that status.

    test "token endpoint redirect is rejected" do
      for status <- [301, 302, 303, 307, 308] do
        fake_client =
          FakeApiClient.new([
            %PetstoreClient.ApiHttpResponse{
              status_code: status,
              headers: %{"location" => "https://attacker.example/token"},
              body: ""
            }
          ])

        {:ok, manager} = PetstoreClient.Auth.OAuth.OAuth2TokenManager.start_link()
        PetstoreClient.Auth.OAuth.OAuth2TokenManager.set_api_client(manager, fake_client)

        err =
          assert_raise PetstoreClient.Errors.OAuth2ServerException, fn ->
            PetstoreClient.Auth.OAuth.OAuth2TokenManager.get_access_token(
              manager,
              "https://auth.example.com/token",
              %{"grant_type" => "client_credentials", "client_secret" => "topsecret"}
            )
          end

        assert err.status_code == status, "status #{status}"
      end
    end

    # Token endpoint: a 2xx body that is not JSON is an OAuth2TokenException (never
    # a leaked Jason.DecodeError), and a transport failure propagates as the
    # NetworkException / NetworkTimeoutException it already is.
    test "a transport failure during the token request surfaces as a network error" do
      fetch = fn response ->
        {:ok, manager} = PetstoreClient.Auth.OAuth.OAuth2TokenManager.start_link()

        PetstoreClient.Auth.OAuth.OAuth2TokenManager.set_api_client(
          manager,
          FakeApiClient.new([response])
        )

        PetstoreClient.Auth.OAuth.OAuth2TokenManager.get_access_token(
          manager,
          "https://auth.example.com/token",
          %{"grant_type" => "client_credentials"}
        )
      end

      err =
        assert_raise PetstoreClient.Errors.OAuth2TokenException, fn ->
          fetch.(%PetstoreClient.ApiHttpResponse{status_code: 200, body: "<html>ok</html>"})
        end

      assert err.message == "Token response is not valid JSON"

      err =
        assert_raise PetstoreClient.Errors.OAuth2TokenException, fn ->
          fetch.(%PetstoreClient.ApiHttpResponse{status_code: 200, body: "[1, 2]"})
        end

      assert err.message == "Token response is not a JSON object"

      err =
        assert_raise PetstoreClient.Errors.OAuth2TokenException, fn ->
          fetch.(%PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body: ~s({"access_token": ""})
          })
        end

      assert err.message == "Token response missing or empty access_token field"

      assert_raise PetstoreClient.Errors.NetworkException, fn ->
        fetch.(PetstoreClient.Errors.NetworkException.exception(message: "connection refused"))
      end

      assert_raise PetstoreClient.Errors.NetworkTimeoutException, fn ->
        fetch.(PetstoreClient.Errors.NetworkTimeoutException.exception(message: "timed out"))
      end
    end

    test "token endpoint error response parsed to typed error" do
      # RFC 6749 §5.2: a 4xx response with a JSON error object must surface as a
      # typed OAuth2ServerException carrying code/description/uri.
      fake_client =
        FakeApiClient.new([
          %PetstoreClient.ApiHttpResponse{
            status_code: 400,
            body:
              Jason.encode!(%{
                "error" => "invalid_grant",
                "error_description" => "refresh token expired",
                "error_uri" => "https://docs.example.com/errors/invalid_grant"
              })
          }
        ])

      {:ok, manager} = PetstoreClient.Auth.OAuth.OAuth2TokenManager.start_link()
      PetstoreClient.Auth.OAuth.OAuth2TokenManager.set_api_client(manager, fake_client)

      error =
        assert_raise PetstoreClient.Errors.OAuth2ServerException, fn ->
          PetstoreClient.Auth.OAuth.OAuth2TokenManager.get_access_token(
            manager,
            "https://auth.example.com/token",
            %{"grant_type" => "client_credentials"}
          )
        end

      assert error.status_code == 400
      assert error.code == "invalid_grant"
      assert error.description == "refresh token expired"
      assert error.uri == "https://docs.example.com/errors/invalid_grant"
    end

    test "invalidate access token triggers single refetch under concurrency" do
      # After invalidation, 10 concurrent callers must coalesce into exactly
      # ONE additional token-endpoint call (single-flight), all observing the
      # refreshed token.
      counting_client = NumberingCountingApiClient.new()

      {:ok, manager} = PetstoreClient.Auth.OAuth.OAuth2TokenManager.start_link()
      PetstoreClient.Auth.OAuth.OAuth2TokenManager.set_api_client(manager, counting_client)

      params = %{"grant_type" => "client_credentials"}
      token_url = "https://auth.example.com/token"

      first =
        PetstoreClient.Auth.OAuth.OAuth2TokenManager.get_access_token(manager, token_url, params)

      assert first == "tok1"
      assert NumberingCountingApiClient.call_count(counting_client) == 1

      PetstoreClient.Auth.OAuth.OAuth2TokenManager.invalidate_access_token(manager)

      tokens =
        1..10
        |> Enum.map(fn _ ->
          Task.async(fn ->
            PetstoreClient.Auth.OAuth.OAuth2TokenManager.get_access_token(
              manager,
              token_url,
              params
            )
          end)
        end)
        |> Enum.map(&Task.await(&1, 5_000))

      assert Enum.all?(tokens, &(&1 == "tok2"))
      assert NumberingCountingApiClient.call_count(counting_client) == 2
    end

    test "a bearer or absent token type is accepted" do
      fetch = fn token_type ->
        body = %{"access_token" => "tok", "expires_in" => 3600}
        body = if token_type == :none, do: body, else: Map.put(body, "token_type", token_type)

        {:ok, manager} = PetstoreClient.Auth.OAuth.OAuth2TokenManager.start_link()

        PetstoreClient.Auth.OAuth.OAuth2TokenManager.set_api_client(
          manager,
          FakeApiClient.new([
            %PetstoreClient.ApiHttpResponse{status_code: 200, body: Jason.encode!(body)}
          ])
        )

        PetstoreClient.Auth.OAuth.OAuth2TokenManager.get_access_token(
          manager,
          "https://auth.example.com/token",
          %{"grant_type" => "client_credentials"}
        )
      end

      for accepted <- [:none, "Bearer", "bearer", "BEARER"] do
        assert fetch.(accepted) == "tok"
      end

      for refused <- ["DPoP", "mac", "N_A", 5] do
        err = assert_raise PetstoreClient.Errors.OAuth2TokenException, fn -> fetch.(refused) end
        assert err.message == "Unsupported token_type in token response"
      end
    end

    test "stopping a token manager twice is a no op and a later token request fails with a typed error" do
      counting_client = CountingApiClient.new()
      {:ok, manager} = PetstoreClient.Auth.OAuth.OAuth2TokenManager.start_link()
      PetstoreClient.Auth.OAuth.OAuth2TokenManager.set_api_client(manager, counting_client)

      assert PetstoreClient.Auth.OAuth.OAuth2TokenManager.stop(manager) == :ok
      assert PetstoreClient.Auth.OAuth.OAuth2TokenManager.stop(manager) == :ok

      err =
        assert_raise PetstoreClient.Errors.OAuth2TokenException, fn ->
          PetstoreClient.Auth.OAuth.OAuth2TokenManager.get_access_token(
            manager,
            "https://auth.example.com/token",
            %{"grant_type" => "client_credentials"}
          )
        end

      assert err.message == "The token manager has been stopped."
      assert CountingApiClient.call_count(counting_client) == 0
    end

    test "invalidating the token before any exchange raises nothing and sends no request" do
      counting_client = CountingApiClient.new()

      {:ok, manager} = PetstoreClient.Auth.OAuth.OAuth2TokenManager.start_link()
      PetstoreClient.Auth.OAuth.OAuth2TokenManager.set_api_client(manager, counting_client)

      assert PetstoreClient.Auth.OAuth.OAuth2TokenManager.invalidate_access_token(manager) == :ok
      assert CountingApiClient.call_count(counting_client) == 0
    end

    test "the token endpoint request never carries the transports default headers" do
      {:ok, opts_agent} = Agent.start_link(fn -> nil end)
      client = NoRedirectCapturingClient.new(opts_agent)

      {:ok, manager} = PetstoreClient.Auth.OAuth.OAuth2TokenManager.start_link()
      PetstoreClient.Auth.OAuth.OAuth2TokenManager.set_api_client(manager, client)

      PetstoreClient.Auth.OAuth.OAuth2TokenManager.get_access_token(
        manager,
        "https://auth.example.com/token",
        %{"grant_type" => "client_credentials"}
      )

      captured = Agent.get(opts_agent, & &1)
      assert Keyword.get(captured, :no_default_headers) == true
    end

    test "a form token request writes a space as plus and encodes other reserved punctuation" do
      fake_client =
        FakeApiClient.new([
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body: Jason.encode!(%{"access_token" => "tok", "expires_in" => 3600})
          }
        ])

      {:ok, manager} = PetstoreClient.Auth.OAuth.OAuth2TokenManager.start_link()
      PetstoreClient.Auth.OAuth.OAuth2TokenManager.set_api_client(manager, fake_client)

      PetstoreClient.Auth.OAuth.OAuth2TokenManager.get_access_token(
        manager,
        "https://auth.example.com/token",
        %{"grant_type" => "client_credentials", "client_secret" => "a b*!'()~"}
      )

      assert FakeApiClient.last_body(fake_client) ==
               "grant_type=client_credentials&client_secret=a+b%2A%21%27%28%29~"
    end

    test "when the first code exchange fails no session is recorded" do
      fake_client =
        FakeApiClient.new([
          %PetstoreClient.ApiHttpResponse{
            status_code: 400,
            body: Jason.encode!(%{"error" => "invalid_grant"})
          }
        ])

      {:ok, manager} = PetstoreClient.Auth.OAuth.OAuth2TokenManager.start_link()
      PetstoreClient.Auth.OAuth.OAuth2TokenManager.set_api_client(manager, fake_client)

      assert_raise PetstoreClient.Errors.OAuth2ServerException, fn ->
        PetstoreClient.Auth.OAuth.OAuth2TokenManager.exchange(
          manager,
          "https://auth.example.com/token",
          %{"grant_type" => "authorization_code"}
        )
      end

      refute PetstoreClient.Auth.OAuth.OAuth2TokenManager.exchanged?(manager)
      assert PetstoreClient.Auth.OAuth.OAuth2TokenManager.refresh_token(manager) == nil
    end

    test "token state set and read from several threads never shows a value that was not set" do
      {:ok, manager} = PetstoreClient.Auth.OAuth.OAuth2TokenManager.start_link()
      tokens = for i <- 1..50, do: "tok-#{i}"

      seen =
        tokens
        |> Enum.map(fn token ->
          Task.async(fn ->
            PetstoreClient.Auth.OAuth.OAuth2TokenManager.set_access_token(manager, token)

            PetstoreClient.Auth.OAuth.OAuth2TokenManager.get_access_token(
              manager,
              "https://auth.example.com/token",
              %{}
            )
          end)
        end)
        |> Enum.map(&Task.await(&1, 5_000))

      assert Enum.all?(seen, &(&1 in tokens))
    end
  end

  describe "saved, extended and revoked tokens" do
    alias PetstoreClient.Auth.OAuth.OAuth2Token
    alias PetstoreClient.Auth.OAuth.OAuth2TokenManager
    alias PetstoreClient.SecretString

    @token_url "https://auth.example.com/token"
    @revocation_url "https://auth.example.com/revoke"
    @grant %{"grant_type" => "client_credentials"}

    defp answer(status, body),
      do: %PetstoreClient.ApiHttpResponse{status_code: status, body: body}

    defp manager_on(fake_client) do
      {:ok, manager} = OAuth2TokenManager.start_link()
      OAuth2TokenManager.set_api_client(manager, fake_client)
      manager
    end

    # A listener that sends every token it is told of to the test.
    defp listening(manager) do
      test_pid = self()
      OAuth2TokenManager.set_token_listener(manager, &send(test_pid, {:saved, &1}))
    end

    test "token parameters set by the caller are sent after the grant fields on each token and refresh request and do not replace grant fields" do
      fake_client =
        FakeApiClient.new([
          answer(200, ~s({"access_token":"tok1","refresh_token":"ref1","expires_in":0})),
          answer(200, ~s({"access_token":"tok2","expires_in":3600}))
        ])

      manager = manager_on(fake_client)

      OAuth2TokenManager.set_token_params(manager, %{
        "audience" => "https://api.example.com",
        "grant_type" => "ignored"
      })

      for _call <- 1..2,
          do:
            OAuth2TokenManager.get_access_token(
              manager,
              @token_url,
              Map.put(@grant, "client_id", "id")
            )

      assert FakeApiClient.bodies(fake_client) == [
               "grant_type=client_credentials&client_id=id&audience=https%3A%2F%2Fapi.example.com",
               "grant_type=refresh_token&refresh_token=ref1&client_id=id&audience=https%3A%2F%2Fapi.example.com"
             ]
    end

    test "the token listener is given each token a grant or a refresh obtains with its refresh token and expiry, and no cached token" do
      start_supervised!(%{id: FakeClock, start: {FakeClock, :start, []}})

      fake_client =
        FakeApiClient.new([
          answer(200, ~s({"access_token":"tok1","refresh_token":"ref1","expires_in":3600})),
          answer(200, ~s({"access_token":"tok2"}))
        ])

      manager = manager_on(%{fake_client | clock: FakeClock})
      :ok = listening(manager)

      for wait <- [0, 60_000, 3_600_000] do
        FakeClock.advance(wait)
        OAuth2TokenManager.get_access_token(manager, @token_url, @grant)
      end

      assert_received {:saved, first}
      assert_received {:saved, second}
      refute_received {:saved, _cached}
      assert SecretString.expose(first.access_token) == "tok1"
      assert SecretString.expose(first.refresh_token) == "ref1"
      assert DateTime.compare(first.expires_at, ~U[2024-01-01 00:59:00Z]) == :eq
      assert SecretString.expose(second.access_token) == "tok2"
      assert SecretString.expose(second.refresh_token) == "ref1"
      assert second.expires_at == nil
      refute inspect(first) =~ "tok1"
      refute inspect(first) =~ "ref1"
    end

    test "a restored token is used with no token request until it expires, then its refresh token obtains the next token" do
      start_supervised!(%{id: FakeClock, start: {FakeClock, :start, []}})

      fake_client =
        FakeApiClient.new([answer(200, ~s({"access_token":"tok2","expires_in":3600}))])

      manager = manager_on(%{fake_client | clock: FakeClock})

      OAuth2TokenManager.restore_token(manager, %OAuth2Token{
        access_token: SecretString.new("saved"),
        refresh_token: SecretString.new("saved-refresh"),
        expires_at: DateTime.add(FakeClock.now(), 60, :second)
      })

      assert OAuth2TokenManager.get_access_token(manager, @token_url, @grant) == "saved"
      assert FakeApiClient.call_count(fake_client) == 0
      FakeClock.advance(60_000)
      assert OAuth2TokenManager.get_access_token(manager, @token_url, @grant) == "tok2"

      assert FakeApiClient.bodies(fake_client) == [
               "grant_type=refresh_token&refresh_token=saved-refresh"
             ]
    end

    test "a token listener error fails the call and the obtained token is kept" do
      restored = %OAuth2Token{
        access_token: SecretString.new(""),
        refresh_token: SecretString.new("saved-refresh")
      }

      failures = [
        {:error, RuntimeError.exception("the disk is full")},
        {:exit, {:noproc, {GenServer, :call, [:token_store, :save, 5_000]}}},
        {:throw, :the_disk_is_full}
      ]

      for {kind, reason} <- failures do
        fake_client =
          FakeApiClient.new([answer(200, ~s({"access_token":"tok2","expires_in":3600}))])

        manager = manager_on(fake_client)
        OAuth2TokenManager.restore_token(manager, restored)

        OAuth2TokenManager.set_token_listener(manager, fn _token ->
          :erlang.raise(kind, reason, [])
        end)

        raised =
          try do
            OAuth2TokenManager.get_access_token(manager, @token_url, @grant)
          catch
            caught_kind, caught_reason -> {caught_kind, caught_reason}
          end

        assert raised == {kind, reason}
        assert OAuth2TokenManager.get_access_token(manager, @token_url, @grant) == "tok2"
        assert FakeApiClient.call_count(fake_client) == 1
      end
    end

    test "a revocation with no URL uses the one set on the authenticator, and an argument wins over it" do
      fake_client = FakeApiClient.new([answer(200, ""), answer(200, "")])
      manager = manager_on(fake_client)
      OAuth2TokenManager.set_revocation_url(manager, "https://auth.example.com/configured")

      OAuth2TokenManager.restore_token(manager, %OAuth2Token{
        access_token: SecretString.new("first")
      })

      assert OAuth2TokenManager.revoke_token(manager, nil, %{}) == :ok
      assert FakeApiClient.last_url(fake_client) == "https://auth.example.com/configured"

      OAuth2TokenManager.restore_token(manager, %OAuth2Token{
        access_token: SecretString.new("second")
      })

      assert OAuth2TokenManager.revoke_token(manager, "https://auth.example.com/given", %{}) ==
               :ok

      assert FakeApiClient.last_url(fake_client) == "https://auth.example.com/given"
    end

    test "a revocation with no URL at all is refused before anything is sent and the token is kept" do
      fake_client = FakeApiClient.new([])
      manager = manager_on(fake_client)

      session = %OAuth2Token{
        access_token: SecretString.new("acc"),
        refresh_token: SecretString.new("ref")
      }

      OAuth2TokenManager.restore_token(manager, session)

      for url <- [nil, ""] do
        assert_raise ArgumentError,
                     "No revocation URL is configured; pass one when revoking the token",
                     fn ->
                       OAuth2TokenManager.revoke_token(manager, url, %{})
                     end
      end

      assert OAuth2TokenManager.refresh_token(manager) == "ref"
      assert FakeApiClient.call_count(fake_client) == 0
    end

    test "the authenticator of a scheme that declares x-revocation-url revokes there without an argument" do
      fake_client = FakeApiClient.new([answer(200, "")])

      auth =
        PetstoreClient.Auth.OAuth.MachineAuthClientCredentialsAuthenticator.new(
          "https://api.example.com",
          "explicit-client_id",
          "explicit-client_secret"
        )

      auth = auth.__struct__.set_api_client(auth, fake_client)
      auth.__struct__.restore_token(auth, %OAuth2Token{access_token: SecretString.new("acc")})
      assert auth.__struct__.revoke_token(auth) == :ok
      assert FakeApiClient.last_url(fake_client) == "https://auth.example.com/oauth/revoke"
    end

    test "revoking posts the refresh token, or the access token when none is held, and forgets the session, while a refused revocation keeps it" do
      fake_client =
        FakeApiClient.new([
          answer(503, ~s({"error":"temporarily_unavailable"})),
          answer(200, ""),
          answer(200, "")
        ])

      manager = manager_on(fake_client)
      OAuth2TokenManager.set_token_params(manager, %{"audience" => "a"})
      access = SecretString.new("acc")

      OAuth2TokenManager.restore_token(manager, %OAuth2Token{
        access_token: access,
        refresh_token: SecretString.new("ref")
      })

      revoke = fn opts ->
        OAuth2TokenManager.revoke_token(
          manager,
          @revocation_url,
          %{"client_id" => "id"},
          %{},
          opts
        )
      end

      assert_raise PetstoreClient.Errors.OAuth2ServerException, fn -> revoke.([]) end
      assert OAuth2TokenManager.refresh_token(manager) == "ref"
      assert revoke.([]) == :ok
      assert OAuth2TokenManager.refresh_token(manager) == nil
      assert FakeApiClient.last_url(fake_client) == @revocation_url
      assert revoke.([]) == :ok
      assert FakeApiClient.call_count(fake_client) == 2

      OAuth2TokenManager.restore_token(manager, %OAuth2Token{access_token: access})
      cancelled = PetstoreClient.CancellationToken.new()
      PetstoreClient.CancellationToken.cancel(cancelled)

      assert_raise PetstoreClient.Errors.CancelledException, fn ->
        revoke.(cancellation_token: cancelled)
      end

      assert revoke.([]) == :ok

      assert [_refused, refresh, access_only] = FakeApiClient.bodies(fake_client)
      assert refresh == "client_id=id&token=ref&token_type_hint=refresh_token"
      assert access_only == "client_id=id&token=acc&token_type_hint=access_token"
    end

    test "a scope set passes on the manager's token parameters and listener, saves its token with sorted scopes, and restores and revokes that token" do
      fake_client = FakeApiClient.new([answer(200, ~s({"access_token":"tok1"})), answer(200, "")])
      manager = manager_on(fake_client)
      scoped = OAuth2TokenManager.for_scopes(manager, ["write", "read"])
      OAuth2TokenManager.set_token_params(manager, %{"audience" => "a"})
      :ok = listening(manager)

      OAuth2TokenManager.get_access_token(scoped, @token_url, @grant)

      assert_received {:saved, saved}
      assert saved.scopes == ["read", "write"]
      assert FakeApiClient.last_body(fake_client) == "grant_type=client_credentials&audience=a"

      {:ok, later} = OAuth2TokenManager.start_link()
      OAuth2TokenManager.restore_token(later, saved)
      OAuth2TokenManager.set_api_client(later, fake_client)
      restored = OAuth2TokenManager.for_scopes(later, ["read", "write"])
      assert OAuth2TokenManager.get_access_token(restored, @token_url, @grant) == "tok1"
      assert OAuth2TokenManager.revoke_token(later, @revocation_url, %{}) == :ok
      assert FakeApiClient.last_body(fake_client) == "token=tok1&token_type_hint=access_token"
    end

    test "a token restored while a token request is in flight is kept, the in-flight call returns its own answer, and that answer does not replace the restored token" do
      manager = manager_on(%HeldApiClient{test: self()})

      running =
        Task.async(fn -> OAuth2TokenManager.get_access_token(manager, @token_url, @grant) end)

      assert_receive {:token_request, held}

      restored = %OAuth2Token{access_token: SecretString.new("restored")}
      restoring = Task.async(fn -> OAuth2TokenManager.restore_token(manager, restored) end)
      assert Task.yield(restoring, 50) == nil
      send(held, {:answer, "late"})

      assert Task.await(running) == "late-tok"
      assert Task.await(restoring) == :ok
      assert OAuth2TokenManager.get_access_token(manager, @token_url, @grant) == "restored"
      assert OAuth2TokenManager.refresh_token(manager) == nil
    end

    test "a call that waited for a revocation does not refresh with the revoked refresh token" do
      manager = manager_on(%HeldApiClient{test: self()})

      session = %OAuth2Token{
        access_token: SecretString.new(""),
        refresh_token: SecretString.new("revoked")
      }

      OAuth2TokenManager.restore_token(manager, session)

      revoking =
        Task.async(fn -> OAuth2TokenManager.revoke_token(manager, @revocation_url, %{}) end)

      assert_receive {:token_request, held}

      # The params hold the refresh token as it was before the revocation.
      stale = %{"grant_type" => "refresh_token", "refresh_token" => "revoked"}

      waiting =
        Task.async(fn ->
          assert_raise PetstoreClient.Errors.OAuth2TokenException,
                       "The access token has expired and no refresh token is held",
                       fn -> OAuth2TokenManager.get_access_token(manager, @token_url, stale) end
        end)

      assert Task.yield(waiting, 50) == nil
      send(held, {:answer, "revocation"})
      assert Task.await(revoking) == :ok
      refute_receive {:token_request, _}, 100
      Task.await(waiting)
    end
  end

  describe "a call that joined the token request of another call" do
    test "a call that joined a token request gets its token when the listener fails" do
      counting_client = CountingApiClient.new()

      {:ok, manager} = PetstoreClient.Auth.OAuth.OAuth2TokenManager.start_link()
      PetstoreClient.Auth.OAuth.OAuth2TokenManager.set_api_client(manager, counting_client)

      PetstoreClient.Auth.OAuth.OAuth2TokenManager.set_token_listener(manager, fn _token ->
        raise "the disk is full"
      end)

      params = %{"grant_type" => "client_credentials"}
      token_url = "https://auth.example.com/token"

      results =
        1..10
        |> Enum.map(fn _ ->
          Task.async(fn ->
            try do
              {:ok,
               PetstoreClient.Auth.OAuth.OAuth2TokenManager.get_access_token(
                 manager,
                 token_url,
                 params
               )}
            rescue
              error -> {:raised, error}
            end
          end)
        end)
        |> Enum.map(&Task.await(&1, 5_000))

      assert [{:raised, error}] = Enum.filter(results, &match?({:raised, _}, &1))
      assert Exception.message(error) == "the disk is full"
      assert Enum.count(results, &match?({:ok, "shared-tok"}, &1)) == 9
      assert CountingApiClient.call_count(counting_client) == 1
    end
  end

  describe "OAuth2DeviceAuthorizationAuthenticator" do
    alias PetstoreClient.Auth.OAuth.DeviceAuthorization
    alias PetstoreClient.Auth.OAuth.OAuth2DeviceAuthorizationAuthenticator

    defp json_response(status, body) do
      %PetstoreClient.ApiHttpResponse{
        status_code: status,
        body: if(is_binary(body), do: body, else: Jason.encode!(body))
      }
    end

    # A device authenticator on `fake_client`, which polls on the fake clock: its pauses are
    # recorded and move the clock forward instead of sleeping.
    defp device_authenticator(fake_client, scopes \\ ["read", "write"]) do
      if Process.whereis(FakeClock) do
        FakeClock.reset()
      else
        start_supervised!(%{id: FakeClock, start: {FakeClock, :start, []}})
      end

      auth =
        OAuth2DeviceAuthorizationAuthenticator.new(
          "https://api.example.com",
          "device_client",
          "https://auth.example.com/device",
          "https://auth.example.com/token",
          scopes
        )
        |> OAuth2DeviceAuthorizationAuthenticator.set_api_client(%{
          fake_client
          | clock: FakeClock
        })

      {auth, fn -> FakeClock.pauses() end}
    end

    defp device_authorization(expires_in \\ 600, interval \\ 5) do
      %DeviceAuthorization{
        device_code: "dev_code",
        user_code: "USER-CODE",
        verification_uri: "https://auth.example.com/activate",
        expires_in: expires_in,
        interval: interval
      }
    end

    test "a client id with a control character is refused when the device authenticator is built" do
      for {id, credential} <- [{"a\r\nb", "client id"}] do
        assert_raise ArgumentError,
                     "OAuth2 #{credential} must not contain CR, LF, or NUL characters",
                     fn ->
                       OAuth2DeviceAuthorizationAuthenticator.new(
                         "https://api.example.com",
                         id,
                         "https://auth.example.com/device",
                         "https://auth.example.com/token",
                         ["read"]
                       )
                     end
      end
    end

    test "the device authorization request posts the client id and space separated scopes" do
      fake_client =
        FakeApiClient.new([
          json_response(200, %{
            "device_code" => "dev_code",
            "user_code" => "USER-CODE",
            "verification_uri" => "https://auth.example.com/activate",
            "verification_uri_complete" =>
              "https://auth.example.com/activate?user_code=USER-CODE",
            "expires_in" => 600,
            "interval" => 7
          }),
          json_response(200, %{
            "device_code" => "dev_code",
            "user_code" => "USER-CODE",
            "verification_uri" => "https://auth.example.com/activate",
            "expires_in" => "300"
          })
        ])

      {auth, _pauses} = device_authenticator(fake_client)

      first = OAuth2DeviceAuthorizationAuthenticator.request_device_authorization(auth)
      assert FakeApiClient.last_url(fake_client) == "https://auth.example.com/device"
      refute inspect(first) =~ "dev_code"

      assert FakeApiClient.last_headers(fake_client)["Content-Type"] ==
               "application/x-www-form-urlencoded"

      assert FakeApiClient.last_body(fake_client) == "client_id=device_client&scope=read+write"

      assert first == %DeviceAuthorization{
               device_code: "dev_code",
               user_code: "USER-CODE",
               verification_uri: "https://auth.example.com/activate",
               verification_uri_complete: "https://auth.example.com/activate?user_code=USER-CODE",
               expires_in: 600,
               interval: 7
             }

      second = OAuth2DeviceAuthorizationAuthenticator.request_device_authorization(auth)
      assert second.verification_uri_complete == nil
      assert second.expires_in == 300
      assert second.interval == 5
    end

    test "a negative or malformed device interval is five seconds and such a lifetime is zero" do
      cases = [
        {-1, 0, 5},
        {-0.5, 0, 5},
        {-1.5, 0, 5},
        {"-1", 0, 5},
        {"3600.", 0, 5},
        {".5", 0, 5},
        {"soon", 0, 5},
        {true, 0, 5}
      ]

      for {value, lifetime, interval} <- cases do
        body = %{
          "device_code" => "d",
          "user_code" => "u",
          "verification_uri" => "https://x",
          "expires_in" => value,
          "interval" => value
        }

        {auth, _pauses} = device_authenticator(FakeApiClient.new([json_response(200, body)]))
        read = OAuth2DeviceAuthorizationAuthenticator.request_device_authorization(auth)

        assert {read.expires_in, read.interval} == {lifetime, interval}
      end
    end

    test "an unusable device authorization response is a token error" do
      cases = [
        {"not json", "Device authorization response is not valid JSON"},
        {"[1]", "Device authorization response is not a JSON object"},
        {~s({"user_code":"u","verification_uri":"https://v"}),
         "Device authorization response missing or empty device_code field"},
        {~s({"device_code":"d","user_code":"","verification_uri":"https://v"}),
         "Device authorization response missing or empty user_code field"},
        {~s({"device_code":"d","user_code":"u","verification_uri":7}),
         "Device authorization response missing or empty verification_uri field"}
      ]

      for {body, message} <- cases do
        {auth, _pauses} = device_authenticator(FakeApiClient.new([json_response(200, body)]))

        assert_raise PetstoreClient.Errors.OAuth2TokenException, message, fn ->
          OAuth2DeviceAuthorizationAuthenticator.request_device_authorization(auth)
        end
      end
    end

    test "a non success device authorization answer is a server error" do
      {auth, _pauses} =
        device_authenticator(
          FakeApiClient.new([json_response(400, %{"error" => "invalid_client"})])
        )

      error =
        assert_raise PetstoreClient.Errors.OAuth2ServerException, fn ->
          OAuth2DeviceAuthorizationAuthenticator.request_device_authorization(auth)
        end

      assert error.status_code == 400
      assert error.code == "invalid_client"
    end

    test "polling posts the device code grant and keeps polling while authorization is pending" do
      fake_client =
        FakeApiClient.new([
          json_response(400, %{"error" => "authorization_pending"}),
          json_response(400, %{"error" => "authorization_pending"}),
          json_response(200, %{"access_token" => "device_tok", "expires_in" => 3600})
        ])

      {auth, pauses} = device_authenticator(fake_client)

      OAuth2DeviceAuthorizationAuthenticator.poll_for_token(auth, device_authorization())
      assert FakeApiClient.call_count(fake_client) == 3
      assert FakeApiClient.last_url(fake_client) == "https://auth.example.com/token"

      assert Enum.uniq(FakeApiClient.bodies(fake_client)) == [
               "grant_type=urn%3Aietf%3Aparams%3Aoauth%3Agrant-type%3Adevice_code&client_id=device_client&device_code=dev_code"
             ]

      assert pauses.() == [5, 5, 5]
    end

    test "a slow down answer adds five seconds to the polling interval" do
      fake_client =
        FakeApiClient.new([
          json_response(400, %{"error" => "slow_down"}),
          json_response(200, %{"access_token" => "device_tok", "expires_in" => 3600})
        ])

      {auth, pauses} = device_authenticator(fake_client)

      OAuth2DeviceAuthorizationAuthenticator.poll_for_token(auth, device_authorization())
      assert pauses.() == [5, 10]
    end

    test "a refused grant or other token error ends polling with the oauth2 server error" do
      for code <- ["access_denied", "expired_token"] do
        {auth, _pauses} =
          device_authenticator(FakeApiClient.new([json_response(400, %{"error" => code})]))

        error =
          assert_raise PetstoreClient.Errors.OAuth2ServerException, fn ->
            OAuth2DeviceAuthorizationAuthenticator.poll_for_token(auth, device_authorization())
          end

        assert error.code == code
      end

      fake_client =
        FakeApiClient.new([
          json_response(400, %{"error" => "authorization_pending"}),
          json_response(400, %{"error" => "authorization_pending"})
        ])

      {auth, pauses} = device_authenticator(fake_client)

      assert_raise PetstoreClient.Errors.OAuth2TokenException,
                   "Device authorization expired before the user approved it",
                   fn ->
                     OAuth2DeviceAuthorizationAuthenticator.poll_for_token(
                       auth,
                       device_authorization(12, 5)
                     )
                   end

      assert pauses.() == [5, 5]
      assert FakeApiClient.call_count(fake_client) == 2
    end

    test "polling past expires in ends with the oauth2 token error" do
      fake_client =
        FakeApiClient.new([
          json_response(400, %{"error" => "authorization_pending"}),
          json_response(400, %{"error" => "authorization_pending"})
        ])

      {auth, pauses} = device_authenticator(fake_client)

      assert_raise PetstoreClient.Errors.OAuth2TokenException,
                   "Device authorization expired before the user approved it",
                   fn ->
                     OAuth2DeviceAuthorizationAuthenticator.poll_for_token(
                       auth,
                       device_authorization(12, 5)
                     )
                   end

      assert FakeApiClient.call_count(fake_client) == 2
      assert pauses.() == [5, 5]
    end

    test "before polling completes the authenticator refuses and afterwards sends the token" do
      {auth, _pauses} =
        device_authenticator(
          FakeApiClient.new([
            json_response(200, %{"access_token" => "device_tok", "expires_in" => 3600})
          ])
        )

      assert_raise RuntimeError, "Must call poll_for_token() before making API requests", fn ->
        OAuth2DeviceAuthorizationAuthenticator.auth_headers(auth)
      end

      OAuth2DeviceAuthorizationAuthenticator.poll_for_token(auth, device_authorization())

      assert OAuth2DeviceAuthorizationAuthenticator.auth_headers(auth) == %{
               "Authorization" => "Bearer device_tok"
             }

      assert inspect(auth) =~ ~s(client_id: "device_client")
    end

    test "an expired device token with no refresh token fails locally and sends nothing" do
      fake_client =
        FakeApiClient.new([
          json_response(200, %{"access_token" => "device_tok", "expires_in" => 0})
        ])

      {auth, _pauses} = device_authenticator(fake_client)
      OAuth2DeviceAuthorizationAuthenticator.poll_for_token(auth, device_authorization())

      assert_raise PetstoreClient.Errors.OAuth2TokenException,
                   "The access token has expired and no refresh token is held",
                   fn ->
                     OAuth2DeviceAuthorizationAuthenticator.auth_headers(auth)
                   end

      assert FakeApiClient.call_count(fake_client) == 1
    end

    test "a restored token authenticates without a poll and a revoked one needs a new approval" do
      fake_client = FakeApiClient.new([json_response(200, "")])
      {auth, _pauses} = device_authenticator(fake_client)

      saved = %PetstoreClient.Auth.OAuth.OAuth2Token{
        access_token: PetstoreClient.SecretString.new("saved")
      }

      auth = OAuth2DeviceAuthorizationAuthenticator.restore_token(auth, saved)

      assert OAuth2DeviceAuthorizationAuthenticator.auth_headers(auth) == %{
               "Authorization" => "Bearer saved"
             }

      assert OAuth2DeviceAuthorizationAuthenticator.revoke_token(
               auth,
               "https://auth.example.com/revoke"
             ) == :ok

      assert FakeApiClient.bodies(fake_client) == [
               "client_id=device_client&token=saved&token_type_hint=access_token"
             ]

      assert_raise RuntimeError, "Must call poll_for_token() before making API requests", fn ->
        OAuth2DeviceAuthorizationAuthenticator.auth_headers(auth)
      end
    end

    test "cancelling a device poll ends the wait with the cancelled error" do
      fake_client =
        FakeApiClient.new([
          json_response(200, %{"access_token" => "device_tok", "expires_in" => 3600})
        ])

      {auth, pauses} = device_authenticator(fake_client)
      token = PetstoreClient.CancellationToken.new()
      :ok = PetstoreClient.CancellationToken.cancel(token)

      assert_raise PetstoreClient.Errors.CancelledException, fn ->
        OAuth2DeviceAuthorizationAuthenticator.poll_for_token(auth, device_authorization(),
          cancellation_token: token
        )
      end

      assert FakeApiClient.call_count(fake_client) == 0
      assert pauses.() == []
    end

    test "the generated device scheme wrapper passes the spec urls and scopes in declared order" do
      start_supervised!(%{id: FakeClock, start: {FakeClock, :start, []}})

      fake_client =
        FakeApiClient.new([
          json_response(200, %{
            "device_code" => "dev-code",
            "user_code" => "USER-CODE",
            "verification_uri" => "https://auth.example.com/activate",
            "expires_in" => 600
          }),
          json_response(200, %{"access_token" => "device_tok", "expires_in" => 3600})
        ])

      auth =
        PetstoreClient.Auth.OAuth.DeviceAuthDeviceAuthorizationAuthenticator.new(
          "https://api.example.com",
          "wrapper_id"
        )
        |> OAuth2DeviceAuthorizationAuthenticator.set_api_client(%{
          fake_client
          | clock: FakeClock
        })

      assert auth.device_authorization_url == "https://auth.example.com/oauth/device"
      assert auth.token_url == "https://auth.example.com/oauth/token"
      assert auth.scopes == ["pets:read", "pets:write"]

      authorization = OAuth2DeviceAuthorizationAuthenticator.request_device_authorization(auth)
      assert FakeApiClient.last_url(fake_client) == "https://auth.example.com/oauth/device"

      assert FakeApiClient.last_body(fake_client) ==
               URI.encode_query(%{
                 "client_id" => "wrapper_id",
                 "scope" => Enum.join(["pets:read", "pets:write"], " ")
               })

      OAuth2DeviceAuthorizationAuthenticator.poll_for_token(auth, authorization)
      assert FakeApiClient.last_url(fake_client) == "https://auth.example.com/oauth/token"

      assert URI.decode_query(FakeApiClient.last_body(fake_client)) == %{
               "grant_type" => "urn:ietf:params:oauth:grant-type:device_code",
               "client_id" => "wrapper_id",
               "device_code" => "dev-code"
             }
    end
  end

  test "a bearer token type is accepted in any letter case" do
    for token_type <- ["bearer", "Bearer", "BEARER", "bEaReR"] do
      fake_client =
        FakeApiClient.new([
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body: Jason.encode!(%{"access_token" => "cased", "token_type" => token_type})
          }
        ])

      {:ok, manager} = PetstoreClient.Auth.OAuth.OAuth2TokenManager.start_link()
      PetstoreClient.Auth.OAuth.OAuth2TokenManager.set_api_client(manager, fake_client)

      assert PetstoreClient.Auth.OAuth.OAuth2TokenManager.get_access_token(
               manager,
               "https://auth.example.com/token",
               %{"grant_type" => "client_credentials"}
             ) == "cased"
    end
  end

  test "an oversized lifetime is clamped rather than overflowing" do
    fake_client =
      FakeApiClient.new([
        %PetstoreClient.ApiHttpResponse{
          status_code: 200,
          body: Jason.encode!(%{"access_token" => "a1", "expires_in" => 99_999_999_999_999_999})
        }
      ])

    {:ok, manager} = PetstoreClient.Auth.OAuth.OAuth2TokenManager.start_link()
    PetstoreClient.Auth.OAuth.OAuth2TokenManager.set_api_client(manager, fake_client)

    params = %{"grant_type" => "client_credentials"}
    token_url = "https://auth.example.com/token"

    for _ <- 1..2 do
      assert PetstoreClient.Auth.OAuth.OAuth2TokenManager.get_access_token(
               manager,
               token_url,
               params
             ) == "a1"
    end

    assert FakeApiClient.call_count(fake_client) == 1
  end

  test "expires in is honoured only as a decimal otherwise the token is stale" do
    for text <- ["3600.", ".5", "1e3", "-1", "0x10", "NaN", ""] do
      assert PetstoreClient.Auth.OAuth.OAuth2TokenManager.lifetime_seconds(text) == 0, text
    end

    assert PetstoreClient.Auth.OAuth.OAuth2TokenManager.lifetime_seconds("3600") == 3600
    assert PetstoreClient.Auth.OAuth.OAuth2TokenManager.lifetime_seconds("3600.5") == 3600
    assert PetstoreClient.Auth.OAuth.OAuth2TokenManager.lifetime_seconds(" 12 ") == 12

    fake_client =
      FakeApiClient.new([
        %PetstoreClient.ApiHttpResponse{
          status_code: 200,
          body: Jason.encode!(%{"access_token" => "e1", "expires_in" => "1e3"})
        },
        %PetstoreClient.ApiHttpResponse{
          status_code: 200,
          body: Jason.encode!(%{"access_token" => "e2", "expires_in" => " 3600 "})
        }
      ])

    {:ok, manager} = PetstoreClient.Auth.OAuth.OAuth2TokenManager.start_link()
    PetstoreClient.Auth.OAuth.OAuth2TokenManager.set_api_client(manager, fake_client)

    params = %{"grant_type" => "client_credentials"}
    token_url = "https://auth.example.com/token"

    assert PetstoreClient.Auth.OAuth.OAuth2TokenManager.get_access_token(
             manager,
             token_url,
             params
           ) == "e1"

    assert PetstoreClient.Auth.OAuth.OAuth2TokenManager.get_access_token(
             manager,
             token_url,
             params
           ) == "e2"

    assert PetstoreClient.Auth.OAuth.OAuth2TokenManager.get_access_token(
             manager,
             token_url,
             params
           ) == "e2"

    assert FakeApiClient.call_count(fake_client) == 2
  end
end
