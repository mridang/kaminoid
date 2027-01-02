defmodule PetstoreClient.ReadmeTest do
  use ExUnit.Case, async: true

  test "the README has a Testing your code section that names the interfaces and shows a fake" do
    readme = File.read!("README.md")
    [_, rest] = String.split(readme, "### Testing your code", parts: 2)
    [section | _] = String.split(rest, "\n### ", parts: 2)

    assert section =~ "PetstoreClient.Api.AdoptionsApiBehaviour"
    assert section =~ "PetstoreClient.ClientBehaviour"
    assert section =~ "@behaviour"
  end

  test "the README names the environment variable of every credential" do
    readme = File.read!("README.md")

    assert readme =~ "`SWAGGER_PETSTORE_OPEN_API_3_0_ADMIN_BASIC_USERNAME`"
    assert readme =~ "`SWAGGER_PETSTORE_OPEN_API_3_0_ADMIN_BASIC_PASSWORD`"
    assert readme =~ "`SWAGGER_PETSTORE_OPEN_API_3_0_ADOPTION_AUTH_CLIENT_ID`"
    assert readme =~ "`SWAGGER_PETSTORE_OPEN_API_3_0_ADOPTION_AUTH_CLIENT_SECRET`"
    assert readme =~ "`SWAGGER_PETSTORE_OPEN_API_3_0_ADOPTION_AUTH_REDIRECT_URI`"
    assert readme =~ "`SWAGGER_PETSTORE_OPEN_API_3_0_ADOPTION_CLIENT_AUTH_CLIENT_ID`"
    assert readme =~ "`SWAGGER_PETSTORE_OPEN_API_3_0_ADOPTION_CLIENT_AUTH_CLIENT_SECRET`"
    assert readme =~ "`SWAGGER_PETSTORE_OPEN_API_3_0_API_KEY_HEADER_API_KEY`"
    assert readme =~ "`SWAGGER_PETSTORE_OPEN_API_3_0_API_KEY_QUERY_API_KEY`"
    assert readme =~ "`SWAGGER_PETSTORE_OPEN_API_3_0_API_KEY_API_KEY`"
    assert readme =~ "`SWAGGER_PETSTORE_OPEN_API_3_0_ARCHIVE_DIGEST_USERNAME`"
    assert readme =~ "`SWAGGER_PETSTORE_OPEN_API_3_0_ARCHIVE_DIGEST_PASSWORD`"
    assert readme =~ "`SWAGGER_PETSTORE_OPEN_API_3_0_BROWSER_AUTH_CLIENT_ID`"
    assert readme =~ "`SWAGGER_PETSTORE_OPEN_API_3_0_DEVICE_AUTH_CLIENT_ID`"
    assert readme =~ "`SWAGGER_PETSTORE_OPEN_API_3_0_INTERNAL_API_KEY_API_KEY`"
    assert readme =~ "`SWAGGER_PETSTORE_OPEN_API_3_0_LEGACY_AUTH_CLIENT_ID`"
    assert readme =~ "`SWAGGER_PETSTORE_OPEN_API_3_0_LEGACY_AUTH_CLIENT_SECRET`"
    assert readme =~ "`SWAGGER_PETSTORE_OPEN_API_3_0_LEGACY_AUTH_USERNAME`"
    assert readme =~ "`SWAGGER_PETSTORE_OPEN_API_3_0_LEGACY_AUTH_PASSWORD`"
    assert readme =~ "`SWAGGER_PETSTORE_OPEN_API_3_0_MACHINE_AUTH_CLIENT_ID`"
    assert readme =~ "`SWAGGER_PETSTORE_OPEN_API_3_0_MACHINE_AUTH_CLIENT_SECRET`"
    assert readme =~ "`SWAGGER_PETSTORE_OPEN_API_3_0_PARTNER_AUTH_CLIENT_ID`"
    assert readme =~ "`SWAGGER_PETSTORE_OPEN_API_3_0_PARTNER_AUTH_CLIENT_SECRET`"
    assert readme =~ "`SWAGGER_PETSTORE_OPEN_API_3_0_PET_STORE_BASIC_USERNAME`"
    assert readme =~ "`SWAGGER_PETSTORE_OPEN_API_3_0_PET_STORE_BASIC_PASSWORD`"
    assert readme =~ "`SWAGGER_PETSTORE_OPEN_API_3_0_PET_STORE_BEARER_TOKEN`"
    assert readme =~ "`SWAGGER_PETSTORE_OPEN_API_3_0_PKCE_AUTH_CLIENT_ID`"
    assert readme =~ "`SWAGGER_PETSTORE_OPEN_API_3_0_PKCE_AUTH_CLIENT_SECRET`"
    assert readme =~ "`SWAGGER_PETSTORE_OPEN_API_3_0_PKCE_AUTH_REDIRECT_URI`"
    assert readme =~ "`SWAGGER_PETSTORE_OPEN_API_3_0_SERVICE_TOKEN_TOKEN`"
    assert readme =~ "`SWAGGER_PETSTORE_OPEN_API_3_0_SESSION_COOKIE_API_KEY`"
    assert readme =~ "`SWAGGER_PETSTORE_OPEN_API_3_0_SSO_AUTH_CLIENT_ID`"
    assert readme =~ "`SWAGGER_PETSTORE_OPEN_API_3_0_SSO_AUTH_CLIENT_SECRET`"
    assert readme =~ "`SWAGGER_PETSTORE_OPEN_API_3_0_SSO_AUTH_REDIRECT_URI`"
    assert readme =~ "`SWAGGER_PETSTORE_OPEN_API_3_0_USER_AUTH_CLIENT_ID`"
    assert readme =~ "`SWAGGER_PETSTORE_OPEN_API_3_0_USER_AUTH_CLIENT_SECRET`"
    assert readme =~ "`SWAGGER_PETSTORE_OPEN_API_3_0_USER_AUTH_REDIRECT_URI`"
  end

  test "the README carries an API information section with the spec metadata" do
    assert File.read!("README.md") =~ "\n## API information\n"

    for name <- ["`offset`", "`page`", "`has_more`", "`next_url`"] do
      assert File.read!("README.md") =~ name
    end
  end

  test "the Makefile has the target names that every SDK shares" do
    makefile = File.read!("Makefile")

    for target <- ~w(install build test lint format analyze docs clean) do
      assert makefile =~ "\n#{target}:"
    end
  end

  test "the README names the builder setter that rejects a SOCKS proxy" do
    readme = File.read!("README.md")

    assert readme =~ "The `proxy:` option of `TransportOptions.new/1` accepts only"
    refute readme =~ "TransportOptions.proxy()"
  end

  test "the skills guide types multipart file parameters as the body source" do
    assert File.read!("SKILLS.md") =~
             "Multipart file parameters are typed as `BodySource`"
  end

  test "the skills guide documents the retries in its configuration section" do
    skills = File.read!("SKILLS.md")
    [_, configuration] = String.split(skills, "\n## Configuration\n", parts: 2)
    [configuration | _] = String.split(configuration, "\n## ", parts: 2)
    [_, retries] = String.split(configuration, "\n### Retries\n", parts: 2)
    [retries | _] = String.split(retries, "\n### ", parts: 2)

    assert retries =~ "`max_retries`"
    assert retries =~ "`Retry-After`"

    for name <- ["`offset`", "`page`", "`has_more`", "`next_url`"] do
      assert skills =~ name
    end
  end

  # Every fence of a markdown file whose info string starts with the word elixir, as the
  # info string and the body; the bodies of other fences are skipped.
  defp elixir_fences(text) do
    ~r/^```(elixir(?: [^\n]*)?)\n(.*?)^```/ms
    |> Regex.scan(text)
    |> Enum.map(fn [_, info, body] -> {info, body} end)
  end

  test "a generated SDK ships a quickstart example that builds a client and calls one operation" do
    quickstart = File.read!("examples/quickstart.ex")

    assert quickstart =~ "PetstoreClient.Client.with_token(host, token)"
    assert quickstart =~ "PetstoreClient.Api.DocumentsApi.search_documents(client.documents)"
    assert quickstart =~ "PetstoreClient.Client.close(client)"
  end

  test "the quickstart reads the host and token from the environment and holds no literal credential" do
    quickstart = File.read!("examples/quickstart.ex")
    readme = File.read!("README.md")

    for name <- ["SWAGGER_PETSTORE_OPEN_API_3_0_BASE_URL", "SWAGGER_PETSTORE_OPEN_API_3_0_TOKEN"] do
      assert quickstart =~ "System.fetch_env!(\"#{name}\")"
      assert readme =~ name
    end

    refute quickstart =~ "your-token"
  end

  test "the README usage fence and the quickstart hold the same statements line for line" do
    quickstart = File.read!("examples/quickstart.ex")
    [_, rest] = String.split(File.read!("README.md"), "\n## Usage\n", parts: 2)
    [section | _] = String.split(rest, "\n## ", parts: 2)
    fences = elixir_fences(section)
    assert fences != [], "expected an elixir fence in the Usage section"
    [{_, body} | _] = fences

    lines =
      body
      |> String.split("\n")
      |> Enum.map(&String.trim/1)
      |> Enum.reject(&(&1 == "" or String.starts_with?(&1, "import ")))

    assert lines != [], "expected an elixir fence with statements in the Usage section"

    Enum.reduce(lines, 0, fn line, position ->
      case :binary.match(quickstart, line, scope: {position, byte_size(quickstart) - position}) do
        {found, length} -> found + length
        :nomatch -> flunk("expected the quickstart to hold, in order: #{line}")
      end
    end)
  end

  test "every fence in the README and SKILLS tagged with the SDK language declares its kind" do
    for name <- ["README.md", "SKILLS.md"], {info, _} <- elixir_fences(File.read!(name)) do
      assert info in ["elixir file", "elixir statements"], "#{name}: #{info}"
    end
  end

  test "no fence tagged with the SDK language holds a placeholder line" do
    for name <- ["README.md", "SKILLS.md"],
        {_, body} <- elixir_fences(File.read!(name)),
        line <- String.split(body, "\n") do
      trimmed = String.trim(line)

      refute trimmed in ["...", "# ..."], "#{name}: #{line}"

      refute String.starts_with?(trimmed, "<") and String.ends_with?(trimmed, ">"),
             "#{name}: #{line}"

      refute line =~ "(...)", "#{name}: #{line}"
      refute line =~ "someApi" or line =~ "SomeOperation", "#{name}: #{line}"
      refute line =~ ~r/(?<!\()%[\w.]*Models\.\w+\{\}(?! =)/, "#{name}: #{line}"
    end
  end

  test "the SDK makefile has an examples target that builds every file under examples" do
    makefile = File.read!("Makefile")

    assert makefile =~ "\nexamples: install\n"
    assert makefile =~ "\nexamples-run: examples\n"
    assert makefile =~ "elixirc --warnings-as-errors"
  end

  test "the reference has every operation and a call of each one that is not deprecated" do
    operations = Regex.scan(~r/^\| `\w+` \| `[A-Z]+ /m, File.read!("README.md"))
    [_ | sections] = String.split(File.read!("REFERENCE.md"), "\n### ")

    assert length(sections) == length(operations)

    for section <- sections do
      assert String.contains?(section, "\n```elixir file\n") !=
               String.contains?(section, "\nDeprecated: ")
    end
  end

  describe "shared readme and manifest facts" do
    test "the readme describes the supported features before its not supported section" do
      readme = File.read!("README.md")
      {not_supported, _} = :binary.match(readme, "\n## Not supported\n")

      for heading <- [
            "### Custom HTTP client",
            "### Raw responses",
            "### Cancellation",
            "### Closing the client"
          ] do
        {position, _} = :binary.match(readme, heading)
        assert position < not_supported
      end
    end

    test "the readme lists xml bodies link objects and mutual tls as not supported" do
      [_, section] = String.split(File.read!("README.md"), "\n## Not supported\n", parts: 2)

      for heading <- ["### XML bodies", "### Link Objects", "### Mutual TLS"] do
        assert section =~ heading
      end
    end

    test "the install command in the skills guide uses the manifest package name" do
      assert File.read!("SKILLS.md") =~ ~s({:petstore_client, "~> )
    end

    test "the makefile test target also runs the hand written spec directory" do
      assert File.dir?("test/spec")
      assert PetstoreClient.MixProject.project()[:test_paths] in [nil, ["test"]]

      test_lines =
        for line <- String.split(File.read!("Makefile"), "\n"), line =~ "mix test", do: line

      assert test_lines == ["\tmix test"]
    end

    test "the makefile carries a dependency audit target" do
      makefile = File.read!("Makefile")

      assert makefile =~ ~r/^audit:/m
      assert makefile =~ "mix hex.audit"
    end

    test "the project link is declared in the package metadata and the readme" do
      links = PetstoreClient.MixProject.project()[:package][:links]

      readme = File.read!("README.md")

      assert is_binary(links["Repository"])
      assert readme =~ links["Repository"]

      # The manifest and the readme name the same link, or neither has one when the generator was given none.
      for {key, label} <- [
            {"Homepage", "Homepage"},
            {"Documentation", "Documentation"},
            {"Issues", "Issue tracker"}
          ] do
        listed = Regex.run(~r/^- #{label}: <(\S+)>$/m, readme, capture: :all_but_first)

        assert List.wrap(listed) == List.wrap(links[key])
      end
    end

    test "the readme and the skills guide use the manifest package name" do
      app = Atom.to_string(PetstoreClient.MixProject.project()[:app])

      assert File.read!("README.md") =~ "{:#{app}, "
      assert File.read!("README.md") =~ "- Name: `#{app}`"
      assert File.read!("SKILLS.md") =~ "{:#{app}, "
    end

    test "the readme carries its sections in the shared order" do
      readme = File.read!("README.md")

      positions =
        for heading <- [
              "## API information",
              "## Requirements",
              "## Installation",
              "## Usage",
              "## Development",
              "## Platform notes",
              "## Caveats",
              "## Not supported"
            ] do
          {position, _length} = :binary.match(readme, heading)
          position
        end

      assert positions == Enum.sort(positions)
    end

    test "the readme names the authors" do
      authors = Enum.join(PetstoreClient.MixProject.project()[:package][:maintainers], ", ")

      assert File.read!("README.md") =~ "Authors: #{authors}"
    end

    test "the readme names the versioning policy the package follows" do
      readme = File.read!("README.md")

      assert readme =~ "### Versioning"
      assert readme =~ "The package follows semantic versioning"
    end

    test "the readme and the skills guide describe a graceful close" do
      for name <- ["README.md", "SKILLS.md"] do
        assert File.read!(name) =~ "PetstoreClient.Client.close(client)"
        assert File.read!(name) =~ "closing it twice does nothing more"
      end
    end

    test "generated documentation text carries no escaped characters" do
      for name <- ["README.md", "SKILLS.md", "REFERENCE.md"] do
        text = File.read!(name)

        for entity <- ["&quot;", "&amp;", "&lt;", "&gt;", "&#"] do
          refute text =~ entity, "#{name} carries the escaped text #{entity}"
        end
      end

      sources = Path.wildcard("lib/**/*.ex")
      assert sources != []

      entity = ~r/&(?:[A-Za-z]+|#[0-9]+|#[xX][0-9A-Fa-f]+);/

      offenders =
        for source <- sources,
            line <- String.split(File.read!(source), "\n"),
            line =~ entity,
            do: "#{source}: #{String.trim(line)}"

      assert offenders == []
    end

    test "the skills guide names the authenticator seam of the language" do
      assert File.read!("SKILLS.md") =~ "The `Authenticator` behaviour is the seam"
    end

    test "the skills models sample builds or copies a valid model" do
      [_, from_models] = String.split(File.read!("SKILLS.md"), "\n## Models\n", parts: 2)
      [models | _] = String.split(from_models, "\n## ", parts: 2)

      assert models =~ "%{model | error: model.error}"
    end
  end

  defp error_handling_fence(name \\ "SKILLS.md", heading \\ "## Error Handling") do
    [level | _] = String.split(heading, " ", parts: 2)
    [_, rest] = String.split(File.read!(name), "\n#{heading}\n", parts: 2)
    [section | _] = String.split(rest, "\n#{level} ", parts: 2)
    [_, body] = Regex.run(~r/^```elixir file\n(.*?)^```/ms, section)
    body
  end

  defp configuration_headings do
    [_, rest] = String.split(File.read!("SKILLS.md"), "\n## Configuration\n", parts: 2)
    [section | _] = String.split(rest, "\n## ", parts: 2)
    ~r/^### (.+)$/m |> Regex.scan(section) |> Enum.map(fn [_, heading] -> heading end)
  end

  test "the skills configuration has the shared subsections in the shared order" do
    transport = [
      "Custom Transport Options",
      "Retries",
      "Streaming",
      "Pagination",
      "Custom HTTP client",
      "Cancellation"
    ]

    assert Enum.filter(configuration_headings(), &(&1 in transport)) == transport

    assert configuration_headings() == [
             "Custom Transport Options",
             "Retries",
             "Streaming",
             "Pagination",
             "Custom HTTP client",
             "Cancellation",
             "Per-call options",
             "Undocumented fields and endpoints",
             "Request controls",
             "Raw responses, timeouts and the request id",
             "Cookie parameters",
             "Closing the client",
             "Response compression, logging and versioning",
             "Hooks and telemetry"
           ]
  end

  test "the error handling example defines a function taking the client and the operation." do
    example = error_handling_fence()

    assert example =~ "def create_adoption_or_report(client, adoption"
    assert example =~ "PetstoreClient.Api.AdoptionsApi.create_adoption(client.adoptions, adoption"
  end

  test "the error handling example has five arms and ends with the root error" do
    examples = [error_handling_fence(), error_handling_fence("README.md", "### Errors")]

    for example <- examples do
      labels = ["Not found: ", "Client error ", "Server error: ", "API error", "SDK error: "]

      for label <- labels do
        assert length(String.split(example, label)) == 2, "#{label} occurs exactly once"
      end

      positions = Enum.map(labels, fn label -> elem(:binary.match(example, label), 0) end)
      assert positions == Enum.sort(positions)

      for old_arm <- ["SerializationException", "OAuth2ServerException", "OAuth2TokenException"] do
        refute example =~ old_arm
      end

      arms =
        Regex.scan(~r/^      (\{:(?:ok|error),[^\n]*) ->$/m, example)
        |> Enum.map(fn [_, arm] -> arm end)

      assert length(arms) == 3
      assert List.last(arms) == "{:error, e}"

      cond_arms =
        Regex.scan(~r/^          ([\w.]+\?\(e\)|true) ->$/m, example)
        |> Enum.map(fn [_, arm] -> arm end)

      assert cond_arms == [
               "PetstoreClient.Errors.ClientException.client_error?(e)",
               "PetstoreClient.Errors.ServerException.server_error?(e)",
               "PetstoreClient.Errors.ApiException.api_error?(e)",
               "PetstoreClient.Errors.OpenAPIException.open_api_error?(e)",
               "true"
             ]

      assert example =~ "PetstoreClient.Errors.OpenAPIException.open_api_error?(e)"

      # What is no SDK error goes on to the caller and has no arm that prints it.
      assert example =~ ~r/true ->\s+raise e$/m
      refute example =~ ~s("Error: )
    end
  end

  test "the error handling example leaves no undefined variable." do
    source =
      String.replace(
        error_handling_fence(),
        "defmodule ErrorHandling do",
        "defmodule PetstoreClient.ReadmeTest.CompiledErrorHandling do"
      )

    {modules, diagnostics} = Code.with_diagnostics(fn -> Code.compile_string(source) end)

    assert [{PetstoreClient.ReadmeTest.CompiledErrorHandling, _bytecode}] = modules
    assert diagnostics == []
  end

  test "the error handling example parses as written." do
    assert {:ok, {:defmodule, _meta, [_name, [do: _body]]}} =
             Code.string_to_quoted(error_handling_fence())
  end

  test "the error handling example passes real arguments" do
    example = error_handling_fence()

    assert example =~ ~r/create_adoption\(client\.adoptions, adoption, options\)/
    refute example =~ ~r/create_adoption\([^)]*(\.\.\.|\/\*|<)/
  end

  test "the skills guide says how to cancel a call" do
    [_, rest] = String.split(File.read!("SKILLS.md"), "### Cancellation", parts: 2)
    [section | _] = String.split(rest, "\n### ", parts: 2)
    flat = section |> String.split() |> Enum.join(" ")

    assert flat =~ "`:cancellation_token` option"
    assert flat =~ ".Errors.CancelledException{}}`"
    assert section =~ "cancellation_token: token"
  end

  test "the cancellation section of the readme says how to cancel one call" do
    readme = File.read!("README.md")

    assert readme =~ "search_documents(api, nil, cancellation_token: token)"

    for name <- ["README.md", "SKILLS.md"] do
      refute File.read!(name) =~ ~r/Configuration\.new\([^)]*cancellation_token/
      refute File.read!(name) =~ ~r/Client\.\w+\([^)]*cancellation_token/
    end
  end

  test "the readme cancellation section documents the client wide cancel as well as the per call cancel" do
    [_, rest] = String.split(File.read!("README.md"), "### Cancellation", parts: 2)
    [section | _] = String.split(rest, "\n### ", parts: 2)
    flat = section |> String.split() |> Enum.join(" ")

    assert flat =~ "Every operation takes a `:cancellation_token` option"
    assert flat =~ "`TransportOptions.new(cancellation_token: token)`"
    assert flat =~ "sets a client-level token"

    assert flat =~
             "the client-level and the per-call tokens are merged, so either one cancels the call"
  end

  test "the readme cancellation section names what cancels a call and the error it throws" do
    [_, rest] = String.split(File.read!("README.md"), "### Cancellation", parts: 2)
    [section | _] = String.split(rest, "\n### ", parts: 2)
    flat = section |> String.split() |> Enum.join(" ")

    assert flat =~ "`CancellationToken.cancel/1` shuts down the request in flight"
    assert flat =~ ".Errors.CancelledException{}}`"
  end

  test "the generated docs show how to stub the transport in tests" do
    readme = File.read!("README.md")
    [_, rest] = String.split(readme, "### Custom HTTP client", parts: 2)
    [section | _] = String.split(rest, "\n### ", parts: 2)

    assert section =~ "`:adapter`"
    assert section =~ "TransportOptions.new(req_options: [...])"
  end

  test "the README lint note names only the linters the config runs" do
    [_, rest] = String.split(File.read!("README.md"), "\n### Format and lint\n", parts: 2)
    [section | _] = String.split(rest, "\n### ", parts: 2)

    assert ~r/^mix (\w+)/m |> Regex.scan(section, capture: :all_but_first) |> List.flatten() == [
             "format",
             "credo",
             "dialyzer"
           ]

    dependencies = Enum.map(PetstoreClient.MixProject.project()[:deps], &elem(&1, 0))
    assert :credo in dependencies
    assert :dialyxir in dependencies
  end

  test "the README lint command checks the generated sources" do
    assert File.read!("README.md") =~ "\nmix credo --strict\n"

    {%{configs: [%{files: files}]}, _binding} = Code.eval_file(".credo.exs")
    assert "lib/" in files.included
    refute Enum.any?(files.excluded, &Regex.match?(&1, "lib/client.ex"))
  end

  test "the generated readme documents schema constraints and cancellation" do
    readme = File.read!("README.md")

    assert readme =~ "### Schema constraints"
    assert readme =~ "validated by the server"
    assert readme =~ "### Cancellation"
    assert readme =~ "PetstoreClient.CancellationToken"
  end

  test "the readme lists the unsupported features by heading" do
    [_, section] = String.split(File.read!("README.md"), "\n## Not supported\n", parts: 2)
    headings = ~r/^### (.+)$/m |> Regex.scan(section) |> Enum.map(fn [_, heading] -> heading end)

    for heading <- [
          "Webhooks and callbacks",
          "XML bodies and `nodeType`",
          "Link Objects",
          "Mutual TLS security schemes",
          "Conditional-required validation (`dependentRequired` / `dependentSchemas`)",
          "SOCKS proxies",
          "`LICENSE` file is not auto-emitted"
        ] do
      assert heading in headings, heading
    end
  end

  test "the generated readme opens with an installation and a usage section" do
    headings =
      ~r/^## (.+)$/m
      |> Regex.scan(File.read!("README.md"))
      |> Enum.map(fn [_, heading] -> heading end)

    assert Enum.take(headings, 4) == ["API information", "Requirements", "Installation", "Usage"]
  end

  test "the generated usage notes import only from the published package" do
    for name <- ["README.md", "SKILLS.md"],
        [_, body] <- Regex.scan(~r/^```elixir[^\n]*\n(.*?)^```/ms, File.read!(name)),
        [_, _directive, target] <-
          Regex.scan(~r/^\s*(alias|import|require|use) +([A-Za-z_][\w.]*)/m, body) do
      assert String.starts_with?(target, "PetstoreClient."), "#{name} imports #{target}"
    end

    assert File.read!("README.md") =~ "PetstoreClient.Client.with_token(host, token)"
  end

  test "the readme documents per call options error request context and design notes" do
    readme = File.read!("README.md")

    for text <- [
          "### Per-call options",
          "### Errors",
          "`request_method`",
          "`request_path`",
          "## Caveats",
          "## Platform notes"
        ] do
      assert readme =~ text
    end
  end

  test "the readme and the skills guide name the credential of each security scheme" do
    for name <- ["README.md", "SKILLS.md"] do
      assert File.read!(name) =~ "`pet_store_bearer`"
      assert File.read!(name) =~ "`api_key_header`"
    end

    [_, rest] =
      String.split(File.read!("README.md"), "### Credentials per security scheme", parts: 2)

    [section | _] = String.split(rest, "\n### ", parts: 2)

    assert File.read!("README.md") =~ "`SWAGGER_PETSTORE_OPEN_API_3_0_ADMIN_BASIC_USERNAME`"
    assert File.read!("README.md") =~ "`SWAGGER_PETSTORE_OPEN_API_3_0_ADMIN_BASIC_PASSWORD`"
    assert File.read!("README.md") =~ "`SWAGGER_PETSTORE_OPEN_API_3_0_ADOPTION_AUTH_CLIENT_ID`"

    assert File.read!("README.md") =~
             "`SWAGGER_PETSTORE_OPEN_API_3_0_ADOPTION_AUTH_CLIENT_SECRET`"

    assert File.read!("README.md") =~ "`SWAGGER_PETSTORE_OPEN_API_3_0_ADOPTION_AUTH_REDIRECT_URI`"

    assert File.read!("README.md") =~
             "`SWAGGER_PETSTORE_OPEN_API_3_0_ADOPTION_CLIENT_AUTH_CLIENT_ID`"

    assert File.read!("README.md") =~
             "`SWAGGER_PETSTORE_OPEN_API_3_0_ADOPTION_CLIENT_AUTH_CLIENT_SECRET`"

    assert File.read!("README.md") =~ "`SWAGGER_PETSTORE_OPEN_API_3_0_API_KEY_HEADER_API_KEY`"
    assert File.read!("README.md") =~ "`SWAGGER_PETSTORE_OPEN_API_3_0_API_KEY_QUERY_API_KEY`"
    assert File.read!("README.md") =~ "`SWAGGER_PETSTORE_OPEN_API_3_0_API_KEY_API_KEY`"
    assert File.read!("README.md") =~ "`SWAGGER_PETSTORE_OPEN_API_3_0_ARCHIVE_DIGEST_USERNAME`"
    assert File.read!("README.md") =~ "`SWAGGER_PETSTORE_OPEN_API_3_0_ARCHIVE_DIGEST_PASSWORD`"
    assert File.read!("README.md") =~ "`SWAGGER_PETSTORE_OPEN_API_3_0_BROWSER_AUTH_CLIENT_ID`"
    assert File.read!("README.md") =~ "`SWAGGER_PETSTORE_OPEN_API_3_0_DEVICE_AUTH_CLIENT_ID`"
    assert File.read!("README.md") =~ "`SWAGGER_PETSTORE_OPEN_API_3_0_INTERNAL_API_KEY_API_KEY`"
    assert File.read!("README.md") =~ "`SWAGGER_PETSTORE_OPEN_API_3_0_LEGACY_AUTH_CLIENT_ID`"
    assert File.read!("README.md") =~ "`SWAGGER_PETSTORE_OPEN_API_3_0_LEGACY_AUTH_CLIENT_SECRET`"
    assert File.read!("README.md") =~ "`SWAGGER_PETSTORE_OPEN_API_3_0_LEGACY_AUTH_USERNAME`"
    assert File.read!("README.md") =~ "`SWAGGER_PETSTORE_OPEN_API_3_0_LEGACY_AUTH_PASSWORD`"
    assert File.read!("README.md") =~ "`SWAGGER_PETSTORE_OPEN_API_3_0_MACHINE_AUTH_CLIENT_ID`"
    assert File.read!("README.md") =~ "`SWAGGER_PETSTORE_OPEN_API_3_0_MACHINE_AUTH_CLIENT_SECRET`"
    assert File.read!("README.md") =~ "`SWAGGER_PETSTORE_OPEN_API_3_0_PARTNER_AUTH_CLIENT_ID`"
    assert File.read!("README.md") =~ "`SWAGGER_PETSTORE_OPEN_API_3_0_PARTNER_AUTH_CLIENT_SECRET`"
    assert File.read!("README.md") =~ "`SWAGGER_PETSTORE_OPEN_API_3_0_PET_STORE_BASIC_USERNAME`"
    assert File.read!("README.md") =~ "`SWAGGER_PETSTORE_OPEN_API_3_0_PET_STORE_BASIC_PASSWORD`"
    assert File.read!("README.md") =~ "`SWAGGER_PETSTORE_OPEN_API_3_0_PET_STORE_BEARER_TOKEN`"
    assert File.read!("README.md") =~ "`SWAGGER_PETSTORE_OPEN_API_3_0_PKCE_AUTH_CLIENT_ID`"
    assert File.read!("README.md") =~ "`SWAGGER_PETSTORE_OPEN_API_3_0_PKCE_AUTH_CLIENT_SECRET`"
    assert File.read!("README.md") =~ "`SWAGGER_PETSTORE_OPEN_API_3_0_PKCE_AUTH_REDIRECT_URI`"
    assert File.read!("README.md") =~ "`SWAGGER_PETSTORE_OPEN_API_3_0_SERVICE_TOKEN_TOKEN`"
    assert File.read!("README.md") =~ "`SWAGGER_PETSTORE_OPEN_API_3_0_SESSION_COOKIE_API_KEY`"
    assert File.read!("README.md") =~ "`SWAGGER_PETSTORE_OPEN_API_3_0_SSO_AUTH_CLIENT_ID`"
    assert File.read!("README.md") =~ "`SWAGGER_PETSTORE_OPEN_API_3_0_SSO_AUTH_CLIENT_SECRET`"
    assert File.read!("README.md") =~ "`SWAGGER_PETSTORE_OPEN_API_3_0_SSO_AUTH_REDIRECT_URI`"
    assert File.read!("README.md") =~ "`SWAGGER_PETSTORE_OPEN_API_3_0_USER_AUTH_CLIENT_ID`"
    assert File.read!("README.md") =~ "`SWAGGER_PETSTORE_OPEN_API_3_0_USER_AUTH_CLIENT_SECRET`"
    assert File.read!("README.md") =~ "`SWAGGER_PETSTORE_OPEN_API_3_0_USER_AUTH_REDIRECT_URI`"

    for key <- [
          "pet_store_basic",
          "admin_basic",
          "archive_digest",
          "pet_store_bearer",
          "service_token",
          "api_key_header"
        ] do
      assert section =~ "`#{key}`"
    end
  end

  test "the readme documents the retry option and does not say requests are never retried" do
    readme = File.read!("README.md")

    assert readme =~ "### Automatic retries"
    assert readme =~ "`should_retry` in the per-call options"
    assert readme =~ "up to `max_retries` times"
    refute readme =~ ~r/never retried requests|requests are never retried/i
  end

  test "the readme says every operation takes an options object" do
    assert File.read!("README.md") =~ "Every operation takes an optional options struct"
  end

  test "the readme schema constraints section states the order of a unique items array" do
    [_, rest] = String.split(File.read!("README.md"), "### Schema constraints", parts: 2)
    [section | _] = String.split(rest, "\n## ", parts: 2)

    assert section =~ "A `uniqueItems` array is held in a `MapSet` and written in a defined order"
    assert section =~ "strings in code point order and\nnumbers in numeric order"
  end

  test "the skills guide documents the credential of each security scheme" do
    skills = File.read!("SKILLS.md")
    [_, rest] = String.split(skills, "### Credentials from the environment", parts: 2)
    [section | _] = String.split(rest, "\n## ", parts: 2)

    for scheme <- [
          "adminBasic",
          "adoptionAuth",
          "apiKeyHeader",
          "apiKeyQuery",
          "api_key",
          "archiveDigest",
          "browserAuth",
          "deviceAuth"
        ] do
      assert section =~ ~r/^\| `#{scheme}` \| `\w+` \|/m, scheme
    end
  end

  test "the skill documents the environment variable of every credential." do
    skills = File.read!("SKILLS.md")

    assert skills =~ "| `SWAGGER_PETSTORE_OPEN_API_3_0_ADMIN_BASIC_USERNAME` |"
    assert skills =~ "| `SWAGGER_PETSTORE_OPEN_API_3_0_ADMIN_BASIC_PASSWORD` |"
    assert skills =~ "| `SWAGGER_PETSTORE_OPEN_API_3_0_ADOPTION_AUTH_CLIENT_ID` |"
    assert skills =~ "| `SWAGGER_PETSTORE_OPEN_API_3_0_ADOPTION_AUTH_CLIENT_SECRET` |"
    assert skills =~ "| `SWAGGER_PETSTORE_OPEN_API_3_0_ADOPTION_AUTH_REDIRECT_URI` |"
    assert skills =~ "| `SWAGGER_PETSTORE_OPEN_API_3_0_ADOPTION_CLIENT_AUTH_CLIENT_ID` |"
    assert skills =~ "| `SWAGGER_PETSTORE_OPEN_API_3_0_ADOPTION_CLIENT_AUTH_CLIENT_SECRET` |"
    assert skills =~ "| `SWAGGER_PETSTORE_OPEN_API_3_0_API_KEY_HEADER_API_KEY` |"
    assert skills =~ "| `SWAGGER_PETSTORE_OPEN_API_3_0_API_KEY_QUERY_API_KEY` |"
    assert skills =~ "| `SWAGGER_PETSTORE_OPEN_API_3_0_API_KEY_API_KEY` |"
    assert skills =~ "| `SWAGGER_PETSTORE_OPEN_API_3_0_ARCHIVE_DIGEST_USERNAME` |"
    assert skills =~ "| `SWAGGER_PETSTORE_OPEN_API_3_0_ARCHIVE_DIGEST_PASSWORD` |"
    assert skills =~ "| `SWAGGER_PETSTORE_OPEN_API_3_0_BROWSER_AUTH_CLIENT_ID` |"
    assert skills =~ "| `SWAGGER_PETSTORE_OPEN_API_3_0_DEVICE_AUTH_CLIENT_ID` |"
    assert skills =~ "| `SWAGGER_PETSTORE_OPEN_API_3_0_INTERNAL_API_KEY_API_KEY` |"
    assert skills =~ "| `SWAGGER_PETSTORE_OPEN_API_3_0_LEGACY_AUTH_CLIENT_ID` |"
    assert skills =~ "| `SWAGGER_PETSTORE_OPEN_API_3_0_LEGACY_AUTH_CLIENT_SECRET` |"
    assert skills =~ "| `SWAGGER_PETSTORE_OPEN_API_3_0_LEGACY_AUTH_USERNAME` |"
    assert skills =~ "| `SWAGGER_PETSTORE_OPEN_API_3_0_LEGACY_AUTH_PASSWORD` |"
    assert skills =~ "| `SWAGGER_PETSTORE_OPEN_API_3_0_MACHINE_AUTH_CLIENT_ID` |"
    assert skills =~ "| `SWAGGER_PETSTORE_OPEN_API_3_0_MACHINE_AUTH_CLIENT_SECRET` |"
    assert skills =~ "| `SWAGGER_PETSTORE_OPEN_API_3_0_PARTNER_AUTH_CLIENT_ID` |"
    assert skills =~ "| `SWAGGER_PETSTORE_OPEN_API_3_0_PARTNER_AUTH_CLIENT_SECRET` |"
    assert skills =~ "| `SWAGGER_PETSTORE_OPEN_API_3_0_PET_STORE_BASIC_USERNAME` |"
    assert skills =~ "| `SWAGGER_PETSTORE_OPEN_API_3_0_PET_STORE_BASIC_PASSWORD` |"
    assert skills =~ "| `SWAGGER_PETSTORE_OPEN_API_3_0_PET_STORE_BEARER_TOKEN` |"
    assert skills =~ "| `SWAGGER_PETSTORE_OPEN_API_3_0_PKCE_AUTH_CLIENT_ID` |"
    assert skills =~ "| `SWAGGER_PETSTORE_OPEN_API_3_0_PKCE_AUTH_CLIENT_SECRET` |"
    assert skills =~ "| `SWAGGER_PETSTORE_OPEN_API_3_0_PKCE_AUTH_REDIRECT_URI` |"
    assert skills =~ "| `SWAGGER_PETSTORE_OPEN_API_3_0_SERVICE_TOKEN_TOKEN` |"
    assert skills =~ "| `SWAGGER_PETSTORE_OPEN_API_3_0_SESSION_COOKIE_API_KEY` |"
    assert skills =~ "| `SWAGGER_PETSTORE_OPEN_API_3_0_SSO_AUTH_CLIENT_ID` |"
    assert skills =~ "| `SWAGGER_PETSTORE_OPEN_API_3_0_SSO_AUTH_CLIENT_SECRET` |"
    assert skills =~ "| `SWAGGER_PETSTORE_OPEN_API_3_0_SSO_AUTH_REDIRECT_URI` |"
    assert skills =~ "| `SWAGGER_PETSTORE_OPEN_API_3_0_USER_AUTH_CLIENT_ID` |"
    assert skills =~ "| `SWAGGER_PETSTORE_OPEN_API_3_0_USER_AUTH_CLIENT_SECRET` |"
    assert skills =~ "| `SWAGGER_PETSTORE_OPEN_API_3_0_USER_AUTH_REDIRECT_URI` |"
  end

  test "the package manifest declares the metadata that the registry shows" do
    project = PetstoreClient.MixProject.project()
    package = project[:package]

    assert is_binary(project[:description]) and project[:description] != ""
    assert package[:licenses] == ["Apache-2.0"]
    assert package[:maintainers] != []
    assert package[:links]["Repository"] =~ ~r/\Ahttps?:\/\//
  end

  test "the readme lists the license in the package section" do
    [_, package] = String.split(File.read!("README.md"), "### Package", parts: 2)
    section = package |> String.split("\n##", parts: 2) |> hd()

    assert section =~ "- License: "
    assert section =~ "Apache-2.0"
  end

  test "the readme makes no claim about how other sdks behave" do
    readme = String.replace(File.read!("README.md"), ~r/\s+/, " ")

    refute readme =~ ~r/other (SDKs?|languages|clients)/i,
           "the README must not compare with other SDKs"

    refute readme =~ ~r/stainless/i, "the README must not name another generator"
  end

  test "the readme has sections for optional and nullable, unknown enum values, response headers and streaming" do
    readme = File.read!("README.md")
    [_, rest] = String.split(readme, "## Caveats", parts: 2)
    [caveats | _] = String.split(rest, "\n## ", parts: 2)

    assert caveats =~ "Building a struct never validates"
    assert caveats =~ "### Optional and nullable"
    assert caveats =~ "### Unknown enum values and discriminators"
    assert caveats =~ "### Response headers"
    assert readme =~ "\n### Streaming\n"
  end

  test "the readme caveats section covers decimal precision and optional and nullable" do
    readme = File.read!("README.md")
    assert readme =~ "\n## Caveats\n"
    assert readme =~ "### Decimal precision"
    assert readme =~ "### Optional and nullable"
  end

  test "the readme names the request context that errors carry" do
    assert File.read!("README.md") =~ "`request_method` and `request_path`"
  end

  test "the dependency audit section of the readme agrees with the makefile" do
    makefile = File.read!("Makefile")
    readme = File.read!("README.md")
    [_, rest] = String.split(readme, "\n### Dependency audit\n", parts: 2)
    [section | _] = String.split(rest, "\n### ", parts: 2)

    assert makefile =~ "\naudit:"
    assert makefile =~ "mix hex.audit"
    assert section =~ "mix hex.audit"
  end
end
