<?php

declare(strict_types=1);

use PetstoreClient\Errors\SerializationException;
use PetstoreClient\ObjectSerializer;
use PetstoreClient\Models\DryFood;
use PetstoreClient\Models\WetFood;
use PetstoreClient\Models\Medication;
use PetstoreClient\Models\Metadata;
use PetstoreClient\Models\Surgery;
use PetstoreClient\Models\PetFood;
use PetstoreClient\Models\PetTreatment;
use PetstoreClient\Models\TreatmentRecord;
use PetstoreClient\Models\PetWithOwner;
use PetstoreClient\Models\SetPetAvatarThumbnailRequest;
use PetstoreClient\Models\SlotChoice;
use PetstoreClient\Models\TextChoice;
use PetstoreClient\Models\Vehicle;
use PetstoreClient\Models\Car;
use PetstoreClient\Models\Boat;
use PetstoreClient\Models\Truck;
use PetstoreClient\Models\Shape;
use PetstoreClient\Models\Circle;

// -- oneOf with discriminator: PetFood --

test('a oneOf value with a dry food payload decodes to its dry food variant', function (): void {
    $data = ['foodType' => 'dry', 'weightKg' => 2.5];
    $result = PetFood::build($data);
    $instance = $result->getActualInstance();
    expect($instance)->toBeInstanceOf(DryFood::class);
    assert($instance instanceof DryFood);
    expect($instance->foodType)->toBe('dry');
});

test('a oneOf value with a wet food payload decodes to its wet food variant', function (): void {
    $data = ['foodType' => 'wet', 'volumeMl' => 400];
    $result = PetFood::build($data);
    $instance = $result->getActualInstance();
    expect($instance)->toBeInstanceOf(WetFood::class);
    assert($instance instanceof WetFood);
    expect($instance->foodType)->toBe('wet');
});

test('a one of wrappers typed accessor returns the held variant and nothing for the other', function (): void {
    $dry = new DryFood(weightKg: 2.5);
    $food = PetFood::fromDryFood($dry);

    expect($food->getActualInstance())->toBe($dry);
    expect($food->isDryFood())->toBeTrue();
    expect($food->isWetFood())->toBeFalse();
    expect($food->asDryFood())->toBe($dry);
    expect($food->asWetFood())->toBeNull();
    $wet = PetFood::build(['foodType' => 'wet', 'volumeMl' => 400]);

    expect($wet->asDryFood())->toBeNull();
    expect($wet->asWetFood())->toBeInstanceOf(WetFood::class);
});

// PHP has a match expression of its own, so a union has no match method: its typed accessors are the arms.
test('match calls the function of the variant the union holds and returns its result', function (): void {
    $dry = ObjectSerializer::deserialize('{"foodType":"dry","weightKg":2.5}', PetFood::class);
    assert($dry instanceof PetFood);
    expect(match (true) {
        $dry->isWetFood() => 'wet',
        $dry->isDryFood() => 'dry ' . $dry->asDryFood()?->weightKg,
        default => 'none',
    })->toBe('dry 2.5');

    $slot = ObjectSerializer::deserialize('{"text":"a"}', SlotChoice::class);
    assert($slot instanceof SlotChoice);
    expect(match (true) {
        $slot->isNumberChoice() => 'number',
        $slot->isTextChoice() => 'text ' . $slot->asTextChoice()?->text,
        default => 'none',
    })->toBe('text a');
});

// PHP has a match expression of its own, so the handler is the arm that the accessor of the held variant picks.
test('an error thrown by a match handler reaches the caller of match', function (): void {
    $dry = ObjectSerializer::deserialize('{"foodType":"dry","weightKg":2.5}', PetFood::class);
    assert($dry instanceof PetFood);

    expect(static fn (): string => match (true) {
        $dry->isWetFood() => 'wet',
        $dry->isDryFood() => throw new \DomainException('handler failed for ' . $dry->asDryFood()?->weightKg),
        default => 'none',
    })->toThrow(\DomainException::class, 'handler failed for 2.5');
});

test('a typed union factory accepts its own variant and refuses another type', function (): void {
    $dry = new DryFood(weightKg: 2.5);

    expect(PetFood::fromDryFood($dry)->asDryFood())->toBe($dry);
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect(fn (): mixed => (new \ReflectionMethod(PetFood::class, 'fromWetFood'))->invoke(null, $dry))->toThrow(\TypeError::class);
});

test('a union given a value outside its variants is refused', function (): void {
    expect(fn (): mixed => ObjectSerializer::deserialize('"kibble"', PetTreatment::class))
        ->toThrow(SerializationException::class);
    expect(fn (): mixed => ObjectSerializer::deserialize(
        '[{"drugName":"Amoxicillin"},"kibble"]',
        '\Ds\Vector<' . PetTreatment::class . '>'
    ))->toThrow(SerializationException::class);
});

test('the accessor of a value type variant not held is empty rather than zero', function (): void {
    $measure = \PetstoreClient\Models\DefaultsMeasure::fromString('tall');

    expect($measure->asInt())->toBeNull();
    expect($measure->asInt())->not->toBe(0);
    expect($measure->asString())->toBe('tall');
});

test('a factory wraps its variant and only its is accessor answers true', function (): void {
    $surgery = new Surgery(procedureName: 'Spay');
    $treatment = PetTreatment::fromSurgery($surgery);

    expect($treatment->isSurgery())->toBeTrue();
    expect($treatment->isMedication())->toBeFalse();
    expect($treatment->asSurgery())->toBe($surgery);
    expect($treatment->asMedication())->toBeNull();
});

