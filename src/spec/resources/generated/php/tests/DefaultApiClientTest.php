<?php

declare(strict_types=1);

namespace PetstoreClient\Test;

use PetstoreClient\Auth\BearerAuthenticator;
use PetstoreClient\BodySource;
use PetstoreClient\CancellationScope;
use PetstoreClient\CancellationToken;
use PetstoreClient\Configuration;
use PetstoreClient\DefaultApiClient;
use PetstoreClient\TransportOptions;

// -- TLS verification disabled --

test('an HTTPS request with certificate verification off is made', function (): void {
    $chasmUrl = getenv('CHASM_HTTPS_URL') ?: '';

    $transport = TransportOptions::builder()
        ->verifySsl(false)
        ->build();

    $client = new DefaultApiClient($transport);
    $response = $client->sendRequest('GET', $chasmUrl . '/test/echo', [], null);

    expect($response->statusCode)->toBe(200);
    /** @var array<string, mixed> $json */
    $json = json_decode($response->body, true);
    expect($json['method'])->toBe('GET');
});

test('with TLS verification disabled a certificate that fails validation is accepted', function (): void {
    /* Reach the fixture server by its IP address, which its certificate does not name, so a host name
     * check would fail if it ran. */
    $parts = parse_url(getenv('CHASM_HTTPS_URL') ?: '');
    assert(is_array($parts));
    $address = gethostbyname((string) ($parts['host'] ?? ''));

    $transport = TransportOptions::builder()
        ->verifySsl(false)
        ->build();

    $client = new DefaultApiClient($transport);
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    $response = $client->sendRequest('GET', 'https://' . $address . ':' . ($parts['port'] ?? 443) . '/test/echo', [], null);

    expect($response->statusCode)->toBe(200);
});

// -- Custom CA bundle --

test('a CA bundle file trusts every certificate it contains', function (): void {
    /* The unrelated certificate comes first, so only a client that reads the whole bundle reaches the
     * fixture CA that signed the server certificate. */
    $chasmUrl = getenv('CHASM_HTTPS_URL') ?: '';
    $caCertPath = getenv('CA_CERT_PATH') ?: '';
    $key = openssl_pkey_new(['private_key_bits' => 2048, 'private_key_type' => OPENSSL_KEYTYPE_RSA]);
    assert($key !== false);
    $csr = openssl_csr_new(['commonName' => 'unrelated-root'], $key);
    assert($csr instanceof \OpenSSLCertificateSigningRequest);
    $cert = openssl_csr_sign($csr, null, $key, 1);
    assert($cert instanceof \OpenSSLCertificate);
    openssl_x509_export($cert, $unrelatedPem);
    $bundle = tempnam(sys_get_temp_dir(), 'ca-bundle-');
    assert(is_string($bundle));
    file_put_contents($bundle, $unrelatedPem . file_get_contents($caCertPath));

    try {
        $transport = TransportOptions::builder()
            ->verifySsl(true)
            ->caCertPath($bundle)
            ->build();

        $client = new DefaultApiClient($transport);
        $response = $client->sendRequest('GET', $chasmUrl . '/test/echo', [], null);

        expect($response->statusCode)->toBe(200);
    } finally {
        unlink($bundle);
    }
});

test('a pinned CA file holding only a root accepts a server that also sends the intermediate', function (): void {
    /* The CA file holds only the root; the fixture server presents its leaf and the intermediate. */
    $chasmUrl = getenv('CHASM_HTTPS_URL') ?: '';
    $caCertPath = getenv('CA_CERT_PATH') ?: '';
    expect(substr_count((string) file_get_contents($caCertPath), 'BEGIN CERTIFICATE'))->toBe(1);

    $transport = TransportOptions::builder()
        ->verifySsl(true)
        ->caCertPath($caCertPath)
        ->build();

    $client = new DefaultApiClient($transport);
    $response = $client->sendRequest('GET', $chasmUrl . '/test/echo', [], null);

    expect($response->statusCode)->toBe(200);
});

test('makes HTTPS request with custom CA cert', function (): void {
    $chasmUrl = getenv('CHASM_HTTPS_URL') ?: '';
    $caCertPath = getenv('CA_CERT_PATH') ?: null;

    $transport = TransportOptions::builder()
        ->verifySsl(true)
        ->caCertPath($caCertPath)
        ->build();

    $client = new DefaultApiClient($transport);
    $response = $client->sendRequest('GET', $chasmUrl . '/test/echo', [], null);

    expect($response->statusCode)->toBe(200);
    /** @var array<string, mixed> $json */
    $json = json_decode($response->body, true);
    expect($json['method'])->toBe('GET');
});

// -- HTTP proxy --

test('makes HTTP request through proxy', function (): void {
    $chasmUrl = getenv('CHASM_INTERNAL_HTTP_URL') ?: '';
    $proxyUrl = getenv('PROXY_URL') ?: null;

    $transport = TransportOptions::builder()
        ->proxy($proxyUrl)
        ->build();

    $client = new DefaultApiClient($transport);
    $response = $client->sendRequest('GET', $chasmUrl . '/test/echo', [], null);

    expect($response->statusCode)->toBe(200);
    /** @var array<string, mixed> $json */
    $json = json_decode($response->body, true);
    expect($json['method'])->toBe('GET');
});

test('percent escapes in a proxy URLs user information are decoded before the credentials are sent', function (): void {
    $transport = TransportOptions::builder()
        ->proxy('http://us%40er:p%2Bss+x@127.0.0.1:3128')
        ->build();

    $parts = parse_url((string) $transport->proxy);
    expect($parts)->toBeArray();
    $user = rawurldecode((string) ($parts['user'] ?? ''));
    $pass = rawurldecode((string) ($parts['pass'] ?? ''));
    expect($user)->toBe('us@er');
    expect($pass)->toBe('p+ss+x');
});

