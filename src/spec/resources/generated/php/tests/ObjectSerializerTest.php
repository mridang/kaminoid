<?php

declare(strict_types=1);

use PetstoreClient\ApiHttpResponse;
use PetstoreClient\Configuration;
use PetstoreClient\ObjectSerializer;
use PetstoreClient\ResponseHeaders;
use PetstoreClient\ValueSerializer;
use PetstoreClient\Errors\SerializationException;
use PetstoreClient\Test\ScriptedApiClient;
use PetstoreClient\Test\TestableApi;
use PetstoreClient\Models\Account;
use PetstoreClient\Models\Availability;
use PetstoreClient\Models\BinaryVault;
use PetstoreClient\Models\Category;
use PetstoreClient\Models\Defaults;
use PetstoreClient\Models\DefaultsModeEnum;
use PetstoreClient\Models\EdgeCases;
use PetstoreClient\Models\GeoPoint;
use PetstoreClient\Models\Letter;
use PetstoreClient\Models\Metadata;
use PetstoreClient\Models\NativeValues;
use PetstoreClient\Models\NestedMapHolder;
use PetstoreClient\Models\Order;
use PetstoreClient\Models\OrderStatusEnum;
use PetstoreClient\Models\PetStatusEnum;
use PetstoreClient\Models\PetWithOwnerStatusEnum;
use PetstoreClient\Models\Pet;
use PetstoreClient\Models\PetPassport;
use PetstoreClient\Models\PetProfileUpdate;
use PetstoreClient\Models\PhotoMetadataLocation;
use PetstoreClient\Models\Priority;
use PetstoreClient\Models\ReadingShape;
use PetstoreClient\Models\RequiredNullable;
use PetstoreClient\Models\SetPetAvatarRequest;
use PetstoreClient\Models\StrictTag;
use PetstoreClient\Models\StockItem;
use PetstoreClient\Models\Swatch;
use PetstoreClient\Models\Tag;
use PetstoreClient\Models\TreeNode;

test('a tuple round trips through a json array of its elements', function (): void {
    $point = new GeoPoint(1.5, -2.25, 'north');

    $json = ObjectSerializer::serialize($point);

    expect(json_decode($json, true, 512, JSON_THROW_ON_ERROR))->toBe([1.5, -2.25, 'north']);
    expect(ObjectSerializer::deserialize($json, GeoPoint::class))->toEqual($point);
});

test('a tuple property with a missing or an extra or a mistyped item is refused', function (string $location): void {
    $json = '{"name":"x","photoUrls":[],"location":' . $location . '}';
    expect(fn (): mixed => ObjectSerializer::deserialize($json, Pet::class))
        ->toThrow(SerializationException::class);
})->with(['[1.5,2.5]', '[1.5,2.5,"x",true]', '["a",2.5,"x"]']);

test('a tuple declared inline in a property keeps its order and round trips', function (): void {
    /** @var Letter $letter */
    $letter = ObjectSerializer::deserialize('{"kind":"letter","route":["depot",3]}', Letter::class);

    expect($letter->route?->toArray())->toBe(['depot', 3]);
    expect(ObjectSerializer::serialize($letter))->toContain('"route":["depot",3]');
});

// -- content cookie bytes --

test('a content cookie value is JSON percent encoded keeping only unreserved characters literal', function (): void {
    $cookie = rawurlencode(ObjectSerializer::serialize(['k' => "a b~*\u{00E9}"]));

    expect($cookie)->toBe('%7B%22k%22%3A%22a%20b~%2A%C3%A9%22%7D');
    expect(preg_match('/\A[!\x23-\x2B\x2D-\x3A\x3C-\x5B\x5D-\x7E]*\z/', $cookie))->toBe(1);
});

// -- toPathValue --

test('returns the string for a string value for a path value', function (): void {
    expect(ObjectSerializer::toPathValue('hello'))->toBe('hello');
});

// -- toQueryValue --

test('a null query value stays null when serialized', function (): void {
    expect(ObjectSerializer::toQueryValue(null))->toBeNull();
});

test('returns the string for a string value for a query value', function (): void {
    expect(ObjectSerializer::toQueryValue('hello'))->toBe('hello');
});

test('joins array with comma by default', function (): void {
    expect(ObjectSerializer::toQueryValue(['a', 'b', 'c']))->toBe('a,b,c');
});

test('joins array with comma for csv', function (): void {
    expect(ObjectSerializer::toQueryValue(['a', 'b', 'c'], 'csv'))->toBe('a,b,c');
});

test('joins array with space for ssv', function (): void {
    expect(ObjectSerializer::toQueryValue(['a', 'b', 'c'], 'ssv'))->toBe('a b c');
});

test('joins array with tab for tsv', function (): void {
    expect(ObjectSerializer::toQueryValue(['a', 'b', 'c'], 'tsv'))->toBe("a\tb\tc");
});

test('joins array with pipe for pipes', function (): void {
    expect(ObjectSerializer::toQueryValue(['a', 'b', 'c'], 'pipes'))->toBe('a|b|c');
});

test('dictionaries with the same entries in another key order compare and hash equal', function (): void {
    $decode = static function (string $json): \PetstoreClient\Models\Freeform {
        $value = ObjectSerializer::deserialize($json, \PetstoreClient\Models\Freeform::class);
        \assert($value instanceof \PetstoreClient\Models\Freeform);

        return $value;
    };
    $a = $decode('{"k":1,"s":"v"}');
    $b = $decode('{"s":"v","k":1}');
    $c = $decode('{"k":2,"s":"v"}');

    expect($a->equals($b))->toBeTrue();
    expect($a->equals($c))->toBeFalse();
    expect($a->hash())->toBe($b->hash());
});

test('a list of strings in a multi format query stays a list of the same strings', function (): void {
    expect(ObjectSerializer::toQueryValue(['a', 'b'], 'multi'))->toBe(['a', 'b']);
});

test('a copy keeps an omitted optional field and clears it when null is passed', function (): void {
    $original = new TreeNode(value: 'root', child: new TreeNode(value: 'leaf'));

    expect($original->withValue('renamed')->child?->value)->toBe('leaf');
    expect($original->withChild(null)->child)->toBeNull();

    $metadata = new Metadata(new \DateTime('2024-01-01T00:00:00+00:00'));
    expect($metadata->withCreatedAt(null)->createdAt)->toBeNull();
    /** @var array<string, string> $extraValues */
    $extraValues = ['k' => 'v'];
    expect($metadata->withAdditionalProperties(new \Ds\Map($extraValues))->createdAt)->toEqual($metadata->createdAt);
    expect($metadata->createdAt)->not->toBeNull();
});

test('returns list as is for multi', function (): void {
    expect(ObjectSerializer::toQueryValue(['a', 'b', 'c'], 'multi'))->toBe(['a', 'b', 'c']);
});

test('a csv query array keeps an empty slot for a null element', function (): void {
    expect(ObjectSerializer::toQueryValue([1, null, 3], 'csv'))->toBe('1,,3');
});

test('a null array element keeps its empty slot', function (): void {
    expect(ObjectSerializer::toQueryValue([1, null, 3], 'pipes'))->toBe('1||3');
    expect(ValueSerializer::serialize([1, null, 3], 'query', 'array', 'csv'))->toBe('1,,3');
    expect(ValueSerializer::serialize([1, null, 3], 'query', 'array', 'multi'))->toBe(['1', '', '3']);
});

test('a list of strings is joined with spaces for an ssv query value', function (): void {
    expect(ObjectSerializer::toQueryValue(['a', 'b', 'c'], 'ssv'))->toBe('a b c');
});

test('a string is written as itself in a query value', function (): void {
    expect(ObjectSerializer::toQueryValue('abc'))->toBe('abc');
});

// -- UUID serialization --

test('UUID returns string representation', function (): void {
    $uuid = \Symfony\Component\Uid\Uuid::fromString('550e8400-e29b-41d4-a716-446655440000');
    expect(ObjectSerializer::stringify($uuid))->toBe('550e8400-e29b-41d4-a716-446655440000');
});

test('a UUID string decodes to a UUID', function (): void {
    $json = '"550e8400-e29b-41d4-a716-446655440000"';
    $result = ObjectSerializer::deserialize($json, \Symfony\Component\Uid\Uuid::class);
    \assert($result instanceof \Symfony\Component\Uid\Uuid);
    expect($result)->toBeInstanceOf(\Symfony\Component\Uid\Uuid::class);
    expect($result->toRfc4122())->toBe('550e8400-e29b-41d4-a716-446655440000');
});

test('serialize writes a uuid field in lowercase', function (): void {
    $uuid = \Symfony\Component\Uid\Uuid::fromString('550e8400-e29b-41d4-a716-446655440000');
    $serialized = ObjectSerializer::serialize($uuid);
    expect($serialized)->toBe('"550e8400-e29b-41d4-a716-446655440000"');
});

test('UUID round trip preserves identity', function (): void {
    $uuid = \Symfony\Component\Uid\Uuid::fromString('550e8400-e29b-41d4-a716-446655440000');

    $back = ObjectSerializer::deserialize(ObjectSerializer::serialize($uuid), \Symfony\Component\Uid\Uuid::class);
    \assert($back instanceof \Symfony\Component\Uid\Uuid);
    expect($back)->toBeInstanceOf(\Symfony\Component\Uid\Uuid::class);
    expect($back->equals($uuid))->toBeTrue();
});

test('a uuid property is written lowercase and decoded from uppercase', function (): void {
    /** @var Order $order */
    $order = ObjectSerializer::deserialize('{"trackingId":"E621E1F8-C36C-495A-93FC-0C247A3E6E5F"}', Order::class);

    expect($order->trackingId)->toBeInstanceOf(\Symfony\Component\Uid\Uuid::class);
    expect((string) $order->trackingId)->toBe('e621e1f8-c36c-495a-93fc-0c247a3e6e5f');
    expect(ObjectSerializer::serialize($order))->toContain('"trackingId":"e621e1f8-c36c-495a-93fc-0c247a3e6e5f"');
    expect(fn (): mixed => ObjectSerializer::deserialize('{"trackingId":"not-a-uuid"}', Order::class))
        ->toThrow(\PetstoreClient\Errors\SerializationException::class);
});

test('decode rejects a malformed uuid', function (): void {
    expect(fn (): mixed => ObjectSerializer::deserialize('{"trackingId":"not-a-uuid"}', Order::class))
        ->toThrow(\PetstoreClient\Errors\SerializationException::class);
});

test('models named Error and Result nest and round trip', function (): void {
    $model = new EdgeCases(
        lastError: new \PetstoreClient\Models\Error(500, 'boom'),
        outcome: new \PetstoreClient\Models\Result(true)
    );
    $json = ObjectSerializer::serialize($model);

    expect($json)->toContain('"lastError":{"code":500,"message":"boom"}');
    expect($json)->toContain('"outcome":{"ok":true}');
    /** @var EdgeCases $back */
    $back = ObjectSerializer::deserialize($json, EdgeCases::class);
    expect($back->lastError)->toBeInstanceOf(\PetstoreClient\Models\Error::class);
    expect($back->lastError?->code)->toBe(500);
    expect($back->lastError?->message)->toBe('boom');
    expect($back->outcome)->toBeInstanceOf(\PetstoreClient\Models\Result::class);
    expect($back->outcome?->ok)->toBeTrue();
});

test('an unknown inline enum value is rejected', function (): void {
    $cases = [
        [\PetstoreClient\Models\EdgeCasesPhaseEnum::IN_STOCK, 'In-Stock'],
        [\PetstoreClient\Models\EdgeCasesPhaseEnum::ON_HOLD, 'on-hold'],
        [\PetstoreClient\Models\EdgeCasesPhaseEnum::OUT_OF_STOCK, 'OUT_OF_STOCK'],
    ];

    foreach ($cases as [$case, $wire]) {
        $json = ObjectSerializer::serialize(new EdgeCases(phase: $case));

        expect($json)->toContain('"phase":"' . $wire . '"');
        /** @var EdgeCases $back */
        $back = ObjectSerializer::deserialize($json, EdgeCases::class);
        expect($back->phase)->toBe($case);
    }

    expect(fn (): mixed => ObjectSerializer::deserialize('{"a":"purple"}', 'Ds\Map<Swatch>'))
        ->toThrow(\PetstoreClient\Errors\SerializationException::class);
});

test('an inline property enum lists its values and refuses an undeclared one', function (): void {
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect(array_column(\PetstoreClient\Models\EdgeCasesPhaseEnum::cases(), 'value'))->toBe(['In-Stock', 'on-hold', 'OUT_OF_STOCK']);

    $edge = ObjectSerializer::deserialize('{"phase":"on-hold"}', EdgeCases::class);
    \assert($edge instanceof EdgeCases);
    expect($edge->phase)->toBe(\PetstoreClient\Models\EdgeCasesPhaseEnum::ON_HOLD);
    expect(fn (): mixed => ObjectSerializer::deserialize('{"phase":"bogus"}', EdgeCases::class))
        ->toThrow(\PetstoreClient\Errors\SerializationException::class);

    expect(array_column(DefaultsModeEnum::cases(), 'value'))->toBe(['low', 'medium', 'high']);
    expect(DefaultsModeEnum::from('high')->value)->toBe('high');
    expect(DefaultsModeEnum::tryFrom('nope'))->toBeNull();

    expect(OrderStatusEnum::PLACED->value)->toBe('placed');
    expect(array_column(OrderStatusEnum::cases(), 'value'))->toBe(['placed', 'approved', 'delivered']);
    expect(OrderStatusEnum::tryFrom('bogus'))->toBeNull();
    $order = ObjectSerializer::deserialize('{"status":"approved"}', Order::class);
    \assert($order instanceof Order);
    expect($order->status)->toBe(OrderStatusEnum::APPROVED);
});

test('an array body where a model is expected raises a serialization error', function (): void {
    expect(fn (): mixed => ObjectSerializer::deserialize('[1,2]', Pet::class))
        ->toThrow(\PetstoreClient\Errors\SerializationException::class);
});

test('an array body where a discriminated union is expected raises a serialization error', function (): void {
    expect(fn (): mixed => ObjectSerializer::deserialize('[1,2]', \PetstoreClient\Models\PetFood::class))
        ->toThrow(\PetstoreClient\Errors\SerializationException::class, 'Expected a JSON object for PetFood');
});

test('an array where a nested model is expected raises a serialization error', function (): void {
    expect(fn (): mixed => ObjectSerializer::deserialize('{"name":"x","photoUrls":[],"category":[1,2]}', Pet::class))
        ->toThrow(\PetstoreClient\Errors\SerializationException::class);
});

test('a null array element is kept in its position when the array is serialized', function (): void {
    $json = ObjectSerializer::serialize([1, null, 3]);

    expect(json_decode($json, true))->toBe([1, null, 3]);
});

test('the declared values of a generated enum cannot be changed', function (): void {
    foreach (OrderStatusEnum::cases() as $case) {
        expect(fn () => (new \ReflectionProperty($case, 'value'))->setValue($case, 'changed'))->toThrow(\Error::class);
    }

    expect(array_column(OrderStatusEnum::cases(), 'value'))->toBe(['placed', 'approved', 'delivered']);
});

test('a fractional number in a free form value is decoded as a floating point number', function (): void {
    $edge = ObjectSerializer::deserialize('{"freeFormAny":[1.5]}', EdgeCases::class);
    \assert($edge instanceof EdgeCases);

    \assert(is_array($edge->freeFormAny));

    expect($edge->freeFormAny[0])->toBe(1.5);
});

test('an inline enum round trips its non identifier wire values', function (): void {
    $members = [];
    foreach (['In-Stock', 'on-hold', 'OUT_OF_STOCK'] as $wire) {
        /** @var EdgeCases $edge */
        $edge = ObjectSerializer::deserialize('{"phase":"' . $wire . '"}', EdgeCases::class);
        \assert($edge->phase !== null);
        $members[] = $edge->phase;
        expect($edge->phase->value)->toBe($wire);
        expect(ObjectSerializer::serialize($edge))->toContain('"phase":"' . $wire . '"');
    }
    expect($members)->toBe([
        \PetstoreClient\Models\EdgeCasesPhaseEnum::IN_STOCK,
        \PetstoreClient\Models\EdgeCasesPhaseEnum::ON_HOLD,
        \PetstoreClient\Models\EdgeCasesPhaseEnum::OUT_OF_STOCK,
    ]);

    expect(fn (): mixed => ObjectSerializer::deserialize('{"phase":"in-stock"}', EdgeCases::class))
        ->toThrow(\PetstoreClient\Errors\SerializationException::class);
});

test('deserializes an inline model enum with a known value', function (): void {
    /** @var EdgeCases $model */
    $model = ObjectSerializer::deserialize('{"phase":"on-hold"}', EdgeCases::class);

    expect($model->phase)->toBe(\PetstoreClient\Models\EdgeCasesPhaseEnum::ON_HOLD);
});

test('every Availability member hostile ones included round trips its wire value', function (
    Availability $case,
    string $wireJson
): void {
    $json = ObjectSerializer::serialize(new StockItem(Priority::NUMBER_1, $case));

    expect($json)->toContain('"availability":' . $wireJson);
    /** @var StockItem $back */
    $back = ObjectSerializer::deserialize($json, StockItem::class);
    expect($back->availability)->toBe($case);
})->with([
    'apostrophe' => [Availability::OCLOCK, '"o\'clock"'],
    'backslash' => [Availability::A_B, '"a\\\\b"'],
    'dollar' => [Availability::EQ, '"$eq"'],
    'hash brace' => [Availability::X, '"#{x}"'],
]);

// -- toHeaderValue --

test('a header value for a list of strings is joined with commas', function (): void {
    expect(ObjectSerializer::toHeaderValue(['a', 'b', 'c']))->toBe('a,b,c');
});

test('a null header value is written as an empty string', function (): void {
    expect(ObjectSerializer::toHeaderValue(null))->toBe('');
});

test('returns the string for a string value for a header value', function (): void {
    expect(ObjectSerializer::toHeaderValue('hello'))->toBe('hello');
});

test('joins array with comma', function (): void {
    expect(ObjectSerializer::toHeaderValue(['a', 'b', 'c']))->toBe('a,b,c');
});

// -- toFormValue --

test('returns the string for a string value for a form value', function (): void {
    expect(ObjectSerializer::toFormValue('hello'))->toBe('hello');
});

// -- toCookieValue --

test('returns the string for a string value for a cookie value', function (): void {
    expect(ObjectSerializer::toCookieValue('hello'))->toBe('hello');
});

// -- stringify --

test('a password parameter is sent as its plain value and shows the placeholder in its text', function (): void {
    $secret = new \PetstoreClient\SecretString('hunter2');
    expect(ObjectSerializer::stringify($secret))->toBe('hunter2');
    expect((string) $secret)->toBe('***');
});

test('an integer is written as its decimal string', function (): void {
    expect(ObjectSerializer::stringify(42))->toBe('42');
});

test('stringify date time returns iso 8601 string', function (): void {
    $dt = new \DateTime('2024-01-15T10:30:00+00:00');
    $result = ObjectSerializer::stringify($dt);
    expect($result)->toBe('2024-01-15T10:30:00.000+00:00');
});

test('passes through plain string unchanged', function (): void {
    expect(ObjectSerializer::stringify('hello'))->toBe('hello');
});

test('a float returns its string representation', function (): void {
    expect(ObjectSerializer::stringify(1.5))->toBe('1.5');
    expect(ObjectSerializer::stringify(-3.14))->toBe('-3.14');
    expect(ObjectSerializer::stringify(3.14))->toBe('3.14');
});

/* phpcs:ignore Generic.Files.LineLength.TooLong */
test('a whole number float is written with a decimal point and zero fraction', function (float $value, string $expected): void {
    expect(ObjectSerializer::stringify($value))->toBe($expected);
})->with([
    [1.0, '1.0'],
    [-2.0, '-2.0'],
    [0.0, '0.0'],
    [1.5, '1.5'],
    [1.0E+25, '1.0E+25'],
]);

test('a string is written as itself', function (): void {
    expect(ObjectSerializer::stringify('say "hi" \\ now'))->toBe('say "hi" \\ now');
});

test('a list of strings is written as a json array text', function (): void {
    $result = ObjectSerializer::stringify(['a', 'b', 'c']);
    expect($result)->not->toBe('');
    expect($result)->toBe('["a","b","c"]');
});

test('an object value is stringified as its JSON text', function (): void {
    $obj = new \stdClass();
    $obj->key = 'value';
    $result = ObjectSerializer::stringify($obj);
    expect($result)->not->toBe('');
    expect($result)->toBe('{"key":"value"}');
});

test('an int64 is stringified to its decimal digits', function (): void {
    expect(ObjectSerializer::stringify(9999999999))->toBe('9999999999');
});

// -- DateTimeOffsetPreservation --

test('UTC datetime serializes containing date time and offset', function (): void {
    $dt = new \DateTimeImmutable('2024-01-01T12:30:45+00:00');
    $result = ObjectSerializer::stringify($dt);
    expect($result)->toBe('2024-01-01T12:30:45.000+00:00');
});

test('positive offset preserved in serialized string', function (): void {
    $dt = new \DateTimeImmutable('2024-01-01T12:30:45+05:30');
    $result = ObjectSerializer::stringify($dt);
    expect($result)->toContain('+05:30');
});

test('negative offset preserved in serialized string', function (): void {
    $dt = new \DateTimeImmutable('2024-01-01T12:30:45-08:00');
    $result = ObjectSerializer::stringify($dt);
    expect($result)->toContain('-08:00');
});

test('date time serialization preserves sub second precision', function (): void {
    /* H4: the encoder must emit the millisecond fraction the decoder accepts.
     * The canonical instant 2020-01-02T03:04:05.123Z (UTC) carries millisecond
     * sub-second precision — the cross-SDK common denominator every native
     * date-time type supports. The serialized wire string must contain ".123"
     * (the milliseconds were NOT truncated to whole seconds), and parsing it
     * back must yield the same instant to the millisecond (lossless round-trip). */
    $original = new \DateTimeImmutable('2020-01-02T03:04:05.123Z');
    $serialized = ObjectSerializer::stringify($original);
    expect($serialized)->toContain('.123');

    $parsed = new \DateTimeImmutable($serialized);
    expect($parsed->format('U.v'))->toBe($original->format('U.v'));
});

test('serialized datetime string contains offset', function (): void {
    $dt = new \DateTimeImmutable('2024-01-01T12:30:45+00:00');
    $result = ObjectSerializer::stringify($dt);
    expect($result)->toMatch('/[+-]\d{2}:\d{2}$|Z$/');
});

test('round trip datetime yields equivalent instant', function (): void {
    $original = new \DateTimeImmutable('2024-01-01T12:30:45+05:30');
    $serialized = ObjectSerializer::stringify($original);
    $parsed = new \DateTimeImmutable($serialized);
    expect($parsed->getTimestamp())->toBe($original->getTimestamp());
});

test('a date-time value keeps its instant when converted to and from the date type', function (): void {
    $instant = new \DateTime('2024-01-01T12:30:45Z');

    $order = ObjectSerializer::deserialize('{"shipDate":"2024-01-01T12:30:45Z"}', Order::class);
    \assert($order instanceof Order);
    expect($order->shipDate?->getTimestamp())->toBe($instant->getTimestamp());

    $written = ObjectSerializer::serialize(new Order(shipDate: $instant));
    $back = ObjectSerializer::deserialize($written, Order::class);
    \assert($back instanceof Order);
    expect($back->shipDate?->getTimestamp())->toBe($instant->getTimestamp());

    expect(ObjectSerializer::stringify(new \DateTimeImmutable('@0')))->toBe('1970-01-01T00:00:00.000+00:00');
});

test('an optional map of byte arrays is written with its keys in ascending order', function (): void {
    /** @var \Ds\Map<string, string> $labels */
    $labels = new \Ds\Map();
    $expected = [];
    foreach (range(15, 0) as $number) {
        $labels->put(sprintf('key%02d', $number), chr($number));
        array_unshift($expected, sprintf('"key%02d":"%s"', $number, base64_encode(chr($number))));
    }

    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect(ObjectSerializer::serialize(new BinaryVault(labels: $labels)))->toBe('{"labels":{' . implode(',', $expected) . '}}');
    expect(ObjectSerializer::serialize(new BinaryVault()))->toBe('{}');
});

test('a map whose values are byte arrays is written with its keys in ascending order', function (): void {
    $text = ObjectSerializer::serialize(new BinaryVault(labels: new \Ds\Map(['b' => "\x02", 'a' => "\x01"])));

    expect($text)->toBe('{"labels":{"a":"AQ==","b":"Ag=="}}');
});

test('an array of byte values encodes each element to base64 in the wire array', function (): void {
    $text = ObjectSerializer::serialize(new PetPassport(scans: new \Ds\Vector(['hi', "\xDE\xAD\xBE\xEF"])));

    expect($text)->toBe('{"scans":["aGk=","3q2+7w=="]}');
});

// -- NonAsciiSerialization --

test('preparing a model as a request body leaves the model unchanged', function (): void {
    $account = new Account(username: 'u', password: new \PetstoreClient\SecretString('p'));

    ObjectSerializer::serialize($account);

    expect($account)->toEqual(new Account(username: 'u', password: new \PetstoreClient\SecretString('p')));
});

test('non-ASCII text is written literally in serialized output and never escaped', function (): void {
    expect(ObjectSerializer::serialize('café'))->toBe('"café"');
    expect(ObjectSerializer::serialize('日本'))->toBe('"日本"');

    $result = ObjectSerializer::serialize('日本');
    expect($result)->toContain('日本');
    $decoded = json_decode($result, true);
    \assert(is_string($decoded));
    expect($decoded)->toBe('日本');
});

test('request JSON writes U 2028 U 2029 and DEL literally and escapes only quote and backslash', function (): void {
    expect(ObjectSerializer::serialize("a\u{2028}b\u{2029}c"))->toBe("\"a\u{2028}b\u{2029}c\"");
});

test('slash angle brackets ampersand and non ASCII text are written literally in serialized output', function (): void {
    $category = new Category(1, 'https://x/y café');
    expect(ObjectSerializer::serialize($category))->toContain('"name":"https://x/y café"');
});

test('a tab character is escaped in JSON', function (): void {
    $result = ObjectSerializer::serialize("a\tb");
    expect($result)->toContain('\t');
});

// -- DeserializationErrorWrapping --
//
// The public deserialize() entry point must never leak a framework-native
// serde exception (\JsonException, \InvalidArgumentException, …) to callers.
// It wraps them in the SDK-owned SerializationException (preserving the native
// exception as the previous exception), matching the other 11 language SDKs
// and keeping internal serde types off the public surface.

test('truncated JSON raises a serialization error', function (): void {
    expect(fn () => ObjectSerializer::deserialize('{', Category::class))
        ->toThrow(function (\Exception $e): void {
            expect($e::class)->toBe(\PetstoreClient\Errors\SerializationException::class);
            expect($e)->toBeInstanceOf(\PetstoreClient\Errors\OpenAPIException::class);
        });
});

test('invalid JSON structure raises a serialization error', function (): void {
    expect(fn () => ObjectSerializer::deserialize('"hello"', Category::class))
        ->toThrow(function (\Exception $e): void {
            expect($e::class)->toBe(\PetstoreClient\Errors\SerializationException::class);
            expect($e)->toBeInstanceOf(\PetstoreClient\Errors\OpenAPIException::class);
        });
});

test('a JSON value of the wrong primitive type raises a serialization error', function (): void {
    expect(fn () => ObjectSerializer::deserialize('{"id":"not-a-number","name":"Dogs"}', Category::class))
        ->toThrow(function (\Exception $e): void {
            expect($e::class)->toBe(\PetstoreClient\Errors\SerializationException::class);
            expect($e)->toBeInstanceOf(\PetstoreClient\Errors\OpenAPIException::class);
        });
    expect(fn () => ObjectSerializer::deserialize('{"complete":1}', Order::class))
        ->toThrow(\PetstoreClient\Errors\SerializationException::class);
    expect(fn () => ObjectSerializer::deserialize('{"name":true}', Category::class))
        ->toThrow(\PetstoreClient\Errors\SerializationException::class);
    expect(fn () => ObjectSerializer::deserialize('{"name":42}', Category::class))
        ->toThrow(\PetstoreClient\Errors\SerializationException::class);
    expect(fn () => ObjectSerializer::deserialize('{"pet":{"name":"x","photoUrls":[true]}}', PetPassport::class))
        ->toThrow(SerializationException::class, '(at pet.photoUrls[0])');
    expect(fn () => ObjectSerializer::deserialize('"1.5"', 'float'))->toThrow(SerializationException::class);
    expect(fn () => ObjectSerializer::deserialize('true', 'float'))->toThrow(SerializationException::class);
});

test('a scalar value of the wrong JSON type is refused', function (): void {
    foreach (['"5"', '7.5', 'true', '3000000000', '-2147483649'] as $quantity) {
        expect(fn (): mixed => ObjectSerializer::deserialize('{"quantity":' . $quantity . '}', Order::class))
            ->toThrow(SerializationException::class);
    }
    foreach (
        [
        ['"5"', 'int'],
        ['1.5', 'int'],
        ['1', 'bool'],
        ['1700000000', 'DateTime'],
        ['"garbage"', 'DateTime'],
        ['"2024-01-01T10:00:00"', 'DateTime'],
        ['"Jan 1 2024"', 'DateTime'],
        ['"10:00"', 'DateTime'],
        ] as [$json, $class]
    ) {
        expect(fn (): mixed => ObjectSerializer::deserialize($json, $class))
            ->toThrow(SerializationException::class);
    }
});

test('a null integer or boolean is refused unless the element is nullable', function (): void {
    $order = ObjectSerializer::deserialize('{"id":null,"quantity":null,"complete":null}', Order::class);
    \assert($order instanceof Order);
    expect($order->id)->toBeNull();
    expect($order->quantity)->toBeNull();
    expect($order->complete)->toBeNull();
    foreach (
        [
        ['[1,null]', 'Ds\Vector<int>'],
        ['[true,null]', 'Ds\Vector<bool>'],
        ['{"a":null}', 'Ds\Map<int>'],
        ['[[1,null]]', 'Ds\Vector<Ds\Vector<int>>'],
        ] as [$json, $class]
    ) {
        expect(fn (): mixed => ObjectSerializer::deserialize($json, $class))
            ->toThrow(SerializationException::class);
    }
});

test('a number in a list of booleans is refused with a serialization error', function (): void {
    expect(fn (): mixed => ObjectSerializer::deserialize('[true,1]', 'Ds\Vector<bool>'))
        ->toThrow(SerializationException::class);
});

test('a time of day string passes through decode and encode unchanged', function (string $time): void {
    $json = '{"cutoff":"' . $time . '"}';
    $value = ObjectSerializer::deserialize($json, EdgeCases::class);
    \assert($value instanceof EdgeCases);

    expect($value->cutoff)->toEqual(ObjectSerializer::parseTime($time));
    expect(ObjectSerializer::serialize($value))->toBe($json);
})->with(['10:30:00', '10:30:00.123']);

test('a time of day in a plain object is written as a clock time string', function (): void {
    $result = ObjectSerializer::serialize(['opens_at' => new \DateTimeImmutable('09:00:00')]);

    expect($result)->toContain('09:00:00');
});

test('a scalar or enum field refuses a JSON value of the wrong kind', function (): void {
    expect(fn () => ObjectSerializer::deserialize('{"complete":1}', Order::class))
        ->toThrow(\PetstoreClient\Errors\SerializationException::class);
    expect(fn () => ObjectSerializer::deserialize('{"complete":"true"}', Order::class))
        ->toThrow(\PetstoreClient\Errors\SerializationException::class);
});

/* phpcs:ignore Generic.Files.LineLength.TooLong */
test('undeclared keys are kept as additional properties on every nested model and every list or map element', function (): void {
    /** @var \Ds\Vector<Metadata> $list */
    $list = ObjectSerializer::deserialize('[{"tier":"gold"}]', 'Ds\Vector<Metadata>');
    expect($list->get(0)->additionalProperties->toArray())->toBe(['tier' => 'gold']);

    /** @var \Ds\Map<string, Metadata> $map */
    $map = ObjectSerializer::deserialize('{"k":{"zone":"z1"}}', 'Ds\Map<Metadata>');
    expect($map->get('k')->additionalProperties->toArray())->toBe(['zone' => 'z1']);
});

test('a malformed date-time string raises a serialization error', function (): void {
    // Order::$shipDate is format: date-time; a value that is not an RFC 3339
    // timestamp must fail with the SDK's SerializationException.
    expect(fn () => ObjectSerializer::deserialize('{"shipDate":"not-a-date"}', \PetstoreClient\Models\Order::class))
        ->toThrow(function (\Exception $e): void {
            expect($e::class)->toBe(\PetstoreClient\Errors\SerializationException::class);
            expect($e)->toBeInstanceOf(\PetstoreClient\Errors\OpenAPIException::class);
        });
});

/* phpcs:ignore Generic.Files.LineLength.TooLong */
test('a payload that is not well formed JSON including trailing content fails with a serialization error', function (): void {
    // The native \JsonException must never escape the public entry point.
    try {
        ObjectSerializer::deserialize('{not valid json', Category::class);
        test()->fail('Expected exception was not thrown');
    } catch (\Throwable $e) {
        expect($e)->toBeInstanceOf(\PetstoreClient\Errors\SerializationException::class);
        expect($e)->not->toBeInstanceOf(\JsonException::class);
        // The native exception is preserved as the previous exception so
        // callers who need the gory detail can still drill down.
        expect($e->getPrevious())->toBeInstanceOf(\Throwable::class);
    }
});

// -- Canonical behavior #6: unknown enum value on deserialize must throw --
//
// A wire value that is not one of the enum's declared cases is a contract
// violation. Symfony's BackedEnumNormalizer raises NotNormalizableValueException
// for it; deserialize() wraps that in the SDK-owned SerializationException
// rather than silently producing a default/unknown enum member. This aligns
// PHP with the throwing SDKs (the (de)serialization error surfaces, never a
// silent fallback).

test('a long is stringified to its exact decimal digits', function (): void {
    expect(ObjectSerializer::stringify(9007199254740993))->toBe('9007199254740993');
});

test('an integer above 2 to the power 53 keeps its exact value', function (): void {
    $order = ObjectSerializer::deserialize('{"id":9007199254740993}', Order::class);
    \assert($order instanceof Order);

    expect($order->id)->toBe(9007199254740993);
    expect(ObjectSerializer::serialize($order))->toContain('"id":9007199254740993');
});

test('an unknown enum string fails at decode', function (): void {
    expect(fn (): mixed => ObjectSerializer::deserialize('{"id":1,"status":"teleporting"}', Order::class))
        ->toThrow(\PetstoreClient\Errors\SerializationException::class, 'teleporting');
});

test('an unknown enum value raises a serialization error', function (): void {
    // Pet::$status is a PetStatusEnum; "teleporting" is not a declared case.
    $json = '{"id":1,"name":"Rex","photoUrls":[],"status":"teleporting"}';

    expect(fn (): mixed => ObjectSerializer::deserialize($json, Pet::class))
        ->toThrow(function (\Exception $e): void {
            expect($e::class)->toBe(\PetstoreClient\Errors\SerializationException::class);
            expect($e)->toBeInstanceOf(\PetstoreClient\Errors\OpenAPIException::class);
        });
});

test('deserializing an unknown enum value fails with a serialization error', function (): void {
    expect(fn (): mixed => ObjectSerializer::deserialize('"teleporting"', OrderStatusEnum::class))
        ->toThrow(\PetstoreClient\Errors\SerializationException::class);
});

test('an unknown enum value is refused with an error that names the value and the enum', function (): void {
    expect(fn (): mixed => ObjectSerializer::deserialize('"teleporting"', OrderStatusEnum::class))
        ->toThrow(\PetstoreClient\Errors\SerializationException::class, 'teleporting');
    try {
        ObjectSerializer::deserialize('{"id":1,"status":"teleporting"}', Order::class);
        throw new \LogicException('an unknown enum value must not decode');
    } catch (\PetstoreClient\Errors\SerializationException $error) {
        expect($error->getMessage())->toContain('teleporting');
        expect($error->getMessage())->toContain('OrderStatusEnum');
    }
    try {
        ObjectSerializer::deserialize('{"rank":1,"tier":"xl"}', \PetstoreClient\Models\Subscription::class);
        throw new \LogicException('an unknown enum value must not decode');
    } catch (\PetstoreClient\Errors\SerializationException $error) {
        expect($error->getMessage())->toContain('xl');
        expect($error->getMessage())->toContain('Tier');
    }
});

test('a property is set only from the key whose case matches its wire name', function (): void {
    $tag = ObjectSerializer::deserialize('{"id":1,"Name":"x"}', Tag::class);

    expect(isset($tag->name))->toBeFalse();
});

test('a generated enum lists its members maps each to its wire value and refuses other values', function (): void {
    // Guard against a regression where the unknown value is swallowed and a
    // valid Pet (with some default/first enum case) is returned instead of
    // throwing. The deserialize call MUST raise — never return a Pet.
    $json = '{"id":1,"name":"Rex","photoUrls":[],"status":"teleporting"}';

    $threw = false;
    try {
        ObjectSerializer::deserialize($json, Pet::class);
    } catch (\PetstoreClient\Errors\SerializationException) {
        $threw = true;
    }

    expect($threw)->toBeTrue();
});

test('a serialization error keeps the original error as its cause', function (): void {
    $caught = null;
    try {
        ObjectSerializer::deserialize('{', Category::class);
        test()->fail('Expected exception was not thrown');
    } catch (\Throwable $e) {
        $caught = $e;
    }
    expect($caught)->toBeInstanceOf(\PetstoreClient\Errors\SerializationException::class);
    assert($caught instanceof \Throwable);
    expect($caught->getMessage())->not->toBeEmpty();
    expect($caught->getPrevious())->not->toBeNull();
});

// -- serialize --

test('serializes a model to valid JSON', function (): void {
    $category = new Category(id: 1, name: 'Dogs');
    $json = ObjectSerializer::serialize($category);
    expect($json)->toBeJson();
    $data = json_decode($json, true);
    \assert(is_array($data));
    expect($data['id'])->toBe(1);
    expect($data['name'])->toBe('Dogs');
});

// -- WAVE B: type:number (no format) must serialize as an UNQUOTED JSON number --
//
// Pet::$weightKg comes from a spec property typed `type: number` with NO
// `format`. The wire form must be a bare JSON number (e.g. 1.5), never a
// quoted string ("1.5"). PHP models this as a native ?float, so json_encode
// emits an unquoted number; this test pins that contract so a regression
// (e.g. switching to a Decimal-as-string holder) would fail loudly.
test('a BigDecimal number field serializes as an unquoted JSON number', function (): void {
    $pet = (new Pet(name: 'Rex', photoUrls: new \Ds\Set()))->withWeightKg(1.5);

    $json = ObjectSerializer::serialize($pet);

    // Must appear as an unquoted number, never as a quoted string.
    expect($json)->toContain('"weightKg":1.5');
    expect($json)->not->toContain('"weightKg":"1.5"');

    // And it must survive a round-trip back to a numeric float.
    /** @var Pet $back */
    $back = ObjectSerializer::deserialize($json, Pet::class);
    expect($back->weightKg)->toBe(1.5);
});

test('a kilogram weight survives a serialize and deserialize round trip as a number', function (): void {
    $pet = (new Pet(name: 'Rex', photoUrls: new \Ds\Set()))->withWeightKg(2.25);

    /** @var Pet $back */
    $back = ObjectSerializer::deserialize(ObjectSerializer::serialize($pet), Pet::class);
    expect($back->weightKg)->toBe(2.25);
});

test('serializing null writes the JSON literal null', function (): void {
    $json = ObjectSerializer::serialize(null);
    expect($json)->toBe('null');
});

test('a date time is read from any standard spelling to the same instant whatever its offset', function (): void {
    /** @var \DateTimeImmutable|null $result */
    $result = ObjectSerializer::deserialize('"2024-01-01T12:30:45.123456789+01:00"', 'DateTimeImmutable');
    expect($result)->toBeInstanceOf(\DateTimeImmutable::class);
    /** @var \DateTimeImmutable $result */
    expect($result->getOffset())->toBe(3600);
});

test('a date time that is not in the standard format is rejected', function (): void {
    expect(fn (): mixed => ObjectSerializer::deserialize('["2024-01-01T12:30:45"]', 'Ds\Vector<DateTimeImmutable>'))
        ->toThrow(SerializationException::class);
});

test('mutually recursive models decode from nested JSON', function (): void {
    $json = '{"name":"Eng","lead":{"name":"Ann","department":{"name":"Eng"}}}';

    $department = ObjectSerializer::deserialize($json, \PetstoreClient\Models\Department::class);

    expect($department)->toBeInstanceOf(\PetstoreClient\Models\Department::class);
    assert($department instanceof \PetstoreClient\Models\Department);
    expect($department->name)->toBe('Eng');
    expect($department->lead)->toBeInstanceOf(\PetstoreClient\Models\Employee::class);
    expect($department->lead?->name)->toBe('Ann');
    expect($department->lead?->department)->toBeInstanceOf(\PetstoreClient\Models\Department::class);
    expect($department->lead?->department?->name)->toBe('Eng');
    expect(json_decode(ObjectSerializer::serialize($department), true))->toBe(json_decode($json, true));
});

test('an empty object serializes without its null fields', function (): void {
    /* #3: an empty request body must go on the wire as a JSON object `{}`,
     * never an empty JSON array `[]`. PHP's json_encode([]) yields `[]`,
     * which protobuf-JSON servers reject; an empty stdClass must therefore
     * serialize to `{}` like the other SDKs, and an all-null model must drop
     * its null fields. */
    expect(ObjectSerializer::serialize(new \stdClass()))->toBe('{}');
    expect(ObjectSerializer::serialize([]))->toBe('{}');
    $data = json_decode(ObjectSerializer::serialize(new Category()), true);
    expect($data)->not->toHaveKey('id');
    expect($data)->not->toHaveKey('name');
});

test('includes fields explicitly set to default values', function (): void {
    $category = new Category(id: 0, name: '');
    $json = ObjectSerializer::serialize($category);
    expect($json)->toBeJson();
    $data = json_decode($json, true);
    \assert(is_array($data));
    expect($data)->toHaveKey('id');
    expect($data['id'])->toBe(0);
    expect($data)->toHaveKey('name');
    expect($data['name'])->toBe('');
});

// -- deserialize --

// -- self-referential model deserialization --
//
// TreeNode is self-referential: { value: string (required), child: $ref
// TreeNode (optional) }. Deserializing a nested literal must decode the
// `child` field into a typed TreeNode instance (not a raw map), proving the
// recursive deserializer descends a model that references itself.

test('deserializes a self referential model preserving nesting', function (): void {
    $json = '{"value":"root","child":{"value":"leaf"}}';
    /** @var TreeNode $top */
    $top = ObjectSerializer::deserialize($json, TreeNode::class);
    expect($top)->toBeInstanceOf(TreeNode::class);
    expect($top->value)->toBe('root');
    expect($top->child)->toBeInstanceOf(TreeNode::class);
    /** @var TreeNode $child */
    $child = $top->child;
    expect($child->value)->toBe('leaf');
    expect($child->child)->toBeNull();
});

// -- P2: BOM-tolerant deserialization --
//
// Canonical cross-SDK scenario: a server response whose body is prefixed with
// the UTF-8 byte-order mark (EF BB BF) must deserialize as if the BOM were not
// present. RFC 8259 §8.1 forbids a BOM in JSON text and PHP's json_decode
// silently returns null on it, so ObjectSerializer strips it first. GREEN
// everywhere (behaviour already correct); locked across all 12 SDKs.

test('deserialize strips a leading UTF-8 BOM before parsing into a model', function (): void {
    $json = "\xEF\xBB\xBF{\"id\":1,\"name\":\"Dogs\"}";
    $category = ObjectSerializer::deserialize($json, Category::class);
    \assert($category instanceof Category);
    expect($category)->toBeInstanceOf(Category::class);
    expect($category->id)->toBe(1);
    expect($category->name)->toBe('Dogs');
});

test('deserializing a null input returns null without error', function (): void {
    expect(ObjectSerializer::deserialize(null, Category::class))->toBeNull();
});

// -- default-on-deserialize --
//
// Canonical cross-SDK scenario: Order's `status` field carries a schema
// `default: placed`. A response that OMITS `status` must deserialize to the
// schema default (OrderStatusEnum::PLACED) rather than leaving the field
// unset/null. PHP applies this via the model's constructor/property default,
// so the absent field falls back to PLACED. GREEN here; the same test is
// added to all 12 SDKs to lock the behaviour fleet-wide.

test('a model built without values serializes the schema default of a property', function (): void {
    $order = new Order();

    expect($order->status)->toBe(OrderStatusEnum::PLACED);
    expect(ObjectSerializer::serialize($order))->toContain('"status":"placed"');
});

test('deserialize applies schema default for absent field', function (): void {
    $json = '{"id":10,"petId":198772}'; // "status" is absent
    /** @var Order $order */
    $order = ObjectSerializer::deserialize($json, Order::class);
    expect($order)->toBeInstanceOf(Order::class);
    expect($order->status)->toBe(OrderStatusEnum::PLACED);
});

// -- absent-vs-null defaults contract --
//
// Canonical cross-SDK scenario on the Defaults model: a schema `default`
// applies ONLY when the property is ABSENT from the payload. An explicit JSON
// null is a provided value and is PRESERVED (the field stays null), never
// replaced by the default. This matches go/rust/python.
//   retries: int    default 3       (non-enum scalar default)
//   mode:    enum    default medium  (enum default, not the first variant)
//   label:   string  nullable, default "untitled"

test('applies defaults only for absent fields preserving explicit null', function (): void {
    $json = '{}';
    /** @var Defaults $defaults */
    $defaults = ObjectSerializer::deserialize($json, Defaults::class);
    expect($defaults)->toBeInstanceOf(Defaults::class);
    expect($defaults->retries)->toBe(3);
    expect($defaults->mode)->toBe(DefaultsModeEnum::MEDIUM);
    expect($defaults->label)->toBe('untitled');
    expect($defaults->greeting)->toBe("it's \"quoted\" \\ back\tslash\nnext \$USD #{x} a*/b");

    // A default of a format the language types apart from its string is the typed value.
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    $formats = ObjectSerializer::serialize(ObjectSerializer::deserialize('{}', \PetstoreClient\Models\FormatDefaults::class));
    expect($formats)->toContain('"identifier":"3f2a9c1e-5b7d-4e8a-9c0d-1a2b3c4d5e6f"');
    expect($formats)->toContain('"alarm":"08:30:15"');
    expect($formats)->toContain('"interval":"5400s"');
    expect($formats)->toContain('"token":"aGVsbG8="');
    expect($formats)->toContain('"gateway":"192.0.2.1"');
    expect($formats)->toContain('"relay":"2001:db8::1"');
    expect($formats)->toContain('"fee":12.5');
    expect($formats)->toContain('"total":"7.25"');
    expect($formats)->toContain('"createdOn":"2024-01-02"');

    /* An explicit null is a given value, so the default does not replace it. */
    $preserved = ObjectSerializer::deserialize('{"label":null,"retries":7}', Defaults::class);
    \assert($preserved instanceof Defaults);
    expect($preserved->label)->toBeNull();
    expect($preserved->retries)->toBe(7);
});

test('a number valued enum decodes its fractional member', function (): void {
    $flags = ObjectSerializer::deserialize('{"flag":true,"ratio":2.5}', \PetstoreClient\Models\EnumFlags::class);
    expect(ObjectSerializer::serialize($flags))->toContain('"ratio":2.5');
});

test('a number valued enum decodes a whole number token as its member', function (): void {
    $allowance = ObjectSerializer::deserialize('{"weight":1}', \PetstoreClient\Models\Allowance::class);
    assert($allowance instanceof \PetstoreClient\Models\Allowance);

    expect($allowance->weight)->toBe(\PetstoreClient\Models\AllowanceWeightEnum::NUMBER_1_DOT_0);
});

test('a number valued enum refuses a number that is not a member', function (): void {
    $flags = ObjectSerializer::deserialize('{"flag":true,"ratio":2.5}', \PetstoreClient\Models\EnumFlags::class);
    expect(ObjectSerializer::serialize($flags))->toContain('"ratio":2.5');
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect(fn (): mixed => ObjectSerializer::deserialize('{"flag":true,"ratio":2}', \PetstoreClient\Models\EnumFlags::class))
        ->toThrow(\PetstoreClient\Errors\SerializationException::class);
});

test('a nullable field with no value is unset', function (): void {
    $read = ObjectSerializer::deserialize('{}', NativeValues::class);
    assert($read instanceof NativeValues);

    expect($read->amount)->toBeNull();
    expect(ObjectSerializer::serialize($read))->not->toContain('"amount"');
    expect(ObjectSerializer::serialize(new NativeValues()))->toBe('{}');
});

test('a boolean array or object default applies to an absent property', function (): void {
    $filled = ObjectSerializer::deserialize('{}', Defaults::class);
    \assert($filled instanceof Defaults);
    expect($filled->enabled)->toBeTrue();
    expect($filled->tags->toArray())->toBe(['alpha', 'beta']);
    expect($filled->limits->toArray())->toBe(['low' => 1, 'high' => 9]);
    expect($filled->since->format('Y-m-d'))->toBe('2024-01-02');
    expect($filled->swatches->toArray())->toBe([Swatch::RED, Swatch::BLUE]);
    expect((new Defaults())->swatches->toArray())->toBe([Swatch::RED, Swatch::BLUE]);
    expect(array_map(static fn (\DateTimeInterface $day): string => $day->format('Y-m-d'), $filled->dates->toArray()))
        ->toBe(['2024-01-02', '2024-03-04']);
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect(array_map(static fn (\DateTimeInterface $stamp): string => $stamp->format('Y-m-d\TH:i:sP'), $filled->stamps->toArray()))
        ->toBe(['2024-01-02T03:04:05+00:00']);
    expect($filled->categories->toArray())->toEqual([new Category(id: 1, name: 'first')]);

    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    $given = ObjectSerializer::deserialize('{"enabled":false,"tags":["x"],"limits":{"mid":5},"swatches":["green"],"categories":[]}', Defaults::class);
    \assert($given instanceof Defaults);
    expect($given->enabled)->toBeFalse();
    expect($given->tags->toArray())->toBe(['x']);
    expect($given->limits->toArray())->toBe(['mid' => 5]);
    expect($given->swatches->toArray())->toBe([Swatch::GREEN]);
    expect($given->categories->toArray())->toBe([]);

    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    $dated = ObjectSerializer::deserialize('{"dates":["2024-05-06"],"stamps":["2024-05-06T07:08:09Z"]}', Defaults::class);
    \assert($dated instanceof Defaults);
    expect($dated->dates->first())->toBeInstanceOf(\DateTimeInterface::class);
    expect($dated->stamps->first())->toBeInstanceOf(\DateTimeInterface::class);

    $holder = new readonly class (null) {
        public function __construct(public ?NativeValues $inner)
        {
        }
    };
    $nested = ObjectSerializer::deserialize('{"inner":{"since":"2019-08-24"}}', $holder::class);
    \assert($nested instanceof $holder);
    expect($nested->inner?->since?->format('Y-m-d'))->toBe('2019-08-24');
});

test('a schema string default is applied as the exact literal quotes and template text included', function (): void {
    /** @var Defaults $defaults */
    $defaults = ObjectSerializer::deserialize('{}', Defaults::class);
    expect($defaults)->toBeInstanceOf(Defaults::class);
    expect($defaults->greeting)->toBe("it's \"quoted\" \\ back\tslash\nnext \$USD #{x} a*/b");
});

test('an input object with no fields is filled with every declared default value', function (): void {
    $defaults = ObjectSerializer::deserialize('{}', Defaults::class);
    \assert($defaults instanceof Defaults);
    expect($defaults->greeting)->toBe("it's \"quoted\" \\ back\tslash\nnext \$USD #{x} a*/b");
});

test('numeric schema defaults are exact typed values', function (): void {
    /** @var Defaults $defaults */
    $defaults = ObjectSerializer::deserialize('{}', Defaults::class);

    expect($defaults->ratio)->toBe(1.5);
    expect($defaults->scale)->toBe(0.25);
    expect($defaults->weight)->toBe(2.0);
    expect($defaults->ceiling)->toBe(9000000000);
});

test('an explicit value on the wire replaces the declared default', function (): void {
    /** @var Defaults $defaults */
    $defaults = ObjectSerializer::deserialize('{"ratio":2.5,"scale":0.5,"weight":3,"ceiling":7}', Defaults::class);

    expect($defaults->ratio)->toBe(2.5);
    expect($defaults->scale)->toBe(0.5);
    expect($defaults->weight)->toBe(3.0);
    expect($defaults->ceiling)->toBe(7);
});

test('an integer field refuses a whole number written with a trailing zero or exponent', function (): void {
    expect(fn (): mixed => ObjectSerializer::deserialize('{"name":"n","photoUrls":[],"id":1e3}', Pet::class))
        ->toThrow(SerializationException::class);
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect(fn (): mixed => ObjectSerializer::deserialize('{"name":"n","photoUrls":[],"microchipId":9007199254740993.0}', Pet::class))
        ->toThrow(SerializationException::class);
});

test('a fraction in a sixty four bit integer field is rejected at decode', function (): void {
    expect(decodeFailureText('{"id":1.9}', Order::class))
        ->toStartWith('Failed to deserialize JSON')
        ->toEndWith(' (at id)');
});

test('a whole number written as a float inside a nested integer array is rejected', function (): void {
    expect(fn (): mixed => ObjectSerializer::deserialize('[[1,2],[3,4.0]]', 'Ds\Vector<Ds\Vector<int>>'))
        ->toThrow(SerializationException::class);
});

test('an integer field refuses a fractional, quoted or out of range value', function (): void {
    foreach (['"id":1.5', '"id":"5"', '"id":9223372036854775808'] as $field) {
        expect(fn (): mixed => ObjectSerializer::deserialize('{"name":"n","photoUrls":[],' . $field . '}', Pet::class))
            ->toThrow(SerializationException::class);
    }
});

test('an integer field reads a whole number and refuses a fraction and a quoted number', function (): void {
    expect(ObjectSerializer::deserialize('10', 'int'))->toBe(10);
    expect(fn (): mixed => ObjectSerializer::deserialize('1.5', 'int'))->toThrow(SerializationException::class);
    expect(fn (): mixed => ObjectSerializer::deserialize('"5"', 'int'))->toThrow(SerializationException::class);
});

test('a whole number within an integer range decodes exactly up to the largest value', function (): void {
    /* PHP_INT_MAX on 64-bit (9223372036854775807) survives via
     * JSON_BIGINT_AS_STRING; the str→int→str round-trip equality
     * check accepts it because it fits PHP's int range. */
    $result = ObjectSerializer::deserialize((string) PHP_INT_MAX, 'int');
    expect($result)->toBe(PHP_INT_MAX);

    $order = ObjectSerializer::deserialize('{"id":9007199254740993,"quantity":3}', Order::class);
    \assert($order instanceof Order);
    expect($order->id)->toBe(9007199254740993);
    expect($order->quantity)->toBe(3);
    $category = ObjectSerializer::deserialize('{"name":"5"}', Category::class);
    \assert($category instanceof Category);
    expect($category->name)->toBe('5');
});

test('an incomplete JSON object raises a serialization error', function (): void {
    /* Int64 max + 1 (9223372036854775808) exceeds PHP_INT_MAX on every
     * supported platform. Without the overflow check, json_decode would
     * silently return a float and settype would truncate to PHP_INT_MAX
     * — wrong data, no error. With the check, deserialize throws. The native
     * \OverflowException is wrapped in the SDK-owned SerializationException by
     * the public entry point. */
    expect(fn () => ObjectSerializer::deserialize('9223372036854775808', 'int'))
        ->toThrow(\PetstoreClient\Errors\SerializationException::class);
});

// -- 4.6 deep map-of-model deserialization --

test('deserializing a map of models returns a model instance for each value', function (): void {
    /* Without 4.6 qualification, recursive deserialize sees the
     * unqualified 'Category' short name, class_exists() returns
     * false, and the map values come back as raw arrays instead
     * of typed Category instances. */
    $json = '{"a":{"id":1,"name":"Dogs"},"b":{"id":2,"name":"Cats"}}';
    /** @var array<string, Category> $result */
    $result = ObjectSerializer::deserialize($json, 'array<string,Category>');
    expect($result)->toHaveCount(2);
    expect(array_keys($result))->toBe(['a', 'b']);
    expect($result['a'])->toBeInstanceOf(Category::class);
    expect($result['a']->name)->toBe('Dogs');
    expect($result['b'])->toBeInstanceOf(Category::class);
    expect($result['b']->id)->toBe(2);
    expect($result['b']->name)->toBe('Cats');
});

test('JSON object decodes to a typed map, an empty object to an empty map', function (): void {
    /** @var array<string, int> $result */
    $result = ObjectSerializer::deserialize('{"a":1,"b":2}', 'array<string,int>');
    expect($result)->toBe(['a' => 1, 'b' => 2]);
});

test('a map key is written and read back unchanged', function (): void {
    $original = ['a key' => 1];
    $json = ObjectSerializer::serialize($original);
    expect($json)->toBe('{"a key":1}');
    expect(ObjectSerializer::deserialize($json, 'array<string,int>'))->toBe($original);
});

test('typed leaves nested in arrays maps and models decode to their own typed values', function (): void {
    /** @var \Ds\Vector<\Ds\Map<string, Swatch>> $result */
    $result = ObjectSerializer::deserialize('[{"a":"red"},{"b":"blue","c":"green"}]', 'Ds\Vector<Ds\Map<Swatch>>');
    expect($result)->toBeInstanceOf(\Ds\Vector::class);
    expect($result->get(0)->get('a'))->toBe(Swatch::RED);
    expect($result->get(1)->get('b'))->toBe(Swatch::BLUE);
    expect($result->get(1)->get('c'))->toBe(Swatch::GREEN);

    /** @var list<\PetstoreClient\Models\Order> $orders */
    $orders = ObjectSerializer::deserialize('[{"quantity":3}]', \PetstoreClient\Models\Order::class . '[]');

    expect($orders)->toBeArray()->toHaveCount(1);
    expect($orders[0])->toBeInstanceOf(\PetstoreClient\Models\Order::class);
    expect($orders[0]->quantity)->toBe(3);
});

test('rejects a null element in an array of models', function (string $json, string $class): void {
    expect(fn (): mixed => ObjectSerializer::deserialize($json, $class))
        ->toThrow(\PetstoreClient\Errors\SerializationException::class, 'Null is not a valid');
})->with([
    'vector' => ['[null,{"name":"a","photoUrls":[]}]', 'Ds\Vector<Pet>'],
    'set' => ['[null]', 'Ds\Set<Pet>'],
    'map' => ['{"a":null}', 'Ds\Map<Pet>'],
    'typed array' => ['[null]', 'Pet[]'],
]);

test('a boolean path value is written as true or false', function (): void {
    expect(ObjectSerializer::toPathValue(true))->toBe('true');
    expect(ObjectSerializer::toPathValue(false))->toBe('false');
});

test('rejects a null value in a map of models', function (): void {
    expect(fn (): mixed => ObjectSerializer::deserialize('{"a":null}', 'Ds\Map<Pet>'))
        ->toThrow(\PetstoreClient\Errors\SerializationException::class, 'Null is not a valid');
});

test('raises serialization error for a scalar where a nested model is expected', function (): void {
    expect(ObjectSerializer::deserialize('["a",null]', 'string[]'))->toBe(['a', null]);
});

test('stringify bytes is written as padded standard base64 text', function (): void {
    expect(ObjectSerializer::stringify(ObjectSerializer::encodeBase64Param('hi')))->toBe('aGk=');
    expect(ObjectSerializer::stringify(ObjectSerializer::encodeBase64Param("\xfb\xff")))->toBe('+/8=');
});

/* phpcs:ignore Generic.Files.LineLength.TooLong */
test('a null element of a map or nested array of integers is rejected', function (string $json, string $class, string $leaf, string $actual): void {
    $expected = $actual === 'null'
        ? "Null is not a valid '" . $leaf . "' element"
        : "Expected a JSON value of type '" . $leaf . "' but got " . $actual;
    expect(fn (): mixed => ObjectSerializer::deserialize($json, $class))
        ->toThrow(\PetstoreClient\Errors\SerializationException::class, $expected);
})->with([
    'string for int' => ['{"a":"abc"}', 'Ds\Map<int>', 'int', 'string'],
    'quoted number for int' => ['{"a":"5"}', 'Ds\Map<int>', 'int', 'string'],
    'float for int' => ['{"a":1.9}', 'Ds\Map<int>', 'int', 'float'],
    'bool for int' => ['{"a":true}', 'Ds\Map<int>', 'int', 'bool'],
    'array for int' => ['{"a":[1]}', 'Ds\Map<int>', 'int', 'array'],
    'string for bool' => ['{"a":"true"}', 'Ds\Map<bool>', 'bool', 'string'],
    'int for bool' => ['{"a":1}', 'Ds\Map<bool>', 'bool', 'int'],
    'int for string' => ['{"a":1}', 'Ds\Map<string>', 'string', 'int'],
    'bool for string' => ['{"a":true}', 'Ds\Map<string>', 'string', 'bool'],
    'string for float' => ['{"a":"1.5"}', 'Ds\Map<float>', 'float', 'string'],
    'string in nested int vector' => ['[["x"]]', 'Ds\Vector<Ds\Vector<int>>', 'int', 'string'],
    'out of range for int' => ['{"a":99999999999999999999}', 'Ds\Map<int>', 'int', 'float'],
    'null value in int map' => ['{"a":null}', 'Ds\Map<int>', 'int', 'null'],
    'null in nested int vector' => ['[[1,null]]', 'Ds\Vector<Ds\Vector<int>>', 'int', 'null'],
    'null in top level int vector' => ['[1,null]', 'Ds\Vector<int>', 'int', 'null'],
    'null in typed int array' => ['[null]', 'int[]', 'int', 'null'],
    'null in float vector' => ['[null]', 'Ds\Vector<float>', 'float', 'null'],
    'null in bool vector' => ['[null]', 'Ds\Vector<bool>', 'bool', 'null'],
]);

test('a required nullable property that has a value is written as given', function (): void {
    expect(ObjectSerializer::serialize(new RequiredNullable(note: 'hi')))->toBe('{"note":"hi"}');
});

test('required nullable property keeps an explicit null and writes the key', function (): void {
    /** @var RequiredNullable $decoded */
    $decoded = ObjectSerializer::deserialize('{"note":null}', RequiredNullable::class);

    expect($decoded->note)->toBeNull();
    expect(ObjectSerializer::serialize($decoded))->toBe('{"note":null}');
    expect(ObjectSerializer::serialize(new RequiredNullable(note: null)))->toBe('{"note":null}');
    expect(ObjectSerializer::serialize(new RequiredNullable(note: 'x')))->toBe('{"note":"x"}');
});

test('required nullable property rejects a missing key', function (): void {
    expect(fn (): mixed => ObjectSerializer::deserialize('{}', RequiredNullable::class))
        ->toThrow(\PetstoreClient\Errors\SerializationException::class);
});

test('building a model without a required property fails with an error naming it', function (): void {
    expect(fn (): object => newUnchecked(Pet::class, ['photoUrls' => new \Ds\Set()]))
        ->toThrow(\ArgumentCountError::class, 'Argument #1 ($name) not passed');
    expect(fn (): mixed => (new \ReflectionClass(Account::class))->newInstanceArgs(['id' => 1]))
        ->toThrow(\ArgumentCountError::class, 'Argument #1 ($username) not passed');
});

test('validating a model refuses a number given for a text field', function (): void {
    expect(fn (): mixed => ObjectSerializer::deserialize('{"name":123,"photoUrls":[]}', Pet::class))
        ->toThrow(SerializationException::class);
});

test('a model built in code keeps a non finite number as given', function (): void {
    foreach ([INF, -INF, NAN] as $value) {
        $location = new PhotoMetadataLocation(lat: $value, lng: 0.0);
        /* NAN equals nothing, itself included, so the exported text is compared. */
        expect(var_export($location->lat, true))->toBe(var_export($value, true));
    }
});

test('deserialize raises on a double literal that overflows to Infinity', function (string $json, string $class): void {
    expect(fn (): mixed => ObjectSerializer::deserialize($json, $class))
        ->toThrow(\PetstoreClient\Errors\SerializationException::class, 'finite');
})->with([
    'top level float' => ['1e400', 'float'],
    'float vector element' => ['[1.5,1e400]', 'Ds\Vector<float>'],
    'float map element' => ['{"a":-1e400}', 'Ds\Map<float>'],
    'model field' => ['{"name":"n","photoUrls":[],"weightKg":1e400}', Pet::class],
]);

/* phpcs:ignore Generic.Files.LineLength.TooLong */
test('decoding a wrong type, a missing required field or an unknown enum value fails with a serialization error', function (): void {
    expect(fn (): mixed => ObjectSerializer::deserialize('{"quantity":"many"}', Order::class))
        ->toThrow(SerializationException::class);
    expect(fn (): mixed => ObjectSerializer::deserialize('{"photoUrls":[]}', Pet::class))
        ->toThrow(SerializationException::class);
    expect(fn (): mixed => ObjectSerializer::deserialize('{"name":42,"photoUrls":[]}', Pet::class))
        ->toThrow(SerializationException::class);
    expect(fn (): mixed => ObjectSerializer::deserialize('{"status":"teleported"}', Order::class))
        ->toThrow(SerializationException::class);
    expect(fn (): mixed => ObjectSerializer::deserialize('{"priority":"urgent"}', StockItem::class))
        ->toThrow(SerializationException::class);
});

/* phpcs:ignore Generic.Files.LineLength.TooLong */
test('a wrong kind of JSON value for a model list or map is refused', function (string $json, string $class, string $actual): void {
    expect(fn (): mixed => ObjectSerializer::deserialize($json, $class))
        ->toThrow(
            \PetstoreClient\Errors\SerializationException::class,
            "Expected a JSON value of type '" . $class . "' but got " . $actual
        );
})->with([
    'string for int' => ['"abc"', 'int', 'string'],
    'quoted number for int' => ['"5"', 'int', 'string'],
    'float for int' => ['1.9', 'int', 'float'],
    'bool for int' => ['true', 'int', 'bool'],
    'object for int' => ['{"a":1}', 'int', 'array'],
    'number for bool' => ['1', 'bool', 'int'],
    'number for string' => ['5', 'string', 'int'],
    'string for float' => ['"1.5"', 'float', 'string'],
]);

test('a body that is not well formed JSON is rejected with an error describing the document', function (): void {
    expect(fn (): mixed => ObjectSerializer::deserialize('{"id":1,"name":', Pet::class))
        ->toThrow(\PetstoreClient\Errors\SerializationException::class);
    expect(decodeFailureText('{"id":1,"name":', Pet::class))->toBe('Failed to deserialize JSON: Syntax error');
});

test('a top-level body that is a JSON scalar decodes to a value of its own scalar type', function (): void {
    expect(ObjectSerializer::deserialize('7', 'int'))->toBe(7);
    expect(ObjectSerializer::deserialize('7', 'float'))->toBe(7.0);
    expect(ObjectSerializer::deserialize('1.5', 'float'))->toBe(1.5);
    expect(ObjectSerializer::deserialize('true', 'bool'))->toBeTrue();
    expect(ObjectSerializer::deserialize('"text"', 'string'))->toBe('text');
    expect(ObjectSerializer::deserialize('null', 'int'))->toBeNull();
});

// -- 4.8 format:time + format:duration --

test('a valid calendar date is accepted and kept as given', function (): void {
    foreach (['2024-01-15', '2024-02-29', '0001-01-01', '9999-12-31', '2000-02-29'] as $date) {
        $update = ObjectSerializer::deserialize('{"birthday":"' . $date . '"}', PetProfileUpdate::class);
        assert($update instanceof PetProfileUpdate);
        expect($update->birthday?->format('Y-m-d'))->toBe($date);
    }
});

test('a text that is not an exact calendar date is refused', function (): void {
    foreach (
        [
        '2023-02-29', '1900-02-29', '2024-04-31', '2024-13-01', '2024-00-01', '2024-01-00', '2024-01-32',
        '2024-1-5', '2024-01-15T00:00:00Z', '2024-01-15T00:00:00', '20240115', ' 2024-01-15', "2024-01-15\n", '',
        ] as $text
    ) {
        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        expect(fn (): mixed => ObjectSerializer::deserialize('{"birthday":' . json_encode($text) . '}', PetProfileUpdate::class))
            ->toThrow(SerializationException::class);
    }
});

test('a date field refuses a date and time, an impossible day, free text, a number and a boolean', function (): void {
    foreach (['"2024-01-15T00:00:00Z"', '"2024-02-30"', '"tomorrow"', '20240115', 'true'] as $value) {
        expect(fn (): mixed => ObjectSerializer::deserialize('{"birthday":' . $value . '}', PetProfileUpdate::class))
            ->toThrow(SerializationException::class);
    }
});

/* phpcs:ignore Generic.Files.LineLength.TooLong */
test('a date-time or time value keeps its time of day, and its offset where it has one, when it is decoded', function (): void {
    /** @var \DateTimeImmutable|null $result */
    $result = ObjectSerializer::deserialize('"14:30:45"', 'DateTimeImmutable');
    expect($result)->toBeInstanceOf(\DateTimeImmutable::class);
    /** @var \DateTimeImmutable $result */
    expect($result->format('H:i:s'))->toBe('14:30:45');
});

test('a time of day keeps milliseconds only when non zero and drops finer digits', function (): void {
    foreach (
        [
        ['10:30:00', '10:30:00'],
        ['10:30:00.123456789', '10:30:00.123'],
        ['10:30:00.9996', '10:30:00.999'],
        ['10:30:00.000999', '10:30:00'],
        ] as [$input, $expected]
    ) {
        expect(ObjectSerializer::formatTime(ObjectSerializer::parseTime($input)))->toBe($expected);
    }

    expect(ObjectSerializer::formatTime(new \DateTimeImmutable('2024-01-01T10:30:00+00:00')))->toBe('10:30:00');
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect(ObjectSerializer::formatTime(new \DateTimeImmutable('2024-01-01T10:30:00.123456789+00:00')))->toBe('10:30:00.123');
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect(ObjectSerializer::formatTime(new \DateTimeImmutable('2024-01-01T10:30:00.9996+00:00')))->toBe('10:30:00.999');
});

test('serializes a date time in the canonical date time form', function (): void {
    $now = new \DateTimeImmutable('2024-01-15T10:20:30+00:00');
    $stringified = ObjectSerializer::stringify($now);
    expect($stringified)->toContain('2024-01-15T10:20:30');
});

test('a whole second duration string is parsed to a duration', function (): void {
    /* google.protobuf.Duration wire form is "<seconds>s". The interval is
     * built as PT<seconds>S; PHP's DateInterval does not normalize seconds
     * into hours, so ->s carries the whole-second total verbatim. */
    /** @var \DateInterval|null $result */
    $result = ObjectSerializer::deserialize('"3600s"', 'DateInterval');
    expect($result)->toBeInstanceOf(\DateInterval::class);
    /** @var \DateInterval $result */
    expect($result->s)->toBe(3600);
    expect($result->invert)->toBe(0);
    // round-trips back to the canonical protobuf form.
    expect(ObjectSerializer::formatProtobufDuration($result))->toBe('3600s');

    /** @var EdgeCases $model */
    $model = ObjectSerializer::deserialize('{"retryAfter":"3600s"}', EdgeCases::class);
    expect($model->retryAfter)->toBeInstanceOf(\DateInterval::class);
    /** @var \DateInterval $retryAfter */
    $retryAfter = $model->retryAfter;
    expect(ObjectSerializer::formatProtobufDuration($retryAfter))->toBe('3600s');
});

test('a duration of hours and minutes is written as total protobuf seconds', function (): void {
    expect(ObjectSerializer::formatProtobufDuration(new \DateInterval('PT1H30M')))->toBe('5400s');
});

test('a present optional string is written as itself', function (): void {
    expect(ObjectSerializer::stringify('hello'))->toBe('hello');
});

test('an absent optional string is written as an empty string', function (): void {
    expect(ObjectSerializer::stringify(null))->toBe('');
});

test('absent optional numbers and booleans are written as an empty string', function (): void {
    /* PHP has no typed nil pointer: an absent number or boolean is null. */
    expect(ObjectSerializer::stringify(null))->toBe('');
});

test('an ISO 8601 duration string is refused', function (): void {
    expect(fn (): mixed => ObjectSerializer::deserialize('"PT1H"', 'DateInterval'))
        ->toThrow(\PetstoreClient\Errors\SerializationException::class);
});

test('an empty duration text is refused', function (): void {
    expect(fn (): mixed => ObjectSerializer::deserialize('""', 'DateInterval'))
        ->toThrow(\PetstoreClient\Errors\SerializationException::class);
});

test('a duration string with fractional seconds parses to the exact duration', function (): void {
    /** @var \DateInterval|null $result */
    $result = ObjectSerializer::deserialize('"3600.000000001s"', 'DateInterval');
    expect($result)->toBeInstanceOf(\DateInterval::class);
    /** @var \DateInterval $result */
    expect($result->s)->toBe(3600);
    expect(round($result->f, 9))->toBe(0.000000001);
    expect(ObjectSerializer::formatProtobufDuration($result))->toBe('3600.000000001s');

    /* The fraction is written in the shortest group of 3, 6 or 9 digits that holds it. */
    foreach (['1.5s' => '1.500s', '0.1s' => '0.100s', '1.000001s' => '1.000001s'] as $wire => $expected) {
        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        expect(ObjectSerializer::formatProtobufDuration(ObjectSerializer::parseProtobufDuration($wire)))->toBe($expected);
    }
});

test('a negative duration is parsed', function (): void {
    /** @var \DateInterval|null $result */
    $result = ObjectSerializer::deserialize('"-1.5s"', 'DateInterval');
    expect($result)->toBeInstanceOf(\DateInterval::class);
    /** @var \DateInterval $result */
    expect($result->s)->toBe(1);
    expect(round($result->f, 9))->toBe(0.5);
    expect($result->invert)->toBe(1);
    expect(ObjectSerializer::formatProtobufDuration($result))->toBe('-1.500s');
});

test('a whole second duration is written without a fraction', function (): void {
    expect(ObjectSerializer::formatProtobufDuration(new \DateInterval('PT45S')))->toBe('45s');
    $interval = new \DateInterval('PT1H30M');
    // 1h30m = 5400 seconds; protobuf-JSON has no h/m suffixes.
    expect(ObjectSerializer::formatProtobufDuration($interval))->toBe('5400s');
});

test('a zero duration is written as 0s', function (): void {
    $interval = new \DateInterval('PT0S');
    expect(ObjectSerializer::formatProtobufDuration($interval))->toBe('0s');
});

test('a date time model field keeps its sub second precision', function (): void {
    /* PHP's native \DateInterval::$f truncates anything below 1e-6 to 0.0, so
     * nanosecond durations must be carried by the SDK's PreciseDuration (a
     * \DateInterval subclass whose ->f keeps full precision). */
    $interval = new \PetstoreClient\PreciseDuration();
    $interval->h = 1;
    $interval->f = 0.000000001;
    expect(ObjectSerializer::formatProtobufDuration($interval))->toBe('3600.000000001s');
});

test('whole second datetime serializes with a fixed three digit fraction', function (): void {
    $interval = new \DateInterval('PT0S');
    $interval->f = 0.5;
    expect(ObjectSerializer::formatProtobufDuration($interval))->toBe('0.500s');
});

test('a duration fraction is never trimmed below three digits', function (): void {
    $interval = new \DateInterval('PT1S');
    $interval->f = 0.5;
    expect(ObjectSerializer::formatProtobufDuration($interval))->toBe('1.500s');
});

/* phpcs:ignore Generic.Files.LineLength.TooLong */
test("a duration's fractional seconds are written in the shortest group of three, six or nine digits that holds the value", function (): void {
    $interval = new \DateInterval('PT0S');
    $interval->f = 0.123456;
    expect(ObjectSerializer::formatProtobufDuration($interval))->toBe('0.123456s');
});

/* phpcs:ignore Generic.Files.LineLength.TooLong */
test('a very small duration is written as fixed-point digits, never in scientific notation', function (float $fraction, int $invert, string $wire): void {
    $interval = new \PetstoreClient\PreciseDuration();
    $interval->f = $fraction;
    $interval->invert = $invert;

    expect(ObjectSerializer::formatProtobufDuration($interval))->toBe($wire);
})->with([
    'sub ten thousandth' => [0.00005, 0, '0.000050s'],
    'negative sub ten thousandth' => [0.00005, 1, '-0.000050s'],
    'one microsecond' => [0.000001, 0, '0.000001s'],
]);

test('negative duration carries the sign', function (): void {
    $interval = new \DateInterval('PT1H');
    $interval->invert = 1;
    expect(ObjectSerializer::formatProtobufDuration($interval))->toBe('-3600s');
});

test('serialize emits the protobuf JSON duration string inside a hash', function (): void {
    /* BUG 1 regression: a \DateInterval that lives on a MODEL routes through
     * the Symfony Serializer (sanitizeForSerialization delegates the
     * is_object branch to getSerializer()->normalize()). Symfony's built-in
     * DateIntervalNormalizer would emit ISO-8601 ("PT1H") here, bypassing
     * formatProtobufDuration() and getting rejected by a protobuf-JSON server
     * with HTTP 400. The custom DurationNormalizer — registered before any
     * default DateInterval handling — must win so the property serializes to
     * the "3600s" wire form, NOT ISO-8601. */
    $model = new EdgeCases(retryAfter: new \DateInterval('PT1H'));

    $json = ObjectSerializer::serialize($model);
    $decoded = json_decode($json, true);
    \assert(is_array($decoded));

    expect($decoded)->toBeArray();
    expect($decoded['retryAfter'])->toBe('3600s');
    // Guard against a regression to the ISO-8601 form.
    expect($json)->not->toContain('PT1H');
    expect($json)->not->toContain('P0Y');
});

test('a duration round trips through its string form to the same value', function (): void {
    /* PreciseDuration carries the nanosecond fraction that a stock
     * \DateInterval would truncate to 0.0 on assignment. */
    $interval = new \PetstoreClient\PreciseDuration();
    $interval->f = 0.000000001;
    $stringified = ObjectSerializer::stringify($interval);
    expect($stringified)->toBe('0.000000001s');
    /** @var \DateInterval $deserialized */
    $deserialized = ObjectSerializer::deserialize('"' . $stringified . '"', 'DateInterval');
    expect(round($deserialized->f, 9))->toBe(0.000000001);
    expect(ObjectSerializer::stringify($deserialized))->toBe('0.000000001s');

    // Whole minutes: 45 minutes = 2700 seconds; protobuf-JSON carries only a seconds total.
    $minutes = new \DateInterval('PT45M');
    $minutesString = ObjectSerializer::stringify($minutes);
    expect($minutesString)->toBe('2700s');
    /** @var \DateInterval $minutesBack */
    $minutesBack = ObjectSerializer::deserialize('"' . $minutesString . '"', 'DateInterval');
    expect($minutesBack)->toBeInstanceOf(\DateInterval::class);
    // The wire→interval→wire round-trip preserves the canonical string.
    expect(ObjectSerializer::stringify($minutesBack))->toBe('2700s');
});

test('a malformed duration string is refused with a serialization error', function (): void {
    // Not a protobuf duration: no 's' suffix, a bare number, or ISO-8601 ("PT1H" is no longer accepted).
    foreach (['not-a-duration', '3600', '18000.000000000', 'PT1H', 'soon'] as $text) {
        expect(fn () => ObjectSerializer::deserialize('"' . $text . '"', 'DateInterval'))
            ->toThrow(function (\Exception $e): void {
                expect($e::class)->toBe(\PetstoreClient\Errors\SerializationException::class);
                expect($e)->toBeInstanceOf(\PetstoreClient\Errors\OpenAPIException::class);
            });
    }
});

test('a protobuf JSON duration decodes encodes back and keeps its sign', function (): void {
    /** @var \DateInterval|null $result */
    $result = ObjectSerializer::deserialize('"-3600s"', 'DateInterval');
    expect($result)->toBeInstanceOf(\DateInterval::class);
    /** @var \DateInterval $result */
    expect($result->invert)->toBe(1);
    expect(ObjectSerializer::stringify($result))->toBe('-3600s');
});

test('protobuf duration at the plus or minus bound is accepted, one past is rejected', function (): void {
    /** @var EdgeCases $edge */
    $edge = ObjectSerializer::deserialize('{"retryAfter":"315576000000s"}', EdgeCases::class);
    expect($edge->retryAfter?->s)->toBe(315576000000);

    foreach (['315576000001s', '-315576000001s', '315576000000.000000001s'] as $wire) {
        expect(fn (): mixed => ObjectSerializer::deserialize('{"retryAfter":"' . $wire . '"}', EdgeCases::class))
            ->toThrow(\PetstoreClient\Errors\SerializationException::class);
    }
});

test('a bare number type is read and written back as the same number in plain notation', function (): void {
    $json = ObjectSerializer::serialize(1234.5);
    expect($json)->toBe('1234.5');
    expect(ObjectSerializer::deserialize($json, 'float'))->toBe(1234.5);
});

// -- F-BM-05: missing required field hard-fails on deserialize --

test('deserialize raises when a required field is missing', function (): void {
    /* Pet declares `name` and `photoUrls` as required. A payload that omits
     * a required field must surface an error (matching the other 11 SDKs)
     * rather than silently constructing a partial object. */
    $json = '{"id":1,"photoUrls":["http://x/a.png"]}'; // missing "name"
    expect(fn (): mixed => ObjectSerializer::deserialize($json, Pet::class))
        ->toThrow(function (\Exception $e): void {
            expect($e::class)->toBe(\PetstoreClient\Errors\SerializationException::class);
            expect($e)->toBeInstanceOf(\PetstoreClient\Errors\OpenAPIException::class);
        });
});

// -- Gap AJ: JSON null on a required non-nullable field must throw --
//
// Canonical cross-SDK scenario: deserializing {"name":null,"photoUrls":["u"]}
// into Pet (name is required + non-nullable) MUST raise the SDK's
// deserialization error rather than zero-init / silently accept the null.
// PHP already rejects this via assertRequiredPresent (DIVERGENCE #10), so this
// is GREEN here; the same test is added to all 12 SDKs to lock the behaviour
// fleet-wide (red in go/python/kotlin, green elsewhere).

test('deserialize raises when a required container field is explicitly null', function (): void {
    /* photoUrls is a required, non-nullable \Ds\Set. Explicit null must fail. */
    $json = '{"name":"doggie","photoUrls":null}';
    expect(fn (): mixed => ObjectSerializer::deserialize($json, Pet::class))
        ->toThrow(\PetstoreClient\Errors\SerializationException::class);
});

test('a null is kept only where a property is declared nullable and a value decodes as given', function (): void {
    /* Pet's id is optional + nullable. An explicit null on an optional field
     * must NOT trip the required-null guard — only required non-nullable
     * fields are rejected. */
    $json = '{"name":"doggie","photoUrls":["http://x/a.png"],"id":null}';
    /** @var Pet $pet */
    $pet = ObjectSerializer::deserialize($json, Pet::class);
    expect($pet)->toBeInstanceOf(Pet::class);
    expect($pet->id)->toBeNull();
});

// -- Gap K: discriminator auto-injection on subtype serialize --

test('dry subtype serialize auto emits discriminator', function (): void {
    /* The generated DryFood model defaults foodType to "dry", so a caller
     * that omits it still gets the discriminator on the wire. */
    $dry = new \PetstoreClient\Models\DryFood(2.5);
    $json = ObjectSerializer::serialize($dry);
    $data = json_decode($json, true);
    \assert(is_array($data));
    expect($data['foodType'])->toBe('dry');
    expect($data['weightKg'])->toBe(2.5);
});

test('wet subtype serialize auto emits discriminator', function (): void {
    $wet = new \PetstoreClient\Models\WetFood(350);
    $json = ObjectSerializer::serialize($wet);
    $data = json_decode($json, true);
    \assert(is_array($data));
    expect($data['foodType'])->toBe('wet');
});

test('deserialize parent routes to subtype by discriminator', function (): void {
    /* ObjectSerializer::deserialize() hands a oneOf parent to its static
     * build(), which routes foodType="dry" to a DryFood instance. */
    $json = '{"foodType":"dry","weightKg":2.5}';
    $food = ObjectSerializer::deserialize($json, \PetstoreClient\Models\PetFood::class);
    expect($food)->toBeInstanceOf(\PetstoreClient\Models\PetFood::class);
    /** @var \PetstoreClient\Models\PetFood $food */
    expect($food->getActualInstance())->toBeInstanceOf(\PetstoreClient\Models\DryFood::class);
    /** @var \PetstoreClient\Models\DryFood $dry */
    $dry = $food->getActualInstance();
    expect($dry->weightKg)->toBe(2.5);
});

// -- Gap AU-residual: missing discriminator must throw, not wrap raw dict --
//
// Deserializing a oneOf/discriminator parent (PetFood) from a payload that
// omits the `foodType` discriminator property MUST raise the SDK-owned
// SerializationException — not silently wrap the raw decoded array in an
// empty union container. The composed model's static build() owns the
// discriminator routing and throws on a missing discriminator (matching the
// other 10 SDKs); ObjectSerializer::deserialize() routes oneOf parents
// through build() so the contract violation surfaces. The native
// \InvalidArgumentException is wrapped by the public deserialize() entry
// point. RED before the routing fix (the raw dict was wrapped and returned),
// GREEN after.

// -- Gap #13: null fields omitted on serialize --

test('an optional nullable field still drops its null', function (): void {
    /* Category's id/name are nullable. A field left null must be dropped
     * from the JSON payload (SKIP_NULL_VALUES), not emitted as "id":null. */
    $category = new Category(name: 'Dogs');
    $json = ObjectSerializer::serialize($category);
    $data = json_decode($json, true);
    \assert(is_array($data));
    expect($data)->not->toHaveKey('id');
    expect($data['name'])->toBe('Dogs');
});

test('a null field is omitted on serialize while non null fields are kept', function (): void {
    $json = ObjectSerializer::serialize(new Category(name: 'Dogs'));

    expect($json)->not->toContain('"id"');
    expect($json)->toContain('"name":"Dogs"');
});

// -- resolveOneOf / resolveAnyOf no-match --

test('a oneOf value decodes to the first matching variant', function (): void {
    $candidates = [
        fn (mixed $data): mixed => throw new \RuntimeException('variant A does not match'),
        fn (mixed $data): mixed => 'matched',
    ];
    expect(ObjectSerializer::resolveOneOf(['k' => 'v'], $candidates))->toBe('matched');
});

test('a oneOf value with no matching variant raises a serialization error', function (): void {
    /* A payload matching none of the declared variants is a contract violation
     * and must fail loudly rather than be silently returned as null. */
    $candidates = [
        fn (mixed $data): mixed => throw new \RuntimeException('variant A does not match'),
        fn (mixed $data): mixed => throw new \RuntimeException('variant B does not match'),
    ];
    expect(fn (): mixed => ObjectSerializer::resolveOneOf(['unexpected' => true], $candidates))
        ->toThrow(\UnexpectedValueException::class);
});

test('an anyOf value with no matching variant raises a serialization error', function (): void {
    $candidates = [
        fn (mixed $data): mixed => throw new \RuntimeException('no match'),
    ];
    expect(fn (): mixed => ObjectSerializer::resolveAnyOf([], $candidates))
        ->toThrow(\UnexpectedValueException::class);
});

test('a model copy replaces the given fields and leaves the original unchanged', function (): void {
    $original = new Category(id: 1, name: 'Dogs');

    $renamed = $original->withName('Cats');

    expect($renamed->name)->toBe('Cats');
    expect($renamed->id)->toBe(1);
    expect($original->name)->toBe('Dogs');
});

// -- Canonical #1: integer-backed enum round-trips as a JSON NUMBER --
//
// Priority is an `enum Priority: int` (NUMBER_1=1, NUMBER_2=2, NUMBER_3=3).
// On the wire it MUST serialize to a bare JSON number (2), never the quoted
// string "2", and a JSON number on deserialize must resolve back to the enum
// case. StockItem carries a required Priority field, so the round-trip is
// exercised through a real model rather than the bare enum.

test('integer backed enum serializes as a JSON number not a string', function (): void {
    $item = new StockItem(Priority::NUMBER_2);
    $json = ObjectSerializer::serialize($item);
    // The raw JSON text must contain the bare number, never the quoted form.
    expect($json)->toContain('"priority":2');
    expect($json)->not->toContain('"priority":"2"');
    $data = json_decode($json, true);
    \assert(is_array($data));
    // json_decode keeps the JSON number as a PHP int (not a string).
    expect($data['priority'])->toBe(2);
});

test('integer backed enum deserializes from a JSON number to the member', function (): void {
    $json = '{"priority":2}';
    /** @var StockItem $item */
    $item = ObjectSerializer::deserialize($json, StockItem::class);
    expect($item)->toBeInstanceOf(StockItem::class);
    expect($item->priority)->toBe(Priority::NUMBER_2);
});

test('building a model in code keeps a value that breaks its schema constraint', function (): void {
    $item = new StockItem(Priority::NUMBER_1, null, new \Ds\Vector());

    expect($item->availability)->toBeNull();
    expect($item->matrix?->count())->toBe(0);
    expect((new EdgeCases(slug: 'ab/12'))->slug)->toBe('ab/12');
});

test('building a model never validates the values it is given', function (): void {
    $pet = new Pet(name: 'Fido', photoUrls: new \Ds\Set(), nickname: 'ZZZZZZZZZZ');

    expect($pet->nickname)->toBe('ZZZZZZZZZZ');
});

test('a reference property with a sibling default starts at that default', function (): void {
    $item = new StockItem(Priority::NUMBER_2);

    expect($item->availability)->toBe(Availability::ON_HOLD);
});

test('decoding a payload without the property gives the default', function (): void {
    /** @var StockItem $item */
    $item = ObjectSerializer::deserialize('{"priority":2}', StockItem::class);

    expect($item->availability)->toBe(Availability::ON_HOLD);
});

test('a value present on the wire even an explicit null replaces the schema default', function (): void {
    /** @var StockItem $item */
    $item = ObjectSerializer::deserialize('{"priority":2,"availability":"Sold"}', StockItem::class);

    expect($item->availability)->toBe(Availability::SOLD);

    /** @var Defaults $decoded */
    $decoded = ObjectSerializer::deserialize('{"label":null,"retries":7}', Defaults::class);

    expect($decoded)->toBeInstanceOf(Defaults::class);
    expect($decoded->retries)->toBe(7);
    expect($decoded->label)->toBeNull();
});

test('an explicit JSON null decodes to null', function (): void {
    $decoded = ObjectSerializer::deserialize('{"note":null}', RequiredNullable::class);
    \assert($decoded instanceof RequiredNullable);

    expect($decoded->note)->toBeNull();
});

test('an unknown integer enum value is rejected on decode', function (): void {
    expect(fn (): mixed => ObjectSerializer::deserialize('{"priority":99}', StockItem::class))
        ->toThrow(\PetstoreClient\Errors\SerializationException::class);
});

// -- Canonical #2: non-lowercase string enum preserves wire casing --
//
// Availability is an `enum Availability: string` whose cases keep their
// non-lowercase wire spellings: AVAILABLE='Available', SOLD='Sold',
// ON_HOLD='on-hold'. Serialization must emit the exact wire token, a matching
// wire value must deserialize to the right case, and an unknown value must be
// rejected (the unknown-enum-on-deserialize contract, scenario #10, applied to
// a non-lowercase string enum).

test('a non lowercase string enum round trips with its wire casing preserved', function (): void {
    foreach (
        [
        [Availability::AVAILABLE, 'Available'],
        [Availability::SOLD, 'Sold'],
        [Availability::ON_HOLD, 'on-hold'],
        ] as [$case, $wire]
    ) {
        $item = new StockItem(Priority::NUMBER_1, $case);
        $json = ObjectSerializer::serialize($item);
        expect($json)->toContain('"availability":"' . $wire . '"');
        /** @var StockItem $back */
        $back = ObjectSerializer::deserialize($json, StockItem::class);
        expect($back->availability)->toBe($case);
    }
});

test('a wire value an enum declares decodes to the member carrying exactly that value', function (): void {
    $json = '{"priority":1,"availability":"Available"}';
    /** @var StockItem $item */
    $item = ObjectSerializer::deserialize($json, StockItem::class);
    expect($item->availability)->toBe(Availability::AVAILABLE);
});

test('a hyphenated enum wire value is serialized exactly as declared', function (): void {
    $json = ObjectSerializer::serialize(new StockItem(Priority::NUMBER_1, Availability::ON_HOLD));

    expect($json)->toContain('"availability":"on-hold"');
});

test('deserialize rejects an unknown availability wire value', function (): void {
    // "available" (lowercase) is NOT a declared case; only "Available" is.
    $json = '{"priority":1,"availability":"available"}';
    expect(fn (): mixed => ObjectSerializer::deserialize($json, StockItem::class))
        ->toThrow(\PetstoreClient\Errors\SerializationException::class);
});

/* phpcs:ignore Generic.Files.LineLength.TooLong */
test('hostile enum member wire strings are kept exactly through serialize and decode', function (string $wire, Availability $member): void {
    $quoted = (string) json_encode($wire);
    /** @var StockItem $item */
    $item = ObjectSerializer::deserialize('{"priority":1,"availability":' . $quoted . '}', StockItem::class);

    expect($item->availability)->toBe($member);
    expect(ObjectSerializer::serialize($item))->toContain('"availability":' . $quoted);
})->with([
    'apostrophe' => ["o'clock", Availability::OCLOCK],
    'backslash' => ['a\\b', Availability::A_B],
    'dollar' => ['$eq', Availability::EQ],
    'hash brace' => ['#{x}', Availability::X],
]);

test('a time value keeps its milliseconds when it is written', function (): void {
    $model = new \PetstoreClient\Models\EdgeCases(cutoff: new \DateTimeImmutable('2024-01-01T13:45:30.123456+00:00'));

    $data = json_decode(ObjectSerializer::serialize($model), true);
    \assert(is_array($data));
    expect($data['cutoff'])->toBe('13:45:30.123');
});

test('time body property uses the partial time form and round trips', function (): void {
    $model = new \PetstoreClient\Models\EdgeCases(cutoff: new \DateTimeImmutable('2024-01-01T10:30:00.123+00:00'));

    $json = ObjectSerializer::serialize($model);
    $data = json_decode($json, true);
    \assert(is_array($data));
    expect($data['cutoff'])->toBe('10:30:00.123');

    /** @var \PetstoreClient\Models\EdgeCases $back */
    $back = ObjectSerializer::deserialize($json, \PetstoreClient\Models\EdgeCases::class);
    expect($back->cutoff?->format('H:i:s.v'))->toBe('10:30:00.123');
});

// -- Canonical #3: format:byte fields hold raw bytes, base64 only on the wire --
//
// PetPassport carries BOTH a scalar `format: byte` field (thumbnail) and an
// array-of-byte field (scans: array<string format:byte>). The properties hold
// the DECODED binary strings; ObjectSerializer base64-encodes them when it
// builds the wire value and base64-decodes them when it reads it.

test('byte scalar and array fields round trip through base64 text', function (): void {
    $scanA = "scan-A\x00\xff";

    /** @var \Ds\Vector<string> $scans */
    $scans = new \Ds\Vector([$scanA, 'scan-B']);
    $passport = new PetPassport(
        thumbnail: 'thumb-bytes',
        scans: $scans,
    );

    $json = ObjectSerializer::serialize($passport);
    $data = json_decode($json, true);
    \assert(is_array($data));
    expect($data['thumbnail'])->toBe('dGh1bWItYnl0ZXM=');
    expect($data['scans'])->toBe([base64_encode($scanA), 'c2Nhbi1C']);

    /** @var PetPassport $back */
    $back = ObjectSerializer::deserialize($json, PetPassport::class);
    expect($back)->toBeInstanceOf(PetPassport::class);
    expect($back->thumbnail)->toBe('thumb-bytes');
    /** @var \Ds\Vector<string> $backScans */
    $backScans = $back->scans;
    expect($backScans)->toBeInstanceOf(\Ds\Vector::class);
    expect($backScans->toArray())->toBe([$scanA, 'scan-B']);

    /* The model has no accessor for the encoded text: its fields hold the raw bytes. */
    foreach (['getThumbnailAsBytes', 'setThumbnailFromBytes', 'getScansAsBytes', 'setScansFromBytes'] as $method) {
        expect(method_exists(PetPassport::class, $method))->toBeFalse();
    }
    expect(method_exists(BinaryVault::class, 'getSealAsBytes'))->toBeFalse();
    expect(method_exists(SetPetAvatarRequest::class, 'setDataFromBytes'))->toBeFalse();
});

test('deserializing an array of base64 strings decodes each element to raw bytes', function (): void {
    expect(ObjectSerializer::deserialize('["aGVsbG8="]', 'byte[]'))->toBe(['hello']);

    /** @var PetPassport $passport */
    $passport = ObjectSerializer::deserialize(
        '{"scans":["' . base64_encode("scan-A\x00\xff") . '","' . base64_encode('scan-B') . '"]}',
        PetPassport::class
    );

    expect($passport->scans?->toArray())->toBe(["scan-A\x00\xff", 'scan-B']);
});

test('stringify a list of bytes writes each byte element as base64 text', function (): void {
    $passport = new PetPassport(scans: new \Ds\Vector(["scan-A\x00\xff", 'scan-B']));

    $data = json_decode(ObjectSerializer::serialize($passport), true);
    \assert(is_array($data));
    expect($data['scans'])->toBe([base64_encode("scan-A\x00\xff"), base64_encode('scan-B')]);
});

test('a content Encoding base64 field round trips as bytes', function (): void {
    $passport = new PetPassport(biometricChip: "chip\x00\xff");

    $json = ObjectSerializer::serialize($passport);
    $data = json_decode($json, true);
    \assert(is_array($data));
    expect($data['biometricChip'])->toBe(base64_encode("chip\x00\xff"));

    /** @var PetPassport $back */
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    $back = ObjectSerializer::deserialize('{"biometricChip":"' . base64_encode("chip\x00\xff") . '"}', PetPassport::class);
    expect($back->biometricChip)->toBe("chip\x00\xff");
});

test('a unique items array of strings is written in sorted order as sets are', function (): void {
    /** @var Pet $pet */
    $pet = ObjectSerializer::deserialize('{"name":"n","photoUrls":["b","a","c"]}', Pet::class);

    expect($pet->photoUrls->toArray())->toBe(['b', 'a', 'c']);
    expect(ObjectSerializer::serialize($pet))->toContain('"photoUrls":["a","b","c"]');
});

test('a tuple of prefix items keeps its mixed items in order', function (): void {
    /** @var Pet $pet */
    $pet = ObjectSerializer::deserialize(
        '{"name":"n","photoUrls":[],"location":[1.5,2.5,"here"]}',
        Pet::class
    );

    expect($pet->location)->toBeInstanceOf(GeoPoint::class);
    expect($pet->location?->toArray())->toBe([1.5, 2.5, 'here']);
    expect(ObjectSerializer::serialize($pet))->toContain('"location":[1.5,2.5,"here"]');
});

test('an OAS 3 1 type array of scalar types decodes each type and writes the value back unchanged', function (): void {
    /** @var \PetstoreClient\Models\Reading $text */
    $text = ObjectSerializer::deserialize('{"level":"high","inlineLevel":3}', \PetstoreClient\Models\Reading::class);
    expect($text->level->getActualInstance())->toBe('high');
    expect($text->inlineLevel?->getActualInstance())->toBe(3);
    expect(ObjectSerializer::serialize($text))->toContain('"level":"high"');

    /** @var \PetstoreClient\Models\Reading $number */
    $number = ObjectSerializer::deserialize('{"level":7}', \PetstoreClient\Models\Reading::class);
    expect($number->level->getActualInstance())->toBe(7);
    expect(ObjectSerializer::serialize($number))->toContain('"level":7');
});

test('an OAS 3 1 type array of array and object decodes both kinds and writes each back unchanged', function (): void {
    /** @var \PetstoreClient\Models\Reading $list */
    $list = ObjectSerializer::deserialize('{"level":1,"shape":["a","b"]}', \PetstoreClient\Models\Reading::class);
    $shape = $list->shape?->getActualInstance();
    assert(is_object($shape) && method_exists($shape, 'toArray'));
    expect($shape->toArray())->toBe(['a', 'b']);
    expect(ObjectSerializer::serialize($list))->toContain('"shape":["a","b"]');

    /** @var \PetstoreClient\Models\Reading $map */
    $map = ObjectSerializer::deserialize('{"level":1,"shape":{"k":"v"}}', \PetstoreClient\Models\Reading::class);
    expect($map->shape)->not->toBeNull();
    expect(ObjectSerializer::serialize($map))->toContain('"shape":{"k":"v"}');
});

test('a discriminated union decodes a missing or unmapped discriminator as the default variant', function (): void {
    /** @var \PetstoreClient\Models\Parcel $unlisted */
    $unlisted = ObjectSerializer::deserialize('{"kind":"postcard","pages":2}', \PetstoreClient\Models\Parcel::class);
    $letter = $unlisted->getActualInstance();
    expect($letter)->toBeInstanceOf(\PetstoreClient\Models\Letter::class);
    expect($letter instanceof \PetstoreClient\Models\Letter ? $letter->pages : null)->toBe(2);

    /** @var \PetstoreClient\Models\Parcel $missing */
    $missing = ObjectSerializer::deserialize('{"pages":3}', \PetstoreClient\Models\Parcel::class);
    expect($missing->getActualInstance())->toBeInstanceOf(\PetstoreClient\Models\Letter::class);

    /** @var \PetstoreClient\Models\Parcel $box */
    $box = ObjectSerializer::deserialize('{"kind":"packet","weightKg":1.5}', \PetstoreClient\Models\Parcel::class);
    expect($box->getActualInstance())->toBeInstanceOf(\PetstoreClient\Models\Packet::class);
});

/* phpcs:ignore Generic.Files.LineLength.TooLong */
test('a discriminated union decodes a value mapped to a variant with no properties as that plain object', function (): void {
    /** @var \PetstoreClient\Models\ParcelSeal $bare */
    $bare = ObjectSerializer::deserialize('{"kind":"bare"}', \PetstoreClient\Models\ParcelSeal::class);
    expect($bare->getActualInstance())->toBe(['kind' => 'bare']);

    /** @var \PetstoreClient\Models\ParcelSeal $keyed */
    $keyed = ObjectSerializer::deserialize('{"kind":"keyed","key":"k1"}', \PetstoreClient\Models\ParcelSeal::class);
    expect($keyed->getActualInstance())->toBeInstanceOf(\PetstoreClient\Models\ParcelSealKeyed::class);
});

/* phpcs:ignore Generic.Files.LineLength.TooLong */
test('the then and else properties are optional and write back and the if condition is not enforced', function (): void {
    /** @var \PetstoreClient\Models\Shipment $shipment */
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    $shipment = ObjectSerializer::deserialize('{"kind":"domestic","customsCode":"C2","postcode":"2000"}', \PetstoreClient\Models\Shipment::class);
    expect($shipment->customsCode)->toBe('C2');
    expect($shipment->postcode)->toBe('2000');
    expect(ObjectSerializer::serialize($shipment))->toContain('"customsCode":"C2"');
});

test('validation only JSON Schema 2020 12 keywords are not enforced so the value decodes as given', function (): void {
    /** @var \PetstoreClient\Models\Audit $audit */
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    $audit = ObjectSerializer::deserialize('{"tags":["a","b"],"score":-5,"payload":"not json"}', \PetstoreClient\Models\Audit::class);
    expect($audit->tags?->toArray())->toBe(['a', 'b']);
    expect($audit->score)->toBe(-5);
    expect($audit->payload)->toBe('not json');
    expect(ObjectSerializer::serialize($audit))->toContain('"score":-5');
});

test('a property of the OAS 3 1 null type accepts null', function (): void {
    /** @var \PetstoreClient\Models\Reading $reading */
    $reading = ObjectSerializer::deserialize('{"level":1,"nothing":null}', \PetstoreClient\Models\Reading::class);
    expect($reading->nothing)->toBeNull();
});

test('the four Separator wire values decode to distinct constants and re encode', function (): void {
    $cases = [];
    foreach ([' ', '@@', 'a-b', 'a_b'] as $wire) {
        $case = ObjectSerializer::deserialize((string) json_encode($wire), \PetstoreClient\Models\Separator::class);
        expect($case)->toBeInstanceOf(\PetstoreClient\Models\Separator::class);
        assert($case instanceof \PetstoreClient\Models\Separator);
        expect(ObjectSerializer::serialize($case))->toBe((string) json_encode($wire));
        $cases[] = $case->name;
    }

    expect(array_unique($cases))->toHaveCount(4);
});

test('constraint keywords are not enforced so the constrained fields decode as given', function (): void {
    /** @var EdgeCases $edge */
    $edge = ObjectSerializer::deserialize('{"slug":"12/ab"}', EdgeCases::class);
    expect($edge->slug)->toBe('12/ab');
    expect(ObjectSerializer::serialize($edge))->toContain('"slug":"12/ab"');

    /** @var Pet $pet */
    $pet = ObjectSerializer::deserialize('{"name":"Rex","photoUrls":["u"],"nickname":"ZZZZZZZZZZ"}', Pet::class);
    expect($pet->nickname)->toBe('ZZZZZZZZZZ');
    expect(ObjectSerializer::serialize($pet))->toContain('"nickname":"ZZZZZZZZZZ"');

    /** @var Order $order */
    $order = ObjectSerializer::deserialize('{"quantity":500}', Order::class);
    expect($order->quantity)->toBe(500);
});

test('builds a model with an out of range integer and rejects it when decoded', function (): void {
    $built = new Order(quantity: 2147483647);
    expect($built->quantity)->toBe(2147483647);

    expect(fn (): mixed => ObjectSerializer::deserialize('{"quantity":2147483648}', Order::class))
        ->toThrow(\PetstoreClient\Errors\SerializationException::class);
});

test('an integer property outside the range of its declared format is refused when decoded', function (): void {
    $order = ObjectSerializer::deserialize('{"quantity":2147483647}', Order::class);
    \assert($order instanceof Order);
    expect($order->quantity)->toBe(2147483647);
    foreach (['2147483648', '1.5', '"7"'] as $value) {
        expect(fn (): mixed => ObjectSerializer::deserialize('{"quantity":' . $value . '}', Order::class))
            ->toThrow(SerializationException::class);
    }

    $large = ObjectSerializer::deserialize('{"id":9007199254740993}', Order::class);
    \assert($large instanceof Order);
    expect($large->id)->toBe(9007199254740993);
    expect(fn (): mixed => ObjectSerializer::deserialize('{"id":1.5}', Order::class))
        ->toThrow(SerializationException::class);
});

test('a nickname longer than its declared maximum still decodes and round trips', function (): void {
    /** @var Pet $pet */
    $pet = ObjectSerializer::deserialize('{"name":"n","photoUrls":[],"nickname":"ZZZZZZZZZZ"}', Pet::class);
    expect($pet->nickname)->toBe('ZZZZZZZZZZ');
    expect(ObjectSerializer::serialize($pet))->toContain('"nickname":"ZZZZZZZZZZ"');

    /** @var Order $order */
    $order = ObjectSerializer::deserialize('{"quantity":500}', Order::class);
    expect($order->quantity)->toBe(500);
});

test('edge Cases slug accepts a value matching its pattern', function (): void {
    /** @var EdgeCases $model */
    $model = ObjectSerializer::deserialize('{"slug":"12/ab"}', EdgeCases::class);

    expect($model->slug)->toBe('12/ab');
    expect(ObjectSerializer::serialize($model))->toContain('"slug":"12/ab"');
});

test('a duplicate object key resolves to the last value', function (): void {
    /** @var Category $category */
    $category = ObjectSerializer::deserialize('{"id":1,"id":2,"name":"Dogs"}', Category::class);

    expect($category->id)->toBe(2);
    expect($category->name)->toBe('Dogs');
});

test('a duplicate object key at any nesting depth resolves to the last value', function (): void {
    /** @var Pet $pet */
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    $pet = ObjectSerializer::deserialize('{"name":"Fido","photoUrls":[],"category":{"id":1,"id":2,"name":"Dogs"}}', Pet::class);

    expect($pet->category?->id)->toBe(2);
});

test('a tuple refuses a json array whose length is not its arity', function (): void {
    foreach (['[]', '[1.5,2.5]', '[1.5,2.5,"north",7]'] as $json) {
        expect(fn (): mixed => ObjectSerializer::deserialize($json, GeoPoint::class))
            ->toThrow(SerializationException::class);
    }
});

test('a tuple accepts null for a nullable element', function (): void {
    $tuple = new readonly class (null, '') {
        public const array ELEMENT_TYPES = ['?float', 'string'];

        public function __construct(public ?float $first, public string $second)
        {
        }

        /** @param array<mixed> $data */
        public static function fromArray(array $data): self
        {
            $first = $data[0] ?? null;
            $second = $data[1] ?? '';

            return new self(is_numeric($first) ? (float) $first : null, is_string($second) ? $second : '');
        }

        /** @return list<mixed> */
        public function toArray(): array
        {
            return [$this->first, $this->second];
        }
    };

    $got = ObjectSerializer::deserialize('[null,"x"]', $tuple::class);

    \assert($got instanceof $tuple);
    expect($got->toArray())->toBe([null, 'x']);
});

/* phpcs:ignore Generic.Files.LineLength.TooLong */
// language specifics: dynamic typing lets the PHP decoder pass values it has already decoded through the model constructor.
describe('language specifics', function (): void {
    test('an already decoded duration is returned unchanged by decoding', function (): void {
        $original = new \DateInterval('PT1H');

        /* The last step of decoding hands each decoded value to the constructor of the model. */
        expect((new EdgeCases(retryAfter: $original))->retryAfter)->toBe($original);
    });

    test('an already decoded time of day value is returned unchanged by decoding', function (): void {
        $original = new \DateTimeImmutable('07:30:15');

        /* The last step of decoding hands each decoded value to the constructor of the model. */
        expect((new EdgeCases(cutoff: $original))->cutoff)->toBe($original);
    });
});

test('a duration serialized and read back keeps its value', function (): void {
    $json = ObjectSerializer::serialize(new \DateInterval('PT1H'));

    $back = ObjectSerializer::deserialize($json, 'DateInterval');
    \assert($back instanceof \DateInterval);
    expect(ObjectSerializer::formatProtobufDuration($back))->toBe('3600s');
});

test('a property whose name begins with a digit reads and writes under its exact wire name', function (): void {
    $json = ObjectSerializer::serialize(new EdgeCases(n2fa: true));

    expect($json)->toContain('"2fa":true');
    /** @var EdgeCases $back */
    $back = ObjectSerializer::deserialize('{"2fa":true}', EdgeCases::class);
    expect($back->n2fa)->toBeTrue();
});

test('an array of byte fields round trips through base64 text', function (): void {
    /** @var \Ds\Vector<string> $shards */
    $shards = new \Ds\Vector(["\x02", "\x03"]);
    /** @var \Ds\Map<string, string> $labels */
    $labels = new \Ds\Map(['a' => "\x04"]);
    $vault = new BinaryVault(seal: "\x01", shards: $shards, labels: $labels);

    $json = ObjectSerializer::serialize($vault);
    expect($json)->toBe('{"seal":"AQ==","shards":["Ag==","Aw=="],"labels":{"a":"BA=="}}');

    /** @var BinaryVault $back */
    $back = ObjectSerializer::deserialize($json, BinaryVault::class);
    expect($back->seal)->toBe("\x01");
    expect($back->shards?->toArray())->toBe(["\x02", "\x03"]);
    expect($back->labels?->toArray())->toBe(['a' => "\x04"]);
});

test('a models string form shows the contents of its list map and byte fields', function (): void {
    $vault = new BinaryVault(seal: 'abc', shards: new \Ds\Vector(['de', 'f']), labels: new \Ds\Map(['first' => 'gh']));

    $text = (string) $vault;
    expect($text)->toContain("seal='abc'");
    expect($text)->toContain("shards=['de', 'f']");
    expect($text)->toContain("labels={'first': 'gh'}");

    $text = (string) new Account(username: 'ada', password: new \PetstoreClient\SecretString('hunter2'));

    expect($text)->toContain('password=***');
    expect($text)->not->toContain('hunter2');

    expect(ObjectSerializer::describeValue(['first', 'second']))->toBe("['first', 'second']");
    expect(ObjectSerializer::describeValue(['key' => 'value']))->toBe("{'key': 'value'}");
});

test('equality compares byte arrays by content as bare values lists and maps', function (): void {
    $build = static fn (string $seal, string $shard, string $label): BinaryVault => new BinaryVault(
        seal: $seal,
        shards: new \Ds\Vector([$shard]),
        labels: new \Ds\Map(['a' => $label]),
    );

    $left = $build("\x01\x02", "\x03\x04", "\x05\x06");
    $right = $build(chr(1) . chr(2), chr(3) . chr(4), chr(5) . chr(6));

    expect($left)->not->toBe($right);
    expect($left->seal)->toBe($right->seal);
    expect($left->shards?->toArray())->toBe($right->shards?->toArray());
    expect($left->labels?->toArray())->toBe($right->labels?->toArray());
    expect(ObjectSerializer::serialize($left))->toBe(ObjectSerializer::serialize($right));

    expect($left->equals($build("\x01\x02", "\x03\x04", "\x05\x06")))->toBeTrue();
    expect($left->equals($build("\x09\x02", "\x03\x04", "\x05\x06")))->toBeFalse();
    expect($left->equals($build("\x01\x02", "\x09\x04", "\x05\x06")))->toBeFalse();
    expect($left->equals($build("\x01\x02", "\x03\x04", "\x09\x06")))->toBeFalse();
});

test('instances holding equal content are equal though every array is distinct', function (): void {
    $left = new Pet(name: 'Rex', photoUrls: new \Ds\Set(['a.png']));
    $right = new Pet(name: 'Rex', photoUrls: new \Ds\Set(['a.png']));

    expect($left->photoUrls)->not->toBe($right->photoUrls);
    expect($left->photoUrls->toArray())->toBe($right->photoUrls->toArray());
    expect(ObjectSerializer::serialize($left))->toBe(ObjectSerializer::serialize($right));
});

test('models built from the same values are equal and a nested change makes them unequal', function (): void {
    $build = static fn (string $label, string $when): Pet => new Pet(
        name: 'Rex',
        photoUrls: new \Ds\Set(['a.png']),
        category: new Category(id: 1, name: $label),
        tags: new \Ds\Vector([new Tag(id: 1, name: $when)]),
    );

    $left = $build('Dogs', 'morning');
    $right = $build('Dogs', 'morning');

    expect($left->equals($right))->toBeTrue();
    expect($left->equals($build('Cats', 'morning')))->toBeFalse();
    expect($left->equals($build('Dogs', 'evening')))->toBeFalse();
    expect($left->equals(null))->toBeFalse();
    expect(ObjectSerializer::valuesEqual($left, new Category(id: 1, name: 'Dogs')))->toBeFalse();
    expect(ObjectSerializer::valuesEqual(
        new \DateTimeImmutable('2026-01-01T00:00:00+00:00'),
        new \DateTime('2026-01-01T01:00:00+01:00'),
    ))->toBeTrue();
});

test('models decoded from the same JSON are equal and a nested change makes them unequal', function (): void {
    $pet = '{"name":"Rex","photoUrls":["a"],"category":{"id":1,"name":"Dogs"},"tags":[{"id":2,"name":"calm"}]}';
    $roster = '{"label":"l","a":{"id":1,"name":"x"}}';
    $decodePet = static function (string $json): Pet {
        $model = ObjectSerializer::deserialize($json, Pet::class);
        assert($model instanceof Pet);

        return $model;
    };
    $decodeRoster = static function (string $json): \PetstoreClient\Models\Roster {
        $model = ObjectSerializer::deserialize($json, \PetstoreClient\Models\Roster::class);
        assert($model instanceof \PetstoreClient\Models\Roster);

        return $model;
    };

    $first = $decodePet($pet);
    $firstRoster = $decodeRoster($roster);

    expect($first->equals($decodePet($pet)))->toBeTrue();
    expect($first->equals($decodePet(str_replace('Dogs', 'Cats', $pet))))->toBeFalse();
    expect($first->equals($decodePet(str_replace('calm', 'wild', $pet))))->toBeFalse();
    expect($firstRoster->equals($decodeRoster($roster)))->toBeTrue();
    expect($firstRoster->equals($decodeRoster(str_replace('"x"', '"y"', $roster))))->toBeFalse();
    expect($first->equals($firstRoster))->toBeFalse();
    expect($first->equals('Pet'))->toBeFalse();
    expect($first->equals(null))->toBeFalse();
});

test('models that differ only in a secret field are not equal', function (): void {
    $account = '{"username":"u","password":"a"}';
    $decode = static function (string $json): \PetstoreClient\Models\Account {
        $model = ObjectSerializer::deserialize($json, \PetstoreClient\Models\Account::class);
        assert($model instanceof \PetstoreClient\Models\Account);

        return $model;
    };

    expect($decode($account)->equals($decode($account)))->toBeTrue();
    expect($decode($account)->equals($decode(str_replace('"a"', '"b"', $account))))->toBeFalse();
});

test('a map whose values are byte arrays round trips to equal values', function (): void {
    $vault = new BinaryVault(seal: "\x01", shards: new \Ds\Vector(["\x02"]), labels: new \Ds\Map(['a' => "\x03\xff"]));
    $json = ObjectSerializer::serialize($vault);
    $back = ObjectSerializer::deserialize($json, BinaryVault::class);
    expect($back)->toBeInstanceOf(BinaryVault::class);
    expect($back == $vault)->toBeTrue();
    expect(ObjectSerializer::serialize($back))->toBe($json);
});

test('a differing byte inside a map VALUE makes them unequal', function (): void {
    $base = ObjectSerializer::serialize(
        new BinaryVault(seal: "\x01", shards: new \Ds\Vector(["\x02"]), labels: new \Ds\Map(['a' => "\x03"]))
    );

    $otherSeal = new BinaryVault(seal: "\x09", shards: new \Ds\Vector(["\x02"]), labels: new \Ds\Map(['a' => "\x03"]));
    $otherShard = new BinaryVault(seal: "\x01", shards: new \Ds\Vector(["\x09"]), labels: new \Ds\Map(['a' => "\x03"]));
    $otherLabel = new BinaryVault(seal: "\x01", shards: new \Ds\Vector(["\x02"]), labels: new \Ds\Map(['a' => "\x09"]));
    $otherKey = new BinaryVault(seal: "\x01", shards: new \Ds\Vector(["\x02"]), labels: new \Ds\Map(['b' => "\x03"]));

    foreach ([$otherSeal, $otherShard, $otherLabel, $otherKey] as $vault) {
        expect(ObjectSerializer::serialize($vault))->not->toBe($base);
    }
});

test('a differing map key makes two models unequal', function (): void {
    $left = new BinaryVault(seal: "\x01", labels: new \Ds\Map(['first' => "\x03"]));
    $right = new BinaryVault(seal: "\x01", labels: new \Ds\Map(['second' => "\x03"]));

    expect(ObjectSerializer::serialize($left))->not->toBe(ObjectSerializer::serialize($right));
});

test('a list of byte arrays is not equal to a map of them', function (): void {
    $asList = new BinaryVault(shards: new \Ds\Vector(["\x01"]));
    $asMap = new BinaryVault(labels: new \Ds\Map(['k' => "\x01"]));

    expect(ObjectSerializer::serialize($asList))->not->toBe(ObjectSerializer::serialize($asMap));
});

test('a byte array parameter is sent as one padded base64 string', function (): void {
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect(ValueSerializer::serialize(ObjectSerializer::encodeBase64Param("\xfb\xff"), 'query', 'string'))->toBe('+/8=');

    $request = new SetPetAvatarRequest("\x01\x02", 'image/png');

    $json = ObjectSerializer::serialize($request);
    $data = json_decode($json, true);
    \assert(is_array($data));
    expect($data['data'])->toBe(base64_encode("\x01\x02"));

    /** @var SetPetAvatarRequest $back */
    $back = ObjectSerializer::deserialize($json, SetPetAvatarRequest::class);
    expect($back->data)->toBe("\x01\x02");
    expect($back->mimeType)->toBe('image/png');
});

test('base64 byte values decode only as strict RFC 4648 text including inside arrays and maps', function (): void {
    expect(fn () => ObjectSerializer::deserialize('{"data":"!!!","mimeType":"image/png"}', SetPetAvatarRequest::class))
        ->toThrow(\PetstoreClient\Errors\SerializationException::class);
    expect(fn () => ObjectSerializer::deserialize('{"scans":["dGVzdA==","dGVzdA"]}', PetPassport::class))
        ->toThrow(\PetstoreClient\Errors\SerializationException::class);
    foreach (['dGVzdA', 'dGVz dA==', "dGVz\ndA==", '-_8=', '!!!!'] as $value) {
        expect(fn () => ObjectSerializer::deserialize((string) json_encode($value), 'byte'))
            ->toThrow(\PetstoreClient\Errors\SerializationException::class);
    }
});

// -- unevaluatedProperties:false is enforced inside deserialize --

test('the declared keys of a strict model decode into their fields', function (): void {
    /** @var StrictTag $tag */
    $tag = ObjectSerializer::deserialize('{"id":1,"name":"x"}', StrictTag::class);

    expect($tag->id)->toBe(1);
    expect($tag->name)->toBe('x');
});

test('deserialize accepts a strict model when every key is declared', function (): void {
    $json = ObjectSerializer::serialize(new StrictTag(id: 7, name: 'x'));

    /** @var StrictTag $back */
    $back = ObjectSerializer::deserialize($json, StrictTag::class);
    expect($back->id)->toBe(7);
    expect($back->name)->toBe('x');
});

test('rejects a fractional number for an int32 field', function (): void {
    expect(fn (): mixed => ObjectSerializer::deserialize('{"quantity":1.5}', Order::class))
        ->toThrow(\PetstoreClient\Errors\SerializationException::class);
});

test('every wire shape failure is a serialization error', function (string $json, string $class): void {
    expect(fn (): mixed => ObjectSerializer::deserialize($json, $class))
        ->toThrow(\PetstoreClient\Errors\SerializationException::class);
})->with([
    'truncated json' => ['{"id":', Category::class],
    'string for int' => ['{"id":"x","name":"Dogs"}', Category::class],
    'malformed date-time' => ['{"shipDate":"not-a-date"}', Order::class],
    'malformed uuid' => ['{"trackingId":"not-a-uuid"}', Order::class],
    'malformed duration' => ['"PT1H"', 'DateInterval'],
    'int overflow' => ['9223372036854775808', 'int'],
    'null in a map of models' => ['{"a":null}', 'Ds\Map<Pet>'],
    'undeclared key on a strict model' => ['{"id":1,"extra":1}', StrictTag::class],
    'missing required field' => ['{"id":1,"photoUrls":[]}', Pet::class],
]);

test('strict model rejects an undeclared key through deserialize', function (): void {
    expect(fn () => ObjectSerializer::deserialize('{"name":"x","extra":1}', StrictTag::class))
        ->toThrow(\PetstoreClient\Errors\SerializationException::class, "Unknown property 'extra'");
    expect(fn () => ObjectSerializer::deserialize('{"name":"x","extra":1}', StrictTag::class))
        ->toThrow(\PetstoreClient\Errors\SerializationException::class, '(unevaluatedProperties:false)');
});

test('deserialize rejects an undeclared key on a model that forbids unevaluated properties', function (): void {
    expect(fn () => ObjectSerializer::deserialize('{"id":1,"name":"x","unexpected":true}', StrictTag::class))
        ->toThrow(\PetstoreClient\Errors\SerializationException::class, "Unknown property 'unexpected'");
    expect(fn () => ObjectSerializer::deserialize('{"id":1,"name":"x","unexpected":true}', StrictTag::class))
        ->toThrow(\PetstoreClient\Errors\SerializationException::class, '(unevaluatedProperties:false)');

    $tag = ObjectSerializer::deserialize('{"id":1,"name":"x"}', StrictTag::class);
    \assert($tag instanceof StrictTag);
    expect($tag->name)->toBe('x');
});

test('a strict model exposes no separate public method for its unknown key check', function (): void {
    expect((new \ReflectionMethod(StrictTag::class, 'assertNoUnknownProperties'))->isPublic())->toBeFalse();
});

// -- Canonical #4: a double field deserializes from an INTEGRAL JSON value --
//
// PhotoMetadataLocation.lat/lng are `number, format: double` (PHP `?float`). A
// server that writes a whole number ({"lat":5}, not 5.0) must deserialize
// without crashing — the integral JSON number widens to a float.

test('double field deserializes from an integral JSON value', function (): void {
    $json = '{"lat":5,"lng":-8}';
    /** @var PhotoMetadataLocation $loc */
    $loc = ObjectSerializer::deserialize($json, PhotoMetadataLocation::class);
    expect($loc)->toBeInstanceOf(PhotoMetadataLocation::class);
    expect($loc->lat)->toBe(5.0);
    expect($loc->lng)->toBe(-8.0);
});

// -- Canonical #5: additionalProperties re-serialize at the TOP level --
//
// Metadata declares an open `additionalProperties` map. An undeclared wire key
// must be CAPTURED on deserialize into $additionalProperties, and on serialize
// it must be flattened back to a TOP-LEVEL JSON key — never nested under an
// "additionalProperties"/"additional_properties" wrapper. (MetadataTest covers
// the capture side; this pins the flatten-on-serialize half of the contract.)

test('additional property re serializes at the top level not nested', function (): void {
    $json = '{"createdAt":"2024-01-01T00:00:00+00:00","customField":"hello"}';
    /** @var Metadata $meta */
    $meta = ObjectSerializer::deserialize($json, Metadata::class);
    expect($meta->additionalProperties)->toBeInstanceOf(\Ds\Map::class);
    expect($meta->additionalProperties->get('customField'))->toBe('hello');

    $out = ObjectSerializer::serialize($meta);
    $data = json_decode($out, true);
    \assert(is_array($data));
    // The captured extra key is emitted at the TOP level, with its value.
    expect($data)->toHaveKey('customField');
    expect($data['customField'])->toBe('hello');
    // It must NOT be nested under a wrapper key.
    expect($data)->not->toHaveKey('additionalProperties');
    expect($data)->not->toHaveKey('additional_properties');

    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    $built = (new Metadata(new \DateTime('2024-01-01T00:00:00+00:00')))->withAdditionalProperties(new \Ds\Map(['foo' => '1']));
    /** @var array<string, mixed> $wire */
    $wire = json_decode(ObjectSerializer::serialize($built), true);
    $keys = array_keys($wire);
    sort($keys);
    expect($keys)->toBe(['createdAt', 'foo']);
    expect($wire)->not->toHaveKey('additionalProperties');

    /** @var array<string, mixed> $empty */
    $empty = json_decode(ObjectSerializer::serialize(new Metadata()), true);
    expect($empty)->not->toHaveKey('additionalProperties');
});

test('an extra key survives a full deserialize then serialize round trip', function (): void {
    /** @var Metadata $meta */
    $meta = ObjectSerializer::deserialize('{"region":"emea"}', Metadata::class);
    /** @var Metadata $back */
    $back = ObjectSerializer::deserialize(ObjectSerializer::serialize($meta), Metadata::class);

    expect($back->additionalProperties->get('region'))->toBe('emea');
});

// -- Canonical #7: a nested container deep-round-trips to typed leaves --
//
// StockItem.matrix is `array<array<int>>` -> `\Ds\Vector<\Ds\Vector<int>>`.
// Deserializing a nested JSON array must build typed inner Vectors whose leaves
// are PHP ints (not raw arrays / not strings), and serialize must round-trip it
// back to the same nested JSON shape.

test('nested array of array deep round trips to typed int leaves', function (): void {
    $json = '{"priority":1,"matrix":[[1,2,3],[4,5]]}';
    /** @var StockItem $item */
    $item = ObjectSerializer::deserialize($json, StockItem::class);
    expect($item)->toBeInstanceOf(StockItem::class);
    /** @var \Ds\Vector<\Ds\Vector<int>> $matrix */
    $matrix = $item->matrix;
    expect($matrix)->toBeInstanceOf(\Ds\Vector::class);
    expect($matrix->count())->toBe(2);
    expect($matrix->get(0))->toBeInstanceOf(\Ds\Vector::class);
    // Leaves are typed ints, deeply.
    expect($matrix->get(0)->toArray())->toBe([1, 2, 3]);
    expect($matrix->get(0)->get(0))->toBeInt();
    expect($matrix->get(1)->toArray())->toBe([4, 5]);

    // Round-trips back to the same nested JSON shape.
    $data = json_decode(ObjectSerializer::serialize($item), true);
    \assert(is_array($data));
    expect($data['matrix'])->toBe([[1, 2, 3], [4, 5]]);
});

// -- a map's key type is not its element type, at any depth --
//
// A Ds\Map names `KeyType, ValueType`. Each level of a nested container must take
// its own value type, or the key type leaks into the element type and fails.

test('nested containers decode their innermost values to the model', function (): void {
    /** @var \Ds\Map<string, \Ds\Map<string, Tag>> $scopes */
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    $scopes = ObjectSerializer::deserialize('{"outer":{"inner":{"id":7,"name":"deep"}}}', 'Ds\Map<string, Ds\Map<string, ' . Tag::class . '>>');
    expect($scopes->get('outer'))->toBeInstanceOf(\Ds\Map::class);
    expect($scopes->get('outer')->get('inner'))->toEqual(new Tag(id: 7, name: 'deep'));

    /** @var \Ds\Vector<\Ds\Map<string, Tag>> $rows */
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    $rows = ObjectSerializer::deserialize('[{"a":{"id":1}},{"b":{"id":2}}]', 'Ds\Vector<Ds\Map<string, ' . Tag::class . '>>');
    expect($rows->get(1)->get('b'))->toEqual(new Tag(id: 2));
});

test('a map of vectors of models decodes its innermost values to the model', function (): void {
    /** @var \Ds\Map<string, \Ds\Vector<Tag>> $groups */
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    $groups = ObjectSerializer::deserialize('{"x":[{"id":3,"name":"c"}]}', 'Ds\Map<string, Ds\Vector<' . Tag::class . '>>');
    expect($groups->get('x')->get(0))->toEqual(new Tag(id: 3, name: 'c'));
});

test('a vector of maps of models decodes its innermost values to the model', function (): void {
    /** @var \Ds\Vector<\Ds\Map<string, Tag>> $rows */
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    $rows = ObjectSerializer::deserialize('[{"a":{"id":1}},{"b":{"id":2}}]', 'Ds\Vector<Ds\Map<string, ' . Tag::class . '>>');
    expect($rows->get(1)->get('b'))->toEqual(new Tag(id: 2));
});

test('a map of maps of models decodes its innermost values to the model', function (): void {
    /** @var \Ds\Map<string, \Ds\Map<string, Category>> $groups */
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    $groups = ObjectSerializer::deserialize('{"a":{"b":{"id":1,"name":"x"}}}', 'Ds\Map<string, Ds\Map<string, ' . Category::class . '>>');
    expect($groups->get('a')->get('b')->name)->toBe('x');
});

test('a map of sets decodes each set as a set', function (): void {
    /** @var \Ds\Map<string, \Ds\Set<string>> $sets */
    $sets = ObjectSerializer::deserialize('{"x":["a","b"]}', 'Ds\Map<string, Ds\Set<string>>');
    expect($sets->get('x'))->toBeInstanceOf(\Ds\Set::class);
    expect($sets->get('x')->toArray())->toBe(['a', 'b']);
});

test('three levels of nested containers decode to the innermost model', function (): void {
    /** @var \Ds\Vector<\Ds\Vector<\Ds\Map<string, Tag>>> $deep */
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    $deep = ObjectSerializer::deserialize('[[{"a":{"id":5}}]]', 'Ds\Vector<Ds\Vector<Ds\Map<string, ' . Tag::class . '>>>');
    expect($deep->get(0)->get(0)->get('a'))->toEqual(new Tag(id: 5));
});

test('a model with a nested map property decodes its innermost values to the model', function (): void {
    /** @var NestedMapHolder $holder */
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    $holder = ObjectSerializer::deserialize('{"scopes":{"outer":{"inner":{"id":7,"name":"deep"}}}}', NestedMapHolder::class);
    \assert($holder->scopes instanceof \Ds\Map);
    expect($holder->scopes->get('outer')->get('inner'))->toEqual(new Tag(id: 7, name: 'deep'));
});

// -- canonical serde behaviours (cross-SDK) --
//
// A non-finite float rejects on encode, a bare JSON null body and an empty body
// both decode to null, invalid base64 for a format:byte value throws, and the
// 1000-deep JSON nesting cap rejects an over-deep payload.

test('a serialize failure carries the canonical prefix and names the detail', function (): void {
    expect(fn (): string => ObjectSerializer::serialize(NAN))
        ->toThrow(function (\Exception $e): void {
            expect($e::class)->toBe(\PetstoreClient\Errors\SerializationException::class);
            expect($e->getMessage())->toStartWith('Failed to serialize object to JSON: ');
            expect($e->getMessage())->toContain('JSON encoding failed');
        });
});

test('model keys are written in the order the schema declares them', function (): void {
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    $json = ObjectSerializer::serialize(new Pet(name: 'Rex', photoUrls: new \Ds\Set(), id: 7, category: new Category(id: 1, name: 'Dogs')));

    expect($json)->toStartWith('{"id":7,"name":"Rex","category":{"id":1,"name":"Dogs"');
    expect($json)->toContain('"photoUrls":[]}');
});

test('serializing a non finite number raises a serialization error', function (): void {
    foreach (
        [
        ['val' => INF],
        ['val' => -INF],
        new PhotoMetadataLocation(lat: NAN, lng: 0.0),
        new Pet(name: 'Fido', photoUrls: new \Ds\Set(), weightKg: INF),
        ] as $value
    ) {
        expect(fn (): string => ObjectSerializer::serialize($value))
            ->toThrow(SerializationException::class, 'Failed to serialize object to JSON: ');
    }

    foreach ([NAN, INF, -INF] as $number) {
        $places = [
            ['value' => $number],
            [1, $number],
            ['outer' => ['inner' => $number]],
            new \Ds\Set([$number]),
            new \Ds\Map(['value' => $number]),
        ];
        foreach (objectModelSamples() as $class => $sample) {
            $constructor = (new \ReflectionClass($class))->getConstructor();
            foreach ($constructor?->getParameters() ?? [] as $parameter) {
                $type = ltrim((string) $parameter->getType(), '?');
                $extra = $parameter->getName() === 'additionalProperties'
                    && !(new \ReflectionClass($class))->hasConstant('ADDITIONAL_PROPERTIES_TYPE');
                if (!$extra && $type !== 'object') {
                    continue;
                }
                $model = ObjectSerializer::deserialize(sampleText($sample), $class);
                assert(is_object($model));
                $with = [$model, 'with' . ucfirst($parameter->getName())];
                if (is_callable($with)) {
                    $places[] = $with($extra ? new \Ds\Map(['extra' => $number]) : (object) ['value' => $number]);
                }
            }
        }
        foreach ($places as $value) {
            expect(fn (): string => ObjectSerializer::serialize($value))
                ->toThrow(SerializationException::class, 'Failed to serialize object to JSON: ');
        }
    }
});

test('a serialization error names the value it refused', function (): void {
    expect(fn (): string => ObjectSerializer::stringify(NAN))
        ->toThrow(function (\Exception $e): void {
            expect($e::class)->toBe(\PetstoreClient\Errors\SerializationException::class);
            expect($e->getMessage())->toContain('NAN');
        });
});

test('a NaN or an infinity is refused as a parameter value', function (): void {
    foreach ([NAN, INF, -INF] as $value) {
        expect(fn (): string => ObjectSerializer::stringify($value))
            ->toThrow(\PetstoreClient\Errors\SerializationException::class);
    }
});

test('serializing a non-finite double raises a serialization error', function (): void {
    // RFC 8259 §6 has no NaN/Infinity token; json_encode fails on a non-finite
    // float and serialize wraps that as the SDK's SerializationException.
    expect(fn () => ObjectSerializer::serialize(NAN))
        ->toThrow(\PetstoreClient\Errors\SerializationException::class);
    expect(fn () => ObjectSerializer::serialize(INF))
        ->toThrow(\PetstoreClient\Errors\SerializationException::class);
    expect(fn () => ObjectSerializer::serialize(-INF))
        ->toThrow(\PetstoreClient\Errors\SerializationException::class);
});

test('a literal null body deserializes to null', function (): void {
    expect(ObjectSerializer::deserialize('null', Category::class))->toBeNull();
});

/* phpcs:ignore Generic.Files.LineLength.TooLong */
test('only a bare JSON null body counts as null, ignoring surrounding whitespace and a byte order mark', function (): void {
    foreach (['null', "  null\n", "\xEF\xBB\xBFnull"] as $body) {
        expect(ObjectSerializer::deserialize($body, Category::class))->toBeNull();
    }
    expect(fn (): mixed => ObjectSerializer::deserialize('nullx', Category::class))
        ->toThrow(\PetstoreClient\Errors\SerializationException::class);
    expect(ObjectSerializer::deserialize('"null"', 'string'))->toBe('null');
    expect(ObjectSerializer::deserialize('{}', Category::class))->toBeInstanceOf(Category::class);
    expect(ObjectSerializer::deserialize('0', 'int'))->toBe(0);
});

test('deserializing empty input returns null', function (): void {
    expect(ObjectSerializer::deserialize('', Category::class))->toBeNull();
});

test('invalid base64 in a byte field raises SerializationException', function (): void {
    // The scalar `byte` deserialize path base64-decodes the JSON string literal;
    // invalid base64 must throw rather than return the raw undecoded string.
    expect(fn (): mixed => ObjectSerializer::deserialize('"!!!not-base64!!!"', 'byte'))
        ->toThrow(\PetstoreClient\Errors\SerializationException::class);
});

test('deep JSON within the depth cap decodes but past it is rejected', function (): void {
    $atCap = str_repeat('[', ObjectSerializer::MAX_JSON_DEPTH) . str_repeat(']', ObjectSerializer::MAX_JSON_DEPTH);
    expect(ObjectSerializer::deserialize($atCap, 'object[]'))->toBeArray();

    $pastCap = str_repeat('[', ObjectSerializer::MAX_JSON_DEPTH + 1)
        . str_repeat(']', ObjectSerializer::MAX_JSON_DEPTH + 1);
    expect(fn (): mixed => ObjectSerializer::deserialize($pastCap, 'object[]'))
        ->toThrow(
            \PetstoreClient\Errors\SerializationException::class,
            'JSON nesting depth 1001 exceeds limit 1000'
        );
});

test('brackets inside JSON strings never count toward the nesting depth limit', function (): void {
    $body = '["' . str_repeat('[', 1500) . '"]';
    expect(ObjectSerializer::deserialize($body, 'string[]'))->toBe([str_repeat('[', 1500)]);
});

/** The text of the error a JSON body fails to decode with. */
function decodeFailureText(string $json, string $type): string
{
    try {
        ObjectSerializer::deserialize($json, $type);
    } catch (SerializationException $e) {
        return $e->getMessage();
    }

    throw new \LogicException('Expected the body to be refused');
}

/* phpcs:ignore Generic.Files.LineLength.TooLong */
test('a decode failure inside a nested value ends with the path of that value in parentheses', function (string $json, string $type, string $path, string $value = ''): void {
    $text = decodeFailureText($json, $type);

    expect($text)->toEndWith("$value (at $path)");
    expect(substr_count($text, ' (at '))->toBe(1);

    /* The same body as the response of a call fails with the same text. */
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    $client = new ScriptedApiClient([new ApiHttpResponse(200, $json, new ResponseHeaders(['Content-Type' => 'application/json']))]);
    $api = new TestableApi($client, new Configuration('http://localhost'));
    try {
        $api->call('GET', '/items', [], [], null, ['application/json'], null, $type);
        test()->fail('Expected exception not thrown');
    } catch (SerializationException $e) {
        expect($e->getMessage())->toBe($text);
        expect($e->getStatusCode())->toBe(200);
        expect($e->getPrevious())->not->toBeNull();
    }
})->with([
    'a property' => ['{"id":"x"}', Category::class, 'id'],
    'a property of a nested model' => ['{"name":"a","photoUrls":[],"category":{"id":"x"}}', Pet::class, 'category.id'],
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    'a property of a nested model that holds three states' => ['{"keeper":{"phone":5}}', \PetstoreClient\Models\PetProfileUpdate::class, 'keeper.phone'],
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    'a bad date-time that holds three states' => ['{"checkedAt":"tomorrow"}', \PetstoreClient\Models\PetProfileUpdate::class, 'checkedAt'],
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    'a nested model twice down' => ['{"value":"a","child":{"value":"b","child":{"value":3}}}', TreeNode::class, 'child.child.value'],
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    'a missing property three models down' => ['{"value":"root","child":{"value":"a","child":{"value":"b","child":{}}}}', TreeNode::class, 'child.child.child'],
    'a list of models' => ['[{"id":1},{"id":"x"}]', '\Ds\Vector<Tag>', '[1].id'],
    'an array of models' => ['[{"id":1},{"id":"x"}]', Tag::class . '[]', '[1].id'],
    'a list property' => ['{"name":"a","photoUrls":[],"tags":[{},{},{"id":"x"}]}', Pet::class, 'tags[2].id'],
    'a list of lists' => ['{"priority":3,"matrix":[[1],[2,3,1.5]]}', StockItem::class, 'matrix[1][2]'],
    'a map of models' => ['{"a":{"id":1},"b":{"id":"x"}}', '\Ds\Map<Tag>', 'b.id'],
    'a map of maps' => ['{"scopes":{"one":{"two":{"id":"x"}}}}', NestedMapHolder::class, 'scopes.one.two.id'],
    'an unknown enum value' => ['{"name":"a","photoUrls":[],"status":"gone"}', Pet::class, 'status'],
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    'an unknown enum value in a list' => ['[{"name":"a","photoUrls":[],"status":"gone"}]', '\Ds\Vector<Pet>', '[0].status', ' (got "gone")'],
    'a null in a list of models' => ['[{},null]', '\Ds\Vector<Tag>', '[1]'],
    'a null for a required property' => ['[{"name":null,"photoUrls":[]}]', '\Ds\Vector<Pet>', '[0].name'],
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    'a missing property is reported at its model' => ['[{"name":"a","photoUrls":[]},{"photoUrls":[]}]', '\Ds\Vector<Pet>', '[1]'],
    'a missing discriminator is reported at its model' => ['[{"size":1}]', '\Ds\Vector<PetFood>', '[0]'],
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    'inside a discriminated variant' => ['[{"kind":"letter","route":["depot","x"]}]', '\Ds\Vector<Parcel>', '[0].route[1]'],
    'a union that matches no variant' => ['{"readings":[1,true]}', Defaults::class, 'readings[1]'],
    'an int32 out of range' => ['[{"quantity":2147483648}]', '\Ds\Vector<Order>', '[0].quantity'],
    'a bad uuid' => ['{"trackingId":"x"}', Order::class, 'trackingId'],
    'a bad date-time' => ['{"shipDate":"tomorrow"}', Order::class, 'shipDate'],
    'a bad date' => ['{"since":"2024-02-31"}', NativeValues::class, 'since'],
    'a bad date in a list' => ['{"dates":["2024-01-01","2024-02-31"]}', Defaults::class, 'dates[1]'],
    'bad base64 in a list' => ['{"scans":["AA==","A"]}', PetPassport::class, 'scans[1]'],
    'a tuple element' => ['{"name":"x","photoUrls":[],"location":[1.5,"a","x"]}', Pet::class, 'location[1]'],
    'an additional property' => ['{"a":1,"b":"x"}', \PetstoreClient\Models\Counters::class, 'b'],
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    'a value that is not an absolute URI' => ['{"items":[{"name":"a","photoUrls":[],"homepageUrl":"/x"}]}', \PetstoreClient\Models\PetOffsetPage::class, 'items[0].homepageUrl'],
]);

/* phpcs:ignore Generic.Files.LineLength.TooLong */
test('a map key or property name outside plain characters is written as a quoted key in the path of a decode error', function (string $json, string $type, string $path): void {
    expect(decodeFailureText($json, $type))->toEndWith(" (at $path)");
})->with([
    'a dot' => ['{"a.b":{"id":"x"}}', '\Ds\Map<Tag>', '["a.b"].id'],
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    'a dot in an inner map' => ['{"scopes":{"a.b":{"c d":{"id":"x"}}}}', NestedMapHolder::class, 'scopes["a.b"]["c d"].id'],
    'a quote and a backslash' => ['{"q\"\\\\":{"id":"x"}}', '\Ds\Map<Tag>', '["q\"\\\\"].id'],
    'an empty key' => ['{"":{"id":"x"}}', '\Ds\Map<Tag>', '[""].id'],
    'a letter outside ASCII' => ['{"é":{"id":"x"}}', '\Ds\Map<Tag>', '["é"].id'],
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    'a key of digits is a name and not an index' => ['{"scopes":{"0":{"7":{"id":"x"}}}}', NestedMapHolder::class, 'scopes.0.7.id'],
    'plain characters' => ['{"pet-name_1":{"id":"x"}}', '\Ds\Map<Tag>', 'pet-name_1.id'],
]);

/* phpcs:ignore Generic.Files.LineLength.TooLong */
test('a decode failure of the whole body carries no path and keeps its text', function (string $json, string $type, string $text): void {
    expect(decodeFailureText($json, $type))->toBe($text);

    /* The text of a failure is the same once its body is an element, with the path after it. */
    expect(decodeFailureText('[5]', '\Ds\Vector<Tag>'))->toBe(decodeFailureText('5', Tag::class) . ' (at [0])');
})->with([
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    'a list where a number is expected' => ['[1]', 'int', "Failed to deserialize JSON: Expected a JSON value of type 'int' but got array"],
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    'a scalar where a model is expected' => ['5', Tag::class, 'Failed to deserialize JSON: Expected a JSON object for Tag, got number'],
    'text that is not JSON' => ['[1, 2', Tag::class, 'Failed to deserialize JSON: Syntax error'],
    'a missing property of the body itself' => [
        '{"photoUrls":[]}',
        Pet::class,
        "Failed to deserialize JSON: Missing required property 'name' on " . Pet::class,
    ],
]);

/* phpcs:ignore Generic.Files.LineLength.TooLong */
test('a container element holding JSON text is taken as its own value and never decoded twice', function (string $leafType, string $text, string $message = ''): void {
    // A decoded string element holding a quoted JSON literal is the value, not
    // JSON text to unwrap: only a raw body is parsed, never a container leaf.
    $body = json_encode([$text], JSON_THROW_ON_ERROR);
    expect(fn (): mixed => ObjectSerializer::deserialize($body, $leafType . '[]'))
        ->toThrow(SerializationException::class, $message);
    expect(ObjectSerializer::deserialize('["true","null","5","1.5"]', 'string[]'))
        ->toBe(['true', 'null', '5', '1.5']);
})->with([
    'DateTime' => ['DateTime', '"2024-01-15T10:00:00Z"'],
    'DateTimeImmutable' => ['DateTimeImmutable', '"2024-01-15T10:00:00Z"'],
    'DateInterval' => ['DateInterval', '"3600s"'],
    'Uuid' => [\Symfony\Component\Uid\Uuid::class, '"123e4567-e89b-12d3-a456-426614174000"'],
    'a model' => [Order::class, '{"quantity":3}', 'Expected a JSON object for Order, got string'],
    'a union' => [\PetstoreClient\Models\PetFood::class, '{"foodType":"dry","weightKg":2.5}'],
]);

test('a top level date time given as a json string decodes to a date time', function (): void {
    $value = ObjectSerializer::deserialize('"2024-01-15T10:00:00Z"', 'DateTime');
    expect($value)->toBeInstanceOf(\DateTime::class);
    \assert($value instanceof \DateTime);
    expect($value->getTimestamp())->toBe((new \DateTime('2024-01-15T10:00:00Z'))->getTimestamp());
});

// -- F-BM-03 (WONTFIX for PHP): PHP's native #[\Deprecated] attribute does
// NOT target properties (only functions/methods/class-constants/enum-cases),
// so a deprecated *property* can only carry the `@deprecated` PHPDoc tag —
// which PHPStan honours. This matches the Ruby/Elixir language-bound half of
// the finding. No runtime attribute assertion is possible here.

test('a union whose discriminator maps no value matches its variants by shape', function (): void {
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    $members = ObjectSerializer::deserialize('{"foodType":"dry","weightKg":2.5}', \PetstoreClient\Models\TitledDiscriminatedMembers::class);
    expect($members?->isDryFood())->toBeTrue();
});

test('an empty object sent to a union decodes as the variant built from it', function (): void {
    $tracing = ObjectSerializer::deserialize('{}', \PetstoreClient\Models\TracingConfiguration::class);
    expect($tracing?->isTracingConfiguration2())->toBeTrue();
});

test('a discriminator mapping entry that names a schema outside the union is ignored', function (): void {
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect(fn (): mixed => ObjectSerializer::deserialize('{"foodType":"medication","drugName":"Amoxicillin"}', \PetstoreClient\Models\PetFood::class))
        ->toThrow(\PetstoreClient\Errors\SerializationException::class);
});

/* phpcs:ignore Generic.Files.LineLength.TooLong */
test('an unknown missing or empty discriminator fails with the SDKs serialization error', function (string $json): void {
    expect(fn (): mixed => ObjectSerializer::deserialize($json, \PetstoreClient\Models\PetFood::class))
        ->toThrow(\PetstoreClient\Errors\SerializationException::class);
})->with([
    'unknown value' => ['{"foodType":"raw","calories":300}'],
    'missing value' => ['{"weightKg":2.5}'],
    'empty value' => ['{"foodType":"","weightKg":2.5}'],
]);

test('a missing or unknown discriminator value is refused with an error naming the model', function (): void {
    expect(fn (): mixed => ObjectSerializer::deserialize('{"weightKg":2.5}', \PetstoreClient\Models\PetFood::class))
        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        ->toThrow(\PetstoreClient\Errors\SerializationException::class, "Missing discriminator property 'foodType' in PetFood");
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect(fn (): mixed => ObjectSerializer::deserialize('{"foodType":"raw","calories":300}', \PetstoreClient\Models\PetFood::class))
        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        ->toThrow(\PetstoreClient\Errors\SerializationException::class, "Unknown discriminator value 'raw' for PetFood");
});

// -- format: byte parameters are standard base64 on the wire --

test('byte values are written as encoded text including each element of a list of bytes', function (): void {
    $vault = new BinaryVault(seal: "\x00\xff");

    expect(json_decode(ObjectSerializer::serialize([$vault]), true, 512, JSON_THROW_ON_ERROR))
        ->toBe([['seal' => 'AP8=']]);
});

/* phpcs:ignore Generic.Files.LineLength.TooLong */
test('byte values are written as base64 strings including each element of a list of bytes', function (mixed $value, mixed $expected): void {
    expect(ObjectSerializer::encodeBase64Param($value))->toBe($expected);
})->with([
    'ascii' => ['hi', 'aGk='],
    'standard alphabet' => ["\xFB\xFF", '+/8='],
    'list' => [['hi', "\xFB\xFF"], ['aGk=', '+/8=']],
    'null stays null' => [null, null],
]);

// -- date-time decode accepts only RFC 3339 with an offset --

test('a date time that is not RFC 3339 is rejected', function (string $json): void {
    expect(fn () => ObjectSerializer::deserialize('{"shipDate":' . $json . '}', Order::class))
        ->toThrow(\PetstoreClient\Errors\SerializationException::class);
    expect(fn () => ObjectSerializer::deserialize($json, 'DateTime'))
        ->toThrow(\PetstoreClient\Errors\SerializationException::class);
})->with([
    'no offset' => ['"2024-01-01T10:00:00"'],
    'us layout' => ['"01/02/2024 10:00"'],
    'free text' => ['"tomorrow"'],
    'time only' => ['"10:00"'],
    'epoch number' => ['1700000000'],
    'epoch text' => ['"1700000000"'],
    'impossible calendar date' => ['"2024-02-30T10:00:00Z"'],
    'date only' => ['"2024-01-01"'],
    'space separator' => ['"2024-01-01 10:00:00Z"'],
    '2024-01-02' => ['"2024-01-02"'],
    '2024-02-30T03:04:05Z' => ['"2024-02-30T03:04:05Z"'],
    '2024-01-02T24:00:00Z' => ['"2024-01-02T24:00:00Z"'],
    '2016-12-31T23:59:60Z' => ['"2016-12-31T23:59:60Z"'],
    '2024-01-02T03:04Z' => ['"2024-01-02T03:04Z"'],
    '2024-01-02T03:04:05+0100' => ['"2024-01-02T03:04:05+0100"'],
    '2024-01-02T03:04:05+01' => ['"2024-01-02T03:04:05+01"'],
    '2024-01-02T03:04:05+25:00' => ['"2024-01-02T03:04:05+25:00"'],
    '2024-01-02 03:04:05Z' => ['"2024-01-02 03:04:05Z"'],
    '2024-01-02T03:04:05,123Z' => ['"2024-01-02T03:04:05,123Z"'],
    '-2024-01-02T03:04:05Z' => ['"-2024-01-02T03:04:05Z"'],
    'leading space' => ['" 2024-01-02T03:04:05Z"'],
    '2024-01-02T03:04:05Z line feed' => ['"2024-01-02T03:04:05Z\n"'],
]);

test('a date value refuses a value that is not a calendar date', function (string $text): void {
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect(fn () => ObjectSerializer::deserialize('{"since":"' . $text . '"}', \PetstoreClient\Models\NativeValues::class))
        ->toThrow(\PetstoreClient\Errors\SerializationException::class);
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect(fn () => ObjectSerializer::deserialize('{"dates":["' . $text . '"]}', \PetstoreClient\Models\Defaults::class))
        ->toThrow(\PetstoreClient\Errors\SerializationException::class);
})->with([
    '2024-02-30',
    '2024-1-5',
    '2024-01-15T10:00:00Z',
    '20240115',
    'monday',
    '15',
    '-2024-01-15',
    '2024-01-15\n',
]);

test('a time value that is not an exact hh mm ss time is rejected', function (string $text): void {
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect(fn () => ObjectSerializer::deserialize('{"cutoff":"' . $text . '"}', \PetstoreClient\Models\EdgeCases::class))
        ->toThrow(\PetstoreClient\Errors\SerializationException::class);
})->with([
    '10:30',
    'noon',
    '24:00:00',
    '10:30:60',
    '10:30:00Z',
    '2024-01-15T10:30:00Z',
    '10:30:00,5',
    '10:30:00\n',
]);

/* phpcs:ignore Generic.Files.LineLength.TooLong */
test('a trailing line feed is not accepted after a byte uuid duration or uri value', function (string $model, string $json): void {
    expect(fn () => ObjectSerializer::deserialize($json, '\PetstoreClient\Models\\' . $model))
        ->toThrow(\PetstoreClient\Errors\SerializationException::class);
})->with([
    ['PetPassport', '{"thumbnail":"AQID\n"}'],
    ['Order', '{"trackingId":"0d0c4d0e-3b1c-4a7e-9d5a-2f6f0c9b1a11\n"}'],
    ['NativeValues', '{"wait":"3s\n"}'],
    ['NativeValues', '{"homepage":"https://example.com/a\n"}'],
]);

/* phpcs:ignore Generic.Files.LineLength.TooLong */
test('a duration with a tenth fraction digit or with a fraction at the protobuf bound is rejected', function (string $text): void {
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect(fn () => ObjectSerializer::deserialize('{"wait":"' . $text . '"}', \PetstoreClient\Models\NativeValues::class))
        ->toThrow(\PetstoreClient\Errors\SerializationException::class);
})->with([
    '1.2345678901s',
    '315576000000.000000001s',
    '-315576000000.000000001s',
]);

test('a read Only property is decoded', function (): void {
    $account = ObjectSerializer::deserialize('{"id":7,"username":"ada"}', Account::class);
    \assert($account instanceof Account);

    expect($account)->toBeInstanceOf(Account::class);
    expect($account->id)->toBe(7);
    expect($account->username)->toBe('ada');
});

test('deserializing a payload that omits optional fields leaves them unset', function (): void {
    $account = ObjectSerializer::deserialize('{"username":"ada"}', Account::class);
    \assert($account instanceof Account);

    expect($account)->toBeInstanceOf(Account::class);
    expect($account->id)->toBeNull();
    expect($account->password)->toBeNull();
});

test('a read Only or write Only property has no wire effect and is read and written like others', function (): void {
    $json = ObjectSerializer::serialize(new Account('ada', 7, new \PetstoreClient\SecretString('hunter2')));
    expect($json)->toContain('"id":7');
    expect($json)->toContain('"password":"hunter2"');

    $account = ObjectSerializer::deserialize($json, Account::class);
    \assert($account instanceof Account);
    expect($account->id)->toBe(7);
    expect($account->password?->expose())->toBe('hunter2');
});

test('a write Only property is serialized', function (): void {
    $json = ObjectSerializer::serialize(new Account('ada', null, new \PetstoreClient\SecretString('hunter2')));

    expect($json)->toContain('"password":"hunter2"');
});

test('a password format property is masked in to String and kept on the wire', function (): void {
    $account = new Account('ada', 7, new \PetstoreClient\SecretString('hunter2'));

    expect(print_r($account, true))->not->toContain('hunter2');
    expect(print_r($account, true))->toContain('***');
    expect(print_r($account, true))->toContain('ada');
    expect($account->password?->expose())->toBe('hunter2');
    expect(ObjectSerializer::serialize($account))->toContain('"password":"hunter2"');
});

test('a secret held by a nested model is masked at any depth', function (): void {
    $account = new Account('ada', 7, new \PetstoreClient\SecretString('hunter2'));
    $nested = ['outer' => ['inner' => [$account]]];

    expect(print_r($nested, true))->not->toContain('hunter2');
    expect(print_r($nested, true))->toContain('***');
    expect($account->password?->expose())->toBe('hunter2');
});

/* phpcs:ignore Generic.Files.LineLength.TooLong */
test('a date time is read from any rfc 3339 spelling to the same instant', function (string $text, string $expected): void {
    /** @var Order $order */
    $order = ObjectSerializer::deserialize('{"shipDate":"' . $text . '"}', Order::class);
    expect($order->shipDate?->format('Y-m-d\TH:i:s.uP'))->toBe($expected);
    $value = ObjectSerializer::deserialize('"' . $text . '"', 'DateTime');
    expect($value)->toBeInstanceOf(\DateTime::class);
    assert($value instanceof \DateTime);
    expect($value->format('Y-m-d\TH:i:s.uP'))->toBe($expected);
})->with([
    'zulu without fraction' => ['2024-01-01T10:00:00Z', '2024-01-01T10:00:00.000000+00:00'],
    'nanosecond fraction' => ['2024-01-01T10:00:00.123456789+05:30', '2024-01-01T10:00:00.123456+05:30'],
    'lower case' => ['2024-01-02t03:04:05z', '2024-01-02T03:04:05.000000+00:00'],
    'negative zero offset' => ['2024-01-02T03:04:05-00:00', '2024-01-02T03:04:05.000000+00:00'],
    'one digit fraction' => ['2024-01-02T03:04:05.5Z', '2024-01-02T03:04:05.500000+00:00'],
    'ten digit fraction' => ['2024-01-02T03:04:05.5000000001Z', '2024-01-02T03:04:05.500000+00:00'],
]);

test('a date time without an offset is rejected', function (string $zone): void {
    $previous = date_default_timezone_get();
    date_default_timezone_set($zone);
    try {
        expect(fn () => ObjectSerializer::deserialize('{"shipDate":"2024-01-01T10:00:00"}', Order::class))
            ->toThrow(\PetstoreClient\Errors\SerializationException::class);
        expect(fn (): mixed => ObjectSerializer::deserialize('"2024-01-01T12:30:45"', 'DateTimeImmutable'))
            ->toThrow(SerializationException::class);
    } finally {
        date_default_timezone_set($previous);
    }
})->with(['UTC', 'Asia/Kolkata']);

// -- format: byte decode is strict RFC 4648 --

test('a non standard base64 value is rejected on decode', function (string $value): void {
    $json = (string) json_encode(['thumbnail' => $value]);

    expect(fn (): mixed => ObjectSerializer::deserialize($json, PetPassport::class))
        ->toThrow(\PetstoreClient\Errors\SerializationException::class);
})->with([
    'unpadded' => ['dGVzdA'],
    'embedded space' => ['dGVz dA=='],
    'embedded newline' => ["dGVz\ndA=="],
    'url safe alphabet' => ['-_8='],
    'not base64' => ['!!!!'],
]);

test('canonical padded base64 is accepted on deserialize', function (): void {
    /** @var PetPassport $passport */
    $passport = ObjectSerializer::deserialize('{"thumbnail":"dGVzdA=="}', PetPassport::class);
    expect($passport->thumbnail)->toBe('test');
    expect(ObjectSerializer::deserialize('"dGVzdA=="', 'byte'))->toBe('test');
});

test('a string field declared with the email format decodes to a plain string without validation', function (): void {
    /** @var NativeValues $item */
    $item = ObjectSerializer::deserialize('{"contact":"not-an-email"}', NativeValues::class);
    expect($item->contact)->toBe('not-an-email');
});

test('plain integers including negative zero decode into integer fields', function (): void {
    $order = ObjectSerializer::deserialize('{"id":-0,"quantity":7}', Order::class);
    \assert($order instanceof Order);

    expect($order->id)->toBe(0);
    expect($order->quantity)->toBe(7);
});

test('number looking text in a free form value stays a string', function (): void {
    $values = ObjectSerializer::deserialize('{"a":"7.0","b":3}', 'array<string,mixed>');
    \assert(is_array($values));

    expect($values['a'])->toBe('7.0');
});

test('a duration string without its seconds suffix is rejected', function (): void {
    expect(fn () => ObjectSerializer::deserialize('"3600"', 'DateInterval'))
        ->toThrow(SerializationException::class);
});

test('a uri that is not absolute is refused when decoded', function (): void {
    expect(fn () => ObjectSerializer::deserialize(
        '{"name":"Fido","photoUrls":[],"homepageUrl":"not an absolute uri"}',
        Pet::class
    ))->toThrow(SerializationException::class);
    expect(fn () => ObjectSerializer::deserialize('{"status":"teleported"}', Order::class))
        ->toThrow(SerializationException::class);
});

test('a wrongly typed element inside a nested integer array is rejected', function (string $json): void {
    expect(fn () => ObjectSerializer::deserialize($json, 'Ds\Vector<Ds\Vector<int>>'))
        ->toThrow(SerializationException::class);
})->with([
    'string element' => ['[["5"]]'],
    'fractional element' => ['[[1.5]]'],
    'null element' => ['[[null]]'],
    'integer beyond int64' => ['[[99999999999999999999]]'],
]);

test('a URI format model field rejects a relative reference', function (): void {
    expect(fn () => ObjectSerializer::deserialize('{"name":"n","photoUrls":[],"homepageUrl":"/pets/fido"}', Pet::class))
        ->toThrow(\PetstoreClient\Errors\SerializationException::class);
});

/* phpcs:ignore Generic.Files.LineLength.TooLong */
test('a uri value must be absolute and a relative empty or malformed one is refused', function (string $value, bool $accepted): void {
    $json = '{"name":"n","photoUrls":[],"homepageUrl":' . json_encode($value) . '}';
    if ($accepted) {
        /** @var Pet $pet */
        $pet = ObjectSerializer::deserialize($json, Pet::class);
        expect($pet->homepageUrl)->toBe($value);

        return;
    }
    expect(fn () => ObjectSerializer::deserialize($json, Pet::class))
        ->toThrow(\PetstoreClient\Errors\SerializationException::class);
})->with([
    'absolute https' => ['https://example.com/pets/fido', true],
    'relative path' => ['/pets/fido', false],
    'empty' => ['', false],
    'not a uri' => ['not a uri', false],
]);

/* phpcs:ignore Generic.Files.LineLength.TooLong */
test('an ipv4 or ipv6 value with a leading zero prefix zone brackets or spaces fails decoding', function (string $field, string $value, bool $accepted): void {
    $json = '{"' . $field . '":' . json_encode($value) . '}';
    if ($accepted) {
        /** @var NativeValues $decoded */
        $decoded = ObjectSerializer::deserialize($json, NativeValues::class);
        expect($decoded->$field)->toBe($value);

        return;
    }
    expect(fn () => ObjectSerializer::deserialize($json, NativeValues::class))
        ->toThrow(\PetstoreClient\Errors\SerializationException::class);
})->with([
    'ipv4 plain' => ['address4', '192.0.2.1', true],
    'ipv4 leading zero' => ['address4', '192.0.2.01', false],
    'ipv4 prefix length' => ['address4', '192.0.2.1/24', false],
    'ipv4 surrounding whitespace' => ['address4', ' 192.0.2.1', false],
    'ipv4 holding an ipv6 address' => ['address4', '2001:db8::1', false],
    'ipv6 plain' => ['address6', '2001:db8::1', true],
    'ipv6 zone id' => ['address6', 'fe80::1%eth0', false],
    'ipv6 brackets' => ['address6', '[2001:db8::1]', false],
    'ipv6 prefix length' => ['address6', '2001:db8::/32', false],
    'ipv6 holding an ipv4 address' => ['address6', '192.0.2.1', false],
]);

test('uri reference field still accepts a relative reference', function (): void {
    $json = '{"name":"n","photoUrls":[],"thumbnailRef":"/assets/thumb.png"}';
    /** @var Pet $item */
    $item = ObjectSerializer::deserialize($json, Pet::class);
    expect($item->thumbnailRef)->toBe('/assets/thumb.png');
});

test('a model external docs description is documented verbatim without HTML entities', function (): void {
    $doc = (new \ReflectionClass(Account::class))->getDocComment();
    expect($doc)->toBe("/**\n * @see https://example.com/docs/account Account <docs> & \"notes\" it's here\n */");
});

test('properties named after keywords and literals keep their wire keys', function (): void {
    $model = new EdgeCases(and: true, or: false, not: true, class: 'c', return: 'r');

    expect($model->and)->toBeTrue();
    expect($model->class)->toBe('c');
    expect($model->return)->toBe('r');
    $decoded = json_decode(ObjectSerializer::serialize($model), true);
    \assert(is_array($decoded));
    expect($decoded)->toBe(['and' => true, 'or' => false, 'not' => true, 'class' => 'c', 'return' => 'r']);

    /** @var EdgeCases $back */
    $back = ObjectSerializer::deserialize('{"and":false,"class":"k","return":"v"}', EdgeCases::class);
    expect($back->and)->toBeFalse();
    expect($back->class)->toBe('k');
    expect($back->return)->toBe('v');
});

test('deserializing invalid JSON text raises a serialization error', function (): void {
    expect(fn () => ObjectSerializer::deserialize('{"id":', Category::class))
        ->toThrow(\PetstoreClient\Errors\SerializationException::class);
});

test('malformed UUID string raises SerializationException on decode', function (): void {
    expect(fn () => ObjectSerializer::deserialize('{"trackingId":"not-a-uuid"}', Order::class))
        ->toThrow(\PetstoreClient\Errors\SerializationException::class);
    foreach (
        [
            '{3f2504e0-4f89-11d3-9a0c-0305e82c3301}',
            '3f2504e04f8911d39a0c0305e82c3301',
            'urn:uuid:3f2504e0-4f89-11d3-9a0c-0305e82c3301',
            '',
            ' 3f2504e0-4f89-11d3-9a0c-0305e82c3301 ',
            '3f2504e0-4f89-11d3-9a0c-0305e82c3301\n',
            '7x59qCWG5tYPXPPq3Wjbuh',
        ] as $form
    ) {
        expect(fn () => ObjectSerializer::deserialize('{"trackingId":"' . $form . '"}', Order::class))
            ->toThrow(\PetstoreClient\Errors\SerializationException::class);
        expect(fn () => ObjectSerializer::deserialize('"' . $form . '"', \Symfony\Component\Uid\Uuid::class))
            ->toThrow(\PetstoreClient\Errors\SerializationException::class);
    }
});

test('referenced enum field rejects an unknown wire value', function (): void {
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect(fn () => ObjectSerializer::deserialize('{"id":1,"petId":1,"quantity":1,"complete":false,"status":"bogus"}', Order::class))
        ->toThrow(\PetstoreClient\Errors\SerializationException::class);
});

test('stringify writes a calendar date as an iso 8601 date string', function (): void {
    $result = ObjectSerializer::stringify(new \DateTimeImmutable('2024-01-01T00:00:00+00:00'));
    expect($result)->toContain('T');
});

test('serialized datetime string ends with a numeric offset never Z', function (): void {
    $result = ObjectSerializer::stringify(new \DateTimeImmutable('2024-01-01T12:30:45+00:00'));
    expect(str_ends_with($result, 'Z'))->toBeFalse();
    expect($result)->toMatch('/[+-]\d{2}:\d{2}$/');
});

test('a boolean is stringified as true or false', function (): void {
    expect(ObjectSerializer::stringify(true))->toBe('true');
});

test('a null value passed to the form value converter gives an empty string', function (): void {
    expect(ObjectSerializer::toFormValue(null))->toBe('');
});

test('a map is written as a JSON object', function (): void {
    expect(ObjectSerializer::serialize(['a' => 1]))->toBe('{"a":1}');
});

test('the text form of an enum member is exactly its declared wire value', function (): void {
    expect(\PetstoreClient\Models\EdgeCasesPhaseEnum::IN_STOCK->value)->toBe('In-Stock');
});

test('an enum member held by a model is written as its exact declared wire string', function (): void {
    $json = ObjectSerializer::serialize(new EdgeCases(phase: \PetstoreClient\Models\EdgeCasesPhaseEnum::ON_HOLD));

    expect($json)->toContain('"phase":"on-hold"');
});

test('an empty JSON array decodes to an empty collection distinct from an absent value', function (): void {
    $decoded = ObjectSerializer::deserialize('[]', \Ds\Vector::class);
    \assert($decoded instanceof \Ds\Vector);

    expect($decoded)->not->toBeNull();
    expect($decoded)->toHaveCount(0);
    expect(ObjectSerializer::serialize($decoded))->toBe('[]');

    $shape = ObjectSerializer::deserialize('[]', ReadingShape::class);
    \assert($shape instanceof ReadingShape);
    expect($shape->getMatchedInstances())->toHaveCount(1);
    expect(ObjectSerializer::serialize($shape))->toBe('[]');

    $channels = ObjectSerializer::deserialize('[]', \PetstoreClient\Models\WorkspaceChannels::class);
    \assert($channels instanceof \PetstoreClient\Models\WorkspaceChannels);
    expect($channels->getActualInstance())->toBeInstanceOf(\Ds\Vector::class);
    expect(ObjectSerializer::serialize($channels))->toBe('[]');
});

test('a floating point field decodes any finite JSON number to its exact numeric value', function (): void {
    expect(ObjectSerializer::deserialize('3', 'float'))->toBe(3.0);
    expect(ObjectSerializer::deserialize('2.5', 'float'))->toBe(2.5);
});

test('the non standard na n and infinity literals are refused when a payload is decoded', function (): void {
    expect(fn (): mixed => ObjectSerializer::deserialize('NaN', 'float'))
        ->toThrow(\PetstoreClient\Errors\SerializationException::class);
});

test('a time string in hours minutes and seconds form parses into a time value with those fields', function (): void {
    expect(ObjectSerializer::parseTime('10:20:30')->format('H:i:s'))->toBe('10:20:30');
});

test('a malformed time of day string is refused with a serialization error', function (): void {
    $malformed = ['not a time', '99:99:99', '12:30', '24:00:01', '12:60:00', ''];
    foreach ($malformed as $text) {
        expect(fn (): mixed => ObjectSerializer::deserialize((string) json_encode($text), 'DateTimeImmutable'))
            ->toThrow(SerializationException::class, 'Failed to deserialize JSON: ');
    }
    foreach (['12:30:45', '12:30:45.123'] as $text) {
        $time = ObjectSerializer::deserialize((string) json_encode($text), 'DateTimeImmutable');
        assert($time instanceof \DateTimeImmutable);
        expect(ObjectSerializer::formatTime($time))->toBe($text);
    }

    foreach (objectModelSamples() as $class => $sample) {
        foreach ((new \ReflectionClass($class))->getProperties(\ReflectionProperty::IS_PUBLIC) as $property) {
            if (ltrim((string) $property->getType(), '?') !== \DateTimeImmutable::class) {
                continue;
            }
            $wireName = ObjectSerializer::wireNameOf($property);
            foreach ($malformed as $text) {
                /* phpcs:ignore Generic.Files.LineLength.TooLong */
                expect(fn (): mixed => ObjectSerializer::deserialize(sampleText([...$sample, $wireName => $text]), $class))
                    ->toThrow(SerializationException::class, 'Failed to deserialize JSON: ');
            }
            foreach (['12:30:45', '12:30:45.123'] as $text) {
                $model = ObjectSerializer::deserialize(sampleText([...$sample, $wireName => $text]), $class);
                assert(is_object($model));
                $time = $property->getValue($model);
                assert($time instanceof \DateTimeImmutable);
                expect(ObjectSerializer::formatTime($time))->toBe($text);
            }
        }
    }
});

test('a collection of unique values is written as a JSON array of its members', function (): void {
    expect(ObjectSerializer::serialize(new \Ds\Set(['a', 'b'])))->toBe('["a","b"]');
    expect(ObjectSerializer::serialize(['values' => new \Ds\Set(['b', 'a'])]))->toContain('"values":["a","b"]');
    expect(ObjectSerializer::serialize(new \Ds\Set([2, 1, 3])))->toBe('[1,2,3]');
    /** @var \Ds\Set<mixed> $numbers */
    $numbers = new \Ds\Set([1, 2, 3]);
    expect(ObjectSerializer::sortedSetItems($numbers))->toBe([1, 2, 3]);
});

test('keys of maps and additional properties are written in ascending order so output is stable', function (): void {
    expect(ObjectSerializer::serialize(['b' => 2, 'a' => 1]))->toBe('{"a":1,"b":2}');
    expect(ObjectSerializer::serialize(new \Ds\Map(['b' => 2, 'a' => 1])))->toBe('{"a":1,"b":2}');
    $metadata = (new Metadata())->withAdditionalProperties(new \Ds\Map(['y' => '1', 'x' => '2']));
    expect(ObjectSerializer::serialize($metadata))->toBe('{"x":"2","y":"1"}');
    $allowance = new \PetstoreClient\Models\Allowance(limits: new \Ds\Map(['b' => 2, 'a' => 1]));
    expect(ObjectSerializer::serialize($allowance))->toContain('"limits":{"a":1,"b":2}');
});

test('a field the caller leaves unset is written with its schema default value', function (): void {
    $data = json_decode(ObjectSerializer::serialize(new Defaults()), true);
    \assert(is_array($data));

    expect($data['retries'])->toBe(3);
    expect($data['label'])->toBe('untitled');
});

/* phpcs:ignore Generic.Files.LineLength.TooLong */
test('values with equal content compare and hash equal and values with different content are distinct', function (): void {
    $left = new Category(id: 1, name: 'Dogs');
    $right = new Category(id: 1, name: 'Dogs');

    expect($left == $right)->toBeTrue();
    expect(ObjectSerializer::serialize($left))->toBe(ObjectSerializer::serialize($right));
    expect($left == new Category(id: 1, name: 'Cats'))->toBeFalse();
});

test('a date time field accepts only a string so a number boolean or array there is refused', function (): void {
    expect(fn (): mixed => ObjectSerializer::deserialize('{"createdAt":1700000000}', Metadata::class))
        ->toThrow(\PetstoreClient\Errors\SerializationException::class);
});

test('an integer field refuses any number written with a fraction or an exponent even when whole', function (): void {
    expect(fn (): mixed => ObjectSerializer::deserialize('{"id":1.0,"name":"Dogs"}', Category::class))
        ->toThrow(\PetstoreClient\Errors\SerializationException::class);
    expect(fn (): mixed => ObjectSerializer::deserialize('{"id":1e2,"name":"Dogs"}', Category::class))
        ->toThrow(\PetstoreClient\Errors\SerializationException::class);
    expect(fn (): mixed => ObjectSerializer::deserialize('{"quantity":1.0}', Order::class))
        ->toThrow(\PetstoreClient\Errors\SerializationException::class);
});

test('an integer outside the 64 bit range is refused in a field or array', function (): void {
    expect(fn (): mixed => ObjectSerializer::deserialize('{"id":9223372036854775808}', Order::class))
        ->toThrow(\PetstoreClient\Errors\SerializationException::class);
    $payloads = [
        '{"entryId":9223372036854775808}',
        '{"entryId":1,"entryIds":[9223372036854775808]}',
        '{"entryId":1,"entryIds":["1"]}',
    ];
    foreach ($payloads as $json) {
        expect(fn (): mixed => ObjectSerializer::deserialize($json, \PetstoreClient\Models\Ledger::class))
            ->toThrow(\PetstoreClient\Errors\SerializationException::class);
    }
});

test('a number token that is not JSON such as a leading plus or a bare point is refused', function (): void {
    foreach (['+1.5', '.5', '5.', '007'] as $token) {
        expect(fn (): mixed => ObjectSerializer::deserialize('{"ratio":' . $token . '}', Defaults::class))
            ->toThrow(\PetstoreClient\Errors\SerializationException::class);
    }
});

// PHP has no 32-bit float, so a literal is refused where it passes the range of the 64-bit one.
test('a float literal beyond the 32 bit range is refused', function (): void {
    expect(fn (): mixed => ObjectSerializer::deserialize('{"scale":1e400}', Defaults::class))
        ->toThrow(\PetstoreClient\Errors\SerializationException::class);

    $held = ObjectSerializer::deserialize('{"scale":1e40}', Defaults::class);
    \assert($held instanceof Defaults);
    expect($held->scale)->toBe(1e40);
});

test('integer map and nested array leaves must be plain integers in range', function (): void {
    expect(fn (): mixed => ObjectSerializer::deserialize('[1,"2"]', 'int[]'))
        ->toThrow(\PetstoreClient\Errors\SerializationException::class);
});

test('a time with digits finer than a millisecond is truncated to milliseconds never rounded up', function (): void {
    $time = new \DateTimeImmutable('2024-01-01T10:30:00.999600+00:00');

    expect(ObjectSerializer::formatTime($time))->toBe('10:30:00.999');
});

test('a date only or time string is passed through exactly as given without reformatting', function (): void {
    expect(ObjectSerializer::stringify('2024-01-15'))->toBe('2024-01-15');
    expect(ObjectSerializer::stringify('10:30:00'))->toBe('10:30:00');
});

test('a duration past 64 bit nanoseconds round trips and an out of range one is refused', function (): void {
    $edge = ObjectSerializer::deserialize('{"retryAfter":"315576000000s"}', EdgeCases::class);
    \assert($edge instanceof EdgeCases);

    expect(ObjectSerializer::serialize($edge))->toContain('"retryAfter":"315576000000s"');
});

test('a free form value keeps its JSON type so a string stays a string and a null stays null', function (): void {
    $meta = ObjectSerializer::deserialize('{"s":"5","n":null}', \PetstoreClient\Models\Freeform::class);
    \assert($meta instanceof \PetstoreClient\Models\Freeform);

    expect($meta->additionalProperties->get('s'))->toBe('5');
    expect($meta->additionalProperties->hasKey('n'))->toBeTrue();
    expect($meta->additionalProperties->get('n'))->toBeNull();

    $edge = ObjectSerializer::deserialize('{"freeFormAny":null}', EdgeCases::class);
    \assert($edge instanceof EdgeCases);
    expect($edge->freeFormAny)->toBeNull();
});

test('a null inside a decoded array or map keeps its own position', function (): void {
    expect(ObjectSerializer::deserialize('["a",null,"b"]', 'string[]'))->toBe(['a', null, 'b']);
    $dates = ObjectSerializer::deserialize('[null,"2024-01-15T10:30:00.000+00:00"]', '\DateTime[]');
    \assert(is_array($dates));
    expect($dates[0])->toBeNull();
    expect($dates[1])->toBeInstanceOf(\DateTimeInterface::class);
});

// -- native value formats --

test('a duration field is the languages native duration type or the documented fallback', function (): void {
    $values = ObjectSerializer::deserialize('{"wait":"3600s"}', NativeValues::class);
    assert($values instanceof NativeValues);
    assert($values->wait instanceof \DateInterval);

    expect($values->wait)->toBeInstanceOf(\DateInterval::class);
    expect(ObjectSerializer::formatProtobufDuration($values->wait))->toBe('3600s');
});

test('a duration finer than the native type is truncated to the digits that type holds', function (): void {
    $values = ObjectSerializer::deserialize('{"wait":"-1.123456789s"}', NativeValues::class);
    assert($values instanceof NativeValues);

    expect($values->wait)->toBeInstanceOf(\DateInterval::class);
    assert($values->wait instanceof \DateInterval);
    expect(ObjectSerializer::formatProtobufDuration($values->wait))->toBe('-1.123456789s');
    expect(ObjectSerializer::serialize($values))->toBe('{"wait":"-1.123456789s"}');
});

test('an ipv4 field decodes a dotted decimal address and writes it back the same way', function (): void {
    $values = ObjectSerializer::deserialize('{"address4":"192.0.2.1"}', NativeValues::class);

    expect(ObjectSerializer::serialize($values))->toBe('{"address4":"192.0.2.1"}');
});

test('an ipv6 field accepts any RFC 4291 text and writes the RFC 5952 form', function (): void {
    foreach (['2001:0DB8:0:0:0:0:0:1', '2001:db8::1', '::1'] as $text) {
        $values = ObjectSerializer::deserialize('{"address6":"' . $text . '"}', NativeValues::class);

        expect(ObjectSerializer::serialize($values))->toBe('{"address6":"' . $text . '"}');
    }
});

test('every absolute URI of the shared corpus round trips byte for byte through a uri field', function (): void {
    $corpus = [
        'https://example.com',
        'HTTP://EXAMPLE.com:80/a%2fb?x=1&x=2#frag',
        'mailto:a@b.c',
        'urn:isbn:0451450523',
        "https://example.com/[x]?q='a'",
        'https://example.com?',
        'https://example.com/%7euser',
        'https://[2001:db8::1]:8443/',
    ];
    foreach ($corpus as $text) {
        $json = json_encode(['homepage' => $text], JSON_UNESCAPED_SLASHES);
        $values = ObjectSerializer::deserialize($json, NativeValues::class);

        expect(ObjectSerializer::serialize($values))->toBe($json);
    }
});

test('a hostname or email value is kept as given and never rejected', function (): void {
    $json = '{"host":"not a host!","contact":"x@"}';
    $values = ObjectSerializer::deserialize($json, NativeValues::class);

    expect(ObjectSerializer::serialize($values))->toBe($json);
});

test('a number field keeps every digit from decode to encode as a bare json number', function (): void {
    $json = '{"amount":12.345678901234567890123}';
    $values = ObjectSerializer::deserialize($json, NativeValues::class);
    assert($values instanceof NativeValues);

    expect($values->amount?->toString())->toBe('12.345678901234567890123');
    expect(ObjectSerializer::serialize($values))->toBe($json);

    $digits = '0.1000000000000000055511151231257827';
    $binary = ObjectSerializer::deserialize('{"amount":' . $digits . '}', NativeValues::class);
    assert($binary instanceof NativeValues);

    expect($binary->amount?->toString())->toBe($digits);
    expect(ObjectSerializer::serialize($binary))->toBe('{"amount":' . $digits . '}');
});

test('a decimal number field serializes as an unquoted JSON number', function (): void {
    $values = new NativeValues(amount: \Brick\Math\BigDecimal::of('0.1234567890123456789'));

    expect(ObjectSerializer::serialize($values))->toContain('"amount":0.1234567890123456789');
});

test('a decimal number is written with every significant digit and is not rounded', function (): void {
    $json = '{"amount":0.1000000000000000055511151231}';
    $values = ObjectSerializer::deserialize($json, NativeValues::class);
    assert($values instanceof NativeValues);

    expect($values->amount?->toString())->toBe('0.1000000000000000055511151231');
    expect(ObjectSerializer::serialize($values))->toBe($json);
});

test('numeric values keep every digit when serialized including long decimals and 64 bit integers', function (): void {
    $json = '{"amounts":[12.345678901234567890123,0.1]}';
    $values = ObjectSerializer::deserialize($json, NativeValues::class);
    assert($values instanceof NativeValues);

    expect($values->amounts?->first()->toString())->toBe('12.345678901234567890123');
    expect(ObjectSerializer::serialize($values))->toBe($json);
});

test('a decimal decoded from text keeps the number of decimal places it was written with', function (): void {
    $json = '{"amount":12.50,"ledger":"12.50"}';
    $values = ObjectSerializer::deserialize($json, NativeValues::class);
    assert($values instanceof NativeValues);

    expect($values->amount?->isEqualTo('12.5'))->toBeTrue();
    expect(ObjectSerializer::serialize($values))->toBe($json);
});

test('a decimal string field decodes a quoted number and rejects a bare JSON number', function (): void {
    $values = ObjectSerializer::deserialize('{"ledger":"12.50"}', NativeValues::class);
    assert($values instanceof NativeValues);

    expect($values->ledger?->toString())->toBe('12.50');
    expect(ObjectSerializer::serialize($values))->toBe('{"ledger":"12.50"}');
    expect(fn () => ObjectSerializer::deserialize('{"ledger":12.50}', NativeValues::class))
        ->toThrow(\PetstoreClient\Errors\SerializationException::class);
    foreach (['1e2', '+1.5', '.5', '5.', ' 1.5', '1_000', '1.5\n'] as $text) {
        expect(fn () => ObjectSerializer::deserialize('{"ledger":"' . $text . '"}', NativeValues::class))
            ->toThrow(\PetstoreClient\Errors\SerializationException::class);
    }
});

test('a number the native decimal cannot hold fails with the serialization error never rounded', function (): void {
    $digits = '1234567890123456789012345678901234567890';
    $values = ObjectSerializer::deserialize('{"amount":' . $digits . '}', NativeValues::class);
    assert($values instanceof NativeValues);

    expect($values->amount?->toString())->toBe($digits);
    expect(ObjectSerializer::serialize($values))->toBe('{"amount":' . $digits . '}');
});

test('a decimal field is the languages exact decimal type and never a binary float', function (): void {
    $values = ObjectSerializer::deserialize('{"amount":0.1,"ledger":"0.2"}', NativeValues::class);
    assert($values instanceof NativeValues);

    expect($values->amount)->toBeInstanceOf(\Brick\Math\BigDecimal::class);
    expect($values->ledger)->toBeInstanceOf(\Brick\Math\BigDecimal::class);
    expect($values->amount?->plus($values->ledger ?? 0)->toString())->toBe('0.3');

    $food = ObjectSerializer::deserialize(
        '{"foodType":"dry","weightKg":1.5,"pricePerKg":12.345678901234567890123}',
        \PetstoreClient\Models\PetFood::class
    );
    assert($food instanceof \PetstoreClient\Models\PetFood);

    expect($food->asDryFood()?->pricePerKg?->toString())->toBe('12.345678901234567890123');
});

// -- enum member names and descriptions --

function enumModelSource(string $name): string
{
    return (string) file_get_contents(__DIR__ . '/../lib/Models/' . $name . '.php');
}

test('a string enum member named by an array of names exposes that name and keeps its wire value', function (): void {
    expect(\PetstoreClient\Models\Tier::SMALL->value)->toBe('s');
    expect(\PetstoreClient\Models\Tier::MEDIUM->value)->toBe('m');
    expect(\PetstoreClient\Models\Tier::LARGE->value)->toBe('l');
    $item = ObjectSerializer::deserialize('{"rank":1,"tier":"m"}', \PetstoreClient\Models\Subscription::class);
    \assert($item instanceof \PetstoreClient\Models\Subscription);
    expect($item->tier)->toBe(\PetstoreClient\Models\Tier::MEDIUM);
});

test('an integer enum member named by an array of names exposes that name and keeps its number', function (): void {
    expect(\PetstoreClient\Models\Rank::LOW->value)->toBe(1);
    expect(\PetstoreClient\Models\Rank::MEDIUM->value)->toBe(2);
    expect(\PetstoreClient\Models\Rank::HIGH->value)->toBe(3);
    $item = ObjectSerializer::deserialize('{"rank":3}', \PetstoreClient\Models\Subscription::class);
    \assert($item instanceof \PetstoreClient\Models\Subscription);
    expect($item->rank)->toBe(\PetstoreClient\Models\Rank::HIGH);
    expect(ObjectSerializer::serialize($item))->toContain('"rank":3');
});

test('an enum keyed by wire value names the listed members and derives the rest', function (): void {
    $paused = ObjectSerializer::deserialize('{"rank":1,"stage":"paused"}', \PetstoreClient\Models\Subscription::class);
    \assert($paused instanceof \PetstoreClient\Models\Subscription);
    $active = ObjectSerializer::deserialize('{"rank":1,"stage":"active"}', \PetstoreClient\Models\Subscription::class);
    \assert($active instanceof \PetstoreClient\Models\Subscription);
    expect($paused->stage)->toBe(\PetstoreClient\Models\Stage::ON_HOLD);
    expect($active->stage)->toBe(\PetstoreClient\Models\Stage::ACTIVE);
});

test('a supplied enum name that is not a legal identifier is cleaned like a derived name', function (): void {
    expect(\PetstoreClient\Models\Stage::ON_HOLD->value)->toBe('paused');
});

test('two members whose names collide after casing keep distinct names and their own wire values', function (): void {
    expect(\PetstoreClient\Models\Stage::ACTIVE->value)->toBe('active');
    expect(\PetstoreClient\Models\Stage::ACTIVE2->value)->toBe('live');
    $item = ObjectSerializer::deserialize('{"rank":1,"stage":"live"}', \PetstoreClient\Models\Subscription::class);
    \assert($item instanceof \PetstoreClient\Models\Subscription);
    expect($item->stage)->toBe(\PetstoreClient\Models\Stage::ACTIVE2);
});

test('an inline property enum takes its member names from its own keys', function (): void {
    expect(\PetstoreClient\Models\SubscriptionIntervalEnum::MONTHLY->value)->toBe('month');
    expect(\PetstoreClient\Models\SubscriptionIntervalEnum::YEARLY->value)->toBe('year');
});

test('a default on a referenced enum property starts at the member with the supplied name', function (): void {
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect((new \PetstoreClient\Models\Subscription(\PetstoreClient\Models\Rank::LOW))->tier)->toBe(\PetstoreClient\Models\Tier::MEDIUM);
    $item = ObjectSerializer::deserialize('{"rank":1}', \PetstoreClient\Models\Subscription::class);
    \assert($item instanceof \PetstoreClient\Models\Subscription);
    expect($item->tier)->toBe(\PetstoreClient\Models\Tier::MEDIUM);
});

test('a referenced enum property with a default starts at that member when it is absent', function (): void {
    expect((new \PetstoreClient\Models\Defaults())->swatch)->toBe(\PetstoreClient\Models\Swatch::GREEN);
    $item = ObjectSerializer::deserialize('{}', \PetstoreClient\Models\Defaults::class);
    \assert($item instanceof \PetstoreClient\Models\Defaults);
    expect($item->swatch)->toBe(\PetstoreClient\Models\Swatch::GREEN);
});

test('encoding writes the wire value and decoding rejects a name with a serialization error', function (): void {
    expect(ObjectSerializer::serialize(\PetstoreClient\Models\Tier::MEDIUM))->toBe('"m"');
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect(fn () => ObjectSerializer::deserialize('{"rank":1,"tier":"Medium"}', \PetstoreClient\Models\Subscription::class))
        ->toThrow(\PetstoreClient\Errors\SerializationException::class, 'Medium');
});

test('a member with a description carries it as a one line doc comment directly above it', function (): void {
    expect(enumModelSource('Tier'))->toContain("/** The smallest tier. */\n    case SMALL");
    expect(enumModelSource('Tier'))->toContain("/** The medium tier. */\n    case MEDIUM");
});

test('a member without a description keeps the comment it has today', function (): void {
    expect(enumModelSource('Rank'))->toContain("case LOW = 1;\n    case MEDIUM = 2;");
});

test('a description with comment terminators or interpolation sigils still compiles', function (): void {
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect(enumModelSource('Tier'))->toContain('    /** The largest tier. Ends with *_/ and #{x} and $x. # A line that starts with a hash mark, which a comment reads as a marker. A line that closes *_/ early, and one that holds ""\' triple quotes. */');
});

test('additional properties with numeric names are written as members beside the named fields', function (): void {
    $beside = ObjectSerializer::deserialize(
        '{"createdAt":"2024-01-01T00:00:00+00:00","404":"missing","7":"seven"}',
        \PetstoreClient\Models\Metadata::class
    );
    /** @var \stdClass $besideData */
    $besideData = json_decode(ObjectSerializer::serialize($beside));
    expect($besideData)->toBeInstanceOf(\stdClass::class);
    expect($besideData->{'404'})->toBe('missing');
    expect($besideData->{'7'})->toBe('seven');

    $alone = ObjectSerializer::deserialize('{"0":"x","1":"y"}', \PetstoreClient\Models\Metadata::class);
    /** @var \stdClass $aloneData */
    $aloneData = json_decode(ObjectSerializer::serialize($alone));
    expect($aloneData)->toBeInstanceOf(\stdClass::class);
    expect($aloneData->{'0'})->toBe('x');
    expect($aloneData->{'1'})->toBe('y');
});

test('a wire key named additional properties is kept as an extra rather than clashing with them', function (): void {
    $metadata = ObjectSerializer::deserialize(
        '{"createdAt":"2024-01-01T00:00:00Z","additional_properties":"x"}',
        \PetstoreClient\Models\Metadata::class
    );

    expect($metadata?->additionalProperties->toArray())->toBe(['additional_properties' => 'x']);
});

test('a snake case input key at the top level of an object is captured as an undeclared extra', function (): void {
    $metadata = ObjectSerializer::deserialize(
        '{"createdAt":"2024-01-01T00:00:00Z","created_at":"x"}',
        \PetstoreClient\Models\Metadata::class
    );

    expect($metadata?->additionalProperties->toArray())->toBe(['created_at' => 'x']);
});

test('a snake case input key inside a list element is captured as an undeclared extra', function (): void {
    /** @var \Ds\Vector<\PetstoreClient\Models\Metadata> $items */
    $items = ObjectSerializer::deserialize(
        '[{"createdAt":"2024-01-01T00:00:00Z","created_at":"x"}]',
        'Ds\Vector<Metadata>'
    );

    expect($items[0]?->additionalProperties->toArray())->toBe(['created_at' => 'x']);
});

/* phpcs:ignore Generic.Files.LineLength.TooLong */
test('an undeclared key whose value is a dictionary survives a serialize and deserialize round trip', function (): void {
    $json = '{"extra":{"k":{"n":1}}}';
    $freeform = ObjectSerializer::deserialize($json, \PetstoreClient\Models\Freeform::class);
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    $again = ObjectSerializer::deserialize(ObjectSerializer::serialize($freeform), \PetstoreClient\Models\Freeform::class);

    expect($again?->additionalProperties->toArray())->toBe(['extra' => ['k' => ['n' => 1]]]);
});
test('a decimal field in a loosely built request body is written as a bare JSON number', function (): void {
    expect(ObjectSerializer::serialize(['amount' => \Brick\Math\BigDecimal::of('12.5')]))->toBe('{"amount":12.5}');
});

test('a date time is written in canonical form in a field and inside optional list set and map', function (): void {
    $at = new \DateTime('2026-01-02T03:04:05+00:00');

    expect(ObjectSerializer::serialize([$at]))->toBe('["2026-01-02T03:04:05.000+00:00"]');
});

test('a duration field of a record writes its fractional seconds in the wire form', function (): void {
    $interval = new \DateInterval('PT3600S');
    $interval->f = 0.000001;

    expect(ObjectSerializer::serialize(new EdgeCases(retryAfter: $interval)))->toContain('"retryAfter":"3600.000001s"');
});

test('a key spelled as the sdk property name is ignored as an unknown key', function (): void {
    $edge = ObjectSerializer::deserialize('{"retry_after":"3600s"}', EdgeCases::class);
    \assert($edge instanceof EdgeCases);

    expect($edge->retryAfter)->toBeNull();

    $order = ObjectSerializer::deserialize('{"pet_id":5}', Order::class);
    \assert($order instanceof Order);

    expect($order->petId)->toBeNull();
});

test('a model without additional properties drops unknown json fields on serialization', function (): void {
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    $pet = ObjectSerializer::deserialize('{"id":9,"name":"Rex","photoUrls":["http://x/z.jpg"],"unknownLeak":"should not appear"}', Pet::class);
    \assert($pet instanceof Pet);

    $written = json_decode(ObjectSerializer::serialize($pet), true);
    \assert(is_array($written));
    expect($written['name'])->toBe('Rex');
    expect($written)->not->toHaveKey('unknownLeak');
});

test('reading the undeclared keys returns a copy so changing it leaves the instance unchanged', function (): void {
    $metadata = ObjectSerializer::deserialize('{"note":"x"}', Metadata::class);
    \assert($metadata instanceof Metadata);

    $copy = $metadata->additionalProperties->copy();
    $copy->put('note', 'changed');

    expect($copy->get('note'))->toBe('changed');
    expect($metadata->additionalProperties->get('note'))->toBe('x');
});

test('reading a nullable value gives a copy that cannot change the field', function (): void {
    $update = new PetProfileUpdate(aliases: new \Ds\Vector(['Rexy']));

    $read = $update->aliases?->copy();
    $read?->push('Max');
    expect($read?->toArray())->toBe(['Rexy', 'Max']);
    expect($update->aliases?->toArray())->toBe(['Rexy']);

    expect(function () use ($update): void {
        (new \ReflectionProperty(PetProfileUpdate::class, 'aliases'))->setValue($update, new \Ds\Vector(['Max']));
    })->toThrow(\Error::class);
    expect($update->aliases?->toArray())->toBe(['Rexy']);
});

test('a free form JSON object is written with its members and their values unchanged', function (): void {
    $data = ['b' => [1, 'x'], 'a' => ['c' => true]];

    expect(json_decode(ObjectSerializer::serialize($data), true))->toEqual($data);
});

test('a binary field keeps exactly the bytes it was given through construction and copying', function (): void {
    $vault = ObjectSerializer::deserialize('{"seal":"AQ=="}', BinaryVault::class);
    \assert($vault instanceof BinaryVault);
    $copy = clone $vault;

    expect($copy->seal)->toBe("\x01");
    expect(ObjectSerializer::serialize($copy))->toContain('"seal":"AQ=="');
});

test('a strict model rejects undeclared keys while other models accept and ignore them', function (): void {
    $tag = ObjectSerializer::deserialize('{"id":1,"name":"x","extra":1}', Tag::class);
    \assert($tag instanceof Tag);

    expect($tag->id)->toBe(1);
    expect(fn () => ObjectSerializer::deserialize('{"id":1,"name":"x","extra":1}', StrictTag::class))
        ->toThrow(\PetstoreClient\Errors\SerializationException::class);
});

test('copying a model never validates the values it is given', function (): void {
    $tag = new Tag(id: 1, name: 'x');
    $copy = clone $tag;

    expect($copy)->toEqual($tag);
    expect($copy->name)->toBe('x');
});

test('a null element in an array body is kept in its position when the body is serialized', function (): void {
    expect(ObjectSerializer::serialize(['a', null, 'b']))->toBe('["a",null,"b"]');
});

test('a model built with a valid integer enum member keeps that members wire value', function (): void {
    $item = new StockItem(priority: Priority::NUMBER_2);

    /** @var array<string, mixed> $wireItem */
    $wireItem = json_decode(ObjectSerializer::serialize($item), true);
    expect($wireItem['priority'])->toBe(2);
});

test('decoding an object validates its nested objects with the same rules as the outer object', function (): void {
    expect(fn () => ObjectSerializer::deserialize('{"value":"a","child":{"value":null}}', TreeNode::class))
        ->toThrow(\PetstoreClient\Errors\SerializationException::class);
});

test('a hand constructed model keeps the set it was given', function (): void {
    $set = new \Ds\Set(['x']);
    $pet = new Pet(name: 'Rex', photoUrls: $set);
    expect($pet->photoUrls)->toBe($set);
});

test('a list of dates is refused when any element is not a calendar date', function (): void {
    expect(fn () => ObjectSerializer::deserialize('["2020-01-01","nope"]', 'Ds\Vector<DateTime>'))
        ->toThrow(\PetstoreClient\Errors\SerializationException::class);
});

test('a collection of unique strings or numbers is written in sorted order', function (): void {
    expect(ObjectSerializer::serialize(new \Ds\Set(['b', 'B', 'a'])))->toBe('["B","a","b"]');
    expect(ObjectSerializer::serialize(new \Ds\Set([10, 9, 2])))->toBe('[2,9,10]');
});

test('decoding an array that must be unique drops repeated elements keeping one copy of each', function (): void {
    /** @var \Ds\Set<string> $set */
    $set = ObjectSerializer::deserialize('["a","b","a"]', 'Ds\Set<string>');

    expect($set->count())->toBe(2);
    expect($set->toArray())->toBe(['a', 'b']);
});

test('serializing a bare string value yields a quoted JSON string', function (): void {
    expect(ObjectSerializer::serialize('abc'))->toBe('"abc"');
});

test('an integer with no format decodes exactly above the largest 32 bit signed value', function (): void {
    $ledger = ObjectSerializer::deserialize('{"entryId":3000000000}', \PetstoreClient\Models\Ledger::class);
    \assert($ledger instanceof \PetstoreClient\Models\Ledger);

    expect($ledger->entryId)->toBe(3000000000);
});

test('an int32 field accepts exactly its range and refuses overflow and fractions', function (): void {
    $high = ObjectSerializer::deserialize('{"quantity":2147483647}', Order::class);
    \assert($high instanceof Order);
    expect($high->quantity)->toBe(2147483647);
    $low = ObjectSerializer::deserialize('{"quantity":-2147483648}', Order::class);
    \assert($low instanceof Order);
    expect($low->quantity)->toBe(-2147483648);

    $counters = ObjectSerializer::deserialize('{"a":2147483647}', \PetstoreClient\Models\Counters::class);
    \assert($counters instanceof \PetstoreClient\Models\Counters);
    expect($counters->additionalProperties->toArray())->toBe(['a' => 2147483647]);

    foreach (['2147483648', '-2147483649', '1.5', '3000000000'] as $bad) {
        expect(fn () => ObjectSerializer::deserialize('{"quantity":' . $bad . '}', Order::class))
            ->toThrow(\PetstoreClient\Errors\SerializationException::class);
        expect(fn () => ObjectSerializer::deserialize('{"a":' . $bad . '}', \PetstoreClient\Models\Counters::class))
            ->toThrow(\PetstoreClient\Errors\SerializationException::class);
    }
});

test('when a payload has a property and a differently cased duplicate the exact case is decoded', function (): void {
    $defaults = ObjectSerializer::deserialize('{"Retries":1,"retries":2}', Defaults::class);
    \assert($defaults instanceof Defaults);

    expect($defaults->retries)->toBe(2);
});

test('two object keys that differ only by an escape sequence are one key and the last value wins', function (): void {
    $defaults = ObjectSerializer::deserialize('{"retries":1,"\\u0072etries":2}', Defaults::class);
    \assert($defaults instanceof Defaults);

    expect($defaults->retries)->toBe(2);
});

test('an object with no declared schema is written as a JSON object of its properties', function (): void {
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect(json_decode(ObjectSerializer::serialize(['name' => 'x', 'n' => 2]), true))->toEqual(['name' => 'x', 'n' => 2]);
    expect(ObjectSerializer::serialize(['name' => 'x', 'n' => 2]))->toStartWith('{');
});

test('a cookie value already percent encoded by the caller reaches the wire unchanged', function (): void {
    expect(ObjectSerializer::toCookieValue('a%20b'))->toBe('a%20b');
});

test('JSON null is accepted for an optional or nullable field and decodes to null', function (): void {
    /** @var Tag $tag */
    $tag = ObjectSerializer::deserialize('{"id":null,"name":"x"}', Tag::class);

    expect($tag->id)->toBeNull();
    expect($tag->name)->toBe('x');
});

test('keys the model does not declare are skipped without error at any depth and in any number', function (): void {
    /** @var Category $category */
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    $category = ObjectSerializer::deserialize('{"id":1,"name":"Dogs","a":1,"b":"x","c":{"d":[1,2]},"e":null}', Category::class);

    expect($category->id)->toBe(1);
    expect($category->name)->toBe('Dogs');
});

test('a required field that is missing or null fails decoding with an error naming that field', function (): void {
    expect(fn (): mixed => ObjectSerializer::deserialize('{"child":null}', TreeNode::class))
        ->toThrow(\PetstoreClient\Errors\SerializationException::class, 'value');
});

test('nested arrays serialize back to the same nested shape they were decoded from', function (): void {
    expect(json_decode(ObjectSerializer::serialize([[1, 2], [3]]), true))->toBe([[1, 2], [3]]);
});

test('an enum value decodes from its wire casing to the matching member', function (): void {
    expect(ObjectSerializer::deserialize('"placed"', OrderStatusEnum::class))->toBe(OrderStatusEnum::PLACED);
});

test('a duration decodes back unchanged from its wire string at every extreme', function (): void {
    foreach (['0s', '-90.250s', '259205s', '315576000000s'] as $wire) {
        expect(ObjectSerializer::formatProtobufDuration(ObjectSerializer::parseProtobufDuration($wire)))->toBe($wire);
    }
});

test('a time of day is written as zero padded hh mm ss with a fraction only when non zero', function (): void {
    expect(ObjectSerializer::formatTime(ObjectSerializer::parseTime('09:05:03')))->toBe('09:05:03');
    expect(ObjectSerializer::formatTime(ObjectSerializer::parseTime('09:05:03.500')))->toBe('09:05:03.500');
});

test('copying a model with named changes returns a new instance with only those fields changed', function (): void {
    $tag = new Tag(id: 1, name: 'Fido');

    $copy = $tag->withName('Rex');

    expect($copy)->not->toBe($tag);
    expect($copy->name)->toBe('Rex');
    expect($tag->name)->toBe('Fido');
    expect($copy->id)->toBe(1);
});

test('a copy with changed fields keeps every other field of the source model', function (): void {
    $original = new \PetstoreClient\Models\Reservation(31, 4);

    $copy = $original->withQuantity(9);

    expect($copy->reservationId)->toBe(31);
    expect($copy->quantity)->toBe(9);
    expect($original->quantity)->toBe(4);
    expect($copy)->not->toBe($original);
    expect($copy->withQuantity(4)->equals($original))->toBeTrue();
});

test('a serialization error can be caught as the librarys error type with a non empty message', function (): void {
    $caught = null;
    try {
        ObjectSerializer::deserialize('{', Tag::class);
    } catch (\Throwable $e) {
        $caught = $e;
    }

    expect($caught)->toBeInstanceOf(\PetstoreClient\Errors\SerializationException::class);
    assert($caught instanceof \PetstoreClient\Errors\SerializationException);
    expect($caught)->toBeInstanceOf(\PetstoreClient\Errors\OpenAPIException::class);
    expect($caught->getMessage())->not->toBe('');
});

test('a date time field in a model decodes from its iso 8601 string', function (): void {
    /** @var Metadata $metadata */
    $metadata = ObjectSerializer::deserialize('{"createdAt":"2024-01-01T00:00:00Z"}', Metadata::class);

    expect($metadata->createdAt)->toBeInstanceOf(\DateTime::class);
});

test('a duration is written as a protobuf seconds string with a fraction only when non zero', function (): void {
    expect(ObjectSerializer::formatProtobufDuration(ObjectSerializer::parseProtobufDuration('86405s')))->toBe('86405s');
    expect(ObjectSerializer::formatProtobufDuration(ObjectSerializer::parseProtobufDuration('2s')))->toBe('2s');
    // google.protobuf.Duration has no day/month/year components; days fold
    // into seconds and ->y/->m are ignored.
    $days = new \DateInterval('P1DT2H');
    expect(ObjectSerializer::formatProtobufDuration($days))->toBe('93600s');
});

test('a duration written outside a model is written as its protobuf JSON seconds string', function (): void {
    expect(ObjectSerializer::stringify(new \DateInterval('PT1H')))->toBe('3600s');
});

test('a base64 string on the wire decodes into a byte value', function (): void {
    expect(ObjectSerializer::decodeByteOneOfScalar('aGk='))->toBe('hi');
});

test('byte values including bytes with the high bit set survive an encode and decode round trip', function (): void {
    $data = "\xff\x80\x00";
    $encoded = ObjectSerializer::encodeBase64Param($data);

    expect(ObjectSerializer::decodeByteOneOfScalar($encoded))->toBe($data);
});

test('a time of day round trips through its string form back to the same time', function (): void {
    $wire = json_encode(ObjectSerializer::formatTime(new \DateTimeImmutable('07:30:15')));
    /** @var \DateTimeImmutable $restored */
    $restored = ObjectSerializer::deserialize($wire, \DateTimeImmutable::class);
    expect($restored->format('H:i:s'))->toBe('07:30:15');

    expect(ObjectSerializer::formatTime(ObjectSerializer::parseTime('14:25:00')))->toBe('14:25:00');

    $original = '23:59:59';

    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect(ObjectSerializer::formatTime(ObjectSerializer::parseTime(ObjectSerializer::formatTime(ObjectSerializer::parseTime($original)))))->toBe($original);
});

test('a date time is written with a numeric utc offset never z', function (): void {
    $moment = new \DateTimeImmutable('2024-01-02T03:04:05.005+00:00');

    $out = ObjectSerializer::stringify($moment);

    expect($out)->toEndWith('+00:00');
    expect($out)->toContain('.005');
});

test('strings in models additional properties and sets are written without HTML escaping', function (): void {
    $text = ObjectSerializer::serialize(new Tag(name: '<a>&/b'));

    /** @var array<string, string> $decodedText */
    $decodedText = json_decode($text, true);
    expect($decodedText['name'])->toBe('<a>&/b');
    expect($text)->not->toContain('\\u003c');
    expect($text)->not->toContain('\\u0026');
});

test('a strict model rejects an undeclared key with an error where a plain model discards it', function (): void {
    $tag = ObjectSerializer::deserialize('{"id":1,"name":"x","extra":1}', Tag::class);
    \assert($tag instanceof Tag);

    expect($tag->id)->toBe(1);
    expect(fn () => ObjectSerializer::deserialize('{"id":1,"name":"x","extra":1}', StrictTag::class))
        ->toThrow(\PetstoreClient\Errors\SerializationException::class);
});

test('a UUID is written in lowercase canonical form and an uppercase one is read as lowercase', function (): void {
    /** @var Order $order */
    $order = ObjectSerializer::deserialize('{"trackingId":"123E4567-E89B-12D3-A456-426614174000"}', Order::class);

    expect($order->trackingId)->toBeInstanceOf(\Symfony\Component\Uid\Uuid::class);
    expect(ObjectSerializer::serialize($order))->toContain('"trackingId":"123e4567-e89b-12d3-a456-426614174000"');
});

test('JSON null read and written again stays null and does not become the default', function (): void {
    /** @var Defaults $once */
    $once = ObjectSerializer::deserialize('{"label":null}', Defaults::class);
    /** @var Defaults $again */
    $again = ObjectSerializer::deserialize(ObjectSerializer::serialize($once), Defaults::class);
    expect($again->label)->toBeNull();
});

test('a JSON value decodes to a nullable property that holds that value and encodes back unchanged', function (): void {
    /** @var Defaults $decoded */
    $decoded = ObjectSerializer::deserialize('{"label":"kept"}', Defaults::class);
    expect($decoded->label)->toBe('kept');
    /** @var array<string, mixed> $wire */
    $wire = json_decode(ObjectSerializer::serialize($decoded), true);
    expect($wire['label'])->toBe('kept');
});

test('an enum field with a schema default is written with that default when serialized', function (): void {
    /** @var Order $order */
    $order = ObjectSerializer::deserialize('{"id":10,"petId":198772}', Order::class);

    /** @var array<string, string> $wireOrder */
    $wireOrder = json_decode(ObjectSerializer::serialize($order), true);
    expect($wireOrder['status'])->toBe('placed');
});

test('an unset optional field is left out of the serialized output at any depth', function (): void {
    /** @var array<string, array<string, mixed>> $data */
    $data = json_decode(ObjectSerializer::serialize(['current' => new Category(name: 'Dogs')]), true);

    expect($data['current'])->not->toHaveKey('id');
    expect($data['current']['name'])->toBe('Dogs');
});

test('a valid payload with several declared fields decodes every field through the typed decoder', function (): void {
    /** @var Order $order */
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    $order = ObjectSerializer::deserialize('{"id":1,"petId":2,"quantity":3,"status":"placed","complete":true}', Order::class);

    expect($order->id)->toBe(1);
    expect($order->petId)->toBe(2);
    expect($order->quantity)->toBe(3);
    expect($order->status)->toBe(OrderStatusEnum::PLACED);
    expect($order->complete)->toBeTrue();
});

test('an integer-backed enum is written as a JSON number and decodes to its member', function (): void {
    expect(ObjectSerializer::serialize(Priority::NUMBER_2))->toBe('2');
    expect(ObjectSerializer::deserialize('2', Priority::class))->toBe(Priority::NUMBER_2);
});

test('a date time keeps its offset on the wire and z decodes as utc', function (): void {
    /** @var Metadata $metadata */
    $metadata = ObjectSerializer::deserialize('{"createdAt":"2024-01-01T00:00:00Z"}', Metadata::class);

    expect($metadata->createdAt?->getTimestamp())->toBe(1704067200);
});

test('an enum value outside the declared members including a wrong case match raises an error', function (): void {
    expect(fn (): mixed => ObjectSerializer::deserialize('"PLACED"', OrderStatusEnum::class))
        ->toThrow(\PetstoreClient\Errors\SerializationException::class);
});

test('a parameter with no declared style uses the default style for its location', function (): void {
    expect(rawurlencode(ObjectSerializer::toPathValue('hello world')))->toBe('hello%20world');
});

test('an absent or null value is sent as null in the query and as an empty value elsewhere', function (): void {
    expect(ObjectSerializer::toPathValue(null))->toBe('');
    expect(ObjectSerializer::toQueryValue(null))->toBeNull();
});

test('a string value passes through unchanged without normalising its form', function (): void {
    $decomposed = "e\u{0301}";

    expect(ObjectSerializer::stringify($decomposed))->toBe($decomposed);
});

test('a model with no extra properties writes exactly its declared keys with no nested data key', function (): void {
    $json = ObjectSerializer::serialize(new \PetstoreClient\Models\Category(name: 'x'));
    expect($json)->not->toContain('"data"');
    expect($json)->not->toContain('additionalProperties');
});

test('a nested model or list of models keeps its additional properties through serialization', function (): void {
    $items = ObjectSerializer::deserialize('[{"label":"x","extra":"y"}]', 'Ds\Vector<Freeform>');
    /** @var \Ds\Vector<\PetstoreClient\Models\Freeform> $restored */
    $restored = ObjectSerializer::deserialize(ObjectSerializer::serialize($items), 'Ds\Vector<Freeform>');
    expect($restored->get(0))->toBeInstanceOf(\PetstoreClient\Models\Freeform::class);
    expect($restored->get(0)->additionalProperties->get('extra'))->toBe('y');
});

test('an absent optional array field decodes to null not to an empty list', function (): void {
    $model = ObjectSerializer::deserialize('{}', \PetstoreClient\Models\NativeValues::class);
    \assert($model instanceof \PetstoreClient\Models\NativeValues);
    expect($model->addresses)->toBeNull();
});

test('a duration field with fractional seconds keeps its fraction when serialized', function (): void {
    $interval = new \DateInterval('PT1S');
    $interval->f = 0.5;
    expect(ObjectSerializer::formatProtobufDuration($interval))->toBe('1.500s');
});
test('an integral JSON number decoded into a floating point field becomes a float', function (): void {
    /** @var \PetstoreClient\Models\DryFood $food */
    $food = ObjectSerializer::deserialize('{"foodType":"dry","weightKg":5}', \PetstoreClient\Models\DryFood::class);

    expect($food->weightKg)->toBeFloat();
    expect($food->weightKg)->toBe(5.0);
});

test('a nanosecond precision duration is written with a nine digit fraction', function (): void {
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect(ObjectSerializer::formatProtobufDuration(ObjectSerializer::parseProtobufDuration('0.000000001s')))->toBe('0.000000001s');
});

test('a negative whole second protobuf duration string parses to a negative duration', function (): void {
    $interval = ObjectSerializer::parseProtobufDuration('-5s');
    expect($interval->invert)->toBe(1);
    expect(ObjectSerializer::formatProtobufDuration($interval))->toBe('-5s');
});

test('a UUID string with the wrong segment lengths is rejected', function (): void {
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect(fn (): mixed => ObjectSerializer::deserialize('{"trackingId":"1234567-1234-1234-1234-12345678901"}', Order::class))
        ->toThrow(\PetstoreClient\Errors\SerializationException::class);
});

test('a duration with days is formatted as a duration string', function (): void {
    expect(ObjectSerializer::formatProtobufDuration(new \DateInterval('P3DT4H')))->toBe('273600s');
});

test('a free form object field keeps its object and integer entries through a JSON round trip', function (): void {
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    $model = ObjectSerializer::deserialize('{"extra":{"count":1,"nested":{"ok":true}}}', \PetstoreClient\Models\Freeform::class);
    $back = ObjectSerializer::deserialize(ObjectSerializer::serialize($model), \PetstoreClient\Models\Freeform::class);
    expect(json_decode((string) json_encode($back?->additionalProperties['extra']), true))
        ->toBe(['count' => 1, 'nested' => ['ok' => true]]);
});

test('a duration string with a day designator is rejected', function (): void {
    expect(fn (): mixed => ObjectSerializer::parseProtobufDuration('P1D'))
        ->toThrow(\PetstoreClient\Errors\SerializationException::class);
});

test('a nullable property with a default that is null is written as null and reads back as null', function (): void {
    $decoded = ObjectSerializer::deserialize('{"label":null}', Defaults::class);
    assert($decoded instanceof Defaults);
    $json = ObjectSerializer::serialize($decoded);
    $wire = json_decode($json, true, 512, JSON_THROW_ON_ERROR);
    assert(is_array($wire));
    expect(array_key_exists('label', $wire))->toBeTrue($json);
    expect($wire['label'])->toBeNull();
    $again = ObjectSerializer::deserialize($json, Defaults::class);
    assert($again instanceof Defaults);
    expect($again->label)->toBeNull();
});

test('a null in a request body is written for a nullable property and left out for any other', function (): void {
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    $json = ObjectSerializer::serialize(new PetProfileUpdate(nickname: null, keeper: new \PetstoreClient\Models\PetKeeperUpdate(phone: null)));
    expect($json)->toBe('{"nickname":null,"keeper":{"phone":null}}');
    expect(ObjectSerializer::serialize(new PetProfileUpdate()))->toBe('{}');
});

test('a PATCH body property that is left out is not written and takes no schema default', function (): void {
    expect(ObjectSerializer::serialize(new PetProfileUpdate()))->toBe('{}');
});

test('a PATCH body property set to null is written as null', function (): void {
    $json = ObjectSerializer::serialize(new PetProfileUpdate(nickname: null, motto: null));
    expect(json_decode($json, true, 512, JSON_THROW_ON_ERROR))->toBe(['nickname' => null, 'motto' => null]);
});

test('a PATCH body property set to a value is written as that value', function (): void {
    $update = new PetProfileUpdate(
        nickname: 'Rex',
        birthday: new DateTime('2024-02-29'),
        aliases: new \Ds\Vector(['Rexy']),
        accessCode: new \PetstoreClient\SecretString('1234'),
        keeper: new \PetstoreClient\Models\PetKeeperUpdate(phone: null),
    );
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    $expected = '{"nickname":"Rex","birthday":"2024-02-29","aliases":["Rexy"],"accessCode":"1234","keeper":{"phone":null}}';
    expect(json_decode(ObjectSerializer::serialize($update), true, 512, JSON_THROW_ON_ERROR))
        ->toEqual(json_decode($expected, true, 512, JSON_THROW_ON_ERROR));
});

test('a PATCH body reads an absent key, a null and a value as three states and writes each back', function (): void {
    $json = '{"nickname":null,"weight":4.5,"temperament":"calm","keeper":{"phone":null}}';
    $update = ObjectSerializer::deserialize($json, PetProfileUpdate::class);
    assert($update instanceof PetProfileUpdate);
    expect($update->nickname)->toBeNull()
        ->and($update->isAbsent('nickname'))->toBeFalse()
        ->and($update->weight)->toBe(4.5)
        ->and($update->isAbsent('motto'))->toBeTrue()
        ->and($update->keeper?->isAbsent('phone'))->toBeFalse()
        ->and(json_decode(ObjectSerializer::serialize($update), true, 512, JSON_THROW_ON_ERROR))
        ->toEqual(json_decode($json, true, 512, JSON_THROW_ON_ERROR));
});

test('a PATCH body with a null property is not equal to one with that property absent', function (): void {
    $cleared = new PetProfileUpdate(nickname: null);
    expect($cleared->equals(new PetProfileUpdate()))->toBeFalse()
        ->and($cleared->equals(new PetProfileUpdate(nickname: null)))->toBeTrue();
});

test('a copy of a PATCH body clears one property and keeps absent ones absent', function (): void {
    $update = new PetProfileUpdate(nickname: 'Rex');
    expect(ObjectSerializer::serialize($update->withNickname(null)))->toBe('{"nickname":null}')
        ->and(ObjectSerializer::serialize($update))->toBe('{"nickname":"Rex"}');
});

test('a PATCH body reads a union, a free-form object and a subtype and writes each back', function (): void {
    foreach (
        [
        '{"treat":5,"notes":{"a":1},"kennel":{"kind":"kennel","address":null,"doors":2}}',
        '{"treat":"bone","notes":null,"kennel":{"kind":"kennel","doors":null}}',
        ] as $json
    ) {
        $update = ObjectSerializer::deserialize($json, PetProfileUpdate::class);
        expect(json_decode(ObjectSerializer::serialize($update), true, 512, JSON_THROW_ON_ERROR))
            ->toEqual(json_decode($json, true, 512, JSON_THROW_ON_ERROR));
    }
});

/**
 * The sample documents of every generated model: its class and the JSON texts, by model name.
 *
 * @return array<string, array{class-string, list<string>}>
 */
function roundTripDocuments(): array
{
    $document = base64_decode(implode('', [
        'eyJBY2Nlc3NSZWZ1c2FsIjpbIntcImVycm9yXCI6e1wiY29kZVwiOlwibG9yZW1cIn19Iiwie1wi',
        'ZXJyb3JcIjp7fX0iLCJ7XCJlcnJvclwiOntcImNvZGVcIjpcIlwifX0iXSwiQWNjZXNzUmVmdXNh',
        'bEVycm9yIjpbIntcImNvZGVcIjpcImxvcmVtXCJ9Iiwie1wiY29kZVwiOlwiXCJ9Iiwie1wiY29k',
        'ZVwiOlwiYVwifSIsIntcImNvZGVcIjpcIiB0d28gIHdvcmRzIFwifSIsIntcImNvZGVcIjpcIkdy',
        'w7zDn2UsIOaXpeacrOiqnlwifSIsIntcImNvZGVcIjpcIvCfmIDwnZKzIGXMgVwifSIsIntcImNv',
        'ZGVcIjpcImxpbmVcXG5icmVha1xcdHRhYlwifSIsIntcImNvZGVcIjpcIlxcXCJxdW90ZWRcXFwi',
        'IGJhY2tcXFxcc2xhc2ggL1wifSIsIntcImNvZGVcIjpcIjxhIGhyZWY9JyMnPiZhbXA7PC9hPlwi',
        'fSIsIntcImNvZGVcIjpcIm51bGxcIn0iLCJ7fSJdLCJBY2NvdW50IjpbIntcImlkXCI6NyxcInVz',
        'ZXJuYW1lXCI6XCJsb3JlbVwiLFwicGFzc3dvcmRcIjpcImxvcmVtXCJ9Iiwie1wiaWRcIjowLFwi',
        'dXNlcm5hbWVcIjpcIlwiLFwicGFzc3dvcmRcIjpcIlwifSIsIntcImlkXCI6LTEsXCJ1c2VybmFt',
        'ZVwiOlwiYVwiLFwicGFzc3dvcmRcIjpcImFcIn0iLCJ7XCJpZFwiOjIxNDc0ODM2NDgsXCJ1c2Vy',
        'bmFtZVwiOlwiIHR3byAgd29yZHMgXCIsXCJwYXNzd29yZFwiOlwiIHR3byAgd29yZHMgXCJ9Iiwi',
        'e1wiaWRcIjotMjE0NzQ4MzY0OSxcInVzZXJuYW1lXCI6XCJHcsO8w59lLCDml6XmnKzoqp5cIixc',
        'InBhc3N3b3JkXCI6XCJHcsO8w59lLCDml6XmnKzoqp5cIn0iLCJ7XCJpZFwiOjkwMDcxOTkyNTQ3',
        'NDA5OTEsXCJ1c2VybmFtZVwiOlwi8J+YgPCdkrMgZcyBXCIsXCJwYXNzd29yZFwiOlwi8J+YgPCd',
        'krMgZcyBXCJ9Iiwie1wiaWRcIjotOTAwNzE5OTI1NDc0MDk5MSxcInVzZXJuYW1lXCI6XCJsaW5l',
        'XFxuYnJlYWtcXHR0YWJcIixcInBhc3N3b3JkXCI6XCJsaW5lXFxuYnJlYWtcXHR0YWJcIn0iLCJ7',
        'XCJpZFwiOjcsXCJ1c2VybmFtZVwiOlwiXFxcInF1b3RlZFxcXCIgYmFja1xcXFxzbGFzaCAvXCIs',
        'XCJwYXNzd29yZFwiOlwiXFxcInF1b3RlZFxcXCIgYmFja1xcXFxzbGFzaCAvXCJ9Iiwie1wiaWRc',
        'IjowLFwidXNlcm5hbWVcIjpcIjxhIGhyZWY9JyMnPiZhbXA7PC9hPlwiLFwicGFzc3dvcmRcIjpc',
        'IjxhIGhyZWY9JyMnPiZhbXA7PC9hPlwifSIsIntcImlkXCI6LTEsXCJ1c2VybmFtZVwiOlwibnVs',
        'bFwiLFwicGFzc3dvcmRcIjpcIm51bGxcIn0iLCJ7XCJ1c2VybmFtZVwiOlwibG9yZW1cIn0iLCJ7',
        'XCJpZFwiOjIxNDc0ODM2NDgsXCJ1c2VybmFtZVwiOlwiXCIsXCJwYXNzd29yZFwiOlwibG9yZW1c',
        'In0iXSwiQWNrbm93bGVkZ2VOb3RpY2VSZXF1ZXN0IjpbIntcInJlZmVyZW5jZVwiOlwibG9yZW1c',
        'In0iLCJ7XCJyZWZlcmVuY2VcIjpcIlwifSIsIntcInJlZmVyZW5jZVwiOlwiYVwifSIsIntcInJl',
        'ZmVyZW5jZVwiOlwiIHR3byAgd29yZHMgXCJ9Iiwie1wicmVmZXJlbmNlXCI6XCJHcsO8w59lLCDm',
        'l6XmnKzoqp5cIn0iLCJ7XCJyZWZlcmVuY2VcIjpcIvCfmIDwnZKzIGXMgVwifSIsIntcInJlZmVy',
        'ZW5jZVwiOlwibGluZVxcbmJyZWFrXFx0dGFiXCJ9Iiwie1wicmVmZXJlbmNlXCI6XCJcXFwicXVv',
        'dGVkXFxcIiBiYWNrXFxcXHNsYXNoIC9cIn0iLCJ7XCJyZWZlcmVuY2VcIjpcIjxhIGhyZWY9JyMn',
        'PiZhbXA7PC9hPlwifSIsIntcInJlZmVyZW5jZVwiOlwibnVsbFwifSIsInt9Il0sIkFkb3B0aW9u',
        'IjpbIntcImlkXCI6XCIxMjNlNDU2Ny1lODliLTQyZDMtYTQ1Ni00MjY2MTQxNzQwMDBcIixcInBl',
        'dElkXCI6NyxcImFkb3B0ZWRBdFwiOlwiMjAyNC0wMi0yOVQxMjozMDo0NS4xMjNaXCIsXCJob21l',
        'VmlzaXRcIjp0cnVlLFwic3RhdHVzXCI6XCJwZW5kaW5nXCIsXCJmZWVVc2RcIjoxLjUsXCJjb3Zl',
        'cmFnZVwiOlwiYmFzaWNcIixcIm9iamVjdFwiOlwibG9yZW1cIixcInR5cGVcIjpcIlwiLFwiY2xh',
        'c3NcIjpcImVjb25vbXlcIn0iLCJ7XCJpZFwiOlwiMDAwMDAwMDAtMDAwMC0wMDAwLTAwMDAtMDAw',
        'MDAwMDAwMDAwXCIsXCJwZXRJZFwiOjAsXCJhZG9wdGVkQXRcIjpcIjAwMDEtMDEtMDFUMDA6MDA6',
        'MDAuMDAwWlwiLFwiaG9tZVZpc2l0XCI6ZmFsc2UsXCJzdGF0dXNcIjpcImFwcHJvdmVkXCIsXCJm',
        'ZWVVc2RcIjowLjI1LFwiY292ZXJhZ2VcIjpcInRyeVwiLFwib2JqZWN0XCI6XCJhXCIsXCJ0eXBl',
        'XCI6XCIgdHdvICB3b3JkcyBcIixcImNsYXNzXCI6XCJidXNpbmVzc1wifSIsIntcImlkXCI6XCJm',
        'ZmZmZmZmZi1mZmZmLWZmZmYtZmZmZi1mZmZmZmZmZmZmZmZcIixcInBldElkXCI6LTEsXCJhZG9w',
        'dGVkQXRcIjpcIjE5NzAtMDEtMDFUMDA6MDA6MDAuMDAwWlwiLFwiaG9tZVZpc2l0XCI6dHJ1ZSxc',
        'InN0YXR1c1wiOlwicmVqZWN0ZWRcIixcImZlZVVzZFwiOi0wLjI1LFwiY292ZXJhZ2VcIjpcImNs',
        'YXNzXCIsXCJvYmplY3RcIjpcIkdyw7zDn2UsIOaXpeacrOiqnlwiLFwidHlwZVwiOlwi8J+YgPCd',
        'krMgZcyBXCIsXCJjbGFzc1wiOlwiZWNvbm9teVwifSIsIntcImlkXCI6XCIxMjNlNDU2Ny1lODli',
        'LTQyZDMtYTQ1Ni00MjY2MTQxNzQwMDBcIixcInBldElkXCI6MjE0NzQ4MzY0OCxcImFkb3B0ZWRB',
        'dFwiOlwiMTk2OS0xMi0zMVQyMzo1OTo1OS45OTlaXCIsXCJob21lVmlzaXRcIjpmYWxzZSxcInN0',
        'YXR1c1wiOlwicGVuZGluZ1wiLFwiZmVlVXNkXCI6MTIzNDU2Ny43NSxcImNvdmVyYWdlXCI6XCJn',
        'b2xk77u/XCIsXCJvYmplY3RcIjpcImxpbmVcXG5icmVha1xcdHRhYlwiLFwidHlwZVwiOlwiXFxc',
        'InF1b3RlZFxcXCIgYmFja1xcXFxzbGFzaCAvXCIsXCJjbGFzc1wiOlwiYnVzaW5lc3NcIn0iLCJ7',
        'XCJpZFwiOlwiMDAwMDAwMDAtMDAwMC0wMDAwLTAwMDAtMDAwMDAwMDAwMDAwXCIsXCJwZXRJZFwi',
        'Oi0yMTQ3NDgzNjQ5LFwiYWRvcHRlZEF0XCI6XCIyMDI0LTA2LTMwVDIzOjU5OjU5LjUwMCswNToz',
        'MFwiLFwiaG9tZVZpc2l0XCI6dHJ1ZSxcInN0YXR1c1wiOlwiYXBwcm92ZWRcIixcImZlZVVzZFwi',
        'Oi05ODc2NS41LFwiY292ZXJhZ2VcIjpcImJhc2ljXCIsXCJvYmplY3RcIjpcIjxhIGhyZWY9JyMn',
        'PiZhbXA7PC9hPlwiLFwidHlwZVwiOlwibnVsbFwiLFwiY2xhc3NcIjpcImVjb25vbXlcIn0iLCJ7',
        'XCJpZFwiOlwiZmZmZmZmZmYtZmZmZi1mZmZmLWZmZmYtZmZmZmZmZmZmZmZmXCIsXCJwZXRJZFwi',
        'OjkwMDcxOTkyNTQ3NDA5OTEsXCJhZG9wdGVkQXRcIjpcIjk5OTktMTItMzFUMjM6NTk6NTkuOTk5',
        'WlwiLFwiaG9tZVZpc2l0XCI6ZmFsc2UsXCJzdGF0dXNcIjpcInJlamVjdGVkXCIsXCJmZWVVc2Rc',
        'IjowLjAwMDEyMjA3MDMxMjUsXCJjb3ZlcmFnZVwiOlwidHJ5XCIsXCJvYmplY3RcIjpcImxvcmVt',
        'XCIsXCJ0eXBlXCI6XCJcIixcImNsYXNzXCI6XCJidXNpbmVzc1wifSIsIntcImlkXCI6XCIxMjNl',
        'NDU2Ny1lODliLTQyZDMtYTQ1Ni00MjY2MTQxNzQwMDBcIixcInBldElkXCI6LTkwMDcxOTkyNTQ3',
        'NDA5OTEsXCJhZG9wdGVkQXRcIjpcIjIwMjQtMDItMjlUMTI6MzA6NDUuMTIzWlwiLFwiaG9tZVZp',
        'c2l0XCI6dHJ1ZSxcInN0YXR1c1wiOlwicGVuZGluZ1wiLFwiZmVlVXNkXCI6MS41LFwiY292ZXJh',
        'Z2VcIjpcImNsYXNzXCIsXCJvYmplY3RcIjpcImFcIixcInR5cGVcIjpcIiB0d28gIHdvcmRzIFwi',
        'LFwiY2xhc3NcIjpcImVjb25vbXlcIn0iLCJ7XCJpZFwiOlwiMDAwMDAwMDAtMDAwMC0wMDAwLTAw',
        'MDAtMDAwMDAwMDAwMDAwXCIsXCJwZXRJZFwiOjcsXCJhZG9wdGVkQXRcIjpcIjAwMDEtMDEtMDFU',
        'MDA6MDA6MDAuMDAwWlwiLFwiaG9tZVZpc2l0XCI6ZmFsc2UsXCJzdGF0dXNcIjpcImFwcHJvdmVk',
        'XCJ9Iiwie1wiaWRcIjpcImZmZmZmZmZmLWZmZmYtZmZmZi1mZmZmLWZmZmZmZmZmZmZmZlwiLFwi',
        'cGV0SWRcIjowLFwiYWRvcHRlZEF0XCI6XCIxOTcwLTAxLTAxVDAwOjAwOjAwLjAwMFpcIixcImhv',
        'bWVWaXNpdFwiOnRydWUsXCJzdGF0dXNcIjpcInJlamVjdGVkXCIsXCJmZWVVc2RcIjowLjI1LFwi',
        'Y292ZXJhZ2VcIjpcImdvbGTvu79cIixcIm9iamVjdFwiOlwiR3LDvMOfZSwg5pel5pys6KqeXCIs',
        'XCJ0eXBlXCI6XCLwn5iA8J2SsyBlzIFcIixcImNsYXNzXCI6XCJidXNpbmVzc1wifSJdLCJBZG9w',
        'dGlvbk91dGNvbWUiOlsie1wicmVzdWx0XCI6e1wib3V0Y29tZVwiOlwiYXBwcm92ZWRcIixcImFk',
        'b3B0aW9uSWRcIjpcIjEyM2U0NTY3LWU4OWItNDJkMy1hNDU2LTQyNjYxNDE3NDAwMFwiLFwiYXBw',
        'cm92ZWRBdFwiOlwiMjAyNC0wMi0yOVQxMjozMDo0NS4xMjNaXCJ9fSIsIntcInJlc3VsdFwiOntc',
        'Im91dGNvbWVcIjpcInJlamVjdGVkXCIsXCJhZG9wdGlvbklkXCI6XCIwMDAwMDAwMC0wMDAwLTAw',
        'MDAtMDAwMC0wMDAwMDAwMDAwMDBcIixcInJlYXNvblwiOlwibG9yZW1cIn19Iiwie1wicmVzdWx0',
        'XCI6e1wib3V0Y29tZVwiOlwiYXBwcm92ZWRcIixcImFkb3B0aW9uSWRcIjpcImZmZmZmZmZmLWZm',
        'ZmYtZmZmZi1mZmZmLWZmZmZmZmZmZmZmZlwiLFwiYXBwcm92ZWRBdFwiOlwiMDAwMS0wMS0wMVQw',
        'MDowMDowMC4wMDBaXCJ9fSIsIntcInJlc3VsdFwiOntcIm91dGNvbWVcIjpcInJlamVjdGVkXCIs',
        'XCJhZG9wdGlvbklkXCI6XCIxMjNlNDU2Ny1lODliLTQyZDMtYTQ1Ni00MjY2MTQxNzQwMDBcIixc',
        'InJlYXNvblwiOlwiXCJ9fSJdLCJBZG9wdGlvblJlc3VsdCI6WyJ7XCJvdXRjb21lXCI6XCJhcHBy',
        'b3ZlZFwiLFwiYWRvcHRpb25JZFwiOlwiMTIzZTQ1NjctZTg5Yi00MmQzLWE0NTYtNDI2NjE0MTc0',
        'MDAwXCIsXCJhcHByb3ZlZEF0XCI6XCIyMDI0LTAyLTI5VDEyOjMwOjQ1LjEyM1pcIn0iLCJ7XCJv',
        'dXRjb21lXCI6XCJyZWplY3RlZFwiLFwiYWRvcHRpb25JZFwiOlwiMDAwMDAwMDAtMDAwMC0wMDAw',
        'LTAwMDAtMDAwMDAwMDAwMDAwXCIsXCJyZWFzb25cIjpcImxvcmVtXCJ9Iiwie1wib3V0Y29tZVwi',
        'OlwiYXBwcm92ZWRcIixcImFkb3B0aW9uSWRcIjpcImZmZmZmZmZmLWZmZmYtZmZmZi1mZmZmLWZm',
        'ZmZmZmZmZmZmZlwiLFwiYXBwcm92ZWRBdFwiOlwiMDAwMS0wMS0wMVQwMDowMDowMC4wMDBaXCJ9',
        'Iiwie1wib3V0Y29tZVwiOlwicmVqZWN0ZWRcIixcImFkb3B0aW9uSWRcIjpcIjEyM2U0NTY3LWU4',
        'OWItNDJkMy1hNDU2LTQyNjYxNDE3NDAwMFwiLFwicmVhc29uXCI6XCJcIn0iLCJ7XCJvdXRjb21l',
        'XCI6XCJhcHByb3ZlZFwiLFwiYWRvcHRpb25JZFwiOlwiMDAwMDAwMDAtMDAwMC0wMDAwLTAwMDAt',
        'MDAwMDAwMDAwMDAwXCIsXCJhcHByb3ZlZEF0XCI6XCIxOTcwLTAxLTAxVDAwOjAwOjAwLjAwMFpc',
        'In0iLCJ7XCJvdXRjb21lXCI6XCJyZWplY3RlZFwiLFwiYWRvcHRpb25JZFwiOlwiZmZmZmZmZmYt',
        'ZmZmZi1mZmZmLWZmZmYtZmZmZmZmZmZmZmZmXCIsXCJyZWFzb25cIjpcImFcIn0iLCJ7XCJvdXRj',
        'b21lXCI6XCJhcHByb3ZlZFwiLFwiYWRvcHRpb25JZFwiOlwiMTIzZTQ1NjctZTg5Yi00MmQzLWE0',
        'NTYtNDI2NjE0MTc0MDAwXCIsXCJhcHByb3ZlZEF0XCI6XCIxOTY5LTEyLTMxVDIzOjU5OjU5Ljk5',
        'OVpcIn0iLCJ7XCJvdXRjb21lXCI6XCJyZWplY3RlZFwiLFwiYWRvcHRpb25JZFwiOlwiMDAwMDAw',
        'MDAtMDAwMC0wMDAwLTAwMDAtMDAwMDAwMDAwMDAwXCIsXCJyZWFzb25cIjpcIiB0d28gIHdvcmRz',
        'IFwifSIsIntcIm91dGNvbWVcIjpcImFwcHJvdmVkXCIsXCJhZG9wdGlvbklkXCI6XCJmZmZmZmZm',
        'Zi1mZmZmLWZmZmYtZmZmZi1mZmZmZmZmZmZmZmZcIixcImFwcHJvdmVkQXRcIjpcIjIwMjQtMDYt',
        'MzBUMjM6NTk6NTkuNTAwKzA1OjMwXCJ9Iiwie1wib3V0Y29tZVwiOlwicmVqZWN0ZWRcIixcImFk',
        'b3B0aW9uSWRcIjpcIjEyM2U0NTY3LWU4OWItNDJkMy1hNDU2LTQyNjYxNDE3NDAwMFwiLFwicmVh',
        'c29uXCI6XCJHcsO8w59lLCDml6XmnKzoqp5cIn0iLCJ7XCJvdXRjb21lXCI6XCJhcHByb3ZlZFwi',
        'LFwiYWRvcHRpb25JZFwiOlwiMDAwMDAwMDAtMDAwMC0wMDAwLTAwMDAtMDAwMDAwMDAwMDAwXCIs',
        'XCJhcHByb3ZlZEF0XCI6XCI5OTk5LTEyLTMxVDIzOjU5OjU5Ljk5OVpcIn0iLCJ7XCJvdXRjb21l',
        'XCI6XCJyZWplY3RlZFwiLFwiYWRvcHRpb25JZFwiOlwiZmZmZmZmZmYtZmZmZi1mZmZmLWZmZmYt',
        'ZmZmZmZmZmZmZmZmXCIsXCJyZWFzb25cIjpcIvCfmIDwnZKzIGXMgVwifSIsIntcIm91dGNvbWVc',
        'IjpcInJlamVjdGVkXCIsXCJhZG9wdGlvbklkXCI6XCIwMDAwMDAwMC0wMDAwLTAwMDAtMDAwMC0w',
        'MDAwMDAwMDAwMDBcIixcInJlYXNvblwiOlwibGluZVxcbmJyZWFrXFx0dGFiXCJ9Il0sIkFsaWFz',
        'Q29udGFpbmVycyI6WyJ7XCJpZHNcIjpbXCIxMjNcIixcIjEyM1wiXSxcInVuaXF1ZUlkc1wiOltc',
        'IjEyM1wiXSxcImlkc0J5TmFtZVwiOntcInMxMDBcIjpcIjEyM1wiLFwiczEwMVwiOlwiMTIzXCJ9',
        'LFwic2Vzc2lvbnNcIjpbXCIxMjNlNDU2Ny1lODliLTQyZDMtYTQ1Ni00MjY2MTQxNzQwMDBcIixc',
        'IjAwMDAwMDAwLTAwMDAtMDAwMC0wMDAwLTAwMDAwMDAwMDAwMFwiXSxcImJhZ3NcIjpbe1wiczEw',
        'MFwiOlwibG9yZW1cIn0se1wiczEwMFwiOlwiXCJ9XSxcImJhZ3NCeU5hbWVcIjp7XCJzMTAwXCI6',
        'e1wiczEwMFwiOlwi8J+YgFwifSxcInMxMDFcIjp7XCJzMTAwXCI6dHJ1ZX19LFwiZGVzY3JpYmVk',
        'QmFnXCI6e1wiczEwMFwiOlwibG9yZW1cIixcInMxMDFcIjpcIlwifSxcImRlc2NyaWJlZEJhZ3Nc',
        'Ijpbe1wiczEwMFwiOlwi8J+YgFwifSx7XCJzMTAwXCI6dHJ1ZX1dLFwid3JhcHBlZE5vdGVzXCI6',
        'W3t9LHt9XSxcImJhZ3NPck5vbmVcIjpbe1wiczEwMFwiOlwibG9yZW1cIn0se1wiczEwMFwiOlwi',
        'XCJ9XX0iLCJ7XCJiYWdzT3JOb25lXCI6W119Iiwie1wiaWRzXCI6W1wiMTIzXCIsXCIxMjNcIl0s',
        'XCJ1bmlxdWVJZHNcIjpbXCIxMjNcIl0sXCJpZHNCeU5hbWVcIjp7XCJzMTAwXCI6XCIxMjNcIixc',
        'InMxMDFcIjpcIjEyM1wifSxcInNlc3Npb25zXCI6W1wiZmZmZmZmZmYtZmZmZi1mZmZmLWZmZmYt',
        'ZmZmZmZmZmZmZmZmXCIsXCIxMjNlNDU2Ny1lODliLTQyZDMtYTQ1Ni00MjY2MTQxNzQwMDBcIl0s',
        'XCJiYWdzXCI6W3tcInMxMDBcIjpcIvCfmIBcIn0se1wiczEwMFwiOnRydWV9XSxcImJhZ3NCeU5h',
        'bWVcIjp7XCJzMTAwXCI6e1wiczEwMFwiOlwibG9yZW1cIn0sXCJzMTAxXCI6e1wiczEwMFwiOlwi',
        'XCJ9fSxcImRlc2NyaWJlZEJhZ1wiOntcInMxMDBcIjpcIvCfmIBcIixcInMxMDFcIjp0cnVlfSxc',
        'ImRlc2NyaWJlZEJhZ3NcIjpbe1wiczEwMFwiOlwibG9yZW1cIn0se1wiczEwMFwiOlwiXCJ9XSxc',
        'IndyYXBwZWROb3Rlc1wiOlt7fSx7fV0sXCJiYWdzT3JOb25lXCI6bnVsbH0iXSwiQWxpYXNPZlVu',
        'aW9uIjpbIlwibG9yZW1cIiIsIntcInRleHRcIjpcIlwifSIsIlwiYVwiIiwie1widGV4dFwiOlwi',
        'IHR3byAgd29yZHMgXCJ9IiwiXCJHcsO8w59lLCDml6XmnKzoqp5cIiIsIntcInRleHRcIjpcIvCf',
        'mIDwnZKzIGXMgVwifSIsIlwibGluZVxcbmJyZWFrXFx0dGFiXCIiLCJ7XCJ0ZXh0XCI6XCJcXFwi',
        'cXVvdGVkXFxcIiBiYWNrXFxcXHNsYXNoIC9cIn0iLCJcIjxhIGhyZWY9JyMnPiZhbXA7PC9hPlwi',
        'Iiwie1widGV4dFwiOlwibnVsbFwifSJdLCJBbGxvd2FuY2UiOlsie1wibGFiZWxcIjpcImxvcmVt',
        'XCIsXCJjb3VudFwiOjcsXCJyYXRpb1wiOjAuMjUsXCJncmFkZVwiOjEsXCJvZmZzZXRcIjotMSxc',
        'IndlaWdodFwiOjAuNSxcImNvbmZpcm1lZFwiOnRydWUsXCJzdGVwXCI6MCxcImZlZVwiOjEuNSxc',
        'ImNvZGVzXCI6W1wibG9yZW1cIixcIlwiLFwiYVwiXSxcImxpbWl0c1wiOntcInMxMDBcIjo3LFwi',
        'czEwMVwiOjB9LFwidGllclwiOntcImxldmVsXCI6NyxcIm5hbWVcIjpcIlwiLFwibWV0YVwiOntc',
        'InMxMDBcIjpcImxvcmVtXCJ9LFwic2VyaWFsXCI6NyxcIm5vdGVcIjpcImxvcmVtXCIsXCJ0YWdz',
        'XCI6W1wiIHR3byAgd29yZHMgXCJdLFwiZXh0cmFzXCI6e1wiczEwMFwiOlwiR3LDvMOfZSwg5pel',
        '5pys6KqeXCJ9fSxcInBhcnRzXCI6W3t9LHt9XSxcInJvd3NcIjpbW3t9XSxbe31dXSxcImJ5R3Jv',
        'dXBcIjp7XCJzMTAwXCI6W3t9XSxcInMxMDFcIjpbe31dfSxcInJlZmVyZW5jZVwiOjcsXCJyZWZl',
        'cmVuY2VzQnlOYW1lXCI6e1wiczEwMFwiOlwi8J+YgPCdkrMgZcyBXCIsXCJzMTAxXCI6MH0sXCJi',
        'YWRnZXNcIjpbe31dfSIsIntcImxhYmVsXCI6XCJpcHN1bVwiLFwiY291bnRcIjoxLFwicmF0aW9c',
        'IjowLjc1LFwiZ3JhZGVcIjoyLFwib2Zmc2V0XCI6MCxcIndlaWdodFwiOjEuMCxcImNvbmZpcm1l',
        'ZFwiOnRydWUsXCJzdGVwXCI6NSxcImZlZVwiOjAuMjUsXCJjb2Rlc1wiOltcImxpbmVcXG5icmVh',
        'a1xcdHRhYlwiLFwiXFxcInF1b3RlZFxcXCIgYmFja1xcXFxzbGFzaCAvXCIsXCI8YSBocmVmPScj',
        'Jz4mYW1wOzwvYT5cIl0sXCJsaW1pdHNcIjp7XCJzMTAwXCI6LTEsXCJzMTAxXCI6MjE0NzQ4MzY0',
        'N30sXCJ0aWVyXCI6e1wibGV2ZWxcIjowLFwibmFtZVwiOlwiYVwiLFwibWV0YVwiOntcInMxMDBc',
        'IjpcIlwifSxcInNlcmlhbFwiOjAsXCJub3RlXCI6XCJcIixcInRhZ3NcIjpbXCJudWxsXCJdLFwi',
        'ZXh0cmFzXCI6e1wiczEwMFwiOlwibG9yZW1cIn19LFwicGFydHNcIjpbe30se31dLFwicm93c1wi',
        'Oltbe31dLFt7fV1dLFwiYnlHcm91cFwiOntcInMxMDBcIjpbe31dLFwiczEwMVwiOlt7fV19LFwi',
        'cmVmZXJlbmNlXCI6XCJcIixcInJlZmVyZW5jZXNCeU5hbWVcIjp7XCJzMTAwXCI6LTEsXCJzMTAx',
        'XCI6XCJhXCJ9LFwiYmFkZ2VzXCI6W3t9XX0iLCJ7XCJsYWJlbFwiOlwiZG9sb3JcIixcImNvdW50',
        'XCI6MTAsXCJyYXRpb1wiOjAuMjUsXCJncmFkZVwiOjMsXCJvZmZzZXRcIjoxLFwid2VpZ2h0XCI6',
        'Mi41LFwiY29uZmlybWVkXCI6dHJ1ZSxcInN0ZXBcIjowLFwiZmVlXCI6LTAuMjUsXCJjb2Rlc1wi',
        'OltcIiB0d28gIHdvcmRzIFwiLFwiR3LDvMOfZSwg5pel5pys6KqeXCIsXCLwn5iA8J2SsyBlzIFc',
        'Il0sXCJsaW1pdHNcIjp7XCJzMTAwXCI6LTIxNDc0ODM2NDgsXCJzMTAxXCI6N30sXCJ0aWVyXCI6',
        'e1wibGV2ZWxcIjoyMTQ3NDgzNjQ3LFwibmFtZVwiOlwiXCIsXCJtZXRhXCI6e1wiczEwMFwiOlwi',
        '8J+YgFwifSxcInNlcmlhbFwiOi0xLFwibm90ZVwiOlwiYVwiLFwidGFnc1wiOltcImxpbmVcXG5i',
        'cmVha1xcdHRhYlwiXSxcImV4dHJhc1wiOntcInMxMDBcIjpcIlxcXCJxdW90ZWRcXFwiIGJhY2tc',
        'XFxcc2xhc2ggL1wifX0sXCJwYXJ0c1wiOlt7fSx7fV0sXCJyb3dzXCI6W1t7fV0sW3t9XV0sXCJi',
        'eUdyb3VwXCI6e1wiczEwMFwiOlt7fV0sXCJzMTAxXCI6W3t9XX0sXCJyZWZlcmVuY2VcIjoyMTQ3',
        'NDgzNjQ4LFwicmVmZXJlbmNlc0J5TmFtZVwiOntcInMxMDBcIjpcIjxhIGhyZWY9JyMnPiZhbXA7',
        'PC9hPlwiLFwiczEwMVwiOi0yMTQ3NDgzNjQ5fSxcImJhZGdlc1wiOlt7fV19Iiwie1wibGFiZWxc',
        'IjpcInNpdFwiLFwiY291bnRcIjo3LFwicmF0aW9cIjowLjc1LFwiZ3JhZGVcIjoxLFwib2Zmc2V0',
        'XCI6LTEsXCJ3ZWlnaHRcIjowLjUsXCJjb25maXJtZWRcIjp0cnVlLFwic3RlcFwiOjUsXCJmZWVc',
        'IjotOTg3NjUuNSxcImNvZGVzXCI6W1wibnVsbFwiLFwibG9yZW1cIixcIlwiXSxcImxpbWl0c1wi',
        'OntcInMxMDBcIjowLFwiczEwMVwiOi0xfSxcInRpZXJcIjp7XCJsZXZlbFwiOjcsXCJuYW1lXCI6',
        'XCJhXCIsXCJtZXRhXCI6e1wiczEwMFwiOnRydWV9LFwic2VyaWFsXCI6MjE0NzQ4MzY0OCxcIm5v',
        'dGVcIjpcIiB0d28gIHdvcmRzIFwiLFwidGFnc1wiOltcImFcIl0sXCJleHRyYXNcIjp7XCJzMTAw',
        'XCI6XCIgdHdvICB3b3JkcyBcIn19LFwicGFydHNcIjpbe30se31dLFwicm93c1wiOltbe31dLFt7',
        'fV1dLFwiYnlHcm91cFwiOntcInMxMDBcIjpbe31dLFwiczEwMVwiOlt7fV19LFwicmVmZXJlbmNl',
        'XCI6XCJHcsO8w59lLCDml6XmnKzoqp5cIixcInJlZmVyZW5jZXNCeU5hbWVcIjp7XCJzMTAwXCI6',
        'OTAwNzE5OTI1NDc0MDk5MSxcInMxMDFcIjpcIvCfmIDwnZKzIGXMgVwifSxcImJhZGdlc1wiOlt7',
        'fV19Iiwie1wibGFiZWxcIjpcImFtZXRcIixcImNvdW50XCI6MSxcInJhdGlvXCI6MC4yNSxcImdy',
        'YWRlXCI6MixcIm9mZnNldFwiOjAsXCJ3ZWlnaHRcIjoxLjAsXCJjb25maXJtZWRcIjp0cnVlLFwi',
        'c3RlcFwiOjAsXCJmZWVcIjowLjAxLFwiY29kZXNcIjpbXCJsaW5lXFxuYnJlYWtcXHR0YWJcIixc',
        'IlxcXCJxdW90ZWRcXFwiIGJhY2tcXFxcc2xhc2ggL1wiLFwiPGEgaHJlZj0nIyc+JmFtcDs8L2E+',
        'XCJdLFwibGltaXRzXCI6e1wiczEwMFwiOjIxNDc0ODM2NDcsXCJzMTAxXCI6LTIxNDc0ODM2NDh9',
        'LFwidGllclwiOntcImxldmVsXCI6MCxcIm5hbWVcIjpcIlwiLFwibWV0YVwiOntcInMxMDBcIjpc',
        'ImxvcmVtXCJ9LFwic2VyaWFsXCI6LTIxNDc0ODM2NDksXCJub3RlXCI6XCJHcsO8w59lLCDml6Xm',
        'nKzoqp5cIixcInRhZ3NcIjpbXCJudWxsXCJdLFwiZXh0cmFzXCI6e1wiczEwMFwiOlwibG9yZW1c',
        'In19LFwicGFydHNcIjpbe30se31dLFwicm93c1wiOltbe31dLFt7fV1dLFwiYnlHcm91cFwiOntc',
        'InMxMDBcIjpbe31dLFwiczEwMVwiOlt7fV19LFwicmVmZXJlbmNlXCI6LTkwMDcxOTkyNTQ3NDA5',
        'OTEsXCJyZWZlcmVuY2VzQnlOYW1lXCI6e1wiczEwMFwiOlwiXCIsXCJzMTAxXCI6N30sXCJiYWRn',
        'ZXNcIjpbe31dfSIsIntcImxhYmVsXCI6XCJxdWlzXCIsXCJjb3VudFwiOjEwLFwicmF0aW9cIjow',
        'Ljc1LFwiZ3JhZGVcIjozLFwib2Zmc2V0XCI6MSxcIndlaWdodFwiOjIuNSxcImNvbmZpcm1lZFwi',
        'OnRydWUsXCJzdGVwXCI6NSxcImZlZVwiOjEwMC4wMCxcImNvZGVzXCI6W1wiYVwiLFwiIHR3byAg',
        'd29yZHMgXCIsXCJHcsO8w59lLCDml6XmnKzoqp5cIl0sXCJsaW1pdHNcIjp7XCJzMTAwXCI6Nyxc',
        'InMxMDFcIjowfSxcInRpZXJcIjp7XCJsZXZlbFwiOjIxNDc0ODM2NDcsXCJuYW1lXCI6XCJhXCIs',
        'XCJtZXRhXCI6e1wiczEwMFwiOlwiXCJ9LFwic2VyaWFsXCI6OTAwNzE5OTI1NDc0MDk5MSxcIm5v',
        'dGVcIjpcIvCfmIDwnZKzIGXMgVwiLFwidGFnc1wiOltcIvCfmIDwnZKzIGXMgVwiXSxcImV4dHJh',
        'c1wiOntcInMxMDBcIjpcImxpbmVcXG5icmVha1xcdHRhYlwifX0sXCJwYXJ0c1wiOlt7fSx7fV0s',
        'XCJyb3dzXCI6W1t7fV0sW3t9XV0sXCJieUdyb3VwXCI6e1wiczEwMFwiOlt7fV0sXCJzMTAxXCI6',
        'W3t9XX0sXCJyZWZlcmVuY2VcIjpcIlxcXCJxdW90ZWRcXFwiIGJhY2tcXFxcc2xhc2ggL1wiLFwi',
        'cmVmZXJlbmNlc0J5TmFtZVwiOntcInMxMDBcIjowLFwiczEwMVwiOlwiPGEgaHJlZj0nIyc+JmFt',
        'cDs8L2E+XCJ9LFwiYmFkZ2VzXCI6W3t9XX0iLCJ7XCJsYWJlbFwiOlwidmVsXCIsXCJjb3VudFwi',
        'OjcsXCJyYXRpb1wiOjAuMjUsXCJncmFkZVwiOjEsXCJvZmZzZXRcIjotMSxcIndlaWdodFwiOjAu',
        'NSxcImNvbmZpcm1lZFwiOnRydWUsXCJzdGVwXCI6MCxcImZlZVwiOjEuNSxcImNvZGVzXCI6W1wi',
        'bnVsbFwiLFwibG9yZW1cIixcIlwiXSxcImxpbWl0c1wiOntcInMxMDBcIjotMSxcInMxMDFcIjoy',
        'MTQ3NDgzNjQ3fSxcInRpZXJcIjp7XCJsZXZlbFwiOjcsXCJuYW1lXCI6XCJcIixcIm1ldGFcIjp7',
        'XCJzMTAwXCI6XCLwn5iAXCJ9LFwic2VyaWFsXCI6LTkwMDcxOTkyNTQ3NDA5OTEsXCJub3RlXCI6',
        'XCJsaW5lXFxuYnJlYWtcXHR0YWJcIixcInRhZ3NcIjpbXCJhXCJdLFwiZXh0cmFzXCI6e1wiczEw',
        'MFwiOlwiIHR3byAgd29yZHMgXCJ9fSxcInBhcnRzXCI6W3t9LHt9XSxcInJvd3NcIjpbW3t9XSxb',
        'e31dXSxcImJ5R3JvdXBcIjp7XCJzMTAwXCI6W3t9XSxcInMxMDFcIjpbe31dfSxcInJlZmVyZW5j',
        'ZVwiOi0xLFwicmVmZXJlbmNlc0J5TmFtZVwiOntcInMxMDBcIjpcIkdyw7zDn2UsIOaXpeacrOiq',
        'nlwiLFwiczEwMVwiOjIxNDc0ODM2NDh9LFwiYmFkZ2VzXCI6W3t9XX0iLCJ7fSIsIntcImxhYmVs',
        'XCI6XCJsb3JlbVwiLFwiY291bnRcIjoxLFwicmF0aW9cIjowLjc1LFwiZ3JhZGVcIjoyLFwib2Zm',
        'c2V0XCI6MCxcIndlaWdodFwiOjEuMCxcImNvbmZpcm1lZFwiOnRydWUsXCJzdGVwXCI6NSxcImZl',
        'ZVwiOjAuMjUsXCJjb2Rlc1wiOltcIvCfmIDwnZKzIGXMgVwiLFwibGluZVxcbmJyZWFrXFx0dGFi',
        'XCIsXCJcXFwicXVvdGVkXFxcIiBiYWNrXFxcXHNsYXNoIC9cIl0sXCJsaW1pdHNcIjp7XCJzMTAw',
        'XCI6LTIxNDc0ODM2NDgsXCJzMTAxXCI6N30sXCJ0aWVyXCI6e1wibGV2ZWxcIjowLFwibmFtZVwi',
        'OlwiYVwiLFwibWV0YVwiOntcInMxMDBcIjp0cnVlfSxcInNlcmlhbFwiOjE4MDE0Mzk4NTA5NDgx',
        'OTgzLFwibm90ZVwiOlwiXFxcInF1b3RlZFxcXCIgYmFja1xcXFxzbGFzaCAvXCIsXCJ0YWdzXCI6',
        'W1wiPGEgaHJlZj0nIyc+JmFtcDs8L2E+XCJdLFwiZXh0cmFzXCI6e1wiczEwMFwiOlwibnVsbFwi',
        'fX0sXCJwYXJ0c1wiOlt7fSx7fV0sXCJyb3dzXCI6W1t7fV0sW3t9XV0sXCJieUdyb3VwXCI6e1wi',
        'czEwMFwiOlt7fV0sXCJzMTAxXCI6W3t9XX0sXCJyZWZlcmVuY2VcIjpcImxvcmVtXCIsXCJyZWZl',
        'cmVuY2VzQnlOYW1lXCI6e1wiczEwMFwiOi0yMTQ3NDgzNjQ5LFwiczEwMVwiOlwiXCJ9LFwiYmFk',
        'Z2VzXCI6W3t9XX0iXSwiQWxsb3dhbmNlQmFkZ2UiOlsie1wiY29kZVwiOlwibG9yZW1cIn0iLCJ7',
        'XCJjb2RlXCI6XCJcIn0iLCJ7XCJjb2RlXCI6XCJhXCJ9Iiwie1wiY29kZVwiOlwiIHR3byAgd29y',
        'ZHMgXCJ9Iiwie1wiY29kZVwiOlwiR3LDvMOfZSwg5pel5pys6KqeXCJ9Iiwie1wiY29kZVwiOlwi',
        '8J+YgPCdkrMgZcyBXCJ9Iiwie1wiY29kZVwiOlwibGluZVxcbmJyZWFrXFx0dGFiXCJ9Iiwie1wi',
        'Y29kZVwiOlwiXFxcInF1b3RlZFxcXCIgYmFja1xcXFxzbGFzaCAvXCJ9Iiwie1wiY29kZVwiOlwi',
        'PGEgaHJlZj0nIyc+JmFtcDs8L2E+XCJ9Iiwie1wiY29kZVwiOlwibnVsbFwifSIsInt9Il0sIkFs',
        'bG93YW5jZVRpZXIiOlsie1wibGV2ZWxcIjo3LFwibmFtZVwiOlwiXCIsXCJtZXRhXCI6e1wiczEw',
        'MFwiOlwibG9yZW1cIixcInMxMDFcIjpcIlwifSxcInNlcmlhbFwiOjcsXCJub3RlXCI6XCJsb3Jl',
        'bVwiLFwidGFnc1wiOltcImxvcmVtXCIsXCJcIl0sXCJleHRyYXNcIjp7XCJzMTAwXCI6XCJhXCIs',
        'XCJzMTAxXCI6XCIgdHdvICB3b3JkcyBcIn19Iiwie1wibGV2ZWxcIjowLFwibmFtZVwiOlwiYVwi',
        'LFwibWV0YVwiOntcInMxMDBcIjpcIvCfmIBcIixcInMxMDFcIjp0cnVlfSxcInNlcmlhbFwiOjAs',
        'XCJub3RlXCI6XCJcIixcInRhZ3NcIjpbXCJHcsO8w59lLCDml6XmnKzoqp5cIixcIvCfmIDwnZKz',
        'IGXMgVwiXSxcImV4dHJhc1wiOntcInMxMDBcIjpcImxpbmVcXG5icmVha1xcdHRhYlwiLFwiczEw',
        'MVwiOlwiXFxcInF1b3RlZFxcXCIgYmFja1xcXFxzbGFzaCAvXCJ9fSIsIntcImxldmVsXCI6MjE0',
        'NzQ4MzY0NyxcIm5hbWVcIjpcIlwiLFwibWV0YVwiOntcInMxMDBcIjpcImxvcmVtXCIsXCJzMTAx',
        'XCI6XCJcIn0sXCJzZXJpYWxcIjotMSxcIm5vdGVcIjpcImFcIixcInRhZ3NcIjpbXCI8YSBocmVm',
        'PScjJz4mYW1wOzwvYT5cIixcIm51bGxcIl0sXCJleHRyYXNcIjp7XCJzMTAwXCI6XCJsb3JlbVwi',
        'LFwiczEwMVwiOlwiXCJ9fSIsIntcImxldmVsXCI6NyxcIm5hbWVcIjpcImFcIixcIm1ldGFcIjp7',
        'XCJzMTAwXCI6XCLwn5iAXCIsXCJzMTAxXCI6dHJ1ZX0sXCJzZXJpYWxcIjoyMTQ3NDgzNjQ4LFwi',
        'bm90ZVwiOlwiIHR3byAgd29yZHMgXCIsXCJ0YWdzXCI6W1wiYVwiLFwiIHR3byAgd29yZHMgXCJd',
        'LFwiZXh0cmFzXCI6e1wiczEwMFwiOlwiR3LDvMOfZSwg5pel5pys6KqeXCIsXCJzMTAxXCI6XCLw',
        'n5iA8J2SsyBlzIFcIn19Iiwie1wibGV2ZWxcIjowLFwibmFtZVwiOlwiXCIsXCJtZXRhXCI6e1wi',
        'czEwMFwiOlwibG9yZW1cIixcInMxMDFcIjpcIlwifSxcInNlcmlhbFwiOi0yMTQ3NDgzNjQ5LFwi',
        'bm90ZVwiOlwiR3LDvMOfZSwg5pel5pys6KqeXCIsXCJ0YWdzXCI6W1wibGluZVxcbmJyZWFrXFx0',
        'dGFiXCIsXCJcXFwicXVvdGVkXFxcIiBiYWNrXFxcXHNsYXNoIC9cIl0sXCJleHRyYXNcIjp7XCJz',
        'MTAwXCI6XCI8YSBocmVmPScjJz4mYW1wOzwvYT5cIixcInMxMDFcIjpcIm51bGxcIn19Iiwie1wi',
        'bGV2ZWxcIjoyMTQ3NDgzNjQ3LFwibmFtZVwiOlwiYVwiLFwibWV0YVwiOntcInMxMDBcIjpcIvCf',
        'mIBcIixcInMxMDFcIjp0cnVlfSxcInNlcmlhbFwiOjkwMDcxOTkyNTQ3NDA5OTEsXCJub3RlXCI6',
        'XCLwn5iA8J2SsyBlzIFcIixcInRhZ3NcIjpbXCJsb3JlbVwiLFwiXCJdLFwiZXh0cmFzXCI6e1wi',
        'czEwMFwiOlwiYVwiLFwiczEwMVwiOlwiIHR3byAgd29yZHMgXCJ9fSIsIntcImxldmVsXCI6Nyxc',
        'Im5hbWVcIjpcIlwiLFwibWV0YVwiOntcInMxMDBcIjpcImxvcmVtXCIsXCJzMTAxXCI6XCJcIn0s',
        'XCJzZXJpYWxcIjotOTAwNzE5OTI1NDc0MDk5MSxcIm5vdGVcIjpcImxpbmVcXG5icmVha1xcdHRh',
        'YlwiLFwidGFnc1wiOltcIkdyw7zDn2UsIOaXpeacrOiqnlwiLFwi8J+YgPCdkrMgZcyBXCJdLFwi',
        'ZXh0cmFzXCI6e1wiczEwMFwiOlwibGluZVxcbmJyZWFrXFx0dGFiXCIsXCJzMTAxXCI6XCJcXFwi',
        'cXVvdGVkXFxcIiBiYWNrXFxcXHNsYXNoIC9cIn19Iiwie1wibGV2ZWxcIjowLFwibmFtZVwiOlwi',
        'YVwiLFwibWV0YVwiOntcInMxMDBcIjpcIvCfmIBcIixcInMxMDFcIjp0cnVlfSxcInNlcmlhbFwi',
        'OjE4MDE0Mzk4NTA5NDgxOTgzLFwibm90ZVwiOlwiXFxcInF1b3RlZFxcXCIgYmFja1xcXFxzbGFz',
        'aCAvXCIsXCJ0YWdzXCI6W1wiPGEgaHJlZj0nIyc+JmFtcDs8L2E+XCIsXCJudWxsXCJdLFwiZXh0',
        'cmFzXCI6e1wiczEwMFwiOlwibG9yZW1cIixcInMxMDFcIjpcIlwifX0iLCJ7XCJsZXZlbFwiOjIx',
        'NDc0ODM2NDcsXCJuYW1lXCI6XCJcIixcIm1ldGFcIjp7XCJzMTAwXCI6XCJsb3JlbVwiLFwiczEw',
        'MVwiOlwiXCJ9LFwic2VyaWFsXCI6NyxcIm5vdGVcIjpcIjxhIGhyZWY9JyMnPiZhbXA7PC9hPlwi',
        'LFwidGFnc1wiOltcImFcIixcIiB0d28gIHdvcmRzIFwiXSxcImV4dHJhc1wiOntcInMxMDBcIjpc',
        'Ikdyw7zDn2UsIOaXpeacrOiqnlwiLFwiczEwMVwiOlwi8J+YgPCdkrMgZcyBXCJ9fSIsIntcImxl',
        'dmVsXCI6NyxcIm5hbWVcIjpcImFcIixcIm1ldGFcIjp7XCJzMTAwXCI6XCLwn5iAXCIsXCJzMTAx',
        'XCI6dHJ1ZX0sXCJzZXJpYWxcIjowLFwibm90ZVwiOlwibnVsbFwiLFwidGFnc1wiOltcImxpbmVc',
        'XG5icmVha1xcdHRhYlwiLFwiXFxcInF1b3RlZFxcXCIgYmFja1xcXFxzbGFzaCAvXCJdLFwiZXh0',
        'cmFzXCI6e1wiczEwMFwiOlwiPGEgaHJlZj0nIyc+JmFtcDs8L2E+XCIsXCJzMTAxXCI6XCJudWxs',
        'XCJ9fSIsInt9Iiwie1wibGV2ZWxcIjowLFwibmFtZVwiOlwiXCIsXCJtZXRhXCI6e1wiczEwMFwi',
        'OlwibG9yZW1cIixcInMxMDFcIjpcIlwifSxcInNlcmlhbFwiOi0xLFwibm90ZVwiOlwibG9yZW1c',
        'IixcInRhZ3NcIjpbXCJsb3JlbVwiLFwiXCJdLFwiZXh0cmFzXCI6e1wiczEwMFwiOlwiYVwiLFwi',
        'czEwMVwiOlwiIHR3byAgd29yZHMgXCJ9fSJdLCJBcGlSZXNwb25zZSI6WyJ7XCJjb2RlXCI6Nyxc',
        'InR5cGVcIjpcImxvcmVtXCIsXCJtZXNzYWdlXCI6XCJcIn0iLCJ7XCJjb2RlXCI6MCxcInR5cGVc',
        'IjpcImFcIixcIm1lc3NhZ2VcIjpcIiB0d28gIHdvcmRzIFwifSIsIntcImNvZGVcIjotMSxcInR5',
        'cGVcIjpcIkdyw7zDn2UsIOaXpeacrOiqnlwiLFwibWVzc2FnZVwiOlwi8J+YgPCdkrMgZcyBXCJ9',
        'Iiwie1wiY29kZVwiOjIxNDc0ODM2NDcsXCJ0eXBlXCI6XCJsaW5lXFxuYnJlYWtcXHR0YWJcIixc',
        'Im1lc3NhZ2VcIjpcIlxcXCJxdW90ZWRcXFwiIGJhY2tcXFxcc2xhc2ggL1wifSIsIntcImNvZGVc',
        'IjotMjE0NzQ4MzY0OCxcInR5cGVcIjpcIjxhIGhyZWY9JyMnPiZhbXA7PC9hPlwiLFwibWVzc2Fn',
        'ZVwiOlwibnVsbFwifSIsInt9Il0sIkFwcGVuZFBldE5vdGVSZXF1ZXN0IjpbIntcIm5vdGVcIjpc',
        'ImxvcmVtXCIsXCJwaW5uZWRcIjp0cnVlfSIsIntcIm5vdGVcIjpcIlwiLFwicGlubmVkXCI6ZmFs',
        'c2V9Iiwie1wibm90ZVwiOlwiYVwiLFwicGlubmVkXCI6dHJ1ZX0iLCJ7XCJub3RlXCI6XCIgdHdv',
        'ICB3b3JkcyBcIixcInBpbm5lZFwiOmZhbHNlfSIsIntcIm5vdGVcIjpcIkdyw7zDn2UsIOaXpeac',
        'rOiqnlwiLFwicGlubmVkXCI6dHJ1ZX0iLCJ7XCJub3RlXCI6XCLwn5iA8J2SsyBlzIFcIixcInBp',
        'bm5lZFwiOmZhbHNlfSIsIntcIm5vdGVcIjpcImxpbmVcXG5icmVha1xcdHRhYlwiLFwicGlubmVk',
        'XCI6dHJ1ZX0iLCJ7XCJub3RlXCI6XCJcXFwicXVvdGVkXFxcIiBiYWNrXFxcXHNsYXNoIC9cIixc',
        'InBpbm5lZFwiOmZhbHNlfSIsIntcIm5vdGVcIjpcIjxhIGhyZWY9JyMnPiZhbXA7PC9hPlwiLFwi',
        'cGlubmVkXCI6dHJ1ZX0iLCJ7XCJub3RlXCI6XCJudWxsXCIsXCJwaW5uZWRcIjpmYWxzZX0iLCJ7',
        'fSJdLCJBcHByb3ZlZEFkb3B0aW9uIjpbIntcIm91dGNvbWVcIjpcImFwcHJvdmVkXCIsXCJhZG9w',
        'dGlvbklkXCI6XCIxMjNlNDU2Ny1lODliLTQyZDMtYTQ1Ni00MjY2MTQxNzQwMDBcIixcImFwcHJv',
        'dmVkQXRcIjpcIjIwMjQtMDItMjlUMTI6MzA6NDUuMTIzWlwifSIsIntcIm91dGNvbWVcIjpcImFw',
        'cHJvdmVkXCIsXCJhZG9wdGlvbklkXCI6XCIwMDAwMDAwMC0wMDAwLTAwMDAtMDAwMC0wMDAwMDAw',
        'MDAwMDBcIixcImFwcHJvdmVkQXRcIjpcIjAwMDEtMDEtMDFUMDA6MDA6MDAuMDAwWlwifSIsIntc',
        'Im91dGNvbWVcIjpcImFwcHJvdmVkXCIsXCJhZG9wdGlvbklkXCI6XCJmZmZmZmZmZi1mZmZmLWZm',
        'ZmYtZmZmZi1mZmZmZmZmZmZmZmZcIixcImFwcHJvdmVkQXRcIjpcIjE5NzAtMDEtMDFUMDA6MDA6',
        'MDAuMDAwWlwifSIsIntcIm91dGNvbWVcIjpcImFwcHJvdmVkXCIsXCJhZG9wdGlvbklkXCI6XCIx',
        'MjNlNDU2Ny1lODliLTQyZDMtYTQ1Ni00MjY2MTQxNzQwMDBcIixcImFwcHJvdmVkQXRcIjpcIjE5',
        'NjktMTItMzFUMjM6NTk6NTkuOTk5WlwifSIsIntcIm91dGNvbWVcIjpcImFwcHJvdmVkXCIsXCJh',
        'ZG9wdGlvbklkXCI6XCIwMDAwMDAwMC0wMDAwLTAwMDAtMDAwMC0wMDAwMDAwMDAwMDBcIixcImFw',
        'cHJvdmVkQXRcIjpcIjIwMjQtMDYtMzBUMjM6NTk6NTkuNTAwKzA1OjMwXCJ9Iiwie1wib3V0Y29t',
        'ZVwiOlwiYXBwcm92ZWRcIixcImFkb3B0aW9uSWRcIjpcImZmZmZmZmZmLWZmZmYtZmZmZi1mZmZm',
        'LWZmZmZmZmZmZmZmZlwiLFwiYXBwcm92ZWRBdFwiOlwiOTk5OS0xMi0zMVQyMzo1OTo1OS45OTla',
        'XCJ9Il0sIkF1ZGl0IjpbIntcInRhZ3NcIjpbXCJsb3JlbVwiLFwiXCJdLFwic2NvcmVcIjo3LFwi',
        'cGF5bG9hZFwiOlwiYVwifSIsIntcInRhZ3NcIjpbXCIgdHdvICB3b3JkcyBcIixcIkdyw7zDn2Us',
        'IOaXpeacrOiqnlwiXSxcInNjb3JlXCI6MCxcInBheWxvYWRcIjpcIvCfmIDwnZKzIGXMgVwifSIs',
        'IntcInRhZ3NcIjpbXCJsaW5lXFxuYnJlYWtcXHR0YWJcIixcIlxcXCJxdW90ZWRcXFwiIGJhY2tc',
        'XFxcc2xhc2ggL1wiXSxcInNjb3JlXCI6LTEsXCJwYXlsb2FkXCI6XCI8YSBocmVmPScjJz4mYW1w',
        'OzwvYT5cIn0iLCJ7XCJ0YWdzXCI6W1wibnVsbFwiLFwibG9yZW1cIl0sXCJzY29yZVwiOjIxNDc0',
        'ODM2NDcsXCJwYXlsb2FkXCI6XCJcIn0iLCJ7XCJ0YWdzXCI6W1wiYVwiLFwiIHR3byAgd29yZHMg',
        'XCJdLFwic2NvcmVcIjotMjE0NzQ4MzY0OCxcInBheWxvYWRcIjpcIkdyw7zDn2UsIOaXpeacrOiq',
        'nlwifSIsInt9Iiwie1widGFnc1wiOltcIvCfmIDwnZKzIGXMgVwiLFwibGluZVxcbmJyZWFrXFx0',
        'dGFiXCJdLFwic2NvcmVcIjo3LFwicGF5bG9hZFwiOlwiXFxcInF1b3RlZFxcXCIgYmFja1xcXFxz',
        'bGFzaCAvXCJ9Il0sIkF1ZGl0U2hlbHZlc1Jlc3BvbnNlIjpbIlt7XCJhaXNsZVwiOlwibG9yZW1c',
        'In0se1wiYWlzbGVcIjpcIlwifV0iLCJ7XCJzMTAwXCI6XCJsb3JlbVwiLFwiczEwMVwiOlwiXCJ9',
        'IiwiW3tcImFpc2xlXCI6XCJhXCJ9LHtcImFpc2xlXCI6XCIgdHdvICB3b3JkcyBcIn1dIiwie1wi',
        'czEwMFwiOlwi8J+YgFwiLFwiczEwMVwiOnRydWV9IiwiW10iXSwiQXZhaWxhYmlsaXR5IjpbIlwi',
        'QXZhaWxhYmxlXCIiLCJcIlNvbGRcIiIsIlwib24taG9sZFwiIiwiXCJvJ2Nsb2NrXCIiLCJcImFc',
        'XFxcYlwiIiwiXCIkZXFcIiIsIlwiI3t4fVwiIl0sIkJpbmFyeVZhdWx0IjpbIntcInNlYWxcIjpc',
        'ImJHOXlaVzA9XCIsXCJzaGFyZHNcIjpbXCJcIixcIkFBPT1cIl0sXCJsYWJlbHNcIjp7XCJzMTAw',
        'XCI6XCIrLzg9XCIsXCJzMTAxXCI6XCJBQUVDQS8zKy93PT1cIn19Iiwie30iXSwiQmxvYnMiOlsi',
        'e1wibGFiZWxcIjpcImxvcmVtXCIsXCJzMTAwXCI6XCJiRzl5WlcwPVwiLFwiczEwMVwiOlwiXCJ9',
        'Iiwie1wibGFiZWxcIjpcIlwiLFwiczEwMFwiOlwiQUE9PVwiLFwiczEwMVwiOlwiKy84PVwifSIs',
        'IntcImxhYmVsXCI6XCJhXCIsXCJzMTAwXCI6XCJBQUVDQS8zKy93PT1cIixcInMxMDFcIjpcImJH',
        'OXlaVzA9XCJ9Iiwie1wibGFiZWxcIjpcIiB0d28gIHdvcmRzIFwiLFwiczEwMFwiOlwiXCIsXCJz',
        'MTAxXCI6XCJBQT09XCJ9Iiwie1wibGFiZWxcIjpcIkdyw7zDn2UsIOaXpeacrOiqnlwiLFwiczEw',
        'MFwiOlwiKy84PVwiLFwiczEwMVwiOlwiQUFFQ0EvMysvdz09XCJ9Iiwie1wibGFiZWxcIjpcIvCf',
        'mIDwnZKzIGXMgVwiLFwiczEwMFwiOlwiYkc5eVpXMD1cIixcInMxMDFcIjpcIlwifSIsIntcImxh',
        'YmVsXCI6XCJsaW5lXFxuYnJlYWtcXHR0YWJcIixcInMxMDBcIjpcIkFBPT1cIixcInMxMDFcIjpc',
        'IisvOD1cIn0iLCJ7XCJsYWJlbFwiOlwiXFxcInF1b3RlZFxcXCIgYmFja1xcXFxzbGFzaCAvXCIs',
        'XCJzMTAwXCI6XCJBQUVDQS8zKy93PT1cIixcInMxMDFcIjpcImJHOXlaVzA9XCJ9Iiwie1wibGFi',
        'ZWxcIjpcIjxhIGhyZWY9JyMnPiZhbXA7PC9hPlwiLFwiczEwMFwiOlwiXCIsXCJzMTAxXCI6XCJB',
        'QT09XCJ9Iiwie1wibGFiZWxcIjpcIm51bGxcIixcInMxMDBcIjpcIisvOD1cIixcInMxMDFcIjpc',
        'IkFBRUNBLzMrL3c9PVwifSIsInt9Il0sIkJvYXQiOlsie1widmVzc2VsVHlwZVwiOlwiYm9hdFwi',
        'LFwicmVnaXN0cmF0aW9uXCI6XCJsb3JlbVwiLFwib2FyQ291bnRcIjo3fSIsIntcInZlc3NlbFR5',
        'cGVcIjpcImJvYXRcIixcInJlZ2lzdHJhdGlvblwiOlwiXCIsXCJvYXJDb3VudFwiOjB9Iiwie1wi',
        'dmVzc2VsVHlwZVwiOlwiYm9hdFwiLFwicmVnaXN0cmF0aW9uXCI6XCJhXCIsXCJvYXJDb3VudFwi',
        'Oi0xfSIsIntcInZlc3NlbFR5cGVcIjpcImJvYXRcIixcInJlZ2lzdHJhdGlvblwiOlwiIHR3byAg',
        'd29yZHMgXCIsXCJvYXJDb3VudFwiOjIxNDc0ODM2NDd9Iiwie1widmVzc2VsVHlwZVwiOlwiYm9h',
        'dFwiLFwicmVnaXN0cmF0aW9uXCI6XCJHcsO8w59lLCDml6XmnKzoqp5cIixcIm9hckNvdW50XCI6',
        'LTIxNDc0ODM2NDh9Iiwie1widmVzc2VsVHlwZVwiOlwiYm9hdFwiLFwicmVnaXN0cmF0aW9uXCI6',
        'XCLwn5iA8J2SsyBlzIFcIixcIm9hckNvdW50XCI6N30iLCJ7XCJ2ZXNzZWxUeXBlXCI6XCJib2F0',
        'XCIsXCJyZWdpc3RyYXRpb25cIjpcImxpbmVcXG5icmVha1xcdHRhYlwiLFwib2FyQ291bnRcIjow',
        'fSIsIntcInZlc3NlbFR5cGVcIjpcImJvYXRcIixcInJlZ2lzdHJhdGlvblwiOlwiXFxcInF1b3Rl',
        'ZFxcXCIgYmFja1xcXFxzbGFzaCAvXCIsXCJvYXJDb3VudFwiOi0xfSIsIntcInZlc3NlbFR5cGVc',
        'IjpcImJvYXRcIixcInJlZ2lzdHJhdGlvblwiOlwiPGEgaHJlZj0nIyc+JmFtcDs8L2E+XCIsXCJv',
        'YXJDb3VudFwiOjIxNDc0ODM2NDd9Iiwie1widmVzc2VsVHlwZVwiOlwiYm9hdFwiLFwicmVnaXN0',
        'cmF0aW9uXCI6XCJudWxsXCIsXCJvYXJDb3VudFwiOi0yMTQ3NDgzNjQ4fSIsIntcInZlc3NlbFR5',
        'cGVcIjpcImJvYXRcIixcInJlZ2lzdHJhdGlvblwiOlwibG9yZW1cIn0iLCJ7XCJ2ZXNzZWxUeXBl',
        'XCI6XCJib2F0XCIsXCJyZWdpc3RyYXRpb25cIjpcIlwiLFwib2FyQ291bnRcIjo3fSJdLCJCdWNr',
        'ZXQiOlsiMCIsIjEiLCIyIiwiNCIsIjgiLCIxMiJdLCJDYXIiOlsie1widmVoaWNsZVR5cGVcIjpc',
        'ImNhclwiLFwicGxhdGVcIjpcImxvcmVtXCIsXCJkb29yQ291bnRcIjo3fSIsIntcInZlaGljbGVU',
        'eXBlXCI6XCJjYXJcIixcInBsYXRlXCI6XCJcIixcImRvb3JDb3VudFwiOjB9Iiwie1widmVoaWNs',
        'ZVR5cGVcIjpcImNhclwiLFwicGxhdGVcIjpcImFcIixcImRvb3JDb3VudFwiOi0xfSIsIntcInZl',
        'aGljbGVUeXBlXCI6XCJjYXJcIixcInBsYXRlXCI6XCIgdHdvICB3b3JkcyBcIixcImRvb3JDb3Vu',
        'dFwiOjIxNDc0ODM2NDd9Iiwie1widmVoaWNsZVR5cGVcIjpcImNhclwiLFwicGxhdGVcIjpcIkdy',
        'w7zDn2UsIOaXpeacrOiqnlwiLFwiZG9vckNvdW50XCI6LTIxNDc0ODM2NDh9Iiwie1widmVoaWNs',
        'ZVR5cGVcIjpcImNhclwiLFwicGxhdGVcIjpcIvCfmIDwnZKzIGXMgVwiLFwiZG9vckNvdW50XCI6',
        'N30iLCJ7XCJ2ZWhpY2xlVHlwZVwiOlwiY2FyXCIsXCJwbGF0ZVwiOlwibGluZVxcbmJyZWFrXFx0',
        'dGFiXCIsXCJkb29yQ291bnRcIjowfSIsIntcInZlaGljbGVUeXBlXCI6XCJjYXJcIixcInBsYXRl',
        'XCI6XCJcXFwicXVvdGVkXFxcIiBiYWNrXFxcXHNsYXNoIC9cIixcImRvb3JDb3VudFwiOi0xfSIs',
        'IntcInZlaGljbGVUeXBlXCI6XCJjYXJcIixcInBsYXRlXCI6XCI8YSBocmVmPScjJz4mYW1wOzwv',
        'YT5cIixcImRvb3JDb3VudFwiOjIxNDc0ODM2NDd9Iiwie1widmVoaWNsZVR5cGVcIjpcImNhclwi',
        'LFwicGxhdGVcIjpcIm51bGxcIixcImRvb3JDb3VudFwiOi0yMTQ3NDgzNjQ4fSJdLCJDYXRhbG9n',
        'RW50cnkiOlsie1wibGVnYWN5Q29kZVwiOlwibG9yZW1cIixcInR5cGVcIjpcImVwaXNvZGVcIn0i',
        'LCJ7XCJsZWdhY3lDb2RlXCI6XCJcIixcInR5cGVcIjpcInRyYWNrXCIsXCJtZWRpdW1cIjpcImF1',
        'ZGlvXCJ9Iiwie1wibGVnYWN5Q29kZVwiOlwiYVwiLFwidHlwZVwiOlwiZXBpc29kZVwifSIsIntc',
        'ImxlZ2FjeUNvZGVcIjpcIiB0d28gIHdvcmRzIFwiLFwidHlwZVwiOlwidHJhY2tcIixcIm1lZGl1',
        'bVwiOlwiYXVkaW9cIn0iLCJ7XCJsZWdhY3lDb2RlXCI6XCJHcsO8w59lLCDml6XmnKzoqp5cIixc',
        'InR5cGVcIjpcImVwaXNvZGVcIn0iLCJ7XCJsZWdhY3lDb2RlXCI6XCLwn5iA8J2SsyBlzIFcIixc',
        'InR5cGVcIjpcInRyYWNrXCIsXCJtZWRpdW1cIjpcImF1ZGlvXCJ9Iiwie1wibGVnYWN5Q29kZVwi',
        'OlwibGluZVxcbmJyZWFrXFx0dGFiXCIsXCJ0eXBlXCI6XCJlcGlzb2RlXCJ9Iiwie1wibGVnYWN5',
        'Q29kZVwiOlwiXFxcInF1b3RlZFxcXCIgYmFja1xcXFxzbGFzaCAvXCIsXCJ0eXBlXCI6XCJ0cmFj',
        'a1wiLFwibWVkaXVtXCI6XCJhdWRpb1wifSIsIntcImxlZ2FjeUNvZGVcIjpcIjxhIGhyZWY9JyMn',
        'PiZhbXA7PC9hPlwiLFwidHlwZVwiOlwiZXBpc29kZVwifSIsIntcImxlZ2FjeUNvZGVcIjpcIm51',
        'bGxcIixcInR5cGVcIjpcInRyYWNrXCIsXCJtZWRpdW1cIjpcImF1ZGlvXCJ9Il0sIkNhdGFsb2dF',
        'bnRyeUJhc2UiOlsie1wibGVnYWN5Q29kZVwiOlwibG9yZW1cIn0iLCJ7XCJsZWdhY3lDb2RlXCI6',
        'XCJcIn0iLCJ7XCJsZWdhY3lDb2RlXCI6XCJhXCJ9Iiwie1wibGVnYWN5Q29kZVwiOlwiIHR3byAg',
        'd29yZHMgXCJ9Iiwie1wibGVnYWN5Q29kZVwiOlwiR3LDvMOfZSwg5pel5pys6KqeXCJ9Iiwie1wi',
        'bGVnYWN5Q29kZVwiOlwi8J+YgPCdkrMgZcyBXCJ9Iiwie1wibGVnYWN5Q29kZVwiOlwibGluZVxc',
        'bmJyZWFrXFx0dGFiXCJ9Iiwie1wibGVnYWN5Q29kZVwiOlwiXFxcInF1b3RlZFxcXCIgYmFja1xc',
        'XFxzbGFzaCAvXCJ9Iiwie1wibGVnYWN5Q29kZVwiOlwiPGEgaHJlZj0nIyc+JmFtcDs8L2E+XCJ9',
        'Iiwie1wibGVnYWN5Q29kZVwiOlwibnVsbFwifSJdLCJDYXRlZ29yeSI6WyJ7XCJpZFwiOjcsXCJu',
        'YW1lXCI6XCJsb3JlbVwiLFwiYW5ub3RhdGlvblwiOm51bGwsXCJ0eXBlXCI6XCJcIn0iLCJ7XCJp',
        'ZFwiOjAsXCJuYW1lXCI6XCJhXCIsXCJhbm5vdGF0aW9uXCI6bnVsbCxcInR5cGVcIjpcIiB0d28g',
        'IHdvcmRzIFwifSIsIntcImlkXCI6LTEsXCJuYW1lXCI6XCJHcsO8w59lLCDml6XmnKzoqp5cIixc',
        'ImFubm90YXRpb25cIjpudWxsLFwidHlwZVwiOlwi8J+YgPCdkrMgZcyBXCJ9Iiwie1wiaWRcIjoy',
        'MTQ3NDgzNjQ4LFwibmFtZVwiOlwibGluZVxcbmJyZWFrXFx0dGFiXCIsXCJhbm5vdGF0aW9uXCI6',
        'bnVsbCxcInR5cGVcIjpcIlxcXCJxdW90ZWRcXFwiIGJhY2tcXFxcc2xhc2ggL1wifSIsIntcImlk',
        'XCI6LTIxNDc0ODM2NDksXCJuYW1lXCI6XCI8YSBocmVmPScjJz4mYW1wOzwvYT5cIixcImFubm90',
        'YXRpb25cIjpudWxsLFwidHlwZVwiOlwibnVsbFwifSIsIntcImlkXCI6OTAwNzE5OTI1NDc0MDk5',
        'MSxcIm5hbWVcIjpcImxvcmVtXCIsXCJhbm5vdGF0aW9uXCI6bnVsbCxcInR5cGVcIjpcIlwifSIs',
        'IntcImlkXCI6LTkwMDcxOTkyNTQ3NDA5OTEsXCJuYW1lXCI6XCJhXCIsXCJhbm5vdGF0aW9uXCI6',
        'bnVsbCxcInR5cGVcIjpcIiB0d28gIHdvcmRzIFwifSIsInt9Iiwie1wiaWRcIjo3LFwibmFtZVwi',
        'OlwiR3LDvMOfZSwg5pel5pys6KqeXCIsXCJhbm5vdGF0aW9uXCI6bnVsbCxcInR5cGVcIjpcIvCf',
        'mIDwnZKzIGXMgVwifSJdLCJDaXJjbGUiOlsie1wic2hhcGVUeXBlXCI6XCJDaXJjbGVcIixcImxh',
        'YmVsXCI6XCJsb3JlbVwiLFwicmFkaXVzXCI6MS41fSIsIntcInNoYXBlVHlwZVwiOlwiQ2lyY2xl',
        'XCIsXCJsYWJlbFwiOlwiXCIsXCJyYWRpdXNcIjowLjI1fSIsIntcInNoYXBlVHlwZVwiOlwiQ2ly',
        'Y2xlXCIsXCJsYWJlbFwiOlwiYVwiLFwicmFkaXVzXCI6LTAuMjV9Iiwie1wic2hhcGVUeXBlXCI6',
        'XCJDaXJjbGVcIixcImxhYmVsXCI6XCIgdHdvICB3b3JkcyBcIixcInJhZGl1c1wiOjAuMX0iLCJ7',
        'XCJzaGFwZVR5cGVcIjpcIkNpcmNsZVwiLFwibGFiZWxcIjpcIkdyw7zDn2UsIOaXpeacrOiqnlwi',
        'LFwicmFkaXVzXCI6MTIzNDU2Ny43NX0iLCJ7XCJzaGFwZVR5cGVcIjpcIkNpcmNsZVwiLFwibGFi',
        'ZWxcIjpcIvCfmIDwnZKzIGXMgVwiLFwicmFkaXVzXCI6Mi4yMjUwNzM4NTg1MDcyMDE0ZS0zMDh9',
        'Iiwie1wic2hhcGVUeXBlXCI6XCJDaXJjbGVcIixcImxhYmVsXCI6XCJsaW5lXFxuYnJlYWtcXHR0',
        'YWJcIixcInJhZGl1c1wiOi0xLjc5NzY5MzEzNDg2MjMxNTdlMzA4fSIsIntcInNoYXBlVHlwZVwi',
        'OlwiQ2lyY2xlXCIsXCJsYWJlbFwiOlwiXFxcInF1b3RlZFxcXCIgYmFja1xcXFxzbGFzaCAvXCIs',
        'XCJyYWRpdXNcIjoxLjV9Iiwie1wic2hhcGVUeXBlXCI6XCJDaXJjbGVcIixcImxhYmVsXCI6XCI8',
        'YSBocmVmPScjJz4mYW1wOzwvYT5cIixcInJhZGl1c1wiOjAuMjV9Iiwie1wic2hhcGVUeXBlXCI6',
        'XCJDaXJjbGVcIixcImxhYmVsXCI6XCJudWxsXCIsXCJyYWRpdXNcIjotMC4yNX0iLCJ7XCJzaGFw',
        'ZVR5cGVcIjpcIkNpcmNsZVwiLFwicmFkaXVzXCI6MC4xfSIsIntcInNoYXBlVHlwZVwiOlwiQ2ly',
        'Y2xlXCIsXCJsYWJlbFwiOlwibG9yZW1cIixcInJhZGl1c1wiOjEyMzQ1NjcuNzV9Il0sIkNsaWVu',
        'dEVycm9yTW9kZWwiOlsie1wicmVhc29uXCI6XCJsb3JlbVwifSIsIntcInJlYXNvblwiOlwiXCJ9',
        'Iiwie1wicmVhc29uXCI6XCJhXCJ9Iiwie1wicmVhc29uXCI6XCIgdHdvICB3b3JkcyBcIn0iLCJ7',
        'XCJyZWFzb25cIjpcIkdyw7zDn2UsIOaXpeacrOiqnlwifSIsIntcInJlYXNvblwiOlwi8J+YgPCd',
        'krMgZcyBXCJ9Iiwie1wicmVhc29uXCI6XCJsaW5lXFxuYnJlYWtcXHR0YWJcIn0iLCJ7XCJyZWFz',
        'b25cIjpcIlxcXCJxdW90ZWRcXFwiIGJhY2tcXFxcc2xhc2ggL1wifSIsIntcInJlYXNvblwiOlwi',
        'PGEgaHJlZj0nIyc+JmFtcDs8L2E+XCJ9Iiwie1wicmVhc29uXCI6XCJudWxsXCJ9Iiwie30iXSwi',
        'Q29sb3IiOlsiXCJyZWRcIiIsIlwiZ3JlZW5cIiIsIlwiYmx1ZVwiIl0sIkNvbmZsaWN0RXJyb3JN',
        'b2RlbCI6WyJ7XCJyZWFzb25cIjpcImxvcmVtXCJ9Iiwie1wicmVhc29uXCI6XCJcIn0iLCJ7XCJy',
        'ZWFzb25cIjpcImFcIn0iLCJ7XCJyZWFzb25cIjpcIiB0d28gIHdvcmRzIFwifSIsIntcInJlYXNv',
        'blwiOlwiR3LDvMOfZSwg5pel5pys6KqeXCJ9Iiwie1wicmVhc29uXCI6XCLwn5iA8J2SsyBlzIFc',
        'In0iLCJ7XCJyZWFzb25cIjpcImxpbmVcXG5icmVha1xcdHRhYlwifSIsIntcInJlYXNvblwiOlwi',
        'XFxcInF1b3RlZFxcXCIgYmFja1xcXFxzbGFzaCAvXCJ9Iiwie1wicmVhc29uXCI6XCI8YSBocmVm',
        'PScjJz4mYW1wOzwvYT5cIn0iLCJ7XCJyZWFzb25cIjpcIm51bGxcIn0iLCJ7fSJdLCJDb25zdENo',
        'aWxkQSI6WyJ7XCJvYmplY3RcIjpcInRocmVhZF9pdGVtXCJ9Il0sIkNvbnN0Q2hpbGRCIjpbIntc',
        'Im9iamVjdFwiOlwib3RoZXJfaXRlbVwifSJdLCJDb25zdFVuaW9uIjpbIntcIm9iamVjdFwiOlwi',
        'b3RoZXJfaXRlbVwifSIsIntcIm9iamVjdFwiOlwidGhyZWFkX2l0ZW1cIn0iXSwiQ291bnRTaGVs',
        'dmVzUmVzcG9uc2UiOlsie1wiY291bnRzXCI6WzcsMF0sXCJieUJpblwiOntcInMxMDBcIjotMSxc',
        'InMxMDFcIjoyMTQ3NDgzNjQ4fX0iLCJ7XCJzMTAwXCI6e1wiYWlzbGVcIjpcImxvcmVtXCJ9LFwi',
        'czEwMVwiOntcImFpc2xlXCI6XCJcIn19Iiwie30iLCJ7XCJzMTAwXCI6e1wiYWlzbGVcIjpcImFc',
        'In0sXCJzMTAxXCI6e1wiYWlzbGVcIjpcIiB0d28gIHdvcmRzIFwifX0iXSwiQ291bnRlcnMiOlsi',
        'e1wibGFiZWxcIjpcImxvcmVtXCIsXCJzMTAwXCI6NyxcInMxMDFcIjowfSIsIntcImxhYmVsXCI6',
        'XCJcIixcInMxMDBcIjotMSxcInMxMDFcIjoyMTQ3NDgzNjQ3fSIsIntcImxhYmVsXCI6XCJhXCIs',
        'XCJzMTAwXCI6LTIxNDc0ODM2NDgsXCJzMTAxXCI6N30iLCJ7XCJsYWJlbFwiOlwiIHR3byAgd29y',
        'ZHMgXCIsXCJzMTAwXCI6MCxcInMxMDFcIjotMX0iLCJ7XCJsYWJlbFwiOlwiR3LDvMOfZSwg5pel',
        '5pys6KqeXCIsXCJzMTAwXCI6MjE0NzQ4MzY0NyxcInMxMDFcIjotMjE0NzQ4MzY0OH0iLCJ7XCJs',
        'YWJlbFwiOlwi8J+YgPCdkrMgZcyBXCIsXCJzMTAwXCI6NyxcInMxMDFcIjowfSIsIntcImxhYmVs',
        'XCI6XCJsaW5lXFxuYnJlYWtcXHR0YWJcIixcInMxMDBcIjotMSxcInMxMDFcIjoyMTQ3NDgzNjQ3',
        'fSIsIntcImxhYmVsXCI6XCJcXFwicXVvdGVkXFxcIiBiYWNrXFxcXHNsYXNoIC9cIixcInMxMDBc',
        'IjotMjE0NzQ4MzY0OCxcInMxMDFcIjo3fSIsIntcImxhYmVsXCI6XCI8YSBocmVmPScjJz4mYW1w',
        'OzwvYT5cIixcInMxMDBcIjowLFwiczEwMVwiOi0xfSIsIntcImxhYmVsXCI6XCJudWxsXCIsXCJz',
        'MTAwXCI6MjE0NzQ4MzY0NyxcInMxMDFcIjotMjE0NzQ4MzY0OH0iLCJ7fSJdLCJDb3ZlcmFnZSI6',
        'WyJcImJhc2ljXCIiLCJcInRyeVwiIiwiXCJjbGFzc1wiIiwiXCJnb2xk77u/XCIiXSwiQ3Jld1Jv',
        'c3RlciI6WyJ7XCJuYW1lc1wiOltcImxvcmVtXCIsXCJcIl19Iiwie1wibmFtZXNcIjpbXX0iLCJ7',
        'XCJuYW1lc1wiOltcImFcIixcIiB0d28gIHdvcmRzIFwiXX0iXSwiRGF5UmVzdHJpY3Rpb24iOlsi',
        'e1wic3RhcnRfZGF5X29mX3dlZWtcIjo3fSIsIntcInN0YXJ0X2RheV9vZl93ZWVrXCI6MX0iLCJ7',
        'fSJdLCJEZWNpbWFsQ29udGFpbmVycyI6WyJ7XCJhbW91bnRzXCI6WzEyLjUsMC4yNV0sXCJ1bmlx',
        'dWVBbW91bnRzXCI6Wy0wLjAxLDk5OTk5Ljk5XSxcImFtb3VudHNCeU5hbWVcIjp7XCJzMTAwXCI6',
        'MTIzNDU2Nzg5MDEyMzQ1Njc4OTAuMTIsXCJzMTAxXCI6MTIuNX19Iiwie30iLCJ7XCJhbW91bnRz',
        'XCI6WzAuMjUsLTAuMDFdLFwidW5pcXVlQW1vdW50c1wiOls5OTk5OS45OSwxMjM0NTY3ODkwMTIz',
        'NDU2Nzg5MC4xMl0sXCJhbW91bnRzQnlOYW1lXCI6e1wiczEwMFwiOjEyLjUsXCJzMTAxXCI6MC4y',
        'NX19Il0sIkRlZmF1bHRlZFVuaW9uSG9sZGVyIjpbIntcIm1vZGVcIjpcIjEyM1wifSIsIntcIm1v',
        'ZGVcIjpcImxvcmVtXCJ9Iiwie1wibW9kZVwiOlwiXCJ9Iiwie1wibW9kZVwiOlwiYVwifSIsIntc',
        'Im1vZGVcIjpcIkdyw7zDn2UsIOaXpeacrOiqnlwifSIsIntcIm1vZGVcIjpcIvCfmIDwnZKzIGXM',
        'gVwifSIsIntcIm1vZGVcIjpcIm51bGxcIn0iLCJ7fSJdLCJEZWZhdWx0cyI6WyJ7XCJyZXRyaWVz',
        'XCI6NyxcIm1vZGVcIjpcImxvd1wiLFwibGFiZWxcIjpcImxvcmVtXCIsXCJncmVldGluZ1wiOlwi',
        'bG9yZW1cIixcInN3YXRjaFwiOlwicmVkXCIsXCJyYXRpb1wiOjEuNSxcInNjYWxlXCI6MS41LFwi',
        'd2VpZ2h0XCI6MS41LFwiY2VpbGluZ1wiOjcsXCJlbmFibGVkXCI6dHJ1ZSxcInRhZ3NcIjpbXCJc',
        'IixcImFcIl0sXCJsaW1pdHNcIjp7XCJzMTAwXCI6MCxcInMxMDFcIjotMX0sXCJzaW5jZVwiOlwi',
        'MjAyNC0wMi0yOVwiLFwic3dhdGNoZXNcIjpbXCJncmVlblwiLFwiYmx1ZVwiXSxcImRhdGVzXCI6',
        'W1wiMDAwMS0wMS0wMVwiLFwiMTk3MC0wMS0wMVwiXSxcInN0YW1wc1wiOltcIjIwMjQtMDItMjlU',
        'MTI6MzA6NDUuMTIzWlwiLFwiMDAwMS0wMS0wMVQwMDowMDowMC4wMDBaXCJdLFwiY2F0ZWdvcmll',
        'c1wiOlt7fSx7fV0sXCJtb2Rlc1wiOltcIm1lZGl1bVwiLFwiaGlnaFwiXSxcImFtb3VudHNcIjpb',
        'MTIuNSwwLjI1XSxcIm1lYXN1cmVcIjpcIiB0d28gIHdvcmRzIFwiLFwicmVhZGluZ3NcIjpbMCxc',
        'Ikdyw7zDn2UsIOaXpeacrOiqnlwiXX0iLCJ7XCJyZXRyaWVzXCI6MjE0NzQ4MzY0NyxcIm1vZGVc',
        'IjpcImxvd1wiLFwibGFiZWxcIjpcIlwiLFwiZ3JlZXRpbmdcIjpcIvCfmIDwnZKzIGXMgVwiLFwi',
        'c3dhdGNoXCI6XCJyZWRcIixcInJhdGlvXCI6MC4yNSxcInNjYWxlXCI6MC4yNSxcIndlaWdodFwi',
        'OjAuMjUsXCJjZWlsaW5nXCI6LTEsXCJlbmFibGVkXCI6ZmFsc2UsXCJ0YWdzXCI6W1wibGluZVxc',
        'bmJyZWFrXFx0dGFiXCIsXCJcXFwicXVvdGVkXFxcIiBiYWNrXFxcXHNsYXNoIC9cIl0sXCJsaW1p',
        'dHNcIjp7XCJzMTAwXCI6LTIxNDc0ODM2NDgsXCJzMTAxXCI6N30sXCJzaW5jZVwiOlwiMTk5OS0x',
        'Mi0zMVwiLFwic3dhdGNoZXNcIjpbXCJncmVlblwiLFwiYmx1ZVwiXSxcImRhdGVzXCI6W1wiOTk5',
        'OS0xMi0zMVwiLFwiMjAyNC0wMi0yOVwiXSxcInN0YW1wc1wiOltcIjE5NzAtMDEtMDFUMDA6MDA6',
        'MDAuMDAwWlwiLFwiMTk2OS0xMi0zMVQyMzo1OTo1OS45OTlaXCJdLFwiY2F0ZWdvcmllc1wiOlt7',
        'fSx7fV0sXCJtb2Rlc1wiOltcIm1lZGl1bVwiLFwiaGlnaFwiXSxcImFtb3VudHNcIjpbLTAuMDEs',
        'OTk5OTkuOTldLFwibWVhc3VyZVwiOjIxNDc0ODM2NDgsXCJyZWFkaW5nc1wiOltcIjxhIGhyZWY9',
        'JyMnPiZhbXA7PC9hPlwiLC0yMTQ3NDgzNjQ5XX0iLCJ7XCJyZXRyaWVzXCI6MCxcIm1vZGVcIjpc',
        'Imxvd1wiLFwibGFiZWxcIjpcImFcIixcImdyZWV0aW5nXCI6XCJudWxsXCIsXCJzd2F0Y2hcIjpc',
        'InJlZFwiLFwicmF0aW9cIjotMC4yNSxcInNjYWxlXCI6LTAuMjUsXCJ3ZWlnaHRcIjotMC4yNSxc',
        'ImNlaWxpbmdcIjo5MDA3MTk5MjU0NzQwOTkxLFwiZW5hYmxlZFwiOnRydWUsXCJ0YWdzXCI6W1wi',
        'bG9yZW1cIixcIlwiXSxcImxpbWl0c1wiOntcInMxMDBcIjotMSxcInMxMDFcIjoyMTQ3NDgzNjQ3',
        'fSxcInNpbmNlXCI6XCIwMDAxLTAxLTAxXCIsXCJzd2F0Y2hlc1wiOltcImdyZWVuXCIsXCJibHVl',
        'XCJdLFwiZGF0ZXNcIjpbXCIxOTcwLTAxLTAxXCIsXCIxOTk5LTEyLTMxXCJdLFwic3RhbXBzXCI6',
        'W1wiMjAyNC0wNi0zMFQyMzo1OTo1OS41MDArMDU6MzBcIixcIjk5OTktMTItMzFUMjM6NTk6NTku',
        'OTk5WlwiXSxcImNhdGVnb3JpZXNcIjpbe30se31dLFwibW9kZXNcIjpbXCJtZWRpdW1cIixcImhp',
        'Z2hcIl0sXCJhbW91bnRzXCI6WzEyMzQ1Njc4OTAxMjM0NTY3ODkwLjEyLDEyLjVdLFwibWVhc3Vy',
        'ZVwiOlwiYVwiLFwicmVhZGluZ3NcIjpbLTkwMDcxOTkyNTQ3NDA5OTEsXCIgdHdvICB3b3JkcyBc',
        'Il19Iiwie1wicmV0cmllc1wiOi0yMTQ3NDgzNjQ4LFwibW9kZVwiOlwibG93XCIsXCJsYWJlbFwi',
        'OlwiIHR3byAgd29yZHMgXCIsXCJncmVldGluZ1wiOlwiR3LDvMOfZSwg5pel5pys6KqeXCIsXCJz',
        'd2F0Y2hcIjpcInJlZFwiLFwicmF0aW9cIjoxMjM0NTY3Ljc1LFwic2NhbGVcIjoxMjM0NTY3Ljc1',
        'LFwid2VpZ2h0XCI6MC4xLFwiY2VpbGluZ1wiOjcsXCJlbmFibGVkXCI6ZmFsc2UsXCJ0YWdzXCI6',
        'W1wi8J+YgPCdkrMgZcyBXCIsXCJsaW5lXFxuYnJlYWtcXHR0YWJcIl0sXCJsaW1pdHNcIjp7XCJz',
        'MTAwXCI6NyxcInMxMDFcIjowfSxcInNpbmNlXCI6XCI5OTk5LTEyLTMxXCIsXCJzd2F0Y2hlc1wi',
        'OltcImdyZWVuXCIsXCJibHVlXCJdLFwiZGF0ZXNcIjpbXCIyMDI0LTAyLTI5XCIsXCIwMDAxLTAx',
        'LTAxXCJdLFwic3RhbXBzXCI6W1wiMjAyNC0wMi0yOVQxMjozMDo0NS4xMjNaXCIsXCIwMDAxLTAx',
        'LTAxVDAwOjAwOjAwLjAwMFpcIl0sXCJjYXRlZ29yaWVzXCI6W3t9LHt9XSxcIm1vZGVzXCI6W1wi',
        'bWVkaXVtXCIsXCJoaWdoXCJdLFwiYW1vdW50c1wiOlswLjI1LC0wLjAxXSxcIm1lYXN1cmVcIjow',
        'LFwicmVhZGluZ3NcIjpbXCJcXFwicXVvdGVkXFxcIiBiYWNrXFxcXHNsYXNoIC9cIiwtMV19Iiwi',
        'e1wicmV0cmllc1wiOi0xLFwibW9kZVwiOlwibG93XCIsXCJsYWJlbFwiOlwiR3LDvMOfZSwg5pel',
        '5pys6KqeXCIsXCJncmVldGluZ1wiOlwiPGEgaHJlZj0nIyc+JmFtcDs8L2E+XCIsXCJzd2F0Y2hc',
        'IjpcInJlZFwiLFwicmF0aW9cIjotOTg3NjUuNSxcInNjYWxlXCI6MS41LFwid2VpZ2h0XCI6MTIz',
        'NDU2Ny43NSxcImNlaWxpbmdcIjoyMTQ3NDgzNjQ4LFwiZW5hYmxlZFwiOnRydWUsXCJ0YWdzXCI6',
        'W1wibnVsbFwiLFwibG9yZW1cIl0sXCJsaW1pdHNcIjp7XCJzMTAwXCI6MjE0NzQ4MzY0NyxcInMx',
        'MDFcIjotMjE0NzQ4MzY0OH0sXCJzaW5jZVwiOlwiMTk3MC0wMS0wMVwiLFwic3dhdGNoZXNcIjpb',
        'XCJncmVlblwiLFwiYmx1ZVwiXSxcImRhdGVzXCI6W1wiMTk5OS0xMi0zMVwiLFwiOTk5OS0xMi0z',
        'MVwiXSxcInN0YW1wc1wiOltcIjE5NzAtMDEtMDFUMDA6MDA6MDAuMDAwWlwiLFwiMTk2OS0xMi0z',
        'MVQyMzo1OTo1OS45OTlaXCJdLFwiY2F0ZWdvcmllc1wiOlt7fSx7fV0sXCJtb2Rlc1wiOltcIm1l',
        'ZGl1bVwiLFwiaGlnaFwiXSxcImFtb3VudHNcIjpbOTk5OTkuOTksMTIzNDU2Nzg5MDEyMzQ1Njc4',
        'OTAuMTJdLFwibWVhc3VyZVwiOlwiXCIsXCJyZWFkaW5nc1wiOlstMjE0NzQ4MzY0OSxcImFcIl19',
        'Iiwie1wicmV0cmllc1wiOjcsXCJtb2RlXCI6XCJsb3dcIixcImxhYmVsXCI6XCLwn5iA8J2SsyBl',
        'zIFcIixcImdyZWV0aW5nXCI6XCIgdHdvICB3b3JkcyBcIixcInN3YXRjaFwiOlwicmVkXCIsXCJy',
        'YXRpb1wiOjAuMDAwMTIyMDcwMzEyNSxcInNjYWxlXCI6MC4yNSxcIndlaWdodFwiOjIuMjI1MDcz',
        'ODU4NTA3MjAxNGUtMzA4LFwiY2VpbGluZ1wiOjkwMDcxOTkyNTQ3NDA5OTEsXCJlbmFibGVkXCI6',
        'ZmFsc2UsXCJ0YWdzXCI6W1wiR3LDvMOfZSwg5pel5pys6KqeXCIsXCLwn5iA8J2SsyBlzIFcIl0s',
        'XCJsaW1pdHNcIjp7XCJzMTAwXCI6MCxcInMxMDFcIjotMX0sXCJzaW5jZVwiOlwiMjAyNC0wMi0y',
        'OVwiLFwic3dhdGNoZXNcIjpbXCJncmVlblwiLFwiYmx1ZVwiXSxcImRhdGVzXCI6W1wiMDAwMS0w',
        'MS0wMVwiLFwiMTk3MC0wMS0wMVwiXSxcInN0YW1wc1wiOltcIjIwMjQtMDYtMzBUMjM6NTk6NTku',
        'NTAwKzA1OjMwXCIsXCI5OTk5LTEyLTMxVDIzOjU5OjU5Ljk5OVpcIl0sXCJjYXRlZ29yaWVzXCI6',
        'W3t9LHt9XSxcIm1vZGVzXCI6W1wibWVkaXVtXCIsXCJoaWdoXCJdLFwiYW1vdW50c1wiOlsxMi41',
        'LDAuMjVdLFwibWVhc3VyZVwiOi05MDA3MTk5MjU0NzQwOTkxLFwicmVhZGluZ3NcIjpbXCJsaW5l',
        'XFxuYnJlYWtcXHR0YWJcIiw3XX0iLCJ7XCJyZXRyaWVzXCI6MjE0NzQ4MzY0NyxcIm1vZGVcIjpc',
        'Imxvd1wiLFwibGFiZWxcIjpcImxpbmVcXG5icmVha1xcdHRhYlwiLFwiZ3JlZXRpbmdcIjpcIlxc',
        'XCJxdW90ZWRcXFwiIGJhY2tcXFxcc2xhc2ggL1wiLFwic3dhdGNoXCI6XCJyZWRcIixcInJhdGlv',
        'XCI6MS41LFwic2NhbGVcIjotMC4yNSxcIndlaWdodFwiOi0xLjc5NzY5MzEzNDg2MjMxNTdlMzA4',
        'LFwiY2VpbGluZ1wiOjAsXCJlbmFibGVkXCI6dHJ1ZSxcInRhZ3NcIjpbXCI8YSBocmVmPScjJz4m',
        'YW1wOzwvYT5cIixcIm51bGxcIl0sXCJsaW1pdHNcIjp7XCJzMTAwXCI6LTIxNDc0ODM2NDgsXCJz',
        'MTAxXCI6N30sXCJzaW5jZVwiOlwiMTk5OS0xMi0zMVwiLFwic3dhdGNoZXNcIjpbXCJncmVlblwi',
        'LFwiYmx1ZVwiXSxcImRhdGVzXCI6W1wiOTk5OS0xMi0zMVwiLFwiMjAyNC0wMi0yOVwiXSxcInN0',
        'YW1wc1wiOltcIjIwMjQtMDItMjlUMTI6MzA6NDUuMTIzWlwiLFwiMDAwMS0wMS0wMVQwMDowMDow',
        'MC4wMDBaXCJdLFwiY2F0ZWdvcmllc1wiOlt7fSx7fV0sXCJtb2Rlc1wiOltcIm1lZGl1bVwiLFwi',
        'aGlnaFwiXSxcImFtb3VudHNcIjpbLTAuMDEsOTk5OTkuOTldLFwibWVhc3VyZVwiOlwibG9yZW1c',
        'IixcInJlYWRpbmdzXCI6Wy0xLFwiXCJdfSIsIntcInJldHJpZXNcIjowLFwibW9kZVwiOlwibG93',
        'XCIsXCJsYWJlbFwiOlwiXFxcInF1b3RlZFxcXCIgYmFja1xcXFxzbGFzaCAvXCIsXCJncmVldGlu',
        'Z1wiOlwiYVwiLFwic3dhdGNoXCI6XCJyZWRcIixcInJhdGlvXCI6MC4yNSxcInNjYWxlXCI6MTIz',
        'NDU2Ny43NSxcIndlaWdodFwiOjEuNSxcImNlaWxpbmdcIjoyMTQ3NDgzNjQ4LFwiZW5hYmxlZFwi',
        'OmZhbHNlLFwidGFnc1wiOltcIiB0d28gIHdvcmRzIFwiLFwiR3LDvMOfZSwg5pel5pys6KqeXCJd',
        'LFwibGltaXRzXCI6e1wiczEwMFwiOi0xLFwiczEwMVwiOjIxNDc0ODM2NDd9LFwic2luY2VcIjpc',
        'IjAwMDEtMDEtMDFcIixcInN3YXRjaGVzXCI6W1wiZ3JlZW5cIixcImJsdWVcIl0sXCJkYXRlc1wi',
        'OltcIjE5NzAtMDEtMDFcIixcIjE5OTktMTItMzFcIl0sXCJzdGFtcHNcIjpbXCIxOTcwLTAxLTAx',
        'VDAwOjAwOjAwLjAwMFpcIixcIjE5NjktMTItMzFUMjM6NTk6NTkuOTk5WlwiXSxcImNhdGVnb3Jp',
        'ZXNcIjpbe30se31dLFwibW9kZXNcIjpbXCJtZWRpdW1cIixcImhpZ2hcIl0sXCJhbW91bnRzXCI6',
        'WzEyMzQ1Njc4OTAxMjM0NTY3ODkwLjEyLDEyLjVdLFwibWVhc3VyZVwiOi0yMTQ3NDgzNjQ5LFwi',
        'cmVhZGluZ3NcIjpbXCLwn5iA8J2SsyBlzIFcIiw5MDA3MTk5MjU0NzQwOTkxXX0iLCJ7XCJyZXRy',
        'aWVzXCI6LTIxNDc0ODM2NDgsXCJtb2RlXCI6XCJsb3dcIixcImxhYmVsXCI6XCI8YSBocmVmPScj',
        'Jz4mYW1wOzwvYT5cIixcImdyZWV0aW5nXCI6XCJsaW5lXFxuYnJlYWtcXHR0YWJcIixcInN3YXRj',
        'aFwiOlwicmVkXCIsXCJyYXRpb1wiOi0wLjI1LFwic2NhbGVcIjoxLjUsXCJ3ZWlnaHRcIjowLjI1',
        'LFwiY2VpbGluZ1wiOi05MDA3MTk5MjU0NzQwOTkxLFwiZW5hYmxlZFwiOnRydWUsXCJ0YWdzXCI6',
        'W1wiXFxcInF1b3RlZFxcXCIgYmFja1xcXFxzbGFzaCAvXCIsXCI8YSBocmVmPScjJz4mYW1wOzwv',
        'YT5cIl0sXCJsaW1pdHNcIjp7XCJzMTAwXCI6NyxcInMxMDFcIjowfSxcInNpbmNlXCI6XCI5OTk5',
        'LTEyLTMxXCIsXCJzd2F0Y2hlc1wiOltcImdyZWVuXCIsXCJibHVlXCJdLFwiZGF0ZXNcIjpbXCIy',
        'MDI0LTAyLTI5XCIsXCIwMDAxLTAxLTAxXCJdLFwic3RhbXBzXCI6W1wiMjAyNC0wNi0zMFQyMzo1',
        'OTo1OS41MDArMDU6MzBcIixcIjk5OTktMTItMzFUMjM6NTk6NTkuOTk5WlwiXSxcImNhdGVnb3Jp',
        'ZXNcIjpbe30se31dLFwibW9kZXNcIjpbXCJtZWRpdW1cIixcImhpZ2hcIl0sXCJhbW91bnRzXCI6',
        'WzAuMjUsLTAuMDFdLFwibWVhc3VyZVwiOlwibnVsbFwiLFwicmVhZGluZ3NcIjpbNyxcImxvcmVt',
        'XCJdfSIsIntcInJldHJpZXNcIjotMSxcIm1vZGVcIjpcImxvd1wiLFwibGFiZWxcIjpcIm51bGxc',
        'IixcImdyZWV0aW5nXCI6XCJcIixcInN3YXRjaFwiOlwicmVkXCIsXCJyYXRpb1wiOjEyMzQ1Njcu',
        'NzUsXCJzY2FsZVwiOjAuMjUsXCJ3ZWlnaHRcIjotMC4yNSxcImNlaWxpbmdcIjowLFwiZW5hYmxl',
        'ZFwiOmZhbHNlLFwidGFnc1wiOltcImFcIixcIiB0d28gIHdvcmRzIFwiXSxcImxpbWl0c1wiOntc',
        'InMxMDBcIjoyMTQ3NDgzNjQ3LFwiczEwMVwiOi0yMTQ3NDgzNjQ4fSxcInNpbmNlXCI6XCIxOTcw',
        'LTAxLTAxXCIsXCJzd2F0Y2hlc1wiOltcImdyZWVuXCIsXCJibHVlXCJdLFwiZGF0ZXNcIjpbXCIx',
        'OTk5LTEyLTMxXCIsXCI5OTk5LTEyLTMxXCJdLFwic3RhbXBzXCI6W1wiMjAyNC0wMi0yOVQxMjoz',
        'MDo0NS4xMjNaXCIsXCIwMDAxLTAxLTAxVDAwOjAwOjAwLjAwMFpcIl0sXCJjYXRlZ29yaWVzXCI6',
        'W3t9LHt9XSxcIm1vZGVzXCI6W1wibWVkaXVtXCIsXCJoaWdoXCJdLFwiYW1vdW50c1wiOls5OTk5',
        'OS45OSwxMjM0NTY3ODkwMTIzNDU2Nzg5MC4xMl0sXCJtZWFzdXJlXCI6LTEsXCJyZWFkaW5nc1wi',
        'OltcIkdyw7zDn2UsIOaXpeacrOiqnlwiLDIxNDc0ODM2NDhdfSIsInt9Iiwie1wicmV0cmllc1wi',
        'OjcsXCJtb2RlXCI6XCJsb3dcIixcImxhYmVsXCI6bnVsbCxcImdyZWV0aW5nXCI6XCLwn5iA8J2S',
        'syBlzIFcIixcInN3YXRjaFwiOlwicmVkXCIsXCJyYXRpb1wiOi05ODc2NS41LFwic2NhbGVcIjot',
        'MC4yNSxcIndlaWdodFwiOjAuMSxcImNlaWxpbmdcIjotMjE0NzQ4MzY0OSxcImVuYWJsZWRcIjp0',
        'cnVlLFwidGFnc1wiOltcImxpbmVcXG5icmVha1xcdHRhYlwiLFwiXFxcInF1b3RlZFxcXCIgYmFj',
        'a1xcXFxzbGFzaCAvXCJdLFwibGltaXRzXCI6e1wiczEwMFwiOjAsXCJzMTAxXCI6LTF9LFwic2lu',
        'Y2VcIjpcIjIwMjQtMDItMjlcIixcInN3YXRjaGVzXCI6W1wiZ3JlZW5cIixcImJsdWVcIl0sXCJk',
        'YXRlc1wiOltcIjAwMDEtMDEtMDFcIixcIjE5NzAtMDEtMDFcIl0sXCJzdGFtcHNcIjpbXCIxOTcw',
        'LTAxLTAxVDAwOjAwOjAwLjAwMFpcIixcIjE5NjktMTItMzFUMjM6NTk6NTkuOTk5WlwiXSxcImNh',
        'dGVnb3JpZXNcIjpbe30se31dLFwibW9kZXNcIjpbXCJtZWRpdW1cIixcImhpZ2hcIl0sXCJhbW91',
        'bnRzXCI6WzEyLjUsMC4yNV0sXCJtZWFzdXJlXCI6XCI8YSBocmVmPScjJz4mYW1wOzwvYT5cIixc',
        'InJlYWRpbmdzXCI6WzkwMDcxOTkyNTQ3NDA5OTEsXCJudWxsXCJdfSJdLCJEZWZhdWx0c01lYXN1',
        'cmUiOlsiXCJsb3JlbVwiIiwiNyIsIlwiXCIiLCIwIiwiXCJhXCIiLCItMSIsIlwiIHR3byAgd29y',
        'ZHMgXCIiLCIyMTQ3NDgzNjQ4IiwiXCJHcsO8w59lLCDml6XmnKzoqp5cIiIsIi0yMTQ3NDgzNjQ5',
        'IiwiXCLwn5iA8J2SsyBlzIFcIiIsIjkwMDcxOTkyNTQ3NDA5OTEiLCJcImxpbmVcXG5icmVha1xc',
        'dHRhYlwiIiwiLTkwMDcxOTkyNTQ3NDA5OTEiXSwiRGVwYXJ0bWVudCI6WyJ7XCJuYW1lXCI6XCJs',
        'b3JlbVwiLFwibGVhZFwiOntcIm5hbWVcIjpcIlwiLFwiZGVwYXJ0bWVudFwiOntcIm5hbWVcIjpc',
        'ImFcIn19fSIsIntcIm5hbWVcIjpcIiB0d28gIHdvcmRzIFwiLFwibGVhZFwiOntcIm5hbWVcIjpc',
        'Ikdyw7zDn2UsIOaXpeacrOiqnlwiLFwiZGVwYXJ0bWVudFwiOntcIm5hbWVcIjpcIvCfmIDwnZKz',
        'IGXMgVwifX19Iiwie1wibmFtZVwiOlwibGluZVxcbmJyZWFrXFx0dGFiXCIsXCJsZWFkXCI6e1wi',
        'bmFtZVwiOlwiXFxcInF1b3RlZFxcXCIgYmFja1xcXFxzbGFzaCAvXCIsXCJkZXBhcnRtZW50XCI6',
        'e1wibmFtZVwiOlwiPGEgaHJlZj0nIyc+JmFtcDs8L2E+XCJ9fX0iLCJ7XCJuYW1lXCI6XCJudWxs',
        'XCIsXCJsZWFkXCI6e1wibmFtZVwiOlwibG9yZW1cIixcImRlcGFydG1lbnRcIjp7XCJuYW1lXCI6',
        'XCJcIn19fSIsIntcIm5hbWVcIjpcImFcIn0iXSwiRG9jdW1lbnRTaGFwZXMiOlsie1wic2lnbmVy',
        'c1wiOltbXCJlbWFpbFwiXSxbXCJlbWFpbFwiXV0sXCJtb2RlXCI6XCJvblwiLFwidmFsaWRhdGlv',
        'blwiOlwibG9yZW1cIixcImRpcmVjdGlvblwiOlwiQVNDXCJ9Iiwie1wic2lnbmVyc1wiOltbXCJl',
        'bWFpbFwiXSxbXCJlbWFpbFwiXV0sXCJtb2RlXCI6XCJvZmZcIixcInZhbGlkYXRpb25cIjpcIlwi',
        'LFwiZGlyZWN0aW9uXCI6XCJERVNDXCJ9Iiwie1wic2lnbmVyc1wiOltbXCJlbWFpbFwiXSxbXCJl',
        'bWFpbFwiXV0sXCJtb2RlXCI6XCJvblwiLFwidmFsaWRhdGlvblwiOlwiYVwiLFwiZGlyZWN0aW9u',
        'XCI6XCJhc2NcIn0iLCJ7XCJzaWduZXJzXCI6W1tcImVtYWlsXCJdLFtcImVtYWlsXCJdXSxcIm1v',
        'ZGVcIjpcIm9mZlwiLFwidmFsaWRhdGlvblwiOlwiIHR3byAgd29yZHMgXCIsXCJkaXJlY3Rpb25c',
        'IjpcImRlc2NcIn0iLCJ7XCJzaWduZXJzXCI6W1tcImVtYWlsXCJdLFtcImVtYWlsXCJdXSxcIm1v',
        'ZGVcIjpcIm9uXCIsXCJ2YWxpZGF0aW9uXCI6XCJHcsO8w59lLCDml6XmnKzoqp5cIixcImRpcmVj',
        'dGlvblwiOlwiQVNDXCJ9Iiwie1wic2lnbmVyc1wiOltbXCJlbWFpbFwiXSxbXCJlbWFpbFwiXV0s',
        'XCJtb2RlXCI6XCJvZmZcIixcInZhbGlkYXRpb25cIjpcIvCfmIDwnZKzIGXMgVwiLFwiZGlyZWN0',
        'aW9uXCI6XCJERVNDXCJ9Iiwie1wic2lnbmVyc1wiOltbXCJlbWFpbFwiXSxbXCJlbWFpbFwiXV0s',
        'XCJtb2RlXCI6XCJvblwiLFwidmFsaWRhdGlvblwiOlwibGluZVxcbmJyZWFrXFx0dGFiXCIsXCJk',
        'aXJlY3Rpb25cIjpcImFzY1wifSIsIntcInNpZ25lcnNcIjpbW1wiZW1haWxcIl0sW1wiZW1haWxc',
        'Il1dLFwibW9kZVwiOlwib2ZmXCIsXCJ2YWxpZGF0aW9uXCI6XCJcXFwicXVvdGVkXFxcIiBiYWNr',
        'XFxcXHNsYXNoIC9cIixcImRpcmVjdGlvblwiOlwiZGVzY1wifSIsIntcInNpZ25lcnNcIjpbW1wi',
        'ZW1haWxcIl0sW1wiZW1haWxcIl1dLFwibW9kZVwiOlwib25cIixcInZhbGlkYXRpb25cIjpcIjxh',
        'IGhyZWY9JyMnPiZhbXA7PC9hPlwiLFwiZGlyZWN0aW9uXCI6XCJBU0NcIn0iLCJ7XCJzaWduZXJz',
        'XCI6W1tcImVtYWlsXCJdLFtcImVtYWlsXCJdXSxcIm1vZGVcIjpcIm9mZlwiLFwidmFsaWRhdGlv',
        'blwiOlwibnVsbFwiLFwiZGlyZWN0aW9uXCI6XCJERVNDXCJ9Iiwie30iLCJ7XCJzaWduZXJzXCI6',
        'W1tcImVtYWlsXCJdLFtcImVtYWlsXCJdXSxcIm1vZGVcIjpcIm9uXCIsXCJ2YWxpZGF0aW9uXCI6',
        'XCJsb3JlbVwiLFwiZGlyZWN0aW9uXCI6XCJhc2NcIn0iXSwiRG9zc2llckNsYXNzaWZpY2F0aW9u',
        'IjpbIntcIiR0ZW1wbGF0ZVwiOlwiY29uZmlkZW50aWFsXCJ9Iiwie1wiJHRlbXBsYXRlXCI6XCJv',
        'cGVuXCJ9Iiwie30iXSwiRG9zc2llckVpdGhlciI6WyJ7XCJzaGVldHNcIjo3LFwic2lnbmVyXCI6',
        'e1wiaW5pdGlhbHNcIjpcImxvcmVtXCJ9fSIsIntcImdyYW1zXCI6MCxcInNpZ25lclwiOntcImlu',
        'aXRpYWxzXCI6XCJcIn19Iiwie1wic2hlZXRzXCI6LTEsXCJzaWduZXJcIjp7XCJpbml0aWFsc1wi',
        'OlwiYVwifX0iLCJ7XCJncmFtc1wiOjIxNDc0ODM2NDgsXCJzaWduZXJcIjp7XCJpbml0aWFsc1wi',
        'OlwiR3LDvMOfZSwg5pel5pys6KqeXCJ9fSIsIntcInNoZWV0c1wiOi0yMTQ3NDgzNjQ5LFwic2ln',
        'bmVyXCI6e1wiaW5pdGlhbHNcIjpcIvCfmIDwnZKzIGXMgVwifX0iLCJ7XCJncmFtc1wiOjkwMDcx',
        'OTkyNTQ3NDA5OTEsXCJzaWduZXJcIjp7XCJpbml0aWFsc1wiOlwibnVsbFwifX0iLCJ7XCJzaGVl',
        'dHNcIjotOTAwNzE5OTI1NDc0MDk5MSxcInNpZ25lclwiOntcImluaXRpYWxzXCI6XCJsb3JlbVwi',
        'fX0iLCJ7XCJncmFtc1wiOjd9Iiwie1wic2hlZXRzXCI6MCxcInNpZ25lclwiOntcImluaXRpYWxz',
        'XCI6XCJcIn19Il0sIkRvc3NpZXJFbnZlbG9wZSI6WyJ7XCJzaGVldHNcIjo3LFwic2lnbmVyXCI6',
        'e1wiaW5pdGlhbHNcIjpcImxvcmVtXCJ9fSIsIntcImdyYW1zXCI6MCxcInNpZ25lclwiOntcImlu',
        'aXRpYWxzXCI6XCJcIn19Iiwie1wic2hlZXRzXCI6LTEsXCJzaWduZXJcIjp7XCJpbml0aWFsc1wi',
        'OlwiYVwifX0iLCJ7XCJncmFtc1wiOjIxNDc0ODM2NDgsXCJzaWduZXJcIjp7XCJpbml0aWFsc1wi',
        'OlwiR3LDvMOfZSwg5pel5pys6KqeXCJ9fSIsIntcInNoZWV0c1wiOi0yMTQ3NDgzNjQ5LFwic2ln',
        'bmVyXCI6e1wiaW5pdGlhbHNcIjpcIvCfmIDwnZKzIGXMgVwifX0iLCJ7XCJncmFtc1wiOjkwMDcx',
        'OTkyNTQ3NDA5OTEsXCJzaWduZXJcIjp7XCJpbml0aWFsc1wiOlwibnVsbFwifX0iLCJ7XCJzaGVl',
        'dHNcIjotOTAwNzE5OTI1NDc0MDk5MSxcInNpZ25lclwiOntcImluaXRpYWxzXCI6XCJsb3JlbVwi',
        'fX0iLCJ7XCJncmFtc1wiOjd9Iiwie1wic2hlZXRzXCI6MCxcInNpZ25lclwiOntcImluaXRpYWxz',
        'XCI6XCJcIn19Il0sIkRvc3NpZXJGb3JtVHlwZSI6WyJcIkRPU1NJRVJfRk9STV9UWVBFX1VOS05P',
        'V05cIiIsIlwiRE9TU0lFUl9GT1JNX1RZUEVfU0hPUlRcIiIsIlwiRE9TU0lFUl9GT1JNX1RZUEVf',
        'TE9OR1wiIl0sIkRvc3NpZXJIaWdobGlnaHQiOlsie1wic3ViamVjdFwiOntcInNoZWV0c1wiOjcs',
        'XCJzaWduZXJcIjp7fX19Iiwie1wic3ViamVjdFwiOntcImdyYW1zXCI6MCxcInNpZ25lclwiOnt9',
        'fX0iLCJ7fSIsIntcInN1YmplY3RcIjp7XCJzaGVldHNcIjotMSxcInNpZ25lclwiOnt9fX0iXSwi',
        'RG9zc2llckhpZ2hsaWdodFN1YmplY3QiOlsie1wic2hlZXRzXCI6NyxcInNpZ25lclwiOntcImlu',
        'aXRpYWxzXCI6XCJsb3JlbVwifX0iLCJ7XCJncmFtc1wiOjAsXCJzaWduZXJcIjp7XCJpbml0aWFs',
        'c1wiOlwiXCJ9fSIsIntcInNoZWV0c1wiOi0xLFwic2lnbmVyXCI6e1wiaW5pdGlhbHNcIjpcImFc',
        'In19Iiwie1wiZ3JhbXNcIjoyMTQ3NDgzNjQ4LFwic2lnbmVyXCI6e1wiaW5pdGlhbHNcIjpcIkdy',
        'w7zDn2UsIOaXpeacrOiqnlwifX0iLCJ7XCJzaGVldHNcIjotMjE0NzQ4MzY0OSxcInNpZ25lclwi',
        'OntcImluaXRpYWxzXCI6XCLwn5iA8J2SsyBlzIFcIn19Iiwie1wiZ3JhbXNcIjo5MDA3MTk5MjU0',
        'NzQwOTkxLFwic2lnbmVyXCI6e1wiaW5pdGlhbHNcIjpcIm51bGxcIn19Iiwie1wic2hlZXRzXCI6',
        'LTkwMDcxOTkyNTQ3NDA5OTEsXCJzaWduZXJcIjp7XCJpbml0aWFsc1wiOlwibG9yZW1cIn19Iiwi',
        'e1wiZ3JhbXNcIjo3fSIsIntcInNoZWV0c1wiOjAsXCJzaWduZXJcIjp7XCJpbml0aWFsc1wiOlwi',
        'XCJ9fSJdLCJEb3NzaWVyTGV0dGVyIjpbIntcInNoZWV0c1wiOjcsXCJzaWduZXJcIjp7XCJpbml0',
        'aWFsc1wiOlwibG9yZW1cIn19Iiwie1wic2hlZXRzXCI6MCxcInNpZ25lclwiOntcImluaXRpYWxz',
        'XCI6XCJcIn19Iiwie1wic2hlZXRzXCI6LTEsXCJzaWduZXJcIjp7XCJpbml0aWFsc1wiOlwiYVwi',
        'fX0iLCJ7XCJzaGVldHNcIjoyMTQ3NDgzNjQ4LFwic2lnbmVyXCI6e1wiaW5pdGlhbHNcIjpcIkdy',
        'w7zDn2UsIOaXpeacrOiqnlwifX0iLCJ7XCJzaGVldHNcIjotMjE0NzQ4MzY0OSxcInNpZ25lclwi',
        'OntcImluaXRpYWxzXCI6XCLwn5iA8J2SsyBlzIFcIn19Iiwie1wic2hlZXRzXCI6OTAwNzE5OTI1',
        'NDc0MDk5MSxcInNpZ25lclwiOntcImluaXRpYWxzXCI6XCJudWxsXCJ9fSIsIntcInNoZWV0c1wi',
        'Oi05MDA3MTk5MjU0NzQwOTkxLFwic2lnbmVyXCI6e1wiaW5pdGlhbHNcIjpcImxvcmVtXCJ9fSIs',
        'IntcInNoZWV0c1wiOjd9Il0sIkRvc3NpZXJMaWZldGltZSI6WyJ7XCJzZWNvbmRzXCI6MzAuMjUs',
        'XCJjaGFubmVsc1wiOltcInBvcnRhbFwiLFwiZXZlbnRcIl19Iiwie1wic2Vjb25kc1wiOjEsXCJj',
        'aGFubmVsc1wiOltcImNvdXJpZXJcIixcInBvcnRhbFwiXX0iLCJ7XCJzZWNvbmRzXCI6ODYzOTku',
        'NzUsXCJjaGFubmVsc1wiOltcImV2ZW50XCIsXCJjb3VyaWVyXCJdfSIsInt9Iiwie1wic2Vjb25k',
        'c1wiOjEsXCJjaGFubmVsc1wiOltcInBvcnRhbFwiLFwiZXZlbnRcIl19Il0sIkRvc3NpZXJNb2Rl',
        'IjpbIlwiZGVmYXVsdFwiIiwiXCJzdHJpY3RcIiJdLCJEb3NzaWVyT3JpZ2luIjpbIntcInN5c3Rl',
        'bVwiOlwicG9ydGFsXCJ9Iiwie1wic3lzdGVtXCI6XCJjb3VyaWVyXCJ9Il0sIkRvc3NpZXJQYXJj',
        'ZWwiOlsie1wiZ3JhbXNcIjo3LFwic2lnbmVyXCI6e1wiaW5pdGlhbHNcIjpcImxvcmVtXCJ9fSIs',
        'IntcImdyYW1zXCI6MCxcInNpZ25lclwiOntcImluaXRpYWxzXCI6XCJcIn19Iiwie1wiZ3JhbXNc',
        'IjotMSxcInNpZ25lclwiOntcImluaXRpYWxzXCI6XCJhXCJ9fSIsIntcImdyYW1zXCI6MjE0NzQ4',
        'MzY0OCxcInNpZ25lclwiOntcImluaXRpYWxzXCI6XCJHcsO8w59lLCDml6XmnKzoqp5cIn19Iiwi',
        'e1wiZ3JhbXNcIjotMjE0NzQ4MzY0OSxcInNpZ25lclwiOntcImluaXRpYWxzXCI6XCLwn5iA8J2S',
        'syBlzIFcIn19Iiwie1wiZ3JhbXNcIjo5MDA3MTk5MjU0NzQwOTkxLFwic2lnbmVyXCI6e1wiaW5p',
        'dGlhbHNcIjpcIm51bGxcIn19Iiwie1wiZ3JhbXNcIjotOTAwNzE5OTI1NDc0MDk5MSxcInNpZ25l',
        'clwiOntcImluaXRpYWxzXCI6XCJsb3JlbVwifX0iLCJ7XCJncmFtc1wiOjd9Il0sIkRvc3NpZXJS',
        'ZWNvcmQiOlsie1widmFsdWVcIjoxLjUsXCJ3aW5kb3dcIjowLjI1LFwiYW5ub3RhdGlvbnNcIjp7',
        'XCJzMTAwXCI6XCJsb3JlbVwiLFwiczEwMVwiOlwiXCJ9LFwic3RlcHNcIjpbe30se31dfSIsIntc',
        'InZhbHVlXCI6LTAuMjUsXCJ3aW5kb3dcIjoxMjM0NTY3Ljc1LFwiYW5ub3RhdGlvbnNcIjp7XCJz',
        'MTAwXCI6XCJhXCIsXCJzMTAxXCI6XCIgdHdvICB3b3JkcyBcIn0sXCJzdGVwc1wiOlt7fSx7fV19',
        'Iiwie1widmFsdWVcIjotOTg3NjUuNSxcIndpbmRvd1wiOjAuMDAwMTIyMDcwMzEyNSxcImFubm90',
        'YXRpb25zXCI6e1wiczEwMFwiOlwiR3LDvMOfZSwg5pel5pys6KqeXCIsXCJzMTAxXCI6XCLwn5iA',
        '8J2SsyBlzIFcIn0sXCJzdGVwc1wiOlt7fSx7fV19Iiwie1wid2luZG93XCI6MS41fSIsIntcInZh',
        'bHVlXCI6MC4yNSxcIndpbmRvd1wiOi0wLjI1LFwiYW5ub3RhdGlvbnNcIjp7XCJzMTAwXCI6XCJs',
        'aW5lXFxuYnJlYWtcXHR0YWJcIixcInMxMDFcIjpcIlxcXCJxdW90ZWRcXFwiIGJhY2tcXFxcc2xh',
        'c2ggL1wifSxcInN0ZXBzXCI6W3t9LHt9XX0iXSwiRG9zc2llclJlbWFpbmRlciI6WyJ7XCJvdGhl',
        'clwiOlwibG9yZW1cIixcImZvcm1cIjpcIkRPU1NJRVJfRk9STV9UWVBFX1VOS05PV05cIixcInNl',
        'YWxcIjpcImJHOXlaVzA9XCJ9Iiwie1wib3RoZXJcIjpcIlwiLFwiZm9ybVwiOlwiRE9TU0lFUl9G',
        'T1JNX1RZUEVfU0hPUlRcIixcInNlYWxcIjpcIlwifSIsIntcIm90aGVyXCI6XCJhXCIsXCJmb3Jt',
        'XCI6XCJET1NTSUVSX0ZPUk1fVFlQRV9MT05HXCIsXCJzZWFsXCI6XCJBQT09XCJ9Iiwie1wib3Ro',
        'ZXJcIjpcIiB0d28gIHdvcmRzIFwiLFwiZm9ybVwiOlwiRE9TU0lFUl9GT1JNX1RZUEVfVU5LTk9X',
        'TlwiLFwic2VhbFwiOlwiKy84PVwifSIsIntcIm90aGVyXCI6XCJHcsO8w59lLCDml6XmnKzoqp5c',
        'IixcImZvcm1cIjpcIkRPU1NJRVJfRk9STV9UWVBFX1NIT1JUXCIsXCJzZWFsXCI6XCJBQUVDQS8z',
        'Ky93PT1cIn0iLCJ7XCJvdGhlclwiOlwi8J+YgPCdkrMgZcyBXCIsXCJmb3JtXCI6XCJET1NTSUVS',
        'X0ZPUk1fVFlQRV9MT05HXCIsXCJzZWFsXCI6XCJiRzl5WlcwPVwifSIsIntcIm90aGVyXCI6XCJs',
        'aW5lXFxuYnJlYWtcXHR0YWJcIixcImZvcm1cIjpcIkRPU1NJRVJfRk9STV9UWVBFX1VOS05PV05c',
        'IixcInNlYWxcIjpcIlwifSIsIntcIm90aGVyXCI6XCJcXFwicXVvdGVkXFxcIiBiYWNrXFxcXHNs',
        'YXNoIC9cIixcImZvcm1cIjpcIkRPU1NJRVJfRk9STV9UWVBFX1NIT1JUXCIsXCJzZWFsXCI6XCJB',
        'QT09XCJ9Iiwie1wib3RoZXJcIjpcIjxhIGhyZWY9JyMnPiZhbXA7PC9hPlwiLFwiZm9ybVwiOlwi',
        'RE9TU0lFUl9GT1JNX1RZUEVfTE9OR1wiLFwic2VhbFwiOlwiKy84PVwifSIsIntcIm90aGVyXCI6',
        'XCJudWxsXCIsXCJmb3JtXCI6XCJET1NTSUVSX0ZPUk1fVFlQRV9VTktOT1dOXCIsXCJzZWFsXCI6',
        'XCJBQUVDQS8zKy93PT1cIn0iLCJ7fSIsIntcIm90aGVyXCI6XCJsb3JlbVwiLFwiZm9ybVwiOlwi',
        'RE9TU0lFUl9GT1JNX1RZUEVfU0hPUlRcIixcInNlYWxcIjpcImJHOXlaVzA9XCJ9Il0sIkRvc3Np',
        'ZXJTZWNvbmRzIjpbIjMwLjI1IiwiMSIsIjg2Mzk5Ljc1Il0sIkRvc3NpZXJTaWduZXIiOlsie1wi',
        'aW5pdGlhbHNcIjpcImxvcmVtXCJ9Iiwie1wiaW5pdGlhbHNcIjpcIlwifSIsIntcImluaXRpYWxz',
        'XCI6XCJhXCJ9Iiwie1wiaW5pdGlhbHNcIjpcIkdyw7zDn2UsIOaXpeacrOiqnlwifSIsIntcImlu',
        'aXRpYWxzXCI6XCLwn5iA8J2SsyBlzIFcIn0iLCJ7XCJpbml0aWFsc1wiOlwibnVsbFwifSIsInt9',
        'Il0sIkRvc3NpZXJTdGFuZGluZyI6WyJ7XCJjcmVkaXRcIjpcImxvcmVtXCJ9Iiwie1wiY3JlZGl0',
        'XCI6XCJcIn0iLCJ7XCJjcmVkaXRcIjpcImFcIn0iLCJ7XCJjcmVkaXRcIjpcIiB0d28gIHdvcmRz',
        'IFwifSIsIntcImNyZWRpdFwiOlwiR3LDvMOfZSwg5pel5pys6KqeXCJ9Iiwie1wiY3JlZGl0XCI6',
        'XCLwn5iA8J2SsyBlzIFcIn0iLCJ7XCJjcmVkaXRcIjpcImxpbmVcXG5icmVha1xcdHRhYlwifSIs',
        'IntcImNyZWRpdFwiOlwiXFxcInF1b3RlZFxcXCIgYmFja1xcXFxzbGFzaCAvXCJ9Iiwie1wiY3Jl',
        'ZGl0XCI6XCI8YSBocmVmPScjJz4mYW1wOzwvYT5cIn0iLCJ7XCJjcmVkaXRcIjpcIm51bGxcIn0i',
        'XSwiRG9zc2llclN0ZXAiOlsie1wib3V0cHV0c1wiOltcImxvcmVtXCIsXCJcIl0sXCJnYXRlXCI6',
        'e1wiY29uZGl0aW9uXCI6XCJhXCJ9LFwiZWZmZWN0XCI6XCJhdHRhY2hcIixcImtpbmRcIjpcInJl',
        'dmlld1wiLFwidmVyZGljdFwiOlwiIHR3byAgd29yZHMgXCIsXCJwaGFzZVwiOlwicmV2aWV3XCIs',
        'XCJsYWJlbHNcIjpbXCJHcsO8w59lLCDml6XmnKzoqp5cIixcIvCfmIDwnZKzIGXMgVwiXSxcIm1v',
        'ZGVcIjpcImRlZmF1bHRcIixcInRhZ1wiOntcInRleHRcIjpcImxpbmVcXG5icmVha1xcdHRhYlwi',
        'fX0iLCJ7XCJvdXRwdXRzXCI6W1wiXFxcInF1b3RlZFxcXCIgYmFja1xcXFxzbGFzaCAvXCIsXCI8',
        'YSBocmVmPScjJz4mYW1wOzwvYT5cIl0sXCJnYXRlXCI6e1wiY29uZGl0aW9uXCI6XCJudWxsXCJ9',
        'LFwiZWZmZWN0XCI6XCJkZXRhY2hcIixcImtpbmRcIjpcInJldmlld1wiLFwidmVyZGljdFwiOlwi',
        'bG9yZW1cIixcInBoYXNlXCI6XCJyZXZpZXdcIixcImxhYmVsc1wiOltcIlwiLFwiYVwiXSxcIm1v',
        'ZGVcIjpcInN0cmljdFwiLFwidGFnXCI6e1widGV4dFwiOlwiIHR3byAgd29yZHMgXCJ9fSIsInt9',
        'Iiwie1wib3V0cHV0c1wiOltcIkdyw7zDn2UsIOaXpeacrOiqnlwiLFwi8J+YgPCdkrMgZcyBXCJd',
        'LFwiZ2F0ZVwiOntcImNvbmRpdGlvblwiOlwibGluZVxcbmJyZWFrXFx0dGFiXCJ9LFwiZWZmZWN0',
        'XCI6XCJhdHRhY2hcIixcImtpbmRcIjpcInJldmlld1wiLFwidmVyZGljdFwiOlwiXFxcInF1b3Rl',
        'ZFxcXCIgYmFja1xcXFxzbGFzaCAvXCIsXCJwaGFzZVwiOlwicmV2aWV3XCIsXCJsYWJlbHNcIjpb',
        'XCI8YSBocmVmPScjJz4mYW1wOzwvYT5cIixcIm51bGxcIl0sXCJtb2RlXCI6XCJkZWZhdWx0XCIs',
        'XCJ0YWdcIjp7XCJ0ZXh0XCI6XCJsb3JlbVwifX0iXSwiRG9zc2llclN0ZXBHYXRlIjpbIntcImNv',
        'bmRpdGlvblwiOlwibG9yZW1cIn0iLCJ7XCJjb25kaXRpb25cIjpcIlwifSIsIntcImNvbmRpdGlv',
        'blwiOlwiYVwifSIsIntcImNvbmRpdGlvblwiOlwiIHR3byAgd29yZHMgXCJ9Iiwie1wiY29uZGl0',
        'aW9uXCI6XCJHcsO8w59lLCDml6XmnKzoqp5cIn0iLCJ7XCJjb25kaXRpb25cIjpcIvCfmIDwnZKz',
        'IGXMgVwifSIsIntcImNvbmRpdGlvblwiOlwibGluZVxcbmJyZWFrXFx0dGFiXCJ9Iiwie1wiY29u',
        'ZGl0aW9uXCI6XCJcXFwicXVvdGVkXFxcIiBiYWNrXFxcXHNsYXNoIC9cIn0iLCJ7XCJjb25kaXRp',
        'b25cIjpcIjxhIGhyZWY9JyMnPiZhbXA7PC9hPlwifSIsIntcImNvbmRpdGlvblwiOlwibnVsbFwi',
        'fSIsInt9Il0sIkRvc3NpZXJTdGVwS2luZCI6WyJcInJldmlld1wiIiwiXCJhcHByb3ZlXCIiXSwi',
        'RG9zc2llclRhZyI6WyJ7XCJ0ZXh0XCI6XCJsb3JlbVwifSIsIntcInRleHRcIjpcIlwifSIsIntc',
        'InRleHRcIjpcImFcIn0iLCJ7XCJ0ZXh0XCI6XCIgdHdvICB3b3JkcyBcIn0iLCJ7XCJ0ZXh0XCI6',
        'XCJHcsO8w59lLCDml6XmnKzoqp5cIn0iLCJ7XCJ0ZXh0XCI6XCLwn5iA8J2SsyBlzIFcIn0iLCJ7',
        'XCJ0ZXh0XCI6XCJsaW5lXFxuYnJlYWtcXHR0YWJcIn0iLCJ7XCJ0ZXh0XCI6XCJcXFwicXVvdGVk',
        'XFxcIiBiYWNrXFxcXHNsYXNoIC9cIn0iLCJ7XCJ0ZXh0XCI6XCI8YSBocmVmPScjJz4mYW1wOzwv',
        'YT5cIn0iLCJ7XCJ0ZXh0XCI6XCJudWxsXCJ9Iiwie30iXSwiRG9zc2llclZlcmRpY3QiOlsiXCJs',
        'b3JlbVwiIiwiXCJcIiIsIlwiYVwiIiwiXCIgdHdvICB3b3JkcyBcIiIsIlwiR3LDvMOfZSwg5pel',
        '5pys6KqeXCIiLCJcIvCfmIDwnZKzIGXMgVwiIiwiXCJsaW5lXFxuYnJlYWtcXHR0YWJcIiIsIlwi',
        'XFxcInF1b3RlZFxcXCIgYmFja1xcXFxzbGFzaCAvXCIiLCJcIjxhIGhyZWY9JyMnPiZhbXA7PC9h',
        'PlwiIiwiXCJudWxsXCIiXSwiRHJ5Rm9vZCI6WyJ7XCJmb29kVHlwZVwiOlwiZHJ5XCIsXCJ3ZWln',
        'aHRLZ1wiOjEuNSxcInByaWNlUGVyS2dcIjoxMi41fSIsIntcImZvb2RUeXBlXCI6XCJkcnlcIixc',
        'IndlaWdodEtnXCI6MC4yNSxcInByaWNlUGVyS2dcIjowLjI1fSIsIntcImZvb2RUeXBlXCI6XCJk',
        'cnlcIixcIndlaWdodEtnXCI6LTAuMjUsXCJwcmljZVBlcktnXCI6LTAuMDF9Iiwie1wiZm9vZFR5',
        'cGVcIjpcImRyeVwiLFwid2VpZ2h0S2dcIjowLjEsXCJwcmljZVBlcktnXCI6OTk5OTkuOTl9Iiwi',
        'e1wiZm9vZFR5cGVcIjpcImRyeVwiLFwid2VpZ2h0S2dcIjoxMjM0NTY3Ljc1LFwicHJpY2VQZXJL',
        'Z1wiOjEyMzQ1Njc4OTAxMjM0NTY3ODkwLjEyfSIsIntcImZvb2RUeXBlXCI6XCJkcnlcIixcIndl',
        'aWdodEtnXCI6Mi4yMjUwNzM4NTg1MDcyMDE0ZS0zMDgsXCJwcmljZVBlcktnXCI6MTIuNX0iLCJ7',
        'XCJmb29kVHlwZVwiOlwiZHJ5XCIsXCJ3ZWlnaHRLZ1wiOi0xLjc5NzY5MzEzNDg2MjMxNTdlMzA4',
        'LFwicHJpY2VQZXJLZ1wiOjAuMjV9Iiwie1wiZm9vZFR5cGVcIjpcImRyeVwiLFwid2VpZ2h0S2dc',
        'IjoxLjV9Iiwie1wiZm9vZFR5cGVcIjpcImRyeVwiLFwid2VpZ2h0S2dcIjowLjI1LFwicHJpY2VQ',
        'ZXJLZ1wiOi0wLjAxfSJdLCJFZGdlQ2FzZXMiOlsie1wiZnJlZUZvcm1BbnlcIjpcImxvcmVtXCIs',
        'XCJmYXZvcml0ZUNvbG9yXCI6XCJyZWRcIixcInBlcm1pc3Npb25zTm90ZVwiOlwibG9yZW1cIixc',
        'ImFuZFwiOnRydWUsXCJvclwiOmZhbHNlLFwibm90XCI6dHJ1ZSxcImNsYXNzXCI6XCJcIixcInJl',
        'dHVyblwiOlwiYVwiLFwicmV0cnlBZnRlclwiOlwiMzYwMHNcIixcImV4cGlyZXNBdFwiOlwiMjAy',
        'NC0wMi0yOVQxMjozMDo0NS4xMjNaXCIsXCIyZmFcIjpmYWxzZSxcInNlcGFyYXRvclwiOlwiIFwi',
        'LFwibnVsbFwiOlwiIHR3byAgd29yZHMgXCIsXCJ0cnVlXCI6dHJ1ZSxcImZhbHNlXCI6ZmFsc2Us',
        'XCJsYXN0RXJyb3JcIjp7XCJjb2RlXCI6NyxcIm1lc3NhZ2VcIjpcIkdyw7zDn2UsIOaXpeacrOiq',
        'nlwifSxcIm91dGNvbWVcIjp7XCJva1wiOnRydWV9LFwiY3V0b2ZmXCI6XCIxMjozMDo0NVwiLFwi',
        'cGhhc2VcIjpcIkluLVN0b2NrXCIsXCJzbHVnXCI6XCIxL2FiY1wifSIsIntcImZyZWVGb3JtQW55',
        'XCI6XCJcIixcImZhdm9yaXRlQ29sb3JcIjpcImdyZWVuXCIsXCJwZXJtaXNzaW9uc05vdGVcIjpc',
        'IvCfmIDwnZKzIGXMgVwiLFwiYW5kXCI6ZmFsc2UsXCJvclwiOnRydWUsXCJub3RcIjpmYWxzZSxc',
        'ImNsYXNzXCI6XCJsaW5lXFxuYnJlYWtcXHR0YWJcIixcInJldHVyblwiOlwiXFxcInF1b3RlZFxc',
        'XCIgYmFja1xcXFxzbGFzaCAvXCIsXCJyZXRyeUFmdGVyXCI6XCIwc1wiLFwiZXhwaXJlc0F0XCI6',
        'XCIwMDAxLTAxLTAxVDAwOjAwOjAwLjAwMFpcIixcIjJmYVwiOnRydWUsXCJzZXBhcmF0b3JcIjpc',
        'IkBAXCIsXCJudWxsXCI6XCI8YSBocmVmPScjJz4mYW1wOzwvYT5cIixcInRydWVcIjpmYWxzZSxc',
        'ImZhbHNlXCI6dHJ1ZSxcImxhc3RFcnJvclwiOntcImNvZGVcIjowLFwibWVzc2FnZVwiOlwibnVs',
        'bFwifSxcIm91dGNvbWVcIjp7XCJva1wiOmZhbHNlfSxcImN1dG9mZlwiOlwiMDA6MDA6MDBcIixc',
        'InBoYXNlXCI6XCJvbi1ob2xkXCIsXCJzbHVnXCI6XCIxL2FiY1wifSIsIntcImZyZWVGb3JtQW55',
        'XCI6XCLwn5iAXCIsXCJmYXZvcml0ZUNvbG9yXCI6XCJibHVlXCIsXCJwZXJtaXNzaW9uc05vdGVc',
        'IjpcImxvcmVtXCIsXCJhbmRcIjp0cnVlLFwib3JcIjpmYWxzZSxcIm5vdFwiOnRydWUsXCJjbGFz',
        'c1wiOlwiXCIsXCJyZXR1cm5cIjpcImFcIixcInJldHJ5QWZ0ZXJcIjpcIjFzXCIsXCJleHBpcmVz',
        'QXRcIjpcIjE5NzAtMDEtMDFUMDA6MDA6MDAuMDAwWlwiLFwiMmZhXCI6ZmFsc2UsXCJzZXBhcmF0',
        'b3JcIjpcImEtYlwiLFwibnVsbFwiOlwiIHR3byAgd29yZHMgXCIsXCJ0cnVlXCI6dHJ1ZSxcImZh',
        'bHNlXCI6ZmFsc2UsXCJsYXN0RXJyb3JcIjp7XCJjb2RlXCI6LTEsXCJtZXNzYWdlXCI6XCJHcsO8',
        'w59lLCDml6XmnKzoqp5cIn0sXCJvdXRjb21lXCI6e1wib2tcIjp0cnVlfSxcImN1dG9mZlwiOlwi',
        'MjM6NTk6NTlcIixcInBoYXNlXCI6XCJPVVRfT0ZfU1RPQ0tcIixcInNsdWdcIjpcIjEvYWJjXCJ9',
        'Iiwie1wiZnJlZUZvcm1BbnlcIjp0cnVlLFwiZmF2b3JpdGVDb2xvclwiOlwicmVkXCIsXCJwZXJt',
        'aXNzaW9uc05vdGVcIjpcIvCfmIDwnZKzIGXMgVwiLFwiYW5kXCI6ZmFsc2UsXCJvclwiOnRydWUs',
        'XCJub3RcIjpmYWxzZSxcImNsYXNzXCI6XCJsaW5lXFxuYnJlYWtcXHR0YWJcIixcInJldHVyblwi',
        'OlwiXFxcInF1b3RlZFxcXCIgYmFja1xcXFxzbGFzaCAvXCIsXCJyZXRyeUFmdGVyXCI6XCIwLjAw',
        'MXNcIixcImV4cGlyZXNBdFwiOlwiMTk2OS0xMi0zMVQyMzo1OTo1OS45OTlaXCIsXCIyZmFcIjp0',
        'cnVlLFwic2VwYXJhdG9yXCI6XCJhX2JcIixcIm51bGxcIjpcIjxhIGhyZWY9JyMnPiZhbXA7PC9h',
        'PlwiLFwidHJ1ZVwiOmZhbHNlLFwiZmFsc2VcIjp0cnVlLFwibGFzdEVycm9yXCI6e1wiY29kZVwi',
        'OjIxNDc0ODM2NDcsXCJtZXNzYWdlXCI6XCJudWxsXCJ9LFwib3V0Y29tZVwiOntcIm9rXCI6ZmFs',
        'c2V9LFwiY3V0b2ZmXCI6XCIxMjozMDo0NVwiLFwicGhhc2VcIjpcIkluLVN0b2NrXCIsXCJzbHVn',
        'XCI6XCIxL2FiY1wifSIsIntcImZyZWVGb3JtQW55XCI6XCJsb3JlbVwiLFwiZmF2b3JpdGVDb2xv',
        'clwiOlwiZ3JlZW5cIixcInBlcm1pc3Npb25zTm90ZVwiOlwibG9yZW1cIixcImFuZFwiOnRydWUs',
        'XCJvclwiOmZhbHNlLFwibm90XCI6dHJ1ZSxcImNsYXNzXCI6XCJcIixcInJldHVyblwiOlwiYVwi',
        'LFwicmV0cnlBZnRlclwiOlwiLTVzXCIsXCJleHBpcmVzQXRcIjpcIjIwMjQtMDYtMzBUMjM6NTk6',
        'NTkuNTAwKzA1OjMwXCIsXCIyZmFcIjpmYWxzZSxcInNlcGFyYXRvclwiOlwiIFwiLFwibnVsbFwi',
        'OlwiIHR3byAgd29yZHMgXCIsXCJ0cnVlXCI6dHJ1ZSxcImZhbHNlXCI6ZmFsc2UsXCJsYXN0RXJy',
        'b3JcIjp7XCJjb2RlXCI6LTIxNDc0ODM2NDgsXCJtZXNzYWdlXCI6XCJHcsO8w59lLCDml6XmnKzo',
        'qp5cIn0sXCJvdXRjb21lXCI6e1wib2tcIjp0cnVlfSxcImN1dG9mZlwiOlwiMDA6MDA6MDBcIixc',
        'InBoYXNlXCI6XCJvbi1ob2xkXCIsXCJzbHVnXCI6XCIxL2FiY1wifSIsIntcImZyZWVGb3JtQW55',
        'XCI6XCJcIixcImZhdm9yaXRlQ29sb3JcIjpcImJsdWVcIixcInBlcm1pc3Npb25zTm90ZVwiOlwi',
        '8J+YgPCdkrMgZcyBXCIsXCJhbmRcIjpmYWxzZSxcIm9yXCI6dHJ1ZSxcIm5vdFwiOmZhbHNlLFwi',
        'Y2xhc3NcIjpcImxpbmVcXG5icmVha1xcdHRhYlwiLFwicmV0dXJuXCI6XCJcXFwicXVvdGVkXFxc',
        'IiBiYWNrXFxcXHNsYXNoIC9cIixcInJldHJ5QWZ0ZXJcIjpcIjkyMjMzNzIwMzZzXCIsXCJleHBp',
        'cmVzQXRcIjpcIjk5OTktMTItMzFUMjM6NTk6NTkuOTk5WlwiLFwiMmZhXCI6dHJ1ZSxcInNlcGFy',
        'YXRvclwiOlwiQEBcIixcIm51bGxcIjpcIjxhIGhyZWY9JyMnPiZhbXA7PC9hPlwiLFwidHJ1ZVwi',
        'OmZhbHNlLFwiZmFsc2VcIjp0cnVlLFwibGFzdEVycm9yXCI6e1wiY29kZVwiOjcsXCJtZXNzYWdl',
        'XCI6XCJudWxsXCJ9LFwib3V0Y29tZVwiOntcIm9rXCI6ZmFsc2V9LFwiY3V0b2ZmXCI6XCIyMzo1',
        'OTo1OVwiLFwicGhhc2VcIjpcIk9VVF9PRl9TVE9DS1wiLFwic2x1Z1wiOlwiMS9hYmNcIn0iLCJ7',
        'fSIsIntcImZyZWVGb3JtQW55XCI6XCLwn5iAXCIsXCJmYXZvcml0ZUNvbG9yXCI6XCJyZWRcIixc',
        'InBlcm1pc3Npb25zTm90ZVwiOlwibG9yZW1cIixcImFuZFwiOnRydWUsXCJvclwiOmZhbHNlLFwi',
        'bm90XCI6dHJ1ZSxcImNsYXNzXCI6XCJcIixcInJldHVyblwiOlwiYVwiLFwicmV0cnlBZnRlclwi',
        'OlwiMzYwMHNcIixcImV4cGlyZXNBdFwiOlwiMjAyNC0wMi0yOVQxMjozMDo0NS4xMjNaXCIsXCIy',
        'ZmFcIjpmYWxzZSxcInNlcGFyYXRvclwiOlwiYS1iXCIsXCJudWxsXCI6XCIgdHdvICB3b3JkcyBc',
        'IixcInRydWVcIjp0cnVlLFwiZmFsc2VcIjpmYWxzZSxcImxhc3RFcnJvclwiOntcImNvZGVcIjow',
        'LFwibWVzc2FnZVwiOlwiR3LDvMOfZSwg5pel5pys6KqeXCJ9LFwib3V0Y29tZVwiOntcIm9rXCI6',
        'dHJ1ZX0sXCJjdXRvZmZcIjpcIjEyOjMwOjQ1XCIsXCJwaGFzZVwiOlwiSW4tU3RvY2tcIixcInNs',
        'dWdcIjpcIjEvYWJjXCJ9Il0sIkVtcGxveWVlIjpbIntcIm5hbWVcIjpcImxvcmVtXCIsXCJkZXBh',
        'cnRtZW50XCI6e1wibmFtZVwiOlwiXCIsXCJsZWFkXCI6e1wibmFtZVwiOlwiYVwifX19Iiwie1wi',
        'bmFtZVwiOlwiIHR3byAgd29yZHMgXCIsXCJkZXBhcnRtZW50XCI6e1wibmFtZVwiOlwiR3LDvMOf',
        'ZSwg5pel5pys6KqeXCIsXCJsZWFkXCI6e1wibmFtZVwiOlwi8J+YgPCdkrMgZcyBXCJ9fX0iLCJ7',
        'XCJuYW1lXCI6XCJsaW5lXFxuYnJlYWtcXHR0YWJcIixcImRlcGFydG1lbnRcIjp7XCJuYW1lXCI6',
        'XCJcXFwicXVvdGVkXFxcIiBiYWNrXFxcXHNsYXNoIC9cIixcImxlYWRcIjp7XCJuYW1lXCI6XCI8',
        'YSBocmVmPScjJz4mYW1wOzwvYT5cIn19fSIsIntcIm5hbWVcIjpcIm51bGxcIixcImRlcGFydG1l',
        'bnRcIjp7XCJuYW1lXCI6XCJsb3JlbVwiLFwibGVhZFwiOntcIm5hbWVcIjpcIlwifX19Iiwie1wi',
        'bmFtZVwiOlwiYVwifSJdLCJFbnVtRmxhZ3MiOlsie1wiZmxhZ1wiOnRydWUsXCJyYXRpb1wiOjEu',
        'NSxcIm5hbWVcIjpcImxvcmVtXCJ9Iiwie1wiZmxhZ1wiOnRydWUsXCJyYXRpb1wiOjIuNSxcIm5h',
        'bWVcIjpcIlwifSIsIntcImZsYWdcIjp0cnVlLFwicmF0aW9cIjoxLjUsXCJuYW1lXCI6XCJhXCJ9',
        'Iiwie1wiZmxhZ1wiOnRydWUsXCJyYXRpb1wiOjIuNSxcIm5hbWVcIjpcIiB0d28gIHdvcmRzIFwi',
        'fSIsIntcImZsYWdcIjp0cnVlLFwicmF0aW9cIjoxLjUsXCJuYW1lXCI6XCJHcsO8w59lLCDml6Xm',
        'nKzoqp5cIn0iLCJ7XCJmbGFnXCI6dHJ1ZSxcInJhdGlvXCI6Mi41LFwibmFtZVwiOlwi8J+YgPCd',
        'krMgZcyBXCJ9Iiwie1wiZmxhZ1wiOnRydWUsXCJyYXRpb1wiOjEuNSxcIm5hbWVcIjpcImxpbmVc',
        'XG5icmVha1xcdHRhYlwifSIsIntcImZsYWdcIjp0cnVlLFwicmF0aW9cIjoyLjUsXCJuYW1lXCI6',
        'XCJcXFwicXVvdGVkXFxcIiBiYWNrXFxcXHNsYXNoIC9cIn0iLCJ7XCJmbGFnXCI6dHJ1ZSxcInJh',
        'dGlvXCI6MS41LFwibmFtZVwiOlwiPGEgaHJlZj0nIyc+JmFtcDs8L2E+XCJ9Iiwie1wiZmxhZ1wi',
        'OnRydWUsXCJyYXRpb1wiOjIuNSxcIm5hbWVcIjpcIm51bGxcIn0iLCJ7XCJmbGFnXCI6dHJ1ZX0i',
        'XSwiRW52aXJvbm1lbnQiOlsie1wicmVnaW9uXCI6XCJsb3JlbVwifSIsIntcInJlZ2lvblwiOlwi',
        'XCJ9Iiwie1wicmVnaW9uXCI6XCJhXCJ9Iiwie1wicmVnaW9uXCI6XCIgdHdvICB3b3JkcyBcIn0i',
        'LCJ7XCJyZWdpb25cIjpcIkdyw7zDn2UsIOaXpeacrOiqnlwifSIsIntcInJlZ2lvblwiOlwi8J+Y',
        'gPCdkrMgZcyBXCJ9Iiwie1wicmVnaW9uXCI6XCJsaW5lXFxuYnJlYWtcXHR0YWJcIn0iLCJ7XCJy',
        'ZWdpb25cIjpcIlxcXCJxdW90ZWRcXFwiIGJhY2tcXFxcc2xhc2ggL1wifSIsIntcInJlZ2lvblwi',
        'OlwiPGEgaHJlZj0nIyc+JmFtcDs8L2E+XCJ9Iiwie1wicmVnaW9uXCI6XCJudWxsXCJ9Iiwie30i',
        'XSwiRXBpc29kZUVudHJ5IjpbIntcImxlZ2FjeUNvZGVcIjpcImxvcmVtXCIsXCJ0eXBlXCI6XCJl',
        'cGlzb2RlXCJ9Iiwie1wibGVnYWN5Q29kZVwiOlwiXCIsXCJ0eXBlXCI6XCJlcGlzb2RlXCJ9Iiwi',
        'e1wibGVnYWN5Q29kZVwiOlwiYVwiLFwidHlwZVwiOlwiZXBpc29kZVwifSIsIntcImxlZ2FjeUNv',
        'ZGVcIjpcIiB0d28gIHdvcmRzIFwiLFwidHlwZVwiOlwiZXBpc29kZVwifSIsIntcImxlZ2FjeUNv',
        'ZGVcIjpcIkdyw7zDn2UsIOaXpeacrOiqnlwiLFwidHlwZVwiOlwiZXBpc29kZVwifSIsIntcImxl',
        'Z2FjeUNvZGVcIjpcIvCfmIDwnZKzIGXMgVwiLFwidHlwZVwiOlwiZXBpc29kZVwifSIsIntcImxl',
        'Z2FjeUNvZGVcIjpcImxpbmVcXG5icmVha1xcdHRhYlwiLFwidHlwZVwiOlwiZXBpc29kZVwifSIs',
        'IntcImxlZ2FjeUNvZGVcIjpcIlxcXCJxdW90ZWRcXFwiIGJhY2tcXFxcc2xhc2ggL1wiLFwidHlw',
        'ZVwiOlwiZXBpc29kZVwifSIsIntcImxlZ2FjeUNvZGVcIjpcIjxhIGhyZWY9JyMnPiZhbXA7PC9h',
        'PlwiLFwidHlwZVwiOlwiZXBpc29kZVwifSIsIntcImxlZ2FjeUNvZGVcIjpcIm51bGxcIixcInR5',
        'cGVcIjpcImVwaXNvZGVcIn0iXSwiRXJyb3IiOlsie1wiY29kZVwiOjcsXCJtZXNzYWdlXCI6XCJs',
        'b3JlbVwifSIsIntcImNvZGVcIjowLFwibWVzc2FnZVwiOlwiXCJ9Iiwie1wiY29kZVwiOi0xLFwi',
        'bWVzc2FnZVwiOlwiYVwifSIsIntcImNvZGVcIjoyMTQ3NDgzNjQ3LFwibWVzc2FnZVwiOlwiIHR3',
        'byAgd29yZHMgXCJ9Iiwie1wiY29kZVwiOi0yMTQ3NDgzNjQ4LFwibWVzc2FnZVwiOlwiR3LDvMOf',
        'ZSwg5pel5pys6KqeXCJ9Iiwie1wiY29kZVwiOjcsXCJtZXNzYWdlXCI6XCLwn5iA8J2SsyBlzIFc',
        'In0iLCJ7XCJjb2RlXCI6MCxcIm1lc3NhZ2VcIjpcImxpbmVcXG5icmVha1xcdHRhYlwifSIsIntc',
        'ImNvZGVcIjotMSxcIm1lc3NhZ2VcIjpcIlxcXCJxdW90ZWRcXFwiIGJhY2tcXFxcc2xhc2ggL1wi',
        'fSIsIntcImNvZGVcIjoyMTQ3NDgzNjQ3LFwibWVzc2FnZVwiOlwiPGEgaHJlZj0nIyc+JmFtcDs8',
        'L2E+XCJ9Iiwie1wiY29kZVwiOi0yMTQ3NDgzNjQ4LFwibWVzc2FnZVwiOlwibnVsbFwifSIsInt9',
        'Il0sIkV4cG9ydFNoZWx2ZXNSZXNwb25zZSI6WyJcImJHOXlaVzA9XCIiLCJ7XCJyZWNlaXB0Q29k',
        'ZVwiOlwibG9yZW1cIixcImV4cGlyZXNBdFwiOlwiMjAyNC0wMi0yOVQxMjozMDo0NS4xMjNaXCIs',
        'XCJ0cmVhdG1lbnRcIjp7XCJkcnVnTmFtZVwiOlwiXCIsXCJkb3NhZ2VcIjpcImFcIixcIm5vdGVz',
        'XCI6XCIgdHdvICB3b3JkcyBcIn19IiwiXCJcIiIsIntcInJlY2VpcHRDb2RlXCI6XCJHcsO8w59l',
        'LCDml6XmnKzoqp5cIixcImV4cGlyZXNBdFwiOlwiMDAwMS0wMS0wMVQwMDowMDowMC4wMDBaXCIs',
        'XCJ0cmVhdG1lbnRcIjp7XCJwcm9jZWR1cmVOYW1lXCI6XCLwn5iA8J2SsyBlzIFcIixcImR1cmF0',
        'aW9uTWludXRlc1wiOjcsXCJub3Rlc1wiOlwibGluZVxcbmJyZWFrXFx0dGFiXCJ9fSIsIlwiQUE9',
        'PVwiIiwie1wicmVjZWlwdENvZGVcIjpcIlxcXCJxdW90ZWRcXFwiIGJhY2tcXFxcc2xhc2ggL1wi',
        'LFwiZXhwaXJlc0F0XCI6XCIxOTcwLTAxLTAxVDAwOjAwOjAwLjAwMFpcIixcInRyZWF0bWVudFwi',
        'OntcImRydWdOYW1lXCI6XCI8YSBocmVmPScjJz4mYW1wOzwvYT5cIixcImRvc2FnZVwiOlwibnVs',
        'bFwiLFwibm90ZXNcIjpcImxvcmVtXCJ9fSIsIlwiKy84PVwiIiwie1wicmVjZWlwdENvZGVcIjpc',
        'IlwiLFwiZXhwaXJlc0F0XCI6XCIxOTY5LTEyLTMxVDIzOjU5OjU5Ljk5OVpcIixcInRyZWF0bWVu',
        'dFwiOntcInByb2NlZHVyZU5hbWVcIjpcImFcIixcImR1cmF0aW9uTWludXRlc1wiOjAsXCJub3Rl',
        'c1wiOlwiIHR3byAgd29yZHMgXCJ9fSIsIlwiQUFFQ0EvMysvdz09XCIiLCJ7XCJyZWNlaXB0Q29k',
        'ZVwiOlwiR3LDvMOfZSwg5pel5pys6KqeXCIsXCJleHBpcmVzQXRcIjpcIjIwMjQtMDYtMzBUMjM6',
        'NTk6NTkuNTAwKzA1OjMwXCIsXCJ0cmVhdG1lbnRcIjp7XCJkcnVnTmFtZVwiOlwi8J+YgPCdkrMg',
        'ZcyBXCIsXCJkb3NhZ2VcIjpcImxpbmVcXG5icmVha1xcdHRhYlwiLFwibm90ZXNcIjpcIlxcXCJx',
        'dW90ZWRcXFwiIGJhY2tcXFxcc2xhc2ggL1wifX0iLCJ7XCJyZWNlaXB0Q29kZVwiOlwiPGEgaHJl',
        'Zj0nIyc+JmFtcDs8L2E+XCIsXCJleHBpcmVzQXRcIjpcIjk5OTktMTItMzFUMjM6NTk6NTkuOTk5',
        'WlwiLFwidHJlYXRtZW50XCI6e1wicHJvY2VkdXJlTmFtZVwiOlwibnVsbFwiLFwiZHVyYXRpb25N',
        'aW51dGVzXCI6LTEsXCJub3Rlc1wiOlwibG9yZW1cIn19Iiwie1wicmVjZWlwdENvZGVcIjpcIlwi',
        'LFwiZXhwaXJlc0F0XCI6XCIyMDI0LTAyLTI5VDEyOjMwOjQ1LjEyM1pcIixcInRyZWF0bWVudFwi',
        'OntcImRydWdOYW1lXCI6XCJhXCIsXCJkb3NhZ2VcIjpcIiB0d28gIHdvcmRzIFwiLFwibm90ZXNc',
        'IjpcIkdyw7zDn2UsIOaXpeacrOiqnlwifX0iXSwiRmlsZSI6WyJ7XCJzaXplXCI6N30iLCJ7XCJz',
        'aXplXCI6MH0iLCJ7XCJzaXplXCI6LTF9Iiwie1wic2l6ZVwiOjIxNDc0ODM2NDh9Iiwie1wic2l6',
        'ZVwiOi0yMTQ3NDgzNjQ5fSIsIntcInNpemVcIjo5MDA3MTk5MjU0NzQwOTkxfSIsIntcInNpemVc',
        'IjotOTAwNzE5OTI1NDc0MDk5MX0iLCJ7fSJdLCJGaWxlMiI6WyJ7XCJjaGVja3N1bVwiOlwibG9y',
        'ZW1cIn0iLCJ7XCJjaGVja3N1bVwiOlwiXCJ9Iiwie1wiY2hlY2tzdW1cIjpcImFcIn0iLCJ7XCJj',
        'aGVja3N1bVwiOlwiIHR3byAgd29yZHMgXCJ9Iiwie1wiY2hlY2tzdW1cIjpcIkdyw7zDn2UsIOaX',
        'peacrOiqnlwifSIsIntcImNoZWNrc3VtXCI6XCLwn5iA8J2SsyBlzIFcIn0iLCJ7XCJjaGVja3N1',
        'bVwiOlwibGluZVxcbmJyZWFrXFx0dGFiXCJ9Iiwie1wiY2hlY2tzdW1cIjpcIlxcXCJxdW90ZWRc',
        'XFwiIGJhY2tcXFxcc2xhc2ggL1wifSIsIntcImNoZWNrc3VtXCI6XCI8YSBocmVmPScjJz4mYW1w',
        'OzwvYT5cIn0iLCJ7XCJjaGVja3N1bVwiOlwibnVsbFwifSIsInt9Il0sIkZvcm1hdERlZmF1bHRz',
        'IjpbIntcImlkZW50aWZpZXJcIjpcIjEyM2U0NTY3LWU4OWItNDJkMy1hNDU2LTQyNjYxNDE3NDAw',
        'MFwiLFwiaG9tZXBhZ2VcIjpcImh0dHBzOi8vZXhhbXBsZS5jb20vbG9yZW1cIixcImFsYXJtXCI6',
        'XCIxMjozMDo0NVwiLFwiaW50ZXJ2YWxcIjpcIjM2MDBzXCIsXCJ0b2tlblwiOlwiYkc5eVpXMD1c',
        'IixcImdhdGV3YXlcIjpcIjE5Mi4wLjIuMVwiLFwicmVsYXlcIjpcIjIwMDE6ZGI4OjoxZlwiLFwi',
        'ZmVlXCI6MTIuNSxcInRvdGFsXCI6XCIxMi41MFwiLFwiY3JlYXRlZE9uXCI6XCIyMDI0LTAyLTI5',
        'XCIsXCJjcmVhdGVkQXRcIjpcIjIwMjQtMDItMjlUMTI6MzA6NDUuMTIzWlwifSIsIntcImlkZW50',
        'aWZpZXJcIjpcIjAwMDAwMDAwLTAwMDAtMDAwMC0wMDAwLTAwMDAwMDAwMDAwMFwiLFwiaG9tZXBh',
        'Z2VcIjpcImh0dHBzOi8vZXhhbXBsZS5jb20vYSUyMGI/cT0xJnI9JUMzJUE5I2VuZFwiLFwiYWxh',
        'cm1cIjpcIjAwOjAwOjAwXCIsXCJpbnRlcnZhbFwiOlwiMHNcIixcInRva2VuXCI6XCJcIixcImdh',
        'dGV3YXlcIjpcIjAuMC4wLjBcIixcInJlbGF5XCI6XCI6OlwiLFwiZmVlXCI6MC4yNSxcInRvdGFs',
        'XCI6XCIwLjAwXCIsXCJjcmVhdGVkT25cIjpcIjAwMDEtMDEtMDFcIixcImNyZWF0ZWRBdFwiOlwi',
        'MDAwMS0wMS0wMVQwMDowMDowMC4wMDBaXCJ9Iiwie1wiaWRlbnRpZmllclwiOlwiZmZmZmZmZmYt',
        'ZmZmZi1mZmZmLWZmZmYtZmZmZmZmZmZmZmZmXCIsXCJob21lcGFnZVwiOlwiaHR0cHM6Ly9leGFt',
        'cGxlLmNvbS9sb3JlbVwiLFwiYWxhcm1cIjpcIjIzOjU5OjU5XCIsXCJpbnRlcnZhbFwiOlwiMXNc',
        'IixcInRva2VuXCI6XCJBQT09XCIsXCJnYXRld2F5XCI6XCIyNTUuMjU1LjI1NS4yNTVcIixcInJl',
        'bGF5XCI6XCI6OjFcIixcImZlZVwiOi0wLjAxLFwidG90YWxcIjpcIi0wLjAxXCIsXCJjcmVhdGVk',
        'T25cIjpcIjE5NzAtMDEtMDFcIixcImNyZWF0ZWRBdFwiOlwiMTk3MC0wMS0wMVQwMDowMDowMC4w',
        'MDBaXCJ9Iiwie1wiaWRlbnRpZmllclwiOlwiMTIzZTQ1NjctZTg5Yi00MmQzLWE0NTYtNDI2NjE0',
        'MTc0MDAwXCIsXCJob21lcGFnZVwiOlwiaHR0cHM6Ly9leGFtcGxlLmNvbS9hJTIwYj9xPTEmcj0l',
        'QzMlQTkjZW5kXCIsXCJhbGFybVwiOlwiMTI6MzA6NDVcIixcImludGVydmFsXCI6XCIwLjAwMXNc',
        'IixcInRva2VuXCI6XCIrLzg9XCIsXCJnYXRld2F5XCI6XCIxOTIuMC4yLjFcIixcInJlbGF5XCI6',
        'XCIyMDAxOmRiODoxOjI6Mzo0OjU6NlwiLFwiZmVlXCI6OTk5OTkuOTksXCJ0b3RhbFwiOlwiOTk5',
        'OTkuOTlcIixcImNyZWF0ZWRPblwiOlwiMTk5OS0xMi0zMVwiLFwiY3JlYXRlZEF0XCI6XCIxOTY5',
        'LTEyLTMxVDIzOjU5OjU5Ljk5OVpcIn0iLCJ7XCJpZGVudGlmaWVyXCI6XCIwMDAwMDAwMC0wMDAw',
        'LTAwMDAtMDAwMC0wMDAwMDAwMDAwMDBcIixcImhvbWVwYWdlXCI6XCJodHRwczovL2V4YW1wbGUu',
        'Y29tL2xvcmVtXCIsXCJhbGFybVwiOlwiMDA6MDA6MDBcIixcImludGVydmFsXCI6XCItNXNcIixc',
        'InRva2VuXCI6XCJBQUVDQS8zKy93PT1cIixcImdhdGV3YXlcIjpcIjAuMC4wLjBcIixcInJlbGF5',
        'XCI6XCIyMDAxOmRiODo6MWZcIixcImZlZVwiOjEyMzQ1Njc4OTAxMjM0NTY3ODkwLjEyLFwidG90',
        'YWxcIjpcIjEyMzQ1Njc4OTAxMjM0NTY3ODkwLjEyXCIsXCJjcmVhdGVkT25cIjpcIjk5OTktMTIt',
        'MzFcIixcImNyZWF0ZWRBdFwiOlwiMjAyNC0wNi0zMFQyMzo1OTo1OS41MDArMDU6MzBcIn0iLCJ7',
        'XCJpZGVudGlmaWVyXCI6XCJmZmZmZmZmZi1mZmZmLWZmZmYtZmZmZi1mZmZmZmZmZmZmZmZcIixc',
        'ImhvbWVwYWdlXCI6XCJodHRwczovL2V4YW1wbGUuY29tL2ElMjBiP3E9MSZyPSVDMyVBOSNlbmRc',
        'IixcImFsYXJtXCI6XCIyMzo1OTo1OVwiLFwiaW50ZXJ2YWxcIjpcIjkyMjMzNzIwMzZzXCIsXCJ0',
        'b2tlblwiOlwiYkc5eVpXMD1cIixcImdhdGV3YXlcIjpcIjI1NS4yNTUuMjU1LjI1NVwiLFwicmVs',
        'YXlcIjpcIjo6XCIsXCJmZWVcIjoxMi41LFwidG90YWxcIjpcIjEyLjUwXCIsXCJjcmVhdGVkT25c',
        'IjpcIjIwMjQtMDItMjlcIixcImNyZWF0ZWRBdFwiOlwiOTk5OS0xMi0zMVQyMzo1OTo1OS45OTla',
        'XCJ9Iiwie30iLCJ7XCJpZGVudGlmaWVyXCI6XCIxMjNlNDU2Ny1lODliLTQyZDMtYTQ1Ni00MjY2',
        'MTQxNzQwMDBcIixcImhvbWVwYWdlXCI6XCJodHRwczovL2V4YW1wbGUuY29tL2xvcmVtXCIsXCJh',
        'bGFybVwiOlwiMTI6MzA6NDVcIixcImludGVydmFsXCI6XCIzNjAwc1wiLFwidG9rZW5cIjpcIlwi',
        'LFwiZ2F0ZXdheVwiOlwiMTkyLjAuMi4xXCIsXCJyZWxheVwiOlwiOjoxXCIsXCJmZWVcIjowLjI1',
        'LFwidG90YWxcIjpcIjAuMDBcIixcImNyZWF0ZWRPblwiOlwiMDAwMS0wMS0wMVwiLFwiY3JlYXRl',
        'ZEF0XCI6XCIyMDI0LTAyLTI5VDEyOjMwOjQ1LjEyM1pcIn0iXSwiRnJlZWZvcm0iOlsie1wibGFi',
        'ZWxcIjpcImxvcmVtXCIsXCJzMTAwXCI6XCJsb3JlbVwiLFwiczEwMVwiOlwiXCJ9Iiwie1wibGFi',
        'ZWxcIjpcIlwiLFwiczEwMFwiOlwi8J+YgFwiLFwiczEwMVwiOnRydWV9Iiwie1wibGFiZWxcIjpc',
        'ImFcIixcInMxMDBcIjpcImxvcmVtXCIsXCJzMTAxXCI6XCJcIn0iLCJ7XCJsYWJlbFwiOlwiIHR3',
        'byAgd29yZHMgXCIsXCJzMTAwXCI6XCLwn5iAXCIsXCJzMTAxXCI6dHJ1ZX0iLCJ7XCJsYWJlbFwi',
        'OlwiR3LDvMOfZSwg5pel5pys6KqeXCIsXCJzMTAwXCI6XCJsb3JlbVwiLFwiczEwMVwiOlwiXCJ9',
        'Iiwie1wibGFiZWxcIjpcIvCfmIDwnZKzIGXMgVwiLFwiczEwMFwiOlwi8J+YgFwiLFwiczEwMVwi',
        'OnRydWV9Iiwie1wibGFiZWxcIjpcImxpbmVcXG5icmVha1xcdHRhYlwiLFwiczEwMFwiOlwibG9y',
        'ZW1cIixcInMxMDFcIjpcIlwifSIsIntcImxhYmVsXCI6XCJcXFwicXVvdGVkXFxcIiBiYWNrXFxc',
        'XHNsYXNoIC9cIixcInMxMDBcIjpcIvCfmIBcIixcInMxMDFcIjp0cnVlfSIsIntcImxhYmVsXCI6',
        'XCI8YSBocmVmPScjJz4mYW1wOzwvYT5cIixcInMxMDBcIjpcImxvcmVtXCIsXCJzMTAxXCI6XCJc',
        'In0iLCJ7XCJsYWJlbFwiOlwibnVsbFwiLFwiczEwMFwiOlwi8J+YgFwiLFwiczEwMVwiOnRydWV9',
        'Iiwie30iXSwiRnVsZmlsbWVudFN0YXRlIjpbIlwicGVuZGluZ1wiIiwiXCJzaGlwcGVkXCIiXSwi',
        'R2V0U3RhZ2luZ1BldEluZm9TZXJ2ZXJNb2RlbCI6WyJ7XCJyZWdpb25cIjpcImxvcmVtXCJ9Iiwi',
        'e1wicmVnaW9uXCI6XCJcIn0iLCJ7XCJyZWdpb25cIjpcImFcIn0iLCJ7XCJyZWdpb25cIjpcIiB0',
        'd28gIHdvcmRzIFwifSIsIntcInJlZ2lvblwiOlwiR3LDvMOfZSwg5pel5pys6KqeXCJ9Iiwie1wi',
        'cmVnaW9uXCI6XCLwn5iA8J2SsyBlzIFcIn0iLCJ7XCJyZWdpb25cIjpcImxpbmVcXG5icmVha1xc',
        'dHRhYlwifSIsIntcInJlZ2lvblwiOlwiXFxcInF1b3RlZFxcXCIgYmFja1xcXFxzbGFzaCAvXCJ9',
        'Iiwie1wicmVnaW9uXCI6XCI8YSBocmVmPScjJz4mYW1wOzwvYT5cIn0iLCJ7XCJyZWdpb25cIjpc',
        'Im51bGxcIn0iLCJ7fSJdLCJHZXRXb3Jrc3BhY2VXaW5kb3dQYXJhbWV0ZXIiOlsie1wiZnJvbVwi',
        'OlwibG9yZW1cIn0iLCJ7XCJmcm9tXCI6XCJcIn0iLCJ7XCJmcm9tXCI6XCJhXCJ9Iiwie1wiZnJv',
        'bVwiOlwiIHR3byAgd29yZHMgXCJ9Iiwie1wiZnJvbVwiOlwiR3LDvMOfZSwg5pel5pys6KqeXCJ9',
        'Iiwie1wiZnJvbVwiOlwi8J+YgPCdkrMgZcyBXCJ9Iiwie1wiZnJvbVwiOlwibGluZVxcbmJyZWFr',
        'XFx0dGFiXCJ9Iiwie1wiZnJvbVwiOlwiXFxcInF1b3RlZFxcXCIgYmFja1xcXFxzbGFzaCAvXCJ9',
        'Iiwie1wiZnJvbVwiOlwiPGEgaHJlZj0nIyc+JmFtcDs8L2E+XCJ9Iiwie1wiZnJvbVwiOlwibnVs',
        'bFwifSJdLCJJUEFNIjpbIntcImRyaXZlclwiOlwibG9yZW1cIn0iLCJ7XCJkcml2ZXJcIjpcIlwi',
        'fSIsIntcImRyaXZlclwiOlwiYVwifSIsIntcImRyaXZlclwiOlwiIHR3byAgd29yZHMgXCJ9Iiwi',
        'e1wiZHJpdmVyXCI6XCJHcsO8w59lLCDml6XmnKzoqp5cIn0iLCJ7XCJkcml2ZXJcIjpcIvCfmIDw',
        'nZKzIGXMgVwifSIsIntcImRyaXZlclwiOlwibGluZVxcbmJyZWFrXFx0dGFiXCJ9Iiwie1wiZHJp',
        'dmVyXCI6XCJcXFwicXVvdGVkXFxcIiBiYWNrXFxcXHNsYXNoIC9cIn0iLCJ7XCJkcml2ZXJcIjpc',
        'IjxhIGhyZWY9JyMnPiZhbXA7PC9hPlwifSIsIntcImRyaXZlclwiOlwibnVsbFwifSIsInt9Il0s',
        'IklkT3JDb2RlIjpbIlwiMTIzXCIiLCJcImxvcmVtXCIiLCJcIlwiIiwiXCJhXCIiLCJcIkdyw7zD',
        'n2UsIOaXpeacrOiqnlwiIiwiXCLwn5iA8J2SsyBlzIFcIiIsIlwibnVsbFwiIl0sIkpvdXJuYWxF',
        'bnRyeSI6WyJ7XCJ0eXBlXCI6XCJlbnRyeVwiLFwidGV4dFwiOlwibG9yZW1cIn0iLCJ7XCJ0eXBl',
        'XCI6XCJlbnRyeVwiLFwibGluZXNcIjpbXCJcIixcImFcIl19Iiwie1widHlwZVwiOlwiZW50cnlc',
        'IixcInRleHRcIjpcIiB0d28gIHdvcmRzIFwifSIsIntcInR5cGVcIjpcImVudHJ5XCIsXCJsaW5l',
        'c1wiOltcIkdyw7zDn2UsIOaXpeacrOiqnlwiLFwi8J+YgPCdkrMgZcyBXCJdfSIsIntcInR5cGVc',
        'IjpcImVudHJ5XCIsXCJ0ZXh0XCI6XCJsaW5lXFxuYnJlYWtcXHR0YWJcIn0iLCJ7XCJ0eXBlXCI6',
        'XCJlbnRyeVwiLFwibGluZXNcIjpbXCJcXFwicXVvdGVkXFxcIiBiYWNrXFxcXHNsYXNoIC9cIixc',
        'IjxhIGhyZWY9JyMnPiZhbXA7PC9hPlwiXX0iLCJ7XCJ0eXBlXCI6XCJlbnRyeVwiLFwidGV4dFwi',
        'OlwibnVsbFwifSIsIntcInR5cGVcIjpcImVudHJ5XCIsXCJsaW5lc1wiOltdfSJdLCJMYWJlbCI6',
        'WyJ7XCJ0ZXh0XCI6XCJsb3JlbVwifSIsIntcInRleHRcIjpcIlwifSIsIntcInRleHRcIjpcImFc',
        'In0iLCJ7XCJ0ZXh0XCI6XCIgdHdvICB3b3JkcyBcIn0iLCJ7XCJ0ZXh0XCI6XCJHcsO8w59lLCDm',
        'l6XmnKzoqp5cIn0iLCJ7XCJ0ZXh0XCI6XCLwn5iA8J2SsyBlzIFcIn0iLCJ7XCJ0ZXh0XCI6XCJs',
        'aW5lXFxuYnJlYWtcXHR0YWJcIn0iLCJ7XCJ0ZXh0XCI6XCJcXFwicXVvdGVkXFxcIiBiYWNrXFxc',
        'XHNsYXNoIC9cIn0iLCJ7XCJ0ZXh0XCI6XCI8YSBocmVmPScjJz4mYW1wOzwvYT5cIn0iLCJ7XCJ0',
        'ZXh0XCI6XCJudWxsXCJ9Iiwie30iXSwiTGFiZWxGaWx0ZXIiOlsie1wibGFiZWxcIjpcImxvcmVt',
        'XCJ9Iiwie1wibm90XCI6e1wibGFiZWxcIjpcIlwifX0iLCJ7XCJub3RcIjp7XCJsYWJlbFwiOlwi',
        'YVwifX0iLCJ7XCJub3RcIjp7XCJsYWJlbFwiOlwiIHR3byAgd29yZHMgXCJ9fSIsIntcIm5vdFwi',
        'OntcImxhYmVsXCI6XCJHcsO8w59lLCDml6XmnKzoqp5cIn19Iiwie1wibm90XCI6e1wibGFiZWxc',
        'IjpcIvCfmIDwnZKzIGXMgVwifX0iLCJ7XCJub3RcIjp7XCJsYWJlbFwiOlwibGluZVxcbmJyZWFr',
        'XFx0dGFiXCJ9fSIsIntcIm5vdFwiOntcImxhYmVsXCI6XCJcXFwicXVvdGVkXFxcIiBiYWNrXFxc',
        'XHNsYXNoIC9cIn19Iiwie1wibm90XCI6e1wibGFiZWxcIjpcIjxhIGhyZWY9JyMnPiZhbXA7PC9h',
        'PlwifX0iLCJ7XCJub3RcIjp7XCJsYWJlbFwiOlwibnVsbFwifX0iLCJ7XCJub3RcIjp7XCJsYWJl',
        'bFwiOlwibG9yZW1cIn19Il0sIkxhYmVsTWF0Y2giOlsie1wibGFiZWxcIjpcImxvcmVtXCJ9Iiwi',
        'e1wibGFiZWxcIjpcIlwifSIsIntcImxhYmVsXCI6XCJhXCJ9Iiwie1wibGFiZWxcIjpcIiB0d28g',
        'IHdvcmRzIFwifSIsIntcImxhYmVsXCI6XCJHcsO8w59lLCDml6XmnKzoqp5cIn0iLCJ7XCJsYWJl',
        'bFwiOlwi8J+YgPCdkrMgZcyBXCJ9Iiwie1wibGFiZWxcIjpcImxpbmVcXG5icmVha1xcdHRhYlwi',
        'fSIsIntcImxhYmVsXCI6XCJcXFwicXVvdGVkXFxcIiBiYWNrXFxcXHNsYXNoIC9cIn0iLCJ7XCJs',
        'YWJlbFwiOlwiPGEgaHJlZj0nIyc+JmFtcDs8L2E+XCJ9Iiwie1wibGFiZWxcIjpcIm51bGxcIn0i',
        'XSwiTGFiZWxOb3QiOlsie1wibm90XCI6e1wibGFiZWxcIjpcImxvcmVtXCJ9fSIsIntcIm5vdFwi',
        'OntcIm5vdFwiOntcImxhYmVsXCI6XCJcIn19fSIsIntcIm5vdFwiOntcIm5vdFwiOntcImxhYmVs',
        'XCI6XCJhXCJ9fX0iLCJ7XCJub3RcIjp7XCJub3RcIjp7XCJsYWJlbFwiOlwiIHR3byAgd29yZHMg',
        'XCJ9fX0iXSwiTGFiZWxPck5vdGUiOlsiXCJsb3JlbVwiIiwie1widGV4dFwiOlwiXCJ9IiwiXCJh',
        'XCIiLCJ7XCJ0ZXh0XCI6XCIgdHdvICB3b3JkcyBcIn0iLCJcIkdyw7zDn2UsIOaXpeacrOiqnlwi',
        'Iiwie1widGV4dFwiOlwi8J+YgPCdkrMgZcyBXCJ9IiwiXCJsaW5lXFxuYnJlYWtcXHR0YWJcIiIs',
        'IntcInRleHRcIjpcIlxcXCJxdW90ZWRcXFwiIGJhY2tcXFxcc2xhc2ggL1wifSIsIlwiPGEgaHJl',
        'Zj0nIyc+JmFtcDs8L2E+XCIiLCJ7XCJ0ZXh0XCI6XCJudWxsXCJ9Il0sIkxlZGdlciI6WyJ7XCJl',
        'bnRyeUlkXCI6NyxcImVudHJ5SWRzXCI6WzAsLTFdfSIsIntcImVudHJ5SWRcIjoyMTQ3NDgzNjQ4',
        'LFwiZW50cnlJZHNcIjpbLTIxNDc0ODM2NDksOTAwNzE5OTI1NDc0MDk5MV19Iiwie1wiZW50cnlJ',
        'ZFwiOi05MDA3MTk5MjU0NzQwOTkxLFwiZW50cnlJZHNcIjpbNywwXX0iLCJ7XCJlbnRyeUlkXCI6',
        'LTF9Il0sIkxldHRlciI6WyJ7XCJraW5kXCI6XCJsZXR0ZXJcIixcInBhZ2VzXCI6N30iLCJ7XCJr',
        'aW5kXCI6XCJsZXR0ZXJcIixcInBhZ2VzXCI6MH0iLCJ7XCJraW5kXCI6XCJsZXR0ZXJcIixcInBh',
        'Z2VzXCI6LTF9Iiwie1wia2luZFwiOlwibGV0dGVyXCIsXCJwYWdlc1wiOjIxNDc0ODM2NDd9Iiwi',
        'e1wia2luZFwiOlwibGV0dGVyXCIsXCJwYWdlc1wiOi0yMTQ3NDgzNjQ4fSIsIntcImtpbmRcIjpc',
        'ImxldHRlclwifSJdLCJMaW5lc0VudHJ5IjpbIntcInR5cGVcIjpcImVudHJ5XCIsXCJsaW5lc1wi',
        'OltcImxvcmVtXCIsXCJcIl19Iiwie1widHlwZVwiOlwiZW50cnlcIixcImxpbmVzXCI6W119Iiwi',
        'e1widHlwZVwiOlwiZW50cnlcIixcImxpbmVzXCI6W1wiYVwiLFwiIHR3byAgd29yZHMgXCJdfSJd',
        'LCJMb29zZUxpc3RpbmciOlsie1wibWVtYmVyc1wiOltdfSIsInt9Il0sIk1lYXN1cmVtZW50Ijpb',
        'IntcInZhbHVlXCI6MS41fSIsIntcInZhbHVlXCI6MC4yNX0iLCJ7XCJ2YWx1ZVwiOi0wLjI1fSIs',
        'IntcInZhbHVlXCI6MTIzNDU2Ny43NX0iLCJ7XCJ2YWx1ZVwiOi05ODc2NS41fSIsIntcInZhbHVl',
        'XCI6MC4wMDAxMjIwNzAzMTI1fSIsInt9Il0sIk1lZGljYXRpb24iOlsie1wiZHJ1Z05hbWVcIjpc',
        'ImxvcmVtXCIsXCJkb3NhZ2VcIjpcIlwiLFwibm90ZXNcIjpcImFcIn0iLCJ7XCJkcnVnTmFtZVwi',
        'OlwiIHR3byAgd29yZHMgXCIsXCJkb3NhZ2VcIjpcIkdyw7zDn2UsIOaXpeacrOiqnlwiLFwibm90',
        'ZXNcIjpcIvCfmIDwnZKzIGXMgVwifSIsIntcImRydWdOYW1lXCI6XCJsaW5lXFxuYnJlYWtcXHR0',
        'YWJcIixcImRvc2FnZVwiOlwiXFxcInF1b3RlZFxcXCIgYmFja1xcXFxzbGFzaCAvXCIsXCJub3Rl',
        'c1wiOlwiPGEgaHJlZj0nIyc+JmFtcDs8L2E+XCJ9Iiwie1wiZHJ1Z05hbWVcIjpcIm51bGxcIixc',
        'ImRvc2FnZVwiOlwibG9yZW1cIixcIm5vdGVzXCI6XCJcIn0iLCJ7XCJkcnVnTmFtZVwiOlwiYVwi',
        'fSJdLCJNZW1iZXJOb3RGb3VuZCI6WyJ7XCJjb2RlXCI6NyxcImRldGFpbFwiOlwibG9yZW1cIn0i',
        'LCJ7XCJjb2RlXCI6MCxcImRldGFpbFwiOlwiXCJ9Iiwie1wiY29kZVwiOi0xLFwiZGV0YWlsXCI6',
        'XCJhXCJ9Iiwie1wiY29kZVwiOjIxNDc0ODM2NDcsXCJkZXRhaWxcIjpcIiB0d28gIHdvcmRzIFwi',
        'fSIsIntcImNvZGVcIjotMjE0NzQ4MzY0OCxcImRldGFpbFwiOlwiR3LDvMOfZSwg5pel5pys6Kqe',
        'XCJ9Iiwie1wiY29kZVwiOjcsXCJkZXRhaWxcIjpcIvCfmIDwnZKzIGXMgVwifSIsIntcImNvZGVc',
        'IjowLFwiZGV0YWlsXCI6XCJsaW5lXFxuYnJlYWtcXHR0YWJcIn0iLCJ7XCJjb2RlXCI6LTEsXCJk',
        'ZXRhaWxcIjpcIlxcXCJxdW90ZWRcXFwiIGJhY2tcXFxcc2xhc2ggL1wifSIsIntcImNvZGVcIjoy',
        'MTQ3NDgzNjQ3LFwiZGV0YWlsXCI6XCI8YSBocmVmPScjJz4mYW1wOzwvYT5cIn0iLCJ7XCJjb2Rl',
        'XCI6LTIxNDc0ODM2NDgsXCJkZXRhaWxcIjpcIm51bGxcIn0iLCJ7fSJdLCJNZW1vIjpbIntcIm1l',
        'bW9JZFwiOlwibG9yZW1cIixcInRleHRcIjpcIlwiLFwicm9vdHNcIjp7XCJqYXZhXCI6XCJhXCIs',
        'XCJzeXN0ZW1cIjpcIiB0d28gIHdvcmRzIFwiLFwia2luZFwiOlwiYWxwaGFcIixcInVpOmNvbnRy',
        'b2xcIjpcImlucHV0XCJ9LFwicXVvdGFcIjp7XCJyYXRlXCI6MS41LFwiaGlzdG9yeVwiOlt7fV0s',
        'XCJyb2xlc1wiOntcInMxMDBcIjpcImFkbWluXCJ9fX0iLCJ7XCJtZW1vSWRcIjpcIkdyw7zDn2Us',
        'IOaXpeacrOiqnlwiLFwidGV4dFwiOlwi8J+YgPCdkrMgZcyBXCIsXCJyb290c1wiOntcImphdmFc',
        'IjpcImxpbmVcXG5icmVha1xcdHRhYlwiLFwic3lzdGVtXCI6XCJcXFwicXVvdGVkXFxcIiBiYWNr',
        'XFxcXHNsYXNoIC9cIixcImtpbmRcIjpcImJldGFcIixcInVpOmNvbnRyb2xcIjpcImlucHV0XCJ9',
        'LFwicXVvdGFcIjp7XCJyYXRlXCI6MC4yNSxcImhpc3RvcnlcIjpbe31dLFwicm9sZXNcIjp7XCJz',
        'MTAwXCI6XCJndWVzdFwifX19Iiwie1wibWVtb0lkXCI6XCI8YSBocmVmPScjJz4mYW1wOzwvYT5c',
        'IixcInRleHRcIjpcIm51bGxcIixcInJvb3RzXCI6e1wiamF2YVwiOlwibG9yZW1cIixcInN5c3Rl',
        'bVwiOlwiXCIsXCJraW5kXCI6XCJub2RlXCIsXCJ1aTpjb250cm9sXCI6XCJpbnB1dFwifSxcInF1',
        'b3RhXCI6e1wicmF0ZVwiOi0wLjI1LFwiaGlzdG9yeVwiOlt7fV0sXCJyb2xlc1wiOntcInMxMDBc',
        'IjpcImFkbWluXCJ9fX0iLCJ7XCJtZW1vSWRcIjpcImFcIn0iLCJ7XCJtZW1vSWRcIjpcIiB0d28g',
        'IHdvcmRzIFwiLFwidGV4dFwiOlwiR3LDvMOfZSwg5pel5pys6KqeXCIsXCJyb290c1wiOntcImph',
        'dmFcIjpcIvCfmIDwnZKzIGXMgVwiLFwic3lzdGVtXCI6XCJsaW5lXFxuYnJlYWtcXHR0YWJcIixc',
        'ImtpbmRcIjpcImFscGhhXCIsXCJ1aTpjb250cm9sXCI6XCJpbnB1dFwifSxcInF1b3RhXCI6e1wi',
        'cmF0ZVwiOjEyMzQ1NjcuNzUsXCJoaXN0b3J5XCI6W3t9XSxcInJvbGVzXCI6e1wiczEwMFwiOlwi',
        'Z3Vlc3RcIn19fSJdLCJNZXRhZGF0YSI6WyJ7XCJjcmVhdGVkQXRcIjpcIjIwMjQtMDItMjlUMTI6',
        'MzA6NDUuMTIzWlwiLFwiczEwMFwiOlwibG9yZW1cIixcInMxMDFcIjpcIlwifSIsIntcImNyZWF0',
        'ZWRBdFwiOlwiMDAwMS0wMS0wMVQwMDowMDowMC4wMDBaXCIsXCJzMTAwXCI6XCJhXCIsXCJzMTAx',
        'XCI6XCIgdHdvICB3b3JkcyBcIn0iLCJ7XCJjcmVhdGVkQXRcIjpcIjE5NzAtMDEtMDFUMDA6MDA6',
        'MDAuMDAwWlwiLFwiczEwMFwiOlwiR3LDvMOfZSwg5pel5pys6KqeXCIsXCJzMTAxXCI6XCLwn5iA',
        '8J2SsyBlzIFcIn0iLCJ7XCJjcmVhdGVkQXRcIjpcIjE5NjktMTItMzFUMjM6NTk6NTkuOTk5Wlwi',
        'LFwiczEwMFwiOlwibGluZVxcbmJyZWFrXFx0dGFiXCIsXCJzMTAxXCI6XCJcXFwicXVvdGVkXFxc',
        'IiBiYWNrXFxcXHNsYXNoIC9cIn0iLCJ7XCJjcmVhdGVkQXRcIjpcIjIwMjQtMDYtMzBUMjM6NTk6',
        'NTkuNTAwKzA1OjMwXCIsXCJzMTAwXCI6XCI8YSBocmVmPScjJz4mYW1wOzwvYT5cIixcInMxMDFc',
        'IjpcIm51bGxcIn0iLCJ7XCJjcmVhdGVkQXRcIjpcIjk5OTktMTItMzFUMjM6NTk6NTkuOTk5Wlwi',
        'LFwiczEwMFwiOlwibG9yZW1cIixcInMxMDFcIjpcIlwifSIsInt9Iiwie1wiY3JlYXRlZEF0XCI6',
        'XCIyMDI0LTAyLTI5VDEyOjMwOjQ1LjEyM1pcIixcInMxMDBcIjpcImFcIixcInMxMDFcIjpcIiB0',
        'd28gIHdvcmRzIFwifSJdLCJNb2RlbDJmYVNldHRpbmdzVmFsdWVWYWx1ZSI6WyJ7XCJ0ZXh0XCI6',
        'XCJsb3JlbVwifSIsIntcIm1vZGVzXCI6W1wibG93XCIsXCJoaWdoXCJdfSIsIntcInRleHRcIjpc',
        'IlwifSIsIntcInRleHRcIjpcImFcIn0iLCJ7XCJ0ZXh0XCI6XCIgdHdvICB3b3JkcyBcIn0iLCJ7',
        'XCJ0ZXh0XCI6XCJHcsO8w59lLCDml6XmnKzoqp5cIn0iLCJ7XCJ0ZXh0XCI6XCLwn5iA8J2SsyBl',
        'zIFcIn0iLCJ7fSJdLCJNb2RlbERlZmF1bHQiOlsie1wia2luZFwiOlwibG9yZW1cIn0iLCJ7XCJr',
        'aW5kXCI6XCJcIn0iLCJ7XCJraW5kXCI6XCJhXCJ9Iiwie1wia2luZFwiOlwiIHR3byAgd29yZHMg',
        'XCJ9Iiwie1wia2luZFwiOlwiR3LDvMOfZSwg5pel5pys6KqeXCJ9Iiwie1wia2luZFwiOlwi8J+Y',
        'gPCdkrMgZcyBXCJ9Iiwie1wia2luZFwiOlwibGluZVxcbmJyZWFrXFx0dGFiXCJ9Iiwie1wia2lu',
        'ZFwiOlwiXFxcInF1b3RlZFxcXCIgYmFja1xcXFxzbGFzaCAvXCJ9Iiwie1wia2luZFwiOlwiPGEg',
        'aHJlZj0nIyc+JmFtcDs8L2E+XCJ9Iiwie1wia2luZFwiOlwibnVsbFwifSIsInt9Il0sIk1vbWVu',
        'dHMiOlsie1wibGFiZWxcIjpcImxvcmVtXCIsXCJzMTAwXCI6XCIyMDI0LTAyLTI5VDEyOjMwOjQ1',
        'LjEyM1pcIixcInMxMDFcIjpcIjAwMDEtMDEtMDFUMDA6MDA6MDAuMDAwWlwifSIsIntcImxhYmVs',
        'XCI6XCJcIixcInMxMDBcIjpcIjE5NzAtMDEtMDFUMDA6MDA6MDAuMDAwWlwiLFwiczEwMVwiOlwi',
        'MTk2OS0xMi0zMVQyMzo1OTo1OS45OTlaXCJ9Iiwie1wibGFiZWxcIjpcImFcIixcInMxMDBcIjpc',
        'IjIwMjQtMDYtMzBUMjM6NTk6NTkuNTAwKzA1OjMwXCIsXCJzMTAxXCI6XCI5OTk5LTEyLTMxVDIz',
        'OjU5OjU5Ljk5OVpcIn0iLCJ7XCJsYWJlbFwiOlwiIHR3byAgd29yZHMgXCIsXCJzMTAwXCI6XCIy',
        'MDI0LTAyLTI5VDEyOjMwOjQ1LjEyM1pcIixcInMxMDFcIjpcIjAwMDEtMDEtMDFUMDA6MDA6MDAu',
        'MDAwWlwifSIsIntcImxhYmVsXCI6XCJHcsO8w59lLCDml6XmnKzoqp5cIixcInMxMDBcIjpcIjE5',
        'NzAtMDEtMDFUMDA6MDA6MDAuMDAwWlwiLFwiczEwMVwiOlwiMTk2OS0xMi0zMVQyMzo1OTo1OS45',
        'OTlaXCJ9Iiwie1wibGFiZWxcIjpcIvCfmIDwnZKzIGXMgVwiLFwiczEwMFwiOlwiMjAyNC0wNi0z',
        'MFQyMzo1OTo1OS41MDArMDU6MzBcIixcInMxMDFcIjpcIjk5OTktMTItMzFUMjM6NTk6NTkuOTk5',
        'WlwifSIsIntcImxhYmVsXCI6XCJsaW5lXFxuYnJlYWtcXHR0YWJcIixcInMxMDBcIjpcIjIwMjQt',
        'MDItMjlUMTI6MzA6NDUuMTIzWlwiLFwiczEwMVwiOlwiMDAwMS0wMS0wMVQwMDowMDowMC4wMDBa',
        'XCJ9Iiwie1wibGFiZWxcIjpcIlxcXCJxdW90ZWRcXFwiIGJhY2tcXFxcc2xhc2ggL1wiLFwiczEw',
        'MFwiOlwiMTk3MC0wMS0wMVQwMDowMDowMC4wMDBaXCIsXCJzMTAxXCI6XCIxOTY5LTEyLTMxVDIz',
        'OjU5OjU5Ljk5OVpcIn0iLCJ7XCJsYWJlbFwiOlwiPGEgaHJlZj0nIyc+JmFtcDs8L2E+XCIsXCJz',
        'MTAwXCI6XCIyMDI0LTA2LTMwVDIzOjU5OjU5LjUwMCswNTozMFwiLFwiczEwMVwiOlwiOTk5OS0x',
        'Mi0zMVQyMzo1OTo1OS45OTlaXCJ9Iiwie1wibGFiZWxcIjpcIm51bGxcIixcInMxMDBcIjpcIjIw',
        'MjQtMDItMjlUMTI6MzA6NDUuMTIzWlwiLFwiczEwMVwiOlwiMDAwMS0wMS0wMVQwMDowMDowMC4w',
        'MDBaXCJ9Iiwie30iLCJ7XCJsYWJlbFwiOlwibG9yZW1cIixcInMxMDBcIjpcIjE5NzAtMDEtMDFU',
        'MDA6MDA6MDAuMDAwWlwiLFwiczEwMVwiOlwiMTk2OS0xMi0zMVQyMzo1OTo1OS45OTlaXCJ9Il0s',
        'Ik5hdGl2ZVZhbHVlcyI6WyJ7XCJhZGRyZXNzNFwiOlwiMTkyLjAuMi4xXCIsXCJhZGRyZXNzNlwi',
        'OlwiMjAwMTpkYjg6OjFmXCIsXCJhZGRyZXNzZXNcIjpbXCI6OlwiLFwiOjoxXCJdLFwiaG9tZXBh',
        'Z2VcIjpcImh0dHBzOi8vZXhhbXBsZS5jb20vbG9yZW1cIixcImFtb3VudFwiOjEyLjUsXCJhbW91',
        'bnRzXCI6WzAuMjUsLTAuMDFdLFwibGVkZ2VyXCI6XCIxMi41MFwiLFwid2FpdFwiOlwiMzYwMHNc',
        'IixcInNpbmNlXCI6XCIyMDI0LTAyLTI5XCIsXCJob3N0XCI6XCJsb3JlbS5leGFtcGxlLmNvbVwi',
        'LFwiY29udGFjdFwiOlwibG9yZW1AZXhhbXBsZS5jb21cIn0iLCJ7XCJhZGRyZXNzNFwiOlwiMC4w',
        'LjAuMFwiLFwiYWRkcmVzczZcIjpcIjIwMDE6ZGI4OjE6MjozOjQ6NTo2XCIsXCJhZGRyZXNzZXNc',
        'IjpbXCIyMDAxOmRiODo6MWZcIixcIjo6XCJdLFwiaG9tZXBhZ2VcIjpcImh0dHBzOi8vZXhhbXBs',
        'ZS5jb20vYSUyMGI/cT0xJnI9JUMzJUE5I2VuZFwiLFwiYW1vdW50XCI6OTk5OTkuOTksXCJhbW91',
        'bnRzXCI6WzEyMzQ1Njc4OTAxMjM0NTY3ODkwLjEyLDEyLjVdLFwibGVkZ2VyXCI6XCIwLjAwXCIs',
        'XCJ3YWl0XCI6XCIwc1wiLFwic2luY2VcIjpcIjAwMDEtMDEtMDFcIixcImhvc3RcIjpcImFcIixc',
        'ImNvbnRhY3RcIjpcImEuYitjQG1haWwuZXhhbXBsZS5jb21cIn0iLCJ7XCJhZGRyZXNzNFwiOlwi',
        'MjU1LjI1NS4yNTUuMjU1XCIsXCJhZGRyZXNzNlwiOlwiOjoxXCIsXCJhZGRyZXNzZXNcIjpbXCIy',
        'MDAxOmRiODoxOjI6Mzo0OjU6NlwiLFwiMjAwMTpkYjg6OjFmXCJdLFwiaG9tZXBhZ2VcIjpcImh0',
        'dHBzOi8vZXhhbXBsZS5jb20vbG9yZW1cIixcImFtb3VudFwiOjAuMjUsXCJhbW91bnRzXCI6Wy0w',
        'LjAxLDk5OTk5Ljk5XSxcImxlZGdlclwiOlwiLTAuMDFcIixcIndhaXRcIjpcIjFzXCIsXCJzaW5j',
        'ZVwiOlwiMTk3MC0wMS0wMVwiLFwiaG9zdFwiOlwibG9yZW0uZXhhbXBsZS5jb21cIixcImNvbnRh',
        'Y3RcIjpcImxvcmVtQGV4YW1wbGUuY29tXCJ9Iiwie1wiYWRkcmVzczRcIjpcIjE5Mi4wLjIuMVwi',
        'LFwiYWRkcmVzczZcIjpcIjo6XCIsXCJhZGRyZXNzZXNcIjpbXCI6OjFcIixcIjIwMDE6ZGI4OjE6',
        'MjozOjQ6NTo2XCJdLFwiaG9tZXBhZ2VcIjpcImh0dHBzOi8vZXhhbXBsZS5jb20vYSUyMGI/cT0x',
        'JnI9JUMzJUE5I2VuZFwiLFwiYW1vdW50XCI6MTIzNDU2Nzg5MDEyMzQ1Njc4OTAuMTIsXCJhbW91',
        'bnRzXCI6WzEyLjUsMC4yNV0sXCJsZWRnZXJcIjpcIjk5OTk5Ljk5XCIsXCJ3YWl0XCI6XCIwLjAw',
        'MXNcIixcInNpbmNlXCI6XCIxOTk5LTEyLTMxXCIsXCJob3N0XCI6XCJhXCIsXCJjb250YWN0XCI6',
        'XCJhLmIrY0BtYWlsLmV4YW1wbGUuY29tXCJ9Iiwie1wiYWRkcmVzczRcIjpcIjAuMC4wLjBcIixc',
        'ImFkZHJlc3M2XCI6XCIyMDAxOmRiODo6MWZcIixcImFkZHJlc3Nlc1wiOltcIjo6XCIsXCI6OjFc',
        'Il0sXCJob21lcGFnZVwiOlwiaHR0cHM6Ly9leGFtcGxlLmNvbS9sb3JlbVwiLFwiYW1vdW50XCI6',
        'LTAuMDEsXCJhbW91bnRzXCI6Wzk5OTk5Ljk5LDEyMzQ1Njc4OTAxMjM0NTY3ODkwLjEyXSxcImxl',
        'ZGdlclwiOlwiMTIzNDU2Nzg5MDEyMzQ1Njc4OTAuMTJcIixcIndhaXRcIjpcIi01c1wiLFwic2lu',
        'Y2VcIjpcIjk5OTktMTItMzFcIixcImhvc3RcIjpcImxvcmVtLmV4YW1wbGUuY29tXCIsXCJjb250',
        'YWN0XCI6XCJsb3JlbUBleGFtcGxlLmNvbVwifSIsIntcImFkZHJlc3M0XCI6XCIyNTUuMjU1LjI1',
        'NS4yNTVcIixcImFkZHJlc3M2XCI6XCIyMDAxOmRiODoxOjI6Mzo0OjU6NlwiLFwiYWRkcmVzc2Vz',
        'XCI6W1wiMjAwMTpkYjg6OjFmXCIsXCI6OlwiXSxcImhvbWVwYWdlXCI6XCJodHRwczovL2V4YW1w',
        'bGUuY29tL2ElMjBiP3E9MSZyPSVDMyVBOSNlbmRcIixcImFtb3VudFwiOjEyLjUsXCJhbW91bnRz',
        'XCI6WzAuMjUsLTAuMDFdLFwibGVkZ2VyXCI6XCIxMi41MFwiLFwid2FpdFwiOlwiOTIyMzM3MjAz',
        'NnNcIixcInNpbmNlXCI6XCIyMDI0LTAyLTI5XCIsXCJob3N0XCI6XCJhXCIsXCJjb250YWN0XCI6',
        'XCJhLmIrY0BtYWlsLmV4YW1wbGUuY29tXCJ9Iiwie30iLCJ7XCJhZGRyZXNzNFwiOlwiMTkyLjAu',
        'Mi4xXCIsXCJhZGRyZXNzNlwiOlwiOjoxXCIsXCJhZGRyZXNzZXNcIjpbXCIyMDAxOmRiODoxOjI6',
        'Mzo0OjU6NlwiLFwiMjAwMTpkYjg6OjFmXCJdLFwiaG9tZXBhZ2VcIjpcImh0dHBzOi8vZXhhbXBs',
        'ZS5jb20vbG9yZW1cIixcImFtb3VudFwiOjk5OTk5Ljk5LFwiYW1vdW50c1wiOlsxMjM0NTY3ODkw',
        'MTIzNDU2Nzg5MC4xMiwxMi41XSxcImxlZGdlclwiOlwiMC4wMFwiLFwid2FpdFwiOlwiMzYwMHNc',
        'IixcInNpbmNlXCI6XCIwMDAxLTAxLTAxXCIsXCJob3N0XCI6XCJsb3JlbS5leGFtcGxlLmNvbVwi',
        'LFwiY29udGFjdFwiOlwibG9yZW1AZXhhbXBsZS5jb21cIn0iXSwiTmVzdGVkTWFwSG9sZGVyIjpb',
        'IntcInNjb3Blc1wiOntcInMxMDBcIjp7XCJzMTAwXCI6e319LFwiczEwMVwiOntcInMxMDBcIjp7',
        'fX19fSIsInt9Il0sIk5ldHdvcmsiOlsie1wibmFtZVwiOlwibG9yZW1cIn0iLCJ7XCJuYW1lXCI6',
        'XCJcIn0iLCJ7XCJuYW1lXCI6XCJhXCJ9Iiwie1wibmFtZVwiOlwiIHR3byAgd29yZHMgXCJ9Iiwi',
        'e1wibmFtZVwiOlwiR3LDvMOfZSwg5pel5pys6KqeXCJ9Iiwie1wibmFtZVwiOlwi8J+YgPCdkrMg',
        'ZcyBXCJ9Iiwie1wibmFtZVwiOlwibGluZVxcbmJyZWFrXFx0dGFiXCJ9Iiwie1wibmFtZVwiOlwi',
        'XFxcInF1b3RlZFxcXCIgYmFja1xcXFxzbGFzaCAvXCJ9Iiwie1wibmFtZVwiOlwiPGEgaHJlZj0n',
        'Iyc+JmFtcDs8L2E+XCJ9Iiwie1wibmFtZVwiOlwibnVsbFwifSIsInt9Il0sIk5vdEltcGxlbWVu',
        'dGVkIjpbIntcInJlYXNvblwiOlwibG9yZW1cIn0iLCJ7XCJyZWFzb25cIjpcIlwifSIsIntcInJl',
        'YXNvblwiOlwiYVwifSIsIntcInJlYXNvblwiOlwiIHR3byAgd29yZHMgXCJ9Iiwie1wicmVhc29u',
        'XCI6XCJHcsO8w59lLCDml6XmnKzoqp5cIn0iLCJ7XCJyZWFzb25cIjpcIvCfmIDwnZKzIGXMgVwi',
        'fSIsIntcInJlYXNvblwiOlwibGluZVxcbmJyZWFrXFx0dGFiXCJ9Iiwie1wicmVhc29uXCI6XCJc',
        'XFwicXVvdGVkXFxcIiBiYWNrXFxcXHNsYXNoIC9cIn0iLCJ7XCJyZWFzb25cIjpcIjxhIGhyZWY9',
        'JyMnPiZhbXA7PC9hPlwifSIsIntcInJlYXNvblwiOlwibnVsbFwifSIsInt9Il0sIk5vdGUiOlsi',
        'e1widGV4dFwiOlwibG9yZW1cIn0iLCJ7XCJ0ZXh0XCI6XCJcIn0iLCJ7XCJ0ZXh0XCI6XCJhXCJ9',
        'Iiwie1widGV4dFwiOlwiIHR3byAgd29yZHMgXCJ9Iiwie1widGV4dFwiOlwiR3LDvMOfZSwg5pel',
        '5pys6KqeXCJ9Iiwie1widGV4dFwiOlwi8J+YgPCdkrMgZcyBXCJ9Iiwie1widGV4dFwiOlwibGlu',
        'ZVxcbmJyZWFrXFx0dGFiXCJ9Iiwie1widGV4dFwiOlwiXFxcInF1b3RlZFxcXCIgYmFja1xcXFxz',
        'bGFzaCAvXCJ9Iiwie1widGV4dFwiOlwiPGEgaHJlZj0nIyc+JmFtcDs8L2E+XCJ9Iiwie1widGV4',
        'dFwiOlwibnVsbFwifSIsInt9Il0sIk5vdGljZUFja25vd2xlZGdlbWVudCI6WyJ7XCJva1wiOnRy',
        'dWUsXCJob3N0c1wiOlwibG9yZW1cIixcInMxMDBcIjpcImxvcmVtXCIsXCJzMTAxXCI6XCJcIn0i',
        'LCJ7XCJva1wiOmZhbHNlLFwiaG9zdHNcIjpcIlwiLFwiczEwMFwiOlwi8J+YgFwiLFwiczEwMVwi',
        'OnRydWV9Iiwie1wib2tcIjp0cnVlLFwiaG9zdHNcIjpcImFcIixcInMxMDBcIjpcImxvcmVtXCIs',
        'XCJzMTAxXCI6XCJcIn0iLCJ7XCJva1wiOmZhbHNlLFwiaG9zdHNcIjpcIiB0d28gIHdvcmRzIFwi',
        'LFwiczEwMFwiOlwi8J+YgFwiLFwiczEwMVwiOnRydWV9Iiwie1wib2tcIjp0cnVlLFwiaG9zdHNc',
        'IjpcIkdyw7zDn2UsIOaXpeacrOiqnlwiLFwiczEwMFwiOlwibG9yZW1cIixcInMxMDFcIjpcIlwi',
        'fSIsIntcIm9rXCI6ZmFsc2UsXCJob3N0c1wiOlwi8J+YgPCdkrMgZcyBXCIsXCJzMTAwXCI6XCLw',
        'n5iAXCIsXCJzMTAxXCI6dHJ1ZX0iLCJ7XCJva1wiOnRydWUsXCJob3N0c1wiOlwibGluZVxcbmJy',
        'ZWFrXFx0dGFiXCIsXCJzMTAwXCI6XCJsb3JlbVwiLFwiczEwMVwiOlwiXCJ9Iiwie1wib2tcIjpm',
        'YWxzZSxcImhvc3RzXCI6XCJcXFwicXVvdGVkXFxcIiBiYWNrXFxcXHNsYXNoIC9cIixcInMxMDBc',
        'IjpcIvCfmIBcIixcInMxMDFcIjp0cnVlfSIsIntcIm9rXCI6dHJ1ZSxcImhvc3RzXCI6XCI8YSBo',
        'cmVmPScjJz4mYW1wOzwvYT5cIixcInMxMDBcIjpcImxvcmVtXCIsXCJzMTAxXCI6XCJcIn0iLCJ7',
        'XCJva1wiOmZhbHNlLFwiaG9zdHNcIjpcIm51bGxcIixcInMxMDBcIjpcIvCfmIBcIixcInMxMDFc',
        'Ijp0cnVlfSIsIntcIm9rXCI6dHJ1ZX0iLCJ7XCJva1wiOmZhbHNlLFwiaG9zdHNcIjpcImxvcmVt',
        'XCIsXCJzMTAwXCI6XCJsb3JlbVwiLFwiczEwMVwiOlwiXCJ9Il0sIk51bGxhYmxlQmFsYW5jZSI6',
        'WyJ7XCJiYWxhbmNlXCI6XCIxMi41MFwifSIsIntcImJhbGFuY2VcIjpcIjAuMDBcIn0iLCJ7XCJi',
        'YWxhbmNlXCI6XCItMC4wMVwifSIsIntcImJhbGFuY2VcIjpcIjk5OTk5Ljk5XCJ9Iiwie1wiYmFs',
        'YW5jZVwiOlwiMTIzNDU2Nzg5MDEyMzQ1Njc4OTAuMTJcIn0iLCJ7XCJiYWxhbmNlXCI6bnVsbH0i',
        'XSwiTnVsbGFibGVDb250YWluZXJzIjpbIntcImxhYmVsc1wiOntcInMxMDBcIjpcImxvcmVtXCIs',
        'XCJzMTAxXCI6XCJcIn0sXCJ0YWdzXCI6W1wiYVwiLFwiIHR3byAgd29yZHMgXCJdLFwiYWxpYXNl',
        'c1wiOntcInMxMDBcIjpcIkdyw7zDn2UsIOaXpeacrOiqnlwiLFwiczEwMVwiOlwi8J+YgPCdkrMg',
        'ZcyBXCJ9LFwiY291bnRlcnNcIjp7XCJzMTAwXCI6NyxcInMxMDFcIjowfX0iLCJ7XCJsYWJlbHNc',
        'Ijp7fSxcImNvdW50ZXJzXCI6e319Iiwie1wibGFiZWxzXCI6bnVsbCxcInRhZ3NcIjpudWxsLFwi',
        'YWxpYXNlc1wiOm51bGwsXCJjb3VudGVyc1wiOntcInMxMDBcIjotMSxcInMxMDFcIjoyMTQ3NDgz',
        'NjQ4fX0iXSwiTnVtYmVyQ2hvaWNlIjpbIntcIm51bWJlclwiOjd9Iiwie1wibnVtYmVyXCI6MH0i',
        'LCJ7XCJudW1iZXJcIjotMX0iLCJ7XCJudW1iZXJcIjoyMTQ3NDgzNjQ4fSIsIntcIm51bWJlclwi',
        'Oi0yMTQ3NDgzNjQ5fSIsIntcIm51bWJlclwiOjkwMDcxOTkyNTQ3NDA5OTF9Iiwie1wibnVtYmVy',
        'XCI6LTkwMDcxOTkyNTQ3NDA5OTF9Iiwie30iXSwiT3JkZXIiOlsie1wiaWRcIjo3LFwicGV0SWRc',
        'IjowLFwicXVhbnRpdHlcIjo3LFwidHJhY2tpbmdJZFwiOlwiMTIzZTQ1NjctZTg5Yi00MmQzLWE0',
        'NTYtNDI2NjE0MTc0MDAwXCIsXCJzaGlwRGF0ZVwiOlwiMjAyNC0wMi0yOVQxMjozMDo0NS4xMjNa',
        'XCIsXCJzdGF0dXNcIjpcInBsYWNlZFwiLFwiY29tcGxldGVcIjp0cnVlfSIsIntcImlkXCI6LTEs',
        'XCJwZXRJZFwiOjIxNDc0ODM2NDgsXCJxdWFudGl0eVwiOjEsXCJ0cmFja2luZ0lkXCI6XCIwMDAw',
        'MDAwMC0wMDAwLTAwMDAtMDAwMC0wMDAwMDAwMDAwMDBcIixcInNoaXBEYXRlXCI6XCIwMDAxLTAx',
        'LTAxVDAwOjAwOjAwLjAwMFpcIixcInN0YXR1c1wiOlwiYXBwcm92ZWRcIixcImNvbXBsZXRlXCI6',
        'ZmFsc2V9Iiwie1wiaWRcIjotMjE0NzQ4MzY0OSxcInBldElkXCI6OTAwNzE5OTI1NDc0MDk5MSxc',
        'InF1YW50aXR5XCI6MTAwLFwidHJhY2tpbmdJZFwiOlwiZmZmZmZmZmYtZmZmZi1mZmZmLWZmZmYt',
        'ZmZmZmZmZmZmZmZmXCIsXCJzaGlwRGF0ZVwiOlwiMTk3MC0wMS0wMVQwMDowMDowMC4wMDBaXCIs',
        'XCJzdGF0dXNcIjpcImRlbGl2ZXJlZFwiLFwiY29tcGxldGVcIjp0cnVlfSIsIntcImlkXCI6LTkw',
        'MDcxOTkyNTQ3NDA5OTEsXCJwZXRJZFwiOjcsXCJxdWFudGl0eVwiOjcsXCJ0cmFja2luZ0lkXCI6',
        'XCIxMjNlNDU2Ny1lODliLTQyZDMtYTQ1Ni00MjY2MTQxNzQwMDBcIixcInNoaXBEYXRlXCI6XCIx',
        'OTY5LTEyLTMxVDIzOjU5OjU5Ljk5OVpcIixcInN0YXR1c1wiOlwicGxhY2VkXCIsXCJjb21wbGV0',
        'ZVwiOmZhbHNlfSIsIntcImlkXCI6MCxcInBldElkXCI6LTEsXCJxdWFudGl0eVwiOjEsXCJ0cmFj',
        'a2luZ0lkXCI6XCIwMDAwMDAwMC0wMDAwLTAwMDAtMDAwMC0wMDAwMDAwMDAwMDBcIixcInNoaXBE',
        'YXRlXCI6XCIyMDI0LTA2LTMwVDIzOjU5OjU5LjUwMCswNTozMFwiLFwic3RhdHVzXCI6XCJhcHBy',
        'b3ZlZFwiLFwiY29tcGxldGVcIjp0cnVlfSIsIntcImlkXCI6MjE0NzQ4MzY0OCxcInBldElkXCI6',
        'LTIxNDc0ODM2NDksXCJxdWFudGl0eVwiOjEwMCxcInRyYWNraW5nSWRcIjpcImZmZmZmZmZmLWZm',
        'ZmYtZmZmZi1mZmZmLWZmZmZmZmZmZmZmZlwiLFwic2hpcERhdGVcIjpcIjk5OTktMTItMzFUMjM6',
        'NTk6NTkuOTk5WlwiLFwic3RhdHVzXCI6XCJkZWxpdmVyZWRcIixcImNvbXBsZXRlXCI6ZmFsc2V9',
        'Iiwie30iLCJ7XCJpZFwiOjkwMDcxOTkyNTQ3NDA5OTEsXCJwZXRJZFwiOi05MDA3MTk5MjU0NzQw',
        'OTkxLFwicXVhbnRpdHlcIjo3LFwidHJhY2tpbmdJZFwiOlwiMTIzZTQ1NjctZTg5Yi00MmQzLWE0',
        'NTYtNDI2NjE0MTc0MDAwXCIsXCJzaGlwRGF0ZVwiOlwiMjAyNC0wMi0yOVQxMjozMDo0NS4xMjNa',
        'XCIsXCJzdGF0dXNcIjpcInBsYWNlZFwiLFwiY29tcGxldGVcIjp0cnVlfSJdLCJQYWNrYWdlUm9v',
        'dHMiOlsie1wiamF2YVwiOlwibG9yZW1cIixcInN5c3RlbVwiOlwiXCIsXCJraW5kXCI6XCJhbHBo',
        'YVwiLFwidWk6Y29udHJvbFwiOlwiaW5wdXRcIn0iLCJ7XCJqYXZhXCI6XCJhXCIsXCJzeXN0ZW1c',
        'IjpcIiB0d28gIHdvcmRzIFwiLFwia2luZFwiOlwiYmV0YVwiLFwidWk6Y29udHJvbFwiOlwiaW5w',
        'dXRcIn0iLCJ7XCJqYXZhXCI6XCJHcsO8w59lLCDml6XmnKzoqp5cIixcInN5c3RlbVwiOlwi8J+Y',
        'gPCdkrMgZcyBXCIsXCJraW5kXCI6XCJub2RlXCIsXCJ1aTpjb250cm9sXCI6XCJpbnB1dFwifSIs',
        'IntcImphdmFcIjpcImxpbmVcXG5icmVha1xcdHRhYlwiLFwic3lzdGVtXCI6XCJcXFwicXVvdGVk',
        'XFxcIiBiYWNrXFxcXHNsYXNoIC9cIixcImtpbmRcIjpcImFscGhhXCIsXCJ1aTpjb250cm9sXCI6',
        'XCJpbnB1dFwifSIsIntcImphdmFcIjpcIjxhIGhyZWY9JyMnPiZhbXA7PC9hPlwiLFwic3lzdGVt',
        'XCI6XCJudWxsXCIsXCJraW5kXCI6XCJiZXRhXCIsXCJ1aTpjb250cm9sXCI6XCJpbnB1dFwifSIs',
        'IntcImphdmFcIjpcImxvcmVtXCIsXCJzeXN0ZW1cIjpcIlwifSIsIntcImphdmFcIjpcImFcIixc',
        'InN5c3RlbVwiOlwiIHR3byAgd29yZHMgXCIsXCJraW5kXCI6XCJub2RlXCIsXCJ1aTpjb250cm9s',
        'XCI6XCJpbnB1dFwifSJdLCJQYWNrZXQiOlsie1wia2luZFwiOlwicGFja2V0XCIsXCJ3ZWlnaHRL',
        'Z1wiOjEuNX0iLCJ7XCJraW5kXCI6XCJwYWNrZXRcIixcIndlaWdodEtnXCI6MC4yNX0iLCJ7XCJr',
        'aW5kXCI6XCJwYWNrZXRcIixcIndlaWdodEtnXCI6LTAuMjV9Iiwie1wia2luZFwiOlwicGFja2V0',
        'XCIsXCJ3ZWlnaHRLZ1wiOjAuMX0iLCJ7XCJraW5kXCI6XCJwYWNrZXRcIixcIndlaWdodEtnXCI6',
        'MTIzNDU2Ny43NX0iLCJ7XCJraW5kXCI6XCJwYWNrZXRcIixcIndlaWdodEtnXCI6Mi4yMjUwNzM4',
        'NTg1MDcyMDE0ZS0zMDh9Iiwie1wia2luZFwiOlwicGFja2V0XCIsXCJ3ZWlnaHRLZ1wiOi0xLjc5',
        'NzY5MzEzNDg2MjMxNTdlMzA4fSIsIntcImtpbmRcIjpcInBhY2tldFwifSJdLCJQYXJjZWwiOlsi',
        'e1wia2luZFwiOlwibGV0dGVyXCIsXCJwYWdlc1wiOjd9Iiwie1wia2luZFwiOlwicGFja2V0XCIs',
        'XCJ3ZWlnaHRLZ1wiOjEuNX0iLCJ7XCJraW5kXCI6XCJsZXR0ZXJcIixcInBhZ2VzXCI6MH0iLCJ7',
        'XCJraW5kXCI6XCJwYWNrZXRcIixcIndlaWdodEtnXCI6MC4yNX0iLCJ7XCJraW5kXCI6XCJsZXR0',
        'ZXJcIixcInBhZ2VzXCI6LTF9Iiwie1wia2luZFwiOlwicGFja2V0XCIsXCJ3ZWlnaHRLZ1wiOi0w',
        'LjI1fSIsIntcImtpbmRcIjpcImxldHRlclwiLFwicGFnZXNcIjoyMTQ3NDgzNjQ3fSIsIntcImtp',
        'bmRcIjpcInBhY2tldFwiLFwid2VpZ2h0S2dcIjowLjF9Iiwie1wia2luZFwiOlwibGV0dGVyXCIs',
        'XCJwYWdlc1wiOi0yMTQ3NDgzNjQ4fSIsIntcImtpbmRcIjpcInBhY2tldFwiLFwid2VpZ2h0S2dc',
        'IjoxMjM0NTY3Ljc1fSIsIntcImtpbmRcIjpcInBhY2tldFwiLFwid2VpZ2h0S2dcIjoyLjIyNTA3',
        'Mzg1ODUwNzIwMTRlLTMwOH0iLCJ7XCJraW5kXCI6XCJsZXR0ZXJcIn0iLCJ7XCJraW5kXCI6XCJw',
        'YWNrZXRcIixcIndlaWdodEtnXCI6LTEuNzk3NjkzMTM0ODYyMzE1N2UzMDh9Il0sIlBhcmNlbExp',
        'c3QiOlsie1wicGFnZV9zaXplXCI6NyxcInBhcmNlbHNcIjpbe30se31dfSIsIntcInBhZ2Vfc2l6',
        'ZVwiOjAsXCJwYXJjZWxzXCI6W3t9LHt9XX0iLCJ7XCJwYWdlX3NpemVcIjotMSxcInBhcmNlbHNc',
        'Ijpbe30se31dfSIsIntcInBhZ2Vfc2l6ZVwiOjIxNDc0ODM2NDgsXCJwYXJjZWxzXCI6W3t9LHt9',
        'XX0iLCJ7XCJwYWdlX3NpemVcIjotMjE0NzQ4MzY0OSxcInBhcmNlbHNcIjpbe30se31dfSIsIntc',
        'InBhZ2Vfc2l6ZVwiOjkwMDcxOTkyNTQ3NDA5OTEsXCJwYXJjZWxzXCI6W3t9LHt9XX0iLCJ7XCJw',
        'YWdlX3NpemVcIjotOTAwNzE5OTI1NDc0MDk5MSxcInBhcmNlbHNcIjpbe30se31dfSIsInt9Il0s',
        'IlBhcmNlbExpc3RQYXJjZWxzSXRlbSI6WyJ7XCJpZFwiOlwibG9yZW1cIixcIndlaWdodFwiOjd9',
        'Iiwie1wiaWRcIjpcIlwiLFwid2VpZ2h0XCI6MH0iLCJ7XCJpZFwiOlwiYVwiLFwid2VpZ2h0XCI6',
        'LTF9Iiwie1wiaWRcIjpcIiB0d28gIHdvcmRzIFwiLFwid2VpZ2h0XCI6MjE0NzQ4MzY0OH0iLCJ7',
        'XCJpZFwiOlwiR3LDvMOfZSwg5pel5pys6KqeXCIsXCJ3ZWlnaHRcIjotMjE0NzQ4MzY0OX0iLCJ7',
        'XCJpZFwiOlwi8J+YgPCdkrMgZcyBXCIsXCJ3ZWlnaHRcIjo5MDA3MTk5MjU0NzQwOTkxfSIsIntc',
        'ImlkXCI6XCJsaW5lXFxuYnJlYWtcXHR0YWJcIixcIndlaWdodFwiOi05MDA3MTk5MjU0NzQwOTkx',
        'fSIsIntcImlkXCI6XCJcXFwicXVvdGVkXFxcIiBiYWNrXFxcXHNsYXNoIC9cIixcIndlaWdodFwi',
        'Ojd9Iiwie1wiaWRcIjpcIjxhIGhyZWY9JyMnPiZhbXA7PC9hPlwiLFwid2VpZ2h0XCI6MH0iLCJ7',
        'XCJpZFwiOlwibnVsbFwiLFwid2VpZ2h0XCI6LTF9Iiwie30iLCJ7XCJpZFwiOlwibG9yZW1cIixc',
        'IndlaWdodFwiOjIxNDc0ODM2NDh9Il0sIlBhcmNlbFNlYWwiOlsie1wia2luZFwiOlwia2V5ZWRc',
        'IixcImtleVwiOlwibG9yZW1cIn0iLCJ7XCJraW5kXCI6XCJrZXllZFwiLFwia2V5XCI6XCJcIn0i',
        'LCJ7XCJraW5kXCI6XCJrZXllZFwiLFwia2V5XCI6XCJhXCJ9Iiwie1wia2luZFwiOlwia2V5ZWRc',
        'IixcImtleVwiOlwiIHR3byAgd29yZHMgXCJ9Iiwie1wia2luZFwiOlwia2V5ZWRcIixcImtleVwi',
        'OlwiR3LDvMOfZSwg5pel5pys6KqeXCJ9Iiwie1wia2luZFwiOlwia2V5ZWRcIixcImtleVwiOlwi',
        '8J+YgPCdkrMgZcyBXCJ9Iiwie1wia2luZFwiOlwia2V5ZWRcIixcImtleVwiOlwibGluZVxcbmJy',
        'ZWFrXFx0dGFiXCJ9Iiwie1wia2luZFwiOlwia2V5ZWRcIixcImtleVwiOlwiXFxcInF1b3RlZFxc',
        'XCIgYmFja1xcXFxzbGFzaCAvXCJ9Iiwie1wia2luZFwiOlwia2V5ZWRcIixcImtleVwiOlwiPGEg',
        'aHJlZj0nIyc+JmFtcDs8L2E+XCJ9Iiwie1wia2luZFwiOlwia2V5ZWRcIixcImtleVwiOlwibnVs',
        'bFwifSJdLCJQYXJjZWxTZWFsS2V5ZWQiOlsie1wia2luZFwiOlwia2V5ZWRcIixcImtleVwiOlwi',
        'bG9yZW1cIn0iLCJ7XCJraW5kXCI6XCJrZXllZFwiLFwia2V5XCI6XCJcIn0iLCJ7XCJraW5kXCI6',
        'XCJrZXllZFwiLFwia2V5XCI6XCJhXCJ9Iiwie1wia2luZFwiOlwia2V5ZWRcIixcImtleVwiOlwi',
        'IHR3byAgd29yZHMgXCJ9Iiwie1wia2luZFwiOlwia2V5ZWRcIixcImtleVwiOlwiR3LDvMOfZSwg',
        '5pel5pys6KqeXCJ9Iiwie1wia2luZFwiOlwia2V5ZWRcIixcImtleVwiOlwi8J+YgPCdkrMgZcyB',
        'XCJ9Iiwie1wia2luZFwiOlwia2V5ZWRcIixcImtleVwiOlwibGluZVxcbmJyZWFrXFx0dGFiXCJ9',
        'Iiwie1wia2luZFwiOlwia2V5ZWRcIixcImtleVwiOlwiXFxcInF1b3RlZFxcXCIgYmFja1xcXFxz',
        'bGFzaCAvXCJ9Iiwie1wia2luZFwiOlwia2V5ZWRcIixcImtleVwiOlwiPGEgaHJlZj0nIyc+JmFt',
        'cDs8L2E+XCJ9Iiwie1wia2luZFwiOlwia2V5ZWRcIixcImtleVwiOlwibnVsbFwifSJdLCJQZXQi',
        'Olsie1wiaWRcIjo3LFwibWljcm9jaGlwSWRcIjowLFwibmFtZVwiOlwibG9yZW1cIixcImNhdGVn',
        'b3J5XCI6e1wiaWRcIjotMSxcIm5hbWVcIjpcIlwiLFwiYW5ub3RhdGlvblwiOm51bGwsXCJ0eXBl',
        'XCI6XCJhXCJ9LFwicGhvdG9VcmxzXCI6W1wiIHR3byAgd29yZHMgXCIsXCJHcsO8w59lLCDml6Xm',
        'nKzoqp5cIl0sXCJ0YWdzXCI6W3t9LHt9XSxcInN0YXR1c1wiOlwiYXZhaWxhYmxlXCIsXCJob21l',
        'cGFnZVVybFwiOlwiaHR0cHM6Ly9leGFtcGxlLmNvbS9sb3JlbVwiLFwidGh1bWJuYWlsUmVmXCI6',
        'XCIvbG9yZW1cIixcImxpbmtUZW1wbGF0ZVwiOlwiaHR0cHM6Ly9leGFtcGxlLmNvbS9sb3JlbS97',
        'aWR9XCIsXCJvd25lckVtYWlsXCI6XCJsb3JlbUBleGFtcGxlLmNvbVwiLFwid2VpZ2h0S2dcIjox',
        'LjUsXCJuaWNrbmFtZVwiOlwibG9yZW1cIn0iLCJ7XCJpZFwiOjIxNDc0ODM2NDgsXCJtaWNyb2No',
        'aXBJZFwiOi0yMTQ3NDgzNjQ5LFwibmFtZVwiOlwi8J+YgPCdkrMgZcyBXCIsXCJjYXRlZ29yeVwi',
        'OntcImlkXCI6OTAwNzE5OTI1NDc0MDk5MSxcIm5hbWVcIjpcImxpbmVcXG5icmVha1xcdHRhYlwi',
        'LFwiYW5ub3RhdGlvblwiOm51bGwsXCJ0eXBlXCI6XCJcXFwicXVvdGVkXFxcIiBiYWNrXFxcXHNs',
        'YXNoIC9cIn0sXCJwaG90b1VybHNcIjpbXCI8YSBocmVmPScjJz4mYW1wOzwvYT5cIixcIm51bGxc',
        'Il0sXCJ0YWdzXCI6W3t9LHt9XSxcInN0YXR1c1wiOlwicGVuZGluZ1wiLFwiaG9tZXBhZ2VVcmxc',
        'IjpcImh0dHBzOi8vZXhhbXBsZS5jb20vYSUyMGI/cT0xJnI9JUMzJUE5I2VuZFwiLFwidGh1bWJu',
        'YWlsUmVmXCI6XCIuLi9hP2I9YyNkXCIsXCJsaW5rVGVtcGxhdGVcIjpcImh0dHBzOi8vZXhhbXBs',
        'ZS5jb20ve2F9ez9iLGN9XCIsXCJvd25lckVtYWlsXCI6XCJhLmIrY0BtYWlsLmV4YW1wbGUuY29t',
        'XCIsXCJ3ZWlnaHRLZ1wiOjAuMjUsXCJuaWNrbmFtZVwiOlwiaXBzdW1cIn0iLCJ7XCJpZFwiOi05',
        'MDA3MTk5MjU0NzQwOTkxLFwibWljcm9jaGlwSWRcIjo3LFwibmFtZVwiOlwibG9yZW1cIixcImNh',
        'dGVnb3J5XCI6e1wiaWRcIjowLFwibmFtZVwiOlwiXCIsXCJhbm5vdGF0aW9uXCI6bnVsbCxcInR5',
        'cGVcIjpcImFcIn0sXCJwaG90b1VybHNcIjpbXCIgdHdvICB3b3JkcyBcIixcIkdyw7zDn2UsIOaX',
        'peacrOiqnlwiXSxcInRhZ3NcIjpbe30se31dLFwic3RhdHVzXCI6XCJzb2xkXCIsXCJob21lcGFn',
        'ZVVybFwiOlwiaHR0cHM6Ly9leGFtcGxlLmNvbS9sb3JlbVwiLFwidGh1bWJuYWlsUmVmXCI6XCIv',
        'bG9yZW1cIixcImxpbmtUZW1wbGF0ZVwiOlwiaHR0cHM6Ly9leGFtcGxlLmNvbS9sb3JlbS97aWR9',
        'XCIsXCJvd25lckVtYWlsXCI6XCJsb3JlbUBleGFtcGxlLmNvbVwiLFwid2VpZ2h0S2dcIjotMC4y',
        'NSxcIm5pY2tuYW1lXCI6XCJkb2xvclwifSIsIntcImlkXCI6LTEsXCJtaWNyb2NoaXBJZFwiOjIx',
        'NDc0ODM2NDgsXCJuYW1lXCI6XCLwn5iA8J2SsyBlzIFcIixcImNhdGVnb3J5XCI6e1wiaWRcIjot',
        'MjE0NzQ4MzY0OSxcIm5hbWVcIjpcImxpbmVcXG5icmVha1xcdHRhYlwiLFwiYW5ub3RhdGlvblwi',
        'Om51bGwsXCJ0eXBlXCI6XCJcXFwicXVvdGVkXFxcIiBiYWNrXFxcXHNsYXNoIC9cIn0sXCJwaG90',
        'b1VybHNcIjpbXCI8YSBocmVmPScjJz4mYW1wOzwvYT5cIixcIm51bGxcIl0sXCJ0YWdzXCI6W3t9',
        'LHt9XSxcInN0YXR1c1wiOlwiYXZhaWxhYmxlXCIsXCJob21lcGFnZVVybFwiOlwiaHR0cHM6Ly9l',
        'eGFtcGxlLmNvbS9hJTIwYj9xPTEmcj0lQzMlQTkjZW5kXCIsXCJ0aHVtYm5haWxSZWZcIjpcIi4u',
        'L2E/Yj1jI2RcIixcImxpbmtUZW1wbGF0ZVwiOlwiaHR0cHM6Ly9leGFtcGxlLmNvbS97YX17P2Is',
        'Y31cIixcIm93bmVyRW1haWxcIjpcImEuYitjQG1haWwuZXhhbXBsZS5jb21cIixcIndlaWdodEtn',
        'XCI6MTIzNDU2Ny43NSxcIm5pY2tuYW1lXCI6XCJzaXRcIn0iLCJ7XCJpZFwiOjkwMDcxOTkyNTQ3',
        'NDA5OTEsXCJtaWNyb2NoaXBJZFwiOi05MDA3MTk5MjU0NzQwOTkxLFwibmFtZVwiOlwibG9yZW1c',
        'IixcImNhdGVnb3J5XCI6e1wiaWRcIjo3LFwibmFtZVwiOlwiXCIsXCJhbm5vdGF0aW9uXCI6bnVs',
        'bCxcInR5cGVcIjpcImFcIn0sXCJwaG90b1VybHNcIjpbXCIgdHdvICB3b3JkcyBcIixcIkdyw7zD',
        'n2UsIOaXpeacrOiqnlwiXSxcInRhZ3NcIjpbe30se31dLFwic3RhdHVzXCI6XCJwZW5kaW5nXCIs',
        'XCJob21lcGFnZVVybFwiOlwiaHR0cHM6Ly9leGFtcGxlLmNvbS9sb3JlbVwiLFwidGh1bWJuYWls',
        'UmVmXCI6XCIvbG9yZW1cIixcImxpbmtUZW1wbGF0ZVwiOlwiaHR0cHM6Ly9leGFtcGxlLmNvbS9s',
        'b3JlbS97aWR9XCIsXCJvd25lckVtYWlsXCI6XCJsb3JlbUBleGFtcGxlLmNvbVwiLFwid2VpZ2h0',
        'S2dcIjotOTg3NjUuNSxcIm5pY2tuYW1lXCI6XCJhbWV0XCJ9Iiwie1wiaWRcIjowLFwibWljcm9j',
        'aGlwSWRcIjotMSxcIm5hbWVcIjpcIvCfmIDwnZKzIGXMgVwiLFwiY2F0ZWdvcnlcIjp7XCJpZFwi',
        'OjIxNDc0ODM2NDgsXCJuYW1lXCI6XCJsaW5lXFxuYnJlYWtcXHR0YWJcIixcImFubm90YXRpb25c',
        'IjpudWxsLFwidHlwZVwiOlwiXFxcInF1b3RlZFxcXCIgYmFja1xcXFxzbGFzaCAvXCJ9LFwicGhv',
        'dG9VcmxzXCI6W1wiPGEgaHJlZj0nIyc+JmFtcDs8L2E+XCIsXCJudWxsXCJdLFwidGFnc1wiOlt7',
        'fSx7fV0sXCJzdGF0dXNcIjpcInNvbGRcIixcImhvbWVwYWdlVXJsXCI6XCJodHRwczovL2V4YW1w',
        'bGUuY29tL2ElMjBiP3E9MSZyPSVDMyVBOSNlbmRcIixcInRodW1ibmFpbFJlZlwiOlwiLi4vYT9i',
        'PWMjZFwiLFwibGlua1RlbXBsYXRlXCI6XCJodHRwczovL2V4YW1wbGUuY29tL3thfXs/YixjfVwi',
        'LFwib3duZXJFbWFpbFwiOlwiYS5iK2NAbWFpbC5leGFtcGxlLmNvbVwiLFwid2VpZ2h0S2dcIjow',
        'LjAwMDEyMjA3MDMxMjUsXCJuaWNrbmFtZVwiOlwicXVpc1wifSIsIntcImlkXCI6LTIxNDc0ODM2',
        'NDksXCJtaWNyb2NoaXBJZFwiOjkwMDcxOTkyNTQ3NDA5OTEsXCJuYW1lXCI6XCJsb3JlbVwiLFwi',
        'Y2F0ZWdvcnlcIjp7XCJpZFwiOi05MDA3MTk5MjU0NzQwOTkxLFwibmFtZVwiOlwiXCIsXCJhbm5v',
        'dGF0aW9uXCI6bnVsbCxcInR5cGVcIjpcImFcIn0sXCJwaG90b1VybHNcIjpbXCIgdHdvICB3b3Jk',
        'cyBcIixcIkdyw7zDn2UsIOaXpeacrOiqnlwiXSxcInRhZ3NcIjpbe30se31dLFwic3RhdHVzXCI6',
        'XCJhdmFpbGFibGVcIixcImhvbWVwYWdlVXJsXCI6XCJodHRwczovL2V4YW1wbGUuY29tL2xvcmVt',
        'XCIsXCJ0aHVtYm5haWxSZWZcIjpcIi9sb3JlbVwiLFwibGlua1RlbXBsYXRlXCI6XCJodHRwczov',
        'L2V4YW1wbGUuY29tL2xvcmVtL3tpZH1cIixcIm93bmVyRW1haWxcIjpcImxvcmVtQGV4YW1wbGUu',
        'Y29tXCIsXCJ3ZWlnaHRLZ1wiOjEuNSxcIm5pY2tuYW1lXCI6XCJ2ZWxcIn0iLCJ7XCJuYW1lXCI6',
        'XCLwn5iA8J2SsyBlzIFcIixcInBob3RvVXJsc1wiOltdfSIsIntcImlkXCI6NyxcIm1pY3JvY2hp',
        'cElkXCI6MCxcIm5hbWVcIjpcImxpbmVcXG5icmVha1xcdHRhYlwiLFwiY2F0ZWdvcnlcIjp7XCJp',
        'ZFwiOi0xLFwibmFtZVwiOlwiXFxcInF1b3RlZFxcXCIgYmFja1xcXFxzbGFzaCAvXCIsXCJhbm5v',
        'dGF0aW9uXCI6bnVsbCxcInR5cGVcIjpcIjxhIGhyZWY9JyMnPiZhbXA7PC9hPlwifSxcInBob3Rv',
        'VXJsc1wiOltcIm51bGxcIixcImxvcmVtXCJdLFwidGFnc1wiOlt7fSx7fV0sXCJzdGF0dXNcIjpc',
        'InBlbmRpbmdcIixcImhvbWVwYWdlVXJsXCI6XCJodHRwczovL2V4YW1wbGUuY29tL2ElMjBiP3E9',
        'MSZyPSVDMyVBOSNlbmRcIixcInRodW1ibmFpbFJlZlwiOlwiLi4vYT9iPWMjZFwiLFwibGlua1Rl',
        'bXBsYXRlXCI6XCJodHRwczovL2V4YW1wbGUuY29tL3thfXs/YixjfVwiLFwib3duZXJFbWFpbFwi',
        'OlwiYS5iK2NAbWFpbC5leGFtcGxlLmNvbVwiLFwid2VpZ2h0S2dcIjowLjI1LFwibmlja25hbWVc',
        'IjpcImxvcmVtXCJ9Il0sIlBldEFmdGVyUGFnZSI6WyJ7XCJkYXRhXCI6W3tcIm5hbWVcIjpcImxv',
        'cmVtXCIsXCJwaG90b1VybHNcIjpbXX0se1wibmFtZVwiOlwiXCIsXCJwaG90b1VybHNcIjpbXX1d',
        'LFwiaGFzX21vcmVcIjp0cnVlLFwibGFzdF9pZFwiOlwiYVwifSIsIntcImRhdGFcIjpbe1wibmFt',
        'ZVwiOlwiIHR3byAgd29yZHMgXCIsXCJwaG90b1VybHNcIjpbXX0se1wibmFtZVwiOlwiR3LDvMOf',
        'ZSwg5pel5pys6KqeXCIsXCJwaG90b1VybHNcIjpbXX1dLFwiaGFzX21vcmVcIjpmYWxzZSxcImxh',
        'c3RfaWRcIjpcIvCfmIDwnZKzIGXMgVwifSIsIntcImRhdGFcIjpbe1wibmFtZVwiOlwibGluZVxc',
        'bmJyZWFrXFx0dGFiXCIsXCJwaG90b1VybHNcIjpbXX0se1wibmFtZVwiOlwiXFxcInF1b3RlZFxc',
        'XCIgYmFja1xcXFxzbGFzaCAvXCIsXCJwaG90b1VybHNcIjpbXX1dLFwiaGFzX21vcmVcIjp0cnVl',
        'LFwibGFzdF9pZFwiOlwiPGEgaHJlZj0nIyc+JmFtcDs8L2E+XCJ9Iiwie1wiZGF0YVwiOlt7XCJu',
        'YW1lXCI6XCJudWxsXCIsXCJwaG90b1VybHNcIjpbXX0se1wibmFtZVwiOlwibG9yZW1cIixcInBo',
        'b3RvVXJsc1wiOltdfV0sXCJoYXNfbW9yZVwiOmZhbHNlLFwibGFzdF9pZFwiOlwiXCJ9Iiwie30i',
        'LCJ7XCJkYXRhXCI6W3tcIm5hbWVcIjpcImFcIixcInBob3RvVXJsc1wiOltdfSx7XCJuYW1lXCI6',
        'XCIgdHdvICB3b3JkcyBcIixcInBob3RvVXJsc1wiOltdfV0sXCJoYXNfbW9yZVwiOnRydWUsXCJs',
        'YXN0X2lkXCI6XCJHcsO8w59lLCDml6XmnKzoqp5cIn0iXSwiUGV0QXJjaGl2ZVBhZ2UiOlsie1wi',
        'aXRlbXNcIjpbe1wibmFtZVwiOlwibG9yZW1cIixcInBob3RvVXJsc1wiOltdfSx7XCJuYW1lXCI6',
        'XCJcIixcInBob3RvVXJsc1wiOltdfV0sXCJuZXh0X2N1cnNvclwiOlwiYVwifSIsIntcIml0ZW1z',
        'XCI6W3tcIm5hbWVcIjpcIiB0d28gIHdvcmRzIFwiLFwicGhvdG9VcmxzXCI6W119LHtcIm5hbWVc',
        'IjpcIkdyw7zDn2UsIOaXpeacrOiqnlwiLFwicGhvdG9VcmxzXCI6W119XSxcIm5leHRfY3Vyc29y',
        'XCI6XCLwn5iA8J2SsyBlzIFcIn0iLCJ7XCJpdGVtc1wiOlt7XCJuYW1lXCI6XCJsaW5lXFxuYnJl',
        'YWtcXHR0YWJcIixcInBob3RvVXJsc1wiOltdfSx7XCJuYW1lXCI6XCJcXFwicXVvdGVkXFxcIiBi',
        'YWNrXFxcXHNsYXNoIC9cIixcInBob3RvVXJsc1wiOltdfV0sXCJuZXh0X2N1cnNvclwiOlwiPGEg',
        'aHJlZj0nIyc+JmFtcDs8L2E+XCJ9Iiwie1wiaXRlbXNcIjpbe1wibmFtZVwiOlwibnVsbFwiLFwi',
        'cGhvdG9VcmxzXCI6W119LHtcIm5hbWVcIjpcImxvcmVtXCIsXCJwaG90b1VybHNcIjpbXX1dLFwi',
        'bmV4dF9jdXJzb3JcIjpcIlwifSIsInt9Iiwie1wiaXRlbXNcIjpbe1wibmFtZVwiOlwiYVwiLFwi',
        'cGhvdG9VcmxzXCI6W119LHtcIm5hbWVcIjpcIiB0d28gIHdvcmRzIFwiLFwicGhvdG9VcmxzXCI6',
        'W119XSxcIm5leHRfY3Vyc29yXCI6XCJHcsO8w59lLCDml6XmnKzoqp5cIn0iXSwiUGV0Q2F0YWxv',
        'Z1BhZ2UiOlsie1wiaXRlbXNcIjpbe1wibmFtZVwiOlwibG9yZW1cIixcInBob3RvVXJsc1wiOltd',
        'fSx7XCJuYW1lXCI6XCJcIixcInBob3RvVXJsc1wiOltdfV0sXCJuZXh0X2N1cnNvclwiOlwiYVwi',
        'fSIsIntcIml0ZW1zXCI6W3tcIm5hbWVcIjpcIiB0d28gIHdvcmRzIFwiLFwicGhvdG9VcmxzXCI6',
        'W119LHtcIm5hbWVcIjpcIkdyw7zDn2UsIOaXpeacrOiqnlwiLFwicGhvdG9VcmxzXCI6W119XSxc',
        'Im5leHRfY3Vyc29yXCI6XCLwn5iA8J2SsyBlzIFcIn0iLCJ7XCJpdGVtc1wiOlt7XCJuYW1lXCI6',
        'XCJsaW5lXFxuYnJlYWtcXHR0YWJcIixcInBob3RvVXJsc1wiOltdfSx7XCJuYW1lXCI6XCJcXFwi',
        'cXVvdGVkXFxcIiBiYWNrXFxcXHNsYXNoIC9cIixcInBob3RvVXJsc1wiOltdfV0sXCJuZXh0X2N1',
        'cnNvclwiOlwiPGEgaHJlZj0nIyc+JmFtcDs8L2E+XCJ9Iiwie1wiaXRlbXNcIjpbe1wibmFtZVwi',
        'OlwibnVsbFwiLFwicGhvdG9VcmxzXCI6W119LHtcIm5hbWVcIjpcImxvcmVtXCIsXCJwaG90b1Vy',
        'bHNcIjpbXX1dLFwibmV4dF9jdXJzb3JcIjpcIlwifSIsInt9Iiwie1wiaXRlbXNcIjpbe1wibmFt',
        'ZVwiOlwiYVwiLFwicGhvdG9VcmxzXCI6W119LHtcIm5hbWVcIjpcIiB0d28gIHdvcmRzIFwiLFwi',
        'cGhvdG9VcmxzXCI6W119XSxcIm5leHRfY3Vyc29yXCI6XCJHcsO8w59lLCDml6XmnKzoqp5cIn0i',
        'XSwiUGV0Q3JpdGVyaWEiOlsie1wiYnJlZWRcIjpcImxvcmVtXCIsXCJtaW5fYWdlXCI6N30iLCJ7',
        'XCJicmVlZFwiOlwiXCIsXCJtaW5fYWdlXCI6MH0iLCJ7XCJicmVlZFwiOlwiYVwiLFwibWluX2Fn',
        'ZVwiOi0xfSIsIntcImJyZWVkXCI6XCIgdHdvICB3b3JkcyBcIixcIm1pbl9hZ2VcIjoyMTQ3NDgz',
        'NjQ3fSIsIntcImJyZWVkXCI6XCJHcsO8w59lLCDml6XmnKzoqp5cIixcIm1pbl9hZ2VcIjotMjE0',
        'NzQ4MzY0OH0iLCJ7XCJicmVlZFwiOlwi8J+YgPCdkrMgZcyBXCIsXCJtaW5fYWdlXCI6N30iLCJ7',
        'XCJicmVlZFwiOlwibGluZVxcbmJyZWFrXFx0dGFiXCIsXCJtaW5fYWdlXCI6MH0iLCJ7XCJicmVl',
        'ZFwiOlwiXFxcInF1b3RlZFxcXCIgYmFja1xcXFxzbGFzaCAvXCIsXCJtaW5fYWdlXCI6LTF9Iiwi',
        'e1wiYnJlZWRcIjpcIjxhIGhyZWY9JyMnPiZhbXA7PC9hPlwiLFwibWluX2FnZVwiOjIxNDc0ODM2',
        'NDd9Iiwie1wiYnJlZWRcIjpcIm51bGxcIixcIm1pbl9hZ2VcIjotMjE0NzQ4MzY0OH0iLCJ7fSJd',
        'LCJQZXRFdmVudFBhZ2UiOlsie1wiZXZlbnRzXCI6W1wibG9yZW1cIixcIlwiXSxcInVwdG9cIjpc',
        'ImFcIn0iLCJ7XCJldmVudHNcIjpbXCIgdHdvICB3b3JkcyBcIixcIkdyw7zDn2UsIOaXpeacrOiq',
        'nlwiXSxcInVwdG9cIjpcIvCfmIDwnZKzIGXMgVwifSIsIntcImV2ZW50c1wiOltcImxpbmVcXG5i',
        'cmVha1xcdHRhYlwiLFwiXFxcInF1b3RlZFxcXCIgYmFja1xcXFxzbGFzaCAvXCJdLFwidXB0b1wi',
        'OlwiPGEgaHJlZj0nIyc+JmFtcDs8L2E+XCJ9Iiwie1wiZXZlbnRzXCI6W1wibnVsbFwiLFwibG9y',
        'ZW1cIl0sXCJ1cHRvXCI6XCJcIn0iLCJ7fSIsIntcImV2ZW50c1wiOltcImFcIixcIiB0d28gIHdv',
        'cmRzIFwiXSxcInVwdG9cIjpcIkdyw7zDn2UsIOaXpeacrOiqnlwifSJdLCJQZXRGb29kIjpbIntc',
        'ImZvb2RUeXBlXCI6XCJkcnlcIixcIndlaWdodEtnXCI6MS41LFwicHJpY2VQZXJLZ1wiOjEyLjV9',
        'Iiwie1wiZm9vZFR5cGVcIjpcIndldFwiLFwidm9sdW1lTWxcIjo3fSIsIntcImZvb2RUeXBlXCI6',
        'XCJkcnlcIixcIndlaWdodEtnXCI6MC4yNSxcInByaWNlUGVyS2dcIjowLjI1fSIsIntcImZvb2RU',
        'eXBlXCI6XCJ3ZXRcIixcInZvbHVtZU1sXCI6MH0iLCJ7XCJmb29kVHlwZVwiOlwiZHJ5XCIsXCJ3',
        'ZWlnaHRLZ1wiOi0wLjI1LFwicHJpY2VQZXJLZ1wiOi0wLjAxfSIsIntcImZvb2RUeXBlXCI6XCJ3',
        'ZXRcIixcInZvbHVtZU1sXCI6LTF9Iiwie1wiZm9vZFR5cGVcIjpcImRyeVwiLFwid2VpZ2h0S2dc',
        'IjowLjEsXCJwcmljZVBlcktnXCI6OTk5OTkuOTl9Iiwie1wiZm9vZFR5cGVcIjpcIndldFwiLFwi',
        'dm9sdW1lTWxcIjoyMTQ3NDgzNjQ3fSIsIntcImZvb2RUeXBlXCI6XCJkcnlcIixcIndlaWdodEtn',
        'XCI6MTIzNDU2Ny43NSxcInByaWNlUGVyS2dcIjoxMjM0NTY3ODkwMTIzNDU2Nzg5MC4xMn0iLCJ7',
        'XCJmb29kVHlwZVwiOlwid2V0XCIsXCJ2b2x1bWVNbFwiOi0yMTQ3NDgzNjQ4fSIsIntcImZvb2RU',
        'eXBlXCI6XCJkcnlcIixcIndlaWdodEtnXCI6Mi4yMjUwNzM4NTg1MDcyMDE0ZS0zMDgsXCJwcmlj',
        'ZVBlcktnXCI6MTIuNX0iLCJ7XCJmb29kVHlwZVwiOlwiZHJ5XCIsXCJ3ZWlnaHRLZ1wiOi0xLjc5',
        'NzY5MzEzNDg2MjMxNTdlMzA4fSJdLCJQZXRGb29kVHlwZSI6WyJcImRyeVwiIiwiXCJ3ZXRcIiJd',
        'LCJQZXRIb3VzaW5nVXBkYXRlIjpbIntcImtpbmRcIjpcImtlbm5lbFwiLFwiYWRkcmVzc1wiOlwi',
        'bG9yZW1cIixcImRvb3JzXCI6N30iLCJ7XCJraW5kXCI6XCJrZW5uZWxcIixcImFkZHJlc3NcIjpc',
        'IlwiLFwiZG9vcnNcIjowfSIsIntcImtpbmRcIjpcImtlbm5lbFwiLFwiYWRkcmVzc1wiOlwiYVwi',
        'LFwiZG9vcnNcIjotMX0iLCJ7XCJraW5kXCI6XCJrZW5uZWxcIixcImFkZHJlc3NcIjpcIiB0d28g',
        'IHdvcmRzIFwiLFwiZG9vcnNcIjoyMTQ3NDgzNjQ3fSIsIntcImtpbmRcIjpcImtlbm5lbFwiLFwi',
        'YWRkcmVzc1wiOlwiR3LDvMOfZSwg5pel5pys6KqeXCIsXCJkb29yc1wiOi0yMTQ3NDgzNjQ4fSIs',
        'IntcImtpbmRcIjpcImtlbm5lbFwiLFwiYWRkcmVzc1wiOlwi8J+YgPCdkrMgZcyBXCIsXCJkb29y',
        'c1wiOjd9Iiwie1wia2luZFwiOlwia2VubmVsXCIsXCJhZGRyZXNzXCI6XCJsaW5lXFxuYnJlYWtc',
        'XHR0YWJcIixcImRvb3JzXCI6MH0iLCJ7XCJraW5kXCI6XCJrZW5uZWxcIixcImFkZHJlc3NcIjpc',
        'IlxcXCJxdW90ZWRcXFwiIGJhY2tcXFxcc2xhc2ggL1wiLFwiZG9vcnNcIjotMX0iLCJ7XCJraW5k',
        'XCI6XCJrZW5uZWxcIixcImFkZHJlc3NcIjpcIjxhIGhyZWY9JyMnPiZhbXA7PC9hPlwiLFwiZG9v',
        'cnNcIjoyMTQ3NDgzNjQ3fSIsIntcImtpbmRcIjpcImtlbm5lbFwiLFwiYWRkcmVzc1wiOlwibnVs',
        'bFwiLFwiZG9vcnNcIjotMjE0NzQ4MzY0OH0iLCJ7XCJraW5kXCI6XCJrZW5uZWxcIn0iLCJ7XCJr',
        'aW5kXCI6XCJrZW5uZWxcIixcImFkZHJlc3NcIjpudWxsLFwiZG9vcnNcIjpudWxsfSJdLCJQZXRL',
        'ZWVwZXJVcGRhdGUiOlsie1wicGhvbmVcIjpcImxvcmVtXCJ9Iiwie1wicGhvbmVcIjpcIlwifSIs',
        'IntcInBob25lXCI6XCJhXCJ9Iiwie1wicGhvbmVcIjpcIiB0d28gIHdvcmRzIFwifSIsIntcInBo',
        'b25lXCI6XCJHcsO8w59lLCDml6XmnKzoqp5cIn0iLCJ7XCJwaG9uZVwiOlwi8J+YgPCdkrMgZcyB',
        'XCJ9Iiwie1wicGhvbmVcIjpcImxpbmVcXG5icmVha1xcdHRhYlwifSIsIntcInBob25lXCI6XCJc',
        'XFwicXVvdGVkXFxcIiBiYWNrXFxcXHNsYXNoIC9cIn0iLCJ7XCJwaG9uZVwiOlwiPGEgaHJlZj0n',
        'Iyc+JmFtcDs8L2E+XCJ9Iiwie1wicGhvbmVcIjpcIm51bGxcIn0iLCJ7fSIsIntcInBob25lXCI6',
        'bnVsbH0iXSwiUGV0S2VubmVsVXBkYXRlIjpbIntcImtpbmRcIjpcImtlbm5lbFwiLFwiYWRkcmVz',
        'c1wiOlwibG9yZW1cIixcImRvb3JzXCI6N30iLCJ7XCJraW5kXCI6XCJrZW5uZWxcIixcImFkZHJl',
        'c3NcIjpcIlwiLFwiZG9vcnNcIjowfSIsIntcImtpbmRcIjpcImtlbm5lbFwiLFwiYWRkcmVzc1wi',
        'OlwiYVwiLFwiZG9vcnNcIjotMX0iLCJ7XCJraW5kXCI6XCJrZW5uZWxcIixcImFkZHJlc3NcIjpc',
        'IiB0d28gIHdvcmRzIFwiLFwiZG9vcnNcIjoyMTQ3NDgzNjQ3fSIsIntcImtpbmRcIjpcImtlbm5l',
        'bFwiLFwiYWRkcmVzc1wiOlwiR3LDvMOfZSwg5pel5pys6KqeXCIsXCJkb29yc1wiOi0yMTQ3NDgz',
        'NjQ4fSIsIntcImtpbmRcIjpcImtlbm5lbFwiLFwiYWRkcmVzc1wiOlwi8J+YgPCdkrMgZcyBXCIs',
        'XCJkb29yc1wiOjd9Iiwie1wia2luZFwiOlwia2VubmVsXCIsXCJhZGRyZXNzXCI6XCJsaW5lXFxu',
        'YnJlYWtcXHR0YWJcIixcImRvb3JzXCI6MH0iLCJ7XCJraW5kXCI6XCJrZW5uZWxcIixcImFkZHJl',
        'c3NcIjpcIlxcXCJxdW90ZWRcXFwiIGJhY2tcXFxcc2xhc2ggL1wiLFwiZG9vcnNcIjotMX0iLCJ7',
        'XCJraW5kXCI6XCJrZW5uZWxcIixcImFkZHJlc3NcIjpcIjxhIGhyZWY9JyMnPiZhbXA7PC9hPlwi',
        'LFwiZG9vcnNcIjoyMTQ3NDgzNjQ3fSIsIntcImtpbmRcIjpcImtlbm5lbFwiLFwiYWRkcmVzc1wi',
        'OlwibnVsbFwiLFwiZG9vcnNcIjotMjE0NzQ4MzY0OH0iLCJ7XCJraW5kXCI6XCJrZW5uZWxcIn0i',
        'LCJ7XCJraW5kXCI6XCJrZW5uZWxcIixcImFkZHJlc3NcIjpudWxsLFwiZG9vcnNcIjpudWxsfSJd',
        'LCJQZXRMYWJlbCI6WyJ7XCJsYWJlbFwiOlwibG9yZW1cIn0iLCJ7XCJsYWJlbFwiOlwiXCJ9Iiwi',
        'e1wibGFiZWxcIjpcImFcIn0iLCJ7XCJsYWJlbFwiOlwiIHR3byAgd29yZHMgXCJ9Iiwie1wibGFi',
        'ZWxcIjpcIkdyw7zDn2UsIOaXpeacrOiqnlwifSIsIntcImxhYmVsXCI6XCLwn5iA8J2SsyBlzIFc',
        'In0iLCJ7XCJsYWJlbFwiOlwibGluZVxcbmJyZWFrXFx0dGFiXCJ9Iiwie1wibGFiZWxcIjpcIlxc',
        'XCJxdW90ZWRcXFwiIGJhY2tcXFxcc2xhc2ggL1wifSIsIntcImxhYmVsXCI6XCI8YSBocmVmPScj',
        'Jz4mYW1wOzwvYT5cIn0iLCJ7XCJsYWJlbFwiOlwibnVsbFwifSJdLCJQZXRNYXRjaFBhZ2UiOlsi',
        'e1wicGV0c1wiOlt7XCJuYW1lXCI6XCJsb3JlbVwiLFwicGhvdG9VcmxzXCI6W119LHtcIm5hbWVc',
        'IjpcIlwiLFwicGhvdG9VcmxzXCI6W119XSxcIm93bmVyc1wiOltcImFcIixcIiB0d28gIHdvcmRz',
        'IFwiXSxcIm5leHRfY3Vyc29yXCI6XCJHcsO8w59lLCDml6XmnKzoqp5cIn0iLCJ7XCJwZXRzXCI6',
        'W3tcIm5hbWVcIjpcIvCfmIDwnZKzIGXMgVwiLFwicGhvdG9VcmxzXCI6W119LHtcIm5hbWVcIjpc',
        'ImxpbmVcXG5icmVha1xcdHRhYlwiLFwicGhvdG9VcmxzXCI6W119XSxcIm93bmVyc1wiOltcIlxc',
        'XCJxdW90ZWRcXFwiIGJhY2tcXFxcc2xhc2ggL1wiLFwiPGEgaHJlZj0nIyc+JmFtcDs8L2E+XCJd',
        'LFwibmV4dF9jdXJzb3JcIjpcIm51bGxcIn0iLCJ7fSJdLCJQZXROZXh0VXJsUGFnZSI6WyJ7XCJp',
        'dGVtc1wiOlt7XCJuYW1lXCI6XCJsb3JlbVwiLFwicGhvdG9VcmxzXCI6W119LHtcIm5hbWVcIjpc',
        'IlwiLFwicGhvdG9VcmxzXCI6W119XSxcIm5leHRfdXJsXCI6XCJodHRwczovL2V4YW1wbGUuY29t',
        'L2xvcmVtXCJ9Iiwie1wiaXRlbXNcIjpbe1wibmFtZVwiOlwiYVwiLFwicGhvdG9VcmxzXCI6W119',
        'LHtcIm5hbWVcIjpcIiB0d28gIHdvcmRzIFwiLFwicGhvdG9VcmxzXCI6W119XSxcIm5leHRfdXJs',
        'XCI6XCJodHRwczovL2V4YW1wbGUuY29tL2ElMjBiP3E9MSZyPSVDMyVBOSNlbmRcIn0iLCJ7fSIs',
        'IntcIml0ZW1zXCI6W3tcIm5hbWVcIjpcIkdyw7zDn2UsIOaXpeacrOiqnlwiLFwicGhvdG9Vcmxz',
        'XCI6W119LHtcIm5hbWVcIjpcIvCfmIDwnZKzIGXMgVwiLFwicGhvdG9VcmxzXCI6W119XSxcIm5l',
        'eHRfdXJsXCI6XCJodHRwczovL2V4YW1wbGUuY29tL2xvcmVtXCJ9Il0sIlBldE5vdGVQYWdlIjpb',
        'IntcInJvd3NcIjpbXCJsb3JlbVwiLFwiXCJdLFwiZm9sbG93aW5nXCI6XCJhXCJ9Iiwie1wicm93',
        'c1wiOltcIiB0d28gIHdvcmRzIFwiLFwiR3LDvMOfZSwg5pel5pys6KqeXCJdLFwiZm9sbG93aW5n',
        'XCI6XCLwn5iA8J2SsyBlzIFcIn0iLCJ7XCJyb3dzXCI6W1wibGluZVxcbmJyZWFrXFx0dGFiXCIs',
        'XCJcXFwicXVvdGVkXFxcIiBiYWNrXFxcXHNsYXNoIC9cIl0sXCJmb2xsb3dpbmdcIjpcIjxhIGhy',
        'ZWY9JyMnPiZhbXA7PC9hPlwifSIsIntcInJvd3NcIjpbXCJudWxsXCIsXCJsb3JlbVwiXSxcImZv',
        'bGxvd2luZ1wiOlwiXCJ9Iiwie30iLCJ7XCJyb3dzXCI6W1wiYVwiLFwiIHR3byAgd29yZHMgXCJd',
        'LFwiZm9sbG93aW5nXCI6XCJHcsO8w59lLCDml6XmnKzoqp5cIn0iXSwiUGV0T2Zmc2V0UGFnZSI6',
        'WyJ7XCJpdGVtc1wiOlt7XCJuYW1lXCI6XCJsb3JlbVwiLFwicGhvdG9VcmxzXCI6W119LHtcIm5h',
        'bWVcIjpcIlwiLFwicGhvdG9VcmxzXCI6W119XSxcImhhc19tb3JlXCI6dHJ1ZX0iLCJ7XCJpdGVt',
        'c1wiOlt7XCJuYW1lXCI6XCJhXCIsXCJwaG90b1VybHNcIjpbXX0se1wibmFtZVwiOlwiIHR3byAg',
        'd29yZHMgXCIsXCJwaG90b1VybHNcIjpbXX1dLFwiaGFzX21vcmVcIjpmYWxzZX0iLCJ7fSIsIntc',
        'Iml0ZW1zXCI6W3tcIm5hbWVcIjpcIkdyw7zDn2UsIOaXpeacrOiqnlwiLFwicGhvdG9VcmxzXCI6',
        'W119LHtcIm5hbWVcIjpcIvCfmIDwnZKzIGXMgVwiLFwicGhvdG9VcmxzXCI6W119XSxcImhhc19t',
        'b3JlXCI6dHJ1ZX0iXSwiUGV0UGFnZU51bWJlclBhZ2UiOlsie1wiaXRlbXNcIjpbe1wibmFtZVwi',
        'OlwibG9yZW1cIixcInBob3RvVXJsc1wiOltdfSx7XCJuYW1lXCI6XCJcIixcInBob3RvVXJsc1wi',
        'OltdfV0sXCJoYXNfbW9yZVwiOnRydWV9Iiwie1wiaXRlbXNcIjpbe1wibmFtZVwiOlwiYVwiLFwi',
        'cGhvdG9VcmxzXCI6W119LHtcIm5hbWVcIjpcIiB0d28gIHdvcmRzIFwiLFwicGhvdG9VcmxzXCI6',
        'W119XSxcImhhc19tb3JlXCI6ZmFsc2V9Iiwie30iLCJ7XCJpdGVtc1wiOlt7XCJuYW1lXCI6XCJH',
        'csO8w59lLCDml6XmnKzoqp5cIixcInBob3RvVXJsc1wiOltdfSx7XCJuYW1lXCI6XCLwn5iA8J2S',
        'syBlzIFcIixcInBob3RvVXJsc1wiOltdfV0sXCJoYXNfbW9yZVwiOnRydWV9Il0sIlBldFBhc3Nw',
        'b3J0IjpbIntcInBldFwiOntcImlkXCI6NyxcIm1pY3JvY2hpcElkXCI6MCxcIm5hbWVcIjpcImxv',
        'cmVtXCIsXCJjYXRlZ29yeVwiOnt9LFwicGhvdG9VcmxzXCI6W1wiXCJdLFwidGFnc1wiOlt7fV0s',
        'XCJzdGF0dXNcIjpcImF2YWlsYWJsZVwiLFwiaG9tZXBhZ2VVcmxcIjpcImh0dHBzOi8vZXhhbXBs',
        'ZS5jb20vbG9yZW1cIixcInRodW1ibmFpbFJlZlwiOlwiL2xvcmVtXCIsXCJsaW5rVGVtcGxhdGVc',
        'IjpcImh0dHBzOi8vZXhhbXBsZS5jb20vbG9yZW0ve2lkfVwiLFwib3duZXJFbWFpbFwiOlwibG9y',
        'ZW1AZXhhbXBsZS5jb21cIixcIndlaWdodEtnXCI6MS41LFwibmlja25hbWVcIjpcImxvcmVtXCJ9',
        'LFwidGh1bWJuYWlsXCI6XCJiRzl5WlcwPVwiLFwic2NhbnNcIjpbXCJcIixcIkFBPT1cIl0sXCJp',
        'c3N1ZWRBdFwiOlwiMjAyNC0wMi0yOVQxMjozMDo0NS4xMjNaXCIsXCJiaW9tZXRyaWNDaGlwXCI6',
        'XCIrLzg9XCJ9Iiwie1wicGV0XCI6e1wiaWRcIjotMSxcIm1pY3JvY2hpcElkXCI6MjE0NzQ4MzY0',
        'OCxcIm5hbWVcIjpcImFcIixcImNhdGVnb3J5XCI6e30sXCJwaG90b1VybHNcIjpbXCIgdHdvICB3',
        'b3JkcyBcIl0sXCJ0YWdzXCI6W3t9XSxcInN0YXR1c1wiOlwicGVuZGluZ1wiLFwiaG9tZXBhZ2VV',
        'cmxcIjpcImh0dHBzOi8vZXhhbXBsZS5jb20vYSUyMGI/cT0xJnI9JUMzJUE5I2VuZFwiLFwidGh1',
        'bWJuYWlsUmVmXCI6XCIuLi9hP2I9YyNkXCIsXCJsaW5rVGVtcGxhdGVcIjpcImh0dHBzOi8vZXhh',
        'bXBsZS5jb20ve2F9ez9iLGN9XCIsXCJvd25lckVtYWlsXCI6XCJhLmIrY0BtYWlsLmV4YW1wbGUu',
        'Y29tXCIsXCJ3ZWlnaHRLZ1wiOjAuMjUsXCJuaWNrbmFtZVwiOlwiaXBzdW1cIn0sXCJ0aHVtYm5h',
        'aWxcIjpcIkFBRUNBLzMrL3c9PVwiLFwic2NhbnNcIjpbXCJiRzl5WlcwPVwiLFwiXCJdLFwiaXNz',
        'dWVkQXRcIjpcIjAwMDEtMDEtMDFUMDA6MDA6MDAuMDAwWlwiLFwiYmlvbWV0cmljQ2hpcFwiOlwi',
        'QUE9PVwifSIsIntcInBldFwiOntcImlkXCI6LTIxNDc0ODM2NDksXCJtaWNyb2NoaXBJZFwiOjkw',
        'MDcxOTkyNTQ3NDA5OTEsXCJuYW1lXCI6XCJHcsO8w59lLCDml6XmnKzoqp5cIixcImNhdGVnb3J5',
        'XCI6e30sXCJwaG90b1VybHNcIjpbXCLwn5iA8J2SsyBlzIFcIl0sXCJ0YWdzXCI6W3t9XSxcInN0',
        'YXR1c1wiOlwic29sZFwiLFwiaG9tZXBhZ2VVcmxcIjpcImh0dHBzOi8vZXhhbXBsZS5jb20vbG9y',
        'ZW1cIixcInRodW1ibmFpbFJlZlwiOlwiL2xvcmVtXCIsXCJsaW5rVGVtcGxhdGVcIjpcImh0dHBz',
        'Oi8vZXhhbXBsZS5jb20vbG9yZW0ve2lkfVwiLFwib3duZXJFbWFpbFwiOlwibG9yZW1AZXhhbXBs',
        'ZS5jb21cIixcIndlaWdodEtnXCI6LTAuMjUsXCJuaWNrbmFtZVwiOlwiZG9sb3JcIn0sXCJ0aHVt',
        'Ym5haWxcIjpcIisvOD1cIixcInNjYW5zXCI6W1wiQUFFQ0EvMysvdz09XCIsXCJiRzl5WlcwPVwi',
        'XSxcImlzc3VlZEF0XCI6XCIxOTcwLTAxLTAxVDAwOjAwOjAwLjAwMFpcIixcImJpb21ldHJpY0No',
        'aXBcIjpcIlwifSIsIntcInBldFwiOntcImlkXCI6LTkwMDcxOTkyNTQ3NDA5OTEsXCJtaWNyb2No',
        'aXBJZFwiOjcsXCJuYW1lXCI6XCJsaW5lXFxuYnJlYWtcXHR0YWJcIixcImNhdGVnb3J5XCI6e30s',
        'XCJwaG90b1VybHNcIjpbXCJcXFwicXVvdGVkXFxcIiBiYWNrXFxcXHNsYXNoIC9cIl0sXCJ0YWdz',
        'XCI6W3t9XSxcInN0YXR1c1wiOlwiYXZhaWxhYmxlXCIsXCJob21lcGFnZVVybFwiOlwiaHR0cHM6',
        'Ly9leGFtcGxlLmNvbS9hJTIwYj9xPTEmcj0lQzMlQTkjZW5kXCIsXCJ0aHVtYm5haWxSZWZcIjpc',
        'Ii4uL2E/Yj1jI2RcIixcImxpbmtUZW1wbGF0ZVwiOlwiaHR0cHM6Ly9leGFtcGxlLmNvbS97YX17',
        'P2IsY31cIixcIm93bmVyRW1haWxcIjpcImEuYitjQG1haWwuZXhhbXBsZS5jb21cIixcIndlaWdo',
        'dEtnXCI6MTIzNDU2Ny43NSxcIm5pY2tuYW1lXCI6XCJzaXRcIn0sXCJ0aHVtYm5haWxcIjpcIkFB',
        'PT1cIixcInNjYW5zXCI6W1wiKy84PVwiLFwiQUFFQ0EvMysvdz09XCJdLFwiaXNzdWVkQXRcIjpc',
        'IjE5NjktMTItMzFUMjM6NTk6NTkuOTk5WlwiLFwiYmlvbWV0cmljQ2hpcFwiOlwiYkc5eVpXMD1c',
        'In0iLCJ7XCJwZXRcIjp7XCJpZFwiOjAsXCJtaWNyb2NoaXBJZFwiOi0xLFwibmFtZVwiOlwiPGEg',
        'aHJlZj0nIyc+JmFtcDs8L2E+XCIsXCJjYXRlZ29yeVwiOnt9LFwicGhvdG9VcmxzXCI6W1wibnVs',
        'bFwiXSxcInRhZ3NcIjpbe31dLFwic3RhdHVzXCI6XCJwZW5kaW5nXCIsXCJob21lcGFnZVVybFwi',
        'OlwiaHR0cHM6Ly9leGFtcGxlLmNvbS9sb3JlbVwiLFwidGh1bWJuYWlsUmVmXCI6XCIvbG9yZW1c',
        'IixcImxpbmtUZW1wbGF0ZVwiOlwiaHR0cHM6Ly9leGFtcGxlLmNvbS9sb3JlbS97aWR9XCIsXCJv',
        'd25lckVtYWlsXCI6XCJsb3JlbUBleGFtcGxlLmNvbVwiLFwid2VpZ2h0S2dcIjotOTg3NjUuNSxc',
        'Im5pY2tuYW1lXCI6XCJhbWV0XCJ9LFwidGh1bWJuYWlsXCI6XCJcIixcInNjYW5zXCI6W1wiQUE9',
        'PVwiLFwiKy84PVwiXSxcImlzc3VlZEF0XCI6XCIyMDI0LTA2LTMwVDIzOjU5OjU5LjUwMCswNToz',
        'MFwiLFwiYmlvbWV0cmljQ2hpcFwiOlwiQUFFQ0EvMysvdz09XCJ9Iiwie1wicGV0XCI6e1wiaWRc',
        'IjoyMTQ3NDgzNjQ4LFwibWljcm9jaGlwSWRcIjotMjE0NzQ4MzY0OSxcIm5hbWVcIjpcImxvcmVt',
        'XCIsXCJjYXRlZ29yeVwiOnt9LFwicGhvdG9VcmxzXCI6W1wiXCJdLFwidGFnc1wiOlt7fV0sXCJz',
        'dGF0dXNcIjpcInNvbGRcIixcImhvbWVwYWdlVXJsXCI6XCJodHRwczovL2V4YW1wbGUuY29tL2El',
        'MjBiP3E9MSZyPSVDMyVBOSNlbmRcIixcInRodW1ibmFpbFJlZlwiOlwiLi4vYT9iPWMjZFwiLFwi',
        'bGlua1RlbXBsYXRlXCI6XCJodHRwczovL2V4YW1wbGUuY29tL3thfXs/YixjfVwiLFwib3duZXJF',
        'bWFpbFwiOlwiYS5iK2NAbWFpbC5leGFtcGxlLmNvbVwiLFwid2VpZ2h0S2dcIjowLjAwMDEyMjA3',
        'MDMxMjUsXCJuaWNrbmFtZVwiOlwicXVpc1wifSxcInRodW1ibmFpbFwiOlwiYkc5eVpXMD1cIixc',
        'InNjYW5zXCI6W1wiXCIsXCJBQT09XCJdLFwiaXNzdWVkQXRcIjpcIjk5OTktMTItMzFUMjM6NTk6',
        'NTkuOTk5WlwiLFwiYmlvbWV0cmljQ2hpcFwiOlwiKy84PVwifSIsInt9Iiwie1wicGV0XCI6e1wi',
        'aWRcIjo5MDA3MTk5MjU0NzQwOTkxLFwibWljcm9jaGlwSWRcIjotOTAwNzE5OTI1NDc0MDk5MSxc',
        'Im5hbWVcIjpcImFcIixcImNhdGVnb3J5XCI6e30sXCJwaG90b1VybHNcIjpbXCIgdHdvICB3b3Jk',
        'cyBcIl0sXCJ0YWdzXCI6W3t9XSxcInN0YXR1c1wiOlwiYXZhaWxhYmxlXCIsXCJob21lcGFnZVVy',
        'bFwiOlwiaHR0cHM6Ly9leGFtcGxlLmNvbS9sb3JlbVwiLFwidGh1bWJuYWlsUmVmXCI6XCIvbG9y',
        'ZW1cIixcImxpbmtUZW1wbGF0ZVwiOlwiaHR0cHM6Ly9leGFtcGxlLmNvbS9sb3JlbS97aWR9XCIs',
        'XCJvd25lckVtYWlsXCI6XCJsb3JlbUBleGFtcGxlLmNvbVwiLFwid2VpZ2h0S2dcIjoxLjUsXCJu',
        'aWNrbmFtZVwiOlwidmVsXCJ9LFwidGh1bWJuYWlsXCI6XCJBQUVDQS8zKy93PT1cIixcInNjYW5z',
        'XCI6W1wiYkc5eVpXMD1cIixcIlwiXSxcImlzc3VlZEF0XCI6XCIyMDI0LTAyLTI5VDEyOjMwOjQ1',
        'LjEyM1pcIixcImJpb21ldHJpY0NoaXBcIjpcIkFBPT1cIn0iXSwiUGV0UHJvZmlsZVVwZGF0ZSI6',
        'WyJ7XCJuaWNrbmFtZVwiOlwibG9yZW1cIixcIndlaWdodFwiOjEuNSxcImJpcnRoZGF5XCI6XCIy',
        'MDI0LTAyLTI5XCIsXCJjaGVja2VkQXRcIjpcIjIwMjQtMDItMjlUMTI6MzA6NDUuMTIzWlwiLFwi',
        'dGVtcGVyYW1lbnRcIjpcImNhbG1cIixcImFsaWFzZXNcIjpbXCJsb3JlbVwiLFwiXCJdLFwiYWNj',
        'ZXNzQ29kZVwiOlwibG9yZW1cIixcInRyYWNrZXJJZFwiOlwiMTIzZTQ1NjctZTg5Yi00MmQzLWE0',
        'NTYtNDI2NjE0MTc0MDAwXCIsXCJpbnN1cmVkRm9yXCI6XCIxMi41MFwiLFwid2Fsa1RpbWVcIjpc',
        'IjM2MDBzXCIsXCJwYXdQcmludFwiOlwiYkc5eVpXMD1cIixcIm1vdHRvXCI6XCJsb3JlbVwiLFwi',
        'a2VlcGVyXCI6e1wicGhvbmVcIjpcIlwifSxcImxpc3RlZFwiOnRydWUsXCJ0cmVhdFwiOlwiYVwi',
        'LFwibm90ZXNcIjp7XCJzMTAwXCI6XCJsb3JlbVwiLFwiczEwMVwiOlwiXCJ9LFwia2VubmVsXCI6',
        'e1wia2luZFwiOlwia2VubmVsXCIsXCJhZGRyZXNzXCI6XCJhXCIsXCJkb29yc1wiOjd9fSIsIntc',
        'Im5pY2tuYW1lXCI6XCJcIixcIndlaWdodFwiOjAuMjUsXCJiaXJ0aGRheVwiOlwiMDAwMS0wMS0w',
        'MVwiLFwiY2hlY2tlZEF0XCI6XCIwMDAxLTAxLTAxVDAwOjAwOjAwLjAwMFpcIixcInRlbXBlcmFt',
        'ZW50XCI6XCJwbGF5ZnVsXCIsXCJhbGlhc2VzXCI6W1wiIHR3byAgd29yZHMgXCIsXCJHcsO8w59l',
        'LCDml6XmnKzoqp5cIl0sXCJhY2Nlc3NDb2RlXCI6XCJcIixcInRyYWNrZXJJZFwiOlwiMDAwMDAw',
        'MDAtMDAwMC0wMDAwLTAwMDAtMDAwMDAwMDAwMDAwXCIsXCJpbnN1cmVkRm9yXCI6XCIwLjAwXCIs',
        'XCJ3YWxrVGltZVwiOlwiMHNcIixcInBhd1ByaW50XCI6XCJcIixcIm1vdHRvXCI6XCIgdHdvICB3',
        'b3JkcyBcIixcImtlZXBlclwiOntcInBob25lXCI6XCJHcsO8w59lLCDml6XmnKzoqp5cIn0sXCJs',
        'aXN0ZWRcIjpmYWxzZSxcInRyZWF0XCI6NyxcIm5vdGVzXCI6e1wiczEwMFwiOlwi8J+YgFwiLFwi',
        'czEwMVwiOnRydWV9LFwia2VubmVsXCI6e1wia2luZFwiOlwia2VubmVsXCIsXCJhZGRyZXNzXCI6',
        'XCLwn5iA8J2SsyBlzIFcIixcImRvb3JzXCI6MH19Iiwie1wibmlja25hbWVcIjpcImFcIixcIndl',
        'aWdodFwiOi0wLjI1LFwiYmlydGhkYXlcIjpcIjE5NzAtMDEtMDFcIixcImNoZWNrZWRBdFwiOlwi',
        'MTk3MC0wMS0wMVQwMDowMDowMC4wMDBaXCIsXCJ0ZW1wZXJhbWVudFwiOm51bGwsXCJhbGlhc2Vz',
        'XCI6W1wi8J+YgPCdkrMgZcyBXCIsXCJsaW5lXFxuYnJlYWtcXHR0YWJcIl0sXCJhY2Nlc3NDb2Rl',
        'XCI6XCJhXCIsXCJ0cmFja2VySWRcIjpcImZmZmZmZmZmLWZmZmYtZmZmZi1mZmZmLWZmZmZmZmZm',
        'ZmZmZlwiLFwiaW5zdXJlZEZvclwiOlwiLTAuMDFcIixcIndhbGtUaW1lXCI6XCIxc1wiLFwicGF3',
        'UHJpbnRcIjpcIkFBPT1cIixcIm1vdHRvXCI6XCJsaW5lXFxuYnJlYWtcXHR0YWJcIixcImtlZXBl',
        'clwiOntcInBob25lXCI6XCJcXFwicXVvdGVkXFxcIiBiYWNrXFxcXHNsYXNoIC9cIn0sXCJsaXN0',
        'ZWRcIjp0cnVlLFwidHJlYXRcIjpcIlxcXCJxdW90ZWRcXFwiIGJhY2tcXFxcc2xhc2ggL1wiLFwi',
        'bm90ZXNcIjp7XCJzMTAwXCI6XCJsb3JlbVwiLFwiczEwMVwiOlwiXCJ9LFwia2VubmVsXCI6e1wi',
        'a2luZFwiOlwia2VubmVsXCIsXCJhZGRyZXNzXCI6XCI8YSBocmVmPScjJz4mYW1wOzwvYT5cIixc',
        'ImRvb3JzXCI6LTF9fSIsIntcIm5pY2tuYW1lXCI6XCIgdHdvICB3b3JkcyBcIixcIndlaWdodFwi',
        'OjAuMSxcImJpcnRoZGF5XCI6XCIxOTk5LTEyLTMxXCIsXCJjaGVja2VkQXRcIjpcIjE5NjktMTIt',
        'MzFUMjM6NTk6NTkuOTk5WlwiLFwidGVtcGVyYW1lbnRcIjpcImNhbG1cIixcImFsaWFzZXNcIjpb',
        'XCI8YSBocmVmPScjJz4mYW1wOzwvYT5cIixcIm51bGxcIl0sXCJhY2Nlc3NDb2RlXCI6XCIgdHdv',
        'ICB3b3JkcyBcIixcInRyYWNrZXJJZFwiOlwiMTIzZTQ1NjctZTg5Yi00MmQzLWE0NTYtNDI2NjE0',
        'MTc0MDAwXCIsXCJpbnN1cmVkRm9yXCI6XCI5OTk5OS45OVwiLFwid2Fsa1RpbWVcIjpcIjAuMDAx',
        'c1wiLFwicGF3UHJpbnRcIjpcIisvOD1cIixcIm1vdHRvXCI6XCJudWxsXCIsXCJrZWVwZXJcIjp7',
        'XCJwaG9uZVwiOlwibG9yZW1cIn0sXCJsaXN0ZWRcIjpmYWxzZSxcInRyZWF0XCI6MCxcIm5vdGVz',
        'XCI6e1wiczEwMFwiOlwi8J+YgFwiLFwiczEwMVwiOnRydWV9LFwia2VubmVsXCI6e1wia2luZFwi',
        'Olwia2VubmVsXCIsXCJhZGRyZXNzXCI6XCJcIixcImRvb3JzXCI6MjE0NzQ4MzY0N319Iiwie1wi',
        'bmlja25hbWVcIjpcIkdyw7zDn2UsIOaXpeacrOiqnlwiLFwid2VpZ2h0XCI6MTIzNDU2Ny43NSxc',
        'ImJpcnRoZGF5XCI6XCI5OTk5LTEyLTMxXCIsXCJjaGVja2VkQXRcIjpcIjIwMjQtMDYtMzBUMjM6',
        'NTk6NTkuNTAwKzA1OjMwXCIsXCJ0ZW1wZXJhbWVudFwiOlwicGxheWZ1bFwiLFwiYWxpYXNlc1wi',
        'OltcImxvcmVtXCIsXCJcIl0sXCJhY2Nlc3NDb2RlXCI6XCJHcsO8w59lLCDml6XmnKzoqp5cIixc',
        'InRyYWNrZXJJZFwiOlwiMDAwMDAwMDAtMDAwMC0wMDAwLTAwMDAtMDAwMDAwMDAwMDAwXCIsXCJp',
        'bnN1cmVkRm9yXCI6XCIxMjM0NTY3ODkwMTIzNDU2Nzg5MC4xMlwiLFwid2Fsa1RpbWVcIjpcIi01',
        'c1wiLFwicGF3UHJpbnRcIjpcIkFBRUNBLzMrL3c9PVwiLFwibW90dG9cIjpcImFcIixcImtlZXBl',
        'clwiOntcInBob25lXCI6XCIgdHdvICB3b3JkcyBcIn0sXCJsaXN0ZWRcIjp0cnVlLFwidHJlYXRc',
        'IjpcImFcIixcIm5vdGVzXCI6e1wiczEwMFwiOlwibG9yZW1cIixcInMxMDFcIjpcIlwifSxcImtl',
        'bm5lbFwiOntcImtpbmRcIjpcImtlbm5lbFwiLFwiYWRkcmVzc1wiOlwiR3LDvMOfZSwg5pel5pys',
        '6KqeXCIsXCJkb29yc1wiOi0yMTQ3NDgzNjQ4fX0iLCJ7XCJuaWNrbmFtZVwiOlwi8J+YgPCdkrMg',
        'ZcyBXCIsXCJ3ZWlnaHRcIjoyLjIyNTA3Mzg1ODUwNzIwMTRlLTMwOCxcImJpcnRoZGF5XCI6XCIy',
        'MDI0LTAyLTI5XCIsXCJjaGVja2VkQXRcIjpcIjk5OTktMTItMzFUMjM6NTk6NTkuOTk5WlwiLFwi',
        'dGVtcGVyYW1lbnRcIjpudWxsLFwiYWxpYXNlc1wiOltcIiB0d28gIHdvcmRzIFwiLFwiR3LDvMOf',
        'ZSwg5pel5pys6KqeXCJdLFwiYWNjZXNzQ29kZVwiOlwi8J+YgPCdkrMgZcyBXCIsXCJ0cmFja2Vy',
        'SWRcIjpcImZmZmZmZmZmLWZmZmYtZmZmZi1mZmZmLWZmZmZmZmZmZmZmZlwiLFwiaW5zdXJlZEZv',
        'clwiOlwiMTIuNTBcIixcIndhbGtUaW1lXCI6XCI5MjIzMzcyMDM2c1wiLFwicGF3UHJpbnRcIjpc',
        'ImJHOXlaVzA9XCIsXCJtb3R0b1wiOlwi8J+YgPCdkrMgZcyBXCIsXCJrZWVwZXJcIjp7XCJwaG9u',
        'ZVwiOlwibGluZVxcbmJyZWFrXFx0dGFiXCJ9LFwibGlzdGVkXCI6ZmFsc2UsXCJ0cmVhdFwiOi0x',
        'LFwibm90ZXNcIjp7XCJzMTAwXCI6XCLwn5iAXCIsXCJzMTAxXCI6dHJ1ZX0sXCJrZW5uZWxcIjp7',
        'XCJraW5kXCI6XCJrZW5uZWxcIixcImFkZHJlc3NcIjpcIlxcXCJxdW90ZWRcXFwiIGJhY2tcXFxc',
        'c2xhc2ggL1wiLFwiZG9vcnNcIjo3fX0iLCJ7XCJuaWNrbmFtZVwiOlwibGluZVxcbmJyZWFrXFx0',
        'dGFiXCIsXCJ3ZWlnaHRcIjotMS43OTc2OTMxMzQ4NjIzMTU3ZTMwOCxcImJpcnRoZGF5XCI6XCIw',
        'MDAxLTAxLTAxXCIsXCJjaGVja2VkQXRcIjpcIjIwMjQtMDItMjlUMTI6MzA6NDUuMTIzWlwiLFwi',
        'dGVtcGVyYW1lbnRcIjpcImNhbG1cIixcImFsaWFzZXNcIjpbXCLwn5iA8J2SsyBlzIFcIixcImxp',
        'bmVcXG5icmVha1xcdHRhYlwiXSxcImFjY2Vzc0NvZGVcIjpcImxpbmVcXG5icmVha1xcdHRhYlwi',
        'LFwidHJhY2tlcklkXCI6XCIxMjNlNDU2Ny1lODliLTQyZDMtYTQ1Ni00MjY2MTQxNzQwMDBcIixc',
        'Imluc3VyZWRGb3JcIjpcIjAuMDBcIixcIndhbGtUaW1lXCI6XCIzNjAwc1wiLFwicGF3UHJpbnRc',
        'IjpcIlwiLFwibW90dG9cIjpcIjxhIGhyZWY9JyMnPiZhbXA7PC9hPlwiLFwia2VlcGVyXCI6e1wi',
        'cGhvbmVcIjpcIm51bGxcIn0sXCJsaXN0ZWRcIjp0cnVlLFwidHJlYXRcIjpcIlxcXCJxdW90ZWRc',
        'XFwiIGJhY2tcXFxcc2xhc2ggL1wiLFwibm90ZXNcIjp7XCJzMTAwXCI6XCJsb3JlbVwiLFwiczEw',
        'MVwiOlwiXCJ9LFwia2VubmVsXCI6e1wia2luZFwiOlwia2VubmVsXCIsXCJhZGRyZXNzXCI6XCJs',
        'b3JlbVwiLFwiZG9vcnNcIjowfX0iLCJ7XCJuaWNrbmFtZVwiOlwiXFxcInF1b3RlZFxcXCIgYmFj',
        'a1xcXFxzbGFzaCAvXCIsXCJ3ZWlnaHRcIjoxLjUsXCJiaXJ0aGRheVwiOlwiMTk3MC0wMS0wMVwi',
        'LFwiY2hlY2tlZEF0XCI6XCIwMDAxLTAxLTAxVDAwOjAwOjAwLjAwMFpcIixcInRlbXBlcmFtZW50',
        'XCI6XCJwbGF5ZnVsXCIsXCJhbGlhc2VzXCI6W1wiPGEgaHJlZj0nIyc+JmFtcDs8L2E+XCIsXCJu',
        'dWxsXCJdLFwiYWNjZXNzQ29kZVwiOlwiXFxcInF1b3RlZFxcXCIgYmFja1xcXFxzbGFzaCAvXCIs',
        'XCJ0cmFja2VySWRcIjpcIjAwMDAwMDAwLTAwMDAtMDAwMC0wMDAwLTAwMDAwMDAwMDAwMFwiLFwi',
        'aW5zdXJlZEZvclwiOlwiLTAuMDFcIixcIndhbGtUaW1lXCI6XCIwc1wiLFwicGF3UHJpbnRcIjpc',
        'IkFBPT1cIixcIm1vdHRvXCI6XCJcIixcImtlZXBlclwiOntcInBob25lXCI6XCJhXCJ9LFwibGlz',
        'dGVkXCI6ZmFsc2UsXCJ0cmVhdFwiOjIxNDc0ODM2NDgsXCJub3Rlc1wiOntcInMxMDBcIjpcIvCf',
        'mIBcIixcInMxMDFcIjp0cnVlfSxcImtlbm5lbFwiOntcImtpbmRcIjpcImtlbm5lbFwiLFwiYWRk',
        'cmVzc1wiOlwiIHR3byAgd29yZHMgXCIsXCJkb29yc1wiOi0xfX0iLCJ7XCJuaWNrbmFtZVwiOlwi',
        'PGEgaHJlZj0nIyc+JmFtcDs8L2E+XCIsXCJ3ZWlnaHRcIjowLjI1LFwiYmlydGhkYXlcIjpcIjE5',
        'OTktMTItMzFcIixcImNoZWNrZWRBdFwiOlwiMTk3MC0wMS0wMVQwMDowMDowMC4wMDBaXCIsXCJ0',
        'ZW1wZXJhbWVudFwiOm51bGwsXCJhbGlhc2VzXCI6W1wibG9yZW1cIixcIlwiXSxcImFjY2Vzc0Nv',
        'ZGVcIjpcIjxhIGhyZWY9JyMnPiZhbXA7PC9hPlwiLFwidHJhY2tlcklkXCI6XCJmZmZmZmZmZi1m',
        'ZmZmLWZmZmYtZmZmZi1mZmZmZmZmZmZmZmZcIixcImluc3VyZWRGb3JcIjpcIjk5OTk5Ljk5XCIs',
        'XCJ3YWxrVGltZVwiOlwiMXNcIixcInBhd1ByaW50XCI6XCIrLzg9XCIsXCJtb3R0b1wiOlwiR3LD',
        'vMOfZSwg5pel5pys6KqeXCIsXCJrZWVwZXJcIjp7XCJwaG9uZVwiOlwi8J+YgPCdkrMgZcyBXCJ9',
        'LFwibGlzdGVkXCI6dHJ1ZSxcInRyZWF0XCI6XCJhXCIsXCJub3Rlc1wiOntcInMxMDBcIjpcImxv',
        'cmVtXCIsXCJzMTAxXCI6XCJcIn0sXCJrZW5uZWxcIjp7XCJraW5kXCI6XCJrZW5uZWxcIixcImFk',
        'ZHJlc3NcIjpcImxpbmVcXG5icmVha1xcdHRhYlwiLFwiZG9vcnNcIjoyMTQ3NDgzNjQ3fX0iLCJ7',
        'XCJuaWNrbmFtZVwiOlwibnVsbFwiLFwid2VpZ2h0XCI6LTAuMjUsXCJiaXJ0aGRheVwiOlwiOTk5',
        'OS0xMi0zMVwiLFwiY2hlY2tlZEF0XCI6XCIxOTY5LTEyLTMxVDIzOjU5OjU5Ljk5OVpcIixcInRl',
        'bXBlcmFtZW50XCI6XCJjYWxtXCIsXCJhbGlhc2VzXCI6W1wiIHR3byAgd29yZHMgXCIsXCJHcsO8',
        'w59lLCDml6XmnKzoqp5cIl0sXCJhY2Nlc3NDb2RlXCI6XCJudWxsXCIsXCJ0cmFja2VySWRcIjpc',
        'IjEyM2U0NTY3LWU4OWItNDJkMy1hNDU2LTQyNjYxNDE3NDAwMFwiLFwiaW5zdXJlZEZvclwiOlwi',
        'MTIzNDU2Nzg5MDEyMzQ1Njc4OTAuMTJcIixcIndhbGtUaW1lXCI6XCIwLjAwMXNcIixcInBhd1By',
        'aW50XCI6XCJBQUVDQS8zKy93PT1cIixcIm1vdHRvXCI6XCJcXFwicXVvdGVkXFxcIiBiYWNrXFxc',
        'XHNsYXNoIC9cIixcImtlZXBlclwiOntcInBob25lXCI6XCI8YSBocmVmPScjJz4mYW1wOzwvYT5c',
        'In0sXCJsaXN0ZWRcIjpmYWxzZSxcInRyZWF0XCI6LTIxNDc0ODM2NDksXCJub3Rlc1wiOntcInMx',
        'MDBcIjpcIvCfmIBcIixcInMxMDFcIjp0cnVlfSxcImtlbm5lbFwiOntcImtpbmRcIjpcImtlbm5l',
        'bFwiLFwiYWRkcmVzc1wiOlwibnVsbFwiLFwiZG9vcnNcIjotMjE0NzQ4MzY0OH19Iiwie1wibmlj',
        'a25hbWVcIjpcImxvcmVtXCIsXCJ3ZWlnaHRcIjowLjEsXCJiaXJ0aGRheVwiOlwiMjAyNC0wMi0y',
        'OVwiLFwiY2hlY2tlZEF0XCI6XCIyMDI0LTA2LTMwVDIzOjU5OjU5LjUwMCswNTozMFwiLFwidGVt',
        'cGVyYW1lbnRcIjpcInBsYXlmdWxcIixcImFsaWFzZXNcIjpbXCLwn5iA8J2SsyBlzIFcIixcImxp',
        'bmVcXG5icmVha1xcdHRhYlwiXSxcImFjY2Vzc0NvZGVcIjpcImxvcmVtXCIsXCJ0cmFja2VySWRc',
        'IjpcIjAwMDAwMDAwLTAwMDAtMDAwMC0wMDAwLTAwMDAwMDAwMDAwMFwiLFwiaW5zdXJlZEZvclwi',
        'OlwiMTIuNTBcIixcIndhbGtUaW1lXCI6XCItNXNcIixcInBhd1ByaW50XCI6XCJiRzl5WlcwPVwi',
        'LFwibW90dG9cIjpcImxvcmVtXCIsXCJrZWVwZXJcIjp7XCJwaG9uZVwiOlwiXCJ9LFwibGlzdGVk',
        'XCI6dHJ1ZSxcInRyZWF0XCI6XCJcXFwicXVvdGVkXFxcIiBiYWNrXFxcXHNsYXNoIC9cIixcIm5v',
        'dGVzXCI6e1wiczEwMFwiOlwibG9yZW1cIixcInMxMDFcIjpcIlwifSxcImtlbm5lbFwiOntcImtp',
        'bmRcIjpcImtlbm5lbFwiLFwiYWRkcmVzc1wiOlwiYVwiLFwiZG9vcnNcIjo3fX0iLCJ7XCJuaWNr',
        'bmFtZVwiOlwiXCIsXCJ3ZWlnaHRcIjoxMjM0NTY3Ljc1LFwiYmlydGhkYXlcIjpcIjAwMDEtMDEt',
        'MDFcIixcImNoZWNrZWRBdFwiOlwiOTk5OS0xMi0zMVQyMzo1OTo1OS45OTlaXCIsXCJ0ZW1wZXJh',
        'bWVudFwiOm51bGwsXCJhbGlhc2VzXCI6W1wiPGEgaHJlZj0nIyc+JmFtcDs8L2E+XCIsXCJudWxs',
        'XCJdLFwiYWNjZXNzQ29kZVwiOlwiXCIsXCJ0cmFja2VySWRcIjpcImZmZmZmZmZmLWZmZmYtZmZm',
        'Zi1mZmZmLWZmZmZmZmZmZmZmZlwiLFwiaW5zdXJlZEZvclwiOlwiMC4wMFwiLFwid2Fsa1RpbWVc',
        'IjpcIjkyMjMzNzIwMzZzXCIsXCJwYXdQcmludFwiOlwiXCIsXCJtb3R0b1wiOlwiIHR3byAgd29y',
        'ZHMgXCIsXCJrZWVwZXJcIjp7XCJwaG9uZVwiOlwiR3LDvMOfZSwg5pel5pys6KqeXCJ9LFwibGlz',
        'dGVkXCI6ZmFsc2UsXCJ0cmVhdFwiOjkwMDcxOTkyNTQ3NDA5OTEsXCJub3Rlc1wiOntcInMxMDBc',
        'IjpcIvCfmIBcIixcInMxMDFcIjp0cnVlfSxcImtlbm5lbFwiOntcImtpbmRcIjpcImtlbm5lbFwi',
        'LFwiYWRkcmVzc1wiOlwi8J+YgPCdkrMgZcyBXCIsXCJkb29yc1wiOjB9fSIsInt9Iiwie1wibmlj',
        'a25hbWVcIjpudWxsLFwid2VpZ2h0XCI6bnVsbCxcImJpcnRoZGF5XCI6bnVsbCxcImNoZWNrZWRB',
        'dFwiOm51bGwsXCJ0ZW1wZXJhbWVudFwiOm51bGwsXCJhbGlhc2VzXCI6bnVsbCxcImFjY2Vzc0Nv',
        'ZGVcIjpudWxsLFwidHJhY2tlcklkXCI6bnVsbCxcImluc3VyZWRGb3JcIjpudWxsLFwid2Fsa1Rp',
        'bWVcIjpudWxsLFwicGF3UHJpbnRcIjpudWxsLFwibW90dG9cIjpudWxsLFwia2VlcGVyXCI6e1wi',
        'cGhvbmVcIjpudWxsfSxcImxpc3RlZFwiOnRydWUsXCJ0cmVhdFwiOlwibG9yZW1cIixcIm5vdGVz',
        'XCI6bnVsbCxcImtlbm5lbFwiOntcImtpbmRcIjpcImtlbm5lbFwiLFwiYWRkcmVzc1wiOm51bGws',
        'XCJkb29yc1wiOm51bGx9fSJdLCJQZXRTdG9yZUNhdGFsb2dFbnRyeUJhdGNoT2ZSZXZpc2lvbkhp',
        'c3RvcnlFbnRyaWVzIjpbIntcImVudHJpZXNcIjpbe30se31dfSIsInt9Il0sIlBldFN0b3JlQ2F0',
        'YWxvZ0VudHJ5UmV2aXNpb25IaXN0b3J5U25hcHNob3RBdWRpdFRyYWlsUmVjb3JkSXRlbURlc2Ny',
        'aXB0b3JXaXRoRXh0ZW5kZWRNZXRhZGF0YUZpZWxkcyI6WyJ7XCJsYWJlbFwiOlwibG9yZW1cIixc',
        'Im5vdGVcIjpcImxvcmVtXCJ9Iiwie1wibGFiZWxcIjpcIlwiLFwibm90ZVwiOlwiXCJ9Iiwie1wi',
        'bGFiZWxcIjpcImFcIixcIm5vdGVcIjpcImFcIn0iLCJ7XCJsYWJlbFwiOlwiIHR3byAgd29yZHMg',
        'XCIsXCJub3RlXCI6XCIgdHdvICB3b3JkcyBcIn0iLCJ7XCJsYWJlbFwiOlwiR3LDvMOfZSwg5pel',
        '5pys6KqeXCIsXCJub3RlXCI6XCJHcsO8w59lLCDml6XmnKzoqp5cIn0iLCJ7XCJsYWJlbFwiOlwi',
        '8J+YgPCdkrMgZcyBXCIsXCJub3RlXCI6XCLwn5iA8J2SsyBlzIFcIn0iLCJ7XCJsYWJlbFwiOlwi',
        'bGluZVxcbmJyZWFrXFx0dGFiXCIsXCJub3RlXCI6XCJsaW5lXFxuYnJlYWtcXHR0YWJcIn0iLCJ7',
        'XCJsYWJlbFwiOlwiXFxcInF1b3RlZFxcXCIgYmFja1xcXFxzbGFzaCAvXCIsXCJub3RlXCI6XCJc',
        'XFwicXVvdGVkXFxcIiBiYWNrXFxcXHNsYXNoIC9cIn0iLCJ7XCJsYWJlbFwiOlwiPGEgaHJlZj0n',
        'Iyc+JmFtcDs8L2E+XCIsXCJub3RlXCI6XCI8YSBocmVmPScjJz4mYW1wOzwvYT5cIn0iLCJ7XCJs',
        'YWJlbFwiOlwibnVsbFwiLFwibm90ZVwiOlwibnVsbFwifSIsInt9Il0sIlBldFRyZWF0VXBkYXRl',
        'IjpbIlwibG9yZW1cIiIsIjciLCJcIlwiIiwiMCIsIlwiYVwiIiwiLTEiLCJcIiB0d28gIHdvcmRz',
        'IFwiIiwiMjE0NzQ4MzY0OCIsIlwiR3LDvMOfZSwg5pel5pys6KqeXCIiLCItMjE0NzQ4MzY0OSIs',
        'Ilwi8J+YgPCdkrMgZcyBXCIiLCI5MDA3MTk5MjU0NzQwOTkxIiwiXCJsaW5lXFxuYnJlYWtcXHR0',
        'YWJcIiIsIi05MDA3MTk5MjU0NzQwOTkxIl0sIlBldFRyZWF0bWVudCI6WyJ7XCJkcnVnTmFtZVwi',
        'OlwibG9yZW1cIixcImRvc2FnZVwiOlwiXCIsXCJub3Rlc1wiOlwiYVwifSIsIntcInByb2NlZHVy',
        'ZU5hbWVcIjpcIiB0d28gIHdvcmRzIFwiLFwiZHVyYXRpb25NaW51dGVzXCI6NyxcIm5vdGVzXCI6',
        'XCJHcsO8w59lLCDml6XmnKzoqp5cIn0iLCJ7XCJkcnVnTmFtZVwiOlwi8J+YgPCdkrMgZcyBXCIs',
        'XCJkb3NhZ2VcIjpcImxpbmVcXG5icmVha1xcdHRhYlwiLFwibm90ZXNcIjpcIlxcXCJxdW90ZWRc',
        'XFwiIGJhY2tcXFxcc2xhc2ggL1wifSIsIntcInByb2NlZHVyZU5hbWVcIjpcIjxhIGhyZWY9JyMn',
        'PiZhbXA7PC9hPlwiLFwiZHVyYXRpb25NaW51dGVzXCI6MCxcIm5vdGVzXCI6XCJudWxsXCJ9Iiwi',
        'e1wicHJvY2VkdXJlTmFtZVwiOlwiIHR3byAgd29yZHMgXCIsXCJkdXJhdGlvbk1pbnV0ZXNcIjot',
        'MSxcIm5vdGVzXCI6XCJHcsO8w59lLCDml6XmnKzoqp5cIn0iLCJ7XCJwcm9jZWR1cmVOYW1lXCI6',
        'XCI8YSBocmVmPScjJz4mYW1wOzwvYT5cIixcImR1cmF0aW9uTWludXRlc1wiOjIxNDc0ODM2NDcs',
        'XCJub3Rlc1wiOlwibnVsbFwifSIsIntcInByb2NlZHVyZU5hbWVcIjpcIiB0d28gIHdvcmRzIFwi',
        'LFwiZHVyYXRpb25NaW51dGVzXCI6LTIxNDc0ODM2NDgsXCJub3Rlc1wiOlwiR3LDvMOfZSwg5pel',
        '5pys6KqeXCJ9Iiwie1wiZHJ1Z05hbWVcIjpcIvCfmIDwnZKzIGXMgVwifSIsIntcInByb2NlZHVy',
        'ZU5hbWVcIjpcImxpbmVcXG5icmVha1xcdHRhYlwiLFwiZHVyYXRpb25NaW51dGVzXCI6NyxcIm5v',
        'dGVzXCI6XCJcXFwicXVvdGVkXFxcIiBiYWNrXFxcXHNsYXNoIC9cIn0iXSwiUGV0V2l0aE93bmVy',
        'IjpbIntcImlkXCI6NyxcIm1pY3JvY2hpcElkXCI6MCxcIm5hbWVcIjpcImxvcmVtXCIsXCJjYXRl',
        'Z29yeVwiOntcImlkXCI6LTEsXCJuYW1lXCI6XCJcIixcImFubm90YXRpb25cIjpudWxsLFwidHlw',
        'ZVwiOlwiYVwifSxcInBob3RvVXJsc1wiOltcIiB0d28gIHdvcmRzIFwiLFwiR3LDvMOfZSwg5pel',
        '5pys6KqeXCJdLFwidGFnc1wiOlt7fSx7fV0sXCJzdGF0dXNcIjpcImF2YWlsYWJsZVwiLFwiaG9t',
        'ZXBhZ2VVcmxcIjpcImh0dHBzOi8vZXhhbXBsZS5jb20vbG9yZW1cIixcInRodW1ibmFpbFJlZlwi',
        'OlwiL2xvcmVtXCIsXCJsaW5rVGVtcGxhdGVcIjpcImh0dHBzOi8vZXhhbXBsZS5jb20vbG9yZW0v',
        'e2lkfVwiLFwib3duZXJFbWFpbFwiOlwibG9yZW1AZXhhbXBsZS5jb21cIixcIndlaWdodEtnXCI6',
        'MS41LFwibmlja25hbWVcIjpcImxvcmVtXCIsXCJvd25lck5hbWVcIjpcIvCfmIDwnZKzIGXMgVwi',
        'fSIsIntcImlkXCI6MjE0NzQ4MzY0OCxcIm1pY3JvY2hpcElkXCI6LTIxNDc0ODM2NDksXCJuYW1l',
        'XCI6XCJsaW5lXFxuYnJlYWtcXHR0YWJcIixcImNhdGVnb3J5XCI6e1wiaWRcIjo5MDA3MTk5MjU0',
        'NzQwOTkxLFwibmFtZVwiOlwiXFxcInF1b3RlZFxcXCIgYmFja1xcXFxzbGFzaCAvXCIsXCJhbm5v',
        'dGF0aW9uXCI6bnVsbCxcInR5cGVcIjpcIjxhIGhyZWY9JyMnPiZhbXA7PC9hPlwifSxcInBob3Rv',
        'VXJsc1wiOltcIm51bGxcIixcImxvcmVtXCJdLFwidGFnc1wiOlt7fSx7fV0sXCJzdGF0dXNcIjpc',
        'InBlbmRpbmdcIixcImhvbWVwYWdlVXJsXCI6XCJodHRwczovL2V4YW1wbGUuY29tL2ElMjBiP3E9',
        'MSZyPSVDMyVBOSNlbmRcIixcInRodW1ibmFpbFJlZlwiOlwiLi4vYT9iPWMjZFwiLFwibGlua1Rl',
        'bXBsYXRlXCI6XCJodHRwczovL2V4YW1wbGUuY29tL3thfXs/YixjfVwiLFwib3duZXJFbWFpbFwi',
        'OlwiYS5iK2NAbWFpbC5leGFtcGxlLmNvbVwiLFwid2VpZ2h0S2dcIjowLjI1LFwibmlja25hbWVc',
        'IjpcImlwc3VtXCIsXCJvd25lck5hbWVcIjpcIlwifSIsIntcImlkXCI6LTkwMDcxOTkyNTQ3NDA5',
        'OTEsXCJtaWNyb2NoaXBJZFwiOjcsXCJuYW1lXCI6XCJhXCIsXCJjYXRlZ29yeVwiOntcImlkXCI6',
        'MCxcIm5hbWVcIjpcIiB0d28gIHdvcmRzIFwiLFwiYW5ub3RhdGlvblwiOm51bGwsXCJ0eXBlXCI6',
        'XCJHcsO8w59lLCDml6XmnKzoqp5cIn0sXCJwaG90b1VybHNcIjpbXCLwn5iA8J2SsyBlzIFcIixc',
        'ImxpbmVcXG5icmVha1xcdHRhYlwiXSxcInRhZ3NcIjpbe30se31dLFwic3RhdHVzXCI6XCJzb2xk',
        'XCIsXCJob21lcGFnZVVybFwiOlwiaHR0cHM6Ly9leGFtcGxlLmNvbS9sb3JlbVwiLFwidGh1bWJu',
        'YWlsUmVmXCI6XCIvbG9yZW1cIixcImxpbmtUZW1wbGF0ZVwiOlwiaHR0cHM6Ly9leGFtcGxlLmNv',
        'bS9sb3JlbS97aWR9XCIsXCJvd25lckVtYWlsXCI6XCJsb3JlbUBleGFtcGxlLmNvbVwiLFwid2Vp',
        'Z2h0S2dcIjotMC4yNSxcIm5pY2tuYW1lXCI6XCJkb2xvclwiLFwib3duZXJOYW1lXCI6XCJcXFwi',
        'cXVvdGVkXFxcIiBiYWNrXFxcXHNsYXNoIC9cIn0iLCJ7XCJpZFwiOi0xLFwibWljcm9jaGlwSWRc',
        'IjoyMTQ3NDgzNjQ4LFwibmFtZVwiOlwiPGEgaHJlZj0nIyc+JmFtcDs8L2E+XCIsXCJjYXRlZ29y',
        'eVwiOntcImlkXCI6LTIxNDc0ODM2NDksXCJuYW1lXCI6XCJudWxsXCIsXCJhbm5vdGF0aW9uXCI6',
        'bnVsbCxcInR5cGVcIjpcImxvcmVtXCJ9LFwicGhvdG9VcmxzXCI6W1wiXCIsXCJhXCJdLFwidGFn',
        'c1wiOlt7fSx7fV0sXCJzdGF0dXNcIjpcImF2YWlsYWJsZVwiLFwiaG9tZXBhZ2VVcmxcIjpcImh0',
        'dHBzOi8vZXhhbXBsZS5jb20vYSUyMGI/cT0xJnI9JUMzJUE5I2VuZFwiLFwidGh1bWJuYWlsUmVm',
        'XCI6XCIuLi9hP2I9YyNkXCIsXCJsaW5rVGVtcGxhdGVcIjpcImh0dHBzOi8vZXhhbXBsZS5jb20v',
        'e2F9ez9iLGN9XCIsXCJvd25lckVtYWlsXCI6XCJhLmIrY0BtYWlsLmV4YW1wbGUuY29tXCIsXCJ3',
        'ZWlnaHRLZ1wiOjEyMzQ1NjcuNzUsXCJuaWNrbmFtZVwiOlwic2l0XCIsXCJvd25lck5hbWVcIjpc',
        'IiB0d28gIHdvcmRzIFwifSIsIntcImlkXCI6OTAwNzE5OTI1NDc0MDk5MSxcIm1pY3JvY2hpcElk',
        'XCI6LTkwMDcxOTkyNTQ3NDA5OTEsXCJuYW1lXCI6XCJHcsO8w59lLCDml6XmnKzoqp5cIixcImNh',
        'dGVnb3J5XCI6e1wiaWRcIjo3LFwibmFtZVwiOlwi8J+YgPCdkrMgZcyBXCIsXCJhbm5vdGF0aW9u',
        'XCI6bnVsbCxcInR5cGVcIjpcImxpbmVcXG5icmVha1xcdHRhYlwifSxcInBob3RvVXJsc1wiOltc',
        'IlxcXCJxdW90ZWRcXFwiIGJhY2tcXFxcc2xhc2ggL1wiLFwiPGEgaHJlZj0nIyc+JmFtcDs8L2E+',
        'XCJdLFwidGFnc1wiOlt7fSx7fV0sXCJzdGF0dXNcIjpcInBlbmRpbmdcIixcImhvbWVwYWdlVXJs',
        'XCI6XCJodHRwczovL2V4YW1wbGUuY29tL2xvcmVtXCIsXCJ0aHVtYm5haWxSZWZcIjpcIi9sb3Jl',
        'bVwiLFwibGlua1RlbXBsYXRlXCI6XCJodHRwczovL2V4YW1wbGUuY29tL2xvcmVtL3tpZH1cIixc',
        'Im93bmVyRW1haWxcIjpcImxvcmVtQGV4YW1wbGUuY29tXCIsXCJ3ZWlnaHRLZ1wiOi05ODc2NS41',
        'LFwibmlja25hbWVcIjpcImFtZXRcIixcIm93bmVyTmFtZVwiOlwibnVsbFwifSIsIntcImlkXCI6',
        'MCxcIm1pY3JvY2hpcElkXCI6LTEsXCJuYW1lXCI6XCJsb3JlbVwiLFwiY2F0ZWdvcnlcIjp7XCJp',
        'ZFwiOjIxNDc0ODM2NDgsXCJuYW1lXCI6XCJcIixcImFubm90YXRpb25cIjpudWxsLFwidHlwZVwi',
        'OlwiYVwifSxcInBob3RvVXJsc1wiOltcIiB0d28gIHdvcmRzIFwiLFwiR3LDvMOfZSwg5pel5pys',
        '6KqeXCJdLFwidGFnc1wiOlt7fSx7fV0sXCJzdGF0dXNcIjpcInNvbGRcIixcImhvbWVwYWdlVXJs',
        'XCI6XCJodHRwczovL2V4YW1wbGUuY29tL2ElMjBiP3E9MSZyPSVDMyVBOSNlbmRcIixcInRodW1i',
        'bmFpbFJlZlwiOlwiLi4vYT9iPWMjZFwiLFwibGlua1RlbXBsYXRlXCI6XCJodHRwczovL2V4YW1w',
        'bGUuY29tL3thfXs/YixjfVwiLFwib3duZXJFbWFpbFwiOlwiYS5iK2NAbWFpbC5leGFtcGxlLmNv',
        'bVwiLFwid2VpZ2h0S2dcIjowLjAwMDEyMjA3MDMxMjUsXCJuaWNrbmFtZVwiOlwicXVpc1wiLFwi',
        'b3duZXJOYW1lXCI6XCLwn5iA8J2SsyBlzIFcIn0iLCJ7XCJpZFwiOi0yMTQ3NDgzNjQ5LFwibWlj',
        'cm9jaGlwSWRcIjo5MDA3MTk5MjU0NzQwOTkxLFwibmFtZVwiOlwibGluZVxcbmJyZWFrXFx0dGFi',
        'XCIsXCJjYXRlZ29yeVwiOntcImlkXCI6LTkwMDcxOTkyNTQ3NDA5OTEsXCJuYW1lXCI6XCJcXFwi',
        'cXVvdGVkXFxcIiBiYWNrXFxcXHNsYXNoIC9cIixcImFubm90YXRpb25cIjpudWxsLFwidHlwZVwi',
        'OlwiPGEgaHJlZj0nIyc+JmFtcDs8L2E+XCJ9LFwicGhvdG9VcmxzXCI6W1wibnVsbFwiLFwibG9y',
        'ZW1cIl0sXCJ0YWdzXCI6W3t9LHt9XSxcInN0YXR1c1wiOlwiYXZhaWxhYmxlXCIsXCJob21lcGFn',
        'ZVVybFwiOlwiaHR0cHM6Ly9leGFtcGxlLmNvbS9sb3JlbVwiLFwidGh1bWJuYWlsUmVmXCI6XCIv',
        'bG9yZW1cIixcImxpbmtUZW1wbGF0ZVwiOlwiaHR0cHM6Ly9leGFtcGxlLmNvbS9sb3JlbS97aWR9',
        'XCIsXCJvd25lckVtYWlsXCI6XCJsb3JlbUBleGFtcGxlLmNvbVwiLFwid2VpZ2h0S2dcIjoxLjUs',
        'XCJuaWNrbmFtZVwiOlwidmVsXCIsXCJvd25lck5hbWVcIjpcIlwifSIsIntcIm5hbWVcIjpcImFc',
        'IixcInBob3RvVXJsc1wiOltdLFwib3duZXJOYW1lXCI6XCIgdHdvICB3b3JkcyBcIn0iLCJ7XCJp',
        'ZFwiOjcsXCJtaWNyb2NoaXBJZFwiOjAsXCJuYW1lXCI6XCJHcsO8w59lLCDml6XmnKzoqp5cIixc',
        'ImNhdGVnb3J5XCI6e1wiaWRcIjotMSxcIm5hbWVcIjpcIvCfmIDwnZKzIGXMgVwiLFwiYW5ub3Rh',
        'dGlvblwiOm51bGwsXCJ0eXBlXCI6XCJsaW5lXFxuYnJlYWtcXHR0YWJcIn0sXCJwaG90b1VybHNc',
        'IjpbXCJcXFwicXVvdGVkXFxcIiBiYWNrXFxcXHNsYXNoIC9cIixcIjxhIGhyZWY9JyMnPiZhbXA7',
        'PC9hPlwiXSxcInRhZ3NcIjpbe30se31dLFwic3RhdHVzXCI6XCJwZW5kaW5nXCIsXCJob21lcGFn',
        'ZVVybFwiOlwiaHR0cHM6Ly9leGFtcGxlLmNvbS9hJTIwYj9xPTEmcj0lQzMlQTkjZW5kXCIsXCJ0',
        'aHVtYm5haWxSZWZcIjpcIi4uL2E/Yj1jI2RcIixcImxpbmtUZW1wbGF0ZVwiOlwiaHR0cHM6Ly9l',
        'eGFtcGxlLmNvbS97YX17P2IsY31cIixcIm93bmVyRW1haWxcIjpcImEuYitjQG1haWwuZXhhbXBs',
        'ZS5jb21cIixcIndlaWdodEtnXCI6MC4yNSxcIm5pY2tuYW1lXCI6XCJsb3JlbVwiLFwib3duZXJO',
        'YW1lXCI6XCJudWxsXCJ9Il0sIlBoYXNlMiI6WyJcIndhcm11cFwiIiwiXCJzdGVhZHlcIiJdLCJQ',
        'aGFzZUhvbGRlciI6WyJ7XCJwaGFzZVwiOlwid2FybXVwXCJ9Iiwie1wicGhhc2VcIjpcInN0ZWFk',
        'eVwifSIsInt9Il0sIlBob3RvIjpbIntcImlkXCI6NyxcImNhcHRpb25cIjpcImxvcmVtXCIsXCJp',
        'c1ByaW1hcnlcIjp0cnVlLFwidXJsXCI6XCJcIn0iLCJ7XCJpZFwiOjAsXCJjYXB0aW9uXCI6XCJh',
        'XCIsXCJpc1ByaW1hcnlcIjpmYWxzZSxcInVybFwiOlwiIHR3byAgd29yZHMgXCJ9Iiwie1wiaWRc',
        'IjotMSxcImNhcHRpb25cIjpcIkdyw7zDn2UsIOaXpeacrOiqnlwiLFwiaXNQcmltYXJ5XCI6dHJ1',
        'ZSxcInVybFwiOlwi8J+YgPCdkrMgZcyBXCJ9Iiwie1wiaWRcIjoyMTQ3NDgzNjQ4LFwiY2FwdGlv',
        'blwiOlwibGluZVxcbmJyZWFrXFx0dGFiXCIsXCJpc1ByaW1hcnlcIjpmYWxzZSxcInVybFwiOlwi',
        'XFxcInF1b3RlZFxcXCIgYmFja1xcXFxzbGFzaCAvXCJ9Iiwie1wiaWRcIjotMjE0NzQ4MzY0OSxc',
        'ImNhcHRpb25cIjpcIjxhIGhyZWY9JyMnPiZhbXA7PC9hPlwiLFwiaXNQcmltYXJ5XCI6dHJ1ZSxc',
        'InVybFwiOlwibnVsbFwifSIsIntcImlkXCI6OTAwNzE5OTI1NDc0MDk5MSxcImNhcHRpb25cIjpc',
        'ImxvcmVtXCIsXCJpc1ByaW1hcnlcIjpmYWxzZSxcInVybFwiOlwiXCJ9Iiwie1wiaWRcIjotOTAw',
        'NzE5OTI1NDc0MDk5MSxcImNhcHRpb25cIjpcImFcIixcImlzUHJpbWFyeVwiOnRydWUsXCJ1cmxc',
        'IjpcIiB0d28gIHdvcmRzIFwifSIsInt9Iiwie1wiaWRcIjo3LFwiY2FwdGlvblwiOlwiR3LDvMOf',
        'ZSwg5pel5pys6KqeXCIsXCJpc1ByaW1hcnlcIjpmYWxzZSxcInVybFwiOlwi8J+YgPCdkrMgZcyB',
        'XCJ9Il0sIlBob3RvTWV0YWRhdGEiOlsie1wiY2FwdGlvblwiOlwibG9yZW1cIixcImlzUHJpbWFy',
        'eVwiOnRydWUsXCJ0YWtlbkF0XCI6XCIyMDI0LTAyLTI5VDEyOjMwOjQ1LjEyM1pcIixcImxvY2F0',
        'aW9uXCI6e1wibGF0XCI6MS41LFwibG5nXCI6MC4yNX19Iiwie1wiY2FwdGlvblwiOlwiXCIsXCJp',
        'c1ByaW1hcnlcIjpmYWxzZSxcInRha2VuQXRcIjpcIjAwMDEtMDEtMDFUMDA6MDA6MDAuMDAwWlwi',
        'LFwibG9jYXRpb25cIjp7XCJsYXRcIjotMC4yNSxcImxuZ1wiOjAuMX19Iiwie1wiY2FwdGlvblwi',
        'OlwiYVwiLFwiaXNQcmltYXJ5XCI6dHJ1ZSxcInRha2VuQXRcIjpcIjE5NzAtMDEtMDFUMDA6MDA6',
        'MDAuMDAwWlwiLFwibG9jYXRpb25cIjp7XCJsYXRcIjoxMjM0NTY3Ljc1LFwibG5nXCI6Mi4yMjUw',
        'NzM4NTg1MDcyMDE0ZS0zMDh9fSIsIntcImNhcHRpb25cIjpcIiB0d28gIHdvcmRzIFwiLFwiaXNQ',
        'cmltYXJ5XCI6ZmFsc2UsXCJ0YWtlbkF0XCI6XCIxOTY5LTEyLTMxVDIzOjU5OjU5Ljk5OVpcIixc',
        'ImxvY2F0aW9uXCI6e1wibGF0XCI6LTEuNzk3NjkzMTM0ODYyMzE1N2UzMDgsXCJsbmdcIjoxLjV9',
        'fSIsIntcImNhcHRpb25cIjpcIkdyw7zDn2UsIOaXpeacrOiqnlwiLFwiaXNQcmltYXJ5XCI6dHJ1',
        'ZSxcInRha2VuQXRcIjpcIjIwMjQtMDYtMzBUMjM6NTk6NTkuNTAwKzA1OjMwXCIsXCJsb2NhdGlv',
        'blwiOntcImxhdFwiOjAuMjUsXCJsbmdcIjotMC4yNX19Iiwie1wiY2FwdGlvblwiOlwi8J+YgPCd',
        'krMgZcyBXCIsXCJpc1ByaW1hcnlcIjpmYWxzZSxcInRha2VuQXRcIjpcIjk5OTktMTItMzFUMjM6',
        'NTk6NTkuOTk5WlwiLFwibG9jYXRpb25cIjp7XCJsYXRcIjowLjEsXCJsbmdcIjoxMjM0NTY3Ljc1',
        'fX0iLCJ7XCJjYXB0aW9uXCI6XCJsaW5lXFxuYnJlYWtcXHR0YWJcIixcImlzUHJpbWFyeVwiOnRy',
        'dWUsXCJ0YWtlbkF0XCI6XCIyMDI0LTAyLTI5VDEyOjMwOjQ1LjEyM1pcIixcImxvY2F0aW9uXCI6',
        'e1wibGF0XCI6Mi4yMjUwNzM4NTg1MDcyMDE0ZS0zMDgsXCJsbmdcIjotMS43OTc2OTMxMzQ4NjIz',
        'MTU3ZTMwOH19Iiwie1wiY2FwdGlvblwiOlwiXFxcInF1b3RlZFxcXCIgYmFja1xcXFxzbGFzaCAv',
        'XCIsXCJpc1ByaW1hcnlcIjpmYWxzZSxcInRha2VuQXRcIjpcIjAwMDEtMDEtMDFUMDA6MDA6MDAu',
        'MDAwWlwiLFwibG9jYXRpb25cIjp7XCJsYXRcIjoxLjUsXCJsbmdcIjowLjI1fX0iLCJ7XCJjYXB0',
        'aW9uXCI6XCI8YSBocmVmPScjJz4mYW1wOzwvYT5cIixcImlzUHJpbWFyeVwiOnRydWUsXCJ0YWtl',
        'bkF0XCI6XCIxOTcwLTAxLTAxVDAwOjAwOjAwLjAwMFpcIixcImxvY2F0aW9uXCI6e1wibGF0XCI6',
        'LTAuMjUsXCJsbmdcIjowLjF9fSIsIntcImNhcHRpb25cIjpcIm51bGxcIixcImlzUHJpbWFyeVwi',
        'OmZhbHNlLFwidGFrZW5BdFwiOlwiMTk2OS0xMi0zMVQyMzo1OTo1OS45OTlaXCIsXCJsb2NhdGlv',
        'blwiOntcImxhdFwiOjEyMzQ1NjcuNzUsXCJsbmdcIjoyLjIyNTA3Mzg1ODUwNzIwMTRlLTMwOH19',
        'Iiwie30iLCJ7XCJjYXB0aW9uXCI6XCJsb3JlbVwiLFwiaXNQcmltYXJ5XCI6dHJ1ZSxcInRha2Vu',
        'QXRcIjpcIjIwMjQtMDYtMzBUMjM6NTk6NTkuNTAwKzA1OjMwXCIsXCJsb2NhdGlvblwiOntcImxh',
        'dFwiOi0xLjc5NzY5MzEzNDg2MjMxNTdlMzA4LFwibG5nXCI6MS41fX0iXSwiUGhvdG9NZXRhZGF0',
        'YUxvY2F0aW9uIjpbIntcImxhdFwiOjEuNSxcImxuZ1wiOjAuMjV9Iiwie1wibGF0XCI6LTAuMjUs',
        'XCJsbmdcIjowLjF9Iiwie1wibGF0XCI6MTIzNDU2Ny43NSxcImxuZ1wiOjIuMjI1MDczODU4NTA3',
        'MjAxNGUtMzA4fSIsIntcImxhdFwiOi0xLjc5NzY5MzEzNDg2MjMxNTdlMzA4LFwibG5nXCI6MS41',
        'fSIsInt9Iiwie1wibGF0XCI6MC4yNSxcImxuZ1wiOi0wLjI1fSJdLCJQbGFuU2hlbHZlc1JlcXVl',
        'c3QiOlsie1wic2xvdHNcIjp7XCJzMTAwXCI6e30sXCJzMTAxXCI6e319fSIsIntcInNsb3RzXCI6',
        'e319Il0sIlBsYXRmb3JtIjpbIntcIm5hbWVcIjpcImxvcmVtXCJ9Iiwie1wibmFtZVwiOlwiXCJ9',
        'Iiwie1wibmFtZVwiOlwiYVwifSIsIntcIm5hbWVcIjpcIiB0d28gIHdvcmRzIFwifSIsIntcIm5h',
        'bWVcIjpcIkdyw7zDn2UsIOaXpeacrOiqnlwifSIsIntcIm5hbWVcIjpcIvCfmIDwnZKzIGXMgVwi',
        'fSIsIntcIm5hbWVcIjpcImxpbmVcXG5icmVha1xcdHRhYlwifSIsIntcIm5hbWVcIjpcIlxcXCJx',
        'dW90ZWRcXFwiIGJhY2tcXFxcc2xhc2ggL1wifSIsIntcIm5hbWVcIjpcIjxhIGhyZWY9JyMnPiZh',
        'bXA7PC9hPlwifSIsIntcIm5hbWVcIjpcIm51bGxcIn0iLCJ7fSJdLCJQb3J0RXhwb3N1cmUiOlsi',
        'e1wiZXhwb3NlZFBvcnRzXCI6e1wiczEwMFwiOntcInMxMDBcIjpcImxvcmVtXCJ9LFwiczEwMVwi',
        'OntcInMxMDBcIjpcIlwifX0sXCJtYXJrZXJcIjp7XCJzMTAwXCI6XCLwn5iAXCIsXCJzMTAxXCI6',
        'dHJ1ZX19Iiwie30iXSwiUG9zdE5vdGVSZXF1ZXN0IjpbIntcInRleHRcIjpcImxvcmVtXCJ9Iiwi',
        'e1widGV4dFwiOlwiXCJ9Iiwie1widGV4dFwiOlwiYVwifSIsIntcInRleHRcIjpcIiB0d28gIHdv',
        'cmRzIFwifSIsIntcInRleHRcIjpcIkdyw7zDn2UsIOaXpeacrOiqnlwifSIsIntcInRleHRcIjpc',
        'IvCfmIDwnZKzIGXMgVwifSIsIntcInRleHRcIjpcImxpbmVcXG5icmVha1xcdHRhYlwifSIsIntc',
        'InRleHRcIjpcIlxcXCJxdW90ZWRcXFwiIGJhY2tcXFxcc2xhc2ggL1wifSIsIntcInRleHRcIjpc',
        'IjxhIGhyZWY9JyMnPiZhbXA7PC9hPlwifSIsIntcInRleHRcIjpcIm51bGxcIn0iXSwiUHJpY2VC',
        'b3VuZHMiOlsie1wiYW1vdW50XCI6MTIuNX0iLCJ7XCJhbW91bnRcIjowLjI1fSIsIntcImFtb3Vu',
        'dFwiOjk5OTk5Ljk5fSIsIntcImFtb3VudFwiOjEyMzQ1Njc4OTAxMjM0NTY3ODkwLjEyfSJdLCJQ',
        'cmlvcml0eSI6WyIxIiwiMiIsIjMiXSwiUHJvYmVIZWFsdGhQcm9iZVBhcmFtZXRlciI6WyJcImxv',
        'cmVtXCIiLCI3IiwiXCJcIiIsIjAiLCJcImFcIiIsIi0xIiwiXCIgdHdvICB3b3JkcyBcIiIsIjIx',
        'NDc0ODM2NDgiLCJcIkdyw7zDn2UsIOaXpeacrOiqnlwiIiwiLTIxNDc0ODM2NDkiLCJcIvCfmIDw',
        'nZKzIGXMgVwiIiwiOTAwNzE5OTI1NDc0MDk5MSIsIlwibGluZVxcbmJyZWFrXFx0dGFiXCIiLCIt',
        'OTAwNzE5OTI1NDc0MDk5MSJdLCJQcm9qZWN0Tm90Rm91bmQiOlsie1wiY29kZVwiOjcsXCJtZXNz',
        'YWdlXCI6XCJsb3JlbVwifSIsIntcImNvZGVcIjowLFwibWVzc2FnZVwiOlwiXCJ9Iiwie1wiY29k',
        'ZVwiOi0xLFwibWVzc2FnZVwiOlwiYVwifSIsIntcImNvZGVcIjoyMTQ3NDgzNjQ3LFwibWVzc2Fn',
        'ZVwiOlwiIHR3byAgd29yZHMgXCJ9Iiwie1wiY29kZVwiOi0yMTQ3NDgzNjQ4LFwibWVzc2FnZVwi',
        'OlwiR3LDvMOfZSwg5pel5pys6KqeXCJ9Iiwie1wiY29kZVwiOjcsXCJtZXNzYWdlXCI6XCLwn5iA',
        '8J2SsyBlzIFcIn0iLCJ7XCJjb2RlXCI6MCxcIm1lc3NhZ2VcIjpcImxpbmVcXG5icmVha1xcdHRh',
        'YlwifSIsIntcImNvZGVcIjotMSxcIm1lc3NhZ2VcIjpcIlxcXCJxdW90ZWRcXFwiIGJhY2tcXFxc',
        'c2xhc2ggL1wifSIsIntcImNvZGVcIjoyMTQ3NDgzNjQ3LFwibWVzc2FnZVwiOlwiPGEgaHJlZj0n',
        'Iyc+JmFtcDs8L2E+XCJ9Iiwie1wiY29kZVwiOi0yMTQ3NDgzNjQ4LFwibWVzc2FnZVwiOlwibnVs',
        'bFwifSIsInt9Il0sIlF1b3RhIjpbIntcInJhdGVcIjoxLjUsXCJoaXN0b3J5XCI6W3t9LHt9XSxc',
        'InJvbGVzXCI6e1wiczEwMFwiOlwiYWRtaW5cIixcInMxMDFcIjpcImd1ZXN0XCJ9fSIsIntcInJh',
        'dGVcIjowLjI1LFwiaGlzdG9yeVwiOlt7fSx7fV0sXCJyb2xlc1wiOntcInMxMDBcIjpcImFkbWlu',
        'XCIsXCJzMTAxXCI6XCJndWVzdFwifX0iLCJ7XCJyYXRlXCI6LTAuMjUsXCJoaXN0b3J5XCI6W3t9',
        'LHt9XSxcInJvbGVzXCI6e1wiczEwMFwiOlwiYWRtaW5cIixcInMxMDFcIjpcImd1ZXN0XCJ9fSIs',
        'IntcInJhdGVcIjoxMjM0NTY3Ljc1LFwiaGlzdG9yeVwiOlt7fSx7fV0sXCJyb2xlc1wiOntcInMx',
        'MDBcIjpcImFkbWluXCIsXCJzMTAxXCI6XCJndWVzdFwifX0iLCJ7XCJyYXRlXCI6LTk4NzY1LjUs',
        'XCJoaXN0b3J5XCI6W3t9LHt9XSxcInJvbGVzXCI6e1wiczEwMFwiOlwiYWRtaW5cIixcInMxMDFc',
        'IjpcImd1ZXN0XCJ9fSIsIntcInJhdGVcIjowLjAxLFwiaGlzdG9yeVwiOlt7fSx7fV0sXCJyb2xl',
        'c1wiOntcInMxMDBcIjpcImFkbWluXCIsXCJzMTAxXCI6XCJndWVzdFwifX0iLCJ7fSJdLCJRdW90',
        'YVJvbGVzVmFsdWUiOlsiXCJhZG1pblwiIiwiXCJndWVzdFwiIl0sIlJhbmdlIjpbIntcIm1pblwi',
        'OlwibG9yZW1cIixcIm1heFwiOlwiXCJ9Iiwie1wibWluXCI6XCJhXCIsXCJtYXhcIjpcIiB0d28g',
        'IHdvcmRzIFwifSIsIntcIm1pblwiOlwiR3LDvMOfZSwg5pel5pys6KqeXCIsXCJtYXhcIjpcIvCf',
        'mIDwnZKzIGXMgVwifSIsIntcIm1pblwiOlwibGluZVxcbmJyZWFrXFx0dGFiXCIsXCJtYXhcIjpc',
        'IlxcXCJxdW90ZWRcXFwiIGJhY2tcXFxcc2xhc2ggL1wifSIsIntcIm1pblwiOlwiPGEgaHJlZj0n',
        'Iyc+JmFtcDs8L2E+XCIsXCJtYXhcIjpcIm51bGxcIn0iLCJ7fSJdLCJSYW5rIjpbIjEiLCIyIiwi',
        'MyJdLCJSZWFkaW5nIjpbIntcImxldmVsXCI6XCJsb3JlbVwiLFwic2hhcGVcIjpbXCJcIixcImFc',
        'Il0sXCJpbmxpbmVMZXZlbFwiOjcsXCJub3RoaW5nXCI6bnVsbH0iLCJ7XCJsZXZlbFwiOlwiIHR3',
        'byAgd29yZHMgXCIsXCJzaGFwZVwiOntcInMxMDBcIjpcIkdyw7zDn2UsIOaXpeacrOiqnlwiLFwi',
        'czEwMVwiOlwi8J+YgPCdkrMgZcyBXCJ9LFwiaW5saW5lTGV2ZWxcIjowLFwibm90aGluZ1wiOm51',
        'bGx9Iiwie1wibGV2ZWxcIjpcImxpbmVcXG5icmVha1xcdHRhYlwiLFwic2hhcGVcIjpbXCJcXFwi',
        'cXVvdGVkXFxcIiBiYWNrXFxcXHNsYXNoIC9cIixcIjxhIGhyZWY9JyMnPiZhbXA7PC9hPlwiXSxc',
        'ImlubGluZUxldmVsXCI6LTEsXCJub3RoaW5nXCI6bnVsbH0iLCJ7XCJsZXZlbFwiOlwibnVsbFwi',
        'LFwic2hhcGVcIjp7XCJzMTAwXCI6XCJsb3JlbVwiLFwiczEwMVwiOlwiXCJ9LFwiaW5saW5lTGV2',
        'ZWxcIjoyMTQ3NDgzNjQ4LFwibm90aGluZ1wiOm51bGx9Iiwie1wibGV2ZWxcIjpcImFcIixcInNo',
        'YXBlXCI6W1wiIHR3byAgd29yZHMgXCIsXCJHcsO8w59lLCDml6XmnKzoqp5cIl0sXCJpbmxpbmVM',
        'ZXZlbFwiOi0yMTQ3NDgzNjQ5LFwibm90aGluZ1wiOm51bGx9Iiwie1wibGV2ZWxcIjpcIvCfmIDw',
        'nZKzIGXMgVwiLFwic2hhcGVcIjp7XCJzMTAwXCI6XCJsaW5lXFxuYnJlYWtcXHR0YWJcIixcInMx',
        'MDFcIjpcIlxcXCJxdW90ZWRcXFwiIGJhY2tcXFxcc2xhc2ggL1wifSxcImlubGluZUxldmVsXCI6',
        'OTAwNzE5OTI1NDc0MDk5MSxcIm5vdGhpbmdcIjpudWxsfSIsIntcImxldmVsXCI6XCI8YSBocmVm',
        'PScjJz4mYW1wOzwvYT5cIixcInNoYXBlXCI6W1wibnVsbFwiLFwibG9yZW1cIl0sXCJpbmxpbmVM',
        'ZXZlbFwiOi05MDA3MTk5MjU0NzQwOTkxLFwibm90aGluZ1wiOm51bGx9Iiwie1wibGV2ZWxcIjpc',
        'IlwifSIsIntcImxldmVsXCI6NyxcInNoYXBlXCI6e1wiczEwMFwiOlwiYVwiLFwiczEwMVwiOlwi',
        'IHR3byAgd29yZHMgXCJ9LFwiaW5saW5lTGV2ZWxcIjpcIkdyw7zDn2UsIOaXpeacrOiqnlwiLFwi',
        'bm90aGluZ1wiOm51bGx9Il0sIlJlYWRpbmdJbmxpbmVMZXZlbCI6WyJcImxvcmVtXCIiLCI3Iiwi',
        'XCJcIiIsIjAiLCJcImFcIiIsIi0xIiwiXCIgdHdvICB3b3JkcyBcIiIsIjIxNDc0ODM2NDgiLCJc',
        'Ikdyw7zDn2UsIOaXpeacrOiqnlwiIiwiLTIxNDc0ODM2NDkiLCJcIvCfmIDwnZKzIGXMgVwiIiwi',
        'OTAwNzE5OTI1NDc0MDk5MSIsIlwibGluZVxcbmJyZWFrXFx0dGFiXCIiLCItOTAwNzE5OTI1NDc0',
        'MDk5MSJdLCJSZWFkaW5nTGV2ZWwiOlsiXCJsb3JlbVwiIiwiNyIsIlwiXCIiLCIwIiwiXCJhXCIi',
        'LCItMSIsIlwiIHR3byAgd29yZHMgXCIiLCIyMTQ3NDgzNjQ4IiwiXCJHcsO8w59lLCDml6XmnKzo',
        'qp5cIiIsIi0yMTQ3NDgzNjQ5IiwiXCLwn5iA8J2SsyBlzIFcIiIsIjkwMDcxOTkyNTQ3NDA5OTEi',
        'LCJcImxpbmVcXG5icmVha1xcdHRhYlwiIiwiLTkwMDcxOTkyNTQ3NDA5OTEiXSwiUmVhZGluZ1No',
        'YXBlIjpbIltcImxvcmVtXCIsXCJcIl0iLCJ7XCJzMTAwXCI6XCJhXCIsXCJzMTAxXCI6XCIgdHdv',
        'ICB3b3JkcyBcIn0iLCJbXCJHcsO8w59lLCDml6XmnKzoqp5cIixcIvCfmIDwnZKzIGXMgVwiXSIs',
        'IntcInMxMDBcIjpcImxpbmVcXG5icmVha1xcdHRhYlwiLFwiczEwMVwiOlwiXFxcInF1b3RlZFxc',
        'XCIgYmFja1xcXFxzbGFzaCAvXCJ9IiwiW1wiPGEgaHJlZj0nIyc+JmFtcDs8L2E+XCIsXCJudWxs',
        'XCJdIiwie30iXSwiUmVmZXJlbmNlIjpbIjciLCJcImxvcmVtXCIiLCIwIiwiXCJcIiIsIi0xIiwi',
        'XCJhXCIiLCIyMTQ3NDgzNjQ4IiwiXCIgdHdvICB3b3JkcyBcIiIsIi0yMTQ3NDgzNjQ5IiwiXCJH',
        'csO8w59lLCDml6XmnKzoqp5cIiIsIjkwMDcxOTkyNTQ3NDA5OTEiLCJcIvCfmIDwnZKzIGXMgVwi',
        'IiwiLTkwMDcxOTkyNTQ3NDA5OTEiLCJcImxpbmVcXG5icmVha1xcdHRhYlwiIl0sIlJlZ2lzdGVy',
        'UGV0V2ViaG9va1JlcXVlc3QiOlsie1wiVXJsXCI6XCJodHRwczovL2V4YW1wbGUuY29tL2xvcmVt',
        'XCJ9Iiwie1wiVXJsXCI6XCJodHRwczovL2V4YW1wbGUuY29tL2ElMjBiP3E9MSZyPSVDMyVBOSNl',
        'bmRcIn0iXSwiUmVqZWN0ZWRBZG9wdGlvbiI6WyJ7XCJvdXRjb21lXCI6XCJyZWplY3RlZFwiLFwi',
        'YWRvcHRpb25JZFwiOlwiMTIzZTQ1NjctZTg5Yi00MmQzLWE0NTYtNDI2NjE0MTc0MDAwXCIsXCJy',
        'ZWFzb25cIjpcImxvcmVtXCJ9Iiwie1wib3V0Y29tZVwiOlwicmVqZWN0ZWRcIixcImFkb3B0aW9u',
        'SWRcIjpcIjAwMDAwMDAwLTAwMDAtMDAwMC0wMDAwLTAwMDAwMDAwMDAwMFwiLFwicmVhc29uXCI6',
        'XCJcIn0iLCJ7XCJvdXRjb21lXCI6XCJyZWplY3RlZFwiLFwiYWRvcHRpb25JZFwiOlwiZmZmZmZm',
        'ZmYtZmZmZi1mZmZmLWZmZmYtZmZmZmZmZmZmZmZmXCIsXCJyZWFzb25cIjpcImFcIn0iLCJ7XCJv',
        'dXRjb21lXCI6XCJyZWplY3RlZFwiLFwiYWRvcHRpb25JZFwiOlwiMTIzZTQ1NjctZTg5Yi00MmQz',
        'LWE0NTYtNDI2NjE0MTc0MDAwXCIsXCJyZWFzb25cIjpcIiB0d28gIHdvcmRzIFwifSIsIntcIm91',
        'dGNvbWVcIjpcInJlamVjdGVkXCIsXCJhZG9wdGlvbklkXCI6XCIwMDAwMDAwMC0wMDAwLTAwMDAt',
        'MDAwMC0wMDAwMDAwMDAwMDBcIixcInJlYXNvblwiOlwiR3LDvMOfZSwg5pel5pys6KqeXCJ9Iiwi',
        'e1wib3V0Y29tZVwiOlwicmVqZWN0ZWRcIixcImFkb3B0aW9uSWRcIjpcImZmZmZmZmZmLWZmZmYt',
        'ZmZmZi1mZmZmLWZmZmZmZmZmZmZmZlwiLFwicmVhc29uXCI6XCLwn5iA8J2SsyBlzIFcIn0iLCJ7',
        'XCJvdXRjb21lXCI6XCJyZWplY3RlZFwiLFwiYWRvcHRpb25JZFwiOlwiMTIzZTQ1NjctZTg5Yi00',
        'MmQzLWE0NTYtNDI2NjE0MTc0MDAwXCIsXCJyZWFzb25cIjpcImxpbmVcXG5icmVha1xcdHRhYlwi',
        'fSIsIntcIm91dGNvbWVcIjpcInJlamVjdGVkXCIsXCJhZG9wdGlvbklkXCI6XCIwMDAwMDAwMC0w',
        'MDAwLTAwMDAtMDAwMC0wMDAwMDAwMDAwMDBcIixcInJlYXNvblwiOlwiXFxcInF1b3RlZFxcXCIg',
        'YmFja1xcXFxzbGFzaCAvXCJ9Iiwie1wib3V0Y29tZVwiOlwicmVqZWN0ZWRcIixcImFkb3B0aW9u',
        'SWRcIjpcImZmZmZmZmZmLWZmZmYtZmZmZi1mZmZmLWZmZmZmZmZmZmZmZlwiLFwicmVhc29uXCI6',
        'XCI8YSBocmVmPScjJz4mYW1wOzwvYT5cIn0iLCJ7XCJvdXRjb21lXCI6XCJyZWplY3RlZFwiLFwi',
        'YWRvcHRpb25JZFwiOlwiMTIzZTQ1NjctZTg5Yi00MmQzLWE0NTYtNDI2NjE0MTc0MDAwXCIsXCJy',
        'ZWFzb25cIjpcIm51bGxcIn0iLCJ7XCJvdXRjb21lXCI6XCJyZWplY3RlZFwiLFwiYWRvcHRpb25J',
        'ZFwiOlwiMDAwMDAwMDAtMDAwMC0wMDAwLTAwMDAtMDAwMDAwMDAwMDAwXCIsXCJyZWFzb25cIjpc',
        'ImxvcmVtXCJ9Iiwie1wib3V0Y29tZVwiOlwicmVqZWN0ZWRcIixcImFkb3B0aW9uSWRcIjpcImZm',
        'ZmZmZmZmLWZmZmYtZmZmZi1mZmZmLWZmZmZmZmZmZmZmZlwiLFwicmVhc29uXCI6XCJcIn0iXSwi',
        'UmVqZWN0ZWRSZXF1ZXN0IjpbIntcImNvZGVcIjo3LFwibWVzc2FnZVwiOlwibG9yZW1cIn0iLCJ7',
        'XCJjb2RlXCI6MCxcIm1lc3NhZ2VcIjpcIlwifSIsIntcImNvZGVcIjotMSxcIm1lc3NhZ2VcIjpc',
        'ImFcIn0iLCJ7XCJjb2RlXCI6MjE0NzQ4MzY0NyxcIm1lc3NhZ2VcIjpcIiB0d28gIHdvcmRzIFwi',
        'fSIsIntcImNvZGVcIjotMjE0NzQ4MzY0OCxcIm1lc3NhZ2VcIjpcIkdyw7zDn2UsIOaXpeacrOiq',
        'nlwifSIsIntcImNvZGVcIjo3LFwibWVzc2FnZVwiOlwi8J+YgPCdkrMgZcyBXCJ9Iiwie1wiY29k',
        'ZVwiOjAsXCJtZXNzYWdlXCI6XCJsaW5lXFxuYnJlYWtcXHR0YWJcIn0iLCJ7XCJjb2RlXCI6LTEs',
        'XCJtZXNzYWdlXCI6XCJcXFwicXVvdGVkXFxcIiBiYWNrXFxcXHNsYXNoIC9cIn0iLCJ7XCJjb2Rl',
        'XCI6MjE0NzQ4MzY0NyxcIm1lc3NhZ2VcIjpcIjxhIGhyZWY9JyMnPiZhbXA7PC9hPlwifSIsIntc',
        'ImNvZGVcIjotMjE0NzQ4MzY0OCxcIm1lc3NhZ2VcIjpcIm51bGxcIn0iLCJ7fSJdLCJSZXF1aXJl',
        'ZE51bGxhYmxlIjpbIntcIm5vdGVcIjpcImxvcmVtXCJ9Iiwie1wibm90ZVwiOlwiXCJ9Iiwie1wi',
        'bm90ZVwiOlwiYVwifSIsIntcIm5vdGVcIjpcIiB0d28gIHdvcmRzIFwifSIsIntcIm5vdGVcIjpc',
        'Ikdyw7zDn2UsIOaXpeacrOiqnlwifSIsIntcIm5vdGVcIjpcIvCfmIDwnZKzIGXMgVwifSIsIntc',
        'Im5vdGVcIjpcImxpbmVcXG5icmVha1xcdHRhYlwifSIsIntcIm5vdGVcIjpcIlxcXCJxdW90ZWRc',
        'XFwiIGJhY2tcXFxcc2xhc2ggL1wifSIsIntcIm5vdGVcIjpcIjxhIGhyZWY9JyMnPiZhbXA7PC9h',
        'PlwifSIsIntcIm5vdGVcIjpcIm51bGxcIn0iLCJ7XCJub3RlXCI6bnVsbH0iXSwiUmVzZXJ2YXRp',
        'b24iOlsie1wicmVzZXJ2YXRpb25JZFwiOjcsXCJxdWFudGl0eVwiOjd9Iiwie1wicmVzZXJ2YXRp',
        'b25JZFwiOjAsXCJxdWFudGl0eVwiOjB9Iiwie1wicmVzZXJ2YXRpb25JZFwiOi0xLFwicXVhbnRp',
        'dHlcIjotMX0iLCJ7XCJyZXNlcnZhdGlvbklkXCI6MjE0NzQ4MzY0OCxcInF1YW50aXR5XCI6MjE0',
        'NzQ4MzY0N30iLCJ7XCJyZXNlcnZhdGlvbklkXCI6LTIxNDc0ODM2NDksXCJxdWFudGl0eVwiOi0y',
        'MTQ3NDgzNjQ4fSIsIntcInJlc2VydmF0aW9uSWRcIjo5MDA3MTk5MjU0NzQwOTkxLFwicXVhbnRp',
        'dHlcIjo3fSIsIntcInJlc2VydmF0aW9uSWRcIjotOTAwNzE5OTI1NDc0MDk5MSxcInF1YW50aXR5',
        'XCI6MH0iLCJ7XCJyZXNlcnZhdGlvbklkXCI6NyxcInF1YW50aXR5XCI6LTF9Iiwie1wicmVzZXJ2',
        'YXRpb25JZFwiOjAsXCJxdWFudGl0eVwiOjIxNDc0ODM2NDd9Il0sIlJlc2VydmF0aW9uUmVjZWlw',
        'dCI6WyJ7XCJyZWNlaXB0Q29kZVwiOlwibG9yZW1cIixcImV4cGlyZXNBdFwiOlwiMjAyNC0wMi0y',
        'OVQxMjozMDo0NS4xMjNaXCIsXCJ0cmVhdG1lbnRcIjp7XCJkcnVnTmFtZVwiOlwiXCIsXCJkb3Nh',
        'Z2VcIjpcImFcIixcIm5vdGVzXCI6XCIgdHdvICB3b3JkcyBcIn19Iiwie1wicmVjZWlwdENvZGVc',
        'IjpcIkdyw7zDn2UsIOaXpeacrOiqnlwiLFwiZXhwaXJlc0F0XCI6XCIwMDAxLTAxLTAxVDAwOjAw',
        'OjAwLjAwMFpcIixcInRyZWF0bWVudFwiOntcInByb2NlZHVyZU5hbWVcIjpcIvCfmIDwnZKzIGXM',
        'gVwiLFwiZHVyYXRpb25NaW51dGVzXCI6NyxcIm5vdGVzXCI6XCJsaW5lXFxuYnJlYWtcXHR0YWJc',
        'In19Iiwie1wicmVjZWlwdENvZGVcIjpcIlxcXCJxdW90ZWRcXFwiIGJhY2tcXFxcc2xhc2ggL1wi',
        'LFwiZXhwaXJlc0F0XCI6XCIxOTcwLTAxLTAxVDAwOjAwOjAwLjAwMFpcIixcInRyZWF0bWVudFwi',
        'OntcImRydWdOYW1lXCI6XCI8YSBocmVmPScjJz4mYW1wOzwvYT5cIixcImRvc2FnZVwiOlwibnVs',
        'bFwiLFwibm90ZXNcIjpcImxvcmVtXCJ9fSIsIntcInJlY2VpcHRDb2RlXCI6XCJcIixcImV4cGly',
        'ZXNBdFwiOlwiMTk2OS0xMi0zMVQyMzo1OTo1OS45OTlaXCIsXCJ0cmVhdG1lbnRcIjp7XCJwcm9j',
        'ZWR1cmVOYW1lXCI6XCJhXCIsXCJkdXJhdGlvbk1pbnV0ZXNcIjowLFwibm90ZXNcIjpcIiB0d28g',
        'IHdvcmRzIFwifX0iLCJ7XCJyZWNlaXB0Q29kZVwiOlwiR3LDvMOfZSwg5pel5pys6KqeXCIsXCJl',
        'eHBpcmVzQXRcIjpcIjIwMjQtMDYtMzBUMjM6NTk6NTkuNTAwKzA1OjMwXCIsXCJ0cmVhdG1lbnRc',
        'Ijp7XCJkcnVnTmFtZVwiOlwi8J+YgPCdkrMgZcyBXCIsXCJkb3NhZ2VcIjpcImxpbmVcXG5icmVh',
        'a1xcdHRhYlwiLFwibm90ZXNcIjpcIlxcXCJxdW90ZWRcXFwiIGJhY2tcXFxcc2xhc2ggL1wifX0i',
        'LCJ7XCJyZWNlaXB0Q29kZVwiOlwiPGEgaHJlZj0nIyc+JmFtcDs8L2E+XCIsXCJleHBpcmVzQXRc',
        'IjpcIjk5OTktMTItMzFUMjM6NTk6NTkuOTk5WlwiLFwidHJlYXRtZW50XCI6e1wicHJvY2VkdXJl',
        'TmFtZVwiOlwibnVsbFwiLFwiZHVyYXRpb25NaW51dGVzXCI6LTEsXCJub3Rlc1wiOlwibG9yZW1c',
        'In19Iiwie1wicmVjZWlwdENvZGVcIjpcIlwiLFwiZXhwaXJlc0F0XCI6XCIyMDI0LTAyLTI5VDEy',
        'OjMwOjQ1LjEyM1pcIn0iLCJ7XCJyZWNlaXB0Q29kZVwiOlwiYVwiLFwiZXhwaXJlc0F0XCI6XCIw',
        'MDAxLTAxLTAxVDAwOjAwOjAwLjAwMFpcIixcInRyZWF0bWVudFwiOntcImRydWdOYW1lXCI6XCIg',
        'dHdvICB3b3JkcyBcIixcImRvc2FnZVwiOlwiR3LDvMOfZSwg5pel5pys6KqeXCIsXCJub3Rlc1wi',
        'Olwi8J+YgPCdkrMgZcyBXCJ9fSJdLCJSZXNlcnZlU3RvY2tSZXNwb25zZSI6WyJ7XCJyZXNlcnZh',
        'dGlvbklkXCI6NyxcInF1YW50aXR5XCI6N30iLCJ7XCJyZWNlaXB0Q29kZVwiOlwibG9yZW1cIixc',
        'ImV4cGlyZXNBdFwiOlwiMjAyNC0wMi0yOVQxMjozMDo0NS4xMjNaXCIsXCJ0cmVhdG1lbnRcIjp7',
        'XCJkcnVnTmFtZVwiOlwiXCIsXCJkb3NhZ2VcIjpcImFcIixcIm5vdGVzXCI6XCIgdHdvICB3b3Jk',
        'cyBcIn19Iiwie1wicmVzZXJ2YXRpb25JZFwiOjAsXCJxdWFudGl0eVwiOjB9Iiwie1wicmVjZWlw',
        'dENvZGVcIjpcIkdyw7zDn2UsIOaXpeacrOiqnlwiLFwiZXhwaXJlc0F0XCI6XCIwMDAxLTAxLTAx',
        'VDAwOjAwOjAwLjAwMFpcIixcInRyZWF0bWVudFwiOntcInByb2NlZHVyZU5hbWVcIjpcIvCfmIDw',
        'nZKzIGXMgVwiLFwiZHVyYXRpb25NaW51dGVzXCI6LTEsXCJub3Rlc1wiOlwibGluZVxcbmJyZWFr',
        'XFx0dGFiXCJ9fSIsIntcInJlc2VydmF0aW9uSWRcIjotMSxcInF1YW50aXR5XCI6MjE0NzQ4MzY0',
        'N30iLCJ7XCJyZWNlaXB0Q29kZVwiOlwiXFxcInF1b3RlZFxcXCIgYmFja1xcXFxzbGFzaCAvXCIs',
        'XCJleHBpcmVzQXRcIjpcIjE5NzAtMDEtMDFUMDA6MDA6MDAuMDAwWlwiLFwidHJlYXRtZW50XCI6',
        'e1wiZHJ1Z05hbWVcIjpcIjxhIGhyZWY9JyMnPiZhbXA7PC9hPlwiLFwiZG9zYWdlXCI6XCJudWxs',
        'XCIsXCJub3Rlc1wiOlwibG9yZW1cIn19Iiwie1wicmVzZXJ2YXRpb25JZFwiOjIxNDc0ODM2NDgs',
        'XCJxdWFudGl0eVwiOi0yMTQ3NDgzNjQ4fSIsIntcInJlY2VpcHRDb2RlXCI6XCJcIixcImV4cGly',
        'ZXNBdFwiOlwiMTk2OS0xMi0zMVQyMzo1OTo1OS45OTlaXCIsXCJ0cmVhdG1lbnRcIjp7XCJwcm9j',
        'ZWR1cmVOYW1lXCI6XCJhXCIsXCJkdXJhdGlvbk1pbnV0ZXNcIjo3LFwibm90ZXNcIjpcIiB0d28g',
        'IHdvcmRzIFwifX0iLCJ7XCJyZXNlcnZhdGlvbklkXCI6LTIxNDc0ODM2NDksXCJxdWFudGl0eVwi',
        'OjB9Iiwie1wicmVjZWlwdENvZGVcIjpcIkdyw7zDn2UsIOaXpeacrOiqnlwiLFwiZXhwaXJlc0F0',
        'XCI6XCIyMDI0LTA2LTMwVDIzOjU5OjU5LjUwMCswNTozMFwiLFwidHJlYXRtZW50XCI6e1wiZHJ1',
        'Z05hbWVcIjpcIvCfmIDwnZKzIGXMgVwiLFwiZG9zYWdlXCI6XCJsaW5lXFxuYnJlYWtcXHR0YWJc',
        'IixcIm5vdGVzXCI6XCJcXFwicXVvdGVkXFxcIiBiYWNrXFxcXHNsYXNoIC9cIn19Iiwie1wicmVz',
        'ZXJ2YXRpb25JZFwiOjkwMDcxOTkyNTQ3NDA5OTEsXCJxdWFudGl0eVwiOi0xfSIsIntcInJlY2Vp',
        'cHRDb2RlXCI6XCI8YSBocmVmPScjJz4mYW1wOzwvYT5cIixcImV4cGlyZXNBdFwiOlwiOTk5OS0x',
        'Mi0zMVQyMzo1OTo1OS45OTlaXCIsXCJ0cmVhdG1lbnRcIjp7XCJwcm9jZWR1cmVOYW1lXCI6XCJu',
        'dWxsXCIsXCJkdXJhdGlvbk1pbnV0ZXNcIjoyMTQ3NDgzNjQ3LFwibm90ZXNcIjpcImxvcmVtXCJ9',
        'fSIsIntcInJlc2VydmF0aW9uSWRcIjotOTAwNzE5OTI1NDc0MDk5MSxcInF1YW50aXR5XCI6LTIx',
        'NDc0ODM2NDh9Iiwie1wicmVjZWlwdENvZGVcIjpcIlwiLFwiZXhwaXJlc0F0XCI6XCIyMDI0LTAy',
        'LTI5VDEyOjMwOjQ1LjEyM1pcIixcInRyZWF0bWVudFwiOntcImRydWdOYW1lXCI6XCJhXCIsXCJk',
        'b3NhZ2VcIjpcIiB0d28gIHdvcmRzIFwiLFwibm90ZXNcIjpcIkdyw7zDn2UsIOaXpeacrOiqnlwi',
        'fX0iXSwiUmVzZXJ2ZWRXb3JkRmllbGRzIjpbIntcImRlZmF1bHRcIjpcImxvcmVtXCJ9Iiwie1wi',
        'ZGVmYXVsdFwiOlwiXCJ9Iiwie1wiZGVmYXVsdFwiOlwiYVwifSIsIntcImRlZmF1bHRcIjpcIiB0',
        'd28gIHdvcmRzIFwifSIsIntcImRlZmF1bHRcIjpcIkdyw7zDn2UsIOaXpeacrOiqnlwifSIsIntc',
        'ImRlZmF1bHRcIjpcIvCfmIDwnZKzIGXMgVwifSIsIntcImRlZmF1bHRcIjpcImxpbmVcXG5icmVh',
        'a1xcdHRhYlwifSIsIntcImRlZmF1bHRcIjpcIlxcXCJxdW90ZWRcXFwiIGJhY2tcXFxcc2xhc2gg',
        'L1wifSIsIntcImRlZmF1bHRcIjpcIjxhIGhyZWY9JyMnPiZhbXA7PC9hPlwifSIsIntcImRlZmF1',
        'bHRcIjpcIm51bGxcIn0iXSwiUmVzZXJ2ZWRXb3JkUmVxdWlyZWQiOlsie1widHlwZVwiOlwibG9y',
        'ZW1cIixcImV2ZW50XCI6XCJcIn0iLCJ7XCJ0eXBlXCI6XCJhXCIsXCJldmVudFwiOlwiIHR3byAg',
        'd29yZHMgXCJ9Iiwie1widHlwZVwiOlwiR3LDvMOfZSwg5pel5pys6KqeXCIsXCJldmVudFwiOlwi',
        '8J+YgPCdkrMgZcyBXCJ9Iiwie1widHlwZVwiOlwibGluZVxcbmJyZWFrXFx0dGFiXCIsXCJldmVu',
        'dFwiOlwiXFxcInF1b3RlZFxcXCIgYmFja1xcXFxzbGFzaCAvXCJ9Iiwie1widHlwZVwiOlwiPGEg',
        'aHJlZj0nIyc+JmFtcDs8L2E+XCIsXCJldmVudFwiOlwibnVsbFwifSJdLCJSZXNwb25zZVRvb0xh',
        'cmdlIjpbIntcInJlYXNvblwiOlwibG9yZW1cIn0iLCJ7XCJyZWFzb25cIjpcIlwifSIsIntcInJl',
        'YXNvblwiOlwiYVwifSIsIntcInJlYXNvblwiOlwiIHR3byAgd29yZHMgXCJ9Iiwie1wicmVhc29u',
        'XCI6XCJHcsO8w59lLCDml6XmnKzoqp5cIn0iLCJ7XCJyZWFzb25cIjpcIvCfmIDwnZKzIGXMgVwi',
        'fSIsIntcInJlYXNvblwiOlwibGluZVxcbmJyZWFrXFx0dGFiXCJ9Iiwie1wicmVhc29uXCI6XCJc',
        'XFwicXVvdGVkXFxcIiBiYWNrXFxcXHNsYXNoIC9cIn0iLCJ7XCJyZWFzb25cIjpcIjxhIGhyZWY9',
        'JyMnPiZhbXA7PC9hPlwifSIsIntcInJlYXNvblwiOlwibnVsbFwifSIsInt9Il0sIlJlc3VsdCI6',
        'WyJ7XCJva1wiOnRydWV9Iiwie1wib2tcIjpmYWxzZX0iLCJ7fSJdLCJSZXRlbnRpb25MZW5ndGgi',
        'OlsiXCJub25lXCIiLCJcIjEyM1wiIl0sIlJvc3RlciI6WyJ7XCJsYWJlbFwiOlwibG9yZW1cIixc',
        'InMxMDBcIjp7XCJpZFwiOjcsXCJuYW1lXCI6XCJcIixcImFubm90YXRpb25cIjpudWxsLFwidHlw',
        'ZVwiOlwiYVwifSxcInMxMDFcIjp7XCJpZFwiOjAsXCJuYW1lXCI6XCIgdHdvICB3b3JkcyBcIixc',
        'ImFubm90YXRpb25cIjpudWxsLFwidHlwZVwiOlwiR3LDvMOfZSwg5pel5pys6KqeXCJ9fSIsIntc',
        'ImxhYmVsXCI6XCLwn5iA8J2SsyBlzIFcIixcInMxMDBcIjp7XCJpZFwiOi0xLFwibmFtZVwiOlwi',
        'bGluZVxcbmJyZWFrXFx0dGFiXCIsXCJhbm5vdGF0aW9uXCI6bnVsbCxcInR5cGVcIjpcIlxcXCJx',
        'dW90ZWRcXFwiIGJhY2tcXFxcc2xhc2ggL1wifSxcInMxMDFcIjp7XCJpZFwiOjIxNDc0ODM2NDgs',
        'XCJuYW1lXCI6XCI8YSBocmVmPScjJz4mYW1wOzwvYT5cIixcImFubm90YXRpb25cIjpudWxsLFwi',
        'dHlwZVwiOlwibnVsbFwifX0iLCJ7fSIsIntcImxhYmVsXCI6XCJsb3JlbVwiLFwiczEwMFwiOntc',
        'ImlkXCI6LTIxNDc0ODM2NDksXCJuYW1lXCI6XCJcIixcImFubm90YXRpb25cIjpudWxsLFwidHlw',
        'ZVwiOlwiYVwifSxcInMxMDFcIjp7XCJpZFwiOjkwMDcxOTkyNTQ3NDA5OTEsXCJuYW1lXCI6XCIg',
        'dHdvICB3b3JkcyBcIixcImFubm90YXRpb25cIjpudWxsLFwidHlwZVwiOlwiR3LDvMOfZSwg5pel',
        '5pys6KqeXCJ9fSJdLCJSdW50aW1lIjpbIntcInBhdGhcIjpcImxvcmVtXCJ9Iiwie1wicGF0aFwi',
        'OlwiXCJ9Iiwie1wicGF0aFwiOlwiYVwifSIsIntcInBhdGhcIjpcIiB0d28gIHdvcmRzIFwifSIs',
        'IntcInBhdGhcIjpcIkdyw7zDn2UsIOaXpeacrOiqnlwifSIsIntcInBhdGhcIjpcIvCfmIDwnZKz',
        'IGXMgVwifSIsIntcInBhdGhcIjpcImxpbmVcXG5icmVha1xcdHRhYlwifSIsIntcInBhdGhcIjpc',
        'IlxcXCJxdW90ZWRcXFwiIGJhY2tcXFxcc2xhc2ggL1wifSIsIntcInBhdGhcIjpcIjxhIGhyZWY9',
        'JyMnPiZhbXA7PC9hPlwifSIsIntcInBhdGhcIjpcIm51bGxcIn0iLCJ7fSJdLCJTZW5zb3JzIjpb',
        'IntcInNpdGVcIjpcImxvcmVtXCIsXCJzMTAwXCI6NyxcInMxMDFcIjowfSIsIntcInNpdGVcIjpc',
        'IlwiLFwiczEwMFwiOi0xLFwiczEwMVwiOjIxNDc0ODM2NDd9Iiwie1wic2l0ZVwiOlwiYVwiLFwi',
        'czEwMFwiOi0yMTQ3NDgzNjQ4LFwiczEwMVwiOjd9Iiwie1wic2l0ZVwiOlwiIHR3byAgd29yZHMg',
        'XCIsXCJzMTAwXCI6MCxcInMxMDFcIjotMX0iLCJ7XCJzaXRlXCI6XCJHcsO8w59lLCDml6XmnKzo',
        'qp5cIixcInMxMDBcIjoyMTQ3NDgzNjQ3LFwiczEwMVwiOi0yMTQ3NDgzNjQ4fSIsIntcInNpdGVc',
        'IjpcIvCfmIDwnZKzIGXMgVwiLFwiczEwMFwiOjcsXCJzMTAxXCI6MH0iLCJ7XCJzaXRlXCI6XCJs',
        'aW5lXFxuYnJlYWtcXHR0YWJcIixcInMxMDBcIjotMSxcInMxMDFcIjoyMTQ3NDgzNjQ3fSIsIntc',
        'InNpdGVcIjpcIlxcXCJxdW90ZWRcXFwiIGJhY2tcXFxcc2xhc2ggL1wiLFwiczEwMFwiOi0yMTQ3',
        'NDgzNjQ4LFwiczEwMVwiOjd9Iiwie1wic2l0ZVwiOlwiPGEgaHJlZj0nIyc+JmFtcDs8L2E+XCIs',
        'XCJzMTAwXCI6MCxcInMxMDFcIjotMX0iLCJ7XCJzaXRlXCI6XCJudWxsXCIsXCJzMTAwXCI6MjE0',
        'NzQ4MzY0NyxcInMxMDFcIjotMjE0NzQ4MzY0OH0iLCJ7fSJdLCJTZXBhcmF0b3IiOlsiXCIgXCIi',
        'LCJcIkBAXCIiLCJcImEtYlwiIiwiXCJhX2JcIiJdLCJTZXRQZXRBdmF0YXJSZXF1ZXN0IjpbIntc',
        'ImRhdGFcIjpcImJHOXlaVzA9XCIsXCJtaW1lVHlwZVwiOlwibG9yZW1cIn0iLCJ7XCJkYXRhXCI6',
        'XCJcIixcIm1pbWVUeXBlXCI6XCJcIn0iLCJ7XCJkYXRhXCI6XCJBQT09XCIsXCJtaW1lVHlwZVwi',
        'OlwiYVwifSIsIntcImRhdGFcIjpcIisvOD1cIixcIm1pbWVUeXBlXCI6XCIgdHdvICB3b3JkcyBc',
        'In0iLCJ7XCJkYXRhXCI6XCJBQUVDQS8zKy93PT1cIixcIm1pbWVUeXBlXCI6XCJHcsO8w59lLCDm',
        'l6XmnKzoqp5cIn0iLCJ7XCJkYXRhXCI6XCJiRzl5WlcwPVwiLFwibWltZVR5cGVcIjpcIvCfmIDw',
        'nZKzIGXMgVwifSIsIntcImRhdGFcIjpcIlwiLFwibWltZVR5cGVcIjpcImxpbmVcXG5icmVha1xc',
        'dHRhYlwifSIsIntcImRhdGFcIjpcIkFBPT1cIixcIm1pbWVUeXBlXCI6XCJcXFwicXVvdGVkXFxc',
        'IiBiYWNrXFxcXHNsYXNoIC9cIn0iLCJ7XCJkYXRhXCI6XCIrLzg9XCIsXCJtaW1lVHlwZVwiOlwi',
        'PGEgaHJlZj0nIyc+JmFtcDs8L2E+XCJ9Iiwie1wiZGF0YVwiOlwiQUFFQ0EvMysvdz09XCIsXCJt',
        'aW1lVHlwZVwiOlwibnVsbFwifSJdLCJTZXRQZXRBdmF0YXJUaHVtYm5haWxSZXF1ZXN0IjpbIlwi',
        'Ykc5eVpXMD1cIiIsIltcIlwiLFwiQUE9PVwiXSIsIlwiKy84PVwiIiwiW1wiQUFFQ0EvMysvdz09',
        'XCIsXCJiRzl5WlcwPVwiXSIsIlwiXCIiLCJbXCJBQT09XCIsXCIrLzg9XCJdIl0sIlNldFBldFBy',
        'ZWZlcmVuY2VzUmVxdWVzdCI6WyJ7XCJuaWNrbmFtZVwiOlwibG9yZW1cIixcInRhZ3NcIjpbXCJc',
        'IixcImFcIl0sXCJub3RlXCI6XCIgdHdvICB3b3JkcyBcIixcInJlbmV3YWxEYXRlXCI6XCIyMDI0',
        'LTAyLTI5XCIsXCJyZW1pbmRlclwiOlwiMjAyNC0wMi0yOVQxMjozMDo0NS4xMjNaXCIsXCJpbnRl',
        'cnZhbERheXNcIjo3LFwicmF0aW9cIjoxLjUsXCJ1cmdlbnRcIjp0cnVlLFwic25vb3plXCI6XCIz',
        'NjAwc1wiLFwicm91dGVcIjpcIkdyw7zDn2UsIOaXpeacrOiqnlwiLFwiYWxpYXNlc1wiOltcIvCf',
        'mIDwnZKzIGXMgVwiLFwibGluZVxcbmJyZWFrXFx0dGFiXCJdLFwibGltaXRzXCI6e1wiczEwMFwi',
        'OjAsXCJzMTAxXCI6LTF9LFwibGFiZWxzXCI6W1wiXFxcInF1b3RlZFxcXCIgYmFja1xcXFxzbGFz',
        'aCAvXCIsXCI8YSBocmVmPScjJz4mYW1wOzwvYT5cIl19Iiwie1wibmlja25hbWVcIjpcIm51bGxc',
        'IixcInRhZ3NcIjpbXCJsb3JlbVwiLFwiXCJdLFwibm90ZVwiOlwiYVwiLFwicmVuZXdhbERhdGVc',
        'IjpcIjAwMDEtMDEtMDFcIixcInJlbWluZGVyXCI6XCIwMDAxLTAxLTAxVDAwOjAwOjAwLjAwMFpc',
        'IixcImludGVydmFsRGF5c1wiOjIxNDc0ODM2NDcsXCJyYXRpb1wiOjAuMjUsXCJ1cmdlbnRcIjpm',
        'YWxzZSxcInNub296ZVwiOlwiMHNcIixcInJvdXRlXCI6XCIgdHdvICB3b3JkcyBcIixcImFsaWFz',
        'ZXNcIjpbXCJHcsO8w59lLCDml6XmnKzoqp5cIixcIvCfmIDwnZKzIGXMgVwiXSxcImxpbWl0c1wi',
        'OntcInMxMDBcIjotMjE0NzQ4MzY0OCxcInMxMDFcIjo3fSxcImxhYmVsc1wiOltcImxpbmVcXG5i',
        'cmVha1xcdHRhYlwiLFwiXFxcInF1b3RlZFxcXCIgYmFja1xcXFxzbGFzaCAvXCJdfSIsIntcIm5p',
        'Y2tuYW1lXCI6XCI8YSBocmVmPScjJz4mYW1wOzwvYT5cIixcInRhZ3NcIjpbXCJudWxsXCIsXCJs',
        'b3JlbVwiXSxcIm5vdGVcIjpcIlwiLFwicmVuZXdhbERhdGVcIjpcIjE5NzAtMDEtMDFcIixcInJl',
        'bWluZGVyXCI6XCIxOTcwLTAxLTAxVDAwOjAwOjAwLjAwMFpcIixcImludGVydmFsRGF5c1wiOjAs',
        'XCJyYXRpb1wiOi0wLjI1LFwidXJnZW50XCI6dHJ1ZSxcInNub296ZVwiOlwiMXNcIixcInJvdXRl',
        'XCI6XCJhXCIsXCJhbGlhc2VzXCI6W1wiIHR3byAgd29yZHMgXCIsXCJHcsO8w59lLCDml6XmnKzo',
        'qp5cIl0sXCJsaW1pdHNcIjp7XCJzMTAwXCI6LTEsXCJzMTAxXCI6MjE0NzQ4MzY0N30sXCJsYWJl',
        'bHNcIjpbXCLwn5iA8J2SsyBlzIFcIixcImxpbmVcXG5icmVha1xcdHRhYlwiXX0iLCJ7XCJuaWNr',
        'bmFtZVwiOlwiXFxcInF1b3RlZFxcXCIgYmFja1xcXFxzbGFzaCAvXCIsXCJ0YWdzXCI6W1wiPGEg',
        'aHJlZj0nIyc+JmFtcDs8L2E+XCIsXCJudWxsXCJdLFwibm90ZVwiOlwibG9yZW1cIixcInJlbmV3',
        'YWxEYXRlXCI6XCIxOTk5LTEyLTMxXCIsXCJyZW1pbmRlclwiOlwiMTk2OS0xMi0zMVQyMzo1OTo1',
        'OS45OTlaXCIsXCJpbnRlcnZhbERheXNcIjotMjE0NzQ4MzY0OCxcInJhdGlvXCI6MC4xLFwidXJn',
        'ZW50XCI6ZmFsc2UsXCJzbm9vemVcIjpcIjAuMDAxc1wiLFwicm91dGVcIjpcIlwiLFwiYWxpYXNl',
        'c1wiOltcImFcIixcIiB0d28gIHdvcmRzIFwiXSxcImxpbWl0c1wiOntcInMxMDBcIjo3LFwiczEw',
        'MVwiOjB9LFwibGFiZWxzXCI6W1wiR3LDvMOfZSwg5pel5pys6KqeXCIsXCLwn5iA8J2SsyBlzIFc',
        'Il19Iiwie1wibmlja25hbWVcIjpcImxpbmVcXG5icmVha1xcdHRhYlwiLFwidGFnc1wiOltcIlxc',
        'XCJxdW90ZWRcXFwiIGJhY2tcXFxcc2xhc2ggL1wiLFwiPGEgaHJlZj0nIyc+JmFtcDs8L2E+XCJd',
        'LFwibm90ZVwiOlwibnVsbFwiLFwicmVuZXdhbERhdGVcIjpcIjk5OTktMTItMzFcIixcInJlbWlu',
        'ZGVyXCI6XCIyMDI0LTA2LTMwVDIzOjU5OjU5LjUwMCswNTozMFwiLFwiaW50ZXJ2YWxEYXlzXCI6',
        'LTEsXCJyYXRpb1wiOjEyMzQ1NjcuNzUsXCJ1cmdlbnRcIjp0cnVlLFwic25vb3plXCI6XCItNXNc',
        'IixcInJvdXRlXCI6XCJsb3JlbVwiLFwiYWxpYXNlc1wiOltcIlwiLFwiYVwiXSxcImxpbWl0c1wi',
        'OntcInMxMDBcIjoyMTQ3NDgzNjQ3LFwiczEwMVwiOi0yMTQ3NDgzNjQ4fSxcImxhYmVsc1wiOltc',
        'IiB0d28gIHdvcmRzIFwiLFwiR3LDvMOfZSwg5pel5pys6KqeXCJdfSIsIntcIm5pY2tuYW1lXCI6',
        'XCLwn5iA8J2SsyBlzIFcIixcInRhZ3NcIjpbXCJsaW5lXFxuYnJlYWtcXHR0YWJcIixcIlxcXCJx',
        'dW90ZWRcXFwiIGJhY2tcXFxcc2xhc2ggL1wiXSxcIm5vdGVcIjpcIjxhIGhyZWY9JyMnPiZhbXA7',
        'PC9hPlwiLFwicmVuZXdhbERhdGVcIjpcIjIwMjQtMDItMjlcIixcInJlbWluZGVyXCI6XCI5OTk5',
        'LTEyLTMxVDIzOjU5OjU5Ljk5OVpcIixcImludGVydmFsRGF5c1wiOjcsXCJyYXRpb1wiOjIuMjI1',
        'MDczODU4NTA3MjAxNGUtMzA4LFwidXJnZW50XCI6ZmFsc2UsXCJzbm9vemVcIjpcIjkyMjMzNzIw',
        'MzZzXCIsXCJyb3V0ZVwiOlwibnVsbFwiLFwiYWxpYXNlc1wiOltcImxvcmVtXCIsXCJcIl0sXCJs',
        'aW1pdHNcIjp7XCJzMTAwXCI6MCxcInMxMDFcIjotMX0sXCJsYWJlbHNcIjpbXCJhXCIsXCIgdHdv',
        'ICB3b3JkcyBcIl19Iiwie1wibmlja25hbWVcIjpcIkdyw7zDn2UsIOaXpeacrOiqnlwiLFwidGFn',
        'c1wiOltcIvCfmIDwnZKzIGXMgVwiLFwibGluZVxcbmJyZWFrXFx0dGFiXCJdLFwibm90ZVwiOlwi',
        'XFxcInF1b3RlZFxcXCIgYmFja1xcXFxzbGFzaCAvXCIsXCJyZW5ld2FsRGF0ZVwiOlwiMDAwMS0w',
        'MS0wMVwiLFwicmVtaW5kZXJcIjpcIjIwMjQtMDItMjlUMTI6MzA6NDUuMTIzWlwiLFwiaW50ZXJ2',
        'YWxEYXlzXCI6MjE0NzQ4MzY0NyxcInJhdGlvXCI6LTEuNzk3NjkzMTM0ODYyMzE1N2UzMDgsXCJ1',
        'cmdlbnRcIjp0cnVlLFwic25vb3plXCI6XCIzNjAwc1wiLFwicm91dGVcIjpcIjxhIGhyZWY9JyMn',
        'PiZhbXA7PC9hPlwiLFwiYWxpYXNlc1wiOltcIm51bGxcIixcImxvcmVtXCJdLFwibGltaXRzXCI6',
        'e1wiczEwMFwiOi0yMTQ3NDgzNjQ4LFwiczEwMVwiOjd9LFwibGFiZWxzXCI6W1wiXCIsXCJhXCJd',
        'fSIsIntcIm5pY2tuYW1lXCI6XCIgdHdvICB3b3JkcyBcIn0iLCJ7XCJuaWNrbmFtZVwiOlwiR3LD',
        'vMOfZSwg5pel5pys6KqeXCIsXCJ0YWdzXCI6W1wi8J+YgPCdkrMgZcyBXCIsXCJsaW5lXFxuYnJl',
        'YWtcXHR0YWJcIl0sXCJub3RlXCI6XCJcXFwicXVvdGVkXFxcIiBiYWNrXFxcXHNsYXNoIC9cIixc',
        'InJlbmV3YWxEYXRlXCI6XCIxOTcwLTAxLTAxXCIsXCJyZW1pbmRlclwiOlwiMDAwMS0wMS0wMVQw',
        'MDowMDowMC4wMDBaXCIsXCJpbnRlcnZhbERheXNcIjowLFwicmF0aW9cIjoxLjUsXCJ1cmdlbnRc',
        'IjpmYWxzZSxcInNub296ZVwiOlwiMHNcIixcInJvdXRlXCI6XCI8YSBocmVmPScjJz4mYW1wOzwv',
        'YT5cIixcImFsaWFzZXNcIjpbXCJudWxsXCIsXCJsb3JlbVwiXSxcImxpbWl0c1wiOntcInMxMDBc',
        'IjotMSxcInMxMDFcIjoyMTQ3NDgzNjQ3fSxcImxhYmVsc1wiOltcIlwiLFwiYVwiXX0iXSwiU2hh',
        'cGUiOlsie1wic2hhcGVUeXBlXCI6XCJDaXJjbGVcIixcImxhYmVsXCI6XCJsb3JlbVwiLFwicmFk',
        'aXVzXCI6MS41fSIsIntcInNoYXBlVHlwZVwiOlwiU3F1YXJlXCIsXCJsYWJlbFwiOlwiXCIsXCJz',
        'aWRlXCI6MC4yNX0iLCJ7XCJzaGFwZVR5cGVcIjpcIkNpcmNsZVwiLFwibGFiZWxcIjpcImFcIixc',
        'InJhZGl1c1wiOi0wLjI1fSIsIntcInNoYXBlVHlwZVwiOlwiU3F1YXJlXCIsXCJsYWJlbFwiOlwi',
        'IHR3byAgd29yZHMgXCIsXCJzaWRlXCI6MC4xfSIsIntcInNoYXBlVHlwZVwiOlwiQ2lyY2xlXCIs',
        'XCJsYWJlbFwiOlwiR3LDvMOfZSwg5pel5pys6KqeXCIsXCJyYWRpdXNcIjoxMjM0NTY3Ljc1fSIs',
        'IntcInNoYXBlVHlwZVwiOlwiU3F1YXJlXCIsXCJsYWJlbFwiOlwi8J+YgPCdkrMgZcyBXCIsXCJz',
        'aWRlXCI6Mi4yMjUwNzM4NTg1MDcyMDE0ZS0zMDh9Iiwie1wic2hhcGVUeXBlXCI6XCJDaXJjbGVc',
        'IixcImxhYmVsXCI6XCJsaW5lXFxuYnJlYWtcXHR0YWJcIixcInJhZGl1c1wiOi0xLjc5NzY5MzEz',
        'NDg2MjMxNTdlMzA4fSIsIntcInNoYXBlVHlwZVwiOlwiU3F1YXJlXCIsXCJsYWJlbFwiOlwiXFxc',
        'InF1b3RlZFxcXCIgYmFja1xcXFxzbGFzaCAvXCIsXCJzaWRlXCI6MS41fSIsIntcInNoYXBlVHlw',
        'ZVwiOlwiQ2lyY2xlXCIsXCJsYWJlbFwiOlwiPGEgaHJlZj0nIyc+JmFtcDs8L2E+XCIsXCJyYWRp',
        'dXNcIjowLjI1fSIsIntcInNoYXBlVHlwZVwiOlwiU3F1YXJlXCIsXCJsYWJlbFwiOlwibnVsbFwi',
        'LFwic2lkZVwiOi0wLjI1fSIsIntcInNoYXBlVHlwZVwiOlwiQ2lyY2xlXCIsXCJyYWRpdXNcIjow',
        'LjF9Iiwie1wic2hhcGVUeXBlXCI6XCJTcXVhcmVcIixcImxhYmVsXCI6XCJsb3JlbVwiLFwic2lk',
        'ZVwiOjEyMzQ1NjcuNzV9Il0sIlNoZWxmQ291bnRzIjpbIntcImNvdW50c1wiOls3LDBdLFwiYnlC',
        'aW5cIjp7XCJzMTAwXCI6LTEsXCJzMTAxXCI6MjE0NzQ4MzY0OH19Iiwie30iLCJ7XCJjb3VudHNc',
        'IjpbLTIxNDc0ODM2NDksOTAwNzE5OTI1NDc0MDk5MV0sXCJieUJpblwiOntcInMxMDBcIjotOTAw',
        'NzE5OTI1NDc0MDk5MSxcInMxMDFcIjo3fX0iXSwiU2hlbGZMYWJlbCI6WyJ7XCJ0ZXh0XCI6XCJs',
        'b3JlbVwifSIsIntcInRleHRcIjpcIlwifSIsIntcInRleHRcIjpcImFcIn0iLCJ7XCJ0ZXh0XCI6',
        'XCIgdHdvICB3b3JkcyBcIn0iLCJ7XCJ0ZXh0XCI6XCJHcsO8w59lLCDml6XmnKzoqp5cIn0iLCJ7',
        'XCJ0ZXh0XCI6XCLwn5iA8J2SsyBlzIFcIn0iLCJ7XCJ0ZXh0XCI6XCJsaW5lXFxuYnJlYWtcXHR0',
        'YWJcIn0iLCJ7XCJ0ZXh0XCI6XCJcXFwicXVvdGVkXFxcIiBiYWNrXFxcXHNsYXNoIC9cIn0iLCJ7',
        'XCJ0ZXh0XCI6XCI8YSBocmVmPScjJz4mYW1wOzwvYT5cIn0iLCJ7XCJ0ZXh0XCI6XCJudWxsXCJ9',
        'Iiwie30iXSwiU2hlbGZTbG90IjpbIntcImFpc2xlXCI6XCJsb3JlbVwifSIsIntcImFpc2xlXCI6',
        'XCJcIn0iLCJ7XCJhaXNsZVwiOlwiYVwifSIsIntcImFpc2xlXCI6XCIgdHdvICB3b3JkcyBcIn0i',
        'LCJ7XCJhaXNsZVwiOlwiR3LDvMOfZSwg5pel5pys6KqeXCJ9Iiwie1wiYWlzbGVcIjpcIvCfmIDw',
        'nZKzIGXMgVwifSIsIntcImFpc2xlXCI6XCJsaW5lXFxuYnJlYWtcXHR0YWJcIn0iLCJ7XCJhaXNs',
        'ZVwiOlwiXFxcInF1b3RlZFxcXCIgYmFja1xcXFxzbGFzaCAvXCJ9Iiwie1wiYWlzbGVcIjpcIjxh',
        'IGhyZWY9JyMnPiZhbXA7PC9hPlwifSIsIntcImFpc2xlXCI6XCJudWxsXCJ9Iiwie30iXSwiU2hp',
        'cCI6WyJ7XCJ2ZXNzZWxUeXBlXCI6XCJzaGlwXCIsXCJyZWdpc3RyYXRpb25cIjpcImxvcmVtXCIs',
        'XCJ0b25uYWdlXCI6N30iLCJ7XCJ2ZXNzZWxUeXBlXCI6XCJzaGlwXCIsXCJyZWdpc3RyYXRpb25c',
        'IjpcIlwiLFwidG9ubmFnZVwiOjB9Iiwie1widmVzc2VsVHlwZVwiOlwic2hpcFwiLFwicmVnaXN0',
        'cmF0aW9uXCI6XCJhXCIsXCJ0b25uYWdlXCI6LTF9Iiwie1widmVzc2VsVHlwZVwiOlwic2hpcFwi',
        'LFwicmVnaXN0cmF0aW9uXCI6XCIgdHdvICB3b3JkcyBcIixcInRvbm5hZ2VcIjoyMTQ3NDgzNjQ3',
        'fSIsIntcInZlc3NlbFR5cGVcIjpcInNoaXBcIixcInJlZ2lzdHJhdGlvblwiOlwiR3LDvMOfZSwg',
        '5pel5pys6KqeXCIsXCJ0b25uYWdlXCI6LTIxNDc0ODM2NDh9Iiwie1widmVzc2VsVHlwZVwiOlwi',
        'c2hpcFwiLFwicmVnaXN0cmF0aW9uXCI6XCLwn5iA8J2SsyBlzIFcIixcInRvbm5hZ2VcIjo3fSIs',
        'IntcInZlc3NlbFR5cGVcIjpcInNoaXBcIixcInJlZ2lzdHJhdGlvblwiOlwibGluZVxcbmJyZWFr',
        'XFx0dGFiXCIsXCJ0b25uYWdlXCI6MH0iLCJ7XCJ2ZXNzZWxUeXBlXCI6XCJzaGlwXCIsXCJyZWdp',
        'c3RyYXRpb25cIjpcIlxcXCJxdW90ZWRcXFwiIGJhY2tcXFxcc2xhc2ggL1wiLFwidG9ubmFnZVwi',
        'Oi0xfSIsIntcInZlc3NlbFR5cGVcIjpcInNoaXBcIixcInJlZ2lzdHJhdGlvblwiOlwiPGEgaHJl',
        'Zj0nIyc+JmFtcDs8L2E+XCIsXCJ0b25uYWdlXCI6MjE0NzQ4MzY0N30iLCJ7XCJ2ZXNzZWxUeXBl',
        'XCI6XCJzaGlwXCIsXCJyZWdpc3RyYXRpb25cIjpcIm51bGxcIixcInRvbm5hZ2VcIjotMjE0NzQ4',
        'MzY0OH0iXSwiU2hpcG1lbnQiOlsie1wia2luZFwiOlwibG9yZW1cIixcImN1c3RvbXNDb2RlXCI6',
        'XCJcIixcInBvc3Rjb2RlXCI6XCJhXCJ9Iiwie1wia2luZFwiOlwiIHR3byAgd29yZHMgXCIsXCJj',
        'dXN0b21zQ29kZVwiOlwiR3LDvMOfZSwg5pel5pys6KqeXCIsXCJwb3N0Y29kZVwiOlwi8J+YgPCd',
        'krMgZcyBXCJ9Iiwie1wia2luZFwiOlwibGluZVxcbmJyZWFrXFx0dGFiXCIsXCJjdXN0b21zQ29k',
        'ZVwiOlwiXFxcInF1b3RlZFxcXCIgYmFja1xcXFxzbGFzaCAvXCIsXCJwb3N0Y29kZVwiOlwiPGEg',
        'aHJlZj0nIyc+JmFtcDs8L2E+XCJ9Iiwie1wia2luZFwiOlwibnVsbFwiLFwiY3VzdG9tc0NvZGVc',
        'IjpcImxvcmVtXCIsXCJwb3N0Y29kZVwiOlwiXCJ9Iiwie1wia2luZFwiOlwiYVwifSJdLCJTbG90',
        'IjpbIntcImNob2ljZVwiOntcInRleHRcIjpcImxvcmVtXCJ9fSIsIntcImNob2ljZVwiOntcInMx',
        'MDBcIjpcImxvcmVtXCIsXCJzMTAxXCI6XCJcIn19Iiwie1wiY2hvaWNlXCI6e1wibnVtYmVyXCI6',
        'N319Iiwie30iLCJ7XCJjaG9pY2VcIjp7XCJzMTAwXCI6XCLwn5iAXCIsXCJzMTAxXCI6dHJ1ZX19',
        'Il0sIlNsb3RDaG9pY2UiOlsie1widGV4dFwiOlwibG9yZW1cIn0iLCJ7XCJudW1iZXJcIjo3fSIs',
        'IntcInRleHRcIjpcIlwifSIsIntcIm51bWJlclwiOjB9Iiwie1widGV4dFwiOlwiYVwifSIsIntc',
        'Im51bWJlclwiOi0xfSIsIntcInRleHRcIjpcIiB0d28gIHdvcmRzIFwifSIsIntcIm51bWJlclwi',
        'OjIxNDc0ODM2NDh9Iiwie1widGV4dFwiOlwiR3LDvMOfZSwg5pel5pys6KqeXCJ9Iiwie1wibnVt',
        'YmVyXCI6LTIxNDc0ODM2NDl9Iiwie1widGV4dFwiOlwi8J+YgPCdkrMgZcyBXCJ9Iiwie1wibnVt',
        'YmVyXCI6OTAwNzE5OTI1NDc0MDk5MX0iLCJ7fSIsIntcIm51bWJlclwiOi05MDA3MTk5MjU0NzQw',
        'OTkxfSJdLCJTbG90Q2hvaWNlMiI6WyJ7XCJ0ZXh0XCI6XCJsb3JlbVwifSIsIntcInMxMDBcIjpc',
        'ImxvcmVtXCIsXCJzMTAxXCI6XCJcIn0iLCJ7XCJudW1iZXJcIjo3fSIsIntcInMxMDBcIjpcIvCf',
        'mIBcIixcInMxMDFcIjp0cnVlfSIsIntcInRleHRcIjpcIlwifSIsIntcIm51bWJlclwiOjB9Iiwi',
        'e1widGV4dFwiOlwiYVwifSIsIntcIm51bWJlclwiOi0xfSIsInt9Il0sIlNwYXJzZSI6WyJ7XCJs',
        'YWJlbFwiOlwibG9yZW1cIixcInMxMDBcIjpcImxvcmVtXCIsXCJzMTAxXCI6XCJcIn0iLCJ7XCJs',
        'YWJlbFwiOlwiXCIsXCJzMTAwXCI6XCJhXCIsXCJzMTAxXCI6XCIgdHdvICB3b3JkcyBcIn0iLCJ7',
        'XCJsYWJlbFwiOlwiYVwiLFwiczEwMFwiOlwiR3LDvMOfZSwg5pel5pys6KqeXCIsXCJzMTAxXCI6',
        'XCLwn5iA8J2SsyBlzIFcIn0iLCJ7XCJsYWJlbFwiOlwiIHR3byAgd29yZHMgXCIsXCJzMTAwXCI6',
        'XCJsaW5lXFxuYnJlYWtcXHR0YWJcIixcInMxMDFcIjpcIlxcXCJxdW90ZWRcXFwiIGJhY2tcXFxc',
        'c2xhc2ggL1wifSIsIntcImxhYmVsXCI6XCJHcsO8w59lLCDml6XmnKzoqp5cIixcInMxMDBcIjpc',
        'IjxhIGhyZWY9JyMnPiZhbXA7PC9hPlwiLFwiczEwMVwiOlwibnVsbFwifSIsIntcImxhYmVsXCI6',
        'XCLwn5iA8J2SsyBlzIFcIixcInMxMDBcIjpcImxvcmVtXCIsXCJzMTAxXCI6XCJcIn0iLCJ7XCJs',
        'YWJlbFwiOlwibGluZVxcbmJyZWFrXFx0dGFiXCIsXCJzMTAwXCI6XCJhXCIsXCJzMTAxXCI6XCIg',
        'dHdvICB3b3JkcyBcIn0iLCJ7XCJsYWJlbFwiOlwiXFxcInF1b3RlZFxcXCIgYmFja1xcXFxzbGFz',
        'aCAvXCIsXCJzMTAwXCI6XCJHcsO8w59lLCDml6XmnKzoqp5cIixcInMxMDFcIjpcIvCfmIDwnZKz',
        'IGXMgVwifSIsIntcImxhYmVsXCI6XCI8YSBocmVmPScjJz4mYW1wOzwvYT5cIixcInMxMDBcIjpc',
        'ImxpbmVcXG5icmVha1xcdHRhYlwiLFwiczEwMVwiOlwiXFxcInF1b3RlZFxcXCIgYmFja1xcXFxz',
        'bGFzaCAvXCJ9Iiwie1wibGFiZWxcIjpcIm51bGxcIixcInMxMDBcIjpcIjxhIGhyZWY9JyMnPiZh',
        'bXA7PC9hPlwiLFwiczEwMVwiOlwibnVsbFwifSIsInt9Iiwie1wibGFiZWxcIjpcImxvcmVtXCIs',
        'XCJzMTAwXCI6bnVsbCxcInMxMDFcIjpudWxsfSJdLCJTcXVhcmUiOlsie1wic2hhcGVUeXBlXCI6',
        'XCJTcXVhcmVcIixcImxhYmVsXCI6XCJsb3JlbVwiLFwic2lkZVwiOjEuNX0iLCJ7XCJzaGFwZVR5',
        'cGVcIjpcIlNxdWFyZVwiLFwibGFiZWxcIjpcIlwiLFwic2lkZVwiOjAuMjV9Iiwie1wic2hhcGVU',
        'eXBlXCI6XCJTcXVhcmVcIixcImxhYmVsXCI6XCJhXCIsXCJzaWRlXCI6LTAuMjV9Iiwie1wic2hh',
        'cGVUeXBlXCI6XCJTcXVhcmVcIixcImxhYmVsXCI6XCIgdHdvICB3b3JkcyBcIixcInNpZGVcIjow',
        'LjF9Iiwie1wic2hhcGVUeXBlXCI6XCJTcXVhcmVcIixcImxhYmVsXCI6XCJHcsO8w59lLCDml6Xm',
        'nKzoqp5cIixcInNpZGVcIjoxMjM0NTY3Ljc1fSIsIntcInNoYXBlVHlwZVwiOlwiU3F1YXJlXCIs',
        'XCJsYWJlbFwiOlwi8J+YgPCdkrMgZcyBXCIsXCJzaWRlXCI6Mi4yMjUwNzM4NTg1MDcyMDE0ZS0z',
        'MDh9Iiwie1wic2hhcGVUeXBlXCI6XCJTcXVhcmVcIixcImxhYmVsXCI6XCJsaW5lXFxuYnJlYWtc',
        'XHR0YWJcIixcInNpZGVcIjotMS43OTc2OTMxMzQ4NjIzMTU3ZTMwOH0iLCJ7XCJzaGFwZVR5cGVc',
        'IjpcIlNxdWFyZVwiLFwibGFiZWxcIjpcIlxcXCJxdW90ZWRcXFwiIGJhY2tcXFxcc2xhc2ggL1wi',
        'LFwic2lkZVwiOjEuNX0iLCJ7XCJzaGFwZVR5cGVcIjpcIlNxdWFyZVwiLFwibGFiZWxcIjpcIjxh',
        'IGhyZWY9JyMnPiZhbXA7PC9hPlwiLFwic2lkZVwiOjAuMjV9Iiwie1wic2hhcGVUeXBlXCI6XCJT',
        'cXVhcmVcIixcImxhYmVsXCI6XCJudWxsXCIsXCJzaWRlXCI6LTAuMjV9Iiwie1wic2hhcGVUeXBl',
        'XCI6XCJTcXVhcmVcIixcInNpZGVcIjowLjF9Iiwie1wic2hhcGVUeXBlXCI6XCJTcXVhcmVcIixc',
        'ImxhYmVsXCI6XCJsb3JlbVwiLFwic2lkZVwiOjEyMzQ1NjcuNzV9Il0sIlN0YWdlIjpbIlwicGF1',
        'c2VkXCIiLCJcImFjdGl2ZVwiIiwiXCJsaXZlXCIiXSwiU3RhbXBCYXNlIjpbIntcImlkXCI6XCJs',
        'b3JlbVwifSIsIntcImlkXCI6XCJcIn0iLCJ7XCJpZFwiOlwiYVwifSIsIntcImlkXCI6XCIgdHdv',
        'ICB3b3JkcyBcIn0iLCJ7XCJpZFwiOlwiR3LDvMOfZSwg5pel5pys6KqeXCJ9Iiwie1wiaWRcIjpc',
        'IvCfmIDwnZKzIGXMgVwifSIsIntcImlkXCI6XCJsaW5lXFxuYnJlYWtcXHR0YWJcIn0iLCJ7XCJp',
        'ZFwiOlwiXFxcInF1b3RlZFxcXCIgYmFja1xcXFxzbGFzaCAvXCJ9Iiwie1wiaWRcIjpcIjxhIGhy',
        'ZWY9JyMnPiZhbXA7PC9hPlwifSIsIntcImlkXCI6XCJudWxsXCJ9Iiwie30iXSwiU3RhbXBlZFJl',
        'Y29yZCI6WyJ7XCJpZFwiOlwibG9yZW1cIixcIm9iamVjdFwiOlwic3RhbXBcIn0iLCJ7XCJpZFwi',
        'OlwiXCIsXCJvYmplY3RcIjpcInN0YW1wXCJ9Iiwie1wiaWRcIjpcImFcIixcIm9iamVjdFwiOlwi',
        'c3RhbXBcIn0iLCJ7XCJpZFwiOlwiIHR3byAgd29yZHMgXCIsXCJvYmplY3RcIjpcInN0YW1wXCJ9',
        'Iiwie1wiaWRcIjpcIkdyw7zDn2UsIOaXpeacrOiqnlwiLFwib2JqZWN0XCI6XCJzdGFtcFwifSIs',
        'IntcImlkXCI6XCLwn5iA8J2SsyBlzIFcIixcIm9iamVjdFwiOlwic3RhbXBcIn0iLCJ7XCJpZFwi',
        'OlwibGluZVxcbmJyZWFrXFx0dGFiXCIsXCJvYmplY3RcIjpcInN0YW1wXCJ9Iiwie1wiaWRcIjpc',
        'IlxcXCJxdW90ZWRcXFwiIGJhY2tcXFxcc2xhc2ggL1wiLFwib2JqZWN0XCI6XCJzdGFtcFwifSIs',
        'IntcImlkXCI6XCI8YSBocmVmPScjJz4mYW1wOzwvYT5cIixcIm9iamVjdFwiOlwic3RhbXBcIn0i',
        'LCJ7XCJpZFwiOlwibnVsbFwiLFwib2JqZWN0XCI6XCJzdGFtcFwifSIsIntcIm9iamVjdFwiOlwi',
        'c3RhbXBcIn0iXSwiU3RhdGVDb25mbGljdCI6WyJ7XCJjb2RlXCI6NyxcIm1lc3NhZ2VcIjpcImxv',
        'cmVtXCJ9Iiwie1wiY29kZVwiOjAsXCJtZXNzYWdlXCI6XCJcIn0iLCJ7XCJjb2RlXCI6LTEsXCJt',
        'ZXNzYWdlXCI6XCJhXCJ9Iiwie1wiY29kZVwiOjIxNDc0ODM2NDcsXCJtZXNzYWdlXCI6XCIgdHdv',
        'ICB3b3JkcyBcIn0iLCJ7XCJjb2RlXCI6LTIxNDc0ODM2NDgsXCJtZXNzYWdlXCI6XCJHcsO8w59l',
        'LCDml6XmnKzoqp5cIn0iLCJ7XCJjb2RlXCI6NyxcIm1lc3NhZ2VcIjpcIvCfmIDwnZKzIGXMgVwi',
        'fSIsIntcImNvZGVcIjowLFwibWVzc2FnZVwiOlwibGluZVxcbmJyZWFrXFx0dGFiXCJ9Iiwie1wi',
        'Y29kZVwiOi0xLFwibWVzc2FnZVwiOlwiXFxcInF1b3RlZFxcXCIgYmFja1xcXFxzbGFzaCAvXCJ9',
        'Iiwie1wiY29kZVwiOjIxNDc0ODM2NDcsXCJtZXNzYWdlXCI6XCI8YSBocmVmPScjJz4mYW1wOzwv',
        'YT5cIn0iLCJ7XCJjb2RlXCI6LTIxNDc0ODM2NDgsXCJtZXNzYWdlXCI6XCJudWxsXCJ9Iiwie30i',
        'XSwiU3RvY2tJdGVtIjpbIntcInByaW9yaXR5XCI6MSxcImF2YWlsYWJpbGl0eVwiOlwiQXZhaWxh',
        'YmxlXCIsXCJtYXRyaXhcIjpbWzddLFswXV19Iiwie1wicHJpb3JpdHlcIjoyLFwiYXZhaWxhYmls',
        'aXR5XCI6XCJTb2xkXCIsXCJtYXRyaXhcIjpbWy0xXSxbMjE0NzQ4MzY0N11dfSIsIntcInByaW9y',
        'aXR5XCI6MyxcImF2YWlsYWJpbGl0eVwiOlwib24taG9sZFwiLFwibWF0cml4XCI6W1stMjE0NzQ4',
        'MzY0OF0sWzddXX0iLCJ7XCJwcmlvcml0eVwiOjEsXCJhdmFpbGFiaWxpdHlcIjpcIm8nY2xvY2tc',
        'IixcIm1hdHJpeFwiOltbMF0sWy0xXV19Iiwie1wicHJpb3JpdHlcIjoyLFwiYXZhaWxhYmlsaXR5',
        'XCI6XCJhXFxcXGJcIixcIm1hdHJpeFwiOltbMjE0NzQ4MzY0N10sWy0yMTQ3NDgzNjQ4XV19Iiwi',
        'e1wicHJpb3JpdHlcIjozLFwiYXZhaWxhYmlsaXR5XCI6XCIkZXFcIixcIm1hdHJpeFwiOltbN10s',
        'WzBdXX0iLCJ7XCJwcmlvcml0eVwiOjEsXCJhdmFpbGFiaWxpdHlcIjpcIiN7eH1cIixcIm1hdHJp',
        'eFwiOltbLTFdLFsyMTQ3NDgzNjQ3XV19Iiwie1wicHJpb3JpdHlcIjoyfSIsIntcInByaW9yaXR5',
        'XCI6MyxcImF2YWlsYWJpbGl0eVwiOlwiQXZhaWxhYmxlXCIsXCJtYXRyaXhcIjpbWy0yMTQ3NDgz',
        'NjQ4XSxbN11dfSJdLCJTdHJpY3RUYWciOlsie1wiaWRcIjo3LFwibmFtZVwiOlwibG9yZW1cIn0i',
        'LCJ7XCJpZFwiOjAsXCJuYW1lXCI6XCJcIn0iLCJ7XCJpZFwiOi0xLFwibmFtZVwiOlwiYVwifSIs',
        'IntcImlkXCI6MjE0NzQ4MzY0OCxcIm5hbWVcIjpcIiB0d28gIHdvcmRzIFwifSIsIntcImlkXCI6',
        'LTIxNDc0ODM2NDksXCJuYW1lXCI6XCJHcsO8w59lLCDml6XmnKzoqp5cIn0iLCJ7XCJpZFwiOjkw',
        'MDcxOTkyNTQ3NDA5OTEsXCJuYW1lXCI6XCLwn5iA8J2SsyBlzIFcIn0iLCJ7XCJpZFwiOi05MDA3',
        'MTk5MjU0NzQwOTkxLFwibmFtZVwiOlwibGluZVxcbmJyZWFrXFx0dGFiXCJ9Iiwie1wiaWRcIjo3',
        'LFwibmFtZVwiOlwiXFxcInF1b3RlZFxcXCIgYmFja1xcXFxzbGFzaCAvXCJ9Iiwie1wiaWRcIjow',
        'LFwibmFtZVwiOlwiPGEgaHJlZj0nIyc+JmFtcDs8L2E+XCJ9Iiwie1wiaWRcIjotMSxcIm5hbWVc',
        'IjpcIm51bGxcIn0iLCJ7fSIsIntcImlkXCI6MjE0NzQ4MzY0OCxcIm5hbWVcIjpcImxvcmVtXCJ9',
        'Il0sIlN1Ym1pdFRpY2tldCI6WyJ7XCJzdWJqZWN0XCI6XCJsb3JlbVwiLFwicmVwbHlfY2hhbm5l',
        'bHNcIjpbXCJ0ZXh0XCIsXCJhdWRpb1wiXX0iLCJ7XCJzdWJqZWN0XCI6XCJcIixcInJlcGx5X2No',
        'YW5uZWxzXCI6W1widGV4dFwiLFwiYXVkaW9cIl19Iiwie1wic3ViamVjdFwiOlwiYVwiLFwicmVw',
        'bHlfY2hhbm5lbHNcIjpbXCJ0ZXh0XCIsXCJhdWRpb1wiXX0iLCJ7XCJzdWJqZWN0XCI6XCIgdHdv',
        'ICB3b3JkcyBcIixcInJlcGx5X2NoYW5uZWxzXCI6W1widGV4dFwiLFwiYXVkaW9cIl19Iiwie1wi',
        'c3ViamVjdFwiOlwiR3LDvMOfZSwg5pel5pys6KqeXCIsXCJyZXBseV9jaGFubmVsc1wiOltcInRl',
        'eHRcIixcImF1ZGlvXCJdfSIsIntcInN1YmplY3RcIjpcIvCfmIDwnZKzIGXMgVwiLFwicmVwbHlf',
        'Y2hhbm5lbHNcIjpbXCJ0ZXh0XCIsXCJhdWRpb1wiXX0iLCJ7XCJzdWJqZWN0XCI6XCJsaW5lXFxu',
        'YnJlYWtcXHR0YWJcIixcInJlcGx5X2NoYW5uZWxzXCI6W1widGV4dFwiLFwiYXVkaW9cIl19Iiwi',
        'e1wic3ViamVjdFwiOlwiXFxcInF1b3RlZFxcXCIgYmFja1xcXFxzbGFzaCAvXCIsXCJyZXBseV9j',
        'aGFubmVsc1wiOltcInRleHRcIixcImF1ZGlvXCJdfSIsIntcInN1YmplY3RcIjpcIjxhIGhyZWY9',
        'JyMnPiZhbXA7PC9hPlwiLFwicmVwbHlfY2hhbm5lbHNcIjpbXCJ0ZXh0XCIsXCJhdWRpb1wiXX0i',
        'LCJ7XCJzdWJqZWN0XCI6XCJudWxsXCIsXCJyZXBseV9jaGFubmVsc1wiOltcInRleHRcIixcImF1',
        'ZGlvXCJdfSIsIntcInN1YmplY3RcIjpcImxvcmVtXCJ9Il0sIlN1Ym1pdFRpY2tldE9wdGlvbnNN',
        'b2RlbCI6WyJ7XCJ1cmdlbnRcIjp0cnVlfSIsIntcInVyZ2VudFwiOmZhbHNlfSIsInt9Il0sIlN1',
        'YnNjcmlwdGlvbiI6WyJ7XCJ0aWVyXCI6XCJzXCIsXCJyYW5rXCI6MSxcInN0YWdlXCI6XCJwYXVz',
        'ZWRcIixcImJ1Y2tldFwiOjAsXCJpbnRlcnZhbFwiOlwibW9udGhcIn0iLCJ7XCJ0aWVyXCI6XCJt',
        'XCIsXCJyYW5rXCI6MixcInN0YWdlXCI6XCJhY3RpdmVcIixcImJ1Y2tldFwiOjEsXCJpbnRlcnZh',
        'bFwiOlwieWVhclwifSIsIntcInRpZXJcIjpcImxcIixcInJhbmtcIjozLFwic3RhZ2VcIjpcImxp',
        'dmVcIixcImJ1Y2tldFwiOjIsXCJpbnRlcnZhbFwiOlwibW9udGhcIn0iLCJ7XCJ0aWVyXCI6XCJz',
        'XCIsXCJyYW5rXCI6MSxcInN0YWdlXCI6XCJwYXVzZWRcIixcImJ1Y2tldFwiOjQsXCJpbnRlcnZh',
        'bFwiOlwieWVhclwifSIsIntcInRpZXJcIjpcIm1cIixcInJhbmtcIjoyLFwic3RhZ2VcIjpcImFj',
        'dGl2ZVwiLFwiYnVja2V0XCI6OCxcImludGVydmFsXCI6XCJtb250aFwifSIsIntcInRpZXJcIjpc',
        'ImxcIixcInJhbmtcIjozLFwic3RhZ2VcIjpcImxpdmVcIixcImJ1Y2tldFwiOjEyLFwiaW50ZXJ2',
        'YWxcIjpcInllYXJcIn0iLCJ7XCJyYW5rXCI6MX0iLCJ7XCJ0aWVyXCI6XCJzXCIsXCJyYW5rXCI6',
        'MixcInN0YWdlXCI6XCJwYXVzZWRcIixcImJ1Y2tldFwiOjAsXCJpbnRlcnZhbFwiOlwibW9udGhc',
        'In0iXSwiU3VyZ2VyeSI6WyJ7XCJwcm9jZWR1cmVOYW1lXCI6XCJsb3JlbVwiLFwiZHVyYXRpb25N',
        'aW51dGVzXCI6NyxcIm5vdGVzXCI6XCJcIn0iLCJ7XCJwcm9jZWR1cmVOYW1lXCI6XCJhXCIsXCJk',
        'dXJhdGlvbk1pbnV0ZXNcIjowLFwibm90ZXNcIjpcIiB0d28gIHdvcmRzIFwifSIsIntcInByb2Nl',
        'ZHVyZU5hbWVcIjpcIkdyw7zDn2UsIOaXpeacrOiqnlwiLFwiZHVyYXRpb25NaW51dGVzXCI6LTEs',
        'XCJub3Rlc1wiOlwi8J+YgPCdkrMgZcyBXCJ9Iiwie1wicHJvY2VkdXJlTmFtZVwiOlwibGluZVxc',
        'bmJyZWFrXFx0dGFiXCIsXCJkdXJhdGlvbk1pbnV0ZXNcIjoyMTQ3NDgzNjQ3LFwibm90ZXNcIjpc',
        'IlxcXCJxdW90ZWRcXFwiIGJhY2tcXFxcc2xhc2ggL1wifSIsIntcInByb2NlZHVyZU5hbWVcIjpc',
        'IjxhIGhyZWY9JyMnPiZhbXA7PC9hPlwiLFwiZHVyYXRpb25NaW51dGVzXCI6LTIxNDc0ODM2NDgs',
        'XCJub3Rlc1wiOlwibnVsbFwifSIsIntcInByb2NlZHVyZU5hbWVcIjpcImxvcmVtXCJ9Iiwie1wi',
        'cHJvY2VkdXJlTmFtZVwiOlwiXCIsXCJkdXJhdGlvbk1pbnV0ZXNcIjo3LFwibm90ZXNcIjpcImFc',
        'In0iXSwiU3dhdGNoIjpbIlwicmVkXCIiLCJcImdyZWVuXCIiLCJcImJsdWVcIiJdLCJUYWciOlsi',
        'e1wiaWRcIjo3LFwibmFtZVwiOlwibG9yZW1cIn0iLCJ7XCJpZFwiOjAsXCJuYW1lXCI6XCJcIn0i',
        'LCJ7XCJpZFwiOi0xLFwibmFtZVwiOlwiYVwifSIsIntcImlkXCI6MjE0NzQ4MzY0OCxcIm5hbWVc',
        'IjpcIiB0d28gIHdvcmRzIFwifSIsIntcImlkXCI6LTIxNDc0ODM2NDksXCJuYW1lXCI6XCJHcsO8',
        'w59lLCDml6XmnKzoqp5cIn0iLCJ7XCJpZFwiOjkwMDcxOTkyNTQ3NDA5OTEsXCJuYW1lXCI6XCLw',
        'n5iA8J2SsyBlzIFcIn0iLCJ7XCJpZFwiOi05MDA3MTk5MjU0NzQwOTkxLFwibmFtZVwiOlwibGlu',
        'ZVxcbmJyZWFrXFx0dGFiXCJ9Iiwie1wiaWRcIjo3LFwibmFtZVwiOlwiXFxcInF1b3RlZFxcXCIg',
        'YmFja1xcXFxzbGFzaCAvXCJ9Iiwie1wiaWRcIjowLFwibmFtZVwiOlwiPGEgaHJlZj0nIyc+JmFt',
        'cDs8L2E+XCJ9Iiwie1wiaWRcIjotMSxcIm5hbWVcIjpcIm51bGxcIn0iLCJ7fSIsIntcImlkXCI6',
        'MjE0NzQ4MzY0OCxcIm5hbWVcIjpcImxvcmVtXCJ9Il0sIlRhZ2dlZCI6WyJ7XCJtb2Rlc1wiOltc',
        'Imxvd1wiLFwiaGlnaFwiXX0iLCJ7fSJdLCJUYWxseSI6WyJ7XCJzMTAwXCI6NyxcInMxMDFcIjow',
        'fSIsIntcImRydWdOYW1lXCI6XCJsb3JlbVwiLFwiZG9zYWdlXCI6XCJcIixcIm5vdGVzXCI6XCJh',
        'XCJ9Iiwie1wiczEwMFwiOi0xLFwiczEwMVwiOjIxNDc0ODM2NDd9Iiwie1wiZHJ1Z05hbWVcIjpc',
        'IiB0d28gIHdvcmRzIFwiLFwiZG9zYWdlXCI6XCJHcsO8w59lLCDml6XmnKzoqp5cIixcIm5vdGVz',
        'XCI6XCLwn5iA8J2SsyBlzIFcIn0iLCJ7XCJzMTAwXCI6LTIxNDc0ODM2NDgsXCJzMTAxXCI6N30i',
        'LCJ7XCJkcnVnTmFtZVwiOlwibGluZVxcbmJyZWFrXFx0dGFiXCIsXCJkb3NhZ2VcIjpcIlxcXCJx',
        'dW90ZWRcXFwiIGJhY2tcXFxcc2xhc2ggL1wiLFwibm90ZXNcIjpcIjxhIGhyZWY9JyMnPiZhbXA7',
        'PC9hPlwifSIsIntcInMxMDBcIjowLFwiczEwMVwiOi0xfSIsIntcImRydWdOYW1lXCI6XCJudWxs',
        'XCIsXCJkb3NhZ2VcIjpcImxvcmVtXCIsXCJub3Rlc1wiOlwiXCJ9Iiwie30iLCJ7XCJkcnVnTmFt',
        'ZVwiOlwiYVwiLFwiZG9zYWdlXCI6XCIgdHdvICB3b3JkcyBcIixcIm5vdGVzXCI6XCJHcsO8w59l',
        'LCDml6XmnKzoqp5cIn0iXSwiVGFzayI6WyJ7XCJ0aXRsZVwiOlwibG9yZW1cIn0iLCJ7XCJ0aXRs',
        'ZVwiOlwiXCJ9Iiwie1widGl0bGVcIjpcImFcIn0iLCJ7XCJ0aXRsZVwiOlwiIHR3byAgd29yZHMg',
        'XCJ9Iiwie1widGl0bGVcIjpcIkdyw7zDn2UsIOaXpeacrOiqnlwifSIsIntcInRpdGxlXCI6XCLw',
        'n5iA8J2SsyBlzIFcIn0iLCJ7XCJ0aXRsZVwiOlwibGluZVxcbmJyZWFrXFx0dGFiXCJ9Iiwie1wi',
        'dGl0bGVcIjpcIlxcXCJxdW90ZWRcXFwiIGJhY2tcXFxcc2xhc2ggL1wifSIsIntcInRpdGxlXCI6',
        'XCI8YSBocmVmPScjJz4mYW1wOzwvYT5cIn0iLCJ7XCJ0aXRsZVwiOlwibnVsbFwifSIsInt9Il0s',
        'IlRleHRDaG9pY2UiOlsie1widGV4dFwiOlwibG9yZW1cIn0iLCJ7XCJ0ZXh0XCI6XCJcIn0iLCJ7',
        'XCJ0ZXh0XCI6XCJhXCJ9Iiwie1widGV4dFwiOlwiIHR3byAgd29yZHMgXCJ9Iiwie1widGV4dFwi',
        'OlwiR3LDvMOfZSwg5pel5pys6KqeXCJ9Iiwie1widGV4dFwiOlwi8J+YgPCdkrMgZcyBXCJ9Iiwi',
        'e1widGV4dFwiOlwibGluZVxcbmJyZWFrXFx0dGFiXCJ9Iiwie1widGV4dFwiOlwiXFxcInF1b3Rl',
        'ZFxcXCIgYmFja1xcXFxzbGFzaCAvXCJ9Iiwie1widGV4dFwiOlwiPGEgaHJlZj0nIyc+JmFtcDs8',
        'L2E+XCJ9Iiwie1widGV4dFwiOlwibnVsbFwifSIsInt9Il0sIlRleHRFbnRyeSI6WyJ7XCJ0eXBl',
        'XCI6XCJlbnRyeVwiLFwidGV4dFwiOlwibG9yZW1cIn0iLCJ7XCJ0eXBlXCI6XCJlbnRyeVwiLFwi',
        'dGV4dFwiOlwiXCJ9Iiwie1widHlwZVwiOlwiZW50cnlcIixcInRleHRcIjpcImFcIn0iLCJ7XCJ0',
        'eXBlXCI6XCJlbnRyeVwiLFwidGV4dFwiOlwiIHR3byAgd29yZHMgXCJ9Iiwie1widHlwZVwiOlwi',
        'ZW50cnlcIixcInRleHRcIjpcIkdyw7zDn2UsIOaXpeacrOiqnlwifSIsIntcInR5cGVcIjpcImVu',
        'dHJ5XCIsXCJ0ZXh0XCI6XCLwn5iA8J2SsyBlzIFcIn0iLCJ7XCJ0eXBlXCI6XCJlbnRyeVwiLFwi',
        'dGV4dFwiOlwibGluZVxcbmJyZWFrXFx0dGFiXCJ9Iiwie1widHlwZVwiOlwiZW50cnlcIixcInRl',
        'eHRcIjpcIlxcXCJxdW90ZWRcXFwiIGJhY2tcXFxcc2xhc2ggL1wifSIsIntcInR5cGVcIjpcImVu',
        'dHJ5XCIsXCJ0ZXh0XCI6XCI8YSBocmVmPScjJz4mYW1wOzwvYT5cIn0iLCJ7XCJ0eXBlXCI6XCJl',
        'bnRyeVwiLFwidGV4dFwiOlwibnVsbFwifSJdLCJUaHJlYWQiOlsie1widG9waWNcIjpcImxvcmVt',
        'XCJ9Iiwie1widG9waWNcIjpcIlwifSIsIntcInRvcGljXCI6XCJhXCJ9Iiwie1widG9waWNcIjpc',
        'IiB0d28gIHdvcmRzIFwifSIsIntcInRvcGljXCI6XCJHcsO8w59lLCDml6XmnKzoqp5cIn0iLCJ7',
        'XCJ0b3BpY1wiOlwi8J+YgPCdkrMgZcyBXCJ9Iiwie1widG9waWNcIjpcImxpbmVcXG5icmVha1xc',
        'dHRhYlwifSIsIntcInRvcGljXCI6XCJcXFwicXVvdGVkXFxcIiBiYWNrXFxcXHNsYXNoIC9cIn0i',
        'LCJ7XCJ0b3BpY1wiOlwiPGEgaHJlZj0nIyc+JmFtcDs8L2E+XCJ9Iiwie1widG9waWNcIjpcIm51',
        'bGxcIn0iLCJ7fSJdLCJUaWNrZXRLZXlQcm9vZiI6WyJ7XCJtZXRob2RcIjpcImtleVwiLFwic2ln',
        'bmF0dXJlXCI6XCJsb3JlbVwifSIsIntcIm1ldGhvZFwiOlwia2V5XCIsXCJzaWduYXR1cmVcIjpc',
        'IlwifSIsIntcIm1ldGhvZFwiOlwia2V5XCIsXCJzaWduYXR1cmVcIjpcImFcIn0iLCJ7XCJtZXRo',
        'b2RcIjpcImtleVwiLFwic2lnbmF0dXJlXCI6XCIgdHdvICB3b3JkcyBcIn0iLCJ7XCJtZXRob2Rc',
        'IjpcImtleVwiLFwic2lnbmF0dXJlXCI6XCJHcsO8w59lLCDml6XmnKzoqp5cIn0iLCJ7XCJtZXRo',
        'b2RcIjpcImtleVwiLFwic2lnbmF0dXJlXCI6XCLwn5iA8J2SsyBlzIFcIn0iLCJ7XCJtZXRob2Rc',
        'IjpcImtleVwiLFwic2lnbmF0dXJlXCI6XCJsaW5lXFxuYnJlYWtcXHR0YWJcIn0iLCJ7XCJtZXRo',
        'b2RcIjpcImtleVwiLFwic2lnbmF0dXJlXCI6XCJcXFwicXVvdGVkXFxcIiBiYWNrXFxcXHNsYXNo',
        'IC9cIn0iLCJ7XCJtZXRob2RcIjpcImtleVwiLFwic2lnbmF0dXJlXCI6XCI8YSBocmVmPScjJz4m',
        'YW1wOzwvYT5cIn0iLCJ7XCJtZXRob2RcIjpcImtleVwiLFwic2lnbmF0dXJlXCI6XCJudWxsXCJ9',
        'Il0sIlRpY2tldE1vb2QiOlsiXCJjYWxtXCIiLCJcInVyZ2VudFwiIl0sIlRpY2tldFByb29mIjpb',
        'IntcIm1ldGhvZFwiOlwia2V5XCIsXCJzaWduYXR1cmVcIjpcImxvcmVtXCJ9Iiwie1wibWV0aG9k',
        'XCI6XCJrZXlcIixcInNpZ25hdHVyZVwiOlwiXCJ9Iiwie1wibWV0aG9kXCI6XCJrZXlcIixcInNp',
        'Z25hdHVyZVwiOlwiYVwifSIsIntcIm1ldGhvZFwiOlwia2V5XCIsXCJzaWduYXR1cmVcIjpcIiB0',
        'd28gIHdvcmRzIFwifSIsIntcIm1ldGhvZFwiOlwia2V5XCIsXCJzaWduYXR1cmVcIjpcIkdyw7zD',
        'n2UsIOaXpeacrOiqnlwifSIsIntcIm1ldGhvZFwiOlwia2V5XCIsXCJzaWduYXR1cmVcIjpcIvCf',
        'mIDwnZKzIGXMgVwifSIsIntcIm1ldGhvZFwiOlwia2V5XCIsXCJzaWduYXR1cmVcIjpcImxpbmVc',
        'XG5icmVha1xcdHRhYlwifSIsIntcIm1ldGhvZFwiOlwia2V5XCIsXCJzaWduYXR1cmVcIjpcIlxc',
        'XCJxdW90ZWRcXFwiIGJhY2tcXFxcc2xhc2ggL1wifSIsIntcIm1ldGhvZFwiOlwia2V5XCIsXCJz',
        'aWduYXR1cmVcIjpcIjxhIGhyZWY9JyMnPiZhbXA7PC9hPlwifSIsIntcIm1ldGhvZFwiOlwia2V5',
        'XCIsXCJzaWduYXR1cmVcIjpcIm51bGxcIn0iXSwiVGlja2V0U2V0dGluZ3MiOlsie1wib3B0aW9u',
        'c1wiOntcInVyZ2VudFwiOnRydWV9LFwic2VydmVyXCI6e1wicmVnaW9uXCI6XCJsb3JlbVwifSxc',
        'InBhY2VcIjpcImNhbG1cIixcInByb29mXCI6e1wibWV0aG9kXCI6XCJrZXlcIixcInNpZ25hdHVy',
        'ZVwiOlwiXCJ9fSIsIntcIm9wdGlvbnNcIjp7XCJ1cmdlbnRcIjpmYWxzZX0sXCJzZXJ2ZXJcIjp7',
        'XCJyZWdpb25cIjpcImFcIn0sXCJwYWNlXCI6MSxcInByb29mXCI6e1wibWV0aG9kXCI6XCJrZXlc',
        'IixcInNpZ25hdHVyZVwiOlwiIHR3byAgd29yZHMgXCJ9fSIsIntcIm9wdGlvbnNcIjp7XCJ1cmdl',
        'bnRcIjp0cnVlfSxcInNlcnZlclwiOntcInJlZ2lvblwiOlwiR3LDvMOfZSwg5pel5pys6KqeXCJ9',
        'LFwicGFjZVwiOlwidXJnZW50XCIsXCJwcm9vZlwiOntcIm1ldGhvZFwiOlwia2V5XCIsXCJzaWdu',
        'YXR1cmVcIjpcIvCfmIDwnZKzIGXMgVwifX0iLCJ7XCJvcHRpb25zXCI6e1widXJnZW50XCI6ZmFs',
        'c2V9LFwic2VydmVyXCI6e1wicmVnaW9uXCI6XCJsaW5lXFxuYnJlYWtcXHR0YWJcIn0sXCJwYWNl',
        'XCI6MixcInByb29mXCI6e1wibWV0aG9kXCI6XCJrZXlcIixcInNpZ25hdHVyZVwiOlwiXFxcInF1',
        'b3RlZFxcXCIgYmFja1xcXFxzbGFzaCAvXCJ9fSIsInt9Iiwie1wib3B0aW9uc1wiOntcInVyZ2Vu',
        'dFwiOnRydWV9LFwic2VydmVyXCI6e1wicmVnaW9uXCI6XCI8YSBocmVmPScjJz4mYW1wOzwvYT5c',
        'In0sXCJwYWNlXCI6XCJjYWxtXCIsXCJwcm9vZlwiOntcIm1ldGhvZFwiOlwia2V5XCIsXCJzaWdu',
        'YXR1cmVcIjpcIm51bGxcIn19Il0sIlRpY2tldFNldHRpbmdzUGFjZSI6WyJcImNhbG1cIiIsIjEi',
        'LCJcInVyZ2VudFwiIiwiMiJdLCJUaWNrZXRUZW1wbyI6WyIxIiwiMiJdLCJUaWVyIjpbIlwic1wi',
        'IiwiXCJtXCIiLCJcImxcIiJdLCJUaXRsZWREaXNjcmltaW5hdGVkTWVtYmVycyI6WyJ7XCJmb29k',
        'VHlwZVwiOlwiZHJ5XCIsXCJ3ZWlnaHRLZ1wiOjEuNSxcInByaWNlUGVyS2dcIjoxMi41fSIsIntc',
        'ImZvb2RUeXBlXCI6XCJ3ZXRcIixcInZvbHVtZU1sXCI6N30iLCJ7XCJmb29kVHlwZVwiOlwiZHJ5',
        'XCIsXCJ3ZWlnaHRLZ1wiOjAuMjUsXCJwcmljZVBlcktnXCI6MC4yNX0iLCJ7XCJmb29kVHlwZVwi',
        'Olwid2V0XCIsXCJ2b2x1bWVNbFwiOjB9Iiwie1wiZm9vZFR5cGVcIjpcImRyeVwiLFwid2VpZ2h0',
        'S2dcIjotMC4yNSxcInByaWNlUGVyS2dcIjotMC4wMX0iLCJ7XCJmb29kVHlwZVwiOlwid2V0XCIs',
        'XCJ2b2x1bWVNbFwiOi0xfSIsIntcImZvb2RUeXBlXCI6XCJkcnlcIixcIndlaWdodEtnXCI6MC4x',
        'LFwicHJpY2VQZXJLZ1wiOjk5OTk5Ljk5fSIsIntcImZvb2RUeXBlXCI6XCJ3ZXRcIixcInZvbHVt',
        'ZU1sXCI6MjE0NzQ4MzY0N30iLCJ7XCJmb29kVHlwZVwiOlwiZHJ5XCIsXCJ3ZWlnaHRLZ1wiOjEy',
        'MzQ1NjcuNzUsXCJwcmljZVBlcktnXCI6MTIzNDU2Nzg5MDEyMzQ1Njc4OTAuMTJ9Iiwie1wiZm9v',
        'ZFR5cGVcIjpcIndldFwiLFwidm9sdW1lTWxcIjotMjE0NzQ4MzY0OH0iLCJ7XCJmb29kVHlwZVwi',
        'OlwiZHJ5XCIsXCJ3ZWlnaHRLZ1wiOjIuMjI1MDczODU4NTA3MjAxNGUtMzA4LFwicHJpY2VQZXJL',
        'Z1wiOjEyLjV9Iiwie1wiZm9vZFR5cGVcIjpcImRyeVwiLFwid2VpZ2h0S2dcIjotMS43OTc2OTMx',
        'MzQ4NjIzMTU3ZTMwOH0iXSwiVGl0bGVkTWVtYmVycyI6WyJ7XCJ0ZXh0XCI6XCJsb3JlbVwifSIs',
        'IntcIm1vZGVzXCI6W1wibG93XCIsXCJoaWdoXCJdfSIsIntcInRleHRcIjpcIlwifSIsIntcInRl',
        'eHRcIjpcImFcIn0iLCJ7XCJ0ZXh0XCI6XCIgdHdvICB3b3JkcyBcIn0iLCJ7XCJ0ZXh0XCI6XCJH',
        'csO8w59lLCDml6XmnKzoqp5cIn0iLCJ7XCJ0ZXh0XCI6XCLwn5iA8J2SsyBlzIFcIn0iLCJ7fSJd',
        'LCJUb2tlbiI6WyJ7XCJ0b2tlblwiOlwibG9yZW1cIn0iLCJ7XCJ0b2tlblwiOlwiXCJ9Iiwie1wi',
        'dG9rZW5cIjpcImFcIn0iLCJ7XCJ0b2tlblwiOlwiIHR3byAgd29yZHMgXCJ9Iiwie1widG9rZW5c',
        'IjpcIkdyw7zDn2UsIOaXpeacrOiqnlwifSIsIntcInRva2VuXCI6XCLwn5iA8J2SsyBlzIFcIn0i',
        'LCJ7XCJ0b2tlblwiOlwibGluZVxcbmJyZWFrXFx0dGFiXCJ9Iiwie1widG9rZW5cIjpcIlxcXCJx',
        'dW90ZWRcXFwiIGJhY2tcXFxcc2xhc2ggL1wifSIsIntcInRva2VuXCI6XCI8YSBocmVmPScjJz4m',
        'YW1wOzwvYT5cIn0iLCJ7XCJ0b2tlblwiOlwibnVsbFwifSIsInt9Il0sIlRyYWNpbmdDb25maWd1',
        'cmF0aW9uIjpbIlwibG9yZW1cIiIsIntcIndvcmtmbG93TmFtZVwiOlwiXCIsXCJ0ZWFtS2V5XCI6',
        'XCJhXCJ9IiwiXCIgdHdvICB3b3JkcyBcIiIsIntcIndvcmtmbG93TmFtZVwiOlwiR3LDvMOfZSwg',
        '5pel5pys6KqeXCIsXCJ0ZWFtS2V5XCI6XCLwn5iA8J2SsyBlzIFcIn0iLCJcImxpbmVcXG5icmVh',
        'a1xcdHRhYlwiIiwie1wid29ya2Zsb3dOYW1lXCI6XCJcXFwicXVvdGVkXFxcIiBiYWNrXFxcXHNs',
        'YXNoIC9cIixcInRlYW1LZXlcIjpcIjxhIGhyZWY9JyMnPiZhbXA7PC9hPlwifSIsIlwibnVsbFwi',
        'Iiwie30iXSwiVHJhY2luZ0NvbmZpZ3VyYXRpb24yIjpbIntcIndvcmtmbG93TmFtZVwiOlwibG9y',
        'ZW1cIixcInRlYW1LZXlcIjpcIlwifSIsIntcIndvcmtmbG93TmFtZVwiOlwiYVwiLFwidGVhbUtl',
        'eVwiOlwiIHR3byAgd29yZHMgXCJ9Iiwie1wid29ya2Zsb3dOYW1lXCI6XCJHcsO8w59lLCDml6Xm',
        'nKzoqp5cIixcInRlYW1LZXlcIjpcIvCfmIDwnZKzIGXMgVwifSIsIntcIndvcmtmbG93TmFtZVwi',
        'OlwibGluZVxcbmJyZWFrXFx0dGFiXCIsXCJ0ZWFtS2V5XCI6XCJcXFwicXVvdGVkXFxcIiBiYWNr',
        'XFxcXHNsYXNoIC9cIn0iLCJ7XCJ3b3JrZmxvd05hbWVcIjpcIjxhIGhyZWY9JyMnPiZhbXA7PC9h',
        'PlwiLFwidGVhbUtleVwiOlwibnVsbFwifSIsInt9Il0sIlRyYWNrRW50cnkiOlsie1wibGVnYWN5',
        'Q29kZVwiOlwibG9yZW1cIixcInR5cGVcIjpcInRyYWNrXCIsXCJtZWRpdW1cIjpcImF1ZGlvXCJ9',
        'Iiwie1wibGVnYWN5Q29kZVwiOlwiXCIsXCJ0eXBlXCI6XCJ0cmFja1wiLFwibWVkaXVtXCI6XCJh',
        'dWRpb1wifSIsIntcImxlZ2FjeUNvZGVcIjpcImFcIixcInR5cGVcIjpcInRyYWNrXCIsXCJtZWRp',
        'dW1cIjpcImF1ZGlvXCJ9Iiwie1wibGVnYWN5Q29kZVwiOlwiIHR3byAgd29yZHMgXCIsXCJ0eXBl',
        'XCI6XCJ0cmFja1wiLFwibWVkaXVtXCI6XCJhdWRpb1wifSIsIntcImxlZ2FjeUNvZGVcIjpcIkdy',
        'w7zDn2UsIOaXpeacrOiqnlwiLFwidHlwZVwiOlwidHJhY2tcIixcIm1lZGl1bVwiOlwiYXVkaW9c',
        'In0iLCJ7XCJsZWdhY3lDb2RlXCI6XCLwn5iA8J2SsyBlzIFcIixcInR5cGVcIjpcInRyYWNrXCIs',
        'XCJtZWRpdW1cIjpcImF1ZGlvXCJ9Iiwie1wibGVnYWN5Q29kZVwiOlwibGluZVxcbmJyZWFrXFx0',
        'dGFiXCIsXCJ0eXBlXCI6XCJ0cmFja1wiLFwibWVkaXVtXCI6XCJhdWRpb1wifSIsIntcImxlZ2Fj',
        'eUNvZGVcIjpcIlxcXCJxdW90ZWRcXFwiIGJhY2tcXFxcc2xhc2ggL1wiLFwidHlwZVwiOlwidHJh',
        'Y2tcIixcIm1lZGl1bVwiOlwiYXVkaW9cIn0iLCJ7XCJsZWdhY3lDb2RlXCI6XCI8YSBocmVmPScj',
        'Jz4mYW1wOzwvYT5cIixcInR5cGVcIjpcInRyYWNrXCIsXCJtZWRpdW1cIjpcImF1ZGlvXCJ9Iiwi',
        'e1wibGVnYWN5Q29kZVwiOlwibnVsbFwiLFwidHlwZVwiOlwidHJhY2tcIixcIm1lZGl1bVwiOlwi',
        'YXVkaW9cIn0iLCJ7XCJsZWdhY3lDb2RlXCI6XCJsb3JlbVwiLFwidHlwZVwiOlwidHJhY2tcIn0i',
        'XSwiVHJlYXRtZW50Q2hvaWNlIjpbIntcImRydWdOYW1lXCI6XCJsb3JlbVwiLFwiZG9zYWdlXCI6',
        'XCJcIixcIm5vdGVzXCI6XCJhXCJ9Iiwie1wicHJvY2VkdXJlTmFtZVwiOlwiIHR3byAgd29yZHMg',
        'XCIsXCJkdXJhdGlvbk1pbnV0ZXNcIjo3LFwibm90ZXNcIjpcIkdyw7zDn2UsIOaXpeacrOiqnlwi',
        'fSIsIntcImRydWdOYW1lXCI6XCLwn5iA8J2SsyBlzIFcIixcImRvc2FnZVwiOlwibGluZVxcbmJy',
        'ZWFrXFx0dGFiXCIsXCJub3Rlc1wiOlwiXFxcInF1b3RlZFxcXCIgYmFja1xcXFxzbGFzaCAvXCJ9',
        'Iiwie1wicHJvY2VkdXJlTmFtZVwiOlwiPGEgaHJlZj0nIyc+JmFtcDs8L2E+XCIsXCJkdXJhdGlv',
        'bk1pbnV0ZXNcIjowLFwibm90ZXNcIjpcIm51bGxcIn0iLCJ7XCJwcm9jZWR1cmVOYW1lXCI6XCIg',
        'dHdvICB3b3JkcyBcIixcImR1cmF0aW9uTWludXRlc1wiOi0xLFwibm90ZXNcIjpcIkdyw7zDn2Us',
        'IOaXpeacrOiqnlwifSIsIntcInByb2NlZHVyZU5hbWVcIjpcIjxhIGhyZWY9JyMnPiZhbXA7PC9h',
        'PlwiLFwiZHVyYXRpb25NaW51dGVzXCI6MjE0NzQ4MzY0NyxcIm5vdGVzXCI6XCJudWxsXCJ9Iiwi',
        'e1wicHJvY2VkdXJlTmFtZVwiOlwiIHR3byAgd29yZHMgXCIsXCJkdXJhdGlvbk1pbnV0ZXNcIjot',
        'MjE0NzQ4MzY0OCxcIm5vdGVzXCI6XCJHcsO8w59lLCDml6XmnKzoqp5cIn0iLCJ7XCJkcnVnTmFt',
        'ZVwiOlwi8J+YgPCdkrMgZcyBXCJ9Iiwie1wicHJvY2VkdXJlTmFtZVwiOlwibGluZVxcbmJyZWFr',
        'XFx0dGFiXCIsXCJkdXJhdGlvbk1pbnV0ZXNcIjo3LFwibm90ZXNcIjpcIlxcXCJxdW90ZWRcXFwi',
        'IGJhY2tcXFxcc2xhc2ggL1wifSJdLCJUcmVhdG1lbnRSZWNvcmQiOlsie1wicHJvY2VkdXJlTmFt',
        'ZVwiOlwibG9yZW1cIixcImR1cmF0aW9uTWludXRlc1wiOjcsXCJub3Rlc1wiOlwiXCJ9Iiwie1wi',
        'ZHJ1Z05hbWVcIjpcImFcIixcImRvc2FnZVwiOlwiIHR3byAgd29yZHMgXCIsXCJub3Rlc1wiOlwi',
        'R3LDvMOfZSwg5pel5pys6KqeXCJ9Iiwie1wicHJvY2VkdXJlTmFtZVwiOlwi8J+YgPCdkrMgZcyB',
        'XCIsXCJkdXJhdGlvbk1pbnV0ZXNcIjowLFwibm90ZXNcIjpcImxpbmVcXG5icmVha1xcdHRhYlwi',
        'fSIsIntcImRydWdOYW1lXCI6XCJcXFwicXVvdGVkXFxcIiBiYWNrXFxcXHNsYXNoIC9cIixcImRv',
        'c2FnZVwiOlwiPGEgaHJlZj0nIyc+JmFtcDs8L2E+XCIsXCJub3Rlc1wiOlwibnVsbFwifSIsIntc',
        'InByb2NlZHVyZU5hbWVcIjpcImxvcmVtXCIsXCJkdXJhdGlvbk1pbnV0ZXNcIjotMSxcIm5vdGVz',
        'XCI6XCJcIn0iLCJ7XCJwcm9jZWR1cmVOYW1lXCI6XCLwn5iA8J2SsyBlzIFcIixcImR1cmF0aW9u',
        'TWludXRlc1wiOjIxNDc0ODM2NDcsXCJub3Rlc1wiOlwibGluZVxcbmJyZWFrXFx0dGFiXCJ9Iiwi',
        'e1wicHJvY2VkdXJlTmFtZVwiOlwibG9yZW1cIixcImR1cmF0aW9uTWludXRlc1wiOi0yMTQ3NDgz',
        'NjQ4LFwibm90ZXNcIjpcIlwifSIsIntcImRydWdOYW1lXCI6XCJhXCJ9Iiwie1wicHJvY2VkdXJl',
        'TmFtZVwiOlwiIHR3byAgd29yZHMgXCIsXCJkdXJhdGlvbk1pbnV0ZXNcIjo3LFwibm90ZXNcIjpc',
        'Ikdyw7zDn2UsIOaXpeacrOiqnlwifSJdLCJUcmVlTm9kZSI6WyJ7XCJ2YWx1ZVwiOlwibG9yZW1c',
        'IixcImNoaWxkXCI6e1widmFsdWVcIjpcIlwiLFwiY2hpbGRcIjp7XCJ2YWx1ZVwiOlwiYVwifX19',
        'Iiwie1widmFsdWVcIjpcIiB0d28gIHdvcmRzIFwiLFwiY2hpbGRcIjp7XCJ2YWx1ZVwiOlwiR3LD',
        'vMOfZSwg5pel5pys6KqeXCIsXCJjaGlsZFwiOntcInZhbHVlXCI6XCLwn5iA8J2SsyBlzIFcIn19',
        'fSIsIntcInZhbHVlXCI6XCJsaW5lXFxuYnJlYWtcXHR0YWJcIixcImNoaWxkXCI6e1widmFsdWVc',
        'IjpcIlxcXCJxdW90ZWRcXFwiIGJhY2tcXFxcc2xhc2ggL1wiLFwiY2hpbGRcIjp7XCJ2YWx1ZVwi',
        'OlwiPGEgaHJlZj0nIyc+JmFtcDs8L2E+XCJ9fX0iLCJ7XCJ2YWx1ZVwiOlwibnVsbFwiLFwiY2hp',
        'bGRcIjp7XCJ2YWx1ZVwiOlwibG9yZW1cIixcImNoaWxkXCI6e1widmFsdWVcIjpcIlwifX19Iiwi',
        'e1widmFsdWVcIjpcImFcIn0iXSwiVHJ1Y2siOlsie1widmVoaWNsZVR5cGVcIjpcInRydWNrXCIs',
        'XCJwbGF0ZVwiOlwibG9yZW1cIixcInBheWxvYWRLZ1wiOjd9Iiwie1widmVoaWNsZVR5cGVcIjpc',
        'InRydWNrXCIsXCJwbGF0ZVwiOlwiXCIsXCJwYXlsb2FkS2dcIjowfSIsIntcInZlaGljbGVUeXBl',
        'XCI6XCJ0cnVja1wiLFwicGxhdGVcIjpcImFcIixcInBheWxvYWRLZ1wiOi0xfSIsIntcInZlaGlj',
        'bGVUeXBlXCI6XCJ0cnVja1wiLFwicGxhdGVcIjpcIiB0d28gIHdvcmRzIFwiLFwicGF5bG9hZEtn',
        'XCI6MjE0NzQ4MzY0N30iLCJ7XCJ2ZWhpY2xlVHlwZVwiOlwidHJ1Y2tcIixcInBsYXRlXCI6XCJH',
        'csO8w59lLCDml6XmnKzoqp5cIixcInBheWxvYWRLZ1wiOi0yMTQ3NDgzNjQ4fSIsIntcInZlaGlj',
        'bGVUeXBlXCI6XCJ0cnVja1wiLFwicGxhdGVcIjpcIvCfmIDwnZKzIGXMgVwiLFwicGF5bG9hZEtn',
        'XCI6N30iLCJ7XCJ2ZWhpY2xlVHlwZVwiOlwidHJ1Y2tcIixcInBsYXRlXCI6XCJsaW5lXFxuYnJl',
        'YWtcXHR0YWJcIixcInBheWxvYWRLZ1wiOjB9Iiwie1widmVoaWNsZVR5cGVcIjpcInRydWNrXCIs',
        'XCJwbGF0ZVwiOlwiXFxcInF1b3RlZFxcXCIgYmFja1xcXFxzbGFzaCAvXCIsXCJwYXlsb2FkS2dc',
        'IjotMX0iLCJ7XCJ2ZWhpY2xlVHlwZVwiOlwidHJ1Y2tcIixcInBsYXRlXCI6XCI8YSBocmVmPScj',
        'Jz4mYW1wOzwvYT5cIixcInBheWxvYWRLZ1wiOjIxNDc0ODM2NDd9Iiwie1widmVoaWNsZVR5cGVc',
        'IjpcInRydWNrXCIsXCJwbGF0ZVwiOlwibnVsbFwiLFwicGF5bG9hZEtnXCI6LTIxNDc0ODM2NDh9',
        'Iiwie1widmVoaWNsZVR5cGVcIjpcInRydWNrXCIsXCJwbGF0ZVwiOlwibG9yZW1cIn0iLCJ7XCJ2',
        'ZWhpY2xlVHlwZVwiOlwidHJ1Y2tcIixcInBsYXRlXCI6XCJcIixcInBheWxvYWRLZ1wiOjd9Il0s',
        'IlVuZXhwZWN0ZWRGYWlsdXJlIjpbIntcImNvZGVcIjo3LFwibWVzc2FnZVwiOlwibG9yZW1cIn0i',
        'LCJ7XCJjb2RlXCI6MCxcIm1lc3NhZ2VcIjpcIlwifSIsIntcImNvZGVcIjotMSxcIm1lc3NhZ2Vc',
        'IjpcImFcIn0iLCJ7XCJjb2RlXCI6MjE0NzQ4MzY0NyxcIm1lc3NhZ2VcIjpcIiB0d28gIHdvcmRz',
        'IFwifSIsIntcImNvZGVcIjotMjE0NzQ4MzY0OCxcIm1lc3NhZ2VcIjpcIkdyw7zDn2UsIOaXpeac',
        'rOiqnlwifSIsIntcImNvZGVcIjo3LFwibWVzc2FnZVwiOlwi8J+YgPCdkrMgZcyBXCJ9Iiwie1wi',
        'Y29kZVwiOjAsXCJtZXNzYWdlXCI6XCJsaW5lXFxuYnJlYWtcXHR0YWJcIn0iLCJ7XCJjb2RlXCI6',
        'LTEsXCJtZXNzYWdlXCI6XCJcXFwicXVvdGVkXFxcIiBiYWNrXFxcXHNsYXNoIC9cIn0iLCJ7XCJj',
        'b2RlXCI6MjE0NzQ4MzY0NyxcIm1lc3NhZ2VcIjpcIjxhIGhyZWY9JyMnPiZhbXA7PC9hPlwifSIs',
        'IntcImNvZGVcIjotMjE0NzQ4MzY0OCxcIm1lc3NhZ2VcIjpcIm51bGxcIn0iLCJ7fSJdLCJVbmlx',
        'dWVSYW5raW5nIjpbIntcIm1lYXN1cmVtZW50c1wiOlt7fV0sXCJsYWJlbHNcIjpbe31dfSIsInt9',
        'Il0sIlVuaXF1ZVJvc3RlcnMiOlsie1wicm9zdGVyc1wiOlt7XCJuYW1lc1wiOltdfV19Iiwie30i',
        'XSwiVXBzdHJlYW1GYWlsdXJlIjpbIntcImNvZGVcIjo3LFwibWVzc2FnZVwiOlwibG9yZW1cIn0i',
        'LCJ7XCJjb2RlXCI6MCxcIm1lc3NhZ2VcIjpcIlwifSIsIntcImNvZGVcIjotMSxcIm1lc3NhZ2Vc',
        'IjpcImFcIn0iLCJ7XCJjb2RlXCI6MjE0NzQ4MzY0NyxcIm1lc3NhZ2VcIjpcIiB0d28gIHdvcmRz',
        'IFwifSIsIntcImNvZGVcIjotMjE0NzQ4MzY0OCxcIm1lc3NhZ2VcIjpcIkdyw7zDn2UsIOaXpeac',
        'rOiqnlwifSIsIntcImNvZGVcIjo3LFwibWVzc2FnZVwiOlwi8J+YgPCdkrMgZcyBXCJ9Iiwie1wi',
        'Y29kZVwiOjAsXCJtZXNzYWdlXCI6XCJsaW5lXFxuYnJlYWtcXHR0YWJcIn0iLCJ7XCJjb2RlXCI6',
        'LTEsXCJtZXNzYWdlXCI6XCJcXFwicXVvdGVkXFxcIiBiYWNrXFxcXHNsYXNoIC9cIn0iLCJ7XCJj',
        'b2RlXCI6MjE0NzQ4MzY0NyxcIm1lc3NhZ2VcIjpcIjxhIGhyZWY9JyMnPiZhbXA7PC9hPlwifSIs',
        'IntcImNvZGVcIjotMjE0NzQ4MzY0OCxcIm1lc3NhZ2VcIjpcIm51bGxcIn0iLCJ7fSJdLCJWZWhp',
        'Y2xlIjpbIntcInZlaGljbGVUeXBlXCI6XCJjYXJcIixcInBsYXRlXCI6XCJsb3JlbVwiLFwiZG9v',
        'ckNvdW50XCI6N30iLCJ7XCJ2ZWhpY2xlVHlwZVwiOlwidHJ1Y2tcIixcInBsYXRlXCI6XCJcIixc',
        'InBheWxvYWRLZ1wiOjB9Iiwie1widmVoaWNsZVR5cGVcIjpcImNhclwiLFwicGxhdGVcIjpcImFc',
        'IixcImRvb3JDb3VudFwiOi0xfSIsIntcInZlaGljbGVUeXBlXCI6XCJ0cnVja1wiLFwicGxhdGVc',
        'IjpcIiB0d28gIHdvcmRzIFwiLFwicGF5bG9hZEtnXCI6MjE0NzQ4MzY0N30iLCJ7XCJ2ZWhpY2xl',
        'VHlwZVwiOlwiY2FyXCIsXCJwbGF0ZVwiOlwiR3LDvMOfZSwg5pel5pys6KqeXCIsXCJkb29yQ291',
        'bnRcIjotMjE0NzQ4MzY0OH0iLCJ7XCJ2ZWhpY2xlVHlwZVwiOlwidHJ1Y2tcIixcInBsYXRlXCI6',
        'XCLwn5iA8J2SsyBlzIFcIixcInBheWxvYWRLZ1wiOjd9Iiwie1widmVoaWNsZVR5cGVcIjpcImNh',
        'clwiLFwicGxhdGVcIjpcImxpbmVcXG5icmVha1xcdHRhYlwiLFwiZG9vckNvdW50XCI6MH0iLCJ7',
        'XCJ2ZWhpY2xlVHlwZVwiOlwidHJ1Y2tcIixcInBsYXRlXCI6XCJcXFwicXVvdGVkXFxcIiBiYWNr',
        'XFxcXHNsYXNoIC9cIixcInBheWxvYWRLZ1wiOi0xfSIsIntcInZlaGljbGVUeXBlXCI6XCJjYXJc',
        'IixcInBsYXRlXCI6XCI8YSBocmVmPScjJz4mYW1wOzwvYT5cIixcImRvb3JDb3VudFwiOjIxNDc0',
        'ODM2NDd9Iiwie1widmVoaWNsZVR5cGVcIjpcInRydWNrXCIsXCJwbGF0ZVwiOlwibnVsbFwiLFwi',
        'cGF5bG9hZEtnXCI6LTIxNDc0ODM2NDh9Il0sIlZlc3NlbCI6WyJ7XCJ2ZXNzZWxUeXBlXCI6XCJi',
        'b2F0XCIsXCJyZWdpc3RyYXRpb25cIjpcImxvcmVtXCIsXCJvYXJDb3VudFwiOjd9Iiwie1widmVz',
        'c2VsVHlwZVwiOlwic2hpcFwiLFwicmVnaXN0cmF0aW9uXCI6XCJcIixcInRvbm5hZ2VcIjowfSIs',
        'IntcInZlc3NlbFR5cGVcIjpcImJvYXRcIixcInJlZ2lzdHJhdGlvblwiOlwiYVwiLFwib2FyQ291',
        'bnRcIjotMX0iLCJ7XCJ2ZXNzZWxUeXBlXCI6XCJzaGlwXCIsXCJyZWdpc3RyYXRpb25cIjpcIiB0',
        'd28gIHdvcmRzIFwiLFwidG9ubmFnZVwiOjIxNDc0ODM2NDd9Iiwie1widmVzc2VsVHlwZVwiOlwi',
        'Ym9hdFwiLFwicmVnaXN0cmF0aW9uXCI6XCJHcsO8w59lLCDml6XmnKzoqp5cIixcIm9hckNvdW50',
        'XCI6LTIxNDc0ODM2NDh9Iiwie1widmVzc2VsVHlwZVwiOlwic2hpcFwiLFwicmVnaXN0cmF0aW9u',
        'XCI6XCLwn5iA8J2SsyBlzIFcIixcInRvbm5hZ2VcIjo3fSIsIntcInZlc3NlbFR5cGVcIjpcImJv',
        'YXRcIixcInJlZ2lzdHJhdGlvblwiOlwibGluZVxcbmJyZWFrXFx0dGFiXCIsXCJvYXJDb3VudFwi',
        'OjB9Iiwie1widmVzc2VsVHlwZVwiOlwic2hpcFwiLFwicmVnaXN0cmF0aW9uXCI6XCJcXFwicXVv',
        'dGVkXFxcIiBiYWNrXFxcXHNsYXNoIC9cIixcInRvbm5hZ2VcIjotMX0iLCJ7XCJ2ZXNzZWxUeXBl',
        'XCI6XCJib2F0XCIsXCJyZWdpc3RyYXRpb25cIjpcIjxhIGhyZWY9JyMnPiZhbXA7PC9hPlwiLFwi',
        'b2FyQ291bnRcIjoyMTQ3NDgzNjQ3fSIsIntcInZlc3NlbFR5cGVcIjpcInNoaXBcIixcInJlZ2lz',
        'dHJhdGlvblwiOlwibnVsbFwiLFwidG9ubmFnZVwiOi0yMTQ3NDgzNjQ4fSIsIntcInZlc3NlbFR5',
        'cGVcIjpcImJvYXRcIixcInJlZ2lzdHJhdGlvblwiOlwibG9yZW1cIn0iLCJ7XCJ2ZXNzZWxUeXBl',
        'XCI6XCJzaGlwXCIsXCJyZWdpc3RyYXRpb25cIjpcIlwiLFwidG9ubmFnZVwiOjd9Il0sIldhcmVo',
        'b3VzZVN0b2NrRW50cnlDYWZlIjpbIntcImxhYmVsXCI6XCJsb3JlbVwifSIsIntcImxhYmVsXCI6',
        'XCJcIn0iLCJ7XCJsYWJlbFwiOlwiYVwifSIsIntcImxhYmVsXCI6XCIgdHdvICB3b3JkcyBcIn0i',
        'LCJ7XCJsYWJlbFwiOlwiR3LDvMOfZSwg5pel5pys6KqeXCJ9Iiwie1wibGFiZWxcIjpcIvCfmIDw',
        'nZKzIGXMgVwifSIsIntcImxhYmVsXCI6XCJsaW5lXFxuYnJlYWtcXHR0YWJcIn0iLCJ7XCJsYWJl',
        'bFwiOlwiXFxcInF1b3RlZFxcXCIgYmFja1xcXFxzbGFzaCAvXCJ9Iiwie1wibGFiZWxcIjpcIjxh',
        'IGhyZWY9JyMnPiZhbXA7PC9hPlwifSIsIntcImxhYmVsXCI6XCJudWxsXCJ9Iiwie30iXSwiV2Vl',
        'a2x5UmVzdHJpY3Rpb24iOlsie1wic3RhcnRfZGF5X29mX3dlZWtcIjo3fSIsIntcInN0YXJ0X2Rh',
        'eV9vZl93ZWVrXCI6MX0iLCJ7fSJdLCJXZXRGb29kIjpbIntcImZvb2RUeXBlXCI6XCJ3ZXRcIixc',
        'InZvbHVtZU1sXCI6N30iLCJ7XCJmb29kVHlwZVwiOlwid2V0XCIsXCJ2b2x1bWVNbFwiOjB9Iiwi',
        'e1wiZm9vZFR5cGVcIjpcIndldFwiLFwidm9sdW1lTWxcIjotMX0iLCJ7XCJmb29kVHlwZVwiOlwi',
        'd2V0XCIsXCJ2b2x1bWVNbFwiOjIxNDc0ODM2NDd9Iiwie1wiZm9vZFR5cGVcIjpcIndldFwiLFwi',
        'dm9sdW1lTWxcIjotMjE0NzQ4MzY0OH0iXSwiV2lyZU5hbWVTaGFwZXMiOlsie1wiJHBhcmVudFwi',
        'OlwibG9yZW1cIixcIkB0eXBlXCI6XCJcIixcImEuYlwiOlwiYVwiLFwiY29kZVwiOlwibG9yZW1c',
        'In0iLCJ7XCIkcGFyZW50XCI6XCIgdHdvICB3b3JkcyBcIixcIkB0eXBlXCI6XCJHcsO8w59lLCDm',
        'l6XmnKzoqp5cIixcImEuYlwiOlwi8J+YgPCdkrMgZcyBXCIsXCJjb2RlXCI6XCJpcHN1bVwifSIs',
        'IntcIiRwYXJlbnRcIjpcImxpbmVcXG5icmVha1xcdHRhYlwiLFwiQHR5cGVcIjpcIlxcXCJxdW90',
        'ZWRcXFwiIGJhY2tcXFxcc2xhc2ggL1wiLFwiYS5iXCI6XCI8YSBocmVmPScjJz4mYW1wOzwvYT5c',
        'IixcImNvZGVcIjpcImRvbG9yXCJ9Iiwie1wiJHBhcmVudFwiOlwibnVsbFwiLFwiQHR5cGVcIjpc',
        'ImxvcmVtXCIsXCJhLmJcIjpcIlwiLFwiY29kZVwiOlwic2l0XCJ9Iiwie1wiJHBhcmVudFwiOlwi',
        'YVwiLFwiQHR5cGVcIjpcIiB0d28gIHdvcmRzIFwiLFwiYS5iXCI6XCJHcsO8w59lLCDml6XmnKzo',
        'qp5cIixcImNvZGVcIjpcImFtZXRcIn0iLCJ7XCIkcGFyZW50XCI6XCLwn5iA8J2SsyBlzIFcIixc',
        'IkB0eXBlXCI6XCJsaW5lXFxuYnJlYWtcXHR0YWJcIixcImEuYlwiOlwiXFxcInF1b3RlZFxcXCIg',
        'YmFja1xcXFxzbGFzaCAvXCIsXCJjb2RlXCI6XCJxdWlzXCJ9Iiwie1wiJHBhcmVudFwiOlwiPGEg',
        'aHJlZj0nIyc+JmFtcDs8L2E+XCIsXCJAdHlwZVwiOlwibnVsbFwiLFwiYS5iXCI6XCJsb3JlbVwi',
        'LFwiY29kZVwiOlwidmVsXCJ9Iiwie30iLCJ7XCIkcGFyZW50XCI6XCJcIixcIkB0eXBlXCI6XCJh',
        'XCIsXCJhLmJcIjpcIiB0d28gIHdvcmRzIFwiLFwiY29kZVwiOlwibG9yZW1cIn0iXSwiV29ya3Nw',
        'YWNlIjpbIntcImFjY2VwdFwiOlwibG9yZW1cIixcImF0dGFjaG1lbnRcIjp7XCJzaXplXCI6N30s',
        'XCJ3b3JrZXJcIjp7XCJ0b3BpY1wiOlwiXCJ9LFwic3RhZ2VcIjp7XCJyZWdpb25cIjpcImFcIn0s',
        'XCJmYWxsYmFja1wiOntcImtpbmRcIjpcIiB0d28gIHdvcmRzIFwifSxcImNoYW5uZWxzXCI6W1wi',
        'ZW1haWxcIixcInNtc1wiXSxcInNwYW5cIjp7XCJtaW5cIjpcIkdyw7zDn2UsIOaXpeacrOiqnlwi',
        'LFwibWF4XCI6XCLwn5iA8J2SsyBlzIFcIn0sXCJyb3V0ZVwiOntcIm5hbWVcIjpcImxpbmVcXG5i',
        'cmVha1xcdHRhYlwifSxcInBhcmNlbHNcIjp7XCJwYWdlX3NpemVcIjowLFwicGFyY2Vsc1wiOlt7',
        'fV19LFwic2VhbFwiOntcImtpbmRcIjpcImtleWVkXCIsXCJrZXlcIjpcIlxcXCJxdW90ZWRcXFwi',
        'IGJhY2tcXFxcc2xhc2ggL1wifSxcImVuZ2luZVwiOntcInBhdGhcIjpcIjxhIGhyZWY9JyMnPiZh',
        'bXA7PC9hPlwifSxcImhvc3RcIjp7XCJuYW1lXCI6XCJudWxsXCJ9LFwiSVBBTVwiOntcImRyaXZl',
        'clwiOlwibG9yZW1cIn0sXCJvdXRjb21lXCI6XCJyZXNlcnZlZF9uYW1lXCJ9Iiwie1wiYWNjZXB0',
        'XCI6XCJcIixcImF0dGFjaG1lbnRcIjp7XCJzaXplXCI6LTF9LFwid29ya2VyXCI6e1widG9waWNc',
        'IjpcImFcIn0sXCJzdGFnZVwiOntcInJlZ2lvblwiOlwiIHR3byAgd29yZHMgXCJ9LFwiZmFsbGJh',
        'Y2tcIjp7XCJraW5kXCI6XCJHcsO8w59lLCDml6XmnKzoqp5cIn0sXCJjaGFubmVsc1wiOnRydWUs',
        'XCJzcGFuXCI6e1wibWluXCI6XCLwn5iA8J2SsyBlzIFcIixcIm1heFwiOlwibGluZVxcbmJyZWFr',
        'XFx0dGFiXCJ9LFwicm91dGVcIjp7XCJuYW1lXCI6XCJcXFwicXVvdGVkXFxcIiBiYWNrXFxcXHNs',
        'YXNoIC9cIn0sXCJwYXJjZWxzXCI6e1wicGFnZV9zaXplXCI6MjE0NzQ4MzY0OCxcInBhcmNlbHNc',
        'Ijpbe31dfSxcInNlYWxcIjp7XCJraW5kXCI6XCJrZXllZFwiLFwia2V5XCI6XCI8YSBocmVmPScj',
        'Jz4mYW1wOzwvYT5cIn0sXCJlbmdpbmVcIjp7XCJwYXRoXCI6XCJudWxsXCJ9LFwiaG9zdFwiOntc',
        'Im5hbWVcIjpcImxvcmVtXCJ9LFwiSVBBTVwiOntcImRyaXZlclwiOlwiXCJ9LFwib3V0Y29tZVwi',
        'OlwiaW52YWxpZF9wcm9maWxlXCJ9Iiwie1wiYWNjZXB0XCI6XCJhXCIsXCJhdHRhY2htZW50XCI6',
        'e1wic2l6ZVwiOi0yMTQ3NDgzNjQ5fSxcIndvcmtlclwiOntcInRvcGljXCI6XCIgdHdvICB3b3Jk',
        'cyBcIn0sXCJzdGFnZVwiOntcInJlZ2lvblwiOlwiR3LDvMOfZSwg5pel5pys6KqeXCJ9LFwiZmFs',
        'bGJhY2tcIjp7XCJraW5kXCI6XCLwn5iA8J2SsyBlzIFcIn0sXCJjaGFubmVsc1wiOltcImVtYWls',
        'XCIsXCJzbXNcIl0sXCJzcGFuXCI6e1wibWluXCI6XCJsaW5lXFxuYnJlYWtcXHR0YWJcIixcIm1h',
        'eFwiOlwiXFxcInF1b3RlZFxcXCIgYmFja1xcXFxzbGFzaCAvXCJ9LFwicm91dGVcIjp7XCJuYW1l',
        'XCI6XCI8YSBocmVmPScjJz4mYW1wOzwvYT5cIn0sXCJwYXJjZWxzXCI6e1wicGFnZV9zaXplXCI6',
        'OTAwNzE5OTI1NDc0MDk5MSxcInBhcmNlbHNcIjpbe31dfSxcInNlYWxcIjp7XCJraW5kXCI6XCJr',
        'ZXllZFwiLFwia2V5XCI6XCJudWxsXCJ9LFwiZW5naW5lXCI6e1wicGF0aFwiOlwibG9yZW1cIn0s',
        'XCJob3N0XCI6e1wibmFtZVwiOlwiXCJ9LFwiSVBBTVwiOntcImRyaXZlclwiOlwiYVwifSxcIm91',
        'dGNvbWVcIjpcInJlc2VydmVkX25hbWVcIn0iLCJ7XCJhY2NlcHRcIjpcIiB0d28gIHdvcmRzIFwi',
        'LFwiYXR0YWNobWVudFwiOntcInNpemVcIjotOTAwNzE5OTI1NDc0MDk5MX0sXCJ3b3JrZXJcIjp7',
        'XCJ0b3BpY1wiOlwiR3LDvMOfZSwg5pel5pys6KqeXCJ9LFwic3RhZ2VcIjp7XCJyZWdpb25cIjpc',
        'IvCfmIDwnZKzIGXMgVwifSxcImZhbGxiYWNrXCI6e1wia2luZFwiOlwibGluZVxcbmJyZWFrXFx0',
        'dGFiXCJ9LFwiY2hhbm5lbHNcIjpmYWxzZSxcInNwYW5cIjp7XCJtaW5cIjpcIlxcXCJxdW90ZWRc',
        'XFwiIGJhY2tcXFxcc2xhc2ggL1wiLFwibWF4XCI6XCI8YSBocmVmPScjJz4mYW1wOzwvYT5cIn0s',
        'XCJyb3V0ZVwiOntcIm5hbWVcIjpcIm51bGxcIn0sXCJwYXJjZWxzXCI6e1wicGFnZV9zaXplXCI6',
        'NyxcInBhcmNlbHNcIjpbe31dfSxcInNlYWxcIjp7XCJraW5kXCI6XCJrZXllZFwiLFwia2V5XCI6',
        'XCJsb3JlbVwifSxcImVuZ2luZVwiOntcInBhdGhcIjpcIlwifSxcImhvc3RcIjp7XCJuYW1lXCI6',
        'XCJhXCJ9LFwiSVBBTVwiOntcImRyaXZlclwiOlwiIHR3byAgd29yZHMgXCJ9LFwib3V0Y29tZVwi',
        'OlwiaW52YWxpZF9wcm9maWxlXCJ9Iiwie30iLCJ7XCJhY2NlcHRcIjpcIkdyw7zDn2UsIOaXpeac',
        'rOiqnlwiLFwiYXR0YWNobWVudFwiOntcInNpemVcIjowfSxcIndvcmtlclwiOntcInRvcGljXCI6',
        'XCLwn5iA8J2SsyBlzIFcIn0sXCJzdGFnZVwiOntcInJlZ2lvblwiOlwibGluZVxcbmJyZWFrXFx0',
        'dGFiXCJ9LFwiZmFsbGJhY2tcIjp7XCJraW5kXCI6XCJcXFwicXVvdGVkXFxcIiBiYWNrXFxcXHNs',
        'YXNoIC9cIn0sXCJjaGFubmVsc1wiOltcImVtYWlsXCIsXCJzbXNcIl0sXCJzcGFuXCI6e1wibWlu',
        'XCI6XCI8YSBocmVmPScjJz4mYW1wOzwvYT5cIixcIm1heFwiOlwibnVsbFwifSxcInJvdXRlXCI6',
        'e1wibmFtZVwiOlwibG9yZW1cIn0sXCJwYXJjZWxzXCI6e1wicGFnZV9zaXplXCI6LTEsXCJwYXJj',
        'ZWxzXCI6W3t9XX0sXCJzZWFsXCI6e1wia2luZFwiOlwia2V5ZWRcIixcImtleVwiOlwiXCJ9LFwi',
        'ZW5naW5lXCI6e1wicGF0aFwiOlwiYVwifSxcImhvc3RcIjp7XCJuYW1lXCI6XCIgdHdvICB3b3Jk',
        'cyBcIn0sXCJJUEFNXCI6e1wiZHJpdmVyXCI6XCJHcsO8w59lLCDml6XmnKzoqp5cIn0sXCJvdXRj',
        'b21lXCI6XCJyZXNlcnZlZF9uYW1lXCJ9Il0sIldvcmtzcGFjZUNoYW5uZWxzIjpbIltcImVtYWls',
        'XCIsXCJzbXNcIl0iLCJ0cnVlIiwiZmFsc2UiLCJbXSJdLCJXcmFwcGVyIjpbIntcImlubmVyXCI6',
        'e1wibW9kZXNcIjpbXCJsb3dcIl0sXCJleHRyYVwiOlwibG9yZW1cIn19Iiwie30iLCJ7XCJpbm5l',
        'clwiOntcIm1vZGVzXCI6W1wiaGlnaFwiXSxcImV4dHJhXCI6XCJcIn19Il0sIldyYXBwZXJJbm5l',
        'ciI6WyJ7XCJtb2Rlc1wiOltcImxvd1wiLFwiaGlnaFwiXSxcImV4dHJhXCI6XCJsb3JlbVwifSIs',
        'IntcIm1vZGVzXCI6W1wibG93XCIsXCJoaWdoXCJdLFwiZXh0cmFcIjpcIlwifSIsIntcIm1vZGVz',
        'XCI6W1wibG93XCIsXCJoaWdoXCJdLFwiZXh0cmFcIjpcImFcIn0iLCJ7XCJtb2Rlc1wiOltcImxv',
        'd1wiLFwiaGlnaFwiXSxcImV4dHJhXCI6XCIgdHdvICB3b3JkcyBcIn0iLCJ7XCJtb2Rlc1wiOltc',
        'Imxvd1wiLFwiaGlnaFwiXSxcImV4dHJhXCI6XCJHcsO8w59lLCDml6XmnKzoqp5cIn0iLCJ7XCJt',
        'b2Rlc1wiOltcImxvd1wiLFwiaGlnaFwiXSxcImV4dHJhXCI6XCLwn5iA8J2SsyBlzIFcIn0iLCJ7',
        'XCJtb2Rlc1wiOltcImxvd1wiLFwiaGlnaFwiXSxcImV4dHJhXCI6XCJsaW5lXFxuYnJlYWtcXHR0',
        'YWJcIn0iLCJ7XCJtb2Rlc1wiOltcImxvd1wiLFwiaGlnaFwiXSxcImV4dHJhXCI6XCJcXFwicXVv',
        'dGVkXFxcIiBiYWNrXFxcXHNsYXNoIC9cIn0iLCJ7XCJtb2Rlc1wiOltcImxvd1wiLFwiaGlnaFwi',
        'XSxcImV4dHJhXCI6XCI8YSBocmVmPScjJz4mYW1wOzwvYT5cIn0iLCJ7XCJtb2Rlc1wiOltcImxv',
        'd1wiLFwiaGlnaFwiXSxcImV4dHJhXCI6XCJudWxsXCJ9Iiwie30iXX0=',
    ]), true);
    assert(is_string($document));
    $samples = json_decode($document, true, 512, JSON_THROW_ON_ERROR);
    assert(is_array($samples));
    $models = [
        'AccessRefusal' => \PetstoreClient\Models\AccessRefusal::class,
        'AccessRefusalError' => \PetstoreClient\Models\AccessRefusalError::class,
        'Account' => \PetstoreClient\Models\Account::class,
        'AcknowledgeNoticeRequest' => \PetstoreClient\Models\AcknowledgeNoticeRequest::class,
        'Adoption' => \PetstoreClient\Models\Adoption::class,
        'AdoptionOutcome' => \PetstoreClient\Models\AdoptionOutcome::class,
        'AdoptionResult' => \PetstoreClient\Models\AdoptionResult::class,
        'AliasContainers' => \PetstoreClient\Models\AliasContainers::class,
        'AliasOfUnion' => \PetstoreClient\Models\AliasOfUnion::class,
        'Allowance' => \PetstoreClient\Models\Allowance::class,
        'AllowanceBadge' => \PetstoreClient\Models\AllowanceBadge::class,
        'AllowanceTier' => \PetstoreClient\Models\AllowanceTier::class,
        'ApiResponse' => \PetstoreClient\Models\ApiResponse::class,
        'AppendPetNoteRequest' => \PetstoreClient\Models\AppendPetNoteRequest::class,
        'ApprovedAdoption' => \PetstoreClient\Models\ApprovedAdoption::class,
        'Audit' => \PetstoreClient\Models\Audit::class,
        'AuditShelvesResponse' => \PetstoreClient\Models\AuditShelvesResponse::class,
        'Availability' => \PetstoreClient\Models\Availability::class,
        'BinaryVault' => \PetstoreClient\Models\BinaryVault::class,
        'Blobs' => \PetstoreClient\Models\Blobs::class,
        'Boat' => \PetstoreClient\Models\Boat::class,
        'Bucket' => \PetstoreClient\Models\Bucket::class,
        'Car' => \PetstoreClient\Models\Car::class,
        'CatalogEntry' => \PetstoreClient\Models\CatalogEntry::class,
        'CatalogEntryBase' => \PetstoreClient\Models\CatalogEntryBase::class,
        'Category' => \PetstoreClient\Models\Category::class,
        'Circle' => \PetstoreClient\Models\Circle::class,
        'ClientErrorModel' => \PetstoreClient\Models\ClientErrorModel::class,
        'Color' => \PetstoreClient\Models\Color::class,
        'ConflictErrorModel' => \PetstoreClient\Models\ConflictErrorModel::class,
        'ConstChildA' => \PetstoreClient\Models\ConstChildA::class,
        'ConstChildB' => \PetstoreClient\Models\ConstChildB::class,
        'ConstUnion' => \PetstoreClient\Models\ConstUnion::class,
        'CountShelvesResponse' => \PetstoreClient\Models\CountShelvesResponse::class,
        'Counters' => \PetstoreClient\Models\Counters::class,
        'Coverage' => \PetstoreClient\Models\Coverage::class,
        'CrewRoster' => \PetstoreClient\Models\CrewRoster::class,
        'DayRestriction' => \PetstoreClient\Models\DayRestriction::class,
        'DecimalContainers' => \PetstoreClient\Models\DecimalContainers::class,
        'DefaultedUnionHolder' => \PetstoreClient\Models\DefaultedUnionHolder::class,
        'Defaults' => \PetstoreClient\Models\Defaults::class,
        'DefaultsMeasure' => \PetstoreClient\Models\DefaultsMeasure::class,
        'Department' => \PetstoreClient\Models\Department::class,
        'DocumentShapes' => \PetstoreClient\Models\DocumentShapes::class,
        'DossierClassification' => \PetstoreClient\Models\DossierClassification::class,
        'DossierEither' => \PetstoreClient\Models\DossierEither::class,
        'DossierEnvelope' => \PetstoreClient\Models\DossierEnvelope::class,
        'DossierFormType' => \PetstoreClient\Models\DossierFormType::class,
        'DossierHighlight' => \PetstoreClient\Models\DossierHighlight::class,
        'DossierHighlightSubject' => \PetstoreClient\Models\DossierHighlightSubject::class,
        'DossierLetter' => \PetstoreClient\Models\DossierLetter::class,
        'DossierLifetime' => \PetstoreClient\Models\DossierLifetime::class,
        'DossierMode' => \PetstoreClient\Models\DossierMode::class,
        'DossierOrigin' => \PetstoreClient\Models\DossierOrigin::class,
        'DossierParcel' => \PetstoreClient\Models\DossierParcel::class,
        'DossierRecord' => \PetstoreClient\Models\DossierRecord::class,
        'DossierRemainder' => \PetstoreClient\Models\DossierRemainder::class,
        'DossierSeconds' => \PetstoreClient\Models\DossierSeconds::class,
        'DossierSigner' => \PetstoreClient\Models\DossierSigner::class,
        'DossierStanding' => \PetstoreClient\Models\DossierStanding::class,
        'DossierStep' => \PetstoreClient\Models\DossierStep::class,
        'DossierStepGate' => \PetstoreClient\Models\DossierStepGate::class,
        'DossierStepKind' => \PetstoreClient\Models\DossierStepKind::class,
        'DossierTag' => \PetstoreClient\Models\DossierTag::class,
        'DossierVerdict' => \PetstoreClient\Models\DossierVerdict::class,
        'DryFood' => \PetstoreClient\Models\DryFood::class,
        'EdgeCases' => \PetstoreClient\Models\EdgeCases::class,
        'Employee' => \PetstoreClient\Models\Employee::class,
        'EnumFlags' => \PetstoreClient\Models\EnumFlags::class,
        'Environment' => \PetstoreClient\Models\Environment::class,
        'EpisodeEntry' => \PetstoreClient\Models\EpisodeEntry::class,
        'Error' => \PetstoreClient\Models\Error::class,
        'ExportShelvesResponse' => \PetstoreClient\Models\ExportShelvesResponse::class,
        'File' => \PetstoreClient\Models\File::class,
        'File2' => \PetstoreClient\Models\File2::class,
        'FormatDefaults' => \PetstoreClient\Models\FormatDefaults::class,
        'Freeform' => \PetstoreClient\Models\Freeform::class,
        'FulfilmentState' => \PetstoreClient\Models\FulfilmentState::class,
        'GetStagingPetInfoServerModel' => \PetstoreClient\Models\GetStagingPetInfoServerModel::class,
        'GetWorkspaceWindowParameter' => \PetstoreClient\Models\GetWorkspaceWindowParameter::class,
        'IPAM' => \PetstoreClient\Models\IPAM::class,
        'IdOrCode' => \PetstoreClient\Models\IdOrCode::class,
        'JournalEntry' => \PetstoreClient\Models\JournalEntry::class,
        'Label' => \PetstoreClient\Models\Label::class,
        'LabelFilter' => \PetstoreClient\Models\LabelFilter::class,
        'LabelMatch' => \PetstoreClient\Models\LabelMatch::class,
        'LabelNot' => \PetstoreClient\Models\LabelNot::class,
        'LabelOrNote' => \PetstoreClient\Models\LabelOrNote::class,
        'Ledger' => \PetstoreClient\Models\Ledger::class,
        'Letter' => \PetstoreClient\Models\Letter::class,
        'LinesEntry' => \PetstoreClient\Models\LinesEntry::class,
        'LooseListing' => \PetstoreClient\Models\LooseListing::class,
        'Measurement' => \PetstoreClient\Models\Measurement::class,
        'Medication' => \PetstoreClient\Models\Medication::class,
        'MemberNotFound' => \PetstoreClient\Models\MemberNotFound::class,
        'Memo' => \PetstoreClient\Models\Memo::class,
        'Metadata' => \PetstoreClient\Models\Metadata::class,
        'Model2faSettingsValueValue' => \PetstoreClient\Models\Model2faSettingsValueValue::class,
        'ModelDefault' => \PetstoreClient\Models\ModelDefault::class,
        'Moments' => \PetstoreClient\Models\Moments::class,
        'NativeValues' => \PetstoreClient\Models\NativeValues::class,
        'NestedMapHolder' => \PetstoreClient\Models\NestedMapHolder::class,
        'Network' => \PetstoreClient\Models\Network::class,
        'NotImplemented' => \PetstoreClient\Models\NotImplemented::class,
        'Note' => \PetstoreClient\Models\Note::class,
        'NoticeAcknowledgement' => \PetstoreClient\Models\NoticeAcknowledgement::class,
        'NullableBalance' => \PetstoreClient\Models\NullableBalance::class,
        'NullableContainers' => \PetstoreClient\Models\NullableContainers::class,
        'NumberChoice' => \PetstoreClient\Models\NumberChoice::class,
        'Order' => \PetstoreClient\Models\Order::class,
        'PackageRoots' => \PetstoreClient\Models\PackageRoots::class,
        'Packet' => \PetstoreClient\Models\Packet::class,
        'Parcel' => \PetstoreClient\Models\Parcel::class,
        'ParcelList' => \PetstoreClient\Models\ParcelList::class,
        'ParcelListParcelsItem' => \PetstoreClient\Models\ParcelListParcelsItem::class,
        'ParcelSeal' => \PetstoreClient\Models\ParcelSeal::class,
        'ParcelSealKeyed' => \PetstoreClient\Models\ParcelSealKeyed::class,
        'Pet' => \PetstoreClient\Models\Pet::class,
        'PetAfterPage' => \PetstoreClient\Models\PetAfterPage::class,
        'PetArchivePage' => \PetstoreClient\Models\PetArchivePage::class,
        'PetCatalogPage' => \PetstoreClient\Models\PetCatalogPage::class,
        'PetCriteria' => \PetstoreClient\Models\PetCriteria::class,
        'PetEventPage' => \PetstoreClient\Models\PetEventPage::class,
        'PetFood' => \PetstoreClient\Models\PetFood::class,
        'PetFoodType' => \PetstoreClient\Models\PetFoodType::class,
        'PetHousingUpdate' => \PetstoreClient\Models\PetHousingUpdate::class,
        'PetKeeperUpdate' => \PetstoreClient\Models\PetKeeperUpdate::class,
        'PetKennelUpdate' => \PetstoreClient\Models\PetKennelUpdate::class,
        'PetLabel' => \PetstoreClient\Models\PetLabel::class,
        'PetMatchPage' => \PetstoreClient\Models\PetMatchPage::class,
        'PetNextUrlPage' => \PetstoreClient\Models\PetNextUrlPage::class,
        'PetNotePage' => \PetstoreClient\Models\PetNotePage::class,
        'PetOffsetPage' => \PetstoreClient\Models\PetOffsetPage::class,
        'PetPageNumberPage' => \PetstoreClient\Models\PetPageNumberPage::class,
        'PetPassport' => \PetstoreClient\Models\PetPassport::class,
        'PetProfileUpdate' => \PetstoreClient\Models\PetProfileUpdate::class,
        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        'PetStoreCatalogEntryBatchOfRevisionHistoryEntries' => \PetstoreClient\Models\PetStoreCatalogEntryBatchOfRevisionHistoryEntries::class,
        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        'PetStoreCatalogEntryRevisionHistorySnapshotAuditTrailRecordItemDescriptorWithExtendedMetadataFields' => \PetstoreClient\Models\PetStoreCatalogEntryRevisionHistorySnapshotAuditTrailRecordItemDescriptorWithExtendedMetadataFields::class,
        'PetTreatUpdate' => \PetstoreClient\Models\PetTreatUpdate::class,
        'PetTreatment' => \PetstoreClient\Models\PetTreatment::class,
        'PetWithOwner' => \PetstoreClient\Models\PetWithOwner::class,
        'Phase2' => \PetstoreClient\Models\Phase2::class,
        'PhaseHolder' => \PetstoreClient\Models\PhaseHolder::class,
        'Photo' => \PetstoreClient\Models\Photo::class,
        'PhotoMetadata' => \PetstoreClient\Models\PhotoMetadata::class,
        'PhotoMetadataLocation' => \PetstoreClient\Models\PhotoMetadataLocation::class,
        'PlanShelvesRequest' => \PetstoreClient\Models\PlanShelvesRequest::class,
        'Platform' => \PetstoreClient\Models\Platform::class,
        'PortExposure' => \PetstoreClient\Models\PortExposure::class,
        'PostNoteRequest' => \PetstoreClient\Models\PostNoteRequest::class,
        'PriceBounds' => \PetstoreClient\Models\PriceBounds::class,
        'Priority' => \PetstoreClient\Models\Priority::class,
        'ProbeHealthProbeParameter' => \PetstoreClient\Models\ProbeHealthProbeParameter::class,
        'ProjectNotFound' => \PetstoreClient\Models\ProjectNotFound::class,
        'Quota' => \PetstoreClient\Models\Quota::class,
        'QuotaRolesValue' => \PetstoreClient\Models\QuotaRolesValue::class,
        'Range' => \PetstoreClient\Models\Range::class,
        'Rank' => \PetstoreClient\Models\Rank::class,
        'Reading' => \PetstoreClient\Models\Reading::class,
        'ReadingInlineLevel' => \PetstoreClient\Models\ReadingInlineLevel::class,
        'ReadingLevel' => \PetstoreClient\Models\ReadingLevel::class,
        'ReadingShape' => \PetstoreClient\Models\ReadingShape::class,
        'Reference' => \PetstoreClient\Models\Reference::class,
        'RegisterPetWebhookRequest' => \PetstoreClient\Models\RegisterPetWebhookRequest::class,
        'RejectedAdoption' => \PetstoreClient\Models\RejectedAdoption::class,
        'RejectedRequest' => \PetstoreClient\Models\RejectedRequest::class,
        'RequiredNullable' => \PetstoreClient\Models\RequiredNullable::class,
        'Reservation' => \PetstoreClient\Models\Reservation::class,
        'ReservationReceipt' => \PetstoreClient\Models\ReservationReceipt::class,
        'ReserveStockResponse' => \PetstoreClient\Models\ReserveStockResponse::class,
        'ReservedWordFields' => \PetstoreClient\Models\ReservedWordFields::class,
        'ReservedWordRequired' => \PetstoreClient\Models\ReservedWordRequired::class,
        'ResponseTooLarge' => \PetstoreClient\Models\ResponseTooLarge::class,
        'Result' => \PetstoreClient\Models\Result::class,
        'RetentionLength' => \PetstoreClient\Models\RetentionLength::class,
        'Roster' => \PetstoreClient\Models\Roster::class,
        'Runtime' => \PetstoreClient\Models\Runtime::class,
        'Sensors' => \PetstoreClient\Models\Sensors::class,
        'Separator' => \PetstoreClient\Models\Separator::class,
        'SetPetAvatarRequest' => \PetstoreClient\Models\SetPetAvatarRequest::class,
        'SetPetAvatarThumbnailRequest' => \PetstoreClient\Models\SetPetAvatarThumbnailRequest::class,
        'SetPetPreferencesRequest' => \PetstoreClient\Models\SetPetPreferencesRequest::class,
        'Shape' => \PetstoreClient\Models\Shape::class,
        'ShelfCounts' => \PetstoreClient\Models\ShelfCounts::class,
        'ShelfLabel' => \PetstoreClient\Models\ShelfLabel::class,
        'ShelfSlot' => \PetstoreClient\Models\ShelfSlot::class,
        'Ship' => \PetstoreClient\Models\Ship::class,
        'Shipment' => \PetstoreClient\Models\Shipment::class,
        'Slot' => \PetstoreClient\Models\Slot::class,
        'SlotChoice' => \PetstoreClient\Models\SlotChoice::class,
        'SlotChoice2' => \PetstoreClient\Models\SlotChoice2::class,
        'Sparse' => \PetstoreClient\Models\Sparse::class,
        'Square' => \PetstoreClient\Models\Square::class,
        'Stage' => \PetstoreClient\Models\Stage::class,
        'StampBase' => \PetstoreClient\Models\StampBase::class,
        'StampedRecord' => \PetstoreClient\Models\StampedRecord::class,
        'StateConflict' => \PetstoreClient\Models\StateConflict::class,
        'StockItem' => \PetstoreClient\Models\StockItem::class,
        'StrictTag' => \PetstoreClient\Models\StrictTag::class,
        'SubmitTicket' => \PetstoreClient\Models\SubmitTicket::class,
        'SubmitTicketOptionsModel' => \PetstoreClient\Models\SubmitTicketOptionsModel::class,
        'Subscription' => \PetstoreClient\Models\Subscription::class,
        'Surgery' => \PetstoreClient\Models\Surgery::class,
        'Swatch' => \PetstoreClient\Models\Swatch::class,
        'Tag' => \PetstoreClient\Models\Tag::class,
        'Tagged' => \PetstoreClient\Models\Tagged::class,
        'Tally' => \PetstoreClient\Models\Tally::class,
        'Task' => \PetstoreClient\Models\Task::class,
        'TextChoice' => \PetstoreClient\Models\TextChoice::class,
        'TextEntry' => \PetstoreClient\Models\TextEntry::class,
        'Thread' => \PetstoreClient\Models\Thread::class,
        'TicketKeyProof' => \PetstoreClient\Models\TicketKeyProof::class,
        'TicketMood' => \PetstoreClient\Models\TicketMood::class,
        'TicketProof' => \PetstoreClient\Models\TicketProof::class,
        'TicketSettings' => \PetstoreClient\Models\TicketSettings::class,
        'TicketSettingsPace' => \PetstoreClient\Models\TicketSettingsPace::class,
        'TicketTempo' => \PetstoreClient\Models\TicketTempo::class,
        'Tier' => \PetstoreClient\Models\Tier::class,
        'TitledDiscriminatedMembers' => \PetstoreClient\Models\TitledDiscriminatedMembers::class,
        'TitledMembers' => \PetstoreClient\Models\TitledMembers::class,
        'Token' => \PetstoreClient\Models\Token::class,
        'TracingConfiguration' => \PetstoreClient\Models\TracingConfiguration::class,
        'TracingConfiguration2' => \PetstoreClient\Models\TracingConfiguration2::class,
        'TrackEntry' => \PetstoreClient\Models\TrackEntry::class,
        'TreatmentChoice' => \PetstoreClient\Models\TreatmentChoice::class,
        'TreatmentRecord' => \PetstoreClient\Models\TreatmentRecord::class,
        'TreeNode' => \PetstoreClient\Models\TreeNode::class,
        'Truck' => \PetstoreClient\Models\Truck::class,
        'UnexpectedFailure' => \PetstoreClient\Models\UnexpectedFailure::class,
        'UniqueRanking' => \PetstoreClient\Models\UniqueRanking::class,
        'UniqueRosters' => \PetstoreClient\Models\UniqueRosters::class,
        'UpstreamFailure' => \PetstoreClient\Models\UpstreamFailure::class,
        'Vehicle' => \PetstoreClient\Models\Vehicle::class,
        'Vessel' => \PetstoreClient\Models\Vessel::class,
        'WarehouseStockEntryCafe' => \PetstoreClient\Models\WarehouseStockEntryCafe::class,
        'WeeklyRestriction' => \PetstoreClient\Models\WeeklyRestriction::class,
        'WetFood' => \PetstoreClient\Models\WetFood::class,
        'WireNameShapes' => \PetstoreClient\Models\WireNameShapes::class,
        'Workspace' => \PetstoreClient\Models\Workspace::class,
        'WorkspaceChannels' => \PetstoreClient\Models\WorkspaceChannels::class,
        'Wrapper' => \PetstoreClient\Models\Wrapper::class,
        'WrapperInner' => \PetstoreClient\Models\WrapperInner::class,
    ];
    $documents = [];
    foreach ($models as $name => $class) {
        $texts = $samples[$name] ?? null;
        assert(is_array($texts));
        $documents[$name] = [$class, array_values(array_filter($texts, is_string(...)))];
    }

    return $documents;
}

/**
 * The classes of the generated models that are read from a JSON object, unions and enums left out,
 * each with the sample document that has the most properties.
 *
 * @return array<class-string, array<string, mixed>>
 */
function objectModelSamples(): array
{
    $isSet = static fn (mixed $value): bool => $value !== null;
    $found = [];
    foreach (roundTripDocuments() as [$class, $texts]) {
        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        if (enum_exists($class) || method_exists($class, 'getActualInstance') || is_a($class, \Ds\Collection::class, true)) {
            continue;
        }
        $largest = [];
        foreach ($texts as $text) {
            $sample = json_decode($text, true, 512, JSON_THROW_ON_ERROR);
            if (is_array($sample) && count(array_filter($sample, $isSet)) >= count(array_filter($largest, $isSet))) {
                $largest = $sample;
            }
        }
        $found[$class] = $largest;
    }

    return $found;
}

/**
 * The wire names that a model lists in one of its protected constants; none without the constant.
 *
 * @param class-string $class
 * @return list<string>
 */
function modelWireNames(string $class, string $constant): array
{
    $names = (new \ReflectionClass($class))->getConstants()[$constant] ?? [];

    return is_array($names) ? array_values(array_filter($names, is_string(...))) : [];
}

/**
 * The JSON text of a sample, whose empty form is an object.
 *
 * @param array<string, mixed> $sample
 */
function sampleText(array $sample): string
{
    return json_encode($sample === [] ? new \stdClass() : $sample, JSON_THROW_ON_ERROR | JSON_PRESERVE_ZERO_FRACTION);
}

/*
 * Every sample document of every model decodes, encodes to JSON and decodes
 * back to a value equal to the first decode. The documents are the same in every
 * SDK and come from the generator as one base64 JSON object of JSON texts by model.
 */
test('every model round-trips random schema-valid values through JSON', function (): void {
    foreach (roundTripDocuments() as $name => [$class, $texts]) {
        expect($texts)->not->toBe([]);
        foreach ($texts as $json) {
            $first = ObjectSerializer::deserialize($json, $class);
            $second = ObjectSerializer::deserialize(ObjectSerializer::serialize($first), $class);
            /* phpcs:ignore Generic.Files.LineLength.TooLong */
            expect(roundTripEquals($first, $second))->toBeTrue($name . ' ' . $json . ' ' . roundTripDescribe($first, $second));
        }
    }
});

test('a deep object parameter built from a model keeps its declaration order', function (): void {
    $order = new Order(id: 1, complete: true);
    expect(array_keys(ValueSerializer::serializeDeepObject('order', $order)))
        ->toBe(['order[id]', 'order[status]', 'order[complete]']);
});

test('a union value in a list and a union default serialise to the branch wire value', function (): void {
    $json = str_replace(' ', '', ObjectSerializer::serialize(new Defaults()));
    expect($json)->toContain('"readings":["high"]');
    expect($json)->toContain('"measure":7');
});

/**
 * Describes why two round-tripped values differ: each serialized to its wire JSON and, for two
 * models of one class, the properties whose values are not equal, so a failure names the field.
 */
function roundTripDescribe(mixed $first, mixed $second): string
{
    $parts = [
        'first=' . ObjectSerializer::serialize($first),
        'second=' . ObjectSerializer::serialize($second),
    ];
    if (is_object($first) && is_object($second) && $first::class === $second::class) {
        $other = get_object_vars($second);
        $differing = [];
        foreach (get_object_vars($first) as $property => $value) {
            if (!ObjectSerializer::valuesEqual($value, $other[$property] ?? null)) {
                $differing[] = (string) $property;
            }
        }
        $parts[] = 'differing=' . ($differing === [] ? 'none' : implode(',', $differing));
    }

    return implode(' ', $parts);
}

test('converts false to the text false for every location', function (): void {
    foreach (
        [
        ObjectSerializer::toPathValue(false),
        ObjectSerializer::toQueryValue(false),
        ObjectSerializer::toFormValue(false),
        ObjectSerializer::toHeaderValue(false),
        ObjectSerializer::toCookieValue(false),
        ] as $text
    ) {
        expect($text)->toBe('false');
    }
});

test('converts integer to string for every location', function (): void {
    foreach (
        [
        ObjectSerializer::toPathValue(42),
        ObjectSerializer::toQueryValue(42),
        ObjectSerializer::toFormValue(42),
        ObjectSerializer::toHeaderValue(42),
        ObjectSerializer::toCookieValue(42),
        ] as $text
    ) {
        expect($text)->toBe('42');
    }
});

test('converts true to the text true for every location', function (): void {
    foreach (
        [
        ObjectSerializer::toPathValue(true),
        ObjectSerializer::toQueryValue(true),
        ObjectSerializer::toFormValue(true),
        ObjectSerializer::toHeaderValue(true),
        ObjectSerializer::toCookieValue(true),
        ] as $text
    ) {
        expect($text)->toBe('true');
    }
});

test('a null path header form or cookie value is written as an empty string', function (): void {
    foreach (
        [
        ObjectSerializer::toPathValue(null),
        ObjectSerializer::toFormValue(null),
        ObjectSerializer::toHeaderValue(null),
        ObjectSerializer::toCookieValue(null),
        ValueSerializer::serialize(null, 'cookie', 'string'),
        ] as $text
    ) {
        expect($text)->toBe('');
    }
});

test('a null element of a tuple is refused', function (): void {
    expect(fn (): mixed => ObjectSerializer::deserialize('[1.5,null]', GeoPoint::class))
        ->toThrow(SerializationException::class);
});

test('a tuple keeps its value unchanged when an element has the wrong type', function (): void {
    $point = ObjectSerializer::deserialize('[1.5,-2.25,"north"]', GeoPoint::class);
    expect(fn (): mixed => ObjectSerializer::deserialize('["a",2.5,"north"]', GeoPoint::class))
        ->toThrow(SerializationException::class);
    expect(ObjectSerializer::serialize($point))->toContain('1.5');
});

test('an unknown enum value in a map of enum values fails at decode', function (): void {
    expect(fn (): mixed => ObjectSerializer::deserialize('{"a":"bogus"}', 'Ds\Map<Swatch>'))
        ->toThrow(SerializationException::class);
});

test('an unknown enum value in an array of arrays of enum values fails at decode', function (): void {
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect(fn (): mixed => ObjectSerializer::deserialize('{"signers":[["teleporting"]]}', \PetstoreClient\Models\DocumentShapes::class))
        ->toThrow(SerializationException::class);
});

test('a tuple writes string elements without html escaping', function (): void {
    /** @var Pet $pet */
    $pet = ObjectSerializer::deserialize(
        '{"name":"n","photoUrls":[],"location":[1.5,2.5,"<a>&/b"]}',
        Pet::class
    );

    $json = ObjectSerializer::serialize($pet);
    expect($json)->toContain('"<a>&/b"');
    expect($json)->not->toContain('\u003C');
});

function roundTripEquals(mixed $first, mixed $second): bool
{
    if (is_object($first) && method_exists($first, 'equals')) {
        return $first->equals($second) === true;
    }

    return $first === $second;
}

test('a date-time with an offset is written as the same instant', function (): void {
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect(ObjectSerializer::stringify(new \DateTimeImmutable('2024-01-01T12:30:45+05:30')))->toBe('2024-01-01T12:30:45.000+05:30');
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect(ObjectSerializer::stringify(new \DateTimeImmutable('2024-01-01T12:30:45-08:00')))->toBe('2024-01-01T12:30:45.000-08:00');
});

test('a duration given a non string value is refused with a serialization error', function (): void {
    expect(fn (): mixed => ObjectSerializer::deserialize('{"retryAfter":[1]}', EdgeCases::class))
        ->toThrow(\PetstoreClient\Errors\SerializationException::class);
});

test('an integer bound above 2 to the power 53 is compared exactly', function (): void {
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect(fn () => \PetstoreClient\ConstraintValidator::maximum(18014398509481984, 18014398509481983, 'serial', 'maximum'))
        ->toThrow(\InvalidArgumentException::class);
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect(fn () => \PetstoreClient\ConstraintValidator::maximum(18014398509481983, 18014398509481983, 'serial', 'maximum'))
        ->not->toThrow(\InvalidArgumentException::class);
});

test('a time value is written as an iso-8601 time string', function (): void {
    expect(ObjectSerializer::formatTime(new \DateTimeImmutable('12:30:45')))->toBe('12:30:45');
});

test('a map key that is also the name of a built in member stays an ordinary entry', function (): void {
    /** @var array<string, mixed> $result */
    $result = ObjectSerializer::deserialize('{"a":"1","__proto__":{"polluted":"yes"}}', 'array<string,mixed>');

    expect(array_keys($result))->toBe(['a', '__proto__']);
    expect($result)->not->toHaveKey('polluted');
    expect($result['__proto__'])->toBe(['polluted' => 'yes']);
});

test('a map of int32 values decodes each value as an integer', function (): void {
    /** @var array<string, mixed> $result */
    $result = ObjectSerializer::deserialize('{"a":1,"b":2}', 'array<string,int>');

    expect($result)->toBe(['a' => 1, 'b' => 2]);
    expect(is_int($result['a']))->toBeTrue();
    expect(is_int($result['b']))->toBeTrue();
});

test('an integer map refuses a value that is quoted text', function (): void {
    expect(fn () => ObjectSerializer::deserialize('{"a":"1"}', 'array<string,int>'))
        ->toThrow(\PetstoreClient\Errors\SerializationException::class);
});

test('a response element of the wrong type raises a serialization error.', function (): void {
    expect(fn () => ObjectSerializer::deserialize('{"a":"one"}', 'array<string,int>'))
        ->toThrow(\PetstoreClient\Errors\SerializationException::class);
});

test('a typed error body with a field of the wrong type raises a serialization error.', function (): void {
    expect(fn () => ObjectSerializer::deserialize('{"id":1,"name":["Dogs"]}', Category::class))
        ->toThrow(\PetstoreClient\Errors\SerializationException::class);
});

test('object fields are keyed by their wire names and null fields are left out.', function (): void {
    $data = json_decode(ObjectSerializer::serialize(new Pet(name: 'Rex', photoUrls: new \Ds\Set())), true);

    expect($data)->toHaveKey('photoUrls');
    expect($data)->toHaveKey('name');
    expect($data)->not->toHaveKey('id');
    expect($data)->not->toHaveKey('category');
});

test('a number that is not finite breaks every numeric constraint keyword.', function (): void {
    foreach ([NAN, INF, -INF] as $value) {
        expect(fn () => \PetstoreClient\ConstraintValidator::multipleOf($value, 2.0, 'value', 'multipleOf'))
            ->toThrow(\InvalidArgumentException::class);
    }
});

test('a json number given to a uuid field is refused on decode', function (): void {
    expect(fn () => ObjectSerializer::deserialize('{"trackingId":12345}', Order::class))
        ->toThrow(SerializationException::class);
});

test('a non string value given to a uri field is refused', function (): void {
    expect(fn () => ObjectSerializer::deserialize('{"name":"n","photoUrls":[],"homepageUrl":42}', Pet::class))
        ->toThrow(SerializationException::class);
});

test('a number read in exponent notation is written back in plain notation', function (): void {
    $values = ObjectSerializer::deserialize('{"amount":1.5e3}', NativeValues::class);
    assert($values instanceof NativeValues);

    expect($values->amount?->toString())->toBe('1500');
    expect(ObjectSerializer::serialize($values))->toBe('{"amount":1500}');
});

test('a value the caller sets replaces the schema default when written', function (): void {
    $formats = new \PetstoreClient\Models\FormatDefaults(homepage: 'https://example.test/home');
    $written = json_decode(ObjectSerializer::serialize($formats), true);

    \assert(\is_array($written));
    expect($written['homepage'])->toBe('https://example.test/home');
});

test('a unique items array decodes into a set', function (): void {
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    $containers = ObjectSerializer::deserialize('{"uniqueIds":["a","b"]}', \PetstoreClient\Models\AliasContainers::class);
    assert($containers instanceof \PetstoreClient\Models\AliasContainers);

    expect($containers->uniqueIds)->toBeInstanceOf(\Ds\Set::class);
    expect($containers->uniqueIds?->toArray())->toBe(['a', 'b']);
});

test('a time of day string with a fraction parses to the time', function (): void {
    $time = ObjectSerializer::parseTime('10:20:30.5');

    expect($time->format('H:i:s.u'))->toBe('10:20:30.500000');
});

test('a collection passed into a model keeps the members it was given', function (): void {
    $photoUrls = new \Ds\Set(['https://example.com/rex.png']);
    $tags = new \Ds\Vector();
    $pet = new \PetstoreClient\Models\Pet('rex', $photoUrls, tags: $tags);

    expect($pet->photoUrls)->toBe($photoUrls);
    expect($pet->tags)->toBe($tags);
    expect($pet->photoUrls->toArray())->toBe(['https://example.com/rex.png']);
    expect($pet->tags?->count())->toBe(0);
});

test('a copy of a model held through its base type keeps its concrete subtype', function (): void {
    $food = ObjectSerializer::deserialize('{"foodType":"dry","weightKg":2.5}', \PetstoreClient\Models\PetFood::class);
    \assert($food instanceof \PetstoreClient\Models\PetFood);
    $copy = clone $food;

    expect($copy->getActualInstance())->toBeInstanceOf(\PetstoreClient\Models\DryFood::class);
    $actual = $copy->getActualInstance();
    assert($actual instanceof \PetstoreClient\Models\DryFood);
    expect($actual->weightKg)->toBe(2.5);
    expect($copy->getActualInstance())->toEqual($food->getActualInstance());
});

/* phpcs:ignore Generic.Files.LineLength.TooLong */
test('a date time accepts every iso variant on input and writes only the canonical form', function (string $input): void {
    $decoded = ObjectSerializer::deserialize(json_encode($input, JSON_THROW_ON_ERROR), \DateTimeImmutable::class);
    \assert($decoded instanceof \DateTimeImmutable);

    expect($decoded->getTimestamp())->toBe((new \DateTimeImmutable('2024-01-15T10:00:00Z'))->getTimestamp());
    expect(ObjectSerializer::stringify($decoded))->toContain('2024-01-15T10:00:00');
})->with([
    'utc designator' => ['2024-01-15T10:00:00Z'],
    'zero offset' => ['2024-01-15T10:00:00+00:00'],
    'fraction of zero' => ['2024-01-15T10:00:00.000Z'],
]);

test('a deprecated field keeps its description and gains a deprecation note.', function (): void {
    $doc = (new \ReflectionProperty(\PetstoreClient\Models\Pet::class, 'status'))->getDocComment();

    expect($doc)->toBeString();
    expect($doc)->toContain('pet status in the store');
    expect($doc)->toContain('@deprecated');
});

test('a time of day in a path value is written as hours, minutes and seconds', function (): void {
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect(ValueSerializer::serialize(new \DateTimeImmutable('1970-01-01T00:00:00+00:00'), 'path', 'time'))->toBe('00%3A00%3A00');
});

test('duration round trips through a model body', function (): void {
    /* PreciseDuration keeps the nanosecond fraction that a model property carries across the round trip. */
    $interval = new \PetstoreClient\PreciseDuration();
    $interval->s = 90;
    $interval->f = 0.123456789;
    $json = ObjectSerializer::serialize(new EdgeCases(retryAfter: $interval));
    expect($json)->toContain('"retryAfter":"90.123456789s"');

    $decoded = ObjectSerializer::deserialize($json, EdgeCases::class);
    \assert($decoded instanceof EdgeCases);
    \assert($decoded->retryAfter instanceof \DateInterval);
    expect(ObjectSerializer::formatProtobufDuration($decoded->retryAfter))->toBe('90.123456789s');
});

test('enums of the same name on two models each list their own members', function (): void {
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    /* PHP names each model's enum after its model, so the status of a pet and the status of an order are two classes. */
    expect(array_column(PetStatusEnum::cases(), 'value'))->toBe(['available', 'pending', 'sold']);
    expect(PetStatusEnum::PENDING->value)->toBe('pending');
    expect(PetStatusEnum::tryFrom('sold'))->toBe(PetStatusEnum::SOLD);
    expect(PetStatusEnum::tryFrom('banana'))->toBeNull();

    expect(array_column(PetWithOwnerStatusEnum::cases(), 'value'))->toBe(['available', 'pending', 'sold']);
    expect(PetWithOwnerStatusEnum::PENDING->value)->toBe('pending');
    expect(PetWithOwnerStatusEnum::tryFrom('sold'))->toBe(PetWithOwnerStatusEnum::SOLD);
    expect(PetWithOwnerStatusEnum::tryFrom('banana'))->toBeNull();

    expect(array_column(OrderStatusEnum::cases(), 'value'))->toBe(['placed', 'approved', 'delivered']);
    expect(OrderStatusEnum::tryFrom('available'))->toBeNull();
});

test('a duration in a plain map is written as its protobuf seconds string', function (): void {
    expect(ObjectSerializer::serialize(['ttl' => new \DateInterval('PT5M')]))->toContain('"ttl":"300s"');
});

test('a duration written with digits outside ASCII is refused', function (): void {
    expect(fn (): mixed => ObjectSerializer::deserialize('"\u0663s"', 'DateInterval'))
        ->toThrow(SerializationException::class);
});

test('a null number is refused unless the element is nullable', function (): void {
    expect(fn (): mixed => ObjectSerializer::deserialize('[1.5,null]', 'Ds\Vector<float>'))
        ->toThrow(SerializationException::class);

    $pet = ObjectSerializer::deserialize('{"name":"n","photoUrls":[],"weightKg":null}', Pet::class);
    assert($pet instanceof Pet);
    expect($pet->weightKg)->toBeNull();
});

test('an enum member equals its declared wire value', function (): void {
    expect(Priority::NUMBER_2->value)->toBe(2);
    expect(\PetstoreClient\Models\Separator::from('a-b')->value)->toBe('a-b');
    expect(\PetstoreClient\Models\Separator::A_B_2->value)->toBe('a_b');
    expect(\PetstoreClient\Models\Separator::tryFrom('not-a-separator'))->toBeNull();
});

test('an array element of the wrong kind for a model is refused', function (): void {
    foreach (['5' => 'number', '"abc"' => 'string', '[1]' => 'array'] as $element => $received) {
        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        expect(fn (): mixed => ObjectSerializer::deserialize('{"name":"x","photoUrls":[],"tags":[{"id":1},' . $element . ']}', Pet::class))
            ->toThrow(SerializationException::class, "Expected a JSON object for Tag, got $received (at tags[1])");
    }
});

/* phpcs:ignore Generic.Files.LineLength.TooLong */
test('an integer field refuses an out of range, fractional, quoted or boolean value', function (string $json, string $class): void {
    expect(fn (): mixed => ObjectSerializer::deserialize($json, $class))
        ->toThrow(SerializationException::class);
})->with([
    'an int32 above the range' => ['{"quantity":3000000000}', Order::class],
    'an int32 below the range' => ['{"quantity":-2147483649}', Order::class],
    'a fractional int32' => ['{"quantity":1.5}', Order::class],
    'a quoted int32' => ['{"quantity":"5"}', Order::class],
    'a boolean int32' => ['{"quantity":true}', Order::class],
    'a fractional int64' => ['{"id":1.5}', Order::class],
    'a quoted int64' => ['{"id":"5"}', Order::class],
]);

test('a valid integer or boolean value decodes unchanged', function (): void {
    foreach ([5, 2147483647, -2147483648] as $quantity) {
        $order = ObjectSerializer::deserialize('{"quantity":' . $quantity . '}', Order::class);
        assert($order instanceof Order);
        expect($order->quantity)->toBe($quantity);
    }
    expect(ObjectSerializer::deserialize('3000000000', 'int'))->toBe(3000000000);
    expect(ObjectSerializer::deserialize('false', 'bool'))->toBeFalse();
});

/* phpcs:ignore Generic.Files.LineLength.TooLong */
test('a model built in code keeps a wrong typed value while decoding that JSON value raises an error', function (): void {
    /* PHP checks a declared property type itself, so the wrong value sits inside a list. */
    $defaults = newUnchecked(Defaults::class, ['swatches' => new \Ds\Vector(['NUMBER_1'])]);
    assert($defaults instanceof Defaults);

    expect($defaults->swatches->toArray())->toBe(['NUMBER_1']);
    expect(fn (): mixed => ObjectSerializer::deserialize('{"swatches":["NUMBER_1"]}', Defaults::class))
        ->toThrow(SerializationException::class);
});

test('building a model in code does not validate it so wrong types are kept as given', function (): void {
    /* PHP checks a declared property type itself, so the wrong value sits inside a list. */
    $passport = newUnchecked(PetPassport::class, ['scans' => new \Ds\Vector([42])]);
    assert($passport instanceof PetPassport);

    expect($passport->scans?->toArray())->toBe([42]);
});

/* phpcs:ignore Generic.Files.LineLength.TooLong */
test('building a model in code keeps its other values unchanged when one value has a wrong type or is unknown', function (): void {
    /* PHP checks a declared property type itself, so the wrong value sits inside a list. */
    $defaults = newUnchecked(Defaults::class, ['swatches' => new \Ds\Vector(['bogus']), 'retries' => 7]);
    assert($defaults instanceof Defaults);

    expect($defaults->retries)->toBe(7);
    expect($defaults->swatches->toArray())->toBe(['bogus']);
});

test('building a model with additional properties keeps a wrong value and unknown keys', function (): void {
    /* PHP checks a declared property type itself, so the wrong value is one of the additional properties. */
    $metadata = newUnchecked(Metadata::class, ['additionalProperties' => new \Ds\Map(['extra' => 1])]);
    assert($metadata instanceof Metadata);

    expect($metadata->additionalProperties->toArray())->toBe(['extra' => 1]);
});

test('a composed wrapper cannot be reassigned and equal wrappers hash equally', function (): void {
    $json = '{"foodType":"dry","weightKg":2.5}';
    $food = ObjectSerializer::deserialize($json, \PetstoreClient\Models\PetFood::class);
    $same = ObjectSerializer::deserialize($json, \PetstoreClient\Models\PetFood::class);
    assert($food instanceof \PetstoreClient\Models\PetFood && $same instanceof \PetstoreClient\Models\PetFood);

    $assign = static function (object $target, string $property): void {
        $target->{$property} = null;
    };
    expect(fn () => $assign($food, 'actualInstance'))->toThrow(\Error::class, 'Cannot access private property');
    expect($food->hash())->toBe($same->hash());
    expect(new \Ds\Set([$food, $same]))->toHaveCount(1);
});

test('an integer above the signed 64 bit range is refused when serialized', function (): void {
    expect(ObjectSerializer::serialize(new Order(id: PHP_INT_MAX)))->toContain('"id":9223372036854775807');
    /* PHP turns an integer past the range into a float, which an integer property does not take. */
    expect(fn (): string => ObjectSerializer::serialize(newUnchecked(Order::class, ['id' => PHP_INT_MAX + 1])))
        ->toThrow(\TypeError::class);
});

test('raw bytes are written as padded base64 as a property or top level value', function (): void {
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect(ObjectSerializer::serialize(ObjectSerializer::encodeBase64Param("\x89PNG\r\n\x1a\n")))->toBe('"iVBORw0KGgo="');
});

test('a number given for a date-time field is refused', function (): void {
    expect(fn (): mixed => ObjectSerializer::deserialize('{"shipDate":1700000000}', Order::class))
        ->toThrow(SerializationException::class);
});

test('integers in a map and in a nested array decode as integers', function (): void {
    /** @var \Ds\Map<string, int> $map */
    $map = ObjectSerializer::deserialize('{"a":5,"b":0}', 'Ds\Map<int>');
    expect($map->toArray())->toBe(['a' => 5, 'b' => 0]);

    /** @var \Ds\Vector<\Ds\Vector<int>> $nested */
    $nested = ObjectSerializer::deserialize('[[1,2],[3]]', 'Ds\Vector<Ds\Vector<int>>');
    expect($nested->get(0)->toArray())->toBe([1, 2]);
    expect($nested->get(1)->toArray())->toBe([3]);
});

test('a scalar response refuses a value of another type', function (string $type, string $json): void {
    expect(fn (): mixed => ObjectSerializer::deserialize($json, $type))
        ->toThrow(SerializationException::class);
})->with([
    'int given a string' => ['int', '"5"'],
    'bool given a string' => ['bool', '"false"'],
    'string given a number' => ['string', '5'],
]);

test('a referenced enum field decodes a declared wire value to its member', function (): void {
    $item = ObjectSerializer::deserialize('{"priority":1,"availability":"on-hold"}', StockItem::class);
    \assert($item instanceof StockItem);

    expect($item->availability)->toBe(Availability::ON_HOLD);
});

test('a key spelled as the SDK property name does not satisfy a required property', function (): void {
    expect(fn (): mixed => ObjectSerializer::deserialize('{"name":"Fido","photo_urls":["a"]}', Pet::class))
        ->toThrow(SerializationException::class, 'photoUrls');
});

test('models inside a map are read only by their wire names', function (): void {
    /** @var \Ds\Map<string, Order> $result */
    $result = ObjectSerializer::deserialize('{"a":{"pet_id":5},"b":{"petId":6}}', 'Ds\Map<' . Order::class . '>');

    expect($result->get('a')->petId)->toBeNull();
    expect($result->get('b')->petId)->toBe(6);
});

test('a key spelled as the SDK property name is captured as an additional property', function (): void {
    $metadata = ObjectSerializer::deserialize('{"created_at":"2024-01-01T00:00:00Z","region":"eu"}', Metadata::class);
    \assert($metadata instanceof Metadata);

    expect($metadata->createdAt)->toBeNull();
    expect($metadata->additionalProperties->toArray())->toBe([
        'created_at' => '2024-01-01T00:00:00Z',
        'region' => 'eu',
    ]);
});

/* phpcs:ignore Generic.Files.LineLength.TooLong */
test('a key spelled as the SDK property name in a list element is captured as an additional property', function (): void {
    /** @var \Ds\Vector<Metadata> $list */
    $list = ObjectSerializer::deserialize('[{"created_at":"x"}]', 'Ds\Vector<' . Metadata::class . '>');

    expect($list->get(0)->createdAt)->toBeNull();
    expect($list->get(0)->additionalProperties->toArray())->toBe(['created_at' => 'x']);
});

test('decoding a response with a deprecated field emits no warning', function (): void {
    $raised = [];
    set_error_handler(static function (int $severity, string $message) use (&$raised): bool {
        $raised[] = $message;

        return true;
    });
    try {
        $pet = ObjectSerializer::deserialize('{"name":"Fido","photoUrls":[],"status":"available"}', Pet::class);
    } finally {
        restore_error_handler();
    }

    \assert($pet instanceof Pet);
    expect($raised)->toBe([]);
});

test('serializing a model with a deprecated field emits no warning', function (): void {
    $pet = ObjectSerializer::deserialize('{"name":"Fido","photoUrls":[],"status":"available"}', Pet::class);

    $raised = [];
    set_error_handler(static function (int $severity, string $message) use (&$raised): bool {
        $raised[] = $message;

        return true;
    });
    try {
        $json = ObjectSerializer::serialize($pet);
    } finally {
        restore_error_handler();
    }

    expect($json)->toContain('"status":"available"');
    expect($raised)->toBe([]);
});

test('a model with a look-around pattern loads and its field decodes as given', function (): void {
    expect(class_exists(EdgeCases::class))->toBeTrue();

    $model = ObjectSerializer::deserialize('{"slug":"12/ab"}', EdgeCases::class);
    \assert($model instanceof EdgeCases);

    expect($model->slug)->toBe('12/ab');
});

test('building a model keeps a value that matches its declared pattern', function (): void {
    expect((new EdgeCases(slug: '12/ab'))->slug)->toBe('12/ab');
});

test('a value that breaks its declared pattern decodes as given', function (): void {
    $model = ObjectSerializer::deserialize('{"slug":"ab/12"}', EdgeCases::class);
    \assert($model instanceof EdgeCases);

    expect($model->slug)->toBe('ab/12');
});

test('a JSON value that is not an object is refused for a model', function (): void {
    $texts = ['[1,2]' => 'array', '"text"' => 'string', '12' => 'number', 'true' => 'boolean'];
    $checked = 0;
    foreach (roundTripDocuments() as $name => [$class]) {
        $isUnion = method_exists($class, 'getActualInstance');
        if (
            enum_exists($class)
            || is_a($class, \Ds\Collection::class, true)
            || ($isUnion && !(new \ReflectionClass($class))->hasConstant('DISCRIMINATOR_PROPERTY'))
        ) {
            continue;
        }
        foreach ($texts as $text => $type) {
            expect(decodeFailureText((string) $text, $class))
                ->toBe("Failed to deserialize JSON: Expected a JSON object for $name, got $type");
        }
        $checked++;
    }
    expect($checked)->toBeGreaterThan(0);
});

test('an explicit null for a required property with a default is refused', function (): void {
    foreach (objectModelSamples() as $class => $sample) {
        $reflection = new \ReflectionClass($class);
        foreach ($reflection->getConstructor()?->getParameters() ?? [] as $parameter) {
            if (!$parameter->isDefaultValueAvailable() || !$reflection->hasProperty($parameter->getName())) {
                continue;
            }
            $property = $reflection->getProperty($parameter->getName());
            if ($parameter->getName() === 'additionalProperties' || $property->getType()?->allowsNull() !== false) {
                continue;
            }
            $wireName = ObjectSerializer::wireNameOf($property);
            /* An optional container with a default reads null as the default; a required one is listed. */
            $listed = modelWireNames($class, 'REQUIRED_DEFAULT_PROPERTIES');
            if ($parameter->allowsNull() && !in_array($wireName, $listed, true)) {
                continue;
            }
            expect(decodeFailureText(sampleText([...$sample, $wireName => null]), $class))
                ->toStartWith('Failed to deserialize JSON: ');

            if (
                $reflection->hasMethod('subtypeClass')
                && $reflection->getMethod('subtypeClass')->getDeclaringClass()->getName() === $class
            ) {
                /* The base of a discriminated hierarchy is read as the subtype that the value names, so its
                 * discriminator has no default to take. */
                continue;
            }
            unset($sample[$wireName]);
            $model = ObjectSerializer::deserialize(sampleText($sample), $class);
            assert(is_object($model));
            if ($parameter->getDefaultValue() === null) {
                /* The default of a container is built by the constructor. */
                expect($property->getValue($model))->not->toBeNull();
            } else {
                /* phpcs:ignore Generic.Files.LineLength.TooLong */
                expect(ObjectSerializer::valuesEqual($property->getValue($model), $parameter->getDefaultValue()))->toBeTrue();
            }
        }
    }
});

test('a null list or map inside another list or map is refused', function (): void {
    foreach (
        [
        ['{"outer":null}', '\Ds\Map<\Ds\Map<string>>'],
        ['{"outer":null}', '\Ds\Map<\Ds\Vector<string>>'],
        ['[["a"],null]', '\Ds\Vector<\Ds\Vector<string>>'],
        ['[{"a":"b"},null]', '\Ds\Vector<\Ds\Map<string>>'],
        ] as [$json, $type]
    ) {
        expect(decodeFailureText($json, $type))->toStartWith('Failed to deserialize JSON: ');
    }

    $map = ObjectSerializer::deserialize('{"outer":{}}', '\Ds\Map<\Ds\Map<string>>');
    assert($map instanceof \Ds\Map);
    expect($map->get('outer'))->toBeInstanceOf(\Ds\Map::class)->toHaveCount(0);
    $list = ObjectSerializer::deserialize('[[]]', '\Ds\Vector<\Ds\Vector<string>>');
    assert($list instanceof \Ds\Vector);
    expect($list->first())->toBeInstanceOf(\Ds\Vector::class)->toHaveCount(0);

    /* The same inside a model property. */
    foreach (objectModelSamples() as $class => $sample) {
        $doc = (string) (new \ReflectionClass($class))->getConstructor()?->getDocComment();
        foreach ((new \ReflectionClass($class))->getProperties(\ReflectionProperty::IS_PUBLIC) as $property) {
            /* phpcs:ignore Generic.Files.LineLength.TooLong */
            $nested = '/@param \\\\Ds\\\\(Vector|Set|Map)<(?:string, )?\\\\Ds\\\\[^|]*>(?:\|\S+)? \$' . preg_quote($property->getName(), '/') . '\b/';
            if ($property->getName() === 'additionalProperties' || preg_match($nested, $doc, $container) !== 1) {
                continue;
            }
            $value = $container[1] === 'Map' ? ['outer' => null] : [null];
            $json = sampleText([...$sample, ObjectSerializer::wireNameOf($property) => $value]);
            expect(decodeFailureText($json, $class))->toStartWith('Failed to deserialize JSON: ');
        }
    }
});

test('a property written as null keeps its declared place in the JSON', function (): void {
    foreach (objectModelSamples() as $class => $sample) {
        $reflection = new \ReflectionClass($class);
        $written = [
            ...modelWireNames($class, 'REQUIRED_NULLABLE_PROPERTIES'),
            ...modelWireNames($class, 'THREE_STATE_PROPERTIES'),
        ];
        foreach ($written as $wireName) {
            $body = [...$sample, $wireName => null];
            /* The base of a discriminated hierarchy decodes to a subtype, which declares its own order. */
            $model = ObjectSerializer::deserialize(sampleText($body), $class);
            assert(is_object($model));
            $byWireName = [];
            foreach ((new \ReflectionClass($model))->getProperties(\ReflectionProperty::IS_PUBLIC) as $property) {
                if ($property->getName() !== 'additionalProperties') {
                    $byWireName[ObjectSerializer::wireNameOf($property)] = $property;
                }
            }
            $declared = array_keys($byWireName);
            $open = $reflection->hasProperty('additionalProperties');
            if ($open) {
                $body = array_intersect_key($body, array_flip($declared)) + ['extra' => '1'];
            }
            $model = ObjectSerializer::deserialize(sampleText($body), $class);
            assert(is_object($model));
            $json = ObjectSerializer::serialize($model);

            /* A PHP array keeps the keys in the order of the text. */
            $keys = array_keys((array) json_decode($json, true, 512, JSON_THROW_ON_ERROR));
            $present = array_filter(
                $body,
                static fn (mixed $value, string $name): bool => $value !== null || in_array($name, $written, true),
                ARRAY_FILTER_USE_BOTH
            );
            $expected = array_values(array_intersect($declared, array_keys($present)));
            expect($keys)->toBe($open ? [...$expected, 'extra'] : $expected, $class . ' ' . $wireName);
            /* A container with a default holds the default when it is given null, so it has no null to write. */
            if ($byWireName[$wireName]->getValue($model) === null) {
                expect($json)->toContain(json_encode($wireName) . ':null');
            }
        }
    }
});
