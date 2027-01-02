<?php

declare(strict_types=1);

use PetstoreClient\CallHook;
use PetstoreClient\Configuration;
use PetstoreClient\ConfigurationBuilder;
use PetstoreClient\ServerConfiguration;
use PetstoreClient\ServerVariable;
use PetstoreClient\Test\RecordingCallHook;

test('a default constructed or built configuration uses the base URL from the spec', function (): void {
    $config = new Configuration();

    expect($config->baseUrl)->toBe('/api/v3');
    expect($config->defaultHeaders)->toBe([]);
});

test('a configuration built with no settings has the documented defaults', function (): void {
    $config = Configuration::builder()->build();

    expect($config->baseUrl)->toBe('/api/v3');
    expect($config->defaultHeaders)->toBe([]);
});

test('builder returns configuration builder instance', function (): void {
    $builder = Configuration::builder();

    expect($builder)->toBeInstanceOf(ConfigurationBuilder::class);
});

test('the configuration builder refuses a call hook that cannot start a call', function (): void {
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect(fn (): mixed => callUnchecked(Configuration::builder(), 'callHook', new \stdClass()))->toThrow(\TypeError::class);
});

test('the package manifest declares no redirect following library', function (): void {
    /** @var array{require: array<string, string>} $composer */
    $composer = json_decode((string) file_get_contents(__DIR__ . '/../composer.json'), true);
    $declared = array_keys($composer['require']);

    expect(array_filter($declared, fn (string $name): bool => str_contains($name, 'redirect')))->toBe([]);
});

test('every runtime library the generated code uses is declared in the package manifest', function (): void {
    /** @var array{require: array<string, string>} $composer */
    $composer = json_decode((string) file_get_contents(__DIR__ . '/../composer.json'), true);
    $declared = array_keys($composer['require']);

    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    foreach (['brick/math', 'php-ds/php-ds', 'psr/http-client', 'symfony/http-client', 'symfony/serializer'] as $package) {
        expect($declared)->toContain($package);
    }
});

test('each library file is named after the type it declares', function (): void {
    $root = dirname(__DIR__);
    /** @var array{autoload: array{psr-4: array<string, string>}} $composer */
    $composer = json_decode((string) file_get_contents($root . '/composer.json'), true);
    $checked = 0;
    foreach ($composer['autoload']['psr-4'] as $dir) {
        $base = (string) realpath($root . '/' . $dir);
        $files = new \RecursiveIteratorIterator(
            new \RecursiveDirectoryIterator($base, \FilesystemIterator::SKIP_DOTS)
        );
        foreach ($files as $file) {
            if (!$file instanceof \SplFileInfo || $file->getExtension() !== 'php') {
                continue;
            }
            /* phpcs:ignore Generic.Files.LineLength.TooLong */
            preg_match_all('/^(?:abstract |final |readonly )*(?:class|interface|trait|enum) (\w+)/m', (string) file_get_contents($file->getPathname()), $matches);
            expect($matches[1])->toBe([$file->getBasename('.php')], $file->getPathname());
            $checked++;
        }
    }
    expect($checked)->toBeGreaterThan(0);
});

test('generated source contains no line comments outside documentation comments', function (): void {
    $root = dirname(__DIR__);
    /** @var array{autoload: array{psr-4: array<string, string>}} $composer */
    $composer = json_decode((string) file_get_contents($root . '/composer.json'), true);
    $checked = 0;
    $violations = [];
    foreach ($composer['autoload']['psr-4'] as $dir) {
        $base = (string) realpath($root . '/' . $dir);
        $files = new \RecursiveIteratorIterator(
            new \RecursiveDirectoryIterator($base, \FilesystemIterator::SKIP_DOTS)
        );
        foreach ($files as $file) {
            if (!$file instanceof \SplFileInfo || $file->getExtension() !== 'php') {
                continue;
            }
            foreach (file($file->getPathname(), FILE_IGNORE_NEW_LINES) ?: [] as $number => $line) {
                if (preg_match('#^\s*//#', $line) === 1) {
                    $violations[] = $file->getPathname() . ':' . ($number + 1);
                }
            }
            $checked++;
        }
    }
    expect($checked)->toBeGreaterThan(0);
    expect($violations)->toBe([]);
});

test('the manifest declares no dependency on a package the standard library already provides', function (): void {
    /** @var array{require: array<string, string>} $composer */
    $composer = json_decode((string) file_get_contents(__DIR__ . '/../composer.json'), true);
    $declared = array_keys($composer['require']);
    $provided = ['ext-json', 'ext-ctype', 'ext-spl', 'ext-date', 'ext-hash', 'ext-random'];

    expect(array_values(array_intersect($declared, $provided)))->toBe([]);
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect(array_values(array_filter($declared, static fn (string $name): bool => str_starts_with($name, 'symfony/polyfill-'))))->toBe([]);
});

test('the base URL that is set is read back', function (): void {
    $config = Configuration::builder()
        ->baseUrl('https://custom.example.com')
        ->build();

    expect($config->baseUrl)->toBe('https://custom.example.com');
});

test('a configuration builder chain sets the base URL and default headers in one configuration', function (): void {
    $config = Configuration::builder()
        ->baseUrl('https://custom.example.com')
        ->defaultHeader('Authorization', 'Bearer token123')
        ->defaultHeader('X-Custom', 'value')
        ->build();

    expect($config->baseUrl)->toBe('https://custom.example.com');
    expect($config->defaultHeaders)->toBe([
        'Authorization' => 'Bearer token123',
        'X-Custom' => 'value',
    ]);
});

test('builder sets single default header', function (): void {
    $config = Configuration::builder()
        ->defaultHeader('Authorization', 'Bearer token123')
        ->build();

    expect($config->defaultHeaders)->toBe(['Authorization' => 'Bearer token123']);
});

test('builder sets multiple default headers', function (): void {
    $config = Configuration::builder()
        ->defaultHeaders([
            'Authorization' => 'Bearer token123',
            'X-Custom' => 'value',
        ])
        ->build();

    expect($config->defaultHeaders)->toBe([
        'Authorization' => 'Bearer token123',
        'X-Custom' => 'value',
    ]);
});

test('builder accumulates headers', function (): void {
    $config = Configuration::builder()
        ->defaultHeader('X-First', 'one')
        ->defaultHeader('X-Second', 'two')
        ->defaultHeaders(['X-Third' => 'three'])
        ->build();

    expect($config->defaultHeaders)->toHaveCount(3);
    expect($config->defaultHeaders['X-First'])->toBe('one');
    expect($config->defaultHeaders['X-Second'])->toBe('two');
    expect($config->defaultHeaders['X-Third'])->toBe('three');
});

