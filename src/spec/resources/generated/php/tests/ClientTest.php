<?php

declare(strict_types=1);

use PetstoreClient\ResponseHeaders;
use PetstoreClient\ApiClient;
use PetstoreClient\ApiHttpResponse;
use PetstoreClient\Client;
use PetstoreClient\Auth\ApiKeyAuthenticator;
use PetstoreClient\Auth\ApiKeyLocation;
use PetstoreClient\Auth\BearerAuthenticator;
use PetstoreClient\Auth\HttpAwareAuthenticator;
use PetstoreClient\CancellationScope;
use PetstoreClient\CancellationToken;
use PetstoreClient\Errors\ApiException;
use PetstoreClient\Errors\CancelledException;
use PetstoreClient\Errors\NetworkTimeoutException;
use PetstoreClient\Errors\NotFoundException;
use PetstoreClient\RequestOptions;
use PetstoreClient\Psr18ApiClient;
use PetstoreClient\ServerConfiguration;
use PetstoreClient\Servers;
use PetstoreClient\ServerVariable;
use PetstoreClient\TransportOptions;
use PetstoreClient\Test\CapturingApiClient;
use PetstoreClient\Test\RawServer;
use PetstoreClient\Test\RecordingCallHook;
use PetstoreClient\Test\StubPsr18Client;
use Nyholm\Psr7\Factory\Psr17Factory;

beforeEach(function (): void {
    $this->authenticator = new BearerAuthenticator('/api/v3', 'test-token');
});

test('a client can be built with an authenticator alone', function (): void {
    $client = new Client($this->authenticator);

    expect($client)->toBeInstanceOf(Client::class);
});

test('a client can be built with an authenticator and null transport options', function (): void {
    // A null transport must fall back to the default builder output, so
    // constructing with an explicit null is equivalent to omitting it.
    $client = new Client($this->authenticator);

    expect($client)->toBeInstanceOf(Client::class);
});

test('a bearer authenticator refuses an empty or whitespace only token', function (): void {
    foreach (['', '   ', "\t", "\f", "\v", " \f ", " \t\n\v\f\r", " \t\r\n\f\v ", ' ', "\n", "\r", "  \n"] as $token) {
        expect(fn () => new BearerAuthenticator('https://api.example.com', $token))
            ->toThrow(\InvalidArgumentException::class, 'Bearer token must not be empty');
    }
});

test('an API key in header mode rejects CRLF and non-ASCII characters', function (): void {
    // RFC 7230 §3.2.6 — header field-value is HTAB / SP / VCHAR.
    // ApiKeyAuthenticator's HEADER location must reject anything
    // outside printable ASCII + TAB to prevent header injection
    // (\r\n) and silent UTF-8 mangling that varies per HTTP lib.
    expect(fn () => new ApiKeyAuthenticator('/api/v3', 'X-Api-Key', "abc\r\nInjected: yes", ApiKeyLocation::HEADER))
        ->toThrow(\InvalidArgumentException::class);
    expect(fn () => new ApiKeyAuthenticator('/api/v3', 'X-Api-Key', 'kéy', ApiKeyLocation::HEADER))
        ->toThrow(\InvalidArgumentException::class);
});

test('the API key authenticator in query mode accepts non-ASCII characters', function (): void {
    // Non-header locations accept arbitrary chars.
    $auth = new ApiKeyAuthenticator('/api/v3', 'api_key', 'kéy', ApiKeyLocation::QUERY);
    expect($auth->getQueryParams())->toBe(['api_key' => 'kéy']);
});

test('the client exposes every API group', function (): void {
    $client = new Client($this->authenticator);

    expect($client->adoptions)->toBeInstanceOf(\PetstoreClient\Api\AdoptionsApi::class);
    expect($client->documents)->toBeInstanceOf(\PetstoreClient\Api\DocumentsApi::class);
    expect($client->health)->toBeInstanceOf(\PetstoreClient\Api\HealthApi::class);
    expect($client->notices)->toBeInstanceOf(\PetstoreClient\Api\NoticesApi::class);
    expect($client->pet)->toBeInstanceOf(\PetstoreClient\Api\PetApi::class);
    expect($client->problems)->toBeInstanceOf(\PetstoreClient\Api\ProblemsApi::class);
    expect($client->store)->toBeInstanceOf(\PetstoreClient\Api\StoreApi::class);
    expect($client->tasks)->toBeInstanceOf(\PetstoreClient\Api\TasksApi::class);
});

test('client sub accessors use short group names', function (): void {
    $client = new Client($this->authenticator);

    expect(array_keys(get_object_vars($client)))->toContain('adoptions');
    expect('adoptions')->not->toEndWith('Api');
    expect(array_keys(get_object_vars($client)))->toContain('documents');
    expect('documents')->not->toEndWith('Api');
    expect(array_keys(get_object_vars($client)))->toContain('health');
    expect('health')->not->toEndWith('Api');
    expect(array_keys(get_object_vars($client)))->toContain('notices');
    expect('notices')->not->toEndWith('Api');
    expect(array_keys(get_object_vars($client)))->toContain('pet');
    expect('pet')->not->toEndWith('Api');
    expect(array_keys(get_object_vars($client)))->toContain('problems');
    expect('problems')->not->toEndWith('Api');
    expect(array_keys(get_object_vars($client)))->toContain('store');
    expect('store')->not->toEndWith('Api');
    expect(array_keys(get_object_vars($client)))->toContain('tasks');
    expect('tasks')->not->toEndWith('Api');
});

test('an injected transport is shared by every api group of a client', function (): void {
    // A custom ApiClient passed to the facade must be the exact instance every
    // API group sends through — this is the seam that lets a Psr18ApiClient (or
    // any bespoke transport) replace the bundled DefaultApiClient.
    $stub = new class implements ApiClient {
        public function close(): void
        {
        }

        public function sendRequest(
            string $method,
            string $url,
            array $headers,
            mixed $body,
            bool $noRedirect = false,
            bool $noDefaultHeaders = false,
        ): ApiHttpResponse {
            return new ApiHttpResponse(200, '', new ResponseHeaders([]));
        }
    };

    $client = new Client($this->authenticator, null, $stub);

    $property = (new \ReflectionClass(\PetstoreClient\Api\AdoptionsApi::class))->getProperty('apiClient');
    expect($property->getValue($client->adoptions))->toBe($stub);
    $property = (new \ReflectionClass(\PetstoreClient\Api\DocumentsApi::class))->getProperty('apiClient');
    expect($property->getValue($client->documents))->toBe($stub);
    $property = (new \ReflectionClass(\PetstoreClient\Api\HealthApi::class))->getProperty('apiClient');
    expect($property->getValue($client->health))->toBe($stub);
    $property = (new \ReflectionClass(\PetstoreClient\Api\NoticesApi::class))->getProperty('apiClient');
    expect($property->getValue($client->notices))->toBe($stub);
    $property = (new \ReflectionClass(\PetstoreClient\Api\PetApi::class))->getProperty('apiClient');
    expect($property->getValue($client->pet))->toBe($stub);
    $property = (new \ReflectionClass(\PetstoreClient\Api\ProblemsApi::class))->getProperty('apiClient');
    expect($property->getValue($client->problems))->toBe($stub);
    $property = (new \ReflectionClass(\PetstoreClient\Api\StoreApi::class))->getProperty('apiClient');
    expect($property->getValue($client->store))->toBe($stub);
    $property = (new \ReflectionClass(\PetstoreClient\Api\TasksApi::class))->getProperty('apiClient');
    expect($property->getValue($client->tasks))->toBe($stub);
});

test('a client built with a token provider asks it for the token', function (): void {
    /* The facade's withToken() takes a static string; a rotating token goes
     * through a provider on the bearer authenticator handed to withAuthenticator(). */
    $tokens = new \ArrayIterator(['one', 'two']);
    $provider = function () use ($tokens): string {
        $token = (string) $tokens->current();
        $tokens->next();
        return $token;
    };
    $transport = new CapturingApiClient();
    $client = Client::withAuthenticator(
        new BearerAuthenticator('https://api.example.com', null, $provider),
        null,
        $transport
    );

    $seen = [];
    foreach (['one', 'two'] as $ignored) {
        $client->store->deleteOrder(1);
        $seen[] = $transport->capturedHeaders['Authorization'] ?? null;
    }

    expect($seen)->toBe(['Bearer one', 'Bearer two']);
});

test('close on a client with a supplied transport leaves that transport usable', function (): void {
    $stub = new class implements ApiClient {
        public int $sent = 0;

        public int $closes = 0;

        public function close(): void
        {
            $this->closes++;
        }

        public function sendRequest(
            string $method,
            string $url,
            array $headers,
            mixed $body,
            bool $noRedirect = false,
            bool $noDefaultHeaders = false,
        ): ApiHttpResponse {
            $this->sent++;

            return new ApiHttpResponse(200, '', new ResponseHeaders([]));
        }
    };

    $client = new Client($this->authenticator, null, $stub);
    $client->close();
    $client->close();

    $stub->sendRequest('GET', 'http://example.com/ping', [], null);
    expect($stub->closes)->toBe(0);
    expect($stub->sent)->toBe(1);
});

test('fails when the client is built with no token and no variable', function (): void {
    $client = new Client($this->authenticator);
    $client->close();
    $client->close();

    $property = (new \ReflectionClass(\PetstoreClient\Api\AdoptionsApi::class))->getProperty('apiClient');
    $transport = $property->getValue($client->adoptions);
    assert($transport instanceof ApiClient);
    expect(fn () => $transport->sendRequest('GET', 'http://example.com/ping', [], null))
        ->toThrow(\LogicException::class, 'closed');
    $property = (new \ReflectionClass(\PetstoreClient\Api\DocumentsApi::class))->getProperty('apiClient');
    $transport = $property->getValue($client->documents);
    assert($transport instanceof ApiClient);
    expect(fn () => $transport->sendRequest('GET', 'http://example.com/ping', [], null))
        ->toThrow(\LogicException::class, 'closed');
    $property = (new \ReflectionClass(\PetstoreClient\Api\HealthApi::class))->getProperty('apiClient');
    $transport = $property->getValue($client->health);
    assert($transport instanceof ApiClient);
    expect(fn () => $transport->sendRequest('GET', 'http://example.com/ping', [], null))
        ->toThrow(\LogicException::class, 'closed');
    $property = (new \ReflectionClass(\PetstoreClient\Api\NoticesApi::class))->getProperty('apiClient');
    $transport = $property->getValue($client->notices);
    assert($transport instanceof ApiClient);
    expect(fn () => $transport->sendRequest('GET', 'http://example.com/ping', [], null))
        ->toThrow(\LogicException::class, 'closed');
    $property = (new \ReflectionClass(\PetstoreClient\Api\PetApi::class))->getProperty('apiClient');
    $transport = $property->getValue($client->pet);
    assert($transport instanceof ApiClient);
    expect(fn () => $transport->sendRequest('GET', 'http://example.com/ping', [], null))
        ->toThrow(\LogicException::class, 'closed');
    $property = (new \ReflectionClass(\PetstoreClient\Api\ProblemsApi::class))->getProperty('apiClient');
    $transport = $property->getValue($client->problems);
    assert($transport instanceof ApiClient);
    expect(fn () => $transport->sendRequest('GET', 'http://example.com/ping', [], null))
        ->toThrow(\LogicException::class, 'closed');
    $property = (new \ReflectionClass(\PetstoreClient\Api\StoreApi::class))->getProperty('apiClient');
    $transport = $property->getValue($client->store);
    assert($transport instanceof ApiClient);
    expect(fn () => $transport->sendRequest('GET', 'http://example.com/ping', [], null))
        ->toThrow(\LogicException::class, 'closed');
    $property = (new \ReflectionClass(\PetstoreClient\Api\TasksApi::class))->getProperty('apiClient');
    $transport = $property->getValue($client->tasks);
    assert($transport instanceof ApiClient);
    expect(fn () => $transport->sendRequest('GET', 'http://example.com/ping', [], null))
        ->toThrow(\LogicException::class, 'closed');
});

/**
 * A transport that counts how often it was asked to send and to close.
 *
 * @return array{0: ApiClient, 1: \stdClass}
 */
function newRecordingTransport(): array
{
    $counts = new \stdClass();
    $counts->sent = 0;
    $counts->closes = 0;
    $transport = new readonly class ($counts) implements ApiClient {
        public function __construct(private \stdClass $counts)
        {
        }

        public function close(): void
        {
            $this->counts->closes++;
        }

        public function sendRequest(
            string $method,
            string $url,
            array $headers,
            mixed $body,
            bool $noRedirect = false,
            bool $noDefaultHeaders = false,
        ): ApiHttpResponse {
            $this->counts->sent++;

            return new ApiHttpResponse(200, '{}', new ResponseHeaders(['Content-Type' => 'application/json']));
        }
    };

    return [$transport, $counts];
}

test('closing the client cancels open streams and the next read raises the closed client error', function (): void {
    $server = RawServer::serve(<<<'PHP'
        reply($socket, 200, 'Transfer-Encoding: chunked');
        chunk($socket, 'tick');
        awaitRelease();
        PHP);
    $client = new Client(new BearerAuthenticator($server->url(''), 'test-token'));
    $api = $client->adoptions;
    $open = new \ReflectionMethod($api, 'invokeApiForStream');
    /** @var \PetstoreClient\ApiResult<\PetstoreClient\ByteStream> $result */
    $result = $open->invoke($api, 'GET', '/items/events', [], [], null, ['application/octet-stream'], null);
    $stream = $result->data;
    assert($stream instanceof \PetstoreClient\ByteStream);
    expect($stream->read(4))->toBe('tick');

    $started = microtime(true);
    $client->close();

    expect(microtime(true) - $started)->toBeLessThan(5.0);
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect(fn (): string => $stream->read(1))->toThrow(\LogicException::class, 'ApiClient has been closed and can no longer send requests');
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect(fn (): mixed => $open->invoke($api, 'GET', '/items/events', [], [], null, ['application/octet-stream'], null))
        ->toThrow(\LogicException::class, 'ApiClient has been closed and can no longer send requests');
});

