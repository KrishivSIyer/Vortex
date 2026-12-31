import { describe, it, afterEach } from 'node:test';
import assert from 'node:assert/strict';
import { EventEmitter } from 'node:events';
import { PassThrough } from 'node:stream';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import {
  createServer,
  validateIssueList,
  validatePrompt,
  validateRepoPath,
  extractSuggestedIssues,
  extractSuggestedPrompt,
  parseHermesDecision,
} from '../server.mjs';
import fs from 'node:fs';
import os from 'node:os';

const __filename = fileURLToPath(import.meta.url);
const __dirname = path.dirname(__filename);
const REPO_ROOT = path.resolve(__dirname, '..', '..');

function createMockChild() {
  const child = new EventEmitter();
  child.stdout = new PassThrough();
  child.stderr = new PassThrough();
  const stdinChunks = [];
  child.stdin = new PassThrough();
  child.stdin.on('data', (chunk) => {
    stdinChunks.push(chunk.toString('utf8'));
  });
  child.getStdinText = () => stdinChunks.join('');
  child.killed = false;
  child.kill = () => {
    child.killed = true;
    child.stdout.end();
    child.stderr.end();
    child.emit('close', 0);
    return true;
  };
  return child;
}

async function startTestServer(options = {}) {
  const server = createServer({ repoRoot: REPO_ROOT, ...options });
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  const address = server.address();
  const baseUrl = `http://127.0.0.1:${address.port}`;
  return { server, baseUrl };
}

