'use strict';
// Keep the authenticated week's records in memory. Only indices from this
// render enter action attributes. Titles, categories and notes are untrusted.
const sheet = $('sheet');
const dateAt = (iso) => new Date(iso + 'T12:00:00Z');
const format = (iso, opts) => dateAt(iso).toLocaleDateString('en-GB', { ...opts, timeZone: 'UTC' });
const shortDate = (iso) => format(iso, { day: 'numeric', month: 'short', weekday: 'short' });
const dateLabel = (iso) => format(iso, { dateStyle: 'full' });
const pad = (n) => String(n).padStart(2, '0');
const clock = (m) =>
  m == null ? '' : (Math.floor(m / 60) % 12 || 12) + ':' + pad(m % 60) + (m < 720 ? ' am' : ' pm');
const fmt = (sec) => pad(Math.floor(sec / 60)) + ':' + pad(sec % 60);
const timeInput = (m) => (m == null ? '' : pad(Math.floor(m / 60)) + ':' + pad(m % 60));
const toMinute = (s) => (s ? Number(s.slice(0, 2)) * 60 + Number(s.slice(3)) : null);
const counts = (rows) => {
  const done = rows.filter((t) => t.done).length,
    total = rows.length;
  return { done, total, pct: total ? Math.round((100 * done) / total) : 0 };
};
const selected = () => week.days.find((d) => d.date === week.selected);
const records = () => selected().tasks;
const categories = () => [...new Set([...week.categories, ...records().map((t) => t.category)])];
const group = (c) => records().filter((t) => t.category === c);
const tint = (c) => (c === 'Work' || c === 'Fitness' ? c : c === 'Self-care' ? 'Care' : 'Personal');
const progress = (pct) =>
  `<progress class="bar" value="${pct}" max="100" aria-label="Completion">${pct}%</progress>`;
const head = (i, name, extra = '') =>
  `<div class="sectionhead"><h2>${icon(i, 22)}${name}</h2>${extra}</div>`;
const plus = (k, l) => btn('add:' + k, icon('plus', 19), l, 'ib round');
const numbered = (a) => `<span class="faint">${counts(a).done}/${a.length}</span>`;
const noteText = (t) => `<p class="faint">${esc(t)}</p>`;
const mood = ['Rough', 'Low', 'Okay', 'Good', 'Great'];
const priorities = ['Low', 'Medium', 'High', 'Very High', 'Urgent (Now)'];
let active = '',
  currentFilter = 'all',
  dark = matchMedia('(prefers-color-scheme: dark)').matches;
let ambient = '',
  audioCtx = null,
  hide;
document.body.classList.toggle('dark', dark);
function item(t, current = false) {
  const i = records().indexOf(t);
  const lock = t.lock ? `disabled title="${esc(t.lock)}"` : '';
  const check = `<button class="tick ${t.done ? 'checked' : ''}" role="checkbox" data-go="tick:${i}" aria-label="${esc(t.title)}" aria-checked="${t.done}" ${lock}>${t.done ? icon('check', 16) : ''}</button>`;
  let badge;
  if (t.routine) {
    const unit =
      { daily: 'd', weekly: 'w', monthly: 'mo', yearly: 'y' }[t.frequency.toLowerCase()] || '';
    badge = `<span class="streak" title="${esc(t.frequency)} streak">${icon('flame', 16)}${t.streak}${unit}</span>`;
  } else if (t.minute === null) {
    const color = t.priority === 'Low' ? 'low' : t.priority === 'Medium' ? 'medium' : 'high';
    badge = `<span class="flag ${color}" title="${esc(t.priority)} priority">${icon('flag', 16)}</span>`;
  } else {
    badge = `<span class="tag ${tint(t.category)}-tint" title="${esc(t.category)}"></span>`;
  }
  const detail = t.editLock || (t.routine ? t.frequency : '');
  return `<div class="row ${t.done ? 'done' : ''} ${current ? 'current' : ''}">
  ${check}${t.minute !== null ? `<time>${clock(t.minute)}</time>` : ''}
  <button class="title" data-go="edit:${i}" title="${esc(t.editLock || t.category + ' · ' + t.priority)}">
   ${esc(t.title)}${detail ? `<small>${esc(detail)}</small>` : ''}
  </button>${badge}</div>`;
}
function paintLists() {
  const agenda = records().filter((t) => t.minute !== null);
  const tasks = records().filter((t) => !t.routine && t.minute === null);
  const habits = records().filter((t) => t.routine);
  const next = agenda.find((t) => !t.done);
  $('schedule').innerHTML =
    head(
      'clock',
      week.selected === week.today ? 'Today’s schedule' : 'Schedule',
      numbered(agenda) + plus('schedule', 'Add to schedule'),
    ) +
    (agenda.map((t) => item(t, t === next && week.selected === week.today)).join('') ||
      '<div class="empty">No scheduled activities.</div>');
  $('tasks').innerHTML =
    head('task', 'Tasks & reminders', numbered(tasks) + plus('task', 'Add task')) +
    (tasks.map((t) => item(t)).join('') || '<div class="empty">No unscheduled tasks.</div>');
  $('habits').innerHTML =
    head('habit', 'Habits', numbered(habits) + plus('habit', 'Add daily habit')) +
    (habits.map((t) => item(t)).join('') ||
      '<div class="empty">No routines scheduled for this day.</div>');
  const text = selected().wellness.note;
  $('notes').innerHTML =
    head('Notes', 'Daily note', btn('Notes', icon('pencil', 17), 'Edit daily note', 'ib')) +
    btn(
      'Notes',
      text ? esc(text) : '<span class="faint">Write a thought for the day…</span>',
      'Open daily note',
      'viewNote',
    );
}