test('the builder carries every field that is set onto the built object', function (): void {
    $config = Configuration::builder()
        ->baseUrl('https://api.example.com')
        ->defaultHeader('Authorization', 'Bearer token')
        ->defaultHeaders(['X-Custom' => 'value'])
        ->build();

    expect($config->baseUrl)->toBe('https://api.example.com');
    expect($config->defaultHeaders)->toBe([
        'Authorization' => 'Bearer token',
        'X-Custom' => 'value',
    ]);
});

test('builder server resolves url', function (): void {
    $server = new ServerConfiguration(
        urlTemplate: 'https://{env}.example.com/api/{version}',
        description: 'Test server',
        variables: [
            'env' => new ServerVariable(
                defaultValue: 'api',
                enumValues: ['api', 'staging'],
            ),
            'version' => new ServerVariable(
                defaultValue: 'v3',
                enumValues: ['v2', 'v3'],
            ),
        ],
    );

    $config = Configuration::builder()
        ->server($server)
        ->build();

    expect($config->baseUrl)->toBe('https://api.example.com/api/v3');
});

test('builder server with variable overrides', function (): void {
    $server = new ServerConfiguration(
        urlTemplate: 'https://{env}.example.com/api/{version}',
        variables: [
            'env' => new ServerVariable(
                defaultValue: 'api',
                enumValues: ['api', 'staging'],
            ),
            'version' => new ServerVariable(
                defaultValue: 'v3',
                enumValues: ['v2', 'v3'],
            ),
        ],
    );

    $config = Configuration::builder()
        ->server($server, ['env' => 'staging', 'version' => 'v2'])
        ->build();

    expect($config->baseUrl)->toBe('https://staging.example.com/api/v2');
});

test('two objects built from one builder are separate instances', function (): void {
    $builder = Configuration::builder()->baseUrl('https://example.com');
    $first = $builder->build();
    $second = $builder->build();

    expect($first)->not->toBe($second);
    expect($first->baseUrl)->toBe($second->baseUrl);
});

test('a base URL set on the builder takes precedence over a chosen server', function (): void {
    $server = new ServerConfiguration(
        urlTemplate: 'https://api.example.com',
    );

    $config = Configuration::builder()
        ->server($server)
        ->baseUrl('https://override.example.com')
        ->build();

    expect($config->baseUrl)->toBe('https://override.example.com');
});

test('the default configuration factory returns the spec base URL', function (): void {
    $config = Configuration::defaultConfiguration();

    expect($config)->toBeInstanceOf(Configuration::class);
    expect($config->baseUrl)->toBe('/api/v3');
    expect($config->defaultHeaders)->toBe([]);
});

test('default configuration is stateless', function (): void {
    // There is no settable process-wide default: every call hands back a
    // fresh instance, so one caller cannot change what another gets.
    $first = Configuration::defaultConfiguration();
    $second = Configuration::defaultConfiguration();

    expect($second)->not->toBe($first);
    expect($first->baseUrl)->toBe('/api/v3');
    expect($second->baseUrl)->toBe($first->baseUrl);
});

test('mutating the returned default headers does not change the configuration', function (): void {
    $config = Configuration::builder()
        ->defaultHeader('X-Key', 'value')
        ->build();

    $headers = $config->defaultHeaders;
    $headers['X-Other'] = 'changed';

    expect($headers)->toHaveKey('X-Other');
    expect($config->defaultHeaders)->toBe(['X-Key' => 'value']);
});

test('the README names the builder setter that rejects a SOCKS proxy', function (): void {
    $readme = (string) file_get_contents(__DIR__ . '/../README.md');
    $section = strpos($readme, '### SOCKS proxies');

    expect($section)->not->toBeFalse();
    expect($readme)->toContain('`TransportOptions::builder()->proxy()` accepts only `http://` and `https://` URLs.');
    expect($readme)->not->toContain('`TransportOptions::proxy()`');
});

test('the generated readme opens with an installation and a usage section', function (): void {
    $readme = (string) file_get_contents(__DIR__ . '/../README.md');

    expect($readme)->toContain('## Installation');
    expect($readme)->toContain('## Usage');
    expect((int) strpos($readme, '## Installation'))->toBeLessThan((int) strpos($readme, '## Usage'));
    expect($readme)->toContain('composer require openapi/petstoreclient');
    expect($readme)->toContain('Errors derive from `OpenAPIException`');
    expect($readme)->toContain('[SKILLS.md](SKILLS.md)');
});

test('the README carries an API information section with the spec metadata', function (): void {
    $readme = (string) file_get_contents(__DIR__ . '/../README.md');

    expect($readme)->toContain("\n## API information\n");
    expect($readme)->toContain('`offset`', '`page`', '`has_more`', '`next_url`');
});

test('the Makefile has the target names that every SDK shares', function (): void {
    $makefile = (string) file_get_contents(__DIR__ . '/../Makefile');

    foreach (['install', 'build', 'test', 'lint', 'format', 'analyze', 'docs', 'clean'] as $target) {
        expect($makefile)->toContain("\n" . $target . ':');
    }
});

test('the README has a Testing your code section that names the interfaces and shows a fake', function (): void {
    $readme = (string) file_get_contents(__DIR__ . '/../README.md');
    $start = strpos($readme, "\n### Testing your code\n");

    expect($start)->not->toBeFalse();
    $start = (int) $start;
    $end = strpos($readme, "\n### ", $start + 4);
    $text = $end === false ? substr($readme, $start) : substr($readme, $start, $end - $start);
    expect($text)->toContain('ClientInterface');
    expect($text)->toContain('AdoptionsApiInterface');
    expect($text)->toContain('function fake(');
});

test('inspect masks sensitive default headers', function (): void {
    $config = Configuration::builder()
        ->defaultHeader('Authorization', 'Bearer s3cr3t')
        ->defaultHeader('Proxy-Authorization', 'Basic s3cr3t')
        ->defaultHeader('Cookie', 'session=s3cr3t')
        ->defaultHeader('X-Api-Key', 's3cr3t')
        ->defaultHeader('X-Auth-Token', 's3cr3t')
        ->defaultHeader('X-Client-Secret', 's3cr3t')
        ->defaultHeader('X-Trace', 'visible')
        ->build();

    $dump = print_r($config, true);

    expect($dump)->not->toContain('s3cr3t');
    expect($dump)->toContain('[Authorization] => ***');
    expect($dump)->toContain('[X-Trace] => visible');
    expect($config->defaultHeaders['Authorization'])->toBe('Bearer s3cr3t');
});

test('the sensitive header names are stored in lower case', function (): void {
    $config = Configuration::builder()
        ->defaultHeader('AUTHORIZATION', 'Bearer s3cr3t')
        ->defaultHeader('x-API-key', 's3cr3t')
        ->defaultHeader('X-Trace', 'visible')
        ->build();

    $dump = print_r($config, true);

    expect($dump)->not->toContain('s3cr3t');
    expect($dump)->toContain('visible');
});

