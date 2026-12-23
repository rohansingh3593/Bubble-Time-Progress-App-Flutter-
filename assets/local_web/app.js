'use strict';

// The phone owns all durable state. No browser storage, offline edits, or
// replay after a failed POST. A new action supersedes any background read.
let token = '',
  week = null,
  generation = 0,
  poll,
  busy = false,
  deadline = 0;
const pollMs = 2000;
const ids = ['planner', 'nav', 'tools', 'shelf'];

function showDashboard(visible) {
  $('pairing').hidden = visible;
  for (const id of ids) $(id).hidden = !visible;
}
function clearSession(message) {
  generation++;
  clearTimeout(poll);
  clearTimeout(hide);
  token = '';
  week = null;
  deadline = 0;
  busy = false;
  active = '';
  sheet.close();
  if (audioCtx) audioCtx.close();
  audioCtx = null;
  ambient = '';
  $('pair').reset();
  $('code').value = '';
  $('pair').querySelector('button').disabled = false;
  $('pair-error').textContent = message;
  showDashboard(false);
  for (const id of [
    'sheet',
    'nav',
    'tools',
    'week',
    'date',
    'hello',
    'stats',
    'percent',
    'count',
    'cats',
    'schedule',
    'trackers',
    'notes',
    'tasks',
    'habits',
    'dock',
    'toast',
    'sync',
  ])
    $(id).replaceChildren();
  $('toast').className = '';
  document.querySelector('.liquid').style.height = '0%';
  $('code').focus();
}
async function request(path, body, keepalive = false) {
  const headers = {};
  if (token) headers.Authorization = 'Bearer ' + token;
  if (body) headers['Content-Type'] = 'application/json';
  const controller = new AbortController(),
    timeout = setTimeout(() => controller.abort(), 7000);
  try {
    const response = await fetch('/api/' + path, {
      method: body ? 'POST' : 'GET',
      headers,
      body: JSON.stringify(body),
      cache: 'no-store',
      mode: 'same-origin',
      credentials: 'omit',
      redirect: 'error',
      signal: controller.signal,
      keepalive,
    });
    const data = await response.json();
    if (!response.ok)
      throw Object.assign(new Error(data.error || 'Request failed.'), { status: response.status });
    return data;
  } finally {
    clearTimeout(timeout);
  }
}
function disconnect() {
  if (token) request('disconnect', {}, true).catch(() => {});
  clearSession('Disconnected. Restart Local Web on your phone to pair again.');
}
window.addEventListener('pagehide', disconnect);
$('pair').onsubmit = async (e) => {
  e.preventDefault();
  const current = ++generation;
  const button = $('pair').querySelector('button');
  button.disabled = true;
  $('pair-error').textContent = '';
  try {
    const result = await request('pair', { code: $('code').value });
    if (current !== generation) return;
    token = result.token;
    $('code').value = '';
    await refresh();
  } catch (error) {
    if (current !== generation) return;
    button.disabled = false;
    $('pair-error').textContent = error.status
      ? error.message
      : 'Could not reach your phone. Check that Local Web is running.';
    $('code').select();
  }
};

function syncTimer(timer) {
  const changed = week.summary.timer.revision !== timer.revision;
  week.summary.timer = timer;
  deadline = timer.running ? Date.now() + timer.remaining * 1000 : 0;
  if (changed || !$('timerVal')) {
    dock();
    if (sheet.open && active === 'timer') clockPanel();
  }
  tickClock();
}
function tickClock() {
  if (!week) return;
  const left = deadline
    ? Math.max(0, Math.ceil((deadline - Date.now()) / 1000))
    : week.summary.timer.remaining;
  for (const id of ['timerVal', 'seconds']) if ($(id)) $(id).textContent = fmt(left);
}
setInterval(tickClock, 500);
function showWriteError(error) {
  const msg =
    error.status === 409
      ? 'The phone has a newer value or this edit is locked. Review the latest version and try again.'
      : error.message;
  if (sheet.open && $('alert')) {
    $('alert').textContent = msg;
    if (error.status === 409 && active === 'notes') {
      const latest = document.createElement('p');
      latest.className = 'noteConflict';
      latest.textContent = 'Phone note · ' + (selected().wellness.note || '(empty)');
      $('alert').append(latest);
    }
    if (error.status === 409 && (active === 'notes' || active === 'entry')) {
      $('alert').insertAdjacentHTML(
        'beforeend',
        btn('close', 'Close and review', 'Close and review', 'action full'),
      );
    }
  } else toast(msg);
}
function save(path, body, { date = week.selected, close = false } = {}) {
  if (!busy) refresh(date, { path, body, close });
}
function selectDay(date) {
  if (date < '1900-01-01' || date > '2200-12-31')
    return toast('Choose a date between 1900 and 2200.');
  sheet.close();
  refresh(date);
}
async function refresh(date, write, background = false) {
  if (!token || busy) return;
  const current = ++generation;
  clearTimeout(poll);
  const first = week === null;
  const saving = write && $('save');
  if (write) {
    busy = true;
    if (saving) saving.disabled = true;
    $('sync').textContent = 'Saving on your phone…';
  }
  let writeError;
  try {
    if (write) {
      try {
        await request(write.path, write.body);
      } catch (e) {
        if (![400, 409, 413].includes(e.status)) throw e;
        writeError = e;
        date = week.selected;
      }
      if (current !== generation) return;
      if (!writeError && write.close) sheet.close();
    }
    const params = new URLSearchParams();
    if (date) params.set('date', date);
    if (background) params.set('version', week.version);
    const data = await request('week?' + params);
    if (current !== generation) return;
    if (data.unchanged) {
      syncTimer(data.timer);
    } else {
      const previous = week?.summary.timer;
      week = data;
      const timer = data.summary.timer;
      if (previous) week.summary.timer = previous;
      syncTimer(timer);
      render();
      if (first) {
        showDashboard(true);
        $('hello').focus({ preventScroll: true });
      }
    }
    $('sync').textContent = 'Saved on your phone';
    if (writeError) showWriteError(writeError);
    else if (write?.close) toast('Saved on your phone');
  } catch (e) {
    if (current !== generation) return;
    // Failure after sending a command may mean the phone already applied it.
    // Never retain previous data on screen after a disconnect.
    if (write || first || !e.status || e.status === 401 || e.status === 403 || e.status >= 500) {
      clearSession(
        (write ? 'Check your phone before retrying the edit. ' : '') +
          'Connection ended. Restart Local Web on your phone.',
      );
    } else {
      toast(e.message);
    }
  } finally {
    if (current === generation) {
      busy = false;
      if (saving) saving.disabled = false;
      if (week) poll = setTimeout(() => refresh(week.selected, null, true), pollMs);
    }
  }
}
document.addEventListener('visibilitychange', () => {
  if (!document.hidden && week && !busy) refresh(week.selected, null, true);
});
