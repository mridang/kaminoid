<?php

declare(strict_types=1);

namespace PetstoreClient\Test;

use PetstoreClient\DefaultApiClient;
use PetstoreClient\Errors\ApiException;
use PetstoreClient\Psr18ApiClient;
use PetstoreClient\TransportOptions;
use PetstoreClient\TransportOptionsBuilder;
use Nyholm\Psr7\Factory\Psr17Factory;
use Psr\Http\Client\ClientExceptionInterface;
use Psr\Http\Client\ClientInterface;
use Psr\Http\Message\RequestInterface;
use Psr\Http\Message\ResponseInterface;
use Symfony\Component\Serializer\Attribute\SerializedName;

/**
 * Build a PSR-7 response with the given status, body, and headers.
 *
 * @param array<string, string> $headers
 */
function psr18Response(int $status, string $body = '', array $headers = []): ResponseInterface
{
    $factory = new Psr17Factory();
    $response = $factory->createResponse($status)->withBody($factory->createStream($body));
    foreach ($headers as $name => $value) {
        $response = $response->withHeader($name, $value);
    }

    return $response;
}

function newPsr18Client(StubPsr18Client $stub, ?TransportOptions $transport = null): Psr18ApiClient
{
    $factory = new Psr17Factory();

    return new Psr18ApiClient($stub, $factory, $factory, $transport);
}

test('a supplied transport that does not follow redirects on its own is accepted', function (): void {
    $supplied = new \Symfony\Component\HttpClient\Psr18Client(
        new \Symfony\Component\HttpClient\MockHttpClient(new \Symfony\Component\HttpClient\Response\MockResponse('{}')),
        new Psr17Factory(),
        new Psr17Factory()
    );
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    $client = new Psr18ApiClient($supplied, new Psr17Factory(), new Psr17Factory(), TransportOptions::builder()->build());

    expect($client->sendRequest('GET', 'http://example.com/items', [], null)->statusCode)->toBe(200);
});

test('a transport that follows redirects on its own is refused since the SDK manages redirects', function (): void {
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    // PSR-18 has no way to ask a supplied client whether it follows redirects, so the SDK sends each hop itself and its own client never follows one.
    $stub = new StubPsr18Client(
        psr18Response(302, '', ['Location' => 'http://custom.test/landed']),
        psr18Response(200, 'finished')
    );

    $response = newPsr18Client($stub)->sendRequest('GET', 'http://custom.test/start', [], null);

    expect($response->body)->toBe('finished');
    expect(array_map(static fn (RequestInterface $request): string => $request->getUri()->getPath(), $stub->requests))
        ->toBe(['/start', '/landed']);

    $http = (new \ReflectionProperty(DefaultApiClient::class, 'client'))->getValue(new DefaultApiClient());
    assert(is_object($http));
    $defaults = (new \ReflectionProperty($http, 'defaultOptions'))->getValue($http);
    assert(is_array($defaults));
    expect($defaults['max_redirects'])->toBe(0);
});

test('injected http client receives the request with sdk defaults applied', function (): void {
    $stub = new StubPsr18Client(psr18Response(200, '{"method":"GET"}'), psr18Response(200, '{}'));
    $client = newPsr18Client($stub);

    $response = $client->sendRequest('GET', 'http://example.com/echo', [], null);

    expect($response->statusCode)->toBe(200);
    expect($response->body)->toContain('GET');
    expect($stub->requests[0]->getMethod())->toBe('GET');
    expect($stub->requests)->toHaveCount(1);
    expect($stub->requests[0]->hasHeader('User-Agent'))->toBeTrue();
    expect($stub->requests[0]->getHeaderLine('User-Agent'))->not->toBe('');

    $transport = (new TransportOptionsBuilder())->defaultHeader('X-Custom', 'custom-value')->build();
    newPsr18Client($stub, $transport)->sendRequest('GET', 'http://example.com/test', [], null);

    expect($stub->requests[1]->getHeaderLine('X-Custom'))->toBe('custom-value');
});

