<?php

declare(strict_types=1);

namespace {

    use PetstoreClient\ObjectSerializer;

    use PetstoreClient\Test\SerializerProbe;
    use PetstoreClient\Test\WireValueProbeEnum;
    use PetstoreClient\ExplodedFields;
    use PetstoreClient\ValueSerializer;

// -- path location --

    test('a date-time inside a JSON query parameter keeps its wire date-time form', function (): void {
        $json = '{"recordedAt":"2024-01-02T03:04:05+00:00"}';
        $encoded = ValueSerializer::serialize($json, 'query', 'string');
        assert(is_string($encoded));
        expect(rawurldecode($encoded))->toBe($json);
    });

    test('an already percent encoded value is encoded again', function (): void {
        expect(ValueSerializer::serialize('a%20b', 'path', 'string'))->toBe('a%2520b');
        expect(ValueSerializer::serialize('50%', 'path', 'string'))->toBe('50%25');
    });

    test('path is segment encoded once', function (): void {
        expect(ValueSerializer::serialize('a/b c', 'path', 'string'))->toBe('a%2Fb%20c');
    });

    test('a tilde is kept literal in a path parameter value', function (): void {
        expect(ValueSerializer::serialize('a~b', 'path', 'string'))->toBe('a~b');
        expect(ValueSerializer::serialize('~', 'path', 'string'))->toBe('~');
    });

    test('a json content value in a cookie is fully percent encoded', function (): void {
        expect(ValueSerializer::encodeContentCookie('{"a":1.5}'))->toBe('%7B%22a%22%3A1%2E5%7D');
    });

    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    test('a cookie parameter carrying a json model is fully percent encoded colons and dots included', function (): void {
        $rendered = ValueSerializer::encodeContentCookie('{"a":1.5}');

        expect($rendered)->toBe('%7B%22a%22%3A1%2E5%7D');
    });

    test('a content cookie keeps only unreserved characters literal and encodes the dot too', function (): void {
        expect(ValueSerializer::encodeContentCookie('AZaz09-_~'))->toBe('AZaz09-_~');
        expect(ValueSerializer::encodeContentCookie('.'))->toBe('%2E');
        expect(ValueSerializer::encodeContentCookie("!'()*,"))->toBe('%21%27%28%29%2A%2C');
        expect(ObjectSerializer::stringify(new \DateInterval('PT1H')))->toBe('3600s');
    });

    test('string with spaces is URL encoded', function (): void {
        expect(ValueSerializer::serialize('hello world', 'path', 'string'))->toBe('hello%20world');
    });

    test('string with slash is URL encoded', function (): void {
        expect(ValueSerializer::serialize('a/b', 'path', 'string'))->toBe('a%2Fb');
    });

    test('integer returns string for a path value', function (): void {
        expect(ValueSerializer::serialize(42, 'path', 'integer'))->toBe('42');
    });

    test('boolean true returns true for a path value', function (): void {
        expect(ValueSerializer::serialize(true, 'path', 'boolean'))->toBe('true');
    });

    test('boolean false returns false for a path value', function (): void {
        expect(ValueSerializer::serialize(false, 'path', 'boolean'))->toBe('false');
    });

    test('date in path returns YYYY MM DD', function (): void {
        // Per W3/N3: format: date in path emits YYYY-MM-DD (no time).
        $dt = new \DateTime('2024-01-15T10:30:45+00:00');
        expect(ValueSerializer::serialize($dt, 'path', 'date'))->toBe('2024-01-15');
    });

    test('local Date via serialize Styled simple path returns YYYY MM DD', function (): void {
        $dt = new \DateTime('2024-01-15T10:30:45+00:00');
        expect(ValueSerializer::serializeStyled('d', $dt, 'path', 'date', null, 'simple', false))->toBe('2024-01-15');
    });

    test('path styled simple keeps dots inside a value', function (): void {
        expect(ValueSerializer::serializeStyled('id', 'a..b', 'path', 'string', null, 'simple', false))->toBe('a..b');
        expect(ValueSerializer::serializeStyled('id', '..', 'path', 'string', null, 'label', false))->toBe('...');
        expect(ValueSerializer::serializeStyled('id', '.', 'path', 'string', null, 'matrix', false))->toBe(';id=.');
        expect(ValueSerializer::serializeStyled('id', '..', 'path', 'string', null, 'matrix', false))->toBe(';id=..');
        expect(fn () => ValueSerializer::serializeStyled('id', '.', 'path', 'string', null, 'label', false))
        ->toThrow(\InvalidArgumentException::class, "Path parameter 'id' must not be '.' or '..'");
    });

    test('a date time query or path parameter keeps its full time and offset not just the date', function (): void {
        $dt = new \DateTime('2024-01-15T10:30:45+00:00');
        $result = ValueSerializer::serialize($dt, 'path', '\\DateTime');
        expect($result)->toBeString();
        expect($result)->toContain('2024-01-15');
        expect($result)->toContain('10');
        expect(ValueSerializer::serialize($dt, 'query', '\\DateTime'))->toContain('10:30:45');
    });

// -- query location --

    test('string returns as is for a query value', function (): void {
        expect(ValueSerializer::serialize('hello', 'query', 'string'))->toBe('hello');
    });

    test('integer returns string for a query value', function (): void {
        expect(ValueSerializer::serialize(42, 'query', 'integer'))->toBe('42');
    });

    test('boolean true returns true for a query value', function (): void {
        expect(ValueSerializer::serialize(true, 'query', 'boolean'))->toBe('true');
    });

    test('boolean false returns false for a query value', function (): void {
        expect(ValueSerializer::serialize(false, 'query', 'boolean'))->toBe('false');
    });

    test('array joins with comma by default', function (): void {
        expect(ValueSerializer::serialize(['a', 'b', 'c'], 'query', 'array'))->toBe('a,b,c');
    });

    test('array joins with comma for csv', function (): void {
        expect(ValueSerializer::serialize(['a', 'b', 'c'], 'query', 'array', 'csv'))->toBe('a,b,c');
    });

    test('array joins with space for ssv', function (): void {
        expect(ValueSerializer::serialize(['a', 'b', 'c'], 'query', 'array', 'ssv'))->toBe('a b c');
    });

    test('a space separated query array keeps an empty slot for a null element', function (): void {
        expect(ValueSerializer::serialize(['a', null, 'b'], 'query', 'array', 'ssv'))->toBe('a  b');
    });

    test('array joins with tab for tsv', function (): void {
        expect(ValueSerializer::serialize(['a', 'b', 'c'], 'query', 'array', 'tsv'))->toBe("a\tb\tc");
    });

