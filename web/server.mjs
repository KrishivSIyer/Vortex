import http from 'node:http';
import fs from 'node:fs';
import path from 'node:path';
import { spawn, spawnSync } from 'node:child_process';
import { fileURLToPath, pathToFileURL } from 'node:url';

const __filename = fileURLToPath(import.meta.url);
const __dirname = path.dirname(__filename);
const DEFAULT_REPO_ROOT = path.resolve(__dirname, '..');
const DEFAULT_HOST = '127.0.0.1';
const DEFAULT_PORT = Number(process.env.VORTEX_WEB_PORT || 8080);
const DEFAULT_OLLAMA_ENDPOINT = 'http://127.0.0.1:11434/v1/chat/completions';
const DEFAULT_OLLAMA_MODEL = 'qwen3.5-4b-64k';
const MAX_BODY_BYTES = 64 * 1024;
const MAX_PROMPT_LENGTH = 4000;
const MAX_REPO_LENGTH = 500;
const VALID_MODES = new Set(['gated', 'auto', 'guided']);
const VALID_ISSUE_PATTERN = /^\d+(?:\s*,\s*\d+)*$/;
const SUGGESTED_RUN_PATTERN = /orch\.ps1\s+run\s+(\d+(?:\s*,\s*\d+)*)/i;
const SUGGESTED_PROMPT_PATTERN = /orch\.ps1\s+run\s+--prompt\s+(?:"([^"]+)"|'([^']+)')/i;
const APPROVAL_PROMPT_PATTERN = /(awaiting approval|approve\?|proceed\?|\[y\/n\]|\(y\/n\)|enter y\/n|type y to approve)/i;

const STATIC_FILES = new Map([
  ['/', { file: 'index.html', contentType: 'text/html; charset=utf-8' }],
  ['/index.html', { file: 'index.html', contentType: 'text/html; charset=utf-8' }],
  ['/style.css', { file: 'style.css', contentType: 'text/css; charset=utf-8' }],
  ['/app.js', { file: 'app.js', contentType: 'application/javascript; charset=utf-8' }],
]);

const VORTEX_SYSTEM_PROMPT = [
  'You are Hermes, the single-input task classifier and delegator for Vortex (jarvis-ops).',
  'For EVERY user message, respond with ONLY a single JSON object (no markdown commentary outside it) using these fields:',
  '{"intent":"chat|repo_setup|coding","reply":"concise response to user","repoPath":"","prompt":"","issues":""}',
  'Rules:',
  '- intent="repo_setup": creating a folder, initializing a git repo, or scaffolding an empty project directory. Put the target path in "repoPath". Hermes handles this natively without Vortex.',
  '- intent="coding": building, editing, fixing, or implementing code/HTML/CSS/JS/scripts. Put a concise task prompt in "prompt" (or comma-separated GitHub issue IDs in "issues" ONLY if the user explicitly gave issue numbers), and optional target folder in "repoPath". Vortex will escalate to agy (spec/plan/critic) and opencode (builder).',
  '- intent="chat": general questions, explanations, research notes, or greetings. Answer directly in "reply".',
].join(' ');

export function parseHermesDecision(rawText, userMessage = '') {
  if (typeof rawText !== 'string') {
    return {
      intent: 'chat',
      reply: '',
      repoPath: '',
      suggestedIssues: null,
      suggestedPrompt: null,
    };
  }

  const trimmed = rawText.trim();
  const fencedMatch = trimmed.match(/```(?:json)?\s*([\s\S]*?)```/i);
  const candidate = fencedMatch ? fencedMatch[1].trim() : trimmed;

  if (candidate.startsWith('{') && candidate.endsWith('}')) {
    try {
      const parsed = JSON.parse(candidate);
      const rawIntent = typeof parsed?.intent === 'string' ? parsed.intent.trim().toLowerCase() : 'chat';
      const intent = rawIntent === 'coding' || rawIntent === 'repo_setup' ? rawIntent : 'chat';
      const reply = typeof parsed?.reply === 'string' ? parsed.reply.trim() : '';
      const repoPath = validateRepoPath(parsed?.repoPath) ?? '';
      const suggestedIssues = validateIssueList(parsed?.issues);
      const suggestedPrompt = validatePrompt(parsed?.prompt);

      return {
        intent,
        reply: reply || (intent === 'coding' ? 'Escalating coding task to Vortex.' : intent === 'repo_setup' ? 'Setting up repository.' : ''),
        repoPath,
        suggestedIssues,
        suggestedPrompt,
      };
    } catch {
      // fall through to plain-text parsing
    }
  }

  const suggestedIssues = extractSuggestedIssues(trimmed);
  const suggestedPrompt = extractSuggestedPrompt(trimmed);
  if (suggestedIssues || suggestedPrompt) {
    return {
      intent: 'coding',
      reply: trimmed,
      repoPath: '',
      suggestedIssues,
      suggestedPrompt,
    };
  }

  // Deterministic fallback when a small local model replies in plain text
  // instead of JSON for a clear coding request (optionally with a Windows path).
  const userText = typeof userMessage === 'string' ? userMessage.trim() : '';
  const hasCodingVerb = /\b(add|build|create|implement|update|modify|fix|refactor|customize|extend|write|develop)\b/i.test(userText);
  if (userText && hasCodingVerb) {
    const pathMatch = userText.match(/["']?([A-Za-z]:\\[^"'\r\n,;]+)["']?/);
    const extractedRepo = pathMatch ? (validateRepoPath(pathMatch[1]) ?? '') : '';
    const cleanedPrompt = validatePrompt(
      pathMatch ? userText.replace(pathMatch[0], '').replace(/^[\s,;:-]+/, '').trim() : userText
    );
    if (cleanedPrompt && (extractedRepo || /\b(app|page|feature|tracker|timer|button|form|api|script|file|code|bug|html|css|js|dashboard)\b/i.test(userText))) {
      return {
        intent: 'coding',
        reply: trimmed || 'Escalating coding task to Vortex.',
        repoPath: extractedRepo,
        suggestedIssues: null,
        suggestedPrompt: cleanedPrompt,
      };
    }
  }

  return {
    intent: 'chat',
    reply: trimmed,
    repoPath: '',
    suggestedIssues: null,
    suggestedPrompt: null,
  };
}