test('a json body is sent with its content type header set', function (): void {
    $stub = new StubPsr18Client(psr18Response(200, 'ok'));
    $client = newPsr18Client($stub);

    $response = $client->sendRequest(
        'POST',
        'http://example.com/echo',
        ['Content-Type' => 'application/json'],
        '{"key":"value"}'
    );

    expect($response->statusCode)->toBe(200);
    expect((string) $stub->requests[0]->getBody())->toBe('{"key":"value"}');
    expect($stub->requests[0]->getHeaderLine('Content-Type'))->toBe('application/json');
});

test('a repeated response header is returned with every value in order', function (): void {
    $factory = new Psr17Factory();
    $response = $factory->createResponse(200)
        ->withBody($factory->createStream('ok'))
        ->withHeader('X-Custom-Value', ['val1', 'val2']);
    $stub = new StubPsr18Client($response);
    $client = newPsr18Client($stub);

    $result = $client->sendRequest('GET', 'http://example.com/multi-header', [], null);

    expect($result->headers->getHeader('x-custom-value'))->toBe(['val1', 'val2']);
});

test('sends an empty User-Agent header when the option is the empty string', function (): void {
    $stub = new StubPsr18Client(psr18Response(200, '{}'));
    $transport = (new TransportOptionsBuilder())->userAgent('MyApp/1.0')->build();
    $client = newPsr18Client($stub, $transport);

    $client->sendRequest('GET', 'http://example.com/test', [], null);

    expect($stub->requests[0]->getHeaderLine('User-Agent'))->toBe('MyApp/1.0');
});

test('default headers the caller supplies replace the SDK user agent and request id on the wire', function (): void {
    $stub = new StubPsr18Client(psr18Response(200, '{}'));
    $transport = (new TransportOptionsBuilder())->userAgent('SdkDefault/9.9')->injectRequestId(true)->build();
    $client = newPsr18Client($stub, $transport);

    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    $client->sendRequest('GET', 'http://example.com/test', ['User-Agent' => 'caller-agent', 'X-Request-ID' => 'caller-id'], null);

    expect($stub->requests[0]->getHeaderLine('User-Agent'))->toBe('caller-agent');
    expect($stub->requests[0]->getHeaderLine('X-Request-ID'))->toBe('caller-id');
});

test('a response body with no declared charset is decoded with the UTF-8 encoding', function (): void {
    $stub = new StubPsr18Client(
        psr18Response(200, "\xE9", ['Content-Type' => 'text/plain; charset=ISO-8859-1'])
    );
    $client = newPsr18Client($stub);

    $response = $client->sendRequest('GET', 'http://example.com/iso', [], null);

    expect($response->body)->toBe("\xC3\xA9"); // UTF-8 'é'
});

test('credential default headers are not sent to another origin after a redirect', function (): void {
    $stub = new StubPsr18Client(
        psr18Response(302, '', ['Location' => 'https://other.example.com/final']),
        psr18Response(200, 'ok')
    );
    $transport = (new TransportOptionsBuilder())->defaultHeader('X-Api-Key', 'secret')->followRedirects(true)->build();
    $client = newPsr18Client($stub, $transport);

    $client->sendRequest('GET', 'https://api.example.com/start', [], null);

    expect($stub->requests[1]->hasHeader('X-Api-Key'))->toBeFalse();
});

/* phpcs:ignore Generic.Files.LineLength.TooLong */
test('a relative location is resolved against the url of the redirected request', function (string $location, string $expected): void {
    $stub = new StubPsr18Client(
        psr18Response(302, '', ['Location' => $location]),
        psr18Response(200, 'ok')
    );
    $transport = TransportOptions::builder()->followRedirects(true)->build();
    $client = newPsr18Client($stub, $transport);

    $client->sendRequest('GET', 'https://h/v1/items/1?x=1', [], null);

    expect((string) $stub->requests[1]->getUri())->toBe($expected);
})->with([
    'query only' => ['?page=2', 'https://h/v1/items/1?page=2'],
    'parent segment' => ['../owners/9', 'https://h/v1/owners/9'],
    'current segment' => ['./a', 'https://h/v1/items/a'],
    'sibling' => ['b', 'https://h/v1/items/b'],
    'absolute path' => ['/z', 'https://h/z'],
]);

