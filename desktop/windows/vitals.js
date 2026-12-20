'use strict';
const login = $('#hubLogin'), loginForm = $('#beszelForm'), hubSubmit = $('#hubSubmit');
let hub = null, hubBusy = false, hubSwitching = false, hubError = '', hosts = [], selectedHost = null, savedHost = false;
let stream = null, latestTick = null, ticks = [], chartRange = 60, retryAt = 0, streamStarted = 0;
let gpuFilter = '', containerFilter = '', preview = false, identifiedHost = null;
const fmt = (v, unit = '', digits = 1) => Number.isFinite(v) ? v.toFixed(digits) + unit : '—';
const percent = v => fmt(v, '%');
const watts = v => fmt(v, ' W', 0);
const degrees = v => fmt(v, ' °C');
const vitalsCapacity = v => fmt(v, ' GiB');
const bandwidth = v => !Number.isFinite(v) ? '—' : v >= 1 ? fmt(v, ' MB/s', 2) : fmt(v * 1000, ' KB/s', 1);
const timeText = t => t ? new Date(t * 1000).toLocaleTimeString([], {hour: '2-digit', minute: '2-digit', second: '2-digit'}) : 'No readings yet';
const clock = () => Date.now() / 1000;
const palette = ['#b198f0', '#669bea', '#5db994', '#ec986a', '#cc78a9', '#59bdc7', '#d6ae53', '#7791f3'];
const hostLabel = source => source === 'agent' ? 'Direct agent' : 'Beszel';
const liveFresh = () => latestTick && clock() - latestTick.updated < 15;
const gpuOrder = (a, b) => String(a.id).localeCompare(String(b.id), undefined, {numeric: true});
const gpuName = g => {
 const suffix = ' ' + g.id;
 const name = g.name.endsWith(suffix) ? g.name.slice(0, -suffix.length) : g.name;
 return name === 'GPU' ? 'GPU ' + g.id : 'GPU ' + g.id + ' · ' + name;
};
/* GPU power limits and fan control (same cards as macOS / Windows native). */
let ctrlPower = null, ctrlFans = null, ctrlError = '', ctrlFetched = 0, ctrlBusyKey = '', ctrlLoading = false, ctrlDragging = false;
let ctrlRevision = 0, ctrlRefreshError = '';
const ctrlPowerDraft = {}, ctrlFanDraft = {};
/* Fan types: the name of each motherboard fan is a picker (Automatic = detect from labels). */
const CTRL_ROLES = [
 ['cpu', 'CPU fan'], ['cpu_opt', 'CPU optional fan'], ['chassis', 'Chassis fan'],
 ['chassis1', 'Chassis fan 1'], ['chassis2', 'Chassis fan 2'], ['chassis3', 'Chassis fan 3'], ['chassis4', 'Chassis fan 4'],
 ['aio', 'AIO pump'], ['water', 'Water pump'], ['gpu', 'GPU fan'], ['chipset', 'Chipset fan'],
 ['m2', 'M.2 fan'], ['vrm', 'VRM fan'], ['psu', 'PSU fan'],
];
const ctrlRoleLabel = code => (CTRL_ROLES.find(([c]) => c === code) || ['', ''])[1];
const ctrlSampleAuto = id => ({'hwmon6/pwm1': ['cpu', 'CPU fan'], 'hwmon6/pwm2': ['chassis1', 'Chassis fan 1'],
 'hwmon6/pwm3': ['chassis2', 'Chassis fan 2'], 'hwmon3/fan1': ['chipset', 'Chipset fan']}[id] || [null, '']);
function ctrlRoleTaken(code, id) {
 return !!code && !!ctrlFans?.fans?.some(fan => fan.kind !== 'gpu' && fan.id !== id && fan.role === code);
}
function ctrlRolePicker(fan, busy) {
 const saved = fan.role_saved || '';
 const autoLabel = ctrlRoleLabel(fan.role_auto || '');
 const option = (value, label, selected, taken = false) => `<option value="${esc(value)}"${selected ? ' selected' : ''}${taken ? ' disabled' : ''}>${esc(taken ? label + ' (in use)' : label)}</option>`;
 return `<span class="ctrl-role-wrap"><b aria-hidden="true">${esc(fan.title)}</b><select class="ctrl-role" data-fan-role="${esc(fan.id)}" aria-label="Identify ${esc(fan.title)}"${busy ? ' disabled' : ''}>` +
  option('', autoLabel ? `Automatic (${autoLabel})` : 'Automatic', saved === '', ctrlRoleTaken(fan.role_auto, fan.id)) +
  CTRL_ROLES.map(([code, label]) => option(code, label, saved === code, ctrlRoleTaken(code, fan.id))).join('') + '</select></span>';
}

function stopFeed() {
 stream?.close();
 stream = null;
}
function clearReadings() {
 stopFeed();
 latestTick = null;
 ticks = [];
 retryAt = 0;
 gpuFilter = containerFilter = '';
 ctrlReset();
}
function watchFeed() {
 if (!hub || preview || document.hidden || !['overview', 'vitals'].includes(page)) {
  stopFeed();
  return;
 }
 if (stream || Date.now() < retryAt) return;
 const client = new EventSource('/api/hub/live');
 stream = client;
 streamStarted = Date.now();
 client.onmessage = event => {
  if (stream !== client) return;
  const sample = JSON.parse(event.data);
  if (!sample.point || !Number.isFinite(sample.updated) || sample.updated <= (latestTick?.updated ?? 0)) return;
  const prior = latestTick?.updated;
  latestTick = sample;
  ticks = [...ticks, sample.point].filter(x => x.time >= sample.updated - 60).slice(-120);
  drawVitals(prior ? sample.updated - prior : 0);
 };
 client.onerror = () => {
  if (stream !== client) return;
  stopFeed();
  retryAt = Date.now() + 15000;
  drawVitals();
 };
}
document.addEventListener('visibilitychange', () => {
 if (document.hidden) stopFeed();
 else {
  if (!hubBusy) hubRequest();
  watchFeed();
 }
});
window.addEventListener('pagehide', stopFeed);
setInterval(() => {
 if (document.hidden) return;
 if (page === 'controls') { if (hub && !hubSwitching) ctrlLoad(); return; }
 if (!['overview', 'vitals'].includes(page)) return;
 if (stream && Date.now() - Math.max(streamStarted, (latestTick?.updated ?? 0) * 1000) > 17000) {
  stopFeed();
  retryAt = Date.now() + 15000;
  drawVitals();
 }
 watchFeed();
}, 1000);

function example() {
 const now = Math.floor(clock());
 const points = Array.from({length: 61}, (_, i) => {
  const gpus = [0, 1, 2].map(id => ({
   id: String(id), name: 'RTX 3090', u: 64 + Math.sin(i / (3 + id)) * 20 - 11 * id,
   mu: 12000 + (id * 1800) + (Math.sin(i / 7) * 3000), mt: 24576,
   p: 220 + Math.sin(i / (3 + id)) * 64 - 17 * id, temp: 66 + Math.sin(i / (4 + id)) * 8 - id,
  }));
  return {time: now - (60 - i) * 60, cpu: 40 + Math.sin(i / 5) * 22, mp: 54, m: 64, mu: 34.56,
   d: 500, du: 175, dp: 35, nr: 2.6 + Math.sin(i / 3) * 2, ns: 0.4, read: 0.8, write: 0.3,
   load: [1.8, 1.2, 1.4], s: 8, su: 0.4, gpus, temps: {'CPU package': 55, 'System': 44},
   fans: {'CPU fan': 1100, 'Case fan': 880}, containers: [{name: 'inference', cpu: 42, memory: 2400}]};
 });
 const last = points.at(-1);
 return {...last, stats: last, updated: now, name: 'Sample host', history: points, status: 'up', warning: ''};
}