    test('an array joins with pipe for pipes', function (): void {
        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        expect(ValueSerializer::serializeStyled('colors', ['blue', 'black'], 'query', 'array', 'pipes', 'pipeDelimited', false))->toBe('blue|black');
        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        expect(ValueSerializer::serializeStyled('colors', [WireValueProbeEnum::Open, WireValueProbeEnum::Shut], 'query', 'array', 'pipes', 'pipeDelimited', false))->toBe('open-wire|shut-wire');
        expect(ValueSerializer::serialize(['a', 'b', 'c'], 'query', 'array', 'pipes'))->toBe('a|b|c');
    });

    test('an array returns a list for multi', function (): void {
        expect(ValueSerializer::serialize(['blue', 'black'], 'query', 'array', 'multi'))->toBe(['blue', 'black']);
        expect(ValueSerializer::serialize(['a', 'b', 'c'], 'query', 'array', 'multi'))->toBe(['a', 'b', 'c']);
    });

    test('an array of enum values in the multi format returns a list of the wire values', function (): void {
        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        expect(ValueSerializer::serialize([WireValueProbeEnum::Open, WireValueProbeEnum::Shut], 'query', 'array', 'multi'))->toBe(['open-wire', 'shut-wire']);
    });

    test('empty array returns empty string for csv', function (): void {
        expect(ValueSerializer::serialize([], 'query', 'array'))->toBe('');
    });

    test('empty array returns empty list for multi', function (): void {
        expect(ValueSerializer::serialize([], 'query', 'array', 'multi'))->toBe([]);
    });

    test('single element array returns single value', function (): void {
        expect(ValueSerializer::serialize(['a'], 'query', 'array'))->toBe('a');
    });

    test('array of integers stringifies elements', function (): void {
        expect(ValueSerializer::serialize([1, 2, 3], 'query', 'array'))->toBe('1,2,3');
    });

    test('array of booleans stringifies elements', function (): void {
        expect(ValueSerializer::serialize([true, false], 'query', 'array'))->toBe('true,false');
    });

// -- header location --

    test('null returns an empty string for a header value', function (): void {
        expect(ValueSerializer::serialize(null, 'header', 'string'))->toBe('');
    });

    test('string returns as is for a header value', function (): void {
        expect(ValueSerializer::serialize('hello', 'header', 'string'))->toBe('hello');
    });

    test('integer returns string for a header value', function (): void {
        expect(ValueSerializer::serialize(42, 'header', 'integer'))->toBe('42');
    });

    test('boolean true returns true for a header value', function (): void {
        expect(ValueSerializer::serialize(true, 'header', 'boolean'))->toBe('true');
    });

    test('empty array joins to empty string', function (): void {
        expect(ValueSerializer::serialize([], 'header', 'array'))->toBe('');
    });

    test('array of integers stringifies and joins', function (): void {
        expect(ValueSerializer::serialize([1, 2, 3], 'header', 'array'))->toBe('1,2,3');
    });

// -- cookie location --

    test('string returns as is for a cookie value', function (): void {
        expect(ValueSerializer::serialize('hello', 'cookie', 'string'))->toBe('hello');
    });

// -- form location --

    test('null returns an empty string for a form value', function (): void {
        expect(ValueSerializer::serialize(null, 'form', 'string'))->toBe('');
    });

    test('null returns an empty string for a cookie value', function (): void {
        expect(ValueSerializer::serialize(null, 'cookie', 'string'))->toBe('');
    });

    test('string returns as is for a form value', function (): void {
        expect(ValueSerializer::serialize('hello', 'form', 'string'))->toBe('hello');
    });

    test('integer returns string for a form value', function (): void {
        expect(ValueSerializer::serialize(42, 'form', 'integer'))->toBe('42');
    });

    test('boolean true returns true for a form value', function (): void {
        expect(ValueSerializer::serialize(true, 'form', 'boolean'))->toBe('true');
    });

    test('boolean false returns false for a form value', function (): void {
        expect(ValueSerializer::serialize(false, 'form', 'boolean'))->toBe('false');
    });

// -- serializeStyled: matrix style --

    test('matrix scalar returns semicolon prefixed name value', function (): void {
        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        expect(ValueSerializer::serializeStyled('color', 'blue', 'path', 'string', null, 'matrix', true))->toBe(';color=blue');
    });

    test('a matrix array with explode false joins with comma', function (): void {
        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        expect(ValueSerializer::serializeStyled('color', ['red', 'green'], 'path', 'array', null, 'matrix', false))->toBe(';color=red,green');
        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        expect(ValueSerializer::serializeStyled('color', ['blue', 'black'], 'path', 'array', null, 'matrix', false))->toBe(';color=blue,black');
    });

    test('matrix array with explode true repeats name', function (): void {
        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        expect(ValueSerializer::serializeStyled('color', ['blue', 'black'], 'path', 'array', null, 'matrix', true))->toBe(';color=blue;color=black');
    });

    test('matrix null returns empty string', function (): void {
        expect(ValueSerializer::serializeStyled('color', null, 'path', 'string', null, 'matrix', true))->toBe('');
    });

// -- serializeStyled: label style --

    test('label scalar returns dot prefixed value', function (): void {
        expect(ValueSerializer::serializeStyled('color', 'blue', 'path', 'string', null, 'label', true))->toBe('.blue');
    });

    test('label array with explode false joins with comma', function (): void {
        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        expect(ValueSerializer::serializeStyled('color', ['blue', 'black'], 'path', 'array', null, 'label', false))->toBe('.blue,black');
    });

    test('label array with explode true joins with dot separator', function (): void {
        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        expect(ValueSerializer::serializeStyled('color', ['blue', 'black'], 'path', 'array', null, 'label', true))->toBe('.blue.black');
    });

    test('label null returns empty string', function (): void {
        expect(ValueSerializer::serializeStyled('color', null, 'path', 'string', null, 'label', true))->toBe('');
    });

// -- serializeStyled: spaceDelimited style --

    test('a space delimited array joins with space', function (): void {
        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        expect(ValueSerializer::serializeStyled('sizes', ['S', 'M'], 'query', 'array', 'ssv', 'spaceDelimited', false))->toBe('S M');
        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        expect(ValueSerializer::serializeStyled('color', ['blue', 'black'], 'query', 'array', null, 'spaceDelimited', false))->toBe('blue black');
    });

    test('space Delimited array with explode true returns list', function (): void {
        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        expect(ValueSerializer::serializeStyled('color', ['blue', 'black'], 'query', 'array', null, 'spaceDelimited', true))->toBe(['blue', 'black']);
    });

    test('space Delimited scalar returns stringified value', function (): void {
        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        expect(ValueSerializer::serializeStyled('color', 'blue', 'query', 'string', null, 'spaceDelimited', false))->toBe('blue');
    });

// -- serializeStyled: pipeDelimited style --

    test('pipe Delimited array with explode true returns list', function (): void {
        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        expect(ValueSerializer::serializeStyled('color', ['blue', 'black'], 'query', 'array', null, 'pipeDelimited', true))->toBe(['blue', 'black']);
    });