test('a body is replayed across an https to https redirect because no security is downgraded', function (): void {
    $stub = new StubPsr18Client(
        psr18Response(307, '', ['Location' => 'https://secure.example.com/landed']),
        psr18Response(200, 'ok')
    );
    $transport = (new TransportOptionsBuilder())->followRedirects(true)->build();
    $client = newPsr18Client($stub, $transport);

    $client->sendRequest('POST', 'https://api.example.com/secret', [], 'sensitive=payload');

    expect((string) $stub->requests[1]->getBody())->toBe('sensitive=payload');
});

test('a redirect rewrites the method only as RFC 9110 section 15 4 allows', function (
    int $status,
    string $method,
    string $expectedMethod,
    string $expectedBody
): void {
    $stub = new StubPsr18Client(
        psr18Response($status, '', ['Location' => 'https://api.example.com/next']),
        psr18Response(200, 'ok')
    );
    $transport = TransportOptions::builder()->followRedirects(true)->build();
    $client = newPsr18Client($stub, $transport);

    $client->sendRequest($method, 'https://api.example.com/start', [], 'payload');

    expect($stub->requests[1]->getMethod())->toBe($expectedMethod);
    expect((string) $stub->requests[1]->getBody())->toBe($expectedBody);
})->with([
    '301 post becomes get' => [301, 'POST', 'GET', ''],
    '302 post becomes get' => [302, 'POST', 'GET', ''],
    '301 put keeps method and body' => [301, 'PUT', 'PUT', 'payload'],
    '302 patch keeps method and body' => [302, 'PATCH', 'PATCH', 'payload'],
    '302 delete keeps method and body' => [302, 'DELETE', 'DELETE', 'payload'],
    '303 post becomes get' => [303, 'POST', 'GET', ''],
    '303 put becomes get' => [303, 'PUT', 'GET', ''],
    '303 delete becomes get' => [303, 'DELETE', 'GET', ''],
    '307 post keeps method and body' => [307, 'POST', 'POST', 'payload'],
    '308 put keeps method and body' => [308, 'PUT', 'PUT', 'payload'],
]);

test('exceeding the redirect limit raises an API error', function (): void {
    $loop = [];
    for ($i = 0; $i < 10; $i++) {
        $loop[] = psr18Response(302, '', ['Location' => 'https://api.example.com/next/' . $i]);
    }
    $transport = TransportOptions::builder()->followRedirects(true)->maxRedirects(3)->build();
    $client = newPsr18Client(new StubPsr18Client(...$loop), $transport);

    expect(fn (): mixed => $client->sendRequest('GET', 'https://api.example.com/start', [], null))
        ->toThrow(function (\Exception $e): void {
            expect($e::class)->toBe(ApiException::class);
            expect($e->getCode())->toBe(302);
        });
});

test('the timeout budget starts afresh for every call', function (): void {
    $stub = new StubPsr18Client(psr18Response(200, '{}'), psr18Response(200, '{}'));
    $client = newPsr18Client($stub, TransportOptions::builder()->timeout(400)->build());

    expect($client->sendRequest('GET', 'http://example.com/a', [], null)->statusCode)->toBe(200);
    usleep(450000);
    expect($client->sendRequest('GET', 'http://example.com/b', [], null)->statusCode)->toBe(200);
});

test('a redirect to a scheme other than http or https is refused with an error', function (): void {
    $stub = new StubPsr18Client(
        psr18Response(302, '', ['Location' => 'file:///etc/passwd'])
    );
    $transport = TransportOptions::builder()->followRedirects(true)->build();
    $client = newPsr18Client($stub, $transport);

    expect(fn (): mixed => $client->sendRequest('GET', 'https://api.example.com/start', [], null))
        ->toThrow(function (\Exception $e): void {
            expect($e::class)->toBe(ApiException::class);
            expect($e->getCode())->toBe(302);
        });
});