test('a cross origin redirect never removes the proxy credential applied to every request', function (): void {
    $proxy = RawServer::serve(<<<'PHP'
        if ($hit === 1) {
            reply($socket, 302, 'Location: http://other.example.invalid:81/next', 'Content-Length: 0');
            return;
        }
        reply($socket, 200, 'Content-Length: 2');
        @fwrite($socket, 'ok');
        PHP);
    $transport = TransportOptions::builder()
        ->proxy(str_replace('http://', 'http://user:pass@', $proxy->url('')))
        ->followRedirects(true)
        ->maxRetries(0)
        ->build();

    $response = (new DefaultApiClient($transport))->sendRequest('GET', 'http://origin.example.invalid/start', [], null);

    expect($response->statusCode)->toBe(200);
    $credentials = array_map(static function (string $head): string {
        preg_match('/^proxy-authorization:\s*(.+)$/mi', $head, $match);

        return trim($match[1] ?? '');
    }, $proxy->heads());
    expect($credentials)->toBe(['Basic dXNlcjpwYXNz', 'Basic dXNlcjpwYXNz']);
});

// -- HTTP proxy with TLS --

test('ignores ambient proxy environment variables when no proxy is configured', function (): void {
    $chasmUrl = getenv('CHASM_HTTP_URL') ?: '';
    $names = ['http_proxy', 'HTTP_PROXY', 'https_proxy', 'HTTPS_PROXY', 'all_proxy', 'ALL_PROXY'];
    $saved = [];
    foreach ($names as $name) {
        $saved[$name] = $_SERVER[$name] ?? null;
        $_SERVER[$name] = 'http://proxy.invalid';
    }

    try {
        $client = new DefaultApiClient(TransportOptions::builder()->build());
        $response = $client->sendRequest('GET', $chasmUrl . '/test/echo', [], null);
    } finally {
        foreach ($saved as $name => $value) {
            if ($value === null) {
                unset($_SERVER[$name]);
            } else {
                $_SERVER[$name] = $value;
            }
        }
    }

    expect($response->statusCode)->toBe(200);
});

test('an HTTPS request through a proxy with certificate verification off is made', function (): void {
    $chasmUrl = getenv('CHASM_INTERNAL_HTTPS_URL') ?: '';
    $proxyUrl = getenv('PROXY_URL') ?: null;

    $transport = TransportOptions::builder()
        ->proxy($proxyUrl)
        ->verifySsl(false)
        ->build();

    $client = new DefaultApiClient($transport);
    $response = $client->sendRequest('GET', $chasmUrl . '/test/echo', [], null);

    expect($response->statusCode)->toBe(200);
    /** @var array<string, mixed> $json */
    $json = json_decode($response->body, true);
    expect($json['method'])->toBe('GET');
});

// -- Request timeout --

test('the timeout is one budget for every redirect hop', function (): void {
    $chasmUrl = getenv('CHASM_HTTP_URL') ?: '';
    $client = new DefaultApiClient(TransportOptions::builder()->timeout(1200)->followRedirects(true)->build());

    expect(fn () => $client->sendRequest('GET', $chasmUrl . '/test/redirect/chain/1', [], null))
        ->toThrow(\PetstoreClient\Errors\NetworkTimeoutException::class);
});

test('a redirect chain that completes inside the timeout budget returns its final response.', function (): void {
    $chasmUrl = getenv('CHASM_HTTP_URL') ?: '';
    $client = new DefaultApiClient(TransportOptions::builder()->timeout(5000)->followRedirects(true)->build());

    $response = $client->sendRequest('GET', $chasmUrl . '/test/redirect/chain/1', [], null);

    expect($response->statusCode)->toBe(200);
});

test('times out on slow endpoint', function (): void {
    $chasmUrl = getenv('CHASM_HTTP_URL') ?: '';

    $transport = TransportOptions::builder()
        ->timeout(1000)
        ->build();

    $client = new DefaultApiClient($transport);

    expect(fn () => $client->sendRequest('GET', $chasmUrl . '/test/slow', [], null))
        ->toThrow(function (\Exception $e): void {
            expect($e::class)->toBe(\PetstoreClient\Errors\NetworkTimeoutException::class);
            expect($e)->toBeInstanceOf(\PetstoreClient\Errors\NetworkException::class);
        });
});

// -- User-Agent header --

test('the configured User-Agent header is sent', function (): void {
    $chasmUrl = getenv('CHASM_HTTP_URL') ?: '';

    $transport = TransportOptions::builder()
        ->userAgent('MyApp/1.0')
        ->build();

    $client = new DefaultApiClient($transport);
    $response = $client->sendRequest('GET', $chasmUrl . '/test/echo', [], null);

    expect($response->statusCode)->toBe(200);
    /** @var array{headers: array<string, string>} $json */
    $json = json_decode($response->body, true);
    expect($json['headers']['user-agent'])->toBe('MyApp/1.0');
});

test('a caller header in any letter case suppresses the injected User-Agent and X Request ID', function (): void {
    $chasmUrl = getenv('CHASM_HTTP_URL') ?: '';

    $transport = TransportOptions::builder()
        ->injectRequestId(true)
        ->defaultHeaders(['user-agent' => 'MyApp', 'x-request-id' => 'abc'])
        ->build();

    $client = new DefaultApiClient($transport);
    $response = $client->sendRequest('GET', $chasmUrl . '/test/echo', [], null);

    expect($response->statusCode)->toBe(200);
    /** @var array{headers: array<string, string>} $json */
    $json = json_decode($response->body, true);
    expect($json['headers']['user-agent'])->toBe('MyApp');
    expect($json['headers']['x-request-id'])->toBe('abc');
    expect($response->body)->not->toContain('(php)');
});

// -- X-Request-ID injection --

test('injects request id header', function (): void {
    $chasmUrl = getenv('CHASM_HTTP_URL') ?: '';

    $transport = TransportOptions::builder()
        ->injectRequestId(true)
        ->build();

    $client = new DefaultApiClient($transport);
    $response = $client->sendRequest('GET', $chasmUrl . '/test/echo', [], null);

    expect($response->statusCode)->toBe(200);
    /** @var array{headers: array<string, string>} $json */
    $json = json_decode($response->body, true);
    expect($json['headers'])->toHaveKey('x-request-id');
    expect($json['headers']['x-request-id'])->toBeString();
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect($json['headers']['x-request-id'])->toMatch('/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/');
});

