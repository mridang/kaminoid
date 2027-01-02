<?php

declare(strict_types=1);

namespace PetstoreClient\Test;

use PetstoreClient\ResponseHeaders;
use PetstoreClient\AbstractApiClient;
use PetstoreClient\Auth\BearerAuthenticator;
use PetstoreClient\EncodedPart;
use PetstoreClient\BodySource;
use PetstoreClient\ByteStream;
use PetstoreClient\CancellationScope;
use PetstoreClient\CancellationToken;
use PetstoreClient\Errors\CancelledException;
use PetstoreClient\Errors\ApiException;
use PetstoreClient\Errors\NetworkException;
use PetstoreClient\Errors\NetworkTimeoutException;
use PetstoreClient\Errors\ResponseTooLargeException;
use PetstoreClient\Errors\StreamException;
use PetstoreClient\Configuration;
use PetstoreClient\DefaultApiClient;
use PetstoreClient\EventStream;
use PetstoreClient\SseStream;
use PetstoreClient\StreamOptions;
use PetstoreClient\TransportOptions;
use PetstoreClient\TransportOptionsBuilder;
use Closure;
use Symfony\Component\HttpClient\MockHttpClient;
use Symfony\Component\HttpClient\Response\MockResponse;
use Symfony\Contracts\HttpClient\HttpClientInterface;

/**
 * Collect a Symfony HttpClient request body into a single string.
 *
 * Symfony normalises iterable bodies into a `Closure(int): string` that
 * returns chunks and signals end-of-body with an empty string. Strings
 * and iterables are passed through as-is so each test can inspect the
 * raw payload regardless of how the client supplied it.
 *
 * @param mixed $body Body value from the captured request options
 */
function collectDefaultApiClientRequestBody(mixed $body): string
{
    if (is_string($body)) {
        return $body;
    }
    if ($body instanceof \Closure) {
        $buffer = '';
        while (true) {
            $chunk = $body(16384);
            if (!is_string($chunk) || $chunk === '') {
                break;
            }
            $buffer .= $chunk;
        }
        return $buffer;
    }
    if (is_iterable($body)) {
        $buffer = '';
        foreach ($body as $chunk) {
            $buffer .= (string) $chunk;
        }
        return $buffer;
    }
    return '';
}

/**
 * Runs a loopback server in a process of its own, because a call blocks this one, and hands the
 * test its URL and a reader of the X-Name header lines it got.
 *
 * @param Closure(string, Closure(): list<string>): void $test
 */
function withHeaderServer(Closure $test): void
{
    $script = <<<'SERVER'
        $server = stream_socket_server('tcp://127.0.0.1:0');
        echo stream_socket_get_name($server, false), "\n";
        while ($connection = stream_socket_accept($server, 30)) {
            while (($line = fgets($connection)) !== false && $line !== "\r\n") {
                if (stripos($line, 'X-Name: ') === 0) {
                    file_put_contents($argv[1], bin2hex(substr($line, 8, -2)) . "\n", FILE_APPEND);
                }
            }
            fwrite($connection, "HTTP/1.1 204 No Content\r\nConnection: close\r\n\r\n");
            fclose($connection);
        }
        SERVER;
    $log = (string) tempnam(sys_get_temp_dir(), 'headers');
    $process = proc_open([PHP_BINARY, '-r', $script, $log], [1 => ['pipe', 'w']], $pipes);
    assert(is_resource($process));
    try {
        $url = 'http://' . trim((string) fgets($pipes[1])) . '/';
        $test($url, static fn (): array => array_map(
            static fn (string $line): string => (string) hex2bin($line),
            file($log, FILE_IGNORE_NEW_LINES) ?: []
        ));
    } finally {
        fclose($pipes[1]);
        proc_terminate($process);
        proc_close($process);
        unlink($log);
    }
}

/**
 * The two ways a value reaches a request: as a default header, then as a per-call header.
 *
 * @return list<array{DefaultApiClient, array<string, string>}>
 */
function headerSends(string $value): array
{
    return [
        [new DefaultApiClient(new TransportOptions(defaultHeaders: ['X-Name' => $value])), []],
        [new DefaultApiClient(), ['X-Name' => $value]],
    ];
}

function assertHeaderRefused(string $url, string $value, string $message): void
{
    foreach (headerSends($value) as [$client, $headers]) {
        expect(fn () => $client->sendRequest('GET', $url, $headers, null))
            ->toThrow(function (\Exception $e) use ($message): void {
                expect($e)->toBeInstanceOf(\InvalidArgumentException::class);
                expect($e->getMessage())->toBe($message);
            });
    }
}

test('a negative body length is refused with an argument error', function (): void {
    $stream = fopen('php://memory', 'r');
    expect(fn (): BodySource => BodySource::once($stream, -5))
        ->toThrow(\InvalidArgumentException::class, 'The length of a body cannot be negative');
});

test('sends get request and returns response', function (): void {
    $mockResponse = new MockResponse('{"method":"GET","body":""}', [
        'http_code' => 200,
        'response_headers' => ['X-Test-Header' => 'test-value'],
    ]);
    $client = new StubbedDefaultApiClient(new MockHttpClient($mockResponse));

    $response = $client->sendRequest('GET', 'http://example.com/echo', [], null);

    expect($response->statusCode)->toBe(200);
    expect($response->body)->toContain('GET');
});

test('sends post with json body', function (): void {
    $mockResponse = new MockResponse('{"method":"POST","body":"key"}', [
        'http_code' => 200,
    ]);
    $client = new StubbedDefaultApiClient(new MockHttpClient($mockResponse));

    $response = $client->sendRequest(
        'POST',
        'http://example.com/echo',
        ['Content-Type' => 'application/json'],
        '{"key":"value"}'
    );

    expect($response->statusCode)->toBe(200);
    expect($response->body)->toContain('POST');
    expect($response->body)->toContain('key');
});

test('the transport returns the response headers with the response', function (): void {
    $mockResponse = new MockResponse('ok', [
        'http_code' => 200,
        'response_headers' => ['X-Test-Header' => 'test-value'],
    ]);
    $client = new StubbedDefaultApiClient(new MockHttpClient($mockResponse));

    $response = $client->sendRequest('GET', 'http://example.com/echo', [], null);

    expect($response->headers->lines())->toHaveKey('x-test-header');
    expect($response->headers->getFirstHeader('x-test-header'))->toBe('test-value');
});

test('the transport returns the status code of a non-2xx response', function (): void {
    $mockResponse = new MockResponse('not found', [
        'http_code' => 404,
    ]);
    $client = new StubbedDefaultApiClient(new MockHttpClient($mockResponse));

    $response = $client->sendRequest('GET', 'http://example.com/not-found', [], null);

    expect($response->statusCode)->toBe(404);
    expect($response->body)->toBe('not found');
});

test('the transport sends a PUT request with its body', function (): void {
    $mockResponse = new MockResponse('{"method":"PUT"}', [
        'http_code' => 200,
    ]);
    $client = new StubbedDefaultApiClient(new MockHttpClient($mockResponse));

    $response = $client->sendRequest('PUT', 'http://example.com/echo', [], 'update');

    expect($response->statusCode)->toBe(200);
    expect($response->body)->toContain('PUT');
});

test('the transport sends a DELETE request', function (): void {
    $mockResponse = new MockResponse('{"method":"DELETE"}', [
        'http_code' => 200,
    ]);
    $client = new StubbedDefaultApiClient(new MockHttpClient($mockResponse));

    $response = $client->sendRequest('DELETE', 'http://example.com/echo', [], null);

    expect($response->statusCode)->toBe(200);
    expect($response->body)->toContain('DELETE');
});

test('returns json body for vendor json content type', function (): void {
    $mockResponse = new MockResponse('{"format":"vendor"}', [
        'http_code' => 200,
        'response_headers' => ['Content-Type' => 'application/vnd.api+json'],
    ]);
    $client = new StubbedDefaultApiClient(new MockHttpClient($mockResponse));

    $response = $client->sendRequest('GET', 'http://example.com/vendor-json', [], null);

    expect($response->statusCode)->toBe(200);
    expect($response->body)->toContain('vendor');
});

test('keeps multi value response headers as separate values', function (): void {
    $mockResponse = new MockResponse('ok', [
        'http_code' => 200,
        'response_headers' => ['X-Custom-Value' => ['val1', 'val2']],
    ]);
    $client = new StubbedDefaultApiClient(new MockHttpClient($mockResponse));

    $response = $client->sendRequest('GET', 'http://example.com/multi-header', [], null);

    expect($response->statusCode)->toBe(200);
    expect($response->headers->getHeader('x-custom-value'))->toBe(['val1', 'val2']);
});

test('a user agent set on transport options is kept as given and none sends no User-Agent header', function (): void {
    $captured = [];
    $mockClient = new MockHttpClient(
        function (string $method, string $url, array $options) use (&$captured): MockResponse {
            $captured = [];
            foreach ($options['normalized_headers'] ?? [] as $values) {
                [$name, $value] = explode(': ', $values[0], 2);
                $captured[strtolower($name)] = $value;
            }
            return new MockResponse('{}', ['http_code' => 200]);
        }
    );
    $kept = TransportOptions::builder()->userAgent('MyApp/2.0')->build();
    $unset = TransportOptions::builder()->userAgent(null)->build();
    $client = new StubbedDefaultApiClient($mockClient, $unset);
    $client->sendRequest('GET', 'http://example.com/test', [], null);

    expect($kept->userAgent)->toBe('MyApp/2.0');
    expect($unset->userAgent)->toBeNull();
    expect($captured)->not->toHaveKey('user-agent');
});

test('a call without per call options keeps the client timeout retry limit and headers', function (): void {
    $seen = [];
    $responses = [
        new MockResponse('', ['http_code' => 503]),
        new MockResponse('{}', ['http_code' => 200]),
    ];
    $factory = function (string $method, string $url, array $options) use (&$seen, &$responses): MockResponse {
        $headers = [];
        foreach ($options['normalized_headers'] ?? [] as $values) {
            [$name, $value] = explode(': ', $values[0], 2);
            $headers[strtolower($name)] = $value;
        }
        $seen[] = ['headers' => $headers, 'duration' => $options['max_duration'] ?? null];
        $next = array_shift($responses);
        \assert($next instanceof MockResponse);

        return $next;
    };
    $transport = TransportOptions::builder()->timeout(5000)->maxRetries(1)->defaultHeader('X-Client', 'kept')->build();
    $client = new StubbedDefaultApiClient(new MockHttpClient($factory), $transport);

    $response = $client->sendWithRetries('GET', 'http://example.com/items', fn (): array => [], null);

    expect($response->statusCode)->toBe(200);
    expect($seen)->toHaveCount(2);
    expect($seen[0]['headers']['x-client'] ?? null)->toBe('kept');
    expect($seen[1]['headers']['x-client'] ?? null)->toBe('kept');
    /* No per-call header was given, so none is sent on either attempt. */
    expect($seen[0]['headers'])->not->toHaveKey('x-trace');
    expect($seen[1]['headers'])->not->toHaveKey('x-trace');
    expect((float) $seen[0]['duration'])->toBeGreaterThan(0.0);
    expect((float) $seen[0]['duration'])->toBeLessThanOrEqual(5.0);
    expect((float) $seen[1]['duration'])->toBeGreaterThan(0.0);
    expect((float) $seen[1]['duration'])->toBeLessThanOrEqual(5.0);
});

/* phpcs:ignore Generic.Files.LineLength.TooLong */
test('when request ids are supplied each retry is sent with an identifier that differs from earlier ones', function (): void {
    $ids = [];
    $responses = [
        new MockResponse('', ['http_code' => 503]),
        new MockResponse('', ['http_code' => 503]),
        new MockResponse('{}', ['http_code' => 200]),
    ];
    $factory = function (string $method, string $url, array $options) use (&$ids, &$responses): MockResponse {
        foreach ($options['normalized_headers'] ?? [] as $values) {
            [$name, $value] = explode(': ', $values[0], 2);
            if ($name === 'X-Request-ID') {
                $ids[] = $value;
            }
        }
        $next = array_shift($responses);
        \assert($next instanceof MockResponse);

        return $next;
    };
    $transport = TransportOptions::builder()->injectRequestId(true)->maxRetries(2)->build();
    $client = new StubbedDefaultApiClient(new MockHttpClient($factory), $transport);

    $client->sendWithRetries('GET', 'http://example.com/retry', fn (): array => [], null);

    expect($ids)->toHaveCount(3);
    expect(array_unique($ids))->toHaveCount(3);
});

test('a request id the caller sends stays the same on every retry', function (): void {
    $ids = [];
    $responses = [new MockResponse('', ['http_code' => 503]), new MockResponse('{}', ['http_code' => 200])];
    $factory = function (string $method, string $url, array $options) use (&$ids, &$responses): MockResponse {
        foreach ($options['normalized_headers'] ?? [] as $values) {
            [$name, $value] = explode(': ', $values[0], 2);
            if ($name === 'X-Request-ID') {
                $ids[] = $value;
            }
        }
        $next = array_shift($responses);
        \assert($next instanceof MockResponse);

        return $next;
    };
    $transport = TransportOptions::builder()->injectRequestId(true)->maxRetries(2)->build();
    $client = new StubbedDefaultApiClient(new MockHttpClient($factory), $transport);

    $client->sendWithRetries('GET', 'http://example.com/retry', fn (): array => ['X-Request-ID' => 'mine'], null);

    expect($ids)->toBe(['mine', 'mine']);
});

/* phpcs:ignore Generic.Files.LineLength.TooLong */
test('a retryable answer after a redirect starts the call again from its first URL with one retry count', function (): void {
    $seen = [];
    $factory = function (string $method, string $url, array $options) use (&$seen): MockResponse {
        $seen[] = $url;

        return $url === 'http://example.com/a'
            ? new MockResponse('', ['http_code' => 302, 'response_headers' => ['Location' => 'http://example.com/b']])
            : new MockResponse('', ['http_code' => 503]);
    };
    $transport = TransportOptions::builder()->followRedirects(true)->maxRetries(2)->build();
    $client = new StubbedDefaultApiClient(new MockHttpClient($factory), $transport);

    $response = $client->sendWithRetries('GET', 'http://example.com/a', fn (): array => [], null);

    expect($response->statusCode)->toBe(503);
    expect($seen)->toBe([
        'http://example.com/a',
        'http://example.com/b',
        'http://example.com/a',
        'http://example.com/b',
        'http://example.com/a',
        'http://example.com/b',
    ]);
});

test('a retry after a wait sends the authentication headers the authenticator gives then', function (): void {
    $asked = 0;
    $auth = new BearerAuthenticator('https://api.example.com', null, static function () use (&$asked): string {
        return 't' . ++$asked;
    });
    $seen = [];
    $responses = [new MockResponse('', ['http_code' => 503]), new MockResponse('{}', ['http_code' => 200])];
    $factory = function (string $method, string $url, array $options) use (&$seen, &$responses): MockResponse {
        $seen[] = strtolower(implode("\n", $options['headers']));
        $next = array_shift($responses);
        \assert($next instanceof MockResponse);

        return $next;
    };
    $transport = TransportOptions::builder()->maxRetries(1)->build();
    $client = new StubbedDefaultApiClient(new MockHttpClient($factory), $transport);

    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    $response = $client->sendWithRetries('GET', 'https://api.example.com/items', fn (): array => $auth->getAuthHeaders(), null);

    expect($response->statusCode)->toBe(200);
    expect($seen)->toHaveCount(2);
    expect($seen[0])->toContain('authorization: bearer t1');
    expect($seen[1])->toContain('authorization: bearer t2');
});

test('a retry whose authenticator fails reports the failure that asked for it', function (bool $own): void {
    $asked = 0;
    $failure = $own
        ? new \RuntimeException('the disk is full')
        : new \PetstoreClient\Errors\OAuth2TokenException('no token');
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    $auth = new BearerAuthenticator('https://api.example.com', null, static function () use (&$asked, $failure): string {
        if (++$asked > 1) {
            throw $failure;
        }

        return 't1';
    });
    $seen = [];
    $responses = [new MockResponse('', ['http_code' => 503]), new MockResponse('{}', ['http_code' => 200])];
    $factory = function (string $method, string $url) use (&$seen, &$responses): MockResponse {
        $seen[] = $url;
        $next = array_shift($responses);
        \assert($next instanceof MockResponse);

        return $next;
    };
    $transport = TransportOptions::builder()->maxRetries(1)->build();
    $client = new StubbedDefaultApiClient(new MockHttpClient($factory), $transport);
    $headers = fn (): array => $auth->getAuthHeaders();
    $send = fn (): int => $client->sendWithRetries('GET', 'https://api.example.com/items', $headers, null)->statusCode;

    if ($own) {
        expect($send)->toThrow(\RuntimeException::class, 'the disk is full');
    } else {
        /* The SDK failed to obtain the token, so the 503 that asked for the retry is the answer. */
        expect($send())->toBe(503);
    }
    expect($seen)->toHaveCount(1);
})->with(['an error of the caller' => [true], 'an error of the SDK' => [false]]);

test('injects default user agent when not explicitly set', function (): void {
    $capturedHeaders = [];
    $mockClient = new MockHttpClient(
        function (string $method, string $url, array $options) use (&$capturedHeaders): MockResponse {
            $capturedHeaders = [];
            foreach ($options['normalized_headers'] ?? [] as $values) {
                [$name, $value] = explode(': ', $values[0], 2);
                $capturedHeaders[$name] = $value;
            }
            return new MockResponse('{}', ['http_code' => 200]);
        }
    );

    $client = new StubbedDefaultApiClient($mockClient);
    $client->sendRequest('GET', 'http://example.com/test', [], null);

    expect($capturedHeaders['User-Agent'] ?? null)->not->toBeEmpty();
});

test('the request id header is a uuid v4 when enabled and omitted when disabled', function (): void {
    $capturedHeaders = [];
    $mockClient = new MockHttpClient(
        function (string $method, string $url, array $options) use (&$capturedHeaders): MockResponse {
            $capturedHeaders = [];
            foreach ($options['normalized_headers'] ?? [] as $values) {
                [$name, $value] = explode(': ', $values[0], 2);
                $capturedHeaders[$name] = $value;
            }
            return new MockResponse('{}', ['http_code' => 200]);
        }
    );

    $transport = (new TransportOptionsBuilder())
        ->injectRequestId(false)
        ->build();
    $client = new StubbedDefaultApiClient($mockClient, $transport);
    $client->sendRequest('GET', 'http://example.com/test', [], null);

    expect($capturedHeaders)->not->toHaveKey('X-Request-ID');

    $enabledHeaders = [];
    $enabledClient = new MockHttpClient(
        function (string $method, string $url, array $options) use (&$enabledHeaders): MockResponse {
            $enabledHeaders = [];
            foreach ($options['normalized_headers'] ?? [] as $values) {
                [$name, $value] = explode(': ', $values[0], 2);
                $enabledHeaders[$name] = $value;
            }
            return new MockResponse('{}', ['http_code' => 200]);
        }
    );
    $enabledTransport = (new TransportOptionsBuilder())
        ->injectRequestId(true)
        ->build();
    $enabledApi = new StubbedDefaultApiClient($enabledClient, $enabledTransport);
    $enabledApi->sendRequest('GET', 'http://example.com/test', [], null);

    expect($enabledHeaders['X-Request-ID'] ?? '')
        ->toMatch('/^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/');
});

test('does not override caller request id', function (): void {
    $capturedHeaders = [];
    $mockClient = new MockHttpClient(
        function (string $method, string $url, array $options) use (&$capturedHeaders): MockResponse {
            $capturedHeaders = [];
            foreach ($options['normalized_headers'] ?? [] as $values) {
                [$name, $value] = explode(': ', $values[0], 2);
                $capturedHeaders[$name] = $value;
            }
            return new MockResponse('{}', ['http_code' => 200]);
        }
    );

    $transport = (new TransportOptionsBuilder())
        ->injectRequestId(true)
        ->build();
    $client = new StubbedDefaultApiClient($mockClient, $transport);
    $client->sendRequest('GET', 'http://example.com/test', ['X-Request-ID' => 'caller-id'], null);

    expect($capturedHeaders['X-Request-ID'] ?? null)->toBe('caller-id');
});

test('generates unique request ids', function (): void {
    $capturedIds = [];

    $mockClient1 = new MockHttpClient(
        function (string $method, string $url, array $options) use (&$capturedIds): MockResponse {
            $requestHeaders = [];
            foreach ($options['normalized_headers'] ?? [] as $values) {
                [$name, $value] = explode(': ', $values[0], 2);
                $requestHeaders[$name] = $value;
            }
            $capturedIds[] = $requestHeaders['X-Request-ID'] ?? null;
            return new MockResponse('{}', ['http_code' => 200]);
        }
    );
    $mockClient2 = new MockHttpClient(
        function (string $method, string $url, array $options) use (&$capturedIds): MockResponse {
            $requestHeaders = [];
            foreach ($options['normalized_headers'] ?? [] as $values) {
                [$name, $value] = explode(': ', $values[0], 2);
                $requestHeaders[$name] = $value;
            }
            $capturedIds[] = $requestHeaders['X-Request-ID'] ?? null;
            return new MockResponse('{}', ['http_code' => 200]);
        }
    );

    $transport = (new TransportOptionsBuilder())
        ->injectRequestId(true)
        ->build();

    $client1 = new StubbedDefaultApiClient($mockClient1, $transport);
    $client1->sendRequest('GET', 'http://example.com/test', [], null);

    $client2 = new StubbedDefaultApiClient($mockClient2, $transport);
    $client2->sendRequest('GET', 'http://example.com/test', [], null);

    expect($capturedIds)->toHaveCount(2);
    expect($capturedIds[1])->not->toBe($capturedIds[0]);
});

test('includes transport default headers', function (): void {
    $capturedHeaders = [];
    $mockClient = new MockHttpClient(
        function (string $method, string $url, array $options) use (&$capturedHeaders): MockResponse {
            $capturedHeaders = [];
            foreach ($options['normalized_headers'] ?? [] as $values) {
                [$name, $value] = explode(': ', $values[0], 2);
                $capturedHeaders[$name] = $value;
            }
            return new MockResponse('{}', ['http_code' => 200]);
        }
    );

    $transport = (new TransportOptionsBuilder())
        ->defaultHeader('X-Custom', 'custom-value')
        ->build();
    $client = new StubbedDefaultApiClient($mockClient, $transport);
    $response = $client->sendRequest('GET', 'http://example.com/test', [], null);

    expect($response->statusCode)->toBe(200);
    expect($capturedHeaders['X-Custom'] ?? null)->toBe('custom-value');
});

test('a per call header replaces a default header of the same name in any letter case', function (): void {
    $captured = [];
    $mockClient = new MockHttpClient(
        function (string $method, string $url, array $options) use (&$captured): MockResponse {
            $captured = $options['normalized_headers'] ?? [];

            return new MockResponse('{}', ['http_code' => 200]);
        }
    );
    $transport = (new TransportOptionsBuilder())
        ->defaultHeader('accept', 'text/plain')
        ->defaultHeader('accept-encoding', 'identity')
        ->build();
    $client = new StubbedDefaultApiClient($mockClient, $transport);

    $client->sendRequest('GET', 'http://example.com/test', ['Accept' => 'application/json'], null);

    $lines = array_merge(...array_values($captured));
    $accept = array_values(array_filter($lines, fn (string $line): bool => strncasecmp($line, 'accept:', 7) === 0));
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    $encoding = array_values(array_filter($lines, fn (string $line): bool => strncasecmp($line, 'accept-encoding:', 16) === 0));
    expect($accept)->toBe(['Accept: application/json']);
    expect($encoding)->toBe(['accept-encoding: identity']);

    $factory = new \Nyholm\Psr7\Factory\Psr17Factory();
    $stub = new StubPsr18Client($factory->createResponse(200)->withBody($factory->createStream('{}')));
    $supplied = new \PetstoreClient\Psr18ApiClient($stub, $factory, $factory, $transport);
    $supplied->sendRequest('GET', 'http://example.com/test', ['Accept' => 'application/json'], null);
    expect($stub->requests[0]->getHeaderLine('Accept'))->toBe('application/json');
});

/* phpcs:ignore Generic.Files.LineLength.TooLong */
test('a filename character outside the basic multilingual plane becomes one underscore in the fallback', function (): void {
    expect(DefaultApiClient::buildFilenameDirective("a\u{1F600}b.txt"))
        ->toBe('filename="a_b.txt"; filename*=UTF-8\'\'a%F0%9F%98%80b.txt');
});

test('two spellings of one header name send one header with the last sorted value', function (): void {
    $items = [];
    for ($i = 1; $i <= 40; $i++) {
        $items[sprintf('x-item-%02d', $i)] = (string) $i;
    }
    $sets = [
        ['authorization' => 'lower', 'Authorization' => 'upper'],
        ['Authorization' => 'upper', 'authorization' => 'lower'],
        ['Authorization' => 'upper'] + $items + ['authorization' => 'lower'],
        ['authorization' => 'lower'] + $items + ['Authorization' => 'upper'],
    ];
    foreach ($sets as $set) {
        foreach (['call', 'configuration', 'transport'] as $level) {
            /** @var \ArrayObject<int, list<string>> $sent */
            $sent = new \ArrayObject();
            /* phpcs:ignore Generic.Files.LineLength.TooLong */
            $http = new MockHttpClient(static function (string $method, string $url, array $options) use ($sent): MockResponse {
                $lines = [];
                foreach (is_array($options['headers'] ?? null) ? $options['headers'] : [] as $line) {
                    if (is_string($line) && stripos($line, 'authorization:') === 0) {
                        $lines[] = trim(substr($line, strlen('authorization:')));
                    }
                }
                $sent->append($lines);

                return new MockResponse('{}', ['response_headers' => ['Content-Type' => 'application/json']]);
            });
            $transport = new StubbedDefaultApiClient(
                $http,
                TransportOptions::builder()->maxRetries(0)->defaultHeaders($level === 'transport' ? $set : [])->build()
            );
            $api = new TestableApi(
                $transport,
                new Configuration('http://localhost', $level === 'configuration' ? $set : [])
            );
            for ($call = 0; $call < 20; $call++) {
                $api->callWithHeaders($level === 'call' ? $set : []);
            }

            expect($sent->getArrayCopy())->toBe(array_fill(0, 20, ['lower']), $level);
        }
    }
});

test('an ISO 8859 1 error response body decodes to UTF-8 text in the error', function (): void {
    $mockResponse = new MockResponse("caf\xE9", [
        'http_code' => 404,
        'response_headers' => ['Content-Type' => 'application/json; charset=ISO-8859-1'],
    ]);
    $client = new StubbedDefaultApiClient(new MockHttpClient($mockResponse));

    $response = $client->sendRequest('GET', 'http://example.com/missing', [], null);
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    $error = \PetstoreClient\Errors\ApiException::fromResponse($response->statusCode, $response->headers, $response->body);

    expect($error->getResponseBody())->toBe("caf\xC3\xA9");
});

test('a response body with a declared ISO-8859-1 charset is decoded to UTF-8 text', function (): void {
    $body = "\xE9"; // ISO-8859-1 'é'
    $mockResponse = new MockResponse($body, [
        'http_code' => 200,
        'response_headers' => ['Content-Type' => 'text/plain; charset=ISO-8859-1'],
    ]);
    $client = new StubbedDefaultApiClient(new MockHttpClient($mockResponse));

    $response = $client->sendRequest('GET', 'http://example.com/iso', [], null);

    expect($response->body)->toBe("\xC3\xA9"); // UTF-8 'é'
});

test('a response body with bytes invalid in its charset decodes with replacement characters', function (): void {
    $mockResponse = new MockResponse("{\"a\":\"\xE9\"}", [
        'http_code' => 200,
        'response_headers' => ['Content-Type' => 'application/json'],
    ]);
    $client = new StubbedDefaultApiClient(new MockHttpClient($mockResponse));

    $response = $client->sendRequest('GET', 'http://example.com/bad-utf8', [], null);

    expect($response->body)->toBe("{\"a\":\"\u{FFFD}\"}");
});

test('a response body with bytes invalid in its charset decodes each bad byte to UFFFD', function (): void {
    $mockResponse = new MockResponse("a\xFFb\xFE", [
        'http_code' => 200,
        'response_headers' => ['Content-Type' => 'text/plain; charset=utf-8'],
    ]);
    $client = new StubbedDefaultApiClient(new MockHttpClient($mockResponse));

    $response = $client->sendRequest('GET', 'http://example.com/bad-bytes', [], null);

    expect($response->body)->toBe("a\u{FFFD}b\u{FFFD}");
});

test('an error message shows each invalid byte as the replacement character', function (): void {
    $mockResponse = new MockResponse("a\xFFb\xFE", [
        'http_code' => 500,
        'response_headers' => ['Content-Type' => 'text/plain; charset=utf-8'],
    ]);
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    $client = new StubbedDefaultApiClient(new MockHttpClient($mockResponse), TransportOptions::builder()->maxRetries(0)->build());

    $response = $client->sendRequest('GET', 'http://example.com/bad-bytes', [], null);
    $error = ApiException::fromResponse($response->statusCode, $response->headers, $response->body);

    expect((string) $error)->toContain("a\u{FFFD}b\u{FFFD}");
});

test('a UTF-16 body without a BOM is decoded as big endian', function (): void {
    // "Tag" encoded as UTF-16 big-endian with no byte-order mark. Per
    // RFC 2781, a UTF-16 stream without a BOM defaults to big-endian, so
    // these bytes must decode to "Tag" — not to the garbage that a
    // little-endian reading would produce.
    $body = "\x00T\x00a\x00g";
    $mockResponse = new MockResponse($body, [
        'http_code' => 200,
        'response_headers' => ['Content-Type' => 'text/plain; charset=utf-16'],
    ]);
    $client = new StubbedDefaultApiClient(new MockHttpClient($mockResponse));

    $response = $client->sendRequest('GET', 'http://example.com/utf16', [], null);

    expect($response->statusCode)->toBe(200);
    expect($response->body)->toBe('Tag');
    // Sanity check the byte-order decision: read little-endian, the same
    // bytes would decode to something other than "Tag".
    expect(mb_convert_encoding($body, 'UTF-8', 'UTF-16LE'))->not->toBe('Tag');
});

test('a UTF-16 body with a little-endian BOM is decoded as little endian', function (): void {
    // "Tag" encoded as UTF-16 little-endian behind a little-endian byte-order mark: the BOM
    // selects the byte order and is not part of the text.
    $body = "\xFF\xFE" . "T\x00a\x00g\x00";
    $mockResponse = new MockResponse($body, [
        'http_code' => 200,
        'response_headers' => ['Content-Type' => 'text/plain; charset=utf-16'],
    ]);
    $client = new StubbedDefaultApiClient(new MockHttpClient($mockResponse));

    $response = $client->sendRequest('GET', 'http://example.com/utf16le', [], null);

    expect($response->statusCode)->toBe(200);
    expect($response->body)->toBe('Tag');
});

test('a UTF-16 body with a big-endian BOM is decoded as big endian', function (): void {
    // "Tag" encoded as UTF-16 big-endian behind a big-endian byte-order mark: the BOM selects
    // the byte order and is not part of the text.
    $body = "\xFE\xFF\x00T\x00a\x00g";
    $mockResponse = new MockResponse($body, [
        'http_code' => 200,
        'response_headers' => ['Content-Type' => 'text/plain; charset=utf-16'],
    ]);
    $client = new StubbedDefaultApiClient(new MockHttpClient($mockResponse));

    $response = $client->sendRequest('GET', 'http://example.com/utf16bom', [], null);

    expect($response->statusCode)->toBe(200);
    expect($response->body)->toBe('Tag');
});

test('a response body decodes with its declared charset and falls back to UTF-8 otherwise', function (): void {
    $body = "héllo"; // already UTF-8
    $mockResponse = new MockResponse($body, [
        'http_code' => 200,
        'response_headers' => ['Content-Type' => 'text/plain'],
    ]);
    $client = new StubbedDefaultApiClient(new MockHttpClient($mockResponse));

    $response = $client->sendRequest('GET', 'http://example.com/utf8', [], null);

    expect($response->body)->toBe($body);

    // A declared ISO-8859-1 body is decoded to UTF-8 text.
    $latin = new MockResponse("caf\xE9", [
        'http_code' => 200,
        'response_headers' => ['Content-Type' => 'text/plain; charset=ISO-8859-1'],
    ]);
    $latinResponse = (new StubbedDefaultApiClient(new MockHttpClient($latin)))
        ->sendRequest('GET', 'http://example.com/latin', [], null);
    expect($latinResponse->body)->toBe("caf\xC3\xA9");

    // An unknown declared charset falls back to UTF-8.
    $unknown = new MockResponse($body, [
        'http_code' => 200,
        'response_headers' => ['Content-Type' => 'text/plain; charset=no-such-charset'],
    ]);
    $unknownResponse = (new StubbedDefaultApiClient(new MockHttpClient($unknown)))
        ->sendRequest('GET', 'http://example.com/unknown', [], null);
    expect($unknownResponse->body)->toBe($body);
});

test('multipart png file gets image png content type', function (): void {
    $tmp = tempnam(sys_get_temp_dir(), 'mp_');
    expect($tmp)->toBeString();
    $pngPath = $tmp . '.png';
    rename($tmp, $pngPath);
    file_put_contents($pngPath, "\x89PNG\r\n\x1A\n");

    $capturedBody = '';
    $mockClient = new MockHttpClient(
        function (string $method, string $url, array $options) use (&$capturedBody): MockResponse {
            $capturedBody = collectDefaultApiClientRequestBody($options['body'] ?? '');
            return new MockResponse('{}', ['http_code' => 200]);
        }
    );

    try {
        $client = new StubbedDefaultApiClient($mockClient);
        $client->sendRequest(
            'POST',
            'http://example.com/upload',
            [],
            ['file' => new \SplFileObject($pngPath)]
        );

        expect($capturedBody)->toContain('Content-Type: image/png');
    } finally {
        @unlink($pngPath);
    }
});

test('a multipart part has no Content-Transfer-Encoding and a text part only its disposition', function (): void {
    $tmp = tempnam(sys_get_temp_dir(), 'mp_');
    expect($tmp)->toBeString();
    file_put_contents($tmp, 'payload');

    $capturedBody = '';
    $mockClient = new MockHttpClient(
        function (string $method, string $url, array $options) use (&$capturedBody): MockResponse {
            $capturedBody = collectDefaultApiClientRequestBody($options['body'] ?? '');
            return new MockResponse('{}', ['http_code' => 200]);
        }
    );

    try {
        $client = new StubbedDefaultApiClient($mockClient);
        $client->sendRequest(
            'POST',
            'http://example.com/upload',
            [],
            ['file' => new \SplFileObject($tmp), 'raw' => fopen('data://text/plain,bytes', 'r'), 'ratio' => 1.0]
        );

        expect($capturedBody)->toContain('payload');
        expect($capturedBody)->toContain('bytes');
        expect($capturedBody)->toContain("Content-Disposition: form-data; name=\"ratio\"\r\n\r\n1.0\r\n");
        expect($capturedBody)->not->toContain('Content-Transfer-Encoding');
    } finally {
        @unlink($tmp);
    }
});

test('a stream or binary multipart part is a file part with its exact bytes', function (): void {
    $capturedBody = '';
    $mockClient = new MockHttpClient(
        function (string $method, string $url, array $options) use (&$capturedBody): MockResponse {
            $capturedBody = collectDefaultApiClientRequestBody($options['body'] ?? '');
            return new MockResponse('{}', ['http_code' => 200]);
        }
    );

    $client = new StubbedDefaultApiClient($mockClient);
    $client->sendRequest(
        'POST',
        'http://example.com/upload',
        [],
        ['file' => (new \Nyholm\Psr7\Factory\Psr17Factory())->createStream('stream-bytes')]
    );

    expect($capturedBody)->toContain('stream-bytes');
    expect($capturedBody)->toContain('filename="file"');
});

test('document file extensions map to their standard media types', function (): void {
    $tmp = tempnam(sys_get_temp_dir(), 'mp_');
    expect($tmp)->toBeString();
    $pdfPath = $tmp . '.pdf';
    rename($tmp, $pdfPath);
    file_put_contents($pdfPath, "%PDF-1.4\n");

    $capturedBody = '';
    $mockClient = new MockHttpClient(
        function (string $method, string $url, array $options) use (&$capturedBody): MockResponse {
            $capturedBody = collectDefaultApiClientRequestBody($options['body'] ?? '');
            return new MockResponse('{}', ['http_code' => 200]);
        }
    );

    try {
        $client = new StubbedDefaultApiClient($mockClient);
        $client->sendRequest(
            'POST',
            'http://example.com/upload',
            [],
            ['file' => new \SplFileObject($pdfPath)]
        );

        expect($capturedBody)->toContain('Content-Type: application/pdf');
    } finally {
        @unlink($pdfPath);
    }

    $guess = new \ReflectionMethod(DefaultApiClient::class, 'mimeTypeForFilename');
    expect($guess->invoke(null, 'doc.pdf'))->toBe('application/pdf');
    expect($guess->invoke(null, 'payload.json'))->toBe('application/json');
    expect($guess->invoke(null, 'notes.txt'))->toBe('text/plain');
    expect($guess->invoke(null, 'index.html'))->toBe('text/html');
});

test('a multipart part with no filename is sent as application octet stream', function (): void {
    $stream = fopen('php://temp', 'w+');
    expect($stream)->toBeResource();
    fwrite($stream, "\x00\xFF\x42 raw bytes");
    rewind($stream);

    $capturedBody = '';
    $mockClient = new MockHttpClient(
        function (string $method, string $url, array $options) use (&$capturedBody): MockResponse {
            $capturedBody = collectDefaultApiClientRequestBody($options['body'] ?? '');
            return new MockResponse('{}', ['http_code' => 200]);
        }
    );

    $client = new StubbedDefaultApiClient($mockClient);
    $client->sendRequest(
        'POST',
        'http://example.com/upload',
        [],
        ['file' => $stream]
    );

    expect($capturedBody)->toContain('Content-Type: application/octet-stream');
});