function initializeLocalRepo(repoPath) {
  const validPath = validateRepoPath(repoPath);
  if (!validPath) {
    return { ok: false, error: 'Invalid repository path.' };
  }
  const resolved = path.resolve(validPath);
  let initialized = false;
  let createdCommit = false;

  try {
    fs.mkdirSync(resolved, { recursive: true });
    const gitDir = path.join(resolved, '.git');
    if (!fs.existsSync(gitDir)) {
      const initRes = spawnSync('git', ['init'], { cwd: resolved, encoding: 'utf8' });
      if (initRes.status !== 0) {
        return { ok: false, repoPath: resolved, error: (initRes.stderr || 'git init failed').trim() };
      }
      initialized = true;
    }

    const headRes = spawnSync('git', ['rev-parse', '--verify', 'HEAD'], { cwd: resolved, encoding: 'utf8' });
    if (headRes.status !== 0) {
      const nameRes = spawnSync('git', ['config', 'user.name'], { cwd: resolved, encoding: 'utf8' });
      if (nameRes.status !== 0 || !String(nameRes.stdout || '').trim()) {
        spawnSync('git', ['config', 'user.name', 'Hermes Orchestrator'], { cwd: resolved, encoding: 'utf8' });
      }
      const emailRes = spawnSync('git', ['config', 'user.email'], { cwd: resolved, encoding: 'utf8' });
      if (emailRes.status !== 0 || !String(emailRes.stdout || '').trim()) {
        spawnSync('git', ['config', 'user.email', 'hermes@local'], { cwd: resolved, encoding: 'utf8' });
      }
      const commitRes = spawnSync('git', ['commit', '--allow-empty', '-m', 'chore: initial commit'], {
        cwd: resolved,
        encoding: 'utf8',
      });
      if (commitRes.status === 0) {
        createdCommit = true;
      }
    }

    return { ok: true, repoPath: resolved, initialized, createdCommit };
  } catch (err) {
    return { ok: false, repoPath: resolved, error: err?.message ?? 'Failed to initialize repository.' };
  }
}

export function validateIssueList(raw) {
  if (typeof raw !== 'string') {
    return null;
  }
  const trimmed = raw.trim();
  if (!trimmed || !VALID_ISSUE_PATTERN.test(trimmed)) {
    return null;
  }
  return trimmed
    .split(',')
    .map((part) => part.trim())
    .join(',');
}

export function validatePrompt(raw) {
  if (typeof raw !== 'string') {
    return null;
  }
  if (raw.includes('\0')) {
    return null;
  }
  const trimmed = raw.trim();
  if (!trimmed || trimmed.length > MAX_PROMPT_LENGTH) {
    return null;
  }
  return trimmed;
}

export function validateRepoPath(raw) {
  if (raw === undefined || raw === null) {
    return '';
  }
  if (typeof raw !== 'string' || raw.includes('\0')) {
    return null;
  }
  const trimmed = raw.trim();
  if (trimmed.length > MAX_REPO_LENGTH) {
    return null;
  }
  return trimmed;
}

export function extractSuggestedIssues(text) {
  if (typeof text !== 'string') {
    return null;
  }
  const match = text.match(SUGGESTED_RUN_PATTERN);
  if (!match) {
    return null;
  }
  return validateIssueList(match[1]);
}

export function extractSuggestedPrompt(text) {
  if (typeof text !== 'string') {
    return null;
  }
  const match = text.match(SUGGESTED_PROMPT_PATTERN);
  if (!match) {
    return null;
  }
  return validatePrompt(match[1] ?? match[2] ?? '');
}

function detectStage(line) {
  const lower = line.toLowerCase();
  if (APPROVAL_PROMPT_PATTERN.test(line)) {
    return 'approval';
  }
  if (/\btriage\b/.test(lower)) return 'triage';
  if (/\bspec\b/.test(lower)) return 'spec';
  if (/\bplan(ner|ning)?\b/.test(lower)) return 'plan';
  if (/\bbuilder\b|\bbuild phase\b|\bimplementing\b/.test(lower)) return 'builder';
  if (/\bverify\b|\bverification\b|\bpester\b|\bscriptanalyzer\b/.test(lower)) return 'verify';
  if (/\bcritic\b|\breview\b/.test(lower)) return 'critic';
  if (/\bpr created\b|\bpull request\b|\bfinished\b|\bcomplete(d)?\b/.test(lower)) return 'done';
  if (/\berror\b|\bfailed\b|\bexception\b/.test(lower)) return 'error';
  return null;
}

