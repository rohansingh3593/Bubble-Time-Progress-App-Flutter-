'use strict';

const byId = id => document.getElementById(id);
const filters = Array.from(document.querySelectorAll('.filters button'));
const dateAt = iso => new Date(iso + 'T12:00:00Z');
const format = (iso, options) => dateAt(iso).toLocaleDateString('en-US', { ...options, timeZone: 'UTC' });
const fullDate = iso => format(iso, { dateStyle: 'full' });
const clock = minute => minute == null ? 'Any time' :
  (Math.floor(minute / 60) % 12 || 12) + ':' + String(minute % 60).padStart(2, '0') + (minute >= 720 ? ' PM' : ' AM');
const count = tasks => tasks.filter(task => task.done).length;
const element = (tag, text, cls) => {
  const node = document.createElement(tag);
  node.textContent = text;
  if (cls) node.className = cls;
  return node;
};

let token = '';
let editorDate = '';
let week = null;
let filter = 0;
let generation = 0;
let busy = false;
let poll;

function clearSession(message = '') {
  ++generation;
  clearTimeout(poll);
  token = '';
  editorDate = '';
  week = null;
  busy = false;
  filter = 0;
  byId('editor').close();
  byId('new-task').reset();
  byId('pair').reset();
  byId('pair').querySelector('button').disabled = false;
  byId('new-task').querySelector('.primary').disabled = false;
  for (const id of ['week', 'tasks', 'percent', 'total', 'breakdown', 'day', 'month', 'error', 'save-error', 'for-day', 'empty']) {
    byId(id).replaceChildren();
  }
  byId('planner').hidden = byId('session').hidden = true;
  byId('pairing').hidden = byId('channel').hidden = false;
  byId('pair-error').textContent = message;
}

async function request(path, body) {
  const headers = {};
  if (token) headers.Authorization = 'Bearer ' + token;
  if (body) headers['Content-Type'] = 'application/json';
  const controller = new AbortController();
  const timeout = setTimeout(() => controller.abort(), 7000);
  try {
    const response = await fetch('/api/' + path, {
      method: body ? 'POST' : 'GET', headers, body: JSON.stringify(body),
      cache: 'no-store', mode: 'same-origin', credentials: 'omit', redirect: 'error', signal: controller.signal,
    });
    const data = await response.json();
    if (!response.ok) throw Object.assign(new Error(data.error || 'Request failed.'), { status: response.status });
    return data;
  } finally {
    clearTimeout(timeout);
  }
}

function disconnect() {
  if (token) request('disconnect', {}).catch(() => {});
  clearSession('Disconnected. Restart Local Web on your phone to pair again.');
}

window.addEventListener('pagehide', disconnect);
byId('disconnect').onclick = disconnect;

// Each explicit action supersedes outstanding reads. Late responses from a
// previous pairing must never repopulate the page.
async function refresh(date, write) {
  if (!token || busy) return;
  const current = ++generation;
  clearTimeout(poll);
  if (write) busy = true;
  try {
    if (write) {
      await request(write.path, write.body);
      if (current !== generation) return;
      byId('editor').close();
      byId('new-task').reset();
      if (write.path === 'tasks') filter = 0;
      byId('error').textContent = '';
    }
    const data = await request('week' + (date ? '?date=' + encodeURIComponent(date) : ''));
    if (current !== generation) return;
    if (JSON.stringify(data) !== JSON.stringify(week) || write) {
      const first = !week;
      week = data;
      render();
      if (first) {
        byId('pairing').hidden = byId('channel').hidden = true;
        byId('planner').hidden = byId('session').hidden = false;
        byId('day').focus();
      }
    }
  } catch (error) {
    if (current !== generation) return;
    if (!error.status || [401, 403].includes(error.status) || !week) {
      clearSession('Connection ended. Check your network and restart Local Web on your phone.');
      return;
    }
    byId(byId('editor').open ? 'save-error' : 'error').textContent = error.message;
  } finally {
    if (current === generation) {
      busy = false;
      byId('new-task').querySelector('.primary').disabled = false;
      poll = setTimeout(() => refresh(week.selected), 4000);
    }
  }
}

byId('pair').onsubmit = async event => {
  event.preventDefault();
  const current = ++generation;
  const button = byId('pair').querySelector('button');
  button.disabled = true;
  byId('pair-error').textContent = '';
  try {
    const result = await request('pair', { code: byId('code').value });
    if (current !== generation) return;
    token = result.token;
    byId('code').value = '';
    await refresh();
  } catch (error) {
    if (current !== generation) return;
    button.disabled = false;
    byId('pair-error').textContent = error.status ? error.message : 'Could not reach your phone. Check that Local Web is running.';
    byId('code').select();
  }
};

function select(date) {
  if (busy) return;
  byId('error').textContent = '';
  refresh(date);
}
function shift(days) {
  const date = dateAt(week.selected);
  date.setUTCDate(date.getUTCDate() + days);
  select(date.toISOString().slice(0, 10));
}
byId('previous').onclick = () => shift(-7);
byId('next').onclick = () => shift(7);
byId('today').onclick = () => select();

