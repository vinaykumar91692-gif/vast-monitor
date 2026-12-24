'use strict';
const $ = q => document.querySelector(q);
const paths = {
settings: 'M12.22 2h-.44a2 2 0 0 0-2 2v.18a2 2 0 0 1-1 1.73l-.43.25a2 2 0 0 1-2 0l-.15-.08a2 2 0 0 0-2.73.73l-.22.38a2 2 0 0 0 .73 2.73l.15.1a2 2 0 0 1 1 1.72v.51a2 2 0 0 1-1 1.74l-.15.09a2 2 0 0 0-.73 2.73l.22.38a2 2 0 0 0 2.73.73l.15-.08a2 2 0 0 1 2 0l.43.25a2 2 0 0 1 1 1.73V20a2 2 0 0 0 2 2h.44a2 2 0 0 0 2-2v-.18a2 2 0 0 1 1-1.73l.43-.25a2 2 0 0 1 2 0l.15.08a2 2 0 0 0 2.73-.73l.22-.39a2 2 0 0 0-.73-2.73l-.15-.08a2 2 0 0 1-1-1.74v-.5a2 2 0 0 1 1-1.74l.15-.09a2 2 0 0 0 .73-2.73l-.22-.38a2 2 0 0 0-2.73-.73l-.15.08a2 2 0 0 1-2 0l-.43-.25a2 2 0 0 1-1-1.73V4a2 2 0 0 0-2-2z M15 12a3 3 0 1 1-6 0 3 3 0 0 1 6 0z',
 overview:'M3 3h7v7H3zM14 3h7v7h-7zM3 14h7v7H3zM14 14h7v7h-7z',
 machines:'M3 4h18v6H3zM3 14h18v6H3zM7 7h.01M7 17h.01',
 vitals:'M2 12h4l2.5-7 4 14L15 12h7',
 earnings:'M4 20V10M10 20V4M16 20v-7M22 20H2',
 alerts:'M6 17h12l-1.5-3V10a4.5 4.5 0 0 0-9 0v4zM10 20a2 2 0 0 0 4 0',
 moon:'M21 14a9 9 0 1 1-11-11 8 8 0 0 0 11 11z',
 sun:'M17 12a5 5 0 1 1-10 0 5 5 0 0 1 10 0M12 1v2M12 21v2M1 12h2M21 12h2M4 4l1.5 1.5M18.5 18.5L20 20M20 4l-1.5 1.5M5.5 18.5L4 20',
 key:'M13 11a5 5 0 1 0-1-4L3 16v5h5v-3h3v-3z M17 7h.2',
 wallet:'M4 8a2 2 0 0 1 2-2h12a2 2 0 0 1 2 2v9a2 2 0 0 1-2 2H6a2 2 0 0 1-2-2zM16 12h4M4 8l11-4',
 server:'M4 4h16v6H4zM4 14h16v6H4zM8 7h.01M8 17h.01',
 cpu:'M7 7h10v10H7zM9 3v4M15 3v4M9 17v4M15 17v4M3 9h4M3 15h4M17 9h4M17 15h4',
 memory:'M4 7h16v10H4zM7 4v3M17 4v3M7 17v3M17 17v3M8 11h8M8 14h5',
 gpu:'M3 7h18v10H3zM7 11h4M7 14h6M17 11h.01M17 14h.01',
 disk:'M4 14h16M6 14l2-7h8l2 7v4H6zM8 18h.01M12 18h.01',
 network:'M12 3v6M12 15v6M5 12h14M5 12l3-3M5 12l3 3M19 12l-3-3M19 12l-3 3',
 docker:'M4 11h16v3a6 6 0 0 1-6 6h-4a6 6 0 0 1-6-6zM7 11V8h3v3M11 11V8h3v3M15 11V8h3v3M11 8V5h3v3',
 bolt:'M13 2L5 14h6l-1 8 8-12h-6z',
 hot:'M12 3c1 3 4 5 4 9a4 4 0 0 1-8 0c0-2 1-3 2-4 0 2 1 3 2 3 1-2 0-5 0-8z',
 right:'M9 6l6 6-6 6',
 warn:'M12 3L2 20h20zM12 9v5M12 17h.01',
 calendar:'M4 6h16v14H4zM8 3v4M16 3v4M4 10h16',
 refresh:'M20 10A8 8 0 0 0 6 6L3 9m0-6v6h6 M4 14a8 8 0 0 0 14 4l3-3m0 6v-6h-6',
 export:'M12 3v12 M7 10l5 5 5-5 M4 15v5h16v-5',
 close:'M6 6l12 12M18 6L6 18',
 bell:'M6 17h12l-1.5-3V10a4.5 4.5 0 0 0-9 0v4zM10 20a2 2 0 0 0 4 0',
 controls:'M4 21v-7M4 10V3M12 21v-9M12 8V3M20 21v-5M20 12V3M1 14h6M9 8h6M17 16h6'
};
const icon = (k, size = 18) => `<svg aria-hidden="true" width="${size}" height="${size}" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round"><path d="${paths[k] || ''}"/></svg>`;
const esc = s => String(s ?? '').replace(/[&<>"']/g, c => ({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));

const currency = $('#currency');
currency.value = document.cookie.split('; ').includes('vastUnit=USD') ? 'USD' : 'INR';
let quote = {rate: 92.09, date: '2026-12-17', fallback: true};
const inr = () => currency.value === 'INR';
const convert = v => v == null ? null : v * (inr() ? quote.rate : 1);
const displayMoney = (v, precision = 2) => v == null ? '—' : v.toLocaleString(inr() ? 'en-IN' : 'en-US', {style: 'currency', currency: currency.value, minimumFractionDigits: precision, maximumFractionDigits: precision});
const money = (v, precision = 2) => displayMoney(convert(v), precision);
const hourly = v => v == null ? '—' : money(v, inr() ? 2 : 3);
const total = a => a?.length ? a.reduce((s, v) => s + (v || 0), 0) : null;
const labels = ['GPU rental', 'Storage', 'Bandwidth'];
const titles = {overview: 'Host overview', machines: 'Machines', vitals: 'Vitals', controls: 'Controls', earnings: 'Earnings', alerts: 'Alerts', settings: 'Settings'};
const zeroPad = n => String(n).padStart(2, '0');
const date = (day, full = false) => new Date(day * 86400000).toLocaleDateString('en-GB', {day: 'numeric', month: 'short', year: full ? 'numeric' : undefined, timeZone: 'UTC'});
const utcDate = ts => new Date(ts * 1000).toLocaleDateString('en-GB', {day: 'numeric', month: 'short', year: 'numeric', timeZone: 'UTC'});
const dateTime = ts => { const d = new Date(ts * 1000); return d.toLocaleDateString('en-US', {month: 'short', day: 'numeric', year: 'numeric'}) + ' at ' + d.toLocaleTimeString('en-US', {hour: 'numeric', minute: '2-digit'}); };
const pct = (v, digits = 2) => v == null ? '—' : Number(v).toFixed(digits) + '%';
const titleCase = s => s ? s[0].toUpperCase() + s.slice(1) : '';

currency.onchange = () => {
 document.cookie = 'vastUnit=' + currency.value + '; Path=/; Max-Age=31536000; SameSite=Strict';
 render(true);
};
async function updateRate() {
 try {
  const r = await fetch('/api/rate', {credentials: 'omit', signal: AbortSignal.timeout(9000)});
  const fx = await r.json();
  if (Number.isFinite(fx.rate) && fx.rate > 0 && /^\d{4}-\d{2}-\d{2}$/.test(fx.date) && fx.date >= quote.date) {
   if (!document.querySelector('dialog[open]')) { quote = fx; render(); }
  }
 } catch {}
}
let themeList = [], chosenTheme = 'graphite';
function mixHex(a, b, t) {
 const p = h => [0, 2, 4].map(i => parseInt(h.slice(i, i + 2), 16));
 const [ar, ag, ab] = p(a), [br, bg, bb] = p(b);
 return [ar + (br - ar) * t, ag + (bg - ag) * t, ab + (bb - ab) * t].map(v => Math.round(v).toString(16).padStart(2, '0')).join('');
}
function applyThemePalette() {
 const html = document.documentElement;
 const root = html.style;
 const props = ['--bg', '--panel', '--accent', '--control', '--inset', '--muted', '--line', '--bg-image', '--bg-scrim', '--glass-mix', '--glass-color'];
 for (const p of props) root.removeProperty(p);
 const palette = themeList.find(t => t.id === chosenTheme) || themeList[0];
 if (!palette) return;
 const dark = document.documentElement.dataset.theme === 'dark';
 const values = palette[dark ? 'dark' : 'light'];
 if (!Array.isArray(values) || values.length < 3) return;
 const [bg, panel, accent] = values;
 root.setProperty('--bg', '#' + bg);
 root.setProperty('--panel', '#' + panel);
 root.setProperty('--accent', '#' + accent);
 // Fill strength from the theme file (computed from the wallpaper's luminance so text stays readable),
 // reduced by the user's Glass transparency setting (100% -> 12% fill, nearly clear).
 const glassBase = Math.min(1, Math.max(0.12, Number(palette.glass ? (dark ? palette.glass.dark : palette.glass.light) : 0.6) || 0.6));
 const glassT = Math.min(100, Math.max(0, Number(settings.glassTransparency ?? 0) || 0)) / 100;
 const glassValue = Math.max(0.12, glassBase - glassT * Math.max(0, glassBase - 0.12));
 // At high transparency a reader scrim (black in dark, white in light) is merged under the panel tint
 // so text stays readable over bright wallpapers while the wallpaper still shows through.
 const glassScrim = palette.id === 'graphite' ? 0 : Math.min(0.6, glassT * (dark ? 0.55 : 0.45));
 const glassTotal = 1 - (1 - glassValue) * (1 - glassScrim);
 root.setProperty('--glass-color', '#' + mixHex(dark ? '000000' : 'ffffff', panel, glassTotal > 1e-6 ? glassValue / glassTotal : 1));
 // Blur follows the single slider: 0 % = 16 px frosted, 100 % = crystal clear.
 root.setProperty('--glass-blur', Math.max(0, 16 * (1 - glassT)).toFixed(1) + 'px');
 root.setProperty('--glass-mix', Math.round(Math.min(1, glassTotal) * 100) + '%');
 if (palette.id === 'graphite') {
  root.setProperty('--control', dark ? '#1f201c' : '#e9eae7');
  root.setProperty('--inset', dark ? '#242521' : '#e4e5e2');
  root.setProperty('--muted', dark ? '#969891' : '#6c6f68');
  root.setProperty('--line', dark ? 'rgba(223,224,221,.09)' : 'rgba(22,23,20,.12)');
 } else {
  root.setProperty('--control', '#' + mixHex(panel, dark ? 'ffffff' : '000000', dark ? 0.08 : 0.05));
  root.setProperty('--inset', '#' + mixHex(panel, dark ? 'ffffff' : '000000', dark ? 0.12 : 0.08));
  root.setProperty('--muted', '#' + mixHex(panel, dark ? 'dfe0dd' : '161714', 0.56));
  root.setProperty('--line', '#' + mixHex(panel, dark ? 'ffffff' : '000000', dark ? 0.14 : 0.13));
 }
 html.dataset.vastTheme = palette.id;
 if (palette.id === 'graphite') root.setProperty('--bg-image', 'none');
 else root.setProperty('--bg-image', `url("/theme-art/bg/${palette.id}.jpg")`);
 root.setProperty('--bg-scrim', 'transparent');
}
function setTheme(theme) {
 const dark = theme === 'dark', button = $('#theme');
 document.documentElement.dataset.theme = theme;
 button.innerHTML = icon(dark ? 'sun' : 'moon');
 button.title = dark ? 'Switch to light mode' : 'Switch to dark mode';
 button.setAttribute('aria-label', button.title);
 applyThemePalette();
}
setTheme(document.cookie.split('; ').includes('vastMonitorTheme=light') ? 'light' : 'dark');
$('#theme').onclick = () => {
 const theme = document.documentElement.dataset.theme === 'dark' ? 'light' : 'dark';
 switchAppearance(theme);
 document.cookie = 'vastMonitorTheme=' + theme + '; Path=/; Max-Age=31536000; SameSite=Strict';
};

const access = $('#access'), detail = $('#detail'), period = $('#period'), tip = $('#tip');
let data, page = 'overview', rows = [], days = [], parts = null, issues = [], counts = {}, busy = false, err = '';
let query = '', listingFilter = 'All', gpuModel = '', statusFilter = 'All', verifyFilter = '', sortBy = 'Name';

$('#refresh').innerHTML = icon('refresh', 15);
$('#export').innerHTML = icon('export', 14) + 'Export';

function state(m) {
 if (m.status) return m.status;
 if (m.online === false) return 'Offline';
 if (m.used > 0) return m.used === m.n ? 'Rented' : 'Partial';
 if (m.used === 0) return 'Idle';
 return m.online ? 'Online' : 'Unknown';
}
function prepare() {
 rows = data.fleet ?? [];
 days = Array.from({length: data.end - data.start + 1}, (_, i) => ({day: data.start + i, values: data.report?.days?.[data.start + i]}));
 const rep = data.report;
 parts = data.summary ?? rep?.summary ?? null;
 if (!parts) {
  const reported = days.filter(d => d.values);
  if (reported.length) parts = [0, 1, 2].map(i => reported.reduce((s, d) => s + (d.values[i] ?? 0), 0));
 }
 issues = [];
 counts = {Rented: 0, Idle: 0, Offline: 0, Unknown: 0};
 for (const m of rows) {
  if (m.online === false) counts.Offline += m.n ?? 0;
  else if (m.used == null) counts.Unknown += m.n ?? 0;
  else { counts.Rented += m.used; counts.Idle += (m.n ?? 0) - m.used; }
  if (m.online === false) issues.push([m, 'Machine offline', 'Check power, network connectivity and the Vast.ai host service.']);
  if (m.temp != null && m.temp >= 85) issues.push([m, 'GPU temperature at or above 85°C', m.temp.toFixed(1) + '°C reported. Check cooling and airflow.']);
  if (m.reports > 0) issues.push([m, m.reports + ' host report' + (m.reports === 1 ? '' : 's'), 'Review the machine reports in the Vast.ai host console.']);
  if (m.reliability != null && m.reliability < 98) issues.push([m, 'Reliability below 98%', m.reliability.toFixed(2) + '% reported reliability. Review recent downtime.']);
 }
}
const amountLabel = v => v == null ? '—' : `<span data-money="${v}">${money(v)}</span>`;
const sm = (title, value, detail) => `<div class="sm"><div class="t">${title}</div><div class="v">${value}</div><div class="d">${detail}</div></div>`;

function summary() {
 const t = total(parts), today = total(days.at(-1)?.values);
 const known = rows.length && rows.every(m => m.n != null && m.used != null);
 const used = rows.reduce((s, m) => s + (m.used ?? 0), 0), capacity = rows.reduce((s, m) => s + (m.n ?? 0), 0);
 return `<section class="panel summary">
  ${sm('Today', amountLabel(today), 'Since 00:00 UTC')}
  ${sm('Period earnings', amountLabel(t), 'Last ' + data.span + ' days')}
  ${sm('Account balance', amountLabel(data.balance), inr() ? 'Vast.ai · INR estimate' : 'Reported by Vast.ai')}
  ${sm('GPUs rented', known ? used + ' <span class="denom" style="color:var(--muted)">/ ' + capacity + '</span>' : '—', rows.length ? rows.length + ' machine' + (rows.length === 1 ? '' : 's') : 'Fleet unavailable')}
 </section>`;
}

function barsHtml() {
 const max = Math.max(0.04, ...days.map(d => d.values ? convert(total(d.values)) : 0));
 const unit = 10 ** Math.floor(Math.log10(max / 4)) || 1, step = Math.ceil(max / 4 / unit) * unit;
 const top = step * 4;
 const lines = Array.from({length: 5}, (_, i) => `<div class="gridline" style="bottom:${i * 25}%"><span>${displayMoney(i * step, step < 1 ? 2 : 0)}</span></div>`).join('');
 const tick = innerWidth < 560 ? Math.ceil(days.length / 4) : days.length === 90 ? 15 : days.length === 30 ? 5 : days.length === 14 ? 3 : 1;
 const bars = days.map(({day, values: v}, i) => {
  const label = date(day, true) + ' · ' + (v ? money(total(v)) : 'No data');
  const segs = v ? `<i style="height:${Math.max(0, convert(total(v))) * 25 / top}%"></i>` : '';
  return `<button class="bar" data-day="${i}" aria-label="${label}">${segs}${i % tick === 0 ? `<span>${date(day)}</span>` : ''}</button>`;
 }).join('');
 return {lines, bars};
}

function chartPanel() {
 const has = days.some(d => d.values);
 const head = `<div class="row"><h2>Daily earnings</h2><span id="chartReadout" class="hint">${currency.value} · UTC</span></div>`;
 if (!has) return `<section class="panel chart">${head}<div class="empty">No daily earnings reported for this period.</div></section>`;
 const {lines, bars} = barsHtml();
 const legend = `<div class="legend">
  <span class="lg"><i class="dot gpu"></i>GPU rental <b>${amountLabel(parts?.[0])}</b></span>
  <span class="lg"><i class="dot storage"></i>Storage <b>${amountLabel(parts?.[1])}</b></span>
  <span class="lg"><i class="dot bandwidth"></i>Bandwidth <b>${amountLabel(parts?.[2])}</b></span>
  <span class="tot">Total <b>${amountLabel(total(parts))}</b></span></div>`;
 return `<section class="panel chart">${head}${legend}<div class="plot">${lines}<div class="bars">${bars}</div></div></section>`;
}

function manageButton(m) {
 return `<button class="manageBtn" data-manage="${esc(m.id)}" aria-label="Manage ${esc(m.name)}">Manage</button>`;
}

function payoutBlock() {
 const p = data.nextPayout;
 let inner;
 if (p) inner = `<div class="amtRow" style="margin-top:8px"><span class="amt">${money(p.amount)}</span><span class="pending">Pending</span></div><div class="sub">${esc(p.method)} · Issued ${utcDate(p.date)}</div>`;
 else if (data.payoutChecked) inner = '<p class="hint" style="margin-top:8px">No pending payout.</p>';
 else inner = '<p class="hint" style="margin-top:8px">Payout information unavailable.</p>';
 return `<div class="payout"><div class="sideHead">${icon('wallet')}<h2>Next payout</h2></div>${inner}</div>`;
}

function rentalSidebar() {
 const single = rows.length === 1 ? rows[0] : null;
 let body = '';
 if (!rows.length) body = `<p class="hint">${data.fleet ? 'No machines reported.' : 'Machine data unavailable.'}</p>`;
 else body = rows.slice(0, 4).map(m => {
  const st = state(m);
  const head = `<div class="mRow"><div><h3>${esc(m.name)}</h3><small>${esc(m.model)} · ${esc(st)}</small></div>${manageButton(m)}</div>`;
  const prog = m.n && m.used != null ? `<div class="progress" role="progressbar" aria-label="${m.used} of ${m.n} GPUs rented"><i style="width:${Math.max(0, Math.min(100, m.used / m.n * 100))}%"></i></div>` : '';
  const details = single ? `<div class="rows">
    <div class="r"><span>GPU / hour</span><b>${hourly(m.rate)}</b></div>
    <div class="r"><span>Minimum bid</span><b>${hourly(m.bid)}</b></div>
    <div class="r"><span>Reliability</span><b>${pct(m.reliability)}</b></div>
    <div class="r"><span>Temperature</span><b>${m.temp != null ? m.temp.toFixed(1) + ' °C' : '—'}</b></div>
   </div>` : '';
  return `<div class="mBlock">${head}${prog}${details}</div>`;
 }).join('<div class="divider"></div>');
 return `<section class="panel sidebar"><div class="sideHead">${icon('server')}<h2>GPU rental</h2></div>${body}<div class="divider"></div>${payoutBlock()}</section>`;
}

function overview() {
 return summary() + `<div class="overviewGrid">${chartPanel()}${rentalSidebar()}</div><section id="miniVitals" class="panel vitalsSummary"></section><section id="hostsPanel" class="panel hostsPanel" hidden></section>`;
}

function figures() {
 const fig = (title, value, sub, lead) => `<div class="figure${lead ? ' lead' : ''}"><div class="t">${title}</div><div class="v">${value}</div><div class="d">${sub}</div></div>`;
 return `<div class="figures">
  ${fig('Period earnings', amountLabel(parts ? total(parts) : null), 'Last ' + data.span + ' days', true)}
  ${fig('GPU rental', amountLabel(parts?.[0]), 'Compute')}
  ${fig('Storage', amountLabel(parts?.[1]), 'Disk')}
  ${fig('Bandwidth', amountLabel(parts?.[2]), 'Upload and download')}
 </div>`;
}
function splitFor(day) {
 const split = data.report?.split;
 if (!split) return null;
 return split[day] ?? split[String(day)] ?? null;
}
function ledger() {
 const tr = [...days].reverse().map(d => {
  const v = d.values, s = splitFor(d.day);
  return `<tr><td>${date(d.day, true)}</td><td>${money(v?.[0])}</td><td>${money(v?.[1])}</td><td>${money(s?.[0])}</td><td>${money(s?.[1])}</td><td><b>${money(v ? total(v) : null)}</b></td></tr>`;
 }).join('');
 return `<section class="panel ledger"><h2>Daily breakdown</h2><table><thead><tr><th>Date UTC</th><th>GPU rental</th><th>Storage</th><th>Upload</th><th>Download</th><th>Total</th></tr></thead><tbody>${tr}</tbody></table></section>`;
}
function payoutHistory() {
 const list = data.payouts || [];
 const p = data.nextPayout;
 const next = p ? `<span>Next payout</span><span class="amt">${money(p.amount)}</span><span class="pending">Pending</span><span>${esc(p.method)} · Issued ${utcDate(p.date)}</span>`
  : (data.payoutChecked ? '<span>No pending payout.</span>' : '');
 const tr = list.slice(0, 10).map(r => `<tr><td>${utcDate(r.date)}</td><td>${r.id ? esc(r.id) : '—'}</td><td>${r.paid ? utcDate(r.paid) : '<span class="hint">Pending</span>'}</td><td>${esc(r.method)}</td><td><b>${money(r.amount)}</b></td></tr>`).join('');
 return `<section class="panel ledger"><div class="payHead"><h2>${icon('wallet')}Payout history</h2><div class="next">${next}</div></div>
  ${list.length ? `<table><thead><tr><th>Date</th><th>Invoice ID</th><th>Paid date</th><th>Service</th><th>Amount</th></tr></thead><tbody>${tr}</tbody></table>` : `<div class="empty">${data.payoutChecked ? 'No payouts in this period.' : 'Payout history unavailable.'}</div>`}</section>`;
}
function earningsPage() { return figures() + chartPanel() + ledger() + payoutHistory(); }

function thermalAlerts() {
 const alerts = [];
 for (const gpu of lastVitals?.gpus || []) {
  if (gpu.id == null) continue;
  for (const [field, threshold, sensor] of [['hotspot_temp', settings.gpuHotspot, 'hotspot'], ['memory_temp', settings.gpuMemoryTemp, 'memory']]) {
   const value = gpu[field];
   if (threshold > 0 && Number.isFinite(value) && value >= threshold)
    alerts.push({id: String(gpu.id), sensor, value, host: lastVitals.host || 'Host'});
  }
 }
 return alerts;
}
function fleetAlerts() {
 if (typeof hostRows !== 'function' || typeof hostRowState !== 'function') return [];
 const found = [];
 for (const row of hostRows()) {
  if (row.selected || hostRowState(row) !== 'live' || !row.reading) continue;
  const r = row.reading, s = r.stats || {}, gpus = r.gpus || [];
  const temps = gpus.map(g => g.temp).filter(Number.isFinite);
  if (settings.gpuTemp > 0 && temps.length && Math.max(...temps) >= settings.gpuTemp)
   found.push({key: `fleet.${row.id}.gpu.temperature`, host: row.name, message: `GPU at ${Math.round(Math.max(...temps))}°C`});
  for (const gpu of gpus) {
   if (gpu.id == null) continue;
   for (const [field, threshold, sensor] of [['hotspot_temp', settings.gpuHotspot, 'hotspot'], ['memory_temp', settings.gpuMemoryTemp, 'memory']]) {
    const val = gpu[field];
    if (threshold > 0 && Number.isFinite(val) && val >= threshold)
     found.push({key: `fleet.${row.id}.gpu.${gpu.id}.${sensor}`, host: row.name, message: `GPU ${gpu.id} ${sensor} at ${val.toFixed(1)}°C`});
   }
  }
  if (Number.isFinite(s.cpu) && s.cpu >= settings.cpu)
   found.push({key: `fleet.${row.id}.cpu`, host: row.name, message: `CPU at ${Math.round(s.cpu)}%`});
  if (Number.isFinite(s.mp) && s.mp >= settings.ram)
   found.push({key: `fleet.${row.id}.ram`, host: row.name, message: `RAM at ${Math.round(s.mp)}%`});
  if (Number.isFinite(s.dp) && s.dp >= settings.disk)
   found.push({key: `fleet.${row.id}.disk`, host: row.name, message: `root disk at ${Math.round(s.dp)}%`});
 }
 return found;
}
function alertsPage() {
 const thermal = thermalAlerts().map(a => `<div class="alertRow">${icon('warn', 16)}<div><b>${esc(a.host)}</b> · GPU ${esc(a.id)} ${esc(a.sensor)} at ${a.value.toFixed(1)} °C</div></div>`).join('');
 const fleet = fleetAlerts().map(a => `<div class="alertRow">${icon('warn', 16)}<div><b>${esc(a.host)}</b> ${esc(a.message)}</div></div>`).join('');
 const list = thermal + fleet + issues.map(([m, title, msg]) => `<div class="alertRow">${icon('warn', 16)}<div><b>${esc(m.name)}</b> · ${esc(title)} <span class="hint">${esc(msg)}</span></div><span class="sp"></span><button class="manageBtn" data-manage="${esc(m.id)}">Inspect</button></div>`).join('');
 return `<section class="panel">${list || `<div class="empty">${rows.length ? 'No alerts in the available readings.' : 'Machine data unavailable.'}</div>`}</section>`;
}

/* ---------- Machines ---------- */
function filteredMachines() {
 const q = query.trim().toLowerCase();
 const list = rows.filter(m => {
  if (listingFilter === 'Listed' && m.listed !== true) return false;
  if (listingFilter === 'Unlisted' && m.listed !== false) return false;
  if (gpuModel && m.model !== gpuModel) return false;
  if (statusFilter !== 'All' && state(m) !== statusFilter) return false;
  if (verifyFilter && (m.verify || '').toLowerCase() !== verifyFilter) return false;
  if (q && ![(m.name || ''), (m.model || ''), m.id, (m.location || ''), (m.hw?.ip || '')].join(' ').toLowerCase().includes(q)) return false;
  return true;
 });
 const sorters = {
  'Name': (a, b) => String(a.name).localeCompare(String(b.name)),
  'Lowest price': (a, b) => (a.rate ?? 1e9) - (b.rate ?? 1e9),
  'Highest reliability': (a, b) => (b.reliability ?? -1) - (a.reliability ?? -1),
  'Highest earnings': (a, b) => (total(data.report?.machines?.[b.id] ?? []) ?? 0) - (total(data.report?.machines?.[a.id] ?? []) ?? 0)
 };
 return list.sort(sorters[sortBy] || sorters['Name']);
}
function machineCard(m) {
 const hw = m.hw || {}, li = m.listing || {}, st = state(m);
 const num = (v, d = 1, u = '') => v == null ? '—' : Number(v).toFixed(d) + u;
 const spec = (title, items) => `<div class="spec"><h4>${title}</h4>${items.map(([k, v]) => `<div class="sr"><span>${k}</span><b title="${String(v == null || v === '' ? '—' : v).replace(/"/g, '&quot;')}">${v == null || v === '' ? '—' : v}</b></div>`).join('')}</div>`;
 const pcie = [hw.pciGen != null ? 'PCIe ' + num(hw.pciGen, 0) : '', hw.lanes != null ? '×' + hw.lanes : ''].filter(Boolean).join(' ') || '—';
 const vol = li.volumeSize === 0 ? 'Off' : (li.volumeSize != null ? num(li.volumeSize, 0) + ' GB' : '—');
 const gpuSpecs = [['CUDA max', num(hw.cuda, 1)], ['Compute', num(hw.flops, 2, ' TFLOPS')], ['VRAM / GPU', num(hw.vram, 1, ' GB')], ['Memory BW', num(hw.vramBandwidth, 1, ' GB/s')], ['Driver', m.driver || '—']];
 const cpuSpecs = [['CPU', hw.cpu || '—'], [hw.cores == null ? 'Threads' : 'Cores / threads', hw.cores == null ? (hw.threads ?? '—') : `${hw.cores} / ${hw.threads ?? '—'}`], ['RAM', num(hw.memory, 1, ' GB')], ['Virtual machines', hw.vms == null ? '—' : (hw.vms ? 'Enabled' : 'Disabled')]];
 const netSpecs = [['IP', hw.ip || '—'], ['Location', m.location || '—'], ['Ports', hw.ports ?? '—'], ['Upload', num(m.up, 0, ' Mbps')], ['Download', num(m.down, 0, ' Mbps')]];
 const storageSpecs = [['Drive', hw.diskModel || '—'], ['Read speed', num(hw.diskSpeed, 0, ' MB/s')], ['Available', num(m.disk, 1, ' GB')], ['Total', num(hw.diskTotal, 1, ' GB')], ['Volume offer', vol]];
 const moboSpecs = [['Model', hw.motherboard || '—'], ['PCIe', pcie], ['Bandwidth', num(hw.pciBandwidth, 1, ' GB/s')], ['Reliability', pct(m.reliability)]];
 const chips = [];
 if (m.used != null && m.n != null) chips.push(`<span class="chip ${['Rented', 'Partial', 'Online'].includes(st) ? 'good' : st === 'Offline' ? 'warn' : ''}">${m.used} / ${m.n} GPUs rented</span>`);
 if (m.temp != null) chips.push(`<span>GPU ${m.temp.toFixed(1)} °C</span>`);
 if (li.minGpus != null) chips.push(`<span>Min. ${li.minGpus} GPUs</span>`);
 if (li.expiry) chips.push(`<span>Offer ends ${dateTime(li.expiry)}</span>`);
 if (m.clientEnd) chips.push(`<span>Latest contract ${dateTime(m.clientEnd)}</span>`);
 if (m.avgDay != null) chips.push(`<span>Avg. ${m.avgHour != null ? money(m.avgHour) + '/hr · ' : ''}${money(m.avgDay)}/day</span>`);
 else { const earned = data.report?.machines?.[m.id] ? total(data.report.machines[m.id]) : null; if (earned != null) chips.push(`<span>${money(earned)} earned in ${data.span} days</span>`); }
 const tags = [`<span class="chip ${['Rented', 'Partial', 'Online'].includes(st) ? 'good' : st === 'Offline' ? 'warn' : ''}">${esc(st)}</span>`];
 if (m.verify) tags.push(`<span class="chip">${esc(titleCase(m.verify))}</span>`);
 if (m.listed != null) tags.push(`<span class="chip">${m.listed ? 'Listed' : 'Unlisted'}</span>`);
 return `<article class="panel machine">
  <div class="machineHead">
   <span class="machineIcon">${icon('server')}</span>
   <div class="machineTitle"><h2>${m.n != null ? m.n + ' × ' : ''}${esc(m.model)}</h2><small>${esc(m.name)} · #${esc(m.id)}</small></div>
   <div class="tags">${tags.join('')}</div>
   <div class="machinePrice"><b>${hourly(m.rate)}</b><small>per GPU / hour</small></div>
   <button class="manageBtn" data-manage="${esc(m.id)}">Settings</button>
  </div>
  <div class="hr"></div>
  <div class="specs">${spec('GPU', gpuSpecs)}${spec('CPU & memory', cpuSpecs)}${spec('Network', netSpecs)}${spec('Storage', storageSpecs)}${spec('Motherboard', moboSpecs)}</div>
  <div class="machineChips">${chips.join('')}</div>
  <div class="hr"></div>
  <details class="contracts" data-contracts="${esc(m.id)}"><summary>Active contracts</summary><div class="contractList"></div></details>
 </article>`;
}
function machinesPage() {
 const gpus = [...new Set(rows.map(m => m.model).filter(Boolean))].sort();
 const verifs = [...new Set(rows.map(m => (m.verify || '').toLowerCase()).filter(Boolean))].sort();
 const option = (v, cur, label) => `<option value="${esc(v)}" ${v === cur ? 'selected' : ''}>${esc(label)}</option>`;
 const seg = ['All', 'Listed', 'Unlisted'].map(l => `<button data-listing="${l}" class="${listingFilter === l ? 'on' : ''}">${l}</button>`).join('');
 return `<section class="panel filterbar">
  <div class="filters">
   <input id="search" type="search" placeholder="Search name, GPU, IP or ID" value="${esc(query)}" aria-label="Search machines">
   <select id="gpuFilter" aria-label="GPU model">${option('', gpuModel, 'Any GPU')}${gpus.map(g => option(g, gpuModel, g)).join('')}</select>
   <select id="statusFilter" aria-label="Status">${['All', 'Rented', 'Partial', 'Idle', 'Online', 'Offline', 'Unknown'].map(s => option(s, statusFilter, s === 'All' ? 'Any status' : s)).join('')}</select>
   <select id="verifyFilter" aria-label="Verification">${option('', verifyFilter, 'Any verification')}${verifs.map(v => option(v, verifyFilter, titleCase(v))).join('')}</select>
   <select id="sortBy" aria-label="Sort">${['Name', 'Lowest price', 'Highest reliability', 'Highest earnings'].map(s => option(s, sortBy, s)).join('')}</select>
  </div>
  <div class="row2"><div class="segmented" role="group" aria-label="Listings">${seg}</div><span class="count" id="machineCount"></span></div>
 </section><section id="machineList" style="display:grid;gap:var(--gap)"></section>`;
}
function updateMachines() {
 const box = $('#machineList'); if (!box) return;
 const list = filteredMachines();
 box.innerHTML = list.length ? list.map(machineCard).join('') : `<div class="panel"><div class="empty">${rows.length ? 'No machines match these filters.' : 'Machine data unavailable.'}</div></div>`;
 const c = $('#machineCount'); if (c) c.textContent = `${list.length} of ${rows.length} machines`;
 const countFor = l => l === 'All' ? rows.length : rows.filter(m => l === 'Listed' ? m.listed === true : m.listed === false).length;
 document.querySelectorAll('.segmented button').forEach(b => { b.textContent = `${b.dataset.listing} (${countFor(b.dataset.listing)})`; });
}
function bindMachineControls() {
 const search = $('#search'); if (!search) return;
 search.oninput = e => { query = e.target.value; updateMachines(); };
 $('#gpuFilter').onchange = e => { gpuModel = e.target.value; updateMachines(); };
 $('#statusFilter').onchange = e => { statusFilter = e.target.value; updateMachines(); };
 $('#verifyFilter').onchange = e => { verifyFilter = e.target.value; updateMachines(); };
 $('#sortBy').onchange = e => { sortBy = e.target.value; updateMachines(); };
 document.querySelectorAll('.segmented button').forEach(b => b.onclick = () => {
  listingFilter = b.dataset.listing;
  document.querySelectorAll('.segmented button').forEach(x => x.classList.toggle('on', x === b));
  updateMachines();
 });
 updateMachines();
}