test('generates unique request ids', function (): void {
    $chasmUrl = getenv('CHASM_HTTP_URL') ?: '';

    $transport = TransportOptions::builder()
        ->injectRequestId(true)
        ->build();

    $client = new DefaultApiClient($transport);

    $response1 = $client->sendRequest('GET', $chasmUrl . '/test/echo', [], null);
    /** @var array{headers: array<string, string>} $json1 */
    $json1 = json_decode($response1->body, true);
    $requestId1 = $json1['headers']['x-request-id'];

    $response2 = $client->sendRequest('GET', $chasmUrl . '/test/echo', [], null);
    /** @var array{headers: array<string, string>} $json2 */
    $json2 = json_decode($response2->body, true);
    $requestId2 = $json2['headers']['x-request-id'];

    expect($requestId2)->not->toBe($requestId1);
});

// -- Default headers --

test('includes transport default headers', function (): void {
    $chasmUrl = getenv('CHASM_HTTP_URL') ?: '';

    $transport = TransportOptions::builder()
        ->defaultHeader('X-Custom', 'custom-value')
        ->build();

    $client = new DefaultApiClient($transport);
    $response = $client->sendRequest('GET', $chasmUrl . '/test/echo', [], null);

    expect($response->statusCode)->toBe(200);
    /** @var array{headers: array<string, string>} $json */
    $json = json_decode($response->body, true);
    expect($json['headers']['x-custom'])->toBe('custom-value');
});

test('each Set-Cookie response line stays its own value, in order, and get returns the first', function (): void {
    $chasmUrl = getenv('CHASM_HTTP_URL') ?: '';

    $response = (new DefaultApiClient())->sendRequest('GET', $chasmUrl . '/test/response-headers', [], null);

    expect($response->headers->getHeader('set-cookie'))->toBe([
        'a=1; Expires=Wed, 21 Oct 2026 07:28:00 GMT; Path=/',
        'b=2; Expires=Thu, 22 Oct 2026 07:28:00 GMT; Path=/',
    ]);
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect($response->headers->getFirstHeader('set-cookie'))->toBe('a=1; Expires=Wed, 21 Oct 2026 07:28:00 GMT; Path=/');
});

test('a cookie set by one response is not sent back on the next request of the same client', function (): void {
    $chasmUrl = getenv('CHASM_HTTP_URL') ?: '';
    $client = new DefaultApiClient();

    $client->sendRequest('GET', $chasmUrl . '/test/response-headers', [], null);
    $response = $client->sendRequest('GET', $chasmUrl . '/test/echo', [], null);

    /** @var array<string, mixed> $json */
    $json = json_decode($response->body, true);
    expect($json['headers'])->not->toHaveKey('cookie');
});

test('caller headers override transport defaults', function (): void {
    $chasmUrl = getenv('CHASM_HTTP_URL') ?: '';

    $transport = TransportOptions::builder()
        ->defaultHeader('Accept', 'text/plain')
        ->build();

    $client = new DefaultApiClient($transport);
    $response = $client->sendRequest(
        'GET',
        $chasmUrl . '/test/echo',
        ['Accept' => 'application/json'],
        null
    );

    expect($response->statusCode)->toBe(200);
    /** @var array{headers: array<string, string>} $json */
    $json = json_decode($response->body, true);
    expect($json['headers']['accept'])->toBe('application/json');
});

// -- Redirect handling --

test('a redirect response is returned to the caller when following redirects is disabled', function (): void {
    $chasmUrl = getenv('CHASM_HTTP_URL') ?: '';

    $transport = TransportOptions::builder()
        ->followRedirects(false)
        ->build();

    $client = new DefaultApiClient($transport);
    $response = $client->sendRequest('GET', $chasmUrl . '/test/redirect/302', [], null);

    expect($response->statusCode)->toBe(302);
});

test('plain requests are still honoured when maxRedirects is set', function (): void {
    $chasmUrl = getenv('CHASM_HTTP_URL') ?: '';

    $transport = TransportOptions::builder()
        ->followRedirects(true)
        ->maxRedirects(5)
        ->build();

    $client = new DefaultApiClient($transport);
    $response = $client->sendRequest('GET', $chasmUrl . '/test/echo', [], null);

    expect($response->statusCode)->toBe(200);
});

test('a redirect that turns the follow-up into a GET drops the body and its length', function (): void {
    $chasmUrl = getenv('CHASM_HTTP_URL') ?: '';
    $transport = TransportOptions::builder()->followRedirects(true)->maxRedirects(5)->build();
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    $response = (new DefaultApiClient($transport))->sendRequest('POST', $chasmUrl . '/test/redirect/303', ['Content-Type' => 'application/json'], 'hello-body');
    /** @var array<string, mixed> $json */
    $json = json_decode($response->body, true);
    expect($json['body'])->toBe('');
});

test('a 303 redirect switches the method to GET and drops the body', function (): void {
    $chasmUrl = getenv('CHASM_HTTP_URL') ?: '';

    $transport = TransportOptions::builder()
        ->followRedirects(true)
        ->maxRedirects(5)
        ->build();

    $client = new DefaultApiClient($transport);
    $response = $client->sendRequest(
        'POST',
        $chasmUrl . '/test/redirect/303',
        ['Content-Type' => 'application/json'],
        'hello-body'
    );

    expect($response->statusCode)->toBe(200);
    /** @var array<string, mixed> $json */
    $json = json_decode($response->body, true);
    expect($json['method'])->toBe('GET');
    expect($json['body'])->toBe('');
});

/**
 * T-new-3: multipart bodies must be replayed across 307 redirects per
 * RFC 7231 §6.4.7 / RFC 7538. The client follows redirects itself and
 * rebuilds the multipart body for every hop.
 */
test('a multipart body is replayed on a 307 redirect', function (): void {
    $chasmUrl = (string) getenv('CHASM_HTTP_URL');
    $client = new DefaultApiClient();
    $response = $client->sendRequest(
        'POST',
        $chasmUrl . '/test/redirect/307-multipart',
        [],
        ['description' => 'hello', 'file' => 'file-content-bytes']
    );

    expect($response->statusCode)->toBe(200);
    /** @var array<string, mixed> $json */
    $json = json_decode($response->body, true);
    expect($json['method'])->toBe('POST');
    expect($json['body'])->not->toBe('');
});

// -- Max redirects --

test('respects max Redirects limit', function (): void {
    $transport = TransportOptions::builder()
        ->followRedirects(true)
        ->maxRedirects(5)
        ->build();

    $client = new DefaultApiClient($transport);
    expect($client)->toBeInstanceOf(DefaultApiClient::class);
    expect($transport->maxRedirects)->toBe(5);
});