function parsePreflightOutput(rawOutput) {
  const lines = rawOutput.split(/\r?\n/);
  const checks = [];

  for (const rawLine of lines) {
    const line = rawLine.trim();
    if (!line) continue;

    const match = line.match(/^\[(OK|MISSING|FAIL|SKIP|INFO)\]\s*(.+)$/i);
    if (!match) continue;

    const status = match[1].toLowerCase();
    const message = match[2].trim();
    const arrowIndex = message.indexOf('->');
    const colonIndex = message.indexOf(':');
    let label = message;
    let detail = '';

    if (arrowIndex !== -1) {
      label = message.slice(0, arrowIndex).trim();
      detail = message.slice(arrowIndex + 2).trim();
    } else if (colonIndex !== -1) {
      label = message.slice(0, colonIndex).trim();
      detail = message.slice(colonIndex + 1).trim();
    }

    checks.push({ status, label, detail, raw: line });
  }

  return checks;
}

function readOrchestratorConfig(repoRoot) {
  const configPath = path.join(repoRoot, 'orchestrator.json');
  const raw = fs.readFileSync(configPath, 'utf8');
  return JSON.parse(raw);
}

function listWorktrees(repoRoot, config) {
  const candidateDirs = [path.join(repoRoot, '.worktrees')];
  const configuredRoot = config?.general?.worktree_root;
  if (typeof configuredRoot === 'string' && configuredRoot.trim()) {
    const resolved = path.resolve(repoRoot, configuredRoot);
    if (!candidateDirs.includes(resolved)) {
      candidateDirs.push(resolved);
    }
  }

  for (const dir of candidateDirs) {
    if (!fs.existsSync(dir)) continue;
    try {
      const entries = fs.readdirSync(dir, { withFileTypes: true });
      return entries
        .filter((entry) => entry.isDirectory())
        .map((entry) => entry.name)
        .sort();
    } catch {
      return [];
    }
  }

  return [];
}

function writeOrchestratorConfig(repoRoot, config) {
  const configPath = path.join(repoRoot, 'orchestrator.json');
  const tmpPath = `${configPath}.tmp`;
  fs.writeFileSync(tmpPath, JSON.stringify(config, null, 2) + '\n', 'utf8');
  fs.renameSync(tmpPath, configPath);
}

function getLatestTokenMetrics(repoRoot, maxSpecTokens) {
  const runsDir = path.join(repoRoot, '.runs');
  if (!fs.existsSync(runsDir)) {
    return { rawTokens: 0, slashedTokens: 0, percentSaved: 0, tokensRemaining: maxSpecTokens, taskId: null };
  }
  try {
    const entries = fs
      .readdirSync(runsDir, { withFileTypes: true })
      .filter((entry) => entry.isDirectory() && entry.name.startsWith('task-'))
      .map((entry) => {
        const statePath = path.join(runsDir, entry.name, 'state.json');
        const mtime = fs.existsSync(statePath) ? fs.statSync(statePath).mtimeMs : 0;
        return { name: entry.name, statePath, mtime };
      })
      .filter((item) => item.mtime > 0)
      .sort((a, b) => b.mtime - a.mtime);

    if (entries.length === 0) {
      return { rawTokens: 0, slashedTokens: 0, percentSaved: 0, tokensRemaining: maxSpecTokens, taskId: null };
    }
    const latest = JSON.parse(fs.readFileSync(entries[0].statePath, 'utf8'));
    const rawTokens = Number(latest?.token_metrics?.raw_tokens ?? 0);
    const slashedTokens = Number(latest?.token_metrics?.slashed_tokens ?? 0);
    const percentSaved = Number(latest?.token_metrics?.percent_saved ?? 0);
    const tokensRemaining = Math.max(0, maxSpecTokens - slashedTokens);
    return {
      rawTokens,
      slashedTokens,
      percentSaved,
      tokensRemaining,
      taskId: latest?.task_id ?? entries[0].name.replace(/^task-/, ''),
    };
  } catch {
    return { rawTokens: 0, slashedTokens: 0, percentSaved: 0, tokensRemaining: maxSpecTokens, taskId: null };
  }
}

function buildSettingsPayload(repoRoot) {
  const config = readOrchestratorConfig(repoRoot);
  const slasher = config?.token_slasher ?? {};
  const maxSpecTokens = Number(slasher.max_spec_tokens ?? 8000);
  const maxPlanTokens = Number(slasher.max_plan_tokens ?? 12000);
  const maxBuildTokens = Number(slasher.max_build_tokens ?? 16000);
  const maxLogLines = Number(slasher.max_log_lines ?? 40);
  const agy = config?.agents?.profiles?.agy_cli ?? {};
  const opencode = config?.agents?.profiles?.opencode_cli ?? {};

  return {
    tokenSlasher: {
      max_spec_tokens: maxSpecTokens,
      max_plan_tokens: maxPlanTokens,
      max_build_tokens: maxBuildTokens,
      max_log_lines: maxLogLines,
    },
    agents: {
      agy_cli: {
        model: typeof agy.model === 'string' ? agy.model : '',
        effort: typeof agy.effort === 'string' ? agy.effort : '',
      },
      opencode_cli: {
        model: typeof opencode.model === 'string' ? opencode.model : '',
        effort: typeof opencode.effort === 'string' ? opencode.effort : '',
      },
    },
    lastTokenMetrics: getLatestTokenMetrics(repoRoot, maxSpecTokens),
  };
}