test('a caller supplied stream is left open after the request body is sent', function (): void {
    $stream = fopen('php://temp', 'w+');
    expect($stream)->toBeResource();
    fwrite($stream, 'raw bytes');
    rewind($stream);

    $capturedBody = '';
    $mockClient = new MockHttpClient(
        function (string $method, string $url, array $options) use (&$capturedBody): MockResponse {
            $capturedBody = collectDefaultApiClientRequestBody($options['body'] ?? '');
            return new MockResponse('{}', ['http_code' => 200]);
        }
    );

    (new StubbedDefaultApiClient($mockClient))->sendRequest(
        'POST',
        'http://example.com/upload',
        [],
        ['file' => $stream]
    );

    expect($capturedBody)->toContain('raw bytes');
    expect(is_resource($stream))->toBeTrue();
    if (is_resource($stream)) {
        fclose($stream);
    }
});

// -- Canonical behavior #5: non-ASCII multipart field name preserved as UTF-8 --

/* phpcs:ignore Generic.Files.LineLength.TooLong */
test('the charset parameter is read from a content type with or without quotes and is absent when none is named', function (): void {
    $quoted = new MockResponse("\xE9rreur", [
        'http_code' => 500,
        'response_headers' => ['Content-Type' => 'text/plain; charset="ISO-8859-1"'],
    ]);
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    $quotedResponse = (new StubbedDefaultApiClient(new MockHttpClient($quoted)))->sendRequest('GET', 'http://example.com/err', [], null);
    expect($quotedResponse->body)->toBe("\xC3\xA9rreur");

    $unquoted = new MockResponse("\xE9rreur", [
        'http_code' => 500,
        'response_headers' => ['Content-Type' => 'text/plain; charset=ISO-8859-1'],
    ]);
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    $unquotedResponse = (new StubbedDefaultApiClient(new MockHttpClient($unquoted)))->sendRequest('GET', 'http://example.com/err', [], null);
    expect($unquotedResponse->body)->toBe("\xC3\xA9rreur");

    $absent = new MockResponse("\xC3\xA9rreur", [
        'http_code' => 500,
        'response_headers' => ['Content-Type' => 'text/plain'],
    ]);
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    $absentResponse = (new StubbedDefaultApiClient(new MockHttpClient($absent)))->sendRequest('GET', 'http://example.com/err', [], null);
    expect($absentResponse->body)->toBe("\xC3\xA9rreur");

    $extract = new \ReflectionMethod(AbstractApiClient::class, 'extractCharset');
    $client = new StubbedDefaultApiClient(new MockHttpClient());
    expect($extract->invoke($client, 'text/plain; charset=ISO-8859-1'))->toBe('ISO-8859-1');
    expect($extract->invoke($client, 'text/plain'))->toBeNull();
    expect($extract->invoke($client, ''))->toBeNull();
    expect($extract->invoke($client, 'text/plain; charset="utf-8"'))->toBe('utf-8');
});

test('the charset parameter of a content type is read in any letter case and when quoted', function (): void {
    $extract = new \ReflectionMethod(AbstractApiClient::class, 'extractCharset');
    $client = new StubbedDefaultApiClient(new MockHttpClient());

    expect($extract->invoke($client, 'text/plain; charset="UTF-8"'))->toBe('UTF-8');
    expect($extract->invoke($client, 'text/plain; CHARSET=ISO-8859-1'))->toBe('ISO-8859-1');
    expect($extract->invoke($client, 'text/plain; Charset="utf-8"'))->toBe('utf-8');
    expect($extract->invoke($client, 'text/plain'))->toBeNull();
});

test('the charset parameter name is read regardless of its letter case', function (): void {
    $mockResponse = new MockResponse("\xE9", [
        'http_code' => 200,
        'response_headers' => ['Content-Type' => 'text/plain; CHARSET=iso-8859-1'],
    ]);
    $client = new StubbedDefaultApiClient(new MockHttpClient($mockResponse));

    $response = $client->sendRequest('GET', 'http://example.com/case', [], null);
    expect($response->body)->toBe("\xC3\xA9");
});

test('the charset in a response content type is honoured matched by parameter name only', function (): void {
    $body = "\xE9rreur"; // ISO-8859-1 'érreur'
    $mockResponse = new MockResponse($body, [
        'http_code' => 500,
        'response_headers' => ['Content-Type' => 'text/plain; charset=ISO-8859-1'],
    ]);
    $client = new StubbedDefaultApiClient(new MockHttpClient($mockResponse));

    $response = $client->sendRequest('GET', 'http://example.com/err', [], null);

    expect($response->statusCode)->toBe(500);
    expect($response->body)->toBe("\xC3\xA9rreur");

    $other = new MockResponse($body, [
        'http_code' => 500,
        'response_headers' => ['Content-Type' => 'text/plain; xcharset=ISO-8859-1'],
    ]);
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    $unmatched = (new StubbedDefaultApiClient(new MockHttpClient($other)))->sendRequest('GET', 'http://example.com/err', [], null);
    expect($unmatched->body)->not->toBe("\xC3\xA9rreur");
});

// -- Proxy auth (gap #29) --

test('leaves proxy auth header null when no proxy configured', function (): void {
    // Verify the transport accepts a proxy URL embedding user:pass and exposes it.
    // The actual proxy-auth header is constructed by Symfony's underlying CurlHttpClient.
    $opts = (new TransportOptionsBuilder())
        ->proxy('http://user:secret@proxy.example.com:8080')
        ->build();

    expect($opts->proxy)->toBe('http://user:secret@proxy.example.com:8080');
});

test('a configured proxy is used for both http and https requests', function (): void {
    $proxy = RawServer::serve("reply(\$socket, 502, 'Content-Length: 0');");
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    $client = new DefaultApiClient(TransportOptions::builder()->proxy(rtrim($proxy->url(), '/'))->maxRetries(0)->build());

    expect($client->sendRequest('GET', 'http://api.example.test/echo', [], null)->statusCode)->toBe(502);
    expect(fn (): mixed => $client->sendRequest('GET', 'https://api.example.test/echo', [], null))
        ->toThrow(NetworkException::class);

    /* curl may open a refused tunnel more than once, so each target counts once. */
    $targets = array_map(static fn (string $head): string => explode(' HTTP/', $head)[0], $proxy->heads());
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect(array_values(array_unique($targets)))->toBe(['GET http://api.example.test/echo', 'CONNECT api.example.test:443']);
});

// -- Gap BI: RFC 5987 filename* for non-ASCII multipart filenames --

test('a control character in a non ASCII multipart filename becomes an underscore in the fallback', function (): void {
    expect(DefaultApiClient::buildFilenameDirective("\u{E9}\tb.txt"))
        ->toBe('filename="__b.txt"; filename*=UTF-8\'\'%C3%A9%09b.txt');
});

test('a multipart filename with an embedded quote is backslash escaped', function (): void {
    expect(DefaultApiClient::buildFilenameDirective('a"b.txt'))->toBe('filename="a\\"b.txt"');
});

test('quotes and backslashes in multipart names are escaped so the part header stays well formed', function (): void {
    expect(DefaultApiClient::buildFilenameDirective('a"b\\c.txt'))->toBe('filename="a\\"b\\\\c.txt"');

    $sent = '';
    $transport = new MockHttpClient(function (string $method, string $url, array $options) use (&$sent): MockResponse {
        $sent = collectDefaultApiClientRequestBody($options['body'] ?? '');

        return new MockResponse('{}', ['http_code' => 200]);
    });

    (new StubbedDefaultApiClient($transport))->sendRequest('POST', 'http://example.com/upload', [], [
        'a"b\\c' => 'x',
    ]);

    expect($sent)->toContain("Content-Disposition: form-data; name=\"a\\\"b\\\\c\"\r\n\r\nx\r\n");
});

test('a model sent as a multipart part declares the application json media type', function (): void {
    $capturedBody = '';
    $mockClient = new MockHttpClient(
        function (string $method, string $url, array $options) use (&$capturedBody): MockResponse {
            $capturedBody = collectDefaultApiClientRequestBody($options['body'] ?? '');
            return new MockResponse('{}', ['http_code' => 200]);
        }
    );

    $client = new StubbedDefaultApiClient($mockClient);
    $client->sendRequest('POST', 'http://example.com/upload', [], [
        'model' => new MultipartModelPart(isEnabled: true),
    ]);

    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect($capturedBody)->toContain("Content-Disposition: form-data; name=\"model\"\r\nContent-Type: application/json\r\n");
});

test('multipart filename ascii only omits filename star', function (): void {
    $directive = DefaultApiClient::buildFilenameDirective('file.png');
    expect($directive)->toBe('filename="file.png"');
    expect($directive)->not->toContain('filename*=');
});

test('a multipart filename of ASCII characters with a tab has no filename star', function (): void {
    $directive = DefaultApiClient::buildFilenameDirective("a\tb.txt");
    expect($directive)->toBe("filename=\"a\tb.txt\"");
    expect($directive)->not->toContain('filename*=');
});

test('a non BMP character in a multipart filename becomes one underscore', function (): void {
    expect(DefaultApiClient::buildFilenameDirective("\u{1F600}.png"))
        ->toBe('filename="_.png"; filename*=UTF-8\'\'%F0%9F%98%80.png');
});

test('a non ASCII multipart filename is sent with an ASCII fallback and an RFC 5987 encoded form', function (): void {
    expect(DefaultApiClient::buildFilenameDirective("r\u{E9}sum\u{E9}.pdf"))
        ->toBe('filename="r_sum_.pdf"; filename*=UTF-8\'\'r%C3%A9sum%C3%A9.pdf');
    $directive = DefaultApiClient::buildFilenameDirective('日本.pdf');
    expect($directive)->toContain("filename*=UTF-8''");
    expect($directive)->toContain('%E6%97%A5%E6%9C%AC');
    expect($directive)->toStartWith('filename="');
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect(DefaultApiClient::buildFilenameDirective('résumé+a&b.pdf'))->toEndWith("filename*=UTF-8''r%C3%A9sum%C3%A9%2Ba%26b.pdf");
});

test('a non ASCII multipart filename is sent with a percent encoded extended form', function (): void {
    expect(DefaultApiClient::buildFilenameDirective("日本 *~.pdf"))
        ->toBe('filename="__ *~.pdf"; filename*=UTF-8\'\'%E6%97%A5%E6%9C%AC%20%2A~.pdf');
});

test('a multipart filename with a CR or LF is refused before sending', function (): void {
    foreach (["a\rb.pdf", "a\nb.pdf", "a\r\nb.pdf", "a\x00b.pdf"] as $bad) {
        try {
            DefaultApiClient::validateMultipartFilename($bad);
            test()->fail("expected InvalidArgumentException for: " . bin2hex($bad));
        } catch (\InvalidArgumentException) {
            // expected
        }
    }
    /* ASCII filename should not throw; record one assertion so PHPUnit
     * doesn't flag the test as risky. Avoids PHPStan's
     * method.alreadyNarrowedType complaint on assertTrue(true). */
    DefaultApiClient::validateMultipartFilename('file.png');
    expect(true)->toBeTrue();
});

// -- 3.1: sensitive-header allowlist includes API-key header names --

test('the sensitive header names include Authorization, Cookie and Proxy-Authorization', function (): void {
    $reflection = new \ReflectionClass(DefaultApiClient::class);
    /** @var list<string> $names */
    $names = $reflection->getConstant('SENSITIVE_HEADER_NAMES');
    expect($names)->toContain('authorization');
    expect($names)->toContain('cookie');
    expect($names)->toContain('proxy-authorization');
});

test('sensitive header names includes api key header names', function (): void {
    /* The codegen harvests every `apiKey, in=header` security scheme
     * from the spec and folds its header name (lowercased) into the
     * SENSITIVE_HEADER_NAMES constant. The fixture spec defines
     * X-API-Key and X-Internal-Key so both must appear. */
    $reflection = new \ReflectionClass(DefaultApiClient::class);
    /** @var list<string> $names */
    $names = $reflection->getConstant('SENSITIVE_HEADER_NAMES');
    expect($names)->toContain('x-api-key');
    expect($names)->toContain('x-internal-key');
    expect($names)->toContain("x-legacy'n&key");
    foreach ($names as $n) {
        expect($n)->toBe(strtolower($n));
    }
});

test('the request method takes the retry limit of the call', function (): void {
    $method = new \ReflectionMethod(DefaultApiClient::class, 'sendWithRetries');
    $limit = null;
    foreach ($method->getParameters() as $parameter) {
        if ($parameter->getName() === 'maxRetries') {
            $limit = $parameter;
        }
    }

    expect($limit)->toBeInstanceOf(\ReflectionParameter::class);
    assert($limit instanceof \ReflectionParameter);
    expect((string) $limit->getType())->toBe('?int');
    expect($limit->isDefaultValueAvailable())->toBeTrue();
    expect($limit->getDefaultValue())->toBeNull();

    $server = RawServer::serve(<<<'PHP'
        recordBody($socket, $head, $hit);
        replyJson($socket, 503, '{}');
        PHP);
    $client = new \PetstoreClient\Client(new BearerAuthenticator($server->url(''), 't'));
    expect(fn () => $client->request('GET', '/busy', options: new \PetstoreClient\RequestOptions(maxRetries: 0)))
        ->toThrow(\PetstoreClient\Errors\ServiceUnavailableException::class);
    expect($server->hits())->toBe(1);
});

test('api key header stripped on cross origin redirect', function (): void {
    /* End-to-end check: caller passes the spec-declared apiKey-in-header
     * names, server replies 302 to a different origin. Those headers must
     * NOT be present on the follow-up request (cross-origin sensitive-header
     * strip extended to API-key names per 3.1). The header names are derived
     * from the spec's apiKey-in-header security schemes at codegen time, so a
     * spec without such schemes omits this test entirely. */
    $hop1 = new MockResponse('', [
        'http_code' => 302,
        'response_headers' => ['Location' => 'https://other.example.com/final'],
    ]);
    $capturedHeaders = [];
    $hop2 = new MockResponse(
        'ok',
        ['http_code' => 200],
    );
    $transport = TransportOptions::builder()->followRedirects(true)->build();
    /* MockHttpClient records request options on its responses. We use a
     * closure form so we can capture the headers sent on hop 2. */
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    $mock = new MockHttpClient(function ($method, $url, array $options) use (&$capturedHeaders, $hop1, $hop2): \Symfony\Component\HttpClient\Response\MockResponse {
        static $hop = 0;
        $hop++;
        if ($hop === 1) {
            return $hop1;
        }
        /** @var array<int, string> $hdrs */
        $hdrs = $options['headers'] ?? [];
        foreach ($hdrs as $line) {
            $parts = explode(':', $line, 2);
            if (count($parts) === 2) {
                $capturedHeaders[strtolower(trim($parts[0]))] = trim($parts[1]);
            }
        }
        return $hop2;
    });
    $client = new StubbedDefaultApiClient($mock, $transport);

    $client->sendRequest('GET', 'https://api.example.com/start', [
        'X-API-Key' => 'secret-key',
        'X-Internal-Key' => 'secret-key',
        'X-Legacy\'n&Key' => 'secret-key',
    ], null);

    expect($capturedHeaders)->not->toHaveKey('x-api-key');
    expect($capturedHeaders)->not->toHaveKey('x-internal-key');
    expect($capturedHeaders)->not->toHaveKey('x-legacy\'n&key');
});

/* phpcs:ignore Generic.Files.LineLength.TooLong */
test('strips credential named headers and keeps the other default headers on a cross origin redirect', function (): void {
    $seen = [];
    $hop = 0;
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    $mock = new MockHttpClient(function (string $method, string $url, array $options) use (&$seen, &$hop): MockResponse {
        $hop++;
        if ($hop === 1) {
            return new MockResponse('', [
                'http_code' => 302,
                'response_headers' => ['Location' => 'https://other.example.com/final'],
            ]);
        }
        /** @var array<int, string> $lines */
        $lines = $options['headers'] ?? [];
        foreach ($lines as $line) {
            $parts = explode(':', $line, 2);
            if (count($parts) === 2) {
                $seen[strtolower(trim($parts[0]))] = trim($parts[1]);
            }
        }
        return new MockResponse('ok', ['http_code' => 200]);
    });
    $transport = TransportOptions::builder()
        ->followRedirects(true)
        ->defaultHeaders(['X-Tenant' => 'acme', 'X-Default-Token' => 'd'])
        ->build();
    $client = new StubbedDefaultApiClient($mock, $transport);

    $client->sendRequest('GET', 'https://api.example.com/start', [
        'X-Auth-Token' => 'secret-1',
        'Api-Key' => 'secret-2',
        'X-Trace' => 'keep-me',
    ], null);

    expect($seen)->not->toHaveKey('x-auth-token');
    expect($seen)->not->toHaveKey('api-key');
    expect($seen)->not->toHaveKey('x-default-token');
    expect($seen['x-tenant'] ?? null)->toBe('acme');
    expect($seen['x-trace'] ?? null)->toBe('keep-me');
});

test('a redirect to the explicit default port of the same origin keeps the Authorization header', function (): void {
    /* https://api.example.com and https://api.example.com:443 name the same origin, so the credential
     * must not be stripped as if the hop were cross origin. */
    $credential = 'Bearer ' . 'tok' . 'en-037';
    $seen = [];
    $hop = 0;
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    $mock = new MockHttpClient(function (string $method, string $url, array $options) use (&$seen, &$hop): MockResponse {
        $hop++;
        if ($hop === 1) {
            return new MockResponse('', [
                'http_code' => 302,
                'response_headers' => ['Location' => 'https://api.example.com:443/final'],
            ]);
        }
        /** @var array<int, string> $lines */
        $lines = $options['headers'] ?? [];
        foreach ($lines as $line) {
            $parts = explode(':', $line, 2);
            if (count($parts) === 2) {
                $seen[strtolower(trim($parts[0]))] = trim($parts[1]);
            }
        }
        return new MockResponse('ok', ['http_code' => 200]);
    });
    $client = new StubbedDefaultApiClient($mock, TransportOptions::builder()->followRedirects(true)->build());

    $client->sendRequest('GET', 'https://api.example.com/start', ['Authorization' => $credential], null);

    expect($seen['authorization'] ?? null)->toBe($credential);
});

test('the intermediate response of a refused redirect is released', function (): void {
    /* The probe flips its flag when the 3xx response object is destroyed, so the test observes the release itself. */
    /** @var \ArrayObject<string, mixed> $probe */
    $probe = new \ArrayObject(['released' => false]);
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    $mock = new MockHttpClient(fn(): MockResponse => new class ('', ['http_code' => 302, 'response_headers' => ['Location' => 'ftp://example.com/next']], $probe) extends MockResponse {
        /**
         * @param array<string, mixed> $info
         * @param \ArrayObject<string, mixed> $probe
         */
        public function __construct(string $body, array $info, private \ArrayObject $probe)
        {
            parent::__construct($body, $info);
        }

        public function __destruct()
        {
            $this->probe['released'] = true;
        }
    });
    $client = new StubbedDefaultApiClient($mock, TransportOptions::builder()->followRedirects(true)->build());

    expect(fn (): mixed => $client->sendRequest('GET', 'http://example.com/start', [], null))
        ->toThrow(\PetstoreClient\Errors\ApiException::class);
    expect($probe['released'])->toBeTrue();
});

test('every intermediate response of a followed redirect chain is released', function (): void {
    /** @var \ArrayObject<string, mixed> $probes */
    $probes = new \ArrayObject(['first' => false, 'second' => false]);
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    $redirect = (fn(string $location, string $key): MockResponse => new class ('', ['http_code' => 302, 'response_headers' => ['Location' => $location]], $probes, $key) extends MockResponse {
        /**
         * @param array<string, mixed> $info
         * @param \ArrayObject<string, mixed> $probes
         */
        public function __construct(string $body, array $info, private \ArrayObject $probes, private string $key)
        {
            parent::__construct($body, $info);
        }

        public function __destruct()
        {
            $this->probes[$this->key] = true;
        }
    });
    $mock = new MockHttpClient(fn(string $method, string $url): MockResponse => match ($url) {
        'http://example.com/start' => $redirect('http://example.com/middle', 'first'),
        'http://example.com/middle' => $redirect('http://example.com/end', 'second'),
        default => new MockResponse('done', ['http_code' => 200]),
    });
    $client = new StubbedDefaultApiClient($mock, TransportOptions::builder()->followRedirects(true)->build());

    $response = $client->sendRequest('GET', 'http://example.com/start', [], null);

    expect($response->statusCode)->toBe(200);
    expect($probes['first'])->toBeTrue();
    expect($probes['second'])->toBeTrue();
});

test('every redirect response is released when the redirect budget runs out', function (): void {
    /** @var \ArrayObject<string, mixed> $probes */
    $probes = new \ArrayObject(['first' => false, 'second' => false]);
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    $redirect = (fn(string $location, string $key): MockResponse => new class ('', ['http_code' => 302, 'response_headers' => ['Location' => $location]], $probes, $key) extends MockResponse {
        /**
         * @param array<string, mixed> $info
         * @param \ArrayObject<string, mixed> $probes
         */
        public function __construct(string $body, array $info, private \ArrayObject $probes, private string $key)
        {
            parent::__construct($body, $info);
        }

        public function __destruct()
        {
            $this->probes[$this->key] = true;
        }
    });
    $mock = new MockHttpClient(fn(string $method, string $url): MockResponse => match ($url) {
        'http://example.com/start' => $redirect('http://example.com/middle', 'first'),
        default => $redirect('http://example.com/end', 'second'),
    });
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    $client = new StubbedDefaultApiClient($mock, TransportOptions::builder()->followRedirects(true)->maxRedirects(1)->build());

    expect(fn (): mixed => $client->sendRequest('GET', 'http://example.com/start', [], null))
        ->toThrow(\PetstoreClient\Errors\ApiException::class);
    expect($probes['first'])->toBeTrue();
    expect($probes['second'])->toBeTrue();
});

/* phpcs:ignore Generic.Files.LineLength.TooLong */
test('exactly the five redirect statuses are followed and no other status is', function (int $status, bool $followed): void {
    /** @var list<string> $urls */
    $urls = [];
    $mock = new MockHttpClient(function (string $method, string $url) use (&$urls, $status): MockResponse {
        $urls[] = $url;

        return $url === 'http://example.com/start'
            /* phpcs:ignore Generic.Files.LineLength.TooLong */
            ? new MockResponse('', ['http_code' => $status, 'response_headers' => ['Location' => 'http://example.com/next']])
            : new MockResponse('done', ['http_code' => 200]);
    });
    $client = new StubbedDefaultApiClient($mock, TransportOptions::builder()->followRedirects(true)->build());

    $response = $client->sendRequest('GET', 'http://example.com/start', [], null);

    expect($response->statusCode)->toBe($followed ? 200 : $status);
    expect($urls)->toBe($followed
        ? ['http://example.com/start', 'http://example.com/next']
        : ['http://example.com/start']);
})->with([
    [300, false],
    [301, true],
    [302, true],
    [303, true],
    [304, false],
    [305, false],
    [306, false],
    [307, true],
    [308, true],
]);

test('cross origin redirect strips sensitive headers whatever the letter case of their names', function (): void {
    /* The classic credential carriers (Authorization, Cookie,
     * Proxy-Authorization) are ALWAYS stripped on a cross-origin hop,
     * regardless of whether the spec declared any apiKey-in-header schemes.
     * Non-credential headers must survive the hop. */
    $hop1 = new MockResponse('', [
        'http_code' => 302,
        'response_headers' => ['Location' => 'https://other.example.com/final'],
    ]);
    $capturedHeaders = [];
    $hop2 = new MockResponse('ok', ['http_code' => 200]);
    $transport = TransportOptions::builder()->followRedirects(true)->build();
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    $mock = new MockHttpClient(function ($method, $url, array $options) use (&$capturedHeaders, $hop1, $hop2): \Symfony\Component\HttpClient\Response\MockResponse {
        static $hop = 0;
        $hop++;
        if ($hop === 1) {
            return $hop1;
        }
        /** @var array<int, string> $hdrs */
        $hdrs = $options['headers'] ?? [];
        foreach ($hdrs as $line) {
            $parts = explode(':', $line, 2);
            if (count($parts) === 2) {
                $capturedHeaders[strtolower(trim($parts[0]))] = trim($parts[1]);
            }
        }
        return $hop2;
    });
    $client = new StubbedDefaultApiClient($mock, $transport);

    $client->sendRequest('GET', 'https://api.example.com/start', [
        'AUTHORIZATION' => 'Bearer secret',
        'cOoKiE' => 'session=xyz',
        'X-Trace' => 'keep',
    ], null);

    expect($capturedHeaders)->not->toHaveKey('authorization');
    expect($capturedHeaders)->not->toHaveKey('cookie');
    expect($capturedHeaders)->toHaveKey('x-trace');
});

// -- 3.2: noRedirect arg suppresses redirect following --

test('a parent segment in a relative location is removed when it is resolved', function (): void {
    expect(DefaultApiClient::resolveUrl('https://h.example.com/v1/items/1?x=1', '../owners/9'))
        ->toBe('https://h.example.com/v1/owners/9');
});

test('a current segment in a relative location is removed when it is resolved', function (): void {
    expect(DefaultApiClient::resolveUrl('https://h.example.com/v1/items/1?x=1', './a'))
        ->toBe('https://h.example.com/v1/items/a');
});

test('a location with an absolute path keeps its own query and fragment', function (): void {
    expect(DefaultApiClient::resolveUrl('https://h.example.com/v1/items/1?x=1', '/x/y?z=1#f'))
        ->toBe('https://h.example.com/x/y?z=1#f');
});

test('a protocol relative location takes the scheme of the request', function (): void {
    expect(DefaultApiClient::resolveUrl('https://h.example.com/v1/items/1?x=1', '//other.example.com/p'))
        ->toBe('https://other.example.com/p');
});

test('an absolute location is resolved to itself without change', function (): void {
    expect(DefaultApiClient::resolveUrl('https://h.example.com/v1/items/1?x=1', 'FILE:///etc/passwd'))
        ->toBe('FILE:///etc/passwd');
});

/* phpcs:ignore Generic.Files.LineLength.TooLong */
test('a relative Location is resolved against the URL of the request that received the redirect', function (string $location, string $expected): void {
    $urls = [];
    $mockClient = new MockHttpClient(
        function (string $method, string $url) use (&$urls, $location): MockResponse {
            $urls[] = $url;
            return count($urls) === 1
                ? new MockResponse('', ['http_code' => 302, 'response_headers' => ['Location' => $location]])
                : new MockResponse('ok', ['http_code' => 200]);
        }
    );
    $transport = TransportOptions::builder()->followRedirects(true)->build();
    $client = new StubbedDefaultApiClient($mockClient, $transport);

    $client->sendRequest('GET', 'https://h/v1/items/1?x=1', [], null);

    expect($urls[1])->toBe($expected);
})->with([
    'query only' => ['?page=2', 'https://h/v1/items/1?page=2'],
    'parent segment' => ['../owners/9', 'https://h/v1/owners/9'],
    'current segment' => ['./a', 'https://h/v1/items/a'],
    'sibling' => ['b', 'https://h/v1/items/b'],
    'absolute path' => ['/z', 'https://h/z'],
]);

// -- 3.3: HTTPS -> HTTP body replay guard --

test('a downgrade to http with a replayable body is refused on a 307 redirect', function (): void {
    /* Gap 3.3 / T-D2: a 307 from an HTTPS origin pointing at an HTTP URL
     * must NOT replay the body in plaintext. The downgrade is refused by
     * raising an SDK-typed ApiException (not by silently returning the
     * 307), matching the throwing SDKs. */
    $downgrade = new MockResponse('', [
        'http_code' => 307,
        'response_headers' => ['Location' => 'http://insecure.example.com/sink'],
    ]);
    $transport = TransportOptions::builder()->followRedirects(true)->build();
    $client = new StubbedDefaultApiClient(new MockHttpClient([$downgrade]), $transport);

    expect(fn (): mixed => $client->sendRequest('POST', 'https://api.example.com/secret', [], 'sensitive=payload'))
        ->toThrow(function (\Exception $e): void {
            /* A refused redirect is a response that arrived but could not
             * be used: exactly ApiException, carrying the real status. */
            expect($e::class)->toBe(ApiException::class);
            if (!$e instanceof ApiException) {
                return;
            }
            expect($e->getCode())->toBe(307);
            expect($e->getMessage())->toBe(
                'Refusing to replay request body across HTTPS->HTTP redirect: '
                . 'https://api.example.com/secret -> http://insecure.example.com/sink'
            );
            expect($e->getResponseHeaders()?->lines())->toHaveKey('location');
        });
});

test('a body is replayed on a redirect from https to http only when it is empty', function (): void {
    $send = static function (mixed $body): int {
        $downgrade = new MockResponse('', [
            'http_code' => 307,
            'response_headers' => ['Location' => 'http://insecure.example.com/sink'],
        ]);
        $final = new MockResponse('ok', ['http_code' => 200]);
        $transport = TransportOptions::builder()->followRedirects(true)->build();
        $client = new StubbedDefaultApiClient(new MockHttpClient([$downgrade, $final]), $transport);

        return $client->sendRequest('PUT', 'https://api.example.com/secret', [], $body)->statusCode;
    };
    $refused = static function (\Exception $e): void {
        expect($e::class)->toBe(ApiException::class);
        expect($e->getCode())->toBe(307);
    };

    expect($send(''))->toBe(200);
    expect(fn (): int => $send('x'))->toThrow($refused);
    expect(fn (): int => $send(BodySource::once(fopen('data:,x', 'rb'))))->toThrow($refused);
});

test('a single use request body refuses a second send with an invalid state error', function (): void {
    $body = BodySource::once(fopen('data:,x', 'rb'));
    iterator_to_array($body->chunks());

    expect(fn (): \Generator => $body->chunks())->toThrow(\LogicException::class);
});

test('the default client exposes the retry limit and timeout of its transport options', function (): void {
    $client = new DefaultApiClient(TransportOptions::builder()->maxRetries(4)->timeout(2500)->build());
    $options = (new \ReflectionProperty(AbstractApiClient::class, 'transportOptions'))->getValue($client);
    \assert($options instanceof TransportOptions);
    expect($options->maxRetries)->toBe(4);
    expect($options->timeout)->toBe(2500);
});

test('a call with redirects turned off keeps the timeout and connection settings of the client', function (): void {
    $seen = [];
    $factory = function (string $method, string $url, array $options) use (&$seen): MockResponse {
        $seen[] = $options;

        return new MockResponse('', [
            'http_code' => 302,
            'response_headers' => ['Location' => 'http://example.com/next'],
        ]);
    };
    $transport = TransportOptions::builder()->timeout(7000)->followRedirects(true)->build();
    $client = new StubbedDefaultApiClient(new MockHttpClient($factory), $transport);

    $response = $client->sendRequest('GET', 'http://example.com/start', [], null, true);

    expect($response->statusCode)->toBe(302);
    expect($seen)->toHaveCount(1);
    expect($seen[0]['timeout'])->toEqualWithDelta(7.0, 0.5);
    expect($seen[0]['max_duration'])->toEqualWithDelta(7.0, 0.5);
});

test('a put with a body is not replayed across a 301 from https to http', function (): void {
    $downgrade = new MockResponse('', [
        'http_code' => 301,
        'response_headers' => ['Location' => 'http://insecure.example.com/landing'],
    ]);
    $transport = TransportOptions::builder()->followRedirects(true)->build();
    $http = new MockHttpClient([$downgrade]);
    $client = new StubbedDefaultApiClient($http, $transport);

    expect(fn (): mixed => $client->sendRequest('PUT', 'https://api.example.com/r', [], 'k=v'))
        ->toThrow(function (\Exception $e): void {
            expect($e::class)->toBe(ApiException::class);
            expect($e->getCode())->toBe(301);
        });
    expect($http->getRequestsCount())->toBe(1);
});

test('refuses to replay POST body when redirected from HTTPS to HTTP', function (): void {
    $downgrade = new MockResponse('', [
        'http_code' => 308,
        'response_headers' => ['Location' => 'http://insecure.example.com/sink'],
    ]);
    $transport = TransportOptions::builder()->followRedirects(true)->build();
    $client = new StubbedDefaultApiClient(new MockHttpClient([$downgrade]), $transport);

    expect(fn (): mixed => $client->sendRequest('PUT', 'https://api.example.com/secret', [], 'k=v'))
        ->toThrow(function (\Exception $e): void {
            /* A refused redirect is a response that arrived but could not
             * be used: exactly ApiException, carrying the real status. */
            expect($e::class)->toBe(ApiException::class);
            expect($e->getCode())->toBe(308);
        });
});

test('a bodyless request is followed across a redirect from https to http since no body is sent', function (): void {
    /* The downgrade guard only fires for body-bearing replays. A plain
     * GET (no body) is allowed to follow a 307/308 downgrade since
     * there's no body to leak. */
    $downgrade = new MockResponse('', [
        'http_code' => 307,
        'response_headers' => ['Location' => 'http://insecure.example.com/final'],
    ]);
    $final = new MockResponse('ok', ['http_code' => 200]);
    $transport = TransportOptions::builder()->followRedirects(true)->build();
    $urls = [];
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    $http = new MockHttpClient(static function (string $method, string $url) use (&$urls, $downgrade, $final): MockResponse {
        $urls[] = $method . ' ' . $url;

        return count($urls) === 1 ? $downgrade : $final;
    });
    $client = new StubbedDefaultApiClient($http, $transport);

    $response = $client->sendRequest('GET', 'https://api.example.com/start', [], null);

    expect($response->statusCode)->toBe(200);
    expect($response->body)->toBe('ok');
    expect($urls)->toBe([
        'GET https://api.example.com/start',
        'GET http://insecure.example.com/final',
    ]);
});

test('a 307 or 308 redirect keeps the method, body and content type', function (): void {
    /* Same-scheme HTTPS redirects must still replay the body; the guard
     * only applies to the downgrade direction. */
    $hop = new MockResponse('', [
        'http_code' => 307,
        'response_headers' => ['Location' => 'https://api.example.com/final'],
    ]);
    $final = new MockResponse('ok', ['http_code' => 200]);
    $transport = TransportOptions::builder()->followRedirects(true)->build();
    $client = new StubbedDefaultApiClient(new MockHttpClient([$hop, $final]), $transport);

    $response = $client->sendRequest('POST', 'https://api.example.com/start', [], 'k=v');

    expect($response->statusCode)->toBe(200);
});

test('a method keeping redirect sends a text body again with its content type', function (): void {
    $seen = [];
    $responses = [
        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        new MockResponse('', ['http_code' => 307, 'response_headers' => ['Location' => 'https://api.example.com/landed']]),
        new MockResponse('ok', ['http_code' => 200]),
    ];
    $mockClient = new MockHttpClient(
        function (string $method, string $url, array $options) use (&$seen, $responses): MockResponse {
            $contentType = null;
            foreach ($options['normalized_headers'] ?? [] as $name => $values) {
                if ($name === 'content-type') {
                    $contentType = explode(': ', $values[0], 2)[1];
                }
            }
            /* phpcs:ignore Generic.Files.LineLength.TooLong */
            $seen[] = ['body' => collectDefaultApiClientRequestBody($options['body'] ?? ''), 'contentType' => $contentType];
            return $responses[count($seen) - 1];
        }
    );
    $transport = TransportOptions::builder()->followRedirects(true)->build();
    $client = new StubbedDefaultApiClient($mockClient, $transport);

    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    $response = $client->sendRequest('POST', 'https://api.example.com/start', ['Content-Type' => 'application/x-www-form-urlencoded'], 'a=1&b=2');

    expect($response->statusCode)->toBe(200);
    expect($seen)->toHaveCount(2);
    expect($seen[1]['body'])->toBe('a=1&b=2');
    expect($seen[1]['contentType'])->toBe('application/x-www-form-urlencoded');
});

// -- N1: redirect body-replay guard fires on 301, 302, 307 and 308 --
//
// A body is never replayed across an HTTPS->HTTP redirect. 307/308 keep their
// refusal; 301/302 are refused too, so a 302 with a body throws
// rather than being followed as a GET without the body.

test('a 303 from https to http is followed, 301 or 302 with body refused', function (): void {
    $downgrade = new MockResponse('', [
        'http_code' => 302,
        'response_headers' => ['Location' => 'http://insecure.example.com/final'],
    ]);
    $final = new MockResponse('{"method":"GET","body":""}', ['http_code' => 200]);
    $transport = TransportOptions::builder()->followRedirects(true)->build();
    $client = new StubbedDefaultApiClient(new MockHttpClient([$downgrade, $final]), $transport);

    expect(fn (): mixed => $client->sendRequest('POST', 'https://api.example.com/start', [], 'sensitive=payload'))
        ->toThrow(ApiException::class);
});

test('a request body is not replayed across a 301 from HTTPS to HTTP and the call fails', function (int $status): void {
    $seen = [];
    $redirect = new MockResponse('', [
        'http_code' => $status,
        'response_headers' => ['Location' => 'http://insecure.example.com/sink'],
    ]);
    $factory = function (string $method, string $url) use (&$seen, $redirect): MockResponse {
        $seen[] = [$method, $url];
        return $redirect;
    };
    $transport = TransportOptions::builder()->followRedirects(true)->build();
    $client = new StubbedDefaultApiClient(new MockHttpClient($factory), $transport);

    expect(fn (): mixed => $client->sendRequest('POST', 'https://api.example.com/secret', [], 'sensitive=payload'))
        ->toThrow(ApiException::class);
    expect(count($seen))->toBe(1);
})->with([301, 302]);