describe('Vortex Mission Control server', () => {
  const activeServers = [];

  afterEach(async () => {
    while (activeServers.length > 0) {
      const srv = activeServers.pop();
      await new Promise((resolve) => srv.close(resolve));
    }
  });

  it('validates issue lists strictly and extracts suggested issues', () => {
    assert.equal(validateIssueList('14,18'), '14,18');
    assert.equal(validateIssueList(' 7 , 42 '), '7,42');
    assert.equal(validateIssueList('14; rm -rf'), null);
    assert.equal(validateIssueList('14 && whoami'), null);
    assert.equal(validateIssueList(''), null);
    assert.equal(validateIssueList(123), null);

    assert.equal(extractSuggestedIssues('Run .\\orch.ps1 run 14,18 --mode gated'), '14,18');
    assert.equal(extractSuggestedIssues('No command here.'), null);

    assert.equal(validatePrompt('Add dark mode toggle'), 'Add dark mode toggle');
    assert.equal(validatePrompt('   '), null);
    assert.equal(validatePrompt('x'.repeat(4001)), null);
    assert.equal(validatePrompt('bad\0prompt'), null);
    assert.equal(validateRepoPath('C:\\proj\\app'), 'C:\\proj\\app');
    assert.equal(validateRepoPath(''), '');
    assert.equal(validateRepoPath('bad\0path'), null);
    assert.equal(
      extractSuggestedPrompt('Try .\\orch.ps1 run --prompt "Build login page" --mode gated'),
      'Build login page'
    );
  });

  it('supports POST /api/run with prompt + repo safely without shell interpolation', async () => {
    const spawnCalls = [];
    const mockChild = createMockChild();
    const { server, baseUrl } = await startTestServer({
      spawnFn: (cmd, args, opts) => {
        spawnCalls.push({ cmd, args, opts });
        return mockChild;
      },
    });
    activeServers.push(server);

    // Reject both issues and prompt
    const bothRes = await fetch(`${baseUrl}/api/run`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ issues: '14', prompt: 'Add feature', mode: 'gated' }),
    });
    assert.equal(bothRes.status, 400);

    // Reject neither
    const neitherRes = await fetch(`${baseUrl}/api/run`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ mode: 'gated' }),
    });
    assert.equal(neitherRes.status, 400);

    // Accept prompt with metacharacters as a single argv token (never shell-interpreted)
    const trickyPrompt = 'Add button; rm -rf / && $(whoami)';
    const targetRepo = 'C:\\temp\\my-local-app';
    const runRes = await fetch(`${baseUrl}/api/run`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ prompt: trickyPrompt, repo: targetRepo, mode: 'gated', mock: true }),
    });
    assert.equal(runRes.status, 202);
    const data = await runRes.json();
    assert.equal(data.prompt, trickyPrompt);
    assert.equal(data.repo, targetRepo);
    assert.equal(data.issues, null);
    assert.equal(spawnCalls.length, 1);
    assert.equal(spawnCalls[0].cmd, 'pwsh');
    assert.equal(spawnCalls[0].opts.shell, undefined);
    assert.deepEqual(spawnCalls[0].args.slice(-7), [
      '--prompt',
      trickyPrompt,
      '--mode',
      'gated',
      '--repo',
      targetRepo,
      '--mock',
    ]);

    mockChild.kill();
    await new Promise((resolve) => setTimeout(resolve, 20));
  });

  it('serves GET / with 200 and HTML content', async () => {
    const { server, baseUrl } = await startTestServer();
    activeServers.push(server);

    const res = await fetch(`${baseUrl}/`);
    assert.equal(res.status, 200);
    assert.match(res.headers.get('content-type') ?? '', /text\/html/i);
    const html = await res.text();
    assert.match(html, /Vortex Mission Control/i);
  });

  it('returns orchestrator.json agents and idle state from GET /api/health', async () => {
    const { server, baseUrl } = await startTestServer();
    activeServers.push(server);

    const res = await fetch(`${baseUrl}/api/health`);
    assert.equal(res.status, 200);
    const data = await res.json();

    assert.equal(data.state, 'idle');
    assert.equal(data.ttsPreset, 'ultron');
    assert.ok(data.agents.ollama_local);
    assert.ok(data.agents.agy_cli);
    assert.ok(data.agents.opencode_cli);
    assert.ok(Array.isArray(data.worktrees));
  });

  it('rejects invalid issue strings on POST /api/run with 400', async () => {
    let spawnCalled = false;
    const { server, baseUrl } = await startTestServer({
      spawnFn: () => {
        spawnCalled = true;
        return createMockChild();
      },
    });
    activeServers.push(server);

    for (const badIssues of ['14; rm -rf', '14 && dir', 'abc', '', '14,18 --mock']) {
      const res = await fetch(`${baseUrl}/api/run`, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ issues: badIssues, mode: 'gated', mock: false }),
      });
      assert.equal(res.status, 400, `Expected 400 for issues=${JSON.stringify(badIssues)}`);
    }
    assert.equal(spawnCalled, false);
  });

  it('returns 409 on approve/reject when idle and spawns mock child for valid issues', async () => {
    const spawnCalls = [];
    const mockChild = createMockChild();
    const { server, baseUrl } = await startTestServer({
      spawnFn: (cmd, args, opts) => {
        spawnCalls.push({ cmd, args, opts });
        return mockChild;
      },
    });
    activeServers.push(server);

    const idleApprove = await fetch(`${baseUrl}/api/approve`, { method: 'POST' });
    assert.equal(idleApprove.status, 409);

    const idleReject = await fetch(`${baseUrl}/api/reject`, { method: 'POST' });
    assert.equal(idleReject.status, 409);

    const runRes = await fetch(`${baseUrl}/api/run`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ issues: '14,18', mode: 'gated', mock: true }),
    });
    assert.equal(runRes.status, 202);
    const runData = await runRes.json();
    assert.equal(runData.issues, '14,18');
    assert.equal(spawnCalls.length, 1);
    assert.equal(spawnCalls[0].cmd, 'pwsh');
    assert.deepEqual(spawnCalls[0].args.slice(-5), ['run', '14,18', '--mode', 'gated', '--mock']);

    // Simulate approval prompt and verify operator approve writes "y\n"
    mockChild.stdout.write('Plan complete. Awaiting approval [y/n]\n');
    await new Promise((resolve) => setTimeout(resolve, 40));

    const approveRes = await fetch(`${baseUrl}/api/approve`, { method: 'POST' });
    assert.equal(approveRes.status, 200);
    assert.equal(mockChild.getStdinText(), 'y\n');

    mockChild.kill();
    await new Promise((resolve) => setTimeout(resolve, 20));
  });

  it('parses preflight lines from Test-StackWiring.ps1 output', async () => {
    const mockChild = createMockChild();
    const { server, baseUrl } = await startTestServer({
      spawnFn: () => {
        queueMicrotask(() => {
          mockChild.stdout.write(
            [
              '=== Vortex Stack Wiring Preflight ===',
              '[OK] Config loaded: orchestrator.json',
              '[MISSING] herdr not found on PATH',
              '[OK] git -> C:\\Program Files\\Git\\cmd\\git.exe',
              '',
            ].join('\n')
          );
          mockChild.stdout.end();
          mockChild.stderr.end();
          mockChild.emit('close', 0);
        });
        return mockChild;
      },
    });
    activeServers.push(server);

    const res = await fetch(`${baseUrl}/api/preflight`);
    assert.equal(res.status, 200);
    const data = await res.json();
    assert.equal(data.ok, true);
    assert.equal(data.checks.length, 3);
    assert.equal(data.checks[0].status, 'ok');
    assert.equal(data.checks[1].status, 'missing');
  });

  it('proxies POST /api/chat and returns suggestedIssues when present', async () => {
    const { server, baseUrl } = await startTestServer({
      fetchFn: async () => ({
        ok: true,
        status: 200,
        json: async () => ({
          choices: [
            {
              message: {
                content: 'Dispatch these now: .\\orch.ps1 run 14,18 --mode gated',
              },
            },
          ],
        }),
      }),
    });
    activeServers.push(server);

    const res = await fetch(`${baseUrl}/api/chat`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ messages: [{ role: 'user', content: 'Run 14 and 18' }] }),
    });
    assert.equal(res.status, 200);
    const data = await res.json();
    assert.equal(data.suggestedIssues, '14,18');
    assert.equal(data.suggestedPrompt, null);
    assert.match(data.reply, /orch\.ps1 run 14,18/);
  });

  it('returns suggestedPrompt from POST /api/chat for local prompt recommendations', async () => {
    const { server, baseUrl } = await startTestServer({
      fetchFn: async () => ({
        ok: true,
        status: 200,
        json: async () => ({
          choices: [
            {
              message: {
                content: 'Run locally: .\\orch.ps1 run --prompt "Create hello world CLI" --mode gated',
              },
            },
          ],
        }),
      }),
    });
    activeServers.push(server);

    const res = await fetch(`${baseUrl}/api/chat`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ messages: [{ role: 'user', content: 'Create a hello world CLI' }] }),
    });
    assert.equal(res.status, 200);
    const data = await res.json();
    assert.equal(data.suggestedIssues, null);
    assert.equal(data.suggestedPrompt, 'Create hello world CLI');
  });

  it('parses Hermes JSON classification and executes repo_setup natively', async () => {
    const codingDecision = parseHermesDecision(
      JSON.stringify({
        intent: 'coding',
        reply: 'Escalating to Vortex.',
        repoPath: 'C:\\temp\\demo',
        prompt: 'Build a navbar',
        issues: '',
      })
    );
    assert.equal(codingDecision.intent, 'coding');
    assert.equal(codingDecision.suggestedPrompt, 'Build a navbar');
    assert.equal(codingDecision.repoPath, 'C:\\temp\\demo');

    const tmpRepo = path.join(os.tmpdir(), `hermes-repo-${Date.now()}`);
    try {
      const { server, baseUrl } = await startTestServer({
        fetchFn: async () => ({
          ok: true,
          status: 200,
          json: async () => ({
            choices: [
              {
                message: {
                  content: JSON.stringify({
                    intent: 'repo_setup',
                    reply: 'Creating your git repository now.',
                    repoPath: tmpRepo,
                    prompt: '',
                    issues: '',
                  }),
                },
              },
            ],
          }),
        }),
      });
      activeServers.push(server);

      const res = await fetch(`${baseUrl}/api/chat`, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ messages: [{ role: 'user', content: `Create repo at ${tmpRepo}` }] }),
      });
      assert.equal(res.status, 200);
      const data = await res.json();
      assert.equal(data.intent, 'repo_setup');
      assert.equal(data.autoEscalate, false);
      assert.equal(data.actionResult.ok, true);
      assert.equal(fs.existsSync(path.join(tmpRepo, '.git')), true);
    } finally {
      fs.rmSync(tmpRepo, { recursive: true, force: true });
    }
  });

  it('supports GET and POST /api/settings for token budget and agent model/effort', async () => {
    const tmpRoot = path.join(os.tmpdir(), `vortex-settings-${Date.now()}`);
    fs.mkdirSync(tmpRoot, { recursive: true });
    fs.copyFileSync(path.join(REPO_ROOT, 'orchestrator.json'), path.join(tmpRoot, 'orchestrator.json'));
    try {
      const { server, baseUrl } = await startTestServer({ repoRoot: tmpRoot });
      activeServers.push(server);

      const getRes = await fetch(`${baseUrl}/api/settings`);
      assert.equal(getRes.status, 200);
      const initial = await getRes.json();
      assert.ok(initial.tokenSlasher.max_spec_tokens >= 1000);
      assert.equal(typeof initial.lastTokenMetrics.tokensRemaining, 'number');

      const badRes = await fetch(`${baseUrl}/api/settings`, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ max_spec_tokens: 100 }),
      });
      assert.equal(badRes.status, 400);

      const postRes = await fetch(`${baseUrl}/api/settings`, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({
          max_spec_tokens: 16000,
          agents: {
            agy_cli: { model: 'gemini-2.5-pro', effort: 'high' },
            opencode_cli: { model: 'openrouter/auto', effort: 'medium' },
          },
        }),
      });
      assert.equal(postRes.status, 200);
      const updated = await postRes.json();
      assert.equal(updated.tokenSlasher.max_spec_tokens, 16000);
      assert.equal(updated.agents.agy_cli.model, 'gemini-2.5-pro');
      assert.equal(updated.agents.agy_cli.effort, 'high');
      assert.equal(updated.agents.opencode_cli.model, 'openrouter/auto');
      assert.equal(updated.agents.opencode_cli.effort, 'medium');
    } finally {
      fs.rmSync(tmpRoot, { recursive: true, force: true });
    }
  });
});