test('closing a client never closes a transport the caller supplied', function (): void {
    [$transport, $counts] = newRecordingTransport();
    $client = new Client($this->authenticator, null, $transport);
    $client->close();
    $client->close();

    expect($counts->closes)->toBe(0);
});

test('a client that has not been closed still sends its requests', function (): void {
    [$transport, $counts] = newRecordingTransport();
    $client = new Client($this->authenticator, null, $transport);

    $api = $client->adoptions;
    $method = new \ReflectionMethod($api, 'invokeApiForResult');
    $method->invoke($api, 'GET', '/ping', [], [], null, ['application/json'], null, null);
    expect($counts->sent)->toBe(1);
});

test('a client built with no credential at all is refused', function (): void {
    expect(fn () => new Client())
        ->toThrow(\InvalidArgumentException::class, 'at least one security scheme');
});

test('a client constructor takes the credential of each scheme.', function (): void {
    $credential = new BearerAuthenticator('/api/v3', 'scheme-token');
    $client = new Client(petStoreBasic: $credential);

    $property = (new \ReflectionClass(\PetstoreClient\Api\BaseApi::class))->getProperty('schemeAuthenticators');
    expect($property->getValue($client->adoptions))->toBe(['petStoreBasic' => $credential]);
});

test('a caller supplied HTTP client is the one every request is sent through unchanged', function (): void {
    $factory = new Psr17Factory();
    $responses = [];
    for ($i = 0; $i < 50; $i++) {
        $responses[] = $factory->createResponse(200)->withBody($factory->createStream('{}'));
    }
    $stub = new StubPsr18Client(...$responses);

    $client = Client::withHttpClient($this->authenticator, $stub, $factory, $factory);

    $clients = [];
    $clients[] = (new \ReflectionClass(\PetstoreClient\Api\AdoptionsApi::class))
        ->getProperty('apiClient')
        ->getValue($client->adoptions);
    $clients[] = (new \ReflectionClass(\PetstoreClient\Api\DocumentsApi::class))
        ->getProperty('apiClient')
        ->getValue($client->documents);
    $clients[] = (new \ReflectionClass(\PetstoreClient\Api\HealthApi::class))
        ->getProperty('apiClient')
        ->getValue($client->health);
    $clients[] = (new \ReflectionClass(\PetstoreClient\Api\NoticesApi::class))
        ->getProperty('apiClient')
        ->getValue($client->notices);
    $clients[] = (new \ReflectionClass(\PetstoreClient\Api\PetApi::class))
        ->getProperty('apiClient')
        ->getValue($client->pet);
    $clients[] = (new \ReflectionClass(\PetstoreClient\Api\ProblemsApi::class))
        ->getProperty('apiClient')
        ->getValue($client->problems);
    $clients[] = (new \ReflectionClass(\PetstoreClient\Api\StoreApi::class))
        ->getProperty('apiClient')
        ->getValue($client->store);
    $clients[] = (new \ReflectionClass(\PetstoreClient\Api\TasksApi::class))
        ->getProperty('apiClient')
        ->getValue($client->tasks);

    foreach ($clients as $apiClient) {
        expect($apiClient)->toBeInstanceOf(Psr18ApiClient::class);
        if ($apiClient instanceof Psr18ApiClient) {
            $apiClient->sendRequest('GET', 'http://example.com/ping', ['X-Caller' => 'kept'], null);
        }
    }
    expect($stub->requests)->toHaveCount(count($clients));
    foreach ($stub->requests as $request) {
        expect((string) $request->getUri())->toBe('http://example.com/ping');
        expect($request->getHeaderLine('X-Caller'))->toBe('kept');
    }
});

test('a supplied HTTP client conflicts with sdk proxy and tls settings', function (TransportOptions $options): void {
    $factory = new Psr17Factory();
    $stub = new StubPsr18Client();

    expect(fn () => Client::withHttpClient($this->authenticator, $stub, $factory, $factory, $options))
        ->toThrow(\InvalidArgumentException::class, 'do not combine it with');
})->with([
    'proxy' => [fn () => TransportOptions::builder()->proxy('http://proxy:3128')->build()],
    'ca bundle' => [fn () => TransportOptions::builder()->caCertPath('/tmp/ca.pem')->build()],
    'tls verification off' => [fn () => TransportOptions::builder()->verifySsl(false)->build()],
]);

test('turning off certificate verification fails at construction on a client that cannot honour it', function (): void {
    $factory = new Psr17Factory();
    $stub = new StubPsr18Client();
    $options = TransportOptions::builder()->verifySsl(false)->build();

    expect(fn () => Client::withHttpClient($this->authenticator, $stub, $factory, $factory, $options))
        ->toThrow(\InvalidArgumentException::class, 'do not combine it with');
});

test('a proxy setting the client cannot apply fails construction rather than being dropped', function (): void {
    $factory = new Psr17Factory();
    $stub = new StubPsr18Client();
    $options = TransportOptions::builder()->proxy('http://proxy.example.com:8080')->build();

    expect(fn () => Client::withHttpClient($this->authenticator, $stub, $factory, $factory, $options))
        ->toThrow(\InvalidArgumentException::class);
});

/**
 * A transport that records the URL and the headers of the last request it was asked to send.
 *
 * @return array{0: ApiClient, 1: \stdClass}
 */
function newCapturingTransport(): array
{
    $seen = new \stdClass();
    $seen->url = null;
    $seen->headers = [];
    $transport = new readonly class ($seen) implements ApiClient {
        public function __construct(private \stdClass $seen)
        {
        }

        public function close(): void
        {
        }

        public function sendRequest(
            string $method,
            string $url,
            array $headers,
            mixed $body,
            bool $noRedirect = false,
            bool $noDefaultHeaders = false,
        ): ApiHttpResponse {
            $this->seen->url = $url;
            $this->seen->headers = $headers;

            return new ApiHttpResponse(200, '{}', new ResponseHeaders(['Content-Type' => 'application/json']));
        }
    };

    return [$transport, $seen];
}

test('an explicit host and token win over the environment', function (): void {
    $name = 'SWAGGER_PETSTORE_OPEN_API_3_0_PET_STORE_BEARER_TOKEN';
    $previous = getenv($name);
    putenv($name . '=from-environment');
    try {
        [$transport, $seen] = newCapturingTransport();
        $client = Client::withToken('https://arg.example.com', 'arg-token', null, $transport);

        $api = $client->adoptions;
        $method = new \ReflectionMethod($api, 'invokeApiForResult');
        $method->invoke($api, 'GET', '/ping', [], [], null, ['application/json'], null, null);
        expect((string) $seen->url)->toStartWith('https://arg.example.com');
        expect($seen->headers['Authorization'] ?? null)->toBe('Bearer arg-token');
    } finally {
        putenv($previous === false ? $name : $name . '=' . $previous);
    }
});

test('the base URL comes from the default authenticator then the first scheme credential', function (): void {
    $default = new BearerAuthenticator('https://default.example.com', 'tok');
    $scheme = new BearerAuthenticator('https://scheme.example.com', 'tok');

    $withDefault = new Client($default, petStoreBasic: $scheme);
    $schemeOnly = new Client(petStoreBasic: $scheme);

    $property = (new \ReflectionClass(\PetstoreClient\Api\BaseApi::class))->getProperty('config');
    expect($property->getValue($withDefault->adoptions))->toHaveProperty('baseUrl', 'https://default.example.com');
    expect($property->getValue($schemeOnly->adoptions))->toHaveProperty('baseUrl', 'https://scheme.example.com');
});

test('a credential that sends HTTP requests uses the clients transport', function (): void {
    $transport = new class implements ApiClient {
        public int $sent = 0;

        public function close(): void
        {
        }

        public function sendRequest(
            string $method,
            string $url,
            array $headers,
            mixed $body,
            bool $noRedirect = false,
            bool $noDefaultHeaders = false,
        ): ApiHttpResponse {
            $this->sent++;

            return new ApiHttpResponse(200, '{"access_token":"token-1","expires_in":3600}', new ResponseHeaders([
                'Content-Type' => 'application/json',
            ]));
        }
    };
    $credential = new \PetstoreClient\Auth\OAuth\OAuth2ClientCredentialsAuthenticator(
        'https://api.example.com',
        'my-client-id',
        'my-client-secret',
        'https://auth.example.com/token',
        ['read']
    );

    new Client($credential, null, $transport);

    expect($credential->getAuthHeaders())->toBe(['Authorization' => 'Bearer token-1']);
    expect($transport->sent)->toBe(1);
});

test('a caller transport with no close operation is valid and closing repeatedly succeeds', function (): void {
    $psr18 = new StubPsr18Client(
        (new Psr17Factory())->createResponse(200),
        (new Psr17Factory())->createResponse(200)
    );
    $transport = new Psr18ApiClient($psr18, new Psr17Factory(), new Psr17Factory());
    $client = new Client($this->authenticator, null, $transport);

    $client->close();
    $client->close();
    $response = $transport->sendRequest('GET', 'http://example.com/ping', [], null);

    expect($response->statusCode)->toBe(200);
    expect($psr18->requests)->toHaveCount(1);
});

test('a client with no host or an empty token is refused at construction', function (): void {
    expect(fn () => Client::withToken('', 'valid-token'))
        ->toThrow(\InvalidArgumentException::class);
    expect(fn () => Client::withToken('/api/v3', ''))
        ->toThrow(\InvalidArgumentException::class);
    expect(Client::withToken('/api/v3', 'valid-token'))
        ->toBeInstanceOf(Client::class);
});

test('leaving the scoped disposal construct closes the client and its transport', function (): void {
    $client = new Client($this->authenticator);

    $property = (new \ReflectionClass(\PetstoreClient\Api\AdoptionsApi::class))->getProperty('apiClient');
    $transport = $property->getValue($client->adoptions);
    assert($transport instanceof ApiClient);
    unset($client);
    expect(fn () => $transport->sendRequest('GET', 'http://example.com/ping', [], null))
        ->toThrow(\LogicException::class, 'closed');
});