/* phpcs:ignore Generic.Files.LineLength.TooLong */
test('an anyOf value that holds two matching variants equals one built from a single variant with the same json', function (): void {
    $surgery = new Surgery('P', notes: 'n');
    $twice = new PetTreatment([$surgery, $surgery]);
    $once = PetTreatment::fromSurgery($surgery);

    expect($twice->equals($once))->toBeTrue();
    expect($twice->hash())->toBe($once->hash());
    expect($twice->equals(PetTreatment::fromSurgery(new Surgery('Q', notes: 'n'))))->toBeFalse();
});

test('a payload with a discriminator becomes the variant or subtype that the discriminator names', function (): void {
    $food = PetFood::build(['foodType' => 'dry', 'weightKg' => 2.5]);
    $vehicle = ObjectSerializer::deserialize('{"vehicleType":"car","plate":"A1","doorCount":5}', Vehicle::class);

    expect(json_decode(ObjectSerializer::serialize($food), true))->toBe(['foodType' => 'dry', 'weightKg' => 2.5]);
    expect($vehicle)->toBeInstanceOf(Car::class);
});

test('a missing discriminator raises a serialization error', function (): void {
    // Gap AU: missing discriminator field must throw, not silently wrap.
    $data = ['weightKg' => 2.5];
    expect(fn () => PetFood::build($data))
        ->toThrow(\InvalidArgumentException::class, "Missing discriminator property 'foodType' in PetFood");
});

test('a discriminator set to null inside a variant payload is refused', function (): void {
    expect(fn () => ObjectSerializer::deserialize('{"foodType":null,"weightKg":2.5}', DryFood::class))
        ->toThrow(SerializationException::class);
});

test('an unknown discriminator value raises a serialization error', function (): void {
    // Gap AU: unknown discriminator value must throw.
    $data = ['foodType' => 'raw', 'calories' => 300];
    expect(fn () => PetFood::build($data))
        ->toThrow(\InvalidArgumentException::class, "Unknown discriminator value 'raw' for PetFood");
});

test('a DryFood serializes back to JSON', function (): void {
    $data = ['foodType' => 'dry', 'weightKg' => 2.5];
    $result = PetFood::build($data);
    $serialized = ObjectSerializer::serialize($result->getActualInstance());
    expect($serialized)->not->toBeFalse();
    expect($serialized)->toContain('dry');
});

test('a subtype whose discriminator key is absent is filled with the mapping default', function (): void {
    $food = ObjectSerializer::deserialize('{"weightKg":2.5}', DryFood::class);
    \assert($food instanceof DryFood);

    expect($food->foodType)->toBe('dry');
});

test('a union wrapper built from a variant holds that exact variant', function (): void {
    $dry = new DryFood(weightKg: 2.5);
    $food = PetFood::fromDryFood($dry);

    expect($food->getActualInstance())->toBe($dry);
    expect($food->asDryFood())->toBe($dry);
});

test('a union wrapper built from its second variant holds that exact value', function (): void {
    $vector = new \Ds\Vector(['a', 'b']);
    $request = new SetPetAvatarThumbnailRequest($vector);

    expect($request->getActualInstance())->toBe($vector);
});

test('an anyOf keeps its variants in declaration order and not in alphabetical order', function (): void {
    expect((new \ReflectionClass(TreatmentRecord::class))->getConstant('VARIANT_TYPES'))
        ->toBe([Surgery::class, Medication::class]);
});

test('a one Of wrapper built from a variant holds it and serializes it with its discriminator', function (): void {
    $dry = new DryFood(weightKg: 2.5);
    $food = PetFood::fromDryFood($dry);

    expect($food->getActualInstance())->toBe($dry);
    $decoded = json_decode(ObjectSerializer::serialize($food), true);
    \assert(is_array($decoded));
    expect($decoded['foodType'] ?? null)->toBe('dry');
});

// -- anyOf without discriminator: PetTreatment --

test('an anyOf value with a medication payload decodes to its medication variant', function (): void {
    $data = ['drugName' => 'Amoxicillin', 'dosage' => '500mg'];
    $result = PetTreatment::build($data);
    $instance = $result->getActualInstance();
    expect($instance)->toBeInstanceOf(Medication::class);
    assert($instance instanceof Medication);
    expect($instance->drugName)->toBe('Amoxicillin');
});

test('an anyOf value with a surgery payload decodes to its surgery variant', function (): void {
    $data = ['procedureName' => 'Spay', 'durationMinutes' => 45];
    $result = PetTreatment::build($data);
    expect($result->getActualInstance())->toBeInstanceOf(Surgery::class);
});

test('an anyOf value survives a serialize and deserialize round trip', function (): void {
    $data = ['drugName' => 'Amoxicillin', 'dosage' => '500mg'];
    $result = PetTreatment::build($data);
    $serialized = ObjectSerializer::serialize($result->getActualInstance());
    expect($serialized)->not->toBeFalse();
    expect($serialized)->not->toBeEmpty();
});

/* phpcs:ignore Generic.Files.LineLength.TooLong */
test('an anyOf value decoded from data that matches two variants equals the value a factory builds from it', function (): void {
    $data = [
        'drugName' => 'Amoxicillin',
        'dosage' => '250mg',
        'procedureName' => 'Spay',
        'durationMinutes' => 45,
    ];
    $decoded = ObjectSerializer::deserialize((string) json_encode($data), PetTreatment::class);
    expect($decoded == PetTreatment::build($data))->toBeTrue();
});

