import { expect, test } from '@playwright/test';
import { execFile } from 'node:child_process';
import { existsSync, mkdtempSync, readFileSync, writeFileSync } from 'node:fs';
import { createServer } from 'node:http';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { promisify } from 'node:util';

const BIN = fileURLToPath(new URL('../../build/wasm/package/bin.js', import.meta.url));
const SPEC = `openapi: 3.0.3
info: { title: Small, version: 1.0.0 }
paths:
  /things:
    get:
      operationId: listThings
      responses:
        '204': { description: none }
`;

const run = (cwd, ...args) => promisify(execFile)(process.execPath, [BIN, ...args], { cwd });

test('the command generates from a file and a URL and exits with the status Java gives', async () => {
  const folder = mkdtempSync(join(tmpdir(), 'kaminoid-cli-'));
  writeFileSync(join(folder, 'spec.yaml'), SPEC);
  writeFileSync(join(folder, 'config.yaml'), 'packageName: small\n');

  await run(folder, 'generate', '-i', 'spec.yaml', '-g', 'python', '-o', 'out', '-c', 'config.yaml');
  expect(existsSync(join(folder, 'out/small/__init__.py'))).toBe(true);

  writeFileSync(join(folder, 'out/README.md'), 'mine');
  writeFileSync(join(folder, 'out/.openapi-generator-ignore'), 'README.md\n');
  await run(folder, 'generate', '-i', 'spec.yaml', '-g', 'python', '-o', 'out');
  expect(readFileSync(join(folder, 'out/README.md'), 'utf8')).toBe('mine');

  const server = createServer((request, response) => response.writeHead(request.url === '/spec' ? 200 : 404).end(SPEC));
  await new Promise((listening) => server.listen(0, '127.0.0.1', listening));
  const url = `http://127.0.0.1:${server.address().port}`;
  try {
    await run(folder, 'generate', `--input-spec=${url}/spec`, '-g', 'go', '-o', 'remote');
    expect(existsSync(join(folder, 'remote/README.md'))).toBe(true);
    await expect(run(folder, 'generate', '-i', `${url}/missing`, '-g', 'go')).rejects.toMatchObject({
      code: 2,
      stderr: expect.stringContaining('404'),
    });
  } finally {
    server.close();
  }
  await expect(run(folder, 'generate', '-i', 'spec.yaml', '-g', 'cobol')).rejects.toMatchObject({ code: 2 });
});
