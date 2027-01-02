<?php

declare(strict_types=1);

use PetstoreClient\ResponseHeaders;
use PetstoreClient\CallHookChain;
use PetstoreClient\CallInfo;
use PetstoreClient\CallOutcome;
use PetstoreClient\LoggingCallHook;
use PetstoreClient\PreciseDuration;
use PetstoreClient\RetryInfo;
use PetstoreClient\SystemClock;
use PetstoreClient\Test\RecordingCallHook;
use Psr\Log\AbstractLogger;
use Psr\Log\LoggerInterface;

function chainTestInfo(): CallInfo
{
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    return new CallInfo('listThings', 'GET', '/things', 'https://api.example.com/things', 'api.example.com', new SystemClock());
}

test('the call information and the outcome given to a call hook cannot be changed', function (): void {
    $clock = new SystemClock();
    $info = new CallInfo('getItem', 'GET', '/items/{id}', 'https://api.example.com/items/7', 'api.example.com', $clock);
    $duration = new PreciseDuration();
    $duration->f = 0.25;
    $outcome = new CallOutcome(200, new ResponseHeaders([]), null, $duration);

    foreach ([$info, $outcome] as $value) {
        foreach ((new \ReflectionClass($value))->getProperties(\ReflectionProperty::IS_PUBLIC) as $property) {
            expect(fn () => $property->setValue($value, $property->getValue($value)))->toThrow(\Error::class);
        }
    }
    expect($info->operationId)->toBe('getItem');
    expect($info->method)->toBe('GET');
    expect($info->urlTemplate)->toBe('/items/{id}');
    expect($info->url)->toBe('https://api.example.com/items/7');
    expect($info->serverAddress)->toBe('api.example.com');
    expect($info->clock)->toBe($clock);
    expect($outcome->statusCode)->toBe(200);
    expect($outcome->headers?->lines())->toBe([]);
    expect($outcome->error)->toBeNull();
    expect($outcome->duration->f)->toBe(0.25);
});

test('chained hooks start in order finish their observers in reverse and skip a no op hook', function (): void {
    /** @var \ArrayObject<int, string> $log */
    $log = new \ArrayObject();
    $first = new RecordingCallHook(name: 'a', log: $log);
    $second = new RecordingCallHook(name: 'b', log: $log);
    $silent = new RecordingCallHook(observe: false, name: 'silent', log: $log);
    $third = new RecordingCallHook(name: 'c', log: $log);
    $headers = [];

    $observer = CallHookChain::chain($first, $second, $silent, $third)->start(chainTestInfo(), $headers);
    expect($observer)->not->toBeNull();
    $observer?->finish(new CallOutcome(200, new ResponseHeaders([]), null, new PreciseDuration()));

    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect($log->getArrayCopy())->toBe(['start:a', 'start:b', 'start:silent', 'start:c', 'finish:c', 'finish:b', 'finish:a']);
});

/* phpcs:ignore Generic.Files.LineLength.TooLong */
test('a later hook that refuses the call finishes the observers already started and the caller gets its error', function (): void {
    /** @var \ArrayObject<int, string> $log */
    $log = new \ArrayObject();
    $first = new RecordingCallHook(name: 'a', log: $log);
    $failure = new \RuntimeException('refused');
    $refusing = new RecordingCallHook(failOnStart: $failure, name: 'refusing', log: $log);
    $headers = [];

    expect(fn () => CallHookChain::chain($first, $refusing)->start(chainTestInfo(), $headers))
        ->toThrow(\RuntimeException::class, 'refused');
    expect($log->getArrayCopy())->toBe(['start:a', 'start:refusing', 'finish:a']);
    expect($first->outcomes)->toHaveCount(1);
    expect($first->outcomes[0]->statusCode)->toBe(0);
    expect($first->outcomes[0]->error)->toBe($failure);
});

test('a chain of call hooks is itself a call hook', function (): void {
    expect(CallHookChain::chain())->toBeInstanceOf(\PetstoreClient\CallHook::class);
});

test('a call hook chain refuses a null hook list', function (): void {
    expect(fn (): object => newUnchecked(CallHookChain::class, [null]))->toThrow(\TypeError::class);
});

test('a call hook chain returns no observer when no hook returns one', function (): void {
    $headers = [];

    $observer = CallHookChain::chain(new RecordingCallHook(observe: false))->start(chainTestInfo(), $headers);

    expect($observer)->toBeNull();
});