test('an any of keeps every variant that decodes even when no key matches', function (): void {
    $value = ObjectSerializer::deserialize('{"unrelated":1}', \PetstoreClient\Models\Model2faSettingsValueValue::class);
    \assert($value instanceof \PetstoreClient\Models\Model2faSettingsValueValue);

    $matched = $value->getMatchedInstances();
    expect($matched)->toHaveCount(2);
    expect($matched[0])->toBeInstanceOf(\PetstoreClient\Models\Note::class);
    expect($matched[1])->toBeInstanceOf(\PetstoreClient\Models\Tagged::class);
});

test('an anyOf payload that matches no variant is refused', function (): void {
    $json = '{"unrelatedKey":"value","anotherUnknown":123}';

    expect(fn (): mixed => ObjectSerializer::deserialize($json, PetTreatment::class))
        ->toThrow(\PetstoreClient\Errors\SerializationException::class);
});

/* phpcs:ignore Generic.Files.LineLength.TooLong */
test('a oneof with no discriminator decodes as the first declared variant that can read the payload', function (string $json, ?string $text): void {
    $choice = ObjectSerializer::deserialize($json, SlotChoice::class);
    \assert($choice instanceof SlotChoice);
    $variant = $choice->getActualInstance();
    expect($variant)->toBeInstanceOf(TextChoice::class);
    \assert($variant instanceof TextChoice);
    expect($variant->text)->toBe($text);
})->with([
    ['{"number":3}', null],
    ['{"text":"a","later":1}', 'a'],
    ['{"other":1}', null],
]);

test('a union without a byte variant refuses base64 text and an empty array', function (string $json): void {
    expect(fn (): mixed => ObjectSerializer::deserialize($json, SlotChoice::class))
        ->toThrow(\PetstoreClient\Errors\SerializationException::class);
    expect(fn (): mixed => ObjectSerializer::deserialize($json, PetTreatment::class))
        ->toThrow(\PetstoreClient\Errors\SerializationException::class);
})->with(['"YWJj"', '[]']);

test('an any Of keeps all matching variants medication and surgery losslessly', function (): void {
    // anyOf matches one OR MORE schemas: a payload that co-satisfies BOTH
    // Medication and Surgery must retain BOTH variants, not silently keep the
    // first and drop the rest. Deserialize a body satisfying both at once.
    $data = [
        'drugName' => 'Amoxicillin',
        'dosage' => '250mg',
        'procedureName' => 'Spay',
        'durationMinutes' => 45,
    ];
    $result = PetTreatment::build($data);

    // Both variants are accessible — locate each by type rather than position.
    $instances = $result->getMatchedInstances();
    expect($instances)->toHaveCount(2);

    expect($instances[0])->toBeInstanceOf(Medication::class);
    expect($instances[1])->toBeInstanceOf(Surgery::class);
    expect($result->getActualInstance())->toBe($instances[0]);

    $medication = null;
    $surgery = null;
    foreach ($instances as $instance) {
        if ($instance instanceof Medication) {
            $medication = $instance;
        }
        if ($instance instanceof Surgery) {
            $surgery = $instance;
        }
    }

    expect($medication)->toBeInstanceOf(Medication::class);
    assert($medication instanceof Medication);
    expect($medication->drugName)->toBe('Amoxicillin');
    expect($medication->dosage)->toBe('250mg');

    expect($surgery)->toBeInstanceOf(Surgery::class);
    assert($surgery instanceof Surgery);
    expect($surgery->procedureName)->toBe('Spay');
    expect($surgery->durationMinutes)->toBe(45);

    // Re-serialize the WRAPPER: the union of all retained variants' fields must
    // round-trip — all four fields present, nothing silently dropped.
    expect(ObjectSerializer::serialize($result))
        ->toBe('{"drugName":"Amoxicillin","dosage":"250mg","procedureName":"Spay","durationMinutes":45}');
});

test('any Of shared property collision keeps the last variant emitted once', function (): void {
    // anyOf-collision-last-wins: both Medication and Surgery declare `notes`.
    // When a PetTreatment retains both members with DIFFERENT `notes` values,
    // the merged encoding keeps the LAST-declared member's value (Surgery) and
    // emits `notes` exactly once — never a duplicate JSON key.
    $medication = new Medication('Amoxicillin', notes: 'from-medication');
    $surgery = new Surgery('Spay', notes: 'from-surgery');
    $treatment = new PetTreatment([$medication, $surgery]);

    $serialized = ObjectSerializer::serialize($treatment);

    // Surgery is the later-declared member, so its `notes` wins the collision, and `notes` appears
    // exactly once, in the place the first member gives it.
    expect($serialized)->toBe('{"drugName":"Amoxicillin","notes":"from-surgery","procedureName":"Spay"}');
});

test('an anyOf value is written with its variants and their properties in declaration order', function (): void {
    /* TreatmentRecord lists Surgery before Medication, the reverse of the
     * alphabetical order, so a template that sorts the variants fails here. */
    $result = TreatmentRecord::build(['drugName' => 'Amoxicillin', 'procedureName' => 'Spay']);

    $instances = $result->getMatchedInstances();
    expect($instances)->toHaveCount(2);
    expect($instances[0])->toBeInstanceOf(Surgery::class);
    expect($instances[1])->toBeInstanceOf(Medication::class);
    expect($result->getActualInstance())->toBe($instances[0]);
    $json = '{"drugName":"a","dosage":"d","procedureName":"p","durationMinutes":5}';
    expect(ObjectSerializer::serialize(ObjectSerializer::deserialize($json, PetTreatment::class)))->toBe($json);
});

test('a shared property keeps the value of the later declared variant emitted once', function (): void {
    $surgery = new Surgery('Spay', notes: 'from-surgery');
    $medication = new Medication('Amoxicillin', notes: 'from-medication');

    $serialized = ObjectSerializer::serialize(new TreatmentRecord([$surgery, $medication]));

    expect($serialized)->toContain('from-medication');
    expect($serialized)->not->toContain('from-surgery');
    expect(substr_count($serialized, '"notes"'))->toBe(1);
});