    test('pipe Delimited scalar returns stringified value', function (): void {
        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        expect(ValueSerializer::serializeStyled('color', 'blue', 'query', 'string', null, 'pipeDelimited', false))->toBe('blue');
    });

// -- serializeStyled: form style with explode --

    test('form array with explode false joins with comma', function (): void {
        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        expect(ValueSerializer::serializeStyled('color', ['blue', 'black'], 'query', 'array', null, 'form', false))->toBe('blue,black');
    });

    test('a form array with explode true returns a list', function (): void {
        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        expect(ValueSerializer::serializeStyled('color', ['blue', 'black'], 'query', 'array', null, 'form', true))->toBe(['blue', 'black']);
    });

    test('an array of enum values in form style joins the wire values with commas', function (): void {
        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        expect(ValueSerializer::serializeStyled('colors', [WireValueProbeEnum::Open, WireValueProbeEnum::Shut], 'query', 'array', null, 'form', false))->toBe('open-wire,shut-wire');
    });

    test('form scalar with explode true returns string not list', function (): void {
        expect(ValueSerializer::serializeStyled('color', 'blue', 'query', 'string', null, 'form', true))->toBe('blue');
    });

    test('form single element array with explode true returns list', function (): void {
        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        expect(ValueSerializer::serializeStyled('color', ['blue'], 'query', 'array', null, 'form', true))->toBe(['blue']);
    });

    test('form null returns null for query location', function (): void {
        expect(ValueSerializer::serializeStyled('color', null, 'query', 'string', null, 'form', true))->toBeNull();
    });

    test('expands an exploded form query value to one entry per property', function (): void {
        $criteria = new SerializerProbe(breed: 'lab', minAge: 3);
        expect(ValueSerializer::serializeStyled('c', $criteria, 'query', 'SerializerProbe', null, 'form', true))
        ->toBe(['breed' => 'lab', 'min_age' => '3']);
        $map = new \Ds\Map(['breed' => 'lab', 'min_age' => 3, 'note' => null]);
        expect(ValueSerializer::serializeStyled('c', $map, 'query', 'object', null, 'form', true))
        ->toBe(['breed' => 'lab', 'min_age' => '3']);
        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        expect(ValueSerializer::serializeStyled('c', ['breed' => 'lab', 'min_age' => 3], 'query', 'object', null, 'form', true))
        ->toBe(['breed' => 'lab', 'min_age' => '3']);
    });

    test('form not exploded is one comma separated key and value list', function (): void {
        $criteria = new SerializerProbe(breed: 'lab', minAge: 3);
        expect(ValueSerializer::serializeStyled('c', $criteria, 'query', 'SerializerProbe', null, 'form', false))
        ->toBe('breed,lab,min_age,3');
        $map = new \Ds\Map(['breed' => 'lab', 'min_age' => 3]);
        expect(ValueSerializer::serializeStyled('c', $map, 'query', 'object', null, 'form', false))
        ->toBe('breed,lab,min_age,3');
        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        expect(ValueSerializer::serializeStyled('c', ['breed' => 'lab', 'min_age' => 3], 'query', 'object', null, 'form', false))
        ->toBe('breed,lab,min_age,3');
    });

    test('serialize Styled writes a simple style object as a header list', function (): void {
        $criteria = new SerializerProbe(breed: 'lab', minAge: 3);
        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        expect(ValueSerializer::serializeStyled('X-Criteria', $criteria, 'header', 'SerializerProbe', null, 'simple', false))
        ->toBe('breed,lab,min_age,3');
        $map = new \Ds\Map(['breed' => 'lab', 'min_age' => 3]);
        expect(ValueSerializer::serializeStyled('X-Criteria', $map, 'header', 'object', null, 'simple', false))
        ->toBe('breed,lab,min_age,3');
        expect(ValueSerializer::serializeStyled('X-Criteria', $map, 'header', 'object', null, 'simple', true))
        ->toBe('breed=lab,min_age=3');
        expect(ValueSerializer::serializeStyled('X-Criteria', $map, 'path', 'object', null, 'simple', true))
        ->toBe('breed=lab,min_age=3');
    });

// -- serializeStyled: simple style backward compatibility --

    test('simple scalar returns stringified value', function (): void {
        expect(ValueSerializer::serializeStyled('id', '5', 'path', 'string', null, 'simple', false))->toBe('5');
    });

    test('simple array joins with comma', function (): void {
        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        expect(ValueSerializer::serializeStyled('id', ['3', '4', '5'], 'path', 'array', null, 'simple', false))->toBe('3,4,5');
    });

    test('simple null returns empty string', function (): void {
        expect(ValueSerializer::serializeStyled('id', null, 'path', 'string', null, 'simple', true))->toBe('');
    });

    test('simple scalar URL encodes path value', function (): void {
        // Gap W1: simple-style path values must be percent-encoded so reserved
        // characters (space, '/', '?', '#') don't leak into the URL.
        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        expect(ValueSerializer::serializeStyled('id', 'hello world', 'path', 'string', null, 'simple', false))->toBe('hello%20world');
    });

// -- serializeStyled: null style falls back to location default --

    test('a null style path parameter behaves like the simple style', function (): void {
        expect(ValueSerializer::serializeStyled('id', '5', 'path', 'string', null, null, false))->toBe('5');
        expect(ValueSerializer::serializeStyled(
            'amount',
            \Brick\Math\BigDecimal::of('1234567890123456789012.50'),
            'query',
            \Brick\Math\BigDecimal::class,
            null,
            'form',
            true
        ))->toBe('1234567890123456789012.50');
    });

    test('an ipv4 or ipv6 parameter is written in the same canonical text as a body field', function (): void {
        expect(ValueSerializer::serializeStyled('color', 'blue', 'query', 'string', null, 'form', true))->toBe('blue');
        expect(ObjectSerializer::stringify('2001:db8::1'))->toBe('2001:db8::1');
    });

    test('empty style falls back to location default', function (): void {
        expect(ValueSerializer::serializeStyled('id', '5', 'path', 'string', null, '', false))->toBe('5');
    });

// -- serializeDeepObject --

    test('basic map returns bracketed keys', function (): void {
        $result = ValueSerializer::serializeDeepObject('filter', ['color' => 'blue', 'size' => 'large']);
        expect($result['filter[color]'])->toBe('blue');
        expect($result['filter[size]'])->toBe('large');
        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        expect(ValueSerializer::serializeDeepObject('expand', ['a', 'b']))->toBe(['expand[0]' => 'a', 'expand[1]' => 'b']);
    });

    test('an object parameter becomes name and value pairs keyed by wire name sorted', function (): void {
        $result = ValueSerializer::serializeDeepObject('filter', ['b' => '2', 'c' => null, 'a' => '1']);

        expect(array_keys($result))->toBe(['filter[a]', 'filter[b]']);
        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        $flat = ValueSerializer::serializeStyled('filter', ['b' => '2', 'c' => null, 'a' => '1'], 'query', 'object', null, 'form', false);
        expect($flat)->toBe('a,1,b,2');
    });

