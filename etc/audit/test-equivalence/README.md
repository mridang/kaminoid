# Test equivalence audit

The twelve SDKs declare the same 2,671 test names the same number of times (`TestNamesParityTest`). This audit looked
inside the tests: does a test with one name check the same thing with the same inputs in every language?

## How it was made

1. `./gradlew test --tests TestNamesParityTest -DparityDump=<file>` lists every test with its language, comparable
   name and file and line.
2. For every one of the 2,671 names, the twelve test bodies were put side by side (a body longer than 70 lines cut).
3. A reviewer read the twelve bodies, decided what the majority of them check, and listed every language that differs.

## What a row says

`remaining-differences.tsv` has one row per test and language that differs from the majority:

| column | meaning |
|---|---|
| test | the comparable test name |
| language | the SDK whose test differs |
| kind | `weaker`: it asserts less than the majority; `different`: it checks other inputs or another behaviour; `values`: same behaviour with other sample values |
| finding | one sentence saying what is missing or different |

The reviewer was a small model. A row is a lead to read the test against the others, not a verdict; some rows are false
alarms when a value or helper sits outside the visible body.

## What is not in the file

The 2,410 test and language pairs that checked almost nothing (no assertion, only a status, nothing about what was
sent) were rewritten in the pull request that added this file, so they are not listed. Differences that come from a
language feature (`idiom`) are not listed either.

## Counts left

| kind | rows |
|---|---|
| weaker | 2,745 |
| different | 3,367 |
| values | 2,880 |

## Reading the list

Start with the tests that appear for many languages: the same test listed as `weaker` for five languages usually means
the majority checks more than it needs to, or that the test name is broader than any one language's body. A test listed
for a single language is the cheapest to fix: open its body next to the body of the language the finding describes,
decide which of the two is right, and change the one that is wrong. After a fix, run the suite of that language and
`./gradlew test --tests TestNamesParityTest`; the names must stay the same.