function buildHealthPayload(repoRoot, state) {
  const config = readOrchestratorConfig(repoRoot);
  const profiles = config?.agents?.profiles ?? {};
  const roles = config?.agents?.roles ?? {};
  const slasher = config?.token_slasher ?? {};
  const maxSpecTokens = Number(slasher.max_spec_tokens ?? 8000);

  const roleMap = {};
  for (const [role, assigned] of Object.entries(roles)) {
    if (!Array.isArray(assigned)) continue;
    for (const profileName of assigned) {
      if (!roleMap[profileName]) roleMap[profileName] = [];
      roleMap[profileName].push(role);
    }
  }

  const agents = {};
  for (const name of ['ollama_local', 'agy_cli', 'opencode_cli']) {
    if (profiles[name]) {
      agents[name] = {
        ...profiles[name],
        roles: roleMap[name] ?? [],
      };
    }
  }

  for (const [name, profile] of Object.entries(profiles)) {
    if (!agents[name]) {
      agents[name] = {
        ...profile,
        roles: roleMap[name] ?? [],
      };
    }
  }

  return {
    status: 'ok',
    state: state.runState,
    activeStage: state.activeStage,
    activeIssues: state.activeIssues,
    activeMode: state.activeMode,
    defaultMode: config?.general?.default_mode ?? 'gated',
    ttsPreset: config?.tts?.voice_preset ?? 'ultron',
    ollamaModel: profiles?.ollama_local?.model ?? DEFAULT_OLLAMA_MODEL,
    tokenSlasher: {
      max_spec_tokens: maxSpecTokens,
      max_plan_tokens: Number(slasher.max_plan_tokens ?? 12000),
      max_build_tokens: Number(slasher.max_build_tokens ?? 16000),
      max_log_lines: Number(slasher.max_log_lines ?? 40),
    },
    lastTokenMetrics: getLatestTokenMetrics(repoRoot, maxSpecTokens),
    agents,
    roles,
    worktrees: listWorktrees(repoRoot, config),
  };
}

function sendJson(res, statusCode, payload) {
  const body = JSON.stringify(payload);
  res.writeHead(statusCode, {
    'Content-Type': 'application/json; charset=utf-8',
    'Cache-Control': 'no-store',
  });
  res.end(body);
}

function readJsonBody(req) {
  return new Promise((resolve, reject) => {
    let bytes = 0;
    const chunks = [];

    req.on('data', (chunk) => {
      bytes += chunk.length;
      if (bytes > MAX_BODY_BYTES) {
        reject(new Error('PAYLOAD_TOO_LARGE'));
        req.destroy();
        return;
      }
      chunks.push(chunk);
    });

    req.on('end', () => {
      if (chunks.length === 0) {
        resolve({});
        return;
      }
      try {
        resolve(JSON.parse(Buffer.concat(chunks).toString('utf8')));
      } catch {
        reject(new Error('INVALID_JSON'));
      }
    });

    req.on('error', reject);
  });
}

function writeSseEvent(res, eventName, data) {
  res.write(`event: ${eventName}\ndata: ${JSON.stringify(data)}\n\n`);
}