    test('a null deep object parameter serializes to no pairs', function (): void {
        $result = ValueSerializer::serializeDeepObject('filter', null);
        expect($result)->toBe([]);
    });

    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    test('a querystring parameter repeats a key per item applies the encodings and refuses a nested object', function (): void {
        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        $fields = ['term' => 'a b', 'tags' => ['x', 'y'], 'states' => ['on', 'off'], 'path' => 'a/b', 'extra' => [1, 2], 'unset' => null, 'none' => []];
        $result = ValueSerializer::serializeQueryString('q', $fields, ['states' => '|', 'extra' => 'json']);
        expect(array_keys($result))->toBe(['extra', 'path', 'states', 'tags', 'term']);
        expect($result)->toBe([
        'extra' => '[1,2]',
        'path' => ValueSerializer::encodeQueryAllowingReserved('a/b'),
        'states' => 'on|off',
        'tags' => ['x', 'y'],
        'term' => 'a b',
        ]);
        expect(fn (): array => ValueSerializer::serializeQueryString('q', ['inner' => ['deeper' => 1]], []))
        ->toThrow(\PetstoreClient\Errors\SerializationException::class);
    });

    test('a deep Object parameter writes each property as name key', function (): void {
        $result = ValueSerializer::serializeDeepObject('filter', ['type' => 'dog', 'status' => 'active']);
        expect($result)->toBe(['filter[status]' => 'active', 'filter[type]' => 'dog']);
    });

    test('a nested object leaf in a styled parameter is rejected with a serialization error', function (): void {
        $text = "Parameter 'criteria' has a nested value under 'inner', which cannot be written in this style";
        foreach ([['deeper' => 1], [1, 2]] as $leaf) {
            expect(fn () => ValueSerializer::serializeDeepObject('criteria', ['inner' => $leaf]))
            ->toThrow(\PetstoreClient\Errors\SerializationException::class, $text);
            /* phpcs:ignore Generic.Files.LineLength.TooLong */
            expect(fn () => ValueSerializer::serializeStyled('criteria', ['inner' => $leaf], 'query', 'object', null, 'form', true))
            ->toThrow(\PetstoreClient\Errors\SerializationException::class, $text);
        }
        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        expect(fn () => ValueSerializer::serializeStyled('criteria', [['deeper' => 1]], 'query', 'array', null, 'form', true))
        ->toThrow(\PetstoreClient\Errors\SerializationException::class);
    });

    test('an unknown parameter style falls back to plain value serialization', function (): void {
        expect(ValueSerializer::serializeStyled('id', '5', 'query', 'string', null, 'unknownStyle', false))->toBe('5');
    });

// -- path encoding parity --
// Cross-language parity tests for path-segment percent-encoding.
// Every SDK must produce identical encoded strings for these inputs.

    test('ASCII safe pass through', function (): void {
        expect(ValueSerializer::serialize('abc123', 'path', 'string'))->toBe('abc123');
    });

    test('a question mark in a path value is percent-encoded', function (): void {
        expect(ValueSerializer::serialize('a?b', 'path', 'string'))->toBe('a%3Fb');
    });

    test('a hash sign in a path value is percent-encoded', function (): void {
        expect(ValueSerializer::serialize('a#b', 'path', 'string'))->toBe('a%23b');
    });

    test('a plus sign is preserved as a sub delimiter', function (): void {
        expect(ValueSerializer::serialize('a+b', 'path', 'string'))->toBe('a+b');
    });

    test('unicode encoded as UTF-8 percent', function (): void {
        expect(ValueSerializer::serialize('日本', 'path', 'string'))->toBe('%E6%97%A5%E6%9C%AC');
    });

    test('a request url holding non ascii text is percent encoded on the wire', function (): void {
        expect(ValueSerializer::serialize('café', 'path', 'string'))->toBe('caf%C3%A9');

        $seen = '';
        $mock = new \Symfony\Component\HttpClient\MockHttpClient(
            function (string $method, string $url) use (&$seen): \Symfony\Component\HttpClient\Response\MockResponse {
                $seen = $url;
                return new \Symfony\Component\HttpClient\Response\MockResponse('ok', ['http_code' => 200]);
            }
        );
        $client = new \PetstoreClient\Test\StubbedDefaultApiClient($mock);
        $response = $client->sendRequest('GET', 'http://example.com/café', [], null);

        expect($response->statusCode)->toBe(200);
        expect($seen)->toBe('http://example.com/caf%C3%A9');
    });

    test('a pipe delimited array of enum values joins the wire values with pipes', function (): void {
        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        expect(ValueSerializer::serializeStyled('colors', [WireValueProbeEnum::Open, WireValueProbeEnum::Shut], 'query', 'array', null, 'pipeDelimited', false))
        ->toBe('open-wire|shut-wire');
    });

    test('an empty string path value is kept as an empty string', function (): void {
        expect(ValueSerializer::serialize('', 'path', 'string'))->toBe('');
    });

    test('a scalar in the simple style is percent-encoded', function (): void {
        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        expect(ValueSerializer::serializeStyled('color', 'a b', 'path', 'string', null, 'simple', false))->toBe('a%20b');
    });

    test('simple style array encodes each item', function (): void {
        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        expect(ValueSerializer::serializeStyled('color', ['a b', 'c?d'], 'path', 'array', null, 'simple', false))->toBe('a%20b,c%3Fd');
    });

    test('path array item with reserved char is percent encoded', function (): void {
        // Gap W1 regression: every per-item path value in a styled array
        // must be percent-encoded BEFORE being joined with the structural
        // separator. Otherwise '/', '?', '#', space leak into the URL.
        $items = ['a/b', 'c'];
        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        expect(ValueSerializer::serializeStyled('name', $items, 'path', 'array', null, 'simple', false))->toBe('a%2Fb,c');
        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        expect(ValueSerializer::serializeStyled('name', $items, 'path', 'array', null, 'label', true))->toBe('.a%2Fb.c');
        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        expect(ValueSerializer::serializeStyled('name', $items, 'path', 'array', null, 'matrix', false))->toBe(';name=a%2Fb,c');
    });

    test('reserved characters left literal other characters still encoded', function (): void {
        expect(ValueSerializer::encodeQueryAllowingReserved(":/?@!$&'()*+,;="))->toBe(":/?@!$&'()*+,;=");
        expect(ValueSerializer::encodeQueryAllowingReserved('a#b[c]d e'))->toBe('a%23b%5Bc%5Dd%20e');

        /* The fields of an exploded object stay under the name of their parameter, which holds the flag. */
        expect(ValueSerializer::putQueryParam([], 'criteria', ['breed' => 'a/b', 'min_age' => '3']))
        ->toEqual(['criteria' => new ExplodedFields(['breed' => 'a/b', 'min_age' => '3'])]);
    });

