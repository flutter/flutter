/* ==========================================================================
   AstraMentor AI — Time-Aware Scheduling, Routine & Career Engine
   Shared between Browser (window.ASTRA_AI) and Node.js Backend (module.exports)
   ========================================================================== */

(function (root) {
  const WEEKDAYS = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"];

  const ASTRA_AI = {
    getApiKey() {
      if (typeof localStorage !== "undefined") {
        return localStorage.getItem("astra_gemini_key") || "";
      }
      return (typeof process !== "undefined" && process.env && process.env.GEMINI_API_KEY) || "";
    },

    async callGemini(prompt, systemInstruction = "", overrideKey = "") {
      const key = overrideKey || this.getApiKey();
      if (!key) return null;
      try {
        const url = `https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-flash:generateContent?key=${encodeURIComponent(key)}`;
        const body = {
          contents: [{ role: "user", parts: [{ text: prompt }] }]
        };
        if (systemInstruction) {
          body.systemInstruction = { parts: [{ text: systemInstruction }] };
        }
        const res = await fetch(url, {
          method: "POST",
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify(body)
        });
        if (!res.ok) return null;
        const json = await res.json();
        return json?.candidates?.[0]?.content?.parts?.[0]?.text || null;
      } catch {
        return null;
      }
    },

    timeToMinutes(hhmm) {
      const parts = String(hhmm || "07:00").split(":");
      const h = Number(parts[0]) || 0;
      const m = Number(parts[1]) || 0;
      return h * 60 + m;
    },

    minutesToTime(totalMins) {
      const wrapped = ((Math.round(totalMins) % 1440) + 1440) % 1440;
      const h = Math.floor(wrapped / 60);
      const m = wrapped % 60;
      return `${String(h).padStart(2, "0")}:${String(m).padStart(2, "0")}`;
    },

    getWeekdayFromDate(dateStr) {
      if (!dateStr) return WEEKDAYS[new Date().getDay()];
      const [y, m, d] = dateStr.split("-").map(Number);
      const dt = new Date(y, (m || 1) - 1, d || 1);
      return WEEKDAYS[dt.getDay()];
    },

    getPhaseForMinute(min, wakeMin) {
      const norm = min >= 1440 ? min - 1440 : min;
      if (norm < 12 * 60 && norm >= Math.min(wakeMin, 5 * 60)) return "morning";
      if (norm >= 12 * 60 && norm < 17 * 60) return "afternoon";
      if (norm >= 17 * 60 && norm < 21 * 60) return "evening";
      return "night";
    },

    /**
     * Collision-free, time-aware Day Plan generator.
     * Respects wake/sleep, fixed commitments, routine habits for the weekday,
     * subject preferred times, session lengths, priorities, and optional "fromNow".
     */
    generateDayPlan({
      wake = "07:00",
      sleep = "22:30",
      peakStart = "08:30",
      peakEnd = "12:00",
      chronotype = "morning",
      intensity = "balanced",
      breakLengthMins = 15,
      includeRoutineInPlan = true,
      goal = "Deep mastery sprint",
      subjects = [],
      fixedCommitments = [],
      habits = [],
      dateStr = "",
      fromNow = false,
      currentTime = ""
    }) {
      const weekday = this.getWeekdayFromDate(dateStr);
      const wakeMin = this.timeToMinutes(wake);
      let sleepMin = this.timeToMinutes(sleep);
      if (sleepMin <= wakeMin) sleepMin += 1440;

      let startCursor = wakeMin;
      if (fromNow && currentTime) {
        let nowMin = this.timeToMinutes(currentTime);
        if (nowMin < wakeMin - 120) nowMin += 1440; // past midnight before sleep
        // round up to next 5-min mark
        nowMin = Math.ceil(nowMin / 5) * 5;
        startCursor = Math.max(wakeMin, Math.min(nowMin, sleepMin - 20));
      }

      const normalizeWindowTime = (hhmm) => {
        let m = this.timeToMinutes(hhmm);
        if (m < wakeMin - 60) m += 1440;
        return m;
      };

      const blocks = [];
      const occupied = []; // [startMin, endMin]

      const overlaps = (s, e) => occupied.some(([os, oe]) => s < oe && e > os);
      const addOccupied = (s, e) => {
        occupied.push([s, e]);
        occupied.sort((a, b) => a[0] - b[0]);
      };

      // 1. Place enabled fixed commitments for this weekday
      (fixedCommitments || []).forEach((fc) => {
        if (fc.enabled === false) return;
        if (Array.isArray(fc.days) && fc.days.length && !fc.days.includes(weekday)) return;
        const s = normalizeWindowTime(fc.start);
        let e = normalizeWindowTime(fc.end);
        if (e <= s) e += 1440;
        if (e <= startCursor || s >= sleepMin) return;
        const clippedS = Math.max(s, startCursor);
        const clippedE = Math.min(e, sleepMin);
        const dur = clippedE - clippedS;
        if (dur < 10) return;
        addOccupied(clippedS, clippedE);
        blocks.push({
          id: "blk_" + fc.id + "_" + Math.random().toString(36).slice(2, 6),
          time: this.minutesToTime(clippedS),
          duration: dur,
          title: fc.title,
          type: "fixed",
          tag: `📌 ${fc.category || "Fixed"}`,
          subjectId: "",
          source: "fixed",
          done: false,
          _startMin: clippedS
        });
      });

      // 2. Place timed routine habits for this weekday
      if (includeRoutineInPlan && Array.isArray(habits)) {
        habits.forEach((h) => {
          if (Array.isArray(h.days) && h.days.length && !h.days.includes(weekday)) return;
          if (!h.time) return;
          const s = normalizeWindowTime(h.time);
          const dur = Math.max(10, Number(h.duration) || 20);
          const e = s + dur;
          if (e <= startCursor || s >= sleepMin - 10) return;
          if (overlaps(s, e)) return;
          addOccupied(s, e);
          const subj = subjects.find((x) => x.id === h.subjectId);
          blocks.push({
            id: "blk_hab_" + h.id + "_" + Math.random().toString(36).slice(2, 6),
            time: this.minutesToTime(s),
            duration: dur,
            title: h.text,
            type: h.subjectId ? "deep" : "routine",
            tag: subj ? `${subj.icon} Routine · ${subj.name}` : "◎ Routine Ritual",
            subjectId: h.subjectId || "",
            source: "routine",
            done: Boolean(h.done),
            _startMin: s
          });
        });
      }

      // 3. Build free gaps between startCursor and (sleepMin - 30)
      const planEnd = sleepMin - 35;
      const findNextSlot = (minDur, preferredPhase = "any") => {
        const gaps = [];
        let cur = startCursor;
        for (const [os, oe] of occupied) {
          if (os > cur && cur < planEnd) {
            gaps.push([cur, Math.min(os, planEnd)]);
          }
          cur = Math.max(cur, oe);
        }
        if (cur < planEnd) {
          gaps.push([cur, planEnd]);
        }

        // Prefer gap matching preferredPhase
        if (preferredPhase !== "any") {
          for (const [gs, ge] of gaps) {
            if (ge - gs >= minDur) {
              const phase = this.getPhaseForMinute(gs, wakeMin);
              if (phase === preferredPhase) return gs;
            }
          }
        }
        for (const [gs, ge] of gaps) {
          if (ge - gs >= minDur) return gs;
        }
        return null;
      };

      // Reserve morning anchor if starting near wake time and no routine already covers first 40 mins
      if (!fromNow && !overlaps(startCursor, startCursor + 25) && startCursor + 30 < planEnd) {
        addOccupied(startCursor, startCursor + 25);
        blocks.push({
          id: "blk_anchor_" + Math.random().toString(36).slice(2, 7),
          time: this.minutesToTime(startCursor),
          duration: 25,
          title: "Morning Anchor: Sunlight, Hydration & Daily Intention",
          type: "routine",
          tag: "Anchor",
          subjectId: "",
          source: "ai",
          done: false,
          _startMin: startCursor
        });
      }

      // 4. Schedule study blocks for selected subjects based on priority, sessionMins, and preferredTime
      const fallbackData = root.ASTRA_DATA || (typeof require === "function" ? require("./data.js") : { subjects: [] });
      const chosen = subjects.length ? subjects : (fallbackData.subjects.length ? [fallbackData.subjects[0]] : []);
      const prioScore = { high: 3, medium: 2, low: 1 };
      const sortedSubjects = [...chosen].sort((a, b) => {
        const pd = (prioScore[b.priority] || 2) - (prioScore[a.priority] || 2);
        if (pd !== 0) return pd;
        return (b.weeklyTargetHours || 6) - (a.weeklyTargetHours || 6);
      });

      const mult = intensity === "sprint" ? 1.15 : intensity === "recovery" ? 0.75 : 1.0;
      const maxSessions = intensity === "sprint" ? 5 : intensity === "recovery" ? 2 : 4;
      const gapBreak = Math.max(5, Number(breakLengthMins) || 15);

      let scheduledStudyCount = 0;
      const cycleLimit = Math.max(sortedSubjects.length, maxSessions);

      for (let i = 0; i < cycleLimit && scheduledStudyCount < maxSessions; i++) {
        const subj = sortedSubjects[i % sortedSubjects.length];
        if (!subj) break;
        const baseMins = Number(subj.sessionMins) || 60;
        const dur = Math.max(25, Math.min(120, Math.round((baseMins * mult) / 5) * 5));
        const pref = subj.preferredTime && subj.preferredTime !== "any"
          ? subj.preferredTime
          : (chronotype === "morning" ? "morning" : chronotype === "afternoon" ? "afternoon" : chronotype === "night" ? "evening" : "any");

        const slotStart = findNextSlot(dur + gapBreak, pref) ?? findNextSlot(dur, "any");
        if (slotStart === null) continue;

        const nextMilestone = (subj.roadmap || []).find((r) => !r.done);
        const focusTopic = i === 0 && goal
          ? goal.slice(0, 48)
          : (nextMilestone ? nextMilestone.text.slice(0, 48) : (subj.concepts?.[0] || "Core Practice"));

        addOccupied(slotStart, slotStart + dur);
        blocks.push({
          id: "blk_study_" + Math.random().toString(36).slice(2, 8),
          time: this.minutesToTime(slotStart),
          duration: dur,
          title: `${subj.name}: ${focusTopic}`,
          type: "deep",
          tag: `${subj.icon} ${subj.priority === "high" ? "High Priority" : "Deep Focus"}`,
          subjectId: subj.id,
          source: "ai",
          done: false,
          _startMin: slotStart
        });
        scheduledStudyCount++;

        // Insert recharge break after study block if room
        if (slotStart + dur + gapBreak <= planEnd && !overlaps(slotStart + dur, slotStart + dur + gapBreak)) {
          addOccupied(slotStart + dur, slotStart + dur + gapBreak);
          blocks.push({
            id: "blk_brk_" + Math.random().toString(36).slice(2, 8),
            time: this.minutesToTime(slotStart + dur),
            duration: gapBreak,
            title: "Screen-Free Reset: Walk, Water & Eye Rest",
            type: "break",
            tag: "Recharge",
            subjectId: "",
            source: "ai",
            done: false,
            _startMin: slotStart + dur
          });
        }
      }

      // 5. Add Active Recall slot if space remains
      const recallSlot = findNextSlot(25, "evening") ?? findNextSlot(25, "any");
      if (recallSlot !== null) {
        addOccupied(recallSlot, recallSlot + 25);
        blocks.push({
          id: "blk_recall_" + Math.random().toString(36).slice(2, 8),
          time: this.minutesToTime(recallSlot),
          duration: 25,
          title: "Active Recall Flashcards & Scratchpad Summary",
          type: "deep",
          tag: "⬡ Retention",
          subjectId: sortedSubjects[0]?.id || "",
          source: "ai",
          done: false,
          _startMin: recallSlot
        });
      }

      // 6. Evening shutdown near sleep if not covered
      const shutdownStart = Math.max(startCursor, sleepMin - 30);
      if (!overlaps(shutdownStart, shutdownStart + 20) && shutdownStart < sleepMin) {
        blocks.push({
          id: "blk_shutdown_" + Math.random().toString(36).slice(2, 6),
          time: this.minutesToTime(shutdownStart),
          duration: 20,
          title: "Evening Shutdown: Log Wins & Tomorrow's #1 Task",
          type: "routine",
          tag: "Sleep Prep",
          subjectId: "",
          source: "ai",
          done: false,
          _startMin: shutdownStart
        });
      }

      blocks.sort((a, b) => a._startMin - b._startMin);
      blocks.forEach((b) => delete b._startMin);

      const subjNames = sortedSubjects.map((s) => s.name).slice(0, 3).join(", ");
      const fixedCount = blocks.filter((b) => b.type === "fixed").length;
      const routineCount = blocks.filter((b) => b.source === "routine").length;

      const rationale = `${fromNow ? `Replanned from ${currentTime || "now"}` : `Built full ${weekday} schedule`} (${wake}–${sleep}, peak ${peakStart}–${peakEnd}, "${intensity}" mode). Fitted ${scheduledStudyCount} focus blocks for [${subjNames}] around ${fixedCount} fixed commitments and ${routineCount} timed routine rituals.`;

      return { blocks, rationale };
    },

    analyzeRoutine(issue, state) {
      const habits = state.routine?.habits || state.habits || [];
      const doneHabits = habits.filter((h) => h.done).length;
      const totalHabits = habits.length || 1;
      const rate = Math.round((doneHabits / totalHabits) * 100);
      const totalRoutineMins = habits.reduce((acc, h) => acc + (Number(h.duration) || 20), 0);
      const focusMins = state.profile?.focusMinutes ?? state.focusMinutes ?? 0;

      const guides = {
        procrastination: `<strong>Friction Diagnosis — Start Resistance:</strong> Habit completion is at ${rate}%. Use the <em>2-Minute Launch Protocol</em>: start your earliest scheduled block with the timer set to 15–25m and a concrete micro-output.`,
        burnout: `<strong>Energy Architecture — Preventing the 4 PM Crash:</strong> Your routine currently schedules ${totalRoutineMins}m of rituals daily. Place high-priority subjects inside your peak window (${state.scheduleSettings?.peakStart || "08:30"}–${state.scheduleSettings?.peakEnd || "12:00"}) and keep afternoon blocks lighter.`,
        phone: `<strong>Attention Shield — Dopamine Protection:</strong> Keep your phone outside your desk during your morning anchor and deep focus blocks. Checking feeds fragments working memory for up to 23 minutes.`,
        retention: `<strong>Memory Lock-In — Active Retrieval Loop:</strong> End every study session with 10 minutes of closed-book recall in the Scratchpad or 5 Flashcards before taking your break.`
      };

      if (guides[issue]) return guides[issue];

      return `<strong>Live Routine Audit (${rate}% checked · ${totalRoutineMins}m/day scheduled):</strong> You have ${habits.length} timed rituals and ${focusMins} total focus minutes logged. ${
        rate >= 70
          ? "Strong rhythm! Sync your timed habits directly into Today's AI Timeline to automate your week."
          : "Tip: Assign realistic clock times and weekdays to each ritual, and lock in just 2 anchor habits first."
      }`;
    },

    scoreFields(traits, selectedTags, customFieldsList) {
      const fallbackData = root.ASTRA_DATA || (typeof require === "function" ? require("./data.js") : { fields: [] });
      const fields = customFieldsList && customFieldsList.length ? customFieldsList : fallbackData.fields;
      return fields
        .map((field) => {
          let distSq = 0;
          const keys = ["analytical", "creative", "building", "people", "theory"];
          keys.forEach((k) => {
            const diff = (traits[k] || 50) - (field.traits?.[k] ?? 50);
            distSq += diff * diff;
          });
          const maxDist = Math.sqrt(keys.length * 100 * 100);
          const baseScore = Math.max(0, 100 - (Math.sqrt(distSq) / maxDist) * 100);

          const tagHits = (field.tags || []).filter((t) => selectedTags.includes(t)).length;
          const tagBonus = tagHits * 9;
          const finalScore = Math.min(99, Math.round(baseScore * 0.78 + tagBonus + 10));

          return { ...field, matchScore: finalScore };
        })
        .sort((a, b) => b.matchScore - a.matchScore);
    },

    generateFieldVerdict(topMatches, traits) {
      if (!topMatches.length) return "Add at least one career field to analyze compatibility.";
      const best = topMatches[0];
      const second = topMatches[1] || topMatches[0];
      const dominantTrait = Object.entries(traits).sort((a, b) => b[1] - a[1])[0][0];

      return `<strong>AI Career Synthesis:</strong> Your strongest signal is <strong>${dominantTrait.toUpperCase()}</strong> (${traits[dominantTrait]}/100), making <strong>${best.name}</strong> (${best.matchScore}% match) your #1 specialization. Blend it with <strong>${second.name}</strong> (${second.matchScore}%). <em>First 90-day move:</em> ${best.first90Days}`;
    },

    async getMentorReply(mentor, userMsg, state, geminiKeyOverride = "") {
      const subjects = state.subjects || [];
      const activeSubject = subjects.find((s) => s.id === state.selectedSubjectId) || subjects[0] || { name: "Your Studies", concepts: ["Core Fundamentals", "Practice"], weeklyTargetHours: 6 };
      const fieldsList = state.fields?.list || undefined;
      const traits = state.fields?.profilerTraits || state.profilerTraits || { analytical: 75, creative: 60, building: 85, people: 65, theory: 70 };
      const tags = state.fields?.profilerTags || state.profilerTags || [];
      const rankedFields = this.scoreFields(traits, tags, fieldsList);
      const topField = rankedFields[0] || { name: "Your Target Field", matchScore: 90, first90Days: "Build one focused weekly project." };

      const wake = state.scheduleSettings?.wake || "07:00";
      const sleep = state.scheduleSettings?.sleep || "22:30";
      const peakStart = state.scheduleSettings?.peakStart || "08:30";
      const peakEnd = state.scheduleSettings?.peakEnd || "12:00";

      const sysPrompt = `You are ${mentor.name} (${mentor.role}), style: ${mentor.style}. Student's schedule: wake ${wake}, sleep ${sleep}, peak focus ${peakStart}-${peakEnd}. Currently focusing on ${activeSubject.name} (${activeSubject.weeklyTargetHours}h/wk target, preferred time: ${activeSubject.preferredTime || "any"}). Top career match: ${topField.name}. Give concise, practical, encouraging advice in 3-5 sentences with concrete time-aware action steps.`;

      const live = await this.callGemini(userMsg, sysPrompt, geminiKeyOverride);
      if (live) return live;

      const lower = userMsg.toLowerCase();
      if (lower.includes("routine") || lower.includes("time") || lower.includes("schedule") || lower.includes("burnout") || lower.includes("energy") || lower.includes("procrastin")) {
        return `From a ${mentor.specialty} lens: your peak window is <strong>${peakStart}–${peakEnd}</strong>. Lock your hardest ${activeSubject.sessionMins || 60}m block on <strong>${activeSubject.name}</strong> right inside that window, and keep lower-energy review outside it. Start with a 2-minute setup to eliminate friction.`;
      }
      if (lower.includes("career") || lower.includes("field") || lower.includes("choose") || lower.includes("job")) {
        return `Looking at your profile, <strong>${topField.name}</strong> (${topField.matchScore}% fit) aligns strongly with your strengths. Run a 14-day mini-apprenticeship during your ${activeSubject.preferredTime || "daily"} focus slots: ${topField.first90Days}`;
      }
      if (lower.includes("project") || lower.includes("portfolio") || lower.includes("stand out")) {
        return `To stand out in <strong>${activeSubject.name}</strong>, dedicate 2 of your ${activeSubject.weeklyTargetHours} weekly hours to building a measurable artifact—not passive videos. Document trade-offs in a crisp 1-page case study and test one real metric.`;
      }

      return `Great question! Applying my rule—<em>"${mentor.playbook?.[0] || "Focus on concrete output"}"</em>—here is how I'd approach <strong>${activeSubject.name}</strong> inside your ${wake}–${sleep} schedule:<br>1) Use a ${activeSubject.sessionMins || 60}m timer during your ${activeSubject.preferredTime || "peak"} slot.<br>2) Tackle <strong>${activeSubject.concepts?.[0] || "core concepts"}</strong> first.<br>3) Finish by adding 2 active-recall flashcards to lock it in.`;
    }
  };

  if (typeof module !== "undefined" && module.exports) {
    module.exports = ASTRA_AI;
  }
  if (root) {
    root.ASTRA_AI = ASTRA_AI;
  }
})(typeof window !== "undefined" ? window : globalThis);