async function loadContracts(id, box) {
 if (box.dataset.loaded) return;
 box.dataset.loaded = '1';
 const list = box.querySelector('.contractList');
 list.innerHTML = '<div class="hint">Loading active contracts…</div>';
 try {
  const res = await fetch('/api/contracts', {method: 'POST', headers: {'Content-Type': 'application/json'}, body: JSON.stringify({span: +period.value, id}), signal: AbortSignal.timeout(30000)});
  const info = await res.json();
  if (!res.ok) throw new Error(info.error || 'Contracts unavailable.');
  const items = info.contracts || [];
  list.innerHTML = (info.partial ? '<div class="hint">Vast.ai returned partial contract details.</div>' : '') + (items.length ? items.map(c => `<div class="contractRow"><b>Contract #${esc(c.id)}</b><span class="hint">${esc([c.type, c.state].filter(Boolean).join(' · '))}</span><span class="sp"></span>${c.gpus != null ? `<span>${c.gpus} GPUs</span>` : ''}${c.disk != null ? `<span>${c.disk} GB</span>` : ''}${c.end ? `<span>Ends ${dateTime(c.end)}</span>` : ''}${c.price != null ? `<span>${hourly(c.price)}/GPU/hr</span>` : ''}${c.day != null ? `<span><b>${money(c.day)}/day</b></span>` : ''}</div>`).join('') : '<div class="hint">No active contracts.</div>');
 } catch (e) {
  box.dataset.loaded = '';
  list.innerHTML = `<div class="hint">Contracts unavailable. ${esc(e.message)}</div>`;
 }
}