function paintSummary() {
  const { firstName, streak, xp, focusMinutes } = week.summary;
  const { done, total, pct } = counts(records());
  const today = week.selected === week.today;
  const greeting =
    week.hour < 12 ? 'Good morning' : week.hour < 17 ? 'Good afternoon' : 'Good evening';
  $('date').innerHTML = icon('sunset', 21) + dateLabel(week.selected);
  $('hello').textContent = today
    ? greeting + (firstName ? ', ' + firstName : '')
    : format(week.selected, { weekday: 'long' }) + '’s plan';
  $('stats').innerHTML =
    `<span>${icon('flame', 19)}${streak}-day streak</span><span>${icon('star', 18)}${xp} XP</span><span>${icon('timer', 18)}${Math.floor(focusMinutes / 60)}h ${focusMinutes % 60}m focus</span>`;
  $('stats').title = 'All-time stats from Momentum';
  $('percent').textContent = total ? pct + '%' : '—';
  $('count').textContent = total ? done + ' of ' + total + ' done' : 'No plans yet';
  document.querySelector('.liquid').style.height = pct + '%';
  const orb = document.querySelector('.orb');
  orb.classList.toggle('low', pct < 58);
  orb.classList.toggle('empty-orb', !pct);
  $('week').innerHTML =
    btn('jump:-7', icon('left', 22), 'Previous week') +
    week.days
      .map(({ date, tasks }) => {
        const p = counts(tasks).pct,
          active = date === week.selected;
        return `<button class="weekday ${active ? 'selected' : ''}" data-go="day:${date}" aria-pressed="${active}" ${date === week.today ? 'aria-current="date"' : ''} title="${dateLabel(date)} · ${p}% complete">
   <span>${format(date, { weekday: 'short' })}</span><b>${Number(date.slice(-2))}</b>
   <svg aria-hidden="true" viewBox="0 0 24 24"><circle cx="12" cy="12" r="9.3" fill="none" stroke="currentColor" opacity=".16" stroke-width="2.8"/>
   <circle cx="12" cy="12" r="9.3" fill="none" stroke="${active ? '#b2e8c1' : '#68a78b'}" stroke-dasharray="${p * 0.58434} 60" stroke-width="2.8" transform="rotate(-90 12 12)"/></svg></button>`;
      })
      .join('') +
    btn('jump:7', icon('right', 22), 'Next week');
  // Prioritize populated categories. Every category is available under Progress.
  const primary = ['Work', 'Fitness', 'Self-care'];
  const order = [
    ...new Set([
      ...primary.filter((c) => group(c).length),
      ...records().map((t) => t.category),
      ...primary,
    ]),
  ];
  $('cats').innerHTML = order
    .slice(0, 3)
    .map((c) => {
      const f = counts(group(c)),
        color = tint(c);
      return `<button data-go="cat:${categories().indexOf(c)}" class="category ${color}-tint" title="${esc(c)}">
    <span class="colicon">${icon(color === 'Personal' ? 'Life' : color, 26)}</span>
    <span class="progress-right"><span class="progress-title"><strong>${esc(c)}</strong><small>${f.done}/${f.total} done</small><b>${f.pct}%</b></span>${progress(f.pct)}</span></button>`;
    })
    .join('');
}