function series(name, format, value, color = palette[0], dash = '') {
 return {name, format, value, color, dash};
}
function chart(title, points, lines, span, end, {minimum = 1, include = 0, marker = null} = {}) {
 const curves = lines.map(line => ({...line, readings: points.map(p => [p.time, line.value(p)])}))
  .filter(line => line.readings.some(([, value]) => Number.isFinite(value)));
 if (!curves.length) return '';
 const values = curves.flatMap(line => line.readings.map(([, value]) => value).filter(Number.isFinite));
 const peak = Math.max(minimum, include, ...values);
 const step = 10 ** Math.floor(Math.log10(peak)) / 2;
 const top = Math.ceil(peak / step) * step;
 const bottom = Math.min(0, Math.floor(Math.min(...values) / 10) * 10);
 const traces = curves.map(line => {
  let last = null, path = '', dots = '';
  for (const [time, value] of line.readings) {
   if (!Number.isFinite(value)) { last = null; continue; }
   const x = ((span - (end - time)) / span * 100).toFixed(2);
   const y = (100 * (top - value) / (top - bottom)).toFixed(2);
   const segmentStart = last === null || time - last > (span === 60 ? 12 : 150);
   path += (segmentStart ? 'M' : 'L') + x + ' ' + y;
   if (segmentStart) dots += 'M' + x + ' ' + y + 'l0.001 0';
   last = time;
  }
  return `<path d="${path}" stroke="${line.color}" stroke-dasharray="${line.dash}"/><path d="${dots}" stroke="${line.color}"/>`;
 }).join('');
 const axis = [0, 1, 2, 3, 4].map(i => {
  const y = i * 25;
  const value = top - (top - bottom) * i / 4;
  return `<div class="vital-axis-label" style="top:${y}%">${curves[0].format(value)}</div>`;
 }).join('');
 const labels = [4, 3, 2, 1, 0].map(i => {
  const t = new Date((end - span * i / 4) * 1000);
  return `<small>${t.toLocaleTimeString([], {hour: '2-digit', minute: '2-digit', ...(span === 60 ? {second: '2-digit'} : {})})}</small>`;
 }).join('');
 const legend = lines.map(line => {
  const value = points.length ? line.value(points.at(-1)) : null;
  return `<span title="${esc(line.name)}"><i style="background:${line.color}"></i><span>${esc(line.name)}</span><b>${line.format(value)}</b></span>`;
 }).join('');
 const limit = marker === null ? '' : `<path class="vital-chart-limit" d="M0 ${100 * (top - marker) / (top - bottom)}H100"/>`;
 return `<article class="vital-chart"><h3>${esc(title)}</h3><div class="vital-plot">
  ${axis}<div class="vital-plot-body"><svg viewBox="0 0 100 100" preserveAspectRatio="none" role="img" aria-label="${esc(title)}">
  ${limit}<g class="vital-traces">${traces}</g></svg><div class="vital-x-labels">${labels}</div></div></div>
  <div class="vital-legend">${legend}</div></article>`;
}

function gpuTable(reading) {
 const devices = (reading.gpus || []).toSorted(gpuOrder);
 if (!devices.length) return empty('No GPU metrics reported.');
 const powers = devices.map(g => g.p).filter(Number.isFinite);
 const label = powers.length === devices.length ? 'Combined draw' : `Reported draw (${powers.length}/${devices.length})`;
 const total = powers.length ? `<span>${label} <strong>${watts(powers.reduce((a, b) => a + b, 0))}</strong></span>` : '';
 return `<div class="tablebox vital-devices"><div class="row"><h3>Latest GPU readings <small>${timeText(reading.updated)}</small></h3>${total}</div>
  <div class="scroll"><table><thead><tr><th scope="col">Device</th><th scope="col">Utilization</th><th scope="col">VRAM</th><th scope="col">Temperature</th><th scope="col">Power</th></tr></thead>
  <tbody>${devices.map(g => `<tr><th scope="row">${esc(gpuName(g))}</th><td>${percent(g.u)}</td>
   <td>${g.mt && Number.isFinite(g.mu) ? fmt(g.mu / 1024) + ' / ' + vitalsCapacity(g.mt / 1024) : '—'}</td>
   <td>${degrees(g.temp)}</td><td>${watts(g.p)}</td></tr>`).join('')}</tbody></table></div></div>`;
}

function sensorTable(source, format) {
 return Object.entries(source || {}).map(([name, value]) =>
  `<div class="fact"><span>${esc(name)}</span><b>${format(value)}</b></div>`).join('');
}