/* phpcs:ignore Generic.Files.LineLength.TooLong */
test('a 307 redirect that keeps the scheme or upgrades to https is not refused', function (string $start, string $location): void {
    $hop = new MockResponse('', ['http_code' => 307, 'response_headers' => ['Location' => $location]]);
    $final = new MockResponse('ok', ['http_code' => 200]);
    $transport = TransportOptions::builder()->followRedirects(true)->build();
    $client = new StubbedDefaultApiClient(new MockHttpClient([$hop, $final]), $transport);

    $response = $client->sendRequest('POST', $start, [], 'k=v');

    expect($response->statusCode)->toBe(200);
})->with([
    'same scheme' => ['https://api.example.com/start', 'https://api.example.com/final'],
    'http upgraded to https' => ['http://api.example.com/start', 'https://api.example.com/final'],
]);

test('a Location holding only a query keeps the redirected path and replaces its query', function (): void {
    $urls = [];
    $mockClient = new MockHttpClient(
        function (string $method, string $url) use (&$urls): MockResponse {
            $urls[] = $url;
            return count($urls) === 1
                ? new MockResponse('', ['http_code' => 302, 'response_headers' => ['Location' => '?y=2']])
                : new MockResponse('ok', ['http_code' => 200]);
        }
    );
    $transport = TransportOptions::builder()->followRedirects(true)->build();
    $client = new StubbedDefaultApiClient($mockClient, $transport);

    $response = $client->sendRequest('GET', 'https://api.example.com/a/b?x=1', [], null);

    expect($response->statusCode)->toBe(200);
    expect($urls)->toBe(['https://api.example.com/a/b?x=1', 'https://api.example.com/a/b?y=2']);
});

test('credentials removed by a cross origin redirect are not restored on a later return', function (): void {
    $hopHeaders = [];
    $mockClient = new MockHttpClient(
        function (string $method, string $url, array $options) use (&$hopHeaders): MockResponse {
            $hopHeaders[] = $options['headers'] ?? [];
            if ($url === 'https://api.example.com/start') {
                /* phpcs:ignore Generic.Files.LineLength.TooLong */
                return new MockResponse('', ['http_code' => 302, 'response_headers' => ['Location' => 'https://other.example.com/mid']]);
            }
            if ($url === 'https://other.example.com/mid') {
                /* phpcs:ignore Generic.Files.LineLength.TooLong */
                return new MockResponse('', ['http_code' => 302, 'response_headers' => ['Location' => 'https://api.example.com/end']]);
            }
            return new MockResponse('ok', ['http_code' => 200]);
        }
    );
    $transport = TransportOptions::builder()->followRedirects(true)->build();
    $client = new StubbedDefaultApiClient($mockClient, $transport);

    $client->sendRequest('GET', 'https://api.example.com/start', ['Authorization' => 'Bearer abc'], null);

    $last = array_map(static fn (string $line): string => strtolower(explode(':', $line, 2)[0]), end($hopHeaders));
    expect($last)->not->toContain('authorization');
});

test('a header set for a single call is treated as a credential header when a redirect is followed', function (): void {
    $hopHeaders = [];
    $mockClient = new MockHttpClient(
        function (string $method, string $url, array $options) use (&$hopHeaders): MockResponse {
            $hopHeaders[] = $options['headers'] ?? [];
            if ($url === 'https://api.example.com/start') {
                /* phpcs:ignore Generic.Files.LineLength.TooLong */
                return new MockResponse('', ['http_code' => 302, 'response_headers' => ['Location' => 'https://other.example.com/final']]);
            }
            return new MockResponse('ok', ['http_code' => 200]);
        }
    );
    $transport = TransportOptions::builder()->followRedirects(true)->build();
    $client = new StubbedDefaultApiClient($mockClient, $transport);

    $client->sendRequest('GET', 'https://api.example.com/start', ['X-Call-Token' => 'abc'], null);

    $names = static fn (array $headers): array => array_map(
        static fn (string $line): string => strtolower(explode(':', $line, 2)[0]),
        $headers
    );
    expect($hopHeaders)->toHaveCount(2);
    expect($names($hopHeaders[0]))->toContain('x-call-token');
    expect($names(end($hopHeaders)))->not->toContain('x-call-token');
});

test('a proxy credential the sdk adds is not resent when a redirect changes origin', function (): void {
    $hopHeaders = [];
    $mockClient = new MockHttpClient(
        function (string $method, string $url, array $options) use (&$hopHeaders): MockResponse {
            $hopHeaders[] = $options['headers'] ?? [];
            if ($url === 'https://api.example.com/start') {
                /* phpcs:ignore Generic.Files.LineLength.TooLong */
                return new MockResponse('', ['http_code' => 302, 'response_headers' => ['Location' => 'https://other.example.com/final']]);
            }
            return new MockResponse('ok', ['http_code' => 200]);
        }
    );
    $transport = TransportOptions::builder()->followRedirects(true)->build();
    $client = new StubbedDefaultApiClient($mockClient, $transport);

    $client->sendRequest('GET', 'https://api.example.com/start', ['Proxy-Authorization' => 'Basic dXNlcjpwYXNz'], null);

    $last = array_map(static fn (string $line): string => strtolower(explode(':', $line, 2)[0]), end($hopHeaders));
    expect($last)->not->toContain('proxy-authorization');
});

// -- T-D1: redirect-exhaustion throws "too many redirects" --

test('raises api error when the redirect budget is exhausted', function (): void {
    /* When the response is still a 3xx after the redirect budget is
     * exhausted, the client must raise an SDK-typed ApiException rather
     * than silently returning the last 3xx as a normal response. */
    $loop = [];
    for ($i = 0; $i < 30; $i++) {
        $loop[] = new MockResponse('', [
            'http_code' => 302,
            'response_headers' => ['Location' => 'https://api.example.com/next/' . $i],
        ]);
    }
    $transport = TransportOptions::builder()->followRedirects(true)->maxRedirects(3)->build();
    $client = new StubbedDefaultApiClient(new MockHttpClient($loop), $transport);

    expect(fn (): mixed => $client->sendRequest('GET', 'https://api.example.com/start', [], null))
        ->toThrow(function (\Exception $e): void {
            /* A refused redirect is a response that arrived but could not
             * be used: exactly ApiException, carrying the real status. */
            expect($e::class)->toBe(ApiException::class);
            if (!$e instanceof ApiException) {
                return;
            }
            expect($e->getCode())->toBe(302);
            expect($e->getMessage())->toBe('Too many redirects (exceeded 3)');
            expect($e->getResponseHeaders()?->lines())->toHaveKey('location');
        });
});

test('the client returns the last 3xx without a Location when the redirect budget is used up', function (): void {
    $client = new StubbedDefaultApiClient(new MockHttpClient([
        new MockResponse('', ['http_code' => 302, 'response_headers' => ['Location' => '/a']]),
        new MockResponse('', ['http_code' => 302]),
    ]), TransportOptions::builder()->followRedirects(true)->maxRedirects(1)->build());

    $response = $client->sendRequest('GET', 'https://api.example.com/start', [], null);

    expect($response->statusCode)->toBe(302);
});

test('the token endpoint request never carries the transports default headers', function (): void {
    $seen = [];
    $factory = function (string $method, string $url, array $options) use (&$seen): MockResponse {
        $seen = $options['headers'];
        return new MockResponse('{}', ['http_code' => 200]);
    };
    $transport = TransportOptions::builder()
        ->defaultHeaders(['Authorization' => 'Bearer api-only', 'X-Tenant' => 't1'])
        ->build();
    $client = new StubbedDefaultApiClient(new MockHttpClient($factory), $transport);

    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    $client->sendRequest('POST', 'https://auth.example.com/token', ['Accept' => 'application/json'], 'a=b', noRedirect: true, noDefaultHeaders: true);
    $lines = strtolower(implode("\n", $seen));
    expect($lines)->not->toContain('authorization:');
    expect($lines)->not->toContain('x-tenant');

    $client->sendRequest('GET', 'https://api.example.com/items', [], null);
    $lines = strtolower(implode("\n", $seen));
    expect($lines)->toContain('authorization: bearer api-only');
    expect($lines)->toContain('x-tenant: t1');
});

test('a request opting out of default headers sends none and the next request sends them again', function (): void {
    $seen = [];
    $factory = function (string $method, string $url, array $options) use (&$seen): MockResponse {
        $seen[] = [$url, strtolower(implode("\n", $options['headers']))];
        return $url === 'https://idp.example.com/start'
            /* phpcs:ignore Generic.Files.LineLength.TooLong */
            ? new MockResponse('', ['http_code' => 302, 'response_headers' => ['Location' => 'https://idp.example.com/final']])
            : new MockResponse('{}', ['http_code' => 200]);
    };
    $transport = TransportOptions::builder()
        ->defaultHeaders(['Authorization' => 'Bearer api-only'])
        ->followRedirects(true)
        ->build();
    $client = new StubbedDefaultApiClient(new MockHttpClient($factory), $transport);

    $response = $client->sendRequest('GET', 'https://idp.example.com/start', [], null, noDefaultHeaders: true);

    expect($response->statusCode)->toBe(200);
    expect($seen)->toHaveCount(2);
    expect($seen[0][1])->not->toContain('authorization:');
    expect($seen[1][1])->not->toContain('authorization:');
    $next = [];
    $factory = function (string $method, string $url, array $options) use (&$next): MockResponse {
        $next[] = strtolower(implode("\n", $options['headers']));

        return new MockResponse('{}', ['http_code' => 200]);
    };
    $transport = TransportOptions::builder()->defaultHeaders(['X-Default' => 'd'])->build();
    $client = new StubbedDefaultApiClient(new MockHttpClient($factory), $transport);

    $client->sendRequest('POST', 'https://example.com/token', [], 'a=b', noRedirect: true, noDefaultHeaders: true);
    $client->sendRequest('GET', 'https://example.com/x', [], null);

    expect($next[0])->not->toContain('x-default:');
    expect($next[1])->toContain('x-default: d');

    $server = RawServer::serve(<<<'PHP'
        replyJson($socket, 200, '{"name":"Rex","links":[]}');
        PHP);
    $api = new \PetstoreClient\Api\RequestApi(
        new DefaultApiClient(TransportOptions::builder()->defaultHeader('X-Transport', 't')->build()),
        new Configuration($server->url('/v1')),
        new BearerAuthenticator($server->url('/v1'), 't0')
    );

    $api->send('GET', '/items/7', options: new \PetstoreClient\RequestOptions(omitHeaders: ['x-TRANSPORT']));
    expect($server->header('X-Transport', 0))->toBeNull();

    $api->send('GET', '/items/7');
    expect($server->header('X-Transport', 1))->toBe('t');

    /* A generated operation takes the names in its own options class. */
    $refusing = RawServer::serve(<<<'PHP'
        replyJson($socket, 404, '{}');
        PHP);
    $client = new \PetstoreClient\Client(
        new BearerAuthenticator($refusing->url('/v1'), 't0'),
        null,
        new DefaultApiClient(TransportOptions::builder()->defaultHeader('X-Transport', 't')->maxRetries(0)->build())
    );
    foreach ([['x-TRANSPORT'], null] as $omitted) {
        /* The request URL keeps an operation that has servers of its own on the test server. */
        $options = new \PetstoreClient\Api\Options\SearchDocumentsOptions(
            omitHeaders: $omitted,
            requestUrl: $refusing->url('/v1/things')
        );
        expect(function () use ($client, $options): void {
            $client->documents->searchDocuments($options);
        })->toThrow(\PetstoreClient\Errors\NotFoundException::class);
    }
    expect($refusing->hits())->toBe(2);
    expect($refusing->header('X-Transport', 0))->toBeNull();
    expect($refusing->header('X-Transport', 1))->toBe('t');
});

test('a request that only refuses redirects still carries the transport default headers', function (): void {
    $seen = '';
    $factory = function (string $method, string $url, array $options) use (&$seen): MockResponse {
        $seen = strtolower(implode("\n", $options['headers']));
        return new MockResponse('{}', ['http_code' => 200]);
    };
    $transport = TransportOptions::builder()->defaultHeaders(['Authorization' => 'Bearer api-only'])->build();
    $client = new StubbedDefaultApiClient(new MockHttpClient($factory), $transport);

    $client->sendRequest('GET', 'https://api.example.com/items', [], null, noRedirect: true);

    expect($seen)->toContain('authorization: bearer api-only');
});

test('a callers lower case accept encoding suppresses the SDKs own', function (): void {
    $seen = [];
    $factory = function (string $method, string $url, array $options) use (&$seen): MockResponse {
        $seen = $options['headers'];
        return new MockResponse('ok', ['http_code' => 200]);
    };
    $transport = TransportOptions::builder()->defaultHeaders(['accept-encoding' => 'identity'])->build();
    $client = new StubbedDefaultApiClient(new MockHttpClient($factory), $transport);

    $client->sendRequest('GET', 'https://api.example.com/x', [], null);

    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    $lines = array_values(array_filter($seen, static fn (string $line): bool => stripos($line, 'accept-encoding:') === 0));
    expect($lines)->toHaveCount(1);
    expect(strtolower(trim($lines[0])))->toBe('accept-encoding: identity');
    expect(implode("\n", $seen))->not->toContain('gzip');
});

// -- T-D3: redirect to a non-http(s) scheme throws --

test('a redirect to a non http or https scheme raises an API exception', function (): void {
    /* A Location pointing at file:/javascript:/data: must be refused
     * loudly with an SDK-typed ApiException, not silently returned. */
    $redirect = new MockResponse('', [
        'http_code' => 302,
        'response_headers' => ['Location' => 'file:///etc/passwd'],
    ]);
    $transport = TransportOptions::builder()->followRedirects(true)->build();
    $client = new StubbedDefaultApiClient(new MockHttpClient([$redirect]), $transport);

    expect(fn (): mixed => $client->sendRequest('GET', 'https://api.example.com/start', [], null))
        ->toThrow(function (\Exception $e): void {
            /* A refused redirect is a response that arrived but could not
             * be used: exactly ApiException, carrying the real status. */
            expect($e::class)->toBe(ApiException::class);
            if (!$e instanceof ApiException) {
                return;
            }
            expect($e->getCode())->toBe(302);
            expect($e->getMessage())->toBe('Refusing to follow redirect to non-HTTP(S) URL: file:///etc/passwd');
            expect($e->getResponseHeaders()?->lines())->toHaveKey('location');
        });
});

// -- T-D4: use-after-close raises the built-in state error --

test('closing a client releases its transport at once', function (): void {
    $client = new StubbedDefaultApiClient(new MockHttpClient(new MockResponse('ok', ['http_code' => 200])));
    $client->close();
    $client->close();

    expect(fn (): mixed => $client->sendRequest('GET', 'http://example.com/x', [], null))
        ->toThrow(\LogicException::class);
});

test('closing a client releases the transport it created at once', function (): void {
    $transport = new class extends MockHttpClient {
        public int $resets = 0;

        public function reset(): void
        {
            $this->resets++;
            parent::reset();
        }
    };
    $client = new StubbedDefaultApiClient($transport);

    $client->close();

    expect($transport->resets)->toBe(1);
});

test('closing the client closes the kept alive connection it holds', function (): void {
    $server = RawServer::serve(<<<'PHP'
        fwrite($socket, "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 2\r\n\r\n{}");
        holdUntilGone($socket);
        gone();
        PHP);
    $client = new DefaultApiClient();

    expect($client->sendRequest('GET', $server->url('/kept-alive'), [], null)->statusCode)->toBe(200);
    expect($server->awaitClientGone(0.2))->toBeFalse();
    $client->close();

    expect($server->awaitClientGone(5.0))->toBeTrue();
});

test('a missing or invalid ca certificate file is refused when the client is built', function (): void {
    /* ca-cert-fail-fast: an explicitly configured CA certificate path that
     * cannot be read or parsed must fail fast at construction rather than
     * silently falling back to the system trust store (security theater). It
     * is a configuration mistake, so the type is \InvalidArgumentException. */
    $transport = TransportOptions::builder()->caCertPath('/nonexistent/ca.pem')->build();

    expect(fn (): mixed => new DefaultApiClient($transport))
        ->toThrow(function (\Exception $e): void {
            expect($e::class)->toBe(\InvalidArgumentException::class);
            expect($e)->not->toBeInstanceOf(\PetstoreClient\Errors\OpenAPIException::class);
        });
});

test('garbage PEM ca cert path raises argument error at construction', function (): void {
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    /* A CA file that exists but holds no PEM block must fail as \InvalidArgumentException, the same as a missing one. */
    $path = tempnam(sys_get_temp_dir(), 'bogus-ca');
    \assert(is_string($path));
    file_put_contents($path, 'not a certificate');
    try {
        $transport = TransportOptions::builder()->caCertPath($path)->build();
        expect(fn (): mixed => new DefaultApiClient($transport))
            /* phpcs:ignore Generic.Files.LineLength.TooLong */
            ->toThrow(\InvalidArgumentException::class, 'failed to parse CA certificate from "' . $path . '": no PEM blocks found');
    } finally {
        unlink($path);
    }
});

test('a malformed request URL raises an invalid argument error', function (): void {
    /* parse_url() accepts an unterminated IPv6 literal, so the SDK checks the host itself and refuses
     * the URL before any connection is attempted; a URL with no scheme is refused the same way. It is a
     * caller mistake, so the type is \InvalidArgumentException. */
    $client = new DefaultApiClient();

    expect(fn (): mixed => $client->sendRequest('GET', 'http://[bad', [], null))
        ->toThrow(\InvalidArgumentException::class);
    expect(fn (): mixed => $client->sendRequest('GET', 'not a url', [], null))
        ->toThrow(\InvalidArgumentException::class);
});

test('a configured CA bundle replaces the system trust store instead of adding to it', function (): void {
    $key = openssl_pkey_new(['private_key_bits' => 2048, 'private_key_type' => OPENSSL_KEYTYPE_RSA]);
    assert($key !== false);
    $csr = openssl_csr_new(['commonName' => 'only-ca'], $key);
    assert($csr instanceof \OpenSSLCertificateSigningRequest);
    $cert = openssl_csr_sign($csr, null, $key, 1);
    assert($cert instanceof \OpenSSLCertificate);
    openssl_x509_export($cert, $pem);
    $path = tempnam(sys_get_temp_dir(), 'ca-');
    assert(is_string($path));
    file_put_contents($path, $pem);

    try {
        $client = new DefaultApiClient(TransportOptions::builder()->caCertPath($path)->build());
        $http = (new \ReflectionProperty(DefaultApiClient::class, 'client'))->getValue($client);
        assert(is_object($http));
        $defaults = (new \ReflectionProperty($http, 'defaultOptions'))->getValue($http);
        assert(is_array($defaults));

        expect($defaults['cafile'])->toBe($path);
        expect($defaults['capath'])->toBe($path);
    } finally {
        unlink($path);
    }
});

test('with no ca certificate configured certificates are verified against the platform store', function (): void {
    $client = new DefaultApiClient(TransportOptions::builder()->build());
    $http = (new \ReflectionProperty(DefaultApiClient::class, 'client'))->getValue($client);
    assert(is_object($http));
    $defaults = (new \ReflectionProperty($http, 'defaultOptions'))->getValue($http);
    assert(is_array($defaults));

    expect($defaults['cafile'] ?? null)->toBeNull();
    expect($defaults['capath'] ?? null)->toBeNull();
    expect($defaults['verify_peer'] ?? true)->toBeTrue();
});

test('a ca certificate in der form is accepted and non certificate bytes are rejected', function (): void {
    // The DER encoding of a certificate is its PEM body with the armour and line breaks removed.
    $key = openssl_pkey_new(['private_key_bits' => 2048, 'private_key_type' => OPENSSL_KEYTYPE_RSA]);
    assert($key !== false);
    $csr = openssl_csr_new(['commonName' => 'der-ca'], $key);
    assert($csr instanceof \OpenSSLCertificateSigningRequest);
    $cert = openssl_csr_sign($csr, null, $key, 1);
    assert($cert instanceof \OpenSSLCertificate);
    openssl_x509_export($cert, $pem);
    $der = base64_decode((string) preg_replace('/-----[^-]+-----|\s+/', '', $pem), true);
    assert(is_string($der));

    $derPath = tempnam(sys_get_temp_dir(), 'ca-der-');
    assert(is_string($derPath));
    file_put_contents($derPath, $der);
    $notCertPath = tempnam(sys_get_temp_dir(), 'not-a-ca-');
    assert(is_string($notCertPath));
    file_put_contents($notCertPath, "\x30\x03\x02\x01\x05");

    try {
        expect(new DefaultApiClient(TransportOptions::builder()->caCertPath($derPath)->build()))
            ->toBeInstanceOf(DefaultApiClient::class);
        expect(fn (): mixed => new DefaultApiClient(TransportOptions::builder()->caCertPath($notCertPath)->build()))
            ->toThrow(\InvalidArgumentException::class);
    } finally {
        unlink($derPath);
        unlink($notCertPath);
    }
});

test('a transport failure keeps the underlying transport error reachable as its cause', function (): void {
    $cause = new \Symfony\Component\HttpClient\Exception\TransportException('Connection refused');
    $client = new StubbedDefaultApiClient(new MockHttpClient(function () use ($cause): never {
        throw $cause;
    }));

    try {
        $client->sendRequest('GET', 'http://example.com/refused', [], null);
        test()->fail('Expected NetworkException');
    } catch (\PetstoreClient\Errors\NetworkException $e) {
        expect($e->getPrevious())->toBe($cause);
    }
});

test('connection refused raises network error', function (): void {
    $cause = new \Symfony\Component\HttpClient\Exception\TransportException('Connection refused');
    $client = new StubbedDefaultApiClient(new MockHttpClient(function () use ($cause): never {
        throw $cause;
    }));

    try {
        $client->sendRequest('GET', 'http://example.com/refused', [], null);
        test()->fail('Expected NetworkException');
    } catch (\PetstoreClient\Errors\NetworkException $e) {
        expect($e::class)->toBe(\PetstoreClient\Errors\NetworkException::class);
        expect($e)->not->toBeInstanceOf(\PetstoreClient\Errors\NetworkTimeoutException::class);
        expect($e)->toBeInstanceOf(ApiException::class);
        expect($e->getStatusCode())->toBe(0);
        expect($e->getPrevious())->toBe($cause);
    }
});

test('a failure with no response has no response headers', function (): void {
    /* The port was free a moment ago and nothing listens on it, so the connection is refused. */
    $listener = stream_socket_server('tcp://127.0.0.1:0');
    assert($listener !== false);
    $address = (string) stream_socket_get_name($listener, false);
    fclose($listener);
    $client = new DefaultApiClient(TransportOptions::builder()->maxRetries(0)->build());
    $caught = null;

    try {
        $client->sendRequest('GET', 'http://' . $address . '/never', [], null);
    } catch (NetworkException $e) {
        $caught = $e;
    }

    expect($caught)->toBeInstanceOf(NetworkException::class);
    expect($caught?->getResponseHeaders())->toBeNull();
});

test('a response body that stalls after the headers raises a network timeout error', function (): void {
    /* The client sets both `timeout` (idle) and `max_duration` (total). Only
     * the idle timer throws Symfony's TimeoutException; blowing the total
     * budget throws a plain TransportException, so the same expired deadline
     * used to surface as NetworkException depending on which timer fired
     * first. It is a timeout either way. */
    $client = new StubbedDefaultApiClient(new MockHttpClient(function (): never {
        throw new \Symfony\Component\HttpClient\Exception\TransportException(
            'Max duration was reached for "http://example.com/slow".'
        );
    }));

    expect(fn (): mixed => $client->sendRequest('GET', 'http://example.com/slow', [], null))
        ->toThrow(function (\Exception $e): void {
            expect($e::class)->toBe(\PetstoreClient\Errors\NetworkTimeoutException::class);
            expect($e)->toBeInstanceOf(\PetstoreClient\Errors\NetworkException::class);
            expect($e->getCode())->toBe(0);
        });
});

test('decompresses a valid gzip encoded response body', function (): void {
    /* Baseline for the decompression error-wrapping test below: a well-formed
     * gzip body declared via Content-Encoding is transparently inflated so the
     * caller sees the original payload. */
    $payload = '{"ok":true}';
    $gzipped = gzencode($payload);
    expect($gzipped)->not->toBeFalse();

    $mockResponse = new MockResponse((string) $gzipped, [
        'http_code' => 200,
        'response_headers' => [
            'Content-Type' => 'application/json',
            'Content-Encoding' => 'gzip',
        ],
    ]);
    $client = new StubbedDefaultApiClient(new MockHttpClient($mockResponse));

    $response = $client->sendRequest('GET', 'http://example.com/echo', [], null);

    expect($response->statusCode)->toBe(200);
    expect($response->body)->toBe($payload);
});

test('does not replay a set-cookie response header on the next request', function (): void {
    $seen = [];
    $calls = 0;
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    $mock = new MockHttpClient(function (string $method, string $url, array $options) use (&$seen, &$calls): MockResponse {
        $calls++;
        /** @var array<int, string> $lines */
        $lines = $options['headers'] ?? [];
        $seen[$calls] = strtolower(implode("\n", $lines));
        return new MockResponse('ok', [
            'http_code' => 200,
            'response_headers' => ['Set-Cookie' => 'session=abc; Path=/'],
        ]);
    });
    $client = new StubbedDefaultApiClient($mock);

    $client->sendRequest('GET', 'https://api.example.com/login', [], null);
    $client->sendRequest('GET', 'https://api.example.com/items', [], null);

    expect($seen[2])->not->toContain('cookie:');
});

test('a decoded body drops the Content-Encoding and Content-Length headers', function (): void {
    $gzipped = (string) gzencode('{"ok":true}');
    $mockResponse = new MockResponse($gzipped, [
        'http_code' => 200,
        'response_headers' => [
            'Content-Type' => 'application/json',
            'Content-Encoding' => 'gzip',
            'Content-Length' => (string) strlen($gzipped),
        ],
    ]);
    $client = new StubbedDefaultApiClient(new MockHttpClient($mockResponse));

    $response = $client->sendRequest('GET', 'http://example.com/echo', [], null);

    expect($response->headers)->not->toHaveKey('content-encoding');
    expect($response->headers)->not->toHaveKey('content-length');
    expect($response->headers->getFirstHeader('content-type'))->toBe('application/json');

    /* phpcs:disable Generic.Files.LineLength.TooLong */
    $server = RawServer::serve(<<<'PHP'
        $gzipped = gzencode('{"ok":true}');
        reply($socket, 200, 'Content-Type: application/json', 'Content-Encoding: gzip', 'Content-Length: ' . strlen($gzipped));
        fwrite($socket, $gzipped);
        PHP);
    /* phpcs:enable Generic.Files.LineLength.TooLong */
    $buffered = (new DefaultApiClient())->sendRequest('GET', $server->url('/items'), [], null);
    $stream = (new DefaultApiClient())->sendStreaming('GET', $server->url('/items'), [], null);

    expect($buffered->body)->toBe('{"ok":true}');
    expect($stream->readAll())->toBe('{"ok":true}');
    foreach ([$buffered->headers, $stream->headers] as $headers) {
        expect($headers->getFirstHeader('content-encoding'))->toBeNull();
        expect($headers->getFirstHeader('content-length'))->toBeNull();
        expect($headers->getFirstHeader('content-type'))->toBe('application/json');
    }
});

test('a response body that is not decoded keeps its Content-Length header', function (): void {
    $mockResponse = new MockResponse('{"ok":true}', [
        'http_code' => 200,
        'response_headers' => [
            'Content-Type' => 'application/json',
            'Content-Length' => '11',
        ],
    ]);
    $client = new StubbedDefaultApiClient(new MockHttpClient($mockResponse));

    $response = $client->sendRequest('GET', 'http://example.com/echo', [], null);

    expect($response->headers->getFirstHeader('content-length'))->toBe('11');
});

test('a content encoding of identity passes the body through undecoded', function (string $declared): void {
    $mockResponse = new MockResponse('{"ok":true}', [
        'http_code' => 200,
        'response_headers' => [
            'Content-Type' => 'application/json',
            'Content-Encoding' => $declared,
        ],
    ]);
    $client = new StubbedDefaultApiClient(new MockHttpClient($mockResponse));

    $response = $client->sendRequest('GET', 'http://example.com/echo', [], null);

    expect($response->statusCode)->toBe(200);
    expect($response->body)->toBe('{"ok":true}');
    expect($response->headers->getFirstHeader('content-encoding'))->toBe($declared);
})->with([
    'lower case' => ['identity'],
    'upper case' => ['IDENTITY'],
]);

test('wraps a body read failure in network exception', function (): void {
    $server = RawServer::serve(<<<'PHP'
        reply($socket, 200, 'Content-Type: application/json', 'Content-Length: 100');
        @fwrite($socket, 'partial');
        PHP);

    expect(fn (): mixed => (new DefaultApiClient())->sendRequest('GET', $server->url('/truncated'), [], null))
        ->toThrow(function (\Exception $e): void {
            expect($e)->toBeInstanceOf(NetworkException::class);
            expect($e->getCode())->toBe(0);
            expect($e->getPrevious())->not->toBeNull();
        });
});

test('a body truncated after the headers raises a network error with a zero status', function (): void {
    $server = RawServer::serve(<<<'PHP'
        reply($socket, 200, 'Content-Type: application/json', 'Content-Length: 100');
        @fwrite($socket, 'partial');
        PHP);

    $caught = null;
    try {
        (new DefaultApiClient())->sendRequest('GET', $server->url('/truncated'), [], null);
    } catch (NetworkException $e) {
        $caught = $e;
    }

    expect($caught)->toBeInstanceOf(NetworkException::class);
    expect($caught?->getStatusCode())->toBe(0);
});

test('a body that is already decoded is left untouched by decoding', function (): void {
    $server = RawServer::serve(<<<'PHP'
        $body = "\u{1F}\u{8B} already decoded";
        reply($socket, 200, 'Content-Type: text/plain', 'Content-Length: ' . strlen($body));
        fwrite($socket, $body);
        PHP);

    $response = (new DefaultApiClient())->sendRequest('GET', $server->url('/already-decoded'), [], null);

    expect($response->body)->toBe("\u{1F}\u{8B} already decoded");
});

test('a request with no body is answered with a 200 status response', function (): void {
    $client = new StubbedDefaultApiClient(new MockHttpClient(new MockResponse('{}', ['http_code' => 200])));

    $response = $client->sendRequest('GET', 'http://example.com/echo', [], null);

    expect($response->statusCode)->toBe(200);
});

// -- Gap AL: Content-Encoding lie (server claims gzip, sends plaintext) --
//
// Canonical cross-SDK scenario: a response carrying `Content-Encoding: gzip`
// whose body is non-gzip plain bytes MUST surface the SDK's ApiException — no
// crash, no corrupt passthrough. PHP already wraps the gzdecode() failure
// (GREEN here); the same test is added to all 12 SDKs to lock the behaviour
// (red in dart/csharp/kotlin/node/swift/elixir, green elsewhere).

test('a gzip content encoding over a plaintext body surfaces an API error', function (): void {
    $mockResponse = new MockResponse('plain, not gzip', [
        'http_code' => 200,
        'response_headers' => [
            'Content-Type' => 'application/json',
            'Content-Encoding' => 'gzip',
        ],
    ]);
    $client = new StubbedDefaultApiClient(new MockHttpClient($mockResponse));

    expect(fn (): mixed => $client->sendRequest('GET', 'http://example.com/lie', [], null))
        ->toThrow(function (\Exception $e): void {
            /* A response did arrive: exactly ApiException carrying the real
             * status (200), never a NetworkException. */
            expect($e::class)->toBe(ApiException::class);
            expect($e->getCode())->toBe(200);
            expect($e)->not->toBeInstanceOf(\PetstoreClient\Errors\NetworkException::class);
        });
});

test('a response with an encoding the SDK cannot decode is refused with the unsupported message', function (): void {
    $mockResponse = new MockResponse('payload', [
        'http_code' => 200,
        'response_headers' => [
            'Content-Type' => 'text/plain',
            'Content-Encoding' => 'compress',
        ],
    ]);
    $client = new StubbedDefaultApiClient(new MockHttpClient($mockResponse));

    expect(fn (): mixed => $client->sendRequest('GET', 'http://example.com/compressed', [], null))
        ->toThrow(function (\Exception $e): void {
            expect($e->getMessage())->toContain("Unsupported Content-Encoding 'compress'");
        });
});

test('empty gzip body passes through as empty', function (): void {
    /* A zero-byte body still advertising `Content-Encoding: gzip` has nothing
     * to inflate. gzdecode('') must not make the client raise: the transport
     * returns the empty body unchanged with the real status. */
    $mockResponse = new MockResponse('', [
        'http_code' => 200,
        'response_headers' => [
            'Content-Type' => 'application/json',
            'Content-Encoding' => 'gzip',
        ],
    ]);
    $client = new StubbedDefaultApiClient(new MockHttpClient($mockResponse));

    $response = $client->sendRequest('GET', 'http://example.com/empty-gzip', [], null);

    expect($response->statusCode)->toBe(200);
    expect($response->body)->toBe('');
});

test('surfaces api error for an unsupported content encoding', function (): void {
    /* An unrecognised Content-Encoding the client cannot decode hits the
     * decompressor's default branch (RuntimeException) and surfaces as
     * ApiException carrying the real status (200), never a NetworkException and
     * never the body handed back still encoded. */
    $mockResponse = new MockResponse('payload', [
        'http_code' => 200,
        'response_headers' => [
            'Content-Type' => 'application/json',
            'Content-Encoding' => 'made-up-codec',
        ],
    ]);
    $client = new StubbedDefaultApiClient(new MockHttpClient($mockResponse));

    expect(fn (): mixed => $client->sendRequest('GET', 'http://example.com/unknown-encoding', [], null))
        ->toThrow(function (\Exception $e): void {
            expect($e::class)->toBe(ApiException::class);
            expect($e->getCode())->toBe(200);
            expect($e)->not->toBeInstanceOf(\PetstoreClient\Errors\NetworkException::class);
        });
});

test('same origin redirect keeps sensitive headers', function (string $start, string $location, bool $kept): void {
    /* Origin equality is scheme + host + effective port, so an explicit
     * default port or a differently cased host is still the same origin and
     * must not lose its credentials, while a different port, host or scheme
     * must. */
    $capturedHeaders = [];
    $hops = 0;
    $mockClient = new MockHttpClient(
        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        function (string $method, string $url, array $options) use (&$capturedHeaders, &$hops, $location): MockResponse {
            $hops++;
            if ($hops === 1) {
                return new MockResponse('', ['http_code' => 302, 'response_headers' => ['Location' => $location]]);
            }
            foreach ($options['normalized_headers'] ?? [] as $values) {
                [$name, $value] = explode(': ', $values[0], 2);
                $capturedHeaders[strtolower($name)] = $value;
            }
            return new MockResponse('ok', ['http_code' => 200]);
        }
    );
    $transport = TransportOptions::builder()->followRedirects(true)->build();
    $client = new StubbedDefaultApiClient($mockClient, $transport);

    $client->sendRequest('GET', $start, [
        'Authorization' => 'Bearer secret',
        'Cookie' => 'session=xyz',
        'Proxy-Authorization' => 'Basic cHJveHk6c2VjcmV0',
        'X-Trace' => 'keep',
    ], null);

    expect($hops)->toBe(2);
    expect($capturedHeaders['x-trace'] ?? null)->toBe('keep');
    if ($kept) {
        expect($capturedHeaders['authorization'] ?? null)->toBe('Bearer secret');
        expect($capturedHeaders['cookie'] ?? null)->toBe('session=xyz');
        expect($capturedHeaders['proxy-authorization'] ?? null)->toBe('Basic cHJveHk6c2VjcmV0');
    } else {
        expect($capturedHeaders)->not->toHaveKey('authorization');
        expect($capturedHeaders)->not->toHaveKey('cookie');
        expect($capturedHeaders)->not->toHaveKey('proxy-authorization');
    }
})->with([
    'same origin absolute url' => ['https://api.example.com/start', 'https://api.example.com/final', true],
    'same origin relative path' => ['https://api.example.com/start', '/final', true],
    'explicit default https port' => ['https://api.example.com/start', 'https://api.example.com:443/final', true],
    'explicit default http port' => ['http://api.example.com/start', 'http://api.example.com:80/final', true],
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    'implicit default port after explicit' => ['https://api.example.com:443/start', 'https://api.example.com/final', true],
    'host case differs' => ['https://api.example.com/start', 'https://API.EXAMPLE.COM/final', true],
    'different port' => ['https://api.example.com/start', 'https://api.example.com:8443/final', false],
    'different host' => ['https://api.example.com/start', 'https://other.example.com/final', false],
    'scheme upgrade changes the port' => ['http://api.example.com/start', 'https://api.example.com/final', false],
]);

/* phpcs:ignore Generic.Files.LineLength.TooLong */
test('a body in a codec whose library is missing raises an error naming that library', function (string $encoding, string $library): void {
    /* A fresh process with the decoder disabled sees what an installation without the extension
     * sees, whether or not this one has it. */
    $code = 'require ' . var_export(__DIR__ . '/../vendor/autoload.php', true) . ';'
        . ' $response = new \\' . MockResponse::class . "('encoded-bytes', ['http_code' => 200,"
        . " 'response_headers' => ['Content-Encoding' => '$encoding']]);"
        . ' $client = new \\' . StubbedDefaultApiClient::class . '(new \\' . MockHttpClient::class . '($response));'
        . " try { \$client->sendRequest('GET', 'http://example.com/codec', [], null); echo 'decoded'; }"
        . " catch (\\Exception \$e) { echo \$e::class, ' ', \$e->getCode(); }";
    $command = escapeshellarg(PHP_BINARY) . ' -d ' . escapeshellarg("disable_functions=$library");
    $output = [];
    exec($command . ' -r ' . escapeshellarg($code) . ' 2>&1', $output);

    expect(implode("\n", $output))->toBe(ApiException::class . ' 200');
})->with([
    'br without ext-brotli' => ['br', 'brotli_uncompress'],
    'zstd without ext-zstd' => ['zstd', 'zstd_uncompress'],
]);