test('the text form of a configuration masks a default query parameter whose name is sensitive', function (): void {
    $config = Configuration::builder()
        ->defaultQueryParams(['tenant' => 'shown-value', 'api_key' => 'hidden-value'])
        ->build();
    $dump = print_r($config, true);

    expect($dump)->toContain('shown-value');
    expect($dump)->not->toContain('hidden-value');
    expect($config->defaultQueryParams)->toBe(['tenant' => 'shown-value', 'api_key' => 'hidden-value']);
});

test('every builder setter returns the same builder so calls chain', function (): void {
    $builder = Configuration::builder();

    expect($builder->baseUrl('https://example.com'))->toBe($builder);
    expect($builder->defaultHeader('X-Key', 'value'))->toBe($builder);
    expect($builder->defaultHeaders(['X-Other' => 'val']))->toBe($builder);

    $server = new ServerConfiguration(urlTemplate: 'https://example.com');
    expect($builder->server($server))->toBe($builder);
});

// language specifics: PSR-4 class autoloading (Composer), which only PHP has.
describe('language specifics', function (): void {
    test('every SDK class autoloads from its own file in a fresh process', function (): void {
        /* PSR-4 loads a class only from a file named after it. A class declared
         * in another class's file (an inline enum next to its model, a server
         * variant next to its API group) works only once that other file happens
         * to have been loaded, so each class is referenced FIRST, in a fresh
         * process, through the composer autoloader. */
        $root = dirname(__DIR__);
        /** @var array{autoload: array{psr-4: array<string, string>}} $composer */
        $composer = json_decode((string) file_get_contents($root . '/composer.json'), true);
        $autoload = var_export($root . '/vendor/autoload.php', true);
        $checked = 0;
        foreach ($composer['autoload']['psr-4'] as $prefix => $dir) {
            $base = (string) realpath($root . '/' . $dir);
            $files = new \RecursiveIteratorIterator(
                new \RecursiveDirectoryIterator($base, \FilesystemIterator::SKIP_DOTS)
            );
            foreach ($files as $file) {
                if (!$file instanceof \SplFileInfo || $file->getExtension() !== 'php') {
                    continue;
                }
                $relative = substr($file->getPathname(), strlen($base) + 1, -4);
                $class = var_export($prefix . str_replace('/', '\\', $relative), true);
                $code = "require $autoload; exit(class_exists($class) || interface_exists($class)"
                . " || enum_exists($class) || trait_exists($class) ? 0 : 1);";
                $output = [];
                exec(escapeshellarg(PHP_BINARY) . ' -r ' . escapeshellarg($code) . ' 2>&1', $output, $status);
                expect($status)->toBe(0, "$class did not autoload cold: " . implode("\n", $output));
                $checked++;
            }
        }
        expect($checked)->toBeGreaterThan(0);
    });
});

test('the README names the environment variable of every credential', function (): void {
    $readme = (string) file_get_contents(__DIR__ . '/../README.md');

    expect($readme)->toContain('`SWAGGER_PETSTORE_OPEN_API_3_0_ADMIN_BASIC_USERNAME`');
    expect($readme)->toContain('`SWAGGER_PETSTORE_OPEN_API_3_0_ADMIN_BASIC_PASSWORD`');
    expect($readme)->toContain('`SWAGGER_PETSTORE_OPEN_API_3_0_ADOPTION_AUTH_CLIENT_ID`');
    expect($readme)->toContain('`SWAGGER_PETSTORE_OPEN_API_3_0_ADOPTION_AUTH_CLIENT_SECRET`');
    expect($readme)->toContain('`SWAGGER_PETSTORE_OPEN_API_3_0_ADOPTION_AUTH_REDIRECT_URI`');
    expect($readme)->toContain('`SWAGGER_PETSTORE_OPEN_API_3_0_ADOPTION_CLIENT_AUTH_CLIENT_ID`');
    expect($readme)->toContain('`SWAGGER_PETSTORE_OPEN_API_3_0_ADOPTION_CLIENT_AUTH_CLIENT_SECRET`');
    expect($readme)->toContain('`SWAGGER_PETSTORE_OPEN_API_3_0_API_KEY_HEADER_API_KEY`');
    expect($readme)->toContain('`SWAGGER_PETSTORE_OPEN_API_3_0_API_KEY_QUERY_API_KEY`');
    expect($readme)->toContain('`SWAGGER_PETSTORE_OPEN_API_3_0_API_KEY_API_KEY`');
    expect($readme)->toContain('`SWAGGER_PETSTORE_OPEN_API_3_0_ARCHIVE_DIGEST_USERNAME`');
    expect($readme)->toContain('`SWAGGER_PETSTORE_OPEN_API_3_0_ARCHIVE_DIGEST_PASSWORD`');
    expect($readme)->toContain('`SWAGGER_PETSTORE_OPEN_API_3_0_BROWSER_AUTH_CLIENT_ID`');
    expect($readme)->toContain('`SWAGGER_PETSTORE_OPEN_API_3_0_DEVICE_AUTH_CLIENT_ID`');
    expect($readme)->toContain('`SWAGGER_PETSTORE_OPEN_API_3_0_INTERNAL_API_KEY_API_KEY`');
    expect($readme)->toContain('`SWAGGER_PETSTORE_OPEN_API_3_0_LEGACY_AUTH_CLIENT_ID`');
    expect($readme)->toContain('`SWAGGER_PETSTORE_OPEN_API_3_0_LEGACY_AUTH_CLIENT_SECRET`');
    expect($readme)->toContain('`SWAGGER_PETSTORE_OPEN_API_3_0_LEGACY_AUTH_USERNAME`');
    expect($readme)->toContain('`SWAGGER_PETSTORE_OPEN_API_3_0_LEGACY_AUTH_PASSWORD`');
    expect($readme)->toContain('`SWAGGER_PETSTORE_OPEN_API_3_0_MACHINE_AUTH_CLIENT_ID`');
    expect($readme)->toContain('`SWAGGER_PETSTORE_OPEN_API_3_0_MACHINE_AUTH_CLIENT_SECRET`');
    expect($readme)->toContain('`SWAGGER_PETSTORE_OPEN_API_3_0_PARTNER_AUTH_CLIENT_ID`');
    expect($readme)->toContain('`SWAGGER_PETSTORE_OPEN_API_3_0_PARTNER_AUTH_CLIENT_SECRET`');
    expect($readme)->toContain('`SWAGGER_PETSTORE_OPEN_API_3_0_PET_STORE_BASIC_USERNAME`');
    expect($readme)->toContain('`SWAGGER_PETSTORE_OPEN_API_3_0_PET_STORE_BASIC_PASSWORD`');
    expect($readme)->toContain('`SWAGGER_PETSTORE_OPEN_API_3_0_PET_STORE_BEARER_TOKEN`');
    expect($readme)->toContain('`SWAGGER_PETSTORE_OPEN_API_3_0_PKCE_AUTH_CLIENT_ID`');
    expect($readme)->toContain('`SWAGGER_PETSTORE_OPEN_API_3_0_PKCE_AUTH_CLIENT_SECRET`');
    expect($readme)->toContain('`SWAGGER_PETSTORE_OPEN_API_3_0_PKCE_AUTH_REDIRECT_URI`');
    expect($readme)->toContain('`SWAGGER_PETSTORE_OPEN_API_3_0_SERVICE_TOKEN_TOKEN`');
    expect($readme)->toContain('`SWAGGER_PETSTORE_OPEN_API_3_0_SESSION_COOKIE_API_KEY`');
    expect($readme)->toContain('`SWAGGER_PETSTORE_OPEN_API_3_0_SSO_AUTH_CLIENT_ID`');
    expect($readme)->toContain('`SWAGGER_PETSTORE_OPEN_API_3_0_SSO_AUTH_CLIENT_SECRET`');
    expect($readme)->toContain('`SWAGGER_PETSTORE_OPEN_API_3_0_SSO_AUTH_REDIRECT_URI`');
    expect($readme)->toContain('`SWAGGER_PETSTORE_OPEN_API_3_0_USER_AUTH_CLIENT_ID`');
    expect($readme)->toContain('`SWAGGER_PETSTORE_OPEN_API_3_0_USER_AUTH_CLIENT_SECRET`');
    expect($readme)->toContain('`SWAGGER_PETSTORE_OPEN_API_3_0_USER_AUTH_REDIRECT_URI`');
});

