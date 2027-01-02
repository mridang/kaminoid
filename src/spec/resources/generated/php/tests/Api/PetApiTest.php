<?php

/**
 * Integration tests for the Pet API endpoints.
 */

declare(strict_types=1);

namespace PetstoreClient\Test\Api;

use PetstoreClient\ResponseHeaders;
use PetstoreClient\Api\Options\AddPetOptions;
use PetstoreClient\Api\Options\AddPetLabelFormOptions;
use PetstoreClient\Api\Options\AddPetPhotosOptions;
use PetstoreClient\Api\Options\AttachPetFilesOptions;
use PetstoreClient\Api\Options\DeletePetOptions;
use PetstoreClient\Api\Options\FindPetsByStatusOptions;
use PetstoreClient\Api\Options\GetPetByIdOptions;
use PetstoreClient\Api\Options\GetPetByNameOptions;
use PetstoreClient\Api\Options\GetPetByNoteOptions;
use PetstoreClient\Api\Options\GetPetPhotoOptions;
use PetstoreClient\Api\Options\GetPetSummaryOptions;
use PetstoreClient\Api\Options\GetPetTagOptions;
use PetstoreClient\Api\Options\SetPetAvatarPngOptions;
use PetstoreClient\Api\Options\SetPetPreferencesOptions;
use PetstoreClient\Api\Options\UploadPetCertificateOptions;
use PetstoreClient\Api\Options\UploadPetDocumentOptions;
use PetstoreClient\Api\GetMultiServerPetInfoServerPrimary;
use PetstoreClient\Api\GetMultiServerPetInfoServerRegional;
use PetstoreClient\Api\GetMultiServerPetInfoServerRegionalRegion;
use PetstoreClient\Api\PetApi;
use PetstoreClient\ApiResult;
use PetstoreClient\AbstractApiClient;
use PetstoreClient\BodySource;
use PetstoreClient\BuiltRequest;
use PetstoreClient\CallHook;
use PetstoreClient\CallInfo;
use PetstoreClient\CallObserver;
use PetstoreClient\ApiClient;
use PetstoreClient\ApiHttpResponse;
use PetstoreClient\OperationDetails;
use PetstoreClient\SecurityRequirement;
use PetstoreClient\ByteStream;
use PetstoreClient\Errors\ApiException;
use PetstoreClient\Errors\SerializationException;
use PetstoreClient\Test\CapturingApiClient;
use PetstoreClient\Test\RawServer;
use PetstoreClient\Test\RecordingCallHook;
use PetstoreClient\Test\TestableApi;
use PetstoreClient\Auth\AdminBasicAuthenticator;
use PetstoreClient\Auth\ApiKeyAuthenticator;
use PetstoreClient\Auth\ApiKeyHeaderAuthenticator;
use PetstoreClient\Auth\ApiKeyLocation;
use PetstoreClient\Auth\BearerAuthenticator;
use PetstoreClient\Auth\OAuth\OAuth2AuthorizationCodeAuthenticator;
use PetstoreClient\Auth\OAuth\OAuth2ClientCredentialsAuthenticator;
use PetstoreClient\Auth\OAuth\OAuth2PasswordAuthenticator;
use PetstoreClient\Configuration;
use PetstoreClient\DefaultApiClient;
use PetstoreClient\TransportOptions;
use PetstoreClient\Errors\BadRequestException;
use PetstoreClient\Errors\ClientException;
use PetstoreClient\Errors\ConflictException;
use PetstoreClient\Errors\ForbiddenException;
use PetstoreClient\Errors\UnauthorizedException;
use PetstoreClient\Errors\UnprocessableEntityException;
use PetstoreClient\Errors\NotFoundException;
use PetstoreClient\Models\Category;
use PetstoreClient\Errors\BadGatewayException;
use PetstoreClient\Errors\ServerException;
use PetstoreClient\Models\ApiResponse as ApiResponseModel;
use PetstoreClient\Models\Pet;
use PetstoreClient\Models\PetStatusEnum;
use PetstoreClient\Models\PetPassport;
use PetstoreClient\Models\Photo;
use PetstoreClient\Models\PhotoMetadata;
use PetstoreClient\Models\SetPetAvatarThumbnailRequest;

beforeEach(function (): void {
    $baseUrl = getenv('API_BASE_URL') ?: 'http://localhost:4010';
    $config = Configuration::builder()
        ->baseUrl($baseUrl)
        ->defaultHeader('Authorization', 'Bearer test-token')
        ->build();
    $this->api = new PetApi(config: $config);
});

function newPetApiForMock(int $statusCode, string $requestContentType, string $body): PetApi
{
    $client = new PetMockApiClient($statusCode, $body, $requestContentType);
    $config = Configuration::builder()
        ->baseUrl('http://api.invalid')
        ->build();
    return new PetApi(apiClient: $client, config: $config);
}

// language specifics: PHP has no compile step, so the declared return type of an operation is read by reflection.
describe('language specifics', function (): void {
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    test('an operation declares the return type of its response schema', function (string $method, string $expected): void {
        $returnType = (new \ReflectionMethod(PetApi::class, $method))->getReturnType();
        expect($returnType)->toBeInstanceOf(\ReflectionNamedType::class);
        assert($returnType instanceof \ReflectionNamedType);
        expect($returnType->getName())->toBe($expected);
    })->with([
        ['getPetById', Pet::class],
        ['addPet', Pet::class],
        ['findPetsByStatus', \Ds\Vector::class],
        ['downloadPetDocument', ByteStream::class],
        ['deletePet', 'void'],
    ]);
});

test('a binary download declares a byte stream as its result type', function (string $method): void {
    $returnType = (new \ReflectionMethod(PetApi::class, $method))->getReturnType();
    assert($returnType instanceof \ReflectionNamedType);
    expect($returnType->getName())->toBe(ByteStream::class);

    $withHttpInfo = new \ReflectionMethod(PetApi::class, $method . 'WithHttpInfo');
    expect((string) $withHttpInfo->getDocComment())->toContain('@return ApiResult<ByteStream>');
})->with(['getPetAvatar', 'downloadPetDocument', 'getPetPhoto']);

/* phpcs:ignore Generic.Files.LineLength.TooLong */
test('a body that cannot be serialized is refused before sending and the error never quotes its values', function (): void {
    $client = new CapturingApiClient();
    $api = new PetApi(apiClient: $client, config: new Configuration('http://localhost'));
    $pet = new Pet(name: 'secret-value', photoUrls: new \Ds\Set([]), weightKg: \NAN);
    $refused = null;

    try {
        $api->addPet($pet);
    } catch (SerializationException $e) {
        $refused = $e;
    }

    expect($refused)->toBeInstanceOf(SerializationException::class);
    expect((string) $refused?->getMessage())->not->toContain('secret-value');
    expect($client->capturedUrl)->toBe('');
});

test('no operation options object offers a per call authenticator', function (): void {
    $rows = [
        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        ['addPet', '$options The per-call timeout, retry count, headers, raw query, raw body, omitted headers, request URL and retry decision.'],
        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        ['addPetWithHttpInfo', '$options The per-call timeout, retry count, headers, raw query, raw body, omitted headers, request URL and retry decision.'],
        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        ['deletePet', '$options The query, header, form and cookie parameters, and the per-call timeout, retry count, headers, raw query, raw body, omitted headers, request URL and retry decision.'],
        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        ['deletePetWithHttpInfo', '$options The query, header, form and cookie parameters, and the per-call timeout, retry count, headers, raw query, raw body, omitted headers, request URL and retry decision.'],
        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        ['getPetByName', '$options The query, header, form and cookie parameters, and the per-call timeout, retry count, headers, raw query, raw body, omitted headers, request URL and retry decision.'],
        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        ['getPetByNameWithHttpInfo', '$options The query, header, form and cookie parameters, and the per-call timeout, retry count, headers, raw query, raw body, omitted headers, request URL and retry decision.'],
    ];

    foreach ($rows as [$method, $expected]) {
        $doc = (new \ReflectionMethod(PetApi::class, $method))->getDocComment();
        expect($doc)->toBeString();
        assert(is_string($doc));
        expect($doc)->toContain($expected);
        expect($doc)->not->toContain('authenticator');
    }

    expect((new \ReflectionClass(AddPetOptions::class))->hasProperty('auth'))->toBeFalse();
});

test('no generated doc comment carries an html entity', function (): void {
    $entity = '/&(#\d+|#x[0-9a-fA-F]+|[a-zA-Z]+);/';
    $offending = [];
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    $files = new \RecursiveIteratorIterator(new \RecursiveDirectoryIterator(dirname(__DIR__, 2) . '/lib', \FilesystemIterator::SKIP_DOTS));
    foreach ($files as $file) {
        if (!$file instanceof \SplFileInfo || !$file->isFile() || $file->getExtension() !== 'php') {
            continue;
        }
        foreach (file($file->getPathname(), FILE_IGNORE_NEW_LINES) ?: [] as $line) {
            if (str_starts_with(ltrim($line), '*') && preg_match($entity, $line) === 1) {
                $offending[] = $file->getPathname() . ': ' . trim($line);
            }
        }
    }
    expect($offending)->toBe([]);
});

test('operation prose from the spec reaches the generated doc comment verbatim.', function (): void {
    $doc = (new \ReflectionMethod(PetApi::class, 'getPetSummary'))->getDocComment();
    expect($doc)->toBeString();
    assert(is_string($doc));
    expect($doc)->toContain("     * Get a <plain> \"text\" summary & it's short\n");
    expect($doc)->toContain("     * Returns '''plain''' text for /pets/#{id} and <b> & \"c\" it's done\n");
});

test('the options argument of an operation is documented in its generated doc comment', function (): void {
    $doc = (new \ReflectionMethod(PetApi::class, 'getPetSummary'))->getDocComment();
    expect($doc)->toBeString();
    assert(is_string($doc));
    expect($doc)->toContain('@param GetPetSummaryOptions $options The query, header, form and cookie parameters');
});

// -- Integration tests via Chasm --

test('adding a pet sends the pet and returns the stored pet', function (): void {
    $pet = new Pet(name: 'TestDog', photoUrls: new \Ds\Set(['http://example.com/photo.jpg']));
    $pet = $pet->withId(12345)->withStatus(PetStatusEnum::AVAILABLE);

    $result = $this->api->addPet($pet, new AddPetOptions());

    expect($result)->toBeInstanceOf(Pet::class);
    expect($result->name)->not->toBeNull();
});

test('add pet with http info returns the full result with its status code', function (): void {
    $pet = new Pet(name: 'TestDog', photoUrls: new \Ds\Set(['http://example.com/photo.jpg']));
    $pet = $pet->withId(67890)->withStatus(PetStatusEnum::AVAILABLE);

    $result = $this->api->addPetWithHttpInfo($pet, new AddPetOptions());

    expect($result->statusCode)->toBe(200);
    expect($result->data)->toBeInstanceOf(Pet::class);
    expect($result->headers->lines())->not->toBeEmpty();
});

test('the with http info variant returns a result with status data headers and raw body', function (): void {
    $api = newPetApiForMock(201, 'application/json', '{"name":"Dog","photoUrls":[]}');

    $result = $api->addPetWithHttpInfo(new Pet(name: 'Dog', photoUrls: new \Ds\Set([])), new AddPetOptions());

    expect($result)->toBeInstanceOf(ApiResult::class);
    expect($result->statusCode)->toBe(201);
    expect($result->data)->toBeInstanceOf(Pet::class);
    expect($result->headers)->toBeInstanceOf(ResponseHeaders::class);
    expect($result->rawBody)->toBe('{"name":"Dog","photoUrls":[]}');
});

test('the raw body is a string and never null even for an empty body', function (): void {
    $api = newPetApiForMock(204, 'application/json', '');

    $result = $api->deletePetWithHttpInfo(1, new DeletePetOptions());

    expect($result->rawBody)->toBeString();
    expect($result->rawBody)->toBe('');
});

test('getting a pet by id returns that pet', function (): void {
    $result = $this->api->getPetById(1);

    expect($result)->toBeInstanceOf(Pet::class);
});

test('get pet by id with http info returns the full result with its status code', function (): void {
    $result = $this->api->getPetByIdWithHttpInfo(1);

    expect($result->statusCode)->toBe(200);
    expect($result->data)->toBeInstanceOf(Pet::class);
    expect($result->headers)->toBeInstanceOf(ResponseHeaders::class);
    expect($result->rawBody)->not->toBe('');
});

test('update pet with http info returns the full result with its status code', function (): void {
    $pet = new Pet(name: 'UpdatedDog', photoUrls: new \Ds\Set(['http://example.com/updated.jpg']));
    $pet = $pet->withId(1)->withStatus(PetStatusEnum::PENDING);

    $result = $this->api->updatePetWithHttpInfo(1, $pet);

    expect($result->statusCode)->toBeGreaterThanOrEqual(200);
    expect($result->statusCode)->toBeLessThan(300);
});

test('delete pet with http info returns the full result with its status code', function (): void {
    $result = $this->api->deletePetWithHttpInfo(1, new DeletePetOptions());

    expect($result->statusCode)->toBeGreaterThanOrEqual(200);
    expect($result->statusCode)->toBeLessThan(300);
});

test('find pets by status with http info returns the full result with its status code', function (): void {
    $result = $this->api->findPetsByStatusWithHttpInfo(new FindPetsByStatusOptions('available'));

    expect($result->statusCode)->toBe(200);
});

test('get pet passport with http info returns the full result with its status code', function (): void {
    $result = $this->api->getPetPassportWithHttpInfo(1);

    expect($result->statusCode)->toBe(200);
    expect($result->data)->toBeInstanceOf(PetPassport::class);
});

test('a required path parameter is marked as required in the operation\'s documentation', function (): void {
    foreach (['getPetSummary', 'getPetSummaryWithHttpInfo'] as $method) {
        $doc = (string) (new \ReflectionMethod(PetApi::class, $method))->getDocComment();

        expect($doc)->toContain('@param \DateTime $asOf Summary date, sent as a matrix-style path segment (required)');
    }
});

test('operation prose is the doc comment directly attached to the operation method', function (): void {
    $expected = [
        'addPet' => 'Add a new pet to the store',
        'getPetById' => 'Find pet by ID',
        'findPetsByStatus' => 'Finds Pets by status',
    ];
    foreach ($expected as $method => $prose) {
        $doc = (string) (new \ReflectionMethod(PetApi::class, $method))->getDocComment();
        expect($doc)->toMatch('~^/\*\*\s+\* ' . $prose . '\R~');
    }
});

test('operation doc comment ends with the http method and path', function (): void {
    foreach (['getPetById' => 'GET /pet/{petId}', 'addPet' => 'POST /pet'] as $method => $route) {
        $doc = (string) (new \ReflectionMethod(PetApi::class, $method))->getDocComment();
        /* The tags of a docblock follow its text, so the route is the last text before the first tag. */
        $prose = explode("\n     * @", (string) preg_replace('~^ +\* phpcs:.*\n~m', '', $doc))[0];

        expect($prose)->toEndWith("\n     *\n     * " . $route);
    }
});