function ctrlReset() {
 ++ctrlRevision;
 ctrlLoading = ctrlDragging = false;
 ctrlBusyKey = '';
 ctrlPower = null; ctrlFans = null; ctrlError = ''; ctrlRefreshError = ''; ctrlFetched = 0;
 for (const key of Object.keys(ctrlPowerDraft)) delete ctrlPowerDraft[key];
 for (const key of Object.keys(ctrlFanDraft)) delete ctrlFanDraft[key];
}
function ctrlSamplePower() {
 return {version: 1, control: true, reason: '', gpus: [
  {index: 0, name: 'RTX 4090', limit: 310, default: 450, min: 150, max: 450, draw: 310},
  {index: 1, name: 'RTX 4090', limit: 285, default: 450, min: 150, max: 450, draw: 295},
 ]};
}
function ctrlSampleFans() {
 return {version: 1, control: true, exclusive_fan_roles: true, reason: '', fans: [
  {id: 'gpu0/fan0', kind: 'gpu', title: 'GPU 0 · Fan 1', detail: 'RTX 4090', percent: 58, min: 30, max: 100, rpm: 1450, mode: 'auto'},
  {id: 'gpu0/fan1', kind: 'gpu', title: 'GPU 0 · Fan 2', detail: 'RTX 4090', percent: 58, min: 30, max: 100, rpm: 1430, mode: 'auto'},
  {id: 'gpu1/fan0', kind: 'gpu', title: 'GPU 1 · Fan 1', detail: 'RTX 4090', percent: 54, min: 30, max: 100, rpm: 1180, mode: 'auto'},
  {id: 'hwmon6/pwm1', kind: 'pwm', title: 'CPU fan', detail: 'Nuvoton NCT6798 · PWM 1', percent: 55, min: 0, max: 100, rpm: 1120, mode: 'auto', role: 'cpu', role_auto: 'cpu', role_saved: null},
  {id: 'hwmon6/pwm2', kind: 'pwm', title: 'Chassis fan 1', detail: 'Nuvoton NCT6798 · PWM 2', percent: 50, min: 0, max: 100, rpm: 980, mode: 'auto', role: 'chassis1', role_auto: 'chassis1', role_saved: null},
  {id: 'hwmon6/pwm3', kind: 'pwm', title: 'Chassis fan 2', detail: 'Nuvoton NCT6798 · PWM 3', percent: 55, min: 0, max: 100, rpm: 1040, mode: 'auto', role: 'chassis2', role_auto: 'chassis2', role_saved: null},
  {id: 'hwmon3/fan1', kind: 'rpm', title: 'Chipset fan', detail: 'ASUS EC · Fan 1', percent: null, min: null, max: null, rpm: 2210, mode: 'read', role: 'chipset', role_auto: 'chipset', role_saved: null},
 ]};
}
async function ctrlLoad(force = false) {
 if (preview) {
  if (!ctrlPower) ctrlPower = ctrlSamplePower();
  if (!ctrlFans) ctrlFans = ctrlSampleFans();
  return;
 }
 if (!hub || hub.source !== 'agent') { ctrlPower = null; ctrlFans = null; ctrlError = ''; return; }
 if (hubSwitching || ctrlBusyKey || ctrlLoading || ctrlDragging || (!force && Date.now() - ctrlFetched < 15000)) return;
 const revision = ++ctrlRevision;
 ctrlLoading = true; ctrlFetched = Date.now();
 try {
  const expected_host = ctrlExpectedHost();
  const [power, fans] = await Promise.all([postHub('power', {expected_host}), postHub('fans', {expected_host})]);
  if (revision !== ctrlRevision || ctrlDragging) return;
  ctrlRefreshError = '';
  ctrlPower = power; ctrlFans = fans;
 } catch (error) {
  if (revision === ctrlRevision) ctrlRefreshError = error instanceof TypeError ? 'Local server unreachable.' : error.message;
 } finally {
  if (revision === ctrlRevision) {
   ctrlLoading = false;
   ctrlRefreshViews();
  }
 }
}
function ctrlExpectedHost() {
 return {source: hub.source, ip: hub.ip, port: hub.port};
}
function ctrlRefreshViews() {
 if ($('#vitals') || $('#miniVitals')) drawVitals();
 if ($('#controls')) drawControls();
}
function ctrlFanGpu(fan) {
 const match = /^gpu(\d+)\//.exec(String(fan.id));
 return match ? Number(match[1]) : null;
}
function ctrlGpuFans(index) {
 return (ctrlFans?.fans || []).filter(f => f.kind === 'gpu' && ctrlFanGpu(f) === index);
}
function ctrlGpuMean(fans) {
 const percents = fans.map(f => f.percent).filter(Number.isFinite);
 const lower = Math.min(Math.max(...fans.map(f => f.min ?? 0)), Math.min(...fans.map(f => f.max ?? 100)));
 return percents.length ? percents.reduce((a, b) => a + b, 0) / percents.length : lower;
}
function ctrlApplySample(action, body) {
 if (action === 'power' && ctrlPower) {
  const gpu = ctrlPower.gpus.find(g => g.index === body.index);
  if (gpu) gpu.limit = body.default ? gpu.default : body.watts;
 } else if (action === 'fans' && ctrlFans) {
  if (body.role != null) {
   const fan = ctrlFans.fans.find(f => f.id === body.id);
   if (fan) {
    const [autoRole, autoTitle] = ctrlSampleAuto(fan.id);
    fan.role_saved = body.role || null;
    fan.role = body.role || autoRole;
    fan.title = body.role ? ctrlRoleLabel(body.role) : (autoTitle || 'Fan');
   }
   return;
  }
  ctrlFans.fans.forEach(fan => {
   if (body.gpu != null ? fan.kind === 'gpu' && ctrlFanGpu(fan) === body.gpu : fan.id === body.id) {
    fan.mode = body.mode;
    if (body.mode === 'manual') fan.percent = body.percent;
   }
  });
 }
}
function ctrlDraftKey(body) {
 return body.gpu != null ? 'gpu' + body.gpu : body.id;
}
function ctrlSendKey(action, body) {
 if (action === 'power') return 'p' + body.index;
 if (body.gpu != null) return 'gpu' + body.gpu;
 return body.role != null ? 'role:' + body.id : String(body.id);
}
async function ctrlSend(action, body) {
 if (hubSwitching || ctrlBusyKey) { ctrlRefreshViews(); return; }
 if (action === 'fans' && body.role != null) {
  if (ctrlFans?.exclusive_fan_roles !== true) return;
  const desired = body.role || ctrlFans?.fans?.find(fan => fan.id === body.id)?.role_auto;
  if (ctrlRoleTaken(desired, body.id)) {
   ctrlError = `${ctrlRoleLabel(desired)} is already assigned to another controller.`;
   ctrlRefreshViews();
   return;
  }
 }
 if (preview) {
  ctrlError = '';
  ctrlApplySample(action, body);
  if (action === 'power') delete ctrlPowerDraft[body.index]; else delete ctrlFanDraft[ctrlDraftKey(body)];
  ctrlRefreshViews();
  return;
 }
 if (!hub || hub.source !== 'agent') return;
 const revision = ++ctrlRevision;
 ctrlLoading = false;
 ctrlBusyKey = ctrlSendKey(action, body);
 ctrlError = '';
 ctrlRefreshViews();
 try {
  const result = await postHub(action, {...body, expected_host: ctrlExpectedHost()});
  if (revision !== ctrlRevision) return;
  if (action === 'power') { ctrlPower = result; delete ctrlPowerDraft[body.index]; }
  else ctrlFans = result;
 } catch (error) {
  if (revision === ctrlRevision) ctrlError = error instanceof TypeError ? 'Local server unreachable.' : error.message;
 } finally {
  if (revision === ctrlRevision) {
   if (action === 'fans' && body.role == null) delete ctrlFanDraft[ctrlDraftKey(body)];
   ctrlBusyKey = '';
   ctrlRefreshViews();
  }
 }
}
function ctrlPowerCard() {
 const beszel = !preview && hub && hub.source !== 'agent';
 let body;
 if (beszel) body = '<p class="hint ctrl-note">Power and fan controls need a Direct agent host.</p>';
 else if (!ctrlPower) body = `<p class="hint ctrl-note">${esc(ctrlError || 'Reading GPU power limits…')}</p>`;
 else if (!ctrlPower.gpus?.length) body = '<p class="hint ctrl-note">No GPU power limits reported.</p>' +
  (ctrlPower.control ? '' : `<p class="hint ctrl-note">${esc(ctrlPower.reason || '')}</p>`);
 else {
  const control = ctrlPower.control;
  const rows = [...ctrlPower.gpus].sort((a, b) => a.index - b.index).map(g => {
   const low = Math.min(g.min, g.max), high = Math.max(g.min, g.max);
   const value = ctrlPowerDraft[g.index] ?? g.limit;
   const changed = Math.abs(value - g.limit) >= 0.5;
   const atDefault = Math.abs(g.limit - g.default) < 0.5;
   const busy = ctrlBusyKey === 'p' + g.index;
   const info = `<div class="ctrl-info"><b>${esc('GPU ' + g.index + ' · ' + g.name)}</b><small>Limit ${Math.round(g.limit)} W · Default ${Math.round(g.default)} W · Range ${Math.round(low)}–${Math.round(high)} W</small></div>`;
   const ctl = control
    ? `<div class="ctrl-ctl"><input type="range" class="ctrl-range" data-power-range="${g.index}" min="${low}" max="${high}" value="${value}" aria-label="GPU ${g.index} power limit"${busy ? ' disabled' : ''}><b class="ctrl-val">${Math.round(value)} W</b><button type="button" class="ctrl-btn primary" data-power-apply="${g.index}"${changed && !busy ? '' : ' disabled'}>Apply</button><button type="button" class="ctrl-btn" data-power-reset="${g.index}"${!atDefault && !busy ? '' : ' disabled'}>Reset</button></div>`
    : `<div class="ctrl-ctl"><b class="ctrl-val">${Math.round(g.limit)} W</b></div>`;
   return `<div class="ctrl-row" data-power-row="${g.index}">${info}${ctl}</div>`;
  }).join('');
  body = rows + (control ? '' : `<p class="hint ctrl-note">${esc(ctrlPower.reason || '')}</p>`) +
   (ctrlError ? `<p class="hint ctrl-note ctrl-error">${esc(ctrlError)}</p>` : '');
 }
 return `<div class="ctrl-card"><div class="ctrl-head"><h3>GPU power limits</h3></div>${body}</div>`;
}
function ctrlFanRpmHtml(rpm) {
 return `<span class="ctrl-rpm">${Number.isFinite(rpm) ? Math.round(rpm) + ' RPM' : '—'}</span>`;
}
function ctrlFanRow(fan, control) {
 const showRpm = settings.showFanRpm !== false;
 const busy = ctrlBusyKey === fan.id || ctrlBusyKey === 'role:' + fan.id;
 const name = ctrlFans?.exclusive_fan_roles === true ? ctrlRolePicker(fan, busy) : `<b>${esc(fan.title)}</b>`;
 const info = `<div class="ctrl-info">${name}${fan.detail ? `<small>${esc(fan.detail)}</small>` : ''}</div>`;
 const rpm = showRpm ? ctrlFanRpmHtml(fan.rpm) : '';
 let ctl;
 if (fan.kind === 'rpm') {
  ctl = `<div class="ctrl-ctl"><span class="hint">Read only</span>${ctrlFanRpmHtml(fan.rpm)}</div>`;
 } else if (!control) {
  ctl = `<div class="ctrl-ctl">${Number.isFinite(fan.percent) ? `<b class="ctrl-val">${Math.round(fan.percent)} %</b>` : ''}${rpm}</div>`;
 } else {
  const value = Math.round(ctrlFanDraft[fan.id] ?? fan.percent ?? fan.min ?? 0);
  const manual = fan.mode === 'manual';
  ctl = `<div class="ctrl-ctl"><span class="ctrl-seg" role="group" aria-label="${esc(fan.title)} mode">` +
   `<button type="button" data-fan-mode="auto" data-fan-id="${esc(fan.id)}" aria-pressed="${!manual}"${busy ? ' disabled' : ''}>Auto</button>` +
   `<button type="button" data-fan-mode="manual" data-fan-id="${esc(fan.id)}" aria-pressed="${manual}"${busy ? ' disabled' : ''}>Manual</button></span>` +
   `<input type="range" class="ctrl-range" data-fan-range="${esc(fan.id)}" min="${fan.min ?? 0}" max="${fan.max ?? 100}" value="${value}" aria-label="${esc(fan.title)} speed"${manual && !busy ? '' : ' disabled'}>` +
   `<b class="ctrl-val">${value} %</b>${rpm}</div>`;
 }
 return `<div class="ctrl-row">${info}${ctl}</div>`;
}
function ctrlGpuGroupRow(index, fans, control) {
 const mean = ctrlGpuMean(fans);
 const model = fans.map(f => f.detail).find(d => d) || '';
 const rpms = fans.map(f => f.rpm).filter(Number.isFinite);
 const rpmHtml = settings.showFanRpm !== false ? ctrlFanRpmHtml(rpms.length ? rpms.reduce((a, b) => a + b, 0) / rpms.length : null) : '';
 const info = `<div class="ctrl-info"><b>${esc(model ? `GPU ${index} · ${model}` : `GPU ${index}`)}</b></div>`;
 if (!control) return `<div class="ctrl-row">${info}<div class="ctrl-ctl"><b class="ctrl-val">${Math.round(mean)} %</b>${rpmHtml}</div></div>`;
 const manual = fans.some(f => f.mode === 'manual');
 const lower = Math.min(Math.max(...fans.map(f => f.min ?? 0)), Math.min(...fans.map(f => f.max ?? 100)));
 const upper = Math.max(Math.max(...fans.map(f => f.min ?? 0)), Math.min(...fans.map(f => f.max ?? 100)));
 const value = Math.round(Math.min(upper, Math.max(lower, ctrlFanDraft['gpu' + index] ?? mean)));
 const busy = ctrlBusyKey === 'gpu' + index;
 const ctl = `<div class="ctrl-ctl"><span class="ctrl-seg" role="group" aria-label="GPU ${index} fan mode">` +
  `<button type="button" data-gpu-fan-mode="auto" data-gpu-index="${index}" aria-pressed="${!manual}"${busy ? ' disabled' : ''}>Auto</button>` +
  `<button type="button" data-gpu-fan-mode="manual" data-gpu-index="${index}" aria-pressed="${manual}"${busy ? ' disabled' : ''}>Manual</button></span>` +
  `<input type="range" class="ctrl-range" data-gpu-fan-range="${index}" min="${lower}" max="${upper}" value="${value}" aria-label="GPU ${index} fan speed"${manual && !busy ? '' : ' disabled'}>` +
  `<b class="ctrl-val">${value} %</b>${rpmHtml}</div>`;
 return `<div class="ctrl-row" data-gpu-fans="${index}">${info}${ctl}</div>`;
}
function ctrlFanCard() {
 const beszel = !preview && hub && hub.source !== 'agent';
 const showRpm = settings.showFanRpm !== false;
 const toggle = `<span class="ctrl-head-opt"><span class="hint">Show RPM</span><button type="button" class="ctrl-btn${showRpm ? ' primary' : ''}" data-fan-rpm-toggle aria-pressed="${showRpm}" aria-label="Show RPM">${showRpm ? 'On' : 'Off'}</button></span>`;
 let body;
 if (beszel) body = '<p class="hint ctrl-note">Power and fan controls need a Direct agent host.</p>';
 else if (!ctrlFans) body = `<p class="hint ctrl-note">${esc(ctrlError || 'Reading host fans…')}</p>`;
 else if (!ctrlFans.fans?.length) body = '<p class="hint ctrl-note">No fan sensors reported.</p>';
 else {
  const control = ctrlFans.control;
  const gpuFans = ctrlFans.fans.filter(f => f.kind === 'gpu');
  const otherFans = ctrlFans.fans.filter(f => f.kind !== 'gpu');
  const parts = [];
  if (gpuFans.length) {
   const groups = new Map();
   gpuFans.forEach(fan => {
    const key = ctrlFanGpu(fan) ?? 0;
    if (!groups.has(key)) groups.set(key, []);
    groups.get(key).push(fan);
   });
   [...groups.keys()].sort((a, b) => a - b).forEach(key => parts.push(ctrlGpuGroupRow(key, groups.get(key), control)));
  }
  otherFans.forEach(fan => parts.push(ctrlFanRow(fan, control)));
  if (otherFans.length && ctrlFans.exclusive_fan_roles !== true) parts.push('<p class="hint ctrl-note">Update the Vast Monitor agent to change fan types.</p>');
  if (otherFans.length && ctrlFans.exclusive_fan_roles === true) parts.push('<p class="hint ctrl-note">Choose a fan name to set its type. Each fan type can be used once per host.</p>');
  body = parts.join('') + (control ? '' : `<p class="hint ctrl-note">${esc(ctrlFans.reason || '')}</p>`) +
   (ctrlError ? `<p class="hint ctrl-note ctrl-error">${esc(ctrlError)}</p>` : '');
 }
 return `<div class="ctrl-card"><div class="ctrl-head"><h3>Fans</h3>${toggle}</div>${body}</div>`;
}
function ctrlSyncRanges(box) {
 box.querySelectorAll('input[data-power-range]').forEach(el => {
  const gpu = ctrlPower?.gpus?.find(g => String(g.index) === el.dataset.powerRange);
  if (gpu) el.value = String(ctrlPowerDraft[gpu.index] ?? gpu.limit);
 });
 box.querySelectorAll('input[data-fan-range]').forEach(el => {
  const fan = ctrlFans?.fans?.find(f => f.id === el.dataset.fanRange);
  if (fan) el.value = String(Math.round(ctrlFanDraft[fan.id] ?? fan.percent ?? fan.min ?? 0));
 });
 box.querySelectorAll('input[data-gpu-fan-range]').forEach(group => {
  const index = Number(group.dataset.gpuFanRange);
  const fans = ctrlGpuFans(index);
  if (!fans.length) return;
  const mean = ctrlGpuMean(fans);
  group.value = String(Math.round(Math.min(Number(group.max), Math.max(Number(group.min), ctrlFanDraft['gpu' + index] ?? mean))));
 });
 box.querySelectorAll('select[data-fan-role]').forEach(el => {
  const fan = ctrlFans?.fans?.find(f => f.id === el.dataset.fanRole);
  if (fan) el.value = fan.role_saved || '';
 });
}
function drawControls() {
 const box = $('#controls');
 if (!box) return;
 if (ctrlDragging) return;
 if (preview) {
  if (!ctrlPower) ctrlPower = ctrlSamplePower();
  if (!ctrlFans) ctrlFans = ctrlSampleFans();
 } else if (hub) ctrlLoad();
 const selected = hosts.find(host => host.id === selectedHost);
 const reading = preview ? example() : hub && latestTick ? {...hub, ...latestTick, warning: hub.warning} : hub;
 const status = preview ? 'Sample data' : liveFresh() ? 'Live' :
  reading?.updated && clock() - reading.updated <= 180 && reading.status === 'up' ? 'History' :
  reading ? 'Stale' : savedHost ? 'Reconnecting' : 'Disconnected';
 const label = `<span class="tag ${status === 'Live' ? 'good' : status === 'Stale' ? 'bad' : ''}">${status}</span>`;
 const host = reading?.name ?? selected?.name ?? 'Host controls';
 const warning = hubError || (status === 'Stale' ? 'Showing the last reported readings.' : reading?.warning);
 const switcher = hosts.length > 1 ? `<select id="switchHost" aria-label="Switch host">${hosts.map(h => `<option value="${esc(h.id)}">${esc(h.name + ' · ' + h.ip + ':' + h.port)}</option>`).join('')}</select>` : '';
 const action = `<button data-hub="connect">${savedHost || hub ? 'Add or update host' : 'Connect host'}</button>`;
 const forget = hub || savedHost ? '<button data-hub="disconnect">Forget this host</button>' : '';
 const subtitle = preview ? `<small>Sample data · ${esc(host)}</small>` : hub ? `<small>${esc(hostLabel(hub.source) + ' · ' + hub.ip + ':' + hub.port + (reading?.updated ? ' · ' + timeText(reading.updated) : ''))}</small>` : '';
 const connected = preview || !!hub;
 const refreshWarning = `<p class="warning" role="status"${ctrlRefreshError ? '' : ' hidden'}>${ctrlRefreshError ? esc('Could not refresh controls. ' + ctrlRefreshError) : ''}</p>`;
 const body = !connected
  ? `<div class="ctrl-card"><div class="ctrl-head"><h3>Host controls</h3>${label}</div><p class="hint ctrl-note">Connect a host on the Vitals page to control GPU power limits and fan speeds.</p><p class="hint ctrl-note">Controls work with a Direct agent host that has the control helper enabled.</p></div>`
  : `<p class="warning"${warning ? '' : ' hidden'}>${esc(warning || '')}</p>` + refreshWarning + ctrlPowerCard() + ctrlFanCard();
 updateReadings(box, `<div class="row hubbar"><div><strong>${esc(host)}</strong>${subtitle}</div><div class="actions">${label}${switcher}${action}${forget}</div></div>` + body);
 ctrlSyncRanges(box);
 for (const [selector, value] of [['#switchHost', selectedHost]]) {
  const control = $(selector);
  if (control) { control.value = [...control.options].some(option => option.value === value) ? value : ''; control.disabled = hubBusy; }
 }
 box.querySelectorAll('button[data-hub]').forEach(button => button.disabled = hubBusy);
 if (hubSwitching || ctrlBusyKey) box.querySelectorAll('.ctrl-card button:not([data-fan-rpm-toggle]), .ctrl-card input, .ctrl-role').forEach(el => el.disabled = true);
}