function inspect(id) {
 const m = rows.find(r => r.id === id); if (!m) return;
 const hw = m.hw || {};
 const facts = [['Status', state(m)], ['Online', m.online == null ? 'Unknown' : m.online ? 'Yes' : 'No'], ['Rented GPUs', m.used ?? '—'], ['GPU temperature', m.temp != null ? m.temp.toFixed(1) + '°C' : '—'], ['Reliability', pct(m.reliability)], ['Verification', m.verify || '—'], ['Reports', m.reports ?? '—'], ['GPU rate / hr', hourly(m.rate)], ['Minimum bid', hourly(m.bid)], ['Period earnings', money(total(data.report?.machines?.[m.id] ?? []))], ['Location', m.location || '—'], ['IP', hw.ip || '—'], ['CPU', hw.cpu || '—'], ['Driver', m.driver || '—']];
 detail.innerHTML = `<div class="title"><h2 id="detailTitle">${esc(m.name)}</h2><button class="close" aria-label="Close">×</button></div><p>#${esc(id)} · ${m.n ?? '—'} × ${esc(m.model)} · ${date(data.start)} – ${date(data.end, true)}</p>${facts.map(([a, b]) => `<div class="fact"><span>${a}</span><b>${b == null || b === '' ? '—' : esc(b)}</b></div>`).join('')}<p><a target="_blank" rel="noreferrer" href="https://cloud.vast.ai/host/machine-metrics/">Open Vast.ai machine metrics ↗</a></p><div class="row"><button class="manageBtn" data-manage="${esc(m.id)}">Manage</button></div>`;
 detail.showModal(); detail.scrollTop = 0;
}