    test('a path value keeps unreserved and sub delimiter characters literal and encodes the rest', function (): void {
        // php-rawurlencode-overencodes regression on the styled per-item path.
        expect(ValueSerializer::serializeStyled('id', 'a,b', 'path', 'string', null, 'simple', false))->toBe('a,b');
        expect(ValueSerializer::serializeStyled('id', 'a:b', 'path', 'string', null, 'simple', false))->toBe('a:b');
        expect(ValueSerializer::serializeStyled('id', 'a@b', 'path', 'string', null, 'simple', false))->toBe('a@b');
        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        expect(ValueSerializer::serializeStyled('id', 'a-b.c_d~e!$&\'()*,;=:@', 'path', 'string', null, 'simple', false))
        ->toBe('a-b.c_d~e!$&\'()*,;=:@');
        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        expect(ValueSerializer::serializeStyled('id', 'a/b?c', 'path', 'string', null, 'simple', false))->toBe('a%2Fb%3Fc');
        expect(ValueSerializer::serializeStyled('id', 'a/b?c#d[e]f g%', 'path', 'string', null, 'simple', false))
        ->toBe('a%2Fb%3Fc%23d%5Be%5Df%20g%25');
    });

    test('a matrix style path value is written with its prefix and percent-encoded', function (): void {
        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        expect(ValueSerializer::serializeStyled('color', 'a b', 'path', 'string', null, 'matrix', false))->toBe(';color=a%20b');
    });

    test('a label style path value is written with its prefix and percent-encoded', function (): void {
        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        expect(ValueSerializer::serializeStyled('color', 'a b', 'path', 'string', null, 'label', false))->toBe('.a%20b');
    });

    test('query location is not path encoded', function (): void {
        expect(ValueSerializer::serializeStyled('color', 'a b', 'query', 'string', null, 'form', false))->toBe('a b');
    });

    test('an empty string path parameter is refused', function (): void {
        // Gap W — empty-string path values silently produce malformed
        // URLs like `/resource//details`; reject at serialization time so
        // callers see the real error rather than a downstream 404.
        expect(fn () => ValueSerializer::serializeStyled('id', '', 'path', 'string', null, 'simple', false))
        ->toThrow(\InvalidArgumentException::class);
    });

    test('a path value is percent encoded exactly once never twice', function (): void {
        // path-double-encoding: serializeStyled already percent-encodes the path
        // segment, so the operation template must NOT wrap it again. A space must
        // become %20 (never %2520) and a slash %2F (never %252F).
        $space = ValueSerializer::serializeStyled('id', 'a b', 'path', 'string', null, 'simple', false);
        expect($space)->toBe('a%20b');
        expect($space)->not->toContain('%2520');
        $slash = ValueSerializer::serializeStyled('id', 'a/b', 'path', 'string', null, 'simple', false);
        expect($slash)->toBe('a%2Fb');
        expect($slash)->not->toContain('%252F');
    });

    test('a date at a day or year boundary still emits a date only value', function (): void {
        // UTC/midnight edge: a format: date value on the year boundary must emit a
        // bare YYYY-MM-DD with no time/offset suffix, matching the stringifyDate
        // UTC behaviour of Go/Node/Swift/Dart.
        $dt = new \DateTime('2024-12-31T00:00:00+00:00');
        expect(ValueSerializer::serialize($dt, 'path', 'date'))->toBe('2024-12-31');
    });

/* -- date-only marker in non-path locations -- */

    test('a date value is written as YYYY MM DD', function (): void {
        $dt = new \DateTime('2024-01-01T10:30:45+00:00');
        expect(ValueSerializer::serialize($dt, 'query', 'date'))->toBe('2024-01-01');
        expect(ValueSerializer::serializeStyled('d', $dt, 'query', 'date', null, 'form', true))->toBe('2024-01-01');
        expect(ValueSerializer::serializeStyled('d', $dt, 'query', 'date', null, null, false))->toBe('2024-01-01');
    });

    test('a date only cookie value is written as a bare date', function (): void {
        $dt = new \DateTime('2024-01-01T10:30:45+00:00');
        expect(ValueSerializer::serializeStyled('c', $dt, 'cookie', 'date', null, 'form', true))->toBe('2024-01-01');
    });

    test('an array of date values is written with each element as YYYY MM DD', function (): void {
        $dates = [new \DateTime('2024-01-15T10:30:45+00:00'), new \DateTime('2024-02-01T23:59:59+00:00')];
        expect(ValueSerializer::serialize($dates, 'query', 'date[]', 'csv'))->toBe('2024-01-15,2024-02-01');
        expect(ValueSerializer::serialize($dates, 'query', 'date[]', 'multi'))->toBe(['2024-01-15', '2024-02-01']);
        expect(ValueSerializer::serializeStyled('d', $dates, 'query', 'date[]', null, 'form', true))
        ->toBe(['2024-01-15', '2024-02-01']);
        expect(ValueSerializer::serialize($dates, 'header', 'date[]'))->toBe('2024-01-15,2024-02-01');
    });

    test('the time of a date time parameter that is not a date format is kept', function (): void {
        $dates = [new \DateTime('2024-01-15T10:30:45+00:00')];
        expect(ValueSerializer::serialize($dates, 'query', 'array', 'csv'))->toBe('2024-01-15T10:30:45.000+00:00');
    });

    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    test('a time query parameter keeps its fractional seconds when non zero', function (string $input, string $expected): void {
        $time = new \DateTimeImmutable($input);
        expect(ValueSerializer::serialize($time, 'query', 'time'))->toBe($expected);
        expect(ValueSerializer::serializeStyled('at', $time, 'query', 'time', null, 'form', true))->toBe($expected);
    })->with([
    'whole seconds' => ['2024-01-01T10:30:00+00:00', '10:30:00'],
    'milliseconds' => ['2024-01-01T10:30:00.123456+00:00', '10:30:00.123'],
    'truncated not rounded' => ['2024-01-01T10:30:00.9996+00:00', '10:30:00.999'],
    'sub millisecond only' => ['2024-01-01T10:30:00.0004+00:00', '10:30:00'],
    ]);

    test('a query time of day keeps non zero milliseconds and drops finer precision', function (): void {
        $time = new \DateTimeImmutable('2024-01-01T10:20:30.999999+00:00');
        expect(ValueSerializer::serialize($time, 'query', 'time'))->toBe('10:20:30.999');
        $whole = new \DateTimeImmutable('2024-01-01T10:20:30.000+00:00');
        expect(ValueSerializer::serialize($whole, 'query', 'time'))->toBe('10:20:30');
    });

    test('a midnight time of day is written as zero padded hours, minutes and seconds', function (): void {
        $midnight = new \DateTimeImmutable('2024-01-15T00:00:00+00:00');
        expect(ValueSerializer::serialize($midnight, 'query', 'time'))->toBe('00:00:00');
    });