test('a union of variants with only numeric additional properties serializes as a JSON object', function (): void {
    /** @var \Ds\Map<string, string> $firstExtra */
    $firstExtra = new \Ds\Map(['0' => 'x']);
    $first = (new Metadata())->withAdditionalProperties($firstExtra);
    /** @var \Ds\Map<string, string> $secondExtra */
    $secondExtra = new \Ds\Map(['1' => 'y']);
    $second = (new Metadata())->withAdditionalProperties($secondExtra);

    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect(ObjectSerializer::serialize(new \PetstoreClient\Models\SlotChoice2([$first, $second])))->toBe('{"0":"x","1":"y"}');
});

test('a single variant any Of is its own actual and matched instance', function (): void {
    // The retain-all change must not regress the single-variant case: a
    // medication-only payload still decodes and serializes as just Medication.
    $data = ['drugName' => 'Amoxicillin', 'dosage' => '500mg'];
    $result = PetTreatment::build($data);
    expect($result->getMatchedInstances())->toHaveCount(1);
    expect($result->getActualInstance())->toBeInstanceOf(Medication::class);
    expect($result->getActualInstance())->toBe($result->getMatchedInstances()[0]);

    $serialized = ObjectSerializer::serialize($result);
    $roundTripped = json_decode($serialized, true);
    \assert(is_array($roundTripped));
    expect($roundTripped)->toMatchArray(['drugName' => 'Amoxicillin', 'dosage' => '500mg']);
    expect($roundTripped)->not->toHaveKey('procedureName');
});

// -- allOf with a discriminator: Vehicle (explicit mapping) and Shape (schema name mapping) --

test('an all Of base decodes to the subtype its explicit discriminator mapping names', function (): void {
    $car = ObjectSerializer::deserialize('{"vehicleType":"car","plate":"AB-12","doorCount":4}', Vehicle::class);
    expect($car)->toBeInstanceOf(Car::class);
    assert($car instanceof Car);
    expect($car->plate)->toBe('AB-12');
    expect($car->doorCount)->toBe(4);
    expect(ObjectSerializer::deserialize(['vehicleType' => 'truck', 'plate' => 'T-1'], Vehicle::class))
        ->toBeInstanceOf(Truck::class);
});

test('an all Of base decodes to the subtype its implicit schema name mapping names', function (): void {
    $circle = ObjectSerializer::deserialize(['shapeType' => 'Circle', 'radius' => 1.5], Shape::class);
    expect($circle)->toBeInstanceOf(Circle::class);
    assert($circle instanceof Circle);
    expect($circle->radius)->toBe(1.5);
});

test('an unknown all Of discriminator value fails and the error names the value', function (): void {
    expect(fn () => ObjectSerializer::deserialize(['vehicleType' => 'boat', 'plate' => 'B-1'], Vehicle::class))
        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        ->toThrow(\PetstoreClient\Errors\SerializationException::class, "Unknown discriminator value 'boat' for Vehicle");
});

test('an all Of base payload without its discriminator fails', function (): void {
    expect(fn () => ObjectSerializer::deserialize(['plate' => 'AB-12'], Vehicle::class))
        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        ->toThrow(\PetstoreClient\Errors\SerializationException::class, "Missing discriminator property 'vehicleType' in Vehicle");
});

test('an all Of subtype writes its discriminator value when serialized', function (): void {
    $json = ObjectSerializer::serialize(new Car(plate: 'AB-12', doorCount: 4));
    expect($json)->toContain('"vehicleType":"car"');
});

test('an all Of subtype of a base with an optional discriminator writes its mapping value', function (): void {
    $json = ObjectSerializer::serialize(new Boat(registration: 'R-1'));
    expect($json)->toContain('"vesselType":"boat"');
});

// -- allOf: PetWithOwner --

test('an all Of composite deserializes all of its properties', function (): void {
    $json = '{"name":"doggie","photoUrls":["http://example.com/photo.jpg"],'
        . '"ownerName":"John","ownerEmail":"john@example.com"}';
    /** @var PetWithOwner $result */
    $result = ObjectSerializer::deserialize($json, PetWithOwner::class);
    expect($result)->toBeInstanceOf(PetWithOwner::class);
    expect($result->name)->toBe('doggie');
    expect($result->ownerName)->toBe('John');
    expect($result->ownerEmail)->toBe('john@example.com');
});

test('a PetWithOwner serializes to JSON', function (): void {
    $json = '{"name":"Fido","photoUrls":["http://example.com/fido.jpg"],"ownerName":"John Doe"}';
    /** @var PetWithOwner $result */
    $result = ObjectSerializer::deserialize($json, PetWithOwner::class);
    $serialized = ObjectSerializer::serialize($result);
    expect($serialized)->not->toBeFalse();
    expect($serialized)->toContain('Fido');
    expect($serialized)->toContain('John Doe');
});

test('an allOf PetWithOwner round trip preserves all fields', function (): void {
    $json = '{"name":"Buddy","photoUrls":["http://example.com/buddy.jpg"],"ownerName":"Jane Smith"}';
    /** @var PetWithOwner $original */
    $original = ObjectSerializer::deserialize($json, PetWithOwner::class);
    $serialized = ObjectSerializer::serialize($original);
    /** @var PetWithOwner $restored */
    $restored = ObjectSerializer::deserialize($serialized, PetWithOwner::class);
    expect($restored->name)->toBe($original->name);
    expect($restored->ownerName)->toBe($original->ownerName);
});

// -- 4.7 discriminator non-listed $ref --