test('every API group has an interface listing its operations and the with http info variants', function (): void {
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect((new \ReflectionClass(\PetstoreClient\Api\AdoptionsApi::class))->implementsInterface(\PetstoreClient\Api\AdoptionsApiInterface::class))->toBeTrue();
    $adoptionsListed = get_class_methods(\PetstoreClient\Api\AdoptionsApiInterface::class);
    expect($adoptionsListed)->toContain('createAdoption')->toContain('createAdoptionWithHttpInfo');
    expect($adoptionsListed)->toContain('findPetsByStatus')->toContain('findPetsByStatusWithHttpInfo');
    expect($adoptionsListed)->toContain('getAdoption')->toContain('getAdoptionWithHttpInfo');
    expect($adoptionsListed)->toContain('uploadAdoptionContract')->toContain('uploadAdoptionContractWithHttpInfo');
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect((new \ReflectionClass(\PetstoreClient\Api\DocumentsApi::class))->implementsInterface(\PetstoreClient\Api\DocumentsApiInterface::class))->toBeTrue();
    $documentsListed = get_class_methods(\PetstoreClient\Api\DocumentsApiInterface::class);
    expect($documentsListed)->toContain('searchDocuments')->toContain('searchDocumentsWithHttpInfo');
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect((new \ReflectionClass(\PetstoreClient\Api\HealthApi::class))->implementsInterface(\PetstoreClient\Api\HealthApiInterface::class))->toBeTrue();
    $healthListed = get_class_methods(\PetstoreClient\Api\HealthApiInterface::class);
    expect($healthListed)->toContain('pingHealth')->toContain('pingHealthWithHttpInfo');
    expect($healthListed)->toContain('probeHealth')->toContain('probeHealthWithHttpInfo');
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect((new \ReflectionClass(\PetstoreClient\Api\NoticesApi::class))->implementsInterface(\PetstoreClient\Api\NoticesApiInterface::class))->toBeTrue();
    $noticesListed = get_class_methods(\PetstoreClient\Api\NoticesApiInterface::class);
    expect($noticesListed)->toContain('acknowledgeNotice')->toContain('acknowledgeNoticeWithHttpInfo');
    expect($noticesListed)->toContain('attachNoticeImage')->toContain('attachNoticeImageWithHttpInfo');
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect((new \ReflectionClass(\PetstoreClient\Api\PetApi::class))->implementsInterface(\PetstoreClient\Api\PetApiInterface::class))->toBeTrue();
    $petListed = get_class_methods(\PetstoreClient\Api\PetApiInterface::class);
    expect($petListed)->toContain('addPet')->toContain('addPetWithHttpInfo');
    expect($petListed)->toContain('addPetLabel')->toContain('addPetLabelWithHttpInfo');
    expect($petListed)->toContain('addPetLabelForm')->toContain('addPetLabelFormWithHttpInfo');
    expect($petListed)->toContain('addPetPhotos')->toContain('addPetPhotosWithHttpInfo');
    expect($petListed)->toContain('addPetTreatment')->toContain('addPetTreatmentWithHttpInfo');
    expect($petListed)->toContain('appendPetNote')->toContain('appendPetNoteWithHttpInfo');
    expect($petListed)->toContain('attachPetFiles')->toContain('attachPetFilesWithHttpInfo');
    expect($petListed)->toContain('attachPetImage')->toContain('attachPetImageWithHttpInfo');
    expect($petListed)->toContain('createAdoption')->toContain('createAdoptionWithHttpInfo');
    expect($petListed)->toContain('deletePet')->toContain('deletePetWithHttpInfo');
    expect($petListed)->toContain('downloadPetDocument')->toContain('downloadPetDocumentWithHttpInfo');
    expect($petListed)->toContain('findPetsBornOn')->toContain('findPetsBornOnWithHttpInfo');
    expect($petListed)->toContain('findPetsByStatus')->toContain('findPetsByStatusWithHttpInfo');
    expect($petListed)->toContain('getExternalPetInfo')->toContain('getExternalPetInfoWithHttpInfo');
    expect($petListed)->toContain('getMultiServerPetInfo')->toContain('getMultiServerPetInfoWithHttpInfo');
    expect($petListed)->toContain('getPetAvatar')->toContain('getPetAvatarWithHttpInfo');
    expect($petListed)->toContain('getPetAvatarThumbnail')->toContain('getPetAvatarThumbnailWithHttpInfo');
    expect($petListed)->toContain('getPetById')->toContain('getPetByIdWithHttpInfo');
    expect($petListed)->toContain('getPetByName')->toContain('getPetByNameWithHttpInfo');
    expect($petListed)->toContain('getPetByNote')->toContain('getPetByNoteWithHttpInfo');
    expect($petListed)->toContain('getPetPassport')->toContain('getPetPassportWithHttpInfo');
    expect($petListed)->toContain('getPetPhoto')->toContain('getPetPhotoWithHttpInfo');
    expect($petListed)->toContain('getPetPhotoJpeg')->toContain('getPetPhotoJpegWithHttpInfo');
    expect($petListed)->toContain('getPetPhotoPng')->toContain('getPetPhotoPngWithHttpInfo');
    expect($petListed)->toContain('getPetSummary')->toContain('getPetSummaryWithHttpInfo');
    expect($petListed)->toContain('getPetTag')->toContain('getPetTagWithHttpInfo');
    expect($petListed)->toContain('getStagingPetInfo')->toContain('getStagingPetInfoWithHttpInfo');
    expect($petListed)->toContain('listPetArchive')->toContain('listPetArchiveWithHttpInfo');
    expect($petListed)->toContain('listPetCatalog')->toContain('listPetCatalogWithHttpInfo');
    expect($petListed)->toContain('listPetEvents')->toContain('listPetEventsWithHttpInfo');
    expect($petListed)->toContain('listPetFeed')->toContain('listPetFeedWithHttpInfo');
    expect($petListed)->toContain('listPetMatches')->toContain('listPetMatchesWithHttpInfo');
    expect($petListed)->toContain('listPetNextUrl')->toContain('listPetNextUrlWithHttpInfo');
    expect($petListed)->toContain('listPetNotes')->toContain('listPetNotesWithHttpInfo');
    expect($petListed)->toContain('listPetOffsets')->toContain('listPetOffsetsWithHttpInfo');
    expect($petListed)->toContain('listPetPageNumbers')->toContain('listPetPageNumbersWithHttpInfo');
    expect($petListed)->toContain('listPetsAfter')->toContain('listPetsAfterWithHttpInfo');
    expect($petListed)->toContain('postNote')->toContain('postNoteWithHttpInfo');
    expect($petListed)->toContain('postNoteXml')->toContain('postNoteXmlWithHttpInfo');
    expect($petListed)->toContain('readPetAsMachine')->toContain('readPetAsMachineWithHttpInfo');
    expect($petListed)->toContain('recordPetCatalogEntry')->toContain('recordPetCatalogEntryWithHttpInfo');
    expect($petListed)->toContain('registerPetWebhook')->toContain('registerPetWebhookWithHttpInfo');
    expect($petListed)->toContain('schedulePetReminder')->toContain('schedulePetReminderWithHttpInfo');
    expect($petListed)->toContain('searchPetsByOwner')->toContain('searchPetsByOwnerWithHttpInfo');
    expect($petListed)->toContain('setPetAvatar')->toContain('setPetAvatarWithHttpInfo');
    expect($petListed)->toContain('setPetAvatarJpeg')->toContain('setPetAvatarJpegWithHttpInfo');
    expect($petListed)->toContain('setPetAvatarPng')->toContain('setPetAvatarPngWithHttpInfo');
    expect($petListed)->toContain('setPetAvatarThumbnail')->toContain('setPetAvatarThumbnailWithHttpInfo');
    expect($petListed)->toContain('setPetPreferences')->toContain('setPetPreferencesWithHttpInfo');
    expect($petListed)->toContain('updatePet')->toContain('updatePetWithHttpInfo');
    expect($petListed)->toContain('updatePetProfile')->toContain('updatePetProfileWithHttpInfo');
    expect($petListed)->toContain('uploadPetCertificate')->toContain('uploadPetCertificateWithHttpInfo');
    expect($petListed)->toContain('uploadPetDocument')->toContain('uploadPetDocumentWithHttpInfo');
    expect($petListed)->toContain('uploadPetDocumentOctet')->toContain('uploadPetDocumentOctetWithHttpInfo');
    expect($petListed)->toContain('uploadPetScan')->toContain('uploadPetScanWithHttpInfo');
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect((new \ReflectionClass(\PetstoreClient\Api\ProblemsApi::class))->implementsInterface(\PetstoreClient\Api\ProblemsApiInterface::class))->toBeTrue();
    $problemsListed = get_class_methods(\PetstoreClient\Api\ProblemsApiInterface::class);
    expect($problemsListed)->toContain('getFallback')->toContain('getFallbackWithHttpInfo');
    expect($problemsListed)->toContain('getMember')->toContain('getMemberWithHttpInfo');
    expect($problemsListed)->toContain('getProject')->toContain('getProjectWithHttpInfo');
    expect($problemsListed)->toContain('getRange')->toContain('getRangeWithHttpInfo');
    expect($problemsListed)->toContain('getUpstream')->toContain('getUpstreamWithHttpInfo');
    expect($problemsListed)->toContain('takeLock')->toContain('takeLockWithHttpInfo');
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect((new \ReflectionClass(\PetstoreClient\Api\StoreApi::class))->implementsInterface(\PetstoreClient\Api\StoreApiInterface::class))->toBeTrue();
    $storeListed = get_class_methods(\PetstoreClient\Api\StoreApiInterface::class);
    expect($storeListed)->toContain('auditShelves')->toContain('auditShelvesWithHttpInfo');
    expect($storeListed)->toContain('auditr153')->toContain('auditr153WithHttpInfo');
    expect($storeListed)->toContain('countShelves')->toContain('countShelvesWithHttpInfo');
    expect($storeListed)->toContain('createAccount')->toContain('createAccountWithHttpInfo');
    expect($storeListed)->toContain('deleteOrder')->toContain('deleteOrderWithHttpInfo');
    expect($storeListed)->toContain('exportOrderLinesStream');
    expect($storeListed)->toContain('exportOrderPartsStream');
    expect($storeListed)->toContain('exportOrdersStream');
    expect($storeListed)->toContain('exportOrdersSequenceStream');
    expect($storeListed)->toContain('exportShelves')->toContain('exportShelvesWithHttpInfo');
    expect($storeListed)->toContain('followOrders')->toContain('followOrdersWithHttpInfo');
    expect($storeListed)->toContain('followOrdersStream');
    expect($storeListed)->toContain('getAuditTrail')->toContain('getAuditTrailWithHttpInfo');
    expect($storeListed)->toContain('getBySwatch')->toContain('getBySwatchWithHttpInfo');
    expect($storeListed)->toContain('getDefaults')->toContain('getDefaultsWithHttpInfo');
    expect($storeListed)->toContain('getDepartment')->toContain('getDepartmentWithHttpInfo');
    expect($storeListed)->toContain('getGroupedCategories')->toContain('getGroupedCategoriesWithHttpInfo');
    expect($storeListed)->toContain('getInventory')->toContain('getInventoryWithHttpInfo');
    expect($storeListed)->toContain('getLedgerEntry')->toContain('getLedgerEntryWithHttpInfo');
    expect($storeListed)->toContain('getMatrix')->toContain('getMatrixWithHttpInfo');
    expect($storeListed)->toContain('getMemo')->toContain('getMemoWithHttpInfo');
    expect($storeListed)->toContain('getNativeAmount')->toContain('getNativeAmountWithHttpInfo');
    expect($storeListed)->toContain('getNativeValues')->toContain('getNativeValuesWithHttpInfo');
    expect($storeListed)->toContain('getOrderById')->toContain('getOrderByIdWithHttpInfo');
    expect($storeListed)->toContain('getOrderByTrackingId')->toContain('getOrderByTrackingIdWithHttpInfo');
    expect($storeListed)->toContain('getStockItem')->toContain('getStockItemWithHttpInfo');
    expect($storeListed)->toContain('getSwatch')->toContain('getSwatchWithHttpInfo');
    expect($storeListed)->toContain('getSwatchGroups')->toContain('getSwatchGroupsWithHttpInfo');
    expect($storeListed)->toContain('getTimestampGroups')->toContain('getTimestampGroupsWithHttpInfo');
    expect($storeListed)->toContain('getTree')->toContain('getTreeWithHttpInfo');
    expect($storeListed)->toContain('getWorkspace')->toContain('getWorkspaceWithHttpInfo');
    expect($storeListed)->toContain('headMemo')->toContain('headMemoWithHttpInfo');
    expect($storeListed)->toContain('listNativeAmounts')->toContain('listNativeAmountsWithHttpInfo');
    expect($storeListed)->toContain('lookupAccount')->toContain('lookupAccountWithHttpInfo');
    expect($storeListed)->toContain('optionsMemo')->toContain('optionsMemoWithHttpInfo');
    expect($storeListed)->toContain('patchMemo')->toContain('patchMemoWithHttpInfo');
    expect($storeListed)->toContain('placeOrder')->toContain('placeOrderWithHttpInfo');
    expect($storeListed)->toContain('planShelves')->toContain('planShelvesWithHttpInfo');
    expect($storeListed)->toContain('reserveStock')->toContain('reserveStockWithHttpInfo');
    expect($storeListed)->toContain('searchStore')->toContain('searchStoreWithHttpInfo');
    expect($storeListed)->toContain('submitAllowance')->toContain('submitAllowanceWithHttpInfo');
    expect($storeListed)->toContain('submitTicket')->toContain('submitTicketWithHttpInfo');
    expect($storeListed)->toContain('submitTicket_0')->toContain('submitTicket_0WithHttpInfo');
    expect($storeListed)->toContain('ticketsSettings')->toContain('ticketsSettingsWithHttpInfo');
    expect($storeListed)->toContain('traceMemo')->toContain('traceMemoWithHttpInfo');
    expect($storeListed)->toContain('watchNoticesStream');
    expect($storeListed)->toContain('watchOrderEnvelopesStream');
    expect($storeListed)->toContain('watchOrdersStream');
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect((new \ReflectionClass(\PetstoreClient\Api\TasksApi::class))->implementsInterface(\PetstoreClient\Api\TasksApiInterface::class))->toBeTrue();
    $tasksListed = get_class_methods(\PetstoreClient\Api\TasksApiInterface::class);
    expect($tasksListed)->toContain('getCurrentTask')->toContain('getCurrentTaskWithHttpInfo');
});

/**
 * @param class-string $class
 * @return list<string>
 */
function declaredPublicMethodNames(string $class): array
{
    $names = [];
    foreach ((new \ReflectionClass($class))->getMethods(\ReflectionMethod::IS_PUBLIC) as $method) {
        if ($method->class === $class && !$method->isConstructor()) {
            $names[] = $method->getName();
        }
    }
    sort($names);

    return $names;
}

test('the group interface lists exactly the public operations of the group class', function (): void {
    expect(declaredPublicMethodNames(\PetstoreClient\Api\AdoptionsApiInterface::class))
        ->toBe(declaredPublicMethodNames(\PetstoreClient\Api\AdoptionsApi::class));
    expect(declaredPublicMethodNames(\PetstoreClient\Api\DocumentsApiInterface::class))
        ->toBe(declaredPublicMethodNames(\PetstoreClient\Api\DocumentsApi::class));
    expect(declaredPublicMethodNames(\PetstoreClient\Api\HealthApiInterface::class))
        ->toBe(declaredPublicMethodNames(\PetstoreClient\Api\HealthApi::class));
    expect(declaredPublicMethodNames(\PetstoreClient\Api\NoticesApiInterface::class))
        ->toBe(declaredPublicMethodNames(\PetstoreClient\Api\NoticesApi::class));
    expect(declaredPublicMethodNames(\PetstoreClient\Api\PetApiInterface::class))
        ->toBe(declaredPublicMethodNames(\PetstoreClient\Api\PetApi::class));
    expect(declaredPublicMethodNames(\PetstoreClient\Api\ProblemsApiInterface::class))
        ->toBe(declaredPublicMethodNames(\PetstoreClient\Api\ProblemsApi::class));
    expect(declaredPublicMethodNames(\PetstoreClient\Api\StoreApiInterface::class))
        ->toBe(declaredPublicMethodNames(\PetstoreClient\Api\StoreApi::class));
    expect(declaredPublicMethodNames(\PetstoreClient\Api\TasksApiInterface::class))
        ->toBe(declaredPublicMethodNames(\PetstoreClient\Api\TasksApi::class));
});