test('a missing optional library raises an error naming the package to install', function (): void {
    /* A fresh process with the decoder disabled sees what an installation without the extension sees. */
    $code = 'require ' . var_export(__DIR__ . '/../vendor/autoload.php', true) . ';'
        . ' $response = new \\' . MockResponse::class . "('secret-bytes', ['http_code' => 200,"
        . " 'response_headers' => ['Content-Encoding' => 'zstd']]);"
        . ' $client = new \\' . StubbedDefaultApiClient::class . '(new \\' . MockHttpClient::class . '($response));'
        . " try { \$client->sendRequest('GET', 'http://example.com/codec', [], null); echo 'decoded'; }"
        . ' catch (\Exception $e) { echo $e->getMessage(); }';
    $output = [];
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    exec(escapeshellarg(PHP_BINARY) . ' -d disable_functions=zstd_uncompress -r ' . escapeshellarg($code) . ' 2>&1', $output);

    $message = implode("\n", $output);
    expect($message)->toContain('Received a zstd-encoded response but the zstd extension is unavailable');
    expect($message)->not->toContain('secret-bytes');
});

/* phpcs:ignore Generic.Files.LineLength.TooLong */
test('a corrupt compressed body raises a decoding error not a missing library error', function (string $encoding, string $function): void {
    if (!function_exists($function)) {
        test()->markTestSkipped("ext-$encoding not available");
    }
    $mockResponse = new MockResponse('not compressed data!', [
        'http_code' => 200,
        'response_headers' => ['Content-Encoding' => $encoding],
    ]);
    $client = new StubbedDefaultApiClient(new MockHttpClient($mockResponse));

    expect(fn (): mixed => $client->sendRequest('GET', 'http://example.com/corrupt', [], null))
        ->toThrow(function (\Exception $e): void {
            expect($e->getMessage())->not->toContain('extension is unavailable');
        });
})->with([
    'br' => ['br', 'brotli_uncompress'],
    'zstd' => ['zstd', 'zstd_uncompress'],
]);

/* phpcs:ignore Generic.Files.LineLength.TooLong */
test('a response compressed with an uninstalled codec raises an error not the encoded body', function (string $encoding): void {
    /* A fresh process with both decoders disabled sees what an installation without the extensions sees. */
    $code = 'require ' . var_export(__DIR__ . '/../vendor/autoload.php', true) . ';'
        . ' $factory = function (string $method, string $url, array $options): \\' . MockResponse::class . ' {'
        . " echo \$options['normalized_headers']['accept-encoding'][0], '|';"
        . ' return new \\' . MockResponse::class . "('encoded', ['http_code' => 200,"
        . " 'response_headers' => ['Content-Encoding' => '$encoding']]); };"
        . ' $client = new \\' . StubbedDefaultApiClient::class . '(new \\' . MockHttpClient::class . '($factory));'
        . " try { \$client->sendRequest('GET', 'http://example.com/codec', [], null); echo 'decoded'; }"
        . " catch (\\Exception \$e) { echo \$e::class, '|', \$e->getMessage(); }";
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    $command = escapeshellarg(PHP_BINARY) . ' -d ' . escapeshellarg('disable_functions=brotli_uncompress,zstd_uncompress');
    $output = [];
    exec($command . ' -r ' . escapeshellarg($code) . ' 2>&1', $output);

    expect(implode("\n", $output))
        ->toStartWith('Accept-Encoding: gzip, deflate|' . ApiException::class . '|')
        ->toContain("Received a $encoding-encoded response but the $encoding extension is unavailable");
})->with(['br', 'zstd']);

test('decompresses a zlib wrapped deflate response', function (): void {
    $payload = '{"ok":true}';
    $deflated = gzcompress($payload);
    expect($deflated)->not->toBeFalse();

    $mockResponse = new MockResponse((string) $deflated, [
        'http_code' => 200,
        'response_headers' => [
            'Content-Type' => 'application/json',
            'Content-Encoding' => 'deflate',
        ],
    ]);
    $client = new StubbedDefaultApiClient(new MockHttpClient($mockResponse));

    $response = $client->sendRequest('GET', 'http://example.com/echo', [], null);

    expect($response->statusCode)->toBe(200);
    expect($response->body)->toBe($payload);
});

test('raw headerless deflate surfaces API exception with the real status', function (): void {
    $raw = gzdeflate('{"ok":true}');
    expect($raw)->not->toBeFalse();

    $mockResponse = new MockResponse((string) $raw, [
        'http_code' => 200,
        'response_headers' => [
            'Content-Type' => 'application/json',
            'Content-Encoding' => 'deflate',
        ],
    ]);
    $client = new StubbedDefaultApiClient(new MockHttpClient($mockResponse));

    expect(fn (): mixed => $client->sendRequest('GET', 'http://example.com/echo', [], null))
        ->toThrow(function (\Exception $e): void {
            expect($e::class)->toBe(ApiException::class);
            expect($e->getCode())->toBe(200);
            expect($e->getMessage())->toContain('Failed to decompress deflate response body');
        });
});

test('advertises the codecs it can decode in Accept-Encoding by default', function (): void {
    $capturedHeaders = [];
    $mockClient = new MockHttpClient(
        function (string $method, string $url, array $options) use (&$capturedHeaders): MockResponse {
            $capturedHeaders = [];
            foreach ($options['normalized_headers'] ?? [] as $values) {
                [$name, $value] = explode(': ', $values[0], 2);
                $capturedHeaders[$name] = $value;
            }
            return new MockResponse('{}', ['http_code' => 200]);
        }
    );
    $client = new StubbedDefaultApiClient($mockClient);

    $client->sendRequest('GET', 'http://example.com/test', [], null);

    $expected = ['gzip', 'deflate'];
    if (function_exists('brotli_uncompress')) {
        $expected[] = 'br';
    }
    if (function_exists('zstd_uncompress')) {
        $expected[] = 'zstd';
    }
    expect($capturedHeaders['Accept-Encoding'] ?? null)->toBe(implode(', ', $expected));

    $client->sendRequest('GET', 'http://example.com/test', ['Accept-Encoding' => 'identity'], null);

    expect($capturedHeaders['Accept-Encoding'] ?? null)->toBe('identity');
});

/* phpcs:ignore Generic.Files.LineLength.TooLong */
test('a malformed ca certificate block is rejected when the client is built', function (string $contents, bool $noMarker): void {
    $path = tempnam(sys_get_temp_dir(), 'ca-');
    assert(is_string($path));
    $valid = (string) file_get_contents((string) getenv('CA_CERT_PATH'));
    expect($valid)->toContain('-----BEGIN CERTIFICATE-----');
    file_put_contents($path, str_replace('{valid}', $valid, $contents));
    /* A framework error handler turns any unsuppressed warning into an
     * \ErrorException, which would replace the documented exception. */
    $previousLevel = error_reporting(E_ALL);
    set_error_handler(static function (int $level, string $message, string $file, int $line): bool {
        if ((error_reporting() & $level) === 0) {
            return false;
        }
        throw new \ErrorException($message, 0, $level, $file, $line);
    });

    try {
        $transport = TransportOptions::builder()->caCertPath($path)->build();

        expect(fn (): mixed => new DefaultApiClient($transport))
            ->toThrow(function (\Exception $e) use ($path, $noMarker): void {
                $start = 'failed to parse CA certificate from "' . $path . '": ';
                expect($e::class)->toBe(\InvalidArgumentException::class);
                expect($e->getMessage())->toStartWith($start);
                $reason = substr($e->getMessage(), strlen($start));
                expect($reason)->not->toBe('');
                if ($noMarker) {
                    expect($reason)->toBe('no PEM blocks found');
                } else {
                    expect($reason)->not->toContain('no PEM blocks found');
                }
            });
    } finally {
        restore_error_handler();
        error_reporting($previousLevel);
        unlink($path);
    }
})->with([
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    'a body that is not base64' => ["-----BEGIN CERTIFICATE-----\n!!!not base64!!!\n-----END CERTIFICATE-----\n", false],
    'a body that is no certificate' => ["-----BEGIN CERTIFICATE-----\naGVsbG8=\n-----END CERTIFICATE-----\n", false],
    'a body that is an empty sequence' => ["-----BEGIN CERTIFICATE-----\nMAA=\n-----END CERTIFICATE-----\n", false],
    'a block with no end line' => ["-----BEGIN CERTIFICATE-----\nMIIB\n", false],
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    'a damaged block after a valid one' => ["{valid}\n-----BEGIN CERTIFICATE-----\naGVsbG8=\n-----END CERTIFICATE-----\n", false],
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    'a damaged block before a valid one' => ["-----BEGIN CERTIFICATE-----\naGVsbG8=\n-----END CERTIFICATE-----\n{valid}", false],
    'plain text' => ['not a certificate', true],
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    'pem armor around text' => ["-----BEGIN CERTIFICATE-----\nbm90IGEgY2VydGlmaWNhdGU=\n-----END CERTIFICATE-----\n", false],
    'empty file' => ['', true],
]);

/* phpcs:ignore Generic.Files.LineLength.TooLong */
test('a gzip or deflate stream of empty or zero content is returned as that content', function (string $payload, string $encoding): void {
    /* Only a false return from the decoder is a corrupt stream: a well
     * formed stream holding an empty string or "0" is a good body. */
    $compressed = $encoding === 'gzip' ? gzencode($payload) : gzcompress($payload);
    $mockResponse = new MockResponse((string) $compressed, [
        'http_code' => 200,
        'response_headers' => [
            'Content-Type' => 'application/json',
            'Content-Encoding' => $encoding,
        ],
    ]);
    $client = new StubbedDefaultApiClient(new MockHttpClient($mockResponse));

    $response = $client->sendRequest('GET', 'http://example.com/echo', [], null);

    expect($response->body)->toBe($payload);
})->with([
    'empty gzip' => ['', 'gzip'],
    'zero gzip' => ['0', 'gzip'],
    'empty deflate' => ['', 'deflate'],
    'zero deflate' => ['0', 'deflate'],
]);

/* phpcs:ignore Generic.Files.LineLength.TooLong */
test('a multipart decimal and secret are text parts a list of integers repeats its part and a map is one json part', function (): void {
    $sent = '';
    $transport = new MockHttpClient(function (string $method, string $url, array $options) use (&$sent): MockResponse {
        $sent = collectDefaultApiClientRequestBody($options['body'] ?? '');

        return new MockResponse('{}', ['http_code' => 200]);
    });

    (new StubbedDefaultApiClient($transport))->sendRequest('POST', 'http://example.com/upload', [], [
        'price' => \Brick\Math\BigDecimal::of('12.5'),
        'code' => new \PetstoreClient\SecretString('abc'),
        'sizes' => [1, 300],
        'labels' => ['a' => 1],
        'rows' => [['b' => 2]],
    ]);

    expect($sent)->toContain("Content-Disposition: form-data; name=\"price\"\r\n\r\n12.5\r\n");
    expect($sent)->toContain("Content-Disposition: form-data; name=\"code\"\r\n\r\nabc\r\n");
    expect($sent)->toContain("Content-Disposition: form-data; name=\"sizes\"\r\n\r\n1\r\n");
    expect($sent)->toContain("Content-Disposition: form-data; name=\"sizes\"\r\n\r\n300\r\n");
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect($sent)->toContain("Content-Disposition: form-data; name=\"labels\"\r\nContent-Type: application/json\r\n\r\n{\"a\":1}\r\n");
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect($sent)->toContain("Content-Disposition: form-data; name=\"rows\"\r\nContent-Type: application/json\r\n\r\n{\"b\":2}\r\n");
});

test('a multipart part that cannot be serialized raises the serialization error and sends nothing', function (): void {
    $requests = 0;
    $transport = new MockHttpClient(function () use (&$requests): MockResponse {
        ++$requests;

        return new MockResponse('{}', ['http_code' => 200]);
    });
    $client = new StubbedDefaultApiClient($transport);

    expect(fn (): mixed => $client->sendRequest('POST', 'http://example.com/upload', [], ['meta' => ['v' => NAN]]))
        ->toThrow(\PetstoreClient\Errors\SerializationException::class);
    expect($requests)->toBe(0);
});

test('an allow Reserved query value keeps its reserved characters literal on the wire', function (): void {
    $capturedUrl = '';
    $mockClient = new MockHttpClient(
        function (string $method, string $url) use (&$capturedUrl): MockResponse {
            $capturedUrl = $url;
            return new MockResponse('{}', ['http_code' => 200]);
        }
    );
    $client = new StubbedDefaultApiClient($mockClient);
    $query = 'revision=' . \PetstoreClient\ValueSerializer::encodeQueryAllowingReserved("v1.0/beta:rc1[x]'y");

    $client->sendRequest('GET', 'http://example.com/echo?' . $query, [], null);

    expect($capturedUrl)->toBe("http://example.com/echo?revision=v1.0/beta:rc1%5Bx%5D'y");
});

test('the built in transport sends the query parameters in their original order', function (): void {
    $capturedUrl = '';
    $mockClient = new MockHttpClient(
        function (string $method, string $url) use (&$capturedUrl): MockResponse {
            $capturedUrl = $url;
            return new MockResponse('{}', ['http_code' => 200]);
        }
    );
    $client = new StubbedDefaultApiClient($mockClient);

    $client->sendRequest('GET', 'http://example.com/echo?z=1&a=2&m=3', [], null);

    expect($capturedUrl)->toBe('http://example.com/echo?z=1&a=2&m=3');
});

test('a repeated get is sent again and never answered from a cache', function (): void {
    $server = RawServer::serve(<<<'PHP'
        recordBody($socket, $head, $hit);
        replyJson($socket, 200, '{}', 'Set-Cookie: session=abc; Path=/', 'Cache-Control: max-age=3600');
        PHP);
    $client = new DefaultApiClient();

    $first = $client->sendRequest('GET', $server->url('/test/echo'), ['X-Probe' => 'one'], null);
    $second = $client->sendRequest('GET', $server->url('/test/echo'), ['X-Probe' => 'two'], null);

    expect($first->statusCode)->toBe(200);
    expect($second->statusCode)->toBe(200);
    expect($server->hits())->toBe(2);
    expect($server->header('X-Probe', 1))->toBe('two');
    expect($server->header('Cookie', 1))->toBeNull();
});

test('the transport keeps no cookies and no cache between requests', function (): void {
    $server = RawServer::serve(<<<'PHP'
        recordBody($socket, $head, $hit);
        replyJson($socket, 200, '{}', 'Set-Cookie: session=abc; Path=/', 'Cache-Control: max-age=3600');
        PHP);
    $client = new DefaultApiClient();

    $client->sendRequest('GET', $server->url('/test/cached'), [], null);
    $second = $client->sendRequest('GET', $server->url('/test/cached'), [], null);

    expect($second->statusCode)->toBe(200);
    expect($server->hits())->toBe(2);
    expect($server->header('Cookie', 1))->toBeNull();
});

test('the transport sends no cache validators from an earlier response', function (): void {
    /* phpcs:disable Generic.Files.LineLength.TooLong */
    $server = RawServer::serve(<<<'PHP'
        recordBody($socket, $head, $hit);
        replyJson($socket, 200, '{}', 'Cache-Control: max-age=3600', 'ETag: "v1"', 'Last-Modified: Wed, 21 Oct 2015 07:28:00 GMT');
        PHP);
    /* phpcs:enable Generic.Files.LineLength.TooLong */
    $client = new DefaultApiClient();

    $client->sendRequest('GET', $server->url('/test/cached'), [], null);
    $client->sendRequest('GET', $server->url('/test/cached'), [], null);

    expect($server->hits())->toBe(2);
    expect($server->header('If-None-Match', 1))->toBeNull();
    expect($server->header('If-Modified-Since', 1))->toBeNull();
});

test('several calls to one host reuse one kept alive connection', function (): void {
    /* The script answers every request that arrives on the one connection it serves. */
    $server = RawServer::serve(<<<'PHP'
        stream_set_timeout($socket, 5);
        do {
            fwrite($socket, "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 2\r\n\r\nok");
            $next = stream_get_line($socket, 65536, "\r\n\r\n");
        } while (is_string($next) && $next !== '');
        PHP);
    $client = new DefaultApiClient(TransportOptions::builder()->timeout(4000)->maxRetries(0)->build());

    for ($call = 0; $call < 3; $call++) {
        expect($client->sendRequest('GET', $server->url('/test/echo'), [], null)->statusCode)->toBe(200);
    }

    expect($server->hits())->toBe(1);
});

/**
 * How many connections the client opens at once to a listener for twelve requests that get no answer.
 */
function connectionsOpenedAtOnce(DefaultApiClient $client, mixed $listener, string $url): int
{
    \assert(is_resource($listener));
    $http = (new \ReflectionProperty(DefaultApiClient::class, 'client'))->getValue($client);
    \assert($http instanceof HttpClientInterface);
    $responses = [];
    for ($i = 0; $i < 12; $i++) {
        $responses[] = $http->request('GET', $url);
    }
    foreach ($http->stream($responses, 0.5) as $chunk) {
        $chunk->isTimeout();
    }
    $sockets = [];
    while (($socket = @stream_socket_accept($listener, 0.5)) !== false) {
        $sockets[] = $socket;
    }
    foreach ($responses as $response) {
        $response->cancel();
    }

    return count($sockets);
}

test('the default transport keeps ten connections per host', function (): void {
    $listener = stream_socket_server('tcp://127.0.0.1:0');
    \assert(is_resource($listener));

    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect(connectionsOpenedAtOnce(new DefaultApiClient(), $listener, 'http://' . stream_socket_get_name($listener, false) . '/x'))
        ->toBe(10);
});

test('the default transport keeps ten connections per host when a proxy is set', function (): void {
    $listener = stream_socket_server('tcp://127.0.0.1:0');
    \assert(is_resource($listener));
    $options = TransportOptions::builder()->proxy('http://' . stream_socket_get_name($listener, false))->build();

    expect(connectionsOpenedAtOnce(new DefaultApiClient($options), $listener, 'http://api.example.com/x'))->toBe(10);
});

test('a query with a repeated key is sent in its original order', function (): void {
    $capturedUrl = '';
    $mockClient = new MockHttpClient(
        function (string $method, string $url) use (&$capturedUrl): MockResponse {
            $capturedUrl = $url;
            return new MockResponse('{}', ['http_code' => 200]);
        }
    );
    $client = new StubbedDefaultApiClient($mockClient);

    $client->sendRequest('GET', 'http://example.com/echo?b=2&a=1&b=3', [], null);

    expect($capturedUrl)->toBe('http://example.com/echo?b=2&a=1&b=3');
});

/**
 * A client whose transport answers each attempt with the next outcome (the last
 * one repeats): an int is a status, a pair holds a status and its headers, a
 * throwable is a transport failure. Every attempt's URL is appended to $log.
 *
 * @param list<int|array{int, array<string, string>}|\Throwable> $outcomes
 * @param \ArrayObject<int, string>                              $log
 */
function retryTestClient(array $outcomes, ?TransportOptions $options, \ArrayObject $log): StubbedDefaultApiClient
{
    $mock = new MockHttpClient(function (string $method, string $url) use ($outcomes, $log): MockResponse {
        $outcome = $outcomes[min(count($log), count($outcomes) - 1)];
        $log[] = $url;
        if ($outcome instanceof \Throwable) {
            throw $outcome;
        }
        [$status, $headers] = is_int($outcome) ? [$outcome, []] : $outcome;

        return new MockResponse('{}', ['http_code' => $status, 'response_headers' => $headers]);
    });

    return new StubbedDefaultApiClient($mock, $options);
}

test('with no retry setting a failing request is sent three times with pauses between', function (): void {
    /** @var \ArrayObject<int, string> $log */
    $log = new \ArrayObject();
    $client = retryTestClient([503], null, $log);

    $response = $client->sendWithRetries('GET', 'http://example.com/flaky', static fn (): array => [], null);

    expect($response->statusCode)->toBe(503);
    expect(count($log))->toBe(3);
    expect($client->pauses)->toBe([0.5, 1.0]);
});

test('the first retry waits half a second before it is sent', function (): void {
    /** @var \ArrayObject<int, string> $log */
    $log = new \ArrayObject();
    $client = retryTestClient([503, 200], TransportOptions::builder()->jitter(false)->build(), $log);
    $api = new TestableApi($client, new \PetstoreClient\Configuration('http://example.com'));

    $api->call('GET', '/items', [], [], null, ['application/json'], null);

    expect($client->pauses)->toBe([0.5]);
    expect($log)->toHaveCount(2);
});

test('a service unavailable response is sent again after about half a second', function (): void {
    /** @var \ArrayObject<int, string> $log */
    $log = new \ArrayObject();
    $client = retryTestClient([503, 200], null, $log);

    $response = $client->sendWithRetries('GET', 'http://example.com/flaky', static fn (): array => [], null);

    expect($response->statusCode)->toBe(200);
    expect(count($log))->toBe(2);
    expect($client->pauses)->toBe([0.5]);
});

test('retries exactly the retryable statuses', function (): void {
    foreach ([408, 409, 429, 500, 502, 503, 504, 599] as $status) {
        /** @var \ArrayObject<int, string> $log */
        $log = new \ArrayObject();
        $client = retryTestClient([$status, 200], null, $log);

        $response = $client->sendWithRetries('GET', 'http://example.com/flaky', static fn (): array => [], null);

        expect($response->statusCode)->toBe(200);
        expect(count($log))->toBe(2);
    }
    foreach ([400, 401, 403, 404, 422, 501] as $status) {
        /** @var \ArrayObject<int, string> $log */
        $log = new \ArrayObject();
        $client = retryTestClient([$status], null, $log);

        $response = $client->sendWithRetries('GET', 'http://example.com/flaky', static fn (): array => [], null);

        expect($response->statusCode)->toBe($status);
        expect(count($log))->toBe(1);
    }
});

test('a per call max retries replaces the transport setting for that call only', function (): void {
    /** @var \ArrayObject<int, string> $log */
    $log = new \ArrayObject();
    $client = retryTestClient([503], null, $log);

    $client->sendWithRetries('GET', 'http://example.com/flaky', static fn (): array => [], null, maxRetries: 0);
    expect(count($log))->toBe(1);

    $client->sendWithRetries('GET', 'http://example.com/flaky', static fn (): array => [], null);
    expect(count($log))->toBe(4);
});

test('a per call timeout replaces the transport timeout', function (): void {
    /** @var list<float> $seen */
    $seen = [];
    $factory = function (string $method, string $url, array $options) use (&$seen): MockResponse {
        $seen[] = (float) $options['timeout'];

        return new MockResponse('{}', ['http_code' => 200]);
    };
    $transport = TransportOptions::builder()->timeout(1000)->build();
    $client = new StubbedDefaultApiClient(new MockHttpClient($factory), $transport);

    $client->sendWithRetries('GET', 'http://example.com/a', static fn (): array => [], null, timeoutMs: 60000);
    $client->sendWithRetries('GET', 'http://example.com/b', static fn (): array => [], null);

    expect($seen[0])->toBeGreaterThan(30.0);
    expect($seen[1])->toBeLessThanOrEqual(1.0);
});

test('a server that never answers raises the network timeout error', function (): void {
    $server = RawServer::serve('holdUntilGone($socket);');
    $client = new DefaultApiClient(TransportOptions::builder()->timeout(300)->build());

    try {
        $client->sendRequest('GET', $server->url('/silent'), [], null);
        test()->fail('Expected the silent server to raise NetworkTimeoutException');
    } catch (NetworkTimeoutException $e) {
        expect($e->getMessage())->toBe('Request timed out after 300 ms');
        expect($e->getPrevious())->not->toBeNull();
    }
});

test('a buffered call whose headers never arrive times out on the injected clock', function (): void {
    $server = RawServer::serve('holdUntilGone($socket);');
    $clock = new FakeClock(1000.0);
    $client = new DefaultApiClient(TransportOptions::builder()->timeout(60000)->maxRetries(0)->clock($clock)->build());
    $headers = static function () use ($clock): array {
        $clock->advance(59.75);

        return [];
    };
    $started = microtime(true);

    try {
        $client->sendWithRetries('GET', $server->url('/items/blob'), $headers, null);
        test()->fail('Expected the silent server to raise NetworkTimeoutException');
    } catch (NetworkTimeoutException $e) {
        expect($e->getStatusCode())->toBe(0);
        expect($e->getMessage())->toBe('Request timed out after 60000 ms');
    }

    expect($server->hits())->toBe(1);
    expect(microtime(true) - $started)->toBeLessThan(5.0);
});

test('a streamed call that times out as its connection closes always raises the timeout error', function (): void {
    $server = RawServer::serve('holdUntilGone($socket);');
    $client = new DefaultApiClient(TransportOptions::builder()->timeout(3)->maxRetries(0)->build());

    for ($attempt = 0; $attempt < 600; $attempt++) {
        expect(fn (): ByteStream => $client->sendStreaming('GET', $server->url('/items/blob'), [], null))
            ->toThrow(NetworkTimeoutException::class);
    }
});

/* phpcs:ignore Generic.Files.LineLength.TooLong */
test('a per call timeout bounds the whole call including the body and a trickling body fails in budget', function (): void {
    $server = RawServer::serve(<<<'PHP'
        reply($socket, 200, 'Content-Type: application/octet-stream', 'Content-Length: 100000');
        for ($i = 0; $i < 300; $i++) {
            $written = @fwrite($socket, 'x');
            if ($written === false || $written === 0) {
                return;
            }
            usleep(100_000);
        }
        PHP);
    $client = new DefaultApiClient(TransportOptions::builder()->timeout(60000)->maxRetries(0)->build());

    $started = microtime(true);
    try {
        $client->sendWithRetries('GET', $server->url('/items/blob'), static fn (): array => [], null, timeoutMs: 500);
        test()->fail('Expected the trickling body to raise NetworkTimeoutException');
    } catch (NetworkTimeoutException $e) {
        expect($e::class)->toBe(NetworkTimeoutException::class);
    }

    expect(microtime(true) - $started)->toBeLessThan(3.0);
});

test('with a response size limit a larger buffered body fails with the too large error', function (): void {
    $server = RawServer::serve(<<<'PHP'
        if (str_contains($head, '/limited')) {
            reply($socket, 200, 'Content-Type: application/octet-stream', 'Transfer-Encoding: chunked');
            chunk($socket, str_repeat('a', 4096));
            endChunks($socket);
            return;
        }
        reply($socket, 200, 'Content-Type: application/octet-stream', 'Content-Length: 4096');
        @fwrite($socket, str_repeat('a', 4096));
        PHP);
    $limited = new DefaultApiClient(TransportOptions::builder()->maxResponseBytes(1024)->maxRetries(0)->build());
    $unlimited = new DefaultApiClient(TransportOptions::builder()->maxRetries(0)->build());

    try {
        $limited->sendRequest('GET', $server->url('/limited'), [], null);
        test()->fail('Expected the body over the limit to raise ResponseTooLargeException');
    } catch (ResponseTooLargeException $e) {
        expect($e::class)->toBe(ResponseTooLargeException::class);
        expect(get_parent_class($e))->toBe(ApiException::class);
        expect($e->getStatusCode())->toBe(200);
        expect($e->limit)->toBe(1024);
        expect($e->getMessage())->toBe('Response body exceeds the limit of 1024 bytes');
        expect($e->getResponseBody())->toBe('');
        expect($e->isRetryable())->toBeFalse();
        expect($e->getResponseHeaders()?->lines())->toHaveKey('content-type');
    }
    $response = $unlimited->sendRequest('GET', $server->url('/whole'), [], null);

    expect($response->statusCode)->toBe(200);
    expect(strlen((string) base64_decode($response->body, true)))->toBe(4096);
});

test('with a response size limit a small compressed body that inflates past it fails the same way', function (): void {
    $compressed = (string) gzencode(str_repeat("\0", 100000));
    expect(strlen($compressed))->toBeLessThan(1024);
    $server = RawServer::serve(str_replace('PAYLOAD', base64_encode($compressed), <<<'PHP'
        $payload = (string) base64_decode('PAYLOAD', true);
        reply(
            $socket,
            200,
            'Content-Type: application/octet-stream',
            'Content-Encoding: gzip',
            'Content-Length: ' . strlen($payload)
        );
        @fwrite($socket, $payload);
        PHP));
    $client = new DefaultApiClient(TransportOptions::builder()->maxResponseBytes(1024)->maxRetries(0)->build());

    try {
        $client->sendRequest('GET', $server->url('/inflated'), [], null);
        test()->fail('Expected the inflated body to raise ResponseTooLargeException');
    } catch (ResponseTooLargeException $e) {
        expect($e::class)->toBe(ResponseTooLargeException::class);
        expect($e->getStatusCode())->toBe(200);
        expect($e->limit)->toBe(1024);
        expect($e->getMessage())->toBe('Response body exceeds the limit of 1024 bytes');
    }

    /* br and zstd are checked while they decode: 160 MiB of output would pass the memory limit
     * of the test process if either were decoded whole first. */
    $chunk = str_repeat("\0", 1024 * 1024);
    $brotli = brotli_compress_init(1);
    $zstd = zstd_compress_init(1);
    if ($brotli === false || $zstd === false) {
        throw new \RuntimeException('The br and zstd encoders could not be started');
    }
    $bodies = ['br' => '', 'zstd' => ''];
    for ($i = 0; $i < 160; $i++) {
        $bodies['br'] .= (string) brotli_compress_add($brotli, $chunk, $i === 159 ? BROTLI_FINISH : BROTLI_PROCESS);
        $bodies['zstd'] .= (string) zstd_compress_add($zstd, $chunk, $i === 159);
    }
    unset($chunk);
    foreach ($bodies as $coding => $body) {
        $stubbed = new StubbedDefaultApiClient(
            new MockHttpClient(new MockResponse($body, [
                'http_code' => 200,
                'response_headers' => ['Content-Encoding' => $coding],
            ])),
            TransportOptions::builder()->maxResponseBytes(1024)->maxRetries(0)->build(),
        );
        try {
            $stubbed->sendRequest('GET', 'http://example.com/' . $coding, [], null);
            test()->fail("Expected the inflated $coding body to raise ResponseTooLargeException");
        } catch (ResponseTooLargeException $e) {
            expect($e->limit)->toBe(1024);
        }
    }
});

test('every call gets its full number of retries again', function (): void {
    /** @var \ArrayObject<int, string> $log */
    $log = new \ArrayObject();
    $options = TransportOptions::builder()->maxRetries(2)->build();
    $client = retryTestClient([503], $options, $log);

    $first = $client->sendWithRetries('GET', 'http://example.com/flaky', static fn (): array => [], null);
    $second = $client->sendWithRetries('GET', 'http://example.com/flaky', static fn (): array => [], null);

    expect($first->statusCode)->toBe(503);
    expect($second->statusCode)->toBe(503);
    expect(count($log))->toBe(6);
});

test('a retry limit of 0 sends the request once', function (): void {
    /** @var \ArrayObject<int, string> $log */
    $log = new \ArrayObject();
    $client = retryTestClient([503], TransportOptions::builder()->maxRetries(0)->build(), $log);

    $response = $client->sendWithRetries('GET', 'http://example.com/flaky', static fn (): array => [], null);

    expect($response->statusCode)->toBe(503);
    expect(count($log))->toBe(1);
    expect($client->pauses)->toBe([]);
});

test('a per-call timeout and max retries reach the transport', function (): void {
    /** @var list<float> $seen */
    $seen = [];
    $calls = 0;
    $factory = function (string $method, string $url, array $options) use (&$seen, &$calls): MockResponse {
        $calls++;
        $seen[] = (float) $options['timeout'];

        return new MockResponse('{}', ['http_code' => 503]);
    };
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    $client = new StubbedDefaultApiClient(new MockHttpClient($factory), TransportOptions::builder()->timeout(1000)->build());

    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    $response = $client->sendWithRetries('GET', 'http://example.com/flaky', static fn (): array => [], null, timeoutMs: 60000, maxRetries: 0);

    expect($response->statusCode)->toBe(503);
    expect($calls)->toBe(1);
    expect($seen[0])->toBeGreaterThan(30.0);
});

test('a status outside the retryable set is sent once and not replayed', function (int $status): void {
    /** @var \ArrayObject<int, string> $log */
    $log = new \ArrayObject();
    $client = retryTestClient([$status], null, $log);

    $response = $client->sendWithRetries('GET', 'http://example.com/status', static fn (): array => [], null);

    expect($response->statusCode)->toBe($status);
    expect(count($log))->toBe(1);
})->with([
    '400' => [400],
    '401' => [401],
    '403' => [403],
    '404' => [404],
    '422' => [422],
    '501' => [501],
]);

test('the retry backoff jitter takes at most a quarter off the delay', function (float $jitter, float $expected): void {
    /** @var \ArrayObject<int, string> $log */
    $log = new \ArrayObject();
    $client = retryTestClient([500], TransportOptions::builder()->maxRetries(1)->build(), $log);
    $client->jitterValue = $jitter;

    $client->sendWithRetries('GET', 'http://example.com/flaky', static fn (): array => [], null);

    expect($client->pauses)->toBe([$expected]);
})->with([
    'no jitter keeps the whole half second' => [0.0, 0.5],
    'full jitter takes exactly a quarter off' => [1.0, 0.375],
]);

test('backoff doubles from half a second to eight seconds with quarter jitter', function (): void {
    /** @var \ArrayObject<int, string> $log */
    $log = new \ArrayObject();
    $single = retryTestClient([500], TransportOptions::builder()->maxRetries(1)->build(), $log);
    $single->jitterValue = 1.0;

    $single->sendWithRetries('GET', 'http://example.com/flaky', static fn (): array => [], null);

    expect($single->pauses)->toBe([0.375]);

    $client = retryTestClient([500], TransportOptions::builder()->maxRetries(6)->timeout(null)->build(), $log);
    $client->jitterValue = 1.0;

    $client->sendWithRetries('GET', 'http://example.com/flaky', static fn (): array => [], null);

    expect($client->pauses)->toBe([0.375, 0.75, 1.5, 3.0, 6.0, 6.0]);

    $unjittered = retryTestClient([500], TransportOptions::builder()->maxRetries(6)->timeout(null)->build(), $log);
    $unjittered->jitterValue = 0.0;

    $unjittered->sendWithRetries('GET', 'http://example.com/flaky', static fn (): array => [], null);

    expect($unjittered->pauses)->toBe([0.5, 1.0, 2.0, 4.0, 8.0, 8.0]);
});

test('a Retry-After delay is capped at 60 seconds', function (
    string $header,
    float $expected
): void {
    /** @var \ArrayObject<int, string> $log */
    $log = new \ArrayObject();
    $options = TransportOptions::builder()->maxRetries(1)->timeout(null)->build();
    $client = retryTestClient([[429, ['Retry-After' => $header]], 200], $options, $log);

    $response = $client->sendWithRetries('GET', 'http://example.com/limited', static fn (): array => [], null);

    expect($response->statusCode)->toBe(200);
    expect($client->pauses)->toBe([$expected]);
})->with([
    'a few seconds' => ['3', 3.0],
    'zero' => ['0', 0.0],
    'above the cap' => ['600', 60.0],
]);

test('a retry after header in seconds is read as that many seconds.', function (): void {
    /** @var \ArrayObject<int, string> $log */
    $log = new \ArrayObject();
    $options = TransportOptions::builder()->maxRetries(1)->timeout(null)->build();
    $client = retryTestClient([[429, ['Retry-After' => '1']], 200], $options, $log);

    $response = $client->sendWithRetries('GET', 'http://example.com/limited', static fn (): array => [], null);

    expect($response->statusCode)->toBe(200);
    expect($client->pauses)->toBe([1.0]);
});

test('a Retry-After header given as an HTTP date is honoured', function (): void {
    /** @var \ArrayObject<int, string> $log */
    $log = new \ArrayObject();
    $options = TransportOptions::builder()->maxRetries(1)->timeout(null)->build();
    $date = gmdate('D, d M Y H:i:s', time() + 30) . ' GMT';
    $client = retryTestClient([[503, ['Retry-After' => $date]], 200], $options, $log);

    $client->sendWithRetries('GET', 'http://example.com/limited', static fn (): array => [], null);

    expect($client->pauses)->toHaveCount(1);
    expect($client->pauses[0])->toBeGreaterThan(25.0)->toBeLessThanOrEqual(30.0);
});

test('a retry after date already in the past means no wait', function (): void {
    /** @var \ArrayObject<int, string> $log */
    $log = new \ArrayObject();
    $options = TransportOptions::builder()->maxRetries(1)->timeout(null)->build();
    $date = gmdate('D, d M Y H:i:s', time() - 3600) . ' GMT';
    $client = retryTestClient([[503, ['Retry-After' => $date]], 200], $options, $log);

    $client->sendWithRetries('GET', 'http://example.com/limited', static fn (): array => [], null);

    expect($client->pauses)->toBe([0.0]);
});

test('falls back to the backoff when Retry-After is not understood', function (): void {
    /** @var \ArrayObject<int, string> $log */
    $log = new \ArrayObject();
    $client = retryTestClient([[503, ['Retry-After' => 'soon']], 200], null, $log);

    $client->sendWithRetries('GET', 'http://example.com/limited', static fn (): array => [], null);

    expect($client->pauses)->toBe([0.5]);
});