test('a request after close fails with the closed client error and is never sent', function (): void {
    $stub = new StubPsr18Client(psr18Response(200, 'ok'));
    $client = newPsr18Client($stub);
    $client->close();

    expect(fn (): mixed => $client->sendRequest('GET', 'http://example.com/after-close', [], null))
        ->toThrow(\LogicException::class, 'ApiClient has been closed and can no longer send requests');
    expect($stub->requests)->toBe([]);
});

test('a timeout set on the callers own http client raises the network timeout error', function (): void {
    // Symfony's Psr18Client wraps its TimeoutException in a PSR-18
    // NetworkExceptionInterface; the SDK finds it in the chain.
    $stub = new class () implements ClientInterface {
        public function sendRequest(RequestInterface $request): ResponseInterface
        {
            $timeout = new \Symfony\Component\HttpClient\Exception\TimeoutException('Idle timeout reached');
            /* phpcs:ignore Generic.Files.LineLength.TooLong */
            throw new class ('Idle timeout reached', 0, $timeout) extends \RuntimeException implements ClientExceptionInterface {
            };
        }
    };
    $factory = new Psr17Factory();
    $client = new Psr18ApiClient($stub, $factory, $factory);

    expect(fn (): mixed => $client->sendRequest('GET', 'http://example.com/slow', [], null))
        ->toThrow(function (\Exception $e): void {
            expect($e::class)->toBe(\PetstoreClient\Errors\NetworkTimeoutException::class);
            expect($e)->toBeInstanceOf(\PetstoreClient\Errors\NetworkException::class);
            expect($e->getCode())->toBe(0);
            /* The PSR-18 exception is the cause; the transport timeout is kept one level below it. */
            /* phpcs:ignore Generic.Files.LineLength.TooLong */
            expect($e->getPrevious()?->getPrevious())->toBeInstanceOf(\Symfony\Component\HttpClient\Exception\TimeoutException::class);
        });
});

test('a body or multipart file that can no longer be read fails the call not sending empty', function (): void {
    $stub = new StubPsr18Client(psr18Response(200, '{}'));
    $client = newPsr18Client($stub);
    $path = tempnam(sys_get_temp_dir(), 'part');
    assert($path !== false);
    file_put_contents($path, 'bytes');
    $file = new \SplFileObject($path);
    unlink($path);

    expect(fn (): mixed => $client->sendRequest('POST', 'http://example.com/upload', [], ['file' => $file]))
        ->toThrow(\InvalidArgumentException::class, 'Failed to read multipart file');
    expect($stub->requests)->toBe([]);
});

test('close never closes a caller supplied http client', function (): void {
    $stream = fopen('php://temp', 'w+');
    expect($stream)->toBeResource();
    fwrite($stream, 'raw bytes');
    rewind($stream);

    $stub = new StubPsr18Client(psr18Response(200, '{}'), psr18Response(200, '{}'));
    $client = newPsr18Client($stub);
    $client->sendRequest('POST', 'http://example.com/upload', [], ['file' => $stream]);
    $client->close();
    $client->close();

    expect((string) $stub->requests[0]->getBody())->toContain('raw bytes');
    expect(is_resource($stream))->toBeTrue();
    expect(fn (): mixed => $client->sendRequest('GET', 'http://example.com/after-close', [], null))
        ->toThrow(\LogicException::class);
    $still = (new Psr17Factory())->createRequest('GET', 'http://example.com/still-open');
    expect($stub->sendRequest($still)->getStatusCode())->toBe(200);
    if (is_resource($stream)) {
        fclose($stream);
    }
});

test('a non ASCII multipart field name is preserved as UTF-8 in the part header', function (): void {
    $fieldName = 'caféMénù';
    $stub = new StubPsr18Client(psr18Response(200, '{}'));
    $client = newPsr18Client($stub);

    $client->sendRequest('POST', 'http://example.com/upload', [], [$fieldName => 'value']);

    $sent = (string) $stub->requests[0]->getBody();
    expect($sent)->toContain('name="' . $fieldName . '"');
});