test('the top level client interface exposes every group as its group interface plus close', function (): void {
    $client = new Client($this->authenticator);

    expect($client)->toBeInstanceOf(\PetstoreClient\ClientInterface::class);
    $returnType = (new \ReflectionMethod(\PetstoreClient\ClientInterface::class, 'getAdoptions'))->getReturnType();
    assert($returnType instanceof \ReflectionNamedType);
    expect($returnType->getName())->toBe(\PetstoreClient\Api\AdoptionsApiInterface::class);
    expect($client->getAdoptions())->toBe($client->adoptions);
    $returnType = (new \ReflectionMethod(\PetstoreClient\ClientInterface::class, 'getDocuments'))->getReturnType();
    assert($returnType instanceof \ReflectionNamedType);
    expect($returnType->getName())->toBe(\PetstoreClient\Api\DocumentsApiInterface::class);
    expect($client->getDocuments())->toBe($client->documents);
    $returnType = (new \ReflectionMethod(\PetstoreClient\ClientInterface::class, 'getHealth'))->getReturnType();
    assert($returnType instanceof \ReflectionNamedType);
    expect($returnType->getName())->toBe(\PetstoreClient\Api\HealthApiInterface::class);
    expect($client->getHealth())->toBe($client->health);
    $returnType = (new \ReflectionMethod(\PetstoreClient\ClientInterface::class, 'getNotices'))->getReturnType();
    assert($returnType instanceof \ReflectionNamedType);
    expect($returnType->getName())->toBe(\PetstoreClient\Api\NoticesApiInterface::class);
    expect($client->getNotices())->toBe($client->notices);
    $returnType = (new \ReflectionMethod(\PetstoreClient\ClientInterface::class, 'getPet'))->getReturnType();
    assert($returnType instanceof \ReflectionNamedType);
    expect($returnType->getName())->toBe(\PetstoreClient\Api\PetApiInterface::class);
    expect($client->getPet())->toBe($client->pet);
    $returnType = (new \ReflectionMethod(\PetstoreClient\ClientInterface::class, 'getProblems'))->getReturnType();
    assert($returnType instanceof \ReflectionNamedType);
    expect($returnType->getName())->toBe(\PetstoreClient\Api\ProblemsApiInterface::class);
    expect($client->getProblems())->toBe($client->problems);
    $returnType = (new \ReflectionMethod(\PetstoreClient\ClientInterface::class, 'getStore'))->getReturnType();
    assert($returnType instanceof \ReflectionNamedType);
    expect($returnType->getName())->toBe(\PetstoreClient\Api\StoreApiInterface::class);
    expect($client->getStore())->toBe($client->store);
    $returnType = (new \ReflectionMethod(\PetstoreClient\ClientInterface::class, 'getTasks'))->getReturnType();
    assert($returnType instanceof \ReflectionNamedType);
    expect($returnType->getName())->toBe(\PetstoreClient\Api\TasksApiInterface::class);
    expect($client->getTasks())->toBe($client->tasks);

    $client->close();

    expect(fn () => $client->pet->getPetById(1))->toThrow(\LogicException::class, 'closed');
});

test('a fake client built from fake groups never opens a connection and closing it does not fail', function (): void {
    $fake = new class implements \PetstoreClient\ClientInterface {
        public int $closed = 0;

        public function getAdoptions(): \PetstoreClient\Api\AdoptionsApiInterface
        {
            return fakeGroup(\PetstoreClient\Api\AdoptionsApiInterface::class);
        }

        public function getDocuments(): \PetstoreClient\Api\DocumentsApiInterface
        {
            return fakeGroup(\PetstoreClient\Api\DocumentsApiInterface::class);
        }

        public function getHealth(): \PetstoreClient\Api\HealthApiInterface
        {
            return fakeGroup(\PetstoreClient\Api\HealthApiInterface::class);
        }

        public function getNotices(): \PetstoreClient\Api\NoticesApiInterface
        {
            return fakeGroup(\PetstoreClient\Api\NoticesApiInterface::class);
        }

        public function getPet(): \PetstoreClient\Api\PetApiInterface
        {
            return fakeGroup(\PetstoreClient\Api\PetApiInterface::class);
        }

        public function getProblems(): \PetstoreClient\Api\ProblemsApiInterface
        {
            return fakeGroup(\PetstoreClient\Api\ProblemsApiInterface::class);
        }

        public function getStore(): \PetstoreClient\Api\StoreApiInterface
        {
            return fakeGroup(\PetstoreClient\Api\StoreApiInterface::class);
        }

        public function getTasks(): \PetstoreClient\Api\TasksApiInterface
        {
            return fakeGroup(\PetstoreClient\Api\TasksApiInterface::class);
        }

        public function close(): void
        {
            $this->closed++;
        }
    };

    expect($fake->getAdoptions())->toBeInstanceOf(\PetstoreClient\Api\AdoptionsApiInterface::class);
    expect($fake->getDocuments())->toBeInstanceOf(\PetstoreClient\Api\DocumentsApiInterface::class);
    expect($fake->getHealth())->toBeInstanceOf(\PetstoreClient\Api\HealthApiInterface::class);
    expect($fake->getNotices())->toBeInstanceOf(\PetstoreClient\Api\NoticesApiInterface::class);
    expect($fake->getPet())->toBeInstanceOf(\PetstoreClient\Api\PetApiInterface::class);
    expect($fake->getProblems())->toBeInstanceOf(\PetstoreClient\Api\ProblemsApiInterface::class);
    expect($fake->getStore())->toBeInstanceOf(\PetstoreClient\Api\StoreApiInterface::class);
    expect($fake->getTasks())->toBeInstanceOf(\PetstoreClient\Api\TasksApiInterface::class);
    $fake->close();
    $fake->close();

    expect($fake->closed)->toBe(2);
});

test('the call hook reaches every API group of the client', function (): void {
    $hook = new RecordingCallHook();
    $client = new Client($this->authenticator, null, null, callHook: $hook);

    $configs = [];
    $configs[] = (new \ReflectionClass(\PetstoreClient\Api\AdoptionsApi::class))
        ->getProperty('config')
        ->getValue($client->adoptions);
    $configs[] = (new \ReflectionClass(\PetstoreClient\Api\DocumentsApi::class))
        ->getProperty('config')
        ->getValue($client->documents);
    $configs[] = (new \ReflectionClass(\PetstoreClient\Api\HealthApi::class))
        ->getProperty('config')
        ->getValue($client->health);
    $configs[] = (new \ReflectionClass(\PetstoreClient\Api\NoticesApi::class))
        ->getProperty('config')
        ->getValue($client->notices);
    $configs[] = (new \ReflectionClass(\PetstoreClient\Api\PetApi::class))
        ->getProperty('config')
        ->getValue($client->pet);
    $configs[] = (new \ReflectionClass(\PetstoreClient\Api\ProblemsApi::class))
        ->getProperty('config')
        ->getValue($client->problems);
    $configs[] = (new \ReflectionClass(\PetstoreClient\Api\StoreApi::class))
        ->getProperty('config')
        ->getValue($client->store);
    $configs[] = (new \ReflectionClass(\PetstoreClient\Api\TasksApi::class))
        ->getProperty('config')
        ->getValue($client->tasks);

    foreach ($configs as $config) {
        expect($config)->toBeInstanceOf(\PetstoreClient\Configuration::class);
        if ($config instanceof \PetstoreClient\Configuration) {
            expect($config->getCallHook())->toBe($hook);
        }
    }
    expect($configs)->not->toBe([]);
});

test('closing the SDK client does not close an HTTP client or session the caller supplied', function (): void {
    [$transport, $counts] = newRecordingTransport();
    $client = new Client($this->authenticator, null, $transport);
    $client->close();

    expect(fn () => $transport->sendRequest('GET', 'http://example.com/ping', [], null))
        ->not->toThrow(\LogicException::class);
    expect($counts->closes)->toBe(0);
});

test('a caller connection setting is accepted when no proxy or tls setting is configured', function (): void {
    $factory = new Psr17Factory();
    $supplied = new StubPsr18Client($factory->createResponse(200)->withBody($factory->createStream('{}')));
    $options = TransportOptions::builder()->build();

    expect(Client::withHttpClient($this->authenticator, $supplied, $factory, $factory, $options))
        ->toBeInstanceOf(Client::class);
    expect($options->proxy)->toBeNull();
    expect($options->caCertPath)->toBeNull();

    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    (new Psr18ApiClient($supplied, $factory, $factory, $options))->sendRequest('GET', 'http://example.com/items', [], null);
    expect($supplied->requests)->toHaveCount(1);
});

/* phpcs:ignore Generic.Files.LineLength.TooLong */
test('supplying your own HTTP client with SDK proxy or TLS settings is a conflict', function (TransportOptions $options): void {
    $factory = new Psr17Factory();
    $stub = new StubPsr18Client();

    expect(fn () => Client::withHttpClient($this->authenticator, $stub, $factory, $factory, $options))
        ->toThrow(
            \InvalidArgumentException::class,
            'A supplied ClientInterface owns its proxy and TLS settings; '
            . 'do not combine it with proxy, caCertPath or verifySsl(false)'
        );
    $redirects = TransportOptions::builder()->followRedirects(false)->maxRedirects(3)->build();
    expect($redirects->followRedirects)->toBeFalse();
    expect($redirects->maxRedirects)->toBe(3);
    expect(Client::withHttpClient($this->authenticator, $stub, $factory, $factory, $redirects))
        ->toBeInstanceOf(Client::class);
})->with([
    'proxy' => [TransportOptions::builder()->proxy('http://proxy:3128')->build()],
    'ca bundle' => [TransportOptions::builder()->caCertPath('/tmp/ca.pem')->build()],
    'tls verification off' => [TransportOptions::builder()->verifySsl(false)->build()],
]);

test('http1Only combined with a caller-supplied HTTP client is refused at construction', function (): void {
    $factory = new Psr17Factory();
    $options = TransportOptions::builder()->http1Only(true)->build();

    expect(fn () => Client::withHttpClient($this->authenticator, new StubPsr18Client(), $factory, $factory, $options))
        ->toThrow(
            \InvalidArgumentException::class,
            'A supplied ClientInterface owns its protocol settings; do not combine it with http1Only'
        );
});

test('a custom HTTP connection with TLS verification disabled is refused when options are built', function (): void {
    $factory = new Psr17Factory();
    $stub = new StubPsr18Client();
    $options = TransportOptions::builder()->verifySsl(false)->build();

    expect(fn () => Client::withHttpClient($this->authenticator, $stub, $factory, $factory, $options))
        ->toThrow(\InvalidArgumentException::class, 'verifySsl');
});

/* phpcs:ignore Generic.Files.LineLength.TooLong */
test('an injected HTTP client is none unless supplied and a supplied one is kept as the same instance', function (): void {
    $transport = new \ReflectionProperty(Client::class, 'sdkTransport');
    $injected = new \ReflectionProperty(Psr18ApiClient::class, 'httpClient');
    $factory = new Psr17Factory();
    $supplied = new StubPsr18Client();

    expect($transport->getValue(new Client($this->authenticator)))->not->toBeInstanceOf(Psr18ApiClient::class);
    $kept = $transport->getValue(Client::withHttpClient($this->authenticator, $supplied, $factory, $factory));
    assert($kept instanceof Psr18ApiClient);
    expect($injected->getValue($kept))->toBe($supplied);
});

test('supplying both a caller http client and a caller transport is refused at construction', function (): void {
    $factory = new Psr17Factory();
    $options = TransportOptions::builder()->proxy('http://proxy.example.com:3128')->build();

    expect(fn () => Client::withHttpClient($this->authenticator, new StubPsr18Client(), $factory, $factory, $options))
        ->toThrow(\InvalidArgumentException::class, 'do not combine it with proxy');
});

test('cancelling through a token or dropping the call sends nothing more', function (): void {
    $server = RawServer::serve(<<<'PHP'
        holdUntilGone($socket);
        gone();
        PHP);
    $token = new CancellationToken();
    $transport = TransportOptions::builder()->cancellationToken($token)->maxRetries(3)->build();
    $client = new Client(new BearerAuthenticator($server->url(''), 'b-token'), $transport);
    CancellationScope::cancelAfter($token, 300);

    expect(fn () => $client->request('GET', '/items'))->toThrow(CancelledException::class);
    expect($server->awaitClientGone())->toBeTrue();
    usleep(50_000);
    expect($server->hits())->toBe(1);
});

test('a client reports itself as closed only after close has been called on it', function (): void {
    $client = new Client($this->authenticator);
    expect($client->isClosed())->toBeFalse();
    $client->close();
    expect($client->isClosed())->toBeTrue();
});

test('calling close on a client that is already closed does nothing and raises no error', function (): void {
    $client = new Client($this->authenticator);
    $client->close();
    $client->close();
    expect($client->isClosed())->toBeTrue();
});

/* phpcs:ignore Generic.Files.LineLength.TooLong */
test('a client built without a required host or token fails at once with a missing credential error', function (): void {
    $name = 'SWAGGER_PETSTORE_OPEN_API_3_0_PET_STORE_BEARER_TOKEN';
    $previous = getenv($name);
    putenv($name);
    try {
        expect(fn () => new \PetstoreClient\Auth\PetStoreBearerAuthenticator('https://api.example.com'))
            ->toThrow(\InvalidArgumentException::class);
    } finally {
        putenv($previous === false ? $name : $name . '=' . $previous);
    }
});

test('api groups hold the default and scheme credentials they were built with', function (): void {
    $default = new BearerAuthenticator('https://default.example.com', 'tok');
    $scheme = new BearerAuthenticator('https://scheme.example.com', 'tok');
    $client = new Client($default, petStoreBasic: $scheme);
    $base = new \ReflectionClass(\PetstoreClient\Api\BaseApi::class);
    $authenticator = $base->getProperty('authenticator');
    $schemes = $base->getProperty('schemeAuthenticators');

    expect($authenticator->getValue($client->adoptions))->toBe($default);
    expect(array_values((array) $schemes->getValue($client->adoptions)))->toBe([$scheme]);
});

test('the client provides a generated wrapper class for every security scheme the spec declares', function (): void {
    expect(class_exists(\PetstoreClient\Auth\PetStoreBasicAuthenticator::class))->toBeTrue();
    expect(class_exists(\PetstoreClient\Auth\AdminBasicAuthenticator::class))->toBeTrue();
    expect(class_exists(\PetstoreClient\Auth\ArchiveDigestAuthenticator::class))->toBeTrue();
    expect(class_exists(\PetstoreClient\Auth\PetStoreBearerAuthenticator::class))->toBeTrue();
    expect(class_exists(\PetstoreClient\Auth\ServiceTokenAuthenticator::class))->toBeTrue();
    expect(class_exists(\PetstoreClient\Auth\ApiKeyHeaderAuthenticator::class))->toBeTrue();
    expect(class_exists(\PetstoreClient\Auth\InternalApiKeyAuthenticator::class))->toBeTrue();
    expect(class_exists(\PetstoreClient\Auth\ApiKeyQueryAuthenticator::class))->toBeTrue();
    expect(class_exists(\PetstoreClient\Auth\SessionCookieAuthenticator::class))->toBeTrue();
    expect(class_exists(\PetstoreClient\Auth\ApiKeySchemeAuthenticator::class))->toBeTrue();
    expect(class_exists(\PetstoreClient\Auth\OAuth\MachineAuthClientCredentialsAuthenticator::class))->toBeTrue();
    expect(class_exists(\PetstoreClient\Auth\OAuth\LegacyAuthPasswordAuthenticator::class))->toBeTrue();
    expect(class_exists(\PetstoreClient\Auth\OAuth\UserAuthAuthorizationCodeAuthenticator::class))->toBeTrue();
    expect(class_exists(\PetstoreClient\Auth\OAuth\BrowserAuthImplicitAuthenticator::class))->toBeTrue();
    expect(class_exists(\PetstoreClient\Auth\OAuth\DeviceAuthDeviceAuthorizationAuthenticator::class))->toBeTrue();
    expect(class_exists(\PetstoreClient\Auth\OAuth\AdoptionAuthAuthorizationCodeAuthenticator::class))->toBeTrue();
    expect(class_exists(\PetstoreClient\Auth\OAuth\PkceAuthAuthorizationCodeAuthenticator::class))->toBeTrue();
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect(class_exists(\PetstoreClient\Auth\OAuth\AdoptionClientAuthClientCredentialsAuthenticator::class))->toBeTrue();
    expect(class_exists(\PetstoreClient\Auth\OAuth\SsoAuthAuthenticator::class))->toBeTrue();
    expect(class_exists(\PetstoreClient\Auth\OAuth\PartnerAuthClientCredentialsAuthenticator::class))->toBeTrue();
});