/* ---------- Render ---------- */
function render(animate = false) {
 if (!data) return;
 tip.hidden = true;
 const previous = page;
 page = location.hash.slice(1);
 if (!Object.hasOwn(titles, page)) page = 'overview';
 $('h1').textContent = titles[page];
 document.title = titles[page] + ' · Vast Monitor';
 navigation(Boolean(previous && page !== previous));
 $('#mode').innerHTML = `<span class="tag ${data.demo ? '' : err || (data.errors || []).length ? 'bad' : 'good'}">${data.demo ? 'Sample data' : err ? 'Stale' : (data.errors || []).length ? 'Partial' : 'Live'}</span>`;
 $('#connect').innerHTML = icon('key', 15) + (data.demo ? 'Connect Vast.ai' : 'Account #' + esc(data.uid));
 $('#notice').innerHTML = [err, ...(data.errors || [])].filter(Boolean).map(e => '<div>' + esc(e) + '</div>').join('');
 $('#time').textContent = (data.demo ? 'Preview ' : 'Updated ') + new Date(data.timestamp * 1000).toLocaleTimeString([], {hour: 'numeric', minute: '2-digit'});
 document.body.classList.toggle('vitals', page === 'vitals' || page === 'controls');
 // Keep the Controls section in place on background refreshes: replacing it would detach an active slider.
 if (page !== 'controls' || !$('#controls'))
  $('#page').innerHTML = page === 'vitals' ? '<section id="vitals"></section>' : page === 'controls' ? '<section id="controls"></section>' : page === 'overview' ? overview() : page === 'earnings' ? earningsPage() : page === 'machines' ? machinesPage() : page === 'settings' ? settingsPage() : alertsPage();
 if (page === 'machines') bindMachineControls();
 if (page === 'settings') bindSettings();
 if (typeof drawVitals === 'function') drawVitals();
 if (typeof drawControls === 'function') drawControls();
 if (animate || previous !== page) revealPage(previous !== page, Boolean(previous));
 evaluateAlerts();
 $('#export').title = 'Export ' + (page === 'alerts' ? 'alerts' : page === 'earnings' ? 'daily earnings' : 'machines') + ' as CSV';
}