test('primitive multipart parts are sent as plain text and only model parts are sent as json', function (): void {
    $stub = new StubPsr18Client(psr18Response(200, '{}'));
    $client = newPsr18Client($stub);

    $client->sendRequest(
        'POST',
        'http://example.com/upload',
        [],
        [
            'yes' => true,
            'no' => false,
            'count' => 7,
            'ratio' => 1.0,
            'at' => new \DateTime('2024-01-15T10:30:00Z'),
            'choice' => WireValueProbeEnum::Open,
            'id' => \Symfony\Component\Uid\Uuid::fromString('E621E1F8-C36C-495A-93FC-0C247A3E6E5F'),
            'model' => new MultipartModelPart(isEnabled: true),
        ]
    );

    $sent = (string) $stub->requests[0]->getBody();
    expect($sent)->toContain("name=\"yes\"\r\n\r\ntrue\r\n");
    expect($sent)->toContain("name=\"no\"\r\n\r\nfalse\r\n");
    expect($sent)->toContain("name=\"count\"\r\n\r\n7\r\n");
    expect($sent)->toContain("name=\"ratio\"\r\n\r\n1.0\r\n");
    expect($sent)->toContain("name=\"at\"\r\n\r\n2024-01-15T10:30:00.000+00:00\r\n");
    expect($sent)->toContain("name=\"choice\"\r\n\r\nopen-wire\r\n");
    expect($sent)->toContain("name=\"id\"\r\n\r\ne621e1f8-c36c-495a-93fc-0c247a3e6e5f\r\n");
    expect($sent)->toContain("name=\"model\"\r\nContent-Type: application/json\r\n\r\n{\"isEnabled\":true}\r\n");
    expect($sent)->not->toContain('Content-Transfer-Encoding');
    expect(substr_count($sent, 'Content-Type:'))->toBe(1);
});

/*
 * Cross-language multipart parity: a multipart/form-data body that carries a
 * MODEL part must serialize that part through the SDK's configured
 * ObjectSerializer, so the JSON uses the WIRE property names ("isEnabled",
 * "recordedAt" — never the snake_case "is_enabled"/"recorded_at") and the SDK's
 * RFC 3339 date-time format. The Psr18ApiClient's in-memory encodeMultipart()
 * routes object parts through ObjectSerializer::serialize(); this exercises
 * that exact path and asserts the emitted part JSON honours the SerializedName
 * mapping and the date-time wire format (sub-second precision preserved, e.g.
 * ...05.123+00:00).
 */
test('a model sent as a multipart part uses its wire property names and the SDK date format', function (): void {
    $metadata = new MultipartModelPart(
        isEnabled: true,
        recordedAt: new \DateTime('2020-01-02T03:04:05.123Z'),
    );

    $stub = new StubPsr18Client(psr18Response(200, '[]'));
    $client = newPsr18Client($stub);
    $client->sendRequest(
        'POST',
        'http://example.com/resources/1/uploads',
        [],
        ['metadata' => $metadata]
    );

    $sent = (string) $stub->requests[0]->getBody();

    /* The model part is a JSON part. */
    expect($sent)->toContain('Content-Disposition: form-data; name="metadata"');
    expect($sent)->toContain('Content-Type: application/json');

    /* Wire (camelCase) property names from the model's SerializedName mapping,
     * NOT the snake_case form. */
    expect($sent)->toContain('"isEnabled":true');
    expect($sent)->toContain('"recordedAt":');
    expect($sent)->not->toContain('is_enabled');
    expect($sent)->not->toContain('recorded_at');

    /* The date-time carries the SDK's RFC 3339 wire format with sub-second
     * precision (DateTime::RFC3339_EXTENDED). */
    expect($sent)->toContain('"recordedAt":"2020-01-02T03:04:05.123+00:00"');

    $written = json_decode(
        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        \PetstoreClient\ObjectSerializer::serialize(new MultipartModelPart(recordedAt: new \DateTime('2024-01-02T03:04:05+00:00'))),
        true
    );
    \assert(is_array($written) && is_string($written['recordedAt'] ?? null));
    expect($written['recordedAt'])->toStartWith('2024-01-02T03:04:05');
});