test('the readme and the skills guide use the manifest package name', function (): void {
    $root = dirname(__DIR__);
    /** @var array{name: string} $composer */
    $composer = json_decode((string) file_get_contents($root . '/composer.json'), true);
    $readme = (string) file_get_contents($root . '/README.md');

    expect($readme)->toContain('- Name: `' . $composer['name'] . '`');
    expect((string) file_get_contents($root . '/SKILLS.md'))->toContain('composer require ' . $composer['name']);
    expect($readme)->toContain('- Namespace: `' . substr(Configuration::class, 0, -strlen('\\Configuration')) . '`');
    expect($readme)->toContain('`TransportOptions::builder()->proxy()` accepts only');
    expect($readme)->not->toContain('dead code');
});

test('the skills guide types multipart file parameters as the body source', function (): void {
    $skills = (string) file_get_contents(__DIR__ . '/../SKILLS.md');

    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect($skills)->toContain('Multipart file parameters are typed as `BodySource` (`BodySource[]` for a multi-file field)');
    expect($skills)->not->toContain('SplFileInfo');
});

test('the generated project runs its hand-written spec directory together with its tests', function (): void {
    $root = dirname(__DIR__);
    if (!is_file($root . '/phpunit.xml') || !is_dir($root . '/spec')) {
        test()->markTestSkipped('No phpunit.xml or no spec directory in this project');
    }
    $xml = simplexml_load_file($root . '/phpunit.xml');
    assert($xml instanceof \SimpleXMLElement);
    $directories = array_map(strval(...), $xml->xpath('//testsuite/directory') ?: []);

    expect($directories)->toContain('tests');
    expect($directories)->toContain('spec');

    $ruleset = (string) file_get_contents($root . '/phpcs.xml');
    expect($ruleset)->toContain('<file>.</file>');
    expect($ruleset)->not->toContain('<exclude-pattern>spec');
});

test('the projects own build compiles runs and lints the hand written spec directory', function (): void {
    $root = dirname(__DIR__);
    expect(is_dir($root . '/spec'))->toBeTrue();
    $makefile = (string) file_get_contents($root . '/Makefile');
    $analysis = (string) file_get_contents($root . '/phpstan.neon');
    $ruleset = (string) file_get_contents($root . '/phpcs.xml');

    expect($makefile)->toContain("\tvendor/bin/pest --testdox --parallel\n");
    expect($makefile)->toContain("\tvendor/bin/phpcs\n");
    expect($makefile)->toContain("\tvendor/bin/phpstan analyse\n");
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect((string) file_get_contents($root . '/phpunit.xml'))->toContain('<directory suffix="Test.php">spec</directory>');
    expect($ruleset)->toContain('<file>.</file>');
    expect($ruleset)->not->toContain('<exclude-pattern>spec');
    expect(preg_match('/^  paths:\n    - \.\n/m', $analysis))->toBe(1);
    expect(preg_match('/^  excludePaths:\n(?:    - (?!spec)\S+\n)+/m', $analysis))->toBe(1);
    expect($analysis)->not->toContain('- spec');
});

test('the skills guide names the root error and the error types that are siblings of the API error', function (): void {
    $skills = (string) file_get_contents(__DIR__ . '/../SKILLS.md');

    expect(preg_match('/- `[A-Za-z0-9]+Exception` \(root\)/', $skills))->toBe(1);
    foreach (['SerializationException', 'OAuth2ServerException', 'OAuth2TokenException'] as $name) {
        expect($skills)->toContain('  - `' . $name . '`');
    }
    expect($skills)->toContain('  - `ApiException`');
    expect($skills)->toContain('Every failure the SDK raises derives from');
});

test('the skills guide documents the retries in its configuration section', function (): void {
    $skills = (string) file_get_contents(__DIR__ . '/../SKILLS.md');
    $start = strpos($skills, "\n## Configuration\n");
    $end = strpos($skills, "\n## API Methods\n");
    expect($start)->toBeInt();
    expect($end)->toBeInt();
    assert(is_int($start) && is_int($end));
    $section = substr($skills, $start, $end - $start);

    expect($section)->toContain("\n### Retries\n");
    expect($section)->toContain('maxRetries(');
    expect($section)->toContain('`Retry-After`');
    expect($skills)->toContain('`offset`', '`page`', '`has_more`', '`next_url`');
});

test('the builder stores the call hook on the configuration it builds', function (): void {
    $hook = new RecordingCallHook();

    $config = Configuration::builder()->callHook($hook)->build();

    expect($config->getCallHook())->toBe($hook);
    expect($config->callHook)->toBeInstanceOf(CallHook::class);
});

test('a configuration has no call hook until one is set', function (): void {
    expect(Configuration::builder()->build()->getCallHook())->toBeNull();
    expect((new Configuration())->getCallHook())->toBeNull();
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect(Configuration::builder()->callHook(new RecordingCallHook())->callHook(null)->build()->getCallHook())->toBeNull();
});

test('passing null to the builder clears the call hook', function (): void {
    $cleared = Configuration::builder()->callHook(new RecordingCallHook())->callHook(null)->build();

    expect($cleared->getCallHook())->toBeNull();
    expect($cleared->callHook)->toBeNull();
});