async function request(action = 'view', animate = false) {
 if (busy) return;
 busy = true;
 const isForm = action !== 'view';
 const payload = {span: +period.value};
 if (action === 'connect') { payload.key = $('#secret').value.trim(); $('#secret').value = ''; }
 $('#problem').textContent = '';
 const controls = [period, $('#refresh'), $('#connect'), $('#export'), currency].filter(Boolean);
 controls.forEach(b => b.disabled = true);
 if (!isForm) $('#time').textContent = 'Refreshing…';
 try {
  const res = await fetch('/api/' + action, {method: 'POST', headers: {'Content-Type': 'application/json'}, body: JSON.stringify(payload), signal: AbortSignal.timeout(50000)});
  const result = await res.json();
  if (!res.ok) throw new Error(result.error || 'Connection failed. Reopen the dashboard.');
  data = result; err = result.connectionError || ''; prepare();
  if (isForm) { access.close(); query = ''; listingFilter = 'All'; gpuModel = ''; statusFilter = 'All'; verifyFilter = ''; sortBy = 'Name'; $('#result').textContent = ''; }
 } catch (e) {
  const message = e instanceof TypeError ? 'Local server unreachable. Open Vast Monitor again.' : e.message;
  if (data) period.value = data.end - data.start + 1;
  if (isForm) $('#problem').textContent = message;
  else err = message + (data ? ' Showing the last successful snapshot.' : '');
  if (!data) { $('#page').textContent = message; $('#time').textContent = 'Unavailable'; }
 } finally {
  busy = false;
  controls.forEach(b => b.disabled = false);
  render(animate || isForm);
 }
}