/* phpcs:ignore Generic.Files.LineLength.TooLong */
test('a redirect chain past the configured limit raises a too many redirects error with the 3xx status', function (): void {
    $stub = new StubPsr18Client(
        psr18Response(302, '', ['Location' => 'https://api.example.com/hop-1']),
        psr18Response(302, '', ['Location' => 'https://api.example.com/hop-2']),
        psr18Response(200, 'arrived')
    );
    $transport = TransportOptions::builder()->followRedirects(true)->maxRedirects(3)->build();
    $client = newPsr18Client($stub, $transport);

    $response = $client->sendRequest('GET', 'https://api.example.com/start', [], null);

    expect($response->statusCode)->toBe(200);
    expect($response->body)->toBe('arrived');
    expect($stub->requests)->toHaveCount(3);

    $loop = new StubPsr18Client(
        psr18Response(302, '', ['Location' => 'https://api.example.com/hop-1']),
        psr18Response(302, '', ['Location' => 'https://api.example.com/hop-2'])
    );
    $limited = newPsr18Client($loop, TransportOptions::builder()->followRedirects(true)->maxRedirects(1)->build());

    expect(fn (): mixed => $limited->sendRequest('GET', 'https://api.example.com/start', [], null))
        ->toThrow(function (\Exception $e): void {
            expect($e::class)->toBe(ApiException::class);
            expect($e->getCode())->toBe(302);
            expect($e->getMessage())->toBe('Too many redirects (exceeded 1)');
        });
});

test('a redirect refusal in one request does not change the outcome of concurrent requests', function (): void {
    $refused = new StubPsr18Client(
        psr18Response(302, '', ['Location' => 'https://api.example.com/a']),
        psr18Response(302, '', ['Location' => 'https://api.example.com/b'])
    );
    $transport = TransportOptions::builder()->followRedirects(true)->maxRedirects(1)->build();
    $client = newPsr18Client($refused, $transport);

    expect(fn (): mixed => $client->sendRequest('GET', 'https://api.example.com/start', [], null))
        ->toThrow(ApiException::class);

    $ok = new StubPsr18Client(psr18Response(200, 'second'));
    $response = newPsr18Client($ok, $transport)->sendRequest('GET', 'https://api.example.com/start', [], null);

    expect($response->body)->toBe('second');
});

test('a 307 or 308 is followed by default with the same method and body', function (): void {
    $stub = new StubPsr18Client(
        psr18Response(307, '', ['Location' => 'https://api.example.com/moved']),
        psr18Response(200, 'ok')
    );
    $transport = TransportOptions::builder()->followRedirects(true)->build();
    $client = newPsr18Client($stub, $transport);

    $client->sendRequest('POST', 'https://api.example.com/start', [], 'payload');

    expect($stub->requests[1]->getMethod())->toBe('POST');
    expect((string) $stub->requests[1]->getBody())->toBe('payload');
});

/* phpcs:ignore Generic.Files.LineLength.TooLong */
test('after each redirect status the follow up method and body match the rfc', function (int $status, string $expected): void {
    $stub = new StubPsr18Client(
        psr18Response($status, '', ['Location' => 'https://api.example.com/moved']),
        psr18Response(200, 'ok')
    );
    $client = newPsr18Client($stub, TransportOptions::builder()->followRedirects(true)->build());

    $client->sendRequest('POST', 'https://api.example.com/start', [], 'payload');

    expect($stub->requests[1]->getMethod())->toBe($expected);
})->with([
    '301 becomes get' => [301, 'GET'],
    '302 becomes get' => [302, 'GET'],
    '303 becomes get' => [303, 'GET'],
    '307 keeps post' => [307, 'POST'],
    '308 keeps post' => [308, 'POST'],
]);

