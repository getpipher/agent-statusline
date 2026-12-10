import assert from 'node:assert/strict';
import { execFile } from 'node:child_process';
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { after, before, test } from 'node:test';
import { promisify } from 'node:util';

const exec = promisify(execFile);
const fixture = String.raw`
const assert = require('node:assert/strict');
const fs = require('node:fs');
const readline = require('node:readline');
const { MODE, TRACE, PID } = process.env;
fs.writeFileSync(PID, String(process.pid));
process.stderr.write('test-email@example.test\n');

const reply = (response) => process.stdout.write(JSON.stringify(response) + '\n');
const requests = ['initialize', 'initialized', 'account/read', 'account/rateLimits/read'];
let stage = 0;
const lines = readline.createInterface({ input: process.stdin });
lines.on('line', (line) => {
  const request = JSON.parse(line);
  fs.appendFileSync(TRACE, request.method + '\n');
  assert.equal(request.method, requests[stage++]);
  switch (request.method) {
    case 'initialize':
      assert.equal(request.id, 0);
      assert.equal(request.params.clientInfo.name, 'agent_statusline');
      assert.equal(typeof request.params.clientInfo.version, 'string');
      if (MODE === 'exit') process.exit(0);
      if (MODE === 'timeout') return;
      if (MODE === 'malformed') return process.stdout.write('not JSON\n');
      reply({ method: 'account/updated', params: { email: 'test-email@example.test' } });
      reply({ id: 45, error: { message: 'unrelated' } });
      return reply({ id: 0, result: { userAgent: 'codex-fixture' } });
    case 'initialized':
      assert.equal(request.id, undefined);
      return assert.deepEqual(request.params, {});
    case 'account/read':
      assert.equal(request.id, 1);
      assert.deepEqual(request.params, { refreshToken: false });
      return reply({ id: 1, result: {
        account: MODE === 'api-key' ? { type: 'apiKey' } : MODE === 'signed-out' ? null : {
          type: 'chatgpt', email: 'test-email@example.test', planType: 'plus', workspaceId: 'workspace-secret'
        },
        requiresOpenaiAuth: true
      }});
    case 'account/rateLimits/read': {
      assert.equal(request.id, 2);
      if (MODE === 'rpc-error') return reply({ id: 2, error: { code: -32603, message: 'protocol-secret' } });
      if (MODE === 'shutdown') return process.exit(0);
      const legacy = { primary: { usedPercent: 99, windowDurationMins: 60, resetsAt: 2000001000 } };
      if (MODE === 'other-bucket') legacy.limitId = 'other';
      const result = { rateLimits: legacy };
      if (MODE === 'success') {
        result.rateLimitsByLimitId = { codex: {
          limitId: 'codex', planType: 'pro', limitName: 'drop-me',
          primary: { usedPercent: 25, windowDurationMins: 300, resetsAt: 2000000000, surplus: 'window-secret' },
          secondary: { usedPercent: 0, windowDurationMins: 10080, resetsAt: 2000000200 },
          credits: { hasCredits: true, unlimited: false, balance: '12.5', token: 'balance-secret' },
        }};
        result.rateLimitResetCredits = { availableCount: 0, credits: [{ id: 'reset-secret' }] };
      }
      return reply({ id: 2, result });
    }
  }
});
// Require the helper to terminate the subprocess, not just close its stdin.
process.on('SIGTERM', () => {});
setTimeout(() => process.exit(3), 12000);
`;

let root;
let emptyPath;
let fixturePath;
before(() => {
  root = mkdtempSync(join(tmpdir(), 'asl-codex-'));
  emptyPath = join(root, 'empty');
  fixturePath = join(root, 'bin');
  mkdirSync(emptyPath);
  mkdirSync(fixturePath);
  writeFileSync(join(fixturePath, 'codex'), `#!${process.execPath}\n${fixture}`, { mode: 0o700 });
});
after(() => rmSync(root, { recursive: true, force: true }));

async function run(mode) {
  let source;
  try {
    source = readFileSync(new URL('../lib/quota_codex.luau', import.meta.url), 'utf8');
  } catch (error) {
    if (error.code !== 'ENOENT') throw error;
  }
  // Execute the actual embedded program, with no Codex or credentials on its PATH.
  const helper = source?.match(/\[==\[([\s\S]*?)\]==\]/)?.[1];
  assert.ok(helper, 'Codex app-server helper is missing');
  const trace = join(root, `${mode}.requests`);
  const pidFile = join(root, `${mode}.pid`);
  try {
    const { stdout, stderr } = await exec(process.execPath, ['-e', helper], {
      env: { PATH: mode === 'missing' ? emptyPath : fixturePath, MODE: mode, TRACE: trace, PID: pidFile },
      timeout: 9500,
    });
    assert.equal(stderr, '');
    const methods = mode === 'missing' ? [] : readFileSync(trace, 'utf8').trim().split('\n');
    return { result: JSON.parse(stdout), methods };
  } finally {
    if (mode !== 'missing') {
      let pid;
      try {
        pid = Number(readFileSync(pidFile, 'utf8'));
      } catch (error) {
        if (error.code !== 'ENOENT') throw error;
      }
      if (pid) {
        try {
          assert.throws(() => process.kill(pid, 0), { code: 'ESRCH' });
        } catch (error) {
          process.kill(pid, 'SIGKILL');
          throw error;
        }
      }
    }
  }
}

const handshake = ['initialize', 'initialized', 'account/read'];
const quotaRead = [...handshake, 'account/rateLimits/read'];

test('reads only subscription quota after handshake and strips private response fields', async () => {
  assert.deepEqual(await run('success'), {
    methods: quotaRead,
    result: {
      status: 'ok',
      payload: {
        planType: 'plus',
        resetCredits: 0,
        bucket: {
          planType: 'pro',
          primary: { usedPercent: 25, windowDurationMins: 300, resetsAt: 2000000000 },
          secondary: { usedPercent: 0, windowDurationMins: 10080, resetsAt: 2000000200 },
          credits: { unlimited: false, balance: '12.5' },
        },
      },
    },
  });
});

test('accepts an unnamed legacy quota bucket', async () => {
  assert.deepEqual(await run('legacy'), {
    methods: quotaRead,
    result: { status: 'ok', payload: {
      planType: 'plus',
      bucket: { primary: { usedPercent: 99, windowDurationMins: 60, resetsAt: 2000001000 } },
    } },
  });
});

test('does not treat a named non-Codex legacy bucket as subscription quota', async () => {
  assert.deepEqual(await run('other-bucket'), {
    methods: quotaRead,
    result: { status: 'ok', payload: { planType: 'plus' } },
  });
});

for (const mode of ['api-key', 'signed-out']) {
  test(`${mode} never sends a subscription quota request`, async () => {
    assert.deepEqual(await run(mode), { methods: handshake, result: { status: 'unavailable' } });
  });
}

test('the Codex executable missing from PATH is unavailable', async () => {
  assert.deepEqual(await run('missing'), { methods: [], result: { status: 'unavailable' } });
});

for (const [mode, name, methods] of [
  ['malformed', 'malformed JSON fails without quoting the input', ['initialize']],
  ['exit', 'exit before the handshake returns an error', ['initialize']],
  ['shutdown', 'exit before the quota reply returns an error', quotaRead],
  ['rpc-error', 'a matching RPC error does not expose its raw message', quotaRead],
  ['timeout', 'the helper deadline terminates an unresponsive subprocess', ['initialize']],
]) {
  test(name, async () => {
    assert.deepEqual(await run(mode), { methods, result: { status: 'error' } });
  });
}