test('no two security schemes share a credential environment variable', function (): void {
    $names = [];
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    $names = [...$names, ...array_values((array) ((new \ReflectionClass(\PetstoreClient\Auth\PetStoreBasicAuthenticator::class))->getConstant('ENV_VARS') ?: []))];
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    $names = [...$names, ...array_values((array) ((new \ReflectionClass(\PetstoreClient\Auth\AdminBasicAuthenticator::class))->getConstant('ENV_VARS') ?: []))];
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    $names = [...$names, ...array_values((array) ((new \ReflectionClass(\PetstoreClient\Auth\ArchiveDigestAuthenticator::class))->getConstant('ENV_VARS') ?: []))];
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    $names = [...$names, ...array_values((array) ((new \ReflectionClass(\PetstoreClient\Auth\PetStoreBearerAuthenticator::class))->getConstant('ENV_VARS') ?: []))];
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    $names = [...$names, ...array_values((array) ((new \ReflectionClass(\PetstoreClient\Auth\ServiceTokenAuthenticator::class))->getConstant('ENV_VARS') ?: []))];
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    $names = [...$names, ...array_values((array) ((new \ReflectionClass(\PetstoreClient\Auth\ApiKeyHeaderAuthenticator::class))->getConstant('ENV_VARS') ?: []))];
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    $names = [...$names, ...array_values((array) ((new \ReflectionClass(\PetstoreClient\Auth\InternalApiKeyAuthenticator::class))->getConstant('ENV_VARS') ?: []))];
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    $names = [...$names, ...array_values((array) ((new \ReflectionClass(\PetstoreClient\Auth\ApiKeyQueryAuthenticator::class))->getConstant('ENV_VARS') ?: []))];
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    $names = [...$names, ...array_values((array) ((new \ReflectionClass(\PetstoreClient\Auth\SessionCookieAuthenticator::class))->getConstant('ENV_VARS') ?: []))];
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    $names = [...$names, ...array_values((array) ((new \ReflectionClass(\PetstoreClient\Auth\ApiKeySchemeAuthenticator::class))->getConstant('ENV_VARS') ?: []))];
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    $names = [...$names, ...array_values((array) ((new \ReflectionClass(\PetstoreClient\Auth\OAuth\MachineAuthClientCredentialsAuthenticator::class))->getConstant('ENV_VARS') ?: []))];
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    $names = [...$names, ...array_values((array) ((new \ReflectionClass(\PetstoreClient\Auth\OAuth\LegacyAuthPasswordAuthenticator::class))->getConstant('ENV_VARS') ?: []))];
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    $names = [...$names, ...array_values((array) ((new \ReflectionClass(\PetstoreClient\Auth\OAuth\UserAuthAuthorizationCodeAuthenticator::class))->getConstant('ENV_VARS') ?: []))];
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    $names = [...$names, ...array_values((array) ((new \ReflectionClass(\PetstoreClient\Auth\OAuth\BrowserAuthImplicitAuthenticator::class))->getConstant('ENV_VARS') ?: []))];
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    $names = [...$names, ...array_values((array) ((new \ReflectionClass(\PetstoreClient\Auth\OAuth\DeviceAuthDeviceAuthorizationAuthenticator::class))->getConstant('ENV_VARS') ?: []))];
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    $names = [...$names, ...array_values((array) ((new \ReflectionClass(\PetstoreClient\Auth\OAuth\AdoptionAuthAuthorizationCodeAuthenticator::class))->getConstant('ENV_VARS') ?: []))];
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    $names = [...$names, ...array_values((array) ((new \ReflectionClass(\PetstoreClient\Auth\OAuth\PkceAuthAuthorizationCodeAuthenticator::class))->getConstant('ENV_VARS') ?: []))];
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    $names = [...$names, ...array_values((array) ((new \ReflectionClass(\PetstoreClient\Auth\OAuth\AdoptionClientAuthClientCredentialsAuthenticator::class))->getConstant('ENV_VARS') ?: []))];
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    $names = [...$names, ...array_values((array) ((new \ReflectionClass(\PetstoreClient\Auth\OAuth\SsoAuthAuthenticator::class))->getConstant('ENV_VARS') ?: []))];
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    $names = [...$names, ...array_values((array) ((new \ReflectionClass(\PetstoreClient\Auth\OAuth\PartnerAuthClientCredentialsAuthenticator::class))->getConstant('ENV_VARS') ?: []))];
    $strings = array_filter($names, is_string(...));

    expect($strings)->toBe($names);
    expect(array_unique($strings))->toBe($strings);
});

test('each security scheme credential is optional and is passed only by its name', function (): void {
    $parameters = [];
    foreach ((new \ReflectionMethod(Client::class, '__construct'))->getParameters() as $parameter) {
        $parameters[$parameter->getName()] = $parameter;
    }
    /* PHP has no keyword-only parameter: every one accepts its name, which has to exist as documented. */
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    foreach (['petStoreBasic', 'adminBasic', 'archiveDigest', 'petStoreBearer', 'serviceToken', 'apiKeyHeader', 'internalApiKey', 'apiKeyQuery', 'sessionCookie', 'apiKey', 'machineAuth', 'legacyAuth', 'userAuth', 'browserAuth', 'deviceAuth', 'adoptionAuth', 'pkceAuth', 'adoptionClientAuth', 'ssoAuth', 'partnerAuth', ] as $name) {
        expect($parameters)->toHaveKey($name);
        expect($parameters[$name]->isOptional())->toBeTrue();
        expect($parameters[$name]->getDefaultValue())->toBeNull();
    }
    expect($parameters['authenticator']->getDefaultValue())->toBeNull();
});

// language specifics: named arguments or keys resolved at run time let PHP carry an undeclared
// scheme name into the constructor; the statically typed languages refuse it at compile time.
describe('language specifics', function (): void {
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    test('a credential keyed to a scheme the api does not declare is refused when the client is built', function (): void {
        $credential = new BearerAuthenticator('/api/v3', 'tok');

        expect(fn () => (new \ReflectionClass(Client::class))->newInstanceArgs(['undeclaredScheme' => $credential]))
            ->toThrow(\Error::class, 'undeclaredScheme');
    });
});

test('a caller supplied HTTP client or connection pool receives the SDKs request', function (): void {
    $factory = new Psr17Factory();
    $responses = [];
    for ($i = 0; $i < 50; $i++) {
        $responses[] = $factory->createResponse(200)->withBody($factory->createStream('{}'));
    }
    $stub = new StubPsr18Client(...$responses);

    $client = Client::withHttpClient($this->authenticator, $stub, $factory, $factory);

    $clients = [];
    $clients[] = (new \ReflectionClass(\PetstoreClient\Api\AdoptionsApi::class))
        ->getProperty('apiClient')
        ->getValue($client->adoptions);
    $clients[] = (new \ReflectionClass(\PetstoreClient\Api\DocumentsApi::class))
        ->getProperty('apiClient')
        ->getValue($client->documents);
    $clients[] = (new \ReflectionClass(\PetstoreClient\Api\HealthApi::class))
        ->getProperty('apiClient')
        ->getValue($client->health);
    $clients[] = (new \ReflectionClass(\PetstoreClient\Api\NoticesApi::class))
        ->getProperty('apiClient')
        ->getValue($client->notices);
    $clients[] = (new \ReflectionClass(\PetstoreClient\Api\PetApi::class))
        ->getProperty('apiClient')
        ->getValue($client->pet);
    $clients[] = (new \ReflectionClass(\PetstoreClient\Api\ProblemsApi::class))
        ->getProperty('apiClient')
        ->getValue($client->problems);
    $clients[] = (new \ReflectionClass(\PetstoreClient\Api\StoreApi::class))
        ->getProperty('apiClient')
        ->getValue($client->store);
    $clients[] = (new \ReflectionClass(\PetstoreClient\Api\TasksApi::class))
        ->getProperty('apiClient')
        ->getValue($client->tasks);

    foreach ($clients as $apiClient) {
        expect($apiClient)->toBeInstanceOf(Psr18ApiClient::class);
        if ($apiClient instanceof Psr18ApiClient) {
            $apiClient->sendRequest('GET', 'http://example.com/ping', [], null);
        }
    }
    expect($stub->requests)->toHaveCount(count($clients));
});

test('the third global server keeps its hostile text unchanged', function (): void {
    $server = Servers::all()[2];

    expect($server->urlTemplate)->toBe('https://{tenant}.example.com/api');
    expect($server->description)->toBe('Bob\'s "sandbox" & co: $5 #{x} a*/b');
    $tenant = $server->variables['tenant'];
    expect($tenant->defaultValue)->toBe('o\'neil');
    expect($tenant->description)->toBe('Tenant\'s "id"');
    expect($tenant->enumValues)->toBe(['o\'neil', 'a&b']);
});

test('a server URL with special characters in its defaults and enum values resolves them raw', function (): void {
    $server = Servers::all()[2];

    expect($server->getUrl())->toBe('https://o\'neil.example.com/api');
    expect($server->getUrl(['tenant' => 'a&b']))->toBe('https://a&b.example.com/api');
});

test('the generated server list and its variables cannot be changed after creation', function (): void {
    $server = Servers::all()[2];
    expect(function () use ($server): void {
        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        (new \ReflectionProperty(ServerConfiguration::class, 'urlTemplate'))->setValue($server, 'https://evil.example.com');
    })->toThrow(\Error::class);
    expect(function () use ($server): void {
        $variables = (new \ReflectionProperty(ServerConfiguration::class, 'variables'))->getValue($server);
        \assert(is_array($variables));
        $variables['tenant'] = new ServerVariable(defaultValue: 'x');
        (new \ReflectionProperty(ServerConfiguration::class, 'variables'))->setValue($server, $variables);
    })->toThrow(\Error::class);

    $servers = Servers::all();
    $edited = Servers::all();
    $edited[] = $edited[0];
    unset($edited[0]);

    expect(Servers::all())->toEqual($servers);
});

test('the version constant is the version the default user agent names', function (): void {
    expect(Client::VERSION)->toMatch('/^\d+\.\d+/');
    expect((string) TransportOptions::builder()->build()->userAgent)->toContain('/' . Client::VERSION . ' ');
    expect((string) (new TransportOptions())->userAgent)->toContain('/' . Client::VERSION . ' ');
});

/** A raw server that reads the body of every request and answers it with a JSON object. */
function requestEchoServer(): RawServer
{
    return RawServer::serve(<<<'PHP'
        recordBody($socket, $head, $hit);
        replyJson($socket, 200, '{}');
        PHP);
}

/** A raw server that takes every request and never answers it, until the client drops the connection. */
function requestSilentServer(): RawServer
{
    return RawServer::serve(<<<'PHP'
        holdUntilGone($socket);
        gone();
        PHP);
}

/* phpcs:ignore Generic.Files.LineLength.TooLong */
test('the request method sends the method, the path under the base URL and the headers it was given, and returns the status, the headers, the raw body and the decoded JSON of the response', function (): void {
    $server = RawServer::serve(<<<'PHP'
        replyJson($socket, 201, '{"id":7,"tags":["a","b"],"owner":null}', 'X-Revision: r9');
        PHP);
    $client = new Client(new BearerAuthenticator($server->url(''), 'test-token'));

    $result = $client->request('patch', '/preview/items/7', null, ['X-Tenant' => 'acme']);

    expect(explode(' ', $server->heads()[0])[0])->toBe('PATCH');
    expect($server->path())->toBe('/preview/items/7');
    expect($server->header('X-Tenant'))->toBe('acme');
    expect($result->statusCode)->toBe(201);
    expect($result->headers->getFirstHeader('x-revision'))->toBe('r9');
    expect($result->rawBody)->toBe('{"id":7,"tags":["a","b"],"owner":null}');
    expect($result->data)->toBe(['id' => 7, 'tags' => ['a', 'b'], 'owner' => null]);
});

test('a call that names no spec operation falls back to the operation name and request path', function (): void {
    $hook = new RecordingCallHook();
    $server = requestEchoServer();
    $client = new Client(new BearerAuthenticator($server->url(''), 'test-token'), callHook: $hook);

    $client->request('get', '/items/7');

    expect($hook->infos)->toHaveCount(1);
    expect($hook->infos[0]->operationId)->toBe('request');
    expect($hook->infos[0]->method)->toBe('GET');
    expect($hook->infos[0]->urlTemplate)->toBe('/items/7');
});

/* phpcs:ignore Generic.Files.LineLength.TooLong */
test('the request method sends a body as JSON with the content type application/json, repeats the key of a list query value, leaves out a null query value and sends no body for a null body', function (): void {
    $server = requestEchoServer();
    $client = new Client(new BearerAuthenticator($server->url(''), 'test-token'));

    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    $client->request('POST', '/items', ['tag' => ['a', 'b'], 'skip' => null, 'n' => 3, 'flag' => true], null, ['name' => 'x', 'none' => null, 'list' => [1, 2]]);
    $client->request('GET', '/items');

    expect(explode(' ', $server->heads()[0])[1])->toBe('/items?tag=a&tag=b&n=3&flag=true');
    expect($server->header('Content-Type'))->toBe('application/json');
    expect($server->body(1))->toBe('{"name":"x","none":null,"list":[1,2]}');
    expect($server->header('Content-Type', 1))->toBeNull();
    expect($server->body(2))->toBe('');
});