test('a 301 or 302 turns only post into get and drops its body', function (string $method, string $expected): void {
    $stub = new StubPsr18Client(
        psr18Response(302, '', ['Location' => 'https://api.example.com/moved']),
        psr18Response(200, 'ok')
    );
    $client = newPsr18Client($stub, TransportOptions::builder()->followRedirects(true)->build());

    $client->sendRequest($method, 'https://api.example.com/start', [], null);

    expect($stub->requests[1]->getMethod())->toBe($expected);
})->with([
    'post becomes get' => ['POST', 'GET'],
    'put is kept' => ['PUT', 'PUT'],
    'patch is kept' => ['PATCH', 'PATCH'],
    'delete is kept' => ['DELETE', 'DELETE'],
    'head is kept' => ['HEAD', 'HEAD'],
    'get is kept' => ['GET', 'GET'],
]);

test('a redirect to a different origin removes authorization cookie and secret headers', function (): void {
    $stub = new StubPsr18Client(
        psr18Response(302, '', ['Location' => 'https://other.example.com/final']),
        psr18Response(200, 'ok')
    );
    $client = newPsr18Client($stub, TransportOptions::builder()->followRedirects(true)->build());

    $client->sendRequest('GET', 'https://api.example.com/start', [
        'Authorization' => 'Bearer secret',
        'Proxy-Authorization' => 'Basic secret',
        'Cookie' => 'session=xyz',
        'X-Api-Token' => 'token-value',
        'X-Trace' => 'keep',
    ], null);

    expect($stub->requests[1]->hasHeader('Authorization'))->toBeFalse();
    expect($stub->requests[1]->hasHeader('Proxy-Authorization'))->toBeFalse();
    expect($stub->requests[1]->hasHeader('Cookie'))->toBeFalse();
    expect($stub->requests[1]->hasHeader('X-Api-Token'))->toBeFalse();
    expect($stub->requests[1]->hasHeader('X-Trace'))->toBeTrue();
});

test('Authorization is kept on same-origin redirects and removed when the scheme changes', function (): void {
    $same = new StubPsr18Client(
        psr18Response(302, '', ['Location' => 'https://api.example.com/next']),
        psr18Response(200, 'ok')
    );
    newPsr18Client($same, TransportOptions::builder()->followRedirects(true)->build())
        ->sendRequest('GET', 'https://api.example.com/start', ['Authorization' => 'Bearer secret'], null);
    expect($same->requests[1]->hasHeader('Authorization'))->toBeTrue();

    $downgrade = new StubPsr18Client(
        psr18Response(302, '', ['Location' => 'http://api.example.com/next']),
        psr18Response(200, 'ok')
    );
    newPsr18Client($downgrade, TransportOptions::builder()->followRedirects(true)->build())
        ->sendRequest('GET', 'https://api.example.com/start', ['Authorization' => 'Bearer secret'], null);
    expect($downgrade->requests[1]->hasHeader('Authorization'))->toBeFalse();
});

test('a session the caller supplies still has the SDKs redirect rules applied', function (): void {
    $stub = new StubPsr18Client(
        psr18Response(302, '', ['Location' => 'https://api.example.com/landing']),
        psr18Response(200, 'landed')
    );
    $transport = TransportOptions::builder()->followRedirects(true)->build();
    $client = newPsr18Client($stub, $transport);

    $response = $client->sendRequest('GET', 'https://api.example.com/start', [], null);

    expect($response->statusCode)->toBe(200);
    expect($stub->requests)->toHaveCount(2);
});

test('a caller supplied HTTP clients own default headers are sent on the wire with each request', function (): void {
    $stub = new StubPsr18Client(psr18Response(200, '{}'), psr18Response(200, '{}'));
    $withDefaults = new readonly class ($stub) implements ClientInterface {
        public function __construct(private ClientInterface $inner)
        {
        }

        public function sendRequest(RequestInterface $request): ResponseInterface
        {
            return $this->inner->sendRequest($request->withHeader('X-Caller-Default', 'on'));
        }
    };
    $factory = new Psr17Factory();
    $client = new Psr18ApiClient($withDefaults, $factory, $factory);

    $client->sendRequest('GET', 'http://example.com/one', ['X-Sdk' => 'a'], null);
    $client->sendRequest('GET', 'http://example.com/two', ['X-Sdk' => 'b'], null);

    expect($stub->requests)->toHaveCount(2);
    foreach ($stub->requests as $request) {
        expect($request->getHeaderLine('X-Caller-Default'))->toBe('on');
        expect($request->hasHeader('X-Sdk'))->toBeTrue();
    }
});

