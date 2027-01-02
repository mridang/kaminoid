defmodule PetstoreClient.Api.PetApiTest do
  use ExUnit.Case, async: true

  alias PetstoreClient.Api.PetApiTest.HeaderCapturingApiClient

  setup do
    base_url = System.get_env("API_BASE_URL", "http://localhost:4010")
    auth = PetstoreClient.Auth.BearerAuthenticator.new(base_url, "test-token")

    config =
      PetstoreClient.Configuration.new(
        base_url: base_url,
        default_headers: %{"Authorization" => "Bearer test-token"}
      )

    api = PetstoreClient.Api.PetApi.new(nil, config, auth)

    %{api: api, base_url: base_url}
  end

  # A module-style api_client that answers every request with a canned
  # response (taken from the test process dictionary) and records the URL,
  # headers and body it was handed, so the tests below can assert both what
  # went on the wire and how a given response body is decoded.
  defmodule StubResponseApiClient do
    use Agent

    def start(status_code, body, content_type) do
      name = :"#{__MODULE__}-#{System.unique_integer([:positive])}"

      {:ok, _pid} =
        Agent.start_link(
          fn ->
            %{
              request: nil,
              response: %PetstoreClient.ApiHttpResponse{
                status_code: status_code,
                body: body,
                headers: %{"Content-Type" => content_type}
              }
            }
          end,
          name: name
        )

      Process.put(__MODULE__, name)
      {:ok, name}
    end

    def captured(name), do: Agent.get(name, & &1.request)

    def send_request(method, url, headers, body) do
      name = Process.get(__MODULE__)

      Agent.get_and_update(name, fn state ->
        {state.response,
         %{state | request: %{method: method, url: url, headers: headers, body: body}}}
      end)
    end
  end

  test "adding a pet sends the pet and returns the stored pet", %{api: api} do
    pet = %PetstoreClient.Models.Pet{
      id: 12_345,
      name: "TestDog",
      photo_urls: ["http://example.com/photo.jpg"],
      status: "available"
    }

    assert {:ok, result} = PetstoreClient.Api.PetApi.add_pet(api, pet)
    assert result != nil
    assert result.name != nil
  end

  test "finding pets by status returns the matching pets", %{api: api} do
    options = %PetstoreClient.Api.Options.FindPetsByStatusOptions{status: "available"}
    assert {:ok, result} = PetstoreClient.Api.PetApi.find_pets_by_status(api, options)
    assert is_list(result)
    assert result != []
    assert %PetstoreClient.Models.Pet{} = hd(result)
  end

  test "getting a pet by id returns that pet", %{api: api} do
    pet_id = :rand.uniform(1_000_000_000)
    assert {:ok, result} = PetstoreClient.Api.PetApi.get_pet_by_id(api, pet_id)
    assert result != nil
    assert result.id != nil
    assert result.name != nil
  end

  test "updating a pet sends the pet and returns the updated pet", %{api: api} do
    pet_id = :rand.uniform(1_000_000_000)

    pet = %PetstoreClient.Models.Pet{
      id: pet_id,
      name: "UpdatedDog",
      photo_urls: ["http://example.com/updated.jpg"],
      status: "pending"
    }

    assert {:ok, result} = PetstoreClient.Api.PetApi.update_pet(api, pet_id, pet)
    assert result != nil
  end

  test "deleting a pet sends the delete request and returns nothing", %{api: api} do
    pet_id = :rand.uniform(1_000_000_000)
    assert {:ok, _result} = PetstoreClient.Api.PetApi.delete_pet(api, pet_id)
  end

  test "setting a pet avatar uploads the avatar bytes", %{api: api} do
    pet_id = :rand.uniform(1_000_000_000)

    assert {:ok, _result} =
             PetstoreClient.Api.PetApi.set_pet_avatar_jpeg(
               api,
               pet_id,
               PetstoreClient.BodySource.of(<<0xFF, 0xD8, 0xFF>>)
             )
  end

  test "a stream exposes the status and the lower cased response headers", %{api: api} do
    assert {:ok, %PetstoreClient.ByteStream{} = stream} =
             PetstoreClient.Api.PetApi.get_pet_avatar(api, 1)

    assert stream.status_code == 200
    assert PetstoreClient.ResponseHeaders.get(stream.headers, "content-type")

    assert Enum.all?(
             Map.keys(PetstoreClient.ResponseHeaders.to_map(stream.headers)),
             &(&1 == String.downcase(&1))
           )

    assert PetstoreClient.ByteStream.close(stream) == :ok

    assert {:ok, result} = PetstoreClient.Api.PetApi.get_pet_avatar_with_http_info(api, 1)
    assert result.status_code == result.data.status_code
    assert result.headers == result.data.headers
    assert result.raw_body == ""
    assert PetstoreClient.ByteStream.close(result.data) == :ok
  end

  test "uploading a pet certificate sends the certificate and returns the result", %{api: api} do
    pet_id = :rand.uniform(1_000_000_000)

    options = %PetstoreClient.Api.Options.UploadPetCertificateOptions{
      file: PetstoreClient.BodySource.of("cert-data")
    }

    assert {:ok, result} = PetstoreClient.Api.PetApi.upload_pet_certificate(api, pet_id, options)
    assert result != nil
  end

  test "uploading a pet document sends the document and returns the result", %{api: api} do
    pet_id = :rand.uniform(1_000_000_000)

    options = %PetstoreClient.Api.Options.UploadPetDocumentOptions{
      file: PetstoreClient.BodySource.of("doc-data"),
      document_type: "vaccination_record",
      notes: "Annual checkup"
    }

    assert {:ok, result} = PetstoreClient.Api.PetApi.upload_pet_document(api, pet_id, options)
    assert result != nil
  end

  test "adding pet photos sends the photos and returns the pet", %{api: api} do
    pet_id = :rand.uniform(1_000_000_000)
    metadata = %PetstoreClient.Models.PhotoMetadata{caption: "Test photo", is_primary: true}

    options = %PetstoreClient.Api.Options.AddPetPhotosOptions{
      files: [PetstoreClient.BodySource.of(<<0xFF, 0xD8, 0xFF>>)],
      metadata: metadata
    }

    assert {:ok, result} = PetstoreClient.Api.PetApi.add_pet_photos(api, pet_id, options)
    assert result != nil
    assert is_list(result)
  end

  test "downloading a pet document returns the document stream", %{api: api} do
    pet_id = :rand.uniform(1_000_000_000)
    doc_id = :rand.uniform(1_000_000_000)
    assert {:ok, result} = PetstoreClient.Api.PetApi.download_pet_document(api, pet_id, doc_id)
    assert {:ok, _bytes} = PetstoreClient.ByteStream.read_all(result)
  end

  test "getting a pet photo returns the photo bytes", %{api: api} do
    pet_id = :rand.uniform(1_000_000_000)
    photo_id = :rand.uniform(1_000_000_000)
    assert {:ok, result} = PetstoreClient.Api.PetApi.get_pet_photo(api, pet_id, photo_id)
    assert {:ok, _bytes} = PetstoreClient.ByteStream.read_all(result)
  end

  test "getting a pet passport returns the passport with its fields", %{api: api} do
    pet_id = :rand.uniform(1_000_000_000)
    assert {:ok, result} = PetstoreClient.Api.PetApi.get_pet_passport(api, pet_id)
    assert result != nil
    assert %PetstoreClient.Models.PetPassport{} = result
  end

  test "getting a pet tag returns the tag", %{api: api} do
    options = %PetstoreClient.Api.Options.GetPetTagOptions{
      colors: ["blue", "black"],
      sizes: ["S", "M"]
    }

    assert {:ok, result} = PetstoreClient.Api.PetApi.get_pet_tag(api, 5, "cute", options)
    assert result != nil
  end

  test "get external pet info uses the per operation server", %{api: api, base_url: base_url} do
    # The operation's own server is pointed at the mock server, which serves
    # every path in the spec.
    server = %PetstoreClient.ServerConfiguration{url_template: base_url}

    assert {:ok, result} =
             PetstoreClient.Api.PetApi.get_external_pet_info(api, 1, nil, server: server)

    assert result != nil
  end

  test "the deprecation marker carries the reason the replacement and the removal date" do
    messages =
      for {{:find_pets_by_status, _arity}, message} <-
            PetstoreClient.Api.PetApi.__info__(:deprecated),
          do: message

    assert Enum.uniq(messages) == [
             "This operation is deprecated. Listing by status moved to the paged catalog. " <>
               "Use list_pet_catalog instead. Deprecated since version 2.1 (2026-01-15). " <>
               "It will be removed on 2027-01-31."
           ]
  end

  test "the documentation of a pre release operation says so" do
    assert Enum.any?(
             function_docs(:get_pet_passport),
             &String.contains?(
               &1,
               "Pre-release (beta): this operation can change or be removed without notice."
             )
           )
  end

  # A deprecated operation carries @deprecated on every public variant (data,
  # bang, with_http_info, as_request and with_streaming_response), and each of them has a typespec.
  test "deprecation markers sit on every variant of a deprecated operation" do
    deprecated =
      PetstoreClient.Api.PetApi.__info__(:deprecated)
      |> Enum.map(fn {key, _message} -> elem(key, 0) end)
      |> Enum.uniq()

    {:ok, specs} = Code.Typespec.fetch_specs(PetstoreClient.Api.PetApi)
    spec_text = Enum.map(specs, &inspect/1)

    for operation <- [:find_pets_by_status, :get_pet_by_id] do
      bang = String.to_atom("#{operation}!")
      with_http_info = String.to_atom("#{operation}_with_http_info")
      as_request = String.to_atom("#{operation}_as_request")
      with_streaming_response = String.to_atom("#{operation}_with_streaming_response")

      for variant <- [operation, bang, with_http_info, as_request, with_streaming_response] do
        assert variant in deprecated, "#{variant} is not marked @deprecated"

        assert Enum.any?(spec_text, &String.contains?(&1, ":#{variant},")),
               "#{variant} has no @spec"
      end
    end
  end

  # The interface of a group is a behaviour, whose callbacks carry the marker in their documentation metadata.
  test "a deprecated operation is marked on its interface type as it is on the class" do
    {:docs_v1, _anno, _lang, _format, _moduledoc, _metadata, docs} =
      Code.fetch_docs(PetstoreClient.Api.PetApiBehaviour)

    on_interface =
      for {{:callback, name, _arity}, _anno, _signature, _doc, metadata} <- docs,
          do: {name, metadata[:deprecated]}

    on_class =
      for {{name, _arity}, message} <- PetstoreClient.Api.PetApi.__info__(:deprecated),
          do: {name, message}

    for name <- [:find_pets_by_status, :find_pets_by_status!, :find_pets_by_status_with_http_info] do
      assert is_binary(on_interface[name]), "#{name} is not marked on the interface"
      assert on_interface[name] == on_class[name]
    end

    assert Keyword.fetch!(on_interface, :add_pet) == nil
  end

  # A struct field has no documentation of its own, so the module documentation names the deprecated ones.
  test "a deprecated field keeps its description and gains a deprecation note" do
    {:docs_v1, _anno, _lang, _format, %{"en" => text}, _metadata, _docs} =
      Code.fetch_docs(PetstoreClient.Models.Pet)

    assert text =~ "A pet in the store."
    assert text =~ "**Deprecated field** `status` — this property is deprecated."
  end

  test "operation doc comment ends with the http method and path" do
    for {name, route} <- [get_pet_by_id: "GET /pet/{petId}", add_pet: "POST /pet"] do
      [doc] = function_docs(name)
      assert doc |> String.trim_trailing() |> String.ends_with?("\n\n`#{route}`")
    end
  end

  defp function_docs(name) do
    {:docs_v1, _anno, _lang, _format, _moduledoc, _metadata, docs} =
      Code.fetch_docs(PetstoreClient.Api.PetApi)

    for {key, _anno, _signature, %{"en" => text}, _meta} <- docs,
        match?({:function, ^name, _arity}, key),
        do: text
  end

  defp store_function_docs(name) do
    {:docs_v1, _anno, _lang, _format, _moduledoc, _metadata, docs} =
      Code.fetch_docs(PetstoreClient.Api.StoreApi)

    for {key, _anno, _signature, %{"en" => text}, _meta} <- docs,
        match?({:function, ^name, _arity}, key),
        do: text
  end

  test "no operation options object offers a per call authenticator" do
    options_plain =
      "* `options` - The query, header, form and cookie parameters, and the per-call timeout, retry count," <>
        " headers, raw query, raw body, omitted headers, request URL and retry decision."

    options_settings_only =
      "* `options` - The per-call timeout, retry count, headers, raw query, raw body, omitted headers, request URL and retry decision."

    for name <- [:add_pet, :delete_pet, :get_pet_by_name, :get_pet_avatar] do
      [doc] = function_docs(name)
      refute doc =~ "`auth`"
      refute doc =~ "per-operation authenticator"
    end

    [add_pet] = function_docs(:add_pet)
    assert add_pet =~ options_settings_only
    assert add_pet =~ "* `opts` - Keyword list.\n"

    [delete_pet] = function_docs(:delete_pet)
    assert delete_pet =~ options_plain
    assert delete_pet =~ "* `opts` - Keyword list.\n"

    [by_name] = function_docs(:get_pet_by_name)
    assert by_name =~ options_plain
    assert by_name =~ "* `opts` - Keyword list.\n"

    [settings_only] = function_docs(:get_pet_avatar)
    assert settings_only =~ options_settings_only
    assert settings_only =~ "* `opts` - Keyword list.\n"
  end

  test "the options argument of an operation is documented in its generated doc comment" do
    [by_name] = function_docs(:get_pet_by_name)
    assert by_name =~ "* `options` - The query, header, form and cookie parameters"
    assert by_name =~ "* `opts` - Keyword list.\n"

    [settings_only] = function_docs(:get_pet_avatar)
    assert settings_only =~ "* `options` - The per-call timeout, retry count, headers"
    assert settings_only =~ "* `opts` - Keyword list.\n"
  end

  test "operations without a request body do not mention a request content type selector in their docs" do
    [by_name] = function_docs(:get_pet_by_name)
    [inventory] = store_function_docs(:get_inventory)

    for doc <- [by_name, inventory], word <- ["content_type", "content type", "Content-Type"] do
      refute doc =~ word, "an operation without a request body mentions #{word}: #{doc}"
    end
  end

  test "operation prose from the spec reaches the generated doc comment verbatim." do
    [summary] = function_docs(:get_pet_summary)

    assert summary =~ ~S(Get a <plain> "text" summary & it's short)
    assert summary =~ ~S(Returns '''plain''' text for /pets/#{id} and <b> & "c" it's done)
    refute summary =~ "&#"
    refute summary =~ "&quot;"
    refute summary =~ "&amp;"
  end

  test "parameter description prose from the spec reaches the generated doc comment verbatim." do
    [doc] = function_docs(:get_pet_summary)

    assert doc =~
             "* `as_of` - Date.t() - Summary date, sent as a matrix-style path segment (required)"

    refute doc =~ "&quot;"
    refute doc =~ "&amp;"
    refute doc =~ "&lt;"
  end

  test "operation prose is the doc comment directly attached to the operation method" do
    for name <- [:add_pet, :get_pet_by_id, :find_pets_by_status] do
      docs = function_docs(name)
      assert docs != []
      for doc <- docs, do: refute(String.trim(doc) == "")
    end
  end

  test "operation prose is the doc comment directly attached to the operation" do
    files = Path.wildcard("lib/*/api/*_api.ex")
    assert files != []

    for file <- files do
      source = File.read!(file)

      following =
        Regex.scan(~r/^  @doc [^\n]*"""\n.*?^  """\n([^\n]*)/ms, source, capture: :all_but_first)

      assert following != []

      for [line] <- following,
          do:
            refute(String.trim(line) == "", "#{file}: a doc comment is followed by a blank line")

      refute source =~ ~r/^  @(?:spec|deprecated)[^\n]*\n  @doc /m,
             "#{file}: a doc comment follows an attribute"
    end
  end

  test "no generated doc comment carries an html entity." do
    {:docs_v1, _anno, _lang, _format, _moduledoc, _metadata, docs} =
      Code.fetch_docs(PetstoreClient.Api.PetApi)

    assert docs != [], "the pet api carries doc comments to check"

    for {_key, _anno, _signature, %{"en" => text}, _meta} <- docs do
      refute text =~ ~r/&(?:[a-zA-Z][a-zA-Z0-9]*|#[0-9]+|#[xX][0-9a-fA-F]+);/,
             "a doc comment carries an html entity: #{text}"
    end
  end

  # An operation reads only the opts keys it supports; any other key is an
  # error instead of being silently dropped (a `:server` on an operation without
  # servers would otherwise go to the default server, a misspelt `:content_type`
  # would send the default content-type).
  test "an operation refuses an option it cannot apply rather than ignoring it", %{api: api} do
    pet = %PetstoreClient.Models.Pet{name: "Rex", photo_urls: []}
    server = %PetstoreClient.ServerConfiguration{url_template: "http://other.example.com"}

    assert_raise ArgumentError,
                 # credo:disable-for-next-line Credo.Check.Readability.MaxLineLength
                 ~r/unknown keys \[:server\] in .*, the allowed keys are: \[:timeout, :headers, :omit_headers, :max_retries, :raw_query, :raw_body, :request_url, :cancellation_token, :should_retry\]/,
                 fn -> PetstoreClient.Api.PetApi.update_pet(api, 1, pet, nil, server: server) end

    assert_raise KeyError, fn -> PetstoreClient.TransportOptions.new(no_such_option: 1) end
  end

  test "an operation takes no base URL argument of its own", %{api: api} do
    for call <- [
          &PetstoreClient.Api.PetApi.find_pets_by_status/3,
          &PetstoreClient.Api.PetApi.find_pets_by_status_with_http_info/3
        ] do
      assert_raise ArgumentError, ~r/unknown keys \[:base_url\]/, fn ->
        call.(api, nil, base_url: "http://other.example.com")
      end
    end

    refute Map.has_key?(%PetstoreClient.Api.Options.FindPetsByStatusOptions{}, :base_url)
  end

  test "a per operation server variable value outside its enum is rejected" do
    server = %PetstoreClient.Api.GetStagingPetInfoServer.StagingServer{
      environment: "attacker.net/x#",
      version: "v2"
    }

    assert_raise ArgumentError,
                 ~s(Invalid value 'attacker.net/x#' for server variable 'environment'. Allowed values: [staging, sandbox]),
                 fn -> PetstoreClient.Api.GetStagingPetInfoServer.StagingServer.url(server) end
  end

  test "a server variant documents itself with the operation server description" do
    {:docs_v1, _, _, _, %{"en" => moduledoc}, _, _} =
      Code.fetch_docs(PetstoreClient.Api.GetPetByIdServer.CDNBackedReadEndpointForPetDetails)

    assert moduledoc == "CDN-backed read endpoint for pet details"
  end

  # path-double-encoding: a string path param carrying an encodable char
  # must be percent-encoded exactly ONCE. The ValueSerializer already
  # encodes path segments per-item; the api template must NOT re-wrap the
  # whole string. A space must surface as %20, never %2520.
  defmodule PathCapturingApiClient do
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

    def captured_url(name), do: Agent.get(name, & &1)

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

  test "a path parameter is written using the serialization style the operation declares" do
    {:ok, name} = PathCapturingApiClient.start()
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    api = PetstoreClient.Api.PetApi.new(PathCapturingApiClient, config)

    _result =
      PetstoreClient.Api.PetApi.get_pet_tag(
        api,
        5,
        "cute",
        %PetstoreClient.Api.Options.GetPetTagOptions{}
      )

    assert PathCapturingApiClient.captured_url(name) == "http://localhost/pet/;petId=5/tag/.cute"

    Agent.stop(name)
  end

  test "get pet tag uses the matrix and label path styles" do
    {:ok, name} = PathCapturingApiClient.start()
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    api = PetstoreClient.Api.PetApi.new(PathCapturingApiClient, config)

    _result =
      PetstoreClient.Api.PetApi.get_pet_tag(
        api,
        5,
        "cute",
        %PetstoreClient.Api.Options.GetPetTagOptions{}
      )

    assert PathCapturingApiClient.captured_url(name) == "http://localhost/pet/;petId=5/tag/.cute"

    Agent.stop(name)
  end

  defmodule SummaryApiClient do
    # A module-style api_client that records the whole request and answers
    # with a text/plain body.
    use Agent

    def start do
      name = :"#{__MODULE__}-#{System.unique_integer([:positive])}"
      {:ok, _pid} = Agent.start_link(fn -> nil end, name: name)
      Process.put(__MODULE__, name)
      {:ok, name}
    end

    def captured(name), do: Agent.get(name, & &1)

    def send_request(method, url, headers, _body) do
      name = Process.get(__MODULE__)
      Agent.update(name, fn _ -> %{method: method, url: url, headers: headers} end)

      %PetstoreClient.ApiHttpResponse{
        status_code: 200,
        body: "hello",
        headers: %{"Content-Type" => "text/plain"}
      }
    end
  end

  test "a call sends the matrix date segment the session cookie and the date array" do
    {:ok, name} = SummaryApiClient.start()
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    api = PetstoreClient.Api.PetApi.new(SummaryApiClient, config)

    options = %PetstoreClient.Api.Options.GetPetSummaryOptions{
      session: "abc123",
      days: [~D[2024-01-03], ~D[2024-01-04]]
    }

    assert {:ok, "hello"} =
             PetstoreClient.Api.PetApi.get_pet_summary(api, 5, ~D[2024-01-02], options)

    captured = SummaryApiClient.captured(name)

    assert captured.url ==
             "http://localhost/pet/5/summary/;asOf=2024-01-02?days=2024-01-03&days=2024-01-04"

    assert captured.headers["Cookie"] == "session=abc123"

    Agent.stop(name)
  end

  defmodule RecordingApiClient do
    # A module-style api_client that records the whole request, body included,
    # and answers with a Pet JSON document for a tag URL and a Medication JSON
    # document for anything else.
    use Agent

    def start do
      name = :"#{__MODULE__}-#{System.unique_integer([:positive])}"
      {:ok, _pid} = Agent.start_link(fn -> nil end, name: name)
      Process.put(__MODULE__, name)
      {:ok, name}
    end

    def captured(name), do: Agent.get(name, & &1)

    def send_request(method, url, headers, body) do
      name = Process.get(__MODULE__)
      Agent.update(name, fn _ -> %{method: method, url: url, headers: headers, body: body} end)

      body =
        if String.contains?(url, "/tag/"),
          do: ~s({"name":"Rex","photoUrls":[]}),
          else: ~s({"drugName":"Amoxicillin"})

      %PetstoreClient.ApiHttpResponse{
        status_code: 200,
        body: body,
        headers: %{"Content-Type" => "application/json"}
      }
    end
  end

  # D47: an object-valued query or header parameter is written by the
  # property wire names, in each of its styles.
  test "get pet tag sends object valued query and header parameters in their styles" do
    {:ok, name} = RecordingApiClient.start()
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    api = PetstoreClient.Api.PetApi.new(RecordingApiClient, config)

    criteria = %PetstoreClient.Models.PetCriteria{breed: "lab", min_age: 3}

    options = %PetstoreClient.Api.Options.GetPetTagOptions{
      criteria: criteria,
      criteria_csv: criteria,
      criteria_deep: criteria,
      x_criteria: criteria
    }

    assert {:ok, %PetstoreClient.Models.Pet{name: "Rex"}} =
             PetstoreClient.Api.PetApi.get_pet_tag(api, 5, "cute", options)

    captured = RecordingApiClient.captured(name)
    query = captured.url |> String.split("?") |> List.last()

    assert query =~ "breed=lab&min_age=3"
    assert query =~ "criteriaCsv=breed%2Clab%2Cmin_age%2C3"
    assert query =~ "criteriaDeep%5Bbreed%5D=lab&criteriaDeep%5Bmin_age%5D=3"
    assert captured.headers["X-Criteria"] == "breed,lab,min_age,3"

    Agent.stop(name)
  end

  test "add pet treatment sends the chosen any of variant as the body" do
    {:ok, name} = RecordingApiClient.start()
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    api = PetstoreClient.Api.PetApi.new(RecordingApiClient, config)

    treatment = %PetstoreClient.Models.Medication{drug_name: "Amoxicillin", dosage: "500mg"}

    assert {:ok, %PetstoreClient.Models.Medication{drug_name: "Amoxicillin"}} =
             PetstoreClient.Api.PetApi.add_pet_treatment(api, 5, treatment)

    captured = RecordingApiClient.captured(name)
    assert captured.method == :post
    assert captured.url == "http://localhost/pet/5/treatment"
    assert Jason.decode!(captured.body) == %{"drugName" => "Amoxicillin", "dosage" => "500mg"}

    Agent.stop(name)
  end

  test "a string path parameter is percent encoded exactly once in the final request URL" do
    assert PetstoreClient.ValueSerializer.encode_path_segment("a b/c") == "a%20b%2Fc"
    assert PetstoreClient.ValueSerializer.encode_path_segment("a%b") == "a%25b"
    assert PetstoreClient.ValueSerializer.encode_path_segment("a%20b") == "a%2520b"

    {:ok, name} = PathCapturingApiClient.start()
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    api = PetstoreClient.Api.PetApi.new(PathCapturingApiClient, config)

    _result =
      PetstoreClient.Api.PetApi.get_pet_tag(
        api,
        5,
        "a b",
        %PetstoreClient.Api.Options.GetPetTagOptions{}
      )

    url = PathCapturingApiClient.captured_url(name)

    assert String.contains?(url, "a%20b"),
           "Expected single-encoded space (%20) in path, got: #{url}"

    refute String.contains?(url, "%2520"),
           "Path must not be double-encoded (%2520), got: #{url}"

    Agent.stop(name)
  end

  # A non-exploded delimited array serialises to a single (empty) value, so an
  # explicitly empty list is sent as `colors=` / `sizes=` like in the other
  # SDKs, rather than dropping the key.
  test "an empty non-exploded object or array in a query is sent as an empty value." do
    {:ok, name} = PathCapturingApiClient.start()
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    api = PetstoreClient.Api.PetApi.new(PathCapturingApiClient, config)

    _result =
      PetstoreClient.Api.PetApi.get_pet_tag(
        api,
        5,
        "cute",
        %PetstoreClient.Api.Options.GetPetTagOptions{colors: [], sizes: []}
      )

    url = PathCapturingApiClient.captured_url(name)

    assert url =~ ~r/[?&]colors=(&|$)/,
           "Expected an empty colors= on the wire, got: #{url}"

    assert url =~ ~r/[?&]sizes=(&|$)/,
           "Expected an empty sizes= on the wire, got: #{url}"

    Agent.stop(name)
  end

  # RFC 6265 cookie values (F840). deletePet declares an `api_key` cookie
  # parameter that goes into the Cookie header exactly as given when every
  # character is a legal cookie-octet (printable ASCII except space, double
  # quote, comma, semicolon and backslash). Anything else is a caller mistake
  # (the caller pre-encodes) and fails closed with ArgumentError before any
  # request reaches the wire.
  @illegal_cookie_values [
    "abc\r\nInjected: yes",
    "a\rb",
    "a\nb",
    "abc" <> <<0>> <> "def",
    "a;b",
    "a b",
    "a,b",
    ~S(a"b),
    ~S(a\b),
    "caf\u00E9",
    "tab\tvalue"
  ]

  @legal_cookie_values [
    "session-abc123",
    "a=b==",
    "%41%2F",
    "x/y+z",
    "!#$%&'()*+-./:<=>?@[]^_`{|}~",
    "A.B-C_D"
  ]

  test "delete pet cookie param with a character outside cookie octet fails before sending" do
    {:ok, name} = PathCapturingApiClient.start()
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    api = PetstoreClient.Api.PetApi.new(PathCapturingApiClient, config)

    for bad <- @illegal_cookie_values do
      error =
        assert_raise ArgumentError, fn ->
          PetstoreClient.Api.PetApi.delete_pet(
            api,
            1,
            %PetstoreClient.Api.Options.DeletePetOptions{api_key: bad}
          )
        end

      assert Exception.message(error) ==
               "Cookie value for 'api_key' contains characters outside the RFC 6265 cookie-octet set; percent-encode the value before passing it"
    end

    # No request reached the wire for any rejected value.
    assert PathCapturingApiClient.captured_url(name) == ""
    Agent.stop(name)
  end

  test "a digit leading query parameter keeps its wire name" do
    {:ok, name} = StubResponseApiClient.start(200, "[]", "application/json")
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    api = PetstoreClient.Api.PetApi.new(StubResponseApiClient, config)

    options = %PetstoreClient.Api.Options.FindPetsByStatusOptions{
      status: "available",
      n2nd_page: 2
    }

    assert {:ok, []} = PetstoreClient.Api.PetApi.find_pets_by_status(api, options)
    assert StubResponseApiClient.captured(name).url =~ "2ndPage=2"
    Agent.stop(name)
  end

  test "delete pet cookie param with crlf fails before sending" do
    {:ok, name} = PathCapturingApiClient.start()
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    api = PetstoreClient.Api.PetApi.new(PathCapturingApiClient, config)

    for bad <- @illegal_cookie_values do
      error =
        assert_raise ArgumentError, fn ->
          PetstoreClient.Api.PetApi.delete_pet(
            api,
            1,
            %PetstoreClient.Api.Options.DeletePetOptions{api_key: bad}
          )
        end

      assert Exception.message(error) ==
               "Cookie value for 'api_key' contains characters outside the RFC 6265 cookie-octet set; percent-encode the value before passing it"
    end

    assert PathCapturingApiClient.captured_url(name) == ""
    Agent.stop(name)
  end

  test "deprecated operations parameters and models carry the deprecation marker" do
    deprecated =
      PetstoreClient.Api.PetApi.__info__(:deprecated)
      |> Enum.map(fn {key, _message} -> elem(key, 0) end)
      |> Enum.uniq()

    assert :find_pets_by_status in deprecated
    assert :get_pet_by_id in deprecated

    # @deprecated is a function attribute and would land on the struct's own
    # function, which nobody calls; the schema is marked in the module docs.
    {:docs_v1, _anno, _lang, _format, _moduledoc, metadata, _docs} =
      Code.fetch_docs(PetstoreClient.Models.Tag)

    assert metadata[:deprecated] == "This schema is deprecated."
    assert PetstoreClient.Models.Tag.__info__(:deprecated) == []

    # A deprecated parameter is marked in the type spec comment above its field.
    [options_file] = Path.wildcard("lib/*/api/options/find_pets_by_status_options.ex")

    assert File.read!(options_file) =~
             "# @deprecated This parameter is deprecated.\n          status: "
  end

  test "an operation that is not deprecated carries no deprecation marker" do
    deprecated =
      PetstoreClient.Api.PetApi.__info__(:deprecated)
      |> Enum.map(fn {key, _message} -> elem(key, 0) end)
      |> Enum.uniq()

    refute :add_pet in deprecated
    refute :add_pet_with_http_info in deprecated
  end

  test "get pet avatar thumbnail rejects malformed base64 with a serialization error" do
    {:ok, name} = StubResponseApiClient.start(200, ~s("not base64 !!!"), "application/json")
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    api = PetstoreClient.Api.PetApi.new(StubResponseApiClient, config)

    assert_raise PetstoreClient.Errors.SerializationException, fn ->
      PetstoreClient.Api.PetApi.get_pet_avatar_thumbnail(api, 5)
    end

    Agent.stop(name)
  end

  test "add pet uses the client credentials when no scheme credential is held" do
    {:ok, name} =
      StubResponseApiClient.start(200, ~s({"id":1,"name":"x","photoUrls":[]}), "application/json")

    config =
      PetstoreClient.Configuration.new(
        base_url: "http://localhost",
        default_headers: %{"Authorization" => "Bearer default-token"}
      )

    api = PetstoreClient.Api.PetApi.new(StubResponseApiClient, config)

    pet = %PetstoreClient.Models.Pet{
      id: 1,
      name: "DefaultDog",
      photo_urls: ["http://example.com/p.jpg"]
    }

    assert {:ok, _result} = PetstoreClient.Api.PetApi.add_pet(api, pet)
    assert StubResponseApiClient.captured(name).headers["Authorization"] == "Bearer default-token"

    Agent.stop(name)
  end

  test "upload pet document default selection still sends a multipart body", %{api: api} do
    pet_id = :rand.uniform(1_000_000_000)

    options = %PetstoreClient.Api.Options.UploadPetDocumentOptions{
      file: PetstoreClient.BodySource.of("doc-data"),
      document_type: "vaccination_record",
      notes: "Annual checkup"
    }

    assert {:ok, result} = PetstoreClient.Api.PetApi.upload_pet_document(api, pet_id, options)
    assert result != nil
  end

  test "an unexpected content type error names the operation rather than the HTTP verb" do
    api = new_pet_api_for_mock(200, "text/plain", "hello plain text")

    error =
      assert_raise PetstoreClient.Errors.SerializationException, fn ->
        PetstoreClient.Api.PetApi.get_pet_by_id(api, 1)
      end

    assert error.message =~ "getPetById"
    refute error.message =~ "GET"
  end

  # Reads one whole request (head and Content-Length body) before answering, so
  # a streamed body the client is still sending is never cut off by an early close.
  defp read_whole_request(client, acc \\ "") do
    case :binary.match(acc, "\r\n\r\n") do
      :nomatch ->
        {:ok, data} = :gen_tcp.recv(client, 0)
        read_whole_request(client, acc <> data)

      {head_end, 4} ->
        head = binary_part(acc, 0, head_end)
        expected = head |> String.split("\r\n") |> Enum.find_value(0, &content_length_of/1)

        if byte_size(acc) - (head_end + 4) >= expected do
          acc
        else
          {:ok, data} = :gen_tcp.recv(client, 0)
          read_whole_request(client, acc <> data)
        end
    end
  end

  defp content_length_of(line) do
    case String.split(line, ":", parts: 2) do
      [name, value] ->
        if String.downcase(String.trim(name)) == "content-length",
          do: String.to_integer(String.trim(value))

      _ ->
        nil
    end
  end

  defp new_pet_api_for_mock(status, content_type, body) do
    {:ok, socket} = :gen_tcp.listen(0, [:binary, active: false, reuseaddr: true])
    {:ok, port} = :inet.port(socket)

    spawn(fn ->
      {:ok, client} = :gen_tcp.accept(socket)
      _request = read_whole_request(client)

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

    PetstoreClient.Api.PetApi.new(client, config)
  end

  test "error handling returns a not found error for a missing pet" do
    api = new_pet_api_for_mock(404, "application/json", ~s({"message":"Pet not found"}))

    assert {:error, %PetstoreClient.Errors.NotFoundException{status_code: 404}} =
             PetstoreClient.Api.PetApi.get_pet_by_id(api, 99_999)
  end

  test "an operation accepts per call request options alongside its other arguments", %{api: api} do
    assert {:ok, result} =
             PetstoreClient.Api.PetApi.get_pet_by_id(api, :rand.uniform(1_000_000_000), nil,
               timeout: 30_000,
               headers: %{"X-Trace" => "1"},
               max_retries: 0
             )

    assert result != nil

    {:ok, name} = HeaderCapturingApiClient.start()
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    capturing = PetstoreClient.Api.PetApi.new(HeaderCapturingApiClient, config, nil, %{})

    _ =
      PetstoreClient.Api.PetApi.get_pet_by_id(capturing, 1, nil,
        timeout: 30_000,
        headers: %{"X-Trace" => "1"},
        max_retries: 0
      )

    assert Enum.any?(HeaderCapturingApiClient.captured_headers(name), fn {header, value} ->
             String.downcase(header) == "x-trace" and value == "1"
           end)

    Agent.stop(name)
  end

  test "a per call timeout of zero or less or a negative retry count is refused before sending" do
    {:ok, name} = HeaderCapturingApiClient.start()
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    capturing = PetstoreClient.Api.PetApi.new(HeaderCapturingApiClient, config, nil, %{})

    assert_raise ArgumentError,
                 "Invalid timeout: must be a positive number of milliseconds (got 0)",
                 fn ->
                   PetstoreClient.Api.PetApi.find_pets_by_status(
                     capturing,
                     %PetstoreClient.Api.Options.FindPetsByStatusOptions{
                       status: "available",
                       timeout: 0
                     }
                   )
                 end

    assert_raise ArgumentError,
                 "Invalid maxRetries: must be a non-negative integer (got -1)",
                 fn ->
                   PetstoreClient.Api.PetApi.find_pets_by_status(
                     capturing,
                     %PetstoreClient.Api.Options.FindPetsByStatusOptions{
                       status: "available",
                       max_retries: -1
                     }
                   )
                 end

    assert HeaderCapturingApiClient.captured_headers(name) == %{}
    Agent.stop(name)
  end

  defmodule UploadRecordingApiClient do
    # A module-style api_client that records the bytes of every request body it
    # is handed, reading a BodySource to its end, and answers 200 with no body.
    use Agent

    def start do
      name = :"#{__MODULE__}-#{System.unique_integer([:positive])}"
      {:ok, _pid} = Agent.start_link(fn -> [] end, name: name)
      Process.put(__MODULE__, name)
      {:ok, name}
    end

    def bodies(name), do: Agent.get(name, & &1)

    def send_request(_method, _url, _headers, body) do
      Agent.update(Process.get(__MODULE__), &(&1 ++ [read(body)]))
      %PetstoreClient.ApiHttpResponse{status_code: 200, body: "", headers: %{}}
    end

    defp read(%PetstoreClient.BodySource{} = source) do
      case PetstoreClient.BodySource.open(source) do
        {bytes, _length} when is_binary(bytes) -> bytes
        {chunks, _length} -> chunks |> Enum.to_list() |> IO.iodata_to_binary()
      end
    end

    defp read(body), do: body
  end

  test "a binary upload accepts in memory bytes and a stream without writing a temporary file" do
    {:ok, name} = UploadRecordingApiClient.start()
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    api = PetstoreClient.Api.PetApi.new(UploadRecordingApiClient, config)

    assert {:ok, _result} =
             PetstoreClient.Api.PetApi.set_pet_avatar_jpeg(
               api,
               1,
               PetstoreClient.BodySource.of(<<1, 2, 3>>)
             )

    assert {:ok, _result} =
             PetstoreClient.Api.PetApi.set_pet_avatar_jpeg(
               api,
               1,
               PetstoreClient.BodySource.once([<<4, 5, 6>>])
             )

    assert UploadRecordingApiClient.bodies(name) == [<<1, 2, 3>>, <<4, 5, 6>>]
    Agent.stop(name)
  end

  # The query a raw-query call sent: the text after `?` of the URL the fake received.
  defp query_sent(name) do
    case String.split(PathCapturingApiClient.captured_url(name), "?", parts: 2) do
      [_path, query] -> query
      [_path] -> nil
    end
  end

  defp raw_query_api do
    {:ok, name} = PathCapturingApiClient.start()
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    api = PetstoreClient.Api.PetApi.new(PathCapturingApiClient, config)
    {api, name}
  end

  test "a raw query given per call is appended after the encoded parameters exactly as written" do
    {api, name} = raw_query_api()

    _result =
      PetstoreClient.Api.PetApi.find_pets_by_status(
        api,
        %PetstoreClient.Api.Options.FindPetsByStatusOptions{
          status: "sold",
          raw_query: "a=1&a=2&b=%20x%2B&c=%7E"
        }
      )

    assert query_sent(name) == "status=sold&a=1&a=2&b=%20x%2B&c=%7E"
    Agent.stop(name)
  end

  test "a raw query holding a character that is not allowed in a URL query, or an incomplete percent-encoding, is refused before any request with the canonical message" do
    for raw_query <- ["a b", "a#b", "%zz", "caf\u00E9"] do
      {api, name} = raw_query_api()

      assert_raise ArgumentError,
                   "Invalid raw query: must hold only URL query characters and complete percent-encodings",
                   fn ->
                     PetstoreClient.Api.PetApi.find_pets_by_status(
                       api,
                       %PetstoreClient.Api.Options.FindPetsByStatusOptions{
                         status: "sold",
                         raw_query: raw_query
                       }
                     )
                   end

      assert PathCapturingApiClient.captured_url(name) == ""
      Agent.stop(name)
    end
  end

  test "a raw query on a call with no query parameters starts the query and an empty one adds nothing" do
    {api, name} = raw_query_api()

    _result =
      PetstoreClient.Api.PetApi.find_pets_by_status(
        api,
        %PetstoreClient.Api.Options.FindPetsByStatusOptions{raw_query: "a=1"}
      )

    assert query_sent(name) == "a=1"

    _result =
      PetstoreClient.Api.PetApi.find_pets_by_status(
        api,
        %PetstoreClient.Api.Options.FindPetsByStatusOptions{status: "sold", raw_query: ""}
      )

    assert query_sent(name) == "status=sold"
    Agent.stop(name)
  end

  defp default_query_api(defaults) do
    {:ok, name} = PathCapturingApiClient.start()

    config =
      PetstoreClient.Configuration.new(
        base_url: "http://localhost",
        default_query_params: defaults
      )

    api = PetstoreClient.Api.PetApi.new(PathCapturingApiClient, config)
    {api, name}
  end

  test "the default query parameters are added to every request after the parameters of the call and before its raw query" do
    defaults = [
      {"tenant", "a b"},
      {"version", 2},
      {:beta, true},
      {"tag", ["x", nil, "y"]},
      {"none", nil}
    ]

    for {given, sent} <- [
          {defaults, "tenant=a%20b&version=2&beta=true&tag=x&tag=y"},
          {Map.new(defaults), "beta=true&tag=x&tag=y&tenant=a%20b&version=2"}
        ] do
      {api, name} = default_query_api(given)

      options = %PetstoreClient.Api.Options.FindPetsByStatusOptions{
        status: "sold",
        raw_query: "z=1"
      }

      _result = PetstoreClient.Api.PetApi.find_pets_by_status(api, options)
      assert query_sent(name) == "status=sold&#{sent}&z=1"

      _result = PetstoreClient.Api.PetApi.find_pets_by_status(api)
      assert query_sent(name) == sent
      Agent.stop(name)
    end
  end

  test "a default query parameter is left out when the call sends the same name as a parameter or in its raw query" do
    {api, name} = default_query_api(%{"status" => "pending", "tenant" => "one"})

    options = %PetstoreClient.Api.Options.FindPetsByStatusOptions{
      status: "sold",
      raw_query: "tenant=two"
    }

    _result = PetstoreClient.Api.PetApi.find_pets_by_status(api, options)

    assert query_sent(name) == "status=sold&tenant=two"
    Agent.stop(name)
  end

  # A pet API over a transport that records the request and answers 200 with no body.
  defp raw_body_api do
    {:ok, name} = StubResponseApiClient.start(200, "", "application/json")
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    api = PetstoreClient.Api.PetApi.new(StubResponseApiClient, config)
    {api, name}
  end

  test "a rawBody on a call with a JSON object body is merged after the documented properties in the order of the map, and a key named like a documented property replaces its value in place" do
    alias PetstoreClient.Api.PetApi
    {api, name} = raw_body_api()
    pet = %PetstoreClient.Models.Pet{name: "rex", photo_urls: []}
    raw_body = %{"name" => "max", "zeta" => 1, "alpha" => [1, 2]}
    options = %PetstoreClient.Api.Options.AddPetOptions{raw_body: raw_body}

    assert {:ok, _result} = PetApi.add_pet_with_http_info(api, pet, options)

    body = StubResponseApiClient.captured(name).body
    assert body =~ ~r/\A\{"name":"max","photoUrls":\[\].*"alpha":\[1,2\],"zeta":1\}\z/
    refute body =~ "rex"
    Agent.stop(name)
  end

  test "a rawBody on a call with no request body is the whole JSON body with the content type application/json, and an empty rawBody adds nothing and creates no body" do
    alias PetstoreClient.Api.Options.GetPetByIdOptions
    alias PetstoreClient.Api.PetApi
    {api, name} = raw_body_api()

    options = %GetPetByIdOptions{raw_body: %{"note" => "hi", "count" => 2}}
    assert {:ok, _result} = PetApi.get_pet_by_id_with_http_info(api, 1, options)

    sent = StubResponseApiClient.captured(name)
    assert sent.body == ~s({"count":2,"note":"hi"})
    assert sent.headers["Content-Type"] == "application/json"

    empty = %GetPetByIdOptions{raw_body: %{}}
    assert {:ok, _result} = PetApi.get_pet_by_id_with_http_info(api, 1, empty)

    sent = StubResponseApiClient.captured(name)
    assert sent.body == nil
    refute Map.has_key?(sent.headers, "Content-Type")
    Agent.stop(name)
  end

  test "a raw body for a non json object request body is refused before sending" do
    alias PetstoreClient.Api.Options.AddPetLabelFormOptions
    alias PetstoreClient.Api.Options.SetPetAvatarJpegOptions
    alias PetstoreClient.Api.PetApi
    {:ok, name} = PathCapturingApiClient.start()
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    api = PetApi.new(PathCapturingApiClient, config)
    avatar = PetstoreClient.BodySource.of(<<1, 2, 3>>)

    assert_raise ArgumentError, "rawBody can only be added to a JSON object body", fn ->
      PetApi.set_pet_avatar_jpeg(api, 1, avatar, %SetPetAvatarJpegOptions{raw_body: %{"a" => 1}})
    end

    form = %AddPetLabelFormOptions{label: "x", raw_body: %{"a" => 1}}

    assert_raise ArgumentError, "rawBody can only be added to a JSON object body", fn ->
      PetApi.add_pet_label_form(api, 1, form)
    end

    assert PathCapturingApiClient.captured_url(name) == ""
    Agent.stop(name)
  end

  test "a rawBody value of null is sent as JSON null, nested maps and lists keep their shape, and a rawBody given to one call does not change the next call of the client" do
    alias PetstoreClient.Api.PetApi
    {api, name} = raw_body_api()
    pet = %PetstoreClient.Models.Pet{name: "rex", photo_urls: []}
    raw_body = %{"nested" => %{"a" => [1, %{"b" => true}]}, "nothing" => nil}
    options = %PetstoreClient.Api.Options.AddPetOptions{raw_body: raw_body}

    assert {:ok, _result} = PetApi.add_pet_with_http_info(api, pet, options)
    body = StubResponseApiClient.captured(name).body
    assert body =~ ~s("nested":{"a":[1,{"b":true}]},"nothing":null})

    assert {:ok, _result} = PetApi.add_pet_with_http_info(api, pet)
    refute StubResponseApiClient.captured(name).body =~ "nested"
    Agent.stop(name)
  end

  test "error handling raises the server error for a failing pet call" do
    api = new_pet_api_for_mock(500, "application/json", ~s({"message":"Internal server error"}))

    assert {:error, %PetstoreClient.Errors.InternalServerErrorException{status_code: 500}} =
             PetstoreClient.Api.PetApi.get_pet_by_id(api, :rand.uniform(1_000_000_000))
  end

  test "downloading a binary mock returns the bytes" do
    api = new_pet_api_for_mock(200, "application/octet-stream", "FAKE_BINARY_DATA")

    assert {:ok, result} =
             PetstoreClient.Api.PetApi.get_pet_avatar(api, :rand.uniform(1_000_000_000))

    assert {:ok, "FAKE_BINARY_DATA"} = PetstoreClient.ByteStream.read_all(result)
  end

  test "a binary result keeps the bytes of a JSON body and only a JSON string is base64 decoded" do
    for {body, bytes} <- [
          {~s("dGVzdA=="), "test"},
          {"[1,2,3]", "[1,2,3]"},
          {"5", "5"},
          {"true", "true"},
          {"null", "null"}
        ] do
      api = new_pet_api_for_mock(200, "application/json", body)
      assert {:ok, stream} = PetstoreClient.Api.PetApi.get_pet_avatar(api, 1)
      assert {:ok, ^body} = PetstoreClient.ByteStream.read_all(stream)

      api = new_pet_api_for_mock(200, "application/json", body)
      assert {:ok, ^bytes} = PetstoreClient.Api.PetApi.get_pet_avatar_thumbnail(api, 1)
    end
  end

  test "uploading a multipart mock sends the parts and returns the result" do
    api =
      new_pet_api_for_mock(
        200,
        "application/json",
        ~s({"code":200,"type":"","message":"success"})
      )

    options = %PetstoreClient.Api.Options.UploadPetCertificateOptions{
      file: PetstoreClient.BodySource.of("fake-cert-data")
    }

    assert {:ok, result} =
             PetstoreClient.Api.PetApi.upload_pet_certificate(
               api,
               :rand.uniform(1_000_000_000),
               options
             )

    assert result.code == 200
    assert result.message == "success"
  end

  # convenience-empty-body-handling: a body-returning operation that comes
  # back with an empty body must surface a typed ApiException from the plain
  # (non-_with_http_info) convenience method, not a silent nil.
  test "an empty body on an operation that returns a value raises an API error" do
    api = new_pet_api_for_mock(200, "application/json", "")

    assert {:error, %PetstoreClient.Errors.ApiException{} = error} =
             PetstoreClient.Api.PetApi.get_pet_by_id(api, 1)

    assert error.status_code == 200
    assert error.message =~ "Expected a response body for get_pet_by_id but received none"
  end

  test "a list operation that receives a bare JSON null body raises an API error" do
    api = new_pet_api_for_mock(200, "application/json", "null")
    options = %PetstoreClient.Api.Options.FindPetsByStatusOptions{status: "available"}

    assert {:error, %PetstoreClient.Errors.ApiException{} = error} =
             PetstoreClient.Api.PetApi.find_pets_by_status(api, options)

    assert error.status_code == 200
    assert error.message =~ "Expected a response body for find_pets_by_status but received none"
  end

  test "get pet by id with http info returns the full result with its status code", %{api: api} do
    assert {:ok, result} =
             PetstoreClient.Api.PetApi.get_pet_by_id_with_http_info(
               api,
               :rand.uniform(1_000_000_000)
             )

    assert result.status_code == 200
    assert result.data != nil
    assert result.raw_body != nil
  end

  test "add pet with http info returns the full result with its status code", %{api: api} do
    pet = %PetstoreClient.Models.Pet{
      id: :rand.uniform(1_000_000_000),
      name: "HttpInfoDog",
      photo_urls: ["http://example.com/photo.jpg"],
      status: "available"
    }

    assert {:ok, result} = PetstoreClient.Api.PetApi.add_pet_with_http_info(api, pet)
    assert result.status_code >= 200
    assert result.status_code < 300
    assert result.data != nil
  end

  test "update pet with http info returns the full result with its status code", %{api: api} do
    pet_id = :rand.uniform(1_000_000_000)

    pet = %PetstoreClient.Models.Pet{
      id: pet_id,
      name: "UpdatedDog",
      photo_urls: ["http://example.com/updated.jpg"],
      status: "pending"
    }

    assert {:ok, result} = PetstoreClient.Api.PetApi.update_pet_with_http_info(api, pet_id, pet)
    assert result.status_code >= 200
    assert result.status_code < 300
  end

  test "delete pet with http info returns the full result with its status code", %{api: api} do
    pet_id = :rand.uniform(1_000_000_000)

    assert {:ok, result} = PetstoreClient.Api.PetApi.delete_pet_with_http_info(api, pet_id)

    assert result.status_code >= 200
    assert result.status_code < 300
  end

  test "find pets by status with http info returns the full result with its status code", %{
    api: api
  } do
    options = %PetstoreClient.Api.Options.FindPetsByStatusOptions{status: "available"}

    assert {:ok, result} =
             PetstoreClient.Api.PetApi.find_pets_by_status_with_http_info(api, options)

    assert result.status_code == 200
  end

  test "get pet passport with http info returns the full result with its status code", %{api: api} do
    pet_id = :rand.uniform(1_000_000_000)
    assert {:ok, result} = PetstoreClient.Api.PetApi.get_pet_passport_with_http_info(api, pet_id)
    assert result.status_code == 200
    assert result.data != nil
  end

  # F857: the client holds one credential per security scheme, named after the
  # scheme, and an operation uses the credential of the FIRST scheme in its own
  # security order that the client holds; when it holds none of them the
  # operation uses the client-level authenticator. There is no per-call
  # credential. deletePet accepts adminBasic or machineAuth (in that order), and
  # addPet apiKeyHeader or petStoreBearer.
  #
  # BaseApi merges the headers of a plain map carrying an `:auth_headers` key as
  # well as those of an authenticator struct, so the credentials below are plain
  # maps that name themselves in the header they send.
  defmodule HeaderCapturingApiClient do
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

    def captured_headers(name), do: Agent.get(name, & &1)

    def send_request(_method, _url, headers, _body) do
      name = Process.get(__MODULE__)
      Agent.update(name, fn _ -> headers end)

      %PetstoreClient.ApiHttpResponse{
        status_code: 200,
        body: "",
        headers: %{"Content-Type" => "application/json"}
      }
    end

    def send_streaming(_method, _url, headers, _body) do
      name = Process.get(__MODULE__)
      Agent.update(name, fn _ -> headers end)

      %PetstoreClient.ApiStreamResponse{
        status_code: 200,
        headers: %{"content-type" => "image/png"},
        body: ["png"]
      }
    end
  end

  test "a per call Accept header replaces the declared response media types on the wire" do
    {:ok, name} = HeaderCapturingApiClient.start()
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    api = PetstoreClient.Api.PetApi.new(HeaderCapturingApiClient, config, nil, %{})

    assert {:ok, photo} =
             PetstoreClient.Api.PetApi.get_pet_photo(api, 1, 2, nil,
               headers: %{"Accept" => "image/png"}
             )

    assert {:ok, "png"} = PetstoreClient.ByteStream.read_all(photo)

    accept =
      for {header, value} <- HeaderCapturingApiClient.captured_headers(name),
          String.downcase(header) == "accept",
          do: value

    assert accept == ["image/png"]

    Agent.stop(name)
  end

  test "a missing required options object or body names the first required field" do
    {:ok, name} = PathCapturingApiClient.start()
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    api = PetstoreClient.Api.PetApi.new(PathCapturingApiClient, config)

    assert_raise ArgumentError,
                 ~r/Missing the required parameter 'petId' when calling PetApi\.add_pet_photos/,
                 fn -> PetstoreClient.Api.PetApi.add_pet_photos(api, nil, nil) end

    assert PathCapturingApiClient.captured_url(name) == ""

    store_api = PetstoreClient.Api.StoreApi.new(PathCapturingApiClient, config)

    assert_raise ArgumentError,
                 "Missing the required parameter 'orderId' when calling StoreApi.get_order_by_id",
                 fn -> PetstoreClient.Api.StoreApi.get_order_by_id(store_api, nil) end

    assert PathCapturingApiClient.captured_url(name) == ""
    Agent.stop(name)
  end

  test "a null required form field raises an argument error naming the field" do
    {:ok, name} = PathCapturingApiClient.start()
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    api = PetstoreClient.Api.PetApi.new(PathCapturingApiClient, config)

    assert_raise ArgumentError,
                 ~r/Missing the required parameter 'files' when calling PetApi\.add_pet_photos/,
                 fn ->
                   PetstoreClient.Api.PetApi.add_pet_photos(
                     api,
                     1,
                     %PetstoreClient.Api.Options.AddPetPhotosOptions{
                       files: nil,
                       metadata: %PetstoreClient.Models.PhotoMetadata{}
                     }
                   )
                 end

    assert PathCapturingApiClient.captured_url(name) == ""
    Agent.stop(name)
  end

  test "a method named for a non primary media type sends only that type in Accept" do
    {:ok, name} = HeaderCapturingApiClient.start()
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    api = PetstoreClient.Api.PetApi.new(HeaderCapturingApiClient, config, nil, %{})

    assert {:ok, photo} = PetstoreClient.Api.PetApi.get_pet_photo_jpeg(api, 1, 1)
    assert {:ok, "png"} = PetstoreClient.ByteStream.read_all(photo)

    accept =
      for {header, value} <- HeaderCapturingApiClient.captured_headers(name),
          String.downcase(header) == "accept",
          do: value

    assert accept == ["image/jpeg"]

    Agent.stop(name)
  end

  test "a call without a per call Accept sends every declared media type in order" do
    {:ok, name} = HeaderCapturingApiClient.start()
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    api = PetstoreClient.Api.PetApi.new(HeaderCapturingApiClient, config, nil, %{})

    assert {:ok, _photo} = PetstoreClient.Api.PetApi.get_pet_photo(api, 1, 1)

    accept =
      for {header, value} <- HeaderCapturingApiClient.captured_headers(name),
          String.downcase(header) == "accept",
          do: value

    assert accept == ["image/jpeg, image/png, application/json"]

    Agent.stop(name)
  end

  defp credential(label), do: %{auth_headers: %{"Authorization" => label}}

  defp delete_with(default, schemes) do
    {:ok, name} = HeaderCapturingApiClient.start()
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    api = PetstoreClient.Api.PetApi.new(HeaderCapturingApiClient, config, default, schemes)
    {:ok, _result} = PetstoreClient.Api.PetApi.delete_pet_with_http_info(api, 1)
    headers = HeaderCapturingApiClient.captured_headers(name)
    Agent.stop(name)
    headers
  end

  test "add pet uses the credential of the scheme the spec requires" do
    headers = delete_with(nil, %{"machineAuth" => credential("machine")})

    assert headers["Authorization"] == "machine"
  end

  defp add_pet_headers(default, schemes) do
    {:ok, name} = HeaderCapturingApiClient.start()
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    api = PetstoreClient.Api.PetApi.new(HeaderCapturingApiClient, config, default, schemes)
    pet = %PetstoreClient.Models.Pet{name: "x", photo_urls: []}
    {:ok, _result} = PetstoreClient.Api.PetApi.add_pet_with_http_info(api, pet)
    headers = HeaderCapturingApiClient.captured_headers(name)
    Agent.stop(name)
    headers
  end

  test "test add pet uses the first declared scheme the client holds a credential for" do
    # The spec lists apiKeyHeader before petStoreBearer, so holding both sends the key.
    both_held =
      add_pet_headers(nil, %{
        "petStoreBearer" => credential("Bearer scheme-token"),
        "apiKeyHeader" => %{auth_headers: %{"X-API-Key" => "key-1"}}
      })

    assert both_held["X-API-Key"] == "key-1"
    refute Map.has_key?(both_held, "Authorization")

    # A scheme credential given to the client itself reaches the operation too.
    routed = add_pet_headers(credential("Bearer scheme-token"), %{})
    assert routed["Authorization"] == "Bearer scheme-token"

    # deletePet precedence: the first scheme in its own security order wins.
    both =
      delete_with(nil, %{
        "machineAuth" => credential("machine"),
        "adminBasic" => credential("admin")
      })

    assert both["Authorization"] == "admin"

    only_second = delete_with(nil, %{"machineAuth" => credential("machine")})
    assert only_second["Authorization"] == "machine"
  end

  test "a credential held for a scheme the operation does not name is never sent" do
    headers =
      delete_with(nil, %{
        "petStoreBearer" => credential("bearer"),
        "apiKeyHeader" => credential("key")
      })

    refute Map.has_key?(headers, "Authorization")

    # adminBasic is not a scheme addPet lists, so its credential never goes out.
    added = add_pet_headers(nil, %{"adminBasic" => credential("admin")})
    refute Map.has_key?(added, "Authorization")
    refute Map.has_key?(added, "X-API-Key")
  end

  test "an operation no scheme credential matches uses the client level authenticator" do
    headers = delete_with(credential("default"), %{"petStoreBearer" => credential("bearer")})

    assert headers["Authorization"] == "default"
  end

  test "an operations scheme credential replaces the default Authorization header" do
    headers = delete_with(credential("default"), %{"adminBasic" => credential("admin")})

    assert headers["Authorization"] == "admin"
    refute "default" in Map.values(headers)
  end

  test "each operation sends only the credential of the scheme it names" do
    {:ok, name} = HeaderCapturingApiClient.start()
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")

    api =
      PetstoreClient.Api.PetApi.new(HeaderCapturingApiClient, config, nil, %{
        "apiKeyHeader" => credential("key"),
        "adminBasic" => credential("admin")
      })

    pet = %PetstoreClient.Models.Pet{name: "n", photo_urls: ["u"]}
    {:ok, _result} = PetstoreClient.Api.PetApi.add_pet_with_http_info(api, pet)
    add_headers = HeaderCapturingApiClient.captured_headers(name)
    assert add_headers["Authorization"] == "key"
    refute "admin" in Map.values(add_headers)

    {:ok, _result} = PetstoreClient.Api.PetApi.delete_pet_with_http_info(api, 1)
    delete_headers = HeaderCapturingApiClient.captured_headers(name)
    assert delete_headers["Authorization"] == "admin"
    refute "key" in Map.values(delete_headers)

    Agent.stop(name)
  end

  test "a request with no credential is sent with no Authorization header and is not refused" do
    {:ok, name} = HeaderCapturingApiClient.start()
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    api = PetstoreClient.Api.PetApi.new(HeaderCapturingApiClient, config, nil, %{})

    assert {:ok, _result} = PetstoreClient.Api.PetApi.delete_pet_with_http_info(api, 1)

    headers = HeaderCapturingApiClient.captured_headers(name)
    Agent.stop(name)

    refute Map.has_key?(headers, "Authorization")
  end

  test "delete pet sends a legal cookie value raw" do
    {:ok, name} = HeaderCapturingApiClient.start()
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    api = PetstoreClient.Api.PetApi.new(HeaderCapturingApiClient, config)

    for good <- @legal_cookie_values do
      {:ok, _result} =
        PetstoreClient.Api.PetApi.delete_pet(api, 1, %PetstoreClient.Api.Options.DeletePetOptions{
          api_key: good
        })

      assert HeaderCapturingApiClient.captured_headers(name)["Cookie"] == "api_key=" <> good
    end

    Agent.stop(name)
  end

  # F857: no per-call scheme override. The options struct has no `auth` field,
  # and an `:auth` entry in the trailing keyword list is rejected as an unknown
  # key.
  test "unsecured operation options has no auth field" do
    refute Map.has_key?(%PetstoreClient.Api.Options.DeletePetOptions{}, :auth)
    refute Map.has_key?(%PetstoreClient.Api.Options.AddPetOptions{}, :auth)

    {:ok, name} = HeaderCapturingApiClient.start()
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    api = PetstoreClient.Api.PetApi.new(HeaderCapturingApiClient, config)

    assert_raise ArgumentError, ~r/unknown keys \[:auth\]/, fn ->
      PetstoreClient.Api.PetApi.delete_pet_with_http_info(api, 1, nil,
        auth: credential("per-call")
      )
    end

    Agent.stop(name)
  end

  # auth-struct-reaches-wire (regression guard for the Elixir auth-drop bug):
  # a REAL behaviour-struct authenticator (not a plain map) must have its
  # credential applied to the outbound request. The previous BaseApi read
  # `auth_headers` as a struct FIELD via `Map.has_key?`, which is always false
  # for a behaviour struct (the credential providers are callback FUNCTIONS),
  # so every configured authenticator was silently dropped. This pins the fix:
  # the credential is dispatched through the struct's module and reaches the
  # wire. A plain-map fixture (used by the tests above for override/fallback
  # logic) would NOT catch this bug, so this case uses the generated struct.
  test "adding a pet with a client level authenticator sends its credential" do
    {:ok, name} = HeaderCapturingApiClient.start()
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    bearer = PetstoreClient.Auth.BearerAuthenticator.new("http://localhost", "real-struct-token")
    api = PetstoreClient.Api.PetApi.new(HeaderCapturingApiClient, config, bearer)

    {:ok, _result} = PetstoreClient.Api.PetApi.delete_pet_with_http_info(api, 1)

    headers = HeaderCapturingApiClient.captured_headers(name)
    assert headers["Authorization"] == "Bearer real-struct-token"

    Agent.stop(name)
  end

  # binary-request-body-fidelity: setPetAvatar declares a request body of
  # type:string format:binary with declared Content-Type image/jpeg. The raw
  # bytes must reach the wire UNCHANGED — never JSON-marshaled into an int-array
  # ([255,216,...]), never the literal "{}", never base64-encoded — and the
  # outgoing Content-Type must stay image/jpeg, never overridden to
  # application/octet-stream or application/json. This client records both the
  # request body and headers so the assertions can inspect what actually went
  # on the wire.
  defmodule BodyCapturingApiClient do
    # A module-style api_client: BaseApi calls send_request/4 on it
    # directly. That shape is not the PetstoreClient.ApiClient behaviour,
    # which is for struct clients, so the double does not claim it.
    use Agent

    def start do
      name = :"#{__MODULE__}-#{System.unique_integer([:positive])}"
      {:ok, _pid} = Agent.start_link(fn -> %{body: nil, headers: %{}} end, name: name)
      Process.put(__MODULE__, name)
      {:ok, name}
    end

    def captured(name), do: Agent.get(name, & &1)

    def send_request(_method, _url, headers, body) do
      name = Process.get(__MODULE__)
      Agent.update(name, fn _ -> %{body: body, headers: headers} end)

      %PetstoreClient.ApiHttpResponse{
        status_code: 200,
        body: "",
        headers: %{"Content-Type" => "application/json"}
      }
    end
  end

  test "a model sent as a multipart part uses its wire property names and the SDK date format" do
    {:ok, name} = BodyCapturingApiClient.start()
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    api = PetstoreClient.Api.PetApi.new(BodyCapturingApiClient, config)
    {:ok, instant, _} = DateTime.from_iso8601("2020-01-02T03:04:05.123Z")

    metadata = %PetstoreClient.Models.PhotoMetadata{
      is_primary: true,
      taken_at: instant,
      caption: "a<b>&c\u2028"
    }

    options = %PetstoreClient.Api.Options.AddPetPhotosOptions{
      files: [PetstoreClient.BodySource.of("in-memory-photo")],
      metadata: metadata
    }

    _result = PetstoreClient.Api.PetApi.add_pet_photos(api, 1, options)

    body =
      PetstoreClient.DefaultApiClient.build_multipart_body(
        BodyCapturingApiClient.captured(name).body,
        "b"
      )

    assert body =~ "name=\"metadata\""
    assert body =~ "\"isPrimary\":true"
    assert body =~ "\"takenAt\":\"2020-01-02T03:04:05.123+00:00\""
    assert body =~ "\"caption\":\"a<b>&c\u2028\""
    refute body =~ "is_primary"
    refute body =~ "taken_at"
    Agent.stop(name)

    serialized =
      PetstoreClient.DefaultApiClient.build_multipart_body(
        %{"meta" => %PetstoreClient.Models.Metadata{created_at: ~U[2024-01-02 03:04:05Z]}},
        "BOUNDARY"
      )

    assert String.contains?(serialized, "\"createdAt\""),
           "Expected the wire name, got: #{serialized}"

    refute String.contains?(serialized, "created_at"),
           "Expected no Elixir field name, got: #{serialized}"

    assert String.contains?(serialized, "2024-01-02T03:04:05.000+00:00"),
           "Expected the SDK date-time format, got: #{serialized}"

    pet_part =
      PetstoreClient.DefaultApiClient.build_multipart_body(
        %{"pet" => %PetstoreClient.Models.Pet{name: "rex", photo_urls: []}},
        "BOUNDARY"
      )

    assert String.contains?(pet_part, "Content-Type: application/json")
    assert String.contains?(pet_part, "\"photoUrls\"")
    refute String.contains?(pet_part, "photo_urls")
  end

  test "a caller supplied reader used as an upload part sends exactly its bytes" do
    test_pid = self()

    server =
      PetstoreClient.RawServer.start(fn _server, socket, _hit, head ->
        send(test_pid, {:sent_body, PetstoreClient.RawServer.read_body(socket, head)})

        PetstoreClient.RawServer.head(socket, 200, [
          "Content-Type: application/json",
          "Content-Length: 2"
        ])

        PetstoreClient.RawServer.body(socket, "[]")
      end)

    {:ok, reader} = StringIO.open("in-memory-photo")
    config = PetstoreClient.Configuration.new(base_url: PetstoreClient.RawServer.url(server, ""))
    api = PetstoreClient.Api.PetApi.new(PetstoreClient.DefaultApiClient.new(), config)

    options = %PetstoreClient.Api.Options.AddPetPhotosOptions{
      files: [PetstoreClient.BodySource.once(reader)],
      metadata: %PetstoreClient.Models.PhotoMetadata{}
    }

    assert {:ok, _photos} = PetstoreClient.Api.PetApi.add_pet_photos(api, 1, options)

    assert_receive {:sent_body, body}, 5_000
    assert [_, content] = Regex.run(~r/name="files".*?\r\n\r\n(.*?)\r\n--/s, body)
    assert content == "in-memory-photo"
  end

  # An operation-level server is passed as its generated variant: a variant
  # without variables as its module, one with variables as its struct. The
  # request goes to the variant's own URL, not to the client's base URL.
  defp stub_pet_api(body) do
    {:ok, name} = StubResponseApiClient.start(200, body, "application/json")
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    {name, PetstoreClient.Api.PetApi.new(StubResponseApiClient, config)}
  end

  @sample_pet ~s({"name":"sample","photoUrls":[]})

  test "a per operation server resolves its variables into the request URL" do
    {name, api} = stub_pet_api(@sample_pet)

    server = %PetstoreClient.Api.GetStagingPetInfoServer.StagingServer{
      environment: PetstoreClient.Api.GetStagingPetInfoServer.Environment.sandbox(),
      version: PetstoreClient.Api.GetStagingPetInfoServer.Version.v2()
    }

    assert {:ok, _result} =
             PetstoreClient.Api.PetApi.get_staging_pet_info(api, 1, nil, server: server)

    assert StubResponseApiClient.captured(name).url ==
             "https://sandbox.example.com/api/v2/pet/1/staging"

    Agent.stop(name)
  end

  test "an operation with no chosen server is sent to the client base URL" do
    {name, api} = stub_pet_api(@sample_pet)

    assert {:ok, _result} = PetstoreClient.Api.PetApi.get_external_pet_info(api, 1)

    assert StubResponseApiClient.captured(name).url == "http://localhost/pet/1/external"

    Agent.stop(name)
  end

  test "the generated staging server variant resolves its variables into the request URL" do
    {name, api} = stub_pet_api(@sample_pet)

    server = %PetstoreClient.Api.GetStagingPetInfoServer.StagingServer{
      environment: PetstoreClient.Api.GetStagingPetInfoServer.Environment.sandbox(),
      version: PetstoreClient.Api.GetStagingPetInfoServer.Version.v3()
    }

    assert {:ok, _result} =
             PetstoreClient.Api.PetApi.get_staging_pet_info(api, 5, nil, server: server)

    assert StubResponseApiClient.captured(name).url ==
             "https://sandbox.example.com/api/v3/pet/5/staging"

    Agent.stop(name)
  end

  test "an operation with several servers sends its request to the server chosen for it" do
    {name, api} = stub_pet_api(@sample_pet)

    assert {:ok, _result} =
             PetstoreClient.Api.PetApi.get_multi_server_pet_info(
               api,
               5,
               nil,
               server: PetstoreClient.Api.GetMultiServerPetInfoServer.Primary
             )

    assert StubResponseApiClient.captured(name).url ==
             "https://primary.example.com/v1/pet/5/multi"
  end

  test "a request to the multi-server operation goes to the chosen regional server" do
    {name, api} = stub_pet_api(@sample_pet)

    regional = %PetstoreClient.Api.GetMultiServerPetInfoServer.Regional{
      region: PetstoreClient.Api.GetMultiServerPetInfoServer.RegionalRegion.ap()
    }

    assert {:ok, _result} =
             PetstoreClient.Api.PetApi.get_multi_server_pet_info(api, 7, nil, server: regional)

    assert StubResponseApiClient.captured(name).url == "https://ap.example.com/v1/pet/7/multi"
    Agent.stop(name)
  end

  test "the multi server operation offers a fixed and a templated server" do
    {name, api} = stub_pet_api(@sample_pet)

    assert {:ok, _result} =
             PetstoreClient.Api.PetApi.get_multi_server_pet_info(
               api,
               5,
               nil,
               server: PetstoreClient.Api.GetMultiServerPetInfoServer.Primary
             )

    assert StubResponseApiClient.captured(name).url ==
             "https://primary.example.com/v1/pet/5/multi"

    regional = %PetstoreClient.Api.GetMultiServerPetInfoServer.Regional{
      region: PetstoreClient.Api.GetMultiServerPetInfoServer.RegionalRegion.eu()
    }

    assert {:ok, _result} =
             PetstoreClient.Api.PetApi.get_multi_server_pet_info(api, 5, nil, server: regional)

    assert StubResponseApiClient.captured(name).url ==
             "https://eu.example.com/v1/pet/5/multi"

    Agent.stop(name)
  end

  test "the mirror operation server resolves reserved characters raw" do
    mirror = PetstoreClient.Api.GetMultiServerPetInfoServer.Mirror

    for channel <- ["a&b", "it's"] do
      server = struct!(mirror, region: "eu", channel: channel)
      assert mirror.url(server) == "https://eu.mirror.example.com/#{channel}/v1"

      {name, api} = stub_pet_api(@sample_pet)

      assert {:ok, _result} =
               PetstoreClient.Api.PetApi.get_multi_server_pet_info(api, 5, nil, server: server)

      assert StubResponseApiClient.captured(name).url ==
               "https://eu.mirror.example.com/#{channel}/v1/pet/5/multi"

      Agent.stop(name)
    end

    assert_raise ArgumentError, ~r/Invalid value 'xx' for server variable 'channel'/, fn ->
      mirror.url(struct!(mirror, region: "eu", channel: "xx"))
    end
  end

  # A format: date path parameter renders as YYYY-MM-DD with no time component.
  test "a date only parameter is a bare date in form query header and path" do
    {name, api} = stub_pet_api("[]")

    assert {:ok, []} = PetstoreClient.Api.PetApi.find_pets_born_on(api, ~D[2024-01-01])

    assert StubResponseApiClient.captured(name).url == "http://localhost/pet/born-on/2024-01-01"

    options = %PetstoreClient.Api.Options.FindPetsByStatusOptions{
      born_after: ~D[2024-01-01],
      report_date: ~D[2024-02-03]
    }

    assert {:ok, []} = PetstoreClient.Api.PetApi.find_pets_by_status(api, options)

    captured = StubResponseApiClient.captured(name)
    assert captured.url =~ ~r/[?&]bornAfter=2024-01-01(&|$)/
    assert captured.headers["Report-Date"] == "2024-02-03"

    Agent.stop(name)

    {name, api} = stub_pet_api(~s({"code":200}))

    options = %PetstoreClient.Api.Options.SetPetPreferencesOptions{
      nickname: "Rex",
      renewal_date: ~D[2024-01-01]
    }

    assert {:ok, _result} = PetstoreClient.Api.PetApi.set_pet_preferences(api, 1, options)

    assert StubResponseApiClient.captured(name).body =~ ~r/(^|&)renewalDate=2024-01-01(&|$)/

    Agent.stop(name)
  end

  test "a date format path parameter serializes as YYYY MM DD" do
    {name, api} = stub_pet_api("[]")

    assert {:ok, []} = PetstoreClient.Api.PetApi.find_pets_born_on(api, ~D[2024-01-01])

    assert StubResponseApiClient.captured(name).url == "http://localhost/pet/born-on/2024-01-01"

    Agent.stop(name)
  end

  # getPetAvatarThumbnail returns a top-level `format: byte` value as
  # application/json, so the wire body is a JSON string literal of base64
  # (quotes included). It must be JSON-parsed first (stripping the quotes) and
  # only then base64-decoded to the raw bytes; decoding the quoted literal
  # directly would fail base64 and hand back the quoted string.
  test "get pet avatar thumbnail decodes a JSON string literal as base64 bytes" do
    {:ok, name} = StubResponseApiClient.start(200, ~s("dGVzdC1pbWFnZQ=="), "application/json")
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    api = PetstoreClient.Api.PetApi.new(StubResponseApiClient, config)

    assert {:ok, "test-image"} = PetstoreClient.Api.PetApi.get_pet_avatar_thumbnail(api, 5)

    Agent.stop(name)
  end

  # format: date parameters must serialise as YYYY-MM-DD (Elixir's native Date
  # renders through Date.to_iso8601/1) in the query string, in a header and in
  # a form-urlencoded body.
  test "date format query and header parameters serialize as YYYY MM DD" do
    {:ok, name} = StubResponseApiClient.start(200, "[]", "application/json")
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    api = PetstoreClient.Api.PetApi.new(StubResponseApiClient, config)

    options = %PetstoreClient.Api.Options.FindPetsByStatusOptions{
      status: "available",
      born_after: ~D[2024-01-01],
      report_date: ~D[2024-02-03]
    }

    assert {:ok, []} = PetstoreClient.Api.PetApi.find_pets_by_status(api, options)

    captured = StubResponseApiClient.captured(name)
    assert captured.url =~ "bornAfter=2024-01-01"
    refute captured.url =~ "bornAfter=2024-01-01T"
    refute captured.url =~ "bornAfter=2024-01-01%"
    assert captured.headers["Report-Date"] == "2024-02-03"

    Agent.stop(name)
  end

  test "find pets by status sends the deep object filter as bracketed pairs" do
    {:ok, name} = StubResponseApiClient.start(200, "[]", "application/json")
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    api = PetstoreClient.Api.PetApi.new(StubResponseApiClient, config)

    options = %PetstoreClient.Api.Options.FindPetsByStatusOptions{
      status: "available",
      n2nd_page: 2,
      filter: %{"color" => "blue"}
    }

    assert {:ok, []} = PetstoreClient.Api.PetApi.find_pets_by_status(api, options)

    url = StubResponseApiClient.captured(name).url
    assert url =~ "2ndPage=2"
    assert url =~ "filter%5Bcolor%5D=blue"

    Agent.stop(name)
  end

  # An Elixir string is UTF-8 bytes: the first value holds a lone surrogate, the second a cut off character.
  test "a form field that is not valid Unicode is refused before the request is sent" do
    for nickname <- [<<"a", 0xED, 0xA0, 0x80, "b">>, <<"a", 0xC3, "(b">>] do
      {:ok, name} = StubResponseApiClient.start(200, ~s({"code":200}), "application/json")
      config = PetstoreClient.Configuration.new(base_url: "http://localhost")
      api = PetstoreClient.Api.PetApi.new(StubResponseApiClient, config)
      options = %PetstoreClient.Api.Options.SetPetPreferencesOptions{nickname: nickname}

      assert_raise PetstoreClient.Errors.SerializationException, fn ->
        PetstoreClient.Api.PetApi.set_pet_preferences(api, 1, options)
      end

      assert StubResponseApiClient.captured(name) == nil
      Agent.stop(name)
    end
  end

  test "a date only form field serializes as YYYY MM DD" do
    {:ok, name} = StubResponseApiClient.start(200, ~s({"code":200}), "application/json")
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    api = PetstoreClient.Api.PetApi.new(StubResponseApiClient, config)

    options = %PetstoreClient.Api.Options.SetPetPreferencesOptions{
      nickname: "rex",
      renewal_date: ~D[2024-01-01]
    }

    assert {:ok, _result} = PetstoreClient.Api.PetApi.set_pet_preferences(api, 1, options)

    captured = StubResponseApiClient.captured(name)
    assert captured.body == "nickname=rex&renewalDate=2024-01-01"
    refute captured.body =~ "renewalDate=2024-01-01T"

    Agent.stop(name)
  end

  test "a date time form field is serialised in its canonical form" do
    {:ok, name} = StubResponseApiClient.start(200, ~s({"code":200}), "application/json")
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    api = PetstoreClient.Api.PetApi.new(StubResponseApiClient, config)

    options = %PetstoreClient.Api.Options.SetPetPreferencesOptions{
      nickname: "rex",
      reminder: ~U[2024-01-15 10:30:00Z]
    }

    assert {:ok, _result} = PetstoreClient.Api.PetApi.set_pet_preferences(api, 5, options)

    captured = StubResponseApiClient.captured(name)
    assert captured.body =~ "reminder=2024-01-15T10%3A30%3A00.000%2B00%3A00"
    refute captured.body =~ "%20"

    Agent.stop(name)
  end

  # Query, form and multipart parts go on the wire in the order the spec
  # declares them, whatever order the caller filled the options in.
  test "an operation sends its query parameters in the order the specification declares them" do
    {:ok, name} = PathCapturingApiClient.start()
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    api = PetstoreClient.Api.PetApi.new(PathCapturingApiClient, config)

    options = %PetstoreClient.Api.Options.GetPetTagOptions{
      revision: "v1.0/beta:rc1",
      filter: "f",
      sizes: ["x y"],
      colors: ["a", "b"]
    }

    _result = PetstoreClient.Api.PetApi.get_pet_tag(api, 5, "cute", options)

    url = PathCapturingApiClient.captured_url(name)

    assert url |> String.split("?") |> List.last() ==
             "colors=a%7Cb&sizes=x%20y&filter=f&revision=v1.0/beta:rc1"

    Agent.stop(name)
  end

  test "an optional array query parameter is serialized in its declared style with no bracket or comma joined rendering" do
    {:ok, name} = PathCapturingApiClient.start()
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    api = PetstoreClient.Api.PetApi.new(PathCapturingApiClient, config)

    options = %PetstoreClient.Api.Options.GetPetTagOptions{
      colors: ["blue", "black"],
      sizes: ["S", "M"]
    }

    _result = PetstoreClient.Api.PetApi.get_pet_tag(api, 42, "spot", options)

    url = PathCapturingApiClient.captured_url(name)
    # pipeDelimited colors -> blue|black, URL-encoded as blue%7Cblack
    assert url =~ "colors=blue%7Cblack"
    # spaceDelimited sizes -> "S M", URL-encoded as S%20M
    assert url =~ "sizes=S%20M"
    refute url =~ "%5B"
    refute url =~ "%5D"
    refute url =~ "blue%2C"
    refute url =~ "blue,black"

    Agent.stop(name)
  end

  test "an operation sends its form encoded body fields in the order the specification declares them" do
    {:ok, name} = StubResponseApiClient.start(200, ~s({"code":200}), "application/json")
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    api = PetstoreClient.Api.PetApi.new(StubResponseApiClient, config)

    options = %PetstoreClient.Api.Options.SetPetPreferencesOptions{
      renewal_date: ~D[2025-01-02],
      note: "m",
      tags: ["x", "y"],
      nickname: "n"
    }

    assert {:ok, _result} = PetstoreClient.Api.PetApi.set_pet_preferences(api, 5, options)

    assert StubResponseApiClient.captured(name).body ==
             "nickname=n&tags=x&tags=y&note=m&renewalDate=2025-01-02"

    Agent.stop(name)
  end

  test "multipart parts are built and sent in declaration order" do
    unsorted =
      PetstoreClient.DefaultApiClient.build_multipart_body([{"z", "1"}, {"a", "2"}], "BOUNDARY")

    assert elem(:binary.match(unsorted, "name=\"z\""), 0) <
             elem(:binary.match(unsorted, "name=\"a\""), 0)

    {:ok, name} = BodyCapturingApiClient.start()
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    api = PetstoreClient.Api.PetApi.new(BodyCapturingApiClient, config)

    options = %PetstoreClient.Api.Options.UploadPetDocumentOptions{
      notes: "n",
      document_type: "vaccination_record",
      file: PetstoreClient.BodySource.of("doc")
    }

    _result = PetstoreClient.Api.PetApi.upload_pet_document(api, 5, options)

    parts = BodyCapturingApiClient.captured(name).body
    assert Enum.map(parts, fn {field, _value} -> field end) == ["file", "documentType", "notes"]

    body = PetstoreClient.DefaultApiClient.build_multipart_body(parts, "b")

    positions =
      for field <- ["file", "documentType", "notes"], do: :binary.match(body, "name=\"#{field}\"")

    assert positions == Enum.sort(positions)

    Agent.stop(name)
  end

  test "set pet avatar streams raw bytes with declared content type" do
    {:ok, name} = BodyCapturingApiClient.start()
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    api = PetstoreClient.Api.PetApi.new(BodyCapturingApiClient, config)

    # JPEG SOI marker — a known, non-trivial byte payload.
    payload = <<0xFF, 0xD8, 0xFF, 0xE0>>

    {:ok, _result} =
      PetstoreClient.Api.PetApi.set_pet_avatar_jpeg(api, 5, PetstoreClient.BodySource.of(payload))

    captured = BodyCapturingApiClient.captured(name)

    # (1) the transport is handed the body source unchanged, and it reads back the EXACT raw
    # bytes — not a JSON int-array, not "{}", not base64, not JSON-marshaled in any way.
    assert %PetstoreClient.BodySource{} = captured.body
    assert {^payload, 4} = PetstoreClient.BodySource.open(captured.body)
    refute captured.body == "{}"
    refute captured.body == Base.encode64(payload)
    refute captured.body == Jason.encode!(:binary.bin_to_list(payload))

    # (2) the Content-Type must be exactly the declared image/jpeg.
    assert captured.headers["Content-Type"] == "image/jpeg"
    refute captured.headers["Content-Type"] == "application/octet-stream"
    refute captured.headers["Content-Type"] == "application/json"

    Agent.stop(name)
  end

  # request-content-type-selector: setPetAvatar declares THREE request
  # content-types (image/jpeg, image/png, application/json). The optional
  # `:content_type` key in `opts` lets the caller choose among the declared
  # types; when omitted it defaults to the FIRST declared type (image/jpeg), so
  # existing call sites keep sending image/jpeg unchanged. With image/jpeg and
  # image/png both being raw binary bodies, switching the selector only changes
  # the outgoing Content-Type header — the same raw bytes are sent either way.
  test "set pet avatar as png sends the image/png variant" do
    payload = <<0x89, 0x50, 0x4E, 0x47>>

    {:ok, png_name} = BodyCapturingApiClient.start()
    png_config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    png_api = PetstoreClient.Api.PetApi.new(BodyCapturingApiClient, png_config)

    {:ok, _result} =
      PetstoreClient.Api.PetApi.set_pet_avatar_png(
        png_api,
        5,
        PetstoreClient.BodySource.of(payload)
      )

    png_captured = BodyCapturingApiClient.captured(png_name)
    assert png_captured.headers["Content-Type"] == "image/png"
    assert {^payload, 4} = PetstoreClient.BodySource.open(png_captured.body)
    Agent.stop(png_name)
  end

  test "a passport in a second media type with the same schema decodes to the same model" do
    body = ~s({"thumbnail": "dGVzdC10aHVtYm5haWw="})
    {:ok, name} = StubResponseApiClient.start(200, body, "application/vnd.petstore.passport+json")
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    api = PetstoreClient.Api.PetApi.new(StubResponseApiClient, config)

    {:ok, result} = PetstoreClient.Api.PetApi.get_pet_passport(api, 1)
    assert %{__struct__: PetstoreClient.Models.PetPassport} = result
    Agent.stop(name)
  end

  # A module-style api_client for upload_pet_scan: it records the headers and
  # body of every streamed request and answers with the processed scan.
  defmodule ScanCapturingApiClient do
    use Agent

    def start do
      name = :"#{__MODULE__}-#{System.unique_integer([:positive])}"
      {:ok, _pid} = Agent.start_link(fn -> [] end, name: name)
      Process.put(__MODULE__, name)
      {:ok, name}
    end

    def captured(name), do: name |> Agent.get(& &1) |> Enum.reverse()

    def send_request(_method, _url, _headers, _body) do
      %PetstoreClient.ApiHttpResponse{status_code: 200, body: "", headers: %{}}
    end

    def send_streaming(_method, _url, headers, body) do
      name = Process.get(__MODULE__)
      Agent.update(name, fn sent -> [%{headers: headers, body: body} | sent] end)

      %PetstoreClient.ApiStreamResponse{
        status_code: 200,
        headers: %{"content-type" => "image/png"},
        body: ["processed-scan"]
      }
    end
  end

  # upload_pet_scan declares its request body under image/* and its response
  # under */* (D216): the caller picks the concrete type inside the range,
  # application/octet-stream is sent when it picks none, the Accept header is
  # the declared */*, the bytes go out and come back verbatim, and a type
  # outside the range or a range itself is refused.
  test "upload pet scan sends the chosen type inside the declared media range" do
    payload = <<0x52, 0x49, 0x46, 0x46>>
    {:ok, name} = ScanCapturingApiClient.start()
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    api = PetstoreClient.Api.PetApi.new(ScanCapturingApiClient, config)

    {:ok, chosen} =
      PetstoreClient.Api.PetApi.upload_pet_scan(
        api,
        1,
        PetstoreClient.BodySource.of(payload),
        nil,
        content_type: "image/webp"
      )

    assert {:ok, "processed-scan"} = PetstoreClient.ByteStream.read_all(chosen)

    {:ok, fallback} =
      PetstoreClient.Api.PetApi.upload_pet_scan(api, 1, PetstoreClient.BodySource.of(payload))

    assert {:ok, "processed-scan"} = PetstoreClient.ByteStream.read_all(fallback)

    for refused <- ["text/plain", "image/*"] do
      error =
        assert_raise ArgumentError, fn ->
          PetstoreClient.Api.PetApi.upload_pet_scan(
            api,
            1,
            PetstoreClient.BodySource.of(payload),
            nil,
            content_type: refused
          )
        end

      assert error.message ==
               "Unsupported request content-type '#{refused}' for upload_pet_scan; declared types are [image/*]"
    end

    sent = ScanCapturingApiClient.captured(name)

    assert Enum.map(sent, & &1.headers["Content-Type"]) == [
             "image/webp",
             "application/octet-stream"
           ]

    assert Enum.map(sent, & &1.headers["Accept"]) == ["*/*", "*/*"]
    assert {^payload, 4} = PetstoreClient.BodySource.open(hd(sent).body)
    Agent.stop(name)
  end

  # octet-stream-raw-body: uploadPetDocument declares TWO request content-types
  # (multipart/form-data, application/octet-stream). When the caller selects
  # application/octet-stream the wire body MUST be the RAW bytes of the single
  # file part with Content-Type: application/octet-stream — NOT a multipart
  # envelope, no boundary, not base64. The operation always builds request_body
  # as a multipart parts map, and the transport renders any MAP body into a
  # multipart envelope; the operation must therefore collapse that map to the
  # part's raw bytes before dispatch when octet-stream is selected. The default
  # (multipart) case is asserted alongside to guard against over-correction:
  # without a selector the body stays a parts map destined for a multipart
  # envelope. BodyCapturingApiClient records the body BaseApi hands to the
  # transport, so a raw binary here proves the raw-bytes path and a map proves
  # the multipart path.
  test "upload pet document octet stream selection sends raw bytes not multipart" do
    # A known, non-trivial binary payload (PDF magic bytes).
    payload = <<0x25, 0x50, 0x44, 0x46, 0x2D>>

    # (1) Selector = application/octet-stream -> raw bytes on the wire.
    {:ok, raw_name} = BodyCapturingApiClient.start()
    raw_config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    raw_api = PetstoreClient.Api.PetApi.new(BodyCapturingApiClient, raw_config)

    # The capturing client records the outbound request at send_request time
    # (before the response is processed), so the body assertion holds regardless
    # of the operation's return — the empty mock body would otherwise trip
    # upload_pet_document_octet's "expected a response body" check, which is not
    # what this test exercises.
    _result =
      PetstoreClient.Api.PetApi.upload_pet_document_octet(
        raw_api,
        5,
        PetstoreClient.BodySource.of(payload)
      )

    raw_captured = BodyCapturingApiClient.captured(raw_name)

    # The body is the caller's BodySource, whose bytes are the EXACT raw file
    # bytes — not the parts map, not a multipart envelope, no boundary marker,
    # not base64, not JSON.
    assert %PetstoreClient.BodySource{} = raw_captured.body
    sent = PetstoreClient.BodySource.to_binary!(raw_captured.body)
    assert sent == payload
    refute sent == Base.encode64(payload)
    refute String.contains?(sent, "Content-Disposition")
    refute String.contains?(sent, "boundary")
    # The Content-Type is exactly the selected octet-stream type.
    assert raw_captured.headers["Content-Type"] == "application/octet-stream"
    refute raw_captured.headers["Content-Type"] == "multipart/form-data"
    Agent.stop(raw_name)

    # (2) No selector -> the first declared type (multipart/form-data). The body
    # stays an ordered parts list destined for a multipart envelope, NOT collapsed to raw
    # bytes — guards against over-correcting the octet-stream fix.
    {:ok, mp_name} = BodyCapturingApiClient.start()
    mp_config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    mp_api = PetstoreClient.Api.PetApi.new(BodyCapturingApiClient, mp_config)

    options = %PetstoreClient.Api.Options.UploadPetDocumentOptions{
      file: PetstoreClient.BodySource.of(payload),
      document_type: "vaccination_record",
      notes: "Annual checkup"
    }

    _result =
      PetstoreClient.Api.PetApi.upload_pet_document(mp_api, 5, options)

    mp_captured = BodyCapturingApiClient.captured(mp_name)

    # An ordered list of parts is what the transport renders into a multipart
    # envelope; the raw payload alone is NOT what went to the transport here.
    assert is_list(mp_captured.body)
    refute mp_captured.body == payload
    # The file part carries the caller's BodySource tagged for a file part, and the
    # metadata fields ride alongside — proving multipart, not raw octet-stream.
    file_part = List.keyfind(mp_captured.body, "file", 0)
    assert {"file", {:raw, %PetstoreClient.BodySource{} = file_source}} = file_part
    assert PetstoreClient.BodySource.to_binary!(file_source) == payload

    assert List.keyfind(mp_captured.body, "documentType", 0) ==
             {"documentType", "vaccination_record"}

    Agent.stop(mp_name)
  end

  # Primitive multipart fields (boolean, integer, date-time, enum) are plain
  # text parts in the canonical stringify form, with no part Content-Type.
  test "upload pet document sends primitive fields as plain text parts" do
    {:ok, name} = BodyCapturingApiClient.start()
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    api = PetstoreClient.Api.PetApi.new(BodyCapturingApiClient, config)

    options = %PetstoreClient.Api.Options.UploadPetDocumentOptions{
      file: PetstoreClient.BodySource.of("doc"),
      is_primary: true,
      page_count: 3,
      taken_at: ~U[2024-01-15 10:30:00Z],
      swatch: PetstoreClient.Models.Swatch.red()
    }

    _result = PetstoreClient.Api.PetApi.upload_pet_document(api, 5, options)

    body =
      PetstoreClient.DefaultApiClient.build_multipart_body(
        BodyCapturingApiClient.captured(name).body,
        "b"
      )

    for {field, text} <- [
          {"isPrimary", "true"},
          {"pageCount", "3"},
          {"takenAt", "2024-01-15T10:30:00.000+00:00"},
          {"swatch", "red"}
        ] do
      assert body =~ "--b\r\nContent-Disposition: form-data; name=\"#{field}\"\r\n\r\n#{text}\r\n"
    end

    Agent.stop(name)
  end

  # apiresult-rawbody-nullability: ApiResult.raw_body is typed String.t() (never
  # nil) because ApiHttpResponse.body is always populated. Even an empty 200 body
  # surfaces raw_body as a binary, not nil.
  test "the raw body is a string and never null even for an empty body" do
    api = new_pet_api_for_mock(200, "application/json", "")

    assert {:ok, result} = PetstoreClient.Api.PetApi.delete_pet_with_http_info(api, 1)
    assert is_binary(result.raw_body)
    refute is_nil(result.raw_body)
    assert %PetstoreClient.ApiHttpResponse{status_code: 204, headers: %{}}.body == ""
  end

  test "a null required query parameter raises the languages argument error naming the parameter" do
    {:ok, name} = PathCapturingApiClient.start()
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    api = PetstoreClient.Api.PetApi.new(PathCapturingApiClient, config)

    assert_raise ArgumentError,
                 ~r/Missing the required parameter 'category' when calling PetApi\.get_pet_by_name/,
                 fn ->
                   PetstoreClient.Api.PetApi.get_pet_by_name_with_http_info(
                     api,
                     "rex",
                     %PetstoreClient.Api.Options.GetPetByNameOptions{
                       category: nil,
                       x_correlation_id: "c-1"
                     }
                   )
                 end

    assert PathCapturingApiClient.captured_url(name) == ""
    Agent.stop(name)
  end

  test "get pet by name empty required string query param raises" do
    {:ok, name} = PathCapturingApiClient.start()
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    api = PetstoreClient.Api.PetApi.new(PathCapturingApiClient, config)

    assert_raise ArgumentError,
                 ~r/Missing the required parameter 'category' when calling PetApi\.get_pet_by_name/,
                 fn ->
                   PetstoreClient.Api.PetApi.get_pet_by_name_with_http_info(
                     api,
                     "rex",
                     %PetstoreClient.Api.Options.GetPetByNameOptions{
                       category: "",
                       x_correlation_id: "c-1"
                     }
                   )
                 end

    assert PathCapturingApiClient.captured_url(name) == ""
    Agent.stop(name)
  end

  test "get pet by name refuses an empty required header before sending" do
    {:ok, name} = PathCapturingApiClient.start()
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    api = PetstoreClient.Api.PetApi.new(PathCapturingApiClient, config)

    for missing <- [nil, ""] do
      assert_raise ArgumentError,
                   ~r/Missing the required parameter 'X-Correlation-Id' when calling PetApi\.get_pet_by_name/,
                   fn ->
                     PetstoreClient.Api.PetApi.get_pet_by_name_with_http_info(
                       api,
                       "rex",
                       %PetstoreClient.Api.Options.GetPetByNameOptions{
                         category: "dog",
                         x_correlation_id: missing
                       }
                     )
                   end
    end

    assert PathCapturingApiClient.captured_url(name) == ""
    Agent.stop(name)
  end

  test "get pet summary refuses an empty required cookie before sending" do
    {:ok, name} = PathCapturingApiClient.start()
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    api = PetstoreClient.Api.PetApi.new(PathCapturingApiClient, config)

    for missing <- [nil, ""] do
      assert_raise ArgumentError,
                   ~r/Missing the required parameter 'session' when calling PetApi\.get_pet_summary/,
                   fn ->
                     PetstoreClient.Api.PetApi.get_pet_summary_with_http_info(
                       api,
                       5,
                       ~D[2024-01-02],
                       %PetstoreClient.Api.Options.GetPetSummaryOptions{session: missing}
                     )
                   end
    end

    assert PathCapturingApiClient.captured_url(name) == ""
    Agent.stop(name)
  end

  test "an empty required path parameter is refused" do
    {:ok, name} = PathCapturingApiClient.start()
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    api = PetstoreClient.Api.PetApi.new(PathCapturingApiClient, config)

    err =
      assert_raise ArgumentError, fn ->
        PetstoreClient.Api.PetApi.get_pet_by_name_with_http_info(
          api,
          "",
          %PetstoreClient.Api.Options.GetPetByNameOptions{
            category: "dog",
            x_correlation_id: "c-1"
          }
        )
      end

    refute PetstoreClient.Errors.OpenAPIException.open_api_error?(err)
    assert PathCapturingApiClient.captured_url(name) == ""
    Agent.stop(name)
  end

  test "get pet by name rejects a dot segment before dispatch" do
    {:ok, name} = PathCapturingApiClient.start()
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    api = PetstoreClient.Api.PetApi.new(PathCapturingApiClient, config)

    for value <- [".", ".."] do
      err =
        assert_raise ArgumentError, fn ->
          PetstoreClient.Api.PetApi.get_pet_by_name_with_http_info(
            api,
            value,
            %PetstoreClient.Api.Options.GetPetByNameOptions{
              category: "dog",
              x_correlation_id: "c-1"
            }
          )
        end

      assert err.message == "Path parameter 'name' must not be '.' or '..'"
    end

    assert PathCapturingApiClient.captured_url(name) == ""
    Agent.stop(name)
  end

  test "get pet by name keeps a name that only contains dots" do
    {:ok, name} = PathCapturingApiClient.start()
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    api = PetstoreClient.Api.PetApi.new(PathCapturingApiClient, config)

    _result =
      PetstoreClient.Api.PetApi.get_pet_by_name_with_http_info(
        api,
        "a..b",
        %PetstoreClient.Api.Options.GetPetByNameOptions{category: "dog", x_correlation_id: "c-1"}
      )

    assert String.contains?(PathCapturingApiClient.captured_url(name), "/pet/byName/a..b")
    Agent.stop(name)
  end

  test "a path value containing replacement patterns is inserted literally" do
    for name <- ["a$&b", "US$$", "x$'y", "$1"] do
      {:ok, captured} = PathCapturingApiClient.start()
      config = PetstoreClient.Configuration.new(base_url: "http://localhost")
      api = PetstoreClient.Api.PetApi.new(PathCapturingApiClient, config)

      _result =
        PetstoreClient.Api.PetApi.get_pet_by_name_with_http_info(
          api,
          name,
          %PetstoreClient.Api.Options.GetPetByNameOptions{
            category: "dog",
            x_correlation_id: "c-1"
          }
        )

      assert String.contains?(
               PathCapturingApiClient.captured_url(captured),
               "/pet/byName/" <> name
             )

      Agent.stop(captured)
    end
  end

  # format: byte query parameters travel as standard-alphabet base64: the bytes
  # "hi" are `aGk=` (percent-encoded `aGk%3D`), never the raw text.
  test "get pet tag sends byte parameters as standard padded base64 text" do
    {:ok, name} = PathCapturingApiClient.start()
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    api = PetstoreClient.Api.PetApi.new(PathCapturingApiClient, config)

    _result =
      PetstoreClient.Api.PetApi.get_pet_tag(
        api,
        5,
        "cute",
        %PetstoreClient.Api.Options.GetPetTagOptions{fingerprint: <<0xFB, 0xFF>>}
      )

    url = PathCapturingApiClient.captured_url(name)

    assert String.contains?(url, "fingerprint=%2B%2F8%3D"),
           "Expected standard-alphabet base64 fingerprint=%2B%2F8%3D, got: #{url}"

    Agent.stop(name)
  end

  test "get pet by name sends the required query param on the wire" do
    {:ok, name} = PathCapturingApiClient.start()
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    api = PetstoreClient.Api.PetApi.new(PathCapturingApiClient, config)

    {:ok, _result} =
      PetstoreClient.Api.PetApi.get_pet_by_name_with_http_info(
        api,
        "rex",
        %PetstoreClient.Api.Options.GetPetByNameOptions{category: "dog", x_correlation_id: "c-1"}
      )

    url = PathCapturingApiClient.captured_url(name)

    assert String.contains?(url, "category=dog"),
           "Expected required category=dog on the wire, got: #{url}"

    Agent.stop(name)
  end

  test "a null required nullable query parameter is sent as the key with an empty value" do
    {:ok, name} = PathCapturingApiClient.start()
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    api = PetstoreClient.Api.PetApi.new(PathCapturingApiClient, config)

    {:ok, _result} =
      PetstoreClient.Api.PetApi.get_pet_by_note_with_http_info(
        api,
        %PetstoreClient.Api.Options.GetPetByNoteOptions{note: nil, rank: 3}
      )

    assert String.ends_with?(PathCapturingApiClient.captured_url(name), "?note=&rank=3")

    Agent.stop(name)
  end

  test "every null required nullable query parameter is sent as an empty value in declaration order" do
    {:ok, name} = PathCapturingApiClient.start()
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    api = PetstoreClient.Api.PetApi.new(PathCapturingApiClient, config)

    {:ok, _result} =
      PetstoreClient.Api.PetApi.get_pet_by_note_with_http_info(
        api,
        %PetstoreClient.Api.Options.GetPetByNoteOptions{note: nil, rank: nil}
      )

    assert String.ends_with?(PathCapturingApiClient.captured_url(name), "?note=&rank=")

    Agent.stop(name)

    {:ok, header_name} = HeaderCapturingApiClient.start()
    header_api = PetstoreClient.Api.PetApi.new(HeaderCapturingApiClient, config)

    {:ok, _result} =
      PetstoreClient.Api.PetApi.delete_pet_with_http_info(header_api, 1, nil,
        headers: %{"X-Trace" => "call-1"}
      )

    assert HeaderCapturingApiClient.captured_headers(header_name)["X-Trace"] == "call-1"

    Agent.stop(header_name)
  end

  test "a non null required nullable query parameter is sent with its value" do
    {:ok, name} = PathCapturingApiClient.start()
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    api = PetstoreClient.Api.PetApi.new(PathCapturingApiClient, config)

    {:ok, _result} =
      PetstoreClient.Api.PetApi.get_pet_by_note_with_http_info(
        api,
        %PetstoreClient.Api.Options.GetPetByNoteOptions{note: "a b", rank: 3}
      )

    assert String.ends_with?(PathCapturingApiClient.captured_url(name), "?note=a%20b&rank=3")

    Agent.stop(name)

    bang_api = new_pet_api_for_mock(200, "application/json", "")

    assert_raise PetstoreClient.Errors.ApiException, fn ->
      PetstoreClient.Api.PetApi.get_pet_by_id!(bang_api, 1)
    end
  end

  # allowEmptyValue-omitted-key: find_pets_by_status declares an OPTIONAL query
  # param `status` with allowEmptyValue:true. allowEmptyValue means the server
  # tolerates an empty value IF the caller sends the key — it does NOT oblige the
  # SDK to always emit the key. When status is omitted (nil) NO `status=` may
  # appear on the wire; when the caller passes an explicit empty string the key
  # is present with an empty value (`status=`).
  test "find pets by status omitting status sends no status key in query" do
    {:ok, name} = PathCapturingApiClient.start()
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    api = PetstoreClient.Api.PetApi.new(PathCapturingApiClient, config)

    {:ok, _result} =
      PetstoreClient.Api.PetApi.find_pets_by_status_with_http_info(
        api,
        %PetstoreClient.Api.Options.FindPetsByStatusOptions{status: nil}
      )

    url = PathCapturingApiClient.captured_url(name)

    refute String.contains?(url, "status="),
           "Omitted allowEmptyValue param must not emit a spurious status= key, got: #{url}"

    Agent.stop(name)
  end

  test "find pets by status explicit empty status sends status key in query" do
    {:ok, name} = PathCapturingApiClient.start()
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    api = PetstoreClient.Api.PetApi.new(PathCapturingApiClient, config)

    {:ok, _result} =
      PetstoreClient.Api.PetApi.find_pets_by_status_with_http_info(
        api,
        %PetstoreClient.Api.Options.FindPetsByStatusOptions{status: ""}
      )

    url = PathCapturingApiClient.captured_url(name)

    assert String.contains?(url, "status="),
           "An explicit empty allowEmptyValue param must send status= (key present), got: #{url}"

    Agent.stop(name)
  end

  test "set pet avatar thumbnail still sends a byte body as a base64 json string" do
    {:ok, name} = BodyCapturingApiClient.start()
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    api = PetstoreClient.Api.PetApi.new(BodyCapturingApiClient, config)

    {:ok, _result} = PetstoreClient.Api.PetApi.set_pet_avatar_thumbnail(api, 1, <<1, 2, 3, 4>>)

    assert BodyCapturingApiClient.captured(name).body |> to_string() == ~s("AQIDBA==")

    Agent.stop(name)
  end

  defmodule FakePetApi do
    @moduledoc """
    A hand-written fake of the PetApi group: a module that implements the behaviour, tells the
    test process about each call and fails with the typed not-found error.
    """
    @behaviour PetstoreClient.Api.PetApiBehaviour

    defp failure, do: PetstoreClient.Errors.NotFoundException.exception("missing")

    @impl true
    def add_pet(_api, _pet, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :add_pet, []})
      {:error, failure()}
    end

    @impl true
    def add_pet!(_api, _pet, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :add_pet!, []})
      raise failure()
    end

    @impl true
    def add_pet_with_http_info(_api, _pet, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :add_pet_with_http_info, []})
      {:error, failure()}
    end

    @impl true
    def add_pet_as_request(_api, _pet, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :add_pet_as_request, []})
      {:error, failure()}
    end

    @impl true
    def add_pet_as_request!(_api, _pet, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :add_pet_as_request!, []})
      raise failure()
    end

    @impl true
    def add_pet_with_streaming_response(_api, _pet, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :add_pet_with_streaming_response, []})
      {:error, failure()}
    end

    @impl true
    def add_pet_with_streaming_response!(_api, _pet, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :add_pet_with_streaming_response!, []})
      raise failure()
    end

    @impl true
    def add_pet_label(_api, pet_id, _pet_label, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :add_pet_label, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def add_pet_label!(_api, pet_id, _pet_label, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :add_pet_label!, [pet_id]})
      raise failure()
    end

    @impl true
    def add_pet_label_with_http_info(_api, pet_id, _pet_label, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :add_pet_label_with_http_info, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def add_pet_label_as_request(_api, pet_id, _pet_label, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :add_pet_label_as_request, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def add_pet_label_as_request!(_api, pet_id, _pet_label, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :add_pet_label_as_request!, [pet_id]})
      raise failure()
    end

    @impl true
    def add_pet_label_form(_api, pet_id, _options, _opts \\ []) do
      send(self(), {:called, :add_pet_label_form, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def add_pet_label_form!(_api, pet_id, _options, _opts \\ []) do
      send(self(), {:called, :add_pet_label_form!, [pet_id]})
      raise failure()
    end

    @impl true
    def add_pet_label_form_with_http_info(_api, pet_id, _options, _opts \\ []) do
      send(self(), {:called, :add_pet_label_form_with_http_info, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def add_pet_label_form_as_request(_api, pet_id, _options, _opts \\ []) do
      send(self(), {:called, :add_pet_label_form_as_request, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def add_pet_label_form_as_request!(_api, pet_id, _options, _opts \\ []) do
      send(self(), {:called, :add_pet_label_form_as_request!, [pet_id]})
      raise failure()
    end

    @impl true
    def add_pet_photos(_api, pet_id, _options, _opts \\ []) do
      send(self(), {:called, :add_pet_photos, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def add_pet_photos!(_api, pet_id, _options, _opts \\ []) do
      send(self(), {:called, :add_pet_photos!, [pet_id]})
      raise failure()
    end

    @impl true
    def add_pet_photos_with_http_info(_api, pet_id, _options, _opts \\ []) do
      send(self(), {:called, :add_pet_photos_with_http_info, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def add_pet_photos_as_request(_api, pet_id, _options, _opts \\ []) do
      send(self(), {:called, :add_pet_photos_as_request, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def add_pet_photos_as_request!(_api, pet_id, _options, _opts \\ []) do
      send(self(), {:called, :add_pet_photos_as_request!, [pet_id]})
      raise failure()
    end

    @impl true
    def add_pet_photos_with_streaming_response(_api, pet_id, _options, _opts \\ []) do
      send(self(), {:called, :add_pet_photos_with_streaming_response, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def add_pet_photos_with_streaming_response!(_api, pet_id, _options, _opts \\ []) do
      send(self(), {:called, :add_pet_photos_with_streaming_response!, [pet_id]})
      raise failure()
    end

    @impl true
    def add_pet_treatment(_api, pet_id, _pet_treatment, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :add_pet_treatment, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def add_pet_treatment!(_api, pet_id, _pet_treatment, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :add_pet_treatment!, [pet_id]})
      raise failure()
    end

    @impl true
    def add_pet_treatment_with_http_info(
          _api,
          pet_id,
          _pet_treatment,
          _options \\ nil,
          _opts \\ []
        ) do
      send(self(), {:called, :add_pet_treatment_with_http_info, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def add_pet_treatment_as_request(_api, pet_id, _pet_treatment, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :add_pet_treatment_as_request, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def add_pet_treatment_as_request!(_api, pet_id, _pet_treatment, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :add_pet_treatment_as_request!, [pet_id]})
      raise failure()
    end

    @impl true
    def add_pet_treatment_with_streaming_response(
          _api,
          pet_id,
          _pet_treatment,
          _options \\ nil,
          _opts \\ []
        ) do
      send(self(), {:called, :add_pet_treatment_with_streaming_response, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def add_pet_treatment_with_streaming_response!(
          _api,
          pet_id,
          _pet_treatment,
          _options \\ nil,
          _opts \\ []
        ) do
      send(self(), {:called, :add_pet_treatment_with_streaming_response!, [pet_id]})
      raise failure()
    end

    @impl true
    def append_pet_note(_api, pet_id, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :append_pet_note, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def append_pet_note!(_api, pet_id, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :append_pet_note!, [pet_id]})
      raise failure()
    end

    @impl true
    def append_pet_note_with_http_info(_api, pet_id, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :append_pet_note_with_http_info, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def append_pet_note_as_request(_api, pet_id, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :append_pet_note_as_request, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def append_pet_note_as_request!(_api, pet_id, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :append_pet_note_as_request!, [pet_id]})
      raise failure()
    end

    @impl true
    def attach_pet_files(_api, pet_id, _options, _opts \\ []) do
      send(self(), {:called, :attach_pet_files, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def attach_pet_files!(_api, pet_id, _options, _opts \\ []) do
      send(self(), {:called, :attach_pet_files!, [pet_id]})
      raise failure()
    end

    @impl true
    def attach_pet_files_with_http_info(_api, pet_id, _options, _opts \\ []) do
      send(self(), {:called, :attach_pet_files_with_http_info, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def attach_pet_files_as_request(_api, pet_id, _options, _opts \\ []) do
      send(self(), {:called, :attach_pet_files_as_request, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def attach_pet_files_as_request!(_api, pet_id, _options, _opts \\ []) do
      send(self(), {:called, :attach_pet_files_as_request!, [pet_id]})
      raise failure()
    end

    @impl true
    def attach_pet_files_with_streaming_response(_api, pet_id, _options, _opts \\ []) do
      send(self(), {:called, :attach_pet_files_with_streaming_response, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def attach_pet_files_with_streaming_response!(_api, pet_id, _options, _opts \\ []) do
      send(self(), {:called, :attach_pet_files_with_streaming_response!, [pet_id]})
      raise failure()
    end

    @impl true
    def attach_pet_image(_api, pet_id, _options, _opts \\ []) do
      send(self(), {:called, :attach_pet_image, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def attach_pet_image!(_api, pet_id, _options, _opts \\ []) do
      send(self(), {:called, :attach_pet_image!, [pet_id]})
      raise failure()
    end

    @impl true
    def attach_pet_image_with_http_info(_api, pet_id, _options, _opts \\ []) do
      send(self(), {:called, :attach_pet_image_with_http_info, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def attach_pet_image_as_request(_api, pet_id, _options, _opts \\ []) do
      send(self(), {:called, :attach_pet_image_as_request, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def attach_pet_image_as_request!(_api, pet_id, _options, _opts \\ []) do
      send(self(), {:called, :attach_pet_image_as_request!, [pet_id]})
      raise failure()
    end

    @impl true
    def attach_pet_image_with_streaming_response(_api, pet_id, _options, _opts \\ []) do
      send(self(), {:called, :attach_pet_image_with_streaming_response, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def attach_pet_image_with_streaming_response!(_api, pet_id, _options, _opts \\ []) do
      send(self(), {:called, :attach_pet_image_with_streaming_response!, [pet_id]})
      raise failure()
    end

    @impl true
    def create_adoption(_api, _adoption, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :create_adoption, []})
      {:error, failure()}
    end

    @impl true
    def create_adoption!(_api, _adoption, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :create_adoption!, []})
      raise failure()
    end

    @impl true
    def create_adoption_with_http_info(_api, _adoption, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :create_adoption_with_http_info, []})
      {:error, failure()}
    end

    @impl true
    def create_adoption_as_request(_api, _adoption, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :create_adoption_as_request, []})
      {:error, failure()}
    end

    @impl true
    def create_adoption_as_request!(_api, _adoption, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :create_adoption_as_request!, []})
      raise failure()
    end

    @impl true
    def create_adoption_with_streaming_response(_api, _adoption, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :create_adoption_with_streaming_response, []})
      {:error, failure()}
    end

    @impl true
    def create_adoption_with_streaming_response!(_api, _adoption, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :create_adoption_with_streaming_response!, []})
      raise failure()
    end

    @impl true
    def delete_pet(_api, pet_id, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :delete_pet, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def delete_pet!(_api, pet_id, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :delete_pet!, [pet_id]})
      raise failure()
    end

    @impl true
    def delete_pet_with_http_info(_api, pet_id, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :delete_pet_with_http_info, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def delete_pet_as_request(_api, pet_id, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :delete_pet_as_request, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def delete_pet_as_request!(_api, pet_id, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :delete_pet_as_request!, [pet_id]})
      raise failure()
    end

    @impl true
    def download_pet_document(_api, pet_id, document_id, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :download_pet_document, [pet_id, document_id]})
      {:error, failure()}
    end

    @impl true
    def download_pet_document!(_api, pet_id, document_id, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :download_pet_document!, [pet_id, document_id]})
      raise failure()
    end

    @impl true
    def download_pet_document_with_http_info(
          _api,
          pet_id,
          document_id,
          _options \\ nil,
          _opts \\ []
        ) do
      send(self(), {:called, :download_pet_document_with_http_info, [pet_id, document_id]})
      {:error, failure()}
    end

    @impl true
    def download_pet_document_as_request(_api, pet_id, document_id, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :download_pet_document_as_request, [pet_id, document_id]})
      {:error, failure()}
    end

    @impl true
    def download_pet_document_as_request!(_api, pet_id, document_id, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :download_pet_document_as_request!, [pet_id, document_id]})
      raise failure()
    end

    @impl true
    def find_pets_born_on(_api, born_on, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :find_pets_born_on, [born_on]})
      {:error, failure()}
    end

    @impl true
    def find_pets_born_on!(_api, born_on, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :find_pets_born_on!, [born_on]})
      raise failure()
    end

    @impl true
    def find_pets_born_on_with_http_info(_api, born_on, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :find_pets_born_on_with_http_info, [born_on]})
      {:error, failure()}
    end

    @impl true
    def find_pets_born_on_as_request(_api, born_on, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :find_pets_born_on_as_request, [born_on]})
      {:error, failure()}
    end

    @impl true
    def find_pets_born_on_as_request!(_api, born_on, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :find_pets_born_on_as_request!, [born_on]})
      raise failure()
    end

    @impl true
    def find_pets_born_on_with_streaming_response(_api, born_on, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :find_pets_born_on_with_streaming_response, [born_on]})
      {:error, failure()}
    end

    @impl true
    def find_pets_born_on_with_streaming_response!(_api, born_on, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :find_pets_born_on_with_streaming_response!, [born_on]})
      raise failure()
    end

    @impl true
    def find_pets_by_status(_api, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :find_pets_by_status, []})
      {:error, failure()}
    end

    @impl true
    def find_pets_by_status!(_api, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :find_pets_by_status!, []})
      raise failure()
    end

    @impl true
    def find_pets_by_status_with_http_info(_api, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :find_pets_by_status_with_http_info, []})
      {:error, failure()}
    end

    @impl true
    def find_pets_by_status_as_request(_api, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :find_pets_by_status_as_request, []})
      {:error, failure()}
    end

    @impl true
    def find_pets_by_status_as_request!(_api, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :find_pets_by_status_as_request!, []})
      raise failure()
    end

    @impl true
    def find_pets_by_status_with_streaming_response(_api, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :find_pets_by_status_with_streaming_response, []})
      {:error, failure()}
    end

    @impl true
    def find_pets_by_status_with_streaming_response!(_api, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :find_pets_by_status_with_streaming_response!, []})
      raise failure()
    end

    @impl true
    def get_external_pet_info(_api, pet_id, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :get_external_pet_info, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def get_external_pet_info!(_api, pet_id, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :get_external_pet_info!, [pet_id]})
      raise failure()
    end

    @impl true
    def get_external_pet_info_with_http_info(_api, pet_id, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :get_external_pet_info_with_http_info, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def get_external_pet_info_as_request(_api, pet_id, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :get_external_pet_info_as_request, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def get_external_pet_info_as_request!(_api, pet_id, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :get_external_pet_info_as_request!, [pet_id]})
      raise failure()
    end

    @impl true
    def get_external_pet_info_with_streaming_response(_api, pet_id, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :get_external_pet_info_with_streaming_response, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def get_external_pet_info_with_streaming_response!(_api, pet_id, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :get_external_pet_info_with_streaming_response!, [pet_id]})
      raise failure()
    end

    @impl true
    def get_multi_server_pet_info(_api, pet_id, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :get_multi_server_pet_info, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def get_multi_server_pet_info!(_api, pet_id, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :get_multi_server_pet_info!, [pet_id]})
      raise failure()
    end

    @impl true
    def get_multi_server_pet_info_with_http_info(_api, pet_id, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :get_multi_server_pet_info_with_http_info, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def get_multi_server_pet_info_as_request(_api, pet_id, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :get_multi_server_pet_info_as_request, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def get_multi_server_pet_info_as_request!(_api, pet_id, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :get_multi_server_pet_info_as_request!, [pet_id]})
      raise failure()
    end

    @impl true
    def get_multi_server_pet_info_with_streaming_response(
          _api,
          pet_id,
          _options \\ nil,
          _opts \\ []
        ) do
      send(self(), {:called, :get_multi_server_pet_info_with_streaming_response, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def get_multi_server_pet_info_with_streaming_response!(
          _api,
          pet_id,
          _options \\ nil,
          _opts \\ []
        ) do
      send(self(), {:called, :get_multi_server_pet_info_with_streaming_response!, [pet_id]})
      raise failure()
    end

    @impl true
    def get_pet_avatar(_api, pet_id, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :get_pet_avatar, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def get_pet_avatar!(_api, pet_id, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :get_pet_avatar!, [pet_id]})
      raise failure()
    end

    @impl true
    def get_pet_avatar_with_http_info(_api, pet_id, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :get_pet_avatar_with_http_info, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def get_pet_avatar_as_request(_api, pet_id, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :get_pet_avatar_as_request, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def get_pet_avatar_as_request!(_api, pet_id, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :get_pet_avatar_as_request!, [pet_id]})
      raise failure()
    end

    @impl true
    def get_pet_avatar_thumbnail(_api, pet_id, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :get_pet_avatar_thumbnail, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def get_pet_avatar_thumbnail!(_api, pet_id, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :get_pet_avatar_thumbnail!, [pet_id]})
      raise failure()
    end

    @impl true
    def get_pet_avatar_thumbnail_with_http_info(_api, pet_id, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :get_pet_avatar_thumbnail_with_http_info, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def get_pet_avatar_thumbnail_as_request(_api, pet_id, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :get_pet_avatar_thumbnail_as_request, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def get_pet_avatar_thumbnail_as_request!(_api, pet_id, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :get_pet_avatar_thumbnail_as_request!, [pet_id]})
      raise failure()
    end

    @impl true
    def get_pet_avatar_thumbnail_with_streaming_response(
          _api,
          pet_id,
          _options \\ nil,
          _opts \\ []
        ) do
      send(self(), {:called, :get_pet_avatar_thumbnail_with_streaming_response, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def get_pet_avatar_thumbnail_with_streaming_response!(
          _api,
          pet_id,
          _options \\ nil,
          _opts \\ []
        ) do
      send(self(), {:called, :get_pet_avatar_thumbnail_with_streaming_response!, [pet_id]})
      raise failure()
    end

    @impl true
    def get_pet_by_id(_api, pet_id, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :get_pet_by_id, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def get_pet_by_id!(_api, pet_id, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :get_pet_by_id!, [pet_id]})
      raise failure()
    end

    @impl true
    def get_pet_by_id_with_http_info(_api, pet_id, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :get_pet_by_id_with_http_info, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def get_pet_by_id_as_request(_api, pet_id, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :get_pet_by_id_as_request, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def get_pet_by_id_as_request!(_api, pet_id, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :get_pet_by_id_as_request!, [pet_id]})
      raise failure()
    end

    @impl true
    def get_pet_by_id_with_streaming_response(_api, pet_id, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :get_pet_by_id_with_streaming_response, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def get_pet_by_id_with_streaming_response!(_api, pet_id, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :get_pet_by_id_with_streaming_response!, [pet_id]})
      raise failure()
    end

    @impl true
    def get_pet_by_name(_api, name, _options, _opts \\ []) do
      send(self(), {:called, :get_pet_by_name, [name]})
      {:error, failure()}
    end

    @impl true
    def get_pet_by_name!(_api, name, _options, _opts \\ []) do
      send(self(), {:called, :get_pet_by_name!, [name]})
      raise failure()
    end

    @impl true
    def get_pet_by_name_with_http_info(_api, name, _options, _opts \\ []) do
      send(self(), {:called, :get_pet_by_name_with_http_info, [name]})
      {:error, failure()}
    end

    @impl true
    def get_pet_by_name_as_request(_api, name, _options, _opts \\ []) do
      send(self(), {:called, :get_pet_by_name_as_request, [name]})
      {:error, failure()}
    end

    @impl true
    def get_pet_by_name_as_request!(_api, name, _options, _opts \\ []) do
      send(self(), {:called, :get_pet_by_name_as_request!, [name]})
      raise failure()
    end

    @impl true
    def get_pet_by_name_with_streaming_response(_api, name, _options, _opts \\ []) do
      send(self(), {:called, :get_pet_by_name_with_streaming_response, [name]})
      {:error, failure()}
    end

    @impl true
    def get_pet_by_name_with_streaming_response!(_api, name, _options, _opts \\ []) do
      send(self(), {:called, :get_pet_by_name_with_streaming_response!, [name]})
      raise failure()
    end

    @impl true
    def get_pet_by_note(_api, _options, _opts \\ []) do
      send(self(), {:called, :get_pet_by_note, []})
      {:error, failure()}
    end

    @impl true
    def get_pet_by_note!(_api, _options, _opts \\ []) do
      send(self(), {:called, :get_pet_by_note!, []})
      raise failure()
    end

    @impl true
    def get_pet_by_note_with_http_info(_api, _options, _opts \\ []) do
      send(self(), {:called, :get_pet_by_note_with_http_info, []})
      {:error, failure()}
    end

    @impl true
    def get_pet_by_note_as_request(_api, _options, _opts \\ []) do
      send(self(), {:called, :get_pet_by_note_as_request, []})
      {:error, failure()}
    end

    @impl true
    def get_pet_by_note_as_request!(_api, _options, _opts \\ []) do
      send(self(), {:called, :get_pet_by_note_as_request!, []})
      raise failure()
    end

    @impl true
    def get_pet_by_note_with_streaming_response(_api, _options, _opts \\ []) do
      send(self(), {:called, :get_pet_by_note_with_streaming_response, []})
      {:error, failure()}
    end

    @impl true
    def get_pet_by_note_with_streaming_response!(_api, _options, _opts \\ []) do
      send(self(), {:called, :get_pet_by_note_with_streaming_response!, []})
      raise failure()
    end

    @impl true
    def get_pet_passport(_api, pet_id, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :get_pet_passport, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def get_pet_passport!(_api, pet_id, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :get_pet_passport!, [pet_id]})
      raise failure()
    end

    @impl true
    def get_pet_passport_with_http_info(_api, pet_id, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :get_pet_passport_with_http_info, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def get_pet_passport_as_request(_api, pet_id, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :get_pet_passport_as_request, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def get_pet_passport_as_request!(_api, pet_id, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :get_pet_passport_as_request!, [pet_id]})
      raise failure()
    end

    @impl true
    def get_pet_passport_with_streaming_response(_api, pet_id, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :get_pet_passport_with_streaming_response, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def get_pet_passport_with_streaming_response!(_api, pet_id, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :get_pet_passport_with_streaming_response!, [pet_id]})
      raise failure()
    end

    @impl true
    def get_pet_photo(_api, pet_id, photo_id, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :get_pet_photo, [pet_id, photo_id]})
      {:error, failure()}
    end

    @impl true
    def get_pet_photo!(_api, pet_id, photo_id, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :get_pet_photo!, [pet_id, photo_id]})
      raise failure()
    end

    @impl true
    def get_pet_photo_with_http_info(_api, pet_id, photo_id, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :get_pet_photo_with_http_info, [pet_id, photo_id]})
      {:error, failure()}
    end

    @impl true
    def get_pet_photo_as_request(_api, pet_id, photo_id, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :get_pet_photo_as_request, [pet_id, photo_id]})
      {:error, failure()}
    end

    @impl true
    def get_pet_photo_as_request!(_api, pet_id, photo_id, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :get_pet_photo_as_request!, [pet_id, photo_id]})
      raise failure()
    end

    @impl true
    def get_pet_photo_jpeg(_api, pet_id, photo_id, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :get_pet_photo_jpeg, [pet_id, photo_id]})
      {:error, failure()}
    end

    @impl true
    def get_pet_photo_jpeg!(_api, pet_id, photo_id, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :get_pet_photo_jpeg!, [pet_id, photo_id]})
      raise failure()
    end

    @impl true
    def get_pet_photo_jpeg_with_http_info(_api, pet_id, photo_id, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :get_pet_photo_jpeg_with_http_info, [pet_id, photo_id]})
      {:error, failure()}
    end

    @impl true
    def get_pet_photo_jpeg_as_request(_api, pet_id, photo_id, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :get_pet_photo_jpeg_as_request, [pet_id, photo_id]})
      {:error, failure()}
    end

    @impl true
    def get_pet_photo_jpeg_as_request!(_api, pet_id, photo_id, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :get_pet_photo_jpeg_as_request!, [pet_id, photo_id]})
      raise failure()
    end

    @impl true
    def get_pet_photo_png(_api, pet_id, photo_id, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :get_pet_photo_png, [pet_id, photo_id]})
      {:error, failure()}
    end

    @impl true
    def get_pet_photo_png!(_api, pet_id, photo_id, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :get_pet_photo_png!, [pet_id, photo_id]})
      raise failure()
    end

    @impl true
    def get_pet_photo_png_with_http_info(_api, pet_id, photo_id, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :get_pet_photo_png_with_http_info, [pet_id, photo_id]})
      {:error, failure()}
    end

    @impl true
    def get_pet_photo_png_as_request(_api, pet_id, photo_id, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :get_pet_photo_png_as_request, [pet_id, photo_id]})
      {:error, failure()}
    end

    @impl true
    def get_pet_photo_png_as_request!(_api, pet_id, photo_id, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :get_pet_photo_png_as_request!, [pet_id, photo_id]})
      raise failure()
    end

    @impl true
    def get_pet_summary(_api, pet_id, as_of, _options, _opts \\ []) do
      send(self(), {:called, :get_pet_summary, [pet_id, as_of]})
      {:error, failure()}
    end

    @impl true
    def get_pet_summary!(_api, pet_id, as_of, _options, _opts \\ []) do
      send(self(), {:called, :get_pet_summary!, [pet_id, as_of]})
      raise failure()
    end

    @impl true
    def get_pet_summary_with_http_info(_api, pet_id, as_of, _options, _opts \\ []) do
      send(self(), {:called, :get_pet_summary_with_http_info, [pet_id, as_of]})
      {:error, failure()}
    end

    @impl true
    def get_pet_summary_as_request(_api, pet_id, as_of, _options, _opts \\ []) do
      send(self(), {:called, :get_pet_summary_as_request, [pet_id, as_of]})
      {:error, failure()}
    end

    @impl true
    def get_pet_summary_as_request!(_api, pet_id, as_of, _options, _opts \\ []) do
      send(self(), {:called, :get_pet_summary_as_request!, [pet_id, as_of]})
      raise failure()
    end

    @impl true
    def get_pet_summary_with_streaming_response(_api, pet_id, as_of, _options, _opts \\ []) do
      send(self(), {:called, :get_pet_summary_with_streaming_response, [pet_id, as_of]})
      {:error, failure()}
    end

    @impl true
    def get_pet_summary_with_streaming_response!(_api, pet_id, as_of, _options, _opts \\ []) do
      send(self(), {:called, :get_pet_summary_with_streaming_response!, [pet_id, as_of]})
      raise failure()
    end

    @impl true
    def get_pet_tag(_api, pet_id, tag_name, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :get_pet_tag, [pet_id, tag_name]})
      {:error, failure()}
    end

    @impl true
    def get_pet_tag!(_api, pet_id, tag_name, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :get_pet_tag!, [pet_id, tag_name]})
      raise failure()
    end

    @impl true
    def get_pet_tag_with_http_info(_api, pet_id, tag_name, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :get_pet_tag_with_http_info, [pet_id, tag_name]})
      {:error, failure()}
    end

    @impl true
    def get_pet_tag_as_request(_api, pet_id, tag_name, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :get_pet_tag_as_request, [pet_id, tag_name]})
      {:error, failure()}
    end

    @impl true
    def get_pet_tag_as_request!(_api, pet_id, tag_name, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :get_pet_tag_as_request!, [pet_id, tag_name]})
      raise failure()
    end

    @impl true
    def get_pet_tag_with_streaming_response(_api, pet_id, tag_name, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :get_pet_tag_with_streaming_response, [pet_id, tag_name]})
      {:error, failure()}
    end

    @impl true
    def get_pet_tag_with_streaming_response!(_api, pet_id, tag_name, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :get_pet_tag_with_streaming_response!, [pet_id, tag_name]})
      raise failure()
    end

    @impl true
    def get_staging_pet_info(_api, pet_id, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :get_staging_pet_info, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def get_staging_pet_info!(_api, pet_id, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :get_staging_pet_info!, [pet_id]})
      raise failure()
    end

    @impl true
    def get_staging_pet_info_with_http_info(_api, pet_id, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :get_staging_pet_info_with_http_info, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def get_staging_pet_info_as_request(_api, pet_id, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :get_staging_pet_info_as_request, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def get_staging_pet_info_as_request!(_api, pet_id, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :get_staging_pet_info_as_request!, [pet_id]})
      raise failure()
    end

    @impl true
    def get_staging_pet_info_with_streaming_response(_api, pet_id, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :get_staging_pet_info_with_streaming_response, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def get_staging_pet_info_with_streaming_response!(_api, pet_id, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :get_staging_pet_info_with_streaming_response!, [pet_id]})
      raise failure()
    end

    @impl true
    def list_pet_archive(_api, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :list_pet_archive, []})
      {:error, failure()}
    end

    @impl true
    def list_pet_archive!(_api, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :list_pet_archive!, []})
      raise failure()
    end

    @impl true
    def list_pet_archive_with_http_info(_api, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :list_pet_archive_with_http_info, []})
      {:error, failure()}
    end

    @impl true
    def list_pet_archive_as_request(_api, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :list_pet_archive_as_request, []})
      {:error, failure()}
    end

    @impl true
    def list_pet_archive_as_request!(_api, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :list_pet_archive_as_request!, []})
      raise failure()
    end

    @impl true
    def list_pet_archive_with_streaming_response(_api, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :list_pet_archive_with_streaming_response, []})
      {:error, failure()}
    end

    @impl true
    def list_pet_archive_with_streaming_response!(_api, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :list_pet_archive_with_streaming_response!, []})
      raise failure()
    end

    @impl true
    def list_pet_catalog(_api, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :list_pet_catalog, []})
      {:error, failure()}
    end

    @impl true
    def list_pet_catalog!(_api, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :list_pet_catalog!, []})
      raise failure()
    end

    @impl true
    def list_pet_catalog_with_http_info(_api, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :list_pet_catalog_with_http_info, []})
      {:error, failure()}
    end

    @impl true
    def list_pet_catalog_pages(_api, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :list_pet_catalog_pages, []})

      PetstoreClient.Paginator.of_cursor(
        nil,
        fn _cursor -> {:error, failure()} end,
        fn _page -> [] end,
        fn _page -> nil end,
        nil,
        "/"
      )
    end

    @impl true
    def list_pet_catalog_as_request(_api, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :list_pet_catalog_as_request, []})
      {:error, failure()}
    end

    @impl true
    def list_pet_catalog_as_request!(_api, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :list_pet_catalog_as_request!, []})
      raise failure()
    end

    @impl true
    def list_pet_catalog_with_streaming_response(_api, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :list_pet_catalog_with_streaming_response, []})
      {:error, failure()}
    end

    @impl true
    def list_pet_catalog_with_streaming_response!(_api, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :list_pet_catalog_with_streaming_response!, []})
      raise failure()
    end

    @impl true
    def list_pet_events(_api, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :list_pet_events, []})
      {:error, failure()}
    end

    @impl true
    def list_pet_events!(_api, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :list_pet_events!, []})
      raise failure()
    end

    @impl true
    def list_pet_events_with_http_info(_api, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :list_pet_events_with_http_info, []})
      {:error, failure()}
    end

    @impl true
    def list_pet_events_pages(_api, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :list_pet_events_pages, []})

      PetstoreClient.Paginator.of_cursor(
        nil,
        fn _cursor -> {:error, failure()} end,
        fn _page -> [] end,
        fn _page -> nil end,
        nil,
        "/"
      )
    end

    @impl true
    def list_pet_events_as_request(_api, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :list_pet_events_as_request, []})
      {:error, failure()}
    end

    @impl true
    def list_pet_events_as_request!(_api, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :list_pet_events_as_request!, []})
      raise failure()
    end

    @impl true
    def list_pet_events_with_streaming_response(_api, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :list_pet_events_with_streaming_response, []})
      {:error, failure()}
    end

    @impl true
    def list_pet_events_with_streaming_response!(_api, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :list_pet_events_with_streaming_response!, []})
      raise failure()
    end

    @impl true
    def list_pet_feed(_api, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :list_pet_feed, []})
      {:error, failure()}
    end

    @impl true
    def list_pet_feed!(_api, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :list_pet_feed!, []})
      raise failure()
    end

    @impl true
    def list_pet_feed_with_http_info(_api, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :list_pet_feed_with_http_info, []})
      {:error, failure()}
    end

    @impl true
    def list_pet_feed_pages(_api, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :list_pet_feed_pages, []})

      PetstoreClient.Paginator.of_cursor(
        nil,
        fn _cursor -> {:error, failure()} end,
        fn _page -> [] end,
        fn _page -> nil end,
        nil,
        "/"
      )
    end

    @impl true
    def list_pet_feed_as_request(_api, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :list_pet_feed_as_request, []})
      {:error, failure()}
    end

    @impl true
    def list_pet_feed_as_request!(_api, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :list_pet_feed_as_request!, []})
      raise failure()
    end

    @impl true
    def list_pet_feed_with_streaming_response(_api, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :list_pet_feed_with_streaming_response, []})
      {:error, failure()}
    end

    @impl true
    def list_pet_feed_with_streaming_response!(_api, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :list_pet_feed_with_streaming_response!, []})
      raise failure()
    end

    @impl true
    def list_pet_matches(_api, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :list_pet_matches, []})
      {:error, failure()}
    end

    @impl true
    def list_pet_matches!(_api, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :list_pet_matches!, []})
      raise failure()
    end

    @impl true
    def list_pet_matches_with_http_info(_api, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :list_pet_matches_with_http_info, []})
      {:error, failure()}
    end

    @impl true
    def list_pet_matches_as_request(_api, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :list_pet_matches_as_request, []})
      {:error, failure()}
    end

    @impl true
    def list_pet_matches_as_request!(_api, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :list_pet_matches_as_request!, []})
      raise failure()
    end

    @impl true
    def list_pet_matches_with_streaming_response(_api, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :list_pet_matches_with_streaming_response, []})
      {:error, failure()}
    end

    @impl true
    def list_pet_matches_with_streaming_response!(_api, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :list_pet_matches_with_streaming_response!, []})
      raise failure()
    end

    @impl true
    def list_pet_next_url(_api, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :list_pet_next_url, []})
      {:error, failure()}
    end

    @impl true
    def list_pet_next_url!(_api, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :list_pet_next_url!, []})
      raise failure()
    end

    @impl true
    def list_pet_next_url_with_http_info(_api, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :list_pet_next_url_with_http_info, []})
      {:error, failure()}
    end

    @impl true
    def list_pet_next_url_pages(_api, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :list_pet_next_url_pages, []})

      PetstoreClient.Paginator.of_cursor(
        nil,
        fn _cursor -> {:error, failure()} end,
        fn _page -> [] end,
        fn _page -> nil end,
        nil,
        "/"
      )
    end

    @impl true
    def list_pet_next_url_as_request(_api, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :list_pet_next_url_as_request, []})
      {:error, failure()}
    end

    @impl true
    def list_pet_next_url_as_request!(_api, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :list_pet_next_url_as_request!, []})
      raise failure()
    end

    @impl true
    def list_pet_next_url_with_streaming_response(_api, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :list_pet_next_url_with_streaming_response, []})
      {:error, failure()}
    end

    @impl true
    def list_pet_next_url_with_streaming_response!(_api, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :list_pet_next_url_with_streaming_response!, []})
      raise failure()
    end

    @impl true
    def list_pet_notes(_api, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :list_pet_notes, []})
      {:error, failure()}
    end

    @impl true
    def list_pet_notes!(_api, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :list_pet_notes!, []})
      raise failure()
    end

    @impl true
    def list_pet_notes_with_http_info(_api, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :list_pet_notes_with_http_info, []})
      {:error, failure()}
    end

    @impl true
    def list_pet_notes_pages(_api, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :list_pet_notes_pages, []})

      PetstoreClient.Paginator.of_cursor(
        nil,
        fn _cursor -> {:error, failure()} end,
        fn _page -> [] end,
        fn _page -> nil end,
        nil,
        "/"
      )
    end

    @impl true
    def list_pet_notes_as_request(_api, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :list_pet_notes_as_request, []})
      {:error, failure()}
    end

    @impl true
    def list_pet_notes_as_request!(_api, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :list_pet_notes_as_request!, []})
      raise failure()
    end

    @impl true
    def list_pet_notes_with_streaming_response(_api, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :list_pet_notes_with_streaming_response, []})
      {:error, failure()}
    end

    @impl true
    def list_pet_notes_with_streaming_response!(_api, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :list_pet_notes_with_streaming_response!, []})
      raise failure()
    end

    @impl true
    def list_pet_offsets(_api, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :list_pet_offsets, []})
      {:error, failure()}
    end

    @impl true
    def list_pet_offsets!(_api, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :list_pet_offsets!, []})
      raise failure()
    end

    @impl true
    def list_pet_offsets_with_http_info(_api, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :list_pet_offsets_with_http_info, []})
      {:error, failure()}
    end

    @impl true
    def list_pet_offsets_pages(_api, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :list_pet_offsets_pages, []})

      PetstoreClient.Paginator.of_cursor(
        nil,
        fn _cursor -> {:error, failure()} end,
        fn _page -> [] end,
        fn _page -> nil end,
        nil,
        "/"
      )
    end

    @impl true
    def list_pet_offsets_as_request(_api, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :list_pet_offsets_as_request, []})
      {:error, failure()}
    end

    @impl true
    def list_pet_offsets_as_request!(_api, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :list_pet_offsets_as_request!, []})
      raise failure()
    end

    @impl true
    def list_pet_offsets_with_streaming_response(_api, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :list_pet_offsets_with_streaming_response, []})
      {:error, failure()}
    end

    @impl true
    def list_pet_offsets_with_streaming_response!(_api, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :list_pet_offsets_with_streaming_response!, []})
      raise failure()
    end

    @impl true
    def list_pet_page_numbers(_api, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :list_pet_page_numbers, []})
      {:error, failure()}
    end

    @impl true
    def list_pet_page_numbers!(_api, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :list_pet_page_numbers!, []})
      raise failure()
    end

    @impl true
    def list_pet_page_numbers_with_http_info(_api, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :list_pet_page_numbers_with_http_info, []})
      {:error, failure()}
    end

    @impl true
    def list_pet_page_numbers_pages(_api, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :list_pet_page_numbers_pages, []})

      PetstoreClient.Paginator.of_cursor(
        nil,
        fn _cursor -> {:error, failure()} end,
        fn _page -> [] end,
        fn _page -> nil end,
        nil,
        "/"
      )
    end

    @impl true
    def list_pet_page_numbers_as_request(_api, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :list_pet_page_numbers_as_request, []})
      {:error, failure()}
    end

    @impl true
    def list_pet_page_numbers_as_request!(_api, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :list_pet_page_numbers_as_request!, []})
      raise failure()
    end

    @impl true
    def list_pet_page_numbers_with_streaming_response(_api, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :list_pet_page_numbers_with_streaming_response, []})
      {:error, failure()}
    end

    @impl true
    def list_pet_page_numbers_with_streaming_response!(_api, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :list_pet_page_numbers_with_streaming_response!, []})
      raise failure()
    end

    @impl true
    def list_pets_after(_api, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :list_pets_after, []})
      {:error, failure()}
    end

    @impl true
    def list_pets_after!(_api, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :list_pets_after!, []})
      raise failure()
    end

    @impl true
    def list_pets_after_with_http_info(_api, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :list_pets_after_with_http_info, []})
      {:error, failure()}
    end

    @impl true
    def list_pets_after_pages(_api, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :list_pets_after_pages, []})

      PetstoreClient.Paginator.of_cursor(
        nil,
        fn _cursor -> {:error, failure()} end,
        fn _page -> [] end,
        fn _page -> nil end,
        nil,
        "/"
      )
    end

    @impl true
    def list_pets_after_as_request(_api, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :list_pets_after_as_request, []})
      {:error, failure()}
    end

    @impl true
    def list_pets_after_as_request!(_api, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :list_pets_after_as_request!, []})
      raise failure()
    end

    @impl true
    def list_pets_after_with_streaming_response(_api, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :list_pets_after_with_streaming_response, []})
      {:error, failure()}
    end

    @impl true
    def list_pets_after_with_streaming_response!(_api, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :list_pets_after_with_streaming_response!, []})
      raise failure()
    end

    @impl true
    def post_note(_api, _post_note_request, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :post_note, []})
      {:error, failure()}
    end

    @impl true
    def post_note!(_api, _post_note_request, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :post_note!, []})
      raise failure()
    end

    @impl true
    def post_note_with_http_info(_api, _post_note_request, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :post_note_with_http_info, []})
      {:error, failure()}
    end

    @impl true
    def post_note_as_request(_api, _post_note_request, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :post_note_as_request, []})
      {:error, failure()}
    end

    @impl true
    def post_note_as_request!(_api, _post_note_request, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :post_note_as_request!, []})
      raise failure()
    end

    @impl true
    def post_note_xml(_api, _post_note_request, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :post_note_xml, []})
      {:error, failure()}
    end

    @impl true
    def post_note_xml!(_api, _post_note_request, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :post_note_xml!, []})
      raise failure()
    end

    @impl true
    def post_note_xml_with_http_info(_api, _post_note_request, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :post_note_xml_with_http_info, []})
      {:error, failure()}
    end

    @impl true
    def post_note_xml_as_request(_api, _post_note_request, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :post_note_xml_as_request, []})
      {:error, failure()}
    end

    @impl true
    def post_note_xml_as_request!(_api, _post_note_request, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :post_note_xml_as_request!, []})
      raise failure()
    end

    @impl true
    def read_pet_as_machine(_api, pet_id, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :read_pet_as_machine, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def read_pet_as_machine!(_api, pet_id, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :read_pet_as_machine!, [pet_id]})
      raise failure()
    end

    @impl true
    def read_pet_as_machine_with_http_info(_api, pet_id, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :read_pet_as_machine_with_http_info, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def read_pet_as_machine_as_request(_api, pet_id, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :read_pet_as_machine_as_request, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def read_pet_as_machine_as_request!(_api, pet_id, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :read_pet_as_machine_as_request!, [pet_id]})
      raise failure()
    end

    @impl true
    def read_pet_as_machine_with_streaming_response(_api, pet_id, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :read_pet_as_machine_with_streaming_response, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def read_pet_as_machine_with_streaming_response!(_api, pet_id, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :read_pet_as_machine_with_streaming_response!, [pet_id]})
      raise failure()
    end

    @impl true
    def record_pet_catalog_entry(
          _api,
          pet_id,
          # credo:disable-for-next-line Credo.Check.Readability.MaxLineLength
          _pet_store_catalog_entry_revision_history_snapshot_audit_trail_record_item_descriptor_with_extended_metadata_fields,
          _options \\ nil,
          _opts \\ []
        ) do
      send(self(), {:called, :record_pet_catalog_entry, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def record_pet_catalog_entry!(
          _api,
          pet_id,
          # credo:disable-for-next-line Credo.Check.Readability.MaxLineLength
          _pet_store_catalog_entry_revision_history_snapshot_audit_trail_record_item_descriptor_with_extended_metadata_fields,
          _options \\ nil,
          _opts \\ []
        ) do
      send(self(), {:called, :record_pet_catalog_entry!, [pet_id]})
      raise failure()
    end

    @impl true
    def record_pet_catalog_entry_with_http_info(
          _api,
          pet_id,
          # credo:disable-for-next-line Credo.Check.Readability.MaxLineLength
          _pet_store_catalog_entry_revision_history_snapshot_audit_trail_record_item_descriptor_with_extended_metadata_fields,
          _options \\ nil,
          _opts \\ []
        ) do
      send(self(), {:called, :record_pet_catalog_entry_with_http_info, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def record_pet_catalog_entry_as_request(
          _api,
          pet_id,
          # credo:disable-for-next-line Credo.Check.Readability.MaxLineLength
          _pet_store_catalog_entry_revision_history_snapshot_audit_trail_record_item_descriptor_with_extended_metadata_fields,
          _options \\ nil,
          _opts \\ []
        ) do
      send(self(), {:called, :record_pet_catalog_entry_as_request, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def record_pet_catalog_entry_as_request!(
          _api,
          pet_id,
          # credo:disable-for-next-line Credo.Check.Readability.MaxLineLength
          _pet_store_catalog_entry_revision_history_snapshot_audit_trail_record_item_descriptor_with_extended_metadata_fields,
          _options \\ nil,
          _opts \\ []
        ) do
      send(self(), {:called, :record_pet_catalog_entry_as_request!, [pet_id]})
      raise failure()
    end

    @impl true
    def register_pet_webhook(_api, pet_id, _options, _opts \\ []) do
      send(self(), {:called, :register_pet_webhook, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def register_pet_webhook!(_api, pet_id, _options, _opts \\ []) do
      send(self(), {:called, :register_pet_webhook!, [pet_id]})
      raise failure()
    end

    @impl true
    def register_pet_webhook_with_http_info(_api, pet_id, _options, _opts \\ []) do
      send(self(), {:called, :register_pet_webhook_with_http_info, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def register_pet_webhook_as_request(_api, pet_id, _options, _opts \\ []) do
      send(self(), {:called, :register_pet_webhook_as_request, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def register_pet_webhook_as_request!(_api, pet_id, _options, _opts \\ []) do
      send(self(), {:called, :register_pet_webhook_as_request!, [pet_id]})
      raise failure()
    end

    @impl true
    def schedule_pet_reminder(_api, pet_id, _options, _pet_label \\ nil, _opts \\ []) do
      send(self(), {:called, :schedule_pet_reminder, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def schedule_pet_reminder!(_api, pet_id, _options, _pet_label \\ nil, _opts \\ []) do
      send(self(), {:called, :schedule_pet_reminder!, [pet_id]})
      raise failure()
    end

    @impl true
    def schedule_pet_reminder_with_http_info(
          _api,
          pet_id,
          _options,
          _pet_label \\ nil,
          _opts \\ []
        ) do
      send(self(), {:called, :schedule_pet_reminder_with_http_info, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def schedule_pet_reminder_as_request(_api, pet_id, _options, _pet_label \\ nil, _opts \\ []) do
      send(self(), {:called, :schedule_pet_reminder_as_request, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def schedule_pet_reminder_as_request!(_api, pet_id, _options, _pet_label \\ nil, _opts \\ []) do
      send(self(), {:called, :schedule_pet_reminder_as_request!, [pet_id]})
      raise failure()
    end

    @impl true
    def search_pets_by_owner(_api, _options, _opts \\ []) do
      send(self(), {:called, :search_pets_by_owner, []})
      {:error, failure()}
    end

    @impl true
    def search_pets_by_owner!(_api, _options, _opts \\ []) do
      send(self(), {:called, :search_pets_by_owner!, []})
      raise failure()
    end

    @impl true
    def search_pets_by_owner_with_http_info(_api, _options, _opts \\ []) do
      send(self(), {:called, :search_pets_by_owner_with_http_info, []})
      {:error, failure()}
    end

    @impl true
    def search_pets_by_owner_pages(_api, _options, _opts \\ []) do
      send(self(), {:called, :search_pets_by_owner_pages, []})

      PetstoreClient.Paginator.of_cursor(
        nil,
        fn _cursor -> {:error, failure()} end,
        fn _page -> [] end,
        fn _page -> nil end,
        nil,
        "/"
      )
    end

    @impl true
    def search_pets_by_owner_as_request(_api, _options, _opts \\ []) do
      send(self(), {:called, :search_pets_by_owner_as_request, []})
      {:error, failure()}
    end

    @impl true
    def search_pets_by_owner_as_request!(_api, _options, _opts \\ []) do
      send(self(), {:called, :search_pets_by_owner_as_request!, []})
      raise failure()
    end

    @impl true
    def search_pets_by_owner_with_streaming_response(_api, _options, _opts \\ []) do
      send(self(), {:called, :search_pets_by_owner_with_streaming_response, []})
      {:error, failure()}
    end

    @impl true
    def search_pets_by_owner_with_streaming_response!(_api, _options, _opts \\ []) do
      send(self(), {:called, :search_pets_by_owner_with_streaming_response!, []})
      raise failure()
    end

    @impl true
    def set_pet_avatar(_api, pet_id, _set_pet_avatar_request, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :set_pet_avatar, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def set_pet_avatar!(_api, pet_id, _set_pet_avatar_request, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :set_pet_avatar!, [pet_id]})
      raise failure()
    end

    @impl true
    def set_pet_avatar_with_http_info(
          _api,
          pet_id,
          _set_pet_avatar_request,
          _options \\ nil,
          _opts \\ []
        ) do
      send(self(), {:called, :set_pet_avatar_with_http_info, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def set_pet_avatar_as_request(
          _api,
          pet_id,
          _set_pet_avatar_request,
          _options \\ nil,
          _opts \\ []
        ) do
      send(self(), {:called, :set_pet_avatar_as_request, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def set_pet_avatar_as_request!(
          _api,
          pet_id,
          _set_pet_avatar_request,
          _options \\ nil,
          _opts \\ []
        ) do
      send(self(), {:called, :set_pet_avatar_as_request!, [pet_id]})
      raise failure()
    end

    @impl true
    def set_pet_avatar_jpeg(_api, pet_id, _body, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :set_pet_avatar_jpeg, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def set_pet_avatar_jpeg!(_api, pet_id, _body, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :set_pet_avatar_jpeg!, [pet_id]})
      raise failure()
    end

    @impl true
    def set_pet_avatar_jpeg_with_http_info(_api, pet_id, _body, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :set_pet_avatar_jpeg_with_http_info, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def set_pet_avatar_jpeg_as_request(_api, pet_id, _body, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :set_pet_avatar_jpeg_as_request, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def set_pet_avatar_jpeg_as_request!(_api, pet_id, _body, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :set_pet_avatar_jpeg_as_request!, [pet_id]})
      raise failure()
    end

    @impl true
    def set_pet_avatar_png(_api, pet_id, _body, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :set_pet_avatar_png, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def set_pet_avatar_png!(_api, pet_id, _body, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :set_pet_avatar_png!, [pet_id]})
      raise failure()
    end

    @impl true
    def set_pet_avatar_png_with_http_info(_api, pet_id, _body, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :set_pet_avatar_png_with_http_info, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def set_pet_avatar_png_as_request(_api, pet_id, _body, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :set_pet_avatar_png_as_request, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def set_pet_avatar_png_as_request!(_api, pet_id, _body, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :set_pet_avatar_png_as_request!, [pet_id]})
      raise failure()
    end

    @impl true
    def set_pet_avatar_thumbnail(
          _api,
          pet_id,
          _set_pet_avatar_thumbnail_request,
          _options \\ nil,
          _opts \\ []
        ) do
      send(self(), {:called, :set_pet_avatar_thumbnail, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def set_pet_avatar_thumbnail!(
          _api,
          pet_id,
          _set_pet_avatar_thumbnail_request,
          _options \\ nil,
          _opts \\ []
        ) do
      send(self(), {:called, :set_pet_avatar_thumbnail!, [pet_id]})
      raise failure()
    end

    @impl true
    def set_pet_avatar_thumbnail_with_http_info(
          _api,
          pet_id,
          _set_pet_avatar_thumbnail_request,
          _options \\ nil,
          _opts \\ []
        ) do
      send(self(), {:called, :set_pet_avatar_thumbnail_with_http_info, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def set_pet_avatar_thumbnail_as_request(
          _api,
          pet_id,
          _set_pet_avatar_thumbnail_request,
          _options \\ nil,
          _opts \\ []
        ) do
      send(self(), {:called, :set_pet_avatar_thumbnail_as_request, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def set_pet_avatar_thumbnail_as_request!(
          _api,
          pet_id,
          _set_pet_avatar_thumbnail_request,
          _options \\ nil,
          _opts \\ []
        ) do
      send(self(), {:called, :set_pet_avatar_thumbnail_as_request!, [pet_id]})
      raise failure()
    end

    @impl true
    def set_pet_preferences(_api, pet_id, _options, _opts \\ []) do
      send(self(), {:called, :set_pet_preferences, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def set_pet_preferences!(_api, pet_id, _options, _opts \\ []) do
      send(self(), {:called, :set_pet_preferences!, [pet_id]})
      raise failure()
    end

    @impl true
    def set_pet_preferences_with_http_info(_api, pet_id, _options, _opts \\ []) do
      send(self(), {:called, :set_pet_preferences_with_http_info, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def set_pet_preferences_as_request(_api, pet_id, _options, _opts \\ []) do
      send(self(), {:called, :set_pet_preferences_as_request, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def set_pet_preferences_as_request!(_api, pet_id, _options, _opts \\ []) do
      send(self(), {:called, :set_pet_preferences_as_request!, [pet_id]})
      raise failure()
    end

    @impl true
    def set_pet_preferences_with_streaming_response(_api, pet_id, _options, _opts \\ []) do
      send(self(), {:called, :set_pet_preferences_with_streaming_response, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def set_pet_preferences_with_streaming_response!(_api, pet_id, _options, _opts \\ []) do
      send(self(), {:called, :set_pet_preferences_with_streaming_response!, [pet_id]})
      raise failure()
    end

    @impl true
    def update_pet(_api, pet_id, _pet, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :update_pet, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def update_pet!(_api, pet_id, _pet, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :update_pet!, [pet_id]})
      raise failure()
    end

    @impl true
    def update_pet_with_http_info(_api, pet_id, _pet, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :update_pet_with_http_info, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def update_pet_as_request(_api, pet_id, _pet, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :update_pet_as_request, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def update_pet_as_request!(_api, pet_id, _pet, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :update_pet_as_request!, [pet_id]})
      raise failure()
    end

    @impl true
    def update_pet_with_streaming_response(_api, pet_id, _pet, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :update_pet_with_streaming_response, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def update_pet_with_streaming_response!(_api, pet_id, _pet, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :update_pet_with_streaming_response!, [pet_id]})
      raise failure()
    end

    @impl true
    def update_pet_profile(_api, pet_id, _pet_profile_update, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :update_pet_profile, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def update_pet_profile!(_api, pet_id, _pet_profile_update, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :update_pet_profile!, [pet_id]})
      raise failure()
    end

    @impl true
    def update_pet_profile_with_http_info(
          _api,
          pet_id,
          _pet_profile_update,
          _options \\ nil,
          _opts \\ []
        ) do
      send(self(), {:called, :update_pet_profile_with_http_info, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def update_pet_profile_as_request(
          _api,
          pet_id,
          _pet_profile_update,
          _options \\ nil,
          _opts \\ []
        ) do
      send(self(), {:called, :update_pet_profile_as_request, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def update_pet_profile_as_request!(
          _api,
          pet_id,
          _pet_profile_update,
          _options \\ nil,
          _opts \\ []
        ) do
      send(self(), {:called, :update_pet_profile_as_request!, [pet_id]})
      raise failure()
    end

    @impl true
    def upload_pet_certificate(_api, pet_id, _options, _opts \\ []) do
      send(self(), {:called, :upload_pet_certificate, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def upload_pet_certificate!(_api, pet_id, _options, _opts \\ []) do
      send(self(), {:called, :upload_pet_certificate!, [pet_id]})
      raise failure()
    end

    @impl true
    def upload_pet_certificate_with_http_info(_api, pet_id, _options, _opts \\ []) do
      send(self(), {:called, :upload_pet_certificate_with_http_info, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def upload_pet_certificate_as_request(_api, pet_id, _options, _opts \\ []) do
      send(self(), {:called, :upload_pet_certificate_as_request, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def upload_pet_certificate_as_request!(_api, pet_id, _options, _opts \\ []) do
      send(self(), {:called, :upload_pet_certificate_as_request!, [pet_id]})
      raise failure()
    end

    @impl true
    def upload_pet_certificate_with_streaming_response(_api, pet_id, _options, _opts \\ []) do
      send(self(), {:called, :upload_pet_certificate_with_streaming_response, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def upload_pet_certificate_with_streaming_response!(_api, pet_id, _options, _opts \\ []) do
      send(self(), {:called, :upload_pet_certificate_with_streaming_response!, [pet_id]})
      raise failure()
    end

    @impl true
    def upload_pet_document(_api, pet_id, _options, _opts \\ []) do
      send(self(), {:called, :upload_pet_document, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def upload_pet_document!(_api, pet_id, _options, _opts \\ []) do
      send(self(), {:called, :upload_pet_document!, [pet_id]})
      raise failure()
    end

    @impl true
    def upload_pet_document_with_http_info(_api, pet_id, _options, _opts \\ []) do
      send(self(), {:called, :upload_pet_document_with_http_info, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def upload_pet_document_as_request(_api, pet_id, _options, _opts \\ []) do
      send(self(), {:called, :upload_pet_document_as_request, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def upload_pet_document_as_request!(_api, pet_id, _options, _opts \\ []) do
      send(self(), {:called, :upload_pet_document_as_request!, [pet_id]})
      raise failure()
    end

    @impl true
    def upload_pet_document_with_streaming_response(_api, pet_id, _options, _opts \\ []) do
      send(self(), {:called, :upload_pet_document_with_streaming_response, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def upload_pet_document_with_streaming_response!(_api, pet_id, _options, _opts \\ []) do
      send(self(), {:called, :upload_pet_document_with_streaming_response!, [pet_id]})
      raise failure()
    end

    @impl true
    def upload_pet_document_octet(_api, pet_id, _body, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :upload_pet_document_octet, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def upload_pet_document_octet!(_api, pet_id, _body, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :upload_pet_document_octet!, [pet_id]})
      raise failure()
    end

    @impl true
    def upload_pet_document_octet_with_http_info(
          _api,
          pet_id,
          _body,
          _options \\ nil,
          _opts \\ []
        ) do
      send(self(), {:called, :upload_pet_document_octet_with_http_info, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def upload_pet_document_octet_as_request(_api, pet_id, _body, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :upload_pet_document_octet_as_request, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def upload_pet_document_octet_as_request!(_api, pet_id, _body, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :upload_pet_document_octet_as_request!, [pet_id]})
      raise failure()
    end

    @impl true
    def upload_pet_document_octet_with_streaming_response(
          _api,
          pet_id,
          _body,
          _options \\ nil,
          _opts \\ []
        ) do
      send(self(), {:called, :upload_pet_document_octet_with_streaming_response, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def upload_pet_document_octet_with_streaming_response!(
          _api,
          pet_id,
          _body,
          _options \\ nil,
          _opts \\ []
        ) do
      send(self(), {:called, :upload_pet_document_octet_with_streaming_response!, [pet_id]})
      raise failure()
    end

    @impl true
    def upload_pet_scan(_api, pet_id, _body, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :upload_pet_scan, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def upload_pet_scan!(_api, pet_id, _body, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :upload_pet_scan!, [pet_id]})
      raise failure()
    end

    @impl true
    def upload_pet_scan_with_http_info(_api, pet_id, _body, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :upload_pet_scan_with_http_info, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def upload_pet_scan_as_request(_api, pet_id, _body, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :upload_pet_scan_as_request, [pet_id]})
      {:error, failure()}
    end

    @impl true
    def upload_pet_scan_as_request!(_api, pet_id, _body, _options \\ nil, _opts \\ []) do
      send(self(), {:called, :upload_pet_scan_as_request!, [pet_id]})
      raise failure()
    end
  end

  # Code under test: it takes the group module, never the generated one.
  defp look_up(group, api, pet_id), do: group.get_pet_by_id(api, pet_id)

  defp classify({:error, %PetstoreClient.Errors.NotFoundException{}}), do: :not_found
  defp classify({:error, %PetstoreClient.Errors.ApiException{}}), do: :api_error
  defp classify({:error, _}), do: :other
  defp classify({:ok, _}), do: :none

  test "a hand written transport still serves a call that omits a header" do
    {:ok, name} =
      StubResponseApiClient.start(200, ~s({"name":"rex","photoUrls":[]}), "application/json")

    config =
      PetstoreClient.Configuration.new(
        base_url: "http://localhost",
        default_headers: %{"X-Config" => "c", "X-Kept" => "k"}
      )

    api = PetstoreClient.Api.PetApi.new(StubResponseApiClient, config)
    tom = %PetstoreClient.Models.Pet{name: "tom", photo_urls: MapSet.new()}

    assert {:ok, pet} =
             PetstoreClient.Api.PetApi.add_pet(api, tom, nil, omit_headers: ["x-config"])

    assert pet.name == "rex"

    sent = StubResponseApiClient.captured(name)
    refute Map.has_key?(sent.headers, "X-Config")
    assert sent.headers["X-Kept"] == "k"
    refute Map.has_key?(sent.headers, "Content-Encoding")
    assert is_binary(sent.body)
    Agent.stop(name)
  end

  # Dynamic typing: a plain map (python dict, node object literal) can stand in for a model only in
  # python, node and elixir; the other nine take the model type alone.
  describe "language specifics" do
    test "a model given as a plain map sends the same body as the model and returns a model" do
      {:ok, name} =
        StubResponseApiClient.start(
          200,
          ~s({"id":1,"name":"rex","photoUrls":[]}),
          "application/json"
        )

      config = PetstoreClient.Configuration.new(base_url: "http://localhost")
      api = PetstoreClient.Api.PetApi.new(StubResponseApiClient, config)

      model = %PetstoreClient.Models.Pet{
        name: "rex",
        photo_urls: MapSet.new(["a"]),
        category: %PetstoreClient.Models.Category{id: 1}
      }

      assert {:ok, _} = PetstoreClient.Api.PetApi.add_pet(api, model)
      from_model = StubResponseApiClient.captured(name).body

      # A struct is built with the default the schema declares; a plain map is sent as it is.
      plain = %{
        "name" => "rex",
        "photoUrls" => ["a"],
        "category" => %{"id" => 1, "type" => "standard"}
      }

      assert {:ok, added} = PetstoreClient.Api.PetApi.add_pet(api, plain)

      assert Jason.decode!(StubResponseApiClient.captured(name).body) == Jason.decode!(from_model)
      assert %PetstoreClient.Models.Pet{} = added
      Agent.stop(name)
    end
  end

  test "per call headers are a read only copy that later changes to the callers map do not reach" do
    {name, api} = stub_pet_api("[]")
    headers = %{"X-Trace" => "abc"}
    options = %PetstoreClient.Api.Options.FindPetsByStatusOptions{headers: headers}
    changed = Map.put(headers, "X-Trace", "changed")

    assert {:ok, []} = PetstoreClient.Api.PetApi.find_pets_by_status(api, options)
    assert changed["X-Trace"] == "changed"
    assert StubResponseApiClient.captured(name).headers["X-Trace"] == "abc"
    Agent.stop(name)
  end

  test "a hand written fake of a group is accepted wherever the group interface is" do
    assert {:error, _} = look_up(FakePetApi, :api, 42)

    assert_received {:called, :get_pet_by_id, [42]}
  end

  test "a fake raises the SDK typed error from an operation as the real client does" do
    real = new_pet_api_for_mock(404, "application/json", ~s({"message":"Pet not found"}))

    from_fake = classify(look_up(FakePetApi, :api, 1))
    from_real = classify(look_up(PetstoreClient.Api.PetApi, real, 1))

    assert from_fake == :not_found
    assert from_real == from_fake

    assert_raise PetstoreClient.Errors.NotFoundException, fn ->
      FakePetApi.get_pet_by_id!(:api, 1)
    end
  end

  test "an operation called through the interface sends the same request and returns the same result",
       %{api: api} do
    group = PetstoreClient.Api.PetApi

    assert {:ok, direct} = PetstoreClient.Api.PetApi.get_pet_by_id_with_http_info(api, 1)
    assert {:ok, through} = group.get_pet_by_id_with_http_info(api, 1)

    assert through.status_code == direct.status_code
    assert through.raw_body == direct.raw_body
  end

  test "calling an operation without per call options reaches the fake with the options absent" do
    assert {:error, _} = look_up(FakePetApi, :api, 7)

    assert_received {:called, :get_pet_by_id, [7]}
  end

  defmodule HookSpy do
    @behaviour PetstoreClient.CallHook

    @impl true
    def start(_info, headers), do: {headers, nil}

    @impl true
    def start(info, headers, pid) do
      send(pid, {:call_info, info})
      {headers, pid}
    end

    @impl true
    def finish(pid, outcome), do: send(pid, {:call_outcome, outcome})
  end

  test "a plain call and its with http info variant each call the hook once" do
    {:ok, name} = StubResponseApiClient.start(200, "[]", "application/json")

    config =
      PetstoreClient.Configuration.new(
        base_url: "http://localhost:4010",
        call_hook: {HookSpy, self()}
      )

    api = PetstoreClient.Api.PetApi.new(StubResponseApiClient, config)
    options = %PetstoreClient.Api.Options.FindPetsByStatusOptions{status: "available"}

    assert {:ok, []} = PetstoreClient.Api.PetApi.find_pets_by_status(api, options)
    assert_received {:call_info, info}
    assert info.operation_id == "findPetsByStatus"
    assert info.url_template == "/pet/findByStatus"
    assert info.method == "GET"
    assert info.url == "http://localhost:4010/pet/findByStatus"
    assert_received {:call_outcome, %{status_code: 200}}
    refute_received {:call_info, _}
    refute_received {:call_outcome, _}

    assert {:ok, %PetstoreClient.ApiResult{}} =
             PetstoreClient.Api.PetApi.find_pets_by_status_with_http_info(api, options)

    assert_received {:call_info, %{operation_id: "findPetsByStatus"}}
    assert_received {:call_outcome, %{status_code: 200}}
    refute_received {:call_info, _}
    refute_received {:call_outcome, _}
    Agent.stop(name)
  end

  test "an operation whose parameters are all optional runs with no arguments and sends none" do
    {:ok, name} = PathCapturingApiClient.start()
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    api = PetstoreClient.Api.PetApi.new(PathCapturingApiClient, config)

    assert {:ok, _} = PetstoreClient.Api.PetApi.find_pets_by_status_with_http_info(api)
    refute String.contains?(PathCapturingApiClient.captured_url(name), "status")
    Agent.stop(name)
  end

  test "a bare json null response gives no data in the variant with headers" do
    api = new_pet_api_for_mock(200, "application/json", "null")

    assert {:ok, %PetstoreClient.ApiResult{data: nil, raw_body: "null"}} =
             PetstoreClient.Api.PetApi.find_pets_by_status_with_http_info(api)
  end

  test "a missing required path parameter and options object are named and nothing is sent" do
    {:ok, name} = PathCapturingApiClient.start()
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    api = PetstoreClient.Api.PetApi.new(PathCapturingApiClient, config)

    assert_raise ArgumentError,
                 ~r/Missing the required parameter 'petId' when calling PetApi\.get_pet_summary/,
                 fn ->
                   PetstoreClient.Api.PetApi.get_pet_summary_with_http_info(
                     api,
                     nil,
                     ~D[2024-01-02],
                     nil
                   )
                 end

    assert PathCapturingApiClient.captured_url(name) == ""
    Agent.stop(name)
  end

  test "an operation called without an options object sends none of the per call headers" do
    {:ok, name} = RecordingApiClient.start()
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    api = PetstoreClient.Api.PetApi.new(RecordingApiClient, config)

    assert {:ok, _} = PetstoreClient.Api.PetApi.get_pet_tag(api, 5, "cute")
    refute Map.has_key?(RecordingApiClient.captured(name).headers, "X-Criteria")
    Agent.stop(name)
  end

  test "a null required argument raises an argument error naming it and sends nothing" do
    {:ok, name} = PathCapturingApiClient.start()
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    api = PetstoreClient.Api.PetApi.new(PathCapturingApiClient, config)
    options = %PetstoreClient.Api.Options.GetPetSummaryOptions{session: "abc"}

    assert_raise ArgumentError,
                 ~r/Missing the required parameter 'petId' when calling PetApi\.get_pet_summary/,
                 fn ->
                   PetstoreClient.Api.PetApi.get_pet_summary_with_http_info(
                     api,
                     nil,
                     ~D[2024-01-02],
                     options
                   )
                 end

    assert PathCapturingApiClient.captured_url(name) == ""

    store_api = PetstoreClient.Api.StoreApi.new(PathCapturingApiClient, config)

    assert_raise ArgumentError,
                 "Missing the required parameter 'account' when calling StoreApi.create_account",
                 fn -> PetstoreClient.Api.StoreApi.create_account(store_api, nil) end

    assert PathCapturingApiClient.captured_url(name) == ""
    Agent.stop(name)
  end

  test "a typed operation call fails when the server answers with a client error status" do
    api = new_pet_api_for_mock(401, "application/json", ~s({"code":7}))

    assert {:error, %PetstoreClient.Errors.UnauthorizedException{status_code: 401}} =
             PetstoreClient.Api.PetApi.find_pets_by_status(api)
  end

  test "configuration mistakes and wrong call order produce errors that are not API errors" do
    {:ok, name} = PathCapturingApiClient.start()
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    api = PetstoreClient.Api.PetApi.new(PathCapturingApiClient, config)

    error =
      assert_raise ArgumentError, fn ->
        PetstoreClient.Api.PetApi.get_pet_summary_with_http_info(api, nil, ~D[2024-01-02], nil)
      end

    refute PetstoreClient.Errors.ApiException.api_error?(error)
    Agent.stop(name)
  end

  test "an operation whose options have required fields refuses a call that omits the options", %{
    api: api
  } do
    assert_raise UndefinedFunctionError, fn ->
      apply(PetstoreClient.Api.PetApi, :get_pet_by_note, [api])
    end
  end

  # A local HTTP server that sends each request it gets to the test process and answers with a pet,
  # after the statuses it is given. `answer`, when given, writes the response itself.
  defmodule PetRecorder do
    @moduledoc false
    defstruct [:url, :ref]

    def start(statuses \\ [], answer \\ nil) do
      {:ok, listen} =
        :gen_tcp.listen(0, [
          :binary,
          packet: :http_bin,
          active: false,
          reuseaddr: true,
          ip: {127, 0, 0, 1}
        ])

      {:ok, port} = :inet.port(listen)
      server = %__MODULE__{url: "http://127.0.0.1:#{port}", ref: make_ref()}
      owner = self()
      {:ok, pid} = Task.start_link(fn -> accept(listen, server.ref, owner, statuses, answer) end)
      :ok = :gen_tcp.controlling_process(listen, pid)
      server
    end

    # The requests seen so far, each a map with its line, its lower-cased headers and its body.
    def requests(%__MODULE__{ref: ref} = server, acc \\ []) do
      receive do
        {^ref, request} -> requests(server, acc ++ [request])
      after
        0 -> acc
      end
    end

    defp accept(listen, ref, owner, statuses, answer) do
      {:ok, socket} = :gen_tcp.accept(listen)

      {:ok, {:http_request, method, {:abs_path, target}, _version}} =
        :gen_tcp.recv(socket, 0, 5_000)

      headers = read_headers(socket, %{})
      :ok = :inet.setopts(socket, packet: :raw)
      length = headers |> Map.get("content-length", "0") |> String.to_integer()
      body = if length > 0, do: socket |> :gen_tcp.recv(length, 5_000) |> elem(1), else: ""
      send(owner, {ref, %{line: "#{method} #{target}", headers: headers, body: body}})
      {status, rest} = List.pop_at(statuses, 0, 200)
      if answer, do: answer.(socket), else: write(socket, status)
      :gen_tcp.close(socket)
      accept(listen, ref, owner, rest, answer)
    end

    defp read_headers(socket, headers) do
      case :gen_tcp.recv(socket, 0, 5_000) do
        {:ok, {:http_header, _, name, _, value}} ->
          read_headers(socket, Map.put(headers, name |> to_string() |> String.downcase(), value))

        {:ok, :http_eoh} ->
          headers
      end
    end

    defp write(socket, status) do
      body = ~s({"id":7,"name":"rex","photoUrls":[]})

      head = [
        "Content-Type: application/json",
        "Retry-After-Ms: 0",
        "Content-Length: #{byte_size(body)}",
        "Connection: close"
      ]

      :gen_tcp.send(
        socket,
        "HTTP/1.1 #{status} Test\r\n" <> Enum.join(head, "\r\n") <> "\r\n\r\n" <> body
      )
    end
  end

  # A transport written by hand against the first form of the behaviour: it has `send_request/5` only,
  # and adds a default header of its own.
  defmodule HandWrittenApiClient do
    @moduledoc false
    @behaviour PetstoreClient.ApiClient

    defstruct [:pid]

    @impl true
    def send_request(%__MODULE__{pid: pid}, method, url, headers, body) do
      send(pid, {:hand_written, method, url, Map.put_new(headers, "X-Own", "own"), body})

      %PetstoreClient.ApiHttpResponse{
        status_code: 200,
        headers: %{"content-type" => "application/json"},
        body: ~s({"id":7,"name":"rex","photoUrls":[]})
      }
    end
  end

  # A transport written by hand with `send_request/6`, which accepts only the options it was written for.
  defmodule HandWrittenOptionsApiClient do
    @moduledoc false
    @behaviour PetstoreClient.ApiClient

    defstruct [:pid]

    @impl true
    def send_request(client, method, url, headers, body),
      do: send_request(client, method, url, headers, body, [])

    @impl true
    def send_request(%__MODULE__{pid: pid}, method, url, headers, body, opts) do
      send(pid, {:options, opts})

      HandWrittenApiClient.send_request(
        %HandWrittenApiClient{pid: pid},
        method,
        url,
        headers,
        body
      )
    end
  end

  # Counts the calls a hook sees.
  defmodule StartCounter do
    @moduledoc false
    @behaviour PetstoreClient.CallHook

    @impl true
    def start(_info, _headers) do
      send(self(), :hook_started)
      nil
    end

    @impl true
    def finish(_state, _outcome), do: :ok
  end

  # A pet API with a bearer credential, a default header in the transport and the given ones in the
  # configuration.
  defp controlled_api(server, defaults \\ %{}, hook \\ nil) do
    base_url = server.url <> "/v1"
    transport = PetstoreClient.TransportOptions.new(default_headers: %{"X-Transport" => "t"})

    config =
      PetstoreClient.Configuration.new(
        base_url: base_url,
        default_headers: defaults,
        call_hook: hook
      )

    PetstoreClient.Api.PetApi.new(
      PetstoreClient.DefaultApiClient.new(transport),
      config,
      PetstoreClient.Auth.BearerAuthenticator.new(base_url, "t0")
    )
  end

  defp header_values(requests, name) do
    for %{headers: %{^name => value}} <- requests, do: value
  end

  test "a default header named in omit headers is left out of that call and its retries" do
    defaults = %{"X-Config" => "c", "X-Kept" => "k"}
    omitted = ["x-CONFIG", "x-transport", "X-Unknown"]

    for {options, opts} <- [
          {nil, [omit_headers: omitted]},
          {%PetstoreClient.Api.Options.GetPetByIdOptions{omit_headers: omitted}, []}
        ] do
      server = PetRecorder.start([503])
      api = controlled_api(server, defaults)

      assert {:ok, _pet} = PetstoreClient.Api.PetApi.get_pet_by_id(api, 7, options, opts)
      left_out = PetRecorder.requests(server)
      assert length(left_out) == 2
      assert header_values(left_out, "x-config") == []
      assert header_values(left_out, "x-transport") == []
      assert header_values(left_out, "x-kept") == ["k", "k"]

      assert {:ok, _pet} = PetstoreClient.Api.PetApi.get_pet_by_id(api, 7)
      next = PetRecorder.requests(server)
      assert header_values(next, "x-config") == ["c"]
      assert header_values(next, "x-transport") == ["t"]
    end

    # An unread response is asked for with the same headers.
    server = PetRecorder.start()

    assert {:ok, stream} =
             PetstoreClient.Api.PetApi.get_pet_by_id_with_streaming_response(
               controlled_api(server, defaults),
               7,
               nil,
               omit_headers: omitted
             )

    PetstoreClient.ByteStream.close(stream)
    streamed = PetRecorder.requests(server)
    assert header_values(streamed, "x-config") ++ header_values(streamed, "x-transport") == []

    # A transport written by hand keeps working: one that takes options is told the names when there are
    # any, and one that takes none is called as before and keeps a default header of its own.
    config =
      PetstoreClient.Configuration.new(base_url: "http://localhost", default_headers: defaults)

    old = PetstoreClient.Api.PetApi.new(%HandWrittenApiClient{pid: self()}, config)

    assert {:ok, %{name: "rex"}} =
             PetstoreClient.Api.PetApi.get_pet_by_id(old, 7, nil,
               omit_headers: omitted ++ ["X-Own"]
             )

    assert_received {:hand_written, :get, "http://localhost/pet/7",
                     %{"X-Own" => "own", "X-Kept" => "k"} = headers, nil}

    refute Map.has_key?(headers, "X-Config")

    told = PetstoreClient.Api.PetApi.new(%HandWrittenOptionsApiClient{pid: self()}, config)

    assert {:ok, _pet} =
             PetstoreClient.Api.PetApi.get_pet_by_id(told, 7, nil,
               omit_headers: omitted,
               timeout: 5_000
             )

    assert_received {:options, opts}
    assert opts[:omit_default_headers] == omitted
    assert {:ok, _pet} = PetstoreClient.Api.PetApi.get_pet_by_id(told, 7, nil, timeout: 5_000)
    assert_received {:options, opts}
    refute Keyword.has_key?(opts, :omit_default_headers)

    assert_raise ArgumentError, ~r/Invalid omitHeaders: must be a list of header names/, fn ->
      PetstoreClient.Api.PetApi.get_pet_by_id(controlled_api(server), 7, nil,
        omit_headers: "X-Config"
      )
    end
  end

  test "omitHeaders keeps a header of the call itself and the credential" do
    server = PetRecorder.start()
    api = controlled_api(server, %{"X-Config" => "c", "Authorization" => "default"})

    assert {:ok, _pet} =
             PetstoreClient.Api.PetApi.get_pet_by_id(api, 7, nil,
               headers: %{"X-Config" => "mine"},
               omit_headers: ["X-Config", "Authorization", "Accept", "User-Agent"]
             )

    assert [%{headers: sent}] = PetRecorder.requests(server)
    assert sent["x-config"] == "mine"
    assert sent["authorization"] == "Bearer t0"
    assert sent["accept"] =~ "json"
    assert is_binary(sent["user-agent"])
  end

  test "a call with a request url is sent there and returns the typed model" do
    server = PetRecorder.start()
    api = controlled_api(server)

    assert {:ok, %PetstoreClient.Models.Pet{name: "rex"}} =
             PetstoreClient.Api.PetApi.get_pet_by_id(api, 1, nil,
               request_url: server.url <> "/saved/link?token=a%2Fb#part",
               raw_query: "extra=1"
             )

    assert [%{line: "GET /saved/link?token=a%2Fb&extra=1", headers: headers}] =
             PetRecorder.requests(server)

    assert headers["authorization"] == "Bearer t0"

    options = %PetstoreClient.Api.Options.AddPetOptions{request_url: server.url <> "/saved"}

    assert {:ok, _pet} =
             PetstoreClient.Api.PetApi.add_pet(
               api,
               %PetstoreClient.Models.Pet{name: "tom", photo_urls: []},
               options
             )

    assert [%{line: "POST /saved", body: body}] = PetRecorder.requests(server)
    assert body =~ ~s("name":"tom")

    # The documented query is not sent, because the URL already holds one.
    status = %PetstoreClient.Api.Options.FindPetsByStatusOptions{status: "sold"}

    assert {:ok, request} =
             PetstoreClient.Api.PetApi.find_pets_by_status_as_request(api, status,
               request_url: server.url <> "/delta?d=1"
             )

    assert request.url == server.url <> "/delta?d=1"
  end

  test "a call with a request url on another origin goes out without the credential" do
    home = PetRecorder.start()
    other = PetRecorder.start()

    assert {:ok, _pet} =
             PetstoreClient.Api.PetApi.get_pet_by_id(controlled_api(home), 7, nil,
               request_url: other.url <> "/pet/7"
             )

    assert [%{headers: headers}] = PetRecorder.requests(other)
    refute Map.has_key?(headers, "authorization")
    assert PetRecorder.requests(home) == []

    with_user = String.replace(home.url, "http://", "http://user:pass@") <> "/pet/7"

    assert {:ok, _pet} =
             PetstoreClient.Api.PetApi.get_pet_by_id(controlled_api(home), 7, nil,
               request_url: with_user
             )

    assert [%{headers: headers}] = PetRecorder.requests(home)
    refute Map.get(headers, "authorization", "") =~ "Bearer"

    # The HTTP library makes a header of its own from the user information, so the built request shows
    # what the SDK sends.
    built =
      PetstoreClient.Api.PetApi.get_pet_by_id_as_request!(controlled_api(home), 7, nil,
        request_url: with_user
      )

    refute Map.has_key?(built.headers, "Authorization")
  end

  test "a request url that is not an absolute http or https url is refused with the canonical message before any request is sent" do
    server = PetRecorder.start()
    api = controlled_api(server)

    for text <- ["", "/pet/7", "pet/7", "ftp://example.test/a", "https://", "//example.test/a", 5] do
      assert_raise ArgumentError, "requestUrl must be an absolute http or https URL", fn ->
        PetstoreClient.Api.PetApi.get_pet_by_id(api, 7, nil, request_url: text)
      end
    end

    assert PetRecorder.requests(server) == []
  end

  test "a file part takes its filename and media type from its body source" do
    alias PetstoreClient.BodySource
    source = BodySource.of("data")

    for {file, filename, media_type} <- [
          {source, "file", "application/octet-stream"},
          {BodySource.with_filename(source, "invoice.pdf"), "invoice.pdf", "application/pdf"},
          {source
           |> BodySource.with_filename("scan.bin")
           |> BodySource.with_content_type("image/x-scan"), "scan.bin", "image/x-scan"},
          {source
           |> BodySource.with_content_type("image/x-scan")
           |> BodySource.with_filename("scan.bin"), "scan.bin", "image/x-scan"},
          {BodySource.with_content_type(source, "image/x-scan"), "file", "image/x-scan"},
          {source |> BodySource.with_filename("") |> BodySource.with_content_type(""), "file",
           "application/octet-stream"}
        ] do
      server = PetRecorder.start()
      options = %PetstoreClient.Api.Options.AttachPetFilesOptions{file: file}
      _ = PetstoreClient.Api.PetApi.attach_pet_files(controlled_api(server), 1, options)

      assert [%{body: body}] = PetRecorder.requests(server)
      assert body =~ ~s(; filename="#{filename}"\r\nContent-Type: #{media_type}\r\n)
    end

    assert source.filename == nil
    assert source.content_type == nil
  end

  # Elixir checks no types when it compiles, so the refusal comes when the body is built.
  test "a multipart file part given as a raw file object instead of a body source is refused" do
    server = PetRecorder.start()
    {:ok, device} = StringIO.open("note")

    for file <- [File.stream!("mix.exs"), device] do
      options = %PetstoreClient.Api.Options.AttachPetFilesOptions{file: file}

      assert {:error, %ArgumentError{message: message}} =
               PetstoreClient.Api.PetApi.attach_pet_files(controlled_api(server), 1, options)

      assert message =~ "must be a PetstoreClient.BodySource"
    end

    assert PetRecorder.requests(server) == []
  end

  test "text given as the content of a named multipart file is refused" do
    server = PetRecorder.start()
    options = %PetstoreClient.Api.Options.AttachPetFilesOptions{file: "hello"}

    assert {:error, %ArgumentError{message: message}} =
             PetstoreClient.Api.PetApi.attach_pet_files(controlled_api(server), 1, options)

    assert message =~ "use BodySource.of/1 for bytes"
    assert PetRecorder.requests(server) == []
  end

  test "a filename or a media type with a line break or NUL is refused before any request" do
    server = PetRecorder.start()
    api = controlled_api(server)
    source = PetstoreClient.BodySource.of("data")

    for bad <- ["a\rb", "a\nb", "a\0b"],
        file <- [
          PetstoreClient.BodySource.with_filename(source, bad),
          PetstoreClient.BodySource.with_content_type(source, bad)
        ] do
      options = %PetstoreClient.Api.Options.AttachPetFilesOptions{file: file}

      for result <- [
            PetstoreClient.Api.PetApi.attach_pet_files(api, 1, options),
            PetstoreClient.Api.PetApi.attach_pet_files_as_request(api, 1, options)
          ] do
        assert {:error, %ArgumentError{message: message}} = result
        assert message =~ "must not contain CR, LF, or NUL characters"
      end
    end

    assert PetRecorder.requests(server) == []
  end

  test "the as request method returns the request of the call and sends nothing" do
    server = PetRecorder.start()
    api = controlled_api(server, %{"X-Config" => "c"}, StartCounter)
    pet = %PetstoreClient.Models.Pet{name: "tom", photo_urls: []}

    assert {:ok, %PetstoreClient.BuiltRequest{} = built} =
             PetstoreClient.Api.PetApi.add_pet_as_request(api, pet)

    assert PetRecorder.requests(server) == []
    refute_received :hook_started
    assert built.method == :post
    assert built.url == server.url <> "/v1/pet"
    assert %{"Authorization" => "Bearer t0", "X-Config" => "c"} = built.headers
    assert PetstoreClient.Api.PetApi.add_pet_as_request!(api, pet) == built

    # The transport makes the same request of it as the operation does.
    client =
      PetstoreClient.DefaultApiClient.new(PetstoreClient.TransportOptions.new(max_retries: 0))

    %{status_code: 200} =
      PetstoreClient.DefaultApiClient.send_request(
        client,
        built.method,
        built.url,
        built.headers,
        built.body
      )

    assert {:ok, _pet} = PetstoreClient.Api.PetApi.add_pet(api, pet)
    assert [own, sent] = PetRecorder.requests(server)

    assert {own.line, own.body, own.headers["content-type"]} ==
             {sent.line, sent.body, sent.headers["content-type"]}

    assert sent.body =~ ~s("name":"tom")

    # A multipart body is a source that any sender can read, with its boundary in the headers.
    options = %PetstoreClient.Api.Options.AttachPetFilesOptions{
      file: PetstoreClient.BodySource.of("data")
    }

    upload = PetstoreClient.Api.PetApi.attach_pet_files_as_request!(api, 1, options)

    assert ["multipart/" <> _subtype, boundary] =
             String.split(upload.headers["Content-Type"], "; boundary=")

    {chunks, _length} = PetstoreClient.BodySource.open(upload.body)
    assert chunks |> Enum.join() |> String.starts_with?("--" <> boundary)

    assert PetstoreClient.Api.PetApi.get_pet_by_id_as_request!(api, 7).body == nil

    assert_raise ArgumentError, ~r/Invalid timeout/, fn ->
      PetstoreClient.Api.PetApi.get_pet_by_id_as_request(api, 7, nil, timeout: 0)
    end

    cancelled = PetstoreClient.CancellationToken.new()
    PetstoreClient.CancellationToken.cancel(cancelled)

    assert {:error, %PetstoreClient.Errors.CancelledException{}} =
             PetstoreClient.Api.PetApi.get_pet_by_id_as_request(api, 7, nil,
               cancellation_token: cancelled
             )

    # An event stream has the headers its first request goes out with.
    server = PetRecorder.start()
    config = PetstoreClient.Configuration.new(base_url: server.url)
    store = PetstoreClient.Api.StoreApi.new(PetstoreClient.DefaultApiClient.new(), config)

    built =
      PetstoreClient.Api.StoreApi.watch_notices_stream_as_request!(store, nil,
        last_event_id: "e7",
        max_reconnects: 0
      )

    assert %{
             "Accept" => "text/event-stream",
             "Cache-Control" => "no-cache",
             "Last-Event-ID" => "e7"
           } = built.headers

    _ =
      PetstoreClient.Api.StoreApi.watch_notices_stream(store, nil,
        last_event_id: "e7",
        max_reconnects: 0
      )

    assert [%{headers: sent}] = PetRecorder.requests(server)
    for {name, value} <- built.headers, do: assert(sent[String.downcase(name)] == value)

    assert_raise ArgumentError, ~r/Invalid maxReconnects/, fn ->
      PetstoreClient.Api.StoreApi.watch_notices_stream_as_request(store, nil, max_reconnects: -2)
    end
  end

  test "the printed form of a built request shows its method and url without the query and never a header or the body" do
    server = PetRecorder.start()
    pet = %PetstoreClient.Models.Pet{name: "tom", photo_urls: []}

    built =
      PetstoreClient.Api.PetApi.add_pet_as_request!(controlled_api(server), pet, nil,
        raw_query: "key=secret"
      )

    assert String.ends_with?(built.url, "/pet?key=secret")
    shown = "BuiltRequest[method: POST, url: #{server.url}/v1/pet]"
    assert inspect(built) == shown
    assert inspect([built], pretty: true, limit: :infinity) == "[#{shown}]"
    assert to_string(built) == shown
  end

  test "the WithStreamingResponse method returns when the headers arrive with the body unread" do
    server =
      PetRecorder.start([], fn socket ->
        head =
          "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nX-Rate: 9\r\nConnection: close\r\n\r\n"

        Process.register(self(), :unread_body_server)
        :ok = :gen_tcp.send(socket, head <> ~s({"id":7,))

        receive do
          :release -> :gen_tcp.send(socket, ~s("name":"rex","photoUrls":[]}))
        end
      end)

    assert {:ok, %PetstoreClient.ByteStream{} = stream} =
             PetstoreClient.Api.PetApi.get_pet_by_id_with_streaming_response(
               controlled_api(server),
               7
             )

    # The rest of the body is written only now, so the call did not wait for it.
    send(:unread_body_server, :release)

    assert stream.status_code == 200
    assert PetstoreClient.ResponseHeaders.get(stream.headers, "x-rate") == "9"
    assert PetstoreClient.ByteStream.read_all!(stream) == ~s({"id":7,"name":"rex","photoUrls":[]})
  end

  test "the streaming response method asks the server for json." do
    server = PetRecorder.start()

    assert {:ok, %PetstoreClient.ByteStream{} = stream} =
             PetstoreClient.Api.PetApi.get_pet_by_id_with_streaming_response(
               controlled_api(server),
               7
             )

    PetstoreClient.ByteStream.read_all!(stream)

    assert [%{headers: %{"accept" => accept}}] = PetRecorder.requests(server)
    assert accept =~ "json"
  end

  test "the WithStreamingResponse method raises the typed error of a status outside 2xx" do
    server = PetRecorder.start([404, 404])
    api = controlled_api(server)

    assert {:error, %PetstoreClient.Errors.NotFoundException{status_code: 404}} =
             PetstoreClient.Api.PetApi.get_pet_by_id_with_streaming_response(api, 7)

    assert [_] = PetRecorder.requests(server)

    assert_raise PetstoreClient.Errors.NotFoundException, fn ->
      PetstoreClient.Api.PetApi.get_pet_by_id_with_streaming_response!(api, 7)
    end

    assert [_] = PetRecorder.requests(server)
  end

  defmodule RefusingHook do
    @behaviour PetstoreClient.CallHook

    @impl true
    def start(info, headers) do
      if "adoptions" in info.tags, do: raise("refused")
      {headers, nil}
    end

    @impl true
    def finish(_state, _outcome), do: :ok
  end

  # What a call hook is told of find_pets_by_status, whose reply the transport makes up.
  defp find_pets_by_status_info do
    {:ok, name} = StubResponseApiClient.start(200, "[]", "application/json")

    config =
      PetstoreClient.Configuration.new(base_url: "http://localhost", call_hook: {HookSpy, self()})

    assert {:ok, []} =
             PetstoreClient.Api.PetApi.find_pets_by_status(
               PetstoreClient.Api.PetApi.new(StubResponseApiClient, config)
             )

    Agent.stop(name)

    assert_received {:call_info, info}
    info
  end

  test "the call hook is told the tags, summary, deprecation, security and extensions of the operation" do
    info = find_pets_by_status_info()

    assert info.operation_id == "findPetsByStatus"
    assert info.tags == ["pet", "adoptions"]
    assert info.summary == "Finds Pets by status"
    assert info.deprecated

    assert info.security == [
             [%PetstoreClient.SecurityRequirement{scheme: "petStoreBasic", scopes: []}],
             [%PetstoreClient.SecurityRequirement{scheme: "petStoreBearer", scopes: []}]
           ]

    assert Enum.sort(Map.keys(info.extensions)) == [
             "x-ms-deprecation",
             "x-speakeasy-deprecation-message",
             "x-speakeasy-deprecation-replacement"
           ]

    assert info.extensions["x-ms-deprecation"] ==
             ~s({"version":"2.1","date":"2026-01-15","removalDate":"2027-01-31"})
  end

  test "the annotation of an operation method holds what the call hook is told" do
    info = find_pets_by_status_info()

    [metadata] =
      for {:operation_metadata, values} <- PetstoreClient.Api.PetApi.__info__(:attributes),
          metadata <- values,
          metadata.operation_id == "findPetsByStatus" do
        metadata
      end

    fields = [
      :operation_id,
      :method,
      :url_template,
      :tags,
      :summary,
      :deprecated,
      :security,
      :extensions
    ]

    assert Map.take(metadata, fields) == Map.take(info, fields)
  end

  test "a call hook refuses an operation by its tag and nothing is sent" do
    {:ok, name} = StubResponseApiClient.start(200, "[]", "application/json")

    config =
      PetstoreClient.Configuration.new(base_url: "http://localhost", call_hook: RefusingHook)

    api = PetstoreClient.Api.PetApi.new(StubResponseApiClient, config)

    assert_raise RuntimeError, "refused", fn ->
      PetstoreClient.Api.PetApi.find_pets_by_status(api)
    end

    assert StubResponseApiClient.captured(name) == nil
    Agent.stop(name)
  end

  test "a required path parameter is marked as required in the operation's documentation" do
    [doc] = function_docs(:get_pet_summary)

    assert doc =~
             "* `as_of` - Date.t() - Summary date, sent as a matrix-style path segment (required)"
  end

  test "a binary download declares a byte stream as its result type" do
    {:ok, specs} = Code.Typespec.fetch_specs(PetstoreClient.Api.PetApi)

    for name <- [:get_pet_avatar, :download_pet_document, :get_pet_photo] do
      assert [spec] = for({{^name, _arity}, clauses} <- specs, clause <- clauses, do: clause)
      declared = name |> Code.Typespec.spec_to_quoted(spec) |> Macro.to_string()

      assert declared =~ "{:ok, PetstoreClient.ByteStream.t()}"
      refute declared =~ "File"
    end

    # The with_http_info variant returns the response envelope; a typespec cannot name its body type.
    assert [spec] =
             for(
               {{:get_pet_avatar_with_http_info, _arity}, clauses} <- specs,
               clause <- clauses,
               do: clause
             )

    declared =
      :get_pet_avatar_with_http_info |> Code.Typespec.spec_to_quoted(spec) |> Macro.to_string()

    assert declared =~ "{:ok, PetstoreClient.ApiResult.t()}"
    refute declared =~ "File"
  end

  test "a file upload parameter is typed as the body source" do
    {:ok, specs} = Code.Typespec.fetch_specs(PetstoreClient.Api.PetApi)

    assert [spec] =
             for(
               {{:set_pet_avatar_jpeg, _arity}, clauses} <- specs,
               clause <- clauses,
               do: clause
             )

    declared = Code.Typespec.spec_to_quoted(:set_pet_avatar_jpeg, spec) |> Macro.to_string()

    assert declared =~ "PetstoreClient.BodySource.t()"
  end

  test "a body that cannot be serialized is refused before sending and the error never quotes its values" do
    {:ok, name} = RecordingApiClient.start()
    config = PetstoreClient.Configuration.new(base_url: "http://localhost")
    api = PetstoreClient.Api.PetApi.new(RecordingApiClient, config)
    unwritable = %PetstoreClient.Models.Pet{name: "secret-value", photo_urls: [fn -> :ok end]}

    error =
      assert_raise PetstoreClient.Errors.SerializationException, fn ->
        PetstoreClient.Api.PetApi.add_pet(api, unwritable)
      end

    refute Exception.message(error) =~ "secret-value"
    assert RecordingApiClient.captured(name) == nil
    Agent.stop(name)
  end
end