    test('a date time is written in its canonical wire form in headers, paths and queries', function (): void {
        $dt = new \DateTime('2024-01-15T10:30:00+00:00');
        expect(ValueSerializer::serialize($dt, 'header', '\\DateTime'))->toBe('2024-01-15T10:30:00.000+00:00');
        expect(ValueSerializer::serialize($dt, 'path', '\\DateTime'))->toBe('2024-01-15T10:30:00.000+00:00');
        expect(ValueSerializer::serialize($dt, 'query', '\\DateTime'))->toBe('2024-01-15T10:30:00.000+00:00');
    });

    test('a time of day is written as hours minutes and seconds and never as a full date time', function (): void {
        $time = new \DateTimeImmutable('2024-01-01T10:30:00.5+00:00');
        expect(ValueSerializer::serialize($time, 'path', 'time'))->toBe('10%3A30%3A00.500');
    });

    test('a date time for a date format parameter is written as its calendar date', function (): void {
        expect(ValueSerializer::formatDateOnly(new \DateTime('2024-01-01T10:30:45+00:00')))->toBe('2024-01-01');
        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        expect(ValueSerializer::formatDateOnly(new \DateTimeImmutable('2024-12-31T23:59:59+00:00')))->toBe('2024-12-31');
        expect(ValueSerializer::formatDateOnly(new \DateTimeImmutable('2024-12-31T23:59:59Z')))->toBe('2024-12-31');
        expect(ValueSerializer::formatDateOnly(new \DateTimeImmutable('2024-01-01T00:00:00Z')))->toBe('2024-01-01');
        expect(ValueSerializer::formatDateOnly(new \DateTimeImmutable('0005-01-01T00:00:00Z')))->toBe('0005-01-01');
        expect(ValueSerializer::formatDateOnly(null))->toBeNull();
        expect(ValueSerializer::formatDateOnly('already-a-string'))->toBe('already-a-string');
        expect(ValueSerializer::formatDateOnly([
        new \DateTime('2024-01-01T10:30:45+00:00'),
        new \DateTimeImmutable('2024-12-31T23:59:59+00:00'),
        ]))->toBe(['2024-01-01', '2024-12-31']);
        expect(ValueSerializer::formatDateOnly([]))->toBe([]);
    });

// -- allowReserved query encoding --
// OAS allowReserved: true leaves RFC 3986 reserved characters literal on the
// wire; everything else (space, control, non-ASCII) is still percent-encoded.
// Mirrors Java's AllowReservedTests.

    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    test('an allow reserved query value keeps reserved characters literal and encodes other characters', function (): void {
        expect(ValueSerializer::encodeQueryAllowingReserved('v1.0/beta:rc1'))->toBe('v1.0/beta:rc1');
        // Space is illegal in a URL and must still be percent-encoded even when
        // reserved characters are preserved.
        expect(ValueSerializer::encodeQueryAllowingReserved('a b:c'))->toBe('a%20b:c');
    });

    test('only the RFC 3986 query legal reserved set stays literal', function (): void {
        // RFC 3986 section 3.4: : / ? @ ! $ & ' ( ) * + , ; = stay literal; the
        // fragment delimiter and the brackets are percent-encoded.
        expect(ValueSerializer::encodeQueryAllowingReserved("a:b/c?d[e]f@g!h\$i&j'k(l)m*n+o,p;q=r~s#t u"))
        ->toBe("a:b/c?d%5Be%5Df@g!h\$i&j'k(l)m*n+o,p;q=r~s%23t%20u");
    });

    test('an allowReserved value still percent-encodes non-ASCII characters', function (): void {
        // Non-ASCII is neither reserved nor unreserved, so it is still encoded.
        expect(ValueSerializer::encodeQueryAllowingReserved('日本'))->toBe('%E6%97%A5%E6%9C%AC');
    });

    test('a value is marked allow-reserved only when the parameter allows reserved characters', function (): void {
        expect(ValueSerializer::encodeQueryAllowingReserved('plain'))->toBe('plain');
        expect(ValueSerializer::encodeQueryAllowingReserved('v1/beta'))->toBe('v1/beta');
        expect(ValueSerializer::encodeQueryAllowingReserved(''))->toBe('');
    });

    test('a set parameter is expanded like a list', function (): void {
        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        expect(ValueSerializer::serialize(new \Ds\Set(['red', 'blue']), 'query', 'array', 'multi'))->toBe(['red', 'blue']);
        expect(ValueSerializer::serialize(new \Ds\Set(['red', 'blue']), 'query', 'array', 'csv'))->toBe('red,blue');
        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        expect(ValueSerializer::serializeStyled('color', new \Ds\Set(['blue', 'black']), 'query', 'array', null, 'form', true))->toBe(['blue', 'black']);
    });

    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    test('an object valued path or query parameter is written with the prefix separators and explode of its style', function (): void {
        $criteria = new SerializerProbe(breed: 'lab', minAge: 3);
        expect(ValueSerializer::serializeStyled('c', $criteria, 'path', 'SerializerProbe', null, 'matrix', true))
        ->toBe(';breed=lab;min_age=3');
        expect(ValueSerializer::serializeStyled('c', $criteria, 'path', 'SerializerProbe', null, 'label', false))
        ->toBe('.breed,lab,min_age,3');
    });

    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    test('an object valued parameter in a delimited style alternates keys and values joined by the delimiter', function (): void {
        $criteria = new SerializerProbe(breed: 'lab', minAge: 3);
        foreach ([false, true] as $explode) {
            /* phpcs:ignore Generic.Files.LineLength.TooLong */
            expect(ValueSerializer::serializeStyled('c', $criteria, 'query', 'SerializerProbe', null, 'pipeDelimited', $explode))
            ->toBe('breed|lab|min_age|3');
            /* phpcs:ignore Generic.Files.LineLength.TooLong */
            expect(ValueSerializer::serializeStyled('c', $criteria, 'query', 'SerializerProbe', null, 'spaceDelimited', $explode))
            ->toBe('breed lab min_age 3');
        }
    });