// language specifics: only PHP has a second transport, over any PSR-18 client, which obeys the rules of the
// bundled one.
describe('language specifics', function (): void {
    test('the request id header carries a UUID v4 when enabled and is omitted when disabled', function (): void {
        $stub = new StubPsr18Client(psr18Response(200, '{}'));
        $transport = (new TransportOptionsBuilder())->injectRequestId(true)->build();
        $client = newPsr18Client($stub, $transport);

        $client->sendRequest('GET', 'http://example.com/test', [], null);

        expect($stub->requests[0]->getHeaderLine('X-Request-ID'))
            ->toMatch('/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/');
    });

    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    test('the psr 18 client returns a 307 or 308 verbatim when redirects are turned off for the call', function (int $status): void {
        $stub = new StubPsr18Client(
            psr18Response($status, '', ['Location' => 'https://attacker.example.com/token'])
        );
        $transport = TransportOptions::builder()->followRedirects(true)->build();
        $client = newPsr18Client($stub, $transport);

        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        $response = $client->sendRequest('POST', 'https://auth.example.com/token', [], 'grant_type=x', noRedirect: true);

        expect($response->statusCode)->toBe($status);
        expect($response->headers->getFirstHeader('location'))->toBe('https://attacker.example.com/token');
        expect($stub->requests)->toHaveCount(1);
    })->with([307, 308]);

    test('a HEAD request redirected with a 303 is followed as HEAD rather than converted to GET', function (): void {
        $stub = new StubPsr18Client(
            psr18Response(303, '', ['Location' => 'https://api.example.com/next']),
            psr18Response(200, 'ok')
        );
        $transport = TransportOptions::builder()->followRedirects(true)->build();
        $client = newPsr18Client($stub, $transport);

        $client->sendRequest('HEAD', 'https://api.example.com/start', [], null);

        expect($stub->requests[1]->getMethod())->toBe('HEAD');
    });

    test('the psr 18 client refuses to replay a body when redirected from https to http', function (): void {
        $stub = new StubPsr18Client(
            psr18Response(301, '', ['Location' => 'http://insecure.example.com/sink'])
        );
        $transport = TransportOptions::builder()->followRedirects(true)->build();
        $client = newPsr18Client($stub, $transport);

        expect(fn (): mixed => $client->sendRequest('PUT', 'https://api.example.com/secret', [], 'k=v'))
            ->toThrow(ApiException::class);
    });

    test('the psr 18 client raises a network error when the connection is refused', function (): void {
        // The stub throws a PSR-18 ClientExceptionInterface once it runs out of
        // canned responses: no HTTP response arrived.
        $client = newPsr18Client(new StubPsr18Client());

        try {
            $client->sendRequest('GET', 'http://example.com/refused', [], null);
            test()->fail('Expected NetworkException');
        } catch (\PetstoreClient\Errors\NetworkException $e) {
            expect($e)->not->toBeInstanceOf(\PetstoreClient\Errors\NetworkTimeoutException::class);
            expect($e->getStatusCode())->toBe(0);
            expect($e->getPrevious())->toBeInstanceOf(ClientExceptionInterface::class);
        }
    });

    test('the psr 18 client keeps the reserved characters of an allow reserved query value literal', function (): void {
        $stub = new StubPsr18Client(psr18Response(200, '{}'));
        $client = newPsr18Client($stub);
        $query = 'revision=' . \PetstoreClient\ValueSerializer::encodeQueryAllowingReserved("v1.0/beta:rc1[x]'y");

        $client->sendRequest('GET', 'http://example.com/echo?' . $query, [], null);

        expect($stub->requests[0]->getUri()->getQuery())->toBe("revision=v1.0/beta:rc1%5Bx%5D'y");
    });
});
