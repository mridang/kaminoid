#!/usr/bin/env node
// The kaminoid command. Java reads the arguments and decides everything; this moves text between it and Node.
import { existsSync, mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import process from 'node:process';
import { loadGenerator } from './index.js';

// A reader that stops early, such as head, is not a failure.
process.stdout.on('error', (error) => { if (error.code !== 'EPIPE') throw error; });
const args = process.argv.slice(2);
const { command } = await loadGenerator();
const url = command.remoteSpec(args);
const fetched = url && (await fetch(url).then(
  async (response) => response.ok ? { text: await response.text() } : { error: `${response.status} ${response.statusText}` },
  (error) => ({ error: error.cause?.message ?? error.message }),
));
process.exitCode = command.run(args, {
  readFile(path) {
    if (path !== url) return readFileSync(path, 'utf8');
    if (fetched.error) throw new Error(fetched.error);
    return fetched.text;
  },
  exists: existsSync,
  writeFile(path, text) {
    mkdirSync(path.slice(0, path.lastIndexOf('/')), { recursive: true });
    writeFileSync(path, text);
  },
  stdout: (line) => process.stdout.write(`${line}\n`),
  stderr: (line) => process.stderr.write(`${line}\n`),
});
