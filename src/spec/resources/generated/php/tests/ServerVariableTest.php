<?php

declare(strict_types=1);

use PetstoreClient\ServerConfiguration;
use PetstoreClient\ServerVariable;

test('a null description is allowed', function (): void {
    $variable = new ServerVariable(defaultValue: 'v3');

    expect($variable->description)->toBeNull();
});

test('empty enum values means any value allowed', function (): void {
    $variable = new ServerVariable(defaultValue: 'v3');

    expect($variable->enumValues)->toBe([]);
    expect($variable->description)->toBeNull();

    $server = new ServerConfiguration('https://{env}.api.example.com', null, ['env' => $variable]);
    expect($server->getUrl(['env' => 'anything-at-all']))->toBe('https://anything-at-all.api.example.com');
});

test('exposes the default value description and enum values', function (): void {
    $variable = new ServerVariable(
        defaultValue: 'v3',
        description: 'API version',
        enumValues: ['v2', 'v3'],
    );

    expect($variable->defaultValue)->toBe('v3');
    expect($variable->description)->toBe('API version');
    expect($variable->enumValues)->toBe(['v2', 'v3']);
});

test('enum does not contain a value outside the allowed set', function (): void {
    $variable = new ServerVariable(defaultValue: 'prod', enumValues: ['prod', 'staging']);

    expect($variable->enumValues)->not->toContain('dev');
});

test('a server variable freezes its enum values so they cannot be mutated', function (): void {
    $variable = new ServerVariable(defaultValue: 'prod', enumValues: ['prod', 'staging']);

    expect(function () use ($variable): void {
        $values = (new \ReflectionProperty(ServerVariable::class, 'enumValues'))->getValue($variable);
        \assert(is_array($values));
        $values[] = 'dev';
        (new \ReflectionProperty(ServerVariable::class, 'enumValues'))->setValue($variable, $values);
    })->toThrow(\Error::class);
    expect($variable->enumValues)->toBe(['prod', 'staging']);
});

test('changing the allowed values a server variable was built from does not change them', function (): void {
    $values = ['v2', 'v3'];
    $variable = new ServerVariable(defaultValue: 'v3', enumValues: $values);

    $values[] = 'v9';

    expect($variable->enumValues)->toBe(['v2', 'v3']);
});

test('two server variables built with the same default description and allowed values are equal', function (): void {
    $first = new ServerVariable(defaultValue: 'v3', description: 'API version', enumValues: ['v2', 'v3']);
    $second = new ServerVariable(defaultValue: 'v3', description: 'API version', enumValues: ['v2', 'v3']);

    expect($first == $second)->toBeTrue();
});