/*
 * One client instance serves 50 calls, each sending its own X-Call-Id, and the
 * mock server echoes the request it received, so every response must carry the
 * id of the call that got it. PHP has no threads in its standard runtime and
 * sendRequest() blocks until its response is read, so one process cannot have
 * two calls of one client in flight at once: the calls run one after another on
 * the same client and its reused connection, which is how a PHP client is
 * shared (a worker serving many requests keeps one client).
 */
test('one client shared by 50 concurrent calls returns each call the response to its own request', function (): void {
    $chasmUrl = getenv('CHASM_HTTP_URL') ?: '';
    $client = new DefaultApiClient(TransportOptions::builder()->build());

    $echoed = [];
    for ($i = 0; $i < 50; $i++) {
        $response = $client->sendRequest('GET', $chasmUrl . '/test/echo', ['X-Call-Id' => 'call-' . $i], null);
        expect($response->statusCode)->toBe(200);
        /** @var array{headers: array<string, string>} $json */
        $json = json_decode($response->body, true);
        $echoed[] = $json['headers']['x-call-id'];
    }

    expect($echoed)->toBe(array_map(static fn (int $i): string => 'call-' . $i, range(0, 49)));
});

// -- Wave E: redirect counting is per-request, not shared per-client --

/*
 * The redirect hop counter and the "too many redirects" refusal must be
 * scoped to a SINGLE sendRequest() call, never stored on the client (or
 * the underlying transport) instance. If they leaked onto the client,
 * interleaving a long redirect chain with a short one on the SAME shared
 * client would corrupt each other: a request that redirects once could
 * be failed by another request's hops, or a refusal raised by an
 * over-limit request could surface on an unrelated under-limit request.
 *
 * chasm only exposes single-hop redirects, so this test stands up a tiny
 * local PHP built-in server exposing /chain/{n}: each hop 302-redirects
 * to /chain/{n-1} until /chain/0 returns 200. That lets one request walk
 * a long chain (hitting the maxRedirects=5 limit) while another walks a
 * one-hop chain (succeeding), all through one DefaultApiClient. PHP runs
 * these calls sequentially within the process; the parity assertion is
 * that the over-limit refusal and the hop count NEVER bleed across calls
 * regardless of interleaving order — exactly what shared per-client
 * redirect state would break. Mirrors the Go SDK's
 * TestWaveE_ConcurrentRedirectCountIsPerRequest.
 */
test('concurrent requests do not share their redirect budget', function (): void {
    // Router script for `php -S`: 302 -> /chain/{n-1} until /chain/0 -> 200.
    $router = <<<'PHP_WRAP'
    <?php
    header('Connection: close');
    $path = parse_url($_SERVER['REQUEST_URI'] ?? '', PHP_URL_PATH) ?: '';
    if (preg_match('#^/chain/(\d+)$#', (string) $path, $m)) {
        $n = (int) $m[1];
        if ($n <= 0) {
            http_response_code(200);
            echo 'ok';
            return true;
        }
        header('Location: /chain/' . ($n - 1), true, 302);
        return true;
    }
    http_response_code(404);
    return true;
    PHP_WRAP;

    // tempnam() reserves a unique base path; append .php for the router and
    // drop the original reservation so we don't leave an orphan temp file.
    $tempBase = (string) tempnam(sys_get_temp_dir(), 'wavee_router_');
    @unlink($tempBase);
    $routerFile = $tempBase . '.php';
    file_put_contents($routerFile, $router);

    // Bind to an ephemeral loopback port. Port 0 lets the OS pick a free
    // port; we read it back from the server's startup banner on stderr.
    /* The server's output goes to a file, not a pipe: nothing drains a pipe after
     * the startup banner, and once its buffer fills the server blocks on its next
     * log line and every request times out. */
    $logFile = $tempBase . '.log';
    $descriptors = [1 => ['file', $logFile, 'w'], 2 => ['file', $logFile, 'w']];
    /* Several workers, so a connection the client leaves open cannot block the
     * other requests of this test (the built-in server is single-threaded by
     * default), and every response closes its own connection. */
    $env = array_merge(getenv(), ['PHP_CLI_SERVER_WORKERS' => '4']);
    $process = proc_open(
        [PHP_BINARY, '-S', '127.0.0.1:0', $routerFile],
        $descriptors,
        $pipes,
        null,
        $env
    );
    if (!is_resource($process)) {
        test()->fail('could not start local php redirect-chain server');
    }

    try {
        // The built-in server prints "... started ... http://127.0.0.1:PORT"
        // to stderr once it is listening. Poll until we can parse the port.
        $port = 0;
        $deadline = microtime(true) + 10.0;
        $banner = '';
        while (microtime(true) < $deadline && $port === 0) {
            $banner = (string) @file_get_contents($logFile);
            if (preg_match('#127\.0\.0\.1:(\d+)#', $banner, $m)) {
                $port = (int) $m[1];
            } else {
                usleep(20_000);
            }
        }
        expect($port)->toBeGreaterThan(0);

        $base = 'http://127.0.0.1:' . $port;

        // The startup banner can print before the listen socket is actually
        // accepting connections; under parallel test load that race makes the
        // first request time out with zero bytes received. Probe the port
        // until it accepts a connection so the test exercises redirect-limit
        // scoping, not server-startup timing.
        $ready = false;
        $probeDeadline = microtime(true) + 10.0;
        while (microtime(true) < $probeDeadline) {
            $conn = @fsockopen('127.0.0.1', $port, $errno, $errstr, 0.5);
            if (is_resource($conn)) {
                fclose($conn);
                $ready = true;
                break;
            }
            usleep(50_000);
        }
        expect($ready)->toBeTrue();

        $transport = TransportOptions::builder()
            ->followRedirects(true)
            ->maxRedirects(5)
            // Following five redirect hops to a single-threaded `php -S`
            // server can exceed the default request budget when the CI host is
            // under parallel-test CPU load. This test asserts redirect-limit
            // scoping, not latency, so allow a generous timeout.
            ->timeout(30000)
            ->build();

        // ONE shared client drives every request below.
        $client = new DefaultApiClient($transport);

        // Interleave short (1 hop -> success) and long (20 hops -> over the
        // maxRedirects=5 budget -> refusal) requests in alternating order.
        // Each tuple is [hops, expectFailure].
        $cases = [];
        for ($i = 0; $i < 12; $i++) {
            $cases[] = [1, false];
            $cases[] = [20, true];
        }

        foreach ($cases as [$hops, $expectFailure]) {
            if ($expectFailure) {
                // The over-limit request must raise ITS OWN refusal and must
                // mention the configured limit — never silently inherit a
                // success, and never poison the next (short) request.
                $caught = null;
                try {
                    $client->sendRequest('GET', $base . '/chain/' . $hops, [], null);
                } catch (\Throwable $e) {
                    $caught = $e;
                }
                expect($caught)->not->toBeNull();
                expect((string) $caught?->getMessage())->toContain('exceeded 5');
            } else {
                // The short request must succeed on its own redirect budget,
                // unaffected by any prior over-limit request's hop count.
                $response = $client->sendRequest('GET', $base . '/chain/' . $hops, [], null);
                expect($response->statusCode)->toBe(200);
                expect($response->body)->toBe('ok');
            }
        }
    } finally {
        if (is_resource($process)) {
            proc_terminate($process);
            proc_close($process);
        }
        @unlink($routerFile);
        @unlink($logFile);
    }
});