$('#connect').onclick = () => {
 const account = data && !data.demo ? 'Account #' + esc(data.uid) : 'Saved Vast.ai account';
 $('#current').innerHTML = data && (!data.demo || data.saved) ? `<div class="row">${account}<button type="button" id="disconnect">${data.demo ? 'Forget connection' : 'Disconnect'}</button></div>` : '';
 if ($('#disconnect')) $('#disconnect').onclick = () => request('disconnect');
 access.showModal();
};
access.onclose = () => $('#secret').value = '';
access.oncancel = e => { if (busy) e.preventDefault(); };
$('#access form').onsubmit = e => { e.preventDefault(); request('connect'); };
$('#refresh').onclick = () => {
 if (page === 'controls') { if (typeof ctrlLoad === 'function') ctrlLoad(true); return; }
 if (page !== 'vitals') request();
 if ((page === 'vitals' || page === 'overview') && typeof hubRequest === 'function') hubRequest();
};
period.onchange = () => request('view', true);
window.addEventListener('hashchange', () => { window.scrollTo(0, 0); query = ''; listingFilter = 'All'; gpuModel = ''; statusFilter = 'All'; verifyFilter = ''; sortBy = 'Name'; render(); });
window.addEventListener('resize', () => { if (page === 'overview' || page === 'earnings') render(); });

document.addEventListener('click', e => {
 const close = e.target.closest('.close');
 if (close && !busy) close.closest('dialog')?.close();
 if (e.target.closest('#notify')) { askNotify(); return; }
 const go = e.target.closest('[data-goto]');
 if (go) { location.hash = go.dataset.goto; return; }
 const manage = e.target.closest('[data-manage]');
 if (manage) { if (detail.open) detail.close(); if (typeof openManager === 'function') openManager(manage.dataset.manage); return; }
 const inspectBtn = e.target.closest('[data-inspect]');
 if (inspectBtn) { inspect(inspectBtn.dataset.inspect); return; }
});
document.addEventListener('toggle', e => {
 const box = e.target;
 if (box instanceof HTMLDetailsElement && box.open && box.dataset.contracts) loadContracts(box.dataset.contracts, box);
}, true);

/* ---------- Chart tooltip ---------- */
function chartReadout() { return $('#chartReadout'); }
function showTip(e) {
 const bar = e.target.closest?.('.bar');
 if (!bar) { tip.hidden = true; const r = chartReadout(); if (r) r.textContent = currency.value + ' · UTC'; return; }
 const d = days[+bar.dataset.day]; if (!d) return;
 const r = bar.getBoundingClientRect();
 tip.innerHTML = '<b>' + date(d.day, true) + '</b>' + (d.values ? [['GPU rental', money(d.values[0])], ['Storage', money(d.values[1])], ['Bandwidth', money(d.values[2])], ['Total', money(total(d.values))]].map(([l, v]) => '<div><span>' + l + '</span><b>' + v + '</b></div>').join('') : '<br>No data reported');
 tip.hidden = false;
 tip.style.left = Math.max(4, Math.min(innerWidth - tip.offsetWidth - 5, r.left + 20)) + 'px';
 tip.style.top = Math.max(4, r.top - 76) + 'px';
 const readout = chartReadout(); if (readout) readout.textContent = date(d.day, true) + ' · ' + (d.values ? money(total(d.values)) : 'No data');
}
$('#page').addEventListener('pointerover', showTip);
$('#page').addEventListener('pointerleave', () => { tip.hidden = true; const r = chartReadout(); if (r) r.textContent = currency.value + ' · UTC'; });
window.addEventListener('scroll', () => { tip.hidden = true; }, {passive: true});