/* The clock stands at Sun, 06 Nov 1994 08:49:37 GMT. The two-digit year 01 is 2001, seven years ahead, and not 1901. */
/* phpcs:ignore Generic.Files.LineLength.TooLong */
test('the retry after header is read by one grammar and any other value falls back to the backoff', function (string $value, ?float $seconds): void {
    $now = (new \DateTimeImmutable('1994-11-06T08:49:37Z'))->getTimestamp();

    expect(AbstractApiClient::retryAfterSeconds($value, $now))->toBe($seconds);
    if ($seconds !== null) {
        return;
    }
    /** @var \ArrayObject<int, string> $log */
    $log = new \ArrayObject();
    $client = retryTestClient([[503, ['Retry-After' => $value]], 200], null, $log);
    $client->sendWithRetries('GET', 'http://example.com/limited', static fn (): array => [], null);
    expect($client->pauses)->toBe([0.5]);
})->with([
    ['0', 0.0],
    ['7', 7.0],
    ['1.5', 1.5],
    ['99999999999999999999', 60.0],
    ['Sun, 06 Nov 1994 08:49:47 GMT', 10.0],
    ['Sunday, 06-Nov-94 08:49:47 GMT', 10.0],
    ['Sun Nov  6 08:49:47 1994', 10.0],
    ['Sun, 06 Nov 1994 08:49:00 GMT', 0.0],
    ['Sunday, 06-Nov-01 08:49:47 GMT', 60.0],
    ['1e1', null],
    ['+5', null],
    ['-1', null],
    ['1.', null],
    ['.5', null],
    ['Infinity', null],
    ['NaN', null],
    ['0x10', null],
    ['tomorrow', null],
    ['1994-11-06T08:49:47Z', null],
    ['Sun, 06 Nov 1994 08:49:47 +0000', null],
    ['sun, 06 nov 1994 08:49:47 gmt', null],
    ['Sun, 06 Nov 1994 24:00:00 GMT', null],
    ['Thu, 31 Feb 2094 08:49:47 GMT', null],
]);

test('an X-Should-Retry header decides whether an error response is retried', function (): void {
    /** @var \ArrayObject<int, string> $log */
    $log = new \ArrayObject();
    $forced = retryTestClient([[400, ['X-Should-Retry' => 'true']], 200], null, $log);
    $response = $forced->sendWithRetries('GET', 'http://example.com/limited', static fn (): array => [], null);
    expect($response->statusCode)->toBe(200);
    expect(count($log))->toBe(2);

    $log = new \ArrayObject();
    $honoured = retryTestClient([[200, ['X-Should-Retry' => 'true']], 200], null, $log);
    $response = $honoured->sendWithRetries('GET', 'http://example.com/limited', static fn (): array => [], null);
    expect($response->statusCode)->toBe(200);
    expect(count($log))->toBe(1);

    $log = new \ArrayObject();
    $forbidden = retryTestClient([[429, ['X-Should-Retry' => 'False']], 200], null, $log);
    $response = $forbidden->sendWithRetries('GET', 'http://example.com/limited', static fn (): array => [], null);
    expect($response->statusCode)->toBe(429);
    expect(count($log))->toBe(1);

    $log = new \ArrayObject();
    $unknown = retryTestClient([[503, ['X-Should-Retry' => 'maybe']], 200], null, $log);
    $response = $unknown->sendWithRetries('GET', 'http://example.com/limited', static fn (): array => [], null);
    expect($response->statusCode)->toBe(200);
    expect(count($log))->toBe(2);

    $log = new \ArrayObject();
    $plain = retryTestClient([[400, ['X-Should-Retry' => 'maybe']], 200], null, $log);
    $response = $plain->sendWithRetries('GET', 'http://example.com/limited', static fn (): array => [], null);
    expect($response->statusCode)->toBe(400);
    expect(count($log))->toBe(1);
});

test('a Retry-After-Ms header in milliseconds wins over Retry-After', function (): void {
    $pausesFor = static function (array $headers, ?TransportOptions $options = null): array {
        /** @var \ArrayObject<int, string> $log */
        $log = new \ArrayObject();
        $client = retryTestClient([[503, $headers], 200], $options, $log);
        $client->sendWithRetries('GET', 'http://example.com/limited', static fn (): array => [], null);

        return $client->pauses;
    };

    expect($pausesFor(['Retry-After-Ms' => '250', 'Retry-After' => '7']))->toBe([0.25]);
    expect($pausesFor(['Retry-After-Ms' => '12.5']))->toBe([0.012]);
    $roomy = TransportOptions::builder()->timeout(120000)->build();
    expect($pausesFor(['Retry-After-Ms' => '900000'], $roomy))->toBe([60.0]);
    expect($pausesFor(['Retry-After' => '7']))->toBe([7.0]);
    expect($pausesFor(['Retry-After-Ms' => 'soon', 'Retry-After' => '7']))->toBe([7.0]);
    expect($pausesFor(['Retry-After-Ms' => '-5']))->toBe([0.5]);
    expect($pausesFor(['X-Other' => '1']))->toBe([0.5]);
});

/**
 * How often a call whose every attempt has the same outcome is sent, buffered and streamed alike.
 *
 * @param (\Closure(\PetstoreClient\RetryInfo, bool): bool)|null $shouldRetry
 */
function sendsWith(string $method, int|\Throwable $outcome, ?\Closure $shouldRetry): int
{
    $sends = [];
    foreach (['sendWithRetries', 'sendStreamingWithRetries'] as $send) {
        /** @var \ArrayObject<int, string> $log */
        $log = new \ArrayObject();
        $client = retryTestClient([$outcome], null, $log);
        try {
            /* phpcs:ignore Generic.Files.LineLength.TooLong */
            $client->$send($method, 'http://example.com/flaky', static fn (): array => [], null, shouldRetry: $shouldRetry);
        } catch (\PetstoreClient\Errors\NetworkException) {
            /* The last failure of a dropped connection; only the number of requests matters. */
        }
        $sends[] = count($log);
    }
    expect($sends[1])->toBe($sends[0]);

    return $sends[0];
}

test('a shouldRetry that answers false stops a retry the SDK would make', function (): void {
    expect(sendsWith('GET', 503, static fn (): bool => false))->toBe(1);
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect(sendsWith('GET', 503, static fn (\PetstoreClient\RetryInfo $retry, bool $byDefault): bool => $byDefault))->toBe(3);
});

test('a shouldRetry that answers true retries a status the SDK would not up to max retries', function (): void {
    expect(sendsWith('POST', 423, static fn (): bool => true))->toBe(3);
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect(sendsWith('POST', 423, static fn (\PetstoreClient\RetryInfo $retry, bool $byDefault): bool => $byDefault))->toBe(1);
});

test('a retry that should retry forces for a 403 goes before the challenge callback', function (): void {
    /** @var \ArrayObject<int, string> $log */
    $log = new \ArrayObject();
    /** @var \ArrayObject<int, string> $events */
    $events = new \ArrayObject();
    $client = retryTestClient([403, 200], null, $log);

    $response = $client->sendWithRetries(
        'GET',
        'http://example.com/forbidden',
        static fn (): array => [],
        null,
        shouldRetry: static function (\PetstoreClient\RetryInfo $retry, bool $byDefault) use ($events, $log): bool {
            $events->append('retry ' . $retry->attempt . ' ' . $retry->statusCode . ' after ' . count($log) . ' sent');

            return true;
        }
    );

    expect($response->statusCode)->toBe(200);
    expect(count($log))->toBe(2);
    expect($events->getArrayCopy())->toBe(['retry 1 403 after 1 sent']);
});

test('a retry that shouldRetry forces for a 403 is sent up to the retry limit', function (): void {
    expect(sendsWith('GET', 403, static fn (\PetstoreClient\RetryInfo $retry, bool $byDefault): bool => true))->toBe(3);
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect(sendsWith('GET', 403, static fn (\PetstoreClient\RetryInfo $retry, bool $byDefault): bool => $byDefault))->toBe(1);
});

test('a retry that never answers ends in a timeout once the injected clock passes it', function (): void {
    $server = RawServer::serve(<<<'PHP'
        if ($hit === 1) {
            replyJson($socket, 503, '{}');
        } else {
            holdUntilGone($socket);
        }
        PHP);
    $clock = new FakeClock(1000.0);
    /** @var \ArrayObject<int, int> $slept */
    $slept = new \ArrayObject();
    $attempts = 0;
    $headers = static function () use ($clock, &$attempts): array {
        $attempts++;
        if ($attempts === 1) {
            /* With the 500 ms wait before the retry, 200 ms of the 5 s timeout are left for it. */
            $clock->advance(4.3);
        }

        return [];
    };
    $options = TransportOptions::builder()
        ->clock($clock)
        ->sleeper(new FakeSleeper($clock, $slept))
        ->timeout(5000)
        ->jitter(false)
        ->build();

    expect(fn () => (new DefaultApiClient($options))->sendWithRetries('GET', $server->url('/x'), $headers, null))
        ->toThrow(NetworkTimeoutException::class);
    expect($server->hits())->toBe(2);
});

test('a retried streamed call reads its time budget on the injected clock', function (): void {
    $server = RawServer::serve(<<<'PHP'
        if ($hit === 1) {
            replyJson($socket, 503, '{}', 'Retry-After: 0');
        } else {
            holdUntilGone($socket);
        }
        PHP);
    $clock = new FakeClock(1000.0);
    $attempts = 0;
    $headers = static function () use ($clock, &$attempts): array {
        $attempts++;
        if ($attempts === 1) {
            $clock->advance(0.2);
        }

        return [];
    };
    $options = TransportOptions::builder()
        ->clock($clock)
        ->sleeper(new FakeSleeper($clock, new \ArrayObject()))
        ->timeout(1000)
        ->maxRetries(1)
        ->build();

    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect(fn () => (new DefaultApiClient($options))->sendStreamingWithRetries('GET', $server->url('/x'), $headers, null))
        ->toThrow(NetworkTimeoutException::class);
    expect($server->hits())->toBe(2);
});

test('a redirect answered after the clock passes the timeout is not followed', function (): void {
    $clock = new FakeClock(1000.0);
    $hits = 0;
    $factory = function () use ($clock, &$hits): MockResponse {
        $hits++;
        $clock->advance(2.0);

        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        return new MockResponse('', ['http_code' => 302, 'response_headers' => ['Location' => 'http://example.com/next']]);
    };
    $options = TransportOptions::builder()
        ->clock($clock)
        ->followRedirects(true)
        ->timeout(1000)
        ->maxRetries(0)
        ->build();
    $client = new StubbedDefaultApiClient(new MockHttpClient($factory), $options);

    expect(fn () => $client->sendRequest('GET', 'http://example.com/start', [], null))
        ->toThrow(NetworkTimeoutException::class);
    expect($hits)->toBe(1);
});

test('a streamed chunk that is ready is returned without moving the client clock', function (): void {
    $server = RawServer::serve(<<<'PHP'
        reply($socket, 200, 'Transfer-Encoding: chunked');
        chunk($socket, 'ok');
        awaitRelease();
        PHP);
    $clock = new FakeClock(1000.0);
    $options = TransportOptions::builder()
        ->clock($clock)
        ->sleeper(new FakeSleeper($clock, new \ArrayObject()))
        ->build();

    $stream = (new DefaultApiClient($options))->sendStreaming('GET', $server->url('/items/blob'), [], null);

    expect($stream->read(2))->toBe('ok');
    expect($clock->now()->format('U.u'))->toBe('1000.000000');
    $stream->close();
});

/* phpcs:ignore Generic.Files.LineLength.TooLong */
test('a shouldRetry is given each failed attempt and the decision of the SDK and is not asked for a success or without a retry left', function (): void {
    foreach (
        [
            503 => [[1, 503, true, null], [2, 503, true, null]],
            404 => [[1, 404, false, null], [2, 404, false, null]],
            401 => [],
            304 => [],
            200 => [],
        ] as $status => $expected
    ) {
        /** @var \ArrayObject<int, array{int, int, bool, \Throwable|null}> $asked */
        $asked = new \ArrayObject();
        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        sendsWith('GET', $status, static function (\PetstoreClient\RetryInfo $retry, bool $byDefault) use ($asked): bool {
            $asked[] = [$retry->attempt, $retry->statusCode, $byDefault, $retry->error];

            return true;
        });
        /* Once for the buffered call and once for the streamed one. */
        expect($asked->getArrayCopy())->toBe([...$expected, ...$expected]);
    }
});

test('shouldRetry can retry a dropped connection of a POST the SDK does not retry', function (): void {
    $reset = new \Symfony\Component\HttpClient\Exception\TransportException('Connection reset by peer');
    /** @var \ArrayObject<int, array{int, bool, bool}> $asked */
    $asked = new \ArrayObject();

    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    $sends = sendsWith('POST', $reset, static function (\PetstoreClient\RetryInfo $retry, bool $byDefault) use ($asked): bool {
        $asked[] = [
            $retry->statusCode,
            $retry->error instanceof \PetstoreClient\Errors\NetworkException,
            $byDefault,
        ];

        return true;
    });

    expect($sends)->toBe(3);
    expect($asked->getArrayCopy())->toBe(array_fill(0, 4, [0, true, false]));
    expect(sendsWith('POST', $reset, null))->toBe(1);
});

test('an error that shouldRetry throws ends the call and reaches the caller', function (): void {
    $error = new \DomainException('no decision');
    foreach (['sendWithRetries', 'sendStreamingWithRetries'] as $send) {
        /** @var \ArrayObject<int, string> $log */
        $log = new \ArrayObject();
        $client = retryTestClient([503], null, $log);
        $caught = null;
        try {
            $client->$send(
                'GET',
                'http://example.com/flaky',
                static fn (): array => [],
                null,
                shouldRetry: static fn (): bool => throw $error
            );
        } catch (\DomainException $thrown) {
            $caught = $thrown;
        }
        expect($caught)->toBe($error);
        expect(count($log))->toBe(1);
        expect($client->pauses)->toBe([]);
    }
});

test('the retries never extend the end to end timeout', function (): void {
    /** @var \ArrayObject<int, string> $log */
    $log = new \ArrayObject();
    $options = TransportOptions::builder()->timeout(1000)->build();
    $client = retryTestClient([[503, ['Retry-After' => '5']], 200], $options, $log);

    $response = $client->sendWithRetries('GET', 'http://example.com/limited', static fn (): array => [], null);

    expect($response->statusCode)->toBe(503);
    expect(count($log))->toBe(1);
    expect($client->pauses)->toBe([]);
});

test('a network error before a response is retried', function (): void {
    /** @var \ArrayObject<int, string> $log */
    $log = new \ArrayObject();
    $reset = new \Symfony\Component\HttpClient\Exception\TransportException('Connection reset by peer');
    $client = retryTestClient([$reset, 200], null, $log);

    $response = $client->sendWithRetries('GET', 'http://example.com/flaky', static fn (): array => [], null);

    expect($response->statusCode)->toBe(200);
    expect(count($log))->toBe(2);
});

test('after a dropped connection a POST or PATCH is sent once while QUERY is replayed', function (): void {
    foreach (['POST', 'PATCH'] as $method) {
        /** @var \ArrayObject<int, string> $log */
        $log = new \ArrayObject();
        $reset = new \Symfony\Component\HttpClient\Exception\TransportException('Connection reset by peer');
        $client = retryTestClient([$reset, 200], TransportOptions::builder()->maxRetries(2)->build(), $log);

        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        expect(fn (): mixed => $client->sendWithRetries($method, 'http://example.com/flaky', static fn (): array => [], null))
            ->toThrow(\PetstoreClient\Errors\NetworkException::class);
        expect(count($log))->toBe(1);
    }

    foreach (['GET', 'HEAD', 'OPTIONS', 'TRACE', 'PUT', 'DELETE', 'QUERY'] as $method) {
        /** @var \ArrayObject<int, string> $log */
        $log = new \ArrayObject();
        $reset = new \Symfony\Component\HttpClient\Exception\TransportException('Connection reset by peer');
        $client = retryTestClient([$reset, 200], TransportOptions::builder()->maxRetries(2)->build(), $log);

        $response = $client->sendWithRetries($method, 'http://example.com/flaky', static fn (): array => [], null);

        expect($response->statusCode)->toBe(200);
        expect(count($log))->toBe(2);
    }
});

test('a tls or certificate failure is a network error on the first attempt and is never retried', function (): void {
    /** @var \ArrayObject<int, string> $log */
    $log = new \ArrayObject();
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    $tls = new \Symfony\Component\HttpClient\Exception\TransportException('SSL certificate problem: unable to get local issuer certificate');
    $client = retryTestClient([$tls, 200], TransportOptions::builder()->maxRetries(2)->build(), $log);

    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect(fn (): mixed => $client->sendWithRetries('GET', 'http://example.com/secure', static fn (): array => [], null))
        ->toThrow(\PetstoreClient\Errors\NetworkException::class);
    expect(count($log))->toBe(1);
});

test('every tls or certificate failure is recognised even when it is wrapped', function (string $message): void {
    /** @var \ArrayObject<int, string> $log */
    $log = new \ArrayObject();
    $tls = new \Symfony\Component\HttpClient\Exception\TransportException($message);
    $client = retryTestClient([$tls, 200], TransportOptions::builder()->maxRetries(2)->build(), $log);

    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect(fn (): mixed => $client->sendWithRetries('GET', 'http://example.com/secure', static fn (): array => [], null))
        ->toThrow(\PetstoreClient\Errors\NetworkException::class);
    expect(count($log))->toBe(1);
})->with([
    'ssl certificate problem' => ['SSL certificate problem: unable to get local issuer certificate'],
    'certificate verify failed' => ['SSL: certificate verify failed'],
    'tls handshake failure' => ['TLS handshake failure'],
    'x509 unknown authority' => ['x509: certificate signed by unknown authority'],
]);

test('other failures are not tls or certificate failures', function (): void {
    /** @var \ArrayObject<int, string> $log */
    $log = new \ArrayObject();
    $reset = new \Symfony\Component\HttpClient\Exception\TransportException('Connection refused');
    $client = retryTestClient([$reset], null, $log);

    expect(fn (): mixed => $client->sendWithRetries('GET', 'http://example.com/down', static fn (): array => [], null))
        ->toThrow(\PetstoreClient\Errors\NetworkException::class);
    expect(count($log))->toBeGreaterThan(1);
});

test('the last network error is reported once the retries are spent', function (): void {
    /** @var \ArrayObject<int, string> $log */
    $log = new \ArrayObject();
    $reset = new \Symfony\Component\HttpClient\Exception\TransportException('Connection refused');
    $client = retryTestClient([$reset], null, $log);

    expect(fn (): mixed => $client->sendWithRetries('GET', 'http://example.com/down', static fn (): array => [], null))
        ->toThrow(\PetstoreClient\Errors\NetworkException::class);
    expect(count($log))->toBe(3);
});

test('a timeout is not retried', function (): void {
    /** @var \ArrayObject<int, string> $log */
    $log = new \ArrayObject();
    $timeout = new \Symfony\Component\HttpClient\Exception\TimeoutException('Idle timeout reached');
    $client = retryTestClient([$timeout, 200], null, $log);

    expect(fn (): mixed => $client->sendWithRetries('GET', 'http://example.com/slow', static fn (): array => [], null))
        ->toThrow(\PetstoreClient\Errors\NetworkTimeoutException::class);
    expect(count($log))->toBe(1);
});

test('a multipart body with a single use file part is not replayed', function (): void {
    /** @var \ArrayObject<int, string> $log */
    $log = new \ArrayObject();
    $client = retryTestClient([[307, ['Location' => 'http://example.com/moved']], 200], null, $log);
    $stream = fopen('php://memory', 'r+');
    assert($stream !== false);
    fwrite($stream, 'file-bytes');
    rewind($stream);

    expect(fn (): mixed => $client->sendWithRetries(
        'POST',
        'http://example.com/upload',
        static fn (): array => [],
        ['note' => 'x', 'file' => BodySource::once($stream)]
    ))->toThrow(ApiException::class, 'Refusing to replay a streamed request body');
    expect(count($log))->toBe(1);
    fclose($stream);
});

test('a string body is sent again unchanged on every retry', function (): void {
    /** @var list<string> $bodies */
    $bodies = [];
    $mock = new MockHttpClient(function (string $method, string $url, array $options) use (&$bodies): MockResponse {
        $bodies[] = collectDefaultApiClientRequestBody($options['body'] ?? '');

        return new MockResponse('{}', ['http_code' => count($bodies) < 2 ? 503 : 200]);
    });
    $client = new StubbedDefaultApiClient($mock);

    $response = $client->sendWithRetries('POST', 'http://example.com/items', static fn (): array => [], '{"a":1}');

    expect($response->statusCode)->toBe(200);
    expect($bodies)->toBe(['{"a":1}', '{"a":1}']);
});

test('every retry is a fresh request that carries the same authentication headers again', function (): void {
    /** @var list<string> $authorization */
    $authorization = [];
    $built = 0;
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    $mock = new MockHttpClient(function (string $method, string $url, array $options) use (&$authorization): MockResponse {
        $authorization[] = $options['normalized_headers']['authorization'][0] ?? 'missing';

        return new MockResponse('{}', ['http_code' => count($authorization) < 3 ? 503 : 200]);
    });
    $client = new StubbedDefaultApiClient($mock, TransportOptions::builder()->maxRetries(2)->build());

    $response = $client->sendWithRetries('GET', 'http://example.com/flaky', static function () use (&$built): array {
        $built++;

        return ['Authorization' => 'Bearer abc'];
    }, null);

    expect($response->statusCode)->toBe(200);
    expect($built)->toBe(3);
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect($authorization)->toBe(['Authorization: Bearer abc', 'Authorization: Bearer abc', 'Authorization: Bearer abc']);
});

test('a 503 is sent again until it succeeds', function (): void {
    /** @var \ArrayObject<int, string> $log */
    $log = new \ArrayObject();
    $client = retryTestClient([503, 503, 200], null, $log);

    $response = $client->sendWithRetries('GET', 'http://example.com/flaky', static fn (): array => [], null);

    expect($response->statusCode)->toBe(200);
    expect(count($log))->toBe(3);
    expect($client->pauses)->toHaveCount(2);
});

test('a multipart body with a single use file part is not retried', function (): void {
    /** @var \ArrayObject<int, string> $log */
    $log = new \ArrayObject();
    $client = retryTestClient([503, 200], null, $log);
    $stream = fopen('php://memory', 'r+');
    assert($stream !== false);
    fwrite($stream, 'file-bytes');
    rewind($stream);

    $response = $client->sendWithRetries(
        'POST',
        'http://example.com/upload',
        static fn (): array => [],
        ['note' => 'x', 'file' => BodySource::once($stream)]
    );

    expect($response->statusCode)->toBe(503);
    expect(count($log))->toBe(1);
    fclose($stream);
});

test('a multipart body whose file parts are replayable is retried', function (): void {
    /** @var list<string> $bodies */
    $bodies = [];
    $mock = new MockHttpClient(function (string $method, string $url, array $options) use (&$bodies): MockResponse {
        $bodies[] = collectDefaultApiClientRequestBody($options['body'] ?? '');

        return new MockResponse('{}', ['http_code' => count($bodies) < 2 ? 503 : 200]);
    });
    $client = new StubbedDefaultApiClient($mock);

    $response = $client->sendWithRetries(
        'POST',
        'http://example.com/upload',
        static fn (): array => [],
        ['note' => 'x', 'file' => BodySource::of('file-bytes')]
    );

    expect($response->statusCode)->toBe(200);
    expect($bodies)->toHaveCount(2);
    expect($bodies[1])->toBe($bodies[0]);
    expect($bodies[1])->toContain("\r\n\r\nfile-bytes\r\n");
});

test('a per call max retries of 0 disables the retries the transport allows', function (): void {
    /** @var \ArrayObject<int, string> $log */
    $log = new \ArrayObject();
    $client = retryTestClient([503], TransportOptions::builder()->maxRetries(5)->build(), $log);

    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    $response = $client->sendWithRetries('GET', 'http://example.com/flaky', static fn (): array => [], null, maxRetries: 0);

    expect($response->statusCode)->toBe(503);
    expect(count($log))->toBe(1);
});

test('stops after max retries and returns the last response', function (): void {
    /** @var \ArrayObject<int, string> $log */
    $log = new \ArrayObject();
    $client = retryTestClient([503, 503, 503, 503], null, $log);

    $response = $client->sendWithRetries('GET', 'http://example.com/flaky', static fn (): array => [], null);

    expect($response->statusCode)->toBe(503);
    expect(count($log))->toBe(3);
});

test('a 308 from https to http with a body raises an error without resending it', function (): void {
    foreach ([['PUT', 'k=v'], ['POST', 'sensitive=payload']] as [$method, $body]) {
        $downgrade = new MockResponse('', [
            'http_code' => 308,
            'response_headers' => ['Location' => 'http://insecure.example.com/sink'],
        ]);
        $transport = TransportOptions::builder()->followRedirects(true)->build();
        $client = new StubbedDefaultApiClient(new MockHttpClient([$downgrade]), $transport);

        expect(fn (): mixed => $client->sendRequest($method, 'https://api.example.com/secret', [], $body))
            ->toThrow(ApiException::class);
    }
});

test('redirect refusal messages never carry a query parameter credential', function (): void {
    /* F861 / D16: a refusal names the URLs it refused, but a query parameter
     * can hold a credential, so the message keeps the scheme, host and path only. */
    $downgrade = new MockResponse('', [
        'http_code' => 307,
        'response_headers' => ['Location' => 'http://insecure.example.com/sink?api_key=query-value'],
    ]);
    $transport = TransportOptions::builder()->followRedirects(true)->build();
    $client = new StubbedDefaultApiClient(new MockHttpClient([$downgrade]), $transport);

    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect(fn (): mixed => $client->sendRequest('POST', 'https://api.example.com/secret?api_key=query-value', [], 'sensitive=payload'))
        ->toThrow(function (\Exception $e): void {
            expect($e::class)->toBe(ApiException::class);
            if (!$e instanceof ApiException) {
                return;
            }
            expect($e->getMessage())->toBe(
                'Refusing to replay request body across HTTPS->HTTP redirect: '
                . 'https://api.example.com/secret -> http://insecure.example.com/sink'
            );
        });
});

test('a 302 from https to http with a body is refused rather than replayed', function (): void {
    $redirect = new MockResponse('', [
        'http_code' => 302,
        'response_headers' => ['Location' => 'http://insecure.example.com/sink'],
    ]);
    $final = new MockResponse('{}', ['http_code' => 200]);
    $seen = [];
    $factory = function (string $method, string $url) use (&$seen, $redirect, $final): MockResponse {
        $seen[] = [$method, $url];
        return count($seen) === 1 ? $redirect : $final;
    };
    $transport = TransportOptions::builder()->followRedirects(true)->build();
    $client = new StubbedDefaultApiClient(new MockHttpClient($factory), $transport);

    expect(fn (): mixed => $client->sendRequest('POST', 'https://api.example.com/secret', [], 'sensitive=payload'))
        ->toThrow(ApiException::class);
    expect(count($seen))->toBe(1);
});

test('a 3xx with no Location header is returned even with zero redirects allowed', function (): void {
    $bare = new MockResponse('', ['http_code' => 302]);
    $transport = TransportOptions::builder()->followRedirects(true)->maxRedirects(0)->build();
    $client = new StubbedDefaultApiClient(new MockHttpClient([$bare]), $transport);

    $response = $client->sendRequest('GET', 'https://api.example.com/start', [], null);

    expect($response->statusCode)->toBe(302);
});

test('a redirect with an absent, empty or unparseable location is returned as the response', function (): void {
    foreach ([301, 302, 303, 307, 308] as $status) {
        foreach ([null, '', 'http://['] as $location) {
            $requests = 0;
            $redirect = new MockResponse('{"redirect":"empty"}', [
                'http_code' => $status,
                'response_headers' => $location === null ? [] : ['Location' => $location],
            ]);
            /* phpcs:ignore Generic.Files.LineLength.TooLong */
            $mock = new MockHttpClient(function (string $method, string $url, array $options) use (&$requests, $redirect): MockResponse {
                $requests++;
                return $redirect;
            });
            $transport = TransportOptions::builder()->followRedirects(true)->maxRetries(0)->build();
            $client = new StubbedDefaultApiClient($mock, $transport);

            $response = $client->sendRequest('GET', 'https://api.example.com/items', [], null);

            expect($response->statusCode)->toBe($status);
            expect($response->body)->toBe('{"redirect":"empty"}');
            expect($requests)->toBe(1);
        }
    }

    $server = RawServer::serve(<<<'PHP'
        $query = queryOf($head);
        $locations = ['none' => [], 'empty' => ['Location: '], 'unparseable' => ['Location: http://[']];
        replyJson($socket, (int) $query['status'], '{"redirect":"empty"}', ...$locations[$query['location']]);
        PHP);
    $client = new DefaultApiClient(TransportOptions::builder()->followRedirects(true)->maxRetries(0)->build());
    $sent = 0;

    foreach ([301, 302, 303, 307, 308] as $status) {
        foreach (['none', 'empty', 'unparseable'] as $location) {
            $response = $client->sendRequest('GET', $server->url("/items?status=$status&location=$location"), [], null);
            $sent++;

            expect($response->statusCode)->toBe($status, $location);
            expect($response->body)->toBe('{"redirect":"empty"}', $location);
            expect($response->headers->getFirstHeader('content-type'))->toBe('application/json');
            expect($server->hits())->toBe($sent);
        }
    }
});

test('a redirect is followed when redirects are enabled', function (): void {
    $methods = [];
    $mock = new MockHttpClient(function (string $method) use (&$methods): MockResponse {
        $methods[] = $method;

        return count($methods) === 1
            ? new MockResponse('', ['http_code' => 302, 'response_headers' => ['Location' => '/landed']])
            : new MockResponse('ok', ['http_code' => 200]);
    });
    $client = new StubbedDefaultApiClient($mock, TransportOptions::builder()->followRedirects(true)->build());

    $response = $client->sendRequest('GET', 'http://localhost/start', [], null);

    expect($response->statusCode)->toBe(200);
    expect($methods)->toHaveCount(2);
});

test('a head request redirected with a 303 stays head rather than becoming get', function (): void {
    $methods = [];
    $mock = new MockHttpClient(function (string $method) use (&$methods): MockResponse {
        $methods[] = $method;

        return count($methods) === 1
            /* phpcs:ignore Generic.Files.LineLength.TooLong */
            ? new MockResponse('', ['http_code' => 303, 'response_headers' => ['Location' => 'https://api.example.com/elsewhere']])
            : new MockResponse('ok', ['http_code' => 200]);
    });
    $client = new StubbedDefaultApiClient($mock, TransportOptions::builder()->followRedirects(true)->build());

    $client->sendRequest('HEAD', 'https://api.example.com/start', [], null);

    expect($methods)->toBe(['HEAD', 'HEAD']);
});

test('a 301 to 303 turning post into get sends no content length or type', function (int $status): void {
    $seen = [];
    $redirect = new MockResponse('', [
        'http_code' => $status,
        'response_headers' => ['Location' => 'https://api.example.com/landing'],
    ]);
    $final = new MockResponse('{}', ['http_code' => 200]);
    $factory = function (string $method, string $url, array $options) use (&$seen, $redirect, $final): MockResponse {
        $headers = [];
        foreach ($options['normalized_headers'] ?? [] as $values) {
            [$name, $value] = explode(': ', $values[0], 2);
            $headers[strtolower($name)] = $value;
        }
        $seen[] = ['method' => $method, 'headers' => $headers];
        return count($seen) === 1 ? $redirect : $final;
    };
    $transport = TransportOptions::builder()->followRedirects(true)->build();
    $client = new StubbedDefaultApiClient(new MockHttpClient($factory), $transport);

    $client->sendRequest('POST', 'https://api.example.com/start', ['Content-Type' => 'application/json'], '{"a":1}');

    expect($seen[1]['method'])->toBe('GET');
    expect($seen[1]['headers'])->not->toHaveKey('content-type');
    expect($seen[1]['headers'])->not->toHaveKey('content-length');
})->with([303]);

test('a 307 redirect of a bodyless POST stays a POST with content length zero', function (): void {
    $seen = [];
    $redirect = new MockResponse('', [
        'http_code' => 307,
        'response_headers' => ['Location' => 'https://api.example.com/next'],
    ]);
    $final = new MockResponse('{}', ['http_code' => 200]);
    $factory = function (string $method, string $url, array $options) use (&$seen, $redirect, $final): MockResponse {
        $headers = [];
        foreach ($options['normalized_headers'] ?? [] as $values) {
            [$name, $value] = explode(': ', $values[0], 2);
            $headers[strtolower($name)] = $value;
        }
        $seen[] = ['method' => $method, 'headers' => $headers];
        return count($seen) === 1 ? $redirect : $final;
    };
    $transport = TransportOptions::builder()->followRedirects(true)->build();
    $client = new StubbedDefaultApiClient(new MockHttpClient($factory), $transport);

    $client->sendRequest('POST', 'https://api.example.com/start', [], null);

    expect($seen[1]['method'])->toBe('POST');
    expect($seen[1]['headers']['content-length'] ?? null)->toBe('0');
});

/* phpcs:ignore Generic.Files.LineLength.TooLong */
test('on a cross origin redirect the SDK keeps its own proxy credential and drops authorization headers', function (): void {
    $seen = [];
    $redirect = new MockResponse('', [
        'http_code' => 302,
        'response_headers' => ['Location' => 'https://other.example.com/final'],
    ]);
    $final = new MockResponse('{}', ['http_code' => 200]);
    $factory = function (string $method, string $url, array $options) use (&$seen, $redirect, $final): MockResponse {
        $headers = [];
        foreach ($options['normalized_headers'] ?? [] as $values) {
            [$name, $value] = explode(': ', $values[0], 2);
            $headers[strtolower($name)] = $value;
        }
        $seen[] = ['method' => $method, 'headers' => $headers, 'proxy' => $options['proxy'] ?? null];
        return count($seen) === 1 ? $redirect : $final;
    };
    $transport = TransportOptions::builder()
        ->proxy('http://user:pass@127.0.0.1:3128')
        ->followRedirects(true)
        ->build();
    $client = new StubbedDefaultApiClient(new MockHttpClient($factory), $transport);

    $client->sendRequest('GET', 'https://api.example.com/start', [
        'Authorization' => 'Bearer caller-secret',
        'X-Api-Token' => 'caller-token',
        'X-Trace' => 'keep-me',
    ], null);

    expect($seen[1]['headers'])->not->toHaveKey('authorization');
    expect($seen[1]['headers'])->not->toHaveKey('x-api-token');
    expect($seen[1]['headers']['x-trace'] ?? null)->toBe('keep-me');
});

test('a 303 redirect turns every method except HEAD into GET', function (string $method): void {
    $redirect = new MockResponse('', [
        'http_code' => 303,
        'response_headers' => ['Location' => 'https://api.example.com/landing'],
    ]);
    $final = new MockResponse('{}', ['http_code' => 200]);
    $seen = [];
    $factory = function (string $method, string $url) use (&$seen, $redirect, $final): MockResponse {
        $seen[] = [$method, $url];
        return count($seen) === 1 ? $redirect : $final;
    };
    $transport = TransportOptions::builder()->followRedirects(true)->build();
    $client = new StubbedDefaultApiClient(new MockHttpClient($factory), $transport);

    $client->sendRequest($method, 'https://api.example.com/start', [], 'payload');

    expect($seen[1][0])->toBe('GET');
})->with(['POST', 'PUT', 'PATCH', 'DELETE']);

/* phpcs:ignore Generic.Files.LineLength.TooLong */
test('an explicit default port is the same origin as the implicit one', function (string $start, string $location): void {
    $redirect = new MockResponse('', [
        'http_code' => 302,
        'response_headers' => ['Location' => $location],
    ]);
    $final = new MockResponse('{}', ['http_code' => 200]);
    $capturedHeaders = [];
    $calls = 0;
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    $factory = function (string $method, string $url, array $options) use (&$capturedHeaders, &$calls, $redirect, $final): MockResponse {
        $calls++;
        if ($calls === 1) {
            return $redirect;
        }
        $capturedHeaders = $options['normalized_headers'] ?? [];

        return $final;
    };
    $transport = TransportOptions::builder()->followRedirects(true)->build();
    $client = new StubbedDefaultApiClient(new MockHttpClient($factory), $transport);

    $client->sendRequest('GET', $start, ['Authorization' => 'Bearer secret'], null);

    expect($capturedHeaders)->toHaveKey('authorization');
})->with([
    'https implicit port to explicit 443' => ['https://example.com/start', 'https://example.com:443/dest'],
    'https explicit 443 to implicit port' => ['https://example.com:443/start', 'https://example.com/dest'],
    'http implicit port to explicit 80' => ['http://example.com/start', 'http://example.com:80/dest'],
]);

/* phpcs:ignore Generic.Files.LineLength.TooLong */
test('a redirect to a different port is a different origin and drops the credentials', function (string $start, string $location): void {
    $redirect = new MockResponse('', [
        'http_code' => 302,
        'response_headers' => ['Location' => $location],
    ]);
    $final = new MockResponse('{}', ['http_code' => 200]);
    $capturedHeaders = [];
    $calls = 0;
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    $factory = function (string $method, string $url, array $options) use (&$capturedHeaders, &$calls, $redirect, $final): MockResponse {
        $calls++;
        if ($calls === 1) {
            return $redirect;
        }
        $capturedHeaders = $options['normalized_headers'] ?? [];

        return $final;
    };
    $transport = TransportOptions::builder()->followRedirects(true)->build();
    $client = new StubbedDefaultApiClient(new MockHttpClient($factory), $transport);

    $client->sendRequest('GET', $start, ['Authorization' => 'Bearer secret'], null);

    expect($calls)->toBe(2);
    expect($capturedHeaders)->not->toHaveKey('authorization');
})->with([
    'https to a different explicit port' => ['https://example.com/start', 'https://example.com:8443/dest'],
    'https to explicit port 80' => ['https://example.com/start', 'https://example.com:80/dest'],
]);