test('the string form of a configuration does not print the call hook', function (): void {
    $config = Configuration::builder()->callHook(new RecordingCallHook())->build();

    expect(print_r($config, true))->not->toContain('RecordingCallHook');
});

test('a configuration built through the builder returns the base URL set on the builder', function (): void {
    $config = Configuration::builder()->baseUrl('https://api.example.test')->build();

    expect($config->baseUrl)->toBe('https://api.example.test');
});

test('the last base url set on the builder wins', function (): void {
    $config = Configuration::builder()
        ->baseUrl('https://first.example.test')
        ->baseUrl('https://api.example.test')
        ->build();

    expect($config->baseUrl)->toBe('https://api.example.test');
});

test('the default configuration and builder both use the base URL declared in the specification', function (): void {
    expect((new Configuration())->baseUrl)->toBe('/api/v3');
    expect(Configuration::builder()->build()->baseUrl)->toBe('/api/v3');
});

test('a templated server URL resolves from each variables default when no overrides are given', function (): void {
    $server = new ServerConfiguration(
        urlTemplate: 'https://{env}.example.com/api/{version}',
        description: 'Test server',
        variables: [
            'env' => new ServerVariable(
                defaultValue: 'api',
                enumValues: ['api', 'staging'],
            ),
            'version' => new ServerVariable(
                defaultValue: 'v3',
                enumValues: ['v2', 'v3'],
            ),
        ],
    );

    $config = Configuration::builder()
        ->server($server)
        ->build();

    expect($config->baseUrl)->toBe('https://api.example.com/api/v3');
});

test('changing the headers returned from a configuration does not change the headers it holds', function (): void {
    $config = Configuration::builder()->defaultHeader('X-Custom', 'value')->build();

    $headers = $config->defaultHeaders;
    $headers['X-Custom'] = 'changed';

    expect($config->defaultHeaders)->toBe(['X-Custom' => 'value']);
});

test('the configurations debug text shows the base URL and the non sensitive default headers', function (): void {
    $config = Configuration::builder()
        ->baseUrl('https://api.example.com/v2')
        ->defaultHeader('X-Trace', 'visible')
        ->build();

    $dump = print_r($config, true);

    expect($dump)->toContain('https://api.example.com/v2');
    expect($dump)->toContain('X-Trace');
    expect($dump)->toContain('visible');
});

test('no process wide default configuration exists so each lookup returns a fresh configuration', function (): void {
    expect(Configuration::defaultConfiguration())->not->toBe(Configuration::defaultConfiguration());
    $reflection = new \ReflectionClass(Configuration::class);
    expect($reflection->hasMethod('setDefaultConfiguration'))->toBeFalse();
    expect($reflection->hasMethod('setDefault'))->toBeFalse();
});

/**
 * The info string and the body of every fence tagged php, in file order.
 *
 * @return list<array{0: string, 1: string}>
 */
function examplesPhpFences(string $text): array
{
    preg_match_all('/^```(php[^\n]*)\n(.*?)^```$/ms', $text, $matches, PREG_SET_ORDER);
    $fences = [];
    foreach ($matches as $match) {
        $fences[] = [$match[1], $match[2]];
    }

    return $fences;
}

function examplesRootFile(string $name): string
{
    return (string) file_get_contents(__DIR__ . '/../' . $name);
}

test('a generated SDK ships a quickstart example that builds a client and calls one operation', function (): void {
    $quickstart = examplesRootFile('examples/quickstart.php');

    expect($quickstart)->toContain("require __DIR__ . '/../vendor/autoload.php';");
    expect($quickstart)->toContain('$client = Client::withToken($host, $token);');
    expect($quickstart)->toContain('$client->documents->searchDocuments();');
    expect($quickstart)->toContain('$client->close();');
});

test('the quickstart reads the host and token from the environment and holds no literal credential', function (): void {
    $quickstart = examplesRootFile('examples/quickstart.php');
    $readme = examplesRootFile('README.md');

    foreach (['SWAGGER_PETSTORE_OPEN_API_3_0_BASE_URL', 'SWAGGER_PETSTORE_OPEN_API_3_0_TOKEN'] as $name) {
        expect($quickstart)->toContain("getenv('" . $name . "')");
        expect($readme)->toContain($name);
    }
    expect($quickstart)->not->toContain('your-token');
});

test('the README usage fence and the quickstart hold the same statements line for line', function (): void {
    $readme = examplesRootFile('README.md');
    $start = strpos($readme, "\n## Usage\n");
    expect($start)->toBeInt();
    assert(is_int($start));
    $end = strpos($readme, "\n## ", $start + 1);
    $usage = $end === false ? substr($readme, $start) : substr($readme, $start, $end - $start);
    $fences = examplesPhpFences($usage);
    expect($fences)->not->toBeEmpty();
    $quickstart = (string) preg_replace('/\s+/', '', examplesRootFile('examples/quickstart.php'));

    $position = 0;
    foreach (explode("\n", $fences[0][1]) as $line) {
        $statement = (string) preg_replace('/\s+/', '', $line);
        if ($statement === '' || str_starts_with($line, 'use ')) {
            continue;
        }
        $found = strpos($quickstart, $statement, $position);
        expect($found)->toBeInt('expected the quickstart to hold, in order: ' . $line);
        assert(is_int($found));
        $position = $found + strlen($statement);
    }
});

test('every fence in the README and SKILLS tagged with the SDK language declares its kind', function (): void {
    foreach (['README.md', 'SKILLS.md'] as $name) {
        $fences = examplesPhpFences(examplesRootFile($name));
        expect($fences)->not->toBeEmpty();
        foreach ($fences as [$info]) {
            expect(in_array($info, ['php file', 'php statements'], true))->toBeTrue($name . ': ' . $info);
        }
    }
});

test('no fence tagged with the SDK language holds a placeholder line', function (): void {
    foreach (['README.md', 'SKILLS.md'] as $name) {
        foreach (examplesPhpFences(examplesRootFile($name)) as [, $body]) {
            foreach (explode("\n", $body) as $line) {
                $stripped = trim($line);
                expect($stripped === '...' || str_contains($line, '(...)'))->toBeFalse($name . ': ' . $line);
                /* phpcs:ignore Generic.Files.LineLength.TooLong */
                expect(str_starts_with($stripped, '<') && str_ends_with($stripped, '>'))->toBeFalse($name . ': ' . $line);
                expect($line)->not->toContain('$api->');
                expect($line)->not->toContain('$body');
                expect($line)->not->toContain('OperationOptions(');
                /* A model built from nothing stands for a value the reader has to fill in. */
                preg_match_all('/new ([A-Z][A-Za-z0-9]*)\(\)/', $line, $built);
                foreach ($built[1] as $class) {
                    expect(class_exists('PetstoreClient\Models\\' . $class))->toBeFalse($name . ': ' . $line);
                }
            }
        }
    }
});