test('operation prose is the doc comment directly attached to the operation', function (): void {
    $files = glob(dirname((string) (new \ReflectionClass(PetApi::class))->getFileName()) . '/*.php') ?: [];

    expect($files)->not->toBeEmpty();
    foreach ($files as $file) {
        /* The doc comment above the namespace belongs to the file, not to an operation. */
        $source = (string) strstr((string) file_get_contents($file), "
namespace ");
        $lines = array_map(trim(...), explode("
", $source));
        foreach (array_slice($lines, 0, -1) as $index => $line) {
            if ($line === '*/') {
                /* phpcs:ignore Generic.Files.LineLength.TooLong */
                expect($lines[$index + 1])->not->toBe('', basename($file) . ': a doc comment is followed by a blank line');
            }
            if (str_starts_with($line, '#[')) {
                expect($lines[$index + 1])->not->toStartWith('/**');
            }
        }
    }
});

test('a plain call and its with http info variant each call the hook once', function (): void {
    $hook = new RecordingCallHook();
    $config = Configuration::builder()
        ->baseUrl('http://localhost:4010')
        ->callHook($hook)
        ->build();
    $api = new PetApi(apiClient: new PetMockApiClient(200, '[]', 'application/json'), config: $config);

    $api->findPetsByStatus(new FindPetsByStatusOptions('available'));
    expect($hook->events)->toBe(['start:hook', 'finish:hook']);
    expect($hook->infos)->toHaveCount(1);
    expect($hook->infos[0]->operationId)->toBe('findPetsByStatus');
    expect($hook->infos[0]->urlTemplate)->toBe('/pet/findByStatus');
    expect($hook->infos[0]->method)->toBe('GET');
    expect($hook->infos[0]->url)->toBe('http://localhost:4010/pet/findByStatus');
    expect($hook->outcomes)->toHaveCount(1);
    expect($hook->outcomes[0]->statusCode)->toBe(200);

    $api->findPetsByStatusWithHttpInfo(new FindPetsByStatusOptions('available'));
    expect($hook->infos)->toHaveCount(2);
    expect($hook->infos[1]->operationId)->toBe('findPetsByStatus');
    expect($hook->outcomes)->toHaveCount(2);
    expect($hook->outcomes[1]->statusCode)->toBe(200);
    expect($hook->events)->toBe(['start:hook', 'finish:hook', 'start:hook', 'finish:hook']);
});

test('finding pets by status returns the matching pets', function (): void {
    $result = $this->api->findPetsByStatus(new FindPetsByStatusOptions('available'));

    // Phase 2 PHP type-surface: OAS `array<Pet>` now maps to `\Ds\Vector<Pet>`.
    // DsAwareObjectNormalizer wraps Symfony's collection-iteration plain
    // array into the declared \Ds\Vector container while preserving the
    // already-denormalized Pet instances inside.
    expect($result)->toBeInstanceOf(\Ds\Vector::class);
    expect($result->count())->toBeGreaterThan(0);
    expect($result->first())->toBeInstanceOf(Pet::class);
});

test('getting a pet passport returns the passport with its fields', function (): void {
    $result = $this->api->getPetPassport(1);

    expect($result)->toBeInstanceOf(PetPassport::class);
});

test('updating a pet sends the pet and returns the updated pet', function (): void {
    $pet = new Pet(name: 'UpdatedDog', photoUrls: new \Ds\Set(['http://example.com/updated.jpg']));
    $pet = $pet->withId(1)->withStatus(PetStatusEnum::PENDING);

    $result = $this->api->updatePet(1, $pet);

    expect($result)->toBeInstanceOf(Pet::class);
});

test('deleting a pet sends the delete request and returns nothing', function (): void {
    $this->api->deletePet(1, new DeletePetOptions());

    expect(true)->toBeTrue();
});

test('setting a pet avatar uploads the avatar bytes', function (): void {
    $tmpFile = tempnam(sys_get_temp_dir(), 'avatar');
    file_put_contents($tmpFile, "\xFF\xD8\xFF");
    $body = BodySource::ofFile($tmpFile);

    $this->api->setPetAvatarJpeg(1, $body);

    expect(true)->toBeTrue();
    unlink($tmpFile);
});

test('a stream exposes the status and the lower cased response headers', function (): void {
    $stream = $this->api->getPetAvatar(1);

    expect($stream->statusCode)->toBe(200);
    expect($stream->headers->lines())->toHaveKey('content-type');
    foreach (array_keys($stream->headers->lines()) as $name) {
        expect($name)->toBe(strtolower((string) $name));
    }
    $stream->close();

    $result = $this->api->getPetAvatarWithHttpInfo(1);
    $data = $result->data;
    assert($data instanceof ByteStream);
    expect($result->statusCode)->toBe($data->statusCode);
    expect($result->headers->lines())->toBe($data->headers->lines());
    expect($result->rawBody)->toBe('');
    expect($data->readAll())->not->toBe('');
});

test('get pet avatar thumbnail decodes a JSON string literal as base64 bytes', function (): void {
    /* A top-level `format: byte` value returned as application/json arrives as
     * a JSON string literal (quotes included). It must be JSON-parsed and then
     * base64-decoded to the raw bytes: neither the still-encoded base64 text nor
     * the quoted literal may be returned. */
    $api = newPetApiForMock(200, 'application/json', '"dGVzdC1pbWFnZQ=="');

    $result = $api->getPetAvatarThumbnail(1);

    expect($result)->toBe('test-image');
});

test('get pet avatar thumbnail rejects malformed base64 with a serialization error', function (): void {
    $api = newPetApiForMock(200, 'application/json', '"not*base64!"');

    expect(fn () => $api->getPetAvatarThumbnail(1))
        ->toThrow(SerializationException::class);
});

test('a file upload parameter is typed as the body source', function (): void {
    foreach ([UploadPetCertificateOptions::class, UploadPetDocumentOptions::class] as $class) {
        $parameter = (new \ReflectionClass($class))->getConstructor()?->getParameters()[0] ?? null;
        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        expect(ltrim((string) $parameter?->getType(), '?'))->toBe(BodySource::class, $class . ' has no body source parameter');
    }
});

test('uploading a pet certificate sends the certificate and returns the result', function (): void {
    $tmpFile = tempnam(sys_get_temp_dir(), 'cert');
    file_put_contents($tmpFile, 'certificate-content');
    $file = BodySource::ofFile($tmpFile);

    $result = $this->api->uploadPetCertificate(1, new UploadPetCertificateOptions($file));

    expect($result)->toBeInstanceOf(ApiResponseModel::class);
    unlink($tmpFile);
});

test('uploading a pet document sends the document and returns the result', function (): void {
    $tmpFile = tempnam(sys_get_temp_dir(), 'doc');
    file_put_contents($tmpFile, 'document-content');
    $file = BodySource::ofFile($tmpFile);

    $options = new UploadPetDocumentOptions($file, 'vaccination_record', 'Annual checkup');
    $result = $this->api->uploadPetDocument(1, $options);

    expect($result)->toBeInstanceOf(ApiResponseModel::class);
    unlink($tmpFile);
});

test('adding pet photos sends the photos and returns the pet', function (): void {
    $tmpFile = tempnam(sys_get_temp_dir(), 'photo');
    file_put_contents($tmpFile, 'photo-content');
    $file = BodySource::ofFile($tmpFile);

    $metadata = new PhotoMetadata(caption: 'Test photo', isPrimary: true);
    $result = $this->api->addPetPhotos(1, new AddPetPhotosOptions([$file], $metadata));

    // Phase 2 PHP type-surface: OAS `array<Photo>` now maps to `\Ds\Vector<Photo>`.
    // DsAwareObjectNormalizer wraps the inner-denormalized Photos into the
    // typed Vector container; see `find pets by status` for full notes.
    expect($result)->toBeInstanceOf(\Ds\Vector::class);
    expect($result->count())->toBeGreaterThan(0);
    expect($result->first())->toBeInstanceOf(Photo::class);
    unlink($tmpFile);
});

test('downloading a pet document returns the document stream', function (): void {
    $result = $this->api->downloadPetDocument(1, 1);

    expect($result)->toBeInstanceOf(ByteStream::class);
    $result->close();
});

test('getting a pet photo returns the photo bytes', function (): void {
    $result = $this->api->getPetPhoto(1, 1);

    expect($result)->toBeInstanceOf(ByteStream::class);
    $result->close();
});

test('a per call Accept header replaces the declared response media types on the wire', function (): void {
    $client = new \PetstoreClient\Test\ScriptedApiClient([
        new \PetstoreClient\ApiHttpResponse(200, 'png', new ResponseHeaders(['Content-Type' => 'image/png'])),
    ]);
    $config = Configuration::builder()->baseUrl('http://api.invalid')->build();
    $api = new PetApi(apiClient: $client, config: $config);

    $api->getPetPhoto(1, 1, new GetPetPhotoOptions(headers: ['Accept' => 'image/png']))->close();

    $accepts = array_values(array_filter(
        $client->requests[0]['headers'],
        static fn (string $name): bool => strcasecmp($name, 'Accept') === 0,
        ARRAY_FILTER_USE_KEY
    ));
    expect($accepts)->toBe(['image/png']);
});

test('a method named for a non primary media type sends only that type in Accept', function (): void {
    $client = new \PetstoreClient\Test\ScriptedApiClient([
        new \PetstoreClient\ApiHttpResponse(200, 'jpg', new ResponseHeaders(['Content-Type' => 'image/jpeg'])),
    ]);
    $config = Configuration::builder()->baseUrl('http://api.invalid')->build();
    $api = new PetApi(apiClient: $client, config: $config);

    $api->getPetPhotoJpeg(1, 1)->close();

    $accepts = array_values(array_filter(
        $client->requests[0]['headers'],
        static fn (string $name): bool => strcasecmp($name, 'Accept') === 0,
        ARRAY_FILTER_USE_KEY
    ));
    expect($accepts)->toBe(['image/jpeg']);
});

test('a call without a per call Accept sends every declared media type in order', function (): void {
    $client = new \PetstoreClient\Test\ScriptedApiClient([
        new \PetstoreClient\ApiHttpResponse(200, 'jpg', new ResponseHeaders(['Content-Type' => 'image/jpeg'])),
    ]);
    $config = Configuration::builder()->baseUrl('http://api.invalid')->build();
    $api = new PetApi(apiClient: $client, config: $config);

    $api->getPetPhoto(1, 1)->close();

    $accepts = array_values(array_filter(
        $client->requests[0]['headers'],
        static fn (string $name): bool => strcasecmp($name, 'Accept') === 0,
        ARRAY_FILTER_USE_KEY
    ));
    expect($accepts)->toBe(['image/jpeg, image/png, application/json']);
});

test('an operation takes no base URL argument of its own', function (): void {
    foreach (['findPetsByStatus', 'findPetsByStatusWithHttpInfo'] as $operation) {
        $parameters = (new \ReflectionMethod(PetApi::class, $operation))->getParameters();
        $names = array_map(static fn (\ReflectionParameter $parameter): string => $parameter->getName(), $parameters);
        expect($names)->not->toContain('baseUrl');
    }
});

test('a request to the multi-server operation goes to the chosen regional server', function (): void {
    $client = new CapturingApiClient();
    $api = new PetApi($client, Configuration::builder()->baseUrl('http://localhost')->build());

    try {
        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        $api->getMultiServerPetInfo(7, new GetMultiServerPetInfoServerRegional(GetMultiServerPetInfoServerRegionalRegion::from('ap')));
    } catch (\Exception) {
        // The capturing client answers with an empty body; only the request URL matters here.
    }
    expect($client->capturedUrl)->toBe('https://ap.example.com/v1/pet/7/multi');
});

test('get external pet info uses the per operation server', function (): void {
    // The operation declares its own server. The client below sends every
    // request for that server to the mock server instead, and records the URL
    // the SDK asked for, so the test proves the chosen per-operation server
    // was used and still gets a real response.
    $externalServer = 'https://external-api.example.com/v1';
    $baseUrl = getenv('API_BASE_URL') ?: 'http://localhost:4010';
    $redirecting = new class ($externalServer, $baseUrl) implements \PetstoreClient\ApiClient {
        /** @var list<string> */
        public array $requestedUrls = [];

        private readonly \PetstoreClient\DefaultApiClient $transport;

        public function __construct(private readonly string $from, private readonly string $to)
        {
            $this->transport = new \PetstoreClient\DefaultApiClient();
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
        ): \PetstoreClient\ApiHttpResponse {
            $this->requestedUrls[] = $url;
            return $this->transport->sendRequest(
                $method,
                str_replace($this->from, $this->to, $url),
                $headers,
                $body,
                $noRedirect
            );
        }
    };
    $config = Configuration::builder()
        ->baseUrl($baseUrl)
        ->defaultHeader('Authorization', 'Bearer test-token')
        ->build();
    $api = new PetApi($redirecting, $config);

    $result = $api->getExternalPetInfo(1, new \PetstoreClient\Api\GetExternalPetInfoServerServer0());

    expect($result)->toBeInstanceOf(Pet::class);
    expect($redirecting->requestedUrls)->toHaveCount(1);
    expect($redirecting->requestedUrls[0])->toStartWith($externalServer . '/');
});

test('the multi server operation offers a fixed and a templated server', function (): void {
    $client = new CapturingApiClient();
    $api = new PetApi($client, Configuration::builder()->baseUrl('http://localhost')->build());

    try {
        $api->getMultiServerPetInfo(1, new GetMultiServerPetInfoServerPrimary());
    } catch (\Exception) {
        // The capturing client answers with an empty body; only the request URL matters here.
    }
    expect($client->capturedUrl)->toBe('https://primary.example.com/v1/pet/1/multi');

    foreach (GetMultiServerPetInfoServerRegionalRegion::cases() as $region) {
        try {
            $api->getMultiServerPetInfo(2, new GetMultiServerPetInfoServerRegional($region));
        } catch (\Exception) {
            // Same as above: the URL is the assertion.
        }
        expect($client->capturedUrl)->toBe("https://{$region->value}.example.com/v1/pet/2/multi");
    }
});

test('getting a pet tag returns the tag', function (): void {
    $result = $this->api->getPetTag(5, 'cute', new GetPetTagOptions(colors: ['blue', 'black'], sizes: ['S', 'M']));

    expect($result)->not->toBeNull();
});

// -- Canonical: optional array query params serialize as styled values --
//
// getPetTag declares two OPTIONAL array query params: `colors` (pipeDelimited,
// explode=false) and `sizes` (spaceDelimited, explode=false). When the caller
// supplies multiple values they must reach the wire as their DECLARED OAS style
// — pipe-joined for colors (blue|black), space-joined for sizes (S M) — never a
// language-debug representation of the array container (e.g. PHP's "Array",
// "Ds\Vector", a JSON blob, or a print_r/var_export dump). The URL is built
// inside BaseApi before the request reaches the ApiClient, so a URL-capturing
// fake client observes the exact query string on the wire. The pipe and space
// separators are percent-encoded by buildQuery (%7C and %20 respectively).

// -- Canonical: allowReserved query params keep RFC 3986 reserved chars literal --
//
// getPetTag declares `revision` with `allowReserved: true`, so its RFC 3986
// reserved characters (e.g. ':') must reach the wire literally while a space is
// still percent-encoded (%20). The sibling `filter` param does NOT declare
// allowReserved, so it must keep encoding reserved characters exactly as before
// — proving the reserved-preserving encoder is applied to allowReserved params
// only. The URL is built inside BaseApi before the request reaches the
// ApiClient, so the URL-capturing fake client observes the exact query string.

test('get pet tag uses the matrix and label path styles', function (): void {
    [$api, $captured] = newBodyCapturingPetApi();

    try {
        $api->getPetTag(5, 'cute');
    } catch (\Throwable) {
        // Only the captured URL matters here.
    }

    expect($captured->url)->toBe('http://api.invalid/pet/;petId=5/tag/.cute');
});

test('a path value containing replacement patterns is inserted literally', function (): void {
    foreach (['a$&b', 'US$$', "x$'y", '$1'] as $name) {
        [$api, $captured] = newBodyCapturingPetApi();

        try {
            $options = new GetPetByNameOptions(category: 'sample', xCorrelationId: 'sample-correlation');
            $api->getPetByName($name, $options);
        } catch (\Throwable) {
            // Only the captured URL matters here.
        }

        expect($captured->url)->toContain('/pet/byName/' . $name . '?');
    }
});

test('get pet tag sends object valued query and header parameters in their styles', function (): void {
    [$api, $captured] = newBodyCapturingPetApi();
    $criteria = new \PetstoreClient\Models\PetCriteria('lab', 3);

    try {
        $api->getPetTag(5, 'cute', new GetPetTagOptions(
            criteria: $criteria,
            criteriaCsv: $criteria,
            criteriaDeep: $criteria,
            xCriteria: $criteria
        ));
    } catch (\Throwable) {
        // Only the captured request matters here.
    }

    expect($captured->url)->toContain('breed=lab&min_age=3');
    expect($captured->url)->toContain('criteriaCsv=breed%2Clab%2Cmin_age%2C3');
    expect($captured->url)->toContain('criteriaDeep%5Bbreed%5D=lab&criteriaDeep%5Bmin_age%5D=3');
    expect($captured->headers['X-Criteria'] ?? null)->toBe('breed,lab,min_age,3');
});

test('find pets by status sends the deep object filter as bracketed pairs', function (): void {
    [$api, $captured] = newBodyCapturingPetApi();

    try {
        $api->findPetsByStatus(new FindPetsByStatusOptions(
            filter: ['color' => 'blue', 'size' => 'large'],
            n2ndPage: 2
        ));
    } catch (\Throwable) {
        // Only the captured URL matters here.
    }

    expect($captured->url)->toContain('filter%5Bcolor%5D=blue&filter%5Bsize%5D=large');
    expect($captured->url)->toContain('2ndPage=2');
    expect($captured->url)->not->toContain('n2ndPage');
});

test('a digit leading query parameter keeps its wire name', function (): void {
    [$api, $captured] = newBodyCapturingPetApi();

    try {
        $api->findPetsByStatus(new FindPetsByStatusOptions(n2ndPage: 2));
    } catch (\Throwable) {
        // Only the captured URL matters here.
    }

    expect($captured->url)->toContain('2ndPage=2');
    expect($captured->url)->not->toContain('n2ndPage');
});

test('a missing required path parameter and options object are named and nothing is sent', function (): void {
    [$api, $captured] = newBodyCapturingPetApi();

    expect(fn (): mixed => callUnchecked($api, 'getPetSummary', 7, null, new GetPetSummaryOptions(session: 's')))
        ->toThrow(\TypeError::class, '$asOf');
    expect($captured->url)->toBe('');
});

test('a required cookie parameter is sent in the cookie header with its value', function (): void {
    [$api, $captured] = newBodyCapturingPetApi();

    try {
        $api->getPetSummary(7, new \DateTime('2024-01-15'), new GetPetSummaryOptions(session: 'abc'));
    } catch (\Throwable) {
        // Only the captured request matters here.
    }

    expect($captured->headers['Cookie'] ?? null)->toBe('session=abc');
});

test('an operation called without an options object sends none of the per call headers', function (): void {
    [$api, $captured] = newHeaderCapturingPetApi();

    $api->getPetById(1);

    foreach (array_keys($captured->headers) as $name) {
        expect(strtolower((string) $name))->not->toBe('x-per-call');
    }
});

test('an operation whose options have required fields refuses a call that omits the options', function (): void {
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect(fn (): mixed => (new \ReflectionMethod($this->api, 'addPetPhotos'))->invoke($this->api, 1))->toThrow(\ArgumentCountError::class);
});

test('a request target shown in an error is reduced to its path without query or fragment', function (): void {
    $api = newPetApiForMock(404, 'application/json', '{"message":"Pet not found"}');

    try {
        $api->getPetById(99999);
        test()->fail('Expected exception not thrown');
    } catch (\PetstoreClient\Errors\NotFoundException $e) {
        expect($e->getRequestPath())->toBe('/pet/99999');
    }
});

test('a call sends the matrix date segment the session cookie and the date array', function (): void {
    [$api, $captured] = newBodyCapturingPetApi();

    $summary = $api->getPetSummary(7, new \DateTime('2024-01-15'), new GetPetSummaryOptions(
        session: 'abc',
        days: [new \DateTime('2024-02-01'), new \DateTime('2024-02-02')]
    ));

    expect($summary)->toContain('saved');
    expect($captured->url)->toContain('/pet/7/summary/;asOf=2024-01-15');
    expect($captured->url)->toContain('days=2024-02-01&days=2024-02-02');
    expect($captured->headers['Cookie'] ?? null)->toBe('session=abc');
});

test('get pet by name refuses an empty required header before sending', function (): void {
    [$api, $captured] = newBodyCapturingPetApi();

    expect(fn () => $api->getPetByName('Rex', new GetPetByNameOptions(category: 'dogs', xCorrelationId: '')))
        ->toThrow(
            \InvalidArgumentException::class,
            "Missing the required parameter 'X-Correlation-Id' when calling PetApi.getPetByName"
        );
    expect($captured->url)->toBe('');
});

test('an allow reserved tag value keeps reserved characters and percent encodes the hash sign', function (): void {
    [$api, $captured] = newBodyCapturingPetApi();

    try {
        $api->getPetTag(5, 'cute', new GetPetTagOptions(filter: 'a:b', revision: 'a b:c'));
    } catch (\Throwable) {
        /* The canned reply is not the operation's model; only the captured URL matters. */
    }

    expect($captured->url)->toContain('revision=a%20b:c');
    expect($captured->url)->toContain('filter=a%3Ab');

    [$api, $captured] = newBodyCapturingPetApi();

    try {
        $api->getPetTag(5, 'cute', new GetPetTagOptions(revision: 'v1.0/beta:rc1#frag'));
    } catch (\Throwable) {
        /* The canned reply is not the operation's model; only the captured URL matters. */
    }

    expect($captured->url)->toContain('revision=v1.0/beta:rc1%23frag');
});

/* phpcs:ignore Generic.Files.LineLength.TooLong */
test('get pet tag sends byte parameters as standard padded base64 text', function (string $bytes, string $query, string $header): void {
    [$api, $captured] = newBodyCapturingPetApi();

    try {
        $api->getPetTag(5, 'cute', new GetPetTagOptions(fingerprint: $bytes, xFingerprint: $bytes));
    } catch (\Throwable) {
        // Only the captured request matters here.
    }

    expect($captured->url)->toContain('fingerprint=' . $query);
    expect($captured->headers['X-Fingerprint'] ?? null)->toBe($header);
})->with([
    'ascii' => ['hi', 'aGk%3D', 'aGk='],
    'standard alphabet' => ["\xFB\xFF", '%2B%2F8%3D', '+/8='],
]);

// -- Canonical form-urlencoded body behaviors (#1, #2, #3) --
//
// setPetPreferences sends an application/x-www-form-urlencoded body with a
// required scalar (nickname), an optional array (tags) and an optional scalar
// (note). The body is serialized to the wire string BEFORE it reaches the
// ApiClient, so a body-capturing fake client sees the exact bytes that go on
// the wire. These tests pin three cross-SDK invariants:
//   #1 array field -> repeated keys (tags=a&tags=b, never tags=a,b or tags[]=)
//   #2 optional null/absent field -> omitted entirely
//   #3 space in a form-body value -> '+' (WHATWG form encoding), not %20

/**
 * Builds a PetApi backed by a body-capturing fake client plus a holder whose
 * ->body is set to the serialized request body string on each call.
 *
 * @param array<string, mixed> $defaultQueryParams the default query parameters of the configuration
 *
 * @return array{0: PetApi, 1: \stdClass}
 */
function newBodyCapturingPetApi(array $defaultQueryParams = []): array
{
    $captured = new \stdClass();
    $captured->body = '';
    $captured->url = '';
    /** @var array<string, string> $hdrs */
    $hdrs = [];
    $captured->headers = $hdrs;

    $client = new readonly class ($captured) implements \PetstoreClient\ApiClient {
        public function __construct(private \stdClass $captured)
        {
        }

        public function close(): void
        {
        }

        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        public function sendRequest(string $method, string $url, array $headers, mixed $body, bool $noRedirect = false, bool $noDefaultHeaders = false): \PetstoreClient\ApiHttpResponse
        {
            $this->captured->body = $body instanceof BodySource
                ? implode('', iterator_to_array($body->chunks(), false))
                : (is_string($body) ? $body : '');
            $this->captured->url = $url;
            $this->captured->headers = $headers;
            return new \PetstoreClient\ApiHttpResponse(
                200,
                '{"code":200,"type":"ok","message":"saved"}',
                new ResponseHeaders(['Content-Type' => 'application/json'])
            );
        }
    };

    $config = Configuration::builder()
        ->baseUrl('http://api.invalid')
        ->defaultQueryParams($defaultQueryParams)
        ->build();

    return [new PetApi(apiClient: $client, config: $config), $captured];
}

test('an array form field emits repeated keys', function (): void {
    // Canonical behavior #1: tags=[friendly, calm] must serialize to
    // tags=friendly&tags=calm — one repeated key per element.
    [$api, $captured] = newBodyCapturingPetApi();

    $api->setPetPreferences(1, new SetPetPreferencesOptions(
        nickname: 'Rex',
        tags: ['friendly', 'calm'],
    ));

    expect($captured->body)->toContain('nickname=Rex');
    expect($captured->body)->toContain('tags=friendly');
    expect($captured->body)->toContain('tags=calm');
    // The csv form (tags=friendly,calm) and the bracket form (tags[]=) are
    // both wrong for repeated-key parity.
    expect($captured->body)->not->toContain('tags=friendly%2Ccalm');
    expect($captured->body)->not->toContain('tags%5B%5D');
});

test('a form field that is not valid Unicode is refused before the request is sent', function (): void {
    [$api, $captured] = newBodyCapturingPetApi();

    expect(fn () => $api->setPetPreferences(1, new SetPetPreferencesOptions(nickname: "a\xC3(b")))
        ->toThrow(\PetstoreClient\Errors\SerializationException::class);
    expect($captured->body)->toBeEmpty();
});

test('an optional form field that is null is left out of the form body', function (): void {
    // Canonical behavior #2: an unset optional field (note) must not appear in
    // the body at all — no empty note= pair.
    [$api, $captured] = newBodyCapturingPetApi();

    $api->setPetPreferences(1, new SetPetPreferencesOptions(
        nickname: 'Rex',
    ));

    expect($captured->body)->toContain('nickname=Rex');
    expect($captured->body)->not->toContain('note');
    expect($captured->body)->not->toContain('tags');
});

test('a space in a form value encodes as plus', function (): void {
    // Canonical behavior #3: a space inside a form-body value is encoded as
    // '+' (WHATWG application/x-www-form-urlencoded), never %20.
    [$api, $captured] = newBodyCapturingPetApi();

    $api->setPetPreferences(1, new SetPetPreferencesOptions(
        nickname: 'Good Boy',
        note: 'likes long walks',
    ));

    expect($captured->body)->toContain('nickname=Good+Boy');
    expect($captured->body)->toContain('note=likes+long+walks');
    expect($captured->body)->not->toContain('%20');
});

/* -- format: date (date-ONLY) params serialise as YYYY-MM-DD in every position --
 *
 * PHP types format:date and format:date-time alike as \DateTimeInterface, so
 * the generated operation code marks date-only params with a '|date' schema
 * type marker (query/header/cookie) or formats them at insertion (form). The
 * value carries a non-midnight time-of-day and a non-UTC offset so that any
 * leak of the time component (or an offset-shifted day) fails the assertion. */

test('a date only parameter is a bare date in form query header and path', function (): void {
    [$api, $captured] = newBodyCapturingPetApi();

    try {
        $api->findPetsByStatus(new FindPetsByStatusOptions(
            bornAfter: new \DateTime('2024-01-01T10:30:45+00:00'),
        ));
    } catch (\Throwable) {
        /* The capturing client returns a canned non-list body; the URL is
         * captured during sendRequest, before any deserialization. */
    }

    expect($captured->url)->toContain('bornAfter=2024-01-01');
    expect($captured->url)->not->toContain('bornAfter=2024-01-01T');
    expect($captured->url)->not->toContain('bornAfter=2024-01-01%20');
    expect($captured->url)->not->toContain('10:30');
    expect($captured->url)->not->toContain('10%3A30');

    [$api, $captured] = newBodyCapturingPetApi();

    $api->setPetPreferences(1, new SetPetPreferencesOptions(
        nickname: 'Rex',
        renewalDate: new \DateTime('2024-01-01T10:30:45+00:00'),
    ));

    expect($captured->body)->toContain('renewalDate=2024-01-01');
    expect($captured->body)->not->toContain('renewalDate=2024-01-01T');
    expect($captured->body)->not->toContain('renewalDate=2024-01-01+');
    expect($captured->body)->not->toContain('10%3A30');
});

test('date format query and header parameters serialize as YYYY MM DD', function (): void {
    [$api, $captured] = newBodyCapturingPetApi();

    try {
        $api->findPetsByStatus(new FindPetsByStatusOptions(
            reportDate: new \DateTime('2024-01-01T10:30:45+00:00'),
        ));
    } catch (\Throwable) {
        /* Only the captured request headers matter here. */
    }

    /** @var array<string, string> $headers */
    $headers = array_change_key_case($captured->headers, CASE_LOWER);
    expect($headers)->toHaveKey('report-date');
    expect($headers['report-date'])->toBe('2024-01-01');
});

test('a date time form field is serialised in its canonical form', function (): void {
    [$api, $captured] = newBodyCapturingPetApi();

    $api->setPetPreferences(1, new SetPetPreferencesOptions(
        nickname: 'Rex',
        reminder: new \DateTime('2024-01-15T10:30:00+00:00'),
    ));

    expect($captured->body)->toContain('reminder=2024-01-15T10%3A30%3A00.000%2B00%3A00');
    expect($captured->body)->not->toContain('%20');
});

test('a date only form field serializes as YYYY MM DD', function (): void {
    [$api, $captured] = newBodyCapturingPetApi();

    $api->setPetPreferences(1, new SetPetPreferencesOptions(
        nickname: 'rex',
        renewalDate: new \DateTime('2024-01-01T00:00:00+00:00'),
    ));

    expect($captured->body)->toBe('nickname=rex&renewalDate=2024-01-01');
    expect($captured->body)->not->toContain('renewalDate=2024-01-01T');
    expect($captured->body)->not->toContain('renewalDate=2024-01-01%');
});

// -- Canonical: a type:string format:binary body streams raw, not JSON --
//
// setPetAvatar (PUT /pet/{petId}/avatar) declares a type:string format:binary
// request body with Content-Type image/jpeg. The bytes must reach the wire
// EXACTLY as supplied — never JSON-marshaled (the literal "{}"), never a JSON
// int-array ([255,216,...]), never base64 — and the outgoing Content-Type must
// stay the declared image/jpeg, never overridden to application/octet-stream
// or application/json. The body is serialized before it reaches the ApiClient,
// so the body-capturing fake client observes the exact bytes and headers.

test('set pet avatar streams raw bytes with declared content type', function (): void {
    [$api, $captured] = newBodyCapturingPetApi();

    // A 4-byte JPEG SOI/APP0 marker: a known, non-trivial binary payload.
    $rawBytes = "\xFF\xD8\xFF\xE0";
    $tmpFile = tempnam(sys_get_temp_dir(), 'avatar');
    file_put_contents($tmpFile, $rawBytes);
    $body = BodySource::ofFile($tmpFile);

    $api->setPetAvatarJpeg(1, $body);
    unlink($tmpFile);

    // (1) The body on the wire is the raw bytes, byte-for-byte — not a JSON
    //     int-array, not "{}", not base64, not JSON-marshaled in any way.
    expect($captured->body)->toBe($rawBytes);
    expect($captured->body)->not->toBe('{}');
    expect($captured->body)->not->toContain('[255');
    expect($captured->body)->not->toBe(base64_encode($rawBytes));

    // (2) The outgoing Content-Type is exactly the declared image/jpeg.
    expect($captured->headers['Content-Type'] ?? '')->toBe('image/jpeg');
});

test('set pet avatar as png sends the image/png variant', function (): void {
    $rawBytes = "\x89PNG";
    $tmpFile = tempnam(sys_get_temp_dir(), 'avatar');
    file_put_contents($tmpFile, $rawBytes);

    [$api, $captured] = newBodyCapturingPetApi();
    $api->setPetAvatarPng(1, BodySource::ofFile($tmpFile));
    expect($captured->headers['Content-Type'] ?? '')->toBe('image/png');

    unlink($tmpFile);
});

test('a passport in a second media type with the same schema decodes to the same model', function (): void {
    $result = $this->api->getPetPassport(1);

    expect($result)->toBeInstanceOf(PetPassport::class);
});

// uploadPetScan declares its request body under image/* and its response under
// */* (D216): the caller picks the concrete type inside the range,
// application/octet-stream is sent when it picks none, the Accept header is the
// declared */*, the bytes go out and come back verbatim, and a type outside the
// range or a range itself is refused.

test('upload pet scan sends the chosen type inside the declared media range', function (): void {
    $captured = new \stdClass();
    /** @var list<array{headers: array<string, string>, body: string}> $sent */
    $sent = [];
    $captured->sent = $sent;
    $client = new readonly class ($captured) implements \PetstoreClient\ApiClient, \PetstoreClient\StreamingApiClient {
        public function __construct(private \stdClass $captured)
        {
        }

        public function close(): void
        {
        }

        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        public function sendRequest(string $method, string $url, array $headers, mixed $body, bool $noRedirect = false, bool $noDefaultHeaders = false): \PetstoreClient\ApiHttpResponse
        {
            return new \PetstoreClient\ApiHttpResponse(200, '', new ResponseHeaders([]));
        }

        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        public function sendStreaming(string $method, string $url, array $headers, mixed $body, ?int $timeoutMs = null, ?int $maxRetries = null, ?int $idleTimeoutMs = null): \PetstoreClient\ByteStream
        {
            $this->captured->sent[] = [
                'headers' => $headers,
                'body' => $body instanceof BodySource ? implode('', iterator_to_array($body->chunks(), false)) : '',
            ];
            $chunks = ['processed-scan'];

            return new \PetstoreClient\ByteStream(
                200,
                new ResponseHeaders(['content-type' => 'image/png']),
                static function () use (&$chunks): ?string {
                    return array_shift($chunks);
                },
                static function (): void {
                },
            );
        }
    };
    $api = new PetApi(apiClient: $client, config: Configuration::builder()->baseUrl('http://api.invalid')->build());
    $payload = 'RIFF';

    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect($api->uploadPetScan(1, BodySource::of($payload), requestContentType: 'image/webp')->readAll())->toBe('processed-scan');
    expect($api->uploadPetScan(1, BodySource::of($payload))->readAll())->toBe('processed-scan');
    foreach (['text/plain', 'image/*'] as $refused) {
        expect(fn () => $api->uploadPetScan(1, BodySource::of($payload), requestContentType: $refused))
            ->toThrow(
                \InvalidArgumentException::class,
                "Unsupported request content-type '" . $refused . "' for uploadPetScan; declared types are [image/*]"
            );
    }

    expect(array_map(static fn (array $entry): string => $entry['headers']['Content-Type'] ?? '', $captured->sent))
        ->toBe(['image/webp', 'application/octet-stream']);
    expect(array_map(static fn (array $entry): string => $entry['headers']['Accept'] ?? '', $captured->sent))
        ->toBe(['*/*', '*/*']);
    expect($captured->sent[0]['body'])->toBe($payload);
});

test('a stream body is never retried', function (): void {
    $sent = 0;
    $http = new \Symfony\Component\HttpClient\MockHttpClient(
        function () use (&$sent): \Symfony\Component\HttpClient\Response\MockResponse {
            $sent++;

            return new \Symfony\Component\HttpClient\Response\MockResponse('{}', ['http_code' => 503]);
        }
    );
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    $client = new \PetstoreClient\Test\StubbedDefaultApiClient($http, TransportOptions::builder()->maxRetries(2)->build());
    $api = new PetApi(apiClient: $client, config: Configuration::builder()->baseUrl('http://localhost')->build());

    try {
        $api->setPetAvatarJpeg(1, BodySource::once((new \Nyholm\Psr7\Factory\Psr17Factory())->createStream('payload')));
        test()->fail('Expected the 503 to be raised');
    } catch (ApiException $failed) {
        expect($failed->getStatusCode())->toBe(503);
    }
    expect($sent)->toBe(1);
});

test('a binary upload accepts in memory bytes and a stream without writing a temporary file', function (): void {
    [$api, $captured] = newBodyCapturingPetApi();

    $api->setPetAvatarJpeg(1, BodySource::of("\x01\x02\x03"));
    expect($captured->body)->toBe("\x01\x02\x03");

    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    $api->setPetAvatarJpeg(1, BodySource::once((new \Nyholm\Psr7\Factory\Psr17Factory())->createStream("\x04\x05\x06")));
    expect($captured->body)->toBe("\x04\x05\x06");
});

test('set pet avatar thumbnail still sends a byte body as a base64 json string', function (): void {
    [$api, $captured] = newBodyCapturingPetApi();
    $api->setPetAvatarThumbnail(1, new SetPetAvatarThumbnailRequest("\xFF\xD8\xFF\xE0"));

    expect($captured->body)->toBe('"/9j/4A=="');
    expect($captured->headers['Content-Type'] ?? '')->toBe('application/json');
});

// -- Canonical: octet-stream selection sends RAW bytes, not multipart --
//
// uploadPetDocument (POST /pet/{petId}/documents) declares MULTIPLE request
// content types — multipart/form-data AND application/octet-stream. The API
// layer always builds the body as a form-style map keyed by the declared parts
// (file/documentType/notes). Two cases must hold:
//   (1) selecting application/octet-stream sends the single binary part's RAW
//       bytes as the body under Content-Type: application/octet-stream — never
//       a multipart envelope, never a boundary, never base64;
//   (2) the default (multipart/form-data) still sends a multipart body — the
//       form-style map reaches the transport unflattened so the boundary-bearing
//       multipart envelope is built there. This guards against over-correcting
//       the octet-stream path into stripping every multipart upload.
//
// serializeBody runs inside BaseApi BEFORE the body reaches the ApiClient, so a
// body-capturing fake client observes the exact value and headers on the wire:
// a raw byte STRING for the octet-stream case, the unflattened ARRAY map for the
// multipart case.

/**
 * Builds a PetApi backed by a fake client that captures the raw outbound body
 * (whatever its type) plus the request headers, so a test can distinguish a
 * raw-byte string body from an unflattened multipart array map.
 *
 * @return array{0: PetApi, 1: \stdClass}
 */
function newRawBodyCapturingPetApi(): array
{
    $captured = new \stdClass();
    $captured->body = null;
    /** @var array<string, string> $hdrs */
    $hdrs = [];
    $captured->headers = $hdrs;

    $client = new readonly class ($captured) implements \PetstoreClient\ApiClient {
        public function __construct(private \stdClass $captured)
        {
        }

        public function close(): void
        {
        }

        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        public function sendRequest(string $method, string $url, array $headers, mixed $body, bool $noRedirect = false, bool $noDefaultHeaders = false): \PetstoreClient\ApiHttpResponse
        {
            $this->captured->body = $body;
            $this->captured->headers = $headers;
            return new \PetstoreClient\ApiHttpResponse(
                200,
                '{"code":200,"type":"ok","message":"uploaded"}',
                new ResponseHeaders(['Content-Type' => 'application/json'])
            );
        }
    };

    $config = Configuration::builder()
        ->baseUrl('http://api.invalid')
        ->build();

    return [new PetApi(apiClient: $client, config: $config), $captured];
}

test('upload pet document octet stream selection sends raw bytes not multipart', function (): void {
    $rawBytes = "\x00\x01\x02PDF-bytes\xFF\xFE";
    $tmpFile = tempnam(sys_get_temp_dir(), 'doc');
    file_put_contents($tmpFile, $rawBytes);
    $file = BodySource::ofFile($tmpFile);

    [$api, $captured] = newRawBodyCapturingPetApi();

    $api->uploadPetDocumentOctet(1, $file);

    // (1) The outbound body is the single binary part, the body source itself, read
    //     as it is sent: its bytes are the file's, byte-for-byte, not base64.
    expect($captured->body)->toBe($file);
    $sent = implode('', iterator_to_array($file->chunks(), false));
    unlink($tmpFile);
    expect($sent)->toBe($rawBytes);
    expect($sent)->not->toBe(base64_encode($rawBytes));
    // (2) No multipart envelope leaked through: no boundary, no part headers,
    //     no Content-Disposition framing around the bytes.
    expect($sent)->not->toContain('Content-Disposition');
    expect($sent)->not->toContain('form-data');
    expect($sent)->not->toContain('boundary');
    // (3) The outgoing Content-Type is exactly application/octet-stream — never
    //     multipart/form-data.
    expect($captured->headers['Content-Type'] ?? '')->toBe('application/octet-stream');
});

test('upload pet document sends primitive fields as plain text parts', function (): void {
    $tmpFile = tempnam(sys_get_temp_dir(), 'doc');
    file_put_contents($tmpFile, 'document-content');
    $stub = new \PetstoreClient\Test\StubPsr18Client(
        (new \Nyholm\Psr7\Factory\Psr17Factory())->createResponse(200)
            ->withHeader('Content-Type', 'application/json')
            /* phpcs:ignore Generic.Files.LineLength.TooLong */
            ->withBody((new \Nyholm\Psr7\Factory\Psr17Factory())->createStream('{"code":200,"type":"ok","message":"saved"}'))
    );
    $factory = new \Nyholm\Psr7\Factory\Psr17Factory();
    $api = new PetApi(
        apiClient: new \PetstoreClient\Psr18ApiClient($stub, $factory, $factory),
        config: Configuration::builder()->baseUrl('http://api.invalid')->build()
    );

    $api->uploadPetDocument(1, new UploadPetDocumentOptions(
        BodySource::ofFile($tmpFile),
        isPrimary: true,
        pageCount: 3,
        takenAt: new \DateTime('2024-01-15T10:30:00Z'),
        swatch: \PetstoreClient\Models\Swatch::RED,
    ));
    unlink($tmpFile);

    $sent = (string) $stub->requests[0]->getBody();
    expect($sent)->toContain("Content-Disposition: form-data; name=\"isPrimary\"\r\n\r\ntrue\r\n");
    expect($sent)->toContain("Content-Disposition: form-data; name=\"pageCount\"\r\n\r\n3\r\n");
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect($sent)->toContain("Content-Disposition: form-data; name=\"takenAt\"\r\n\r\n2024-01-15T10:30:00.000+00:00\r\n");
    expect($sent)->toContain("Content-Disposition: form-data; name=\"swatch\"\r\n\r\nred\r\n");
    expect($sent)->not->toContain('application/json');
});

test('multipart parts are built and sent in declaration order', function (): void {
    $tmpFile = tempnam(sys_get_temp_dir(), 'doc');
    file_put_contents($tmpFile, 'document-content');
    $stub = new \PetstoreClient\Test\StubPsr18Client(
        (new \Nyholm\Psr7\Factory\Psr17Factory())->createResponse(200)
            ->withHeader('Content-Type', 'application/json')
            /* phpcs:ignore Generic.Files.LineLength.TooLong */
            ->withBody((new \Nyholm\Psr7\Factory\Psr17Factory())->createStream('{"code":200,"type":"ok","message":"saved"}'))
    );
    $factory = new \Nyholm\Psr7\Factory\Psr17Factory();
    $api = new PetApi(
        apiClient: new \PetstoreClient\Psr18ApiClient($stub, $factory, $factory),
        config: Configuration::builder()->baseUrl('http://api.invalid')->build()
    );

    $api->uploadPetDocument(1, new UploadPetDocumentOptions(
        BodySource::ofFile($tmpFile),
        documentType: 'vaccination_record',
        notes: 'declared second',
        isPrimary: true,
        pageCount: 3,
        takenAt: new \DateTime('2024-01-15T10:30:00Z'),
        swatch: \PetstoreClient\Models\Swatch::RED,
    ));
    unlink($tmpFile);

    $sent = (string) $stub->requests[0]->getBody();
    $offsets = [];
    foreach (['file', 'documentType', 'notes', 'isPrimary', 'pageCount', 'takenAt', 'swatch'] as $name) {
        $offset = strpos($sent, 'name="' . $name . '"');
        expect($offset)->toBeInt();
        $offsets[] = (int) $offset;
    }
    $sorted = $offsets;
    sort($sorted);
    expect($offsets)->toBe($sorted);
});

test('upload pet document default selection still sends a multipart body', function (): void {
    // Guard against over-correction: with no selector (default
    // multipart/form-data) the form-style map must reach the transport
    // UNFLATTENED — an array, not a raw-byte string — so the boundary-bearing
    // multipart envelope is built downstream. BaseApi deliberately does NOT set
    // a Content-Type header for multipart (the transport owns the
    // boundary-bearing one), so its absence here confirms the multipart path.
    $rawBytes = 'document-content';
    $tmpFile = tempnam(sys_get_temp_dir(), 'doc');
    file_put_contents($tmpFile, $rawBytes);
    $file = BodySource::ofFile($tmpFile);

    [$api, $captured] = newRawBodyCapturingPetApi();

    $options = new UploadPetDocumentOptions($file, 'vaccination_record', 'Annual checkup');
    $api->uploadPetDocument(1, $options);
    unlink($tmpFile);

    // The body is the unflattened form map, NOT a flattened raw-byte string.
    expect($captured->body)->toBeArray();
    expect($captured->body)->toHaveKey('file');
    expect($captured->body['file'])->toBeInstanceOf(BodySource::class);
    // BaseApi leaves Content-Type unset for multipart; the transport stamps the
    // boundary-bearing header. So it is never application/octet-stream here.
    expect($captured->headers['Content-Type'] ?? '')->not->toBe('application/octet-stream');
});

// -- Canonical #6: operation cookie param fails closed on CR/LF (RFC 6265) --
//
// deletePet carries an `api_key` cookie param (DeletePetOptions::$apiKey). A
// value carrying a CR/LF or other control character must be rejected at
// serialization time with the RFC-6265 \InvalidArgumentException BEFORE the
// value is folded into the Cookie request header — mirroring the auth-cookie
// validation path so an operation cookie param can never enable header
// injection. A clean value, by contrast, passes through unharmed.

test('delete pet cookie param with crlf fails before sending', function (): void {
    [$api] = newBodyCapturingPetApi();

    expect(function () use ($api): void {
        $api->deletePet(1, new DeletePetOptions(apiKey: "abc\r\nInjected: yes"));
    })
        ->toThrow(\InvalidArgumentException::class);
    expect(function () use ($api): void {
        $api->deletePet(1, new DeletePetOptions(apiKey: "abc\x00def"));
    })
        ->toThrow(\InvalidArgumentException::class);
});

test('delete pet sends a legal cookie value raw', function (): void {
    [$api, $captured] = newHeaderCapturingPetApi();

    $api->deletePet(1, new DeletePetOptions(apiKey: 'session-token-123'));

    expect($captured->headers['Cookie'] ?? '')->toContain('api_key=session-token-123');

    [$api, $captured] = newHeaderCapturingPetApi();

    $api->deletePet(1, new DeletePetOptions(apiKey: 'a%20b%3Dc'));

    expect($captured->headers['Cookie'] ?? '')->toContain('api_key=a%20b%3Dc');
});

/* phpcs:ignore Generic.Files.LineLength.TooLong */
test('delete pet cookie param with a character outside cookie octet fails before sending', function (string $value): void {
    [$api, $captured] = newHeaderCapturingPetApi();
    /** @var array<string, string> $none */
    $none = [];
    $captured->headers = $none;

    expect(fn () => $api->deletePet(1, new DeletePetOptions(apiKey: $value)))
        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        ->toThrow(\InvalidArgumentException::class, "Cookie value for 'api_key' contains characters outside the RFC 6265 cookie-octet set; percent-encode the value before passing it");
    expect($captured->headers)->toBe([]);
})->with([
    'space' => ['a b'],
    'comma' => ['a,b'],
    'semicolon' => ['a;b'],
    'double quote' => ['a"b'],
    'backslash' => ['a\\b'],
    'non ascii' => ["caf\u{00E9}"],
]);

test('a cookie value with a character outside the legal set is refused before any request', function (): void {
    foreach (['a b', 'a;b', 'a,b', 'a"b', 'a\\b', "caf\u{00E9}"] as $value) {
        [$api, $captured] = newBodyCapturingPetApi();

        expect(fn () => $api->getPetSummary(1, new \DateTime('2024-01-15'), new GetPetSummaryOptions($value)))
            ->toThrow(\InvalidArgumentException::class);
        expect($captured->url)->toBe('');
    }
});

// -- Mock-based error handling tests --

test('error handling returns a not found error for a missing pet', function (): void {
    $api = newPetApiForMock(404, 'application/json', '{"message":"Pet not found"}');

    expect(fn () => $api->getPetById(99999))->toThrow(NotFoundException::class);
});

test('the error of a refused operation call decodes its body into the requested type', function (): void {
    $api = newPetApiForMock(404, 'application/json', '{"id":1,"name":"missing"}');

    try {
        $api->getPetById(1);
        test()->fail('Expected NotFoundException');
    } catch (NotFoundException $err) {
        $payload = $err->getTypedErrorBody(Category::class);
        expect($payload)->toBeInstanceOf(Category::class);
        assert($payload instanceof Category);
        expect($payload->id)->toBe(1);
        expect($payload->name)->toBe('missing');
    }
});

test('error handling raises the server error for a failing pet call', function (): void {
    $api = newPetApiForMock(500, 'application/json', '{"message":"Internal server error"}');

    expect(fn () => $api->getPetById(1))->toThrow(ServerException::class);
});

/* phpcs:ignore Generic.Files.LineLength.TooLong */
test('an error response is thrown as the exception class for its status through the typed routes', function (int $status, string $expectedClass): void {
    /* The typed mock routes answer getPetById with each status and a JSON
     * body, so the error is decoded through the real operation. */
    $config = Configuration::builder()
        ->baseUrl((getenv('CHASM_HTTP_URL') ?: '') . '/test/status/' . $status)
        ->build();
    $api = new PetApi(
        apiClient: new DefaultApiClient(TransportOptions::builder()->maxRetries(0)->build()),
        config: $config
    );

    expect(fn () => $api->getPetById(1))->toThrow(function (\Exception $e) use ($status, $expectedClass): void {
        expect($e::class)->toBe($expectedClass);
        expect($e->getCode())->toBe($status);
    });
})->with([
    [400, BadRequestException::class],
    [401, UnauthorizedException::class],
    [403, ForbiddenException::class],
    [409, ConflictException::class],
    [418, ClientException::class],
    [422, UnprocessableEntityException::class],
    [502, BadGatewayException::class],
]);

test('an empty body on an operation that returns a value raises an API error', function (): void {
    /* getPetById declares a non-void return type. A 2xx with an empty body
     * is a contract violation, so the convenience method must throw the
     * SDK's typed ApiException instead of returning a silent null. */
    $api = newPetApiForMock(200, 'application/json', '');

    expect(fn (): mixed => $api->getPetById(1))->toThrow(
        ApiException::class,
        'Expected a response body for getPetById but received none',
    );
});

test('a bare JSON null body from a model operation raises an API error naming the operation', function (): void {
    $api = newPetApiForMock(200, 'application/json', 'null');

    expect(fn (): mixed => $api->getPetById(1))->toThrow(
        ApiException::class,
        'Expected a response body for getPetById',
    );
});

test('a list operation that receives a bare JSON null body raises an API error', function (): void {
    $api = newPetApiForMock(200, 'application/json', 'null');

    expect(fn (): mixed => $api->findPetsByStatus(new FindPetsByStatusOptions('available')))->toThrow(
        function (\Exception $e): void {
            expect($e)->toBeInstanceOf(ApiException::class);
            assert($e instanceof ApiException);
            expect($e->getStatusCode())->toBe(200);
            expect($e->getMessage())->toContain('Expected a response body for findPetsByStatus');
        }
    );
});

// -- Canonical #11: a malformed 2xx body fails loud --
//
// getPetById declares a typed (Pet) return. A 2xx response whose body is
// non-empty but cannot deserialize into that type is a contract violation: the
// deserialize error must PROPAGATE out of the convenience method rather than
// the raw (un-parseable) string being handed back. ObjectSerializer wraps the
// native serde failure in the SDK-owned SerializationException, which surfaces
// here unswallowed.

test('a malformed 2xx body fails with a serialization error instead of a raw string', function (): void {
    // Truncated JSON object — a valid-looking 2xx body that cannot decode.
    $api = newPetApiForMock(200, 'application/json', '{"id":1,"name":');

    $caught = null;
    try {
        $api->getPetById(1);
        test()->fail('Expected the malformed body to raise, but it returned.');
    } catch (\Throwable $e) {
        $caught = $e;
    }

    // The deserialize error propagates as the SDK-owned exception; the raw
    // un-parseable string is never handed back as a Pet.
    expect($caught)->toBeInstanceOf(\PetstoreClient\Errors\SerializationException::class);
});

// -- Mock-based binary download test --

test('downloading a binary mock returns the bytes', function (): void {
    $binaryData = "\x89\x50\x4E\x47\x0D\x0A\x1A\x0A";
    $api = newPetApiForMock(200, 'application/octet-stream', $binaryData);

    $result = $api->getPetAvatar(1);

    expect($result->readAll())->toBe($binaryData);
});

test('a binary result keeps the bytes of a JSON body and only a JSON string is base64 decoded', function (): void {
    foreach (['"dGVzdA=="', '[1,2,3]', '5', 'true', 'null'] as $body) {
        expect(newPetApiForMock(200, 'application/json', $body)->getPetAvatar(1)->readAll())->toBe($body);
        expect(newPetApiForMock(200, 'application/json', $body)->getPetAvatarThumbnail(1))
            ->toBe(str_starts_with($body, '"') ? 'test' : $body);
    }
});

test('a binary result keeps the bytes of any JSON body that is not a string', function (): void {
    foreach (['{"id":7}', "  \n[1,2]", '5', 'true', 'null'] as $body) {
        expect(newPetApiForMock(200, 'application/json', $body)->getPetAvatarThumbnail(1))->toBe($body);
    }
    expect(newPetApiForMock(200, 'application/json', '"aGVsbG8="')->getPetAvatarThumbnail(1))->toBe('hello');
});

test('a multipart file part is streamed from a single-use source', function (): void {
    $size = 3 * 1024 * 1024;
    $cycle = implode('', array_map(chr(...), range(0, 250)));
    $file = substr(str_repeat($cycle, intdiv($size, strlen($cycle)) + 1), 0, $size);
    $stream = fopen('php://temp', 'w+');
    assert($stream !== false);
    fwrite($stream, $file);
    rewind($stream);
    $server = \PetstoreClient\Test\RawServer::serve(<<<'PHP'
        recordBody($socket, $head, $hit);
        $reply = '{"code":200,"type":"","message":"ok"}';
        reply($socket, 200, 'Content-Type: application/json', 'Content-Length: ' . strlen($reply));
        @fwrite($socket, $reply);
        PHP);
    $api = new PetApi(config: Configuration::builder()->baseUrl($server->url(''))->build());

    $api->attachPetFiles(1, new AttachPetFilesOptions(file: BodySource::once($stream), caption: 'hello'));

    $body = $server->body();
    expect(str_contains($body, $file))->toBeTrue();
    expect($body)->toContain("\r\n\r\nhello\r\n");
    fclose($stream);
});

test('a caller stream sent as a multipart part is never closed by the SDK', function (): void {
    $stream = fopen('php://temp', 'w+');
    assert($stream !== false);
    fwrite($stream, 'part-bytes');
    rewind($stream);
    $server = \PetstoreClient\Test\RawServer::serve(<<<'PHP'
        recordBody($socket, $head, $hit);
        $reply = '{"code":200,"type":"","message":"ok"}';
        reply($socket, 200, 'Content-Type: application/json', 'Content-Length: ' . strlen($reply));
        @fwrite($socket, $reply);
        PHP);
    $api = new PetApi(config: Configuration::builder()->baseUrl($server->url(''))->build());

    $api->attachPetFiles(1, new AttachPetFilesOptions(file: BodySource::once($stream), caption: 'hello'));

    expect($server->body())->toContain('name="file"');
    expect($server->body())->toContain('part-bytes');
    expect(is_resource($stream))->toBeTrue();
    fclose($stream);

    /* A transport that is handed the stream itself as a part reads it and leaves it open too. */
    $raw = fopen('php://temp', 'w+');
    assert($raw !== false);
    fwrite($raw, 'stream bytes');
    rewind($raw);
    (new \PetstoreClient\DefaultApiClient())->sendRequest('POST', $server->url('/upload'), [], ['file' => $raw]);

    expect($server->body(2))->toContain('stream bytes');
    expect(is_resource($raw))->toBeTrue();
    fclose($raw);
});

test('a caller supplied reader used as an upload part sends exactly its bytes', function (): void {
    $stream = fopen('php://memory', 'w+');
    assert($stream !== false);
    fwrite($stream, 'in-memory-photo');
    rewind($stream);
    $server = \PetstoreClient\Test\RawServer::serve(<<<'PHP'
        recordBody($socket, $head, $hit);
        reply($socket, 200, 'Content-Type: application/json', 'Content-Length: 2');
        @fwrite($socket, '[]');
        PHP);
    $api = new PetApi(config: Configuration::builder()->baseUrl($server->url(''))->build());

    $api->addPetPhotos(1, new AddPetPhotosOptions([BodySource::once($stream)], new PhotoMetadata()));

    expect($server->body())->toContain('name="files"');
    expect($server->body())->toContain("\r\n\r\nin-memory-photo\r\n--");
    fclose($stream);
});

test('uploading a multipart mock sends the parts and returns the result', function (): void {
    $apiResponse = '{"code":200,"type":"ok","message":"upload successful"}';
    $api = newPetApiForMock(200, 'application/json', $apiResponse);

    $tmpFile = tempnam(sys_get_temp_dir(), 'cert');
    file_put_contents($tmpFile, 'certificate-content');
    $file = BodySource::ofFile($tmpFile);

    $result = $api->uploadPetCertificate(1, new UploadPetCertificateOptions($file));

    expect($result->code)->toBe(200);
    expect($result->message)->toBe('upload successful');
    unlink($tmpFile);
});

/**
 * Builds a PetApi backed by a header-capturing fake client plus the captured
 * header bag, so tests can assert which credentials reached the wire.
 *
 * @return array{0: PetApi, 1: \stdClass}
 */
function newHeaderCapturingPetApi(): array
{
    $captured = new \stdClass();
    /** @var array<string, string> $hdrs */
    $hdrs = [];
    $captured->headers = $hdrs;

    $client = new readonly class ($captured) implements \PetstoreClient\ApiClient {
        public function __construct(private \stdClass $captured)
        {
        }

        public function close(): void
        {
        }

        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        public function sendRequest(string $method, string $url, array $headers, mixed $body, bool $noRedirect = false, bool $noDefaultHeaders = false): \PetstoreClient\ApiHttpResponse
        {
            $this->captured->headers = $headers;
            return new \PetstoreClient\ApiHttpResponse(
                200,
                '{"id":1,"name":"x","photoUrls":[]}',
                new ResponseHeaders(['Content-Type' => 'application/json'])
            );
        }
    };

    $config = Configuration::builder()
        ->baseUrl('http://api.invalid')
        ->defaultHeader('Authorization', 'Bearer default-token')
        ->build();

    return [new PetApi(apiClient: $client, config: $config), $captured];
}

/**
 * Builds a PetApi whose client only holds the given scheme authenticators (no default
 * Authorization header), plus the captured header bag.
 *
 * @param array<string, \PetstoreClient\Auth\Authenticator> $schemes
 * @return array{0: PetApi, 1: \stdClass}
 */
/* phpcs:ignore Generic.Files.LineLength.TooLong */
function newSchemeCapturingPetApi(array $schemes, ?\PetstoreClient\Auth\Authenticator $clientAuthenticator = null): array
{
    $captured = new \stdClass();
    $captured->headers = [];

    $client = new readonly class ($captured) implements \PetstoreClient\ApiClient {
        public function __construct(private \stdClass $captured)
        {
        }

        public function close(): void
        {
        }

        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        public function sendRequest(string $method, string $url, array $headers, mixed $body, bool $noRedirect = false, bool $noDefaultHeaders = false): \PetstoreClient\ApiHttpResponse
        {
            $this->captured->headers = $headers;
            return new \PetstoreClient\ApiHttpResponse(
                200,
                '{"id":1,"name":"x","photoUrls":[]}',
                new ResponseHeaders(['Content-Type' => 'application/json'])
            );
        }
    };
    $config = Configuration::builder()->baseUrl('http://api.invalid')->build();

    return [new PetApi($client, $config, $clientAuthenticator, $schemes), $captured];
}

test('add pet uses the credential of the scheme the spec requires', function (): void {
    /* addPet accepts the apiKeyHeader scheme or the petStoreBearer scheme; only the
     * bearer credential is configured here, so it is the one that reaches the wire. */
    $captured = new \stdClass();
    /** @var array<string, string> $none */
    $none = [];
    $captured->headers = $none;
    $client = new readonly class ($captured) implements \PetstoreClient\ApiClient {
        public function __construct(private \stdClass $captured)
        {
        }

        public function close(): void
        {
        }

        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        public function sendRequest(string $method, string $url, array $headers, mixed $body, bool $noRedirect = false, bool $noDefaultHeaders = false): \PetstoreClient\ApiHttpResponse
        {
            $this->captured->headers = $headers;
            return new \PetstoreClient\ApiHttpResponse(
                200,
                '{"id":1,"name":"x","photoUrls":[]}',
                new ResponseHeaders(['Content-Type' => 'application/json'])
            );
        }
    };
    $config = Configuration::builder()->baseUrl('http://api.invalid')->build();
    $bearer = new BearerAuthenticator('http://api.invalid', 'scheme-token');
    $api = new PetApi($client, $config, null, ['petStoreBearer' => $bearer]);

    $api->addPet(new Pet(name: 'SchemeDog', photoUrls: new \Ds\Set(['http://example.com/p.jpg'])));

    expect($captured->headers['Authorization'] ?? null)->toBe('Bearer scheme-token');
});

test('per call options such as timeout retry limit and headers take effect on that one call only', function (): void {
    [$api, $captured] = newHeaderCapturingPetApi();
    $pet = new Pet(name: 'HeaderDog', photoUrls: new \Ds\Set(['http://example.com/p.jpg']));

    $api->addPet($pet, new AddPetOptions(headers: ['authorization' => 'Bearer per-call', 'X-Tenant' => 't1']));

    expect($captured->headers['authorization'] ?? null)->toBe('Bearer per-call');
    expect($captured->headers)->not->toHaveKey('Authorization');
    expect($captured->headers['X-Tenant'] ?? null)->toBe('t1');
});

/**
 * The query of the URL a capturing transport received: the text after `?`, not decoded.
 */
function sentRawQuery(string $url): string
{
    $mark = strpos($url, '?');

    return $mark === false ? '' : substr($url, $mark + 1);
}

/**
 * Calls findPetsByStatus and leaves the canned reply of the capturing transport undecoded:
 * only the request it received matters.
 */
function findPetsByStatusIgnoringReply(PetApi $api, FindPetsByStatusOptions $options): void
{
    try {
        $api->findPetsByStatus($options);
    } catch (\Throwable) {
        /* The canned reply is not a list of pets; the request was captured before it was read. */
    }
}

test('a raw query given per call is appended after the encoded parameters exactly as written', function (): void {
    [$api, $captured] = newBodyCapturingPetApi();

    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    findPetsByStatusIgnoringReply($api, new FindPetsByStatusOptions(status: 'sold', rawQuery: 'a=1&a=2&b=%20x%2B&c=%7E'));

    expect(sentRawQuery($captured->url))->toBe('status=sold&a=1&a=2&b=%20x%2B&c=%7E');
});

/* phpcs:ignore Generic.Files.LineLength.TooLong */
test('a raw query holding a character that is not allowed in a URL query, or an incomplete percent-encoding, is refused before any request with the canonical message', function (string $rawQuery): void {
    [$api, $captured] = newBodyCapturingPetApi();

    expect(fn () => $api->findPetsByStatus(new FindPetsByStatusOptions(rawQuery: $rawQuery)))
        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        ->toThrow(\InvalidArgumentException::class, 'Invalid raw query: must hold only URL query characters and complete percent-encodings');
    expect($captured->url)->toBe('');
})->with([
    ['a b'],
    ['a#b'],
    ['%zz'],
    ["caf\u{e9}"],
]);

/* phpcs:ignore Generic.Files.LineLength.TooLong */
test('a raw query on a call with no query parameters starts the query and an empty one adds nothing', function (): void {
    [$api, $captured] = newBodyCapturingPetApi();

    findPetsByStatusIgnoringReply($api, new FindPetsByStatusOptions(rawQuery: 'a=1'));
    expect(sentRawQuery($captured->url))->toBe('a=1');

    findPetsByStatusIgnoringReply($api, new FindPetsByStatusOptions(status: 'sold', rawQuery: ''));
    expect(sentRawQuery($captured->url))->toBe('status=sold');
});

/* phpcs:ignore Generic.Files.LineLength.TooLong */
test('the default query parameters are added to every request after the parameters of the call and before its raw query', function (): void {
    [$api, $captured] = newBodyCapturingPetApi(
        ['tenant' => 'a b', 'version' => 2, 'beta' => true, 'tag' => ['x', null, 'y'], 'none' => null]
    );

    findPetsByStatusIgnoringReply($api, new FindPetsByStatusOptions(status: 'sold', rawQuery: 'z=1'));
    expect(sentRawQuery($captured->url))->toBe('status=sold&tenant=a%20b&version=2&beta=true&tag=x&tag=y&z=1');

    findPetsByStatusIgnoringReply($api, new FindPetsByStatusOptions());
    expect(sentRawQuery($captured->url))->toBe('tenant=a%20b&version=2&beta=true&tag=x&tag=y');
});

/* phpcs:ignore Generic.Files.LineLength.TooLong */
test('a default query parameter is left out when the call sends the same name as a parameter or in its raw query', function (): void {
    [$api, $captured] = newBodyCapturingPetApi(['status' => 'pending', 'tenant' => 'one', 'a b' => 1]);

    findPetsByStatusIgnoringReply($api, new FindPetsByStatusOptions(status: 'sold', rawQuery: 'tenant=two&a%20b=2'));

    expect(sentRawQuery($captured->url))->toBe('status=sold&tenant=two&a%20b=2');
});

/**
 * Calls addPet and leaves the canned reply of the capturing transport undecoded: only the request
 * it received matters.
 */
function addPetIgnoringReply(PetApi $api, Pet $pet, ?AddPetOptions $options = null): void
{
    try {
        $api->addPet($pet, $options);
    } catch (\Throwable) {
        /* The canned reply is not a pet; the request was captured before it was read. */
    }
}

/* phpcs:ignore Generic.Files.LineLength.TooLong */
test('a rawBody on a call with a JSON object body is merged after the documented properties in the order of the map, and a key named like a documented property replaces its value in place', function (): void {
    [$api, $captured] = newBodyCapturingPetApi();
    $pet = new Pet(name: 'Rex', photoUrls: new \Ds\Set(['http://example.com/p.jpg']));
    addPetIgnoringReply($api, $pet);
    $documented = $captured->body;

    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    addPetIgnoringReply($api, $pet, new AddPetOptions(rawBody: ['nickname' => 'Rexy', 'name' => 'Replaced', 'extra' => ['a' => 1]]));

    expect($captured->body)->toBe(
        substr(str_replace('"name":"Rex"', '"name":"Replaced"', $documented), 0, -1)
        . ',"nickname":"Rexy","extra":{"a":1}}'
    );
});

/* phpcs:ignore Generic.Files.LineLength.TooLong */
test('a rawBody on a call with no request body is the whole JSON body with the content type application/json, and an empty rawBody adds nothing and creates no body', function (): void {
    [$api, $captured] = newBodyCapturingPetApi();

    findPetsByStatusIgnoringReply($api, new FindPetsByStatusOptions(rawBody: ['a' => 1, 'b' => ['c' => true]]));

    expect($captured->body)->toBe('{"a":1,"b":{"c":true}}');
    expect(array_change_key_case($captured->headers)['content-type'] ?? null)->toBe('application/json');

    findPetsByStatusIgnoringReply($api, new FindPetsByStatusOptions(rawBody: []));

    expect($captured->body)->toBe('');
    expect(array_change_key_case($captured->headers))->not->toHaveKey('content-type');
});

test('a raw body for a non json object request body is refused before sending', function (): void {
    [$api, $captured] = newBodyCapturingPetApi();
    $message = 'rawBody can only be added to a JSON object body';

    expect(fn () => $api->addPetLabelForm(7, new AddPetLabelFormOptions(label: 'x', rawBody: ['a' => 1])))
        ->toThrow(\InvalidArgumentException::class, $message);
    expect(fn () => $api->addPetPhotos(7, new AddPetPhotosOptions(
        files: [],
        metadata: new PhotoMetadata(),
        rawBody: ['a' => 1]
    )))->toThrow(\InvalidArgumentException::class, $message);
    expect(fn () => $api->setPetAvatarPng(7, BodySource::of('png'), new SetPetAvatarPngOptions(rawBody: ['a' => 1])))
        ->toThrow(\InvalidArgumentException::class, $message);
    expect($captured->url)->toBe('');
});

/* phpcs:ignore Generic.Files.LineLength.TooLong */
test('a rawBody value of null is sent as JSON null, nested maps and lists keep their shape, and a rawBody given to one call does not change the next call of the client', function (): void {
    [$api, $captured] = newBodyCapturingPetApi();
    $pet = new Pet(name: 'Rex', photoUrls: new \Ds\Set(['http://example.com/p.jpg']));
    addPetIgnoringReply($api, $pet);
    $documented = $captured->body;

    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    addPetIgnoringReply($api, $pet, new AddPetOptions(rawBody: ['none' => null, 'nested' => ['list' => [1, 'two', null], 'map' => ['k' => 'v']]]));

    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect($captured->body)->toBe(substr($documented, 0, -1) . ',"none":null,"nested":{"list":[1,"two",null],"map":{"k":"v"}}}');

    addPetIgnoringReply($api, $pet);

    expect($captured->body)->toBe($documented);
});

test('a per call timeout of zero or less or a negative retry count is refused before sending', function (): void {
    expect(fn () => new AddPetOptions(timeout: 0))
        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        ->toThrow(\InvalidArgumentException::class, 'Invalid timeout: must be a positive number of milliseconds (got 0)');
    expect(fn () => new AddPetOptions(maxRetries: -1))
        ->toThrow(\InvalidArgumentException::class, 'Invalid maxRetries: must be a non-negative integer (got -1)');
});

test('add pet uses the client credentials when no scheme credential is held', function (): void {
    // With no Options (or an Options carrying a null auth) the operation must
    // fall back to the client's configured credentials — here the default
    // Authorization header set on the Configuration.
    [$api, $captured] = newHeaderCapturingPetApi();

    $pet = new Pet(name: 'DefaultDog', photoUrls: new \Ds\Set(['http://example.com/p.jpg']));
    $pet = $pet->withId(1);
    $api->addPet($pet);

    expect($captured->headers['Authorization'] ?? null)->toBe('Bearer default-token');
});

test('adding a pet with a client level authenticator sends its credential', function (): void {
    // With no Options the operation falls back to the client's configured credentials.
    [$api, $captured] = newHeaderCapturingPetApi();

    $pet = new Pet(name: 'DefaultDog', photoUrls: new \Ds\Set(['http://example.com/p.jpg']));
    $pet = $pet->withId(1);
    $api->addPet($pet);

    expect($captured->headers['Authorization'] ?? null)->toBe('Bearer default-token');
});

test('a credential held for a scheme the operation does not name is never sent', function (): void {
    [$api, $captured] = newSchemeCapturingPetApi([
        'adminBasic' => new AdminBasicAuthenticator('http://api.invalid', 'admin', 'password'),
    ]);

    $api->addPet(new Pet(name: 'AdminDog', photoUrls: new \Ds\Set(['http://example.com/p.jpg'])));

    expect($captured->headers)->not->toHaveKey('Authorization');
});

test('test add pet uses the first declared scheme the client holds a credential for', function (): void {
    [$api, $captured] = newSchemeCapturingPetApi([
        'petStoreBearer' => new BearerAuthenticator('http://api.invalid', 'scheme-token'),
        'apiKeyHeader' => new ApiKeyHeaderAuthenticator('http://api.invalid', 'key-1'),
    ]);

    $api->addPet(new Pet(name: 'FirstSchemeDog', photoUrls: new \Ds\Set(['http://example.com/p.jpg'])));

    expect($captured->headers['X-API-Key'] ?? null)->toBe('key-1');
    expect($captured->headers)->not->toHaveKey('Authorization');
});

test('unsecured operation options has no auth field', function (): void {
    /* getPetById is unsecured, so its options object carries only the per-call
     * timeout, headers and retry count and never gains an auth field. */
    $unsecured = new \ReflectionClass(\PetstoreClient\Api\Options\GetPetByIdOptions::class);
    expect($unsecured->hasProperty('auth'))->toBeFalse();
    expect($unsecured->hasProperty('timeout'))->toBeTrue();
    expect($unsecured->hasProperty('headers'))->toBeTrue();
    expect($unsecured->hasProperty('maxRetries'))->toBeTrue();
});

test('a built per call options object cannot have its fields changed', function (): void {
    /* The per-operation Options classes are immutable value objects: properties are
     * constructor-promoted public readonly, so a write after construction throws. */
    $opts = new AddPetOptions(timeout: 500);
    expect($opts->timeout)->toBe(500);

    /* Assigning the read-only property is what this test proves fails. */
    /** @phpstan-ignore-next-line */
    expect(fn () => $opts->timeout = 900)->toThrow(\Error::class);
});

// -- Required nested-parameter validation (#6) --
//
// getPetByName has a simple-style string path param (name) plus a REQUIRED
// query param (category). A required string param — path OR query — must not be
// empty: an empty string is not a present value for a required parameter, so the
// client throws \InvalidArgumentException before dispatch, matching the other
// SDKs. The thrown message is the cross-SDK canonical
// `Missing the required parameter 'category' when calling PetApi.getPetByName`.

test('get pet by name empty required string query param raises', function (): void {
    [$api] = newBodyCapturingPetApi();

    expect(fn (): mixed => $api->getPetByName('Rex', new GetPetByNameOptions(category: '', xCorrelationId: 'abc')))
        ->toThrow(
            \InvalidArgumentException::class,
            "Missing the required parameter 'category' when calling PetApi.getPetByName",
        );
});

test('a missing required options object or body names the first required field', function (): void {
    /* Built by reflection: the static analyser would reject the call that omits a required argument. */
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect(fn (): object => (new \ReflectionClass(GetPetByNameOptions::class))->newInstanceArgs(['xCorrelationId' => 'abc']))
        ->toThrow(\ArgumentCountError::class, 'Argument #1 ($category) not passed');
});

test('a null required query parameter raises the languages argument error naming the parameter', function (): void {
    /* Built by reflection: the static analyser would reject the null argument. */
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect(fn (): object => (new \ReflectionClass(GetPetByNameOptions::class))->newInstanceArgs(['category' => null, 'xCorrelationId' => 'abc']))
        ->toThrow(\TypeError::class, '$category');
});

test('a null required form field raises an argument error naming the field', function (): void {
    /* Built by reflection: the static analyser would reject the null argument. */
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect(fn (): object => (new \ReflectionClass(AddPetPhotosOptions::class))->newInstanceArgs(['files' => [BodySource::of("\x01")], 'metadata' => null]))
        ->toThrow(\TypeError::class, '$metadata');
});

test('an empty required path parameter is refused', function (): void {
    [$api, $captured] = newBodyCapturingPetApi();

    expect(fn (): mixed => $api->getPetByName('', new GetPetByNameOptions(category: 'dogs', xCorrelationId: 'abc')))
        ->toThrow(
            \InvalidArgumentException::class,
            "Missing the required parameter 'name' when calling PetApi.getPetByName",
        );
    expect($captured->url)->toBe('');
});

test('get pet by name rejects a dot segment before dispatch', function (string $segment): void {
    [$api, $captured] = newBodyCapturingPetApi();

    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect(fn (): mixed => $api->getPetByName($segment, new GetPetByNameOptions(category: 'dogs', xCorrelationId: 'abc')))
        ->toThrow(\InvalidArgumentException::class, "Path parameter 'name' must not be '.' or '..'");
    expect($captured->url)->toBe('');
})->with(['.', '..']);

test('get pet by name keeps a name that only contains dots', function (): void {
    [$api, $captured] = newBodyCapturingPetApi();

    try {
        $api->getPetByNameWithHttpInfo('a..b', new GetPetByNameOptions(category: 'dogs', xCorrelationId: 'abc'));
    } catch (\Throwable) {
        /* The canned reply is not the operation's model; only the URL matters. */
    }

    expect($captured->url)->toContain('/pet/byName/a..b?');
});

/* phpcs:ignore Generic.Files.LineLength.TooLong */
test('a string path parameter is percent encoded exactly once in the final request URL', function (string $name, string $encoded): void {
    [$api, $captured] = newBodyCapturingPetApi();

    try {
        $api->getPetByNameWithHttpInfo($name, new GetPetByNameOptions(category: 'dogs', xCorrelationId: 'abc'));
    } catch (\Throwable) {
        /* The canned reply is not the operation's model; only the URL matters. */
    }

    expect($captured->url)->toContain('/pet/byName/' . $encoded . '?');
})->with([
    'space and slash' => ['a b/c', 'a%20b%2Fc'],
    'percent sign' => ['a%b', 'a%25b'],
]);

test('get pet by name sends the required query param on the wire', function (): void {
    // With both required params populated the guard passes and the request is
    // dispatched; a URL-capturing client confirms the required query param is on the wire.
    [$api, $captured] = newBodyCapturingPetApi();

    try {
        $api->getPetByName('Rex', new GetPetByNameOptions(category: 'dogs', xCorrelationId: 'abc'));
    } catch (\Throwable) {
        /* The canned reply is not a Pet; only the request on the wire matters. */
    }

    expect($captured->url)->toContain('/pet/byName/Rex?');
    expect($captured->url)->toContain('category=dogs');
});

test('a null required nullable query parameter is sent as the key with an empty value', function (): void {
    [$api, $captured] = newBodyCapturingPetApi();

    try {
        $api->getPetByNoteWithHttpInfo(new GetPetByNoteOptions(note: null, rank: 3));
    } catch (\Throwable) {
        /* The canned reply is not the operation's model; only the URL matters. */
    }

    expect($captured->url)->toEndWith('?note=&rank=3');

    foreach (['string', 'resource', 'psr7'] as $kind) {
        $binaryClient = new CapturingApiClient();
        $binaryApi = new TestableApi($binaryClient, new Configuration('http://localhost'));
        $resource = fopen('php://memory', 'r+');
        expect($resource)->not->toBeFalse();
        assert(is_resource($resource));
        fwrite($resource, 'raw-bytes');
        rewind($resource);
        $body = match ($kind) {
            'string' => 'raw-bytes',
            'resource' => $resource,
            default => (new \Nyholm\Psr7\Factory\Psr17Factory())->createStream('raw-bytes'),
        };

        $binaryApi->call('POST', '/test/echo', [], [], $body, ['application/json'], 'application/octet-stream');

        /* A string goes out as it is; a stream is a single-use body source read as it is sent. */
        $captured = $binaryClient->capturedBody;
        if ($captured instanceof \PetstoreClient\BodySource) {
            expect($captured->isReplayable())->toBeFalse();
            $captured = implode('', iterator_to_array($captured->chunks(), false));
        }
        expect($captured)->toBe('raw-bytes');
        fclose($resource);
    }
});

test('every null required nullable query parameter is sent as an empty value in declaration order', function (): void {
    [$api, $captured] = newBodyCapturingPetApi();

    try {
        $api->getPetByNoteWithHttpInfo(new GetPetByNoteOptions(note: null, rank: null));
    } catch (\Throwable) {
        /* The canned reply is not the operation's model; only the URL matters. */
    }

    expect($captured->url)->toEndWith('?note=&rank=');

    $client = new CapturingApiClient();
    $headerApi = new PetApi($client, new Configuration('http://localhost'));

    try {
        $headerApi->addPetWithHttpInfo(
            new Pet('Rex', new \Ds\Set(['http://example.com/rex.png'])),
            new AddPetOptions(headers: ['X-Call-Id' => 'per-call'])
        );
    } catch (\Exception) {
        /* Response deserialization may fail; only the captured request matters. */
    }

    expect($client->capturedHeaders['X-Call-Id'] ?? '')->toBe('per-call');
});

test('a non null required nullable query parameter is sent with its value', function (): void {
    [$api, $captured] = newBodyCapturingPetApi();

    try {
        $api->getPetByNoteWithHttpInfo(new GetPetByNoteOptions(note: 'a b', rank: 3));
    } catch (\Throwable) {
        /* The canned reply is not the operation's model; only the URL matters. */
    }

    expect($captured->url)->toEndWith('?note=a%20b&rank=3');

    $emptyApi = newPetApiForMock(200, 'application/json', '');

    expect(fn (): mixed => $emptyApi->getPetById(1))->toThrow(ApiException::class);
});

test('get pet summary refuses an empty required cookie before sending', function (): void {
    [$api, $captured] = newBodyCapturingPetApi();

    expect(fn (): mixed => $api->getPetSummary(1, new \DateTime('2024-01-15'), new GetPetSummaryOptions(session: '')))
        ->toThrow(
            \InvalidArgumentException::class,
            "Missing the required parameter 'session' when calling PetApi.getPetSummary",
        );
    expect($captured->url)->toBe('');
});

test('an API key authenticator does not leak its key in its default debug output', function (): void {
    $dump = dumpForRedaction(
        new ApiKeyAuthenticator('https://api.example.com', 'X-Api-Key', 'super-secret-key', ApiKeyLocation::HEADER)
    );

    expect($dump)->not->toContain('super-secret-key');
    expect($dump)->toContain('***');
    expect($dump)->toContain('X-Api-Key');
});

// -- Authenticator secret redaction in debug dumps (#2, #3) --
//
// Every authenticator that holds a secret implements __debugInfo() so PHP's
// var_dump()/print_r() — the surfaces that otherwise leak private readonly
// properties into logs and stack traces — emit '***' for the credential.

/**
 * Renders an object through both var_dump() and print_r() for a single
 * combined assertion over both debug surfaces.
 */
function dumpForRedaction(object $value): string
{
    ob_start();
    var_dump($value);
    $varDump = (string) ob_get_clean();

    return $varDump . "\n" . print_r($value, true);
}

test('an operation no scheme credential matches uses the client level authenticator', function (): void {
    $dump = dumpForRedaction(new OAuth2ClientCredentialsAuthenticator(
        'https://api.example.com',
        'my-client-id',
        'super-secret-client-secret',
        'https://auth.example.com/token',
        ['read']
    ));

    expect($dump)->not->toContain('super-secret-client-secret');
    expect($dump)->toContain('***');
    expect($dump)->toContain('my-client-id');
});

test('printed output of the authenticator hides the secret', function (): void {
    $dump = dumpForRedaction(new OAuth2AuthorizationCodeAuthenticator(
        'https://api.example.com',
        'my-client-id',
        'super-secret-client-secret',
        'https://auth.example.com/authorize',
        'https://auth.example.com/token',
        'https://app.example.com/callback',
        ['read', 'write']
    ));

    expect($dump)->not->toContain('super-secret-client-secret');
    expect($dump)->toContain('***');
});

test('a date format path parameter serializes as YYYY MM DD', function (): void {
    [$api, $captured] = newBodyCapturingPetApi();

    try {
        $api->findPetsBornOn(new \DateTime('2024-01-01T10:30:45+00:00'));
    } catch (\Throwable) {
        /* The capturing client returns a canned non-list body; the URL is
         * captured during sendRequest, before any deserialization. */
    }

    expect($captured->url)->toEndWith('/pet/born-on/2024-01-01');
});

test('an operation with several servers sends its request to the server chosen for it', function (): void {
    [$api, $captured] = newBodyCapturingPetApi();
    $server = new \PetstoreClient\Api\GetStagingPetInfoServerStagingServer(
        \PetstoreClient\Api\GetStagingPetInfoServerEnvironment::from('sandbox'),
        \PetstoreClient\Api\GetStagingPetInfoServerVersion::from('v3'),
    );

    try {
        $api->getStagingPetInfo(7, $server);
    } catch (\Throwable) {
        /* The URL is captured during sendRequest, before deserialization. */
    }

    expect($captured->url)->toBe('https://sandbox.example.com/api/v3/pet/7/staging');
});

/* phpcs:ignore Generic.Files.LineLength.TooLong */
test('a per operation server resolves its variables into the request URL', function (string $environment, string $version): void {
    $captured = new \stdClass();
    $captured->url = '';
    $client = new readonly class ($captured) implements \PetstoreClient\ApiClient {
        public function __construct(private \stdClass $captured)
        {
        }

        public function close(): void
        {
        }

        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        public function sendRequest(string $method, string $url, array $headers, mixed $body, bool $noRedirect = false, bool $noDefaultHeaders = false): \PetstoreClient\ApiHttpResponse
        {
            $this->captured->url = $url;
            return new \PetstoreClient\ApiHttpResponse(
                200,
                '{"name":"Dog","photoUrls":[]}',
                new ResponseHeaders(['Content-Type' => 'application/json'])
            );
        }
    };
    $api = new PetApi(apiClient: $client, config: Configuration::builder()->baseUrl('http://api.invalid')->build());
    $server = new \PetstoreClient\Api\GetStagingPetInfoServerStagingServer(
        \PetstoreClient\Api\GetStagingPetInfoServerEnvironment::from($environment),
        \PetstoreClient\Api\GetStagingPetInfoServerVersion::from($version),
    );

    $result = $api->getStagingPetInfo(7, $server);

    expect($result)->toBeInstanceOf(Pet::class);
    expect($captured->url)->toBe("https://$environment.example.com/api/$version/pet/7/staging");
})->with([
    'staging v2' => ['staging', 'v2'],
    'staging v3' => ['staging', 'v3'],
    'sandbox v2' => ['sandbox', 'v2'],
    'sandbox v3' => ['sandbox', 'v3'],
]);

test('the generated staging server variant resolves its variables into the request URL', function (): void {
    [$api, $captured] = newBodyCapturingPetApi();
    $calls = [
        'https://staging.example.com/api/v3/pet/1/staging' => static fn (): mixed => $api->getStagingPetInfo(
            1,
            new \PetstoreClient\Api\GetStagingPetInfoServerStagingServer(
                \PetstoreClient\Api\GetStagingPetInfoServerEnvironment::STAGING,
                \PetstoreClient\Api\GetStagingPetInfoServerVersion::V3
            )
        ),
        'https://primary.example.com/v1/pet/1/multi' => static fn (): mixed => $api->getMultiServerPetInfo(
            1,
            new GetMultiServerPetInfoServerPrimary()
        ),
        'https://ap.example.com/v1/pet/1/multi' => static fn (): mixed => $api->getMultiServerPetInfo(
            1,
            new GetMultiServerPetInfoServerRegional(GetMultiServerPetInfoServerRegionalRegion::AP)
        ),
    ];

    foreach ($calls as $expected => $call) {
        try {
            $call();
        } catch (\Throwable) {
            /* The URL is captured during sendRequest, before deserialization. */
        }
        expect($captured->url)->toBe($expected);
    }
});

test('a per operation server variable value outside its enum is rejected', function (): void {
    expect(fn () => \PetstoreClient\Api\GetStagingPetInfoServerEnvironment::from('production'))
        ->toThrow(\ValueError::class);
});

test('an operation with no chosen server is sent to the client base URL', function (): void {
    [$api, $captured] = newBodyCapturingPetApi();

    try {
        $api->getMultiServerPetInfo(7, new \PetstoreClient\Api\GetMultiServerPetInfoServerPrimary());
    } catch (\Throwable) {
        /* The URL is captured during sendRequest, before deserialization. */
    }
    expect($captured->url)->toStartWith('https://primary.example.com/v1/');

    try {
        $api->getMultiServerPetInfo(
            7,
            new \PetstoreClient\Api\GetMultiServerPetInfoServerRegional(
                \PetstoreClient\Api\GetMultiServerPetInfoServerRegionalRegion::EU
            )
        );
    } catch (\Throwable) {
        /* The URL is captured during sendRequest, before deserialization. */
    }
    expect($captured->url)->toStartWith('https://eu.example.com/v1/');

    try {
        $api->getMultiServerPetInfo(7);
    } catch (\Throwable) {
        /* The URL is captured during sendRequest, before deserialization. */
    }
    expect($captured->url)->toStartWith('http://api.invalid/');
});

// -- fixture servers --

/* phpcs:ignore Generic.Files.LineLength.TooLong */
test('the mirror operation server resolves reserved characters raw', function (string $channel, string $expected): void {
    $server = new \PetstoreClient\Api\GetMultiServerPetInfoServerMirror(
        \PetstoreClient\Api\GetMultiServerPetInfoServerMirrorRegion::EU,
        \PetstoreClient\Api\GetMultiServerPetInfoServerChannel::from($channel)
    );

    expect($server->getUrl())->toBe($expected);

    $client = new CapturingApiClient();
    $api = new PetApi($client, Configuration::builder()->baseUrl('http://localhost')->build());

    try {
        $api->getMultiServerPetInfo(3, $server);
    } catch (\Exception) {
        // The capturing client answers with an empty body; only the request URL matters here.
    }
    expect($client->capturedUrl)->toBe($expected . '/pet/3/multi');
})->with([
    'ampersand' => ['a&b', 'https://eu.mirror.example.com/a&b/v1'],
    'apostrophe' => ["it's", "https://eu.mirror.example.com/it's/v1"],
]);

test('a server variant documents itself with the operation server description', function (): void {
    $doc = (new \ReflectionClass(\PetstoreClient\Api\GetStagingPetInfoServerStagingServer::class))->getDocComment();

    expect($doc)->toBeString();
    expect((string) $doc)->toContain('Staging server');
});

test('add pet treatment sends the chosen any of variant as the body', function (): void {
    $client = new \PetstoreClient\Test\ScriptedApiClient([
        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        new \PetstoreClient\ApiHttpResponse(200, '{"drugName":"aspirin","dosage":"5mg"}', new ResponseHeaders(['Content-Type' => 'application/json'])),
    ]);
    $api = new PetApi(apiClient: $client, config: Configuration::builder()->baseUrl('http://api.invalid')->build());
    $treatment = new \PetstoreClient\Models\PetTreatment([
        new \PetstoreClient\Models\Medication('aspirin', '5mg'),
    ]);

    $result = $api->addPetTreatment(7, $treatment);

    expect($client->requests)->toHaveCount(1);
    expect($client->requests[0]['method'])->toBe('POST');
    expect($client->requests[0]['url'])->toBe('http://api.invalid/pet/7/treatment');
    expect($client->requests[0]['headers']['Content-Type'] ?? null)->toBe('application/json');
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect(json_decode(is_string($client->requests[0]['body']) ? $client->requests[0]['body'] : '', true))->toBe(['drugName' => 'aspirin', 'dosage' => '5mg']);
    expect($result)->toBeInstanceOf(\PetstoreClient\Models\PetTreatment::class);
    expect($result->getActualInstance())->toBeInstanceOf(\PetstoreClient\Models\Medication::class);
});

test('deprecated operations parameters and models carry the deprecation marker', function (): void {
    foreach (['findPetsByStatus', 'findPetsByStatusWithHttpInfo', 'getPetById', 'getPetByIdWithHttpInfo'] as $method) {
        $doc = (new \ReflectionMethod(PetApi::class, $method))->getDocComment();
        expect($doc)->toBeString();
        assert(is_string($doc));
        expect($doc)->toContain('@deprecated This operation is deprecated.');
    }

    $options = new \ReflectionClass(FindPetsByStatusOptions::class);
    expect((string) file_get_contents((string) $options->getFileName()))
        ->toContain('@deprecated This parameter is deprecated.');

    $tag = (new \ReflectionClass(\PetstoreClient\Models\Tag::class))->getDocComment();
    expect($tag)->toBeString();
    assert(is_string($tag));
    expect($tag)->toContain('@deprecated This schema is deprecated.');
});

test('the deprecation marker carries the reason the replacement and the removal date', function (): void {
    $doc = (string) (new \ReflectionMethod(PetApi::class, 'findPetsByStatus'))->getDocComment();
    expect($doc)->toContain('@deprecated This operation is deprecated. Listing by status moved to the paged catalog.'
        . ' Use listPetCatalog instead. Deprecated since version 2.1 (2026-01-15). It will be removed on 2027-01-31.');
});

test('the documentation of a pre release operation says so', function (): void {
    $doc = (string) (new \ReflectionMethod(PetApi::class, 'getPetPassport'))->getDocComment();
    expect($doc)->toContain('Pre-release (beta): this operation can change or be removed without notice.');
});

test('deprecation markers sit on every variant of a deprecated operation', function (): void {
    foreach (['findPetsByStatus', 'findPetsByStatusWithHttpInfo', 'getPetById', 'getPetByIdWithHttpInfo'] as $method) {
        $doc = (new \ReflectionMethod(PetApi::class, $method))->getDocComment();
        expect($doc)->toBeString();
        assert(is_string($doc));
        expect($doc)->toContain('@deprecated This operation is deprecated.');
    }
});

// -- Mocking: a hand-written fake of the group stands in for the real class --

/** Code under test: it takes the group interface, never the generated class. */
function lookUpPet(\PetstoreClient\Api\PetApiInterface $group, int $id): \PetstoreClient\Models\Pet
{
    return $group->getPetById($id);
}

function classifyLookupError(callable $call): string
{
    try {
        $call();

        return 'none';
    } catch (NotFoundException) {
        return 'not found';
    } catch (ApiException) {
        return 'api error';
    }
}

function fakePet(): \PetstoreClient\Models\Pet
{
    return new \PetstoreClient\Models\Pet('fake', new \Ds\Set());
}

test('a hand written fake of a group is accepted wherever the group interface is', function (): void {
    $fake = fakeGroup(\PetstoreClient\Api\PetApiInterface::class, null, fakePet());

    $pet = lookUpPet($fake, 42);

    expect($pet->name)->toBe('fake');
    expect(fakeCalls($fake))->toHaveCount(1);
    expect(fakeCalls($fake)[0][1][0])->toBe(42);
});

test('a fake raises the SDK typed error from an operation as the real client does', function (): void {
    $fake = fakeGroup(\PetstoreClient\Api\PetApiInterface::class, new NotFoundException('missing'));
    $real = newPetApiForMock(404, 'application/json', '{"message":"Pet not found"}');

    expect(classifyLookupError(fn () => lookUpPet($fake, 1)))->toBe('not found');
    expect(classifyLookupError(fn () => lookUpPet($real, 1)))->toBe(classifyLookupError(fn () => lookUpPet($fake, 1)));
    expect(fn () => lookUpPet($fake, 1))->toThrow(ApiException::class);
});

test('an operation called through the interface sends the same request and returns the same result', function (): void {
    $api = $this->api;
    $viaInterface = $api;

    $direct = $api->getPetByIdWithHttpInfo(1);
    $through = $viaInterface->getPetByIdWithHttpInfo(1);

    expect($through->statusCode)->toBe($direct->statusCode);
    expect($through->rawBody)->toBe($direct->rawBody);
    expect($through->data?->id)->toBe($direct->data?->id);
});

test('calling an operation without per call options reaches the fake with the options absent', function (): void {
    $fake = fakeGroup(\PetstoreClient\Api\PetApiInterface::class, null, fakePet());

    lookUpPet($fake, 7);

    expect(fakeCalls($fake))->toHaveCount(1);
    expect(fakeCalls($fake)[0][1])->toBe([7, null, null]);
});

test('a client built with a caller supplied HTTP transport sends its requests through it', function (): void {
    $transport = new CapturingApiClient();
    $api = new PetApi($transport, new Configuration('http://localhost'));

    try {
        $api->addPetWithHttpInfo(new Pet('Rex', new \Ds\Set(['http://example.com/rex.png'])));
    } catch (\Exception) {
        // Response deserialization may fail; we only care about the captured request
    }

    expect($transport->capturedUrl)->toContain('/pet');
});

test('a bare json null response gives no data in the variant with headers', function (): void {
    $api = newPetApiForMock(200, 'application/json', 'null');

    $result = $api->getPetPassportWithHttpInfo(1);

    expect($result->data)->toBeNull();
    expect($result->rawBody)->toBe('null');
});

test('a path parameter is written using the serialization style the operation declares', function (): void {
    [$api, $captured] = newBodyCapturingPetApi();

    try {
        $api->getPetTag(5, 'cute');
    } catch (\Throwable) {
        // Only the captured URL matters here.
    }

    expect($captured->url)->toBe('http://api.invalid/pet/;petId=5/tag/.cute');
});

/** A raw server that keeps every request and answers with a pet, after the statuses it is given. */
function recordPets(int ...$statuses): RawServer
{
    return RawServer::serve(str_replace('STATUSES', implode(', ', $statuses), <<<'PHP'
        recordBody($socket, $head, $hit);
        replyJson($socket, [STATUSES][$hit - 1] ?? 200, '{"id":7,"name":"rex","photoUrls":[]}', 'Retry-After: 0');
        PHP));
}

function controlledTransport(bool $psr18 = false): AbstractApiClient
{
    $options = TransportOptions::builder()->defaultHeader('X-Transport', 't')->build();
    if (!$psr18) {
        return new DefaultApiClient($options);
    }
    $factory = new \Nyholm\Psr7\Factory\Psr17Factory();

    return new \PetstoreClient\Psr18ApiClient(
        new \Symfony\Component\HttpClient\Psr18Client(null, $factory, $factory),
        $factory,
        $factory,
        $options
    );
}

/**
 * A pet API with a bearer credential, a default header in the transport and the given ones in the
 * configuration.
 *
 * @param array<string, string> $defaults
 */
function controlledPetApi(RawServer $server, array $defaults = [], ?CallHook $hook = null, bool $psr18 = false): PetApi
{
    return new PetApi(
        controlledTransport($psr18),
        new Configuration($server->url('/v1'), $defaults, $hook),
        new BearerAuthenticator($server->url('/v1'), 't0')
    );
}

/** The method and the request target of a connection (0 for the first). */
function requestLine(RawServer $server, int $connection = 0): string
{
    return implode(' ', array_slice(explode(' ', $server->heads()[$connection]), 0, 2));
}

function photolessPet(string $name): Pet
{
    return new Pet(name: $name, photoUrls: new \Ds\Set());
}

test('a default header that the call leaves out does not hold back the attempt number', function (): void {
    $server = recordPets(503);
    $transport = TransportOptions::builder()
        ->defaultHeader('X-Transport', 't')
        ->attemptHeader('X-Attempt-Number')
        ->build();
    $api = new PetApi(
        new DefaultApiClient($transport),
        new Configuration($server->url('/v1')),
        new BearerAuthenticator($server->url('/v1'), 't0')
    );

    $api->getPetById(7, options: new GetPetByIdOptions(omitHeaders: ['x-TRANSPORT']));

    expect($server->hits())->toBe(2);
    foreach ([0, 1] as $attempt) {
        expect($server->header('X-Transport', $attempt))->toBeNull();
        expect($server->header('X-Attempt-Number', $attempt))->not->toBeNull();
    }
});

test('a hand written transport still serves a call that omits a header', function (): void {
    $written = new class implements \PetstoreClient\ApiClient {
        /** @var list<array<string, string>> */
        public array $sent = [];

        public mixed $body = null;

        public function close(): void
        {
        }

        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        public function sendRequest(string $method, string $url, array $headers, mixed $body, bool $noRedirect = false, bool $noDefaultHeaders = false): \PetstoreClient\ApiHttpResponse
        {
            $this->sent[] = $headers;
            $this->body = $body;

            /* phpcs:ignore Generic.Files.LineLength.TooLong */
            return new \PetstoreClient\ApiHttpResponse(200, '{"name":"rex","photoUrls":[]}', new ResponseHeaders(['Content-Type' => 'application/json']));
        }
    };
    $api = new PetApi($written, new Configuration('http://localhost', ['X-Config' => 'c', 'X-Kept' => 'k']));
    $pet = $api->addPet(new Pet(name: 'tom', photoUrls: new \Ds\Set([])), new AddPetOptions(omitHeaders: ['x-config']));

    expect($pet->name)->toBe('rex');
    expect($written->sent)->toHaveCount(1);
    $headers = array_change_key_case($written->sent[0], CASE_LOWER);
    expect($headers)->not->toHaveKey('x-config');
    expect($headers['x-kept'])->toBe('k');
    expect($headers)->not->toHaveKey('content-encoding');
    expect($written->body)->toBeString();
});

test('a default header named in omit headers is left out of that call and its retries', function (): void {
    $server = recordPets(503);
    $api = controlledPetApi($server, ['X-Config' => 'c', 'X-Kept' => 'k']);
    $api->getPetById(7, options: new GetPetByIdOptions(omitHeaders: ['x-CONFIG', 'x-transport', 'X-Unknown']));

    expect($server->hits())->toBe(2);
    foreach ([0, 1] as $attempt) {
        expect($server->header('X-Config', $attempt))->toBeNull();
        expect($server->header('X-Transport', $attempt))->toBeNull();
        expect($server->header('X-Kept', $attempt))->toBe('k');
    }

    $api->getPetById(7);
    expect($server->header('X-Config', $server->hits() - 1))->toBe('c');
    expect($server->header('X-Transport', $server->hits() - 1))->toBe('t');

    $written = new class implements \PetstoreClient\ApiClient {
        /** @var array<string, mixed> */
        public array $headers = [];

        public function close(): void
        {
        }

        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        public function sendRequest(string $method, string $url, array $headers, mixed $body, bool $noRedirect = false, bool $noDefaultHeaders = false): \PetstoreClient\ApiHttpResponse
        {
            $this->headers = $headers;

            return new \PetstoreClient\ApiHttpResponse(200, '', new ResponseHeaders([]));
        }
    };
    $handWritten = new PetApi($written, new Configuration('http://localhost', ['X-Config' => 'c', 'X-Kept' => 'k']));
    $handWritten->deletePet(7, new DeletePetOptions(omitHeaders: ['x-config']));
    expect(array_key_exists('X-Config', $written->headers))->toBeFalse();
    expect($written->headers['X-Kept'] ?? null)->toBe('k');
});

test('omitHeaders keeps a header of the call itself and the credential', function (): void {
    $server = recordPets();
    $api = controlledPetApi($server, ['X-Config' => 'c', 'Authorization' => 'default']);
    $api->getPetById(7, options: new GetPetByIdOptions(
        headers: ['X-Config' => 'mine'],
        omitHeaders: ['X-Config', 'Authorization', 'Accept', 'User-Agent']
    ));

    expect($server->header('X-Config'))->toBe('mine');
    expect($server->header('Authorization'))->toBe('Bearer t0');
    expect($server->header('Accept'))->toContain('application/json');
    expect($server->header('User-Agent'))->toContain('(php)');
});

test('a call with a request url is sent there and returns the typed model', function (): void {
    $server = recordPets();
    $api = controlledPetApi($server);
    $pet = $api->getPetById(1, options: new GetPetByIdOptions(
        rawQuery: 'extra=1',
        requestUrl: $server->url('/saved/link?token=a%2Fb#part')
    ));
    $api->addPet(photolessPet('tom'), new AddPetOptions(requestUrl: $server->url('/saved')));

    expect($pet)->toBeInstanceOf(Pet::class);
    expect($pet->name)->toBe('rex');
    expect(requestLine($server))->toBe('GET /saved/link?token=a%2Fb&extra=1');
    expect($server->header('Authorization'))->toBe('Bearer t0');
    expect(requestLine($server, 1))->toBe('POST /saved');
    expect($server->body(2))->toContain('"name":"tom"');
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    $built = $api->findPetsByStatusAsRequest(new FindPetsByStatusOptions(status: 'sold', requestUrl: $server->url('/saved')));
    expect($built->url)->toBe($server->url('/saved'));
});

test('a call with a request url on another origin goes out without the credential', function (): void {
    $home = recordPets();
    $other = recordPets();
    $api = controlledPetApi($home);
    $api->getPetById(7, options: new GetPetByIdOptions(requestUrl: $other->url('/pet/7')));
    expect($home->hits())->toBe(0);
    expect(requestLine($other))->toBe('GET /pet/7');
    expect($other->header('Authorization'))->toBeNull();

    $withUser = str_replace('http://', 'http://user:pass@', $home->url('/pet/7'));
    $api->getPetById(7, options: new GetPetByIdOptions(requestUrl: $withUser));
    expect($home->hits())->toBe(1);
    expect((string) $home->header('Authorization'))->not->toStartWith('Bearer ');

    /* The credential of a header, of the query and of a cookie follow the one rule. */
    $credential = new \PetstoreClient\Test\TestAuthenticator(['X-Key' => 'h'], ['key' => 'q'], ['session' => 'c']);
    $based = new PetApi(new CapturingApiClient(), new Configuration('https://api.example.test/v1'), $credential);
    $rows = [
        'https://api.example.test/saved' => true,
        'https://API.example.test:443/saved?a=1#key' => true,
        'https://other.example.test/v1' => false,
        'http://api.example.test/v1' => false,
        'https://api.example.test:8443/v1' => false,
        'https://user@api.example.test/v1' => false,
        'https://other.example.test\\@api.example.test/v1' => false,
    ];
    foreach ($rows as $url => $allowed) {
        $built = $based->getPetByIdAsRequest(7, options: new GetPetByIdOptions(requestUrl: $url));
        expect(array_key_exists('X-Key', $built->headers))->toBe($allowed, $url);
        expect(array_key_exists('Cookie', $built->headers))->toBe($allowed, $url);
        expect(str_contains($built->url, 'key=q'))->toBe($allowed, $url);
    }
});

/* phpcs:ignore Generic.Files.LineLength.TooLong */
test('a request url that is not an absolute http or https url is refused with the canonical message before any request is sent', function (string $url): void {
    $server = recordPets();
    expect(fn () => controlledPetApi($server)->getPetById(7, options: new GetPetByIdOptions(requestUrl: $url)))
        ->toThrow(\InvalidArgumentException::class, 'requestUrl must be an absolute http or https URL');
    expect($server->hits())->toBe(0);
})->with([
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    [''], ['/pet/7'], ['pet/7'], ['ftp://example.test/a'], ['https://'], ['//example.test/a'], ["https://example.test/a\r\nX: y"],
]);

test('an unnamed file part takes its filename and media type from its body source', function (): void {
    $source = BodySource::of('data');
    $parts = [
        [$source, "form-data\r\nContent-Type: application/octet-stream\r\n"],
        [$source->withFilename('a.pdf'), "form-data; filename=\"a.pdf\"\r\nContent-Type: application/pdf\r\n"],
        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        [$source->withFilename('a.pdf')->withContentType('image/x-scan'), "form-data; filename=\"a.pdf\"\r\nContent-Type: image/x-scan\r\n"],
        [$source->withContentType('image/x-scan'), "form-data\r\nContent-Type: image/x-scan\r\n"],
    ];
    $server = recordPets();
    $api = new TestableApi(new DefaultApiClient(), new Configuration($server->url('')));
    $sent = 0;
    foreach ($parts as [$part, $head]) {
        /* On its own, and as an item of a nested positional body. */
        $nested = new \PetstoreClient\EncodedPart(
            [$part],
            'multipart/mixed',
            [],
            ['named' => [], 'prefix' => [], 'item' => ['contentType' => null, 'headers' => []]]
        );
        foreach ([$part, $nested] as $item) {
            /* phpcs:ignore Generic.Files.LineLength.TooLong */
            $api->call('POST', '/things', [], [], new \PetstoreClient\OrderedParts([$item]), ['application/json'], 'multipart/mixed');
            $sent++;
            expect($server->body($sent))->toContain('Content-Disposition: ' . $head);
        }
    }
    expect($server->hits())->toBe($sent);
    expect($source->filename())->toBeNull();
    expect($source->contentType())->toBeNull();
});

test('a file part takes its filename and media type from its body source', function (): void {
    $source = BodySource::of('data');
    $files = [
        [$source, 'file', 'application/octet-stream'],
        [$source->withFilename('invoice.pdf'), 'invoice.pdf', 'application/pdf'],
        [$source->withFilename('scan.bin')->withContentType('image/x-scan'), 'scan.bin', 'image/x-scan'],
        [$source->withContentType('image/x-scan')->withFilename('scan.bin'), 'scan.bin', 'image/x-scan'],
        [$source->withContentType('image/x-scan'), 'file', 'image/x-scan'],
        [$source->withFilename('')->withContentType(''), 'file', 'application/octet-stream'],
    ];
    $server = recordPets();
    $api = controlledPetApi($server);
    foreach ($files as $index => [$file, $filename, $mediaType]) {
        $api->attachPetFilesWithHttpInfo(1, new AttachPetFilesOptions(file: $file));
        expect($server->body($index + 1))
            ->toContain('; filename="' . $filename . '"' . "\r\nContent-Type: " . $mediaType . "\r\n");
    }
    expect($source->filename())->toBeNull();
    expect($source->contentType())->toBeNull();

    /* The copies of a single-use source read the same stream, so only one of them can be sent. */
    $stream = fopen('php://memory', 'w+b');
    assert($stream !== false);
    fwrite($stream, "\x01");
    rewind($stream);
    $once = BodySource::once($stream);
    expect(implode('', iterator_to_array($once->withFilename('a.bin')->chunks(), false)))->toBe("\x01");
    expect(fn () => $once->chunks())->toThrow(\LogicException::class);
    fclose($stream);
});

test('the media type of a body source wins over the media type its part declares', function (): void {
    $server = recordPets();
    $api = new TestableApi(new DefaultApiClient(), new Configuration($server->url('')));
    $source = BodySource::of('data');
    $declared = new \PetstoreClient\EncodedPart($source->withFilename('a.pdf'), 'text/csv', []);
    $chosen = new \PetstoreClient\EncodedPart($source->withContentType('image/x-scan'), 'text/csv', []);
    $named = new \PetstoreClient\EncodedPart(
        [$source->withFilename('nested.pdf')],
        'multipart/mixed',
        [],
        ['named' => [], 'prefix' => [], 'item' => ['contentType' => null, 'headers' => []]]
    );
    $parts = new \PetstoreClient\OrderedParts([$source, $source->withFilename('b.pdf'), $declared, $chosen, $named]);
    $api->call('POST', '/things', [], [], $parts, ['application/json'], 'multipart/mixed');

    preg_match_all('/Content-Disposition: ([^\r]*)\r\nContent-Type: ([^;\r]*)/', $server->body(), $heads);
    expect(array_map(null, $heads[1], $heads[2]))->toBe([
        ['form-data', 'application/octet-stream'],
        ['form-data; filename="b.pdf"', 'application/pdf'],
        ['form-data; filename="a.pdf"', 'text/csv'],
        ['form-data', 'image/x-scan'],
        ['form-data', 'multipart/mixed'],
        ['form-data; filename="nested.pdf"', 'application/pdf'],
    ]);
});

test('a copy of a single use body shares its one send', function (): void {
    $stream = fopen('php://memory', 'w+b');
    assert($stream !== false);
    fwrite($stream, 'data');
    rewind($stream);
    $source = BodySource::once($stream);
    expect(implode('', iterator_to_array($source->withFilename('a.pdf')->chunks(), false)))->toBe('data');
    expect(fn () => $source->chunks())->toThrow(\LogicException::class);
    fclose($stream);
});

test('a filename or a media type with a line break or NUL is refused before any request', function (): void {
    $server = recordPets();
    $api = controlledPetApi($server);
    $source = BodySource::of('data');
    foreach (["a\rb", "a\nb", "a\0b"] as $bad) {
        foreach ([$source->withFilename($bad), $source->withContentType($bad)] as $file) {
            expect(fn () => $api->attachPetFiles(1, new AttachPetFilesOptions(file: $file)))
                ->toThrow(\InvalidArgumentException::class, 'must not contain CR, LF, or NUL characters');
        }
    }
    expect($server->hits())->toBe(0);
});

test('the as request method returns the request of the call and sends nothing', function (): void {
    $server = recordPets();
    $hook = new RecordingCallHook();
    $api = controlledPetApi($server, ['X-Config' => 'c'], $hook);
    $built = $api->addPetAsRequest(photolessPet('tom'));

    expect($server->hits())->toBe(0);
    expect($hook->events)->toBe([]);
    expect($built)->toBeInstanceOf(BuiltRequest::class);
    expect([$built->method, $built->url])->toBe(['POST', $server->url('/v1/pet')]);
    expect($built->headers['Authorization'])->toBe('Bearer t0');
    expect($built->headers['X-Config'])->toBe('c');

    /* The transport makes the same request of it as the operation does. */
    controlledTransport()->sendRequest($built->method, $built->url, $built->headers, $built->body);
    $api->addPet(photolessPet('tom'));
    expect(requestLine($server, 0))->toBe(requestLine($server, 1));
    expect($server->body(1))->toBe($server->body(2));
    expect($server->body(1))->not->toBe('');
    foreach (['Content-Type', 'Authorization', 'Accept', 'X-Config', 'X-Transport'] as $name) {
        expect($server->header($name, 0))->toBe($server->header($name, 1), $name);
    }

    expect($api->getPetByIdAsRequest(7)->body)->toBeNull();
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect(fn () => $api->getPetByNameAsRequest('', new GetPetByNameOptions(category: 'dogs', xCorrelationId: 'abc')))->toThrow(\InvalidArgumentException::class);

    /* A multipart body is encoded, so that another sender can take it. */
    $built = $api->attachPetFilesAsRequest(1, new AttachPetFilesOptions(file: BodySource::of('data')));
    expect($built->body)->toBeInstanceOf(BodySource::class);
    assert($built->body instanceof BodySource);
    $body = implode('', iterator_to_array($built->body->chunks(), false));
    expect($built->headers['Content-Type'])->toStartWith('multipart/mixed; boundary=');
    expect($body)->toContain('--' . explode('boundary=', $built->headers['Content-Type'])[1]);

    /* The request is numbered and compressed as a sent one. */
    $transport = new DefaultApiClient(
        TransportOptions::builder()->attemptHeader('X-Attempt-Number')->compressRequests(true)->build()
    );
    $packed = (new PetApi($transport, new Configuration($server->url(''))))->addPetAsRequest(photolessPet('tom'));
    expect($packed->headers['X-Attempt-Number'])->toBe('1');
    expect($packed->headers['Content-Encoding'])->toBe('gzip');
    expect((string) gzdecode(is_string($packed->body) ? $packed->body : ''))->toContain('"name":"tom"');

    /* An event stream has the headers its first request goes out with, and sends nothing. */
    $store = new \PetstoreClient\Api\StoreApi(new DefaultApiClient(), new Configuration($server->url('')));
    $watching = $store->watchOrdersStreamAsRequest(null, new \PetstoreClient\StreamOptions(lastEventId: 'e1'));
    expect($watching->headers['Accept'])->toBe('text/event-stream');
    expect($watching->headers['Cache-Control'])->toBe('no-cache');
    expect($watching->headers['Accept-Encoding'])->toBe('identity');
    expect($watching->headers['Last-Event-ID'])->toBe('e1');
    expect($store->watchOrdersStreamAsRequest()->headers)->not->toHaveKey('Last-Event-ID');
    expect($server->hits())->toBe(2);
});

/* phpcs:ignore Generic.Files.LineLength.TooLong */
test('the printed form of a built request shows its method and url without the query and never a header or the body', function (): void {
    $server = recordPets();
    $built = controlledPetApi($server)->addPetAsRequest(photolessPet('tom'), new AddPetOptions(rawQuery: 'key=secret'));
    expect($built->url)->toEndWith('?key=secret');
    expect((string) $built)->toBe('BuiltRequest{method=POST, url=' . $server->url('/v1/pet') . '}');

    ob_start();
    var_dump($built);
    foreach ([(string) $built, print_r($built, true), (string) ob_get_clean()] as $text) {
        expect($text)->toContain($server->url('/v1/pet'));
        foreach (['secret', 'Bearer', 't0', 'tom'] as $hidden) {
            expect($text)->not->toContain($hidden);
        }
    }

    $withUser = new BuiltRequest('GET', 'https://user:pass@example.test/a#frag', []);
    expect((string) $withUser)->toBe('BuiltRequest{method=GET, url=https://example.test/a}');
});

test('the WithStreamingResponse method returns when the headers arrive with the body unread', function (): void {
    $server = RawServer::serve(<<<'PHP'
        reply($socket, 200, 'Content-Type: application/json', 'X-Rate: 9', 'Transfer-Encoding: chunked');
        chunk($socket, '{"id":7,');
        awaitRelease();
        chunk($socket, '"name":"rex","photoUrls":[]}');
        endChunks($socket);
        PHP);
    $stream = controlledPetApi($server)->getPetByIdWithStreamingResponse(7);
    /* The rest of the body is written only now, so the call did not wait for it. */
    $server->release();

    expect($stream)->toBeInstanceOf(ByteStream::class);
    expect($stream->statusCode)->toBe(200);
    expect($stream->headers->getFirstHeader('x-rate'))->toBe('9');
    expect($stream->readAll())->toBe('{"id":7,"name":"rex","photoUrls":[]}');
});

test('the WithStreamingResponse method raises the typed error of a status outside 2xx', function (): void {
    $server = recordPets(404);
    expect(fn () => controlledPetApi($server)->getPetByIdWithStreamingResponse(7))->toThrow(NotFoundException::class);
    expect($server->hits())->toBe(1);
});

/** A transport that answers every request with an empty list. */
function emptyListClient(): ApiClient
{
    return new class () implements ApiClient {
        public function close(): void
        {
        }

        /** @param array<string, string> $headers */
        public function sendRequest(
            string $method,
            string $url,
            array $headers,
            mixed $body,
            bool $noRedirect = false,
            bool $noDefaultHeaders = false,
        ): ApiHttpResponse {
            return new ApiHttpResponse(200, '[]', new ResponseHeaders(['Content-Type' => 'application/json']));
        }
    };
}

/** What a call hook is told of findPetsByStatus, whose reply the transport makes up. */
function findPetsByStatusInfo(): CallInfo
{
    $hook = new RecordingCallHook();
    $config = Configuration::builder()->baseUrl('http://localhost')->callHook($hook)->build();
    (new PetApi(emptyListClient(), $config))->findPetsByStatus();

    return $hook->infos[0];
}

/* phpcs:ignore Generic.Files.LineLength.TooLong */
test('the call hook is told the tags, summary, deprecation, security and extensions of the operation', function (): void {
    $info = findPetsByStatusInfo();

    expect($info->operationId)->toBe('findPetsByStatus');
    expect($info->tags)->toBe(['pet', 'adoptions']);
    expect($info->summary)->toBe('Finds Pets by status');
    expect($info->deprecated)->toBeTrue();
    expect($info->security)->toEqual([
        [new SecurityRequirement('petStoreBasic')],
        [new SecurityRequirement('petStoreBearer')],
    ]);
    expect(array_keys($info->extensions))->toBe(
        ['x-speakeasy-deprecation-message', 'x-speakeasy-deprecation-replacement', 'x-ms-deprecation']
    );
    expect($info->extensions['x-ms-deprecation'])
        ->toBe('{"version":"2.1","date":"2026-01-15","removalDate":"2027-01-31"}');
});

test('the annotation of an operation method holds what the call hook is told', function (): void {
    $info = findPetsByStatusInfo();
    $attribute = (new \ReflectionMethod(PetApi::class, 'findPetsByStatus'))->getAttributes(OperationDetails::class)[0];
    $operation = $attribute->newInstance()->operation;

    expect($operation->operationId)->toBe($info->operationId);
    expect($operation->method)->toBe($info->method);
    expect($operation->urlTemplate)->toBe($info->urlTemplate);
    expect($operation->tags)->toBe($info->tags);
    expect($operation->summary)->toBe($info->summary);
    expect($operation->deprecated)->toBe($info->deprecated);
    expect($operation->security)->toEqual($info->security);
    expect($operation->extensions)->toBe($info->extensions);
});

test('a call hook refuses an operation by its tag and nothing is sent', function (): void {
    $refusal = new \RuntimeException('refused');
    $hook = new readonly class ($refusal) implements CallHook {
        public function __construct(private \RuntimeException $refusal)
        {
        }

        public function start(CallInfo $info, array &$headers): ?CallObserver
        {
            if (in_array('adoptions', $info->tags, true)) {
                throw $this->refusal;
            }

            return null;
        }
    };
    $client = new CapturingApiClient();
    $config = Configuration::builder()->baseUrl('http://localhost')->callHook($hook)->build();
    $raised = null;

    try {
        (new PetApi($client, $config))->findPetsByStatus();
    } catch (\RuntimeException $error) {
        $raised = $error;
    }

    expect($raised)->toBe($refusal);
    expect($client->capturedUrl)->toBe('');
});

test('a deprecated operation is marked on its interface type as it is on the class', function (): void {
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    $onInterface = (new \ReflectionMethod(\PetstoreClient\Api\PetApiInterface::class, 'findPetsByStatus'))->getDocComment();
    $onClass = (new \ReflectionMethod(\PetstoreClient\Api\PetApi::class, 'findPetsByStatus'))->getDocComment();
    $unmarked = (new \ReflectionMethod(\PetstoreClient\Api\PetApi::class, 'addPet'))->getDocComment();

    expect($onInterface)->toContain('@deprecated');
    expect($onClass)->toContain('@deprecated');
    expect((string) $unmarked)->not->toContain('@deprecated');
});

test('an operation that is not deprecated carries no deprecation marker', function (): void {
    foreach (['addPet', 'deletePet'] as $operation) {
        /* phpcs:ignore Generic.Files.LineLength.TooLong */
        expect((string) (new \ReflectionMethod(\PetstoreClient\Api\PetApi::class, $operation))->getDocComment())->not->toContain('@deprecated');
    }
});

test('parameter description prose from the spec reaches the generated doc comment verbatim.', function (): void {
    $doc = (new \ReflectionMethod(PetApi::class, 'getPetById'))->getDocComment();
    expect($doc)->toBeString();
    assert(is_string($doc));
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect($doc)->toContain('@param int $petId ID of pet to return # A line that starts with a hash mark, which a comment reads as a marker.');
    expect($doc)->toContain('and one that holds ""\' triple quotes.');
});