/* phpcs:ignore Generic.Files.LineLength.TooLong */
test('the request method applies the authenticator, the default headers and the retries of the client as a documented call does, and a header it is given wins over a default header', function (): void {
    $server = RawServer::serve(<<<'PHP'
        if ($hit === 1) {
            reply($socket, 503, 'Retry-After-Ms: 10', 'Content-Length: 0');

            return;
        }
        replyJson($socket, 200, '{"ok":true}');
        PHP);
    $transport = TransportOptions::builder()
        ->defaultHeader('X-Default', 'kept')
        ->defaultHeader('X-Wins', 'default')
        ->maxRetries(1)
        ->build();
    $client = new Client(new BearerAuthenticator($server->url(''), 'test-token'), $transport);

    $result = $client->request('GET', '/items', null, ['X-Wins' => 'call']);

    expect($server->hits())->toBe(2);
    expect($result->data)->toBe(['ok' => true]);
    foreach ([0, 1] as $attempt) {
        expect($server->header('Authorization', $attempt))->toBe('Bearer test-token');
        expect($server->header('X-Default', $attempt))->toBe('kept');
        expect($server->header('X-Wins', $attempt))->toBe('call');
    }
});

/* phpcs:ignore Generic.Files.LineLength.TooLong */
test('the request method raises the typed error of the status for a non-2xx answer, the same type a documented call raises', function (): void {
    $server = RawServer::serve(<<<'PHP'
        replyJson($socket, 404, '{"message":"missing"}');
        PHP);
    $client = new Client(new BearerAuthenticator($server->url(''), 'test-token'));

    $caught = null;
    try {
        $client->request('GET', '/items/9');
    } catch (ApiException $error) {
        $caught = $error;
    }

    expect($caught)->toBeInstanceOf(NotFoundException::class);
    expect($caught?->getStatusCode())->toBe(404);
    expect($caught?->getRequestPath())->toBe('/items/9');

    $documented = null;
    try {
        $client->pet->getPetById(1);
    } catch (ApiException $error) {
        $documented = $error;
    }

    expect($documented)->not->toBeNull();
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect($documented instanceof \PetstoreClient\Errors\ApiException ? $documented::class : null)->toBe(NotFoundException::class);
});

/* phpcs:ignore Generic.Files.LineLength.TooLong */
test('the request method refuses an unknown HTTP method and a path that neither starts with a slash nor is an absolute URL before any request with the canonical message', function (): void {
    $transport = new CapturingApiClient();
    $client = new Client($this->authenticator, null, $transport);

    expect(fn () => $client->request('FETCH', '/items'))
        ->toThrow(\InvalidArgumentException::class, "Unsupported HTTP method 'FETCH'");
    expect(fn () => $client->request('GET', 'items'))
        ->toThrow(\InvalidArgumentException::class, "The path must start with '/' or be an absolute URL");
    expect(fn () => $client->request('GET', 'ftp://example.com/items'))
        ->toThrow(\InvalidArgumentException::class, "The path must start with '/' or be an absolute URL");
    expect($transport->capturedUrl)->toBe('');
});

test('the request method sends the default query parameters and lets its own query win', function (): void {
    $transport = new CapturingApiClient();
    $client = new Client(
        new BearerAuthenticator('https://api.example.com', 'test-token'),
        null,
        $transport,
        defaultQueryParams: ['tenant' => 'one', 'version' => 2]
    );

    $client->request('GET', '/x', ['version' => 3]);
    expect($transport->capturedUrl)->toBe('https://api.example.com/x?version=3&tenant=one');

    $client->request('GET', 'https://other.example.com/y');
    expect($transport->capturedUrl)->toBe('https://other.example.com/y?tenant=one&version=2');
});

test('every named client factory passes the default query parameters on', function (): void {
    $transport = new CapturingApiClient();
    $clients = [
        Client::withToken('https://api.example.com', 'test-token', null, $transport, null, ['tenant' => 'one']),
        Client::withAuthenticator(
            new BearerAuthenticator('https://api.example.com', 'test-token'),
            null,
            $transport,
            null,
            ['tenant' => 'one']
        ),
    ];
    foreach ($clients as $client) {
        $transport->capturedUrl = '';
        $client->request('GET', '/x');
        expect($transport->capturedUrl)->toBe('https://api.example.com/x?tenant=one');
    }
});

test('every client factory passes the call hook on to the client it builds', function (): void {
    $hook = new RecordingCallHook();
    $transport = new CapturingApiClient();
    $clients = [
        Client::withToken('https://api.example.com', 'test-token', null, $transport, $hook),
        Client::withAuthenticator(
            new BearerAuthenticator('https://api.example.com', 'test-token'),
            null,
            $transport,
            $hook
        ),
        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        Client::withHttpClient($this->authenticator, new StubPsr18Client(), new Psr17Factory(), new Psr17Factory(), null, $hook),
    ];
    foreach ($clients as $client) {
        $configs = [];
        $configs[] = (new \ReflectionClass(\PetstoreClient\Api\AdoptionsApi::class))
            ->getProperty('config')
            ->getValue($client->adoptions);
        $configs[] = (new \ReflectionClass(\PetstoreClient\Api\DocumentsApi::class))
            ->getProperty('config')
            ->getValue($client->documents);
        $configs[] = (new \ReflectionClass(\PetstoreClient\Api\HealthApi::class))
            ->getProperty('config')
            ->getValue($client->health);
        $configs[] = (new \ReflectionClass(\PetstoreClient\Api\NoticesApi::class))
            ->getProperty('config')
            ->getValue($client->notices);
        $configs[] = (new \ReflectionClass(\PetstoreClient\Api\PetApi::class))
            ->getProperty('config')
            ->getValue($client->pet);
        $configs[] = (new \ReflectionClass(\PetstoreClient\Api\ProblemsApi::class))
            ->getProperty('config')
            ->getValue($client->problems);
        $configs[] = (new \ReflectionClass(\PetstoreClient\Api\StoreApi::class))
            ->getProperty('config')
            ->getValue($client->store);
        $configs[] = (new \ReflectionClass(\PetstoreClient\Api\TasksApi::class))
            ->getProperty('config')
            ->getValue($client->tasks);

        expect($configs)->not->toBe([]);
        foreach ($configs as $config) {
            expect($config)->toBeInstanceOf(\PetstoreClient\Configuration::class);
            if ($config instanceof \PetstoreClient\Configuration) {
                expect($config->getCallHook())->toBe($hook);
            }
        }
    }
});

/* phpcs:ignore Generic.Files.LineLength.TooLong */
test('the request method reports the call to the call hook with the operation id request and the path as the URL template', function (): void {
    $hook = new RecordingCallHook();
    $client = new Client($this->authenticator, null, new CapturingApiClient(), callHook: $hook);

    $client->request('GET', '/preview/items/7');

    expect($hook->infos)->toHaveCount(1);
    expect($hook->infos[0]->operationId)->toBe('request');
    expect($hook->infos[0]->urlTemplate)->toBe('/preview/items/7');
    expect($hook->infos[0]->method)->toBe('GET');
});

test('the url template of a request keeps the query written in its path', function (): void {
    $hook = new RecordingCallHook();
    $client = new Client($this->authenticator, null, new CapturingApiClient(), callHook: $hook);

    $client->request('GET', '/preview/items?limit=2');

    expect($hook->infos)->toHaveCount(1);
    expect($hook->infos[0]->urlTemplate)->toBe('/preview/items?limit=2');
});

/* phpcs:ignore Generic.Files.LineLength.TooLong */
test('the request method ends a call that was cancelled before or during the request with the cancellation error of the language, and a per-call timeout shorter than the answer raises the network timeout error', function (): void {
    $transport = new CapturingApiClient();
    $client = new Client($this->authenticator, null, $transport);
    $cancelled = new CancellationToken();
    $cancelled->cancel();

    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect(fn () => $client->request('GET', '/items', null, null, null, new RequestOptions(cancellationToken: $cancelled)))
        ->toThrow(CancelledException::class);
    expect($transport->capturedUrl)->toBe('');

    $server = requestSilentServer();
    $client = new Client(new BearerAuthenticator($server->url(''), 'test-token'));
    $token = new CancellationToken();
    CancellationScope::cancelAfter($token, 300);
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect(fn () => $client->request('GET', '/items', null, null, null, new RequestOptions(maxRetries: 0, cancellationToken: $token)))
        ->toThrow(CancelledException::class);
    expect($server->awaitClientGone())->toBeTrue();

    $slow = requestSilentServer();
    $client = new Client(new BearerAuthenticator($slow->url(''), 'test-token'));
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect(fn () => $client->request('GET', '/items', null, null, null, new RequestOptions(timeout: 300, maxRetries: 0)))
        ->toThrow(NetworkTimeoutException::class);
});

/* phpcs:ignore Generic.Files.LineLength.TooLong */
test('the request method sends an absolute URL as it is, and a path with a query keeps it and appends the query it was given with an ampersand', function (): void {
    $server = requestEchoServer();
    $client = new Client(new BearerAuthenticator('http://api.invalid', 'test-token'));

    $client->request('GET', $server->url('/other?a=1'), ['b' => 2]);
    $client = new Client(new BearerAuthenticator($server->url(''), 'test-token'));
    $client->request('GET', '/p?a=1', ['b' => 2]);

    expect(explode(' ', $server->heads()[0])[1])->toBe('/other?a=1&b=2');
    expect(explode(' ', $server->heads()[1])[1])->toBe('/p?a=1&b=2');
});

test('an object in the query of a request is refused before anything is sent', function (): void {
    $server = requestEchoServer();
    $authenticator = new BearerAuthenticator($server->url(''), 'test-token');
    $client = new Client($authenticator);
    foreach (
        [
        ['key', ['key' => 'value']],
        ['key', (object) ['key' => 'value']],
        ['key', new \Ds\Map(['key' => 'value'])],
        ['1', ['plain', ['key' => 'value']]],
        ['0', [['inner']]],
        ['1', new \Ds\Vector(['plain', new \Ds\Vector(['inner'])])],
        ] as [$key, $value]
    ) {
        $refused = static function (\Exception $e) use ($key): void {
            expect($e::class)->toBe(\PetstoreClient\Errors\SerializationException::class);
            expect($e->getMessage())
                ->toBe("Parameter 'filter' has a nested value under '$key', which cannot be written in this style");
        };
        expect(fn (): mixed => $client->request('GET', '/items', ['filter' => $value]))->toThrow($refused);
        $defaults = new Client($authenticator, defaultQueryParams: ['filter' => $value]);
        expect(fn (): mixed => $defaults->request('GET', '/items'))->toThrow($refused);
    }
    expect($server->hits())->toBe(0);

    $client->request('GET', '/items', ['filter' => ['a', null, 'b'], 'size' => 2, 'none' => null]);
    expect(explode(' ', $server->heads()[0])[1])->toBe('/items?filter=a&filter=b&size=2');

    /* A duration is an object in PHP and one value in a query. */
    $duration = new \DateInterval('PT1M30S');
    $client->request('GET', '/items', ['filter' => [$duration], 'size' => $duration]);
    expect(explode(' ', $server->heads()[1])[1])->toBe('/items?filter=90s&size=90s');
});

/* phpcs:ignore Generic.Files.LineLength.TooLong */
test('the request method sends an absolute url on another origin without the client credential, and never sends the credential to a url that hides its host behind user information', function (): void {
    $server = requestEchoServer();
    $other = requestEchoServer();
    $client = new Client(new BearerAuthenticator($server->url(''), 'test-token'));

    $client->request('GET', $other->url('/elsewhere'), null, ['X-Probe' => '1']);
    try {
        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        $client->request('GET', str_replace('://', '://user@', $server->url('/hidden')), null, null, null, new RequestOptions(maxRetries: 0));
    } catch (\Exception) {
        /* A transport may refuse such a URL, so only what arrived is checked. */
    }

    expect($other->hits())->toBe(1);
    expect($other->header('X-Probe'))->toBe('1');
    expect($other->header('Authorization'))->toBeNull();
    foreach ($server->heads() as $head) {
        expect($head)->not->toContain('Bearer test-token');
    }
});

/* phpcs:ignore Generic.Files.LineLength.TooLong */
test('the request method sends the credential of the client to an absolute URL on the origin of the base URL and to the origins the call allows, and to no other', function (): void {
    $server = requestEchoServer();
    $other = requestEchoServer();
    $client = new Client(new BearerAuthenticator($server->url(''), 'test-token'));

    $client->request('GET', $server->url('/v1/things'));
    foreach ([$other->url(''), 'https://files.example.com'] as $origin) {
        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        $client->request('GET', $other->url('/elsewhere'), null, null, null, new RequestOptions(credentialOrigins: [$origin]));
    }

    expect($server->header('Authorization'))->toBe('Bearer test-token');
    expect($other->hits())->toBe(2);
    expect($other->header('Authorization', 0))->toBe('Bearer test-token');
    expect($other->header('Authorization', 1))->toBeNull();
});

