<?php

declare(strict_types=1);

use PetstoreClient\HeaderSelector;
use PetstoreClient\ValueSerializer;

beforeEach(function (): void {
    $this->headerSelector = new HeaderSelector();
});

// isJsonMime tests

test('returns true for application json with a charset', function (): void {
    expect($this->headerSelector->isJsonMime('application/json; charset=UTF-8'))->toBeTrue();
});

test('JSON media types are recognised and other media types are not', function (): void {
    expect($this->headerSelector->isJsonMime('application/json'))->toBeTrue();
    expect($this->headerSelector->isJsonMime('application/json; charset=utf-8'))->toBeTrue();
    expect($this->headerSelector->isJsonMime('application/vnd.api+json'))->toBeTrue();
    expect($this->headerSelector->isJsonMime('application/xml'))->toBeFalse();
    expect($this->headerSelector->isJsonMime('text/plain'))->toBeFalse();
    expect($this->headerSelector->isJsonMime(''))->toBeFalse();
    expect($this->headerSelector->isJsonMime('application/octet-stream'))->toBeFalse();
    expect($this->headerSelector->isJsonMime('application/hal+json'))->toBeTrue();
});

test('application json in any letter case is recognised as a json media type', function (): void {
    expect($this->headerSelector->isJsonMime('APPLICATION/JSON'))->toBeTrue();
});

test('returns true for vendor JSON types', function (): void {
    expect($this->headerSelector->isJsonMime('application/vnd.api+json'))->toBeTrue();
    expect($this->headerSelector->isJsonMime('application/vnd.company+json'))->toBeTrue();
    expect($this->headerSelector->isJsonMime('application/hal+json'))->toBeTrue();
});

test('returns false for text html', function (): void {
    expect($this->headerSelector->isJsonMime('text/html'))->toBeFalse();
});

test('returns false for application xml', function (): void {
    expect($this->headerSelector->isJsonMime('application/xml'))->toBeFalse();
});

test('returns false for application octet stream', function (): void {
    expect($this->headerSelector->isJsonMime('application/octet-stream'))->toBeFalse();
});

test('returns false for empty string', function (): void {
    expect($this->headerSelector->isJsonMime(''))->toBeFalse();
});

test('a null media type is not a JSON media type', function (): void {
    expect($this->headerSelector->isJsonMime(null))->toBeFalse();
});

test('a media type is matched without its parameters and in any letter case', function (): void {
    expect(ValueSerializer::partContentType('note', ' Text/Plain ; charset=utf-8', ['text/plain']))
        ->toBe(' Text/Plain ; charset=utf-8');
    expect($this->headerSelector->isJsonMime('Application/JSON ; Charset=UTF-8'))->toBeTrue();
    expect($this->headerSelector->isJsonMime(' Text/Plain ; charset=utf-8'))->toBeFalse();
});

// selectHeaders tests

test('the Content-Type defaults to application/json when none is given', function (): void {
    $headers = $this->headerSelector->selectHeaders(['application/json'], null, false);
    expect($headers['Content-Type'])->toEqual('application/json');
});

test('does not set Accept header for null accepts', function (): void {
    $headers = $this->headerSelector->selectHeaders(null, 'application/json', false);
    expect($headers)->not->toHaveKey('Accept');
});

test('sets Accept header when accepts provided', function (): void {
    $headers = $this->headerSelector->selectHeaders(
        ['application/json'],
        'application/json',
        false
    );
    expect($headers['Accept'])->toEqual('application/json');
});

test('does not set Accept header for empty accepts', function (): void {
    $headers = $this->headerSelector->selectHeaders(
        [],
        'application/json',
        false
    );
    expect($headers)->not->toHaveKey('Accept');
});

test('returns empty string for empty accept array', function (): void {
    $accept = new \ReflectionMethod(HeaderSelector::class, 'selectAcceptHeader');
    expect($accept->invoke($this->headerSelector, []))->toBe('');

    $headers = $this->headerSelector->selectHeaders(
        [],
        'application/json',
        false
    );
    expect($headers)->not->toHaveKey('Accept');
});

test('sets Content-Type header when not multipart', function (): void {
    $headers = $this->headerSelector->selectHeaders(
        ['application/json'],
        'application/json',
        false
    );
    expect($headers['Content-Type'])->toEqual('application/json');
});

test('does not set Content-Type header when multipart', function (): void {
    $headers = $this->headerSelector->selectHeaders(
        ['application/json'],
        'application/json',
        true
    );
    expect($headers)->not->toHaveKey('Content-Type');
});

test('defaults Content-Type to application json when empty', function (): void {
    $headers = $this->headerSelector->selectHeaders(
        ['application/json'],
        '',
        false
    );
    expect($headers['Content-Type'])->toEqual('application/json');
});

// selectAcceptHeader tests (via selectHeaders)

test('returns single accept as is', function (): void {
    $headers = $this->headerSelector->selectHeaders(
        ['application/json'],
        'application/json',
        false
    );
    expect($headers['Accept'])->toEqual('application/json');
});

test('returns single non JSON accept as is', function (): void {
    $headers = $this->headerSelector->selectHeaders(
        ['text/html'],
        'application/json',
        false
    );
    expect($headers['Accept'])->toEqual('text/html');
});

test('joins media types in declaration order with a comma', function (): void {
    $headers = $this->headerSelector->selectHeaders(
        ['image/jpeg', 'image/png', 'application/json'],
        'application/json',
        false
    );
    expect($headers['Accept'])->toEqual('image/jpeg, image/png, application/json');
});

test('does not reorder or prioritize JSON types', function (): void {
    $headers = $this->headerSelector->selectHeaders(
        ['text/html', 'application/vnd.api+json', 'application/json'],
        'application/json',
        false
    );
    expect($headers['Accept'])->toEqual('text/html, application/vnd.api+json, application/json');
});

test('the Accept header lists media types without quality weights', function (): void {
    $headers = $this->headerSelector->selectHeaders(
        ['text/html', 'application/json'],
        'application/json',
        false
    );
    expect($headers['Accept'])->toEqual('text/html, application/json');
    expect($headers['Accept'])->not->toContain(';q=');
});

test('should join non JSON types in declaration order', function (): void {
    $headers = $this->headerSelector->selectHeaders(
        ['text/html', 'text/plain'],
        'application/json',
        false
    );
    expect($headers['Accept'])->toEqual('text/html, text/plain');
});

test('filters out empty entries', function (): void {
    $headers = $this->headerSelector->selectHeaders(
        ['', 'image/jpeg', '', 'image/png'],
        'application/json',
        false
    );
    expect($headers['Accept'])->toEqual('image/jpeg, image/png');
});

test('filters out empty and blank entries', function (): void {
    $headers = $this->headerSelector->selectHeaders(
        ['', 'application/json'],
        'application/json',
        false
    );
    expect($headers['Accept'])->toEqual('application/json');
});

test('drops whitespace only entries', function (): void {
    $headers = $this->headerSelector->selectHeaders(
        ['   ', 'application/json'],
        'application/json',
        false
    );
    expect($headers['Accept'])->toEqual('application/json');
});

test('the Accept header is empty when every entry is blank', function (): void {
    $method = new \ReflectionMethod($this->headerSelector, 'selectAcceptHeader');

    expect($method->invoke($this->headerSelector, ['', '   ']))->toBe('');
});
