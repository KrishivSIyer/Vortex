(() => {
  'use strict';

  const STAGE_ORDER = ['triage', 'spec', 'plan', 'approval', 'builder', 'verify', 'critic', 'done'];
  const PRIMARY_AGENTS = ['ollama_local', 'agy_cli', 'opencode_cli'];

  const el = {
    sseDot: document.getElementById('sseDot'),
    sseLabel: document.getElementById('sseLabel'),
    runStateBadge: document.getElementById('runStateBadge'),
    ttsBadge: document.getElementById('ttsBadge'),
    ollamaModelLabel: document.getElementById('ollamaModelLabel'),
    chatHistory: document.getElementById('chatHistory'),
    chatForm: document.getElementById('chatForm'),
    chatInput: document.getElementById('chatInput'),
    chatSendBtn: document.getElementById('chatSendBtn'),
    clearChatBtn: document.getElementById('clearChatBtn'),
    dispatchBanner: document.getElementById('dispatchBanner'),
    suggestedCmdText: document.getElementById('suggestedCmdText'),
    dispatchBtn: document.getElementById('dispatchBtn'),
    activeRunMeta: document.getElementById('activeRunMeta'),
    approveBtn: document.getElementById('approveBtn'),
    rejectBtn: document.getElementById('rejectBtn'),
    pipelineTracker: document.getElementById('pipelineTracker'),
    runForm: document.getElementById('runForm'),
    modePromptBtn: document.getElementById('modePromptBtn'),
    modeIssuesBtn: document.getElementById('modeIssuesBtn'),
    promptFieldWrap: document.getElementById('promptFieldWrap'),
    issuesFieldWrap: document.getElementById('issuesFieldWrap'),
    promptInput: document.getElementById('promptInput'),
    issuesInput: document.getElementById('issuesInput'),
    repoInput: document.getElementById('repoInput'),
    modeSelect: document.getElementById('modeSelect'),
    mockCheckbox: document.getElementById('mockCheckbox'),
    runBtn: document.getElementById('runBtn'),
    stopBtn: document.getElementById('stopBtn'),
    runError: document.getElementById('runError'),
    agentsPanel: document.getElementById('agentsPanel'),
    toggleAgentsBtn: document.getElementById('toggleAgentsBtn'),
    worktreeCountBadge: document.getElementById('worktreeCountBadge'),
    agentCards: document.getElementById('agentCards'),
    worktreeList: document.getElementById('worktreeList'),
    refreshHealthBtn: document.getElementById('refreshHealthBtn'),
    tokenBudgetSlider: document.getElementById('tokenBudgetSlider'),
    tokenBudgetValue: document.getElementById('tokenBudgetValue'),
    tokensLeftBadge: document.getElementById('tokensLeftBadge'),
    agyModelInput: document.getElementById('agyModelInput'),
    agyEffortSelect: document.getElementById('agyEffortSelect'),
    opencodeModelInput: document.getElementById('opencodeModelInput'),
    opencodeEffortSelect: document.getElementById('opencodeEffortSelect'),
    saveSettingsBtn: document.getElementById('saveSettingsBtn'),
    saveSettingsStatus: document.getElementById('saveSettingsStatus'),
    preflightList: document.getElementById('preflightList'),
    refreshPreflightBtn: document.getElementById('refreshPreflightBtn'),
    logViewer: document.getElementById('logViewer'),
    clearLogsBtn: document.getElementById('clearLogsBtn'),
  };

  const state = {
    messages: [],
    suggestedIssues: null,
    suggestedPrompt: null,
    inputMode: 'prompt',
    runState: 'idle',
    activeStage: null,
    activeIssues: null,
    activeMode: null,
    liveVortexMsg: null,
    activeHermesBubble: null,
    lastSlashedTokens: 0,
  };

  function updateTokenReadout(budget) {
    const numBudget = Number(budget || 8000);
    if (el.tokenBudgetValue) {
      el.tokenBudgetValue.textContent = numBudget.toLocaleString();
    }
    if (el.tokensLeftBadge) {
      const remaining = Math.max(0, numBudget - state.lastSlashedTokens);
      el.tokensLeftBadge.textContent = `${remaining.toLocaleString()} left`;
      el.tokensLeftBadge.title = `Last slashed: ${state.lastSlashedTokens.toLocaleString()} tokens`;
    }
  }

  function applySettings(data) {
    if (!data) return;
    if (data.lastTokenMetrics) {
      state.lastSlashedTokens = Number(data.lastTokenMetrics.slashedTokens ?? 0);
    }
    if (data.tokenSlasher?.max_spec_tokens && el.tokenBudgetSlider) {
      const budget = Number(data.tokenSlasher.max_spec_tokens);
      el.tokenBudgetSlider.value = String(budget);
      updateTokenReadout(budget);
    }
    const agy = data.agents?.agy_cli;
    if (agy) {
      if (el.agyModelInput) el.agyModelInput.value = agy.model || '';
      if (el.agyEffortSelect) el.agyEffortSelect.value = agy.effort || '';
    }
    const opencode = data.agents?.opencode_cli;
    if (opencode) {
      if (el.opencodeModelInput) el.opencodeModelInput.value = opencode.model || '';
      if (el.opencodeEffortSelect) el.opencodeEffortSelect.value = opencode.effort || '';
    }
  }

  async function saveSettings() {
    if (!el.saveSettingsBtn) return;
    el.saveSettingsBtn.disabled = true;
    try {
      const res = await fetch('/api/settings', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({
          max_spec_tokens: Number(el.tokenBudgetSlider?.value || 8000),
          agents: {
            agy_cli: {
              model: el.agyModelInput?.value.trim() || '',
              effort: el.agyEffortSelect?.value || '',
            },
            opencode_cli: {
              model: el.opencodeModelInput?.value.trim() || '',
              effort: el.opencodeEffortSelect?.value || '',
            },
          },
        }),
      });
      const data = await res.json();
      if (!res.ok) {
        appendLog('stderr', `Settings save failed: ${data.error || res.status}`);
        return;
      }
      applySettings(data);
      if (el.saveSettingsStatus) {
        el.saveSettingsStatus.textContent = 'Saved ✓';
        el.saveSettingsStatus.classList.remove('hidden');
        setTimeout(() => el.saveSettingsStatus.classList.add('hidden'), 2200);
      }
      loadHealth();
    } catch (err) {
      appendLog('stderr', `Settings save error: ${err.message}`);
    } finally {
      el.saveSettingsBtn.disabled = false;
    }
  }

  function createThinkingBubble(senderLabel, labelText) {
    const wrapper = document.createElement('div');
    wrapper.className = 'chat-msg chat-assistant';

    const roleEl = document.createElement('div');
    roleEl.className = 'chat-role';
    roleEl.textContent = senderLabel;

    const bodyEl = document.createElement('div');
    bodyEl.className = 'chat-body';

    const row = document.createElement('span');
    row.className = 'chat-thinking';

    const dots = document.createElement('span');
    dots.className = 'typing-dots';
    dots.innerHTML = '<span></span><span></span><span></span>';

    const text = document.createElement('span');
    text.textContent = labelText;

    row.appendChild(dots);
    row.appendChild(text);
    bodyEl.appendChild(row);

    let actionsEl = null;
    if (senderLabel === 'Vortex') {
      actionsEl = document.createElement('div');
      actionsEl.className = 'chat-inline-actions';
      const inlineStop = document.createElement('button');
      inlineStop.type = 'button';
      inlineStop.className = 'btn btn-danger btn-xs';
      inlineStop.textContent = 'Stop';
      inlineStop.addEventListener('click', () => sendGateDecision('stop'));
      actionsEl.appendChild(inlineStop);
      bodyEl.appendChild(actionsEl);
    }

    wrapper.appendChild(roleEl);
    wrapper.appendChild(bodyEl);
    el.chatHistory.appendChild(wrapper);
    el.chatHistory.scrollTop = el.chatHistory.scrollHeight;

    return { wrapper, roleEl, bodyEl, textEl: text, actionsEl };
  }

  function updateVortexProgress(stage) {
    const stageLabels = {
      triage: 'Triaging task…',
      spec: 'Drafting spec (agy_cli)…',
      plan: 'Creating plan (agy_cli)…',
      approval: 'Awaiting your approval at the gate…',
      builder: 'Building code (opencode_cli)…',
      verify: 'Running verification gate…',
      critic: 'Reviewing changes (agy_cli)…',
    };
    const label = stageLabels[stage];
    if (!label) return;
    if (!state.liveVortexMsg) {
      state.liveVortexMsg = createThinkingBubble('Vortex', label);
    } else {
      state.liveVortexMsg.textEl.textContent = label;
      el.chatHistory.scrollTop = el.chatHistory.scrollHeight;
    }
  }

  function streamTextIntoBubble(bubble, content, intent = null) {
    if (intent) {
      const existing = bubble.roleEl.querySelector('.chat-intent');
      if (existing) existing.remove();
      const badge = document.createElement('span');
      badge.className = `chat-intent chat-intent-${intent}`;
      badge.textContent = intent === 'coding' ? 'coding -> vortex' : intent;
      bubble.roleEl.appendChild(badge);
    }

    const fullText = String(content || '');
    bubble.bodyEl.textContent = '';
    const textNode = document.createTextNode('');
    const cursor = document.createElement('span');
    cursor.className = 'stream-cursor';
    bubble.bodyEl.appendChild(textNode);
    bubble.bodyEl.appendChild(cursor);

    let i = 0;
    const step = Math.max(2, Math.ceil(fullText.length / 80));
    const timer = setInterval(() => {
      i = Math.min(fullText.length, i + step);
      textNode.textContent = fullText.slice(0, i);
      el.chatHistory.scrollTop = el.chatHistory.scrollHeight;
      if (i >= fullText.length) {
        clearInterval(timer);
        cursor.remove();
      }
    }, 16);
  }

  function setInputMode(mode) {
    state.inputMode = mode === 'issues' ? 'issues' : 'prompt';
    const isPrompt = state.inputMode === 'prompt';
    el.modePromptBtn?.classList.toggle('is-active', isPrompt);
    el.modeIssuesBtn?.classList.toggle('is-active', !isPrompt);
    el.promptFieldWrap?.classList.toggle('hidden', !isPrompt);
    el.issuesFieldWrap?.classList.toggle('hidden', isPrompt);
    setRunError('');
  }

  function setRunError(message) {
    if (!message) {
      el.runError.textContent = '';
      el.runError.classList.add('hidden');
      return;
    }
    el.runError.textContent = message;
    el.runError.classList.remove('hidden');
  }

  function updateStageTracker(activeStage, runState) {
    const items = el.pipelineTracker.querySelectorAll('.stage');
    const activeIndex = STAGE_ORDER.indexOf(activeStage);

    items.forEach((node) => {
      node.classList.remove('is-done', 'is-active', 'is-waiting', 'is-error');
      const stageName = node.getAttribute('data-stage');
      const idx = STAGE_ORDER.indexOf(stageName);

      if (activeStage === 'error' && idx === 0) {
        node.classList.add('is-error');
        return;
      }

      if (activeStage === 'done') {
        node.classList.add('is-done');
        return;
      }

      if (activeIndex === -1) return;

      if (idx < activeIndex) {
        node.classList.add('is-done');
      } else if (idx === activeIndex) {
        if (stageName === 'approval' && runState === 'awaiting_approval') {
          node.classList.add('is-waiting');
        } else {
          node.classList.add('is-active');
        }
      }
    });
  }

  function applyRunState(payload) {
    state.runState = payload.state || 'idle';
    state.activeStage = payload.activeStage || null;
    state.activeIssues = payload.activeIssues || null;
    state.activeMode = payload.activeMode || null;

    el.runStateBadge.textContent = state.runState;
    el.runStateBadge.setAttribute('data-state', state.runState);

    const isIdle = state.runState === 'idle';
    const isWaiting = state.runState === 'awaiting_approval';

    el.approveBtn.disabled = !isWaiting;
    el.rejectBtn.disabled = !isWaiting;
    el.runBtn.disabled = !isIdle;
    el.stopBtn.disabled = isIdle;

    if (state.activeIssues) {
      el.activeRunMeta.textContent = `#${state.activeIssues} • ${state.activeMode || 'gated'} • ${state.runState}`;
    } else {
      el.activeRunMeta.textContent = 'No active run';
    }

    updateStageTracker(state.activeStage, state.runState);
  }

  function appendLog(stream, line, timestamp) {
    const row = document.createElement('div');
    row.className = `log-line log-line-${stream || 'stdout'}`;
    const time = timestamp ? new Date(timestamp).toLocaleTimeString() : new Date().toLocaleTimeString();
    row.textContent = `[${time}] ${line}`;
    el.logViewer.appendChild(row);
    el.logViewer.scrollTop = el.logViewer.scrollHeight;
  }

  function appendChatMessage(role, content, intent = null, senderLabel = null) {
    const wrapper = document.createElement('div');
    wrapper.className = `chat-msg ${role === 'user' ? 'chat-user' : 'chat-assistant'}`;

    const roleEl = document.createElement('div');
    roleEl.className = 'chat-role';
    roleEl.textContent = senderLabel || (role === 'user' ? 'You' : 'Hermes');
    if (role !== 'user' && intent) {
      const badge = document.createElement('span');
      badge.className = `chat-intent chat-intent-${intent}`;
      badge.textContent = intent === 'coding' ? 'coding -> vortex' : intent;
      roleEl.appendChild(badge);
    }

    const bodyEl = document.createElement('div');
    bodyEl.className = 'chat-body';
    bodyEl.textContent = content;

    wrapper.appendChild(roleEl);
    wrapper.appendChild(bodyEl);
    el.chatHistory.appendChild(wrapper);
    el.chatHistory.scrollTop = el.chatHistory.scrollHeight;
  }

  function setSuggestion({ issues, prompt }) {
    state.suggestedIssues = issues || null;
    state.suggestedPrompt = prompt || null;
    if (state.suggestedPrompt) {
      el.suggestedCmdText.textContent = `.\\orch.ps1 run --prompt "${state.suggestedPrompt}" --mode gated`;
      el.dispatchBanner.classList.remove('hidden');
      return;
    }
    if (state.suggestedIssues) {
      el.suggestedCmdText.textContent = `.\\orch.ps1 run ${state.suggestedIssues} --mode gated`;
      el.dispatchBanner.classList.remove('hidden');
      return;
    }
    el.dispatchBanner.classList.add('hidden');
    el.suggestedCmdText.textContent = '';
  }

  function renderAgents(agents) {
    el.agentCards.innerHTML = '';
    const names = PRIMARY_AGENTS.filter((name) => agents && agents[name]);
    if (names.length === 0) {
      el.agentCards.innerHTML = '<p class="muted">No configured agents found.</p>';
      return;
    }

    names.forEach((name) => {
      const profile = agents[name];
      const card = document.createElement('article');
      card.className = 'agent-card';

      const top = document.createElement('div');
      top.className = 'agent-card-top';

      const title = document.createElement('span');
      title.className = 'agent-name';
      title.textContent = name;

      const tier = document.createElement('span');
      tier.className = 'agent-tier';
      tier.textContent = profile.tier || 'local';

      top.appendChild(title);
      top.appendChild(tier);
      card.appendChild(top);

      const detail = document.createElement('div');
      detail.className = 'agent-detail';
      const target = profile.model || profile.command || name;
      detail.textContent = `${target} • ${profile.timeout_sec ?? '—'}s`;
      detail.title = `${target} (timeout ${profile.timeout_sec ?? '—'}s, ${profile.sandbox_capable ? 'sandboxed' : 'unsandboxed'})`;
      card.appendChild(detail);

      const rolesRow = document.createElement('div');
      rolesRow.className = 'role-chips';
      const roles = Array.isArray(profile.roles) ? profile.roles : [];
      if (roles.length === 0) {
        const chip = document.createElement('span');
        chip.className = 'chip';
        chip.textContent = 'unassigned';
        rolesRow.appendChild(chip);
      } else {
        roles.forEach((role) => {
          const chip = document.createElement('span');
          chip.className = 'chip';
          chip.textContent = role;
          rolesRow.appendChild(chip);
        });
      }
      card.appendChild(rolesRow);

      el.agentCards.appendChild(card);
    });
  }

  function renderWorktrees(worktrees) {
    const list = Array.isArray(worktrees) ? worktrees : [];
    if (el.worktreeCountBadge) {
      el.worktreeCountBadge.textContent = `${list.length} worktree${list.length === 1 ? '' : 's'}`;
    }

    el.worktreeList.innerHTML = '';
    if (list.length === 0) {
      const li = document.createElement('li');
      li.className = 'muted';
      li.textContent = 'None';
      el.worktreeList.appendChild(li);
      return;
    }

    list.forEach((name) => {
      const li = document.createElement('li');
      li.className = 'worktree-item';
      li.textContent = name;
      el.worktreeList.appendChild(li);
    });
  }

  async function loadHealth() {
    try {
      const res = await fetch('/api/health');
      const data = await res.json();
      if (!res.ok) throw new Error(data.error || 'Failed to load health');
      el.ttsBadge.textContent = `TTS: ${data.ttsPreset || 'ultron'}`;
      if (data.ollamaModel) {
        el.ollamaModelLabel.textContent = data.ollamaModel;
      }
      renderAgents(data.agents);
      renderWorktrees(data.worktrees);
      applySettings(data);
      applyRunState(data);
    } catch (err) {
      appendLog('stderr', `Health check error: ${err.message}`);
    }
  }

  async function loadPreflight() {
    el.preflightList.innerHTML = '<span class="preflight-loading">checking…</span>';
    try {
      const res = await fetch('/api/preflight');
      const data = await res.json();
      el.preflightList.innerHTML = '';

      const checks = Array.isArray(data.checks) ? data.checks : [];
      if (checks.length === 0) {
        const span = document.createElement('span');
        span.className = 'preflight-loading';
        span.textContent = data.error || 'no checks';
        el.preflightList.appendChild(span);
        return;
      }

      checks.forEach((check) => {
        const pill = document.createElement('span');
        pill.className = 'preflight-pill';
        pill.title = check.raw || check.detail || check.label;

        const dot = document.createElement('span');
        dot.className = `dot dot-${check.status || 'muted'}`;

        const text = document.createElement('span');
        const shortLabel = String(check.label || '')
          .replace(/^Config loaded$/i, 'cfg')
          .replace(/^Ollama.*$/i, 'ollama')
          .replace(/\s+not found on PATH$/i, '');
        text.textContent = shortLabel;

        pill.appendChild(dot);
        pill.appendChild(text);
        el.preflightList.appendChild(pill);
      });
    } catch (err) {
      el.preflightList.innerHTML = `<span class="preflight-loading" title="${err.message}">preflight err</span>`;
    }
  }

  async function triggerRun({ issues, prompt, repo, mode, mock }) {
    setRunError('');
    const body = { mode, mock };
    if (prompt) {
      body.prompt = prompt;
    } else if (issues) {
      body.issues = issues;
    }
    if (repo) {
      body.repo = repo;
    }
    try {
      const res = await fetch('/api/run', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify(body),
      });
      const data = await res.json();
      if (!res.ok) {
        setRunError(data.error || `Run failed (HTTP ${res.status}).`);
        return;
      }
      applyRunState({
        state: data.state,
        activeStage: 'triage',
        activeIssues: data.prompt ? `prompt:${data.prompt.slice(0, 48)}` : data.issues,
        activeMode: data.mode,
      });
    } catch (err) {
      setRunError(err.message);
    }
  }

  async function sendGateDecision(action) {
    setRunError('');
    try {
      const res = await fetch(`/api/${action}`, { method: 'POST' });
      const data = await res.json();
      if (!res.ok) {
        setRunError(data.error || `${action} failed (HTTP ${res.status}).`);
      }
    } catch (err) {
      setRunError(err.message);
    }
  }

  function connectStream() {
    const es = new EventSource('/api/stream');

    es.onopen = () => {
      el.sseDot.className = 'dot dot-ok';
      el.sseLabel.textContent = 'Live';
    };

    es.onerror = () => {
      el.sseDot.className = 'dot dot-fail';
      el.sseLabel.textContent = 'Offline';
    };

    es.addEventListener('status', (evt) => {
      const data = JSON.parse(evt.data);
      applyRunState(data);

      if (data.exitCode !== undefined && data.state === 'idle') {
        const status = data.finalStatus || (data.exitCode === 0 ? 'DONE' : 'FAILED');
        let summary = '';
        if (status === 'DONE') {
          summary = "Here you go — it's built and verified.";
          if (data.taskId) summary += `\nTask: ${data.taskId}`;
          if (data.worktreePath) summary += `\nLocation: ${data.worktreePath}`;
          if (data.tokensSavedPct) summary += `\nTokens saved: ${data.tokensSavedPct}%`;
        } else if (status === 'REJECTED') {
          summary = 'Run stopped at the Approval Gate. Nothing was built.';
        } else {
          summary = `Run finished with errors (exit code ${data.exitCode}). Check Live Logs or HANDOFF.md for details.`;
        }
        if (state.liveVortexMsg) {
          streamTextIntoBubble(state.liveVortexMsg, summary);
          state.liveVortexMsg = null;
        } else {
          appendChatMessage('assistant', summary, null, 'Vortex');
        }
      }
    });

    es.addEventListener('stage', (evt) => {
      const data = JSON.parse(evt.data);
      state.activeStage = data.stage;
      updateStageTracker(state.activeStage, state.runState);
      if (data.stage !== 'done' && data.stage !== 'error') {
        updateVortexProgress(data.stage);
      }
    });

    es.addEventListener('plan', (evt) => {
      const data = JSON.parse(evt.data);
      const planText = String(data.text || '').trim();
      if (!planText) return;

      const card = document.createElement('div');
      card.className = 'chat-msg chat-assistant';

      const roleEl = document.createElement('div');
      roleEl.className = 'chat-role';
      roleEl.textContent = data.taskId ? `Vortex Plan · ${data.taskId}` : 'Vortex Plan';

      const pre = document.createElement('div');
      pre.className = 'chat-plan-card';
      pre.textContent = planText;

      const actions = document.createElement('div');
      actions.className = 'chat-inline-actions';

      const approve = document.createElement('button');
      approve.type = 'button';
      approve.className = 'btn btn-success btn-xs';
      approve.textContent = 'Approve & Build';
      approve.addEventListener('click', () => {
        approve.disabled = true;
        reject.disabled = true;
        sendGateDecision('approve');
      });

      const reject = document.createElement('button');
      reject.type = 'button';
      reject.className = 'btn btn-danger btn-xs';
      reject.textContent = 'Reject';
      reject.addEventListener('click', () => {
        approve.disabled = true;
        reject.disabled = true;
        sendGateDecision('reject');
      });

      actions.appendChild(approve);
      actions.appendChild(reject);

      card.appendChild(roleEl);
      card.appendChild(pre);
      card.appendChild(actions);
      el.chatHistory.appendChild(card);
      el.chatHistory.scrollTop = el.chatHistory.scrollHeight;
    });

    es.addEventListener('agent_activity', (evt) => {
      const data = JSON.parse(evt.data);
      const cleanText = String(data.text || '').trim();
      if (!cleanText) return;
      const snippet = cleanText.length > 96 ? `${cleanText.slice(0, 96)}…` : cleanText;
      const label = `${data.agent || 'agent'}: ${snippet}`;
      if (!state.liveVortexMsg) {
        state.liveVortexMsg = createThinkingBubble('Vortex', label);
      } else {
        state.liveVortexMsg.textEl.textContent = label;
        el.chatHistory.scrollTop = el.chatHistory.scrollHeight;
      }
    });

    es.addEventListener('chat_delta', (evt) => {
      const data = JSON.parse(evt.data);
      if (!state.activeHermesBubble || !data.chunk) return;
      if (!state.activeHermesBubble.streamStarted) {
        state.activeHermesBubble.streamStarted = true;
        state.activeHermesBubble.streamText = '';
      }
      state.activeHermesBubble.streamText += data.chunk;
      const preview = state.activeHermesBubble.streamText.trim();
      state.activeHermesBubble.textEl.textContent = preview.length > 140 ? `${preview.slice(-140)}` : preview;
      el.chatHistory.scrollTop = el.chatHistory.scrollHeight;
    });

    es.addEventListener('settings', (evt) => {
      const data = JSON.parse(evt.data);
      applySettings(data);
    });

    es.addEventListener('log', (evt) => {
      const data = JSON.parse(evt.data);
      appendLog(data.stream, data.line, data.timestamp);
    });
  }

  el.modePromptBtn?.addEventListener('click', () => setInputMode('prompt'));
  el.modeIssuesBtn?.addEventListener('click', () => setInputMode('issues'));

  el.runForm.addEventListener('submit', async (evt) => {
    evt.preventDefault();
    const repo = el.repoInput.value.trim();
    const mode = el.modeSelect.value;
    const mock = el.mockCheckbox.checked;
    if (state.inputMode === 'prompt') {
      const prompt = el.promptInput.value.trim();
      if (!prompt) {
        setRunError('Enter a local prompt to run.');
        return;
      }
      await triggerRun({ prompt, repo, mode, mock });
    } else {
      const issues = el.issuesInput.value.trim();
      if (!issues) {
        setRunError('Enter comma-separated issue IDs.');
        return;
      }
      await triggerRun({ issues, repo, mode, mock });
    }
  });

  el.stopBtn.addEventListener('click', async () => {
    await sendGateDecision('stop');
  });

  el.approveBtn.addEventListener('click', async () => {
    await sendGateDecision('approve');
  });

  el.rejectBtn.addEventListener('click', async () => {
    await sendGateDecision('reject');
  });

  el.dispatchBtn.addEventListener('click', async () => {
    const repo = el.repoInput.value.trim();
    const mock = el.mockCheckbox.checked;
    if (state.suggestedPrompt) {
      setInputMode('prompt');
      el.promptInput.value = state.suggestedPrompt;
      el.modeSelect.value = 'gated';
      await triggerRun({ prompt: state.suggestedPrompt, repo, mode: 'gated', mock });
      return;
    }
    if (state.suggestedIssues) {
      setInputMode('issues');
      el.issuesInput.value = state.suggestedIssues;
      el.modeSelect.value = 'gated';
      await triggerRun({ issues: state.suggestedIssues, repo, mode: 'gated', mock });
    }
  });

  el.chatForm.addEventListener('submit', async (evt) => {
    evt.preventDefault();
    const text = el.chatInput.value.trim();
    if (!text) return;

    el.chatInput.value = '';
    el.chatSendBtn.disabled = true;
    state.messages.push({ role: 'user', content: text });
    appendChatMessage('user', text);
    const thinkingBubble = createThinkingBubble('Hermes', 'Thinking…');
    state.activeHermesBubble = thinkingBubble;

    try {
      const res = await fetch('/api/chat', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ messages: state.messages }),
      });
      const data = await res.json();
      if (!res.ok) {
        state.activeHermesBubble = null;
        streamTextIntoBubble(thinkingBubble, `Error: ${data.error || `HTTP ${res.status}`}`);
        return;
      }
      const reply = data.reply || '(empty response)';
      state.messages.push({ role: 'assistant', content: reply });
      const intent = data.intent || 'chat';
      let displayReply = reply;
      if (intent === 'repo_setup' && data.actionResult) {
        if (data.actionResult.ok) {
          displayReply += `\n\n[Hermes] Repo ready at: ${data.actionResult.repoPath}`;
          el.repoInput.value = data.actionResult.repoPath;
        } else {
          displayReply += `\n\n[Hermes] Repo setup failed: ${data.actionResult.error}`;
        }
      }
      state.activeHermesBubble = null;
      streamTextIntoBubble(thinkingBubble, displayReply, intent);
      if (data.repoPath && !el.repoInput.value.trim()) {
        el.repoInput.value = data.repoPath;
      }
      setSuggestion({ issues: data.suggestedIssues, prompt: data.suggestedPrompt });

      // Automatically escalate coding tasks to Vortex when idle
      if (data.autoEscalate && state.runState === 'idle') {
        const targetRepo = data.repoPath || el.repoInput.value.trim();
        const mock = el.mockCheckbox.checked;
        if (data.suggestedPrompt) {
          setInputMode('prompt');
          el.promptInput.value = data.suggestedPrompt;
          el.modeSelect.value = 'gated';
          await triggerRun({ prompt: data.suggestedPrompt, repo: targetRepo, mode: 'gated', mock });
        } else if (data.suggestedIssues) {
          setInputMode('issues');
          el.issuesInput.value = data.suggestedIssues;
          el.modeSelect.value = 'gated';
          await triggerRun({ issues: data.suggestedIssues, repo: targetRepo, mode: 'gated', mock });
        }
      }
    } catch (err) {
      appendChatMessage('assistant', `Connection error: ${err.message}`);
    } finally {
      el.chatSendBtn.disabled = false;
      el.chatInput.focus();
    }
  });

  el.clearChatBtn.addEventListener('click', () => {
    state.messages = [];
    setSuggestion({ issues: null, prompt: null });
    el.chatHistory.innerHTML = '';
    appendChatMessage('assistant', 'Chat cleared. Ready for next task.');
  });

  el.clearLogsBtn.addEventListener('click', () => {
    el.logViewer.innerHTML = '';
  });

  if (el.toggleAgentsBtn && el.agentsPanel) {
    el.toggleAgentsBtn.addEventListener('click', () => {
      const collapsed = el.agentsPanel.classList.toggle('is-collapsed');
      el.toggleAgentsBtn.setAttribute('aria-expanded', String(!collapsed));
    });
  }

  if (el.tokenBudgetSlider) {
    el.tokenBudgetSlider.addEventListener('input', () => {
      updateTokenReadout(el.tokenBudgetSlider.value);
    });
  }

  if (el.saveSettingsBtn) {
    el.saveSettingsBtn.addEventListener('click', saveSettings);
  }

  el.refreshHealthBtn.addEventListener('click', loadHealth);
  el.refreshPreflightBtn.addEventListener('click', loadPreflight);

  connectStream();
  loadHealth();
  loadPreflight();
})();