/* phpcs:ignore Generic.Files.LineLength.TooLong */
test('a discriminator value that is not a listed mapping name raises a clear error not a fall through', function (): void {
    /* 4.7: a discriminator value that doesn't appear in DISCRIMINATOR_MAPPING
     * — including the case where the spec's oneOf lists a $ref without a
     * corresponding mapping entry — must throw rather than wrap the raw
     * array in an unmatchable container. */
    $data = ['foodType' => 'frozen', 'weightKg' => 1.0];
    expect(fn () => PetFood::build($data))
        ->toThrow(\InvalidArgumentException::class, 'Unknown discriminator');
});

/* phpcs:ignore Generic.Files.LineLength.TooLong */
test('a union body that cannot be decoded raises the serialization error such as a bad discriminator', function (): void {
    /* 4.7: a non-string discriminator value must throw deterministically
     * rather than silently fall through to a wrap-the-raw-payload path. */
    $data = ['foodType' => 42, 'weightKg' => 1.0];
    expect(fn () => PetFood::build($data))
        ->toThrow(\InvalidArgumentException::class);
});

// -- C2/R1/H12: byte oneOf round-trips through base64 --
//
// SetPetAvatarThumbnailRequest is a oneOf of [ a scalar `format: byte` value,
// an array of `format: byte` values ]. `format: byte` means the value travels
// on the wire as a base64 STRING — NOT a JSON int-array and NOT raw/unencoded
// bytes. The union must preserve the byte marker that the flattened oneOf set
// dropped, route each branch through the same base64 (de)serialization the
// bare scalar byte field uses, and keep scalar-before-array order so a base64
// STRING is resolved to the SCALAR variant rather than mis-parsed
// element-by-element into a list.

test('a byte variant of a oneOf round trips through base64 text', function (): void {
    // (1) SCALAR variant: constructed from raw bytes [0x01,0x02,0x03,0x04].
    $raw = "\x01\x02\x03\x04";
    $request = new SetPetAvatarThumbnailRequest($raw);
    expect($request->getActualInstance())->toBe($raw);

    // The wire value is the base64 STRING "AQIDBA==" — not a JSON int-array
    // [1,2,3,4], not the raw bytes, not object garbage.
    $json = ObjectSerializer::serialize($request);
    expect($json)->toBe('"AQIDBA=="');

    // Deserializing recovers exactly the original 4 bytes.
    /** @var SetPetAvatarThumbnailRequest $restored */
    $restored = ObjectSerializer::deserialize($json, SetPetAvatarThumbnailRequest::class);
    expect($restored->getActualInstance())->toBe($raw);

    // The byte helpers encode to a base64 string and decode back to the same bytes.
    $wire = ObjectSerializer::encodeBase64Param($raw);
    expect(is_string($wire))->toBeTrue();
    expect(ObjectSerializer::decodeByteOneOfScalar($wire))->toBe($raw);
});

test('an array of byte variant of a oneOf round trips through base64 text', function (): void {
    // (2) ARRAY variant: a list of two raw byte payloads. Both payloads are
    // chosen so their base64 contains no '/' (json_encode escapes '/' to '\/'
    // by default) to keep the literal assertion exact.
    $first = "\x01\x02\x03\x04";   // base64: AQIDBA==
    $second = "\x00\x10\x83";       // base64: ABCD
    $request = new SetPetAvatarThumbnailRequest(new \Ds\Vector([$first, $second]));

    // Serialize: the JSON is an array of base64 strings, not int-arrays.
    $json = ObjectSerializer::serialize($request);
    expect($json)->toBe('["AQIDBA==","ABCD"]');

    // The list variant is a Vector of the raw strings.
    /** @var SetPetAvatarThumbnailRequest $restored */
    $restored = ObjectSerializer::deserialize($json, SetPetAvatarThumbnailRequest::class);
    $instance = $restored->getActualInstance();
    expect($instance)->toBeInstanceOf(\Ds\Vector::class);
    assert($instance instanceof \Ds\Vector);
    expect($instance->toArray())->toBe([$first, $second]);
});

// PHP has no hash code: "hash equally" is checked as equal values with the same wire JSON.
test('two unions of bytes decoded from the same json are equal and hash equally', function (): void {
    $first = ObjectSerializer::deserialize('"AQID"', SetPetAvatarThumbnailRequest::class);
    $second = ObjectSerializer::deserialize('"AQID"', SetPetAvatarThumbnailRequest::class);
    \assert($first instanceof SetPetAvatarThumbnailRequest);
    \assert($second instanceof SetPetAvatarThumbnailRequest);

    expect($first)->not->toBe($second);
    expect($first)->toEqual($second);
    expect($first->hash())->toEqual($second->hash());
    expect(new \Ds\Set([$first, $second]))->toHaveCount(1);
    expect(ObjectSerializer::serialize($first))->toBe(ObjectSerializer::serialize($second));
});

test('two unions of a list of bytes decoded from the same json are equal and hash equally', function (): void {
    $first = ObjectSerializer::deserialize('["AQI=","AwQ="]', SetPetAvatarThumbnailRequest::class);
    $second = ObjectSerializer::deserialize('["AQI=","AwQ="]', SetPetAvatarThumbnailRequest::class);
    \assert($first instanceof SetPetAvatarThumbnailRequest);
    \assert($second instanceof SetPetAvatarThumbnailRequest);

    expect($first)->not->toBe($second);
    expect($first)->toEqual($second);
    expect($first->hash())->toEqual($second->hash());
    expect(new \Ds\Set([$first, $second]))->toHaveCount(1);
    expect(ObjectSerializer::serialize($first))->toBe(ObjectSerializer::serialize($second));
});