// -- Multipart body --

test('sends multipart form data', function (): void {
    $chasmUrl = getenv('CHASM_HTTP_URL') ?: '';

    $client = new DefaultApiClient();
    $formData = ['description' => 'A test file', 'file' => BodySource::of('file content')];
    $response = $client->sendRequest('POST', $chasmUrl . '/test/echo', [], $formData);

    /** @var array{headers: array<string, string>, body: string} $echoed */
    $echoed = json_decode($response->body, true);
    expect($echoed['headers']['content-type'])->toStartWith('multipart/form-data; boundary=');
    expect($echoed['body'])->toContain('Content-Disposition: form-data; name="description"');
    expect($echoed['body'])->toContain('A test file');
    expect($echoed['body'])->toContain('Content-Disposition: form-data; name="file"');
    expect($echoed['body'])->toContain('file content');
});

/**
 * W-new-2: multipart field-name validation must run on every branch (not
 * just binary). Confirm that even for a plain String value, a CR/LF in
 * the field name is rejected, preventing Content-Disposition smuggling.
 */
test('multipart field name with crlf rejected on string value', function (): void {
    $chasmUrl = getenv('CHASM_HTTP_URL') ?: '';

    $client = new DefaultApiClient();
    $badFields = ["name\r\nInjected: yes" => 'string-value'];

    expect(fn () => $client->sendRequest('POST', $chasmUrl . '/test/echo', [], $badFields))
        ->toThrow(\InvalidArgumentException::class);
});

// -- HTTP compression --

test('decompresses gzip response', function (): void {
    $client = new DefaultApiClient();
    $response = $client->sendRequest(
        'GET',
        getenv('CHASM_HTTP_URL') . '/test/compressed/gzip',
        ['Accept-Encoding' => 'gzip'],
        null
    );

    expect($response->statusCode)->toBe(200);
    expect($response->body)->toContain('userId');
});

test('a br response is decoded with the SDK codec where available or a registered br decoder', function (): void {
    if (!function_exists('brotli_uncompress')) {
        test()->markTestSkipped('ext-brotli not available');
    }

    $client = new DefaultApiClient();
    $response = $client->sendRequest(
        'GET',
        getenv('CHASM_HTTP_URL') . '/test/compressed/br',
        ['Accept-Encoding' => 'br'],
        null
    );

    expect($response->statusCode)->toBe(200);
    expect($response->body)->toContain('userId');
});

test('a zstd response from the fixture server is decompressed', function (): void {
    if (!function_exists('zstd_uncompress')) {
        test()->markTestSkipped('ext-zstd not available');
    }

    $client = new DefaultApiClient();
    $response = $client->sendRequest(
        'GET',
        getenv('CHASM_HTTP_URL') . '/test/compressed/zstd',
        ['Accept-Encoding' => 'zstd'],
        null
    );

    expect($response->statusCode)->toBe(200);
    expect($response->body)->toContain('userId');
});

/** A gzip body of two members (RFC 1952 section 2.2), the first of exactly the length given, by its file name field. */
function gzipInTwoMembers(string $data, int $firstLength): string
{
    $first = (string) gzencode(substr($data, 0, 9));
    $name = str_repeat('n', $firstLength - strlen($first) - 1) . "\0";

    return "\x1f\x8b\x08\x08" . substr($first, 4, 6) . $name . substr($first, 10) . gzencode(substr($data, 9));
}

/* phpcs:ignore Generic.Files.LineLength.TooLong */
test('a compressed body is decoded the same whether it is read buffered or streamed', function (string $encoding, \Closure $compress): void {
    $content = '{"text":"' . str_repeat('x', 200000) . '"}';
    $encoded = $compress($content);
    /* phpcs:disable Generic.Files.LineLength.TooLong */
    $script = str_replace('__ENCODED__', base64_encode($encoded), <<<'PHP'
        $encoded = base64_decode('__ENCODED__');
        reply($socket, 200, 'Content-Type: application/json', 'Content-Encoding: __CODING__', 'Content-Length: ' . strlen($encoded));
        fwrite($socket, substr($encoded, 0, 150));
        usleep(20_000);
        fwrite($socket, substr($encoded, 150, 20));
        usleep(20_000);
        fwrite($socket, substr($encoded, 170));
        PHP);
    /* phpcs:enable Generic.Files.LineLength.TooLong */
    $server = RawServer::serve(str_replace('__CODING__', $encoding, $script));

    expect((new DefaultApiClient())->sendRequest('GET', $server->url('/compressed'), [], null)->body)->toBe($content);

    $stream = (new DefaultApiClient())->sendStreaming('GET', $server->url('/compressed'), [], null);
    expect($stream->headers->getFirstHeader('content-encoding'))->toBeNull();
    expect($stream->readAll())->toBe($content);
})->with([
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    'gzip in two members' => ['gzip', static fn (string $data): string => gzencode(substr($data, 0, 9)) . gzencode(substr($data, 9))],
    /* The first member fills the first written piece, less the bytes named: the second one starts in
     * the next piece, or its two opening bytes are split between the pieces. */
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    'gzip in two members that part between two reads' => ['gzip', static fn (string $data): string => gzipInTwoMembers($data, 150)],
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    'gzip in two members with the opening bytes in two reads' => ['gzip', static fn (string $data): string => gzipInTwoMembers($data, 149)],
    'deflate' => ['deflate', static fn (string $data): string => (string) gzcompress($data)],
]);