/* ---------- Notifications ---------- */
let lastVitals = null, notified = {}, notifyPrimed = false;
/* Settings (localStorage): alert trigger levels, repeat cooldown and refresh cadence. */
const settingsDefaults = {enabled: true, gpuTemp: 85, gpuHotspot: 100, gpuMemoryTemp: 100, reliability: 98, cpu: 95, ram: 95, disk: 95, offline: true, reports: true, cooldownHours: 6, refreshMinutes: 1, autoUpdate: true, colorTheme: 'graphite', glassBlur: 16, glassTransparency: 0, showFanRpm: true};
let settings = (() => { try { return {...settingsDefaults, ...JSON.parse(localStorage.getItem('vast.settings') || '{}')}; } catch { return {...settingsDefaults}; } })();
chosenTheme = settings.colorTheme || 'graphite';
function saveSettings() { try { localStorage.setItem('vast.settings', JSON.stringify(settings)); } catch {} }
function themesHtml() {
 if (!themeList.length) return '<h2>Themes</h2><p class="hint">Loading theme previews…</p>';
 const cards = themeList.map(t => {
  const selected = t.id === settings.colorTheme;
  return `<button type="button" class="themeCard${selected ? ' on' : ''}" data-theme-pick="${esc(t.id)}" aria-pressed="${selected}" aria-label="${esc(t.name)}"><img src="/theme-art/${esc(t.id)}.png" alt="" loading="lazy"><span><b>${esc(t.name)}</b></span></button>`;
 }).join('');
 return `<h2>Themes</h2><p class="hint">Nine palettes with clear header art that becomes the dashboard wallpaper. Glass panels, tabs and charts pick up the theme colour.</p><div class="themeGrid">${cards}</div>`;
}
async function loadThemes() {
 try {
  const r = await fetch('/themes.json', {cache: 'no-store'});
  const list = await r.json();
  if (!Array.isArray(list) || !list.length) return;
  themeList = list;
  chosenTheme = settings.colorTheme || themeList[0].id;
  applyThemePalette();
  if (page === 'settings') render();
 } catch {}
}
function settingsPage() {
 const row = (key, title, hint, min, max, unit) => `<label class="setRow"><span><b>${title}</b><small class="hint">${hint}</small></span><span class="setVal"><input type="number" data-set="${key}" min="${min}" max="${max}" step="1" value="${settings[key]}"><em>${unit}</em></span></label>`;
 const blurRow = settings.colorTheme === 'graphite' ? '' : `<div class="setRow"><span><b>Glass transparency</b><small class="hint">One slider for the glass: 0 % is the default frosted glass, 100 % is nearly clear with no blur.</small></span><span class="setVal"><input type="range" id="glassTransRange" min="0" max="100" step="1" value="${Number(settings.glassTransparency ?? 0)}" style="width:170px"><em id="glassTransVal">${Number(settings.glassTransparency ?? 0)} %</em></span></div>`;
 const check = (key, title, hint) => `<div class="setRow"><span><b>${title}</b><small class="hint">${hint}</small></span><button type="button" class="pill setToggle" data-toggle="${key}" aria-pressed="${settings[key]}">${settings[key] ? 'On' : 'Off'}</button></div>`;
 return `<section class="panel settings"><h2>Alerts</h2>
  ${check('enabled', 'Desktop notifications', 'Send a notification when a machine or host crosses a threshold.')}
  <div class="divider"></div>
  ${row('gpuTemp', 'GPU temperature', 'Alert when a GPU reaches this temperature.', 50, 110, '°C')}
  ${row('gpuHotspot', 'GPU hotspot', 'Alert when a reported GPU hotspot reaches this temperature.', 50, 150, '°C')}
  ${row('gpuMemoryTemp', 'GPU memory temperature', 'Alert when a reported GPU memory sensor reaches this temperature.', 50, 150, '°C')}
  ${row('reliability', 'Reliability', 'Alert when machine reliability drops below this value.', 80, 100, '%')}
  ${row('cpu', 'CPU usage', 'Alert when host CPU usage reaches this level.', 50, 100, '%')}
  ${row('ram', 'Memory usage', 'Alert when host memory usage reaches this level.', 50, 100, '%')}
  ${row('disk', 'Root disk usage', 'Alert when host root disk usage reaches this level.', 50, 100, '%')}
  <div class="divider"></div>
  ${check('offline', 'Machine offline', 'Alert when a machine goes offline.')}
  ${check('reports', 'Host reports', 'Alert when Vast.ai reports a problem on a machine.')}
  ${row('cooldownHours', 'Repeat alerts after', 'Do not repeat the same alert more often than this.', 1, 24, 'h')}
  <div class="divider"></div>
  <h2>Refresh</h2>
  ${row('refreshMinutes', 'Dashboard refresh', 'How often account, machines and earnings reload.', 1, 60, 'min')}
  <div class="divider"></div>
  ${themesHtml()}
  ${blurRow}
  <div class="divider"></div>
  <h2>Updates</h2>
  <div class="setRow"><span><b>Vast Monitor <span id="versionNow"></span></b><small class="hint" id="updateStatus">Check whether a newer release is published on GitHub.</small></span><button type="button" class="pill" id="checkUpdates">Check for updates</button></div>
  <div class="setRow" id="updateRow" hidden><span><b id="updateTitle"></b><small class="hint" id="updateDetail"></small></span><button type="button" class="pill primary" id="updateInstall" hidden>Install &amp; restart</button><a class="pill" id="updateLink" target="_blank" rel="noopener">Download</a></div>
  ${check('autoUpdate', 'Check automatically', 'Look for a newer release when the app starts.')}
  <p class="hint">Currency and period are set from the header. Host connections are managed from Vitals.</p>
 </section>`;
}
function versionNewer(latest, current) {
 const a = String(latest || '').split('.').map(Number), b = String(current || '').split('.').map(Number);
 for (let i = 0; i < Math.max(a.length, b.length); i++) { const x = a[i] || 0, y = b[i] || 0; if (x !== y) return x > y; }
 return false;
}
async function checkUpdates(manual) {
 const status = $('#updateStatus'), btn = $('#checkUpdates'), row = $('#updateRow');
 if (!status || !btn) return;
 if (manual) { btn.disabled = true; status.textContent = 'Checking…'; }
 try {
  const response = await fetch('/api/updates', {cache: 'no-store'});
  const info = await response.json();
  if ($('#versionNow')) $('#versionNow').textContent = info.current || '';
  if (info.latest && versionNewer(info.latest, info.current)) {
   $('#updateTitle').textContent = 'Version ' + info.latest + ' is available';
   $('#updateDetail').textContent = 'You are on ' + info.current + '.';
   $('#updateLink').href = info.asset || info.page || '#';
   const install = $('#updateInstall');
   if (install) { install.hidden = !info.installable; install.disabled = false; install.textContent = 'Install & restart'; }
   row.hidden = false;
   status.textContent = 'Update available.';
  } else {
   row.hidden = true;
   status.textContent = info.latest ? "You're on the latest version." : (info.error || 'Could not check for updates.');
  }
 } catch { status.textContent = 'Could not check for updates.'; }
 finally { btn.disabled = false; }
}
function bindSettings() {
 const box = $('#page');
 const updateBtn = box.querySelector('#checkUpdates');
 if (updateBtn) updateBtn.addEventListener('click', () => checkUpdates(true));
 const installBtn = box.querySelector('#updateInstall');
 if (installBtn) installBtn.addEventListener('click', async () => {
  const status = $('#updateStatus');
  installBtn.disabled = true; installBtn.textContent = 'Installing…';
  if (status) status.textContent = 'Downloading update…';
  try {
   const response = await fetch('/api/update/install', {method: 'POST', headers: {'Content-Type': 'application/json'}, body: '{}'});
   const info = await response.json();
   if (info.restarting) {
    if (status) status.textContent = 'Installing ' + info.version + ' — Vast Monitor will restart…';
    installBtn.textContent = 'Restarting…';
   } else {
    if (status) status.textContent = info.error || 'Could not install the update.';
    installBtn.disabled = false; installBtn.textContent = 'Install & restart';
   }
  } catch { if (status) status.textContent = 'Could not install the update.'; installBtn.disabled = false; installBtn.textContent = 'Install & restart'; }
 });
 box.querySelectorAll('[data-theme-pick]').forEach(btn => {
  btn.addEventListener('click', () => {
   const y = window.scrollY;
   settings.colorTheme = btn.dataset.themePick;
   chosenTheme = settings.colorTheme;
   saveSettings(); applyThemePalette(); render();
   requestAnimationFrame(() => { window.scrollTo(0, y); requestAnimationFrame(() => window.scrollTo(0, y)); });
  });
 });
 if (settings.autoUpdate) checkUpdates(false);
 const transRange = box.querySelector('#glassTransRange');
 if (transRange) transRange.addEventListener('input', () => {
  const v = Math.max(0, Math.min(100, Number(transRange.value) || 0));
  settings.glassTransparency = v; saveSettings(); applyThemePalette();
  const val = box.querySelector('#glassTransVal'); if (val) val.textContent = v + ' %';
 });
 box.querySelectorAll('input[data-set]').forEach(input => {
  input.addEventListener('change', () => {
   const key = input.dataset.set, v = Number(input.value), lo = +input.min, hi = +input.max;
   if (!Number.isFinite(v) || v < lo || v > hi) { input.value = settings[key]; return; }
   settings[key] = v; saveSettings(); evaluateAlerts();
  });
 });
 box.querySelectorAll('button[data-toggle]').forEach(btn => {
  btn.addEventListener('click', () => {
   const key = btn.dataset.toggle;
   settings[key] = !settings[key]; saveSettings();
   btn.textContent = settings[key] ? 'On' : 'Off'; btn.setAttribute('aria-pressed', String(settings[key]));
   evaluateAlerts(); notifyState();
  });
 });
}
function notifyState() {
 const b = $('#notify'); if (!b) return;
 if (!('Notification' in window)) { b.hidden = true; return; }
 b.hidden = false;
 const p = Notification.permission;
 b.textContent = p === 'granted' ? 'Alerts on' : p === 'denied' ? 'Alerts off' : 'Enable alerts';
 b.title = 'Desktop notifications for anomalies';
}
async function askNotify() {
 if (!('Notification' in window)) return;
 if (Notification.permission === 'default') { try { await Notification.requestPermission(); } catch {} }
 notifyState();
}
function clearHostAlertState() {
 for (const key of Object.keys(notified))
  if (key.startsWith('host.') || key.startsWith('["host",')) delete notified[key];
}
let fleetNotifyPrimed = false;
const fleetNotified = {};
function evaluateFleetAlerts() {
 if (typeof updateAlertBadge === 'function') updateAlertBadge();
 if (page === 'alerts' && $('#page')) $('#page').innerHTML = alertsPage();
 if (!settings.enabled) return;
 const items = fleetAlerts();
 const active = new Set(items.map(a => a.key));
 const now = Date.now();
 for (const item of items) {
  if (fleetNotified[item.key]) {
   if (now - fleetNotified[item.key] < Math.max(0.01, settings.cooldownHours) * 3600000) continue;
  } else if (!fleetNotifyPrimed) {
   fleetNotified[item.key] = now;
   continue;
  }
  fleetNotified[item.key] = now;
  if ('Notification' in window && Notification.permission === 'granted') {
   try { new Notification('Vast Monitor', {body: item.host + ': ' + item.message, icon: '/icon.svg'}); } catch {}
  }
 }
 fleetNotifyPrimed = true;
 for (const key of Object.keys(fleetNotified)) if (!active.has(key)) delete fleetNotified[key];
}
function evaluateAlerts() {
 if (typeof updateAlertBadge === 'function') updateAlertBadge();
 if (page === 'alerts' && $('#page')) $('#page').innerHTML = alertsPage();
 if (!settings.enabled) return;
 const alerts = [];
 for (const m of rows) {
  const name = m.name || ('Machine #' + m.id);
  if (settings.offline && m.online === false) alerts.push(['machine.' + m.id + '.offline', name + ' is offline']);
  if (settings.gpuTemp > 0 && m.temp != null && m.temp >= settings.gpuTemp) alerts.push(['machine.' + m.id + '.temp', name + ': GPU at ' + Math.round(m.temp) + '°C']);
  if (settings.reliability < 100 && m.reliability != null && m.reliability < settings.reliability) alerts.push(['machine.' + m.id + '.rel', name + ': reliability ' + m.reliability.toFixed(1) + '%']);
  if (settings.reports && m.reports > 0) alerts.push(['machine.' + m.id + '.reports', name + ': ' + m.reports + ' host report' + (m.reports === 1 ? '' : 's')]);
 }
 if (lastVitals) {
  const v = lastVitals, host = v.host || 'Host';
  if (settings.gpuTemp > 0 && v.gpuTemp != null && v.gpuTemp >= settings.gpuTemp) alerts.push(['host.gpu.temp', host + ': GPU at ' + Math.round(v.gpuTemp) + '°C']);
  for (const a of thermalAlerts()) alerts.push([JSON.stringify(['host', 'gpu', a.id, a.sensor]), host + ': GPU ' + a.id + ' ' + a.sensor + ' at ' + Math.round(a.value) + '°C']);
  if (v.cpu != null && v.cpu >= settings.cpu) alerts.push(['host.cpu', host + ': CPU at ' + Math.round(v.cpu) + '%']);
  if (v.ram != null && v.ram >= settings.ram) alerts.push(['host.ram', host + ': RAM at ' + Math.round(v.ram) + '%']);
  if (v.disk != null && v.disk >= settings.disk) alerts.push(['host.disk', host + ': root disk at ' + Math.round(v.disk) + '%']);
 }
 const active = new Set(alerts.map(a => a[0]));
 if (!notifyPrimed) { alerts.forEach(a => { notified[a[0]] = Date.now(); }); notifyPrimed = true; return; }
 const now = Date.now();
 for (const [key, msg] of alerts) {
  if (notified[key] && now - notified[key] < Math.max(0.01, settings.cooldownHours) * 3600000) continue;
  notified[key] = now;
  if ('Notification' in window && Notification.permission === 'granted') {
   try { new Notification('Vast Monitor', {body: msg, icon: '/icon.svg'}); } catch {}
  }
 }
 for (const key of Object.keys(notified)) if (!active.has(key)) delete notified[key];
}
document.addEventListener('click', () => { if ('Notification' in window && Notification.permission === 'default') askNotify(); }, {once: true});
notifyState();

