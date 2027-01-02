# frozen_string_literal: true

require 'test_helper'

# Guards the claims the README makes about the SDK's own API.
describe 'README' do
  def readme
    File.read(File.join(File.expand_path('..', File.dirname(__FILE__)), 'README.md'))
  end

  it 'the README names the builder setter that rejects a SOCKS proxy' do
    _(readme).must_include '`TransportOptions.builder.proxy(url)` accepts only `http://` and `https://` URLs.'
    _(readme).wont_include 'TransportOptions.proxy()'
  end

  it 'the README carries an API information section with the spec metadata' do
    _(readme).must_include "\n## API information\n"
    ['`offset`', '`page`', '`has_more`', '`next_url`'].each { |name| _(readme).must_include name }
  end

  it 'the makefile test target also runs the hand written spec directory' do
    makefile = root_file('Makefile')
    rakefile = root_file('Rakefile')
    _(makefile).must_include "\ntest: install\n\tbundle exec rake test\n"
    _(rakefile).must_include "t.libs << 'test' << 'spec'"
    _(rakefile).must_include 't.pattern = %w[test/**/*_test.rb spec/**/*_spec.rb]'
  end

  it 'the readme describes the supported features before its not supported section' do
    not_supported = readme.index('## Not supported')
    ['### Custom HTTP client', '### Raw responses', '### Cancellation', '### Closing the client'].each do |heading|
      _(readme.index(heading)).must_be :<, not_supported
    end
  end

  it 'the readme lists xml bodies link objects and mutual tls as not supported' do
    not_supported = readme.index('## Not supported')
    ['### XML bodies', '### Link Objects', '### Mutual TLS'].each do |heading|
      _(readme.index(heading)).must_be :>, not_supported
    end
  end

  it 'the Makefile has the target names that every SDK shares' do
    makefile = File.read(File.expand_path('../Makefile', __dir__.to_s))
    %w[install build test lint format analyze docs clean].each { |target| _(makefile).must_include "\n#{target}:" }
  end

  it 'the readme schema constraints section states the order of a unique items array' do
    _(readme).must_include '### Schema constraints'
    _(readme).must_include '`pattern`, `minLength`, `maxLength`, `minimum`, `maximum`,'
    _(readme).must_include 'A `uniqueItems` array is held in a `Set`'
  end

  it 'the readme makes no claim about how other sdks behave' do
    _(readme.downcase).wont_include 'other sdk'
    _(readme.downcase).wont_include 'other language'
  end

  it 'the readme lists the unsupported features by heading' do
    not_supported = readme.index('## Not supported')
    _(readme.index('### Webhooks and callbacks')).must_be :>, not_supported
    _(readme.index('### Link Objects')).must_be :>, not_supported
    ['### XML bodies and `nodeType`', '### Link Objects', '### Mutual TLS security schemes'].each do |heading|
      _(readme).must_include heading
    end
    _(readme.split.join(' ')).must_include 'strings in code point order and numbers in numeric order'
    _(readme).must_include '## Development'
  end

  it 'the readme documents the retry option and does not say requests are never retried' do
    _(readme).must_include '### Automatic retries'
    _(readme).must_include 'max_retries(n)'
    _(readme).wont_include 'never retries'
  end

  it 'the readme documents per call options error request context and design notes' do
    ['### Per-call options', '### Errors', '`request_path`', '### Response compression', '### Logging',
     '### Streaming', '### Versioning', '### Credentials', '### Optional and nullable',
     '### Unknown enum values and discriminators', '### Response headers', '`get_fields(name)`',
     '### Configuration and transport options'].each do |text|
      _(readme).must_include text
    end
  end

  it 'the README names the environment variable of every credential' do
    _(readme).must_include '| `adminBasic` | `USERNAME` | `SWAGGER_PETSTORE_OPEN_API_3_0_ADMIN_BASIC_USERNAME` |'
    _(readme).must_include '| `adminBasic` | `PASSWORD` | `SWAGGER_PETSTORE_OPEN_API_3_0_ADMIN_BASIC_PASSWORD` |'
    _(readme).must_include '| `adoptionAuth` | `CLIENT_ID` | `SWAGGER_PETSTORE_OPEN_API_3_0_ADOPTION_AUTH_CLIENT_ID` |'
    _(readme).must_include '| `adoptionAuth` | `CLIENT_SECRET` | `SWAGGER_PETSTORE_OPEN_API_3_0_ADOPTION_AUTH_CLIENT_SECRET` |'
    _(readme).must_include '| `adoptionAuth` | `REDIRECT_URI` | `SWAGGER_PETSTORE_OPEN_API_3_0_ADOPTION_AUTH_REDIRECT_URI` |'
    _(readme).must_include '| `adoptionClientAuth` | `CLIENT_ID` | `SWAGGER_PETSTORE_OPEN_API_3_0_ADOPTION_CLIENT_AUTH_CLIENT_ID` |'
    _(readme).must_include '| `adoptionClientAuth` | `CLIENT_SECRET` | `SWAGGER_PETSTORE_OPEN_API_3_0_ADOPTION_CLIENT_AUTH_CLIENT_SECRET` |'
    _(readme).must_include '| `apiKeyHeader` | `API_KEY` | `SWAGGER_PETSTORE_OPEN_API_3_0_API_KEY_HEADER_API_KEY` |'
    _(readme).must_include '| `apiKeyQuery` | `API_KEY` | `SWAGGER_PETSTORE_OPEN_API_3_0_API_KEY_QUERY_API_KEY` |'
    _(readme).must_include '| `api_key` | `API_KEY` | `SWAGGER_PETSTORE_OPEN_API_3_0_API_KEY_API_KEY` |'
    _(readme).must_include '| `archiveDigest` | `USERNAME` | `SWAGGER_PETSTORE_OPEN_API_3_0_ARCHIVE_DIGEST_USERNAME` |'
    _(readme).must_include '| `archiveDigest` | `PASSWORD` | `SWAGGER_PETSTORE_OPEN_API_3_0_ARCHIVE_DIGEST_PASSWORD` |'
    _(readme).must_include '| `browserAuth` | `CLIENT_ID` | `SWAGGER_PETSTORE_OPEN_API_3_0_BROWSER_AUTH_CLIENT_ID` |'
    _(readme).must_include '| `deviceAuth` | `CLIENT_ID` | `SWAGGER_PETSTORE_OPEN_API_3_0_DEVICE_AUTH_CLIENT_ID` |'
    _(readme).must_include '| `internalApiKey` | `API_KEY` | `SWAGGER_PETSTORE_OPEN_API_3_0_INTERNAL_API_KEY_API_KEY` |'
    _(readme).must_include '| `legacyAuth` | `CLIENT_ID` | `SWAGGER_PETSTORE_OPEN_API_3_0_LEGACY_AUTH_CLIENT_ID` |'
    _(readme).must_include '| `legacyAuth` | `CLIENT_SECRET` | `SWAGGER_PETSTORE_OPEN_API_3_0_LEGACY_AUTH_CLIENT_SECRET` |'
    _(readme).must_include '| `legacyAuth` | `USERNAME` | `SWAGGER_PETSTORE_OPEN_API_3_0_LEGACY_AUTH_USERNAME` |'
    _(readme).must_include '| `legacyAuth` | `PASSWORD` | `SWAGGER_PETSTORE_OPEN_API_3_0_LEGACY_AUTH_PASSWORD` |'
    _(readme).must_include '| `machineAuth` | `CLIENT_ID` | `SWAGGER_PETSTORE_OPEN_API_3_0_MACHINE_AUTH_CLIENT_ID` |'
    _(readme).must_include '| `machineAuth` | `CLIENT_SECRET` | `SWAGGER_PETSTORE_OPEN_API_3_0_MACHINE_AUTH_CLIENT_SECRET` |'
    _(readme).must_include '| `partnerAuth` | `CLIENT_ID` | `SWAGGER_PETSTORE_OPEN_API_3_0_PARTNER_AUTH_CLIENT_ID` |'
    _(readme).must_include '| `partnerAuth` | `CLIENT_SECRET` | `SWAGGER_PETSTORE_OPEN_API_3_0_PARTNER_AUTH_CLIENT_SECRET` |'
    _(readme).must_include '| `petStoreBasic` | `USERNAME` | `SWAGGER_PETSTORE_OPEN_API_3_0_PET_STORE_BASIC_USERNAME` |'
    _(readme).must_include '| `petStoreBasic` | `PASSWORD` | `SWAGGER_PETSTORE_OPEN_API_3_0_PET_STORE_BASIC_PASSWORD` |'
    _(readme).must_include '| `petStoreBearer` | `TOKEN` | `SWAGGER_PETSTORE_OPEN_API_3_0_PET_STORE_BEARER_TOKEN` |'
    _(readme).must_include '| `pkceAuth` | `CLIENT_ID` | `SWAGGER_PETSTORE_OPEN_API_3_0_PKCE_AUTH_CLIENT_ID` |'
    _(readme).must_include '| `pkceAuth` | `CLIENT_SECRET` | `SWAGGER_PETSTORE_OPEN_API_3_0_PKCE_AUTH_CLIENT_SECRET` |'
    _(readme).must_include '| `pkceAuth` | `REDIRECT_URI` | `SWAGGER_PETSTORE_OPEN_API_3_0_PKCE_AUTH_REDIRECT_URI` |'
    _(readme).must_include '| `serviceToken` | `TOKEN` | `SWAGGER_PETSTORE_OPEN_API_3_0_SERVICE_TOKEN_TOKEN` |'
    _(readme).must_include '| `sessionCookie` | `API_KEY` | `SWAGGER_PETSTORE_OPEN_API_3_0_SESSION_COOKIE_API_KEY` |'
    _(readme).must_include '| `ssoAuth` | `CLIENT_ID` | `SWAGGER_PETSTORE_OPEN_API_3_0_SSO_AUTH_CLIENT_ID` |'
    _(readme).must_include '| `ssoAuth` | `CLIENT_SECRET` | `SWAGGER_PETSTORE_OPEN_API_3_0_SSO_AUTH_CLIENT_SECRET` |'
    _(readme).must_include '| `ssoAuth` | `REDIRECT_URI` | `SWAGGER_PETSTORE_OPEN_API_3_0_SSO_AUTH_REDIRECT_URI` |'
    _(readme).must_include '| `userAuth` | `CLIENT_ID` | `SWAGGER_PETSTORE_OPEN_API_3_0_USER_AUTH_CLIENT_ID` |'
    _(readme).must_include '| `userAuth` | `CLIENT_SECRET` | `SWAGGER_PETSTORE_OPEN_API_3_0_USER_AUTH_CLIENT_SECRET` |'
    _(readme).must_include '| `userAuth` | `REDIRECT_URI` | `SWAGGER_PETSTORE_OPEN_API_3_0_USER_AUTH_REDIRECT_URI` |'
    _(readme).must_include 'an empty variable counts as unset'
    _(readme).must_include 'Every operation takes an optional Options object'
  end

  it 'the README has a Testing your code section that names the interfaces and shows a fake' do
    start = readme.index("\n### Testing your code\n")
    _(start).wont_be_nil
    finish = readme.index("\n### ", start.to_i + 4)
    section = readme[start.to_i...(finish || readme.length)].to_s
    _(section).must_include '_AdoptionsApiInterface'
    _(section).must_include '_PetstoreInterface'
  end

  def root_file(name)
    File.read(File.join(File.expand_path('..', File.dirname(__FILE__)), name))
  end

  def ruby_fences(text)
    text.scan(/^```(ruby[^\n]*)\n(.*?)^```/m)
  end

  def quickstart
    root_file('examples/quickstart.rb')
  end

  it 'a generated SDK ships a quickstart example that builds a client and calls one operation' do
    _(quickstart).must_include "require 'petstore_client'"
    _(quickstart).must_include 'Petstore::Client::Petstore.with_token(host, token)'
    _(quickstart).must_include 'client.documents.search_documents'
    _(quickstart).must_include 'client.close'
  end

  it 'the quickstart reads the host and token from the environment and holds no literal credential' do
    %w[SWAGGER_PETSTORE_OPEN_API_3_0_BASE_URL SWAGGER_PETSTORE_OPEN_API_3_0_TOKEN].each do |name|
      _(quickstart).must_include "ENV.fetch('#{name}')"
      _(readme).must_include name
    end
    _(quickstart).wont_include 'your-token'
  end

  it 'the README usage fence and the quickstart hold the same statements line for line' do
    usage = readme.split("\n## Usage\n", 2).last.to_s.split("\n## ", 2).first.to_s
    fence = ruby_fences(usage).first
    _(fence).wont_be_nil
    position = 0
    fence.last.each_line do |line|
      stripped = line.strip
      next if stripped.empty? || stripped.start_with?('require ')

      found = quickstart.index(stripped, position)
      _(found).wont_be_nil stripped
      position = found + stripped.length
    end
  end

  it 'every fence in the README and SKILLS tagged with the SDK language declares its kind' do
    %w[README.md SKILLS.md].each do |name|
      ruby_fences(root_file(name)).map(&:first).each do |info|
        _(['ruby file', 'ruby statements']).must_include info, name
      end
    end
  end

  it 'no fence tagged with the SDK language holds a placeholder line' do
    %w[README.md SKILLS.md].each do |name|
      ruby_fences(root_file(name)).map(&:last).each do |body|
        body.each_line do |line|
          stripped = line.strip
          _(['...', '# ...']).wont_include stripped, name
          _(line).wont_include '(...)', name
          _(stripped).wont_match(/\A<\w+>\z/, name)
          _(stripped).wont_match(/<[A-Z]\w*>/, name)
          _(stripped).wont_match(/Models::\w+\.new(?:\(\s*\)|(?![\w(]))/, name)
          _(stripped).wont_match(/(?<![.\w])[A-Z]\w*(?:::[A-Z]\w*)*\.new\(\s*\)/, name)
          _(stripped).wont_match(/someApi|SomeOperation/, name)
        end
      end
    end
  end

  it 'the SDK makefile has an examples target that builds every file under examples' do
    makefile = root_file('Makefile')
    _(makefile).must_include "\nexamples: install\n"
    _(makefile).must_include "\nexamples-run: examples\n"
    _(makefile).must_include "find examples -name '*.rb'"
  end

  it 'the reference has every operation and a call of each one that is not deprecated' do
    operations = root_file('README.md').scan(/^\| `\w+` \| `[A-Z]+ /)
    sections = root_file('REFERENCE.md').split("\n### ").drop(1)
    _(sections.size).must_equal operations.size
    sections.each do |section|
      _(section.include?("\n```ruby file\n")).must_equal !section.include?("\nDeprecated: ")
    end
  end

  it 'the generated readme documents schema constraints and cancellation' do
    _(readme).must_include "\n### Schema constraints\n"
    _(readme).must_include "\n### Cancellation\n"
  end

  it 'the readme cancellation section documents the client wide cancel as well as the per call cancel' do
    flat = readme.split("\n### Cancellation\n", 2).fetch(1).split("\n### ", 2).first.split.join(' ')
    _(flat).must_include "Ruby's native mechanisms (`Timeout`, raising into or killing the thread) cancel a call."
    _(flat).must_include 'TransportOptions.builder.cancellation_token(token)'
    _(flat).must_include 'cancels every call of the client'
  end

  it 'the readme cancellation section names what cancels a call and the error it throws' do
    flat = readme.split("\n### Cancellation\n", 2).fetch(1).split("\n### ", 2).first.split.join(' ')
    _(flat).must_include "Ruby's native mechanisms (`Timeout`, raising into or killing the thread) cancel a call."
    _(flat).must_include '`Errors::CancelledException` ("The call was cancelled")'
  end

  it 'the cancellation section of the readme says how to cancel one call' do
    section = readme.split("\n### Cancellation\n", 2).fetch(1).split("\n### ", 2).first.to_s
    _(section.split.join(' ')).must_include "Ruby's native mechanisms (`Timeout`, raising into or killing the thread) cancel a call."
  end

  it 'the error handling example passes real arguments' do
    _(readme).must_include 'rescue Petstore::Client::Errors::OAuth2ServerException => e'
    _(readme).must_include 'code = e.code'
  end

  it 'the README lint note names only the linters the config runs' do
    _(readme).must_include '`rubocop` is the formatter and the linter.'
    %w[standardrb reek brakeman].each { |tool| _(readme).wont_include tool }
    _(root_file('Makefile')).must_include 'bundle exec rubocop --format simple --fail-fast'
    config = root_file('.rubocop.yml')
    _(config).must_include 'rubocop-minitest'
  end

  it 'the README lint command checks the generated sources' do
    _(readme).must_include 'bundle exec rubocop          # lint only'
    config = File.read(File.join(File.expand_path('..', File.dirname(__FILE__)), '.rubocop.yml'))
    _(config).wont_include 'Exclude'
  end

  it 'the generated usage notes import only from the published package' do
    requires = readme.scan(/^\s*require ['"]([^'"]+)['"]/).flatten.uniq
    # The OpenTelemetry example requires the optional OpenTelemetry gems, which are published too.
    _(requires - %w[opentelemetry-api opentelemetry-metrics-api]).must_equal ['petstore_client']
  end

  it 'the makefile carries a dependency audit target' do
    makefile = File.read(File.expand_path('../Makefile', __dir__.to_s))
    _(makefile).must_include "\naudit: install\n\tbundle exec bundle-audit check --update\n"
  end

  it 'generated documentation text carries no escaped characters' do
    root = File.expand_path('..', File.dirname(__FILE__))
    entity = /&(?:[A-Za-z]+|#[0-9]+|#[xX][0-9A-Fa-f]+);/
    _(readme).wont_match(entity, 'README.md')
    _(File.read(File.join(root, 'SKILLS.md'))).wont_match(entity, 'SKILLS.md')
    sources = Dir.glob(File.join(root, 'lib', '**', '*.rb'))
    _(sources).wont_be_empty
    sources.each do |path|
      _(File.read(path)).wont_match(entity, path)
    end
  end

  it 'the generated docs show how to stub the transport in tests' do
    transport = readme.index('### Custom HTTP client')
    testing = readme.index('### Testing your code')
    _(transport).wont_be_nil
    _(testing).wont_be_nil
    _(testing).must_be :>, transport
    transport_section = readme[transport...testing]
    _(transport_section).must_include 'TransportOptions.builder.http_client(faraday_connection)'
    testing_section = readme[testing..]
    testing_section = testing_section[0, testing_section.index("\n### ", 4) || testing_section.length]
    _(testing_section).must_include 'a hand-written fake: no mocking library, no network.'
  end

  it 'the generated readme opens with an installation and a usage section' do
    _(readme.index("\n## Installation\n")).must_be :<, readme.index("\n## Usage\n")
    _(readme).must_include 'bundle add petstore_client'
  end

  it 'the readme says every operation takes an options object' do
    _(readme).must_include 'Every operation takes an optional Options object'
  end

  it 'the dependency audit section of the readme agrees with the makefile' do
    root = File.expand_path('..', File.dirname(__FILE__))
    _(File.read(File.join(root, 'Makefile'))).must_match(/^audit:/)
    _(readme).must_include "\n### Dependency audit\n"
    _(readme).must_include 'make audit'
  end

  it 'the readme carries its sections in the shared order' do
    order = ['## API information', '## Requirements', '## Installation', '## Usage', '## Development',
             '## Platform notes', '## Caveats', '## Not supported']
    positions = order.map { |heading| readme.index("\n#{heading}\n") }
    _(positions).wont_include nil
    _(positions).must_equal positions.sort
  end

  it 'the readme lists the license in the package section' do
    _(readme).must_include '- **License:** Apache 2.0'
  end

  it 'the readme names the request context that errors carry' do
    ['`request_method`', '`request_path`', '`response_headers`', '`response_body`'].each do |name|
      _(readme).must_include name
    end
  end

  it 'no generated doc comment carries an html entity.' do
    root = File.expand_path('..', File.dirname(__FILE__))
    entity = /&(?:[A-Za-z][A-Za-z0-9]*|#[0-9]+|#[xX][0-9A-Fa-f]+);/
    files = Dir.glob(File.join(root, 'lib', '**', '*.rb'))
    _(files).wont_be_empty
    files.each do |path|
      _(File.read(path)).wont_match(entity, path)
    end
  end

  it 'the issue tracker link is declared in the package metadata and the readme' do
    gemspec = File.read(File.join(File.expand_path('..', File.dirname(__FILE__)), 'petstore_client.gemspec'))
    _(gemspec).must_include "s.metadata['bug_tracker_uri'] = 'https://git.example.com/acme/petstore-client/issues'"
    _(readme).must_include '- Issues: https://git.example.com/acme/petstore-client/issues'
  end

  it 'the documentation link is declared in the package metadata and the readme' do
    gemspec = File.read(File.join(File.expand_path('..', File.dirname(__FILE__)), 'petstore_client.gemspec'))
    _(gemspec).must_include "s.metadata['documentation_uri'] = 'https://docs.example.com/petstore'"
    _(readme).must_include '- Documentation: https://docs.example.com/petstore'
  end

  it 'the project link is declared in the package metadata and the readme' do
    gemspec = File.read(File.join(File.expand_path('..', File.dirname(__FILE__)), 'petstore_client.gemspec'))
    homepage = gemspec[/s\.homepage\s*=\s*'([^']+)'/, 1]
    _(homepage).wont_be_nil
    _(readme).must_include "- Homepage: #{homepage}"
  end

  it 'the readme and the skills guide name the credential of each security scheme' do
    skills = File.read(File.join(File.expand_path('..', File.dirname(__FILE__)), 'SKILLS.md'))
    _(readme).must_include '### Credentials per security scheme'
    _(skills).must_include '### Credentials per security scheme'
    _(readme).must_include '`pet_store_basic:`'
    _(skills).must_include '`pet_store_basic:`'
    _(readme).must_include '`admin_basic:`'
    _(skills).must_include '`admin_basic:`'
    _(readme).must_include '`archive_digest:`'
    _(skills).must_include '`archive_digest:`'
    _(readme).must_include '`pet_store_bearer:`'
    _(skills).must_include '`pet_store_bearer:`'
    _(readme).must_include '`service_token:`'
    _(skills).must_include '`service_token:`'
    _(readme).must_include '`api_key_header:`'
    _(skills).must_include '`api_key_header:`'
    _(readme).must_include '`internal_api_key:`'
    _(skills).must_include '`internal_api_key:`'
    _(readme).must_include '`api_key_query:`'
    _(skills).must_include '`api_key_query:`'
    _(readme).must_include '`session_cookie:`'
    _(skills).must_include '`session_cookie:`'
    _(readme).must_include '`api_key:`'
    _(skills).must_include '`api_key:`'
    _(readme).must_include '`machine_auth:`'
    _(skills).must_include '`machine_auth:`'
    _(readme).must_include '`legacy_auth:`'
    _(skills).must_include '`legacy_auth:`'
    _(readme).must_include '`user_auth:`'
    _(skills).must_include '`user_auth:`'
    _(readme).must_include '`browser_auth:`'
    _(skills).must_include '`browser_auth:`'
    _(readme).must_include '`device_auth:`'
    _(skills).must_include '`device_auth:`'
    _(readme).must_include '`adoption_auth:`'
    _(skills).must_include '`adoption_auth:`'
    _(readme).must_include '`pkce_auth:`'
    _(skills).must_include '`pkce_auth:`'
    _(readme).must_include '`adoption_client_auth:`'
    _(skills).must_include '`adoption_client_auth:`'
    _(readme).must_include '`sso_auth:`'
    _(skills).must_include '`sso_auth:`'
    _(readme).must_include '`partner_auth:`'
    _(skills).must_include '`partner_auth:`'
    _(readme).must_include 'there is no per-call override'
    _(readme).must_include '### Closing the client'
    _(readme).must_include 'A call already in flight finishes'
    _(readme).must_include '### Cookie parameters'
    _(readme).must_include 'RFC 6265 cookie-octet'
  end

  it 'the readme and the skills guide use the manifest package name' do
    skills = File.read(File.join(File.expand_path('..', File.dirname(__FILE__)), 'SKILLS.md'))
    _(readme).must_include 'bundle add petstore_client'
    _(skills).must_include 'bundle add petstore_client'
  end

  it 'the readme and the skills guide describe a graceful close' do
    skills = File.read(File.join(File.expand_path('..', File.dirname(__FILE__)), 'SKILLS.md'))
    _(readme).must_include "\n### Closing the client\n"
    _(skills).must_include "\n### Closing the client\n"
    _(readme).must_include 'closing it twice does nothing more'
    _(skills).must_include 'closing it twice does nothing more'
  end

  it 'the readme has sections for optional and nullable, unknown enum values, response headers and streaming' do
    _(readme).must_include '### Automatic retries'
    _(readme).must_include '### Expired tokens'
    _(readme).must_include '### Cancellation'
    _(readme).must_include '### Optional and nullable'
    _(readme).must_include '### Unknown enum values'
    _(readme).must_include '### Response headers'
    _(readme).must_include '### Streaming'
  end

  it 'the readme caveats section covers decimal precision and optional and nullable' do
    _(readme).must_include "\n## Caveats\n"
    _(readme).must_include '### Decimal precision'
    _(readme).must_include '### Optional and nullable'
  end

  it 'the readme names the authors' do
    _(readme).must_include '- **Contact:** '
  end

  it 'the readme names the versioning policy the package follows' do
    _(readme).must_include '### Versioning'
    _(readme).must_include 'The package follows semantic versioning'
  end

  it 'every development dependency the generated tests use is declared in the project manifest' do
    root = File.expand_path('..', __dir__.to_s)
    listed = File.read(File.join(root, '.openapi-generator', 'DEV-DEPENDENCIES')).lines
                 .grep_v(/\A\s*(#|\z)/)
                 .map { |line| line.split.first }
    gemfile = File.read(File.join(root, 'Gemfile'))
    _(listed).wont_be_empty
    listed.each { |name| _(gemfile).must_include "gem '#{name}'" }
  end
end