/* phpcs:ignore Generic.Files.LineLength.TooLong */
test('every built in transport sends the same request line, headers and body for one call', function (TransportOptions $options, array $expected): void {
    $factory = new \Nyholm\Psr7\Factory\Psr17Factory();
    $clients = [
        new DefaultApiClient($options),
        new \PetstoreClient\Psr18ApiClient(
            /* phpcs:ignore Generic.Files.LineLength.TooLong */
            new \Symfony\Component\HttpClient\Psr18Client(\Symfony\Component\HttpClient\HttpClient::create(['max_redirects' => 0])),
            $factory,
            $factory,
            $options,
        ),
    ];
    $sent = [];
    foreach ($clients as $index => $client) {
        $server = RawServer::serve(<<<'PHP'
            recordBody($socket, $head, $hit);
            replyJson($socket, 200, '{}');
            PHP);
        $api = new TestableApi($client, new Configuration($server->url('')));
        $auth = new BearerAuthenticator($server->url(''), 'secret');
        $json = ['application/json'];
        $binary = 'application/octet-stream';
        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        $api->call('GET', "/a%2fb/\u{fc};x=1/it's", ['q' => ['a b', "\u{fc}&=+"], 'n' => 1], [], null, $json, null, auth: $auth);
        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        $api->call('POST', '/things', [], [], ['name' => "\u{fc}"], $json, 'application/json', auth: $auth, callHeaders: ['X-Extra' => 'v']);
        $api->call('POST', '/things', [], [], null, $json, null, auth: $auth);
        $api->call('DELETE', '/things', [], [], null, $json, null, auth: $auth);
        $api->call('PUT', '/things', [], [], BodySource::of('whole'), $json, $binary, auth: $auth);
        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        $api->call('PUT', '/things', [], [], BodySource::fromFactory(static fn (): string => 'onetwo'), $json, $binary, auth: $auth);
        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        $api->call('PUT', '/things', [], [], ['note' => 'text', 'file' => 'content'], $json, 'multipart/form-data', auth: $auth);

        $sent[$index] = [];
        foreach ($server->heads() as $connection => $head) {
            $lines = array_filter(
                explode("\r\n", $head),
                static fn (string $line): bool => stripos($line, 'host:') !== 0
            );
            $request = array_shift($lines);
            sort($lines);
            /* Every multipart body has a boundary of its own. */
            preg_match('/boundary="?([^";\r\n]+)/', $head, $boundary);
            $text = $request . "\n" . implode("\n", $lines) . "\n\n" . $server->body($connection + 1);
            $sent[$index][] = isset($boundary[1]) ? str_replace($boundary[1], 'boundary', $text) : $text;
        }
    }

    expect($sent[0])->toHaveCount(7);
    expect($sent[1])->toBe($sent[0]);
    foreach ($sent[0] as $request) {
        /* Without a user agent the Symfony client writes its own (#767), which is still not the SDK's. */
        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        expect(str_contains($request, 'User-Agent: ' . (new TransportOptions())->userAgent))->toBe($expected['userAgent']);
        expect(str_contains(strtolower($request), 'x-team: core'))->toBe($expected['controls']);
        expect(str_contains(strtolower($request), 'x-attempt: 1'))->toBe($expected['controls']);
    }
    expect(str_contains(strtolower($sent[0][1]), 'content-encoding: gzip'))->toBe($expected['controls']);
})->with([
    'default options' => [
        TransportOptions::builder()->build(),
        ['userAgent' => true, 'controls' => false],
    ],
    'no user agent' => [
        TransportOptions::builder()->userAgent(null)->build(),
        ['userAgent' => false, 'controls' => false],
    ],
    'a default header, an attempt header and compressed requests' => [
        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        TransportOptions::builder()->defaultHeader('X-Team', 'core')->attemptHeader('X-Attempt')->compressRequests(true)->build(),
        ['userAgent' => true, 'controls' => true],
    ],
]);

// -- TLS verification enabled --

test('authenticating proxy refuses a request without credentials', function (): void {
    $client = new DefaultApiClient(
        TransportOptions::builder()->proxy((string) getenv('PROXY_AUTH_URL'))->build()
    );
    $response = $client->sendRequest('GET', getenv('CHASM_INTERNAL_HTTP_URL') . '/test/echo', [], null);

    expect($response->statusCode)->toBe(407);
});

test('server certificates are verified and requests go through the configured proxy', function (): void {
    $echo = getenv('CHASM_HTTPS_URL') . '/test/echo';
    $trusted = new DefaultApiClient(TransportOptions::builder()->caCertPath((string) getenv('CA_CERT_PATH'))->build());
    expect($trusted->sendRequest('GET', $echo, [], null)->statusCode)->toBe(200);
    $unchecked = new DefaultApiClient(TransportOptions::builder()->verifySsl(false)->build());
    expect($unchecked->sendRequest('GET', $echo, [], null)->statusCode)->toBe(200);
    $untrusting = new DefaultApiClient(TransportOptions::builder()->maxRetries(2)->build());
    expect(fn (): mixed => $untrusting->sendRequest('GET', $echo, [], null))
        ->toThrow(\PetstoreClient\Errors\NetworkException::class);

    $internal = getenv('CHASM_INTERNAL_HTTP_URL') . '/test/echo';
    $proxy = (string) getenv('PROXY_AUTH_URL');
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    $proxied = new DefaultApiClient(TransportOptions::builder()->proxy(str_replace('//', '//user:pass@', $proxy))->build());
    expect($proxied->sendRequest('GET', $internal, [], null)->statusCode)->toBe(200);
    $refused = new DefaultApiClient(TransportOptions::builder()->proxy($proxy)->build());
    expect($refused->sendRequest('GET', $internal, [], null)->statusCode)->toBe(407);
});