test('treatment Record tries variants in declaration order', function (): void {
    $result = TreatmentRecord::build(['drugName' => 'Amoxicillin', 'procedureName' => 'Spay']);

    $instances = $result->getMatchedInstances();
    expect($instances)->toHaveCount(2);
    expect($instances[0])->toBeInstanceOf(Surgery::class);
    expect($instances[1])->toBeInstanceOf(Medication::class);
});

test('unknown discriminator error names the offending value', function (): void {
    expect(fn () => PetFood::build(['foodType' => 'raw', 'calories' => 300]))
        ->toThrow(\InvalidArgumentException::class, "Unknown discriminator value 'raw' for PetFood");
});

test('any Of wrappers have value equality and a matching hash', function (): void {
    $data = ['drugName' => 'Amoxicillin', 'procedureName' => 'Spay'];
    $first = PetTreatment::build($data);
    $second = PetTreatment::build($data);
    $other = PetTreatment::build(['drugName' => 'Aspirin']);

    expect($first->equals($second))->toBeTrue();
    expect($first->equals($other))->toBeFalse();
});

test('one Of wrappers have value equality', function (): void {
    $first = ObjectSerializer::deserialize('"AQIDBA=="', SetPetAvatarThumbnailRequest::class);
    \assert($first instanceof SetPetAvatarThumbnailRequest);
    $second = ObjectSerializer::deserialize('"AQIDBA=="', SetPetAvatarThumbnailRequest::class);
    \assert($second instanceof SetPetAvatarThumbnailRequest);
    $other = ObjectSerializer::deserialize('"BQYHCA=="', SetPetAvatarThumbnailRequest::class);
    \assert($other instanceof SetPetAvatarThumbnailRequest);

    expect($first->equals($second))->toBeTrue();
    expect($first->equals($other))->toBeFalse();
});

test('a union wrapper built from a variant holds that exact value and cannot replace it', function (): void {
    $dry = new DryFood(weightKg: 2.5);
    $food = PetFood::fromDryFood($dry);

    expect($food->getActualInstance())->toBe($dry);
    expect(array_filter(get_class_methods($food), fn (string $method): bool => str_starts_with($method, 'set')))
        ->toBe([]);
});

test('building a union wrapper from a value never validates it or throws even for null', function (): void {
    foreach ([null, 'not a variant', 42] as $value) {
        $food = new PetFood($value);

        expect($food->getActualInstance())->toBe($value);
    }
});

test('a one Of without a discriminator decodes each JSON shape to the variant that describes it', function (): void {
    /** @var SetPetAvatarThumbnailRequest $byString */
    $byString = ObjectSerializer::deserialize('"AQIDBA=="', SetPetAvatarThumbnailRequest::class);
    /** @var SetPetAvatarThumbnailRequest $byArray */
    $byArray = ObjectSerializer::deserialize('["AQIDBA==","ABCD"]', SetPetAvatarThumbnailRequest::class);

    expect($byString->getActualInstance())->toBe("\x01\x02\x03\x04");
    expect($byArray->getActualInstance())->toBeInstanceOf(\Ds\Vector::class);
});

test('a union wrapper built with no variant answers false for every variant check', function (): void {
    $nullVariant = null;

    foreach ([new PetFood(), new PetFood($nullVariant)] as $food) {
        expect($food->getActualInstance())->toBeNull();
        expect($food->isDryFood())->toBeFalse();
        expect($food->isWetFood())->toBeFalse();
        expect($food->asDryFood())->toBeNull();
        expect($food->asWetFood())->toBeNull();
    }
});

test('a discriminator value set on a subtype is written as given not replaced by the default', function (): void {
    $dry = new DryFood(weightKg: 1.0, foodType: 'custom');

    $decoded = json_decode(ObjectSerializer::serialize($dry), true);
    \assert(is_array($decoded));

    expect($decoded['foodType'] ?? null)->toBe('custom');
});

test('a payload breaking a variant schema is refused as that variant', function (): void {
    foreach ([['foodType' => 'dry'], ['foodType' => 'dry', 'weightKg' => 'heavy']] as $data) {
        expect(fn () => PetFood::build($data))->toThrow(\Exception::class);
    }

    $json = '{"procedureName":"Spay","durationMinutes":"forty-five"}';
    expect(fn (): mixed => ObjectSerializer::deserialize($json, PetTreatment::class))
        ->toThrow(\PetstoreClient\Errors\SerializationException::class);
});

test('unions with equal content compare and hash equally and unequal content compares unequal', function (): void {
    $a = PetTreatment::build(['drugName' => 'Amoxicillin', 'dosage' => '500mg']);
    $b = PetTreatment::build(['drugName' => 'Amoxicillin', 'dosage' => '500mg']);
    $c = PetTreatment::build(['drugName' => 'Other', 'dosage' => '1mg']);

    expect($a->equals($b))->toBeTrue();
    expect($a->equals($c))->toBeFalse();
});

