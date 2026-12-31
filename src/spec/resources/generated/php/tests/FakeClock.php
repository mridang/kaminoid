<?php

declare(strict_types=1);

namespace PetstoreClient\Test;

use DateTimeImmutable;
use PetstoreClient\Clock;

/**
 * A hand-written clock for tests. It stands still until the test moves it, so no test waits for
 * real time and no test replaces a global function.
 */
final class FakeClock implements Clock
{
    private float $wallStep = 0.0;

    public function __construct(private float $seconds = 1_000_000.0)
    {
    }

    public function now(): DateTimeImmutable
    {
        $seconds = $this->seconds + $this->wallStep;
        $whole = (int) floor($seconds);
        $microseconds = (int) round(($seconds - $whole) * 1_000_000);

        return (new DateTimeImmutable('@' . $whole))->modify('+' . $microseconds . ' microseconds');
    }

    public function monotonic(): float
    {
        return $this->seconds;
    }

    /** Step the wall clock alone, as an operator or a time service does; the monotonic reading stays. */
    public function stepWall(float $seconds): void
    {
        $this->wallStep += $seconds;
    }

    /** Move the clock to the given epoch second. */
    public function set(float $seconds): void
    {
        $this->seconds = $seconds;
    }

    /** Move the clock on by the given number of seconds. */
    public function advance(float $seconds): void
    {
        $this->seconds += $seconds;
    }
}
