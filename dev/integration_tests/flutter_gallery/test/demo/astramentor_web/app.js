/* ==========================================================================
   AstraMentor AI v2 — Full-Stack Interactive Controller & Time-Aware OS
   ========================================================================== */

(() => {
  const STORAGE_KEY = "astramentor_state_v2";
  const WEEKDAYS = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"];
  const $ = (sel, root = document) => root.querySelector(sel);
  const $$ = (sel, root = document) => Array.from(root.querySelectorAll(sel));

  let state = null;
  let backendOnline = false;
  let serverInfo = null;

  let timerInterval = null;
  let timerTotalSec = 25 * 60;
  let timerRemainSec = 25 * 60;
  let timerRunning = false;
  let vivaInterval = null;
  let vivaRemainSec = 60;
  let currentVivaItem = null;
  let simHorizonDays = 90;
  let flashcardIndex = 0;
  let audioCtx = null;
  let activeSoundNodes = [];

  let subjectFilterCat = "all";
  let subjectSearchTerm = "";

  /* ---------------- Date & Time Helpers ---------------- */
  function todayISO(offsetDays = 0) {
    const dt = new Date();
    dt.setDate(dt.getDate() + offsetDays);
    const y = dt.getFullYear();
    const m = String(dt.getMonth() + 1).padStart(2, "0");
    const d = String(dt.getDate()).padStart(2, "0");
    return `${y}-${m}-${d}`;
  }

  function currentHHMM() {
    const dt = new Date();
    return `${String(dt.getHours()).padStart(2, "0")}:${String(dt.getMinutes()).padStart(2, "0")}`;
  }

  function clone(obj) {
    return JSON.parse(JSON.stringify(obj));
  }

  function escapeHtml(str) {
    return String(str ?? "")
      .replace(/&/g, "&amp;")
      .replace(/</g, "&lt;")
      .replace(/>/g, "&gt;")
      .replace(/"/g, "&quot;");
  }

  /* ---------------- Default Offline Fallback State ---------------- */
  function buildFallbackState() {
    const d = window.ASTRA_DATA;
    const dateStr = todayISO();
    const subjects = clone(d.subjects);
    const scheduleSettings = clone(d.defaultScheduleSettings);
    const protocols = clone(d.routineProtocols);
    const habits = clone(protocols.scholar.habits);
    const selectedSubjectIds = ["cs-ai", "math"];
    const initPlan = window.ASTRA_AI.generateDayPlan({
      ...scheduleSettings,
      goal: "Master Graph Algorithms & build portfolio notes",
      subjects: subjects.filter((s) => selectedSubjectIds.includes(s.id)),
      habits,
      dateStr
    });
    const chats = {};
    d.mentors.forEach((m) => {
      chats[m.id] = [{ sender: "ai", text: m.greeting, ts: Date.now() }];
    });
    const nowIso = new Date().toISOString();
    const trialEndsIso = new Date(Date.now() + 7 * 24 * 60 * 60 * 1000).toISOString();
    const billing = clone(d.defaultBilling);
    billing.trialStartedAt = nowIso;
    billing.trialEndsAt = trialEndsIso;
    billing.nextBillingAt = trialEndsIso;
    const earning = clone(d.defaultEarning);
    if (earning.contracts?.[0]) earning.contracts[0].createdAt = nowIso;
    if (earning.transactions?.[0]) earning.transactions[0].ts = nowIso;

    return {
      version: 3,
      profile: clone(d.defaultProfile),
      scheduleSettings,
      subjects,
      selectedSubjectId: subjects[0].id,
      billing,
      earning,
      planner: {
        activeDate: dateStr,
        selectedSubjectIds,
        goalByDate: { [dateStr]: "Master Graph Algorithms & build portfolio notes" },
        plansByDate: { [dateStr]: initPlan }
      },
      routine: {
        activeProtocolId: "scholar",
        protocols,
        habits,
        heatmap: [2, 3, 2, 3, 1, 3, 2],
        timerCustomFocus: 25,
        timerCustomBreak: 10,
        timerSubjectId: subjects[0].id
      },
      mentors: {
        selectedMentorId: "arya",
        list: clone(d.mentors),
        chats,
        bookedSessions: []
      },
      fields: {
        list: clone(d.fields),
        profilerTraits: { analytical: 75, creative: 60, building: 85, people: 65, theory: 70 },
        profilerTags: ["ai", "design"]
      },
      notes: {
        activePageId: "note_1",
        pages: [
          {
            id: "note_1",
            title: "Weekly Focus & Study Insights",
            subjectId: "",
            content: "Key focus this week:\n- Practice active recall before checking notes\n- Ship 1 small project milestone every 48 hours\n",
            updatedAt: new Date().toISOString()
          }
        ]
      }
    };
  }

  function saveLocalCache() {
    try {
      localStorage.setItem(STORAGE_KEY, JSON.stringify(state));
    } catch {}
  }

  function loadLocalCache() {
    const fb = buildFallbackState();
    try {
      const raw = localStorage.getItem(STORAGE_KEY);
      if (raw) {
        const parsed = JSON.parse(raw);
        return {
          ...fb,
          ...parsed,
          billing: { ...fb.billing, ...(parsed.billing || {}) },
          earning: { ...fb.earning, ...(parsed.earning || {}) }
        };
      }
    } catch {}
    return fb;
  }

  /* ---------------- Backend API Bridge ---------------- */
  function updateBackendBadge(online, text) {
    backendOnline = online;
    const dot = $("#backend-dot");
    const lbl = $("#backend-status-text");
    if (dot) {
      dot.classList.toggle("online", online);
      dot.classList.toggle("offline", !online);
    }
    if (lbl) lbl.textContent = text || (online ? "Server Synced" : "Offline Local Mode");
  }

  async function api(method, path, body = null) {
    const headers = { "Content-Type": "application/json" };
    const gemKey = window.ASTRA_AI.getApiKey();
    if (gemKey) headers["x-gemini-key"] = gemKey;

    const opts = { method, headers };
    if (body !== null && ["POST", "PUT", "PATCH"].includes(method)) {
      opts.body = JSON.stringify(body);
    }

    const res = await fetch(path, opts);
    const data = await res.json();
    if (!res.ok || data.ok === false) {
      throw new Error(data.error || `HTTP ${res.status}`);
    }
    updateBackendBadge(true, "Server Synced");
    saveLocalCache();
    return data;
  }

  async function syncFullStateFallback() {
    saveLocalCache();
    if (!backendOnline) return;
    try {
      await api("PUT", "/api/state", state);
    } catch {
      updateBackendBadge(false, "Sync Paused (Local Saved)");
    }
  }

  /* ---------------- Notifications & Gamification ---------------- */
  function showToast(msg) {
    const wrap = $("#toast-container");
    const el = document.createElement("div");
    el.className = "toast";
    el.textContent = msg;
    wrap.appendChild(el);
    setTimeout(() => el.remove(), 3400);
  }

  async function addXP(amount, badgeId = null) {
    state.profile.xp = (state.profile.xp || 0) + amount;
    if (badgeId && !state.profile.unlockedBadges.includes(badgeId)) {
      state.profile.unlockedBadges.push(badgeId);
      const b = window.ASTRA_DATA.badges.find((x) => x.id === badgeId);
      if (b) showToast(`Achievement Unlocked: ${b.label}!`);
      launchConfetti();
    }
    saveLocalCache();
    renderUserLevel();
    renderOverview();
    if (backendOnline) {
      api("PATCH", "/api/profile", {
        xp: state.profile.xp,
        unlockedBadges: state.profile.unlockedBadges,
        focusMinutes: state.profile.focusMinutes
      }).catch(() => {});
    }
  }

  async function unlockBadge(badgeId) {
    if (!state.profile.unlockedBadges.includes(badgeId)) {
      state.profile.unlockedBadges.push(badgeId);
      const b = window.ASTRA_DATA.badges.find((x) => x.id === badgeId);
      if (b) showToast(`Achievement Unlocked: ${b.label}!`);
      launchConfetti();
      saveLocalCache();
      renderOverview();
      if (backendOnline) {
        api("PATCH", "/api/profile", { unlockedBadges: state.profile.unlockedBadges }).catch(() => {});
      }
    }
  }

  /* ---------------- Metrics ---------------- */
  function getSubjectMastery(subj) {
    if (!subj.roadmap || subj.roadmap.length === 0) return 0;
    const done = subj.roadmap.filter((r) => r.done).length;
    return Math.round((done / subj.roadmap.length) * 100);
  }

  function getOverallMastery() {
    if (!state.subjects.length) return 0;
    const sum = state.subjects.reduce((acc, s) => acc + getSubjectMastery(s), 0);
    return Math.round(sum / state.subjects.length);
  }

  function getActiveDate() {
    return state.planner.activeDate || todayISO();
  }

  function getActivePlan(dateStr = getActiveDate()) {
    if (!state.planner.plansByDate[dateStr]) {
      const subs = state.subjects.filter((s) => state.planner.selectedSubjectIds.includes(s.id));
      state.planner.plansByDate[dateStr] = window.ASTRA_AI.generateDayPlan({
        ...state.scheduleSettings,
        goal: state.planner.goalByDate[dateStr] || "Deep mastery sprint",
        subjects: subs,
        habits: state.routine.habits,
        dateStr
      });
    }
    return state.planner.plansByDate[dateStr];
  }

  function findCurrentAndNextBlock() {
    const today = todayISO();
    const plan = getActivePlan(today);
    const nowMin = window.ASTRA_AI.timeToMinutes(currentHHMM());
    let current = null;
    let next = null;

    for (const blk of plan.blocks) {
      const start = window.ASTRA_AI.timeToMinutes(blk.time);
      const end = start + (Number(blk.duration) || 30);
      if (!blk.done && nowMin >= start && nowMin < end) {
        current = { ...blk, remainMins: end - nowMin };
        break;
      }
      if (!blk.done && start > nowMin && !next) {
        next = { ...blk, startsInMins: start - nowMin };
      }
    }
    if (!next) {
      next = plan.blocks.find((b) => !b.done) || null;
    }
    return { current, next, plan };
  }

  /* ---------------- Theme & Profile ---------------- */
  function applyTheme(theme, persist = false) {
    state.profile.theme = theme;
    document.documentElement.setAttribute("data-theme", theme);
    $$(".theme-btn").forEach((btn) => {
      btn.classList.toggle("active", btn.dataset.themeTarget === theme);
    });
    if (state.profile.customAccent) {
      document.documentElement.style.setProperty("--accent-1", state.profile.customAccent);
    } else {
      document.documentElement.style.removeProperty("--accent-1");
    }
    saveLocalCache();
    drawRadarChart();
    if (persist && backendOnline) {
      api("PATCH", "/api/profile", { theme, customAccent: state.profile.customAccent }).catch(() => {});
    }
  }

  const VIEW_TITLES = {
    overview: "Command Center",
    subjects: "Subject Guide Dashboard",
    planner: "Time-Aware Day Planner",
    routine: "Routine & Focus Studio",
    mentors: "Specialist Mentor Hub",
    "field-finder": "AI Field & Career Finder",
    recall: "Active Recall & Notes",
    earning: "₹99 Pro, Earning & Future Lab"
  };

  function switchView(viewId, persist = true) {
    state.profile.activeView = viewId;
    $$(".view").forEach((v) => v.classList.toggle("active", v.id === `view-${viewId}`));
    $$(".nav-item").forEach((n) => n.classList.toggle("active", n.dataset.view === viewId));
    $("#page-title").textContent = VIEW_TITLES[viewId] || "AstraMentor";
    $("#sidebar").classList.remove("open");
    saveLocalCache();
    if (viewId === "field-finder") drawRadarChart();
    if (viewId === "earning") renderEarningLab();
    if (persist && backendOnline) {
      api("PATCH", "/api/profile", { activeView: viewId }).catch(() => {});
    }
  }

  /* ---------------- Render User Level & AI Mode ---------------- */
  function renderUserLevel() {
    const xp = state.profile.xp || 0;
    const level = Math.floor(xp / 250) + 1;
    const titles = ["Initiate", "Explorer", "Strategist", "Architect", "Polymath", "Luminary"];
    const title = titles[Math.min(level - 1, titles.length - 1)];
    const progressInLevel = xp % 250;
    const pct = Math.round((progressInLevel / 250) * 100);

    $("#user-level-badge").textContent = `LVL ${level} · ${title}`;
    $("#user-xp-text").textContent = `${progressInLevel} / 250 XP`;
    $("#user-xp-fill").style.width = `${pct}%`;
    $("#streak-count-mini").textContent = state.profile.streak || 0;
    $("#focus-mins-mini").textContent = state.profile.focusMinutes || 0;
    $("#goal-mins-mini").textContent = state.profile.dailyFocusGoalMins || 180;
    $("#user-name-label").textContent = state.profile.name || "Scholar";
    $("#nav-subject-count").textContent = state.subjects.length;

    const hasKey = Boolean(window.ASTRA_AI.getApiKey() || serverInfo?.hasServerGeminiKey);
    $("#ai-mode-label").textContent = hasKey ? "Gemini Live AI" : "Smart Local AI";
    $("#ai-mode-led").style.background = hasKey ? "var(--success)" : "var(--accent-2)";
  }

  /* ---------------- Render Overview & Right-Now Bar ---------------- */
  function renderNowCard() {
    const wrap = $("#overview-now-card");
    if (!wrap) return;
    const { current, next } = findCurrentAndNextBlock();

    if (current) {
      wrap.innerHTML = `
        <div class="now-card-left">
          <span class="now-badge">● Happening Right Now · ${current.time} (${current.remainMins}m left)</span>
          <strong>${escapeHtml(current.title)}</strong>
          <span class="muted" style="font-size:0.8rem;">${escapeHtml(current.tag || "")}</span>
        </div>
        <div class="now-card-actions">
          <button class="btn btn-sm btn-primary" id="now-start-timer-btn">▶ Start ${Math.min(90, current.remainMins)}m Focus</button>
          <button class="btn btn-sm btn-ghost" id="now-complete-btn">✓ Complete Block</button>
          <button class="btn btn-sm btn-ghost" id="now-replan-btn">⏱ Replan From Now</button>
        </div>
      `;
      $("#now-start-timer-btn", wrap).addEventListener("click", () => {
        loadTimerFromBlock(current, Math.min(90, Math.max(5, current.remainMins)));
      });
      $("#now-complete-btn", wrap).addEventListener("click", () => toggleBlockDone(todayISO(), current.id));
      $("#now-replan-btn", wrap).addEventListener("click", () => triggerPlanGeneration(todayISO(), true));
    } else if (next) {
      wrap.innerHTML = `
        <div class="now-card-left">
          <span class="now-badge">◷ Free Window · Next Block at ${next.time}${next.startsInMins ? ` (in ${next.startsInMins}m)` : ""}</span>
          <strong>${escapeHtml(next.title)}</strong>
          <span class="muted" style="font-size:0.8rem;">Wake ${state.scheduleSettings.wake} – Sleep ${state.scheduleSettings.sleep} · Peak ${state.scheduleSettings.peakStart}–${state.scheduleSettings.peakEnd}</span>
        </div>
        <div class="now-card-actions">
          <button class="btn btn-sm btn-glow" id="now-replan-btn">⏱ Plan From Now (${currentHHMM()})</button>
          <button class="btn btn-sm btn-ghost" data-jump-now="planner">Open Timeline →</button>
        </div>
      `;
      $("#now-replan-btn", wrap).addEventListener("click", () => triggerPlanGeneration(todayISO(), true));
      $("[data-jump-now]", wrap).addEventListener("click", () => switchView("planner"));
    } else {
      wrap.innerHTML = `
        <div class="now-card-left">
          <span class="now-badge">✓ Today's Blocks Completed</span>
          <strong>All planned blocks are done for today!</strong>
          <span class="muted" style="font-size:0.8rem;">Wind down or plan tomorrow's schedule.</span>
        </div>
        <div class="now-card-actions">
          <button class="btn btn-sm btn-primary" id="now-replan-btn">⏱ Add Evening Plan From Now</button>
        </div>
      `;
      $("#now-replan-btn", wrap).addEventListener("click", () => triggerPlanGeneration(todayISO(), true));
    }
  }

  function renderOverview() {
    renderNowCard();
    const mastery = getOverallMastery();
    $("#overview-mastery-pct").textContent = `${mastery}%`;
    const circumference = 553;
    $("#overview-mastery-ring").style.strokeDashoffset = circumference - (circumference * mastery) / 100;

    const todayPlan = getActivePlan(todayISO());
    const doneBlocks = todayPlan.blocks.filter((b) => b.done).length;
    $("#overview-tasks-done").textContent = `${doneBlocks} / ${todayPlan.blocks.length}`;

    const habits = state.routine.habits || [];
    const doneHabits = habits.filter((h) => h.done).length;
    const habitRate = habits.length ? Math.round((doneHabits / habits.length) * 100) : 0;
    $("#overview-habit-rate").textContent = `${habitRate}%`;

    const scored = window.ASTRA_AI.scoreFields(state.fields.profilerTraits, state.fields.profilerTags, state.fields.list);
    const topField = scored[0] || { name: "Custom Path", matchScore: 90, first90Days: "Define your first 90-day goal." };
    $("#overview-top-field").textContent = topField.name;
    $("#overview-top-field-score").textContent = `${topField.matchScore}% alignment score`;

    const mentor = state.mentors.list.find((m) => m.id === state.mentors.selectedMentorId) || state.mentors.list[0];
    if (mentor) $("#overview-mentor-name").textContent = mentor.name;

    const totalWeeklyHours = state.subjects.reduce((acc, s) => acc + (Number(s.weeklyTargetHours) || 0), 0);
    $("#overview-weekly-budget-text").textContent = `Total weekly target: ${totalWeeklyHours}h across ${state.subjects.length} subjects`;

    const barsWrap = $("#overview-subject-bars");
    barsWrap.innerHTML = "";
    state.subjects.slice(0, 6).forEach((subj) => {
      const m = getSubjectMastery(subj);
      const loggedHrs = ((subj.loggedMinutes || 0) / 60).toFixed(1);
      const row = document.createElement("div");
      row.className = "momentum-row";
      row.innerHTML = `
        <div class="momentum-top">
          <span>${subj.icon} ${escapeHtml(subj.name)} <small class="muted">(${loggedHrs}/${subj.weeklyTargetHours}h · ${subj.preferredTime || "any"})</small></span>
          <span>${m}%</span>
        </div>
        <div class="xp-bar-track"><div class="xp-bar-fill" style="width:${m}%;${subj.color ? `background:${subj.color};` : ""}"></div></div>
      `;
      row.addEventListener("click", () => {
        state.selectedSubjectId = subj.id;
        saveLocalCache();
        renderSubjects();
        switchView("subjects");
      });
      barsWrap.appendChild(row);
    });

    const pulseWrap = $("#ai-pulse-feed");
    const { current, next } = findCurrentAndNextBlock();
    const activeFocus = current || next;
    pulseWrap.innerHTML = `
      <div class="pulse-item"><strong>Clock &amp; Schedule:</strong> ${activeFocus ? `${activeFocus.time} — ${escapeHtml(activeFocus.title)}` : "All blocks completed today!"}</div>
      <div class="pulse-item"><strong>Peak Focus Window:</strong> ${state.scheduleSettings.peakStart} – ${state.scheduleSettings.peakEnd} (${state.scheduleSettings.intensity} mode)</div>
      <div class="pulse-item"><strong>Field Alignment Tip:</strong> ${escapeHtml(topField.name)}: <em>${escapeHtml(topField.first90Days)}</em></div>
    `;

    const badgesWrap = $("#badges-strip");
    badgesWrap.innerHTML = window.ASTRA_DATA.badges
      .map((b) => {
        const unlocked = state.profile.unlockedBadges.includes(b.id);
        return `<span class="achievement-pill ${unlocked ? "" : "locked"}" title="${escapeHtml(b.req)}">${b.label}</span>`;
      })
      .join("");
  }

  /* ---------------- Subject Guide Dashboard (Full CRUD + Time Settings) ---------------- */
  function renderCategoryFilters() {
    const cats = ["all", ...new Set(state.subjects.map((s) => s.category).filter(Boolean))];
    if (!cats.includes(subjectFilterCat)) subjectFilterCat = "all";
    const wrap = $("#subject-category-filters");
    wrap.innerHTML = cats
      .map((c) => `<button class="pill ${subjectFilterCat === c ? "active" : ""}" data-cat="${escapeHtml(c)}">${c === "all" ? "All" : escapeHtml(c)}</button>`)
      .join("");
    $$(".pill", wrap).forEach((p) => {
      p.addEventListener("click", () => {
        subjectFilterCat = p.dataset.cat;
        renderSubjects();
      });
    });
  }

  function renderSubjects() {
    renderCategoryFilters();
    const totalWeeklyHours = state.subjects.reduce((acc, s) => acc + (Number(s.weeklyTargetHours) || 0), 0);
    $("#subject-weekly-budget-pill").textContent = `${totalWeeklyHours}h / week allocated`;

    const grid = $("#subject-cards-grid");
    const filtered = state.subjects.filter((s) => {
      const matchCat = subjectFilterCat === "all" || s.category === subjectFilterCat;
      const q = subjectSearchTerm.toLowerCase();
      const matchText =
        !q ||
        s.name.toLowerCase().includes(q) ||
        (s.overview || "").toLowerCase().includes(q) ||
        (s.concepts || []).some((c) => c.toLowerCase().includes(q));
      return matchCat && matchText;
    });

    grid.innerHTML = "";
    filtered.forEach((subj) => {
      const mastery = getSubjectMastery(subj);
      const card = document.createElement("div");
      card.className = `subject-card ${subj.id === state.selectedSubjectId ? "selected" : ""}`;
      if (subj.color) card.style.borderTop = `3px solid ${subj.color}`;
      card.innerHTML = `
        <div class="subj-card-top">
          <span class="subj-icon">${subj.icon}</span>
          <span class="subj-cat">${escapeHtml(subj.category)} · ${subj.weeklyTargetHours}h/wk</span>
        </div>
        <h4>${escapeHtml(subj.name)}</h4>
        <p class="muted" style="font-size:0.78rem;">${escapeHtml(subj.difficulty || "")} · ⏰ ${subj.preferredTime || "any"} (${subj.sessionMins || 60}m)</p>
        <div class="xp-bar-track"><div class="xp-bar-fill" style="width:${mastery}%;${subj.color ? `background:${subj.color};` : ""}"></div></div>
        <div class="momentum-top" style="margin:0;font-size:0.78rem;">
          <span>${(subj.roadmap || []).filter((r) => r.done).length}/${(subj.roadmap || []).length} milestones</span>
          <strong>${mastery}%</strong>
        </div>
      `;
      card.addEventListener("click", () => {
        state.selectedSubjectId = subj.id;
        saveLocalCache();
        renderSubjects();
      });
      grid.appendChild(card);
    });

    const active = state.subjects.find((s) => s.id === state.selectedSubjectId) || state.subjects[0];
    if (active) renderSubjectDetail(active);
    else $("#subject-guide-detail").innerHTML = `<p class="muted">No subjects yet. Click "+ Add Subject" to create one.</p>`;
  }

  async function patchSubject(subjId, patch) {
    const idx = state.subjects.findIndex((s) => s.id === subjId);
    if (idx < 0) return;
    state.subjects[idx] = { ...state.subjects[idx], ...patch };
    saveLocalCache();
    renderSubjects();
    renderPlannerSubjectChips();
    renderOverview();
    renderSubjectSelects();
    if (backendOnline) {
      api("PATCH", `/api/subjects/${encodeURIComponent(subjId)}`, patch).catch(() => {});
    }
  }

  function renderSubjectDetail(subj) {
    const detail = $("#subject-guide-detail");
    const mastery = getSubjectMastery(subj);
    const loggedHrs = ((subj.loggedMinutes || 0) / 60).toFixed(1);

    detail.innerHTML = `
      <div class="panel-head">
        <div>
          <span class="subj-cat">${escapeHtml(subj.category)} · ${loggedHrs}h / ${subj.weeklyTargetHours}h logged</span>
          <h2 style="margin-top:6px;">${subj.icon} ${escapeHtml(subj.name)}</h2>
          <p class="muted" style="margin-top:4px;">${escapeHtml(subj.overview || "")}</p>
        </div>
        <div style="display:flex;flex-direction:column;align-items:flex-end;gap:6px;">
          <strong style="font-size:1.45rem;color:var(--accent-2);">${mastery}%</strong>
          <div class="btn-group">
            <button class="btn btn-sm btn-ghost" id="edit-subj-btn">✎ Edit</button>
            <button class="btn btn-sm btn-ghost danger-btn" id="del-subj-btn">🗑</button>
          </div>
        </div>
      </div>

      <!-- Inline Time & Priority Customizer -->
      <div class="subj-quick-controls">
        <label class="field">
          <span>Weekly Hrs</span>
          <input type="number" min="1" max="80" value="${subj.weeklyTargetHours || 6}" id="qs-hours" class="input-field input-compact" />
        </label>
        <label class="field">
          <span>Preferred Time</span>
          <select id="qs-pref" class="input-field input-compact">
            <option value="any" ${subj.preferredTime === "any" ? "selected" : ""}>Anytime</option>
            <option value="morning" ${subj.preferredTime === "morning" ? "selected" : ""}>Morning</option>
            <option value="afternoon" ${subj.preferredTime === "afternoon" ? "selected" : ""}>Afternoon</option>
            <option value="evening" ${subj.preferredTime === "evening" ? "selected" : ""}>Evening</option>
            <option value="night" ${subj.preferredTime === "night" ? "selected" : ""}>Night</option>
          </select>
        </label>
        <label class="field">
          <span>Session (m)</span>
          <input type="number" min="15" max="180" value="${subj.sessionMins || 60}" id="qs-sess" class="input-field input-compact" />
        </label>
        <label class="field">
          <span>Priority</span>
          <select id="qs-prio" class="input-field input-compact">
            <option value="high" ${subj.priority === "high" ? "selected" : ""}>High</option>
            <option value="medium" ${subj.priority === "medium" ? "selected" : ""}>Medium</option>
            <option value="low" ${subj.priority === "low" ? "selected" : ""}>Low</option>
          </select>
        </label>
      </div>

      <div class="guide-section">
        <div class="panel-head" style="margin-bottom:8px;">
          <h4 style="margin:0;">Interactive Mastery Roadmap</h4>
          <span class="muted" style="font-size:0.74rem;">Check, reorder, edit or add milestones</span>
        </div>
        <div id="subj-roadmap-list"></div>
        <form id="add-milestone-form" class="inline-form" style="margin-top:10px;margin-bottom:0;">
          <input type="text" id="new-milestone-text" class="input-field input-compact" placeholder="Add milestone..." required />
          <input type="number" id="new-milestone-mins" class="input-field input-compact" value="60" min="10" max="600" style="width:76px;" title="Est mins" />
          <button type="submit" class="btn btn-sm btn-primary">+</button>
        </form>
      </div>

      <div class="guide-section">
        <h4 style="margin-bottom:8px;">Core Concepts &amp; Mental Models</h4>
        <div class="concept-tags" id="subj-concepts-wrap"></div>
        <form id="add-concept-form" class="inline-form" style="margin-top:10px;margin-bottom:0;">
          <input type="text" id="new-concept-text" class="input-field input-compact" placeholder="Add concept tag..." required />
          <button type="submit" class="btn btn-sm btn-ghost">+ Tag</button>
        </form>
      </div>

      <div class="guide-section">
        <h4 style="margin-bottom:6px;">Common Pitfall to Avoid</h4>
        <p style="font-size:0.86rem;">⚠️ ${escapeHtml(subj.pitfall || "None set")}</p>
      </div>

      <div class="guide-section">
        <h4 style="margin-bottom:8px;">Curated Resources</h4>
        <div id="subj-resources-wrap"></div>
        <form id="add-resource-form" class="inline-form" style="margin-top:10px;margin-bottom:0;">
          <input type="text" id="new-res-title" class="input-field input-compact" placeholder="Resource title..." required />
          <input type="url" id="new-res-url" class="input-field input-compact" placeholder="https://... (optional)" />
          <button type="submit" class="btn btn-sm btn-ghost">+</button>
        </form>
      </div>

      <div class="hero-actions">
        <button class="btn btn-glow" id="ask-mentor-subj-btn">❖ Ask Mentor</button>
        <button class="btn btn-primary" id="start-subj-timer-btn">▶ Start ${subj.sessionMins || 60}m Focus</button>
        <button class="btn btn-ghost" id="plan-subj-btn">◷ Add to Planner</button>
      </div>
    `;

    // Quick controls
    $("#qs-hours", detail).addEventListener("change", (e) => patchSubject(subj.id, { weeklyTargetHours: Number(e.target.value) || 6 }));
    $("#qs-pref", detail).addEventListener("change", (e) => patchSubject(subj.id, { preferredTime: e.target.value }));
    $("#qs-sess", detail).addEventListener("change", (e) => patchSubject(subj.id, { sessionMins: Number(e.target.value) || 60 }));
    $("#qs-prio", detail).addEventListener("change", (e) => patchSubject(subj.id, { priority: e.target.value }));

    $("#edit-subj-btn", detail).addEventListener("click", () => openSubjectModal(subj));
    $("#del-subj-btn", detail).addEventListener("click", async () => {
      if (state.subjects.length <= 1) return showToast("Keep at least 1 subject.");
      if (!confirm(`Delete subject "${subj.name}"?`)) return;
      state.subjects = state.subjects.filter((s) => s.id !== subj.id);
      state.planner.selectedSubjectIds = state.planner.selectedSubjectIds.filter((x) => x !== subj.id);
      state.selectedSubjectId = state.subjects[0]?.id || "";
      saveLocalCache();
      renderSubjects();
      renderPlannerSubjectChips();
      renderSubjectSelects();
      renderOverview();
      if (backendOnline) {
        api("DELETE", `/api/subjects/${encodeURIComponent(subj.id)}`).catch(() => {});
      }
      showToast(`Deleted ${subj.name}`);
    });

    // Roadmap list
    const listEl = $("#subj-roadmap-list", detail);
    (subj.roadmap || []).forEach((item, idx) => {
      const row = document.createElement("div");
      row.className = "roadmap-row-wrap";
      row.innerHTML = `
        <label class="roadmap-row-left ${item.done ? "done" : ""}">
          <input type="checkbox" ${item.done ? "checked" : ""} />
          <span>${escapeHtml(item.text)} <small class="muted">(${item.estMins || 60}m)</small></span>
        </label>
        <div class="roadmap-row-actions">
          <button type="button" class="icon-btn rm-up" title="Move up">↑</button>
          <button type="button" class="icon-btn rm-edit" title="Edit">✎</button>
          <button type="button" class="icon-btn rm-del" title="Delete">✕</button>
        </div>
      `;
      $("input", row).addEventListener("change", () => {
        const nextRoadmap = clone(subj.roadmap);
        nextRoadmap[idx].done = !nextRoadmap[idx].done;
        patchSubject(subj.id, { roadmap: nextRoadmap });
        if (nextRoadmap[idx].done) {
          const totalDone = state.subjects.reduce((a, s) => a + (s.roadmap || []).filter((r) => r.done).length, 0);
          addXP(20, totalDone >= 3 ? "scholar" : null);
          showToast("Milestone completed! +20 XP");
        }
      });
      $(".rm-up", row).addEventListener("click", () => {
        if (idx === 0) return;
        const nextRoadmap = clone(subj.roadmap);
        [nextRoadmap[idx - 1], nextRoadmap[idx]] = [nextRoadmap[idx], nextRoadmap[idx - 1]];
        patchSubject(subj.id, { roadmap: nextRoadmap });
      });
      $(".rm-edit", row).addEventListener("click", () => {
        const updated = prompt("Edit milestone:", item.text);
        if (updated === null || !updated.trim()) return;
        const nextRoadmap = clone(subj.roadmap);
        nextRoadmap[idx].text = updated.trim();
        patchSubject(subj.id, { roadmap: nextRoadmap });
      });
      $(".rm-del", row).addEventListener("click", () => {
        const nextRoadmap = subj.roadmap.filter((_, i) => i !== idx);
        patchSubject(subj.id, { roadmap: nextRoadmap });
      });
      listEl.appendChild(row);
    });

    $("#add-milestone-form", detail).addEventListener("submit", (e) => {
      e.preventDefault();
      const text = $("#new-milestone-text", detail).value.trim();
      const estMins = Number($("#new-milestone-mins", detail).value) || 60;
      if (!text) return;
      const nextRoadmap = [...(subj.roadmap || []), { id: "ms_" + Date.now(), text, done: false, estMins }];
      patchSubject(subj.id, { roadmap: nextRoadmap });
    });

    // Concepts
    const conceptsWrap = $("#subj-concepts-wrap", detail);
    (subj.concepts || []).forEach((c, idx) => {
      const span = document.createElement("span");
      span.className = "tag-removable";
      span.innerHTML = `${escapeHtml(c)} <button type="button" class="tag-remove-x" title="Remove">×</button>`;
      $(".tag-remove-x", span).addEventListener("click", () => {
        const nextConcepts = subj.concepts.filter((_, i) => i !== idx);
        patchSubject(subj.id, { concepts: nextConcepts });
      });
      conceptsWrap.appendChild(span);
    });
    $("#add-concept-form", detail).addEventListener("submit", (e) => {
      e.preventDefault();
      const val = $("#new-concept-text", detail).value.trim();
      if (!val) return;
      patchSubject(subj.id, { concepts: [...(subj.concepts || []), val] });
    });

    // Resources
    const resWrap = $("#subj-resources-wrap", detail);
    (subj.resources || []).forEach((r, idx) => {
      const item = typeof r === "string" ? { title: r, url: "" } : r;
      const row = document.createElement("div");
      row.className = "resource-row";
      row.innerHTML = `
        <span>${item.url ? `<a href="${escapeHtml(item.url)}" target="_blank" rel="noopener">🔗 ${escapeHtml(item.title)}</a>` : `📘 ${escapeHtml(item.title)}`}</span>
        <button type="button" class="tag-remove-x" title="Remove">✕</button>
      `;
      $(".tag-remove-x", row).addEventListener("click", () => {
        const nextRes = subj.resources.filter((_, i) => i !== idx);
        patchSubject(subj.id, { resources: nextRes });
      });
      resWrap.appendChild(row);
    });
    $("#add-resource-form", detail).addEventListener("submit", (e) => {
      e.preventDefault();
      const title = $("#new-res-title", detail).value.trim();
      const url = $("#new-res-url", detail).value.trim();
      if (!title) return;
      patchSubject(subj.id, { resources: [...(subj.resources || []), { title, url }] });
    });

    $("#ask-mentor-subj-btn", detail).addEventListener("click", () => {
      switchView("mentors");
      sendMentorMessage(`Create a time-boxed weekly study plan for ${subj.name} (${subj.weeklyTargetHours}h/wk, ${subj.preferredTime} slot) focusing on ${subj.concepts?.[0] || "foundations"}.`);
    });

    $("#start-subj-timer-btn", detail).addEventListener("click", () => {
      state.routine.timerSubjectId = subj.id;
      setTimerMinutes(subj.sessionMins || 60, `${subj.icon} ${subj.name}`);
      switchView("routine");
      showToast(`Timer ready: ${subj.sessionMins || 60}m for ${subj.name}`);
    });

    $("#plan-subj-btn", detail).addEventListener("click", () => {
      if (!state.planner.selectedSubjectIds.includes(subj.id)) {
        state.planner.selectedSubjectIds.push(subj.id);
      }
      saveLocalCache();
      renderPlannerSubjectChips();
      switchView("planner");
      showToast(`${subj.name} added to Planner focus list!`);
    });
  }

  function openSubjectModal(subj = null) {
    $("#subject-modal-title").textContent = subj ? `Edit ${subj.name}` : "Add Custom Subject";
    $("#subj-edit-id").value = subj ? subj.id : "";
    $("#subj-name").value = subj ? subj.name : "";
    $("#subj-icon").value = subj ? subj.icon : "⚛️";
    $("#subj-cat").value = subj ? subj.category : "STEM";
    $("#subj-difficulty").value = subj ? subj.difficulty : "Custom Roadmap";
    $("#subj-hours").value = subj ? subj.weeklyTargetHours : 6;
    $("#subj-session-mins").value = subj ? subj.sessionMins || 60 : 60;
    $("#subj-priority").value = subj ? subj.priority || "medium" : "medium";
    $("#subj-pref-time").value = subj ? subj.preferredTime || "any" : "any";
    $("#subj-color").value = subj && subj.color ? subj.color : "#8b5cf6";
    $("#subj-desc").value = subj ? subj.overview : "";
    $("#subj-pitfall").value = subj ? subj.pitfall : "Passive reading without practice.";
    $("#subject-modal").classList.remove("hidden");
  }

  /* ---------------- AI Day Planner (Time-Aware + Commitments + Block Edit) ---------------- */
  function renderPlannerSubjectChips() {
    const wrap = $("#plan-subject-chips");
    if (!wrap) return;
    wrap.innerHTML = "";
    state.subjects.forEach((s) => {
      const active = state.planner.selectedSubjectIds.includes(s.id);
      const chip = document.createElement("button");
      chip.type = "button";
      chip.className = `chip ${active ? "active" : ""}`;
      chip.textContent = `${s.icon} ${s.name}`;
      chip.addEventListener("click", () => {
        const idx = state.planner.selectedSubjectIds.indexOf(s.id);
        if (idx >= 0) state.planner.selectedSubjectIds.splice(idx, 1);
        else state.planner.selectedSubjectIds.push(s.id);
        saveLocalCache();
        renderPlannerSubjectChips();
        if (backendOnline) {
          api("PUT", `/api/planner/${encodeURIComponent(getActiveDate())}`, {
            selectedSubjectIds: state.planner.selectedSubjectIds
          }).catch(() => {});
        }
      });
      wrap.appendChild(chip);
    });
  }

  function renderCommitmentsList() {
    const wrap = $("#commitments-list");
    if (!wrap) return;
    const list = state.scheduleSettings.fixedCommitments || [];
    if (!list.length) {
      wrap.innerHTML = `<p class="muted" style="font-size:0.78rem;">No fixed commitments yet. Add classes, work shifts, or meals.</p>`;
      return;
    }
    wrap.innerHTML = "";
    list.forEach((fc) => {
      const row = document.createElement("div");
      row.className = `commitment-row ${fc.enabled === false ? "disabled" : ""}`;
      row.innerHTML = `
        <div>
          <strong>${escapeHtml(fc.title)}</strong>
          <div class="muted" style="font-size:0.72rem;">${fc.start}–${fc.end} · ${(fc.days || []).join(",")}</div>
        </div>
        <div class="btn-group">
          <button type="button" class="icon-btn comm-toggle" title="Enable/Disable">${fc.enabled === false ? "○" : "●"}</button>
          <button type="button" class="icon-btn comm-edit" title="Edit">✎</button>
          <button type="button" class="icon-btn comm-del" title="Delete">✕</button>
        </div>
      `;
      $(".comm-toggle", row).addEventListener("click", async () => {
        fc.enabled = fc.enabled === false ? true : false;
        saveLocalCache();
        renderCommitmentsList();
        if (backendOnline) api("PATCH", `/api/commitments/${encodeURIComponent(fc.id)}`, { enabled: fc.enabled }).catch(() => {});
      });
      $(".comm-edit", row).addEventListener("click", () => openCommitmentModal(fc));
      $(".comm-del", row).addEventListener("click", async () => {
        state.scheduleSettings.fixedCommitments = state.scheduleSettings.fixedCommitments.filter((x) => x.id !== fc.id);
        saveLocalCache();
        renderCommitmentsList();
        if (backendOnline) api("DELETE", `/api/commitments/${encodeURIComponent(fc.id)}`).catch(() => {});
      });
      wrap.appendChild(row);
    });
  }

  function renderDayPlan() {
    const dateStr = getActiveDate();
    const weekday = window.ASTRA_AI.getWeekdayFromDate(dateStr);
    const plan = getActivePlan(dateStr);
    const goal = state.planner.goalByDate[dateStr] || "";

    $("#plan-date").value = dateStr;
    $("#plan-today-btn").classList.toggle("active", dateStr === todayISO(0));
    $("#plan-tomorrow-btn").classList.toggle("active", dateStr === todayISO(1));

    $("#plan-wake").value = state.scheduleSettings.wake;
    $("#plan-sleep").value = state.scheduleSettings.sleep;
    $("#plan-peak-start").value = state.scheduleSettings.peakStart;
    $("#plan-peak-end").value = state.scheduleSettings.peakEnd;
    $("#plan-chronotype").value = state.scheduleSettings.chronotype;
    $("#plan-intensity").value = state.scheduleSettings.intensity;
    $("#plan-break-mins").value = state.scheduleSettings.breakLengthMins || 15;
    $("#plan-include-routine").checked = state.scheduleSettings.includeRoutineInPlan !== false;
    $("#plan-goal").value = goal;

    renderPlannerSubjectChips();
    renderCommitmentsList();

    $("#planner-timeline-title").textContent = `${dateStr === todayISO() ? "Today's" : dateStr} Timeline (${weekday})`;
    $("#planner-summary-text").textContent = `${plan.blocks.length} blocks · Wake ${state.scheduleSettings.wake} to Sleep ${state.scheduleSettings.sleep}`;
    $("#ai-plan-rationale").innerHTML = `<strong>✦ AI Scheduling Rationale:</strong> ${escapeHtml(plan.rationale || "")}`;

    const total = plan.blocks.length;
    const done = plan.blocks.filter((b) => b.done).length;
    const pct = total ? Math.round((done / total) * 100) : 0;
    $("#planner-progress-label").textContent = `${pct}% Complete (${done}/${total})`;
    $("#planner-progress-bar").style.width = `${pct}%`;

    const nowMin = window.ASTRA_AI.timeToMinutes(currentHHMM());
    const isToday = dateStr === todayISO();

    const list = $("#timeline-list");
    list.innerHTML = "";
    plan.blocks.forEach((blk, idx) => {
      const start = window.ASTRA_AI.timeToMinutes(blk.time);
      const end = start + (Number(blk.duration) || 30);
      const isCurrent = isToday && !blk.done && nowMin >= start && nowMin < end;

      const row = document.createElement("div");
      row.className = `timeline-block type-${blk.type} ${blk.done ? "done" : ""} ${isCurrent ? "is-current-block" : ""}`;
      row.style.animationDelay = `${idx * 30}ms`;
      row.innerHTML = `
        <div class="block-time">${blk.time}<div class="muted" style="font-size:0.7rem;">${blk.duration}m</div></div>
        <div>
          <div class="block-title">${isCurrent ? "● " : ""}${escapeHtml(blk.title)}</div>
          <div class="block-meta">${escapeHtml(blk.tag || blk.type)}</div>
        </div>
        <div class="block-actions">
          <button class="icon-btn start-blk-timer" title="Load in Focus Timer">▶</button>
          <button class="icon-btn edit-blk" title="Edit block">✎</button>
          <button class="btn btn-sm ${blk.done ? "btn-ghost" : "btn-primary"} toggle-blk">${blk.done ? "✓" : "Done"}</button>
          <button class="icon-btn del-blk" title="Remove">✕</button>
        </div>
      `;
      $(".start-blk-timer", row).addEventListener("click", () => loadTimerFromBlock(blk));
      $(".edit-blk", row).addEventListener("click", () => openBlockModal(blk));
      $(".toggle-blk", row).addEventListener("click", () => toggleBlockDone(dateStr, blk.id));
      $(".del-blk", row).addEventListener("click", async () => {
        plan.blocks = plan.blocks.filter((x) => x.id !== blk.id);
        saveLocalCache();
        renderDayPlan();
        renderOverview();
        if (backendOnline) {
          api("DELETE", `/api/planner/${encodeURIComponent(dateStr)}/blocks/${encodeURIComponent(blk.id)}`).catch(() => {});
        }
      });
      list.appendChild(row);
    });
  }

  async function creditStudyReward(amountINR, coins, label) {
    if (!state.earning) return;
    state.earning.walletBalanceINR = (state.earning.walletBalanceINR || 0) + amountINR;
    state.earning.totalEarnedINR = (state.earning.totalEarnedINR || 0) + amountINR;
    state.earning.cashbackTowardProINR = Math.min(99, (state.earning.cashbackTowardProINR || 0) + amountINR);
    state.earning.astraCoins = (state.earning.astraCoins || 0) + coins;
    state.earning.transactions = [
      { id: "tx_" + Date.now(), label, amountINR, coins, type: "credit", ts: new Date().toISOString() },
      ...(state.earning.transactions || [])
    ].slice(0, 30);
    saveLocalCache();
    if (state.profile.activeView === "earning") renderEarningLab();
    if (backendOnline) {
      api("POST", "/api/earning/reward", { amountINR, coins, label }).catch(() => {});
    }
  }

  async function toggleBlockDone(dateStr, blockId) {
    const plan = getActivePlan(dateStr);
    const blk = plan.blocks.find((b) => b.id === blockId);
    if (!blk) return;
    blk.done = !blk.done;
    if (blk.done) {
      addXP(15);
      creditStudyReward(2, 10, `Block Done: ${blk.title.slice(0, 26)}`);
      if (plan.blocks.every((b) => b.done)) {
        launchConfetti();
        creditStudyReward(10, 40, "100% Daily Plan Streak Bonus!");
        showToast("All blocks completed! +₹10 Streak Cashback!");
      }
    }
    saveLocalCache();
    renderDayPlan();
    renderOverview();
    if (backendOnline) {
      api("PATCH", `/api/planner/${encodeURIComponent(dateStr)}/blocks/${encodeURIComponent(blockId)}`, { done: blk.done }).catch(() => {});
    }
  }

  async function triggerPlanGeneration(dateStr = getActiveDate(), fromNow = false) {
    state.planner.activeDate = dateStr;
    state.scheduleSettings = {
      ...state.scheduleSettings,
      wake: $("#plan-wake").value,
      sleep: $("#plan-sleep").value,
      peakStart: $("#plan-peak-start").value,
      peakEnd: $("#plan-peak-end").value,
      chronotype: $("#plan-chronotype").value,
      intensity: $("#plan-intensity").value,
      breakLengthMins: Number($("#plan-break-mins").value) || 15,
      includeRoutineInPlan: $("#plan-include-routine").checked
    };
    const goal = $("#plan-goal").value.trim() || "Deep mastery sprint";
    state.planner.goalByDate[dateStr] = goal;

    const nowTime = currentHHMM();
    if (backendOnline) {
      try {
        const res = await api("POST", `/api/planner/${encodeURIComponent(dateStr)}/generate`, {
          scheduleSettings: state.scheduleSettings,
          selectedSubjectIds: state.planner.selectedSubjectIds,
          goal,
          fromNow,
          currentTime: nowTime,
          useGeminiRationale: true
        });
        state.planner = res.planner;
      } catch {
        const subs = state.subjects.filter((s) => state.planner.selectedSubjectIds.includes(s.id));
        state.planner.plansByDate[dateStr] = window.ASTRA_AI.generateDayPlan({
          ...state.scheduleSettings,
          goal,
          subjects: subs,
          habits: state.routine.habits,
          dateStr,
          fromNow,
          currentTime: nowTime
        });
      }
    } else {
      const subs = state.subjects.filter((s) => state.planner.selectedSubjectIds.includes(s.id));
      state.planner.plansByDate[dateStr] = window.ASTRA_AI.generateDayPlan({
        ...state.scheduleSettings,
        goal,
        subjects: subs,
        habits: state.routine.habits,
        dateStr,
        fromNow,
        currentTime: nowTime
      });
    }

    addXP(20, "planner");
    saveLocalCache();
    renderDayPlan();
    renderOverview();
    showToast(fromNow ? `Replanned remaining day from ${nowTime}!` : `Day Plan generated for ${dateStr}!`);
  }

  function openBlockModal(blk) {
    $("#blk-edit-id").value = blk.id;
    $("#blk-edit-title").value = blk.title;
    $("#blk-edit-time").value = blk.time;
    $("#blk-edit-duration").value = blk.duration;
    $("#blk-edit-type").value = blk.type || "deep";
    $("#blk-edit-tag").value = blk.tag || "";
    $("#blk-edit-subject").value = blk.subjectId || "";
    $("#block-modal").classList.remove("hidden");
  }

  function openCommitmentModal(fc = null) {
    $("#commitment-modal-title").textContent = fc ? "Edit Fixed Commitment" : "Add Fixed Busy Slot";
    $("#comm-edit-id").value = fc ? fc.id : "";
    $("#comm-title").value = fc ? fc.title : "";
    $("#comm-start").value = fc ? fc.start : "09:00";
    $("#comm-end").value = fc ? fc.end : "12:00";
    $("#comm-cat").value = fc ? fc.category : "Class/Work";
    renderWeekdayPicker("#comm-days-picker", fc ? fc.days : ["Mon", "Tue", "Wed", "Thu", "Fri"]);
    $("#commitment-modal").classList.remove("hidden");
  }

  /* ---------------- Routine & Focus Studio ---------------- */
  function renderProtocolSelect() {
    const sel = $("#routine-template-select");
    if (!sel) return;
    const protos = state.routine.protocols || {};
    sel.innerHTML = Object.values(protos)
      .map((p) => `<option value="${escapeHtml(p.id)}">${escapeHtml(p.name)}</option>`)
      .join("");
    sel.value = state.routine.activeProtocolId || "scholar";
    const isBuiltIn = ["scholar", "athlete", "calm"].includes(sel.value);
    $("#delete-protocol-btn").classList.toggle("hidden", isBuiltIn);
  }

  function renderRoutine() {
    renderProtocolSelect();
    const list = $("#habit-list");
    list.innerHTML = "";
    const habits = state.routine.habits || [];

    habits.forEach((h) => {
      const subj = state.subjects.find((s) => s.id === h.subjectId);
      const item = document.createElement("div");
      item.className = `habit-item-rich ${h.done ? "checked" : ""}`;
      item.innerHTML = `
        <div style="display:flex;align-items:flex-start;gap:10px;flex:1;">
          <input type="checkbox" ${h.done ? "checked" : ""} style="margin-top:4px;cursor:pointer;" />
          <div>
            <div class="habit-name" style="font-size:0.88rem;font-weight:600;cursor:pointer;">${escapeHtml(h.text)}</div>
            <div class="habit-meta-line">
              <span class="habit-time-badge">⏰ ${h.time || "08:00"} (${h.duration || 20}m)</span>
              <span>· ${(h.days || WEEKDAYS).join(",")}</span>
              ${subj ? `<span>· ${subj.icon} ${escapeHtml(subj.name)}</span>` : ""}
            </div>
          </div>
        </div>
        <div class="btn-group">
          <span class="subj-cat">🔥 ${h.streak || 0}d</span>
          <button type="button" class="icon-btn hab-edit" title="Edit time & details">✎</button>
          <button type="button" class="icon-btn hab-del" title="Delete">✕</button>
        </div>
      `;

      const toggleHabit = () => {
        h.done = !h.done;
        if (h.done) {
          h.streak = (h.streak || 0) + 1;
          addXP(10, "focus");
        } else {
          h.streak = Math.max(0, (h.streak || 1) - 1);
        }
        saveLocalCache();
        renderRoutine();
        renderOverview();
        if (backendOnline) {
          api("PATCH", `/api/routine/habits/${encodeURIComponent(h.id)}`, { done: h.done, streak: h.streak }).catch(() => {});
        }
      };

      $("input", item).addEventListener("change", toggleHabit);
      $(".habit-name", item).addEventListener("click", toggleHabit);
      $(".hab-edit", item).addEventListener("click", () => openHabitModal(h));
      $(".hab-del", item).addEventListener("click", () => {
        state.routine.habits = state.routine.habits.filter((x) => x.id !== h.id);
        saveLocalCache();
        renderRoutine();
        renderOverview();
        if (backendOnline) {
          api("DELETE", `/api/routine/habits/${encodeURIComponent(h.id)}`).catch(() => {});
        }
      });
      list.appendChild(item);
    });

    const days = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Today"];
    const doneCount = habits.filter((h) => h.done).length;
    state.routine.heatmap[6] = doneCount >= 4 ? 3 : doneCount >= 2 ? 2 : doneCount >= 1 ? 1 : 0;
    $("#heatmap-grid").innerHTML = state.routine.heatmap.map((lvl, i) => `<div class="heat-cell lvl-${lvl}">${days[i]}</div>`).join("");
    $("#routine-coach-output").innerHTML = window.ASTRA_AI.analyzeRoutine("", state);
  }

  function openHabitModal(habit = null) {
    $("#habit-modal-title").textContent = habit ? "Customize Timed Habit" : "Add Timed Routine Habit";
    $("#habit-edit-id").value = habit ? habit.id : "";
    $("#habit-text").value = habit ? habit.text : "";
    $("#habit-time").value = habit ? habit.time || "08:00" : "08:00";
    $("#habit-duration").value = habit ? habit.duration || 30 : 30;
    $("#habit-phase").value = habit ? habit.phase || "morning" : "morning";
    $("#habit-subject").value = habit ? habit.subjectId || "" : "";
    renderWeekdayPicker("#habit-days-picker", habit ? habit.days : WEEKDAYS);
    $("#habit-modal").classList.remove("hidden");
  }

  function renderWeekdayPicker(containerSel, activeDays = WEEKDAYS) {
    const wrap = $(containerSel);
    wrap.innerHTML = WEEKDAYS.map(
      (d) => `<button type="button" class="day-chip ${activeDays.includes(d) ? "active" : ""}" data-day="${d}">${d}</button>`
    ).join("");
    $$(".day-chip", wrap).forEach((btn) => {
      btn.addEventListener("click", () => btn.classList.toggle("active"));
    });
  }

  function getSelectedDays(containerSel) {
    const days = $$(".day-chip.active", $(containerSel)).map((b) => b.dataset.day);
    return days.length ? days : [...WEEKDAYS];
  }

  /* ---------------- Focus Timer ---------------- */
  function setTimerMinutes(mins, label = "Ready for Deep Work") {
    clearInterval(timerInterval);
    timerRunning = false;
    timerTotalSec = Math.max(1, Number(mins) || 25) * 60;
    timerRemainSec = timerTotalSec;
    $("#timer-start-btn").textContent = "▶ Start Focus";
    $("#timer-state-label").textContent = label;
    $("#timer-custom-mins").value = Math.round(timerTotalSec / 60);
    updateTimerUI();
  }

  function loadTimerFromBlock(blk, overrideMins = null) {
    if (blk.subjectId) {
      state.routine.timerSubjectId = blk.subjectId;
      $("#timer-subject-select").value = blk.subjectId;
    }
    setTimerMinutes(overrideMins || blk.duration || 25, blk.title.slice(0, 32));
    switchView("routine");
    showToast(`Loaded "${blk.title}" into Focus Timer!`);
  }

  function updateTimerUI() {
    const mins = Math.floor(timerRemainSec / 60);
    const secs = timerRemainSec % 60;
    $("#timer-clock").textContent = `${String(mins).padStart(2, "0")}:${String(secs).padStart(2, "0")}`;
    const circ = 590;
    const progress = timerTotalSec ? (timerTotalSec - timerRemainSec) / timerTotalSec : 0;
    $("#timer-ring-fg").style.strokeDashoffset = circ * progress;
  }

  function stopFocusAudio() {
    activeSoundNodes.forEach((n) => {
      try {
        n.stop?.();
        n.disconnect?.();
      } catch {}
    });
    activeSoundNodes = [];
  }

  function startFocusAudio(mode) {
    stopFocusAudio();
    if (mode === "off") return;
    const AudioContext = window.AudioContext || window.webkitAudioContext;
    if (!AudioContext) return;
    if (!audioCtx) audioCtx = new AudioContext();
    if (audioCtx.state === "suspended") audioCtx.resume();

    const masterGain = audioCtx.createGain();
    masterGain.gain.value = 0.08;
    masterGain.connect(audioCtx.destination);
    activeSoundNodes.push(masterGain);

    if (mode === "binaural") {
      const oscL = audioCtx.createOscillator();
      const oscR = audioCtx.createOscillator();
      oscL.frequency.value = 210;
      oscR.frequency.value = 220;
      oscL.connect(masterGain);
      oscR.connect(masterGain);
      oscL.start();
      oscR.start();
      activeSoundNodes.push(oscL, oscR);
    } else {
      const bufferSize = audioCtx.sampleRate * 2;
      const buffer = audioCtx.createBuffer(1, bufferSize, audioCtx.sampleRate);
      const data = buffer.getChannelData(0);
      let lastOut = 0;
      for (let i = 0; i < bufferSize; i++) {
        const white = Math.random() * 2 - 1;
        lastOut = (lastOut + 0.02 * white) / 1.02;
        data[i] = mode === "brown" ? lastOut * 3.5 : white * 0.35;
      }
      const noise = audioCtx.createBufferSource();
      noise.buffer = buffer;
      noise.loop = true;
      const filter = audioCtx.createBiquadFilter();
      filter.type = "lowpass";
      filter.frequency.value = mode === "rain" ? 1100 : 320;
      noise.connect(filter);
      filter.connect(masterGain);
      noise.start();
      activeSoundNodes.push(noise, filter);
    }
  }

  /* ---------------- Mentor Hub (Customizable + Server Chat) ---------------- */
  function renderMentors() {
    const list = $("#mentor-list");
    list.innerHTML = "";
    state.mentors.list.forEach((m) => {
      const card = document.createElement("div");
      card.className = `mentor-card ${m.id === state.mentors.selectedMentorId ? "active" : ""}`;
      card.innerHTML = `
        <div class="mentor-avatar">${m.avatar}</div>
        <div>
          <strong style="font-size:0.88rem;display:block;">${escapeHtml(m.name)}</strong>
          <span class="muted" style="font-size:0.75rem;">${escapeHtml(m.specialty)}</span>
        </div>
      `;
      card.addEventListener("click", () => {
        state.mentors.selectedMentorId = m.id;
        saveLocalCache();
        renderMentors();
        renderOverview();
      });
      list.appendChild(card);
    });

    const active = state.mentors.list.find((m) => m.id === state.mentors.selectedMentorId) || state.mentors.list[0];
    if (!active) return;

    $("#mentor-chat-header").innerHTML = `
      <div style="display:flex;align-items:center;gap:12px;">
        <div class="mentor-avatar">${active.avatar}</div>
        <div>
          <strong>${escapeHtml(active.name)}</strong>
          <div class="muted" style="font-size:0.78rem;">${escapeHtml(active.role)} · ${escapeHtml(active.style)}</div>
        </div>
      </div>
      <span class="subj-cat">● Online</span>
    `;

    const promptsWrap = $("#mentor-quick-prompts");
    promptsWrap.innerHTML = "";
    (active.prompts || []).forEach((p) => {
      const btn = document.createElement("button");
      btn.className = "pill";
      btn.textContent = p;
      btn.addEventListener("click", () => sendMentorMessage(p));
      promptsWrap.appendChild(btn);
    });

    const msgsWrap = $("#mentor-chat-messages");
    msgsWrap.innerHTML = "";
    const msgs = state.mentors.chats[active.id] || [{ sender: "ai", text: active.greeting }];
    msgs.forEach((msg) => {
      const b = document.createElement("div");
      b.className = `chat-bubble ${msg.sender}`;
      b.innerHTML = msg.sender === "user" ? escapeHtml(msg.text) : msg.text;
      msgsWrap.appendChild(b);
    });
    msgsWrap.scrollTop = msgsWrap.scrollHeight;

    $("#mentor-playbook-box").innerHTML = (active.playbook || []).map((tip) => `<div class="pulse-item">✦ ${escapeHtml(tip)}</div>`).join("");

    $("#booked-sessions-list").innerHTML = state.mentors.bookedSessions.length
      ? state.mentors.bookedSessions
          .map(
            (s) => `
          <div class="session-pill" style="display:flex;justify-content:space-between;align-items:center;gap:8px;">
            <div><strong>${escapeHtml(s.mentor)}</strong><div class="muted">${escapeHtml(s.slot)}</div></div>
            <button type="button" class="icon-btn del-sess-btn" data-sess-id="${escapeHtml(s.id)}">✕</button>
          </div>`
          )
          .join("")
      : `<p class="muted">No 1-on-1 slots scheduled yet.</p>`;

    $$(".del-sess-btn", $("#booked-sessions-list")).forEach((btn) => {
      btn.addEventListener("click", () => {
        const sid = btn.dataset.sessId;
        state.mentors.bookedSessions = state.mentors.bookedSessions.filter((x) => x.id !== sid);
        saveLocalCache();
        renderMentors();
        if (backendOnline) api("DELETE", `/api/mentors/sessions/${encodeURIComponent(sid)}`).catch(() => {});
      });
    });
  }

  async function sendMentorMessage(text) {
    const active = state.mentors.list.find((m) => m.id === state.mentors.selectedMentorId) || state.mentors.list[0];
    if (!active) return;
    if (!state.mentors.chats[active.id]) state.mentors.chats[active.id] = [];
    state.mentors.chats[active.id].push({ sender: "user", text, ts: Date.now() });
    saveLocalCache();
    renderMentors();

    const msgsWrap = $("#mentor-chat-messages");
    const typing = document.createElement("div");
    typing.className = "chat-bubble ai";
    typing.innerHTML = `<div class="typing-dots"><span></span><span></span><span></span></div>`;
    msgsWrap.appendChild(typing);
    msgsWrap.scrollTop = msgsWrap.scrollHeight;

    let reply = "";
    if (backendOnline) {
      try {
        const res = await api("POST", `/api/mentors/${encodeURIComponent(active.id)}/chat`, { message: text });
        typing.remove();
        state.mentors.chats[active.id] = res.chat;
        if (res.profile) state.profile = res.profile;
        saveLocalCache();
        renderUserLevel();
        renderMentors();
        renderOverview();
        return;
      } catch {}
    }

    await new Promise((r) => setTimeout(r, 320));
    reply = await window.ASTRA_AI.getMentorReply(active, text, state);
    typing.remove();
    state.mentors.chats[active.id].push({ sender: "ai", text: reply, ts: Date.now() });
    addXP(15, "mentor");
    saveLocalCache();
    renderMentors();
  }

  function openMentorModal(mentor = null) {
    $("#mentor-modal-title").textContent = mentor ? `Customize ${mentor.name}` : "Create Custom AI Mentor";
    $("#mentor-edit-id").value = mentor ? mentor.id : "";
    $("#mentor-name-inp").value = mentor ? mentor.name : "";
    $("#mentor-avatar-inp").value = mentor ? mentor.avatar : "🧠";
    $("#mentor-role-inp").value = mentor ? mentor.role : "";
    $("#mentor-spec-inp").value = mentor ? mentor.specialty : "";
    $("#mentor-style-inp").value = mentor ? mentor.style : "Direct, tactical, time-aware";
    $("#mentor-playbook-inp").value = mentor ? (mentor.playbook || []).join("\n") : "Protect peak hours.\nShip measurable progress daily.";
    $("#delete-mentor-btn").classList.toggle("hidden", !mentor || state.mentors.list.length <= 1);
    $("#mentor-modal").classList.remove("hidden");
  }

  /* ---------------- AI Field & Career Finder ---------------- */
  function drawRadarChart() {
    const canvas = $("#field-radar-canvas");
    if (!canvas) return;
    const ctx = canvas.getContext("2d");
    const w = canvas.width;
    const h = canvas.height;
    const cx = w / 2;
    const cy = h / 2;
    const radius = 104;
    ctx.clearRect(0, 0, w, h);

    const labels = ["Analytical", "Creative", "Building", "People", "Theory"];
    const keys = ["analytical", "creative", "building", "people", "theory"];
    const angleStep = (Math.PI * 2) / labels.length;

    const styles = getComputedStyle(document.documentElement);
    const accent1 = styles.getPropertyValue("--accent-1").trim() || "#8b5cf6";
    const accent2 = styles.getPropertyValue("--accent-2").trim() || "#06b6d4";
    const textCol = styles.getPropertyValue("--text-secondary").trim() || "#a2acc9";

    ctx.strokeStyle = "rgba(148, 163, 184, 0.22)";
    ctx.lineWidth = 1;
    [0.25, 0.5, 0.75, 1].forEach((scale) => {
      ctx.beginPath();
      labels.forEach((_, i) => {
        const a = -Math.PI / 2 + i * angleStep;
        const x = cx + Math.cos(a) * radius * scale;
        const y = cy + Math.sin(a) * radius * scale;
        i === 0 ? ctx.moveTo(x, y) : ctx.lineTo(x, y);
      });
      ctx.closePath();
      ctx.stroke();
    });

    ctx.font = "600 11px Plus Jakarta Sans, sans-serif";
    ctx.fillStyle = textCol;
    ctx.textAlign = "center";
    labels.forEach((lbl, i) => {
      const a = -Math.PI / 2 + i * angleStep;
      const x = cx + Math.cos(a) * radius;
      const y = cy + Math.sin(a) * radius;
      ctx.beginPath();
      ctx.moveTo(cx, cy);
      ctx.lineTo(x, y);
      ctx.stroke();
      ctx.fillText(lbl, cx + Math.cos(a) * (radius + 22), cy + Math.sin(a) * (radius + 18) + 4);
    });

    ctx.beginPath();
    keys.forEach((k, i) => {
      const val = (state.fields.profilerTraits[k] || 50) / 100;
      const a = -Math.PI / 2 + i * angleStep;
      const x = cx + Math.cos(a) * radius * val;
      const y = cy + Math.sin(a) * radius * val;
      i === 0 ? ctx.moveTo(x, y) : ctx.lineTo(x, y);
    });
    ctx.closePath();
    const grad = ctx.createLinearGradient(0, 0, w, h);
    grad.addColorStop(0, accent1 + "66");
    grad.addColorStop(1, accent2 + "66");
    ctx.fillStyle = grad;
    ctx.fill();
    ctx.strokeStyle = accent2;
    ctx.lineWidth = 2.5;
    ctx.stroke();
  }

  function renderFieldFinder() {
    $$("#profiler-sliders input[type='range']").forEach((inp) => {
      const t = inp.dataset.trait;
      inp.value = state.fields.profilerTraits[t];
      $(`#val-${t}`).textContent = state.fields.profilerTraits[t];
    });
    $$("#interest-tags-picker .chip").forEach((ch) => {
      ch.classList.toggle("active", state.fields.profilerTags.includes(ch.dataset.tag));
    });

    drawRadarChart();

    const scored = window.ASTRA_AI.scoreFields(state.fields.profilerTraits, state.fields.profilerTags, state.fields.list);
    $("#fields-count-label").textContent = `Live geometric match against ${state.fields.list.length} fields`;

    const list = $("#field-matches-list");
    list.innerHTML = "";
    scored.slice(0, 3).forEach((f, idx) => {
      const card = document.createElement("div");
      card.className = "field-match-card";
      card.innerHTML = `
        <div class="match-top">
          <span>#${idx + 1} ${f.icon} ${escapeHtml(f.name)}</span>
          <span class="match-score">${f.matchScore}% Match</span>
        </div>
        <p class="muted" style="font-size:0.8rem;">${escapeHtml(f.demand)} · ${escapeHtml(f.salaryBand)}</p>
        <p style="font-size:0.82rem;">${escapeHtml(f.dayInLife)}</p>
        <div class="btn-group" style="margin-top:4px;">
          <button class="btn btn-sm btn-ghost adopt-field-btn">✦ Adopt Path</button>
          <button class="btn btn-sm btn-ghost edit-field-btn">✎ Edit</button>
        </div>
      `;
      $(".adopt-field-btn", card).addEventListener("click", () => {
        if (f.starterSubjects?.length) {
          state.planner.selectedSubjectIds = f.starterSubjects.filter((id) => state.subjects.some((s) => s.id === id));
        }
        state.planner.goalByDate[getActiveDate()] = `90-Day Sprint toward ${f.name}`;
        saveLocalCache();
        unlockBadge("finder");
        renderPlannerSubjectChips();
        renderDayPlan();
        renderOverview();
        showToast(`Adopted ${f.name}! Planner updated.`);
      });
      $(".edit-field-btn", card).addEventListener("click", () => openFieldModal(f));
      list.appendChild(card);
    });

    $("#ai-field-verdict").innerHTML = window.ASTRA_AI.generateFieldVerdict(scored, state.fields.profilerTraits);
    renderFieldComparator();
  }

  function renderFieldComparator() {
    const selA = $("#compare-field-a");
    const selB = $("#compare-field-b");
    const prevA = selA.value;
    const prevB = selB.value;
    selA.innerHTML = "";
    selB.innerHTML = "";
    state.fields.list.forEach((f, i) => {
      selA.add(new Option(`${f.icon} ${f.name}`, f.id, i === 0, prevA ? f.id === prevA : i === 0));
      selB.add(new Option(`${f.icon} ${f.name}`, f.id, i === 3, prevB ? f.id === prevB : i === Math.min(3, state.fields.list.length - 1)));
    });

    const fa = state.fields.list.find((f) => f.id === selA.value) || state.fields.list[0];
    const fb = state.fields.list.find((f) => f.id === selB.value) || state.fields.list[1] || state.fields.list[0];
    if (!fa || !fb) return;

    $("#compare-table-wrap").innerHTML = `
      <table class="compare-table">
        <thead><tr><th>Dimension</th><th>${fa.icon} ${escapeHtml(fa.name)}</th><th>${fb.icon} ${escapeHtml(fb.name)}</th></tr></thead>
        <tbody>
          <tr><td>Market Demand</td><td>${escapeHtml(fa.demand)}</td><td>${escapeHtml(fb.demand)}</td></tr>
          <tr><td>Compensation Band</td><td>${escapeHtml(fa.salaryBand)}</td><td>${escapeHtml(fb.salaryBand)}</td></tr>
          <tr><td>Learning Curve</td><td>${escapeHtml(fa.learningCurve)}</td><td>${escapeHtml(fb.learningCurve)}</td></tr>
          <tr><td>Daily Reality</td><td>${escapeHtml(fa.dayInLife)}</td><td>${escapeHtml(fb.dayInLife)}</td></tr>
          <tr><td>First 90 Days</td><td>${escapeHtml(fa.first90Days)}</td><td>${escapeHtml(fb.first90Days)}</td></tr>
        </tbody>
      </table>
    `;
  }

  function openFieldModal(field = null) {
    $("#field-modal-title").textContent = field ? `Edit ${field.name}` : "Add Custom Career / Study Field";
    $("#field-edit-id").value = field ? field.id : "";
    $("#field-name-inp").value = field ? field.name : "";
    $("#field-icon-inp").value = field ? field.icon : "🎯";
    $("#field-demand-inp").value = field ? field.demand : "High Growth";
    $("#field-salary-inp").value = field ? field.salaryBand : "Competitive";
    $("#field-day-inp").value = field ? field.dayInLife : "";
    $("#field-90-inp").value = field ? field.first90Days : "";
    $("#field-modal").classList.remove("hidden");
  }

  /* ---------------- Active Recall & Multi-Page Notes ---------------- */
  function getFilteredFlashcards() {
    const filter = $("#recall-subject-filter").value || "all";
    const cards = [];
    state.subjects.forEach((s) => {
      if (filter === "all" || filter === s.id) {
        (s.flashcards || []).forEach((fc, idx) =>
          cards.push({ ...fc, subjectId: s.id, cardIdx: idx, subjectName: `${s.icon} ${s.name}` })
        );
      }
    });
    return cards;
  }

  function renderRecall() {
    const sel = $("#recall-subject-filter");
    const prevVal = sel.value || "all";
    sel.innerHTML =
      `<option value="all">All Subjects</option>` +
      state.subjects.map((s) => `<option value="${s.id}">${s.icon} ${escapeHtml(s.name)}</option>`).join("");
    sel.value = state.subjects.some((s) => s.id === prevVal) ? prevVal : "all";

    const cards = getFilteredFlashcards();
    if (!cards.length) {
      $("#fc-subject-tag").textContent = "Empty";
      $("#fc-question").textContent = "No flashcards yet. Click + Card to create one.";
      $("#fc-answer").textContent = "Your active recall cards appear here.";
    } else {
      flashcardIndex = ((flashcardIndex % cards.length) + cards.length) % cards.length;
      const c = cards[flashcardIndex];
      $("#fc-subject-tag").textContent = `${c.subjectName} · ${flashcardIndex + 1}/${cards.length}`;
      $("#fc-question").textContent = c.q;
      $("#fc-answer").textContent = c.a;
      $("#flashcard-3d").classList.remove("flipped");
    }

    renderNotesPages();
  }

  function renderNotesPages() {
    const pages = state.notes.pages || [];
    if (!pages.length) {
      pages.push({ id: "note_" + Date.now(), title: "Study Notes", subjectId: "", content: "", updatedAt: new Date().toISOString() });
      state.notes.pages = pages;
      state.notes.activePageId = pages[0].id;
    }
    let active = pages.find((p) => p.id === state.notes.activePageId) || pages[0];
    state.notes.activePageId = active.id;

    const tabs = $("#notes-tabs-row");
    tabs.innerHTML = pages
      .map(
        (p) => `<button type="button" class="pill ${p.id === active.id ? "active" : ""}" data-note-id="${p.id}">${escapeHtml(p.title)}</button>`
      )
      .join("");
    $$(".pill", tabs).forEach((btn) => {
      btn.addEventListener("click", () => {
        state.notes.activePageId = btn.dataset.noteId;
        saveLocalCache();
        renderNotesPages();
      });
    });

    $("#note-page-title-input").value = active.title;
    $("#note-page-subject-select").value = active.subjectId || "";
    $("#study-scratchpad").value = active.content || "";
  }

  function renderSubjectSelects() {
    const subjOptions = `<option value="">No Linked Subject</option>` +
      state.subjects.map((s) => `<option value="${s.id}">${s.icon} ${escapeHtml(s.name)}</option>`).join("");

    ["#custom-block-subject", "#blk-edit-subject", "#habit-subject", "#timer-subject-select", "#note-page-subject-select"].forEach((id) => {
      const el = $(id);
      if (!el) return;
      const prev = el.value;
      el.innerHTML = subjOptions;
      if (prev && state.subjects.some((s) => s.id === prev)) el.value = prev;
    });

    const fcSubj = $("#fc-new-subject");
    if (fcSubj) {
      fcSubj.innerHTML = state.subjects.map((s) => `<option value="${s.id}">${s.icon} ${escapeHtml(s.name)}</option>`).join("");
    }
    const vivaSubj = $("#viva-subject-select");
    if (vivaSubj) {
      vivaSubj.innerHTML = state.subjects.map((s) => `<option value="${s.id}">${s.icon} ${escapeHtml(s.name)}</option>`).join("");
    }
    if (state.routine.timerSubjectId && $("#timer-subject-select")) {
      $("#timer-subject-select").value = state.routine.timerSubjectId;
    }
  }

  /* ---------------- ₹99 Pro, Earning & Future-Tech Lab ---------------- */
  function getTrialRemainingLabel() {
    const b = state.billing || {};
    if (b.status === "active") {
      const p = window.ASTRA_DATA.subscriptionPlans.find((x) => x.id === b.planId);
      return { badge: `✦ ${p?.name || "Pro"} Active`, pill: `₹${p?.priceINR || 99}/mo Active`, nav: `₹${p?.priceINR || 99}` };
    }
    const endMs = b.trialEndsAt ? new Date(b.trialEndsAt).getTime() : Date.now() + 7 * 86400000;
    const diff = Math.max(0, endMs - Date.now());
    const days = Math.floor(diff / 86400000);
    const hrs = Math.floor((diff % 86400000) / 3600000);
    if (diff <= 0) {
      return { badge: "⚠ Trial Ended — Upgrade ₹99/mo", pill: "0d 00h left", nav: "₹99" };
    }
    return { badge: "✦ 7-Day Free Trial Active", pill: `${days}d ${String(hrs).padStart(2, "0")}h left`, nav: "1W FREE" };
  }

  function renderEarningLab() {
    if (!state.billing) state.billing = clone(window.ASTRA_DATA.defaultBilling);
    if (!state.earning) state.earning = clone(window.ASTRA_DATA.defaultEarning);
    const b = state.billing;
    const e = state.earning;

    const statusInfo = getTrialRemainingLabel();
    $("#billing-status-badge").textContent = statusInfo.badge;
    $("#trial-countdown-pill").textContent = statusInfo.pill;
    const navPill = $("#nav-plan-pill");
    if (navPill) navPill.textContent = statusInfo.nav;

    // Wallet & Cashback progress
    $("#wallet-balance-inr").textContent = `₹${e.walletBalanceINR || 0}`;
    $("#wallet-coins").textContent = e.astraCoins || 0;
    $("#wallet-total-inr").textContent = `₹${e.totalEarnedINR || 0}`;
    const cb = Math.min(99, e.cashbackTowardProINR || 0);
    $("#cashback-progress-label").textContent = `₹${cb} / ₹99`;
    $("#cashback-progress-bar").style.width = `${Math.round((cb / 99) * 100)}%`;

    // Pricing tiers
    const tiersGrid = $("#pricing-tiers-grid");
    tiersGrid.innerHTML = "";
    window.ASTRA_DATA.subscriptionPlans.forEach((plan) => {
      const isCurrent = (b.status === "trial" && plan.id === "trial") || (b.status === "active" && b.planId === plan.id);
      const card = document.createElement("div");
      card.className = `glass-card pricing-card ${plan.id === "pro99" ? "featured" : ""}`;
      card.innerHTML = `
        <div>
          <div class="panel-head" style="margin-bottom:8px;">
            <span class="subj-cat">${plan.badge}</span>
            ${isCurrent ? `<span class="saved-pill">● Current</span>` : ""}
          </div>
          <h4>${plan.name}</h4>
          <div class="pricing-price">${plan.priceINR === 0 ? "FREE" : `₹${plan.priceINR}`}<span class="muted" style="font-size:0.85rem;font-weight:500;"> / ${plan.period}</span></div>
          <ul class="pricing-list" style="margin-top:10px;">
            ${plan.highlights.map((h) => `<li>✓ ${escapeHtml(h)}</li>`).join("")}
          </ul>
        </div>
        <button type="button" class="btn ${plan.id === "pro99" ? "btn-glow" : "btn-primary"} full-width select-plan-btn">
          ${isCurrent ? "Active Plan" : plan.id === "trial" ? "Activate 1-Week Free" : `Choose ₹${plan.priceINR}/mo`}
        </button>
      `;
      $(".select-plan-btn", card).addEventListener("click", () => {
        if (plan.id === "trial") activateFreeTrial();
        else openCheckoutModal(plan.id);
      });
      tiersGrid.appendChild(card);
    });

    // Receiving UPI Panel & QR
    renderMerchantUpiPanel();

    // Bio-sync sync UI
    $("#biosync-battery-slider").value = e.energyBattery ?? 78;
    $("#biosync-battery-val").textContent = `${e.energyBattery ?? 78}%`;
    $$("#biosync-mood-pills .pill").forEach((p) => p.classList.toggle("active", p.dataset.mood === (e.energyMood || "sharp")));

    // Future-Self Time Machine
    drawFutureSimChart();

    // Contracts
    const cList = $("#contracts-list");
    cList.innerHTML = "";
    (e.contracts || []).forEach((c) => {
      const row = document.createElement("div");
      row.className = "earner-row";
      row.innerHTML = `
        <div class="earner-row-top">
          <strong>${escapeHtml(c.title)}</strong>
          <span class="subj-cat">${c.status === "active" ? `+₹${c.rewardINR} / 50🪙` : c.status.toUpperCase()}</span>
        </div>
        ${
          c.status === "active"
            ? `<div class="btn-group">
                <button type="button" class="btn btn-sm btn-primary win-cnt-btn">✓ I Honored It (+₹${c.rewardINR})</button>
                <button type="button" class="btn btn-sm btn-ghost miss-cnt-btn">✕ Missed (-${c.penaltyCoins}🪙)</button>
              </div>`
            : `<span class="muted" style="font-size:0.75rem;">Resolved: ${c.status}</span>`
        }
      `;
      if (c.status === "active") {
        $(".win-cnt-btn", row).addEventListener("click", () => resolveContract(c.id, true));
        $(".miss-cnt-btn", row).addEventListener("click", () => resolveContract(c.id, false));
      }
      cList.appendChild(row);
    });

    // Micro-Bounties
    const bList = $("#bounties-list");
    bList.innerHTML = "";
    (e.bounties || []).forEach((bnt) => {
      const subj = state.subjects.find((s) => s.id === bnt.subjectId);
      const row = document.createElement("div");
      row.className = "earner-row";
      row.innerHTML = `
        <div class="earner-row-top">
          <strong>${escapeHtml(bnt.title)}</strong>
          <span class="ledger-credit">~₹${bnt.estPayINR.toLocaleString("en-IN")}</span>
        </div>
        <div class="muted" style="font-size:0.76rem;">
          ${subj ? `${subj.icon} ${escapeHtml(subj.name)} · ` : ""}${escapeHtml(bnt.timeNeeded)} · Bonus +₹${bnt.rewardBonusINR} · Deliverable: ${escapeHtml(bnt.deliverable)}
        </div>
        <div class="btn-group">
          ${!bnt.claimed ? `<button type="button" class="btn btn-sm btn-primary claim-bnt-btn">Claim Gig</button>` : ""}
          ${bnt.claimed && !bnt.completed ? `<button type="button" class="btn btn-sm btn-glow complete-bnt-btn">✓ Complete (+₹${bnt.rewardBonusINR})</button>` : ""}
          ${bnt.completed ? `<span class="saved-pill">✓ Earned +₹${bnt.rewardBonusINR}</span>` : ""}
          <button type="button" class="btn btn-sm btn-ghost pitch-bnt-btn">✦ Copy AI Client Pitch</button>
        </div>
      `;
      $(".claim-bnt-btn", row)?.addEventListener("click", () => claimBounty(bnt.id));
      $(".complete-bnt-btn", row)?.addEventListener("click", () => completeBounty(bnt.id));
      $(".pitch-bnt-btn", row).addEventListener("click", () => {
        const pitch = window.ASTRA_AI.generateFreelancePitch({ bounty: bnt, subject: subj, userName: state.profile.name });
        navigator.clipboard?.writeText(pitch).catch(() => {});
        showToast("AI Client Pitch copied to clipboard!");
      });
      bList.appendChild(row);
    });

    // Marketplace Packs
    const pList = $("#marketplace-packs-list");
    pList.innerHTML = "";
    (e.marketplacePacks || []).forEach((pk) => {
      const row = document.createElement("div");
      row.className = "earner-row";
      row.innerHTML = `
        <div class="earner-row-top">
          <strong>${escapeHtml(pk.title)}</strong>
          <span class="subj-cat">₹${pk.priceINR} · ${pk.sales} sales</span>
        </div>
        <div class="earner-row-top">
          <span class="muted" style="font-size:0.75rem;">By ${escapeHtml(pk.author)} · Earned ₹${pk.earningsINR}</span>
          <button type="button" class="btn btn-sm btn-ghost sim-sale-btn">+1 Unlock (80% Share)</button>
        </div>
      `;
      $(".sim-sale-btn", row).addEventListener("click", () => simulatePackSale(pk.id));
      pList.appendChild(row);
    });

    // Ledger + Invoices
    const lList = $("#wallet-ledger-list");
    const items = [
      ...(e.transactions || []).map((t) => ({ label: t.label, val: t.amountINR || 0, sub: t.coins ? `+${t.coins}🪙` : "" })),
      ...(b.invoices || []).map((inv) => ({ label: `Invoice ${inv.id}: ${inv.planName} (${inv.method})`, val: -inv.paidINR, sub: "Receipt" }))
    ].slice(0, 8);
    lList.innerHTML = items.length
      ? items
          .map(
            (it) => `
          <div class="ledger-row">
            <span>${escapeHtml(it.label)} <small class="muted">${it.sub}</small></span>
            <span class="${it.val >= 0 ? "ledger-credit" : "ledger-debit"}">${it.val >= 0 ? `+₹${it.val}` : `-₹${Math.abs(it.val)}`}</span>
          </div>`
          )
          .join("")
      : `<p class="muted" style="font-size:0.78rem;">No wallet activity yet.</p>`;
  }

  function drawFutureSimChart() {
    const canvas = $("#future-sim-canvas");
    if (!canvas) return;
    const extraHrs = Number($("#sim-extra-hrs").value) || 4;
    $("#sim-extra-hrs-val").textContent = `+${extraHrs}h/wk`;
    const sim = window.ASTRA_AI.projectFutureTrajectory({ state, horizonDays: simHorizonDays, extraHoursPerWeek: extraHrs });

    const ctx = canvas.getContext("2d");
    const w = canvas.width;
    const h = canvas.height;
    ctx.clearRect(0, 0, w, h);

    const padL = 36;
    const padR = 16;
    const padT = 18;
    const padB = 26;
    const cw = w - padL - padR;
    const ch = h - padT - padB;

    const styles = getComputedStyle(document.documentElement);
    const accent1 = styles.getPropertyValue("--accent-1").trim() || "#8b5cf6";
    const accent2 = styles.getPropertyValue("--accent-2").trim() || "#06b6d4";
    const muted = styles.getPropertyValue("--text-muted").trim() || "#6f7a9c";

    ctx.strokeStyle = "rgba(148,163,184,0.18)";
    ctx.lineWidth = 1;
    [0, 50, 100].forEach((val) => {
      const y = padT + ch - (val / 100) * ch;
      ctx.beginPath();
      ctx.moveTo(padL, y);
      ctx.lineTo(w - padR, y);
      ctx.stroke();
      ctx.fillStyle = muted;
      ctx.font = "10px JetBrains Mono, monospace";
      ctx.fillText(`${val}%`, 4, y + 3);
    });

    const plotLine = (pts, color, dashed = false) => {
      ctx.save();
      if (dashed) ctx.setLineDash([5, 4]);
      ctx.beginPath();
      pts.forEach((p, idx) => {
        const x = padL + (idx / (pts.length - 1)) * cw;
        const y = padT + ch - (p.mastery / 100) * ch;
        idx === 0 ? ctx.moveTo(x, y) : ctx.lineTo(x, y);
      });
      ctx.strokeStyle = color;
      ctx.lineWidth = 2.5;
      ctx.stroke();
      ctx.restore();
    };

    plotLine(sim.basePoints, muted, true);
    plotLine(sim.proPoints, accent2, false);

    ctx.fillStyle = accent2;
    ctx.font = "600 11px Plus Jakarta Sans, sans-serif";
    ctx.fillText(`Pro Trajectory (${sim.finalPro}%)`, padL + 6, padT + 12);
    ctx.fillStyle = muted;
    ctx.fillText(`Baseline (${sim.finalBase}%)`, padL + 175, padT + 12);

    $("#sim-metrics-row").innerHTML = `
      <div class="sim-metric-box"><strong>${sim.finalPro}%</strong><span>Projected Mastery (${simHorizonDays}d)</span></div>
      <div class="sim-metric-box"><strong>₹${sim.estIncomeProINR.toLocaleString("en-IN")}/mo</strong><span>Skill Earning Potential</span></div>
      <div class="sim-metric-box"><strong>${sim.projectsShippedPro} Builds</strong><span>Portfolio Artifacts</span></div>
    `;
  }

  async function activateFreeTrial() {
    const now = Date.now();
    const ends = now + 7 * 24 * 60 * 60 * 1000;
    state.billing = {
      ...state.billing,
      planId: "trial",
      status: "trial",
      trialStartedAt: new Date(now).toISOString(),
      trialEndsAt: new Date(ends).toISOString(),
      nextBillingAt: new Date(ends).toISOString()
    };
    saveLocalCache();
    if (backendOnline) api("POST", "/api/billing/start-trial").catch(() => {});
    renderEarningLab();
    showToast("1-Week Free Trial activated! All Pro features unlocked.");
  }

  function buildClientUpiUri({ upiId, payeeName, amountINR, note }) {
    const params = new URLSearchParams({
      pa: String(upiId || "").trim(),
      pn: String(payeeName || "AstraMentor").trim().slice(0, 40),
      cu: "INR"
    });
    if (Number(amountINR) > 0) params.set("am", Number(amountINR).toFixed(2));
    if (note) params.set("tn", String(note).slice(0, 60));
    return `upi://pay?${params.toString()}`;
  }

  function renderMerchantUpiPanel() {
    const m = state.billing?.merchantUpi || {};
    const connected = Boolean(m.connected && m.upiId);
    $("#merchant-upi-id-inp").value = m.upiId || "";
    $("#merchant-payee-name-inp").value = m.payeeName || "AstraMentor";
    $("#merchant-upi-status-pill").textContent = connected ? `● Connected: ${m.upiId}` : "Not Connected";
    $("#merchant-upi-status-pill").style.color = connected ? "var(--success)" : "";
    $("#disconnect-merchant-upi-btn").classList.toggle("hidden", !connected);
    $("#copy-upi-pay-link-btn").classList.toggle("hidden", !connected);

    const qrCanvas = $("#merchant-upi-qr-canvas");
    const amt = Number($("#merchant-qr-amt-inp").value) || 99;
    if (connected && window.ASTRA_QR) {
      const uri = buildClientUpiUri({
        upiId: m.upiId,
        payeeName: m.payeeName || "AstraMentor",
        amountINR: amt,
        note: `AstraMentor Payment ₹${amt}`
      });
      window.ASTRA_QR.renderToCanvas(qrCanvas, uri, 180);
      $("#merchant-qr-caption").textContent = `Scan to pay ₹${amt} directly to ${m.upiId}`;
    } else if (qrCanvas) {
      const ctx = qrCanvas.getContext("2d");
      qrCanvas.width = 180;
      qrCanvas.height = 180;
      ctx.fillStyle = "#f4f6ff";
      ctx.fillRect(0, 0, 180, 180);
      ctx.fillStyle = "#6f7a9c";
      ctx.font = "12px Plus Jakarta Sans, sans-serif";
      ctx.textAlign = "center";
      ctx.fillText("Enter UPI ID", 90, 84);
      ctx.fillText("to preview QR", 90, 102);
      $("#merchant-qr-caption").textContent = "Connect your UPI ID to generate your live ₹99 / custom receive QR code";
    }

    const recList = $("#received-upi-list");
    const recs = state.billing?.receivedPayments || [];
    recList.innerHTML = recs.length
      ? recs
          .map(
            (r) => `
          <div class="ledger-row">
            <span>${escapeHtml(r.purpose)} · <small class="muted">UTR: ${escapeHtml(r.utr)} → ${escapeHtml(r.receiverUpi)}</small></span>
            <span class="ledger-credit">+₹${r.amountINR}</span>
          </div>`
          )
          .join("")
      : `<p class="muted" style="font-size:0.78rem;">No UPI payments logged yet. Connect your UPI ID to start receiving.</p>`;
  }

  function openCheckoutModal(planId) {
    const plan = window.ASTRA_DATA.subscriptionPlans.find((p) => p.id === planId) || window.ASTRA_DATA.subscriptionPlans[1];
    const wallet = state.earning?.walletBalanceINR || 0;
    const m = state.billing?.merchantUpi || {};
    $("#checkout-plan-id").value = plan.id;
    $("#checkout-modal-title").textContent = `Activate ${plan.name} (₹${plan.priceINR}/mo)`;
    $("#checkout-upi-inp").value = state.billing?.upiId || "";
    $("#checkout-utr-inp").value = "";
    $("#checkout-cashback-label").textContent = `Apply Study-to-Earn Wallet Cashback (₹${wallet} available)`;

    const updateSummary = () => {
      const use = $("#checkout-use-cashback").checked;
      const discount = use ? Math.min(plan.priceINR, wallet) : 0;
      const net = Math.max(0, plan.priceINR - discount);
      $("#checkout-summary-box").innerHTML = `Plan Fee: <strong>₹${plan.priceINR}</strong> · Cashback Applied: <strong>-₹${discount}</strong> · Net Payable: <strong style="color:var(--success);">₹${net}/month</strong>`;

      const qrBox = $("#checkout-qr-section");
      if (net > 0 && m.connected && m.upiId && window.ASTRA_QR) {
        const uri = buildClientUpiUri({
          upiId: m.upiId,
          payeeName: m.payeeName || "AstraMentor",
          amountINR: net,
          note: `${plan.name} (₹${net})`
        });
        window.ASTRA_QR.renderToCanvas($("#checkout-upi-qr-canvas"), uri, 175);
        $("#checkout-receiver-label").textContent = `Paying ₹${net} directly to: ${m.upiId} (${m.payeeName || "AstraMentor"})`;
        $("#checkout-upi-app-link").href = uri;
        qrBox.classList.remove("hidden");
      } else {
        qrBox.classList.add("hidden");
      }
    };
    $("#checkout-use-cashback").onchange = updateSummary;
    $("#checkout-copy-upi-btn").onclick = () => {
      if (!m.upiId) return;
      navigator.clipboard?.writeText(m.upiId).catch(() => {});
      showToast(`Copied UPI ID: ${m.upiId}`);
    };
    updateSummary();
    $("#checkout-modal").classList.remove("hidden");
  }

  async function resolveContract(id, won) {
    const c = state.earning.contracts.find((x) => x.id === id);
    if (!c || c.status !== "active") return;
    if (backendOnline) {
      const res = await api("POST", `/api/earning/contracts/${encodeURIComponent(id)}/resolve`, { won });
      state.earning = res.earning;
    } else {
      c.status = won ? "won" : "missed";
      if (won) creditStudyReward(c.rewardINR, 50, `Contract Honored: ${c.title.slice(0, 26)}`);
    }
    saveLocalCache();
    renderEarningLab();
    if (won) launchConfetti();
    showToast(won ? `Contract honored! +₹${c.rewardINR} added to wallet.` : "Contract missed — lock a realistic pledge next!");
  }

  async function claimBounty(id) {
    if (backendOnline) {
      const res = await api("POST", `/api/earning/bounties/${encodeURIComponent(id)}/claim`);
      state.earning = res.earning;
      if (res.profile) state.profile = res.profile;
    } else {
      const b = state.earning.bounties.find((x) => x.id === id);
      if (b) b.claimed = true;
    }
    saveLocalCache();
    renderEarningLab();
    renderUserLevel();
    showToast("Gig claimed! Copy the AI Client Pitch or build the deliverable.");
  }

  async function completeBounty(id) {
    if (backendOnline) {
      const res = await api("POST", `/api/earning/bounties/${encodeURIComponent(id)}/complete`);
      state.earning = res.earning;
      if (res.profile) state.profile = res.profile;
    } else {
      const b = state.earning.bounties.find((x) => x.id === id);
      if (b && !b.completed) {
        b.completed = true;
        creditStudyReward(b.rewardBonusINR || 25, 100, `Bounty Completed: ${b.title.slice(0, 26)}`);
      }
    }
    saveLocalCache();
    renderEarningLab();
    renderUserLevel();
    launchConfetti();
    showToast("Bounty completed! Wallet & XP credited.");
  }

  async function simulatePackSale(id) {
    if (backendOnline) {
      const res = await api("POST", `/api/earning/packs/${encodeURIComponent(id)}/simulate-sale`);
      state.earning = res.earning;
    } else {
      const pk = state.earning.marketplacePacks.find((p) => p.id === id);
      if (pk) {
        const share = Math.round(pk.priceINR * 0.8);
        pk.sales += 1;
        pk.earningsINR += share;
        creditStudyReward(share, 10, `Creator Royalty: ${pk.title.slice(0, 24)}`);
      }
    }
    saveLocalCache();
    renderEarningLab();
    showToast("Pack unlocked! 80% creator royalty credited to your wallet.");
  }

  function startVivaQuestion() {
    clearInterval(vivaInterval);
    const sid = $("#viva-subject-select").value;
    const subj = state.subjects.find((s) => s.id === sid) || state.subjects[0];
    const pool = subj?.flashcards?.length
      ? subj.flashcards
      : [{ q: `Explain ${subj?.concepts?.[0] || "the core principle"} in ${subj?.name || "this subject"} with an example.`, a: `${subj?.overview || "Clear explanation covering core mechanism and real application."}` }];
    const picked = pool[Math.floor(Math.random() * pool.length)];
    currentVivaItem = { question: picked.q, expectedAnswer: picked.a, concepts: subj?.concepts || [] };
    $("#viva-question-box").textContent = `[${subj?.name || "General"}] ${picked.q}`;
    $("#viva-answer-input").value = "";
    $("#viva-feedback-box").classList.add("hidden");
    vivaRemainSec = 60;
    $("#viva-timer-badge").textContent = `⏱ 60s`;
    vivaInterval = setInterval(() => {
      vivaRemainSec -= 1;
      $("#viva-timer-badge").textContent = `⏱ ${Math.max(0, vivaRemainSec)}s`;
      if (vivaRemainSec <= 0) {
        clearInterval(vivaInterval);
        showToast("Viva time up! Submit your answer to see grading.");
      }
    }, 1000);
  }

  /* ---------------- Ambient Particles & Confetti ---------------- */
  function initAmbientCanvas() {
    const canvas = $("#ambient-canvas");
    const ctx = canvas.getContext("2d");
    let width, height;
    const mouse = { x: -999, y: -999 };
    const particles = Array.from({ length: 38 }, () => ({
      x: Math.random() * window.innerWidth,
      y: Math.random() * window.innerHeight,
      vx: (Math.random() - 0.5) * 0.45,
      vy: (Math.random() - 0.5) * 0.45,
      r: Math.random() * 2.2 + 1
    }));

    function resize() {
      width = canvas.width = window.innerWidth;
      height = canvas.height = window.innerHeight;
    }
    resize();
    window.addEventListener("resize", resize);
    window.addEventListener("mousemove", (e) => {
      mouse.x = e.clientX;
      mouse.y = e.clientY;
    });

    function tick() {
      ctx.clearRect(0, 0, width, height);
      const styles = getComputedStyle(document.documentElement);
      const accent = styles.getPropertyValue("--accent-2").trim() || "#06b6d4";
      particles.forEach((p, i) => {
        p.x += p.vx;
        p.y += p.vy;
        if (p.x < 0 || p.x > width) p.vx *= -1;
        if (p.y < 0 || p.y > height) p.vy *= -1;
        const dm = Math.hypot(p.x - mouse.x, p.y - mouse.y);
        if (dm < 120) {
          p.x += (p.x - mouse.x) * 0.012;
          p.y += (p.y - mouse.y) * 0.012;
        }
        ctx.beginPath();
        ctx.arc(p.x, p.y, p.r, 0, Math.PI * 2);
        ctx.fillStyle = accent + "55";
        ctx.fill();
        for (let j = i + 1; j < particles.length; j++) {
          const q = particles[j];
          if (Math.hypot(p.x - q.x, p.y - q.y) < 130) {
            ctx.beginPath();
            ctx.moveTo(p.x, p.y);
            ctx.lineTo(q.x, q.y);
            ctx.strokeStyle = accent + "1c";
            ctx.lineWidth = 1;
            ctx.stroke();
          }
        }
      });
      requestAnimationFrame(tick);
    }
    tick();
  }

  function launchConfetti() {
    const canvas = $("#confetti-canvas");
    const ctx = canvas.getContext("2d");
    canvas.width = window.innerWidth;
    canvas.height = window.innerHeight;
    const colors = ["#8b5cf6", "#06b6d4", "#f59e0b", "#10b981", "#f472b6"];
    const pieces = Array.from({ length: 70 }, () => ({
      x: canvas.width / 2 + (Math.random() - 0.5) * 260,
      y: canvas.height * 0.45,
      vx: (Math.random() - 0.5) * 12,
      vy: Math.random() * -11 - 3,
      size: Math.random() * 7 + 4,
      color: colors[Math.floor(Math.random() * colors.length)],
      life: 100
    }));
    function frame() {
      ctx.clearRect(0, 0, canvas.width, canvas.height);
      let alive = false;
      pieces.forEach((p) => {
        if (p.life <= 0) return;
        alive = true;
        p.x += p.vx;
        p.y += p.vy;
        p.vy += 0.35;
        p.life -= 1.4;
        ctx.globalAlpha = Math.max(0, p.life / 100);
        ctx.fillStyle = p.color;
        ctx.fillRect(p.x, p.y, p.size, p.size);
      });
      ctx.globalAlpha = 1;
      if (alive) requestAnimationFrame(frame);
      else ctx.clearRect(0, 0, canvas.width, canvas.height);
    }
    frame();
  }

  /* ---------------- Command Palette ---------------- */
  function openCmdPalette() {
    $("#cmd-modal").classList.remove("hidden");
    const input = $("#cmd-search-input");
    input.value = "";
    renderCmdResults("");
    setTimeout(() => input.focus(), 40);
  }

  function renderCmdResults(query) {
    const q = query.toLowerCase();
    const items = [
      { label: "⏱ Plan Remaining Day From Now", tag: "Action", action: () => { switchView("planner"); triggerPlanGeneration(todayISO(), true); } },
      { label: "⚙ Customize Profile, Accent & Backup", tag: "Settings", action: () => openSettingsModal() },
      ...Object.entries(VIEW_TITLES).map(([id, label]) => ({
        label: `Go to ${label}`,
        tag: "View",
        action: () => switchView(id)
      })),
      ...state.subjects.map((s) => ({
        label: `${s.icon} Subject: ${s.name}`,
        tag: "Subject",
        action: () => {
          state.selectedSubjectId = s.id;
          renderSubjects();
          switchView("subjects");
        }
      })),
      ...state.mentors.list.map((m) => ({
        label: `${m.avatar} Mentor: ${m.name}`,
        tag: "Mentor",
        action: () => {
          state.mentors.selectedMentorId = m.id;
          renderMentors();
          switchView("mentors");
        }
      }))
    ].filter((x) => !q || x.label.toLowerCase().includes(q));

    const wrap = $("#cmd-results");
    wrap.innerHTML = "";
    items.slice(0, 12).forEach((it) => {
      const row = document.createElement("div");
      row.className = "cmd-item";
      row.innerHTML = `<span>${escapeHtml(it.label)}</span><span class="subj-cat">${it.tag}</span>`;
      row.addEventListener("click", () => {
        $("#cmd-modal").classList.add("hidden");
        it.action();
      });
      wrap.appendChild(row);
    });
  }

  function openSettingsModal() {
    $("#pref-user-name").value = state.profile.name || "Scholar";
    $("#pref-daily-goal").value = state.profile.dailyFocusGoalMins || 180;
    $("#pref-custom-accent").value = state.profile.customAccent || "#8b5cf6";
    $("#gemini-api-key-input").value = window.ASTRA_AI.getApiKey();
    $("#server-db-path-label").textContent = serverInfo?.dbPath ? `DB: ${serverInfo.dbPath}` : "Local Cache Mode";
    $("#api-modal").classList.remove("hidden");
  }

  /* ---------------- Event Wiring ---------------- */
  function wireEvents() {
    $$(".nav-item").forEach((btn) => btn.addEventListener("click", () => switchView(btn.dataset.view)));
    $$("[data-jump]").forEach((btn) => btn.addEventListener("click", () => switchView(btn.dataset.jump)));
    $("#mobile-menu-toggle").addEventListener("click", () => $("#sidebar").classList.toggle("open"));
    $$("[data-close-modal]").forEach((btn) => {
      btn.addEventListener("click", () => $(`#${btn.dataset.closeModal}`).classList.add("hidden"));
    });

    $$(".theme-btn").forEach((btn) => btn.addEventListener("click", () => applyTheme(btn.dataset.themeTarget, true)));

    $("#quick-plan-btn").addEventListener("click", () => {
      switchView("planner");
      triggerPlanGeneration(getActiveDate(), false);
    });
    $("#plan-from-now-topbar-btn").addEventListener("click", () => {
      switchView("planner");
      triggerPlanGeneration(todayISO(), true);
    });
    $("#refresh-pulse-btn").addEventListener("click", () => {
      renderOverview();
      showToast("AI Daily Pulse refreshed!");
    });

    // Subjects
    $("#subject-search").addEventListener("input", (e) => {
      subjectSearchTerm = e.target.value;
      renderSubjects();
    });
    $("#add-subject-btn").addEventListener("click", () => openSubjectModal(null));
    $("#subject-form").addEventListener("submit", async (e) => {
      e.preventDefault();
      const editId = $("#subj-edit-id").value;
      const payload = {
        name: $("#subj-name").value.trim(),
        icon: $("#subj-icon").value.trim() || "📘",
        category: $("#subj-cat").value.trim() || "STEM",
        difficulty: $("#subj-difficulty").value.trim() || "Custom Roadmap",
        weeklyTargetHours: Number($("#subj-hours").value) || 6,
        sessionMins: Number($("#subj-session-mins").value) || 60,
        priority: $("#subj-priority").value,
        preferredTime: $("#subj-pref-time").value,
        color: $("#subj-color").value,
        overview: $("#subj-desc").value.trim(),
        pitfall: $("#subj-pitfall").value.trim()
      };

      if (editId) {
        await patchSubject(editId, payload);
        showToast(`Updated ${payload.name}!`);
      } else {
        const id = "subj_" + Date.now();
        const newSubj = {
          id,
          ...payload,
          loggedMinutes: 0,
          concepts: ["Core Foundations", "Applied Practice", "Synthesis Project"],
          resources: [{ title: "Personal Study Notes", url: "" }],
          roadmap: [
            { id: id + "_1", text: `Map syllabus & goals for ${payload.name}`, done: false, estMins: 60 },
            { id: id + "_2", text: "Complete foundational practice module", done: false, estMins: 90 }
          ],
          flashcards: [{ id: "fc_" + Date.now(), q: `What is your primary goal in ${payload.name}?`, a: payload.overview }]
        };
        state.subjects.unshift(newSubj);
        state.selectedSubjectId = id;
        saveLocalCache();
        if (backendOnline) api("POST", "/api/subjects", newSubj).catch(() => {});
        renderSubjects();
        renderPlannerSubjectChips();
        renderSubjectSelects();
        renderRecall();
        renderUserLevel();
        renderOverview();
        showToast(`Created ${payload.name}!`);
      }
      $("#subject-modal").classList.add("hidden");
    });

    // Planner
    $("#plan-date").addEventListener("change", (e) => {
      state.planner.activeDate = e.target.value || todayISO();
      saveLocalCache();
      renderDayPlan();
    });
    $("#plan-today-btn").addEventListener("click", () => {
      state.planner.activeDate = todayISO(0);
      saveLocalCache();
      renderDayPlan();
    });
    $("#plan-tomorrow-btn").addEventListener("click", () => {
      state.planner.activeDate = todayISO(1);
      saveLocalCache();
      renderDayPlan();
    });
    $("#planner-form").addEventListener("submit", (e) => {
      e.preventDefault();
      triggerPlanGeneration(getActiveDate(), false);
    });
    $("#plan-from-now-btn").addEventListener("click", () => triggerPlanGeneration(todayISO(), true));

    $("#shift-plan-btn").addEventListener("click", async () => {
      const dateStr = getActiveDate();
      const plan = getActivePlan(dateStr);
      plan.blocks = plan.blocks.map((b) => {
        if (b.done || b.type === "fixed") return b;
        return { ...b, time: window.ASTRA_AI.minutesToTime(window.ASTRA_AI.timeToMinutes(b.time) + 15) };
      });
      plan.blocks.sort((a, b) => a.time.localeCompare(b.time));
      saveLocalCache();
      renderDayPlan();
      renderOverview();
      if (backendOnline) api("POST", `/api/planner/${encodeURIComponent(dateStr)}/shift`, { minutes: 15 }).catch(() => {});
      showToast("Shifted remaining blocks +15 mins!");
    });

    $("#custom-block-form").addEventListener("submit", async (e) => {
      e.preventDefault();
      const dateStr = getActiveDate();
      const plan = getActivePlan(dateStr);
      const subjId = $("#custom-block-subject").value;
      const subj = state.subjects.find((s) => s.id === subjId);
      const blk = {
        id: "blk_" + Date.now(),
        time: $("#custom-block-time").value,
        duration: Number($("#custom-block-mins").value) || 45,
        title: $("#custom-block-title").value.trim(),
        type: $("#custom-block-type").value,
        tag: subj ? `${subj.icon} ${subj.name}` : "Custom",
        subjectId: subjId,
        source: "custom",
        done: false
      };
      plan.blocks.push(blk);
      plan.blocks.sort((a, b) => a.time.localeCompare(b.time));
      saveLocalCache();
      e.target.reset();
      $("#custom-block-time").value = "16:00";
      $("#custom-block-mins").value = "45";
      renderDayPlan();
      renderOverview();
      if (backendOnline) api("POST", `/api/planner/${encodeURIComponent(dateStr)}/blocks`, blk).catch(() => {});
      showToast("Custom time block added!");
    });

    $("#block-edit-form").addEventListener("submit", async (e) => {
      e.preventDefault();
      const dateStr = getActiveDate();
      const plan = getActivePlan(dateStr);
      const blkId = $("#blk-edit-id").value;
      const idx = plan.blocks.findIndex((b) => b.id === blkId);
      if (idx >= 0) {
        const patch = {
          title: $("#blk-edit-title").value.trim(),
          time: $("#blk-edit-time").value,
          duration: Number($("#blk-edit-duration").value) || 30,
          type: $("#blk-edit-type").value,
          subjectId: $("#blk-edit-subject").value,
          tag: $("#blk-edit-tag").value.trim() || "Custom"
        };
        plan.blocks[idx] = { ...plan.blocks[idx], ...patch };
        plan.blocks.sort((a, b) => a.time.localeCompare(b.time));
        saveLocalCache();
        renderDayPlan();
        renderOverview();
        if (backendOnline) api("PATCH", `/api/planner/${encodeURIComponent(dateStr)}/blocks/${encodeURIComponent(blkId)}`, patch).catch(() => {});
      }
      $("#block-modal").classList.add("hidden");
      showToast("Time block updated!");
    });

    $("#clear-completed-btn").addEventListener("click", () => {
      const dateStr = getActiveDate();
      const plan = getActivePlan(dateStr);
      plan.blocks = plan.blocks.filter((b) => !b.done);
      saveLocalCache();
      renderDayPlan();
      renderOverview();
      if (backendOnline) api("PUT", `/api/planner/${encodeURIComponent(dateStr)}`, { plan }).catch(() => {});
    });

    $("#export-plan-btn").addEventListener("click", () => {
      const dateStr = getActiveDate();
      const plan = getActivePlan(dateStr);
      const md =
        `# AstraMentor AI Day Plan (${dateStr})\n\n> ${plan.rationale}\n\n` +
        plan.blocks.map((b) => `- [${b.done ? "x" : " "}] **${b.time}** (${b.duration}m) — ${b.title} _(${b.tag})_`).join("\n");
      const blob = new Blob([md], { type: "text/markdown" });
      const a = document.createElement("a");
      a.href = URL.createObjectURL(blob);
      a.download = `astramentor-plan-${dateStr}.md`;
      a.click();
      showToast("Exported day plan as Markdown!");
    });

    // Commitments
    $("#open-commitment-modal-btn").addEventListener("click", () => openCommitmentModal(null));
    $("#commitment-form").addEventListener("submit", async (e) => {
      e.preventDefault();
      const editId = $("#comm-edit-id").value;
      const item = {
        id: editId || "fix_" + Date.now(),
        title: $("#comm-title").value.trim(),
        start: $("#comm-start").value,
        end: $("#comm-end").value,
        category: $("#comm-cat").value,
        days: getSelectedDays("#comm-days-picker"),
        enabled: true
      };
      if (editId) {
        const idx = state.scheduleSettings.fixedCommitments.findIndex((x) => x.id === editId);
        if (idx >= 0) state.scheduleSettings.fixedCommitments[idx] = item;
        if (backendOnline) api("PATCH", `/api/commitments/${encodeURIComponent(editId)}`, item).catch(() => {});
      } else {
        state.scheduleSettings.fixedCommitments.push(item);
        if (backendOnline) api("POST", "/api/commitments", item).catch(() => {});
      }
      saveLocalCache();
      $("#commitment-modal").classList.add("hidden");
      renderCommitmentsList();
      showToast("Fixed busy slot saved! Re-generate plan to apply.");
    });

    // Timer
    $$("#timer-presets .pill").forEach((p) => {
      p.addEventListener("click", () => {
        $$("#timer-presets .pill").forEach((x) => x.classList.remove("active"));
        p.classList.add("active");
        const mins = Number(p.dataset.mins);
        setTimerMinutes(mins, mins === 10 ? "Rest & Reset" : "Ready for Deep Work");
      });
    });
    $("#timer-set-custom-btn").addEventListener("click", () => {
      const mins = Number($("#timer-custom-mins").value) || 25;
      $$("#timer-presets .pill").forEach((x) => x.classList.remove("active"));
      setTimerMinutes(mins, `Custom ${mins}m Focus`);
    });
    $("#timer-subject-select").addEventListener("change", (e) => {
      state.routine.timerSubjectId = e.target.value;
      saveLocalCache();
    });
    $("#timer-start-btn").addEventListener("click", () => {
      if (timerRunning) {
        clearInterval(timerInterval);
        timerRunning = false;
        $("#timer-start-btn").textContent = "▶ Resume";
        $("#timer-state-label").textContent = "Paused";
      } else {
        timerRunning = true;
        $("#timer-start-btn").textContent = "⏸ Pause";
        $("#timer-state-label").textContent = "Deep Focus Active";
        timerInterval = setInterval(() => {
          timerRemainSec -= 1;
          updateTimerUI();
          if (timerRemainSec <= 0) {
            clearInterval(timerInterval);
            timerRunning = false;
            $("#timer-start-btn").textContent = "▶ Start Focus";
            $("#timer-state-label").textContent = "Session Complete!";
            const minsCompleted = Math.max(1, Math.round(timerTotalSec / 60));
            state.profile.focusMinutes = (state.profile.focusMinutes || 0) + minsCompleted;
            const subjId = $("#timer-subject-select").value;
            if (subjId) {
              const s = state.subjects.find((x) => x.id === subjId);
              if (s) s.loggedMinutes = (s.loggedMinutes || 0) + minsCompleted;
              if (backendOnline) api("POST", `/api/subjects/${encodeURIComponent(subjId)}/log-focus`, { minutes: minsCompleted, xp: 30 }).catch(() => {});
            }
            addXP(30, "focus");
            creditStudyReward(5, 25, `Focus Session (${minsCompleted}m)`);
            launchConfetti();
            showToast(`Focus session (${minsCompleted}m) logged! +30 XP & +₹5 Cashback`);
            renderSubjects();
          }
        }, 1000);
      }
    });
    $("#timer-reset-btn").addEventListener("click", () => {
      setTimerMinutes(Math.round(timerTotalSec / 60), "Ready for Deep Work");
    });

    $$(".sound-btns .pill").forEach((p) => {
      p.addEventListener("click", () => {
        $$(".sound-btns .pill").forEach((x) => x.classList.remove("active"));
        p.classList.add("active");
        startFocusAudio(p.dataset.sound);
      });
    });

    // Routine Protocols & Timed Habits
    $("#routine-template-select").addEventListener("change", (e) => {
      const id = e.target.value;
      const proto = state.routine.protocols[id];
      if (!proto) return;
      state.routine.activeProtocolId = id;
      state.routine.habits = clone(proto.habits || []);
      saveLocalCache();
      renderRoutine();
      renderOverview();
      if (backendOnline) api("PUT", "/api/routine", { activeProtocolId: id, habits: state.routine.habits }).catch(() => {});
      showToast(`Loaded "${proto.name}"!`);
    });

    $("#save-protocol-btn").addEventListener("click", async () => {
      const name = prompt("Name your custom routine protocol:", "My Custom Routine");
      if (!name || !name.trim()) return;
      const id = "proto_" + Date.now();
      const proto = { id, name: name.trim(), description: "Custom user protocol", habits: clone(state.routine.habits) };
      state.routine.protocols[id] = proto;
      state.routine.activeProtocolId = id;
      saveLocalCache();
      renderRoutine();
      if (backendOnline) api("POST", "/api/routine/protocols", proto).catch(() => {});
      showToast(`Saved protocol "${proto.name}"!`);
    });

    $("#delete-protocol-btn").addEventListener("click", async () => {
      const id = state.routine.activeProtocolId;
      if (["scholar", "athlete", "calm"].includes(id)) return;
      delete state.routine.protocols[id];
      state.routine.activeProtocolId = "scholar";
      state.routine.habits = clone(state.routine.protocols.scholar.habits);
      saveLocalCache();
      renderRoutine();
      if (backendOnline) api("DELETE", `/api/routine/protocols/${encodeURIComponent(id)}`).catch(() => {});
      showToast("Custom protocol deleted.");
    });

    $("#add-habit-modal-btn").addEventListener("click", () => openHabitModal(null));
    $("#habit-form").addEventListener("submit", async (e) => {
      e.preventDefault();
      const editId = $("#habit-edit-id").value;
      const habitObj = {
        id: editId || "h_" + Date.now(),
        text: $("#habit-text").value.trim(),
        time: $("#habit-time").value,
        duration: Number($("#habit-duration").value) || 20,
        phase: $("#habit-phase").value,
        subjectId: $("#habit-subject").value,
        days: getSelectedDays("#habit-days-picker"),
        streak: 1,
        done: false
      };
      if (editId) {
        const idx = state.routine.habits.findIndex((x) => x.id === editId);
        if (idx >= 0) {
          habitObj.streak = state.routine.habits[idx].streak;
          habitObj.done = state.routine.habits[idx].done;
          state.routine.habits[idx] = habitObj;
        }
        if (backendOnline) api("PATCH", `/api/routine/habits/${encodeURIComponent(editId)}`, habitObj).catch(() => {});
      } else {
        state.routine.habits.push(habitObj);
        if (backendOnline) api("POST", "/api/routine/habits", habitObj).catch(() => {});
      }
      state.routine.habits.sort((a, b) => (a.time || "00:00").localeCompare(b.time || "00:00"));
      if (state.routine.protocols[state.routine.activeProtocolId]) {
        state.routine.protocols[state.routine.activeProtocolId].habits = clone(state.routine.habits);
      }
      saveLocalCache();
      $("#habit-modal").classList.add("hidden");
      renderRoutine();
      renderOverview();
      showToast("Timed habit saved!");
    });

    $("#sync-routine-to-plan-btn").addEventListener("click", () => {
      switchView("planner");
      triggerPlanGeneration(todayISO(), false);
    });

    $$("#routine-challenge-chips .pill").forEach((p) => {
      p.addEventListener("click", () => {
        $("#routine-coach-output").innerHTML = window.ASTRA_AI.analyzeRoutine(p.dataset.issue, state);
      });
    });
    $("#analyze-routine-btn").addEventListener("click", () => {
      $("#routine-coach-output").innerHTML = window.ASTRA_AI.analyzeRoutine("", state);
    });

    // Mentors
    $("#mentor-chat-form").addEventListener("submit", (e) => {
      e.preventDefault();
      const input = $("#mentor-chat-input");
      const val = input.value.trim();
      if (!val) return;
      input.value = "";
      sendMentorMessage(val);
    });
    $("#add-mentor-btn").addEventListener("click", () => openMentorModal(null));
    $("#edit-mentor-btn").addEventListener("click", () => {
      const m = state.mentors.list.find((x) => x.id === state.mentors.selectedMentorId);
      if (m) openMentorModal(m);
    });
    $("#reset-mentor-chat-btn").addEventListener("click", () => {
      const m = state.mentors.list.find((x) => x.id === state.mentors.selectedMentorId);
      if (!m) return;
      state.mentors.chats[m.id] = [{ sender: "ai", text: m.greeting, ts: Date.now() }];
      saveLocalCache();
      renderMentors();
      if (backendOnline) api("DELETE", `/api/mentors/${encodeURIComponent(m.id)}/chat`).catch(() => {});
      showToast("Conversation cleared.");
    });
    $("#mentor-form").addEventListener("submit", async (e) => {
      e.preventDefault();
      const editId = $("#mentor-edit-id").value;
      const playbook = $("#mentor-playbook-inp").value.split("\n").map((s) => s.trim()).filter(Boolean);
      const payload = {
        name: $("#mentor-name-inp").value.trim(),
        avatar: $("#mentor-avatar-inp").value.trim() || "🧠",
        role: $("#mentor-role-inp").value.trim(),
        specialty: $("#mentor-spec-inp").value.trim(),
        style: $("#mentor-style-inp").value.trim(),
        playbook: playbook.length ? playbook : ["Stay consistent."]
      };
      if (editId) {
        const idx = state.mentors.list.findIndex((m) => m.id === editId);
        if (idx >= 0) state.mentors.list[idx] = { ...state.mentors.list[idx], ...payload };
        if (backendOnline) api("PATCH", `/api/mentors/${encodeURIComponent(editId)}`, payload).catch(() => {});
      } else {
        const id = "mentor_" + Date.now();
        const m = {
          id,
          ...payload,
          prompts: ["Build a custom time-blocked week", `How do I excel in ${payload.specialty}?`],
          greeting: `Hi! I'm ${payload.name}. Let's build a winning routine for ${payload.specialty}.`,
          isCustom: true
        };
        state.mentors.list.push(m);
        state.mentors.chats[id] = [{ sender: "ai", text: m.greeting, ts: Date.now() }];
        state.mentors.selectedMentorId = id;
        if (backendOnline) api("POST", "/api/mentors", m).catch(() => {});
      }
      saveLocalCache();
      $("#mentor-modal").classList.add("hidden");
      renderMentors();
      renderOverview();
      showToast("Mentor saved!");
    });
    $("#delete-mentor-btn").addEventListener("click", () => {
      const editId = $("#mentor-edit-id").value;
      if (!editId || state.mentors.list.length <= 1) return;
      state.mentors.list = state.mentors.list.filter((m) => m.id !== editId);
      delete state.mentors.chats[editId];
      state.mentors.selectedMentorId = state.mentors.list[0].id;
      saveLocalCache();
      $("#mentor-modal").classList.add("hidden");
      renderMentors();
      if (backendOnline) api("DELETE", `/api/mentors/${encodeURIComponent(editId)}`).catch(() => {});
      showToast("Mentor removed.");
    });

    $("#book-mentor-btn").addEventListener("click", () => {
      const active = state.mentors.list.find((m) => m.id === state.mentors.selectedMentorId) || state.mentors.list[0];
      const slot = $("#mentor-slot-input").value.trim() || "Tomorrow · 17:00 (25m Strategy Review)";
      const sess = { id: "sess_" + Date.now(), mentorId: active.id, mentor: `${active.avatar} ${active.name}`, slot };
      state.mentors.bookedSessions.unshift(sess);
      state.mentors.bookedSessions = state.mentors.bookedSessions.slice(0, 8);
      $("#mentor-slot-input").value = "";
      saveLocalCache();
      renderMentors();
      if (backendOnline) api("POST", "/api/mentors/sessions", sess).catch(() => {});
      showToast(`1-on-1 scheduled with ${active.name}!`);
    });

    // Field Finder
    $$("#profiler-sliders input[type='range']").forEach((inp) => {
      inp.addEventListener("input", () => {
        const t = inp.dataset.trait;
        state.fields.profilerTraits[t] = Number(inp.value);
        $(`#val-${t}`).textContent = inp.value;
        saveLocalCache();
        renderFieldFinder();
        renderOverview();
        if (backendOnline) api("PUT", "/api/fields/profiler", { profilerTraits: state.fields.profilerTraits }).catch(() => {});
      });
    });
    $$("#interest-tags-picker .chip").forEach((ch) => {
      ch.addEventListener("click", () => {
        const tag = ch.dataset.tag;
        const idx = state.fields.profilerTags.indexOf(tag);
        if (idx >= 0) state.fields.profilerTags.splice(idx, 1);
        else state.fields.profilerTags.push(tag);
        saveLocalCache();
        renderFieldFinder();
        renderOverview();
        if (backendOnline) api("PUT", "/api/fields/profiler", { profilerTags: state.fields.profilerTags }).catch(() => {});
      });
    });
    $("#run-field-ai-btn").addEventListener("click", () => {
      renderFieldFinder();
      unlockBadge("finder");
      showToast("AI Field Compatibility Matrix updated!");
    });
    $("#reset-profiler-btn").addEventListener("click", () => {
      state.fields.profilerTraits = { analytical: 75, creative: 60, building: 85, people: 65, theory: 70 };
      state.fields.profilerTags = ["ai", "design"];
      saveLocalCache();
      renderFieldFinder();
      if (backendOnline) api("PUT", "/api/fields/profiler", state.fields).catch(() => {});
    });
    $("#compare-field-a").addEventListener("change", renderFieldComparator);
    $("#compare-field-b").addEventListener("change", renderFieldComparator);
    $("#add-field-btn").addEventListener("click", () => openFieldModal(null));
    $("#field-form").addEventListener("submit", async (e) => {
      e.preventDefault();
      const editId = $("#field-edit-id").value;
      const payload = {
        name: $("#field-name-inp").value.trim(),
        icon: $("#field-icon-inp").value.trim() || "🎯",
        demand: $("#field-demand-inp").value.trim(),
        salaryBand: $("#field-salary-inp").value.trim(),
        dayInLife: $("#field-day-inp").value.trim(),
        first90Days: $("#field-90-inp").value.trim(),
        traits: clone(state.fields.profilerTraits),
        tags: clone(state.fields.profilerTags),
        learningCurve: "Custom Tailored"
      };
      if (editId) {
        const idx = state.fields.list.findIndex((f) => f.id === editId);
        if (idx >= 0) state.fields.list[idx] = { ...state.fields.list[idx], ...payload };
        if (backendOnline) api("PATCH", `/api/fields/${encodeURIComponent(editId)}`, payload).catch(() => {});
      } else {
        const field = { id: "field_" + Date.now(), ...payload, isCustom: true };
        state.fields.list.push(field);
        if (backendOnline) api("POST", "/api/fields", field).catch(() => {});
      }
      saveLocalCache();
      $("#field-modal").classList.add("hidden");
      renderFieldFinder();
      showToast("Career field saved!");
    });

    // Flashcards & Notes
    $("#flashcard-3d").addEventListener("click", () => $("#flashcard-3d").classList.toggle("flipped"));
    $("#fc-next-btn").addEventListener("click", () => {
      flashcardIndex += 1;
      renderRecall();
    });
    $("#fc-prev-btn").addEventListener("click", () => {
      flashcardIndex -= 1;
      renderRecall();
    });
    $("#fc-mastered-btn").addEventListener("click", () => {
      addXP(15);
      flashcardIndex += 1;
      renderRecall();
      showToast("Recall locked in! +15 XP");
    });
    $("#fc-delete-btn").addEventListener("click", () => {
      const cards = getFilteredFlashcards();
      const cur = cards[flashcardIndex];
      if (!cur) return;
      const subj = state.subjects.find((s) => s.id === cur.subjectId);
      if (!subj) return;
      subj.flashcards.splice(cur.cardIdx, 1);
      patchSubject(subj.id, { flashcards: subj.flashcards });
      renderRecall();
      showToast("Flashcard deleted.");
    });
    $("#recall-subject-filter").addEventListener("change", () => {
      flashcardIndex = 0;
      renderRecall();
    });
    $("#open-add-fc-modal-btn").addEventListener("click", () => {
      renderSubjectSelects();
      $("#flashcard-modal").classList.remove("hidden");
    });
    $("#flashcard-form").addEventListener("submit", (e) => {
      e.preventDefault();
      const sid = $("#fc-new-subject").value;
      const subj = state.subjects.find((s) => s.id === sid);
      if (!subj) return;
      const card = { id: "fc_" + Date.now(), q: $("#fc-new-q").value.trim(), a: $("#fc-new-a").value.trim() };
      subj.flashcards = [...(subj.flashcards || []), card];
      patchSubject(subj.id, { flashcards: subj.flashcards });
      e.target.reset();
      $("#flashcard-modal").classList.add("hidden");
      renderRecall();
      showToast(`Flashcard added to ${subj.name}!`);
    });

    // Notes pages
    let noteTimeout = null;
    const syncActiveNote = () => {
      const page = state.notes.pages.find((p) => p.id === state.notes.activePageId);
      if (!page) return;
      $("#notes-saved-pill").textContent = "Saving...";
      page.title = $("#note-page-title-input").value.trim() || "Untitled Note";
      page.subjectId = $("#note-page-subject-select").value;
      page.content = $("#study-scratchpad").value;
      clearTimeout(noteTimeout);
      noteTimeout = setTimeout(() => {
        saveLocalCache();
        if (backendOnline) {
          api("PATCH", `/api/notes/${encodeURIComponent(page.id)}`, {
            title: page.title,
            subjectId: page.subjectId,
            content: page.content
          }).catch(() => {});
        }
        $("#notes-saved-pill").textContent = "Saved ✓";
        const activeTab = $(`.pill[data-note-id="${page.id}"]`);
        if (activeTab) activeTab.textContent = page.title;
      }, 350);
    };
    $("#study-scratchpad").addEventListener("input", syncActiveNote);
    $("#note-page-title-input").addEventListener("input", syncActiveNote);
    $("#note-page-subject-select").addEventListener("change", syncActiveNote);
    $("#new-note-page-btn").addEventListener("click", async () => {
      const title = prompt("New note page title:", `Study Note ${state.notes.pages.length + 1}`);
      if (!title || !title.trim()) return;
      const page = { id: "note_" + Date.now(), title: title.trim(), subjectId: "", content: "", updatedAt: new Date().toISOString() };
      state.notes.pages.unshift(page);
      state.notes.activePageId = page.id;
      saveLocalCache();
      renderNotesPages();
      if (backendOnline) api("POST", "/api/notes", page).catch(() => {});
    });
    $("#delete-note-page-btn").addEventListener("click", () => {
      if (state.notes.pages.length <= 1) return showToast("Keep at least 1 note page.");
      const id = state.notes.activePageId;
      state.notes.pages = state.notes.pages.filter((p) => p.id !== id);
      state.notes.activePageId = state.notes.pages[0].id;
      saveLocalCache();
      renderNotesPages();
      if (backendOnline) api("DELETE", `/api/notes/${encodeURIComponent(id)}`).catch(() => {});
    });

    // Settings, Profile, Backup & Command Palette
    $("#cmd-palette-btn").addEventListener("click", openCmdPalette);
    $("#mobile-cmd-btn").addEventListener("click", openCmdPalette);
    $("#cmd-search-input").addEventListener("input", (e) => renderCmdResults(e.target.value));
    $("#cmd-modal").addEventListener("click", (e) => {
      if (e.target.id === "cmd-modal") $("#cmd-modal").classList.add("hidden");
    });

    $("#open-api-modal-btn").addEventListener("click", openSettingsModal);
    $("#open-profile-settings-btn").addEventListener("click", openSettingsModal);

    $("#profile-settings-form").addEventListener("submit", async (e) => {
      e.preventDefault();
      state.profile.name = $("#pref-user-name").value.trim() || "Scholar";
      state.profile.dailyFocusGoalMins = Number($("#pref-daily-goal").value) || 180;
      state.profile.customAccent = $("#pref-custom-accent").value;
      applyTheme(state.profile.theme, true);
      renderUserLevel();
      showToast("Profile & theme accent saved!");
    });
    $("#reset-accent-btn").addEventListener("click", () => {
      state.profile.customAccent = "";
      applyTheme(state.profile.theme, true);
      showToast("Reset accent to theme default.");
    });

    $("#api-settings-form").addEventListener("submit", (e) => {
      e.preventDefault();
      const key = $("#gemini-api-key-input").value.trim();
      if (key) localStorage.setItem("astra_gemini_key", key);
      else localStorage.removeItem("astra_gemini_key");
      renderUserLevel();
      showToast(key ? "Gemini Live AI enabled!" : "Switched to Smart Local AI.");
    });
    $("#clear-api-key-btn").addEventListener("click", () => {
      localStorage.removeItem("astra_gemini_key");
      $("#gemini-api-key-input").value = "";
      renderUserLevel();
      showToast("Using Smart Local AI mode.");
    });

    $("#download-backup-btn").addEventListener("click", () => {
      if (backendOnline) {
        window.location.href = "/api/backup";
      } else {
        const blob = new Blob([JSON.stringify(state, null, 2)], { type: "application/json" });
        const a = document.createElement("a");
        a.href = URL.createObjectURL(blob);
        a.download = `astramentor-backup-${todayISO()}.json`;
        a.click();
      }
      showToast("Backup downloaded!");
    });

    $("#restore-backup-input").addEventListener("change", async (e) => {
      const file = e.target.files?.[0];
      if (!file) return;
      try {
        const parsed = JSON.parse(await file.text());
        if (backendOnline) {
          const res = await api("POST", "/api/backup/restore", parsed);
          state = res.state;
        } else {
          state = parsed;
        }
        saveLocalCache();
        renderAll();
        $("#api-modal").classList.add("hidden");
        showToast("Backup restored successfully!");
      } catch {
        showToast("Invalid backup JSON file.");
      }
      e.target.value = "";
    });

    $("#reset-all-data-btn").addEventListener("click", async () => {
      if (!confirm("Reset all subjects, routines, plans, and notes to defaults?")) return;
      if (backendOnline) {
        const res = await api("POST", "/api/state/reset");
        state = res.state;
      } else {
        state = buildFallbackState();
      }
      saveLocalCache();
      renderAll();
      $("#api-modal").classList.add("hidden");
      showToast("Workspace reset to defaults.");
    });

    // ₹99 Pro, Earning & Future-Tech Lab Events
    $("#activate-free-trial-btn").addEventListener("click", activateFreeTrial);
    $("#open-checkout-pro-btn").addEventListener("click", () => openCheckoutModal("pro99"));
    $("#open-checkout-creator-btn").addEventListener("click", () => openCheckoutModal("creator249"));

    $("#checkout-form").addEventListener("submit", async (e) => {
      e.preventDefault();
      const planId = $("#checkout-plan-id").value;
      const upiId = $("#checkout-upi-inp").value.trim();
      const utr = $("#checkout-utr-inp").value.trim();
      const applyWalletCashback = $("#checkout-use-cashback").checked;
      if (backendOnline) {
        const res = await api("POST", "/api/billing/subscribe", { planId, upiId, utr, applyWalletCashback });
        state.billing = res.billing;
        state.earning = res.earning;
      } else {
        state.billing.planId = planId;
        state.billing.status = "active";
        state.billing.upiId = upiId;
      }
      saveLocalCache();
      $("#checkout-modal").classList.add("hidden");
      renderEarningLab();
      launchConfetti();
      showToast(`Activated ${planId === "creator249" ? "Creator Elite" : "Astra Pro ₹99/mo"}!`);
    });

    // Receiving UPI Connect Events
    $("#merchant-upi-form").addEventListener("submit", async (e) => {
      e.preventDefault();
      const upiId = $("#merchant-upi-id-inp").value.trim();
      const payeeName = $("#merchant-payee-name-inp").value.trim() || "AstraMentor";
      if (!/^[a-zA-Z0-9._-]{2,}@[a-zA-Z0-9]{2,}$/.test(upiId)) {
        return showToast("Enter a valid UPI ID (e.g. name@okaxis or 98xxxx@ybl)");
      }
      if (backendOnline) {
        try {
          const res = await api("PUT", "/api/billing/merchant-upi", { upiId, payeeName });
          state.billing = res.billing;
        } catch (err) {
          return showToast(err.message);
        }
      } else {
        state.billing.merchantUpi = { upiId, payeeName, connected: true, updatedAt: new Date().toISOString() };
      }
      saveLocalCache();
      renderMerchantUpiPanel();
      showToast(`Receiving UPI connected: ${upiId}!`);
    });

    $("#disconnect-merchant-upi-btn").addEventListener("click", async () => {
      if (backendOnline) {
        const res = await api("DELETE", "/api/billing/merchant-upi");
        state.billing = res.billing;
      } else {
        state.billing.merchantUpi = { upiId: "", payeeName: "AstraMentor", connected: false, updatedAt: null };
      }
      saveLocalCache();
      renderMerchantUpiPanel();
      showToast("Receiving UPI disconnected.");
    });

    $("#refresh-merchant-qr-btn").addEventListener("click", renderMerchantUpiPanel);
    $("#copy-upi-pay-link-btn").addEventListener("click", () => {
      const m = state.billing?.merchantUpi;
      if (!m?.upiId) return;
      const amt = Number($("#merchant-qr-amt-inp").value) || 99;
      const uri = buildClientUpiUri({ upiId: m.upiId, payeeName: m.payeeName, amountINR: amt, note: `AstraMentor ₹${amt}` });
      navigator.clipboard?.writeText(uri).catch(() => {});
      showToast("Copied NPCI UPI Payment Link!");
    });

    $("#record-manual-upi-btn").addEventListener("click", async () => {
      if (!state.billing?.merchantUpi?.connected) return showToast("Connect your receiving UPI ID first.");
      const amt = Number(prompt("Amount received (₹):", "99")) || 99;
      const utr = prompt("Enter 12-digit UTR / UPI Ref No.:", "432198765432");
      if (!utr || !utr.trim()) return;
      if (backendOnline) {
        const res = await api("POST", "/api/billing/record-payment", { amountINR: amt, utr: utr.trim(), purpose: "Direct UPI Payment" });
        state.billing = res.billing;
      } else {
        state.billing.receivedPayments.unshift({ id: "pay_" + Date.now(), amountINR: amt, utr: utr.trim(), receiverUpi: state.billing.merchantUpi.upiId, purpose: "Direct UPI Payment" });
      }
      saveLocalCache();
      renderMerchantUpiPanel();
      showToast(`Logged ₹${amt} UPI receipt (UTR ${utr.trim()})!`);
    });

    $("#withdraw-wallet-btn").addEventListener("click", async () => {
      const bal = state.earning?.walletBalanceINR || 0;
      if (bal <= 0) return showToast("Earn ₹ cashback via streaks, Viva, or bounties first!");
      const upi = prompt(`Withdraw ₹${bal} to UPI ID:`, state.billing?.upiId || "name@upi");
      if (!upi || !upi.trim()) return;
      if (backendOnline) {
        const res = await api("POST", "/api/earning/withdraw", { amountINR: bal, upiId: upi.trim() });
        state.earning = res.earning;
      } else {
        state.earning.walletBalanceINR = 0;
      }
      saveLocalCache();
      renderEarningLab();
      showToast(`₹${bal} payout queued to ${upi.trim()}!`);
    });

    $("#biosync-battery-slider").addEventListener("input", (e) => {
      state.earning.energyBattery = Number(e.target.value);
      $("#biosync-battery-val").textContent = `${e.target.value}%`;
    });
    $$("#biosync-mood-pills .pill").forEach((p) => {
      p.addEventListener("click", () => {
        $$("#biosync-mood-pills .pill").forEach((x) => x.classList.remove("active"));
        p.classList.add("active");
        state.earning.energyMood = p.dataset.mood;
      });
    });
    $("#run-biosync-btn").addEventListener("click", async () => {
      const battery = Number($("#biosync-battery-slider").value) || 75;
      const mood = state.earning.energyMood || "sharp";
      const dateStr = todayISO();
      const nowTime = currentHHMM();
      if (backendOnline) {
        const res = await api("POST", "/api/advanced/biosync", { battery, mood, dateStr, currentTime: nowTime });
        state.planner.plansByDate[dateStr] = res.plan;
        state.earning = res.earning;
      } else {
        const res = window.ASTRA_AI.bioSyncRewire({ battery, mood, state, dateStr, currentTime: nowTime });
        state.planner.plansByDate[dateStr] = { blocks: res.blocks, rationale: res.rationale };
      }
      saveLocalCache();
      renderDayPlan();
      renderOverview();
      $("#biosync-result-box").innerHTML = `<strong>Rewired!</strong> ${escapeHtml(state.planner.plansByDate[dateStr].rationale)}`;
      showToast("Today's schedule adapted to your Brain Battery!");
    });

    $("#sim-extra-hrs").addEventListener("input", drawFutureSimChart);
    $$("#horizon-pills .pill").forEach((p) => {
      p.addEventListener("click", () => {
        $$("#horizon-pills .pill").forEach((x) => x.classList.remove("active"));
        p.classList.add("active");
        simHorizonDays = Number(p.dataset.days) || 90;
        drawFutureSimChart();
      });
    });

    $("#viva-start-btn").addEventListener("click", startVivaQuestion);
    $("#viva-submit-btn").addEventListener("click", async () => {
      if (!currentVivaItem) return showToast("Click 'Start Viva Question' first.");
      clearInterval(vivaInterval);
      const userAnswer = $("#viva-answer-input").value.trim();
      let evalRes;
      if (backendOnline) {
        const res = await api("POST", "/api/advanced/viva-submit", { ...currentVivaItem, userAnswer });
        evalRes = res.evalRes;
        state.earning = res.earning;
        state.profile = res.profile;
      } else {
        evalRes = window.ASTRA_AI.evaluateVivaAnswer({ ...currentVivaItem, userAnswer });
        if (evalRes.score >= 80) creditStudyReward(5, 40, `Viva Distinction (${evalRes.score}%)`);
      }
      saveLocalCache();
      const box = $("#viva-feedback-box");
      box.classList.remove("hidden");
      box.innerHTML = `<strong>Score: ${evalRes.score}%</strong> — ${escapeHtml(evalRes.verdict)}<br><span class="muted">Expected answer: ${escapeHtml(currentVivaItem.expectedAnswer)}</span>`;
      renderEarningLab();
      renderUserLevel();
      if (evalRes.score >= 80) launchConfetti();
    });

    $("#contract-form").addEventListener("submit", async (e) => {
      e.preventDefault();
      const title = $("#contract-title-inp").value.trim();
      const rewardINR = Number($("#contract-reward-inp").value) || 20;
      if (!title) return;
      if (backendOnline) {
        const res = await api("POST", "/api/earning/contracts", { title, rewardINR, penaltyCoins: 30 });
        state.earning = res.earning;
      } else {
        state.earning.contracts.unshift({ id: "cnt_" + Date.now(), title, rewardINR, penaltyCoins: 30, status: "active" });
      }
      e.target.reset();
      $("#contract-reward-inp").value = "20";
      saveLocalCache();
      renderEarningLab();
      showToast("Accountability contract locked!");
    });

    $("#add-bounty-btn").addEventListener("click", async () => {
      const title = prompt("Enter freelance gig / micro-bounty title:", "Build an Automation Dashboard for a Client");
      if (!title || !title.trim()) return;
      const pay = Number(prompt("Estimated client pay (₹):", "2000")) || 2000;
      const payload = { title: title.trim(), estPayINR: pay, subjectId: state.selectedSubjectId, rewardBonusINR: 25 };
      if (backendOnline) {
        const res = await api("POST", "/api/earning/bounties", payload);
        state.earning = res.earning;
      } else {
        state.earning.bounties.unshift({ id: "bnt_" + Date.now(), ...payload, difficulty: "Custom", timeNeeded: "3 hrs", deliverable: "Live prototype", claimed: false, completed: false });
      }
      saveLocalCache();
      renderEarningLab();
      showToast("Custom micro-bounty added!");
    });

    $("#publish-pack-btn").addEventListener("click", async () => {
      const title = prompt("Name your Study/Routine Pack to publish:", `${state.routine.protocols[state.routine.activeProtocolId]?.name || "My Routine"} + Mastery Blueprint`);
      if (!title || !title.trim()) return;
      const priceINR = Number(prompt("Set pack price in ₹ (you earn 80%):", "99")) || 99;
      if (backendOnline) {
        const res = await api("POST", "/api/earning/packs", { title: title.trim(), priceINR });
        state.earning = res.earning;
        if (res.profile) state.profile = res.profile;
      } else {
        state.earning.marketplacePacks.unshift({ id: "pack_" + Date.now(), title: title.trim(), author: state.profile.name, priceINR, sales: 0, earningsINR: 0, type: "Routine + Subject Pack", isMine: true });
      }
      saveLocalCache();
      renderEarningLab();
      renderUserLevel();
      showToast("Published to Creator Marketplace!");
    });

    document.addEventListener("keydown", (e) => {
      if ((e.ctrlKey || e.metaKey) && e.key.toLowerCase() === "k") {
        e.preventDefault();
        openCmdPalette();
      } else if (e.key === "Escape") {
        $$(".modal-backdrop").forEach((m) => m.classList.add("hidden"));
      } else if (
        e.code === "Space" &&
        state.profile.activeView === "recall" &&
        !["TEXTAREA", "INPUT", "SELECT"].includes(document.activeElement.tagName)
      ) {
        e.preventDefault();
        $("#flashcard-3d").classList.toggle("flipped");
      }
    });
  }

  function startLiveClock() {
    const updateClock = () => {
      const now = new Date();
      $("#live-date-label").textContent = now.toLocaleDateString(undefined, { weekday: "long", month: "short", day: "numeric" });
      $("#live-clock-pill").textContent = now.toLocaleTimeString(undefined, { hour12: false });
    };
    updateClock();
    setInterval(updateClock, 1000);
    setInterval(() => renderNowCard(), 30000);
  }

  function renderAll() {
    applyTheme(state.profile.theme || "nebula", false);
    renderUserLevel();
    renderSubjectSelects();
    renderOverview();
    renderSubjects();
    renderDayPlan();
    renderRoutine();
    updateTimerUI();
    renderMentors();
    renderFieldFinder();
    renderRecall();
    renderEarningLab();
    switchView(state.profile.activeView || "overview", false);
  }

  /* ---------------- Bootstrap ---------------- */
  async function init() {
    state = loadLocalCache();
    try {
      const healthRes = await fetch("/api/health");
      if (healthRes.ok) {
        serverInfo = await healthRes.json();
        const stateRes = await fetch("/api/state");
        if (stateRes.ok) {
          const payload = await stateRes.json();
          if (payload.state) state = payload.state;
          updateBackendBadge(true, "Server Synced");
          saveLocalCache();
        }
      } else {
        updateBackendBadge(false, "Offline Local Mode");
      }
    } catch {
      updateBackendBadge(false, "Offline Local Mode");
    }

    renderAll();
    wireEvents();
    startLiveClock();
    initAmbientCanvas();
  }

  document.addEventListener("DOMContentLoaded", init);
})();
