defmodule PetstoreClient.Api.StoreApiTest do
  use ExUnit.Case, async: true

  setup do
    base_url = System.get_env("API_BASE_URL", "http://localhost:4010")

    config =
      PetstoreClient.Configuration.new(
        base_url: base_url,
        default_headers: %{"Authorization" => "Bearer test-token"}
      )

    api = PetstoreClient.Api.StoreApi.new(nil, config)

    %{api: api}
  end

  test "an API group can be constructed with no arguments" do
    assert %PetstoreClient.Api.StoreApi{} = PetstoreClient.Api.StoreApi.new()
  end

  test "getting the inventory returns the counts by status", %{api: api} do
    assert {:ok, result} = PetstoreClient.Api.StoreApi.get_inventory(api)
    assert is_map(result)
  end

  test "placing an order returns the placed order", %{api: api} do
    order = %PetstoreClient.Models.Order{
      id: :rand.uniform(1_000_000_000),
      pet_id: :rand.uniform(1_000_000_000),
      quantity: 1,
      ship_date: DateTime.utc_now() |> DateTime.to_iso8601(),
      status: :placed,
      complete: false
    }

    assert {:ok, result} = PetstoreClient.Api.StoreApi.place_order(api, order)
    assert result != nil
    assert result.id != nil
  end

  test "get inventory with http info returns the full result with its status code", %{api: api} do
    assert {:ok, result} = PetstoreClient.Api.StoreApi.get_inventory_with_http_info(api)
    assert result.status_code >= 200 and result.status_code < 300
    assert result.data != nil
  end

  test "place order with http info returns the full result with its status code", %{api: api} do
    order = %PetstoreClient.Models.Order{
      id: :rand.uniform(1_000_000_000),
      pet_id: :rand.uniform(1_000_000_000),
      quantity: 1,
      ship_date: DateTime.utc_now() |> DateTime.to_iso8601(),
      status: :placed,
      complete: false
    }

    assert {:ok, result} = PetstoreClient.Api.StoreApi.place_order_with_http_info(api, order)
    assert result.status_code >= 200 and result.status_code < 300
    assert result.data != nil
  end

  test "getting an order by id returns that order", %{api: api} do
    assert {:ok, result} =
             PetstoreClient.Api.StoreApi.get_order_by_id(api, :rand.uniform(1_000_000_000))

    assert result != nil
    assert result.id != nil
  end

  test "get order by id with http info returns the full result with its status code", %{api: api} do
    assert {:ok, result} =
             PetstoreClient.Api.StoreApi.get_order_by_id_with_http_info(
               api,
               :rand.uniform(1_000_000_000)
             )

    assert result.status_code >= 200 and result.status_code < 300
    assert result.data != nil
  end

  test "deleting an order sends the delete request", %{api: api} do
    assert {:ok, _result} =
             PetstoreClient.Api.StoreApi.delete_order(api, :rand.uniform(1_000_000_000))
  end

  defp new_store_api_for_mock(status, content_type, body) do
    {:ok, socket} = :gen_tcp.listen(0, [:binary, active: false, reuseaddr: true])
    {:ok, port} = :inet.port(socket)

    spawn(fn ->
      {:ok, client} = :gen_tcp.accept(socket)
      {:ok, _data} = :gen_tcp.recv(client, 0)

      response =
        "HTTP/1.1 #{status} OK\r\nContent-Type: #{content_type}\r\nContent-Length: #{byte_size(body)}\r\n\r\n#{body}"

      :gen_tcp.send(client, response)
      :gen_tcp.close(client)
      :gen_tcp.close(socket)
    end)

    config =
      PetstoreClient.Configuration.new(
        base_url: "http://127.0.0.1:#{port}",
        default_headers: %{}
      )

    # A mock answers one connection, so a retry would find nobody listening.
    client =
      PetstoreClient.DefaultApiClient.new(PetstoreClient.TransportOptions.new(max_retries: 0))

    PetstoreClient.Api.StoreApi.new(client, config)
  end

  test "getting an order that is not found raises the not found error" do
    api = new_store_api_for_mock(404, "application/json", ~s({"message":"Order not found"}))

    assert {:error, %PetstoreClient.Errors.NotFoundException{status_code: 404}} =
             PetstoreClient.Api.StoreApi.get_order_by_id(api, 99_999)
  end

  test "placing an order that fails with a server error raises the server error" do
    api = new_store_api_for_mock(500, "application/json", ~s({"message":"Internal server error"}))

    order = %PetstoreClient.Models.Order{
      id: :rand.uniform(1_000_000_000),
      pet_id: :rand.uniform(1_000_000_000),
      quantity: 1,
      status: :placed,
      complete: false
    }

    assert {:error, %PetstoreClient.Errors.InternalServerErrorException{status_code: 500}} =
             PetstoreClient.Api.StoreApi.place_order(api, order)
  end

  test "reserve stock decodes a 201 body as the new receipt" do
    existing =
      new_store_api_for_mock(200, "application/json", ~s({"reservationId":7,"quantity":2}))

    assert {:ok, %PetstoreClient.Models.Reservation{reservation_id: 7, quantity: 2}} =
             PetstoreClient.Api.StoreApi.reserve_stock(existing)

    created =
      new_store_api_for_mock(
        201,
        "application/json",
        ~s({"receiptCode":"r-1","expiresAt":"2030-01-01T00:00:00.000+00:00"})
      )

    assert {:ok, %PetstoreClient.Models.ReservationReceipt{receipt_code: "r-1"}} =
             PetstoreClient.Api.StoreApi.reserve_stock(created)
  end

  test "a success status no declared response names decodes as the operations union return type" do
    accepted =
      new_store_api_for_mock(202, "application/json", ~s({"reservationId":7,"quantity":2}))

    assert {:ok, %PetstoreClient.Models.Reservation{reservation_id: 7, quantity: 2}} =
             PetstoreClient.Api.StoreApi.reserve_stock(accepted)
  end

  test "a binary success body beside a JSON one is the bytes member of the union" do
    for status <- [200, 203] do
      file = new_store_api_for_mock(status, "application/octet-stream", "shelf")
      assert {:ok, "shelf"} = PetstoreClient.Api.StoreApi.export_shelves(file)
    end

    for status <- [202, 203] do
      accepted =
        new_store_api_for_mock(
          status,
          "application/json",
          ~s({"receiptCode":"R-1","expiresAt":"2030-01-01T00:00:00Z"})
        )

      assert {:ok, %PetstoreClient.Models.ReservationReceipt{receipt_code: "R-1"}} =
               PetstoreClient.Api.StoreApi.export_shelves(accepted)
    end
  end

  test "a 200 response from reserve stock decodes as the existing reservation" do
    existing =
      new_store_api_for_mock(200, "application/json", ~s({"reservationId":9,"quantity":3}))

    assert {:ok, %PetstoreClient.Models.Reservation{reservation_id: 9, quantity: 3}} =
             PetstoreClient.Api.StoreApi.reserve_stock(existing)
  end

  test "a response body is checked only against the schema of its own status code" do
    created =
      new_store_api_for_mock(201, "application/json", ~s({"reservationId":1,"quantity":2}))

    assert_raise PetstoreClient.Errors.SerializationException,
                 ~r/Missing required field 'receiptCode'/,
                 fn ->
                   PetstoreClient.Api.StoreApi.reserve_stock(created)
                 end

    existing =
      new_store_api_for_mock(
        200,
        "application/json",
        ~s({"receiptCode":"r-1","expiresAt":"2030-01-01T00:00:00.000+00:00"})
      )

    assert_raise PetstoreClient.Errors.SerializationException,
                 ~r/Missing required field 'reservationId'/,
                 fn ->
                   PetstoreClient.Api.StoreApi.reserve_stock(existing)
                 end
  end

  test "a malformed 2xx JSON body propagates the deserialization error" do
    api = new_store_api_for_mock(200, "application/json", ~s({"id":))

    assert_raise PetstoreClient.Errors.SerializationException,
                 ~r/Failed to deserialize JSON/,
                 fn ->
                   PetstoreClient.Api.StoreApi.get_order_by_id(api, 1)
                 end
  end

  test "a bare JSON null body from a model operation raises an API error naming the operation" do
    api = new_store_api_for_mock(200, "application/json", "null")

    assert {:error, %PetstoreClient.Errors.ApiException{message: message}} =
             PetstoreClient.Api.StoreApi.get_order_by_id(api, 1)

    assert message == "Expected a response body for get_order_by_id but received none"
  end

  test "a map operation that receives a bare JSON null body raises an API error" do
    api = new_store_api_for_mock(200, "application/json", "null")

    assert {:error, %PetstoreClient.Errors.ApiException{}} =
             PetstoreClient.Api.StoreApi.get_inventory(api)
  end

  # F1161: the typed status routes of the mock answer getOrderById with each
  # status, and the matching status-specific error struct is chosen. The route
  # /test/status/<code>/store/order/<id> is reached by putting the status in
  # the base URL.
  test "getOrderById picks the status specific error class for each typed status route" do
    chasm_url = System.fetch_env!("CHASM_HTTP_URL")

    client =
      PetstoreClient.DefaultApiClient.new(PetstoreClient.TransportOptions.new(max_retries: 0))

    cases = [
      {400, PetstoreClient.Errors.BadRequestException},
      {401, PetstoreClient.Errors.UnauthorizedException},
      {403, PetstoreClient.Errors.ForbiddenException},
      {409, PetstoreClient.Errors.ConflictException},
      {418, PetstoreClient.Errors.ClientException},
      {422, PetstoreClient.Errors.UnprocessableEntityException},
      {502, PetstoreClient.Errors.BadGatewayException}
    ]

    for {status, module} <- cases do
      config =
        PetstoreClient.Configuration.new(
          base_url: "#{chasm_url}/test/status/#{status}",
          default_headers: %{}
        )

      api = PetstoreClient.Api.StoreApi.new(client, config)

      assert {:error, error} = PetstoreClient.Api.StoreApi.get_order_by_id(api, 1)
      assert error.__struct__ == module
      assert error.status_code == status
    end
  end

  test "an error response is thrown as the exception class for its status through the typed routes" do
    chasm_url = System.fetch_env!("CHASM_HTTP_URL")

    client =
      PetstoreClient.DefaultApiClient.new(PetstoreClient.TransportOptions.new(max_retries: 0))

    cases = [
      {404, PetstoreClient.Errors.NotFoundException},
      {500, PetstoreClient.Errors.InternalServerErrorException}
    ]

    for {status, module} <- cases do
      config =
        PetstoreClient.Configuration.new(
          base_url: "#{chasm_url}/test/status/#{status}",
          default_headers: %{}
        )

      api = PetstoreClient.Api.StoreApi.new(client, config)

      assert {:error, error} = PetstoreClient.Api.StoreApi.get_order_by_id(api, 1)
      assert error.__struct__ == module
      assert error.status_code == status
    end
  end

  test "deleting an order that is not found raises the not found error" do
    api = new_store_api_for_mock(404, "application/json", ~s({"message":"Order not found"}))

    assert {:error, %PetstoreClient.Errors.NotFoundException{status_code: 404}} =
             PetstoreClient.Api.StoreApi.delete_order(api, 99_999)
  end

  # Nested container deserialization: getGroupedCategories returns
  # Array<Record<string, Category>>. Each leaf of the array-of-maps must be
  # decoded into a typed Category struct, not left as a raw map.
  test "get grouped categories deserializes nested leaves to typed models" do
    body = ~s([{"a":{"id":1,"name":"Dogs"}},{"b":{"id":2,"name":"Cats"}}])
    api = new_store_api_for_mock(200, "application/json", body)

    assert {:ok, result} = PetstoreClient.Api.StoreApi.get_grouped_categories(api)
    assert length(result) == 2
    assert %PetstoreClient.Models.Category{} = Enum.at(result, 0)["a"]
    assert Enum.at(result, 0)["a"].id == 1
    assert Enum.at(result, 0)["a"].name == "Dogs"
    assert %PetstoreClient.Models.Category{} = Enum.at(result, 1)["b"]
    assert Enum.at(result, 1)["b"].id == 2
    assert Enum.at(result, 1)["b"].name == "Cats"
  end

  # A module-style api_client that records the request it was handed and
  # answers with a canned JSON body.
  defmodule StubApiClient do
    use Agent

    def start(body) do
      name = :"#{__MODULE__}-#{System.unique_integer([:positive])}"
      {:ok, _pid} = Agent.start_link(fn -> %{request: nil, body: body} end, name: name)
      Process.put(__MODULE__, name)
      {:ok, name}
    end

    def captured(name), do: Agent.get(name, & &1.request)

    def send_request(method, url, headers, body) do
      name = Process.get(__MODULE__)

      Agent.get_and_update(name, fn state ->
        response = %PetstoreClient.ApiHttpResponse{
          status_code: 200,
          body: state.body,
          headers: %{"Content-Type" => "application/json"}
        }

        {response, %{state | request: %{method: method, url: url, headers: headers, body: body}}}
      end)
    end
  end

  test "place order without an argument sends no body" do
    {:ok, name} = StubApiClient.start(~s({"id":1}))
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    api = PetstoreClient.Api.StoreApi.new(StubApiClient, config)

    assert {:ok, result} = PetstoreClient.Api.StoreApi.place_order(api)
    assert result.id == 1

    captured = StubApiClient.captured(name)
    assert captured.method == :post
    assert captured.body == nil
    refute Map.has_key?(captured.headers, "Content-Type")

    Agent.stop(name)
  end

  test "the with http info variant returns a result with status data headers and raw body", %{
    api: api
  } do
    assert {:ok, result} = PetstoreClient.Api.StoreApi.get_inventory_with_http_info(api)
    assert result.status_code >= 200 and result.status_code < 300
    assert result.data != nil
    assert is_map(result.headers)
    assert is_binary(result.raw_body)
  end

  test "a query array with unique items is sent as one key value pair per item" do
    {:ok, name} = StubApiClient.start("")
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    api = PetstoreClient.Api.StoreApi.new(StubApiClient, config)

    options = %PetstoreClient.Api.Options.SearchStoreOptions{labels: MapSet.new(["red", "blue"])}

    _result = PetstoreClient.Api.StoreApi.search_store(api, options)

    query =
      StubApiClient.captured(name).url
      |> String.split("?")
      |> List.last()
      |> URI.query_decoder()
      |> Enum.to_list()

    assert Enum.sort(query) == [{"labels", "blue"}, {"labels", "red"}]

    Agent.stop(name)
  end

  test "content json query param is the object serializer output" do
    {:ok, name} = StubApiClient.start("")
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    api = PetstoreClient.Api.StoreApi.new(StubApiClient, config)

    photo = %PetstoreClient.Models.PhotoMetadata{
      caption: "a<b",
      taken_at: ~U[2024-01-15 10:30:00Z]
    }

    options = %PetstoreClient.Api.Options.SearchStoreOptions{q: photo}

    _result = PetstoreClient.Api.StoreApi.search_store(api, options)

    captured = StubApiClient.captured(name)
    query = captured.url |> String.split("?") |> List.last() |> URI.decode_query()
    assert query["q"] == PetstoreClient.ObjectSerializer.serialize(photo)

    Agent.stop(name)
  end

  test "get matrix decodes an array of integer arrays" do
    {:ok, name} = StubApiClient.start("[[1,2],[3]]")
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    api = PetstoreClient.Api.StoreApi.new(StubApiClient, config)

    assert {:ok, [[1, 2], [3]]} = PetstoreClient.Api.StoreApi.get_matrix(api)

    Agent.stop(name)
  end

  test "a nested array response with an element of the wrong type raises a serialization error" do
    for bad <- [~s([[1,"2"]]), "[[1.5]]", "[[null]]"] do
      {:ok, name} = StubApiClient.start(bad)
      config = PetstoreClient.Configuration.new(base_url: "http://localhost")
      api = PetstoreClient.Api.StoreApi.new(StubApiClient, config)

      assert_raise PetstoreClient.Errors.SerializationException, fn ->
        PetstoreClient.Api.StoreApi.get_matrix(api)
      end

      Agent.stop(name)
    end
  end

  # A named-enum ($ref) parameter goes on the wire as its declared value in a
  # path, a query string and a header, never as the atom's debug form.
  test "get by swatch sends the enum wire value in the path, query and header" do
    {:ok, name} = StubApiClient.start(~s({"id":1,"name":"sample"}))
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    api = PetstoreClient.Api.StoreApi.new(StubApiClient, config)

    options = %PetstoreClient.Api.Options.GetBySwatchOptions{
      query_swatch: PetstoreClient.Models.Swatch.green(),
      preferred_swatch: PetstoreClient.Models.Swatch.blue()
    }

    assert {:ok, %PetstoreClient.Models.Category{id: 1}} =
             PetstoreClient.Api.StoreApi.get_by_swatch(
               api,
               PetstoreClient.Models.Swatch.red(),
               options
             )

    captured = StubApiClient.captured(name)
    assert captured.url == "http://localhost/store/by-swatch/red?querySwatch=green"
    assert captured.headers["Preferred-Swatch"] == "blue"

    Agent.stop(name)
  end

  # An operation with no query, header, form or cookie parameter and no security
  # still takes an options struct, which carries only the per-call settings.
  test "has no per call authenticator on any Options object" do
    {:ok, name} = StubApiClient.start(~s({"available":1}))
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    api = PetstoreClient.Api.StoreApi.new(StubApiClient, config)

    options = %PetstoreClient.Api.Options.GetInventoryOptions{
      timeout: 30_000,
      headers: %{"X-Trace" => "1"},
      max_retries: 0
    }

    refute Map.has_key?(options, :auth)
    assert {:ok, %{"available" => 1}} = PetstoreClient.Api.StoreApi.get_inventory(api, options)
    assert StubApiClient.captured(name).headers["X-Trace"] == "1"

    Agent.stop(name)
  end

  test "an operation without parameters or security takes per call headers" do
    {:ok, name} = StubApiClient.start(~s({"available":1}))
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    api = PetstoreClient.Api.StoreApi.new(StubApiClient, config)

    assert {:ok, _inventory} =
             PetstoreClient.Api.StoreApi.get_inventory(api, nil, headers: %{"X-Trace" => "2"})

    assert StubApiClient.captured(name).headers["X-Trace"] == "2"

    assert_raise ArgumentError,
                 "Invalid maxRetries: must be a non-negative integer (got -1)",
                 fn ->
                   PetstoreClient.Api.StoreApi.get_inventory(
                     api,
                     %PetstoreClient.Api.Options.GetInventoryOptions{max_retries: -1}
                   )
                 end

    Agent.stop(name)
  end

  # F857: an operation declared `security: []` sends no credential, however many
  # a client holds; an operation that inherits the root requirement (petStoreBasic
  # or petStoreBearer) uses the first of those two the client holds.
  test "an operation with empty security sends no scheme credential" do
    {:ok, name} = StubApiClient.start(~s({"available":1}))
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    default = %{auth_headers: %{"Authorization" => "default"}}
    schemes = %{"petStoreBasic" => %{auth_headers: %{"Authorization" => "basic"}}}
    api = PetstoreClient.Api.StoreApi.new(StubApiClient, config, default, schemes)

    assert {:ok, _inventory} = PetstoreClient.Api.StoreApi.get_inventory(api)

    refute Map.has_key?(StubApiClient.captured(name).headers, "Authorization")

    Agent.stop(name)
  end

  test "each operation sends the credential of its own scheme" do
    {:ok, name} = StubApiClient.start(~s({"id":1}))
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    bearer = %{auth_headers: %{"Authorization" => "bearer"}}

    api =
      PetstoreClient.Api.StoreApi.new(StubApiClient, config, nil, %{"petStoreBearer" => bearer})

    assert {:ok, _order} =
             PetstoreClient.Api.StoreApi.place_order(api, %PetstoreClient.Models.Order{id: 1})

    assert StubApiClient.captured(name).headers["Authorization"] == "bearer"

    assert {:ok, _inventory} = PetstoreClient.Api.StoreApi.get_inventory(api)
    refute Map.has_key?(StubApiClient.captured(name).headers, "Authorization")

    basic = %{auth_headers: %{"Authorization" => "basic"}}

    basic_api =
      PetstoreClient.Api.StoreApi.new(StubApiClient, config, nil, %{"petStoreBasic" => basic})

    assert {:ok, _order} =
             PetstoreClient.Api.StoreApi.place_order(basic_api, %PetstoreClient.Models.Order{
               id: 1
             })

    assert StubApiClient.captured(name).headers["Authorization"] == "basic"

    Agent.stop(name)
  end

  test "an operation uses the first scheme of its security requirement that the client holds" do
    {:ok, name} = StubApiClient.start(~s({"id":1}))
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    bearer = %{auth_headers: %{"Authorization" => "bearer"}}
    basic = %{auth_headers: %{"Authorization" => "basic"}}
    order = %PetstoreClient.Models.Order{id: 1}

    api =
      PetstoreClient.Api.StoreApi.new(StubApiClient, config, nil, %{"petStoreBearer" => bearer})

    assert {:ok, _order} = PetstoreClient.Api.StoreApi.place_order(api, order)
    assert StubApiClient.captured(name).headers["Authorization"] == "bearer"

    both =
      PetstoreClient.Api.StoreApi.new(StubApiClient, config, nil, %{
        "petStoreBearer" => bearer,
        "petStoreBasic" => basic
      })

    assert {:ok, _order} = PetstoreClient.Api.StoreApi.place_order(both, order)
    assert StubApiClient.captured(name).headers["Authorization"] == "basic"

    Agent.stop(name)
  end

  test "get by swatch omits the optional query parameter and header when they are not set" do
    {:ok, name} = StubApiClient.start(~s({"id":1,"name":"sample"}))
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    api = PetstoreClient.Api.StoreApi.new(StubApiClient, config)

    assert {:ok, _category} =
             PetstoreClient.Api.StoreApi.get_by_swatch(api, PetstoreClient.Models.Swatch.blue())

    captured = StubApiClient.captured(name)
    assert captured.url == "http://localhost/store/by-swatch/blue"
    refute Map.has_key?(captured.headers, "Preferred-Swatch")

    Agent.stop(name)
  end

  # A parameter declared with `content: application/json` goes through the
  # SDK's own object serializer, so a model is encoded with its wire names and
  # canonical date-time and a map keeps its keys.
  test "search store sends the content header x filter as the object serializer JSON" do
    {:ok, name} = StubApiClient.start("")
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    api = PetstoreClient.Api.StoreApi.new(StubApiClient, config)

    photo = %PetstoreClient.Models.PhotoMetadata{
      caption: "a<b",
      taken_at: ~U[2024-01-15 10:30:00Z]
    }

    options = %PetstoreClient.Api.Options.SearchStoreOptions{
      q: photo,
      x_filter: %{"k" => "v"}
    }

    _result = PetstoreClient.Api.StoreApi.search_store(api, options)

    captured = StubApiClient.captured(name)
    query = captured.url |> String.split("?") |> List.last() |> URI.decode_query()
    assert query["q"] == PetstoreClient.ObjectSerializer.serialize(photo)
    assert query["q"] =~ ~s("takenAt":"2024-01-15T10:30:00.000+00:00")
    assert query["q"] =~ ~s("caption":"a<b")
    assert captured.headers["X-Filter"] == ~s({"k":"v"})

    Agent.stop(name)
  end

  test "a time query parameter keeps its fractional seconds when non zero" do
    {:ok, name} = StubApiClient.start("")
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    api = PetstoreClient.Api.StoreApi.new(StubApiClient, config)

    options = %PetstoreClient.Api.Options.SearchStoreOptions{at: ~T[10:30:00.123456]}
    _result = PetstoreClient.Api.StoreApi.search_store(api, options)

    assert StubApiClient.captured(name).url =~ "at=10%3A30%3A00.123"

    Agent.stop(name)
  end

  test "a content typed parameter is JSON encoded once then encoded by its location only as needed" do
    {:ok, name} = StubApiClient.start("")
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    api = PetstoreClient.Api.StoreApi.new(StubApiClient, config)

    photo = %PetstoreClient.Models.PhotoMetadata{
      caption: "a<b",
      taken_at: ~U[2024-01-15 10:30:00Z]
    }

    options = %PetstoreClient.Api.Options.SearchStoreOptions{q: photo}

    _result = PetstoreClient.Api.StoreApi.search_store(api, options)

    captured = StubApiClient.captured(name)
    query = captured.url |> String.split("?") |> List.last() |> URI.decode_query()
    assert query["q"] == PetstoreClient.ObjectSerializer.serialize(photo)

    Agent.stop(name)
  end

  test "a content query parameter that cannot be serialized raises a serialization error sending nothing" do
    {:ok, name} = StubApiClient.start("")
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    api = PetstoreClient.Api.StoreApi.new(StubApiClient, config)

    for value <- [{:no, :json_form}, fn -> :no end] do
      options = %PetstoreClient.Api.Options.SearchStoreOptions{q: value}

      assert_raise PetstoreClient.Errors.SerializationException, fn ->
        PetstoreClient.Api.StoreApi.search_store(api, options)
      end
    end

    assert StubApiClient.captured(name) == nil

    Agent.stop(name)
  end

  test "an operation under a path item with its own servers is sent to a server chosen from them" do
    {:ok, name} = StubApiClient.start(~s({"memoId":"m1"}))
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    api = PetstoreClient.Api.StoreApi.new(StubApiClient, config)

    assert {:ok, _result} =
             PetstoreClient.Api.StoreApi.get_memo(
               api,
               "m1",
               nil,
               server: PetstoreClient.Api.GetMemoServer.Memos
             )

    assert String.starts_with?(
             StubApiClient.captured(name).url,
             "https://memos.example.com/v1/store/memos/m1"
           )

    Agent.stop(name)
  end

  test "a PATCH, HEAD, OPTIONS or TRACE operation is sent with its own HTTP method" do
    {:ok, name} = StubApiClient.start(~s({"memoId":"m1"}))
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    api = PetstoreClient.Api.StoreApi.new(StubApiClient, config)
    memo = %PetstoreClient.Models.Memo{memo_id: "m1"}

    assert {:ok, %PetstoreClient.Models.Memo{memo_id: "m1"}} =
             PetstoreClient.Api.StoreApi.patch_memo(api, "m1", memo)

    assert StubApiClient.captured(name).method == :patch

    Agent.update(name, &%{&1 | body: ""})

    assert {:ok, _} = PetstoreClient.Api.StoreApi.head_memo(api, "m1")
    assert StubApiClient.captured(name).method == :head

    assert {:ok, _} = PetstoreClient.Api.StoreApi.options_memo(api, "m1")
    assert StubApiClient.captured(name).method == :options

    assert {:ok, _} = PetstoreClient.Api.StoreApi.trace_memo(api, "m1")
    assert StubApiClient.captured(name).method == :trace

    Agent.stop(name)
  end

  # The response-shape operations: each return type is decoded by the
  # generated function itself, so a wrong return type or a decoder that cannot
  # handle a bare enum, a map-of-array or a recursive model fails here.
  test "get swatch decodes a bare enum" do
    {:ok, name} = StubApiClient.start(~s("blue"))
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    api = PetstoreClient.Api.StoreApi.new(StubApiClient, config)

    assert {:ok, :blue} = PetstoreClient.Api.StoreApi.get_swatch(api)
    assert StubApiClient.captured(name).url == "http://localhost/store/swatch"

    Agent.stop(name)
  end

  test "get swatch groups decodes enum leaves into swatch" do
    {:ok, name} = StubApiClient.start(~s([{"a":"red"},{"b":"blue"}]))
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    api = PetstoreClient.Api.StoreApi.new(StubApiClient, config)

    assert {:ok, [%{"a" => :red}, %{"b" => :blue}]} =
             PetstoreClient.Api.StoreApi.get_swatch_groups(api)

    Agent.stop(name)
  end

  test "get timestamp groups decodes date time leaves into date" do
    {:ok, name} = StubApiClient.start(~s([{"a":"2024-01-15T10:30:00Z"}]))
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    api = PetstoreClient.Api.StoreApi.new(StubApiClient, config)

    assert {:ok, [%{"a" => %DateTime{} = at}]} =
             PetstoreClient.Api.StoreApi.get_timestamp_groups(api)

    assert DateTime.compare(at, ~U[2024-01-15 10:30:00Z]) == :eq

    Agent.stop(name)
  end

  test "get department decodes the mutually recursive models" do
    body = ~s({"name":"eng","lead":{"name":"ann","department":{"name":"eng"}}})
    {:ok, name} = StubApiClient.start(body)
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    api = PetstoreClient.Api.StoreApi.new(StubApiClient, config)

    assert {:ok, %PetstoreClient.Models.Department{name: "eng", lead: lead}} =
             PetstoreClient.Api.StoreApi.get_department(api)

    assert %PetstoreClient.Models.Employee{name: "ann", department: department} = lead
    assert %PetstoreClient.Models.Department{name: "eng"} = department

    Agent.stop(name)
  end

  test "get tree decodes the self recursive model" do
    {:ok, name} = StubApiClient.start(~s({"value":"root","child":{"value":"leaf"}}))
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    api = PetstoreClient.Api.StoreApi.new(StubApiClient, config)

    assert {:ok, %PetstoreClient.Models.TreeNode{value: "root", child: child}} =
             PetstoreClient.Api.StoreApi.get_tree(api)

    assert %PetstoreClient.Models.TreeNode{value: "leaf"} = child

    Agent.stop(name)
  end

  test "test get defaults applies the schema defaults to missing fields" do
    {:ok, name} = StubApiClient.start(~s({}))
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    api = PetstoreClient.Api.StoreApi.new(StubApiClient, config)

    assert {:ok, %PetstoreClient.Models.Defaults{retries: 3, mode: :medium, label: "untitled"}} =
             PetstoreClient.Api.StoreApi.get_defaults(api)

    Agent.stop(name)
  end

  test "get stock item decodes the int enum and the nested arrays" do
    {:ok, name} =
      StubApiClient.start(~s({"priority":2,"availability":"on-hold","matrix":[[1,2],[3]]}))

    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    api = PetstoreClient.Api.StoreApi.new(StubApiClient, config)

    options = %PetstoreClient.Api.Options.GetStockItemOptions{as_of: ~U[2024-01-15 10:30:00Z]}

    assert {:ok,
            %PetstoreClient.Models.StockItem{
              priority: :number_2,
              availability: :on_hold,
              matrix: [[1, 2], [3]]
            }} =
             PetstoreClient.Api.StoreApi.get_stock_item(api, options)

    assert StubApiClient.captured(name).url =~ "asOf=2024-01-15T10%3A30%3A00"

    Agent.stop(name)
  end

  test "test get order by tracking id puts the lowercase uuid in the path" do
    {:ok, name} = StubApiClient.start(~s({"id":1}))
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    api = PetstoreClient.Api.StoreApi.new(StubApiClient, config)

    options = %PetstoreClient.Api.Options.GetOrderByTrackingIdOptions{
      session_id: "1B9D6BCD-BBFD-4B2D-9B5D-AB8DFBBD4BED",
      since: ~U[2026-01-01 00:00:00Z]
    }

    assert {:ok, %PetstoreClient.Models.Order{id: 1}} =
             PetstoreClient.Api.StoreApi.get_order_by_tracking_id(
               api,
               "E621E1F8-C36C-495A-93FC-0C247A3E6E5F",
               options
             )

    assert String.starts_with?(
             StubApiClient.captured(name).url,
             "http://localhost/store/order/by-tracking/e621e1f8-c36c-495a-93fc-0c247a3e6e5f?"
           )

    Agent.stop(name)
  end

  test "getOrderByTrackingId rejects a malformed uuid before sending a request" do
    {:ok, name} = StubApiClient.start(~s({"id":1}))
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    api = PetstoreClient.Api.StoreApi.new(StubApiClient, config)

    assert_raise PetstoreClient.Errors.SerializationException, fn ->
      PetstoreClient.Api.StoreApi.get_order_by_tracking_id(
        api,
        "not-a-uuid",
        %PetstoreClient.Api.Options.GetOrderByTrackingIdOptions{
          session_id: "1B9D6BCD-BBFD-4B2D-9B5D-AB8DFBBD4BED",
          since: ~U[2026-01-01 00:00:00Z]
        }
      )
    end

    assert StubApiClient.captured(name) == nil

    Agent.stop(name)
  end

  # readOnly and writeOnly have no wire effect: the writeOnly password is sent
  # and the readOnly id of the response is decoded.
  test "create account sends the write only password and decodes the read only id" do
    {:ok, name} = StubApiClient.start(~s({"id":7,"username":"u","password":"p"}))
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    api = PetstoreClient.Api.StoreApi.new(StubApiClient, config)

    assert {:ok,
            %PetstoreClient.Models.Account{
              id: 7,
              username: "u",
              password: %PetstoreClient.SecretString{value: "p"}
            }} =
             PetstoreClient.Api.StoreApi.create_account(api, %PetstoreClient.Models.Account{
               username: "u",
               password: "p"
             })

    assert Jason.decode!(StubApiClient.captured(name).body)["password"] == "p"

    Agent.stop(name)
  end

  # A store API whose transport answers every request with a 503 and reports it here.
  defp unavailable_api do
    test_pid = self()

    adapter = fn request ->
      send(test_pid, :sent)
      {request, Req.Response.new(status: 503, headers: [{"retry-after", "0"}])}
    end

    transport = PetstoreClient.TransportOptions.new(req_options: [adapter: adapter])
    config = PetstoreClient.Configuration.new(base_url: "http://store.invalid")
    PetstoreClient.Api.StoreApi.new(PetstoreClient.DefaultApiClient.new(transport), config)
  end

  defp sent(count \\ 0) do
    receive do
      :sent -> sent(count + 1)
    after
      0 -> count
    end
  end

  test "an operation whose document turns retries off is sent once whatever max retries and shouldRetry say" do
    api = unavailable_api()
    account = %PetstoreClient.Models.Account{username: "u", password: "p"}
    always = fn _retry, _by_default -> true end

    options = %PetstoreClient.Api.Options.CreateAccountOptions{
      max_retries: 3,
      should_retry: always
    }

    assert {:error, %{status_code: 503}} =
             PetstoreClient.Api.StoreApi.create_account(api, account, options)

    assert sent() == 1

    assert {:error, %{status_code: 503}} =
             PetstoreClient.Api.StoreApi.create_account(api, account, nil,
               max_retries: 3,
               should_retry: always
             )

    assert sent() == 1
  end

  test "a request sent without options is sent once when the operation turns retries off" do
    test_pid = self()

    adapter = fn request ->
      send(test_pid, :sent)
      {request, Req.Response.new(status: 503, headers: [{"retry-after", "0"}])}
    end

    account = %PetstoreClient.Models.Account{username: "u", password: "p"}
    config = PetstoreClient.Configuration.new(base_url: "http://store.invalid")

    for retries <- [0, 3] do
      transport =
        PetstoreClient.TransportOptions.new(max_retries: retries, req_options: [adapter: adapter])

      api =
        PetstoreClient.Api.StoreApi.new(PetstoreClient.DefaultApiClient.new(transport), config)

      assert {:error, %{status_code: 503}} =
               PetstoreClient.Api.StoreApi.create_account(api, account)

      assert sent() == 1
    end
  end

  test "the shouldRetry of the per call options decides for that call only" do
    api = unavailable_api()
    swatch = PetstoreClient.Models.Swatch.blue()

    options = %PetstoreClient.Api.Options.GetBySwatchOptions{
      should_retry: fn _retry, _by_default -> false end
    }

    assert {:error, %{status_code: 503}} =
             PetstoreClient.Api.StoreApi.get_by_swatch(api, swatch, options)

    assert sent() == 1

    assert {:error, %{status_code: 503}} = PetstoreClient.Api.StoreApi.get_by_swatch(api, swatch)
    assert sent() == 3
  end

  test "an options object for an operation with no parameters accepts timeout headers and retries",
       %{api: api} do
    options = %PetstoreClient.Api.Options.GetInventoryOptions{}

    assert options.timeout == nil
    assert options.headers == nil
    assert {:ok, _} = PetstoreClient.Api.StoreApi.get_inventory(api, options)
  end

  test "an operation with no parameters can be called with no argument and returns its result", %{
    api: api
  } do
    assert {:ok, result} = PetstoreClient.Api.StoreApi.get_inventory(api)
    assert is_map(result)
  end

  test "a per call options object carries the call settings and no authenticator" do
    options = %PetstoreClient.Api.Options.GetInventoryOptions{
      timeout: 2500,
      headers: %{"X-Tenant" => "a"},
      max_retries: 0
    }

    assert options.timeout == 2500
    assert options.headers == %{"X-Tenant" => "a"}
    assert options.max_retries == 0
    refute Map.has_key?(options, :auth)
  end

  # An in-process server that answers each of its next requests with one canned response.
  defp serve_each(responses) do
    {:ok, listen} = :gen_tcp.listen(0, [:binary, packet: :raw, active: false, reuseaddr: true])
    {:ok, port} = :inet.port(listen)
    test_pid = self()

    spawn_link(fn ->
      for {type, body} <- responses do
        {:ok, socket} = :gen_tcp.accept(listen, 10_000)
        {:ok, head} = :gen_tcp.recv(socket, 0, 5_000)
        send(test_pid, {:request_head, head})

        :gen_tcp.send(
          socket,
          "HTTP/1.1 200 OK\r\nContent-Type: #{type}\r\nContent-Length: #{byte_size(body)}\r\nConnection: close\r\n\r\n" <>
            body
        )

        :gen_tcp.close(socket)
      end
    end)

    "http://127.0.0.1:#{port}"
  end

  test "a streaming media type gets a stream method and a JSON Lines only operation gets no buffered one" do
    callbacks = PetstoreClient.Api.StoreApiBehaviour.behaviour_info(:callbacks)

    for name <- [
          :export_orders_stream,
          :export_orders_stream!,
          :watch_orders_stream,
          :watch_orders_stream!,
          :watch_notices_stream
        ] do
      assert Enum.any?(callbacks, fn {callback, _arity} -> callback == name end),
             "#{name} is a callback"
    end

    for name <- [
          :export_orders,
          :export_orders!,
          :export_orders_with_http_info,
          :watch_orders,
          :watch_orders_with_http_info,
          :watch_notices
        ] do
      refute Enum.any?(callbacks, fn {callback, _arity} -> callback == name end),
             "#{name} is not a callback"

      refute Enum.any?(0..6, fn arity ->
               function_exported?(PetstoreClient.Api.StoreApi, name, arity)
             end),
             "#{name} is not defined"
    end

    order = ~s({"id":7,"petId":1,"quantity":2})

    url =
      serve_each([
        {"application/x-ndjson", order <> "\n\n" <> order <> "\n"},
        {"text/event-stream", "data: " <> order <> "\n\n"},
        {"text/event-stream", "data: plain\n\n"}
      ])

    config = PetstoreClient.Configuration.new(base_url: url)
    api = PetstoreClient.Api.StoreApi.new(nil, config)

    assert {:ok, %PetstoreClient.JsonLinesStream{} = lines} =
             PetstoreClient.Api.StoreApi.export_orders_stream(api)

    assert [%PetstoreClient.Models.Order{id: 7}, %PetstoreClient.Models.Order{id: 7}] =
             Enum.to_list(lines)

    assert {:ok, %PetstoreClient.SseStream{} = events} =
             PetstoreClient.Api.StoreApi.watch_orders_stream(api, nil, max_reconnects: 0)

    assert [%PetstoreClient.ServerSentEvent{data: %PetstoreClient.Models.Order{id: 7}}] =
             Enum.to_list(events)

    notices = PetstoreClient.Api.StoreApi.watch_notices_stream!(api, nil, max_reconnects: 0)
    assert [%PetstoreClient.ServerSentEvent{data: "plain", raw: "plain"}] = Enum.to_list(notices)
  end

  test "a json lines stream asks the server for the json lines media type" do
    url = serve_each([{"application/x-ndjson", ~s({"id":1}\n)}])
    api = PetstoreClient.Api.StoreApi.new(nil, PetstoreClient.Configuration.new(base_url: url))

    assert {:ok, orders} = PetstoreClient.Api.StoreApi.export_orders_stream(api)
    PetstoreClient.JsonLinesStream.close(orders)

    assert_receive {:request_head, head}, 5_000
    assert head =~ ~r/^accept: application\/x-ndjson\r$/mi
  end

  @constraint_rows [
    {"minLength", [label: "a"], "label must be at least 2 characters long"},
    {"maxLength", [label: "abcdef"], "label must be at most 5 characters long"},
    {"pattern", [label: "AB"], "label must match the pattern ^[a-z]+$"},
    {"pattern with a final line feed", [label: "abc\n"], "label must match the pattern ^[a-z]+$"},
    {"pattern with a second line", [label: "ab\nc"], "label must match the pattern ^[a-z]+$"},
    {"minimum", [count: 0], "count must be greater than or equal to 1"},
    {"maximum", [count: 11], "count must be less than or equal to 10"},
    {"exclusiveMinimum", [ratio: 0.0], "ratio must be greater than 0"},
    {"exclusiveMaximum", [ratio: 1.0], "ratio must be less than 1"},
    {"multipleOf", [step: 7], "step must be a multiple of 5"},
    {"minItems", [codes: []], "codes must have at least 1 items"},
    {"maxItems", [codes: ["a", "b", "c", "d"]], "codes must have at most 3 items"},
    {"minProperties", [limits: %{}], "limits must have at least 1 properties"},
    {"maxProperties", [limits: %{"a" => 1, "b" => 2, "c" => 3}],
     "limits must have at most 2 properties"}
  ]

  @nested_constraint_rows [
    {[tier: %PetstoreClient.Models.AllowanceTier{level: -1}],
     "tier.level must be greater than or equal to 0"},
    {[tier: %PetstoreClient.Models.AllowanceTier{name: "abcd"}],
     "tier.name must be at most 3 characters long"},
    {[tier: %PetstoreClient.Models.AllowanceTier{serial: 18_014_398_509_481_984}],
     "tier.serial must be less than or equal to 18014398509481983"},
    {[
       parts: [
         %PetstoreClient.Models.AllowanceTier{level: 0},
         %PetstoreClient.Models.AllowanceTier{level: -1}
       ]
     ], "parts[1].level must be greater than or equal to 0"},
    {[badges: MapSet.new([%PetstoreClient.Models.AllowanceBadge{code: "bad"}])],
     "badges[0].code must match the pattern ^[A-Z]+$"}
  ]

  defp validating_store_api do
    config =
      PetstoreClient.Configuration.new(base_url: "http://localhost", validate_constraints: true)

    PetstoreClient.Api.StoreApi.new(StubApiClient, config)
  end

  test "constraint validation is off by default so a body breaking a keyword is sent unchanged" do
    {:ok, name} = StubApiClient.start("")
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    api = PetstoreClient.Api.StoreApi.new(StubApiClient, config)
    allowance = %PetstoreClient.Models.Allowance{label: "a", count: 0}

    assert {:ok, nil} = PetstoreClient.Api.StoreApi.submit_allowance(api, allowance)

    assert config.validate_constraints == false
    assert StubApiClient.captured(name).method == :post

    # The body also carries the schema defaults of weight (1) and confirmed (true), which an absent property takes.
    assert Jason.decode!(StubApiClient.captured(name).body) == %{
             "label" => "a",
             "count" => 0,
             "weight" => 1.0,
             "confirmed" => true
           }

    Agent.stop(name)
  end

  test "a body that breaks one validation keyword is refused before it is sent" do
    for {_keyword, fields, message} <- @constraint_rows do
      {:ok, name} = StubApiClient.start("")
      allowance = struct!(PetstoreClient.Models.Allowance, fields)

      assert_raise ArgumentError, "Invalid request body: " <> message, fn ->
        PetstoreClient.Api.StoreApi.submit_allowance(validating_store_api(), allowance)
      end

      assert StubApiClient.captured(name) == nil

      Agent.stop(name)
    end
  end

  # The validation error of an allowance that breaks a rule; nothing is sent.
  defp refused_allowance(fields) do
    {:ok, name} = StubApiClient.start("")
    allowance = struct!(PetstoreClient.Models.Allowance, fields)

    error =
      assert_raise ArgumentError, fn ->
        PetstoreClient.Api.StoreApi.submit_allowance(validating_store_api(), allowance)
      end

    assert StubApiClient.captured(name) == nil
    Agent.stop(name)
    error.message
  end

  # A BEAM float is always finite, so a number that is not finite is a Decimal.
  test "a nan is refused by a numeric bound before the request is sent" do
    assert refused_allowance(ratio: Decimal.new("NaN")) ==
             "Invalid request body: ratio must be greater than 0"
  end

  test "a number that is not finite breaks every numeric constraint keyword" do
    for {field, number, rule} <- [
          {:count, "NaN", "must be greater than or equal to 1"},
          {:ratio, "NaN", "must be greater than 0"},
          {:ratio, "-Infinity", "must be greater than 0"},
          {:ratio, "Infinity", "must be less than 1"},
          {:step, "NaN", "must be a multiple of 5"},
          {:step, "Infinity", "must be a multiple of 5"},
          {:fee, "Infinity", "must be less than or equal to 100"},
          {:fee, "NaN", "must be a multiple of 0.01"}
        ] do
      assert refused_allowance([{field, Decimal.new(number)}]) ==
               "Invalid request body: #{field} #{rule}"
    end
  end

  test "a violation inside a held model names its path" do
    for {fields, message} <- @nested_constraint_rows do
      {:ok, name} = StubApiClient.start("")
      allowance = struct!(PetstoreClient.Models.Allowance, fields)

      assert_raise ArgumentError, "Invalid request body: " <> message, fn ->
        PetstoreClient.Api.StoreApi.submit_allowance(validating_store_api(), allowance)
      end

      assert StubApiClient.captured(name) == nil

      Agent.stop(name)
    end
  end

  test "a string length counts code points so astral characters are within the maximum" do
    {:ok, name} = StubApiClient.start("")

    within =
      struct!(PetstoreClient.Models.Allowance,
        tier: %PetstoreClient.Models.AllowanceTier{name: "😀😀😀"}
      )

    assert {:ok, nil} =
             PetstoreClient.Api.StoreApi.submit_allowance(validating_store_api(), within)

    assert StubApiClient.captured(name).method == :post
    Agent.stop(name)

    {:ok, refused} = StubApiClient.start("")

    over =
      struct!(PetstoreClient.Models.Allowance,
        tier: %PetstoreClient.Models.AllowanceTier{name: "😀😀😀😀"}
      )

    assert_raise ArgumentError,
                 "Invalid request body: tier.name must be at most 3 characters long",
                 fn ->
                   PetstoreClient.Api.StoreApi.submit_allowance(validating_store_api(), over)
                 end

    assert StubApiClient.captured(refused) == nil
    Agent.stop(refused)
  end

  test "a body within every constraint is sent and null or absent values are not checked" do
    {:ok, name} = StubApiClient.start("")
    api = validating_store_api()

    valid = %PetstoreClient.Models.Allowance{
      label: "abc",
      count: 10,
      ratio: 0.5,
      step: 15,
      codes: ["a", "b", "c"],
      limits: %{"a" => 1, "b" => 2},
      tier: %PetstoreClient.Models.AllowanceTier{level: 0, name: "abc"},
      parts: [
        %PetstoreClient.Models.AllowanceTier{level: 1},
        %PetstoreClient.Models.AllowanceTier{}
      ]
    }

    assert {:ok, nil} = PetstoreClient.Api.StoreApi.submit_allowance(api, valid)
    assert StubApiClient.captured(name).method == :post

    Agent.update(name, &%{&1 | request: nil})

    sparse = %PetstoreClient.Models.Allowance{tier: %PetstoreClient.Models.AllowanceTier{}}
    assert {:ok, nil} = PetstoreClient.Api.StoreApi.submit_allowance(api, sparse)
    assert StubApiClient.captured(name).method == :post

    Agent.stop(name)
  end

  test "a body within every constraint is sent" do
    {:ok, name} = StubApiClient.start("")
    api = validating_store_api()

    full = %PetstoreClient.Models.Allowance{
      label: "abc",
      count: 10,
      ratio: 0.5,
      step: 15,
      codes: ["a", "b", "c"],
      limits: %{"a" => 1, "b" => 2},
      tier: %PetstoreClient.Models.AllowanceTier{level: 0, name: "abc"},
      parts: [
        %PetstoreClient.Models.AllowanceTier{level: 1},
        %PetstoreClient.Models.AllowanceTier{}
      ]
    }

    empty_tier = %PetstoreClient.Models.Allowance{tier: %PetstoreClient.Models.AllowanceTier{}}

    for allowance <- [full, %PetstoreClient.Models.Allowance{}, empty_tier] do
      Agent.update(name, &%{&1 | request: nil})
      assert {:ok, nil} = PetstoreClient.Api.StoreApi.submit_allowance(api, allowance)
      assert StubApiClient.captured(name).method == :post
    end

    Agent.stop(name)
  end

  test "the first item of a list is counted as index zero" do
    {:ok, name} = StubApiClient.start("")

    allowance = %PetstoreClient.Models.Allowance{
      parts: [%PetstoreClient.Models.AllowanceTier{level: -1}]
    }

    assert_raise ArgumentError,
                 "Invalid request body: parts[0].level must be greater than or equal to 0",
                 fn ->
                   PetstoreClient.Api.StoreApi.submit_allowance(validating_store_api(), allowance)
                 end

    assert StubApiClient.captured(name) == nil
    Agent.stop(name)
  end

  test "typed response headers read each declared header in its type leaving absent ones empty" do
    headers =
      PetstoreClient.Api.ResponseHeaders.GetMemoResponseHeaders.from_headers(%{
        "x-revision" => "7",
        "X-LABELS" => "a, b"
      })

    assert headers.x_revision == 7
    assert headers.x_labels == ["a", "b"]
    assert headers.x_archived == nil
  end

  test "a declared list header reads every line of a repeated header" do
    headers =
      PetstoreClient.Api.ResponseHeaders.GetMemoResponseHeaders.from_headers(%{
        "X-LABELS" => ["a, b", "c"]
      })

    assert headers.x_labels == ["a", "b", "c"]
  end

  test "a response header that does not parse as its declared type raises a serialization error" do
    error =
      assert_raise PetstoreClient.Errors.SerializationException, fn ->
        PetstoreClient.Api.ResponseHeaders.GetMemoResponseHeaders.from_headers(%{
          "x-revision" => "seven"
        })
      end

    assert error.message == "Response header 'X-Revision' is not a valid integer: 'seven'"

    too_wide =
      assert_raise PetstoreClient.Errors.SerializationException, fn ->
        PetstoreClient.Api.ResponseHeaders.GetMemoResponseHeaders.from_headers(%{
          "x-revision" => "3000000000"
        })
      end

    assert too_wide.message == "Response header 'X-Revision' is not a valid integer: '3000000000'"
  end

  test "a date-time response header is read into the date-time type" do
    headers =
      PetstoreClient.Api.ResponseHeaders.GetMemoResponseHeaders.from_headers(%{
        "x-expires-at" => "2024-05-06T07:08:09.123+02:00"
      })

    assert DateTime.to_unix(headers.x_expires_at, :millisecond) == 1_714_972_089_123
  end

  test "a date-time response header that is not rfc3339 raises a serialization error" do
    error =
      assert_raise PetstoreClient.Errors.SerializationException, fn ->
        PetstoreClient.Api.ResponseHeaders.GetMemoResponseHeaders.from_headers(%{
          "x-expires-at" => "soon"
        })
      end

    assert error.message == "Response header 'X-Expires-At' is not a valid date-time: 'soon'"
  end

  test "a header declared on a 404 response is read in its declared type whatever the case of its name, and an absent one stays empty" do
    headers =
      PetstoreClient.Api.ResponseHeaders.GetMemo404ResponseHeaders.from_headers(%{
        "x-request-id" => "r1",
        "RETRY-AFTER" => "7"
      })

    assert headers.x_request_id == "r1"
    assert headers.retry_after == 7

    absent =
      PetstoreClient.Api.ResponseHeaders.GetMemo404ResponseHeaders.from_headers(%{
        "x-request-id" => "r1"
      })

    assert absent.retry_after == nil
  end

  test "a header declared on a 5XX response is read in its declared type, and an absent one stays empty" do
    headers =
      PetstoreClient.Api.ResponseHeaders.GetMemoServerResponseHeaders.from_headers(%{
        "x-trace-id" => "t1"
      })

    assert headers.x_trace_id == "t1"

    absent = PetstoreClient.Api.ResponseHeaders.GetMemoServerResponseHeaders.from_headers(%{})
    assert absent.x_trace_id == nil
  end
end