export function createServer(options = {}) {
  const repoRoot = path.resolve(options.repoRoot ?? DEFAULT_REPO_ROOT);
  const publicDir = path.join(repoRoot, 'web', 'public');
  const spawnFn = options.spawnFn ?? spawn;
  const fetchFn = options.fetchFn ?? globalThis.fetch;

  const state = {
    runState: 'idle',
    activeStage: null,
    activeIssues: null,
    activeMode: null,
    activeChild: null,
    activeTaskId: null,
    activeRepoPath: null,
    lastStatus: null,
    lastTokensSavedPct: null,
    capturingPlan: false,
    planLines: [],
    clients: new Set(),
  };

  function broadcast(eventName, payload) {
    for (const clientRes of state.clients) {
      try {
        writeSseEvent(clientRes, eventName, payload);
      } catch {
        state.clients.delete(clientRes);
      }
    }
  }

  function broadcastStatus(extra = {}) {
    broadcast('status', {
      state: state.runState,
      activeStage: state.activeStage,
      activeIssues: state.activeIssues,
      activeMode: state.activeMode,
      ...extra,
    });
  }

  function attachLineProcessor(stream, streamName) {
    if (!stream) return;
    let buffer = '';

    const handleLine = (rawLine) => {
      const line = rawLine.replace(/\r$/, '');
      if (!line) return;
      const timestamp = new Date().toISOString();
      broadcast('log', { stream: streamName, line, timestamp });

      if (/^=== PLAN READY FOR TASK /i.test(line)) {
        state.capturingPlan = true;
        state.planLines = [];
      } else if (state.capturingPlan) {
        if (APPROVAL_PROMPT_PATTERN.test(line)) {
          state.capturingPlan = false;
          broadcast('plan', {
            taskId: state.activeTaskId,
            text: state.planLines.join('\n'),
            timestamp,
          });
        } else {
          state.planLines.push(line);
        }
      }

      const detected = detectStage(line);
      if (detected) {
        state.activeStage = detected;
        broadcast('stage', { stage: detected, line, timestamp });
        if (detected === 'approval' && state.runState === 'running') {
          state.runState = 'awaiting_approval';
          broadcastStatus();
        }
      }

      const agentLineMatch = line.match(/^\[AGENT:([^:\]]+)(?::err)?\]\s*(.+)$/);
      if (agentLineMatch) {
        broadcast('agent_activity', {
          agent: agentLineMatch[1],
          text: agentLineMatch[2].slice(0, 140),
          timestamp,
        });
      }

      const taskMatch = line.match(/\[(local-\d{8}-\d{6})\]/);
      if (taskMatch) {
        state.activeTaskId = taskMatch[1];
      }
      const summaryMatch = line.match(/\b(DONE|FAILED|REJECTED)\b.*\b(\d+\.\d{2})\s+\1\b/);
      if (summaryMatch) {
        state.lastStatus = summaryMatch[1];
        state.lastTokensSavedPct = summaryMatch[2];
      } else if (/rejected by operator/i.test(line)) {
        state.lastStatus = 'REJECTED';
      }
    };

    stream.on('data', (chunk) => {
      buffer += chunk.toString('utf8');
      const lines = buffer.split('\n');
      buffer = lines.pop() ?? '';
      for (const line of lines) {
        handleLine(line);
      }
    });

    stream.on('end', () => {
      if (buffer.trim()) {
        handleLine(buffer);
      }
      buffer = '';
    });
  }

  const keepAliveTimer = setInterval(() => {
    for (const clientRes of state.clients) {
      try {
        clientRes.write(': keepalive\n\n');
      } catch {
        state.clients.delete(clientRes);
      }
    }
  }, 15000);
  keepAliveTimer.unref();

  const server = http.createServer(async (req, res) => {
    const reqUrl = new URL(req.url ?? '/', 'http://127.0.0.1');
    const pathname = reqUrl.pathname;
    const method = (req.method ?? 'GET').toUpperCase();

    try {
      if (method === 'GET' && STATIC_FILES.has(pathname)) {
        const asset = STATIC_FILES.get(pathname);
        const filePath = path.join(publicDir, asset.file);
        if (!filePath.startsWith(publicDir) || !fs.existsSync(filePath)) {
          sendJson(res, 404, { error: 'Asset not found.' });
          return;
        }
        const content = fs.readFileSync(filePath);
        res.writeHead(200, {
          'Content-Type': asset.contentType,
          'Cache-Control': 'no-cache',
        });
        res.end(content);
        return;
      }

      if (method === 'GET' && pathname === '/api/health') {
        const payload = buildHealthPayload(repoRoot, state);
        sendJson(res, 200, payload);
        return;
      }

      if (method === 'GET' && pathname === '/api/settings') {
        sendJson(res, 200, buildSettingsPayload(repoRoot));
        return;
      }

      if (method === 'POST' && pathname === '/api/settings') {
        const body = await readJsonBody(req);
        const config = readOrchestratorConfig(repoRoot);
        const VALID_EFFORTS = new Set(['', 'low', 'medium', 'high']);

        if (body?.max_spec_tokens !== undefined) {
          const val = Number(body.max_spec_tokens);
          if (!Number.isInteger(val) || val < 1000 || val > 32000) {
            sendJson(res, 400, { error: 'max_spec_tokens must be an integer between 1000 and 32000.' });
            return;
          }
          config.token_slasher = config.token_slasher ?? {};
          config.token_slasher.max_spec_tokens = val;
        }

        if (body?.max_plan_tokens !== undefined) {
          const val = Number(body.max_plan_tokens);
          if (!Number.isInteger(val) || val < 1000 || val > 32000) {
            sendJson(res, 400, { error: 'max_plan_tokens must be an integer between 1000 and 32000.' });
            return;
          }
          config.token_slasher = config.token_slasher ?? {};
          config.token_slasher.max_plan_tokens = val;
        }

        if (body?.max_build_tokens !== undefined) {
          const val = Number(body.max_build_tokens);
          if (!Number.isInteger(val) || val < 2000 || val > 64000) {
            sendJson(res, 400, { error: 'max_build_tokens must be an integer between 2000 and 64000.' });
            return;
          }
          config.token_slasher = config.token_slasher ?? {};
          config.token_slasher.max_build_tokens = val;
        }

        if (body?.agents && typeof body.agents === 'object') {
          for (const agentKey of ['agy_cli', 'opencode_cli']) {
            const incoming = body.agents[agentKey];
            if (!incoming || typeof incoming !== 'object') continue;
            const profile = config?.agents?.profiles?.[agentKey];
            if (!profile) continue;

            if (incoming.model !== undefined) {
              if (typeof incoming.model !== 'string' || incoming.model.includes('\0') || incoming.model.length > 120) {
                sendJson(res, 400, { error: `Invalid model for ${agentKey}.` });
                return;
              }
              const trimmedModel = incoming.model.trim();
              if (trimmedModel) {
                profile.model = trimmedModel;
              } else {
                delete profile.model;
              }
            }

            if (incoming.effort !== undefined) {
              if (typeof incoming.effort !== 'string' || !VALID_EFFORTS.has(incoming.effort.trim().toLowerCase())) {
                sendJson(res, 400, { error: `Invalid effort for ${agentKey}. Expected low, medium, high, or empty.` });
                return;
              }
              const normalizedEffort = incoming.effort.trim().toLowerCase();
              if (normalizedEffort) {
                profile.effort = normalizedEffort;
              } else {
                delete profile.effort;
              }
            }
          }
        }

        writeOrchestratorConfig(repoRoot, config);
        const updated = buildSettingsPayload(repoRoot);
        broadcast('settings', updated);
        sendJson(res, 200, { ok: true, ...updated });
        return;
      }

      if (method === 'GET' && pathname === '/api/preflight') {
        const scriptPath = path.join(repoRoot, 'scripts', 'Test-StackWiring.ps1');
        const child = spawnFn('pwsh', ['-NoProfile', '-File', scriptPath], {
          cwd: repoRoot,
          stdio: ['ignore', 'pipe', 'pipe'],
        });

        let stdout = '';
        let stderr = '';
        if (child.stdout) {
          child.stdout.on('data', (chunk) => {
            stdout += chunk.toString('utf8');
          });
        }
        if (child.stderr) {
          child.stderr.on('data', (chunk) => {
            stderr += chunk.toString('utf8');
          });
        }

        child.on('error', (err) => {
          sendJson(res, 500, {
            ok: false,
            error: `Failed to execute preflight script: ${err.message}`,
            checks: [],
          });
        });

        child.on('close', (code) => {
          const combined = [stdout, stderr].filter(Boolean).join('\n');
          const checks = parsePreflightOutput(combined);
          sendJson(res, 200, {
            ok: code === 0,
            exitCode: code ?? -1,
            checks,
            rawOutput: combined.trim(),
          });
        });
        return;
      }

      if (method === 'GET' && pathname === '/api/stream') {
        res.writeHead(200, {
          'Content-Type': 'text/event-stream; charset=utf-8',
          'Cache-Control': 'no-cache, no-transform',
          Connection: 'keep-alive',
        });
        res.flushHeaders?.();
        state.clients.add(res);
        writeSseEvent(res, 'status', {
          state: state.runState,
          activeStage: state.activeStage,
          activeIssues: state.activeIssues,
          activeMode: state.activeMode,
        });
        req.on('close', () => {
          state.clients.delete(res);
        });
        return;
      }

      if (method === 'POST' && pathname === '/api/run') {
        if (state.runState !== 'idle' || state.activeChild) {
          sendJson(res, 409, { error: 'A Vortex run is already active.' });
          return;
        }

        const body = await readJsonBody(req);
        const hasIssuesField = body?.issues !== undefined && body?.issues !== null && String(body.issues).trim() !== '';
        const hasPromptField = body?.prompt !== undefined && body?.prompt !== null && String(body.prompt).trim() !== '';

        if (hasIssuesField && hasPromptField) {
          sendJson(res, 400, {
            error: 'Provide either "issues" or "prompt", not both.',
          });
          return;
        }
        if (!hasIssuesField && !hasPromptField) {
          sendJson(res, 400, {
            error: 'Provide either comma-separated integer "issues" (e.g. "14,18") or a local "prompt" string.',
          });
          return;
        }

        const normalizedIssues = hasIssuesField ? validateIssueList(body?.issues) : null;
        if (hasIssuesField && !normalizedIssues) {
          sendJson(res, 400, {
            error: 'Invalid issues parameter. Provide comma-separated integer IDs only (e.g. "14,18").',
          });
          return;
        }

        const normalizedPrompt = hasPromptField ? validatePrompt(body?.prompt) : null;
        if (hasPromptField && !normalizedPrompt) {
          sendJson(res, 400, {
            error: `Invalid prompt parameter. Provide a non-empty string up to ${MAX_PROMPT_LENGTH} characters.`,
          });
          return;
        }

        const normalizedRepo = validateRepoPath(body?.repo);
        if (normalizedRepo === null) {
          sendJson(res, 400, {
            error: `Invalid repo parameter. Provide a path string up to ${MAX_REPO_LENGTH} characters.`,
          });
          return;
        }

        const mode = typeof body?.mode === 'string' ? body.mode.trim().toLowerCase() : 'gated';
        if (!VALID_MODES.has(mode)) {
          sendJson(res, 400, { error: 'Invalid mode. Expected gated, auto, or guided.' });
          return;
        }

        const mock = Boolean(body?.mock);
        const orchPath = path.join(repoRoot, 'orch.ps1');
        const args = ['-NoProfile', '-File', orchPath, 'run'];
        if (hasPromptField) {
          args.push('--prompt', normalizedPrompt);
        } else {
          args.push(normalizedIssues);
        }
        args.push('--mode', mode);
        if (normalizedRepo) {
          args.push('--repo', normalizedRepo);
        }
        if (mock) {
          args.push('--mock');
        }

        const child = spawnFn('pwsh', args, {
          cwd: repoRoot,
          stdio: ['pipe', 'pipe', 'pipe'],
        });

        const runLabel = hasPromptField ? `prompt:${normalizedPrompt.slice(0, 48)}` : normalizedIssues;
        state.activeChild = child;
        state.runState = 'running';
        state.activeStage = 'triage';
        state.activeIssues = runLabel;
        state.activeMode = mode;
        state.activeTaskId = null;
        state.activeRepoPath = normalizedRepo || repoRoot;
        state.lastStatus = null;
        state.lastTokensSavedPct = null;

        const now = new Date().toISOString();
        const cmdSummary = hasPromptField
          ? `orch.ps1 run --prompt "${normalizedPrompt.slice(0, 80)}" --mode ${mode}${normalizedRepo ? ` --repo "${normalizedRepo}"` : ''}${mock ? ' --mock' : ''}`
          : `orch.ps1 run ${normalizedIssues} --mode ${mode}${normalizedRepo ? ` --repo "${normalizedRepo}"` : ''}${mock ? ' --mock' : ''}`;
        broadcast('log', {
          stream: 'system',
          line: `Started ${cmdSummary}`,
          timestamp: now,
        });
        broadcast('stage', { stage: 'triage', line: 'Run initiated', timestamp: now });
        broadcastStatus();

        attachLineProcessor(child.stdout, 'stdout');
        attachLineProcessor(child.stderr, 'stderr');

        child.on('error', (err) => {
          const ts = new Date().toISOString();
          state.activeChild = null;
          state.runState = 'idle';
          state.activeStage = 'error';
          broadcast('log', { stream: 'stderr', line: `Process error: ${err.message}`, timestamp: ts });
          broadcast('stage', { stage: 'error', line: err.message, timestamp: ts });
          broadcastStatus({ exitCode: -1 });
        });

        child.on('close', (code) => {
          const ts = new Date().toISOString();
          state.activeChild = null;
          state.runState = 'idle';
          const finalStatus = state.lastStatus || (code === 0 ? 'DONE' : 'FAILED');
          const finalStage = finalStatus === 'DONE' ? 'done' : 'error';
          state.activeStage = finalStage;

          let worktreePath = null;
          if (state.activeTaskId && state.activeRepoPath) {
            const stateFile = path.join(state.activeRepoPath, '.runs', `task-${state.activeTaskId}`, 'state.json');
            if (fs.existsSync(stateFile)) {
              try {
                const runState = JSON.parse(fs.readFileSync(stateFile, 'utf8'));
                if (typeof runState?.worktree_path === 'string' && runState.worktree_path.trim()) {
                  worktreePath = runState.worktree_path.trim();
                }
              } catch {
                // ignore unreadable state.json
              }
            }
          }

          broadcast('log', {
            stream: 'system',
            line: `Process exited with code ${code ?? -1}.`,
            timestamp: ts,
          });
          broadcast('stage', { stage: finalStage, line: `Exit code ${code ?? -1}`, timestamp: ts });
          broadcastStatus({
            exitCode: code ?? -1,
            taskId: state.activeTaskId,
            finalStatus,
            worktreePath,
            tokensSavedPct: state.lastTokensSavedPct,
          });
        });

        sendJson(res, 202, {
          ok: true,
          state: state.runState,
          issues: normalizedIssues,
          prompt: normalizedPrompt,
          repo: normalizedRepo || null,
          mode,
          mock,
        });
        return;
      }

      if (method === 'POST' && (pathname === '/api/approve' || pathname === '/api/reject')) {
        if (state.runState !== 'awaiting_approval' || !state.activeChild || !state.activeChild.stdin) {
          sendJson(res, 409, { error: 'No active run is awaiting approval.' });
          return;
        }

        const isApprove = pathname === '/api/approve';
        state.activeChild.stdin.write(isApprove ? 'y\n' : 'n\n');
        state.runState = 'running';
        const ts = new Date().toISOString();
        broadcast('log', {
          stream: 'system',
          line: isApprove ? 'Operator approved gated run (sent "y").' : 'Operator rejected gated run (sent "n").',
          timestamp: ts,
        });
        if (isApprove) {
          state.activeStage = 'builder';
          broadcast('stage', { stage: 'builder', line: 'Approved by operator', timestamp: ts });
        }
        broadcastStatus();

        sendJson(res, 200, {
          ok: true,
          decision: isApprove ? 'approve' : 'reject',
          state: state.runState,
        });
        return;
      }

      if (method === 'POST' && pathname === '/api/stop') {
        if (!state.activeChild) {
          sendJson(res, 409, { error: 'No active run to stop.' });
          return;
        }
        const child = state.activeChild;
        try {
          if (process.platform === 'win32' && child.pid) {
            spawnSync('taskkill', ['/PID', String(child.pid), '/T', '/F'], { stdio: 'ignore' });
          } else {
            child.kill('SIGTERM');
          }
        } catch {
          try {
            child.kill();
          } catch {
            // ignore kill errors
          }
        }
        const ts = new Date().toISOString();
        broadcast('log', {
          stream: 'system',
          line: 'Stop signal sent — terminated active process tree.',
          timestamp: ts,
        });
        sendJson(res, 200, { ok: true, state: 'stopping' });
        return;
      }

      if (method === 'POST' && pathname === '/api/chat') {
        const body = await readJsonBody(req);
        const rawMessages = Array.isArray(body?.messages) ? body.messages : null;
        if (!rawMessages || rawMessages.length === 0) {
          sendJson(res, 400, { error: 'messages must be a non-empty array.' });
          return;
        }

        const sanitizedMessages = rawMessages
          .filter((msg) => msg && typeof msg.role === 'string' && typeof msg.content === 'string')
          .map((msg) => ({ role: msg.role, content: msg.content }));

        if (sanitizedMessages.length === 0) {
          sendJson(res, 400, { error: 'No valid chat messages supplied.' });
          return;
        }

        const config = readOrchestratorConfig(repoRoot);
        const model = config?.agents?.profiles?.ollama_local?.model ?? DEFAULT_OLLAMA_MODEL;
        const endpoint = DEFAULT_OLLAMA_ENDPOINT;

        if (typeof fetchFn !== 'function') {
          sendJson(res, 502, { error: 'Fetch client is unavailable in this runtime.' });
          return;
        }

        const recentMessages = sanitizedMessages.slice(-6);
        const useStream = Boolean(body?.stream !== false);
        let upstreamRes;
        try {
          upstreamRes = await fetchFn(endpoint, {
            method: 'POST',
            headers: { 'Content-Type': 'application/json' },
            body: JSON.stringify({
              model,
              stream: useStream,
              think: false,
              temperature: 0.2,
              max_tokens: 256,
              options: { num_predict: 256, temperature: 0.2 },
              keep_alive: '30m',
              messages: [{ role: 'system', content: VORTEX_SYSTEM_PROMPT }, ...recentMessages],
            }),
          });
        } catch (fetchErr) {
          sendJson(res, 502, {
            error: `Ollama is unreachable at ${endpoint}. Start it with "ollama serve" and ensure model "${model}" is installed.`,
            detail: fetchErr?.cause?.message ?? fetchErr?.message ?? 'Connection failed',
          });
          return;
        }

        if (!upstreamRes.ok) {
          const text = await upstreamRes.text().catch(() => '');
          sendJson(res, 502, {
            error: `Ollama returned HTTP ${upstreamRes.status}.`,
            detail: text.slice(0, 300),
          });
          return;
        }

        let rawReply = '';
        const contentType = upstreamRes.headers?.get?.('content-type') ?? '';
        if (upstreamRes.body && typeof upstreamRes.body.getReader === 'function' && /event-stream|ndjson/i.test(contentType)) {
          const reader = upstreamRes.body.getReader();
          const decoder = new TextDecoder();
          let buffer = '';
          while (true) {
            const { value, done } = await reader.read();
            if (done) break;
            buffer += decoder.decode(value, { stream: true });
            const lines = buffer.split(/\r?\n/);
            buffer = lines.pop() ?? '';
            for (const rawLine of lines) {
              const trimmed = rawLine.trim();
              if (!trimmed || trimmed === 'data: [DONE]') continue;
              const payloadStr = trimmed.startsWith('data:') ? trimmed.slice(5).trim() : trimmed;
              try {
                const parsed = JSON.parse(payloadStr);
                const delta = parsed?.choices?.[0]?.delta?.content ?? parsed?.message?.content ?? '';
                if (delta) {
                  rawReply += delta;
                  broadcast('chat_delta', { chunk: delta, timestamp: new Date().toISOString() });
                }
              } catch {
                // ignore malformed SSE chunk
              }
            }
          }
        } else {
          const data = await upstreamRes.json();
          rawReply = data?.choices?.[0]?.message?.content ?? '';
        }

        const lastUserMessage = [...sanitizedMessages].reverse().find((m) => m.role === 'user')?.content ?? '';
        const decision = parseHermesDecision(rawReply, lastUserMessage);

        // Preserve the operator's full verbatim prompt on coding tasks so the small
        // local classifier model (qwen3.5-4b) never silently drops requirements.
        if (decision.intent === 'coding' && !decision.suggestedIssues && lastUserMessage) {
          let fullPrompt = lastUserMessage.trim();
          if (decision.repoPath) {
            fullPrompt = fullPrompt
              .replace(`"${decision.repoPath}"`, '')
              .replace(`'${decision.repoPath}'`, '')
              .replace(decision.repoPath, '')
              .replace(/^[\s,;:-]+/, '')
              .trim();
          }
          const validatedFull = validatePrompt(fullPrompt);
          if (validatedFull && (!decision.suggestedPrompt || validatedFull.length > decision.suggestedPrompt.length + 10)) {
            decision.suggestedPrompt = validatedFull;
          }
        }

        let actionResult = null;
        if (decision.intent === 'repo_setup' && decision.repoPath) {
          actionResult = initializeLocalRepo(decision.repoPath);
          const ts = new Date().toISOString();
          broadcast('log', {
            stream: actionResult.ok ? 'system' : 'stderr',
            line: actionResult.ok
              ? `[HERMES:repo_setup] Ready: ${actionResult.repoPath} (init=${actionResult.initialized}, commit=${actionResult.createdCommit})`
              : `[HERMES:repo_setup] Failed for ${decision.repoPath}: ${actionResult.error}`,
            timestamp: ts,
          });
        }

        const autoEscalate =
          decision.intent === 'coding' && Boolean(decision.suggestedPrompt || decision.suggestedIssues);

        sendJson(res, 200, {
          intent: decision.intent,
          reply: decision.reply,
          model,
          repoPath: decision.repoPath || null,
          actionResult,
          suggestedIssues: decision.suggestedIssues,
          suggestedPrompt: decision.suggestedPrompt,
          autoEscalate,
        });
        return;
      }

      sendJson(res, 404, { error: `Route not found: ${method} ${pathname}` });
    } catch (err) {
      if (err?.message === 'PAYLOAD_TOO_LARGE') {
        sendJson(res, 413, { error: 'Request payload too large.' });
        return;
      }
      if (err?.message === 'INVALID_JSON') {
        sendJson(res, 400, { error: 'Malformed JSON body.' });
        return;
      }
      sendJson(res, 500, { error: err?.message ?? 'Internal server error.' });
    }
  });

  server.on('close', () => {
    clearInterval(keepAliveTimer);
    for (const clientRes of state.clients) {
      try {
        clientRes.end();
      } catch {
        // ignore close errors
      }
    }
    state.clients.clear();
    if (state.activeChild) {
      try {
        state.activeChild.kill();
      } catch {
        // ignore kill errors
      }
      state.activeChild = null;
    }
  });

  return server;
}

const isMainModule =
  typeof process.argv[1] === 'string' &&
  import.meta.url === pathToFileURL(path.resolve(process.argv[1])).href;

if (isMainModule) {
  const server = createServer({ repoRoot: DEFAULT_REPO_ROOT });
  server.listen(DEFAULT_PORT, DEFAULT_HOST, () => {
    console.log(`Vortex Mission Control listening at http://${DEFAULT_HOST}:${DEFAULT_PORT}`);
  });
}