function paintNav() {
  $('nav').innerHTML = ['Today', 'Plan', 'Health', 'Life', 'Notes', 'Progress']
    .map((n) => btn(n, icon(n, 18) + n, n, 'navbtn'))
    .join('');
  $('tools').innerHTML =
    btn(
      'local',
      icon('phone', 16) + '<span class="signal"></span><span>Local Web</span>',
      'Local connection',
      'local',
    ) +
    btn('search', icon('search', 21), 'Search this day (Ctrl+K)') +
    btn('theme', icon(dark ? 'sun' : 'moon', 21), dark ? 'Light theme' : 'Dark theme') +
    btn(
      'profile',
      esc(week.summary.firstName.charAt(0).toUpperCase()) || icon('focus', 20),
      'Dashboard settings',
      'avatar',
    );
}
function render() {
  const focused = document.activeElement.dataset.go;
  paintNav();
  paintSummary();
  paintLists();
  paintTrackers();
  if (sheet.open) refreshSheet();
  // Do not jump the keyboard to a different task when a phone edit reorders rows.
  if (focused && !sheet.open && !/^(edit|tick|cat):/.test(focused)) {
    Array.from(document.querySelectorAll('[data-go]'))
      .find((e) => e.dataset.go === focused)
      ?.focus({ preventScroll: true });
  }
}
function toast(msg) {
  clearTimeout(hide);
  $('toast').textContent = msg;
  $('toast').className = 'shown';
  hide = setTimeout(() => ($('toast').className = ''), 3200);
}
function modal(name, body, key = '') {
  active = key;
  sheet.innerHTML =
    `<div class="sectionhead"><h2 id="popname">${esc(name)}</h2>${btn('close', icon('close'), 'Close', 'ib round')}</div>
 <p class="warning" id="alert" role="alert"></p>` + body;
  if (!sheet.open) sheet.showModal();
  sheet.scrollTop = 0;
}
const option = (i, go, what, extra = '') =>
  btn(go, icon(i, 19) + esc(what) + '<b>' + esc(extra) + '</b>', what, 'secondary');