test('a hook sees the headers as edited by the hooks before it', function (): void {
    $addOne = new RecordingCallHook(edit: static fn (array $headers): array => $headers + ['X-One' => '1']);
    $addTwo = new RecordingCallHook(edit: static fn (array $headers): array => $headers + ['X-Two' => '2']);
    $headers = ['X-Base' => 'b'];

    CallHookChain::chain($addOne, $addTwo)->start(chainTestInfo(), $headers);

    expect($headers)->toBe(['X-Base' => 'b', 'X-One' => '1', 'X-Two' => '2']);
    expect($addTwo->headersSeen[0])->toBe(['X-Base' => 'b', 'X-One' => '1']);
});

/**
 * A PSR-3 logger that adds the level and the context of each record to a list.
 *
 * @param \ArrayObject<int, array{mixed, array<mixed>}> $records
 */
function recordingLogger(\ArrayObject $records): LoggerInterface
{
    return new class ($records) extends AbstractLogger {
        /** @param \ArrayObject<int, array{mixed, array<mixed>}> $records */
        public function __construct(private readonly \ArrayObject $records)
        {
        }

        /** @param array<mixed> $context */
        public function log($level, string|\Stringable $message, array $context = []): void
        {
            $this->records->append([$level, $context]);
        }
    };
}

/**
 * The records of the logging hook around a failed call with a query string, a credential and a cookie.
 *
 * @return array<int, array{mixed, array<mixed>}>
 */
function loggedCall(): array
{
    /** @var \ArrayObject<int, array{mixed, array<mixed>}> $records */
    $records = new \ArrayObject();
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    $info = new CallInfo('getItem', 'GET', '/items/{id}', 'https://api.example.com/items/7?key=hidden-value', 'api.example.com', new SystemClock(), ['items']);
    $headers = [
        'Authorization' => 'Bearer hidden-value',
        'traceparent' => '00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01',
    ];
    $response = new ResponseHeaders([
        'Content-Type' => 'application/json; charset=utf-8',
        'Content-Length' => '12',
        'X-Request-Id' => 'req-1',
        'Set-Cookie' => 'session=hidden-value',
    ]);
    (new LoggingCallHook(recordingLogger($records)))->start($info, $headers)
        ->finish(new CallOutcome(404, $response, new \RuntimeException('hidden-value'), new PreciseDuration(), 9));

    return $records->getArrayCopy();
}

test('the logging hook writes one debug record with the agreed fields', function (): void {
    $records = loggedCall();

    expect($records)->toHaveCount(1);
    expect($records[0][0])->toBe('debug');
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect(implode(',', array_keys($records[0][1])))->toBe('operation.name,operation.tags,http.request.method,server.address,url.template,http.response.status_code,http.client.request.duration,http.request.attempts,http.request.body.size,http.response.body.size,http.response.content_type,error.type,http.response.request_id,trace_id');
});

test('no record of the logging hook holds a query string a header value or a credential', function (): void {
    expect(json_encode(loggedCall(), JSON_THROW_ON_ERROR))->not->toContain('hidden-value');
});

test('the logging hook writes one warning record for a retry', function (): void {
    /** @var \ArrayObject<int, array{mixed, array<mixed>}> $records */
    $records = new \ArrayObject();
    $headers = [];

    (new LoggingCallHook(recordingLogger($records)))->start(chainTestInfo(), $headers)
        ->retry(new RetryInfo(1, PreciseDuration::ofMicroseconds(500000), 429, null));

    expect($records)->toHaveCount(1);
    [$level, $context] = $records->getArrayCopy()[0];
    expect($level)->toBe('warning');
    expect([$context['retry.reason'], $context['retry.attempt'], $context['retry.delay']])
        ->toBe(['rate_limit', 1, 0.5]);
});

test('a chain of no hooks does nothing', function (): void {
    $headers = [];

    $observer = CallHookChain::chain()->start(chainTestInfo(), $headers);

    expect($observer)->toBeNull();
    expect($headers)->toBe([]);
});

test('a failing observer does not stop the other observers from finishing', function (): void {
    /** @var \ArrayObject<int, string> $log */
    $log = new \ArrayObject();
    $first = new RecordingCallHook(name: 'a', log: $log);
    $failing = new RecordingCallHook(failOnFinish: new \RuntimeException('observer'), name: 'b', log: $log);
    $last = new RecordingCallHook(name: 'c', log: $log);
    $headers = [];

    $observer = (new CallHookChain($first, $failing, $last))->start(chainTestInfo(), $headers);
    $observer?->finish(new CallOutcome(200, new ResponseHeaders([]), null, new PreciseDuration()));

    expect($log->getArrayCopy())->toContain('finish:c');
    expect($log->getArrayCopy())->toContain('finish:a');
});