test('origin comparison separates a different scheme host or port', function (string $start, string $location): void {
    $redirect = new MockResponse('', [
        'http_code' => 302,
        'response_headers' => ['Location' => $location],
    ]);
    $final = new MockResponse('{}', ['http_code' => 200]);
    $capturedHeaders = [];
    $calls = 0;
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    $factory = function (string $method, string $url, array $options) use (&$capturedHeaders, &$calls, $redirect, $final): MockResponse {
        $calls++;
        if ($calls === 1) {
            return $redirect;
        }
        $capturedHeaders = $options['normalized_headers'] ?? [];

        return $final;
    };
    $transport = TransportOptions::builder()->followRedirects(true)->build();
    $client = new StubbedDefaultApiClient(new MockHttpClient($factory), $transport);

    $client->sendRequest('GET', $start, ['Authorization' => 'Bearer secret'], null);

    expect($capturedHeaders)->not->toHaveKey('authorization');
})->with([
    'different scheme' => ['https://example.com/start', 'http://example.com/dest'],
    'different host' => ['https://example.com/start', 'https://other.example.com/dest'],
    'different port' => ['https://example.com/start', 'https://example.com:8443/dest'],
    'http to https on explicit port 80' => ['http://example.com/start', 'https://example.com:80/dest'],
]);

test('a 307 or 308 is returned verbatim when redirects are turned off for the call', function (int $status): void {
    $redirect = new MockResponse('', [
        'http_code' => $status,
        'response_headers' => ['Location' => 'https://api.example.com/moved'],
    ]);
    $transport = TransportOptions::builder()->followRedirects(true)->build();
    $hits = 0;
    $http = new MockHttpClient(static function () use (&$hits, $redirect): MockResponse {
        $hits++;

        return $redirect;
    });
    $client = new StubbedDefaultApiClient($http, $transport);

    $response = $client->sendRequest('POST', 'https://api.example.com/start', [], 'x=1', noRedirect: true);

    expect($response->statusCode)->toBe($status);
    expect($response->headers->getFirstHeader('location'))->toBe('https://api.example.com/moved');
    expect($hits)->toBe(1);
})->with([307, 308]);

test('injects X Request ID header with UUID format', function (): void {
    $seen = null;
    $factory = function (string $method, string $url, array $options) use (&$seen): MockResponse {
        foreach ($options['normalized_headers'] ?? [] as $values) {
            [$name, $value] = explode(': ', $values[0], 2);
            if ($name === 'X-Request-ID') {
                $seen = $value;
            }
        }
        return new MockResponse('{}', ['http_code' => 200]);
    };
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    $client = new StubbedDefaultApiClient(new MockHttpClient($factory), TransportOptions::builder()->injectRequestId(true)->build());

    $response = $client->sendRequest('GET', 'http://example.com/a', [], null);

    expect($response->statusCode)->toBe(200);
    expect($seen)->toMatch('/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/');
});

test('the timeout reaches the transport for this call only', function (): void {
    $seen = [];
    $factory = function (string $method, string $url, array $options) use (&$seen): MockResponse {
        $seen[] = (float) $options['timeout'];
        return new MockResponse('{}', ['http_code' => 200]);
    };
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    $client = new StubbedDefaultApiClient(new MockHttpClient($factory), TransportOptions::builder()->timeout(1000)->build());

    $client->sendWithRetries('GET', 'http://example.com/a', static fn (): array => [], null, timeoutMs: 60000);
    $client->sendWithRetries('GET', 'http://example.com/b', static fn (): array => [], null);

    expect($seen[0])->toBeGreaterThan(30.0);
    expect($seen[1])->toBeLessThanOrEqual(1.0);
});

test('a file extension is matched to its media type without regard to case', function (): void {
    $guess = new \ReflectionMethod(DefaultApiClient::class, 'mimeTypeForFilename');

    expect($guess->invoke(null, 'PHOTO.JPG'))->toBe('image/jpeg');
});

test('a request body that is already JSON text is not encoded a second time', function (): void {
    $server = RawServer::serve(<<<'PHP'
        recordBody($socket, $head, $hit);
        replyJson($socket, 200, '{}');
        PHP);
    $api = new TestableApi(new DefaultApiClient(), new Configuration($server->url('')));

    $api->call('POST', '/json', [], [], BodySource::of('{"key":"value"}'), ['application/json'], 'application/json');

    expect($server->body())->toBe('{"key":"value"}');
});

test('a client built with a caller supplied transport sends its requests through it', function (): void {
    $server = RawServer::serve(<<<'PHP'
        recordBody($socket, $head, $hit);
        replyJson($socket, 200, '{}');
        PHP);
    $supplied = \Symfony\Component\HttpClient\HttpClient::create(['max_redirects' => 0]);
    $client = new StubbedDefaultApiClient($supplied, TransportOptions::builder()->userAgent('sdk-agent/1.0')->build());

    expect($client->sendRequest('GET', $server->url('/echo'), [], null)->statusCode)->toBe(200);
    expect($server->hits())->toBe(1);
    expect($server->header('User-Agent'))->toBe('sdk-agent/1.0');
});

test('reserved characters in an allow reserved query value stay literal on the wire', function (): void {
    $sentMethod = '';
    $sentUrl = '';
    $mockClient = new MockHttpClient(
        function (string $method, string $url) use (&$sentMethod, &$sentUrl): MockResponse {
            $sentMethod = $method;
            $sentUrl = $url;
            return new MockResponse('{}', ['http_code' => 200]);
        }
    );
    $client = new StubbedDefaultApiClient($mockClient);

    $client->sendRequest('GET', "http://example.com/echo?revision=v1.0/beta:rc1%5Bx%5D'y", [], null);

    expect($sentMethod)->toBe('GET');
    expect($sentUrl)->toBe("http://example.com/echo?revision=v1.0/beta:rc1%5Bx%5D'y");
});

test('the transport loads no redirect handling of its own', function (): void {
    $server = RawServer::serve(<<<'PHP'
        reply($socket, 302, 'Location: ' . selfUrl() . '/target', 'Content-Length: 0');
        PHP);
    $transport = (new \ReflectionMethod(DefaultApiClient::class, 'createHttpClient'))->invoke(new DefaultApiClient());
    \assert($transport instanceof HttpClientInterface);

    expect($transport->request('GET', $server->url('/start'))->getStatusCode())->toBe(302);
    expect($server->hits())->toBe(1);
});

test('closed client rejects further requests', function (): void {
    $client = new StubbedDefaultApiClient(new MockHttpClient(new MockResponse('ok', ['http_code' => 200])));
    $client->close();

    expect(fn (): mixed => $client->sendRequest('GET', 'http://example.com/after-close', [], null))
        ->toThrow(\LogicException::class);
});

test('after close a new request fails with a closed client error and never reaches the network', function (): void {
    $requests = 0;
    $client = new StubbedDefaultApiClient(new MockHttpClient(static function () use (&$requests): MockResponse {
        $requests++;

        return new MockResponse('ok', ['http_code' => 200]);
    }));
    $client->close();

    expect(fn (): mixed => $client->sendRequest('GET', 'http://example.com/after', [], null))
        ->toThrow(\LogicException::class);
    expect($requests)->toBe(0);
});

/**
 * Builds a client whose transport closes the client while the request is in flight.
 *
 * @param list<int> $statuses the status each attempt answers with
 * @param \ArrayObject<int, string> $log one entry per attempt
 */
function closingTransportClient(array $statuses, \ArrayObject $log, int &$closes): StubbedDefaultApiClient
{
    /** @var StubbedDefaultApiClient|null $client */
    $client = null;
    $mock = new MockHttpClient(function () use ($statuses, $log, &$client, &$closes): MockResponse {
        $status = $statuses[min(count($log), count($statuses) - 1)];
        $log[] = 'attempt';
        $client?->close();
        $closes++;

        return new MockResponse('{"done":true}', ['http_code' => $status]);
    });
    $client = new StubbedDefaultApiClient($mock);

    return $client;
}

test('close lets an in flight request finish and refuses a new one', function (): void {
    /** @var \ArrayObject<int, string> $log */
    $log = new \ArrayObject();
    $closes = 0;
    $client = closingTransportClient([200], $log, $closes);

    $response = $client->sendRequest('GET', 'http://example.com/running', [], null);

    expect($response->statusCode)->toBe(200);
    expect(fn (): mixed => $client->sendRequest('GET', 'http://example.com/new', [], null))
        ->toThrow(\LogicException::class);
});

test('closing the client lets a running request finish', function (): void {
    /** @var \ArrayObject<int, string> $log */
    $log = new \ArrayObject();
    $closes = 0;
    $client = closingTransportClient([200], $log, $closes);

    $response = $client->sendRequest('GET', 'http://example.com/running', [], null);

    expect($response->statusCode)->toBe(200);
    expect($response->body)->toBe('{"done":true}');
    expect($closes)->toBe(1);
    expect(fn (): mixed => $client->sendRequest('GET', 'http://example.com/new', [], null))
        ->toThrow(\LogicException::class, 'ApiClient has been closed and can no longer send requests');
    expect($log)->toHaveCount(1);
});

test('cancelling the call or the client token ends the request in flight and drops its connection', function (): void {
    $script = <<<'PHP'
        holdUntilGone($socket);
        gone();
        PHP;
    $server = RawServer::serve($script);
    $client = new DefaultApiClient(TransportOptions::builder()->maxRetries(0)->build());
    $callToken = new CancellationToken();
    CancellationScope::cancelAfter($callToken, 300);

    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect(fn (): mixed => CancellationScope::run($callToken, static fn (): mixed => $client->sendRequest('GET', $server->url('/slow'), [], null)))
        ->toThrow(CancelledException::class);
    expect($server->awaitClientGone())->toBeTrue();

    $other = RawServer::serve($script);
    $clientToken = new CancellationToken();
    $api = new TestableApi(
        new DefaultApiClient(TransportOptions::builder()->maxRetries(0)->cancellationToken($clientToken)->build()),
        new Configuration($other->url(''))
    );
    CancellationScope::cancelAfter($clientToken, 300);
    $call = static fn (): mixed => $api->call('GET', '/slow', [], [], null, ['application/json'], null, 'object');

    expect($call)->toThrow(CancelledException::class);
    expect($other->awaitClientGone())->toBeTrue();
    expect($other->hits())->toBe(1);
    expect($call)->toThrow(CancelledException::class);
    expect($other->hits())->toBe(1);
});

test('closing the client ends open streams, lets a running call finish and refuses a new one', function (): void {
    $server = RawServer::serve(<<<'PHP'
        reply($socket, 200, 'Content-Length: 8');
        fwrite($socket, 'half');
        holdUntilGone($socket);
        PHP);
    $client = new DefaultApiClient(TransportOptions::builder()->maxRetries(0)->build());
    $stream = $client->sendStreaming('GET', $server->url('/half'), [], null);

    $client->close();

    expect(fn (): string => $stream->read(1))->toThrow(\LogicException::class, 'closed');
    expect(fn (): mixed => $client->sendRequest('GET', $server->url('/things'), [], null))
        ->toThrow(\LogicException::class, 'closed');
    expect($server->hits())->toBe(1);

    /** @var \ArrayObject<int, string> $log */
    $log = new \ArrayObject();
    $closes = 0;
    $running = closingTransportClient([200], $log, $closes);
    expect($running->sendRequest('GET', 'http://example.com/running', [], null)->statusCode)->toBe(200);
    expect($closes)->toBe(1);
});

test('concurrent reads of a streamed body take turns and each gets its own bytes', function (): void {
    $server = RawServer::serve(<<<'PHP'
        reply($socket, 200, 'Content-Length: 6');
        fwrite($socket, 'one');
        usleep(50_000);
        fwrite($socket, 'two');
        PHP);
    $stream = rawStreamOf($server, '/things');
    $reads = [];
    foreach ([0, 1] as $reader) {
        $reads[$reader] = new \Fiber(static function () use ($stream): string {
            \Fiber::suspend();

            return $stream->read(3);
        });
        $reads[$reader]->start();
    }
    foreach ($reads as $read) {
        $read->resume();
    }

    expect($reads[0]->getReturn())->toBe('one');
    expect($reads[1]->getReturn())->toBe('two');
});

test('closing a client returns without waiting for a running request and does not cancel it', function (): void {
    $token = new CancellationToken();
    $events = [];
    /** @var StubbedDefaultApiClient|null $client */
    $client = null;
    $mock = new MockHttpClient(function () use ($token, &$events, &$client): MockResponse {
        $client?->close();
        $events[] = $token->isCancelled() ? 'cancelled by close' : 'closed while running';
        $token->cancel();

        return new MockResponse('{}', ['http_code' => 200]);
    });
    $client = new StubbedDefaultApiClient($mock);

    /* Only the caller's own cancellation ends the request that was running. */
    expect(fn (): mixed => CancellationScope::run(
        $token,
        static fn (): mixed => $client->sendRequest('GET', 'http://example.com/running', [], null)
    ))->toThrow(CancelledException::class);
    expect($events)->toBe(['closed while running']);
});

test('closing during in flight requests releases resources only after the last one finishes', function (): void {
    /** @var \ArrayObject<int, string> $log */
    $log = new \ArrayObject();
    $closes = 0;
    $client = closingTransportClient([200], $log, $closes);

    $response = $client->sendRequest('GET', 'http://example.com/running', [], null);
    $client->close();
    $client->close();

    expect($response->statusCode)->toBe(200);
    expect($response->body)->toBe('{"done":true}');
    expect(count($log))->toBe(1);
    expect(fn (): mixed => $client->sendRequest('GET', 'http://example.com/new', [], null))
        ->toThrow(\LogicException::class);
});

test('a request in flight when the client is closed retries included still completes', function (): void {
    /** @var \ArrayObject<int, string> $log */
    $log = new \ArrayObject();
    $closes = 0;
    $client = closingTransportClient([503, 200], $log, $closes);

    $response = $client->sendWithRetries('GET', 'http://example.com/flaky', static fn (): array => [], null);

    expect($response->statusCode)->toBe(200);
    expect(count($log))->toBe(2);
});

test('cancelling the caller during the wait stops the retrying', function (): void {
    $sent = 0;
    $mock = new MockHttpClient(function () use (&$sent): MockResponse {
        $sent++;

        return new MockResponse('{}', ['http_code' => 503]);
    });
    $client = new StubbedDefaultApiClient($mock);
    $token = new CancellationToken();
    $client->onPause = static function (float $seconds) use ($token): void {
        $token->cancel();
    };

    expect(fn (): mixed => CancellationScope::run(
        $token,
        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        static fn (): mixed => $client->sendWithRetries('GET', 'http://example.com/flaky', static fn (): array => [], null)
    ))->toThrow(CancelledException::class);
    expect($sent)->toBe(1);
});

test('a request whose deadline has already passed raises a timeout error and sends nothing', function (): void {
    $sent = 0;
    $mock = new MockHttpClient(function () use (&$sent): MockResponse {
        $sent++;

        return new MockResponse('{}', ['http_code' => 200]);
    });
    $client = new StubbedDefaultApiClient($mock);

    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect(fn (): mixed => $client->sendWithRetries('GET', 'http://example.com/late', static fn (): array => [], null, 0))
        ->toThrow(\PetstoreClient\Errors\NetworkTimeoutException::class, 'The call timed out before it was sent');
    expect($sent)->toBe(0);
});

test('a network failure error carries the request method and path', function (): void {
    $refused = static function (): never {
        throw new \Symfony\Component\HttpClient\Exception\TransportException('Connection refused');
    };
    $client = new StubbedDefaultApiClient(new MockHttpClient($refused));

    try {
        $client->sendRequest('GET', 'http://example.com/items?token=secret', [], null);
        test()->fail('Expected NetworkException');
    } catch (\PetstoreClient\Errors\NetworkException $e) {
        expect($e->getRequestMethod())->toBe('GET');
        expect($e->getRequestPath())->toBe('/items');
    }
});

test('a transport failure message never shows the query string of the request URL', function (): void {
    $refused = static function (): never {
        throw new \Symfony\Component\HttpClient\Exception\TransportException(
            'Could not resolve host for http://example.com/items?token=secret-value'
        );
    };
    $client = new StubbedDefaultApiClient(new MockHttpClient($refused));

    try {
        $client->sendRequest('GET', 'http://example.com/items?token=secret-value', [], null);
        test()->fail('Expected NetworkException');
    } catch (\PetstoreClient\Errors\NetworkException $e) {
        expect($e->getMessage())->not->toContain('secret-value');
        expect($e->getMessage())->toContain('http://example.com/items');
    }
});

test('a successful response with no body is returned as a success with an empty body', function (): void {
    $client = new StubbedDefaultApiClient(new MockHttpClient(new MockResponse('', ['http_code' => 204])));

    $response = $client->sendRequest('DELETE', 'http://example.com/item', [], null);

    expect($response->statusCode)->toBe(204);
    expect($response->body)->toBe('');
});

test('a per call timeout is passed to the transport and never exceeded by the request deadline', function (): void {
    $seen = [];
    $factory = function (string $method, string $url, array $options) use (&$seen): MockResponse {
        $seen[] = $options;
        return new MockResponse('{}', ['http_code' => 200]);
    };
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    $client = new StubbedDefaultApiClient(new MockHttpClient($factory), TransportOptions::builder()->timeout(60000)->build());

    $client->sendWithRetries('GET', 'http://example.com/a', static fn (): array => [], null, timeoutMs: 5000);

    expect((float) $seen[0]['timeout'])->toBeLessThanOrEqual(5.0);
    expect((float) $seen[0]['max_duration'])->toBeLessThanOrEqual(5.0);
});

/* phpcs:ignore Generic.Files.LineLength.TooLong */
test('a single configured timeout applies to every timed phase of a request and the overall deadline', function (): void {
    $seen = [];
    $factory = function (string $method, string $url, array $options) use (&$seen): MockResponse {
        $seen[] = $options;
        return new MockResponse('{}', ['http_code' => 200]);
    };
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    $client = new StubbedDefaultApiClient(new MockHttpClient($factory), TransportOptions::builder()->timeout(1000)->build());

    $client->sendWithRetries('GET', 'http://example.com/a', static fn (): array => [], null);

    /* The budget is one end-to-end deadline, so each phase gets what is left of the one
     * second after the request started: just under 1.0, never more. */
    expect((float) $seen[0]['timeout'])->toBeGreaterThan(0.9)->toBeLessThanOrEqual(1.0);
    expect((float) $seen[0]['max_duration'])->toBeGreaterThan(0.0);
});

/* phpcs:ignore Generic.Files.LineLength.TooLong */
test('a deadline that expires during connection or body send raises the timeout error not a connection error', function (): void {
    $timedOut = new StubbedDefaultApiClient(new MockHttpClient(function (): never {
        throw new \Symfony\Component\HttpClient\Exception\TimeoutException('Connection timed out');
    }));
    try {
        $timedOut->sendRequest('GET', 'http://example.com/connect', [], null);
        test()->fail('Expected NetworkTimeoutException');
    } catch (\PetstoreClient\Errors\NetworkTimeoutException $e) {
        expect($e)->toBeInstanceOf(\PetstoreClient\Errors\NetworkException::class);
    }

    $refused = new StubbedDefaultApiClient(new MockHttpClient(function (): never {
        throw new \Symfony\Component\HttpClient\Exception\TransportException('Connection refused');
    }));
    try {
        $refused->sendRequest('GET', 'http://example.com/connect', [], null);
        test()->fail('Expected NetworkException');
    } catch (\PetstoreClient\Errors\NetworkException $e) {
        expect($e)->not->toBeInstanceOf(\PetstoreClient\Errors\NetworkTimeoutException::class);
    }
});

test('a connect deadline raises a network timeout error', function (): void {
    /* The connection is never made, so the budget runs out in the connect phase. */
    $client = new StubbedDefaultApiClient(new MockHttpClient(static function (): never {
        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        throw new \Symfony\Component\HttpClient\Exception\TransportException('Connection timed out after 50 milliseconds');
    }), TransportOptions::builder()->timeout(50)->maxRetries(0)->build());
    $caught = null;

    try {
        $client->sendRequest('GET', 'http://example.com/connect', [], null);
    } catch (NetworkException $e) {
        $caught = $e;
    }

    expect($caught)->toBeInstanceOf(NetworkTimeoutException::class);
    expect($caught?->getStatusCode())->toBe(0);
});

test('a zstd response is decoded through a registered zstd decoder', function (): void {
    expect(function_exists('zstd_compress'))->toBeTrue();
    $payload = '{"ok":true}';
    $compressed = (string) zstd_compress($payload);
    $client = new StubbedDefaultApiClient(new MockHttpClient(new MockResponse($compressed, [
        'http_code' => 200,
        'response_headers' => ['Content-Encoding' => 'zstd'],
    ])));

    $response = $client->sendRequest('GET', 'http://example.com/zstd', [], null);

    expect($response->statusCode)->toBe(200);
    expect($response->body)->toBe($payload);
});

test('a zstd body whose frame declares its size is decoded', function (): void {
    expect(function_exists('zstd_compress'))->toBeTrue();
    $payload = str_repeat('{"id":7,"name":"sample"}', 100);
    $compressed = (string) zstd_compress($payload);
    $client = new StubbedDefaultApiClient(new MockHttpClient(new MockResponse($compressed, [
        'http_code' => 200,
        'response_headers' => ['Content-Encoding' => 'zstd'],
    ])));

    $response = $client->sendRequest('GET', 'http://example.com/zstd', [], null);

    expect($response->body)->toBe($payload);
});

test('a zstd body of several frames and skippable frames is decoded to the content of all', function (): void {
    expect(function_exists('zstd_compress'))->toBeTrue();
    $first = str_repeat('first ', 500);
    $stream = zstd_compress_init();
    \assert($stream !== false);
    /* A frame of the incremental encoder does not declare the size of its content. */
    $unsized = (string) zstd_compress_add($stream, 'third', true);
    $skippable = "\x50\x2A\x4D\x18\x03\x00\x00\x00abc";
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    $body = $skippable . zstd_compress($first) . "\x5F\x2A\x4D\x18\x00\x00\x00\x00" . zstd_compress('second ') . $unsized . $skippable;
    foreach ([null, 100000] as $limit) {
        $options = TransportOptions::builder()->maxResponseBytes($limit)->build();
        $client = new StubbedDefaultApiClient(new MockHttpClient(new MockResponse($body, [
            'http_code' => 200,
            'response_headers' => ['Content-Encoding' => 'zstd'],
        ])), $options);

        $response = $client->sendRequest('GET', 'http://example.com/zstd', [], null);

        expect($response->body)->toBe($first . 'second third');
    }
});

test('a zstd body is decoded in full at any expansion ratio', function (): void {
    expect(function_exists('zstd_compress'))->toBeTrue();
    $payload = str_repeat("\x00", 4 * 1024 * 1024);
    $compressed = (string) zstd_compress($payload);
    $client = new StubbedDefaultApiClient(new MockHttpClient(new MockResponse($compressed, [
        'http_code' => 200,
        'response_headers' => ['Content-Encoding' => 'zstd'],
    ])));

    $response = $client->sendRequest('GET', 'http://example.com/zstd', [], null);

    expect(strlen($response->body))->toBe(strlen($payload));
});

/* phpcs:ignore Generic.Files.LineLength.TooLong */
test('a registered decoder is advertised in Accept-Encoding after the built in codecs and decodes it', function (): void {
    $server = RawServer::serve(<<<'PHP'
        preg_match('/^accept-encoding:[ \t]*([^\r\n]*)/im', $head, $match);
        $body = strrev('{"ok":true}');
        reply(
            $socket,
            200,
            'Content-Type: application/json',
            'Content-Encoding: x-reverse',
            'X-Seen-Accept-Encoding: ' . trim($match[1] ?? ''),
            'Content-Length: ' . strlen($body)
        );
        @fwrite($socket, $body);
        PHP);
    $options = TransportOptions::builder()
        ->contentDecoder('X-Reverse', static fn (string $encoded): string => strrev($encoded))
        ->build();
    $client = new DefaultApiClient($options);

    $response = $client->sendRequest('GET', $server->url('/content-encoding-reverse'), [], null);

    expect($response->statusCode)->toBe(200);
    expect($response->body)->toBe('{"ok":true}');
    expect($response->headers->getFirstHeader('x-seen-accept-encoding'))->toEndWith(', x-reverse');
    expect($response->headers)->not->toHaveKey('content-encoding');
});

test('an unreadable directory or empty CA certificate path fails at build naming the file', function (): void {
    $directory = sys_get_temp_dir();
    expect(fn (): mixed => new DefaultApiClient(TransportOptions::builder()->caCertPath($directory)->build()))
        ->toThrow(\InvalidArgumentException::class, $directory);

    $empty = (string) tempnam(sys_get_temp_dir(), 'ca');
    try {
        expect(fn (): mixed => new DefaultApiClient(TransportOptions::builder()->caCertPath($empty)->build()))
            ->toThrow(\InvalidArgumentException::class, $empty);
    } finally {
        unlink($empty);
    }
});

test('a client built with default configuration or only a timeout completes a request', function (): void {
    $client = new StubbedDefaultApiClient(new MockHttpClient(new MockResponse('ok', ['http_code' => 200])));

    $response = $client->sendRequest('GET', 'http://example.com/default', [], null);

    expect($response->statusCode)->toBe(200);
    expect($response->body)->toBe('ok');
});

test('a multipart field or file name with a NUL or line break is refused', function (): void {
    foreach (["a\rb", "a\nb", "a\0b"] as $name) {
        $sent = 0;
        $client = new StubbedDefaultApiClient(new MockHttpClient(static function () use (&$sent): MockResponse {
            $sent++;

            return new MockResponse('{}', ['http_code' => 200]);
        }));
        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        expect(fn (): mixed => $client->sendRequest('POST', 'http://example.com/upload', ['Content-Type' => 'multipart/form-data'], [$name => 'value']))
            /* phpcs:ignore Generic.Files.LineLength.TooLong */
            ->toThrow(\InvalidArgumentException::class, 'multipart field name must not contain CR, LF, or NUL characters');
        expect($sent)->toBe(0);
    }
    foreach (["bad\0name", "bad\r\nname", "bad\nname"] as $name) {
        $sent = 0;
        $client = new StubbedDefaultApiClient(new MockHttpClient(static function () use (&$sent): MockResponse {
            $sent++;

            return new MockResponse('{}', ['http_code' => 200]);
        }));
        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        expect(fn (): mixed => $client->sendRequest('POST', 'http://example.com/upload', ['Content-Type' => 'multipart/form-data'], [$name => 'value']))
            /* phpcs:ignore Generic.Files.LineLength.TooLong */
            ->toThrow(\InvalidArgumentException::class, 'multipart field name must not contain CR, LF, or NUL characters');
        expect($sent)->toBe(0);
    }
    $sent = 0;
    $client = new StubbedDefaultApiClient(new MockHttpClient(static function () use (&$sent): MockResponse {
        $sent++;

        return new MockResponse('{}', ['http_code' => 200]);
    }));
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect($client->sendRequest('POST', 'http://example.com/upload', ['Content-Type' => 'multipart/form-data'], ['plain' => 'value'])->statusCode)->toBe(200);
    expect($sent)->toBe(1);
    expect(fn () => DefaultApiClient::validateMultipartFilename("a\nb.pdf"))
        ->toThrow(\InvalidArgumentException::class, 'multipart filename must not contain CR, LF, or NUL characters');
    expect(fn () => DefaultApiClient::validateMultipartFilename("a\rb.pdf"))
        ->toThrow(\InvalidArgumentException::class, 'multipart filename must not contain CR, LF, or NUL characters');
    expect(fn () => DefaultApiClient::validateMultipartFilename("a\0b.pdf"))
        ->toThrow(\InvalidArgumentException::class, 'multipart filename must not contain CR, LF, or NUL characters');
    expect(fn () => DefaultApiClient::validateMultipartFilename("file\nname.txt"))
        ->toThrow(\InvalidArgumentException::class, 'multipart filename must not contain CR, LF, or NUL characters');
});

test('closing a client a second time raises no error and releases nothing further', function (): void {
    $client = new StubbedDefaultApiClient(new MockHttpClient());

    $client->close();
    $client->close();

    expect(fn (): mixed => $client->sendRequest('GET', 'http://example.com/after-close', [], null))
        ->toThrow(\LogicException::class);
});

test('a request header value with a carriage return or line feed is refused before sending', function (): void {
    withHeaderServer(function (string $url, Closure $received): void {
        assertHeaderRefused($url, "secret\r\nvalue", "Invalid value for header 'X-Name'");
        expect($received())->toBe([]);
    });
});

test('a header value with a control character other than a tab is refused without showing it', function (): void {
    withHeaderServer(function (string $url, Closure $received): void {
        foreach (["secret\u{0}value", "secret\u{1}value", "secret\u{7f}value"] as $value) {
            assertHeaderRefused($url, $value, "Invalid value for header 'X-Name'");
        }
        assertHeaderRefused($url, "a\0b", "Invalid value for header 'X-Name'");
        expect($received())->toBe([]);

        foreach (headerSends("a\tb") as [$client, $headers]) {
            $client->sendRequest('GET', $url, $headers, null);
        }
        expect($received())->toBe(["a\tb", "a\tb"]);
    });
});

test('a header value outside ascii is refused without showing it', function (): void {
    withHeaderServer(function (string $url, Closure $received): void {
        foreach (["secret\u{e9}", "secret\u{20ac}", "secret\u{80}", "secret\u{1f600}"] as $value) {
            /* phpcs:ignore Generic.Files.LineLength.TooLong */
            assertHeaderRefused($url, $value, "Header 'X-Name' contains a character outside visible ASCII; the value is not shown");
        }
        assertHeaderRefused($url, "secret\u{e9}\u{1}", "Invalid value for header 'X-Name'");
        expect($received())->toBe([]);
    });
});

test('a CA certificate path that does not exist fails construction naming the certificate', function (): void {
    $transport = TransportOptions::builder()->caCertPath('/nonexistent/ca.pem')->build();

    expect(fn (): mixed => new DefaultApiClient($transport))
        ->toThrow(function (\Exception $e): void {
            expect($e)->toBeInstanceOf(\InvalidArgumentException::class);
            expect($e)->not->toBeInstanceOf(\ErrorException::class);
            expect($e->getMessage())->toContain('/nonexistent/ca.pem');
            expect($e->getMessage())->toContain('No such file or directory');
        });
});

test('a ca certificate path that does not exist raises an argument error at construction', function (): void {
    /* A bad path is a configuration mistake, so it is an argument error and not an error of the SDK. */
    $transport = TransportOptions::builder()->caCertPath('/nonexistent/ca.pem')->build();

    expect(fn (): mixed => new DefaultApiClient($transport))
        ->toThrow(function (\Exception $e): void {
            expect($e::class)->toBe(\InvalidArgumentException::class);
            expect($e)->not->toBeInstanceOf(\PetstoreClient\Errors\OpenAPIException::class);
        });
});

test('a proxy credential is sent to the proxy exactly when the proxy URL has user information', function (): void {
    $client = new DefaultApiClient(TransportOptions::builder()->proxy('http://user:pass@proxy.example:3128')->build());
    $http = (new \ReflectionProperty(DefaultApiClient::class, 'client'))->getValue($client);
    assert(is_object($http));
    $defaults = (new \ReflectionProperty($http, 'defaultOptions'))->getValue($http);
    assert(is_array($defaults));

    expect($defaults['proxy'])->toBe('http://user:pass@proxy.example:3128');
});

test('the raw HTTP response exposes its status code body and headers under public names', function (): void {
    $response = new \PetstoreClient\RawHttpResponse(201, '{"ok":true}', ['content-type' => ['application/json']]);

    expect($response->statusCode)->toBe(201);
    expect($response->body)->toBe('{"ok":true}');
    expect($response->headers)->toBe(['content-type' => ['application/json']]);
});

test('a callers body part stays readable after the request it was sent with fails', function (): void {
    $stream = fopen('php://temp', 'w+');
    assert(is_resource($stream));
    fwrite($stream, 'content');
    $client = new StubbedDefaultApiClient(new MockHttpClient(function (): never {
        throw new \Symfony\Component\HttpClient\Exception\TransportException('Connection refused');
    }));

    try {
        $client->sendRequest('POST', 'http://example.com/upload', [], ['raw' => $stream]);
        test()->fail('Expected NetworkException');
    } catch (\PetstoreClient\Errors\NetworkException) {
        rewind($stream);
        expect(stream_get_contents($stream))->toBe('content');
    }
});

test('response header names are lower cased whatever case the server sent', function (): void {
    $mockResponse = new MockResponse('{"ok":true}', [
        'http_code' => 200,
        'response_headers' => ['Content-Type' => 'application/json', 'X-Custom-Header' => 'yes'],
    ]);
    $client = new StubbedDefaultApiClient(new MockHttpClient($mockResponse));

    $response = $client->sendRequest('GET', 'http://example.com/headers', [], null);

    expect(array_keys($response->headers->lines()))->toContain('x-custom-header');
    expect($response->headers->getFirstHeader('x-custom-header'))->toBe('yes');
    foreach (array_keys($response->headers->lines()) as $name) {
        expect($name)->toBe(strtolower($name));
    }

    $factory = new \Nyholm\Psr7\Factory\Psr17Factory();
    $stub = new StubPsr18Client(
        $factory->createResponse(200)->withHeader('X-Test-Header', 'test-value')->withBody($factory->createStream('ok'))
    );
    $supplied = new \PetstoreClient\Psr18ApiClient($stub, $factory, $factory);
    $echoed = $supplied->sendRequest('GET', 'http://example.com/echo', [], null);
    expect($echoed->headers->getFirstHeader('x-test-header'))->toBe('test-value');
});

test('a request with an HTTP method outside the standard set is sent with its body intact', function (): void {
    $sent = ['method' => null, 'body' => null];
    $client = new StubbedDefaultApiClient(new MockHttpClient(
        function (string $method, string $url, array $options) use (&$sent): MockResponse {
            $sent = [
                'method' => $method,
                'body' => collectDefaultApiClientRequestBody($options['body'] ?? ''),
            ];
            return new MockResponse('{"ok":true}', ['http_code' => 200]);
        }
    ));

    $client->sendRequest('PROPFIND', 'http://example.com/x', [], 'payload');

    expect($sent['method'])->toBe('PROPFIND');
    expect($sent['body'])->toBe('payload');
});

test('a user agent that is explicitly cleared is omitted from the request entirely', function (): void {
    $captured = [];
    $mockClient = new MockHttpClient(
        function (string $method, string $url, array $options) use (&$captured): MockResponse {
            foreach ($options['normalized_headers'] ?? [] as $values) {
                [$name, $value] = explode(': ', $values[0], 2);
                $captured[strtolower($name)] = $value;
            }
            return new MockResponse('{}', ['http_code' => 200]);
        }
    );
    $client = new StubbedDefaultApiClient($mockClient, TransportOptions::builder()->userAgent(null)->build());

    $client->sendRequest('GET', 'http://example.com/test', [], null);

    expect($captured)->not->toHaveKey('user-agent');
});

test('each element of a multipart array is sent as its own part in order', function (): void {
    $capturedBody = '';
    $mockClient = new MockHttpClient(
        function (string $method, string $url, array $options) use (&$capturedBody): MockResponse {
            $capturedBody = collectDefaultApiClientRequestBody($options['body'] ?? '');
            return new MockResponse('{}', ['http_code' => 200]);
        }
    );

    (new StubbedDefaultApiClient($mockClient))->sendRequest(
        'POST',
        'http://example.com/upload',
        [],
        ['tags' => ['a', null, 'b'], 'name' => 'x']
    );

    expect(substr_count($capturedBody, 'name="tags'))->toBe(2);
    expect(substr_count($capturedBody, 'name="name"'))->toBe(1);
    $firstPart = strpos($capturedBody, "\r\n\r\na\r\n");
    $secondPart = strpos($capturedBody, "\r\n\r\nb\r\n");
    assert(is_int($firstPart) && is_int($secondPart));
    expect($firstPart)->toBeLessThan($secondPart);
});

test('every multipart filename becomes one canonical content disposition', function (): void {
    $tmp = sys_get_temp_dir() . '/' . uniqid('mp_', true) . '_résumé.txt';
    file_put_contents($tmp, 'payload');

    $capturedBody = '';
    $mockClient = new MockHttpClient(
        function (string $method, string $url, array $options) use (&$capturedBody): MockResponse {
            $capturedBody = collectDefaultApiClientRequestBody($options['body'] ?? '');
            return new MockResponse('{}', ['http_code' => 200]);
        }
    );

    try {
        (new StubbedDefaultApiClient($mockClient))->sendRequest(
            'POST',
            'http://example.com/upload',
            [],
            ['file' => new \SplFileObject($tmp)]
        );

        expect($capturedBody)->toMatch("/filename\\*=\"?UTF-8''/i");
    } finally {
        @unlink($tmp);
    }
});

/* phpcs:ignore Generic.Files.LineLength.TooLong */
test('a multipart request keeps its declared subtype with a boundary or falls back to form data', function (?string $declared, string $sent): void {
    $capturedHeaders = [];
    $mockClient = new MockHttpClient(
        function (string $method, string $url, array $options) use (&$capturedHeaders): MockResponse {
            $capturedHeaders = $options['normalized_headers'] ?? [];
            return new MockResponse('{}', ['http_code' => 200]);
        }
    );
    $headers = $declared === null ? [] : ['Content-Type' => $declared];

    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    (new StubbedDefaultApiClient($mockClient))->sendRequest('POST', 'http://example.com/upload', $headers, ['field' => 'value']);

    [, $value] = explode(': ', $capturedHeaders['content-type'][0], 2);
    expect($value)->toStartWith($sent . '; boundary=');
    /* The boundary is a lower-case UUID with dashes, as in every SDK. */
    expect($value)->toMatch('/; boundary=[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/');
})->with([
    'no declared type' => [null, 'multipart/form-data'],
    'a declared subtype' => ['multipart/related', 'multipart/related'],
    'a subtype that is not a token' => ['multipart/bad subtype', 'multipart/form-data'],
]);