function listView(c) {
  const all = c === null,
    a = all ? records() : group(c);
  const filtered = a.filter(
    (t) => currentFilter === 'all' || t.done === (currentFilter === 'done'),
  );
  const filters = ['all', 'open', 'done']
    .map((k) =>
      btn('filter:' + k, k[0].toUpperCase() + k.slice(1), k, k === currentFilter ? 'selected' : ''),
    )
    .join('');
  modal(
    (all ? 'All activities' : c) + ' · ' + counts(a).done + ' of ' + a.length,
    noteText(dateLabel(week.selected)) +
      `<div class="formrow">${filters}</div>` +
      (filtered.map((t) => item(t)).join('') || noteText('No matching activities.')) +
      btn(
        'add:task:' + week.categories.indexOf(c),
        icon('plus', 18) + 'Add task',
        'Add task',
        'action full',
      ),
    { category: c },
  );
}
function weekBars(f, unit, limit) {
  return (
    '<div class="weekbars">' +
    week.days
      .map((d) => {
        const v = f(d);
        return btn(
          'day:' + d.date,
          `<span>${v}${unit}</span><progress value="${v}" max="${limit}"></progress><span>${format(d.date, { weekday: 'short' })}</span>`,
          dateLabel(d.date),
          '',
        );
      })
      .join('') +
    '</div>'
  );
}
function planner() {
  modal(
    'Weekly plan',
    week.days
      .map((d) =>
        option(
          'Plan',
          'day:' + d.date,
          shortDate(d.date),
          counts(d.tasks).done + ' of ' + d.tasks.length + ' done',
        ),
      )
      .join('') +
      '<h3>Selected day</h3>' +
      option('task', 'all', 'All activities') +
      option('Work', 'cat:' + categories().indexOf('Work'), 'Work') +
      option('timer', 'timer', 'Focus timer'),
    'Plan',
  );
}
function overview() {
  const c = counts(records());
  const sections = categories()
    .map((name, i) => {
      const g = counts(group(name));
      return g.total ? option('task', 'cat:' + i, name, g.done + ' of ' + g.total) : '';
    })
    .join('');
  modal(
    'Daily progress',
    noteText(dateLabel(week.selected)) +
      `<div class="split"><strong>${c.done} of ${c.total} activities</strong><b>${c.pct}%</b></div>${progress(c.pct)}` +
      noteText(
        'Scheduled habits appear twice and count once. Trackers are separate. The banner shows your overall Momentum stats.',
      ) +
      '<h3>This week</h3>' +
      weekBars((d) => counts(d.tasks).pct, '%', 100) +
      sections +
      option('Today', 'all', 'All activities'),
    'Progress',
  );
}
function health() {
  modal(
    'Health',
    noteText('Water intake this week, in glasses') +
      weekBars((d) => d.wellness.water, '', 8) +
      '<h3>' +
      shortDate(week.selected) +
      '</h3>' +
      option('Fitness', 'cat:' + categories().indexOf('Fitness'), 'Fitness') +
      option('Care', 'cat:' + categories().indexOf('Self-care'), 'Self-care') +
      option('Health', 'cat:' + categories().indexOf('Health'), 'Health tasks') +
      option('habit', 'add:habit', 'Add a daily habit'),
    'Health',
  );
}
function life() {
  modal(
    'Life',
    noteText('Personal tasks and routines for ' + shortDate(week.selected)) +
      categories()
        .map((c, i) =>
          ['Work', 'Fitness', 'Self-care', 'Health'].includes(c)
            ? ''
            : option('Life', 'cat:' + i, c, group(c).length + ' activities'),
        )
        .join('') +
      option('plus', 'add:task', 'Add personal task'),
    'Life',
  );
}
function search() {
  modal(
    'Search this day',
    '<input id="q" type="search" placeholder="Find a task, activity or habit…" aria-label="Search this day" autocomplete="off"><div id="results"></div>',
    'search',
  );
  $('q').focus();
  $('q').oninput = matches;
  matches();
}
function matches() {
  const q = $('q').value.trim().toLowerCase();
  $('results').innerHTML =
    records()
      .filter((t) => (t.title + ' ' + t.category + ' ' + t.priority).toLowerCase().includes(q))
      .map((t) => item(t))
      .join('') || '<div class="empty">No matches for this day.</div>';
}
function assist() {
  const open = records().filter((t) => !t.done);
  modal(
    'Plan my day',
    noteText(shortDate(week.selected)) +
      `<h3>${open.length} activities left</h3>` +
      open.map((t) => item(t)).join('') +
      btn('add:schedule', 'Schedule an activity', 'Schedule an activity', 'action full'),
    'assist',
  );
}
function refreshSheet() {
  if (typeof active === 'object') listView(active.category);
  else
    ({ Plan: planner, Progress: overview, Health: health, Life: life, search: matches, assist })[
      active
    ]?.();
}

