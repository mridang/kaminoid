# @mridang/kaminoid

[kaminoid](https://github.com/mridang/kaminoid) as WebAssembly. It generates client SDKs from an OpenAPI document in twelve languages, on the command line or in the browser, with no server and no Java.

## Command line

```shell
npx @mridang/kaminoid generate -i openapi.yaml -g python,go -o clients -p packageName=petstore
npx @mridang/kaminoid help
```

It needs Node.js 22 or later. `-i` takes a file or an `http` or `https` URL, `-g` one language or several separated by commas (`list` names them), and `-o` the folder; with several languages each one is written to a folder of its own name in it. `-c` takes a YAML or JSON file of client options. Files that `.openapi-generator-ignore` in the output folder matches are not written. The exit status is 0 on success, 1 when a language failed and 2 for arguments that cannot be run.

## Library

```js
import { loadGenerator } from '@mridang/kaminoid';

const generator = await loadGenerator();
const files = await generator.generate(openApiText, 'python', { packageName: 'petstore' });
console.log(files['README.md']);
generator.close();
```

`generate` gives the text of each file by its path. The languages are in `generator.languages`. In a browser the generator runs in a Web Worker; in Node.js 22 or later it runs in the calling thread. A bundler does not copy the module, so serve the files of this package yourself and pass their address as `loadGenerator({ baseUrl: '/kaminoid/' })`.

The code is not formatted or linted, because no formatter runs in a browser. Everything else is the same as the output of the command line. The limits, the size and the speed are in the [documentation](https://github.com/mridang/kaminoid/blob/master/docs/playground.md), and the licences are in `NOTICE.md`.