/* phpcs:ignore Generic.Files.LineLength.TooLong */
test('all attempts and their waits stay within the callers timeout and an overrunning wait is skipped', function (): void {
    /** @var \ArrayObject<int, string> $log */
    $log = new \ArrayObject();
    $options = TransportOptions::builder()->timeout(1000)->build();
    $client = retryTestClient([[503, ['Retry-After' => '5']], 200], $options, $log);

    $response = $client->sendWithRetries('GET', 'http://example.com/limited', static fn (): array => [], null);

    expect($response->statusCode)->toBe(503);
    expect(count($log))->toBe(1);
    expect($client->pauses)->toBe([]);

    /* An attempt that outlasts the timeout leaves no time for a retry. */
    $clock = new FakeClock(1_000_000.0);
    $attempts = 0;
    $http = new MockHttpClient(function () use ($clock, &$attempts): MockResponse {
        $attempts++;
        $clock->advance(1.5);

        return new MockResponse('body', ['http_code' => 503, 'response_headers' => ['Retry-After' => '1']]);
    });
    $slow = new StubbedDefaultApiClient($http, TransportOptions::builder()->maxRetries(3)->clock($clock)->build());

    $late = $slow->sendWithRetries('GET', 'http://example.test/busy', static fn (): array => [], null, timeoutMs: 2000);

    expect($late->statusCode)->toBe(503);
    expect($attempts)->toBe(1);
    expect($slow->pauses)->toBe([]);
});

test('the default client retries a 503 over a real connection and returns the later success', function (): void {
    /** @var \ArrayObject<int, string> $log */
    $log = new \ArrayObject();
    $client = retryTestClient([503, 503, 200], null, $log);

    $response = $client->sendWithRetries('GET', 'http://example.com/flaky', static fn (): array => [], null);

    expect($response->statusCode)->toBe(200);
    expect(count($log))->toBe(3);
    expect($client->pauses)->toHaveCount(2);
});

/* phpcs:ignore Generic.Files.LineLength.TooLong */
test('the max retries setting allows that many retries after the first attempt then the last failure', function (): void {
    /** @var \ArrayObject<int, string> $log */
    $log = new \ArrayObject();
    $client = retryTestClient([503, 503, 503, 503], null, $log);

    $response = $client->sendWithRetries('GET', 'http://example.com/flaky', static fn (): array => [], null);

    expect($response->statusCode)->toBe(503);
    expect(count($log))->toBe(3);
});

test('a Retry-After header given as an HTTP date is honoured as the time left until that date', function (): void {
    /** @var \ArrayObject<int, string> $log */
    $log = new \ArrayObject();
    $options = TransportOptions::builder()->maxRetries(1)->timeout(null)->build();
    $date = gmdate('D, d M Y H:i:s', time() + 30) . ' GMT';
    $client = retryTestClient([[503, ['Retry-After' => $date]], 200], $options, $log);

    $client->sendWithRetries('GET', 'http://example.com/limited', static fn (): array => [], null);

    expect($client->pauses)->toHaveCount(1);
    expect($client->pauses[0])->toBeGreaterThan(25.0)->toBeLessThanOrEqual(30.0);
});

test('a retry after given as an HTTP date is counted on the injected clock', function (): void {
    $clock = new FakeClock(1000.0);
    /** @var \ArrayObject<int, string> $log */
    $log = new \ArrayObject();
    $date = gmdate('D, d M Y H:i:s', 1030) . ' GMT';
    $options = TransportOptions::builder()->clock($clock)->maxRetries(1)->timeout(null)->build();
    $client = retryTestClient([[503, ['Retry-After' => $date]], 200], $options, $log);

    $response = $client->sendWithRetries('GET', 'http://example.com/limited', static fn (): array => [], null);

    expect($response->statusCode)->toBe(200);
    expect($client->pauses)->toBe([30.0]);
});

/* phpcs:ignore Generic.Files.LineLength.TooLong */
test('the retry budget ends a call with its last response once the injected clock passes the timeout', function (): void {
    $server = RawServer::serve(<<<'PHP'
        replyJson($socket, 503, '{}', 'Retry-After: 1');
        PHP);
    $clock = new FakeClock(1000.0);
    /** @var \ArrayObject<int, int> $slept */
    $slept = new \ArrayObject();
    $options = TransportOptions::builder()
        ->clock($clock)
        ->sleeper(new FakeSleeper($clock, $slept))
        ->timeout(1500)
        ->maxRetries(5)
        ->jitter(false)
        ->build();

    $response = (new DefaultApiClient($options))
        ->sendWithRetries('GET', $server->url('/flaky'), static fn (): array => [], null);

    expect($response->statusCode)->toBe(503);
    expect($server->hits())->toBe(2);
    expect($slept->getArrayCopy())->toBe([1]);
});

test('a first attempt that uses up the whole timeout is not retried', function (): void {
    $clock = new FakeClock(1000.0);
    $sent = 0;
    $mock = new MockHttpClient(function () use ($clock, &$sent): MockResponse {
        $sent++;
        $clock->advance(2);

        return new MockResponse('{}', ['http_code' => 503]);
    });
    $options = TransportOptions::builder()->clock($clock)->timeout(2000)->maxRetries(3)->build();
    $client = new StubbedDefaultApiClient($mock, $options);

    $response = $client->sendWithRetries('GET', 'http://example.com/flaky', static fn (): array => [], null);

    expect($response->statusCode)->toBe(503);
    expect($sent)->toBe(1);
    expect($client->pauses)->toBe([]);
});

/* phpcs:ignore Generic.Files.LineLength.TooLong */
test('a call whose credential fetch moves the injected clock past its timeout fails before it is sent', function (): void {
    $clock = new FakeClock(1000.0);
    $sent = 0;
    $mock = new MockHttpClient(function () use (&$sent): MockResponse {
        $sent++;

        return new MockResponse('{}', ['http_code' => 200]);
    });
    $client = new StubbedDefaultApiClient($mock, TransportOptions::builder()->clock($clock)->timeout(1500)->build());
    $slow = new readonly class ($clock) implements \PetstoreClient\Auth\Authenticator {
        public function __construct(private FakeClock $clock)
        {
        }

        public function getHost(): string
        {
            return '';
        }

        public function getAuthHeaders(?CancellationToken $cancellationToken = null): array
        {
            $this->clock->advance(2);

            return ['Authorization' => 'Bearer t'];
        }

        public function getQueryParams(): array
        {
            return [];
        }

        public function getCookieParams(): array
        {
            return [];
        }
    };
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    $api = new class ($client, new \PetstoreClient\Configuration('http://localhost')) extends \PetstoreClient\Api\BaseApi {
        public function call(\PetstoreClient\Auth\Authenticator $auth): mixed
        {
            /* phpcs:ignore Generic.Files.LineLength.TooLong */
            return $this->invokeApiForResult('GET', '/items', [], [], null, ['application/json'], null, null, $auth)->data;
        }
    };

    expect(fn (): mixed => $api->call($slow))
        ->toThrow(NetworkTimeoutException::class);
    expect($sent)->toBe(0);
});

test('a cancellation token is cancelled once the injected clock passes its deadline', function (): void {
    $cancelClock = new FakeClock(1000.0);
    $token = new CancellationToken();
    CancellationScope::cancelAfter($token, 2000, $cancelClock);

    $cancelClock->advance(1);
    expect($token->isCancelled())->toBeFalse();
    $cancelClock->advance(1);
    expect($token->isCancelled())->toBeTrue();
});

test('a call that finishes before the clock passes its timeout is not cancelled', function (): void {
    $clock = new FakeClock(1000.0);
    $sent = 0;
    $mock = new MockHttpClient(function () use ($clock, &$sent): MockResponse {
        $sent++;
        if ($sent === 1) {
            $clock->advance(1);

            /* phpcs:ignore Generic.Files.LineLength.TooLong */
            return new MockResponse('', ['http_code' => 302, 'response_headers' => ['Location' => 'http://example.com/next']]);
        }

        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        return new MockResponse('{}', ['http_code' => 200, 'response_headers' => ['Content-Type' => 'application/json']]);
    });
    $client = new StubbedDefaultApiClient($mock, TransportOptions::builder()->clock($clock)->timeout(2000)->build());

    $response = $client->sendRequest('GET', 'http://example.com/start', [], null);

    expect($response->statusCode)->toBe(200);
    expect($sent)->toBe(2);
});

test('the injected clock is honoured when it moves while a request is in flight', function (): void {
    $clock = new FakeClock(1000.0);
    $sent = 0;
    /* The clock is 6.999 s on after the second answer and 7 s on after the third. */
    $moves = [3.0, 3.999, 0.001];
    $mock = new MockHttpClient(static function () use ($clock, $moves, &$sent): MockResponse {
        $clock->advance($moves[$sent] ?? 0.0);
        $sent++;

        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        return new MockResponse('', ['http_code' => 302, 'response_headers' => ['Location' => 'http://example.com/items']]);
    });
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    $client = new StubbedDefaultApiClient($mock, TransportOptions::builder()->clock($clock)->timeout(7000)->maxRetries(0)->build());

    expect(fn (): mixed => $client->sendRequest('GET', 'http://example.com/items', [], null))
        ->toThrow(NetworkTimeoutException::class);
    expect($sent)->toBe(3);

    /* One answer that arrives after the timeout is not followed either. */
    $clock = new FakeClock(1000.0);
    $sent = 0;
    $mock = new MockHttpClient(function () use (&$sent, $clock): MockResponse {
        $sent++;
        $clock->advance(2);

        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        return new MockResponse('', ['http_code' => 302, 'response_headers' => ['Location' => 'http://example.com/next']]);
    });
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    $client = new StubbedDefaultApiClient($mock, TransportOptions::builder()->clock($clock)->timeout(1000)->maxRetries(0)->build());

    expect(fn () => $client->sendRequest('GET', 'http://example.com/start', [], null))
        ->toThrow(NetworkTimeoutException::class);
    expect($sent)->toBe(1);
});

test('the response header deadline of a streamed call is read on the injected clock', function (): void {
    $server = RawServer::serve(<<<'PHP'
        replyJson($socket, 503, '{}', 'Retry-After: 1');
        PHP);
    $clock = new FakeClock(1000.0);
    /** @var \ArrayObject<int, int> $slept */
    $slept = new \ArrayObject();
    $options = TransportOptions::builder()
        ->clock($clock)
        ->sleeper(new FakeSleeper($clock, $slept))
        ->jitter(false)
        ->build();

    $stream = (new DefaultApiClient($options))
        ->sendStreaming('GET', $server->url('/items/blob'), [], null, 1500, 5);

    expect($stream->statusCode)->toBe(503);
    expect($server->hits())->toBe(2);
    expect($slept->getArrayCopy())->toBe([1]);
    $stream->close();
});

test('a streamed retry is refused once the injected clock passes the deadline', function (): void {
    $server = RawServer::serve(<<<'PHP'
        replyJson($socket, 503, '{}', 'Retry-After: 1');
        PHP);
    $clock = new FakeClock(1000.0);
    /** @var \ArrayObject<int, int> $slept */
    $slept = new \ArrayObject();
    $options = TransportOptions::builder()
        ->clock($clock)
        ->sleeper(new FakeSleeper($clock, $slept))
        ->jitter(false)
        ->build();

    $stream = (new DefaultApiClient($options))
        ->sendStreaming('GET', $server->url('/items/blob'), [], null, 500, 5);

    expect($stream->statusCode)->toBe(503);
    expect($server->hits())->toBe(1);
    $stream->close();
});

test('a stalled streamed body fails once the injected clock passes its idle timeout', function (): void {
    $server = RawServer::serve(<<<'PHP'
        reply($socket, 200, 'Transfer-Encoding: chunked');
        chunk($socket, 'ab');
        awaitRelease();
        PHP);
    $clock = new FakeClock(1000.0);
    $options = TransportOptions::builder()
        ->clock($clock)
        ->sleeper(new FakeSleeper($clock, new \ArrayObject()))
        ->idleTimeout(2000)
        ->build();
    $client = new DefaultApiClient($options);
    $stream = $client->sendStreaming('GET', $server->url('/items/blob'), [], null);
    expect($stream->read(2))->toBe('ab');

    expect(fn (): string => $stream->read(1))->toThrow(NetworkTimeoutException::class);
    /* 2000 ms of silence ends the stream at the first watchdog tick past 2 s on the clock (ticks are 50 ms). */
    expect($clock->now()->getTimestamp())->toBeGreaterThanOrEqual(1002);
    expect((float) $clock->now()->format('U.u'))->toBeLessThan(1002.1);
    expect($server->hits())->toBe(1);
});

test('a request with a body fails with status 307 when a redirect downgrades https to http', function (): void {
    /* Gap 3.3 / T-D2: a 307 from an HTTPS origin pointing at an HTTP URL
     * must NOT replay the body in plaintext. The downgrade is refused by
     * raising an SDK-typed ApiException (not by silently returning the
     * 307), matching the throwing SDKs. */
    $downgrade = new MockResponse('', [
        'http_code' => 307,
        'response_headers' => ['Location' => 'http://insecure.example.com/sink'],
    ]);
    $transport = TransportOptions::builder()->followRedirects(true)->build();
    $client = new StubbedDefaultApiClient(new MockHttpClient([$downgrade]), $transport);

    expect(fn (): mixed => $client->sendRequest('POST', 'https://api.example.com/secret', [], 'sensitive=payload'))
        ->toThrow(function (\Exception $e): void {
            /* A refused redirect is a response that arrived but could not
             * be used: exactly ApiException, carrying the real status. */
            expect($e::class)->toBe(ApiException::class);
            if (!$e instanceof ApiException) {
                return;
            }
            expect($e->getCode())->toBe(307);
            expect($e->getMessage())->toBe(
                'Refusing to replay request body across HTTPS->HTTP redirect: '
                . 'https://api.example.com/secret -> http://insecure.example.com/sink'
            );
            expect($e->getResponseHeaders()?->lines())->toHaveKey('location');
        });
});

test('a request body is resent unchanged when a 307 redirect keeps the same scheme', function (): void {
    /** @var list<string> $bodies */
    $bodies = [];
    $mock = new MockHttpClient(function (string $method, string $url, array $options) use (&$bodies): MockResponse {
        $bodies[] = collectDefaultApiClientRequestBody($options['body'] ?? '');

        return count($bodies) < 2
            /* phpcs:ignore Generic.Files.LineLength.TooLong */
            ? new MockResponse('', ['http_code' => 307, 'response_headers' => ['Location' => 'https://example.com/items/next']])
            : new MockResponse('{}', ['http_code' => 200]);
    });
    $transport = TransportOptions::builder()->followRedirects(true)->build();
    $client = new StubbedDefaultApiClient($mock, $transport);

    $response = $client->sendRequest('POST', 'https://example.com/items', [], '{"a":1}');

    expect($response->statusCode)->toBe(200);
    expect($bodies)->toBe(['{"a":1}', '{"a":1}']);
});

test('a 3xx with no Location header is returned as the final response', function (): void {
    $mockResponse = new MockResponse('{}', ['http_code' => 302]);
    $client = new StubbedDefaultApiClient(new MockHttpClient($mockResponse));
    $response = $client->sendRequest('GET', 'http://example.com/x', [], null);
    expect($response->statusCode)->toBe(302);
});

test('a network error before any response is retried so a dropped connection sends again', function (): void {
    $calls = 0;
    $http = new MockHttpClient(function () use (&$calls): MockResponse {
        $calls++;

        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        return $calls === 1 ? new MockResponse('', ['error' => 'connection reset']) : new MockResponse('{}', ['http_code' => 200]);
    });
    $client = new StubbedDefaultApiClient($http, TransportOptions::builder()->maxRetries(1)->build());
    $response = $client->sendWithRetries('GET', 'http://example.com/x', static fn (): array => [], null);
    expect($calls)->toBe(2);
    expect($response->statusCode)->toBe(200);
});

test('a multipart file part takes its content type from its extension or octet stream if unknown', function (): void {
    $guess = new \ReflectionMethod(DefaultApiClient::class, 'mimeTypeForFilename');

    expect($guess->invoke(null, 'blob'))->toBe('application/octet-stream');
    expect($guess->invoke(null, 'blob.xyzzy'))->toBe('application/octet-stream');
    expect($guess->invoke(null, 'a.jpg'))->toBe('image/jpeg');
    expect($guess->invoke(null, 'a.jpeg'))->toBe('image/jpeg');
    expect($guess->invoke(null, 'table.csv'))->toBe('text/csv');
    expect($guess->invoke(null, 'clip.MP4'))->toBe('video/mp4');
    expect($guess->invoke(null, 'page.html'))->toBe('text/html');
    expect($guess->invoke(null, 'app.js'))->toBe('text/javascript');
    expect($guess->invoke(null, 'png'))->toBe('application/octet-stream');
    expect($guess->invoke(null, 'data.zzzunknownext'))->toBe('application/octet-stream');
});

test('common image file extensions map to their standard media types', function (): void {
    $guess = new \ReflectionMethod(DefaultApiClient::class, 'mimeTypeForFilename');

    expect($guess->invoke(null, 'photo.png'))->toBe('image/png');
    expect($guess->invoke(null, 'photo.JPG'))->toBe('image/jpeg');
    expect($guess->invoke(null, 'photo.jpeg'))->toBe('image/jpeg');
    expect($guess->invoke(null, 'anim.gif'))->toBe('image/gif');
});

test('a multipart name with a carriage return line feed or NUL is refused and a quote is escaped', function (): void {
    expect(fn () => DefaultApiClient::validateMultipartFilename("a\x00b.pdf"))
        ->toThrow(\InvalidArgumentException::class);
    $validate = new \ReflectionMethod(DefaultApiClient::class, 'validateMultipartFieldName');
    foreach (["a\rb", "a\nb", "a\0b"] as $name) {
        expect(fn () => $validate->invoke(null, $name))->toThrow(\InvalidArgumentException::class);
    }
    $escape = new \ReflectionMethod(DefaultApiClient::class, 'escapeMultipartFieldName');
    expect($escape->invoke(null, 'a"b'))->toBe('a\\"b');
});

test('a multipart name with a line break or nul is refused at every depth', function (): void {
    $nested = static fn (string $name): EncodedPart => new EncodedPart(
        [$name => 'x'],
        'multipart/mixed',
        [],
        ['named' => [], 'prefix' => [], 'item' => null]
    );
    $sent = 0;
    $client = new StubbedDefaultApiClient(new MockHttpClient(static function () use (&$sent): MockResponse {
        $sent++;

        return new MockResponse('{}', ['http_code' => 200]);
    }));
    $bodies = [
        ["a\r\nb" => 'text'],
        ["a\nb" => ['held' => 1]],
        ["a\0b" => "\x01"],
        ["a\r\nb" => $nested('inner')],
        ['outer' => $nested("a\nb")],
    ];
    foreach ($bodies as $body) {
        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        expect(fn (): mixed => $client->sendRequest('POST', 'http://example.com/upload', ['Content-Type' => 'multipart/form-data'], $body))
            /* phpcs:ignore Generic.Files.LineLength.TooLong */
            ->toThrow(\InvalidArgumentException::class, 'multipart field name must not contain CR, LF, or NUL characters');
    }
    expect($sent)->toBe(0);
});

test('a request that exceeds its timeout fails with the network timeout error within the budget', function (): void {
    /** @var \ArrayObject<int, string> $log */
    $log = new \ArrayObject();
    $timeout = new \Symfony\Component\HttpClient\Exception\TimeoutException('Idle timeout reached');
    $client = retryTestClient([$timeout, 200], null, $log);

    expect(fn (): mixed => $client->sendWithRetries('GET', 'http://example.com/slow', static fn (): array => [], null))
        ->toThrow(\PetstoreClient\Errors\NetworkTimeoutException::class);
    expect(count($log))->toBe(1);
});

test('the SDK leaves a caller supplied file or upload stream open after sending the request', function (): void {
    $stream = fopen('php://temp', 'w+');
    expect($stream)->toBeResource();
    fwrite($stream, 'data');
    rewind($stream);
    $client = new StubbedDefaultApiClient(new MockHttpClient([new MockResponse('{}', ['http_code' => 200])]));

    $client->sendRequest('POST', 'http://example.com/upload', [], ['file' => $stream]);

    expect(is_resource($stream))->toBeTrue();
});

test('a redirect to a non HTTP scheme surfaces as an API error carrying the redirect status', function (): void {
    $redirect = new MockResponse('', [
        'http_code' => 302,
        'response_headers' => ['Location' => 'file:///etc/passwd'],
    ]);
    $transport = TransportOptions::builder()->followRedirects(true)->build();
    $client = new StubbedDefaultApiClient(new MockHttpClient([$redirect]), $transport);

    expect(fn (): mixed => $client->sendRequest('GET', 'https://api.example.com/start', [], null))
        ->toThrow(function (\Exception $e): void {
            expect($e)->toBeInstanceOf(ApiException::class);
            expect($e)->not->toBeInstanceOf(\PetstoreClient\Errors\NetworkException::class);
            expect($e->getCode())->toBe(302);
        });
});

test('a missing CA certificate file is rejected even when verification is off naming the file', function (): void {
    $transport = TransportOptions::builder()->verifySsl(false)->caCertPath('/nonexistent/ca.pem')->build();

    expect(fn (): mixed => new DefaultApiClient($transport))
        ->toThrow(function (\Exception $e): void {
            expect($e->getMessage())->toContain('/nonexistent/ca.pem');
        });
});

test('the request is sent with the intended HTTP method and its response is returned', function (): void {
    $seen = [];
    $factory = function (string $method, string $url, array $options) use (&$seen): MockResponse {
        $seen[] = $method;

        return new MockResponse('{}', ['http_code' => 200]);
    };
    $client = new StubbedDefaultApiClient(new MockHttpClient($factory));

    $response = $client->sendRequest('PATCH', 'http://example.com/items', [], null);

    expect($seen)->toBe(['PATCH']);
    expect($response->statusCode)->toBe(200);
});

test('when a rendered message truncates a response body it states how many bytes were left out', function (): void {
    $ex = new ApiException(500, 'boom', new ResponseHeaders([]), str_repeat('a', 1100));

    expect((string) $ex)->toContain('76 more bytes');
});

test('a network failure after the connection drops keeps the transport error as its cause', function (): void {
    $cause = new \Symfony\Component\HttpClient\Exception\TransportException('Connection reset');
    $client = new StubbedDefaultApiClient(new MockHttpClient(function () use ($cause): never {
        throw $cause;
    }));

    try {
        $client->sendRequest('GET', 'http://example.com/dropped', [], null);
        test()->fail('Expected NetworkException');
    } catch (\PetstoreClient\Errors\NetworkException $e) {
        expect($e->getPrevious())->toBe($cause);
    }
});

test('an error that is not a network failure is never retried', function (): void {
    /** @var \ArrayObject<int, string> $log */
    $log = new \ArrayObject();
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    $client = retryTestClient([new \RuntimeException('bad encoding')], TransportOptions::builder()->maxRetries(2)->build(), $log);

    expect(fn (): mixed => $client->sendWithRetries('GET', 'http://example.com/flaky', static fn (): array => [], null))
        ->toThrow(\RuntimeException::class, 'bad encoding');
    expect(count($log))->toBe(1);
    expect($client->pauses)->toBe([]);
});

test('after a dropped connection an idempotent request is sent again exactly once', function (): void {
    /** @var \ArrayObject<int, string> $log */
    $log = new \ArrayObject();
    $client = retryTestClient(
        [new \Symfony\Component\HttpClient\Exception\TransportException('Connection reset'), 200],
        null,
        $log
    );

    $response = $client->sendWithRetries('GET', 'http://example.com/flaky', static fn (): array => [], null);

    expect($response->statusCode)->toBe(200);
    expect(count($log))->toBe(2);
    expect($client->pauses)->toHaveCount(1);
});

test('a one shot stream body is not replayed on retry while text bytes and absent bodies are', function (): void {
    /** @var \ArrayObject<int, string> $log */
    $log = new \ArrayObject();
    $client = retryTestClient([503], null, $log);
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    $client->sendWithRetries('PUT', 'http://example.com/upload', static fn (): array => [], fopen('php://memory', 'r+'));
    expect(count($log))->toBe(1);

    foreach ([null, 'payload'] as $body) {
        /** @var \ArrayObject<int, string> $replayLog */
        $replayLog = new \ArrayObject();
        $replay = retryTestClient([503], null, $replayLog);
        $replay->sendWithRetries('PUT', 'http://example.com/upload', static fn (): array => [], $body);
        expect(count($replayLog))->toBe(3);
    }
});

test('a retry whose wait fits within the remaining timeout budget is sent', function (): void {
    /** @var \ArrayObject<int, string> $log */
    $log = new \ArrayObject();
    $options = TransportOptions::builder()->timeout(60000)->build();
    $client = retryTestClient([[503, ['Retry-After' => '1']], 200], $options, $log);

    $response = $client->sendWithRetries('GET', 'http://example.com/busy', static fn (): array => [], null);

    expect($response->statusCode)->toBe(200);
    expect(count($log))->toBe(2);
    expect($client->pauses)->toBe([1.0]);
});

test('a request body is replayed across a redirect that keeps the same plain text scheme', function (): void {
    $bodies = [];
    $mock = new MockHttpClient(
        function (string $method, string $url, array $options) use (&$bodies): MockResponse {
            $bodies[] = collectDefaultApiClientRequestBody($options['body'] ?? '');
            if (str_ends_with($url, '/final')) {
                return new MockResponse('ok', ['http_code' => 200]);
            }
            return new MockResponse('', [
                'http_code' => 307,
                'response_headers' => ['Location' => 'http://example.com/final'],
            ]);
        }
    );
    $client = new StubbedDefaultApiClient($mock, TransportOptions::builder()->followRedirects(true)->build());

    $response = $client->sendRequest('POST', 'http://example.com/start', [], 'k=v');

    expect($response->statusCode)->toBe(200);
    expect($bodies)->toBe(['k=v', 'k=v']);
});

test('a call that disables its deadline is not cut short while it waits to retry', function (): void {
    /** @var \ArrayObject<int, string> $log */
    $log = new \ArrayObject();
    $options = TransportOptions::builder()->timeout(null)->build();
    $client = retryTestClient([[503, ['Retry-After' => '30']], 200], $options, $log);

    $response = $client->sendWithRetries('GET', 'http://example.com/later', static fn (): array => [], null);

    expect($response->statusCode)->toBe(200);
    expect(count($log))->toBe(2);
    expect($client->pauses)->toBe([30.0]);
});

test('the retry pause starts at half a second doubles each attempt and caps at eight seconds', function (): void {
    /** @var \ArrayObject<int, string> $log */
    $log = new \ArrayObject();
    $options = TransportOptions::builder()->maxRetries(6)->timeout(300000)->build();
    $client = retryTestClient([500], $options, $log);

    $client->sendWithRetries('GET', 'http://example.com/flaky', static fn (): array => [], null);

    expect($client->pauses)->toBe([0.5, 1.0, 2.0, 4.0, 8.0, 8.0]);
});

test('a per call retry count above the transport limit applies to that call and allows more', function (): void {
    /** @var \ArrayObject<int, string> $log */
    $log = new \ArrayObject();
    $client = retryTestClient([503], TransportOptions::builder()->maxRetries(1)->build(), $log);

    $client->sendWithRetries('GET', 'http://example.com/busy', static fn (): array => [], null, null, 4);

    expect(count($log))->toBe(5);
});

/**
 * A transport that answers its first request with a 307 to http://example.com/plain and every
 * later one with a 200, counting the requests it was sent.
 *
 * @param \ArrayObject<int, string> $log
 */
function downgradingRedirectClient(\ArrayObject $log): StubbedDefaultApiClient
{
    $mock = new MockHttpClient(function (string $method, string $url) use ($log): MockResponse {
        $log[] = $url;

        return count($log) === 1
            /* phpcs:ignore Generic.Files.LineLength.TooLong */
            ? new MockResponse('', ['http_code' => 307, 'response_headers' => ['Location' => 'http://example.com/plain']])
            : new MockResponse('{}', ['http_code' => 200]);
    });

    return new StubbedDefaultApiClient($mock, TransportOptions::builder()->followRedirects(true)->build());
}

test('a body is replayed across a 307 or 308 from HTTPS to HTTP only when it is empty', function (): void {
    /** @var \ArrayObject<int, string> $emptyLog */
    $emptyLog = new \ArrayObject();
    $response = downgradingRedirectClient($emptyLog)->sendRequest('POST', 'https://example.com/start', [], '');
    expect($response->statusCode)->toBe(200);
    expect(count($emptyLog))->toBe(2);

    /** @var \ArrayObject<int, string> $bodyLog */
    $bodyLog = new \ArrayObject();
    $client = downgradingRedirectClient($bodyLog);
    try {
        $client->sendRequest('POST', 'https://example.com/start', [], 'payload');
        test()->fail('Expected the redirect to be refused');
    } catch (ApiException $refused) {
        expect($refused->getMessage())->toStartWith('Refusing to replay request body across HTTPS->HTTP redirect');
    }
    expect(count($bodyLog))->toBe(1);
});

test('a default Content-Type header in any letter case is not sent when the request has no body', function (): void {
    $headers = [];
    $mock = new MockHttpClient(
        function (string $method, string $url, array $options) use (&$headers): MockResponse {
            $headers = $options['normalized_headers'] ?? [];
            return new MockResponse('{}', ['http_code' => 200]);
        }
    );
    $transport = TransportOptions::builder()->defaultHeader('content-type', 'application/json')->build();
    $client = new StubbedDefaultApiClient($mock, $transport);

    $client->sendRequest('GET', 'http://example.com/r', [], null);

    expect($headers)->not->toBeEmpty();
    expect(array_key_exists('content-type', $headers))->toBeFalse();
});

test('an operation with a form urlencoded body sends the form urlencoded Content-Type', function (): void {
    $headers = [];
    $mock = new MockHttpClient(
        function (string $method, string $url, array $options) use (&$headers): MockResponse {
            $headers = $options['normalized_headers'] ?? [];
            return new MockResponse('{}', ['http_code' => 200]);
        }
    );
    $client = new StubbedDefaultApiClient($mock);

    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    $client->sendRequest('POST', 'http://example.com/form', ['Content-Type' => 'application/x-www-form-urlencoded'], 'a=1');

    [, $value] = explode(': ', $headers['content-type'][0], 2);
    expect($value)->toBe('application/x-www-form-urlencoded');
});

test('content placed in a header is sent exactly as serialised with no percent encoding applied', function (): void {
    $headers = [];
    $mock = new MockHttpClient(
        function (string $method, string $url, array $options) use (&$headers): MockResponse {
            $headers = $options['normalized_headers'] ?? [];
            return new MockResponse('{}', ['http_code' => 200]);
        }
    );
    $client = new StubbedDefaultApiClient($mock);

    $client->sendRequest('GET', 'http://example.com/r', ['X-Raw' => 'a%20b c/d'], null);

    [, $value] = explode(': ', $headers['x-raw'][0], 2);
    expect($value)->toBe('a%20b c/d');
});

/* phpcs:ignore Generic.Files.LineLength.TooLong */
test('removing a header matches its name in any letter case so every spelling of it is removed', function (string $name): void {
    $followup = [];
    $mock = new MockHttpClient(
        function (string $method, string $url, array $options) use (&$followup): MockResponse {
            if (str_starts_with($url, 'https://other.example.com')) {
                $followup = $options['normalized_headers'] ?? [];
                return new MockResponse('ok', ['http_code' => 200]);
            }
            return new MockResponse('', [
                'http_code' => 302,
                'response_headers' => ['Location' => 'https://other.example.com/landing'],
            ]);
        }
    );
    $client = new StubbedDefaultApiClient($mock, TransportOptions::builder()->followRedirects(true)->build());

    $client->sendRequest('GET', 'https://api.example.com/start', [$name => 'Bearer secret-token'], null);

    expect($followup)->not->toBeEmpty();
    expect(array_key_exists('authorization', $followup))->toBeFalse();
})->with(['Authorization', 'authorization', 'AUTHORIZATION']);

test('closing a client whose credentials hold nothing that needs releasing succeeds', function (): void {
    $client = new DefaultApiClient();

    expect(function () use ($client): void {
        $client->close();
    })->not->toThrow(\Exception::class);
});

test('a per call timeout longer than the client timeout lets a slow response complete', function (): void {
    $timeouts = [];
    $mock = new MockHttpClient(
        function (string $method, string $url, array $options) use (&$timeouts): MockResponse {
            $timeouts[] = $options['timeout'] ?? null;
            return new MockResponse('{}', ['http_code' => 200]);
        }
    );
    $client = new StubbedDefaultApiClient($mock, TransportOptions::builder()->timeout(50)->maxRetries(0)->build());

    $response = $client->sendWithRetries('GET', 'http://example.com/slow', static fn (): array => [], null, 2000, 0);

    expect($response->statusCode)->toBe(200);
    expect($timeouts)->toHaveCount(1);
    expect($timeouts[0])->toBeGreaterThan(1.0);
    expect($timeouts[0])->toBeLessThanOrEqual(2.0);
});

test('a 300 or 305 response is returned unchanged even with a location header', function (int $status): void {
    $redirect = new MockResponse('', [
        'http_code' => $status,
        'response_headers' => ['Location' => 'https://api.example.com/next'],
    ]);
    $hits = 0;
    $http = new MockHttpClient(static function () use (&$hits, $redirect): MockResponse {
        $hits++;

        return $redirect;
    });
    $client = new StubbedDefaultApiClient($http, TransportOptions::builder()->followRedirects(true)->build());

    $response = $client->sendRequest('GET', 'https://api.example.com/start', [], null);

    expect($hits)->toBe(1);
    expect($response->statusCode)->toBe($status);
})->with([
    '300' => [300],
    '305' => [305],
]);

/**
 * A PSR-18 transport that answers one canned 200 response.
 *
 * @param array<string, string> $headers
 */
function inlinePsr18Client(string $body, array $headers): \PetstoreClient\Psr18ApiClient
{
    $factory = new \Nyholm\Psr7\Factory\Psr17Factory();
    $response = $factory->createResponse(200)->withBody($factory->createStream($body));
    foreach ($headers as $name => $value) {
        $response = $response->withHeader($name, $value);
    }

    return new \PetstoreClient\Psr18ApiClient(new StubPsr18Client($response), $factory, $factory);
}

/** Opens a stream on a path of a raw test server with the default transport options. */
function rawStreamOf(RawServer $server, string $path): ByteStream
{
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    return (new DefaultApiClient(TransportOptions::builder()->build()))->sendStreaming('GET', $server->url($path), [], null);
}

test('a binary stream call delivers the bytes in order and returns before the body has ended', function (): void {
    $server = RawServer::serve(<<<'PHP'
        reply($socket, 200, 'Content-Type: application/octet-stream', 'Transfer-Encoding: chunked');
        chunk($socket, 'first-');
        awaitRelease();
        chunk($socket, 'second');
        endChunks($socket);
        PHP);

    $stream = rawStreamOf($server, '/items/blob');

    expect($stream->statusCode)->toBe(200);
    expect($stream->read(6))->toBe('first-');
    $server->release();
    expect($stream->readAll())->toBe('second');

    $psr = inlinePsr18Client('payload', ['X-Mixed-Case' => 'kept'])
        ->sendStreaming('GET', 'http://example.com/items/blob', [], null);
    expect($psr->headers->lines())->toHaveKey('x-mixed-case');
    expect($psr->read(3))->toBe('pay');
    expect($psr->readAll())->toBe('load');
});

test('the call timeout bounds only the wait for the response headers not the body', function (): void {
    $server = RawServer::serve(<<<'PHP'
        reply($socket, 200, 'Transfer-Encoding: chunked');
        chunk($socket, 'ab');
        usleep(1_200_000);
        chunk($socket, 'cd');
        endChunks($socket);
        PHP);
    $client = new DefaultApiClient(TransportOptions::builder()->timeout(400)->maxRetries(0)->idleTimeout(0)->build());

    $stream = $client->sendStreaming('GET', $server->url('/items/blob'), [], null);

    expect($stream->readAll())->toBe('abcd');
});

test('the idle timeout raises a network timeout error when the server stalls mid body', function (): void {
    $server = RawServer::serve(<<<'PHP'
        reply($socket, 200, 'Transfer-Encoding: chunked');
        chunk($socket, 'ab');
        awaitRelease();
        PHP);
    $client = new DefaultApiClient(TransportOptions::builder()->idleTimeout(300)->build());
    $stream = $client->sendStreaming('GET', $server->url('/items/blob'), [], null);
    expect($stream->read(2))->toBe('ab');

    $started = microtime(true);
    try {
        $stream->read(1);
        test()->fail('Expected the stalled body to raise');
    } catch (NetworkTimeoutException $e) {
        expect($e->getMessage())->toBe('The response body was silent for 300 ms');
        expect($e->getStatusCode())->toBe(0);
    }

    expect(microtime(true) - $started)->toBeLessThan(5.0);
    expect($server->hits())->toBe(1);
});

test('a connection reset in the middle of the body raises a network error and is not retried', function (): void {
    $server = RawServer::serve(<<<'PHP'
        reply($socket, 200, 'Transfer-Encoding: chunked');
        chunk($socket, 'ab');
        usleep(100_000);
        PHP);
    $stream = rawStreamOf($server, '/items/blob');

    expect(fn (): string => $stream->readAll())->toThrow(NetworkException::class);
    expect($server->hits())->toBe(1);
});