function vitalBody(reading) {
 const live = !preview && chartRange === 60 && ticks.length > 0;
 const points = live ? ticks : reading.history || [];
 const end = points.at(-1)?.time ?? reading.updated ?? clock();
 const span = live ? 60 : 3600;
 const plot = (title, lines, options) => chart(title, points, lines, span, end, options);
 const line = (name, key, format, color) => series(name, format, p => p[key], color);
 const devices = new Map(points.flatMap(p => p.gpus || []).concat(reading.gpus || []).map(g => [g.id, g]));
 const ordered = [...devices.values()].sort(gpuOrder);
 const gpuLines = (format, value) => ordered.map((g, i) => series(gpuName(g), format, p => {
  const card = p.gpus?.find(item => item.id === g.id);
  return card && value(card);
 }, palette[i % palette.length], ['', '5 3', '2 3'][Math.floor(i / palette.length) % 3])).filter((_, i) =>
  !gpuFilter || !devices.has(gpuFilter) || ordered[i].id === gpuFilter);
 const gpuSelect = ordered.length > 1 ? `<select id="gpuFilter" aria-label="Graphics charts device"><option value="">All GPUs</option>${
  ordered.map(g => `<option value="${esc(g.id)}">${esc(gpuName(g))}</option>`).join('')}</select>` : '';
 const s = reading.stats || {};
 const ramFormat = Number.isFinite(s.m) ? vitalsCapacity : percent;
 const ramCapacity = s.m || 0;
 const ram = plot('RAM usage', [line('Used', ramCapacity ? 'mu' : 'mp', ramFormat, palette[2])],
  {minimum: ramCapacity || 100, marker: ramCapacity || null});
 const diskFormat = Number.isFinite(s.d) ? vitalsCapacity : percent;
 const disk = plot('Root disk usage', [line('Used', s.d ? 'du' : 'dp', diskFormat)],
  {minimum: s.d || 100, marker: s.d || null});
 const containerPoints = live ? points : reading.containerHistory?.length ? reading.containerHistory : points;
 const names = [...new Set(containerPoints.flatMap(p => (p.containers || []).map(c => c.name)))].sort();
 const selected = names.includes(containerFilter) ? containerFilter : '';
 const containerSelect = names.length ? `<select id="containerFilter" aria-label="Docker charts container"><option value="">All containers</option>${
  names.map(name => `<option value="${esc(name)}">${esc(name)}</option>`).join('')}</select>` : '';
 const containerChart = (title, label, key, format, scale = 1) => chart(title, containerPoints, [
  series(label, format, p => {
   const values = p.containers?.filter(c => !selected || c.name === selected).map(c => c[key]).filter(Number.isFinite);
   return values?.length ? values.reduce((a, b) => a + b, 0) / scale : null;
  }, palette[3]),
 ], span, end);
 const system = plot('CPU usage', [line('Total CPU', 'cpu', percent, palette[1])], {minimum: 100}) + ram;
 const graphics = plot('GPU utilization', gpuLines(percent, g => g.u), {minimum: 100}) +
  plot('VRAM usage', gpuLines(percent, g => g.mt && Number.isFinite(g.mu) ? g.mu / g.mt * 100 : null), {minimum: 100}) +
  plot('GPU power', gpuLines(watts, g => g.p), {minimum: 50}) +
  plot('GPU temperature', gpuLines(degrees, g => g.temp), {minimum: 100});
 const storage = disk +
  plot('Root disk I/O', [line('Read', 'read', bandwidth, palette[1]), line('Write', 'write', bandwidth, palette[3])]) +
  plot('Host network', [line('Received', 'nr', bandwidth, palette[1]), line('Sent', 'ns', bandwidth, palette[2])]) +
  plot('Load average', [1, 5, 15].map((minutes, i) => series(minutes + ' min', x => fmt(x, '', 2), p => p.load?.[i], palette[i]))) +
  (s.s > 0 ? plot('Swap usage', [line('Used', 'su', vitalsCapacity, palette[2])], {minimum: s.s, marker: s.s}) : '');
 const sensorBlock = sensorTable(reading.temps, degrees) + sensorTable(reading.fans, x => fmt(x, ' RPM', 0));
 const docker = containerChart('Docker CPU', 'CPU', 'cpu', percent) +
  containerChart('Docker memory', 'Used', 'memory', vitalsCapacity, 1024) +
  containerChart('Docker receive', 'Receive', 'received', bandwidth, 1e6) +
  containerChart('Docker send', 'Send', 'sent', bandwidth, 1e6);
 const section = (title, content, action = '', fallback = 'No readings in this range.') => `<section class="vital-section">
  <div class="row"><h2>${title}</h2>${action}</div>${content || empty(fallback)}</section>`;
 const grid = content => content ? `<div class="vital-charts">${content}</div>` : '';
 return `<div class="row vital-period"><small>${live ? 'Live · last 60 seconds' : 'Last hour · 1-minute samples'}</small>
  <div class="feedModes" role="group" aria-label="Chart time range"><button data-range="60" aria-pressed="${live}" ${!ticks.length || preview ? 'disabled' : ''}>Live</button>
  <button data-range="3600" aria-pressed="${!live}">1 hour</button></div></div>` +
  section('System', grid(system)) + section('Graphics', gpuTable(reading) + grid(graphics), gpuSelect) +
  section('Storage and network', grid(storage)) +
  section('Sensors', sensorBlock ? `<div class="probes vital-sensors">${sensorBlock}</div>` : '', '', 'No sensors reporting.') +
  section('Docker', grid(docker), containerSelect, 'No container metrics in this range.');
}

