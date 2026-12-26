'use strict';
const $ = (id) => document.getElementById(id);
const paths = {
  Today:
    'M4 3h5a1 1 0 0 1 1 1v5a1 1 0 0 1-1 1H4a1 1 0 0 1-1-1V4a1 1 0 0 1 1-1zm11 0h5a1 1 0 0 1 1 1v5a1 1 0 0 1-1 1h-5a1 1 0 0 1-1-1V4a1 1 0 0 1 1-1zM4 14h5a1 1 0 0 1 1 1v5a1 1 0 0 1-1 1H4a1 1 0 0 1-1-1v-5a1 1 0 0 1 1-1zm11 0h5a1 1 0 0 1 1 1v5a1 1 0 0 1-1 1h-5a1 1 0 0 1-1-1v-5a1 1 0 0 1 1-1z',
  Plan: 'M5 4.5h14q2 0 2 2V19q0 2-2 2H5q-2 0-2-2V6.5q0-2 2-2ZM7.5 2v5m9-5v5M3 10h18m-13 4h.1m3.9 0h.1m3.9 0h.1M8 17.5h.1m3.9 0h.1',
  Health: 'M12 21C-6 10 6-2 12 6c6-8 18 4 0 15ZM4 12h4l2-3 3 6 2-3h5',
  Life: 'm3 10 9-7 9 7v9q0 2-2 2h-5v-7h-4v7H5q-2 0-2-2Z',
  Notes:
    'M6 3h13q1 0 1 2v14q0 2-2 2H6q-1.5 0-1.5-2V5Q4.5 3 6 3Zm-3 5h3m-3 4h3m-3 4h3m3-13v18m3-13h4m-4 4h3',
  Progress: 'M4 20V12m5 8V5m6 15V9m5 11V3',
  phone: 'M8 2h8q2 0 2 2v16q0 2-2 2H8q-2 0-2-2V4q0-2 2-2zm3 16.5h2',
  search: 'M18.6 10.8a7.8 7.8 0 1 1-15.6 0 7.8 7.8 0 0 1 15.6 0ZM16.5 16.5l4.8 4.8',
  moon: 'M21 14A9.45 9.45 0 0 1 10 3a9.5 9.5 0 1 0 11 11Z',
  sun: 'M17 12a5 5 0 1 1-10 0 5 5 0 0 1 10 0Zm-5-10v2m0 16v2M2 12h2m16 0h2M5 5l1.5 1.5m11 11L19 19M5 19l1.5-1.5m11-11L19 5',
  sunset: 'M2 17h20M5 20h14M6 14a6 6 0 1 1 12 0M12 3v2M3 6l1.5 1.5M21 6l-1.5 1.5M1 13h2m18 0h2',
  flame: 'M12 22c-8 0-10-8-5-14q0 4 2.5 4C9 8 14 6.5 12 2c7 3 13 20 0 20Z',
  star: 'm12 2 3.1 6.4 7 1-5 5 1.1 7-6.2-3.4-6.2 3.4 1.1-7-5-5 7-1Z',
  left: 'm14.5 6.5-5.5 5.5 5.5 5.5',
  right: 'm9.5 6.5 5.5 5.5-5.5 5.5',
  Work: 'M4 7h16q2 0 2 2v9q0 2-2 2H4q-2 0-2-2V9q0-2 2-2ZM8 7V5q0-2 2-2h4q2 0 2 2v2M2 11q10 4 20 0M12 12v3',
  Fitness:
    'M6 4 4 6l4 4 2-2zM3 7 1.5 8.5l4 4L7 11m10 2 1.5-1.5 4 4-1.5 1.5m-5-3-2 2 4 4 2-2zM9 9l6 6M5 3l2-2 5 5-2 2m4 8-2 2 5 5 2-2',
  Care: 'M12 20C8 16 6 10 12 3c6 7 4 13 0 17ZM8.8 10Q5 8 2 8q0 11 10 12 10-1 10-12-3 0-6.8 2M2 17q3 4 10 3 7 1 10-3',
  clock: 'M21 12a9 9 0 1 1-18 0 9 9 0 0 1 18 0ZM12 6.5V12l3.7 2.3',
  plus: 'M5 12h14M12 5v14',
  check: 'm5 12 4.5 4.5L19 7',
  track: 'M2 12h5l3-8 4 16 3-8h5',
  water: 'M12 2C10 6 5 11 5 15a7 7 0 1 0 14 0C19 11 14 6 12 2Z',
  bolt: 'M13 2 4 14h7l-1 8 10-13h-8z',
  task: 'm3 6 2 2 4-5M3 13l2 2 4-5M3 20l2 2 4-5M12 6h9m-9 7h9m-9 7h9',
  habit: 'M4 22c0-7 6-9 11-13M5.5 16C1 6 13 7 20 3c2 11-2 20-14.5 13Z',
  flag: 'M5 22V4c5-5 9 4 15 0v10c-6 4-10-5-15 0',
  pencil: 'M4 16 16 4q3-3 5 2L8 19l-5 2zM14 6l4 4',
  timer: 'M20 14a8 8 0 1 1-16 0 8 8 0 1 1 16 0ZM10 2h4M12 6V2m6 6 2-2M12 14l2.5-3',
  pause: 'M6 4h4v16H6Zm8 0h4v16h-4Z',
  play: 'M6 4 20 12 6 20Z',
  music:
    'M9 17V6l12-3v12M9 17a3 3 0 1 1-6 0 3 3 0 0 1 6 0Zm12-2a3 3 0 1 1-6 0 3 3 0 0 1 6 0ZM9 10l12-3',
  sparkle: 'M10 4Q11 12 18 13q-7 1-8 9-1-8-8-9 7-1 8-9Zm9-3v6m-3-3h6',
  close: 'M6 6l12 12M6 18 18 6',
  focus: 'M22 12a10 10 0 1 1-20 0 10 10 0 1 1 20 0Zm-4 0a6 6 0 1 1-12 0 6 6 0 0 1 12 0Zm-6-.5v1',
  bell: 'M4 17h16c-4-5 1-12-8-13C3 5 8 12 4 17ZM10 20q2 3 4 0m-2-18v1',
  smile: 'M22 12a10 10 0 1 1-20 0 10 10 0 1 1 20 0ZM8.5 10v.2m7-.2v.2M8 14q4 5 8 0',
};
const icon = (n, s = 20) =>
  `<svg width="${s}" height="${s}" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-linecap="round" stroke-linejoin="round" stroke-width="1.8" aria-hidden="true" class="ico ${n}"><path d="${paths[n]}"/></svg>`;
const esc = (t) =>
  String(t)
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;');
const btn = (go, what, label, cls = 'ib') =>
  `<button data-go="${esc(go)}" class="${cls}" title="${esc(label)}" aria-label="${esc(label)}">${what}</button>`;