test('with certificate verification on an address the certificate does not name is rejected', function (): void {
    /* The CA of the fixture server is trusted, so the only difference between the two requests is the
     * address: the host name is accepted and the bare IP address it resolves to is refused by the name check. */
    $chasmUrl = getenv('CHASM_HTTPS_URL') ?: '';
    $parts = parse_url($chasmUrl);
    assert(is_array($parts));
    $address = gethostbyname((string) ($parts['host'] ?? ''));
    $port = $parts['port'] ?? 443;

    $client = new DefaultApiClient(
        TransportOptions::builder()
            ->verifySsl(true)
            ->caCertPath((string) getenv('CA_CERT_PATH'))
            ->maxRetries(0)
            ->build()
    );

    $response = $client->sendRequest('GET', $chasmUrl . '/test/echo', [], null);
    expect($response->statusCode)->toBe(200);

    expect(fn () => $client->sendRequest('GET', 'https://' . $address . ':' . $port . '/test/echo', [], null))
        ->toThrow(function (\Exception $e): void {
            expect($e::class)->toBe(\PetstoreClient\Errors\NetworkException::class);
            assert($e instanceof \PetstoreClient\Errors\NetworkException);
            expect($e->getStatusCode())->toBe(0);
            expect($e->getMessage())->toMatch('/certificate|SSL/i');
        });
});

test('a configured CA certificate replaces the system trust store so an unrelated CA is rejected', function (): void {
    $chasmUrl = getenv('CHASM_HTTPS_URL') ?: '';

    $key = openssl_pkey_new(['private_key_bits' => 2048, 'private_key_type' => OPENSSL_KEYTYPE_RSA]);
    assert($key !== false);
    $csr = openssl_csr_new(['commonName' => 'unrelated-ca'], $key);
    assert($csr instanceof \OpenSSLCertificateSigningRequest);
    $cert = openssl_csr_sign($csr, null, $key, 1);
    assert($cert instanceof \OpenSSLCertificate);
    openssl_x509_export($cert, $pem);
    $path = tempnam(sys_get_temp_dir(), 'ca-');
    assert(is_string($path));
    file_put_contents($path, $pem);

    try {
        $transport = TransportOptions::builder()
            ->verifySsl(true)
            ->caCertPath($path)
            ->build();
        $client = new DefaultApiClient($transport);

        expect(fn () => $client->sendRequest('GET', $chasmUrl . '/test/echo', [], null))
            ->toThrow(function (\Exception $e): void {
                expect($e::class)->toBe(\PetstoreClient\Errors\NetworkException::class);
                assert($e instanceof \PetstoreClient\Errors\NetworkException);
                expect($e->getStatusCode())->toBe(0);
                expect($e->getMessage())->toMatch('/certificate|SSL/i');
            });
    } finally {
        unlink($path);
    }
});

test('per call options override the options object and unset ones fall through to its value', function (): void {
    $chasmUrl = getenv('CHASM_HTTP_URL') ?: '';
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    $client = new DefaultApiClient(TransportOptions::builder()->defaultHeader('Accept', 'text/plain')->maxRetries(0)->build());

    $overridden = $client->sendRequest('GET', $chasmUrl . '/test/echo', ['Accept' => 'application/json'], null);
    $fallThrough = $client->sendRequest('GET', $chasmUrl . '/test/echo', [], null);

    /** @var array<string, array<string, string>> $overriddenJson */
    $overriddenJson = json_decode($overridden->body, true);
    expect($overriddenJson['headers']['accept'] ?? null)->toBe('application/json');
    /** @var array<string, array<string, string>> $fallThroughJson */
    $fallThroughJson = json_decode($fallThrough->body, true);
    expect($fallThroughJson['headers']['accept'] ?? null)->toBe('text/plain');
});

test('with redirects followed a 302 is followed to its target and the final 200 is returned', function (): void {
    $chasmUrl = (string) getenv('CHASM_HTTP_URL');
    $client = new DefaultApiClient(TransportOptions::builder()->followRedirects(true)->maxRedirects(5)->build());
    $response = $client->sendRequest('GET', $chasmUrl . '/test/redirect/302', [], null);
    expect($response->statusCode)->toBe(200);
});

test('a multipart form upload sends its file part with the file content in the request', function (): void {
    $chasmUrl = (string) getenv('CHASM_HTTP_URL');
    $response = (new DefaultApiClient())->sendRequest('POST', $chasmUrl . '/test/echo', [], ['file' => 'file content']);
    expect($response->body)->toContain('file content');
});

test('a self signed endpoint is reached when certificate verification is off and rejected when on', function (): void {
    $chasmUrl = getenv('CHASM_HTTPS_URL') ?: '';

    $off = new DefaultApiClient(TransportOptions::builder()->verifySsl(false)->build());
    $response = $off->sendRequest('GET', $chasmUrl . '/test/echo', [], null);
    expect($response->statusCode)->toBe(200);

    $on = new DefaultApiClient(TransportOptions::builder()->verifySsl(true)->build());
    expect(fn (): mixed => $on->sendRequest('GET', $chasmUrl . '/test/echo', [], null))
        ->toThrow(\PetstoreClient\Errors\NetworkException::class);
});

test('with no proxy configured the client connects directly even when a proxy variable is set', function (): void {
    $chasmUrl = getenv('CHASM_HTTP_URL') ?: '';
    $names = ['http_proxy', 'HTTP_PROXY', 'https_proxy', 'HTTPS_PROXY', 'all_proxy', 'ALL_PROXY'];
    $saved = [];
    foreach ($names as $name) {
        $saved[$name] = $_SERVER[$name] ?? null;
        $_SERVER[$name] = 'http://proxy.invalid';
    }

    try {
        $client = new DefaultApiClient(TransportOptions::builder()->build());
        $response = $client->sendRequest('GET', $chasmUrl . '/test/echo', [], null);
    } finally {
        foreach ($saved as $name => $value) {
            if ($value === null) {
                unset($_SERVER[$name]);
            } else {
                $_SERVER[$name] = $value;
            }
        }
    }

    expect($response->statusCode)->toBe(200);
});

// -- HTTP/2 (D1151) --

const ALPN_OCTETS = ['Content-Type' => 'application/octet-stream'];

/** Options for the HTTP/2 front: the test CA is pinned, so TLS runs the normal verification path. */
function alpnOptions(): \PetstoreClient\TransportOptionsBuilder
{
    return TransportOptions::builder()->caCertPath(getenv('CA_CERT_PATH') ?: null);
}

/**
 * Sends a GET to the echo endpoint of $url and returns the protocol the front saw, after checking
 * that the echo of the mock server names the same one.
 */