function face(i) {
  const mouths = [
    'M8 17q4-6 8 0',
    'M8 16q4-3 8 0',
    'M8.5 15h7',
    'M8 14q4 6 8 0',
    'M7.8 14h8.4q-4.2 8-8.4 0Z',
  ];
  return `<svg width="31" height="31" viewBox="0 0 24 24" stroke="currentColor" fill="none" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><circle cx="12" cy="12" r="10"/><path d="${i === 4 ? 'M7 10q1.5-2.4 3 0m4 0q1.5-2.4 3 0' : 'M8.5 9v1m7-1v1'}${mouths[i]}"/></svg>`;
}
function track(k, label, value, options) {
  return `<div class="track"><div class="split"><span>${label}</span><span>${value}</span></div><div class="options ${k}">${options.join('')}</div></div>`;
}
function paintTrackers() {
  const { water: w, mood: m, energy: e } = selected().wellness;
  $('trackers').innerHTML =
    head(
      'track',
      'Daily trackers',
      btn('Health', icon('Progress', 17), 'View weekly trackers', 'ib round'),
    ) +
    track(
      'water',
      'Water',
      w + ' of 8 glasses',
      Array.from(
        { length: 8 },
        (_, n) =>
          `<button class="waterbtn ${n < w ? 'wet' : ''}" data-go="water:${n + 1}" aria-pressed="${n < w}" aria-label="Water glass ${n + 1}"><svg width="28" height="32" viewBox="0 0 26 30" stroke="currentColor" aria-hidden="true"><path d="M13 2C10 8 4.3 13.1 4.3 18.3a8.7 8.7 0 1 0 17.4 0C21.7 13.1 16 8 13 2Z"/><path d="M8 18q0 3 3 4.6" fill="none" stroke="white" stroke-linecap="round"/></svg></button>`,
      ),
    ) +
    track(
      'mood',
      'Mood',
      mood[m] || 'Not set',
      mood.map(
        (x, n) =>
          `<button class="moodbtn" title="${x}" data-go="mood:${n}" aria-label="${x}" aria-pressed="${n === m}">${face(n)}</button>`,
      ),
    ) +
    track(
      'energy',
      'Energy',
      e + ' of 5',
      [1, 2, 3, 4, 5].map(
        (n) =>
          `<button class="${e === n ? 'on' : ''}" aria-label="Energy ${n} out of 5" aria-pressed="${e === n}" data-go="energy:${n}">${n}</button>`,
      ),
    );
}
function musicPanel() {
  modal(
    'Focus sounds',
    noteText('Choose a background sound for your session. Both play offline.') +
      ['Soft rain', 'Warm chords']
        .map((x) => option('music', 'sound:' + x, x, ambient === x ? 'Playing' : 'Play'))
        .join('') +
      (ambient ? btn('sound:stop', 'Stop sound', 'Stop sound', 'action full') : ''),
  );
}
function sound(x) {
  if (audioCtx) {
    audioCtx.close();
    audioCtx = null;
  }
  ambient = x === ambient || x === 'stop' ? '' : x;
  if (ambient) {
    try {
      const c = (audioCtx = new AudioContext()),
        out = c.createGain();
      out.gain.value = 0.0001;
      out.gain.exponentialRampToValueAtTime(0.075, c.currentTime + 0.5);
      out.connect(c.destination);
      if (x === 'Soft rain') {
        const b = c.createBuffer(1, c.sampleRate * 4, c.sampleRate),
          a = b.getChannelData(0);
        for (let i = 0; i < a.length; i++) a[i] = Math.random() * 2 - 1;
        const s = c.createBufferSource(),
          f = c.createBiquadFilter();
        f.type = 'lowpass';
        f.frequency.value = 1800;
        s.buffer = b;
        s.loop = true;
        s.connect(f);
        f.connect(out);
        s.start();
      } else {
        for (const [i, n] of [130.81, 196, 246.94, 293.66, 329.63].entries()) {
          const o = c.createOscillator(),
            v = c.createGain(),
            l = c.createOscillator(),
            g = c.createGain();
          o.frequency.value = n;
          v.gain.value = 0.17;
          g.gain.value = 0.16;
          l.frequency.value = 0.08 + 0.023 * i;
          l.connect(g);
          g.connect(v.gain);
          o.connect(v);
          v.connect(out);
          l.start();
          o.start();
        }
      }
    } catch (e) {
      ambient = '';
      modal(
        'Focus sounds',
        noteText('Audio is unavailable in this viewer. Check your browser audio settings.'),
      );
      return;
    }
  }
  dock();
  musicPanel();
}