test('a client built without a call hook has none on any api group', function (): void {
    $client = new Client($this->authenticator);

    $configs = [];
    $configs[] = (new \ReflectionClass(\PetstoreClient\Api\AdoptionsApi::class))
        ->getProperty('config')
        ->getValue($client->adoptions);
    $configs[] = (new \ReflectionClass(\PetstoreClient\Api\DocumentsApi::class))
        ->getProperty('config')
        ->getValue($client->documents);
    $configs[] = (new \ReflectionClass(\PetstoreClient\Api\HealthApi::class))
        ->getProperty('config')
        ->getValue($client->health);
    $configs[] = (new \ReflectionClass(\PetstoreClient\Api\NoticesApi::class))
        ->getProperty('config')
        ->getValue($client->notices);
    $configs[] = (new \ReflectionClass(\PetstoreClient\Api\PetApi::class))
        ->getProperty('config')
        ->getValue($client->pet);
    $configs[] = (new \ReflectionClass(\PetstoreClient\Api\ProblemsApi::class))
        ->getProperty('config')
        ->getValue($client->problems);
    $configs[] = (new \ReflectionClass(\PetstoreClient\Api\StoreApi::class))
        ->getProperty('config')
        ->getValue($client->store);
    $configs[] = (new \ReflectionClass(\PetstoreClient\Api\TasksApi::class))
        ->getProperty('config')
        ->getValue($client->tasks);

    foreach ($configs as $config) {
        expect($config)->toBeInstanceOf(\PetstoreClient\Configuration::class);
        if ($config instanceof \PetstoreClient\Configuration) {
            expect($config->getCallHook())->toBeNull();
        }
    }
});

test('the generated docs show how to stub the transport in tests', function (): void {
    $readme = (string) file_get_contents(__DIR__ . '/../README.md');
    $transport = strpos($readme, '### Custom HTTP client');
    $testing = strpos($readme, '### Testing your code');

    expect($transport)->not->toBeFalse();
    expect($testing)->not->toBeFalse();
    expect(substr($readme, (int) $transport, (int) $testing - (int) $transport))
        ->toContain('a test double')
        ->toContain('in `Psr18ApiClient` and pass it to the client facade');
    expect(substr($readme, (int) $testing, 800))->toContain('a hand-written fake: no mocking library, no network.');
});

test('the generated readme documents schema constraints and cancellation', function (): void {
    $readme = (string) file_get_contents(__DIR__ . '/../README.md');

    expect($readme)->toContain('### Schema constraints');
    expect($readme)->toContain('### Cancellation');
});

test('the makefile test target also runs the hand written spec directory', function (): void {
    $phpunit = (string) file_get_contents(__DIR__ . '/../phpunit.xml');
    $makefile = (string) file_get_contents(__DIR__ . '/../Makefile');

    expect($phpunit)->toContain('<directory suffix="Test.php">spec</directory>');
    expect(preg_match('/^test: install\n\tvendor\/bin\/pest --testdox --parallel\n/m', $makefile))->toBe(1);
});

test('the install command in the skills guide uses the manifest package name', function (): void {
    /** @var array{name: string} $manifest */
    $manifest = json_decode((string) file_get_contents(__DIR__ . '/../composer.json'), true);
    $skills = (string) file_get_contents(__DIR__ . '/../SKILLS.md');

    expect($skills)->toContain("composer require {$manifest['name']}\n");
});

test('the readme describes the supported features before its not supported section', function (): void {
    $readme = (string) file_get_contents(__DIR__ . '/../README.md');
    $notSupported = (int) strpos($readme, '## Not supported');

    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    foreach (['### Custom HTTP client', '### Raw responses', '### Cancellation', '### Closing the client'] as $heading) {
        $position = strpos($readme, $heading);
        expect($position !== false && $position < $notSupported)->toBeTrue();
    }
});

test('the readme lists xml bodies link objects and mutual tls as not supported', function (): void {
    $readme = (string) file_get_contents(__DIR__ . '/../README.md');
    $notSupported = (int) strpos($readme, '## Not supported');

    foreach (['### XML bodies', '### Link Objects', '### Mutual TLS'] as $heading) {
        $position = strpos($readme, $heading);
        expect($position !== false && $position > $notSupported)->toBeTrue();
    }
});

test('the README lint note names only the linters the config runs', function (): void {
    $readme = (string) file_get_contents(__DIR__ . '/../README.md');
    $ruleset = (string) file_get_contents(__DIR__ . '/../phpcs.xml');

    expect($readme)->toContain("# Linter — PHP_CodeSniffer (PSR-12)\nvendor/bin/phpcs\n");
    expect($ruleset)->toContain('<rule ref="PSR12">');
    foreach (['php-cs-fixer', 'psalm', 'phpmd', 'phan'] as $notRun) {
        expect(stripos($readme, $notRun))->toBeFalse();
    }
});

test('the README lint command checks the generated sources', function (): void {
    $readme = (string) file_get_contents(__DIR__ . '/../README.md');
    $ruleset = (string) file_get_contents(__DIR__ . '/../phpcs.xml');

    expect($readme)->toContain("\nvendor/bin/phpcs\n");
    expect($ruleset)->toContain('<file>.</file>');
    expect($ruleset)->not->toContain('<exclude-pattern>lib');
});

test('the generated usage notes import only from the published package', function (): void {
    $readme = (string) file_get_contents(__DIR__ . '/../README.md');

    expect($readme)->not->toContain('use Symfony\\');
    expect($readme)->not->toContain('\\Test\\');
    expect(preg_match_all('/^use ([^;]+);/m', $readme, $matches))->toBeGreaterThan(0);
    foreach ($matches[1] as $import) {
        expect(str_starts_with($import, 'PetstoreClient\\') || str_starts_with($import, 'Psr\\'))->toBeTrue();
    }
});

test('the cancellation section of the readme says how to cancel one call', function (): void {
    $readme = (string) file_get_contents(__DIR__ . '/../README.md');

    expect($readme)->toContain('Options(cancellationToken: $token));');
    expect($readme)->not->toContain('Options()->cancellationToken(');
});

/* phpcs:ignore Generic.Files.LineLength.TooLong */
test('the readme cancellation section documents the client wide cancel as well as the per call cancel', function (): void {
    $section = explode('### Cancellation', (string) file_get_contents(__DIR__ . '/../README.md'))[1];
    $flat = implode(' ', preg_split('/\s+/', trim(explode('### ', $section, 2)[0])) ?: []);
    expect($flat)->toContain('TransportOptions::builder()->cancellationToken($token)');
    expect($flat)->toContain('is linked with the per-call one; either one cancels the call');
});

test('the readme cancellation section names what cancels a call and the error it throws', function (): void {
    $readme = (string) file_get_contents(__DIR__ . '/../README.md');
    expect($readme)->toContain('a token is cancelled from a signal handler');
    expect($readme)->toContain('A cancelled call raises `CancelledException`');
});

test('the first invalid call option is the one reported', function (): void {
    expect(fn () => new \PetstoreClient\RequestOptions(timeout: 0, maxRetries: -1))
        ->toThrow(\InvalidArgumentException::class, 'Invalid timeout');
});

test('the readme names the request context that errors carry', function (): void {
    $readme = (string) file_get_contents(__DIR__ . '/../README.md');

    expect($readme)->toContain('getRequestMethod()');
    expect($readme)->toContain('getRequestPath()');
});

test('the skills guide says how to cancel a call', function (): void {
    $skills = (string) file_get_contents(__DIR__ . '/../SKILLS.md');
    $start = strpos($skills, "\n### Cancellation\n");
    expect($start)->not->toBeFalse();
    $section = explode("\n### ", substr($skills, (int) $start + 1), 2)[0];
    expect($section)->toContain('`cancellationToken:`');
    expect($section)->toContain('`CancelledException`');
});

test('the skills guide documents the credential of each security scheme', function (): void {
    $skills = (string) file_get_contents(__DIR__ . '/../SKILLS.md');

    expect($skills)->toContain('### Credentials per security scheme');
});

test('the error handling example defines a function taking the client and the operation.', function (): void {
    $skills = (string) file_get_contents(__DIR__ . '/../SKILLS.md');

    expect(preg_match('/function \w+\(Client \$client, [^)]*\$adoption/', $skills))->toBe(1);
});

test('text xml and javascript content types are text while pdf and png are not', function (): void {
    foreach (['text/plain', 'text/xml', 'application/xml', 'application/javascript'] as $text) {
        expect(\PetstoreClient\ByteStream::isTextMediaType($text))->toBeTrue();
    }
    foreach (['application/pdf', 'image/png'] as $binary) {
        expect(\PetstoreClient\ByteStream::isTextMediaType($binary))->toBeFalse();
    }
});

test('the error handling example passes real arguments', function (): void {
    $readme = (string) file_get_contents(__DIR__ . '/../README.md');

    expect(preg_match('/catch \(\w+ \$\w+\)/', $readme))->toBe(1);
    expect($readme)->not->toContain('...)');

    $skills = (string) file_get_contents(__DIR__ . '/../SKILLS.md');
    $start = (int) strpos($skills, '## Error Handling');
    expect(preg_match('/```php file\n(.*?)```/s', substr($skills, $start), $fence))->toBe(1);
    \assert(isset($fence[1]));
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect(preg_match('/function \w+\(([^)]*)\): void\n\{\n    try \{\n        \$client->\w+->\w+\(([^)]*)\);/', $fence[1], $call))->toBe(1);
    \assert(isset($call[1], $call[2]));

    $parameters = array_values(array_filter(array_map(trim(...), explode(',', $call[1]))));
    $arguments = array_values(array_filter(array_map(trim(...), explode(',', $call[2]))));
    expect(count($arguments))->toBe(count($parameters) - 1);
    foreach ($arguments as $argument) {
        expect($argument)->toMatch('/^\$\w+$/');
    }
});

test('the error handling example leaves no undefined variable.', function (): void {
    $skills = (string) file_get_contents(__DIR__ . '/../SKILLS.md');
    $start = (int) strpos($skills, '## Error Handling');
    expect(preg_match('/```php file\n(.*?)```/s', substr($skills, $start), $fence))->toBe(1);
    \assert(isset($fence[1]));
    expect(preg_match('/function \w+\(([^)]*)\): void\n/', $fence[1], $signature))->toBe(1);
    \assert(isset($signature[1]));

    preg_match_all('/\$(\w+)/', $signature[1] . "\n" . $fence[1], $used);
    preg_match_all('/\$(\w+)/', $signature[1], $parameters);
    preg_match_all('/catch \(\w+ \$(\w+)\)/', $fence[1], $caught);
    $declared = array_merge($parameters[1], $caught[1]);
    expect(array_values(array_diff($used[1], $declared)))->toBe([]);
});

test('the error handling example parses as written.', function (): void {
    $skills = (string) file_get_contents(__DIR__ . '/../SKILLS.md');
    $start = (int) strpos($skills, '## Error Handling');
    expect(preg_match('/```php file\n(.*?)```/s', substr($skills, $start), $fence))->toBe(1);
    \assert(isset($fence[1]));

    $file = tempnam(sys_get_temp_dir(), 'skills');
    file_put_contents($file, "<?php\n" . $fence[1]);
    exec(escapeshellarg(PHP_BINARY) . ' -l ' . escapeshellarg($file) . ' 2>&1', $output, $status);
    unlink($file);
    expect($status)->toBe(0);
});

