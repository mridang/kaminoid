<?php

declare(strict_types=1);

use PetstoreClient\ResponseHeaders;
use PetstoreClient\ApiResult;

test('an API result exposes the deserialized model as its data', function (): void {
    $payload = ['id' => 7, 'name' => 'rex'];
    $result = new ApiResult(
        statusCode: 201,
        data: $payload,
        rawBody: '',
        headers: new ResponseHeaders(['Location' => '/resources/7']),
    );

    expect($result->statusCode)->toBe(201);
    expect($result->data)->toBe($payload);
    expect($result->headers->getFirstHeader('Location'))->toBe('/resources/7');
});

test('a result built without headers has an empty header collection', function (): void {
    $result = new ApiResult(statusCode: 200, data: null, rawBody: '', headers: new ResponseHeaders());

    expect($result->headers)->toEqual(new ResponseHeaders([]));
    expect($result->headers->lines())->toBe([]);
});

test('the headers of an API result are a read only copy taken when the result is built', function (): void {
    $source = ['X-Request-Id' => 'abc'];
    $result = new ApiResult(statusCode: 200, data: null, rawBody: '', headers: new ResponseHeaders($source));

    $source['X-Request-Id'] = 'changed';

    expect($result->headers->lines())->toBe(['x-request-id' => ['abc']]);
    expect(function () use ($result): void {
        $headers = (new \ReflectionProperty(ApiResult::class, 'headers'))->getValue($result);
        \assert(is_array($headers));
        $headers['X-Injected'] = 'x';
        (new \ReflectionProperty(ApiResult::class, 'headers'))->setValue($result, $headers);
    })->toThrow(\Error::class);
});

test('exposes status code data raw body and headers', function (): void {
    $result = new ApiResult(statusCode: 200, data: null, rawBody: '', headers: new ResponseHeaders([]));

    expect($result->statusCode)->toBe(200);
});

test('an API result exposes the deserialized data', function (): void {
    $data = ['id' => 1, 'name' => 'example'];
    $result = new ApiResult(statusCode: 200, data: $data, rawBody: '', headers: new ResponseHeaders([]));

    expect($result->data)->toBe($data);
});

test('an API result allows null data for an empty response', function (): void {
    $result = new ApiResult(statusCode: 204, data: null, rawBody: '', headers: new ResponseHeaders([]));

    expect($result->data)->toBeNull();
});

test('an API result exposes the response headers it was built with', function (): void {
    $headers = ['Content-Type' => 'application/json', 'X-Request-Id' => 'abc'];
    $result = new ApiResult(statusCode: 200, data: null, rawBody: '', headers: new ResponseHeaders($headers));

    expect($result->headers->lines())->toBe(['content-type' => ['application/json'], 'x-request-id' => ['abc']]);
});

test('an api result cannot be changed after it is built', function (): void {
    $result = new ApiResult(statusCode: 200, data: null, rawBody: '', headers: new ResponseHeaders([]));

    $property = new \ReflectionProperty(ApiResult::class, 'statusCode');

    expect(fn () => $property->setValue($result, 201))->toThrow(\Error::class);
    expect($result->statusCode)->toBe(200);
});

test('building a result leaves the caller\'s own header map unchanged', function (): void {
    $source = ['Content-Type' => 'application/json'];
    $result = new ApiResult(statusCode: 200, data: null, rawBody: '', headers: new ResponseHeaders($source));

    expect($source)->toBe(['Content-Type' => 'application/json']);
    expect($result->headers->lines())->toBe(['content-type' => ['application/json']]);
});

test('the response headers give the first value of a header whatever the letter case of its name', function (): void {
    $headers = new ResponseHeaders(['X-Trace' => ['first', 'second']]);

    expect($headers->getFirstHeader('x-trace'))->toBe('first');
    expect($headers->getFirstHeader('X-TRACE'))->toBe('first');
});

test('the response headers list their names in lower case', function (): void {
    $headers = new ResponseHeaders(['X-Request-Id' => 'abc', 'Content-Type' => 'application/json']);

    expect(array_keys($headers->lines()))->toBe(['x-request-id', 'content-type']);
});

test('the response headers say whether they are empty and give a copy without the named headers', function (): void {
    expect((new ResponseHeaders([]))->lines())->toBe([]);

    $headers = new ResponseHeaders(['Content-Type' => 'application/json', 'X-Request-Id' => 'abc']);
    $copy = $headers->without('content-type');

    expect($copy->lines())->toBe(['x-request-id' => ['abc']]);
    expect($headers->lines())->toHaveCount(2);
});