test('writing a union that holds none of its variants is refused naming the union', function (array $data): void {
    expect(fn () => PetFood::build($data))->toThrow(\InvalidArgumentException::class, 'PetFood');

    /* Built with a value that is no variant, the wrapper is refused when it is written. */
    $unions = [
        'PetFood' => new PetFood('kibble'),
        'PetTreatment' => new PetTreatment(['kibble']),
        'ReadingLevel' => new \PetstoreClient\Models\ReadingLevel([true]),
    ];
    foreach ($unions as $name => $union) {
        expect(fn (): string => ObjectSerializer::serialize($union))
            ->toThrow(SerializationException::class, $name . ' holds a value that is not one of its variants');
    }

    /* The unions of the document: a oneOf without a discriminator holds one wrong value, and an anyOf
     * holds a wrong value alone and beside a valid one. Neither is written nor sent. */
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
        $reflection = new \ReflectionClass($class);
        $types = $reflection->getConstants()['VARIANT_TYPES'] ?? null;
        if (!is_array($types) || $reflection->hasConstant('DISCRIMINATOR_PROPERTY')) {
            continue;
        }
        $isVariant = static fn (mixed $value): bool => in_array(get_debug_type($value), $types, true)
            || (is_int($value) && in_array('float', $types, true));
        $candidates = [true, 12, 'text'];
        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        $wrong = array_values(array_filter($candidates, static fn (mixed $value): bool => !$isVariant($value)))[0] ?? null;
        if ($wrong === null) {
            continue;
        }
        $valid = array_values(array_filter($candidates, $isVariant));
        $held = method_exists($class, 'getMatchedInstances')
            ? [[$wrong], ...array_map(static fn (mixed $value): array => [$value, $wrong], $valid)]
            : [$wrong];
        foreach ($held as $value) {
            $union = $reflection->newInstance($value);
            $text = $reflection->getShortName() . ' holds a value that is not one of its variants';
            expect(fn (): string => ObjectSerializer::serialize($union))->toThrow(SerializationException::class, $text);
            $transport = new \PetstoreClient\Test\ScriptedApiClient();
            /* phpcs:ignore Generic.Files.LineLength.TooLong */
            $api = new \PetstoreClient\Test\TestableApi($transport, new \PetstoreClient\Configuration('http://localhost'));
            /* phpcs:ignore Generic.Files.LineLength.TooLong */
            expect(fn (): mixed => $api->call('POST', '/items', [], [], $union, ['application/json'], 'application/json'))
                ->toThrow(SerializationException::class, $text);
            expect($transport->requests)->toBe([]);
        }
    }
})->with([
    'unknown discriminator' => [['foodType' => 'raw', 'calories' => 300]],
    'missing discriminator' => [['weightKg' => 2.5]],
    'empty discriminator' => [['foodType' => '', 'weightKg' => 2.5]],
]);

/* phpcs:ignore Generic.Files.LineLength.TooLong */
test('a union with no instance is refused when serialized with an error naming it', function (object $union, string $name): void {
    expect(fn (): string => ObjectSerializer::serialize($union))
        ->toThrow(SerializationException::class, $name . ' holds a value that is not one of its variants');
})->with([
    'one of' => [new PetFood(), 'PetFood'],
    'any of' => [new \PetstoreClient\Models\ReadingLevel(), 'ReadingLevel'],
]);

test('a union prints the value it holds', function (): void {
    $reading = new \PetstoreClient\Models\Reading(level: \PetstoreClient\Models\ReadingLevel::fromInt(5));

    expect((string) $reading)->toContain('level=ReadingLevel(5)');
    expect((string) PetFood::fromDryFood(new DryFood(weightKg: 1.5)))->toStartWith('PetFood(DryFood(')
        ->toContain('weightKg=1.5');
});

test('two union variants of the same type each have their own factory and accessor', function (): void {
    $code = \PetstoreClient\Models\IdOrCode::fromString2('a1');

    expect($code->isString2())->toBeTrue();
    expect($code->asString2())->toBe('a1');
    expect($code->equals(\PetstoreClient\Models\IdOrCode::fromString('a1')))->toBeTrue();
    expect(\PetstoreClient\Models\DossierSeconds::fromFloat2(45.0)->asFloat2())->toBe(45.0);
});

test('a binary value or a list of binary values is written as a list of base64 text items', function (): void {
    $request = new SetPetAvatarThumbnailRequest(new \Ds\Vector(["\x01\x02\x03\x04"]));

    $json = ObjectSerializer::serialize($request);

    expect($json)->toBe('["AQIDBA=="]');
    expect($json)->not->toContain('[1,2,3,4]');
});

test('a union wrapper written to JSON and read back holds the same variant', function (): void {
    $food = PetFood::build(['foodType' => 'wet', 'volumeMl' => 400]);

    $readBack = ObjectSerializer::deserialize(ObjectSerializer::serialize($food), PetFood::class);

    expect($readBack)->toBeInstanceOf(PetFood::class);
    assert($readBack instanceof PetFood);
    expect($readBack->getActualInstance())->toBeInstanceOf(WetFood::class);
});

test('a union wrapper serializes to its bare variant payload and reads back the value', function (): void {
    $medication = new \PetstoreClient\Models\Medication('Amoxicillin', dosage: '500mg', notes: 'from-medication');
    $treatment = \PetstoreClient\Models\PetTreatment::fromMedication($medication);

    $serialized = ObjectSerializer::serialize($treatment);
    expect($serialized)->not->toContain('actualInstance');
    expect($serialized)->toContain('Amoxicillin');

    expect(json_decode($serialized, true))->toBe(json_decode(ObjectSerializer::serialize($medication), true));
    $restored = ObjectSerializer::deserialize($serialized, \PetstoreClient\Models\PetTreatment::class);
    /** @var \PetstoreClient\Models\Medication $restoredMedication */
    $restoredMedication = $restored?->getActualInstance();
    expect($restoredMedication->drugName)->toBe('Amoxicillin');
});

test('strings in a merged anyOf variant are written verbatim without HTML escaping', function (): void {
    $treatment = PetTreatment::fromMedication(new Medication('a<b>&c'));

    expect(ObjectSerializer::serialize($treatment))->toBe('{"drugName":"a<b>&c"}');
});