test('the SDK makefile has an examples target that builds every file under examples', function (): void {
    $makefile = examplesRootFile('Makefile');

    expect($makefile)->toContain("\nexamples: install\n");
    expect($makefile)->toContain("\nexamples-run: examples\n");
    expect($makefile)->toContain("find examples -name '*.php'");
    expect($makefile)->toContain('vendor/bin/phpstan analyse --no-progress --memory-limit=-1 examples');
});

test('the reference has every operation and a call of each one that is not deprecated', function (): void {
    $operations = preg_match_all('/^\| `\w+` \| `[A-Z]+ /m', (string) file_get_contents(__DIR__ . '/../README.md'));
    $sections = array_slice(explode("\n### ", (string) file_get_contents(__DIR__ . '/../REFERENCE.md')), 1);

    expect(count($sections))->toBe($operations);
    foreach ($sections as $section) {
        expect(str_contains($section, "\n```php file\n"))->toBe(!str_contains($section, "\nDeprecated: "));
    }
});

test('the readme and the skills guide describe a graceful close', function (): void {
    $root = dirname(__DIR__);
    $readme = (string) file_get_contents($root . '/README.md');
    $skills = (string) file_get_contents($root . '/SKILLS.md');

    expect($readme)->toContain('`$client->close()` closes the client');
    expect($skills)->toContain('### Closing the client');
    expect($readme)->toContain('A cookie parameter is sent exactly as you give it');
    expect($skills)->toContain('A cookie parameter is sent exactly as you give it');
});

test('the readme carries its sections in the shared order', function (): void {
    $readme = (string) file_get_contents(__DIR__ . '/../README.md');
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    $order = ['## API information', '## Requirements', '## Installation', '## Usage', '## Development', '## Platform notes', '## Caveats', '## Not supported'];
    $previous = -1;

    foreach ($order as $heading) {
        $position = strpos($readme, "\n" . $heading . "\n");
        expect($position)->not->toBeFalse();
        expect((int) $position)->toBeGreaterThan($previous);
        $previous = (int) $position;
    }
});

test('the readme names the authors', function (): void {
    $root = dirname(__DIR__);
    /** @var array{authors: list<array{name: string}>} $composer */
    $composer = json_decode((string) file_get_contents($root . '/composer.json'), true);
    $readme = (string) file_get_contents($root . '/README.md');

    expect($composer['authors'])->not->toBeEmpty();
    foreach ($composer['authors'] as $author) {
        expect($readme)->toContain($author['name']);
    }
});

test('the manifest names the contact of the specification as its author', function (): void {
    $root = dirname(__DIR__);
    /** @var array{authors: list<array{name: string, email: string}>} $composer */
    $composer = json_decode((string) file_get_contents($root . '/composer.json'), true);
    $readme = (string) file_get_contents($root . '/README.md');

    expect($composer['authors'][0]['name'])->toBe('Petstore API support');
    expect($readme)->toContain('- **Contact:** ' . $composer['authors'][0]['name']);
    expect($readme)->toContain('- **Contact email:** ' . $composer['authors'][0]['email']);
});

test('the license name and url in the package manifest come from one license choice', function (): void {
    $root = dirname(__DIR__);
    /** @var array{license: string} $composer */
    $composer = json_decode((string) file_get_contents($root . '/composer.json'), true);
    $readme = (string) file_get_contents($root . '/README.md');

    expect($composer['license'])->toBe('Apache-2.0');
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect($readme)->toContain('- **License:** Apache 2.0 (https://spdx.org/licenses/' . $composer['license'] . '.html)');
});

test('the readme lists the license in the package section', function (): void {
    $root = dirname(__DIR__);
    /** @var array{license: string} $composer */
    $composer = json_decode((string) file_get_contents($root . '/composer.json'), true);
    $readme = (string) file_get_contents($root . '/README.md');
    $package = strpos($readme, "\n### Package\n");

    expect($package)->not->toBeFalse();
    expect(substr($readme, (int) $package, 400))
        ->toMatch('/^- License: .*' . preg_quote($composer['license'], '/') . '/m');
});

test('the readme and the skills guide name the credential of each security scheme', function (): void {
    $root = dirname(__DIR__);

    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect((string) file_get_contents($root . '/README.md'))->toContain('The client takes one optional credential per security scheme, named after the scheme');
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect((string) file_get_contents($root . '/SKILLS.md'))->toContain('Configure one optional credential per security scheme on the client, by name:');
    expect((string) file_get_contents($root . '/README.md'))->toContain("\n### Credentials per security scheme\n");
    expect((string) file_get_contents($root . '/README.md'))->toContain("\n### Closing the client\n");
    expect((string) file_get_contents($root . '/README.md'))->toContain("\n### Cookie parameters\n");
});

test('the readme documents per call options error request context and design notes', function (): void {
    $readme = (string) file_get_contents(__DIR__ . '/../README.md');

    expect($readme)->toContain("\n### Per-call options\n");
    expect($readme)->toContain("\n### Errors\n");
    expect($readme)->toContain("\n### Request id\n");
    expect($readme)->toContain("\n## Platform notes\n");
});

test('the readme documents the retry option and does not say requests are never retried', function (): void {
    $readme = (string) file_get_contents(__DIR__ . '/../README.md');

    expect($readme)->toContain('### Automatic retries');
    expect($readme)->toContain('`TransportOptions::builder()->maxRetries()` sets how many times');
    expect($readme)->toContain('`maxRetries(0)` disables retrying');
    expect($readme)->not->toContain('requests are never retried');
    expect($readme)->not->toContain('never retries');
});

test('the readme lists the unsupported features by heading', function (): void {
    $readme = (string) file_get_contents(__DIR__ . '/../README.md');
    $section = strpos($readme, "\n## Not supported\n");
    expect($section)->not->toBeFalse();

    $headings = [
        '### Webhooks and callbacks',
        '### XML bodies and `nodeType`',
        '### Link Objects',
        '### Mutual TLS security schemes',
        '### Conditional-required validation (`dependentRequired` / `dependentSchemas`)',
        '### SOCKS proxies',
        '### `LICENSE` file is not auto-emitted',
    ];
    $previous = (int) $section;

    foreach ($headings as $heading) {
        $position = strpos($readme, "\n" . $heading . "\n");
        expect($position)->not->toBeFalse();
        expect((int) $position)->toBeGreaterThan($previous);
        $previous = (int) $position;
    }
});

test('the readme makes no claim about how other sdks behave', function (): void {
    $readme = (string) file_get_contents(__DIR__ . '/../README.md');

    expect(stripos($readme, 'other SDK'))->toBeFalse();
    expect(stripos($readme, 'unlike other'))->toBeFalse();
});