    test('an object parameter in every style is written as its explode setting defines', function (): void {
        $criteria = ['color' => 'red', 'min_count' => 3];
        foreach (
            [
            ['simple', false, 'color,red,min_count,3'],
            ['simple', true, 'color=red,min_count=3'],
            ['matrix', false, ';criteria=color,red,min_count,3'],
            ['matrix', true, ';color=red;min_count=3'],
            ['label', false, '.color,red,min_count,3'],
            ['label', true, '.color=red.min_count=3'],
            ['pipeDelimited', false, 'color|red|min_count|3'],
            ['spaceDelimited', false, 'color red min_count 3'],
            ] as [$style, $explode, $expected]
        ) {
            expect(ValueSerializer::serializeStyled('criteria', $criteria, 'header', 'object', null, $style, $explode))
            ->toBe($expected);
        }
    });

    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    test('an object valued parameter built from a model is written under each wire name in every style', function (): void {
        $criteria = new SerializerProbe(breed: 'lab', minAge: 3);
        $formWire = ValueSerializer::serializeStyled('c', $criteria, 'query', 'SerializerProbe', null, 'form', true);
        \assert(is_array($formWire));
        expect(array_keys($formWire))->toBe(['breed', 'min_age']);
        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        $spaceWire = ValueSerializer::serializeStyled('c', $criteria, 'query', 'SerializerProbe', null, 'spaceDelimited', true);
        expect($spaceWire)->toBe('breed lab min_age 3');
    });

    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    test('a nested object or array inside an object valued parameter is refused with a serialization error', function (): void {
        expect(fn () => ValueSerializer::serializeDeepObject('criteria', ['inner' => ['deeper' => 1]]))
        ->toThrow(\PetstoreClient\Errors\SerializationException::class);
        expect(fn () => ValueSerializer::serializeDeepObject('criteria', ['tags' => ['a', 'b']]))
        ->toThrow(\PetstoreClient\Errors\SerializationException::class);
        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        expect(fn () => ValueSerializer::serializeStyled('criteria', ['tags' => [1, 2]], 'query', 'object', null, 'form', false))
        ->toThrow(\PetstoreClient\Errors\SerializationException::class);
    });

    test('an unset optional property or a null map entry is left out of the serialized output', function (): void {
        expect(ValueSerializer::serializeDeepObject('filter', ['a' => null, 'b' => 'x']))->toBe(['filter[b]' => 'x']);
    });

    test('a set optional scalar parameter sends its value in every location and style', function (): void {
        foreach (['path', 'query', 'header', 'cookie'] as $location) {
            expect(ValueSerializer::serialize(7, $location, 'integer'))->toBe('7');
        }
    });

    test('a scalar form query parameter is emitted under its own name with its string value', function (): void {
        expect(ValueSerializer::putQueryParam([], 'filter', 'x'))->toBe(['filter' => 'x']);
    });

    test('a number query parameter is serialized as a plain number in the request', function (): void {
        expect(ValueSerializer::serialize(2.5, 'query', 'number'))->toBe('2.5');
    });

    test('array items containing a comma keep the literal comma across path styles', function (): void {
        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        expect(ValueSerializer::serializeStyled('ids', ['a,b', 'c'], 'path', 'string', null, 'simple', false))->toBe('a,b,c');
        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        expect(ValueSerializer::serializeStyled('ids', ['a,b', 'c'], 'path', 'string', null, 'label', false))->toBe('.a,b,c');
        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        expect(ValueSerializer::serializeStyled('ids', ["a:b@c;d=e!$&'()*+", 'f/g'], 'path', 'string', null, 'simple', false))
        ->toBe("a:b@c;d=e!$&'()*+,f%2Fg");
    });

    test('an allow Reserved query value still percent encodes hash and bracket characters', function (): void {
        expect(ValueSerializer::encodeQueryAllowingReserved('a#b[c]'))->toBe('a%23b%5Bc%5D');
    });

    test('a cookie style value is written as RFC 6265 pairs and never percent encoded', function (): void {
        $entries = new \Ds\Map(['k1' => 'v1', 'k2' => 'v2']);
        expect(ValueSerializer::cookiePairs('region', 'eu', true))->toBe('region=eu');
        expect(ValueSerializer::cookiePairs('region', ['a', 'b'], false))->toBe('region=a,b');
        expect(ValueSerializer::cookiePairs('region', ['a', 'b'], true))->toBe('region=a; region=b');
        expect(ValueSerializer::cookiePairs('region', $entries, false))->toBe('region=k1,v1,k2,v2');
        expect(ValueSerializer::cookiePairs('region', $entries, true))->toBe('k1=v1; k2=v2');
        expect(ValueSerializer::cookiePairs('region', 'a%2Cb', true))->toBe('region=a%2Cb');
        expect(ValueSerializer::cookiePairs('region', null, true))->toBe('');
    });

    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    test('a cookie style value with a character outside the cookie octet set is refused naming the cookie', function (): void {
        expect(static fn (): string => ValueSerializer::cookiePairs('region', ['a b'], false))
        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        ->toThrow(\InvalidArgumentException::class, "Cookie value for 'region' contains characters outside the RFC 6265 cookie-octet set; percent-encode the value before passing it");
        expect(static fn (): string => ValueSerializer::cookiePairs('region', 'a;b', true))
        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        ->toThrow(\InvalidArgumentException::class, "Cookie value for 'region' contains characters outside the RFC 6265 cookie-octet set; percent-encode the value before passing it");
        expect(static fn (): string => ValueSerializer::cookiePairs('region', ['a,b'], true))
        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        ->toThrow(\InvalidArgumentException::class, "Cookie value for 'region' contains characters outside the RFC 6265 cookie-octet set; percent-encode the value before passing it");
    });

    test('a path value with allow Reserved keeps path legal reserved characters literal', function (): void {
        expect(ValueSerializer::allowReservedInPath(ValueSerializer::encodePathSegment('v1.0/beta:rc1@x')))
        ->toBe('v1.0/beta:rc1@x');
        expect(ValueSerializer::allowReservedInPath(ValueSerializer::encodePathSegment('a?b#c[d]e%f g')))
        ->toBe('a%3Fb%23c%5Bd%5De%25f%20g');
        expect(ValueSerializer::allowReservedInPath('%2f'))->toBe('/');
    });

    test('a number that is not finite is refused in every parameter location', function (float $value): void {
        foreach (['path', 'query', 'header'] as $location) {
            /* phpcs:ignore Generic.Files.LineLength.TooLong */
            expect(fn (): mixed => ValueSerializer::serializeStyled('ratio', $value, $location, 'number', null, $location === 'query' ? 'form' : 'simple', false))
            ->toThrow(\PetstoreClient\Errors\SerializationException::class, 'is not finite');
        }
        expect(fn (): string => ValueSerializer::cookiePairs('ratio', $value, false))
        ->toThrow(\PetstoreClient\Errors\SerializationException::class, 'is not finite');
    })->with([[\NAN], [\INF], [-\INF]]);

    test('a number has one text in every location', function (): void {
        expect(ValueSerializer::serializeStyled('ratio', 2.5, 'path', 'number', null, 'simple', false))->toBe('2.5');
        expect(ValueSerializer::serializeStyled('ratio', 2.5, 'query', 'number', null, 'form', false))->toBe('2.5');
        expect(ValueSerializer::serializeStyled('ratio', 2.5, 'header', 'number', null, 'simple', false))->toBe('2.5');
    });