function dayButton(day) {
  const done = count(day.tasks);
  const total = day.tasks.length;
  const button = element('button', format(day.date, { weekday: 'short' }));
  button.append(element('strong', Number(day.date.slice(-2))));
  button.dataset.date = day.date;
  button.setAttribute('aria-pressed', day.date === week.selected);
  button.setAttribute('aria-label', fullDate(day.date) + ', ' + done + ' of ' + total + ' complete');
  if (day.date === week.today) button.setAttribute('aria-current', 'date');
  const svg = document.createElementNS('http://www.w3.org/2000/svg', 'svg');
  svg.setAttribute('viewBox', '0 0 32 32');
  svg.setAttribute('aria-hidden', 'true');
  const ring = document.createElementNS(svg.namespaceURI, 'circle');
  for (const [key, value] of Object.entries({cx: 16, cy: 16, r: 13, fill: 'none', stroke: 'currentColor', 'stroke-width': 4, opacity: .23})) {
    ring.setAttribute(key, value);
  }
  const arc = ring.cloneNode();
  arc.setAttribute('opacity', '1');
  arc.setAttribute('transform', 'rotate(-90 16 16)');
  arc.setAttribute('pathLength', '100');
  arc.setAttribute('stroke-dasharray', (total ? done * 100 / total : 0) + ' 100');
  svg.append(ring, arc);
  button.append(svg);
  button.onclick = () => select(day.date);
  return button;
}

function taskRow(task) {
  const item = document.createElement('li');
  const button = element('button', '', 'task');
  button.dataset.task = task.id;
  button.setAttribute('role', 'checkbox');
  button.setAttribute('aria-checked', task.done);
  button.disabled = Boolean(task.lock);
  const tick = element('span', task.done ? '✓' : '', 'tick');
  tick.setAttribute('aria-hidden', 'true');
  const title = document.createElement('span');
  title.append(element('span', task.title, 'name'));
  const detail = [task.routine && 'Routine', task.priority === 'High' && 'High priority', task.lock].filter(Boolean).join(' · ');
  if (detail) title.append(element('span', detail, 'detail'));
  button.append(tick, element('span', clock(task.minute), 'time'), title,
    element('span', task.category, task.category === 'Work' ? 'category work' : 'category'));
  button.onclick = () => refresh(week.selected, {
    path: 'complete', body: { date: week.selected, id: task.id, done: !task.done },
  });
  item.append(button);
  return item;
}

function renderTasks(tasks) {
  filters.forEach((button, index) => button.setAttribute('aria-pressed', index === filter));
  const shown = tasks.filter(task => !filter || task.done === (filter === 2));
  shown.sort((a, b) => (a.minute ?? 1440) - (b.minute ?? 1440));
  byId('tasks').replaceChildren(...shown.map(taskRow));
  byId('empty').textContent = shown.length ? '' :
    ['No tasks planned. Add one to get started.', 'No open tasks.', 'No completed tasks yet.'][filter];
}
const selectedTasks = () => week.days.find(day => day.date === week.selected).tasks;
filters.forEach((button, index) => button.onclick = () => {
  filter = index;
  renderTasks(selectedTasks());
});

function render() {
  const { task, date } = document.activeElement.dataset;
  byId('month').textContent = format(week.selected, { day: 'numeric', month: 'long', year: 'numeric' });
  byId('day').textContent = format(week.selected, { weekday: 'long' });
  byId('week').replaceChildren(...week.days.map(dayButton));
  const tasks = selectedTasks();
  renderTasks(tasks);
  if (task || date) {
    const match = Array.from(document.querySelectorAll('[data-task], [data-date]'))
      .find(node => task ? node.dataset.task === task : node.dataset.date === date);
    (match || filters[filter]).focus({ preventScroll: true });
  }
  const done = count(tasks);
  byId('percent').textContent = tasks.length ? Math.round(done * 100 / tasks.length) + '%' : '—';
  byId('total').textContent = done + ' of ' + tasks.length + ' complete';
  const groups = new Map();
  for (const task of tasks) {
    if (!groups.has(task.category)) groups.set(task.category, []);
    groups.get(task.category).push(task);
  }
  byId('breakdown').replaceChildren();
  for (const [name, group] of groups) {
    const label = element('p', name, 'group');
    label.prepend(element('span', count(group) + ' / ' + group.length));
    const bar = document.createElement('progress');
    bar.setAttribute('aria-label', name);
    bar.max = group.length;
    bar.value = count(group);
    label.append(bar);
    byId('breakdown').append(label);
  }
}

for (let minute = 0; minute < 1440; minute += 60) {
  byId('hour').add(new Option(clock(minute), minute));
}
byId('add').onclick = () => {
  if (busy) return;
  editorDate = week.selected;
  byId('for-day').textContent = fullDate(editorDate);
  byId('save-error').textContent = '';
  byId('editor').showModal();
};
byId('cancel').onclick = () => byId('editor').close();
byId('editor').onclose = () => byId('new-task').reset();
byId('new-task').onsubmit = event => {
  event.preventDefault();
  if (busy) return;
  byId('new-task').querySelector('.primary').disabled = true;
  const hour = byId('hour').value;
  refresh(editorDate, { path: 'tasks', body: {
    date: editorDate, title: byId('title').value.trim(), category: byId('category').value,
    priority: byId('priority').value, minute: hour ? Number(hour) : null,
  } });
};