test('the readme names the versioning policy the package follows', function (): void {
    $readme = (string) file_get_contents(__DIR__ . '/../README.md');

    expect($readme)->toContain("\n### Versioning\n");
    expect($readme)->toContain('The package follows semantic versioning');
});

test('the readme says every operation takes an options object', function (): void {
    $readme = (string) file_get_contents(__DIR__ . '/../README.md');

    expect($readme)->toContain('Every operation takes an options object as its last argument');
});

test('the readme schema constraints section states the order of a unique items array', function (): void {
    $readme = (string) file_get_contents(__DIR__ . '/../README.md');
    $section = strpos($readme, "\n### Schema constraints\n");
    expect($section)->not->toBeFalse();
    $text = substr($readme, (int) $section, 2000);

    expect($text)->toContain('A `uniqueItems` array is held in a `\Ds\Set` and written in a defined order');
});

test('the skills configuration has the shared subsections in the shared order', function (): void {
    $skills = (string) file_get_contents(__DIR__ . '/../SKILLS.md');
    $start = strpos($skills, "\n## Configuration\n");
    expect($start)->not->toBeFalse();
    $previous = (int) $start;

    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    foreach (['### Custom Transport Options', '### Retries', '### Streaming', '### Pagination', '### Custom HTTP client', '### Cancellation', '### Per-call options'] as $heading) {
        $position = strpos($skills, "\n" . $heading . "\n");
        expect($position)->not->toBeFalse();
        expect((int) $position)->toBeGreaterThan($previous);
        $previous = (int) $position;
    }
});

test('the skills guide names the authenticator seam of the language', function (): void {
    $skills = (string) file_get_contents(__DIR__ . '/../SKILLS.md');

    expect($skills)->toContain('All authentication is handled via `Authenticator` implementations');
    expect(interface_exists(\PetstoreClient\Auth\Authenticator::class))->toBeTrue();
    expect((new \ReflectionClass(\PetstoreClient\Auth\BaseAuthenticator::class))->isAbstract())->toBeTrue();
});

/* phpcs:ignore Generic.Files.LineLength.TooLong */
test('the readme has sections for optional and nullable, unknown enum values, response headers and streaming', function (): void {
    $readme = (string) file_get_contents(__DIR__ . '/../README.md');

    expect($readme)->toContain('Retries never extend the request timeout');
    expect($readme)->toContain('a request is never retried after the first body byte');
    expect($readme)->toContain("\n### Optional and nullable\n");
    expect($readme)->toContain("\n### Unknown enum values and discriminators\n");
    expect($readme)->toContain("\n### Response headers\n");
    expect($readme)->toContain("\n### Streaming\n");
});

test('the readme caveats section covers decimal precision and optional and nullable', function (): void {
    $readme = (string) file_get_contents(__DIR__ . '/../README.md');
    $caveats = (int) strpos($readme, "\n## Caveats\n");

    expect($caveats)->toBeGreaterThan(0);
    expect((int) strpos($readme, "\n### Decimal precision\n"))->toBeGreaterThan($caveats);
    expect((int) strpos($readme, "\n### Optional and nullable\n"))->toBeGreaterThan($caveats);
});

test('every development dependency the generated tests use is declared in the project manifest', function (): void {
    $root = dirname(__DIR__);
    /** @var array{require: array<string, string>, require-dev: array<string, string>} $composer */
    $composer = json_decode((string) file_get_contents($root . '/composer.json'), true);

    expect($composer['require-dev'])->toHaveKey('pestphp/pest');
    expect($composer['require-dev'])->toHaveKey('nyholm/psr7');
    expect($composer['require'])->toHaveKey('php-ds/php-ds');
});

test('the dependency audit section of the readme agrees with the makefile', function (): void {
    $root = dirname(__DIR__);
    $makefile = (string) file_get_contents($root . '/Makefile');
    $readme = (string) file_get_contents($root . '/README.md');

    expect($makefile)->toContain("\naudit:");
    expect($readme)->toContain('### Dependency audit');
    expect($readme)->toContain('composer audit');
});

test('the makefile carries a dependency audit target', function (): void {
    $makefile = (string) file_get_contents(__DIR__ . '/../Makefile');

    expect($makefile)->toContain("\naudit: install\n");
    expect($makefile)->toContain('composer audit');
});

test('the sensitive header names listed in a comment have no dangling separator', function (): void {
    $doc = (string) (new \ReflectionMethod(Configuration::class, '__debugInfo'))->getDocComment();

    expect($doc)->toContain('Proxy-Authorization, Cookie or containing key, token or secret.');
    expect(preg_match('/,\s*\n\s*\*\s*(\n|\/)/', $doc))->toBe(0);
});