function updateReadings(root,html){
 const template=document.createElement('template');
 template.innerHTML=html;
 function sync(parent,source){
  const next=[...source.childNodes];
  while(parent.childNodes.length>next.length)parent.lastChild.remove();
  next.forEach((fresh,i)=>{
   const old=parent.childNodes[i];
   if(!old){parent.append(fresh);return}
   if(old.nodeName!==fresh.nodeName){old.replaceWith(fresh);return}
   if(old.nodeType===3){if(old.data!==fresh.data)old.data=fresh.data;return}
   for(const a of [...old.attributes])if(!fresh.hasAttribute(a.name))old.removeAttribute(a.name);
   for(const a of fresh.attributes)if(old.getAttribute(a.name)!==a.value)old.setAttribute(a.name,a.value);
   sync(old,fresh);
  });
 }
 sync(root,template.content);
}
function drawVitals(advance = 0) {
 watchFeed();
 const box = $('#vitals'), mini = $('#miniVitals');
 if (!box && !mini) return;
 if (ctrlDragging) return;
 const selected = hosts.find(host => host.id === selectedHost);
 const reading = preview ? example() : hub && latestTick ? {...hub, ...latestTick, warning: hub.warning} : hub;
 const status = preview ? 'Sample data' : liveFresh() ? 'Live' :
  reading?.updated && clock() - reading.updated <= 180 && reading.status === 'up' ? 'History' :
  reading ? 'Stale' : savedHost ? 'Reconnecting' : 'Disconnected';
 const label = `<span class="tag ${status === 'Live' ? 'good' : status === 'Stale' ? 'bad' : ''}">${status}</span>`;
 const host = reading?.name ?? selected?.name ?? 'Host vitals';
 const warning = hubError || (status === 'Stale' ? 'Showing the last reported readings.' : reading?.warning);
 const switcher = hosts.length > 1 ? `<select id="switchHost" aria-label="Switch host">${
  hosts.map(h => `<option value="${esc(h.id)}">${esc(h.name + ' · ' + h.ip + ':' + h.port)}</option>`).join('')}</select>` : '';
 const action = `<button data-hub="connect">${savedHost || hub ? 'Add or update host' : 'Connect host'}</button>`;
 if (mini) {
  const point = reading ? (reading.point || reading.stats || {}) : null;
  const gpus = reading ? (reading.gpus || point.gpus || []) : [];
  const s = point || {};
  const loads = gpus.map(g => g.u).filter(Number.isFinite);
  const temps = gpus.map(g => g.temp).filter(Number.isFinite);
  const powers = gpus.map(g => g.p).filter(Number.isFinite);
  lastVitals = reading ? {host: reading.name || selected?.name || '', cpu: s.cpu, ram: s.mp, disk: s.dp,
    gpuTemp: temps.length ? Math.max(...temps) : null} : null;
  const load = Array.isArray(s.load) ? s.load : [];
  const tile = (cls, iconName, label, value, detail) => `<div class="vtile ${cls}"><div class="lbl">${icon(iconName, 12)}${esc(label)}</div><div class="val">${value}</div>${detail ? `<div class="det">${detail}</div>` : ''}</div>`;
  const want = gpus.length ? `${gpus.length} GPU${gpus.length === 1 ? '' : 's'}` + (temps.length ? ` · ${fmt(Math.max(...temps), ' °C')}` : '') : '';
  const net = [s.nr, s.ns].filter(Number.isFinite);
  const tiles = reading ? [
    tile('cpu', 'cpu', 'CPU', Number.isFinite(s.cpu) ? percent(s.cpu) : '—', Number.isFinite(load[0]) ? 'Load ' + fmt(load[0], '', 2) : ''),
    tile('ram', 'memory', 'RAM', Number.isFinite(s.mp) ? percent(s.mp) : '—', Number.isFinite(s.mu) && Number.isFinite(s.m) ? fmt(s.mu, '') + ' / ' + vitalsCapacity(s.m) : ''),
    tile('gpu', 'gpu', 'Busiest GPU', loads.length ? percent(Math.max(...loads)) : '—', want),
    tile('power', 'bolt', 'GPU power', powers.length ? watts(powers.reduce((a, b) => a + b, 0)) : '—', powers.length ? (powers.length === gpus.length ? 'Combined draw' : 'Reported draw') : ''),
    tile('disk', 'disk', 'Root disk', Number.isFinite(s.dp) ? percent(s.dp) : '—', Number.isFinite(s.du) && Number.isFinite(s.d) ? fmt(s.du, '') + ' / ' + fmt(s.d, ' GiB') : ''),
    tile('net', 'network', 'Network', net.length ? bandwidth(net.reduce((a, b) => a + b, 0)) : '—', [Number.isFinite(s.nr) ? '↓ ' + bandwidth(s.nr) : '', Number.isFinite(s.ns) ? '↑ ' + bandwidth(s.ns) : ''].filter(Boolean).join(' · ')),
    tile('docker', 'docker', 'Docker', String((reading.containers || s.containers || []).length), 'reporting'),
  ].join('') : '';
  let gpuRows = '';
  if (reading && gpus.length) {
    const ordered = gpus.toSorted(gpuOrder);
    const combined = powers.length === gpus.length ? 'Combined draw' : `Reported draw (${powers.length}/${gpus.length})`;
    gpuRows = `<div class="gpuTable"><div class="gtHead"><b>Latest GPU readings</b><small>${reading.updated ? timeText(reading.updated) : ''}</small>${powers.length ? `<span class="sum"><span>${combined}</span><b>${watts(powers.reduce((a, b) => a + b, 0))}</b></span>` : ''}</div>
      <div class="gtable"><span class="h">Device</span><span class="h n">Utilization</span><span class="h n">VRAM</span><span class="h n">Temperature</span><span class="h n">Power</span>
      ${ordered.map(g => `<span>${esc(gpuName(g))}</span><span class="n">${percent(g.u)}</span><span class="n">${g.mt && Number.isFinite(g.mu) ? fmt(g.mu / 1024) + ' / ' + vitalsCapacity(g.mt / 1024) : '—'}</span><span class="n">${degrees(g.temp)}</span><span class="n">${watts(g.p)}</span>`).join('')}
      </div></div>`;
  }
  updateReadings(mini, `<div class="vhead"><div class="l">${icon('vitals', 17)}<h2>System vitals</h2>${reading ? `<span class="host">${esc(host)}</span>` : ''}</div>
    <div class="acts">${label}${reading ? '<button data-goto="vitals">View vitals</button>' : action}</div></div>
    ${warning ? `<p class="warning">${esc(warning)}</p>` : ''}
    ${reading ? `<div class="vtiles">${tiles}</div>${gpuRows}` : '<p class="hint">Connect a Linux host to see system and GPU readings.</p>'}`);
  if (typeof evaluateAlerts === 'function') evaluateAlerts();
  return;
 }
 $('#mode').innerHTML = label;
 $('#time').textContent = reading ? timeText(reading.updated) : '';
 $('#notice').innerHTML = warning ? '<div>' + esc(warning) + '</div>' : '';
 const retry = savedHost && !hub ? '<button data-hub="view">Retry</button>' : '';
 const forget = hub || savedHost ? '<button data-hub="disconnect">Forget this host</button>' : '';
 updateReadings(box, `<div class="row hubbar"><div><strong>${esc(host)}</strong>${
  hub ? `<small>${esc(hostLabel(hub.source) + ' · ' + hub.ip + ':' + hub.port)}</small>` : ''}</div>
  <div class="actions">${switcher}${retry}${action}${forget}</div></div>` +
  (reading ? vitalBody(reading) : '<div class="standby"><h2>Connect a host</h2><p>Choose the Linux agent or a Beszel system to see hardware telemetry.</p><button data-hub="preview">Preview sample readings</button></div>') +
  (preview ? '<button data-hub="end">Close sample readings</button>' : ''));
 for (const [selector, value] of [['#switchHost', selectedHost], ['#gpuFilter', gpuFilter], ['#containerFilter', containerFilter]]) {
  const control = $(selector);
  if (control) {
   control.value = [...control.options].some(option => option.value === value) ? value : '';
   if (selector === '#switchHost') control.disabled = hubBusy;
  }
 }
 box.querySelectorAll('button[data-hub]').forEach(button => button.disabled = hubBusy);
 $('#refresh').disabled = hubBusy;
 if (advance > 0 && advance <= 12 && chartRange === 60 && !matchMedia('(prefers-reduced-motion: reduce)').matches) {
  box.querySelectorAll('.vital-traces').forEach(trace => {
   trace.getAnimations().forEach(animation => animation.cancel());
   trace.animate([{transform: `translateX(${advance / 60 * 100}%)`}, {transform: 'translateX(0)'}],
    {duration: 320, easing: 'ease-out'});
  });
 }
}