test('a body shorter than its Content-Length raises a network error never a silent short success', function (): void {
    $server = RawServer::serve(<<<'PHP'
        reply($socket, 200, 'Content-Length: 10');
        fwrite($socket, 'abcd');
        PHP);
    $stream = rawStreamOf($server, '/items/blob');

    expect(fn (): string => $stream->readAll())->toThrow(NetworkException::class);

    $psr = inlinePsr18Client('abcd', ['Content-Length' => '10'])
        ->sendStreaming('GET', 'http://example.com/items/blob', [], null);
    expect(fn (): string => $psr->readAll())->toThrow(StreamException::class);
});

test('a body that ends early after the headers raises a network error, buffered or streamed', function (): void {
    $server = RawServer::serve(<<<'PHP'
        reply($socket, 200, 'Content-Length: 50');
        fwrite($socket, 'short');
        PHP);

    expect(fn (): mixed => (new DefaultApiClient())->sendRequest('GET', $server->url('/short'), [], null))
        ->toThrow(NetworkException::class);

    $stream = rawStreamOf($server, '/short');
    expect($stream->read(100))->toBe('short');
    expect(fn (): string => $stream->readAll())->toThrow(NetworkException::class);
});

test('a body that passes the response size limit stops being read and raises the too large error', function (): void {
    $server = RawServer::serve(<<<'PHP'
        reply($socket, 200, 'Content-Type: application/octet-stream', 'Content-Length: 1000000000');
        @fwrite($socket, str_repeat('x', 100));
        holdUntilGone($socket);
        gone();
        PHP);
    $client = new DefaultApiClient(TransportOptions::builder()->maxResponseBytes(50)->maxRetries(0)->build());

    expect(fn (): mixed => $client->sendRequest('GET', $server->url('/big'), [], null))
        ->toThrow(ResponseTooLargeException::class);
    expect($server->awaitClientGone())->toBeTrue();
});

test('a streaming call retries a 503 before the headers and then streams the retried response', function (): void {
    $server = RawServer::serve(<<<'PHP'
        if ($hit === 1) {
            reply($socket, 503, 'Retry-After: 0', 'Content-Length: 4');
            fwrite($socket, 'nope');
            return;
        }
        reply($socket, 200, 'Content-Length: 5');
        fwrite($socket, 'hello');
        PHP);

    $stream = rawStreamOf($server, '/items/blob');

    expect($stream->statusCode)->toBe(200);
    expect($stream->readAll())->toBe('hello');
    expect($server->hits())->toBe(2);
});

test('a streaming call never retries after the first body byte was delivered', function (): void {
    $server = RawServer::serve(<<<'PHP'
        reply($socket, 200, 'Transfer-Encoding: chunked');
        chunk($socket, 'part');
        usleep(100_000);
        PHP);
    $stream = rawStreamOf($server, '/items/blob');
    expect($stream->read(4))->toBe('part');

    expect(fn (): string => $stream->readAll())->toThrow(NetworkException::class);

    usleep(300_000);
    expect($server->hits())->toBe(1);
});

test('a streaming call follows a redirect before the body and strips credentials across origins', function (): void {
    $target = RawServer::serve(<<<'PHP'
        reply($socket, 200, 'Content-Length: 6');
        fwrite($socket, 'landed');
        PHP);
    $origin = RawServer::serve(str_replace('TARGET', $target->url('/items/final'), <<<'PHP'
        reply($socket, 302, 'Location: TARGET', 'Content-Length: 0');
        PHP));
    $client = new DefaultApiClient(TransportOptions::builder()->build());

    $stream = $client->sendStreaming(
        'GET',
        $origin->url('/items/blob'),
        ['Authorization' => 'Bearer secret-token', 'Cookie' => 'session=abc', 'X-Trace' => 'kept'],
        null
    );

    expect($stream->readAll())->toBe('landed');
    $sentToOrigin = strtolower($origin->heads()[0]);
    $sentToTarget = strtolower($target->heads()[0]);
    expect($sentToOrigin)->toContain('authorization: bearer secret-token');
    expect($sentToTarget)->not->toContain('authorization');
    expect($sentToTarget)->not->toContain('cookie');
    expect($sentToTarget)->toContain('x-trace: kept');
});

test('closing a stream twice is safe and aborts the connection', function (): void {
    $server = RawServer::serve(<<<'PHP'
        reply($socket, 200, 'Transfer-Encoding: chunked');
        while (chunk($socket, str_repeat('x', 4096))) {
            usleep(5_000);
        }
        gone();
        PHP);
    $stream = rawStreamOf($server, '/items/blob');
    expect(strlen($stream->read(4)))->toBe(4);

    $stream->close();
    $stream->close();

    expect($server->awaitClientGone())->toBeTrue();
    expect(fn (): string => $stream->read(1))->toThrow(\RuntimeException::class, 'The byte stream is closed');
});

test('the string form of a stream hides credentials the query and the data', function (): void {
    $server = RawServer::serve(<<<'PHP'
        reply($socket, 200, 'Content-Length: 7', 'Set-Cookie: sid=secret-cookie');
        fwrite($socket, 'payload');
        PHP);
    $client = new DefaultApiClient(TransportOptions::builder()->build());
    $stream = $client->sendStreaming(
        'GET',
        $server->url('/items/blob?token=secret-query'),
        ['Authorization' => 'Bearer secret-token'],
        null
    );
    expect($stream->read(7))->toBe('payload');

    $shown = (string) $stream;

    expect($shown)->toBe('ByteStream{statusCode=200, bytesDelivered=7}');
    foreach (['secret', 'payload', 'token', 'items'] as $hidden) {
        expect($shown)->not->toContain($hidden);
    }
});

test('closing a live endless stream returns promptly without waiting for the server to finish', function (): void {
    $server = RawServer::serve(<<<'PHP'
        reply($socket, 200, 'Transfer-Encoding: chunked');
        chunk($socket, 'tick');
        awaitRelease();
        PHP);
    $stream = rawStreamOf($server, '/items/events');
    expect($stream->read(4))->toBe('tick');

    $started = microtime(true);
    $stream->close();

    expect(microtime(true) - $started)->toBeLessThan(2.0);
});

/* phpcs:ignore Generic.Files.LineLength.TooLong */
test('a reset or truncation after the headers raises a stream error which is a network error', function (string $script): void {
    $server = RawServer::serve($script);
    $stream = rawStreamOf($server, '/items/blob');

    try {
        $stream->readAll();
        test()->fail('Expected the body to fail');
    } catch (StreamException $failure) {
        expect($failure)->toBeInstanceOf(NetworkException::class);
        expect($failure->getStatusCode())->toBe(0);
    }
})->with([
    'dropped in the middle of a chunked body' => [<<<'PHP'
        reply($socket, 200, 'Transfer-Encoding: chunked');
        chunk($socket, 'ab');
        usleep(100_000);
        PHP],
    'ended before the content length' => [<<<'PHP'
        reply($socket, 200, 'Content-Length: 10');
        fwrite($socket, 'abcd');
        PHP],
]);

test('stopping a stream early without reading it to the end releases the connection', function (): void {
    $server = RawServer::serve(<<<'PHP'
        reply($socket, 200, 'Transfer-Encoding: chunked');
        while (chunk($socket, str_repeat('x', 4096))) {
            usleep(5_000);
        }
        gone();
        PHP);
    $stream = rawStreamOf($server, '/items/events');
    expect(strlen($stream->read(10)))->toBe(10);

    unset($stream);

    expect($server->awaitClientGone())->toBeTrue();
});

test('the read all helper of a byte stream returns every byte in order and closes the stream', function (): void {
    $server = RawServer::serve(<<<'PHP'
        $payload = '';
        for ($i = 0; $i < 100000; $i++) {
            $payload .= chr(($i * 31) % 256);
        }
        reply($socket, 200, 'Content-Length: 100000');
        fwrite($socket, $payload);
        PHP);
    $expected = '';
    for ($i = 0; $i < 100000; $i++) {
        $expected .= chr(($i * 31) % 256);
    }
    $stream = rawStreamOf($server, '/items/blob');

    expect($stream->readAll())->toBe($expected);

    expect((string) $stream)->toBe('ByteStream{statusCode=200, bytesDelivered=100000}');
    expect($stream->isReadable())->toBeFalse();
    expect(fn (): string => $stream->read(1))->toThrow(\RuntimeException::class);
});

/**
 * What an operation does for an event stream: one request per connection, over the transport.
 *
 * @return \Closure(string): ByteStream
 */
function rawEventOpener(RawServer $server, TransportOptions $options): \Closure
{
    $client = new DefaultApiClient($options);

    return static function (string $lastEventId) use ($client, $server): ByteStream {
        $headers = $lastEventId === '' ? [] : ['Last-Event-ID' => $lastEventId];

        return $client->sendStreaming('GET', $server->url('/items/events'), $headers, null, null, 0);
    };
}

test('a gzip encoded stream is decoded incrementally so the first item arrives early', function (): void {
    $server = RawServer::serve(<<<'PHP'
        $gzip = deflate_init(ZLIB_ENCODING_GZIP);
        reply($socket, 200, 'Content-Encoding: gzip', 'Transfer-Encoding: chunked');
        chunk($socket, deflate_add($gzip, "first\n", ZLIB_SYNC_FLUSH));
        awaitRelease();
        chunk($socket, deflate_add($gzip, "second\n", ZLIB_FINISH));
        endChunks($socket);
        PHP);
    $items = EventStream::jsonLines(rawStreamOf($server, '/items/export'), null, 1024, 'GET', '/items/export');

    expect($items->current())->toBe('first');

    $server->release();
    $items->next();
    expect($items->current())->toBe('second');
    $items->next();
    expect($items->valid())->toBeFalse();
});

test('a corrupt compressed error response keeps its status', function (): void {
    $mock = new MockHttpClient(new MockResponse('not-actually-gzip', [
        'http_code' => 502,
        'response_headers' => ['Content-Type' => 'application/json', 'Content-Encoding' => 'gzip'],
    ]));
    $client = new StubbedDefaultApiClient($mock, TransportOptions::builder()->maxRetries(0)->build());

    $caught = null;
    try {
        $client->sendRequest('GET', 'http://localhost/gz', [], null);
    } catch (ApiException $e) {
        $caught = $e;
    }

    expect($caught instanceof \PetstoreClient\Errors\ApiException ? $caught::class : null)->toBe(ApiException::class);
    expect($caught?->getStatusCode())->toBe(502);
    expect($mock->getRequestsCount())->toBe(1);
});

test('a corrupt compressed stream raises an API error with its status and no retry', function (): void {
    $server = RawServer::serve(<<<'PHP'
        reply($socket, 200, 'Content-Encoding: gzip', 'Content-Length: 8');
        fwrite($socket, 'notgzip!');
        PHP);
    $items = EventStream::jsonLines(rawStreamOf($server, '/items/export'), null, 1024, 'GET', '/items/export');

    try {
        $items->current();
        test()->fail('Expected the corrupt body to raise');
    } catch (ApiException $failure) {
        expect($failure)->not->toBeInstanceOf(NetworkException::class);
        expect($failure->getStatusCode())->toBe(200);
        expect($failure->getPrevious())->not->toBeNull();
    }

    expect($server->hits())->toBe(1);
});

test('an SSE stream reconnects after the connection drops and sends the last event id', function (): void {
    $server = RawServer::serve(<<<'PHP'
        if ($hit >= 3) {
            reply($socket, 204, 'Content-Length: 0');
            return;
        }
        reply($socket, 200, 'Content-Type: text/event-stream', 'Transfer-Encoding: chunked');
        chunk($socket, $hit === 1 ? "id: 1\ndata: a\n\nid: 2\ndata: b\n\n" : "id: 3\ndata: c\n\n");
        endChunks($socket);
        PHP);
    $stream = SseStream::open(
        rawEventOpener($server, TransportOptions::builder()->build()),
        null,
        null,
        new StreamOptions(reconnectDelay: 1),
        false,
        'GET',
        '/items/events'
    );

    $data = [];
    foreach ($stream as $event) {
        $data[] = $event->data;
    }

    expect($data)->toBe(['a', 'b', 'c']);
    $heads = array_map(strtolower(...), $server->heads());
    expect($heads[0])->not->toContain('last-event-id');
    expect($heads[1])->toContain('last-event-id: 2');
    expect($heads[2])->toContain('last-event-id: 3');
});

test('an idle timeout on an SSE stream counts as a lost connection and reconnects', function (): void {
    $server = RawServer::serve(<<<'PHP'
        reply($socket, 200, 'Content-Type: text/event-stream', 'Transfer-Encoding: chunked');
        if ($hit === 1) {
            chunk($socket, "id: 1\ndata: a\n\n");
            holdUntilGone($socket);
            return;
        }
        chunk($socket, "id: 2\ndata: b\n\n");
        endChunks($socket);
        PHP);
    $stream = SseStream::open(
        rawEventOpener($server, TransportOptions::builder()->idleTimeout(300)->build()),
        null,
        null,
        new StreamOptions(maxReconnects: 1, reconnectDelay: 1),
        false,
        'GET',
        '/items/events'
    );
    $events = $stream->getIterator();

    expect($events->current()->data)->toBe('a');
    $events->next();
    expect($events->current()->data)->toBe('b');
    expect(strtolower($server->heads()[1]))->toContain('last-event-id: 1');
});

test('an SSE comment line such as a heartbeat is skipped but counts as idle timeout activity', function (): void {
    $server = RawServer::serve(<<<'PHP'
        reply($socket, 200, 'Content-Type: text/event-stream', 'Transfer-Encoding: chunked');
        for ($beat = 0; $beat < 8; $beat++) {
            chunk($socket, ": heartbeat\n\n");
            usleep(100_000);
        }
        chunk($socket, "data: late\n\n");
        endChunks($socket);
        PHP);
    $stream = SseStream::open(
        rawEventOpener($server, TransportOptions::builder()->idleTimeout(400)->build()),
        null,
        null,
        new StreamOptions(maxReconnects: 0, reconnectDelay: 1),
        false,
        'GET',
        '/items/events'
    );

    expect($stream->getIterator()->current()->data)->toBe('late');
    expect($server->hits())->toBe(1);
});

/**
 * Both bundled transports, each on the default options with no waiting between retries.
 *
 * @return array<string, \PetstoreClient\AbstractApiClient>
 */
function uploadTransports(): array
{
    $factory = new \Nyholm\Psr7\Factory\Psr17Factory();
    $options = TransportOptions::builder()->maxRedirects(5)->build();

    return [
        'symfony' => new DefaultApiClient($options),
        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        'psr18' => new \PetstoreClient\Psr18ApiClient(new \Symfony\Component\HttpClient\Psr18Client(\Symfony\Component\HttpClient\HttpClient::create(['max_redirects' => 0])), $factory, $factory, $options),
    ];
}

/**
 * A stream resource over the given bytes, read from the start.
 *
 * @return resource
 */
function streamOver(string $bytes)
{
    $stream = fopen('php://temp', 'w+');
    expect($stream)->toBeResource();
    assert(is_resource($stream));
    fwrite($stream, $bytes);
    rewind($stream);

    return $stream;
}

/** The sentence a server head holds in lower case, for matching the headers that were sent. */
function sentHead(RawServer $server, int $hit = 0): string
{
    return strtolower($server->heads()[$hit]);
}

test('a streamed upload of unknown length is sent chunked and arrives intact', function (): void {
    $payload = random_bytes(200_000);
    foreach (uploadTransports() as $client) {
        $server = RawServer::serve(<<<'PHP'
            recordBody($socket, $head, $hit);
            reply($socket, 204, 'Content-Length: 0');
            PHP);

        $response = $client->sendRequest(
            'PUT',
            $server->url('/items/blob'),
            ['Content-Type' => 'application/octet-stream'],
            BodySource::fromFactory(static fn () => streamOver($payload))
        );

        expect($response->statusCode)->toBe(204);
        expect(sentHead($server))->toContain('transfer-encoding: chunked');
        expect(sentHead($server))->not->toContain('content-length');
        expect($server->body())->toBe($payload);
    }
});

test('a streamed upload with a known length sends Content-Length', function (): void {
    $payload = implode('', array_map(static fn (int $i): string => chr(($i * 13) % 256), range(0, 99_999)));
    $path = (string) tempnam(sys_get_temp_dir(), 'upload');
    file_put_contents($path, $payload);
    $sources = [
        'bytes' => static fn (): BodySource => BodySource::of($payload),
        'file' => static fn (): BodySource => BodySource::ofFile($path),
        'single use' => static fn (): BodySource => BodySource::once(streamOver($payload), strlen($payload)),
        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        'factory' => static fn (): BodySource => BodySource::fromFactory(static fn () => streamOver($payload), strlen($payload)),
    ];
    foreach (uploadTransports() as $client) {
        foreach ($sources as $kind => $make) {
            $source = $make();
            $server = RawServer::serve(<<<'PHP'
                recordBody($socket, $head, $hit);
                reply($socket, 200, 'Content-Length: 0');
                PHP);

            /* phpcs:ignore Generic.Files.LineLength.TooLong */
            $response = $client->sendRequest('PUT', $server->url('/items/blob'), ['Content-Type' => 'application/octet-stream'], $source);

            expect($response->statusCode)->toBe(200);
            expect(sentHead($server))->toContain('content-length: ' . strlen($payload));
            expect(sentHead($server))->not->toContain('transfer-encoding');
            expect($server->body())->toBe($payload);
            expect((string) $source)->toBe('BodySource[' . $kind . ', ' . strlen($payload) . ' bytes]');
        }
    }
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect((string) BodySource::fromFactory(static fn () => streamOver($payload)))->toBe('BodySource[factory, length unknown]');
    unlink($path);
});

test('a request without a body carries no content length unless its method is POST PUT or PATCH', function (): void {
    $sent = static function (string $method): string {
        $server = RawServer::serve(<<<'PHP'
            reply($socket, 204, 'Content-Length: 0');
            PHP);
        (new DefaultApiClient())->sendRequest($method, $server->url('/items'), [], null);

        return sentHead($server);
    };

    foreach (['GET', 'DELETE', 'OPTIONS'] as $method) {
        expect($sent($method))->not->toContain('content-length');
    }
    expect($sent('POST'))->toContain('content-length: 0');
});

/**
 * A PSR-7 stream over bytes that counts how often it is closed.
 *
 * @param int $closes receives the number of close() calls
 */
function closeCountingStream(string $bytes, int &$closes): \Psr\Http\Message\StreamInterface
{
    $inner = (new \Nyholm\Psr7\Factory\Psr17Factory())->createStream($bytes);

    return new class ($inner, $closes) implements \Psr\Http\Message\StreamInterface {
        public function __construct(private readonly \Psr\Http\Message\StreamInterface $inner, private int &$closes)
        {
        }

        public function __toString(): string
        {
            return (string) $this->inner;
        }

        public function close(): void
        {
            $this->closes++;
        }

        public function detach()
        {
            return $this->inner->detach();
        }

        public function getSize(): ?int
        {
            return $this->inner->getSize();
        }

        public function tell(): int
        {
            return $this->inner->tell();
        }

        public function eof(): bool
        {
            return $this->inner->eof();
        }

        public function isSeekable(): bool
        {
            return $this->inner->isSeekable();
        }

        public function seek(int $offset, int $whence = SEEK_SET): void
        {
            $this->inner->seek($offset, $whence);
        }

        public function rewind(): void
        {
            $this->inner->rewind();
        }

        public function isWritable(): bool
        {
            return false;
        }

        public function write(string $string): int
        {
            return $this->inner->write($string);
        }

        public function isReadable(): bool
        {
            return $this->inner->isReadable();
        }

        public function read(int $length): string
        {
            return $this->inner->read($length);
        }

        public function getContents(): string
        {
            return $this->inner->getContents();
        }

        public function getMetadata(?string $key = null)
        {
            return $this->inner->getMetadata($key);
        }
    };
}

test('a caller supplied upload stream is never closed by the SDK', function (): void {
    $payload = implode('', array_map(static fn (int $i): string => chr(($i * 13) % 256), range(0, 4_999)));
    $script = <<<'PHP'
        recordBody($socket, $head, $hit);
        if ($hit === 2) {
            reply($socket, 503, 'Retry-After: 0', 'Content-Length: 0');
            return;
        }
        reply($socket, 204, 'Content-Length: 0');
        PHP;
    foreach (uploadTransports() as $client) {
        $server = RawServer::serve($script);
        $resource = streamOver($payload);
        $closes = 0;
        $psr = closeCountingStream($payload, $closes);

        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        $accepted = $client->sendRequest('PUT', $server->url('/items/blob'), [], BodySource::once($resource, strlen($payload)));
        expect($accepted->statusCode)->toBe(204);
        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        $refused = $client->sendRequest('PUT', $server->url('/items/blob'), [], BodySource::once($psr, strlen($payload)));
        expect($refused->statusCode)->toBe(503);

        expect(is_resource($resource))->toBeTrue();
        expect($closes)->toBe(0);
        expect($server->body(1))->toBe($payload);
        expect($server->body(2))->toBe($payload);
    }

    $opened = [];
    $factory = static function () use (&$opened, $payload) {
        $stream = streamOver($payload);
        $opened[] = $stream;

        return $stream;
    };
    $server = RawServer::serve(<<<'PHP'
        recordBody($socket, $head, $hit);
        reply($socket, 204, 'Content-Length: 0');
        PHP);
    (new DefaultApiClient(TransportOptions::builder()->build()))
        ->sendRequest('PUT', $server->url('/items/blob'), [], BodySource::fromFactory($factory, strlen($payload)));
    expect($opened)->toHaveCount(1);
    expect(is_resource($opened[0]))->toBeFalse();
});

test('a replayable upload is rewound and retried after a 503 and a single use upload is not', function (): void {
    $payload = random_bytes(70_000);
    $script = <<<'PHP'
        recordBody($socket, $head, $hit);
        if ($hit === 1) {
            reply($socket, 503, 'Retry-After: 0', 'Content-Length: 0');
            return;
        }
        reply($socket, 204, 'Content-Length: 0');
        PHP;
    foreach (uploadTransports() as $client) {
        $server = RawServer::serve($script);
        $opens = 0;
        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        $retried = $client->sendWithRetries('PUT', $server->url('/items/blob'), static fn (): array => [], BodySource::fromFactory(static function () use (&$opens, $payload) {
            $opens++;

            return streamOver($payload);
        }, strlen($payload)), null, 2);
        expect($retried->statusCode)->toBe(204);
        expect($server->hits())->toBe(2);
        expect($opens)->toBe(2);
        expect($server->body(1))->toBe($payload);
        expect($server->body(2))->toBe($payload);

        $single = RawServer::serve($script);
        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        $failed = $client->sendWithRetries('PUT', $single->url('/items/blob'), static fn (): array => [], BodySource::once(streamOver($payload), strlen($payload)), null, 2);
        expect($failed->statusCode)->toBe(503);
        expect($single->hits())->toBe(1);
    }

    $dropping = RawServer::serve(<<<'PHP'
        recordBody($socket, $head, $hit);
        if ($hit === 1) {
            return;
        }
        reply($socket, 204, 'Content-Length: 0');
        PHP);
    $client = new DefaultApiClient(TransportOptions::builder()->maxRetries(2)->build());
    $client->sendWithRetries('PUT', $dropping->url('/items/blob'), static fn (): array => [], BodySource::of($payload));
    expect($dropping->hits())->toBe(2);
    expect($dropping->body(2))->toBe($payload);

    $lost = RawServer::serve(<<<'PHP'
        recordBody($socket, $head, $hit);
        PHP);
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect(fn () => $client->sendWithRetries('PUT', $lost->url('/items/blob'), static fn (): array => [], BodySource::once(streamOver($payload), strlen($payload))))
        ->toThrow(NetworkException::class);
    expect($lost->hits())->toBe(1);
});

test('a 307 or 308 with a single use upload is refused without buffering it', function (): void {
    $payload = random_bytes(40_000);
    foreach ([307, 308] as $status) {
        foreach (uploadTransports() as $client) {
            $target = RawServer::serve(<<<'PHP'
                recordBody($socket, $head, $hit);
                reply($socket, 204, 'Content-Length: 0');
                PHP);
            $script = str_replace(['TARGET', 'STATUS'], [$target->url('/items/final'), (string) $status], <<<'PHP'
                recordBody($socket, $head, $hit);
                reply($socket, STATUS, 'Location: TARGET', 'Content-Length: 0');
                PHP);

            $replayed = RawServer::serve($script);
            /* phpcs:ignore Generic.Files.LineLength.TooLong */
            expect($client->sendRequest('PUT', $replayed->url('/items/blob'), [], BodySource::of($payload))->statusCode)->toBe(204);
            expect($target->body())->toBe($payload);

            $refusing = RawServer::serve($script);
            $before = $target->hits();
            $single = streamOver($payload);
            try {
                /* phpcs:ignore Generic.Files.LineLength.TooLong */
                $client->sendRequest('PUT', $refusing->url('/items/blob'), [], BodySource::once($single, strlen($payload)));
                test()->fail('Expected the redirect to be refused');
            } catch (ApiException $refused) {
                expect($refused->getStatusCode())->toBe($status);
                expect($refused->getMessage())->toContain('Refusing to replay a streamed request body');
            }
            expect($target->hits())->toBe($before);
            expect($refusing->hits())->toBe(1);
            /* The single use stream was read once, as it was sent, and is still open. */
            expect(is_resource($single))->toBeTrue();
            expect(ftell($single))->toBe(strlen($payload));
        }
    }
});

test('a bounded read of a streamed response gives a buffered response', function (): void {
    $server = RawServer::serve(<<<'PHP'
        reply($socket, 500, 'Content-Type: text/plain', 'Transfer-Encoding: chunked');
        chunk($socket, '0123456789');
        holdUntilGone($socket);
        PHP);
    $response = (new DefaultApiClient(TransportOptions::builder()->maxRetries(0)->build()))
        ->sendStreaming('GET', $server->url('/document'), [], null);

    $buffered = $response->readBounded(4);

    expect($buffered->statusCode)->toBe(500);
    expect($buffered->body)->toBe('0123');

    $refused = static function (string $contentType, bool &$aborted): ByteStream {
        $pending = ['abc', 'def'];

        return new ByteStream(
            503,
            new ResponseHeaders(['content-type' => $contentType]),
            static function () use (&$pending): ?string {
                return array_shift($pending);
            },
            static function () use (&$aborted): void {
                $aborted = true;
            }
        );
    };
    $aborted = false;

    $text = $refused('text/plain', $aborted)->readBounded(4);

    expect($text)->toBeInstanceOf(\PetstoreClient\ApiHttpResponse::class);
    expect([$text->statusCode, $text->body])->toBe([503, 'abcd']);
    expect($text->headers->getFirstHeader('content-type'))->toBe('text/plain');
    expect($aborted)->toBeTrue();
    $binary = $refused('application/octet-stream', $aborted)->readBounded(4);
    expect($binary->body)->toBe(base64_encode('abcd'));
});

test('a header name that no spec declares is not treated as credential-bearing', function (): void {
    /** @var list<string> $names */
    $names = (new \ReflectionClass(DefaultApiClient::class))->getConstant('SENSITIVE_HEADER_NAMES');

    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    foreach (['content-type', 'accept', 'user-agent', 'x-functions-key', 'x-amz-security-token', 'ocp-apim-subscription-key', 'cf-access-client-secret', 'fastly-key'] as $name) {
        expect($names)->not->toContain($name);
    }
});

test('a leading byte order mark stays in a utf-8 text body', function (): void {
    $server = RawServer::serve(<<<'PHP'
        reply($socket, 200, 'Content-Type: text/plain', 'Transfer-Encoding: chunked');
        chunk($socket, "\xEF\xBB\xBFhi");
        endChunks($socket);
        PHP);

    $response = (new DefaultApiClient(TransportOptions::builder()->maxRetries(0)->build()))
        ->sendRequest('GET', $server->url('/text'), [], null);

    expect($response->body)->toBe("\u{FEFF}hi");
});

test('an explicit utf-16le charset label decodes without sniffing the byte order mark', function (): void {
    $server = RawServer::serve(<<<'PHP'
        reply($socket, 200, 'Content-Type: text/plain; charset=utf-16le', 'Transfer-Encoding: chunked');
        chunk($socket, "A\x00B\x00");
        endChunks($socket);
        PHP);

    $response = (new DefaultApiClient(TransportOptions::builder()->maxRetries(0)->build()))
        ->sendRequest('GET', $server->url('/text'), [], null);

    expect($response->body)->toBe('AB');
});

test('two urls with the same origin are recognised as the same origin', function (): void {
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect(\PetstoreClient\AbstractApiClient::sameOrigin('https://api.example.com/items', 'https://api.example.com:443/other'))->toBeTrue();
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect(\PetstoreClient\AbstractApiClient::sameOrigin('https://api.example.com/items', 'https://other.example.com/items'))->toBeFalse();
});

test('a retry after value that cannot be read is absent', function (): void {
    $now = time();

    expect(AbstractApiClient::retryAfterSeconds('soon', $now))->toBeNull();
    expect(AbstractApiClient::retryAfterSeconds('next Tuesday-ish', $now))->toBeNull();
    expect(AbstractApiClient::retryAfterSeconds(null, $now))->toBeNull();
});

test('a windows-1252 charset label decodes the body with that code page', function (): void {
    $body = "\x80"; // Windows-1252 euro sign
    $mockResponse = new MockResponse($body, [
        'http_code' => 200,
        'response_headers' => ['Content-Type' => 'text/plain; charset=windows-1252'],
    ]);
    $client = new StubbedDefaultApiClient(new MockHttpClient($mockResponse));

    $response = $client->sendRequest('GET', 'http://example.com/cp1252', [], null);

    expect($response->statusCode)->toBe(200);
    expect($response->body)->toBe("\xE2\x82\xAC"); // UTF-8 euro sign
});

test('a CA certificate file that holds only a private key is refused', function (): void {
    $path = tempnam(sys_get_temp_dir(), 'ca-');
    assert(is_string($path));
    /* The marker is built from two parts, because the block is no real key. */
    file_put_contents($path, '-----BEGIN ' . "PRIVATE KEY-----\naGVsbG8=\n-----END " . "PRIVATE KEY-----\n");

    try {
        expect(fn (): mixed => new DefaultApiClient(TransportOptions::builder()->caCertPath($path)->build()))
            ->toThrow(function (\Exception $e) use ($path): void {
                expect($e::class)->toBe(\InvalidArgumentException::class);
                expect($e->getMessage())
                    /* phpcs:ignore Generic.Files.LineLength.TooLong */
                    ->toBe('failed to parse CA certificate from "' . $path . '": no X.509 certificate found in a PEM block');
            });
    } finally {
        unlink($path);
    }
});

test('a configured proxy is used on its default port whatever no_proxy says', function (): void {
    $dialled = new \ReflectionMethod(DefaultApiClient::class, 'proxyAddress');
    $client = new DefaultApiClient();
    foreach (
        [
        'http://proxy.invalid' => ['proxy.invalid:80', 'http://proxy.invalid:80'],
        'https://proxy.invalid' => ['proxy.invalid:443', 'https://proxy.invalid:443'],
        'http://user:pass@proxy.invalid' => ['proxy.invalid:80', 'http://user:pass@proxy.invalid:80'],
        'http://[::1]' => ['[::1]:80', 'http://[::1]:80'],
        'http://proxy.invalid:3128' => ['proxy.invalid:3128', 'http://proxy.invalid:3128'],
        ] as $url => [, $handedOver]
    ) {
        expect($dialled->invoke($client, $url))->toBe($handedOver);
    }

    $target = RawServer::serve("replyJson(\$socket, 200, '{}');");
    $proxy = RawServer::serve("replyJson(\$socket, 200, '{}');");
    $names = ['no_proxy', 'NO_PROXY'];
    $outer = array_map(getenv(...), $names);
    $outerServer = array_intersect_key($_SERVER, array_flip($names));
    try {
        foreach ($names as $name) {
            putenv($name . '=127.0.0.1,localhost');
            $_SERVER[$name] = '127.0.0.1,localhost';
        }
        $client = new DefaultApiClient(TransportOptions::builder()->proxy($proxy->url(''))->maxRetries(0)->build());
        $response = $client->sendRequest('GET', $target->url('/items'), [], null);
    } finally {
        foreach ($names as $index => $name) {
            putenv($outer[$index] === false ? $name : $name . '=' . $outer[$index]);
            unset($_SERVER[$name]);
        }
        $_SERVER = array_merge($_SERVER, $outerServer);
    }

    expect($response->statusCode)->toBe(200);
    expect($proxy->hits())->toBe(1);
    expect($proxy->heads()[0])->toStartWith('GET ' . $target->url('/items') . ' ');
    expect($target->hits())->toBe(0);
});

test('a stalled TLS handshake fails at the call timeout and not earlier', function (): void {
    $server = RawServer::serve('gone();');
    $client = new DefaultApiClient(TransportOptions::builder()->timeout(12000)->maxRetries(0)->build());
    $url = str_replace('http://', 'https://', $server->url('/items'));
    $caught = null;
    $started = microtime(true);

    try {
        $client->sendRequest('GET', $url, [], null);
    } catch (NetworkTimeoutException $e) {
        $caught = $e;
    }
    $elapsed = microtime(true) - $started;

    expect($caught?->getStatusCode())->toBe(0);
    expect($caught?->getMessage())->toBe('Request timed out after 12000 ms');
    expect($elapsed)->toBeGreaterThanOrEqual(12.0)->toBeLessThan(20.0);
    expect($server->awaitClientGone())->toBeTrue();
    expect($server->hits())->toBe(1);
});

test('a streamed compressed body that stops inside its compressed data raises a network error', function (): void {
    $content = str_repeat('first second ', 20);
    $bodies = ['gzip' => (string) gzencode($content), 'deflate' => (string) gzcompress($content)];
    /* br and zstd are decoded only in a buffered call, and only when their extension is loaded. */
    if (function_exists('brotli_compress')) {
        $bodies['br'] = (string) brotli_compress($content);
    }
    if (function_exists('zstd_compress')) {
        $bodies['zstd'] = (string) zstd_compress($content);
    }
    /* phpcs:disable Generic.Files.LineLength.TooLong */
    $answer = <<<'PHP'
        $body = base64_decode('__BODY__');
        reply($socket, 200, 'Content-Type: application/json', 'Content-Encoding: __CODING__', 'Content-Length: ' . strlen($body));
        fwrite($socket, $body);
        PHP;
    /* phpcs:enable Generic.Files.LineLength.TooLong */
    $plain = new DefaultApiClient(TransportOptions::builder()->maxRetries(0)->build());
    $limited = new DefaultApiClient(TransportOptions::builder()->maxRetries(0)->maxResponseBytes(100000)->build());
    foreach ($bodies as $encoding => $whole) {
        $half = intdiv(strlen($whole), 2);
        $cuts = [substr($whole, 0, 1), substr($whole, 0, $half), substr($whole, 0, -1)];
        if ($encoding === 'gzip' || $encoding === 'zstd') {
            /* A second member or frame that stops within its first bytes, or within its data. */
            foreach ([1, 3, $half] as $kept) {
                $cuts[] = $whole . substr($whole, 0, $kept);
            }
        }
        foreach ($cuts as $cut) {
            /* The connection delivers every byte it promised. */
            /* phpcs:ignore Generic.Files.LineLength.TooLong */
            $server = RawServer::serve(str_replace(['__BODY__', '__CODING__'], [base64_encode($cut), $encoding], $answer));
            $refused = static function (\Exception $e): void {
                expect($e)->toBeInstanceOf(NetworkException::class);
                expect($e->getCode())->toBe(0);
            };
            foreach ([$plain, $limited] as $client) {
                /* phpcs:ignore Generic.Files.LineLength.TooLong */
                expect(fn (): mixed => $client->sendRequest('GET', $server->url('/items'), [], null))->toThrow($refused);
            }
            if ($encoding === 'gzip' || $encoding === 'deflate') {
                $stream = $plain->sendStreaming('GET', $server->url('/items'), [], null);
                expect(fn (): string => $stream->readAll())->toThrow($refused);
            }
        }
    }
});

test('a gzip body of several members is decoded to the content of all', function (): void {
    $server = RawServer::serve(<<<'PHP'
        $first = gzencode('first ');
        $second = gzencode('second');
        $pieces = [
            'one' => [$first . $second],
            'between' => [$first, $second],
            'inside' => [$first . substr($second, 0, 1), substr($second, 1)],
        ][queryOf($head)['pieces']];
        reply($socket, 200, 'Content-Type: text/plain', 'Content-Encoding: gzip');
        foreach ($pieces as $piece) {
            fwrite($socket, $piece);
            fflush($socket);
            usleep(50_000);
        }
        PHP);
    $plain = new DefaultApiClient(TransportOptions::builder()->maxRetries(0)->build());
    $limited = new DefaultApiClient(TransportOptions::builder()->maxRetries(0)->maxResponseBytes(1000)->build());
    foreach (['one', 'between', 'inside'] as $pieces) {
        $url = $server->url('/items?pieces=' . $pieces);
        expect($plain->sendRequest('GET', $url, [], null)->body)->toBe('first second', $pieces);
        expect($limited->sendRequest('GET', $url, [], null)->body)->toBe('first second', $pieces);
        expect($plain->sendStreaming('GET', $url, [], null)->readAll())->toBe('first second', $pieces);
    }

    $small = new DefaultApiClient(TransportOptions::builder()->maxRetries(0)->maxResponseBytes(8)->build());
    expect(fn (): mixed => $small->sendRequest('GET', $server->url('/items?pieces=one'), [], null))
        ->toThrow(function (\Exception $e): void {
            assert($e instanceof ResponseTooLargeException);
            expect($e->getStatusCode())->toBe(200);
        });
});