// All edits carry the version or field value the user actually opened.
// Polls refresh the background without replacing an in-progress draft.
function editor(kind, t = null, category = 'Personal') {
  if (t?.editLock) return modal('Open on your phone', noteText(t.editLock));
  const from = week.selected;
  const names = { task: 'Task', schedule: 'Scheduled activity', habit: 'Daily habit' };
  const opts = (arr, v) =>
    [...new Set([...arr, v])]
      .map((x) => `<option ${x === v ? 'selected' : ''} value="${esc(x)}">${esc(x)}</option>`)
      .join('');
  const types = t ? (t.routine ? ['habit'] : ['task', 'schedule']) : Object.keys(names);
  const locked = t && (t.routine || t.done);
  const label = t?.routine ? 'Edit routine' : (t ? 'Edit ' : 'Add ') + names[kind].toLowerCase();
  modal(
    label,
    `<form id="entry" autocomplete="off">
 <label>Title<input id="entryname" required maxlength="160" value="${esc(t?.title || '')}" placeholder="What’s on your mind?"></label>
 <div class="formrow">
 <label>Type<select id="kind" ${types.length === 1 ? 'disabled' : ''}>${types.map((k) => `<option value="${k}" ${kind === k ? 'selected' : ''}>${k === 'habit' && t ? esc(t.frequency) + ' routine' : names[k]}</option>`).join('')}</select></label>
 <label>Category<select id="cat">${opts(week.categories, t?.category || category)}</select></label></div>
 <div class="formrow"><label>Date<input type="date" id="calday" min="1900-01-01" max="2200-12-31" required value="${from}" ${locked ? 'disabled' : ''}></label>
 <label id="clockfield"><span id="timelabel"></span><input type="time" id="clock" value="${timeInput(t?.minute)}"></label>
 <label>Priority<select id="priority">${opts(priorities, t?.priority || 'Medium')}</select></label></div>
 <p class="faint" id="hint"></p><button class="action full" type="submit" id="save">${t ? 'Save changes' : 'Add to Momentum'}</button>
 </form>`,
    'entry',
  );
  const update = () => {
    const k = $('kind').value;
    $('clockfield').hidden = k === 'task';
    $('clock').required = k === 'schedule';
    $('timelabel').textContent = k === 'habit' ? 'Time (optional)' : 'Time';
    $('hint').textContent =
      k === 'habit'
        ? t
          ? 'Editing this routine changes the series. Checking it off affects only the selected day.'
          : 'This creates a daily routine on your phone.'
        : locked
          ? 'Reopen this task to change its date.'
          : 'Changes are saved on your phone.';
  };
  $('kind').onchange = update;
  update();
  $('entryname').focus();
  $('entry').onsubmit = (e) => {
    e.preventDefault();
    const title = $('entryname').value.trim();
    if (!title) return $('entryname').focus();
    const k = $('kind').value;
    const body = {
      date: $('calday').value,
      title,
      category: $('cat').value,
      priority: $('priority').value,
      minute: k === 'task' ? null : toMinute($('clock').value),
    };
    if (t) Object.assign(body, { from, id: t.id, revision: t.revision });
    else body.routine = k === 'habit';
    save(t ? 'tasks/edit' : 'tasks', body, { date: body.date, close: true });
  };
}
function notes() {
  const date = week.selected,
    expected = selected().wellness.note;
  modal(
    'Daily note',
    noteText(dateLabel(date)) +
      '<form id="noteform" autocomplete="off"><label>Shared with Daily trackers on your phone<textarea id="bigNote" rows="6" maxlength="1800" placeholder="Write a thought…"></textarea></label><button class="action full" id="save" type="submit">Save note</button></form>',
    'notes',
  );
  $('bigNote').value = expected;
  $('bigNote').focus();
  $('noteform').onsubmit = (e) => {
    e.preventDefault();
    save('wellness', { date, field: 'note', expected, value: $('bigNote').value }, { close: true });
  };
}
function dock() {
  const { running, remaining } = week.summary.timer;
  $('dock').innerHTML =
    btn('add:task', icon('plus', 19) + 'Quick add', 'Quick add', 'action') +
    '<span class="divider"></span>' +
    btn(
      'timer',
      icon('timer', 19) + '<b id="timerVal">' + fmt(remaining) + '</b>',
      'Focus timer',
      'time',
    ) +
    btn(
      'toggle',
      icon(running ? 'pause' : 'play', 15),
      running ? 'Pause timer' : 'Start timer',
      'ib playbtn',
    ) +
    '<span class="divider"></span>' +
    btn('music', icon('music', 20), 'Ambient sounds', 'ib ' + (ambient ? 'playing' : '')) +
    btn('assist', icon('sparkle', 22), 'Plan my day', 'ib');
}
function clockPanel() {
  const { running, duration, remaining } = week.summary.timer;
  modal(
    'Focus timer',
    `<div class="bignum" id="seconds">${fmt(remaining)}</div><div class="formrow center">${[5, 25, 50].map((x) => btn('minutes:' + x, x + ' min', x + ' minutes', x * 60 === duration ? 'selected' : '')).join('')}</div>` +
      btn('toggle', running ? 'Pause' : 'Start focus session', 'Toggle focus', 'action full') +
      btn('minutes:' + duration / 60, 'Reset timer', 'Reset timer', 'ib full') +
      noteText(
        'Shared with Daily trackers on your phone. Your Progress totals come from completed activities.',
      ),
    'timer',
  );
}
function go(key) {
  const [op, arg, extra] = key.split(':'),
    n = Number(arg);
  if (op === 'disconnect') return disconnect();
  if (op === 'close') return sheet.close();
  if (!week) return;
  if (busy) return toast('Saving on your phone…');
  switch (op) {
    case 'home':
    case 'Today':
      window.scrollTo(0, 0);
      return selectDay(week.today);
    case 'day':
      return selectDay(arg);
    case 'jump': {
      const d = dateAt(week.selected);
      d.setUTCDate(d.getUTCDate() + n);
      return selectDay(d.toISOString().slice(0, 10));
    }
    case 'tick': {
      const { id, done, lock, revision } = records()[n];
      if (!lock) save('complete', { date: week.selected, id, done: !done, revision });
      break;
    }
    case 'add':
      return editor(arg, null, week.categories[Number(extra)] || 'Personal');
    case 'edit': {
      const t = records()[n];
      return editor(t.routine ? 'habit' : t.minute !== null ? 'schedule' : 'task', t);
    }
    case 'cat':
    case 'all':
      currentFilter = 'all';
      return listView(op === 'all' ? null : categories()[n]);
    case 'filter':
      currentFilter = arg;
      return listView(active.category);
    case 'water':
    case 'energy':
    case 'mood': {
      const expected = selected().wellness[op];
      const value = expected === n ? (op === 'water' ? n - 1 : op === 'mood' ? null : 0) : n;
      return save('wellness', { date: week.selected, field: op, expected, value });
    }
    case 'Plan':
      return planner();
    case 'Progress':
      return overview();
    case 'Health':
      return health();
    case 'Life':
      return life();
    case 'Notes':
      return notes();
    case 'search':
      return search();
    case 'assist':
      return assist();
    case 'theme':
      dark = !dark;
      document.body.classList.toggle('dark', dark);
      paintNav();
      sheet.close();
      break;
    case 'profile':
    case 'local':
      return modal(
        'Local Web',
        noteText(
          'Connected directly to Momentum. Keep your phone unlocked and the app in the foreground. Reloading this page requires a new pairing code.',
        ) +
          option(
            dark ? 'sun' : 'moon',
            'theme',
            dark ? 'Use light theme' : 'Use dark theme',
            'This tab',
          ) +
          option('phone', 'disconnect', 'Disconnect'),
      );
    case 'timer':
      return clockPanel();
    case 'toggle':
    case 'minutes': {
      const { revision, running } = week.summary.timer;
      return save('timer', {
        revision,
        action: op === 'minutes' ? 'reset' : running ? 'pause' : 'start',
        seconds: op === 'minutes' ? n * 60 : null,
      });
    }
    case 'music':
      return musicPanel();
    case 'sound':
      return sound(arg);
  }
}
document.addEventListener('click', (e) => {
  const b = e.target.closest('button[data-go]');
  if (b) go(b.dataset.go);
  else if (e.target === sheet) {
    const r = sheet.getBoundingClientRect();
    if (e.clientX < r.left || e.clientX > r.right || e.clientY < r.top || e.clientY > r.bottom)
      sheet.close();
  }
});
document.addEventListener('keydown', (e) => {
  if (week && (e.ctrlKey || e.metaKey) && e.key.toLowerCase() === 'k') {
    e.preventDefault();
    if (!sheet.open) search();
  }
});