async function postHub(action, body) {
 const response = await fetch('/api/hub/' + action, {
  method: 'POST', headers: {'Content-Type': 'application/json'}, body: JSON.stringify(body), signal: AbortSignal.timeout(60000),
 });
 const result = await response.json();
 if (!response.ok) throw new Error(result.error || 'Couldn’t connect to this host.');
 return result;
}
async function hubRequest(action = 'view', id = null) {
 if (hubBusy) return;
 hubBusy = true;
 const switching = action !== 'view';
 if (switching) hubSwitching = true;
 if (page === 'controls') drawControls();
 hubSubmit.disabled = true;
 $('#hubProblem').textContent = '';
 try {
  const body = {};
  if (action === 'connect') {
   const source = $('#hostSource').value;
   Object.assign(body, {source, ip: $('#hubIP').value.trim(), port: $('#hubPort').valueAsNumber});
   if (source === 'agent') {
    if (!identifiedHost) {
     identifiedHost = await postHub('discover', body);
     $('#hostID').textContent = identifiedHost.hostID;
     $('#hostConfirm').hidden = false;
     $('#hubIP').readOnly = $('#hubPort').readOnly = true;
     $('#hostSource').disabled = true;
     hubSubmit.textContent = 'Code matches';
     return;
    }
    body.fingerprint = identifiedHost.fingerprint;
    body.password = $('#agentPass').value;
   } else {
    body.name = $('#hubName').value;
    if ($('#authType').value === 'token') body.token = $('#hubToken').value;
    else Object.assign(body, {email: $('#hubEmail').value, password: $('#hubPass').value});
   }
   hubSubmit.textContent = 'Connecting…';
  } else if (action === 'select') {
   body.id = id;
  }
  const result = await postHub(action, body);
  if (action !== 'view' || !result.connected || selectedHost !== result.selected) clearReadings();
  hub = result.connected ? result : null;
  ctrlFetched = 0;
  hosts = result.hosts || [];
  selectedHost = result.selected || null;
  savedHost = !!result.saved;
  hubError = hub ? '' : result.warning || (result.expired ? 'Session expired. Connect again.' : '');
  if (hub || action !== 'view') preview = false;
  if (action === 'connect') { chartRange = 60; login.close(); }
 } catch (error) {
  const message = error instanceof TypeError ? 'Local server unreachable. Reopen Vast Monitor.' : error.message;
  if (action === 'connect') {
   resetIdentity();
   $('#hubProblem').textContent = message;
  } else {
   hubError = message;
  }
 } finally {
  hubBusy = false;
  if (switching) hubSwitching = false;
  hubSubmit.disabled = false;
  if (!identifiedHost) hubSubmit.textContent = 'Connect host';
  ctrlRefreshViews();
 }
}
function resetIdentity() {
 identifiedHost = null;
 $('#hostConfirm').hidden = true;
 $('#hostSource').disabled = false;
 $('#hubIP').readOnly = $('#hubPort').readOnly = false;
}
function connectionFields(resetPort = false) {
 const agent = $('#hostSource').value === 'agent';
 const token = $('#authType').value === 'token';
 $('#agentGroup').hidden = !agent;
 $('#beszelGroup').hidden = agent;
 $('#passGroup').hidden = token;
 $('#tokenGroup').hidden = !token;
 $('#agentPass').required = agent;
 $('#hubName').required = !agent;
 $('#hubEmail').required = $('#hubPass').required = !agent && !token;
 $('#hubToken').required = !agent && token;
 if (resetPort) $('#hubPort').value = agent ? 9455 : 30333;
}
$('#hostSource').onchange = () => connectionFields(true);
$('#authType').onchange = () => connectionFields();
login.onclose = () => { loginForm.reset(); resetIdentity(); connectionFields(); };
login.oncancel = event => { if (hubBusy) event.preventDefault(); };
loginForm.onsubmit = event => { event.preventDefault(); hubRequest('connect'); };
$('#page').addEventListener('click', event => {
 const range = event.target.closest('[data-range]')?.dataset.range;
 if (range) { chartRange = Number(range); drawVitals(); return; }
 const powerApply = event.target.closest('[data-power-apply]');
 if (powerApply) {
  const index = Number(powerApply.dataset.powerApply);
  const gpu = ctrlPower?.gpus?.find(g => g.index === index);
  if (gpu) ctrlSend('power', {index, watts: Math.round(ctrlPowerDraft[index] ?? gpu.limit)});
  return;
 }
 const powerReset = event.target.closest('[data-power-reset]');
 if (powerReset) { ctrlSend('power', {index: Number(powerReset.dataset.powerReset), default: true}); return; }
 const rpmToggle = event.target.closest('[data-fan-rpm-toggle]');
 if (rpmToggle) { settings.showFanRpm = settings.showFanRpm === false; saveSettings(); ctrlRefreshViews(); return; }
 const gpuMode = event.target.closest('[data-gpu-fan-mode]');
 if (gpuMode) {
  const gpu = Number(gpuMode.dataset.gpuIndex), mode = gpuMode.dataset.gpuFanMode;
  const fans = ctrlGpuFans(gpu);
  const manual = fans.some(f => f.mode === 'manual');
  if (fans.length && mode !== (manual ? 'manual' : 'auto')) {
   if (mode === 'manual') {
    const lower = Math.max(...fans.map(f => f.min ?? 0)), upper = Math.min(...fans.map(f => f.max ?? 100));
    const mean = ctrlGpuMean(fans);
    const percent = Math.round(Math.min(upper, Math.max(lower, ctrlFanDraft['gpu' + gpu] ?? mean)));
    ctrlSend('fans', {gpu, mode, percent});
   } else ctrlSend('fans', {gpu, mode: 'auto'});
  }
  return;
 }
 const fanMode = event.target.closest('[data-fan-mode]');
 if (fanMode) {
  const id = fanMode.dataset.fanId, mode = fanMode.dataset.fanMode;
  const fan = ctrlFans?.fans?.find(f => f.id === id);
  if (fan && fan.mode !== mode) {
   if (mode === 'manual') {
    const raw = ctrlFanDraft[id] ?? fan.percent ?? fan.min ?? 0;
    const percent = Math.round(Math.min(fan.max ?? 100, Math.max(fan.min ?? 0, raw)));
    ctrlSend('fans', {id, mode, percent});
   } else ctrlSend('fans', {id, mode: 'auto'});
  }
  return;
 }
 const action = event.target.closest('[data-hub]')?.dataset.hub;
 if (!action || hubBusy) return;
 if (action === 'connect') {
  $('#hubProblem').textContent = '';
  const current = hosts.find(h => h.id === selectedHost) || hub;
  $('#hostSource').value = current?.source || 'agent';
  $('#hubIP').value = current?.ip || '';
  $('#hubName').value = current?.source === 'beszel' ? current.name : '';
  connectionFields(true);
  if (current) $('#hubPort').value = current.port;
  login.showModal();
 }
 if (['disconnect', 'view'].includes(action)) hubRequest(action);
 if (['preview', 'end'].includes(action)) {
  ctrlReset();
  preview = action === 'preview'; chartRange = 60;
  ctrlRefreshViews();
 }
});
$('#page').addEventListener('change', event => {
 if (event.target.id === 'switchHost') hubRequest('select', event.target.value);
 if (event.target.id === 'gpuFilter') { gpuFilter = event.target.value; drawVitals(); }
 if (event.target.id === 'containerFilter') { containerFilter = event.target.value; drawVitals(); }
 const fanRange = event.target.closest?.('[data-fan-range]');
 if (fanRange) {
  const id = fanRange.dataset.fanRange;
  const fan = ctrlFans?.fans?.find(f => f.id === id);
  if (fan) {
   const value = Math.round(ctrlFanDraft[id] ?? fan.percent ?? fan.min ?? 0);
   ctrlSend('fans', {id, mode: 'manual', percent: value});
  }
 }
 const gpuRange = event.target.closest?.('[data-gpu-fan-range]');
 if (gpuRange) {
  const gpu = Number(gpuRange.dataset.gpuFanRange);
  const fans = ctrlGpuFans(gpu);
  if (fans.length) {
   const lower = Math.max(...fans.map(f => f.min ?? 0)), upper = Math.min(...fans.map(f => f.max ?? 100));
   const mean = ctrlGpuMean(fans);
   const percent = Math.round(Math.min(upper, Math.max(lower, ctrlFanDraft['gpu' + gpu] ?? mean)));
   ctrlSend('fans', {gpu, mode: 'manual', percent});
  }
 }
});
$('#page').addEventListener('input', event => {
 const powerRange = event.target.closest?.('[data-power-range]');
 if (powerRange) {
  const index = Number(powerRange.dataset.powerRange);
  const row = powerRange.closest('.ctrl-row'), gpu = ctrlPower?.gpus?.find(g => g.index === index);
  const low = gpu ? Math.min(gpu.min, gpu.max) : 0, high = gpu ? Math.max(gpu.min, gpu.max) : 100;
  const value = Math.min(high, Math.max(low, Math.round(Number(powerRange.value) / 5) * 5));
  if (Number(powerRange.value) !== value) powerRange.value = value;
  ctrlPowerDraft[index] = value;
  const readout = row?.querySelector('.ctrl-val');
  if (readout) readout.textContent = Math.round(value) + ' W';
  const apply = row?.querySelector('[data-power-apply]');
  if (apply && gpu) apply.disabled = Math.abs(value - gpu.limit) < 0.5 || !!ctrlBusyKey;
  return;
 }
 const fanRange = event.target.closest?.('[data-fan-range]');
 if (fanRange) {
  const id = fanRange.dataset.fanRange, value = Number(fanRange.value);
  ctrlFanDraft[id] = value;
  const readout = fanRange.closest('.ctrl-row')?.querySelector('.ctrl-val');
  if (readout) readout.textContent = Math.round(value) + ' %';
  return;
 }
 const gpuRange = event.target.closest?.('[data-gpu-fan-range]');
 if (gpuRange) {
  const value = Number(gpuRange.value);
  ctrlFanDraft['gpu' + gpuRange.dataset.gpuFanRange] = value;
  const readout = gpuRange.closest('.ctrl-row')?.querySelector('.ctrl-val');
  if (readout) readout.textContent = Math.round(value) + ' %';
 }
});
$('#page').addEventListener('change', event => {
 const picker = event.target.closest?.('[data-fan-role]');
 if (picker) ctrlSend('fans', {id: picker.dataset.fanRole, role: picker.value});
});
$('#page').addEventListener('pointerdown', event => {
 if (event.target.closest?.('.ctrl-range')) ctrlDragging = true;
});
const ctrlRelease = () => { if (ctrlDragging) { ctrlDragging = false; ctrlRefreshViews(); } };
document.addEventListener('pointerup', ctrlRelease);
document.addEventListener('pointercancel', ctrlRelease);
hubRequest();
setInterval(() => { if (!document.hidden && !login.open && (hub || savedHost) && !hubBusy) hubRequest(); }, 60000);