test('the skill documents the environment variable of every credential', function (): void {
    $skills = (string) file_get_contents(__DIR__ . '/../SKILLS.md');

    expect($skills)->toContain('Every variable is named `SWAGGER_PETSTORE_OPEN_API_3_0_`');
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect($skills)->toContain('`PetStoreBasicAuthenticator` reads `SWAGGER_PETSTORE_OPEN_API_3_0_PET_STORE_BASIC_USERNAME` for `username`.');
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect($skills)->toContain('`PetStoreBasicAuthenticator` reads `SWAGGER_PETSTORE_OPEN_API_3_0_PET_STORE_BASIC_PASSWORD` for `password`.');
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect($skills)->toContain('`AdminBasicAuthenticator` reads `SWAGGER_PETSTORE_OPEN_API_3_0_ADMIN_BASIC_USERNAME` for `username`.');
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect($skills)->toContain('`AdminBasicAuthenticator` reads `SWAGGER_PETSTORE_OPEN_API_3_0_ADMIN_BASIC_PASSWORD` for `password`.');
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect($skills)->toContain('`ArchiveDigestAuthenticator` reads `SWAGGER_PETSTORE_OPEN_API_3_0_ARCHIVE_DIGEST_USERNAME` for `username`.');
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect($skills)->toContain('`ArchiveDigestAuthenticator` reads `SWAGGER_PETSTORE_OPEN_API_3_0_ARCHIVE_DIGEST_PASSWORD` for `password`.');
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect($skills)->toContain('`PetStoreBearerAuthenticator` reads `SWAGGER_PETSTORE_OPEN_API_3_0_PET_STORE_BEARER_TOKEN` for `token`.');
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect($skills)->toContain('`ServiceTokenAuthenticator` reads `SWAGGER_PETSTORE_OPEN_API_3_0_SERVICE_TOKEN_TOKEN` for `token`.');
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect($skills)->toContain('`ApiKeyHeaderAuthenticator` reads `SWAGGER_PETSTORE_OPEN_API_3_0_API_KEY_HEADER_API_KEY` for `apiKey`.');
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect($skills)->toContain('`InternalApiKeyAuthenticator` reads `SWAGGER_PETSTORE_OPEN_API_3_0_INTERNAL_API_KEY_API_KEY` for `apiKey`.');
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect($skills)->toContain('`ApiKeyQueryAuthenticator` reads `SWAGGER_PETSTORE_OPEN_API_3_0_API_KEY_QUERY_API_KEY` for `apiKey`.');
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect($skills)->toContain('`SessionCookieAuthenticator` reads `SWAGGER_PETSTORE_OPEN_API_3_0_SESSION_COOKIE_API_KEY` for `apiKey`.');
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect($skills)->toContain('`ApiKeySchemeAuthenticator` reads `SWAGGER_PETSTORE_OPEN_API_3_0_API_KEY_API_KEY` for `apiKey`.');
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect($skills)->toContain('`MachineAuthClientCredentialsAuthenticator` reads `SWAGGER_PETSTORE_OPEN_API_3_0_MACHINE_AUTH_CLIENT_ID` for `clientId`.');
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect($skills)->toContain('`MachineAuthClientCredentialsAuthenticator` reads `SWAGGER_PETSTORE_OPEN_API_3_0_MACHINE_AUTH_CLIENT_SECRET` for `clientSecret`.');
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect($skills)->toContain('`LegacyAuthPasswordAuthenticator` reads `SWAGGER_PETSTORE_OPEN_API_3_0_LEGACY_AUTH_CLIENT_ID` for `clientId`.');
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect($skills)->toContain('`LegacyAuthPasswordAuthenticator` reads `SWAGGER_PETSTORE_OPEN_API_3_0_LEGACY_AUTH_CLIENT_SECRET` for `clientSecret`.');
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect($skills)->toContain('`LegacyAuthPasswordAuthenticator` reads `SWAGGER_PETSTORE_OPEN_API_3_0_LEGACY_AUTH_USERNAME` for `username`.');
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect($skills)->toContain('`LegacyAuthPasswordAuthenticator` reads `SWAGGER_PETSTORE_OPEN_API_3_0_LEGACY_AUTH_PASSWORD` for `password`.');
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect($skills)->toContain('`UserAuthAuthorizationCodeAuthenticator` reads `SWAGGER_PETSTORE_OPEN_API_3_0_USER_AUTH_CLIENT_ID` for `clientId`.');
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect($skills)->toContain('`UserAuthAuthorizationCodeAuthenticator` reads `SWAGGER_PETSTORE_OPEN_API_3_0_USER_AUTH_CLIENT_SECRET` for `clientSecret`.');
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect($skills)->toContain('`UserAuthAuthorizationCodeAuthenticator` reads `SWAGGER_PETSTORE_OPEN_API_3_0_USER_AUTH_REDIRECT_URI` for `redirectUri`.');
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect($skills)->toContain('`BrowserAuthImplicitAuthenticator` reads `SWAGGER_PETSTORE_OPEN_API_3_0_BROWSER_AUTH_CLIENT_ID` for `clientId`.');
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect($skills)->toContain('`DeviceAuthDeviceAuthorizationAuthenticator` reads `SWAGGER_PETSTORE_OPEN_API_3_0_DEVICE_AUTH_CLIENT_ID` for `clientId`.');
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect($skills)->toContain('`AdoptionAuthAuthorizationCodeAuthenticator` reads `SWAGGER_PETSTORE_OPEN_API_3_0_ADOPTION_AUTH_CLIENT_ID` for `clientId`.');
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect($skills)->toContain('`AdoptionAuthAuthorizationCodeAuthenticator` reads `SWAGGER_PETSTORE_OPEN_API_3_0_ADOPTION_AUTH_CLIENT_SECRET` for `clientSecret`.');
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect($skills)->toContain('`AdoptionAuthAuthorizationCodeAuthenticator` reads `SWAGGER_PETSTORE_OPEN_API_3_0_ADOPTION_AUTH_REDIRECT_URI` for `redirectUri`.');
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect($skills)->toContain('`PkceAuthAuthorizationCodeAuthenticator` reads `SWAGGER_PETSTORE_OPEN_API_3_0_PKCE_AUTH_CLIENT_ID` for `clientId`.');
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect($skills)->toContain('`PkceAuthAuthorizationCodeAuthenticator` reads `SWAGGER_PETSTORE_OPEN_API_3_0_PKCE_AUTH_CLIENT_SECRET` for `clientSecret`.');
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect($skills)->toContain('`PkceAuthAuthorizationCodeAuthenticator` reads `SWAGGER_PETSTORE_OPEN_API_3_0_PKCE_AUTH_REDIRECT_URI` for `redirectUri`.');
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect($skills)->toContain('`AdoptionClientAuthClientCredentialsAuthenticator` reads `SWAGGER_PETSTORE_OPEN_API_3_0_ADOPTION_CLIENT_AUTH_CLIENT_ID` for `clientId`.');
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect($skills)->toContain('`AdoptionClientAuthClientCredentialsAuthenticator` reads `SWAGGER_PETSTORE_OPEN_API_3_0_ADOPTION_CLIENT_AUTH_CLIENT_SECRET` for `clientSecret`.');
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect($skills)->toContain('`SsoAuthAuthenticator` reads `SWAGGER_PETSTORE_OPEN_API_3_0_SSO_AUTH_CLIENT_ID` for `clientId`.');
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect($skills)->toContain('`SsoAuthAuthenticator` reads `SWAGGER_PETSTORE_OPEN_API_3_0_SSO_AUTH_CLIENT_SECRET` for `clientSecret`.');
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect($skills)->toContain('`SsoAuthAuthenticator` reads `SWAGGER_PETSTORE_OPEN_API_3_0_SSO_AUTH_REDIRECT_URI` for `redirectUri`.');
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect($skills)->toContain('`PartnerAuthClientCredentialsAuthenticator` reads `SWAGGER_PETSTORE_OPEN_API_3_0_PARTNER_AUTH_CLIENT_ID` for `clientId`.');
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    expect($skills)->toContain('`PartnerAuthClientCredentialsAuthenticator` reads `SWAGGER_PETSTORE_OPEN_API_3_0_PARTNER_AUTH_CLIENT_SECRET` for `clientSecret`.');
});

test('the skills guide documents every generated server', function (): void {
    $skills = (string) file_get_contents(__DIR__ . '/../SKILLS.md');
    $names = [];
    /* phpcs:ignore Generic.Files.LineLength.TooLong */
    foreach ((new \ReflectionClass(\PetstoreClient\Servers::class))->getMethods(\ReflectionMethod::IS_STATIC) as $method) {
        if (preg_match('/^server\d+$/', $method->getName()) === 1) {
            $names[] = $method->getName();
            expect($skills)->toContain('Servers::' . $method->getName() . '()');
        }
    }
    expect($names)->not->toBe([]);
});