    test('a date time has one canonical wire form in headers paths queries and bodies', function (): void {
        $value = new \DateTimeImmutable('2024-01-01T12:30:45Z');
        $canonical = '2024-01-01T12:30:45.000+00:00';

        expect(ValueSerializer::serialize($value, 'header', 'date-time'))->toBe($canonical);
        foreach (['path', 'query'] as $location) {
            $written = ValueSerializer::serialize($value, $location, 'date-time');
            \assert(\is_string($written));
            expect(rawurldecode($written))->toBe($canonical);
        }
        expect(ObjectSerializer::stringify($value))->toBe($canonical);
    });

    test('an empty non exploded object or array in a query is sent as an empty value', function (): void {
        expect(ValueSerializer::serializeStyled('criteria', [], 'query', 'object', null, 'form', false))->toBe('');
    });

    test('a json content value in a header is sent verbatim.', function (): void {
        $json = '{"a":"b c","n":[1,2]}';

        expect(ValueSerializer::serialize($json, 'header', 'string'))->toBe($json);
    });

    test('a json content value in a path is percent encoded once.', function (): void {
        $encoded = ValueSerializer::serialize('{"a":"b c"}', 'path', 'string');

        expect($encoded)->toBe('%7B%22a%22:%22b%20c%22%7D');
        expect(ValueSerializer::serialize('%7B', 'path', 'string'))->toBe('%257B');
    });

    test('an object parameter with no property set is left out of the query.', function (): void {
        expect(ValueSerializer::serializeDeepObject('filter', []))->toBe([]);
        expect(ValueSerializer::serializeQueryString('filter', (object) ['a' => null], []))->toBe([]);
    });

    test('a uuid round trips unchanged through serialization', function (): void {
        $text = '123e4567-e89b-42d3-a456-426614174000';

        expect((string) ObjectSerializer::parseUuid($text))->toBe($text);
    });

    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    test('an allow reserved object parameter writes each field with its reserved characters literal', function (): void {
        $fields = ValueSerializer::serializeQueryString('filter', (object) ['a' => 'x/y', 'b' => 'p:q'], []);

        expect($fields)->toBe(['a' => 'x/y', 'b' => 'p:q']);
    });

    test('a tilde in each element of a styled array is kept literal.', function (): void {
        expect(ValueSerializer::serialize(['a~b', '~'], 'query', 'array'))->toBe('a~b,~');
        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        expect(ValueSerializer::serializeStyled('ids', ['a~b', '~'], 'path', 'array', null, 'simple', false))->toBe('a~b,~');
    });

    test('an item holding a comma stays one item of a repeated query value', function (): void {
        expect(ValueSerializer::serialize(['a,b', 'c'], 'query', 'array', 'multi'))->toBe(['a,b', 'c']);
    });

    test('a null property of a model is left out of a query parameter', function (): void {
        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        expect(ValueSerializer::serializeQueryString('filter', ['name' => 'ada', 'tag' => null], []))->toBe(['name' => 'ada']);
    });

    test('deep object pairs follow declaration order for a model and ascending key order for a map', function (): void {
        $filter = new class ('large', null, 'acme', 3) {
            public function __construct(
                public string $size,
                public ?string $color,
                public ?string $brand,
                public int $age,
            ) {
            }
        };

        expect(ValueSerializer::serializeDeepObject('filter', $filter))
        ->toBe(['filter[size]' => 'large', 'filter[brand]' => 'acme', 'filter[age]' => '3']);
        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        expect(ValueSerializer::serializeDeepObject('filter', ['size' => 'SIZE', 'color' => 'COLOR', 'brand' => 'BRAND', 'age' => 'AGE']))
        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        ->toBe(['filter[age]' => 'AGE', 'filter[brand]' => 'BRAND', 'filter[color]' => 'COLOR', 'filter[size]' => 'SIZE']);
        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        expect(ValueSerializer::serializeDeepObject('expand', ['a', 'b']))->toBe(['expand[0]' => 'a', 'expand[1]' => 'b']);
    });

    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    test('a deep object parameter built from a model writes each property under its own name in brackets', function (): void {
        $model = new class {
            public int $id = 3;
            public string $name = 'Dogs';
        };
        $result = ValueSerializer::serializeDeepObject('filter', $model);

        expect($result['filter[id]'])->toBe('3');
        expect($result['filter[name]'])->toBe('Dogs');
    });

    test('a list parameter that holds an object or a list is refused', function (): void {
        $lists = [
        ['1', ['plain', ['key' => 'value']]],
        ['0', [['key' => 'value']]],
        ['1', ['plain', ['inner']]],
        ];
        $styles = [
        ['query', 'form', true],
        ['query', 'form', false],
        ['query', 'spaceDelimited', false],
        ['query', 'pipeDelimited', false],
        ['path', 'simple', false],
        ['path', 'label', false],
        ['path', 'matrix', false],
        ['header', 'simple', false],
        ['cookie', 'form', true],
        ];
        foreach ($lists as [$index, $list]) {
            $refused = static function (\Exception $e) use ($index): void {
                expect($e::class)->toBe(\PetstoreClient\Errors\SerializationException::class);
                expect($e->getMessage())
                ->toBe("Parameter 'filter' has a nested value under '$index', which cannot be written in this style");
            };
            foreach ([$list, new \Ds\Vector($list)] as $value) {
                foreach ($styles as [$location, $style, $explode]) {
                    /* phpcs:ignore Generic.Files.LineLength.TooLong */
                    expect(fn (): mixed => ValueSerializer::serializeStyled('filter', $value, $location, 'array', null, $style, $explode))
                    ->toThrow($refused);
                }
                /* The writers that take no style. */
                /* phpcs:ignore Generic.Files.LineLength.TooLong */
                expect(fn (): mixed => ValueSerializer::serializeStyled('filter', $value, 'query', 'array', 'multi', null, false))
                ->toThrow($refused);
                expect(fn (): mixed => ValueSerializer::cookiePairs('filter', $value, true))->toThrow($refused);
                /* The unstyled form takes no parameter name and calls the parameter 'value'. */
                /* phpcs:ignore Generic.Files.LineLength.TooLong */
                foreach ([['query', null], ['query', 'multi'], ['query', 'csv'], ['query', 'pipes'], ['path', null], ['header', null]] as [$location, $format]) {
                    expect(fn (): mixed => ValueSerializer::serialize($value, $location, 'array', $format))
                    ->toThrow(function (\Exception $e) use ($index): void {
                        expect($e::class)->toBe(\PetstoreClient\Errors\SerializationException::class);
                        expect($e->getMessage())
                            /* phpcs:ignore Generic.Files.LineLength.TooLong */
                            ->toBe("Parameter 'value' has a nested value under '$index', which cannot be written in this style");
                    });
                }
            }
        }

        /* A date, an enum and a string are scalars and stay legal. */
        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        expect(ValueSerializer::serializeStyled('filter', [new \DateTimeImmutable('2024-01-15T10:00:00Z'), 'b'], 'query', 'date[]', null, 'form', false))
        ->toBe('2024-01-15,b');
    });
}