const manager=$('#manage');
const operations={price:'Update on-demand price',bid:'Change minimum bid',listing:'Publish or update listing',unlist:'Unlist machine',schedule:'Schedule maintenance',cancel:'Cancel maintenance'};
let sending=false;
function openManager(id){
 const m=rows.find(r=>r.id===id);
 if(!m||manager.open)return;
 manager.innerHTML=`<div class="title"><h2 id="manageTitle">Manage ${esc(m.name)}</h2><button class="close" aria-label="Close">×</button></div>
 <p>#${esc(id)} · ${m.n??'—'} × ${esc(m.model)} · ${m.used??'—'} rented</p>
 <form id="editHost"><label for="hostAction">Action</label><select id="hostAction">${Object.entries(operations).map(([k,v])=>`<option value="${k}">${v}</option>`).join('')}</select>
 <div id="options"></div><p class="hint" id="actionHint"></p><button type="submit" class="primary">Review change</button></form>
 <div id="review" hidden></div><div role="alert" id="hostError"></div>`;
 const form=$('#editHost'),select=$('#hostAction'),review=$('#review'),error=$('#hostError');
 const demo=data.demo;
 const localTime=new Intl.DateTimeFormat(undefined,{dateStyle:'medium',timeStyle:'short'});
 const amount=(name,label,value='',min=0)=>`<label>${label}<input name="${name}" type="number" min="${min}" step="0.00000001" value="${value??''}" required><small class="equiv"></small></label>`;
 const calendar=(name,label)=>`<label>${label} · ${esc(Intl.DateTimeFormat().resolvedOptions().timeZone)}<input name="${name}" type="datetime-local" required></label>`;
 const equivalents=()=>form.querySelectorAll('.equiv').forEach(x=>{
  const v=x.previousElementSibling.valueAsNumber;
  x.textContent=Number.isFinite(v)&&inr()?'≈ '+money(v,4):'';
 });
 function fields(){
  const a=select.value;
  let html='',hint='';
  if(a==='price'||a==='listing'){
   html=amount('price_gpu','GPU / hr (USD)',m.rate,0.00000001);
   hint='The listing API may publish an unlisted machine. The review shows the USD amounts sent to Vast.ai.';
  }
  if(a==='bid'||a==='listing')html+=amount('price_min_bid','Minimum bid / GPU / hr (USD)',m.bid);
  if(a==='listing'){
   html+='<div class="pair">'+amount('price_inetu','Upload / GB (USD)')+amount('price_inetd','Download / GB (USD)')+'</div>'+
    amount('price_disk','Disk / GB / month (USD)')+`<label>Minimum GPUs<select name="min_chunk">${Array.from({length:m.n??0},(_,i)=>i+1).filter(n=>m.n%n===0).map(n=>'<option>'+n+'</option>').join('')}</select></label>`+calendar('end_date','Available until');
  }
  if(a==='schedule'){
   html=calendar('sdate','Start')+'<div class="pair"><label>Duration in hours<input name="duration" type="number" step="0.25" min="0.25" max="8760" required value="1"></label><label>Category<select name="category">'+['gpu','power','internet','disk','software','other'].map(c=>'<option value="'+c+'">'+(c==='gpu'?'GPU':c[0].toUpperCase()+c.slice(1))+'</option>').join('')+'</select></label></div>';
   hint='Vast.ai will notify affected renters when you confirm.';
  }
  if(a==='unlist')hint='Removes every rental offer for this machine.';
  if(a==='cancel')hint='Cancels all scheduled windows for this machine.';
  $('#options').innerHTML=html;
  $('#actionHint').textContent=(demo?'Sample machine. No live changes are possible. ':'Requires machine_write permission. ')+hint;
  form.querySelector('button').disabled=false;
  error.textContent='';equivalents();
 }
 select.onchange=fields;form.oninput=equivalents;fields();
 async function hostCall(route,payload){
  const res=await fetch('/api/'+route,{method:'POST',headers:{'Content-Type':'application/json'},signal:AbortSignal.timeout(32000),body:JSON.stringify({span:+period.value,...payload})});
  const response=await res.json();
  if(!res.ok)throw new Error(response.error||'Could not verify this action.');
  return response;
 }
 function lock(state){
  sending=state;
  manager.querySelectorAll('button, input, select').forEach(b=>b.disabled=state);
 }
 form.onsubmit=async e=>{
  e.preventDefault();if(sending)return;
  const draft=Object.fromEntries(new FormData(form));draft.action=select.value;
  for(const k of ['sdate','end_date'])if(draft[k])draft[k]=Math.floor(new Date(draft[k]).getTime()/1000);
  for(const k of ['min_chunk','duration'])if(draft[k])draft[k]=Number(draft[k]);
  error.textContent='';lock(true);
  try{
   const r=demo?{title:operations[draft.action],details:Object.entries(draft).filter(([k])=>k!=='action').map(([k,v])=>[k.replaceAll('_',' '),String(v)]),effect:'Preview only. Connect Vast.ai to submit host changes.'}:await hostCall('review',{...draft,account:data.uid,id});
   form.hidden=true;review.hidden=false;
   const local=draft.sdate??draft.end_date;
   review.innerHTML=`<h3>${esc(r.title)}</h3>${local?'<p>Local time · '+esc(localTime.format(local*1000))+'</p>':''}${r.details.map(([a,v])=>{
    const converted=inr()&&/^\$[0-9.]+ USD$/.test(v)?' ≈ '+money(parseFloat(v.slice(1)),4):'';
    return '<div class="fact"><span>'+esc(a)+'</span><b>'+esc(v+converted)+'</b></div>';
   }).join('')}<p class="warning">${esc(r.effect)}</p><div class="row"><button id="backEdit">Back</button>${demo?'':'<button id="commitHost" class="primary">Confirm '+esc(r.title.toLowerCase())+'</button>'}</div>`;
   $('#backEdit').onclick=()=>{review.hidden=true;review.innerHTML='';form.hidden=false;error.textContent=''};
   if(!demo)$('#commitHost').onclick=async()=>{
    if(sending)return;
    lock(true);$('#commitHost').textContent='Submitting…';
    try{
     const outcome=await hostCall('confirm',{token:r.token,confirmed:true});
     if(!outcome.success)throw new Error('Change unconfirmed. Check your Host console.');
     manager.close();
     $('#result').textContent='Vast.ai confirmed “'+outcome.title+'” for #'+outcome.id+'.';
     await request();
    }catch(ex){
     error.textContent=ex instanceof TypeError||ex.name==='TimeoutError'?'Outcome unknown. Check the host console before retrying.':ex.message;
     $('#commitHost')?.remove();
    }finally{lock(false)}
   };
  }catch(ex){error.textContent=ex.message}
  finally{lock(false);manager.scrollTop=0}
 };
 manager.oncancel=e=>{if(sending)e.preventDefault()};
 manager.showModal();
}