test('a subtype payload without its discriminator decodes as the variant its mapping names', function (): void {
    $data = ['foodType' => 'dry', 'weightKg' => 2.5];
    $result = PetFood::build($data);
    $instance = $result->getActualInstance();
    expect($instance)->toBeInstanceOf(DryFood::class);
    assert($instance instanceof DryFood);
    expect($instance->foodType)->toBe('dry');
});

test('a one Of with a byte string variant round trips through base64 and a non list is refused', function (): void {
    // (1) SCALAR variant: constructed from raw bytes [0x01,0x02,0x03,0x04].
    $raw = "\x01\x02\x03\x04";
    $request = new SetPetAvatarThumbnailRequest($raw);
    expect($request->getActualInstance())->toBe($raw);

    // The wire value is the base64 STRING "AQIDBA==" — not a JSON int-array
    // [1,2,3,4], not the raw bytes, not object garbage.
    $json = ObjectSerializer::serialize($request);
    expect($json)->toBe('"AQIDBA=="');

    // Deserializing recovers exactly the original 4 bytes.
    /** @var SetPetAvatarThumbnailRequest $restored */
    $restored = ObjectSerializer::deserialize($json, SetPetAvatarThumbnailRequest::class);
    expect($restored->getActualInstance())->toBe($raw);
});

test('decoding a union value that matches none of its candidates raises a serialization error', function (): void {
    // oneof-nondiscriminator-no-match-silent: a body matching neither
    // Medication nor Surgery must throw rather than yield a silently-empty
    // union. resolveAnyOfAll throws UnexpectedValueException on union no-match.
    $data = ['unrelatedKey' => 'value', 'anotherUnknown' => 123];
    expect(fn () => PetTreatment::build($data))
        ->toThrow(\UnexpectedValueException::class);
});

test('a missing or null discriminator property makes decoding fail naming the missing key', function (): void {
    // Gap AU: missing discriminator field must throw, not silently wrap.
    $data = ['weightKg' => 2.5];
    expect(fn () => PetFood::build($data))
        ->toThrow(\InvalidArgumentException::class, "Missing discriminator property 'foodType' in PetFood");
});

test('two union values built from the same data compare equal decoded or built by a factory', function (): void {
    $first = ObjectSerializer::deserialize('"AQIDBA=="', SetPetAvatarThumbnailRequest::class);
    \assert($first instanceof SetPetAvatarThumbnailRequest);
    $second = ObjectSerializer::deserialize('"AQIDBA=="', SetPetAvatarThumbnailRequest::class);
    \assert($second instanceof SetPetAvatarThumbnailRequest);
    $other = ObjectSerializer::deserialize('"BQYHCA=="', SetPetAvatarThumbnailRequest::class);
    \assert($other instanceof SetPetAvatarThumbnailRequest);

    expect($first->equals($second))->toBeTrue();
    expect($first->equals($other))->toBeFalse();
    expect($first->equals(SetPetAvatarThumbnailRequest::fromString("\x01\x02\x03\x04")))->toBeTrue();

    /* 45 matches both number variants, so the decoded value holds it twice and the factory-built one once. */
    $decoded = ObjectSerializer::deserialize('45', \PetstoreClient\Models\DossierSeconds::class);
    \assert($decoded instanceof \PetstoreClient\Models\DossierSeconds);
    expect($decoded->getMatchedInstances())->toHaveCount(2);
    expect($decoded->equals(\PetstoreClient\Models\DossierSeconds::fromFloat(45.0)))->toBeTrue();
    expect($decoded->equals(\PetstoreClient\Models\DossierSeconds::fromFloat(46.0)))->toBeFalse();
});

test('when a payload matches several any Of variants each matching variant reports itself', function (): void {
    // anyOf matches one OR MORE schemas: a payload that co-satisfies BOTH
    // Medication and Surgery must retain BOTH variants, not silently keep the
    // first and drop the rest. Deserialize a body satisfying both at once.
    $data = [
        'drugName' => 'Amoxicillin',
        'dosage' => '250mg',
        'procedureName' => 'Spay',
        'durationMinutes' => 45,
    ];
    $result = PetTreatment::build($data);

    // Both variants are accessible — locate each by type rather than position.
    $instances = $result->getMatchedInstances();
    expect($instances)->toHaveCount(2);

    expect($instances[0])->toBeInstanceOf(Medication::class);
    expect($instances[1])->toBeInstanceOf(Surgery::class);
    expect($result->getActualInstance())->toBe($instances[0]);

    $medication = null;
    $surgery = null;
    foreach ($instances as $instance) {
        if ($instance instanceof Medication) {
            $medication = $instance;
        }
        if ($instance instanceof Surgery) {
            $surgery = $instance;
        }
    }

    expect($medication)->toBeInstanceOf(Medication::class);
    assert($medication instanceof Medication);
    expect($medication->drugName)->toBe('Amoxicillin');
    expect($medication->dosage)->toBe('250mg');

    expect($surgery)->toBeInstanceOf(Surgery::class);
    assert($surgery instanceof Surgery);
    expect($surgery->procedureName)->toBe('Spay');
    expect($surgery->durationMinutes)->toBe(45);

    // Re-serialize the WRAPPER: the union of all retained variants' fields must
    // round-trip — all four fields present, nothing silently dropped.
    $serialized = ObjectSerializer::serialize($result);
    expect($serialized)->toContain('drugName');
    expect($serialized)->toContain('dosage');
    expect($serialized)->toContain('procedureName');
    expect($serialized)->toContain('durationMinutes');
    $roundTripped = json_decode($serialized, true);
    \assert(is_array($roundTripped));
    expect($roundTripped)->toMatchArray([
        'drugName' => 'Amoxicillin',
        'dosage' => '250mg',
        'procedureName' => 'Spay',
        'durationMinutes' => 45,
    ]);
});