/* ---------- Export ---------- */
$('#export').onclick = () => {
 if (!data) return;
 let table;
 if (page === 'earnings') {
  table = [['Date UTC', 'GPU rental ' + currency.value, 'Storage ' + currency.value, 'Upload ' + currency.value, 'Download ' + currency.value, 'Total ' + currency.value],
   ...days.map(d => { const s = splitFor(d.day), v = d.values; return [new Date(d.day * 86400000).toISOString().slice(0, 10), convert(v?.[0]), convert(v?.[1]), convert(s?.[0]), convert(s?.[1]), convert(v ? total(v) : null)]; })];
 } else if (page === 'alerts') {
  table = [['ID', 'Machine', 'Alert', 'Detail'], ...issues.map(([m, t, s]) => [m.id, m.name, t, s])];
 } else {
  table = [['ID', 'Machine', 'GPU', 'Count', 'Rented', 'Online', 'Status', 'Verification', 'GPU temp C', 'Reliability %', 'Rate ' + currency.value + '/hr', 'Earnings ' + currency.value],
   ...filteredMachines().map(m => { const v = data.report?.machines?.[m.id]; return [m.id, m.name, m.model, m.n, m.used, m.online, state(m), m.verify, m.temp, m.reliability, convert(m.rate), convert(total(v ?? []))]; })];
 }
 const quote = v => {
  let s = typeof v === 'number' ? String(+v.toFixed(6)) : String(v ?? '');
  if (typeof v === 'string' && /^\s*[=+@-]/.test(s)) s = "'" + s;
  return '"' + s.replaceAll('"', '""') + '"';
 };
 const blob = new Blob(['\uFEFF', table.map(r => r.map(quote).join(',')).join('\r\n')], {type: 'text/csv;charset=utf-8'});
 const a = document.createElement('a'); a.href = URL.createObjectURL(blob);
 a.download = 'vast-' + (data.demo ? 'sample-' : '') + page + '-' + currency.value + '-' + period.value + 'd-' + new Date(data.end * 86400000).toISOString().slice(0, 10) + '.csv';
 a.click(); setTimeout(() => URL.revokeObjectURL(a.href), 5000);
};

request().then(updateRate);
setInterval(updateRate, 21600000);
let refreshTimer = null;
function applyRefreshTimer() {
 clearInterval(refreshTimer);
 refreshTimer = setInterval(() => { if (data && !document.hidden && !document.querySelector('dialog[open]') && !$('#search:focus')) request(); }, Math.max(1, settings.refreshMinutes) * 60000);
}
applyRefreshTimer();
loadThemes();