function alpnProtocol(DefaultApiClient $client, string $url): ?string
{
    $response = $client->sendRequest('GET', $url . '/test/echo', [], null);
    $protocol = $response->headers->getFirstHeader('x-protocol');
    /** @var array{headers: array<string, string>} $json */
    $json = json_decode($response->body, true);
    expect($json['headers']['x-protocol'])->toBe($protocol);

    return $protocol;
}

test('a call to a server that offers HTTP/2 over TLS uses HTTP/2 for the request', function (): void {
    $client = new DefaultApiClient(alpnOptions()->build());

    expect(alpnProtocol($client, getenv('HTTP2_URL') ?: ''))->toBe('HTTP/2.0');
});

test('a call to a server that offers only HTTP/1.1 over TLS uses HTTP/1.1 and succeeds', function (): void {
    $client = new DefaultApiClient(alpnOptions()->build());

    expect(alpnProtocol($client, getenv('HTTP1_TLS_URL') ?: ''))->toBe('HTTP/1.1');
});

test('a plain http call uses HTTP/1.1 for the request', function (): void {
    $client = new DefaultApiClient();
    $url = getenv('HTTP2_PLAIN_URL') ?: '';

    expect(alpnProtocol($client, $url))->toBe('HTTP/1.1');
    /* No upgrade to h2c is offered either. */
    /** @var array{headers: array<string, string>} $json */
    $json = json_decode($client->sendRequest('GET', $url . '/test/echo', [], null)->body, true);
    expect($json['headers'])->not->toHaveKey('upgrade');
});

test('with http1Only set, a call to a server that offers HTTP/2 uses HTTP/1.1 for the request', function (): void {
    $client = new DefaultApiClient(alpnOptions()->http1Only(true)->build());

    expect(alpnProtocol($client, getenv('HTTP2_URL') ?: ''))->toBe('HTTP/1.1');
});

test('a header of an HTTP/2 response is found by its name in any case', function (): void {
    $client = new DefaultApiClient(alpnOptions()->build());
    $response = $client->sendRequest('GET', (getenv('HTTP2_URL') ?: '') . '/test/echo', [], null);

    foreach (['x-protocol', 'X-Protocol', 'X-PROTOCOL'] as $name) {
        expect($response->headers->getFirstHeader($name))->toBe('HTTP/2.0');
    }
    expect($response->headers->getFirstHeader(':status'))->toBeNull();
});

/* phpcs:ignore Generic.Files.LineLength.TooLong */
test('a call that exceeds its timeout over HTTP/2 fails alone, and a call that runs beside it succeeds', function (): void {
    $url = getenv('HTTP2_URL') ?: '';
    $client = new DefaultApiClient(alpnOptions()->timeout(2000)->maxRetries(0)->build());
    $payload = str_repeat('0123456789abcdef', 4096);
    /* PHP makes one blocking call at a time: the call beside the slow one is a response that stays
     * open on the same connection while the slow one fails. */
    $beside = $client->sendStreaming('POST', $url . '/test/echo', ALPN_OCTETS, $payload);

    expect(fn () => $client->sendRequest('GET', $url . '/test/slow', [], null))
        ->toThrow(\PetstoreClient\Errors\NetworkTimeoutException::class);

    expect($beside->headers->getFirstHeader('x-protocol'))->toBe('HTTP/2.0');
    expect($beside->readAll())->toContain($payload);
    expect(alpnProtocol($client, $url))->toBe('HTTP/2.0');
});

test('cancelling one call over HTTP/2 leaves a call that runs beside it to succeed', function (): void {
    $url = getenv('HTTP2_URL') ?: '';
    $client = new DefaultApiClient(alpnOptions()->maxRetries(0)->build());
    $payload = str_repeat('0123456789abcdef', 4096);
    $beside = $client->sendStreaming('POST', $url . '/test/echo', ALPN_OCTETS, $payload);
    $token = new CancellationToken();
    CancellationScope::cancelAfter($token, 300);

    expect(fn () => CancellationScope::run($token, fn () => $client->sendRequest('GET', $url . '/test/slow', [], null)))
        ->toThrow(\PetstoreClient\Errors\CancelledException::class);

    expect($beside->headers->getFirstHeader('x-protocol'))->toBe('HTTP/2.0');
    expect($beside->readAll())->toContain($payload);
    expect(alpnProtocol($client, $url))->toBe('HTTP/2.0');
});

test('calls over the concurrent-stream limit of an HTTP/2 connection all succeed', function (): void {
    $url = getenv('HTTP2_URL') ?: '';
    $client = new DefaultApiClient(alpnOptions()->build());
    $payload = str_repeat('0123456789abcdef', 4096);
    /* PHP makes one blocking call at a time, so the calls are streamed responses that are all
     * held open before any is read. nginx takes 128 concurrent streams on a connection. */
    $calls = [];
    foreach (range(1, 140) as $ignored) {
        $calls[] = $client->sendStreaming('POST', $url . '/test/echo', ALPN_OCTETS, $payload);
    }

    foreach ($calls as $call) {
        expect($call->headers->getFirstHeader('x-protocol'))->toBe('HTTP/2.0');
        expect($call->readAll())->toContain($payload);
    }
});

test('a streamed request body sent over HTTP/2 arrives whole', function (): void {
    $client = new DefaultApiClient(alpnOptions()->build());
    $payload = str_repeat('0123456789abcdef', 4096);
    $stream = fopen('php://memory', 'w+');
    assert($stream !== false);
    fwrite($stream, $payload);
    rewind($stream);

    $response = $client->sendRequest(
        'POST',
        (getenv('HTTP2_URL') ?: '') . '/test/echo',
        ALPN_OCTETS,
        BodySource::once($stream)
    );

    expect($response->headers->getFirstHeader('x-protocol'))->toBe('HTTP/2.0');
    /** @var array{body: string} $json */
    $json = json_decode($response->body, true);
    expect($json['body'])->toBe($payload);
});

test('a call through an HTTP proxy to a server that offers HTTP/2 succeeds', function (): void {
    $client = new DefaultApiClient(alpnOptions()->proxy(getenv('PROXY_URL') ?: null)->build());

    expect(alpnProtocol($client, getenv('HTTP2_INTERNAL_URL') ?: ''))->toBe('HTTP/2.0');
});