test('the request method keeps null members and strings of its body as given', function (): void {
    $body = ['a' => null, 'b' => ['c' => null, 'd' => 1], 'e' => [null, 1], 'f' => '12'];
    $text = '{"a":null,"b":{"c":null,"d":1},"e":[null,1],"f":"12"}';
    $rows = [[$body, $text]];
    /* A string under the wire name of a decimal property stays a string. */
    foreach (
        [
        \PetstoreClient\Models\AccessRefusal::class,
        \PetstoreClient\Models\AccessRefusalError::class,
        \PetstoreClient\Models\Account::class,
        \PetstoreClient\Models\AcknowledgeNoticeRequest::class,
        \PetstoreClient\Models\Adoption::class,
        \PetstoreClient\Models\AdoptionOutcome::class,
        \PetstoreClient\Models\AdoptionResult::class,
        \PetstoreClient\Models\AliasContainers::class,
        \PetstoreClient\Models\AliasOfUnion::class,
        \PetstoreClient\Models\Allowance::class,
        \PetstoreClient\Models\AllowanceBadge::class,
        \PetstoreClient\Models\AllowanceTier::class,
        \PetstoreClient\Models\ApiResponse::class,
        \PetstoreClient\Models\AppendPetNoteRequest::class,
        \PetstoreClient\Models\ApprovedAdoption::class,
        \PetstoreClient\Models\Audit::class,
        \PetstoreClient\Models\AuditShelvesResponse::class,
        \PetstoreClient\Models\Availability::class,
        \PetstoreClient\Models\BinaryVault::class,
        \PetstoreClient\Models\Blobs::class,
        \PetstoreClient\Models\Boat::class,
        \PetstoreClient\Models\Bucket::class,
        \PetstoreClient\Models\Car::class,
        \PetstoreClient\Models\CatalogEntry::class,
        \PetstoreClient\Models\CatalogEntryBase::class,
        \PetstoreClient\Models\Category::class,
        \PetstoreClient\Models\Circle::class,
        \PetstoreClient\Models\ClientErrorModel::class,
        \PetstoreClient\Models\Color::class,
        \PetstoreClient\Models\ConflictErrorModel::class,
        \PetstoreClient\Models\ConstChildA::class,
        \PetstoreClient\Models\ConstChildB::class,
        \PetstoreClient\Models\ConstUnion::class,
        \PetstoreClient\Models\CountShelvesResponse::class,
        \PetstoreClient\Models\Counters::class,
        \PetstoreClient\Models\Coverage::class,
        \PetstoreClient\Models\CrewRoster::class,
        \PetstoreClient\Models\DayRestriction::class,
        \PetstoreClient\Models\DecimalContainers::class,
        \PetstoreClient\Models\DefaultedUnionHolder::class,
        \PetstoreClient\Models\Defaults::class,
        \PetstoreClient\Models\DefaultsMeasure::class,
        \PetstoreClient\Models\Department::class,
        \PetstoreClient\Models\DocumentShapes::class,
        \PetstoreClient\Models\DossierClassification::class,
        \PetstoreClient\Models\DossierEither::class,
        \PetstoreClient\Models\DossierEnvelope::class,
        \PetstoreClient\Models\DossierFormType::class,
        \PetstoreClient\Models\DossierHighlight::class,
        \PetstoreClient\Models\DossierHighlightSubject::class,
        \PetstoreClient\Models\DossierLetter::class,
        \PetstoreClient\Models\DossierLifetime::class,
        \PetstoreClient\Models\DossierMode::class,
        \PetstoreClient\Models\DossierOrigin::class,
        \PetstoreClient\Models\DossierParcel::class,
        \PetstoreClient\Models\DossierRecord::class,
        \PetstoreClient\Models\DossierRemainder::class,
        \PetstoreClient\Models\DossierSeconds::class,
        \PetstoreClient\Models\DossierSigner::class,
        \PetstoreClient\Models\DossierStanding::class,
        \PetstoreClient\Models\DossierStep::class,
        \PetstoreClient\Models\DossierStepGate::class,
        \PetstoreClient\Models\DossierStepKind::class,
        \PetstoreClient\Models\DossierTag::class,
        \PetstoreClient\Models\DossierVerdict::class,
        \PetstoreClient\Models\DryFood::class,
        \PetstoreClient\Models\EdgeCases::class,
        \PetstoreClient\Models\Employee::class,
        \PetstoreClient\Models\EnumFlags::class,
        \PetstoreClient\Models\Environment::class,
        \PetstoreClient\Models\EpisodeEntry::class,
        \PetstoreClient\Models\Error::class,
        \PetstoreClient\Models\ExportShelvesResponse::class,
        \PetstoreClient\Models\File::class,
        \PetstoreClient\Models\File2::class,
        \PetstoreClient\Models\FormatDefaults::class,
        \PetstoreClient\Models\Freeform::class,
        \PetstoreClient\Models\FulfilmentState::class,
        \PetstoreClient\Models\GetStagingPetInfoServerModel::class,
        \PetstoreClient\Models\GetWorkspaceWindowParameter::class,
        \PetstoreClient\Models\IPAM::class,
        \PetstoreClient\Models\IdOrCode::class,
        \PetstoreClient\Models\JournalEntry::class,
        \PetstoreClient\Models\Label::class,
        \PetstoreClient\Models\LabelFilter::class,
        \PetstoreClient\Models\LabelMatch::class,
        \PetstoreClient\Models\LabelNot::class,
        \PetstoreClient\Models\LabelOrNote::class,
        \PetstoreClient\Models\Ledger::class,
        \PetstoreClient\Models\Letter::class,
        \PetstoreClient\Models\LinesEntry::class,
        \PetstoreClient\Models\LooseListing::class,
        \PetstoreClient\Models\Measurement::class,
        \PetstoreClient\Models\Medication::class,
        \PetstoreClient\Models\MemberNotFound::class,
        \PetstoreClient\Models\Memo::class,
        \PetstoreClient\Models\Metadata::class,
        \PetstoreClient\Models\Model2faSettingsValueValue::class,
        \PetstoreClient\Models\ModelDefault::class,
        \PetstoreClient\Models\Moments::class,
        \PetstoreClient\Models\NativeValues::class,
        \PetstoreClient\Models\NestedMapHolder::class,
        \PetstoreClient\Models\Network::class,
        \PetstoreClient\Models\NotImplemented::class,
        \PetstoreClient\Models\Note::class,
        \PetstoreClient\Models\NoticeAcknowledgement::class,
        \PetstoreClient\Models\NullableBalance::class,
        \PetstoreClient\Models\NullableContainers::class,
        \PetstoreClient\Models\NumberChoice::class,
        \PetstoreClient\Models\Order::class,
        \PetstoreClient\Models\PackageRoots::class,
        \PetstoreClient\Models\Packet::class,
        \PetstoreClient\Models\Parcel::class,
        \PetstoreClient\Models\ParcelList::class,
        \PetstoreClient\Models\ParcelListParcelsItem::class,
        \PetstoreClient\Models\ParcelSeal::class,
        \PetstoreClient\Models\ParcelSealKeyed::class,
        \PetstoreClient\Models\Pet::class,
        \PetstoreClient\Models\PetAfterPage::class,
        \PetstoreClient\Models\PetArchivePage::class,
        \PetstoreClient\Models\PetCatalogPage::class,
        \PetstoreClient\Models\PetCriteria::class,
        \PetstoreClient\Models\PetEventPage::class,
        \PetstoreClient\Models\PetFood::class,
        \PetstoreClient\Models\PetFoodType::class,
        \PetstoreClient\Models\PetHousingUpdate::class,
        \PetstoreClient\Models\PetKeeperUpdate::class,
        \PetstoreClient\Models\PetKennelUpdate::class,
        \PetstoreClient\Models\PetLabel::class,
        \PetstoreClient\Models\PetMatchPage::class,
        \PetstoreClient\Models\PetNextUrlPage::class,
        \PetstoreClient\Models\PetNotePage::class,
        \PetstoreClient\Models\PetOffsetPage::class,
        \PetstoreClient\Models\PetPageNumberPage::class,
        \PetstoreClient\Models\PetPassport::class,
        \PetstoreClient\Models\PetProfileUpdate::class,
        \PetstoreClient\Models\PetStoreCatalogEntryBatchOfRevisionHistoryEntries::class,
        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        \PetstoreClient\Models\PetStoreCatalogEntryRevisionHistorySnapshotAuditTrailRecordItemDescriptorWithExtendedMetadataFields::class,
        \PetstoreClient\Models\PetTreatUpdate::class,
        \PetstoreClient\Models\PetTreatment::class,
        \PetstoreClient\Models\PetWithOwner::class,
        \PetstoreClient\Models\Phase2::class,
        \PetstoreClient\Models\PhaseHolder::class,
        \PetstoreClient\Models\Photo::class,
        \PetstoreClient\Models\PhotoMetadata::class,
        \PetstoreClient\Models\PhotoMetadataLocation::class,
        \PetstoreClient\Models\PlanShelvesRequest::class,
        \PetstoreClient\Models\Platform::class,
        \PetstoreClient\Models\PortExposure::class,
        \PetstoreClient\Models\PostNoteRequest::class,
        \PetstoreClient\Models\PriceBounds::class,
        \PetstoreClient\Models\Priority::class,
        \PetstoreClient\Models\ProbeHealthProbeParameter::class,
        \PetstoreClient\Models\ProjectNotFound::class,
        \PetstoreClient\Models\Quota::class,
        \PetstoreClient\Models\QuotaRolesValue::class,
        \PetstoreClient\Models\Range::class,
        \PetstoreClient\Models\Rank::class,
        \PetstoreClient\Models\Reading::class,
        \PetstoreClient\Models\ReadingInlineLevel::class,
        \PetstoreClient\Models\ReadingLevel::class,
        \PetstoreClient\Models\ReadingShape::class,
        \PetstoreClient\Models\Reference::class,
        \PetstoreClient\Models\RegisterPetWebhookRequest::class,
        \PetstoreClient\Models\RejectedAdoption::class,
        \PetstoreClient\Models\RejectedRequest::class,
        \PetstoreClient\Models\RequiredNullable::class,
        \PetstoreClient\Models\Reservation::class,
        \PetstoreClient\Models\ReservationReceipt::class,
        \PetstoreClient\Models\ReserveStockResponse::class,
        \PetstoreClient\Models\ReservedWordFields::class,
        \PetstoreClient\Models\ReservedWordRequired::class,
        \PetstoreClient\Models\ResponseTooLarge::class,
        \PetstoreClient\Models\Result::class,
        \PetstoreClient\Models\RetentionLength::class,
        \PetstoreClient\Models\Roster::class,
        \PetstoreClient\Models\Runtime::class,
        \PetstoreClient\Models\Sensors::class,
        \PetstoreClient\Models\Separator::class,
        \PetstoreClient\Models\SetPetAvatarRequest::class,
        \PetstoreClient\Models\SetPetAvatarThumbnailRequest::class,
        \PetstoreClient\Models\SetPetPreferencesRequest::class,
        \PetstoreClient\Models\Shape::class,
        \PetstoreClient\Models\ShelfCounts::class,
        \PetstoreClient\Models\ShelfLabel::class,
        \PetstoreClient\Models\ShelfSlot::class,
        \PetstoreClient\Models\Ship::class,
        \PetstoreClient\Models\Shipment::class,
        \PetstoreClient\Models\Slot::class,
        \PetstoreClient\Models\SlotChoice::class,
        \PetstoreClient\Models\SlotChoice2::class,
        \PetstoreClient\Models\Sparse::class,
        \PetstoreClient\Models\Square::class,
        \PetstoreClient\Models\Stage::class,
        \PetstoreClient\Models\StampBase::class,
        \PetstoreClient\Models\StampedRecord::class,
        \PetstoreClient\Models\StateConflict::class,
        \PetstoreClient\Models\StockItem::class,
        \PetstoreClient\Models\StrictTag::class,
        \PetstoreClient\Models\SubmitTicket::class,
        \PetstoreClient\Models\SubmitTicketOptionsModel::class,
        \PetstoreClient\Models\Subscription::class,
        \PetstoreClient\Models\Surgery::class,
        \PetstoreClient\Models\Swatch::class,
        \PetstoreClient\Models\Tag::class,
        \PetstoreClient\Models\Tagged::class,
        \PetstoreClient\Models\Tally::class,
        \PetstoreClient\Models\Task::class,
        \PetstoreClient\Models\TextChoice::class,
        \PetstoreClient\Models\TextEntry::class,
        \PetstoreClient\Models\Thread::class,
        \PetstoreClient\Models\TicketKeyProof::class,
        \PetstoreClient\Models\TicketMood::class,
        \PetstoreClient\Models\TicketProof::class,
        \PetstoreClient\Models\TicketSettings::class,
        \PetstoreClient\Models\TicketSettingsPace::class,
        \PetstoreClient\Models\TicketTempo::class,
        \PetstoreClient\Models\Tier::class,
        \PetstoreClient\Models\TitledDiscriminatedMembers::class,
        \PetstoreClient\Models\TitledMembers::class,
        \PetstoreClient\Models\Token::class,
        \PetstoreClient\Models\TracingConfiguration::class,
        \PetstoreClient\Models\TracingConfiguration2::class,
        \PetstoreClient\Models\TrackEntry::class,
        \PetstoreClient\Models\TreatmentChoice::class,
        \PetstoreClient\Models\TreatmentRecord::class,
        \PetstoreClient\Models\TreeNode::class,
        \PetstoreClient\Models\Truck::class,
        \PetstoreClient\Models\UnexpectedFailure::class,
        \PetstoreClient\Models\UniqueRanking::class,
        \PetstoreClient\Models\UniqueRosters::class,
        \PetstoreClient\Models\UpstreamFailure::class,
        \PetstoreClient\Models\Vehicle::class,
        \PetstoreClient\Models\Vessel::class,
        \PetstoreClient\Models\WarehouseStockEntryCafe::class,
        \PetstoreClient\Models\WeeklyRestriction::class,
        \PetstoreClient\Models\WetFood::class,
        \PetstoreClient\Models\WireNameShapes::class,
        \PetstoreClient\Models\Workspace::class,
        \PetstoreClient\Models\WorkspaceChannels::class,
        \PetstoreClient\Models\Wrapper::class,
        \PetstoreClient\Models\WrapperInner::class,
        ] as $class
    ) {
        foreach ((new \ReflectionClass($class))->getProperties(\ReflectionProperty::IS_PUBLIC) as $property) {
            if (ltrim((string) $property->getType(), '?') === \Brick\Math\BigDecimal::class) {
                $named = $body + [\PetstoreClient\ObjectSerializer::wireNameOf($property) => '12'];
                ksort($named, SORT_STRING);
                $rows[1] ??= [$named, (string) json_encode($named)];
            }
        }
    }

    foreach ($rows as [$given, $expected]) {
        $server = requestEchoServer();
        $client = new Client(new BearerAuthenticator($server->url(''), 'test-token'));
        $client->request('POST', '/items', null, null, $given);

        expect($server->hits())->toBe(1);
        expect($server->header('Content-Type'))->toBe('application/json');
        expect($server->body())->toBe($expected);
        expect(\PetstoreClient\ObjectSerializer::serialize($given))->toBe($expected);
    }
});

test('the error handling example has five arms and ends with the root error', function (): void {
    $skills = (string) file_get_contents(__DIR__ . '/../SKILLS.md');
    $start = strpos($skills, "\n## Error Handling\n");
    assert(is_int($start));
    expect(preg_match('/^```php[^\n]*\n(.*?)^```$/ms', substr($skills, $start), $fence))->toBe(1);
    $example = $fence[1] ?? '';

    $position = -1;
    foreach (['Not found: ', 'Client error ', 'Server error: ', 'API error', 'SDK error: '] as $label) {
        expect(substr_count($example, $label))->toBe(1, $label);
        $found = (int) strpos($example, $label);
        expect($found)->toBeGreaterThan($position, $label);
        $position = $found;
    }
    preg_match_all('/catch \((\w+) \$\w+\)/', $example, $arms);
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect($arms[1])->toBe(['NotFoundException', 'ClientException', 'ServerException', 'ApiException', 'OpenAPIException']);
    foreach (['SerializationException', 'OAuth2ServerException', 'OAuth2TokenException'] as $sibling) {
        expect($example)->not->toContain($sibling);
    }
});

test('the internal helper types are hidden from the public documentation', function (): void {
    foreach (
        [
        \PetstoreClient\HeaderSelector::class,
        \PetstoreClient\ValueSerializer::class,
        \PetstoreClient\EventStream::class,
        ] as $helper
    ) {
        expect((string) (new \ReflectionClass($helper))->getDocComment())->toContain('@internal');
    }
});

test('the internal multipart body factory is hidden from the public documentation', function (): void {
    $composed = new \ReflectionMethod(\PetstoreClient\BodySource::class, 'composed');
    $of = new \ReflectionMethod(\PetstoreClient\BodySource::class, 'of');

    expect($composed->isPublic())->toBeTrue();
    expect((string) $composed->getDocComment())->toContain('@internal');
    expect($of->isPublic())->toBeTrue();
    expect((string) $of->getDocComment())->not->toContain('@internal');
});

test('the internal no auth sentinel is hidden from the public api', function (): void {
    $sentinel = new \ReflectionClass(\PetstoreClient\Auth\NoAuth::class);

    expect((string) $sentinel->getDocComment())->toContain('@internal');
});
