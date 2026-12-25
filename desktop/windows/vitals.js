'use strict';
const login = $('#hubLogin'), loginForm = $('#hostForm'), hubSubmit = $('#hubSubmit');
let hub = null, hubBusy = false, hubSwitching = false, hubError = '', hosts = [], selectedHost = null, savedHost = false;
let stream = null, latestTick = null, ticks = [], chartRange = 60, retryAt = 0, streamStarted = 0;
let gpuFilter = '', containerFilter = '', containerQuery = '', preview = false, identifiedHost = null;
let fleetRows = [], fleetTimer = null, demoHostId = 'demo-1', hostPickerOpen = false, hostSearchQuery = '';
const fmt = (v, unit = '', digits = 1) => Number.isFinite(v) ? v.toFixed(digits) + unit : '—';
const percent = v => fmt(v, '%');
const watts = v => fmt(v, ' W', 0);
const degrees = v => fmt(v, ' °C');
const vitalsCapacity = v => fmt(v, ' GiB');
const bandwidth = v => !Number.isFinite(v) ? '—' : v >= 1 ? fmt(v, ' MB/s', 2) : fmt(v * 1000, ' KB/s', 1);
const timeText = t => t ? new Date(t * 1000).toLocaleTimeString([], {hour: '2-digit', minute: '2-digit', second: '2-digit'}) : 'No readings yet';
const clock = () => Date.now() / 1000;
const empty = text => `<p class="empty">${esc(text)}</p>`;
const sensorColor = '#8aadc9';
const palette = ['#b198f0', '#669bea', '#5db994', '#ec986a', '#cc78a9', '#59bdc7', '#d6ae53', '#7791f3'];
const hostLabel = () => 'Direct agent';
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

function stopFeed() {
 stream?.close();
 stream = null;
}
function clearReadings() {
 stopFeed();
 latestTick = null;
 ticks = [];
 retryAt = 0;
 gpuFilter = containerFilter = containerQuery = '';
 ctrlReset();
}
function watchFeed() {
 if (!hub || preview || hubSwitching) {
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
  updateHostAlerts();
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
 if (!document.hidden) {
  if (!hubBusy) hubRequest();
  watchFeed();
 }
});
window.addEventListener('pagehide', stopFeed);
window.addEventListener('pageshow', watchFeed);
setInterval(() => {
 if (!document.hidden && page === 'controls' && hub && !hubSwitching) ctrlLoad();
 if (stream && Date.now() - Math.max(streamStarted, (latestTick?.updated ?? 0) * 1000) > 17000) {
  stopFeed();
  retryAt = Date.now() + 15000;
  drawVitals();
 }
 watchFeed();
}, 1000);

function example() {
 if (typeof demoHostId !== 'undefined' && demoHostId === 'demo-3') return null;
 const now = Math.floor(clock());
 if (typeof demoHostId !== 'undefined' && demoHostId === 'demo-2') {
  const gpus = [
   {id: '0', name: 'RTX 3090', u: 97, mu: 9216, mt: 24576, p: 342, temp: 88, hotspot_temp: 98, memory_temp: 94},
   {id: '1', name: 'RTX 3090', u: 91, mu: 9216, mt: 24576, p: 318, temp: 84, hotspot_temp: 94, memory_temp: 90},
   {id: '2', name: 'RTX 3090', u: 88, mu: 9216, mt: 24576, p: 301, temp: 80, hotspot_temp: 90, memory_temp: 86},
   {id: '3', name: 'RTX 3090', u: 62, mu: 9216, mt: 24576, p: 205, temp: 71, hotspot_temp: 81, memory_temp: 77},
  ];
  const points = Array.from({length: 61}, (_, i) => ({
   time: now - (60 - i) * 60, cpu: 71, mp: 64.2, m: 64, mu: 41.1, mc: 11.2,
   d: 1000, du: 580, dp: 58, nr: 3.6, ns: 0.42, read: 1.1, write: 0.48,
   load: [2.41, 2.15, 1.98], s: 0, su: 0, gpus, temps: {}, fans: {}, containers: []
  }));
  const last = points.at(-1);
  return {...last, stats: last, updated: now - 4, name: 'sample-rig-2', history: points, status: 'up', warning: ''};
 }
 const points = Array.from({length: 61}, (_, i) => {
  const gpus = [0, 1, 2].map(id => ({
   id: String(id), name: 'RTX 4090', u: 64 + Math.sin(i / (3 + id)) * 20 - 11 * id,
   mu: 12000 + (id * 1800) + (Math.sin(i / 7) * 3000), mt: 24576,
   p: 220 + Math.sin(i / (3 + id)) * 64 - 17 * id, temp: 66 + Math.sin(i / (4 + id)) * 8 - id,
   hotspot_temp: 82 + Math.sin(i / (4 + id)) * 8 - id, memory_temp: 86 + Math.sin(i / (5 + id)) * 7 - id,
  }));
  return {time: now - (60 - i) * 60, cpu: 40 + Math.sin(i / 5) * 22, mp: 54, m: 64, mu: 34.56, mc: 17.2,
   d: 500, du: 175, dp: 35, nr: 2.6 + Math.sin(i / 3) * 2, ns: 0.4, read: 0.8 + Math.abs(Math.sin(i / 4)) * 0.4, write: 0.3,
   load: [1.8, 1.2, 1.4], s: 8, su: 0.4, gpus,
   temps: {'CPU package': 55 + Math.sin(i / 6) * 3, 'CPU': 44, 'Motherboard': 36, 'NVMe': 42},
   fans: {'CPU fan': 1150 + Math.sin(i / 6) * 80, 'Chassis fan 1': 900, 'Chassis fan 2': 880},
   containers: [{name: 'inference', cpu: 42, memory: 1600, received: 900000, sent: 40000,
                 image: 'vllm/vllm-openai:latest', status: 'Up 3 hours', health: 'healthy'},
                {name: 'nginx', cpu: 0.6, memory: 64, received: 250000, sent: 12000,
                 image: 'nginx:alpine', status: 'Up 41 minutes'}]};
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

function sensorTable(source, format) {
 return Object.entries(source || {}).map(([name, value]) =>
  `<div class="fact"><span>${esc(name)}</span><b>${format(value)}</b></div>`).join('');
}

function gpuTable(reading) {
 const devices = (reading.gpus || []).toSorted(gpuOrder);
 if (!devices.length) return empty('No GPU metrics reported.');
 const powers = devices.map(g => g.p).filter(Number.isFinite);
 const label = powers.length === devices.length ? 'Combined draw' : `Reported draw (${powers.length}/${devices.length})`;
 const total = powers.length ? `<span>${label} <strong>${watts(powers.reduce((a, b) => a + b, 0))}</strong></span>` : '';
 return `<div class="tablebox vital-devices"><div class="row"><h3>Latest GPU readings <small>${timeText(reading.updated)}</small></h3>${total}</div>
  <div class="scroll"><table><thead><tr><th scope="col">Device</th><th scope="col">Utilization</th><th scope="col">VRAM</th><th scope="col">Temperature</th><th scope="col">Hotspot</th><th scope="col">Memory temp</th><th scope="col" title="GPU hotspot minus core temperature">Delta</th><th scope="col">Power</th></tr></thead>
  <tbody>${devices.map(g => `<tr><th scope="row">${esc(gpuName(g))}</th><td>${percent(g.u)}</td>
   <td>${g.mt && Number.isFinite(g.mu) ? fmt(g.mu / 1024) + ' / ' + vitalsCapacity(g.mt / 1024) : '—'}</td>
   <td>${degrees(g.temp)}</td><td>${degrees(g.hotspot_temp)}</td><td>${degrees(g.memory_temp)}</td><td>${degrees(Number.isFinite(g.hotspot_temp) && Number.isFinite(g.temp) ? g.hotspot_temp - g.temp : null)}</td><td>${watts(g.p)}</td></tr>`).join('')}</tbody></table></div></div>`;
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
 if (typeof demoHostId !== 'undefined' && demoHostId === 'demo-2') {
  return {version: 1, control: true, reason: '', gpus: [
   {index: 0, name: 'RTX 3090', limit: 342, default: 350, min: 100, max: 350, draw: 342},
   {index: 1, name: 'RTX 3090', limit: 320, default: 350, min: 100, max: 350, draw: 318},
   {index: 2, name: 'RTX 3090', limit: 300, default: 350, min: 100, max: 350, draw: 301},
   {index: 3, name: 'RTX 3090', limit: 250, default: 350, min: 100, max: 350, draw: 205},
  ]};
 }
 return {version: 1, control: true, reason: '', gpus: [
  {index: 0, name: 'RTX 4090', limit: 310, default: 450, min: 150, max: 450, draw: 310},
  {index: 1, name: 'RTX 4090', limit: 285, default: 450, min: 150, max: 450, draw: 295},
 ]};
}
function ctrlSampleFans() {
 if (typeof demoHostId !== 'undefined' && demoHostId === 'demo-2') {
  return {version: 1, control: true, reason: '', fans: [
   {id: 'gpu0/fan0', kind: 'gpu', title: 'GPU 0 · Fan 1', detail: 'RTX 3090', percent: 82, min: 30, max: 100, rpm: 2350, mode: 'auto'},
   {id: 'gpu1/fan0', kind: 'gpu', title: 'GPU 1 · Fan 1', detail: 'RTX 3090', percent: 76, min: 30, max: 100, rpm: 2120, mode: 'auto'},
   {id: 'gpu2/fan0', kind: 'gpu', title: 'GPU 2 · Fan 1', detail: 'RTX 3090', percent: 72, min: 30, max: 100, rpm: 1980, mode: 'auto'},
   {id: 'gpu3/fan0', kind: 'gpu', title: 'GPU 3 · Fan 1', detail: 'RTX 3090', percent: 55, min: 30, max: 100, rpm: 1480, mode: 'auto'},
  ]};
 }
 return {version: 1, control: true, reason: '', fans: [
  {id: 'gpu0/fan0', kind: 'gpu', title: 'GPU 0 · Fan 1', detail: 'RTX 4090', percent: 58, min: 30, max: 100, rpm: 1450, mode: 'auto'},
  {id: 'gpu0/fan1', kind: 'gpu', title: 'GPU 0 · Fan 2', detail: 'RTX 4090', percent: 58, min: 30, max: 100, rpm: 1430, mode: 'auto'},
  {id: 'gpu1/fan0', kind: 'gpu', title: 'GPU 1 · Fan 1', detail: 'RTX 4090', percent: 54, min: 30, max: 100, rpm: 1180, mode: 'auto'},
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
 return String(body.id);
}
async function ctrlSend(action, body) {
 if (hubSwitching || ctrlBusyKey) { ctrlRefreshViews(); return; }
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
   if (action === 'fans') delete ctrlFanDraft[ctrlDraftKey(body)];
   ctrlBusyKey = '';
   ctrlRefreshViews();
  }
 }
}
function ctrlPowerCard() {
 let body;
 if (!ctrlPower) body = `<p class="hint ctrl-note">${esc(ctrlError || 'Reading GPU power limits…')}</p>`;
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
   const idx = esc(g.index);
   const info = `<div class="ctrl-info"><b>${esc('GPU ' + g.index + ' · ' + g.name)}</b><small>Limit ${Math.round(g.limit)} W · Default ${Math.round(g.default)} W · Range ${Math.round(low)}–${Math.round(high)} W</small></div>`;
   const ctl = control
    ? `<div class="ctrl-ctl"><input type="range" class="ctrl-range" data-power-range="${idx}" min="${esc(low)}" max="${esc(high)}" value="${esc(value)}" aria-label="GPU ${idx} power limit"${busy ? ' disabled' : ''}><b class="ctrl-val">${Math.round(value)} W</b><button type="button" class="ctrl-btn primary" data-power-apply="${idx}"${changed && !busy ? '' : ' disabled'}>Apply</button><button type="button" class="ctrl-btn" data-power-reset="${idx}"${!atDefault && !busy ? '' : ' disabled'}>Reset</button></div>`
    : `<div class="ctrl-ctl"><b class="ctrl-val">${Math.round(g.limit)} W</b></div>`;
   return `<div class="ctrl-row" data-power-row="${idx}">${info}${ctl}</div>`;
  }).join('');
  body = rows + (control ? '' : `<p class="hint ctrl-note">${esc(ctrlPower.reason || '')}</p>`) +
   (ctrlError ? `<p class="hint ctrl-note ctrl-error">${esc(ctrlError)}</p>` : '');
 }
 return `<div class="ctrl-card"><div class="ctrl-head"><h3>GPU power limits</h3></div>${body}</div>`;
}
function ctrlFanRpmHtml(rpm) {
 return `<span class="ctrl-rpm">${Number.isFinite(rpm) ? Math.round(rpm) + ' RPM' : '—'}</span>`;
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
 const showRpm = settings.showFanRpm !== false;
 const toggle = `<span class="ctrl-head-opt"><span class="hint">Show RPM</span><button type="button" class="ctrl-btn${showRpm ? ' primary' : ''}" data-fan-rpm-toggle aria-pressed="${showRpm}" aria-label="Show RPM">${showRpm ? 'On' : 'Off'}</button></span>`;
 let body;
 if (!ctrlFans) body = `<p class="hint ctrl-note">${esc(ctrlError || 'Reading GPU fans…')}</p>`;
 else if (!ctrlFans.fans?.length) body = '<p class="hint ctrl-note">No GPU fans reported.</p>';
 else {
  const control = ctrlFans.control;
  const groups = new Map();
  ctrlFans.fans.forEach(fan => {
   const key = ctrlFanGpu(fan) ?? 0;
   if (!groups.has(key)) groups.set(key, []);
   groups.get(key).push(fan);
  });
  const parts = [];
  [...groups.keys()].sort((a, b) => a - b).forEach(key => parts.push(ctrlGpuGroupRow(key, groups.get(key), control)));
  body = parts.join('') + (control ? '' : `<p class="hint ctrl-note">${esc(ctrlFans.reason || '')}</p>`) +
   (ctrlError ? `<p class="hint ctrl-note ctrl-error">${esc(ctrlError)}</p>` : '');
 }
 return `<div class="ctrl-card"><div class="ctrl-head"><h3>GPU fans</h3>${toggle}</div>${body}</div>`;
}
function ctrlSyncRanges(box) {
 box.querySelectorAll('input[data-power-range]').forEach(el => {
  const gpu = ctrlPower?.gpus?.find(g => String(g.index) === el.dataset.powerRange);
  if (gpu) el.value = String(ctrlPowerDraft[gpu.index] ?? gpu.limit);
 });
 box.querySelectorAll('input[data-gpu-fan-range]').forEach(group => {
  const index = Number(group.dataset.gpuFanRange);
  const fans = ctrlGpuFans(index);
  if (!fans.length) return;
  const mean = ctrlGpuMean(fans);
  group.value = String(Math.round(Math.min(Number(group.max), Math.max(Number(group.min), ctrlFanDraft['gpu' + index] ?? mean))));
 });
}
function drawControls() {
 const box = $('#controls');
 if (!box) return;
 if (ctrlDragging) return;
 if (preview) {
  if (demoHostId === 'demo-3') { ctrlPower = null; ctrlFans = null; ctrlError = 'The agent did not respond.'; }
  else { ctrlError = ''; if (!ctrlPower) ctrlPower = ctrlSamplePower(); if (!ctrlFans) ctrlFans = ctrlSampleFans(); }
 } else if (hub) ctrlLoad();
 const selected = hosts.find(host => host.id === selectedHost);
 const reading = preview ? example() : hub && latestTick ? {...hub, ...latestTick, warning: hub.warning} : hub;
 const status = preview ? 'Sample data' : liveFresh() ? 'Live' :
  reading?.updated && clock() - reading.updated <= 180 && reading.status === 'up' ? 'History' :
  reading ? 'Stale' : savedHost ? 'Reconnecting' : 'Disconnected';
 const label = `<span class="tag ${status === 'Live' ? 'good' : status === 'Stale' ? 'bad' : ''}">${status}</span>`;
 const host = reading?.name ?? (preview ? (demoHostId === 'demo-3' ? 'sample-edge' : demoHostId === 'demo-2' ? 'sample-rig-2' : 'Sample host') : selected?.name) ?? 'Host controls';
 const warning = (preview && demoHostId === 'demo-3' ? 'The agent did not respond.' : '') || hubError || (status === 'Stale' ? 'Showing the last reported readings.' : reading?.warning);
 const switcherBar = typeof hostSwitcherBar === 'function' ? hostSwitcherBar() : '';
 const action = `<button data-hub="connect">${savedHost || hub ? 'Add or update host' : 'Connect host'}</button>`;
 const forget = hub || savedHost ? '<button data-hub="disconnect">Forget this host</button>' : '';
 const subtitle = preview ? `<small>Sample data · ${esc(host)}</small>` : hub ? `<small>${esc(hostLabel(hub.source) + ' · ' + hub.ip + ':' + hub.port + (reading?.updated ? ' · ' + timeText(reading.updated) : ''))}</small>` : '';
 const connected = preview || !!hub;
 const refreshWarning = `<p class="warning" role="status"${ctrlRefreshError ? '' : ' hidden'}>${ctrlRefreshError ? esc('Could not refresh controls. ' + ctrlRefreshError) : ''}</p>`;
 const body = !connected
  ? `<div class="ctrl-card"><div class="ctrl-head"><h3>Host controls</h3>${label}</div><p class="hint ctrl-note">Connect a host on the Vitals page to control GPU power limits and fan speeds.</p><p class="hint ctrl-note">Controls work with a Direct agent host that has the control helper enabled.</p></div>`
  : `<p class="warning"${warning ? '' : ' hidden'}>${esc(warning || '')}</p>` + refreshWarning + ctrlPowerCard() + ctrlFanCard();
 updateReadings(box, `<div class="row hubbar"><div><strong>${esc(host)}</strong>${subtitle}</div><div class="actions">${switcherBar}${label}${action}${forget}</div></div>` + body);
 ctrlSyncRanges(box);
 box.querySelectorAll('button[data-hub]').forEach(button => button.disabled = hubBusy);
 if (hubSwitching || ctrlBusyKey) box.querySelectorAll('.ctrl-card button:not([data-fan-rpm-toggle]), .ctrl-card input').forEach(el => el.disabled = true);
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
 const ramLines = [line('Used', ramCapacity ? 'mu' : 'mp', ramFormat, palette[2])];
 if (ramCapacity && points.some(p => Number.isFinite(p.mc)))
  ramLines.push(line('Cache / Buffers', 'mc', vitalsCapacity, sensorColor));
 const ram = plot('RAM usage', ramLines, {minimum: ramCapacity || 100, marker: ramCapacity || null});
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
  plot('GPU temperature', gpuLines(degrees, g => g.temp), {minimum: 100}) +
  plot('GPU hotspot', gpuLines(degrees, g => g.hotspot_temp), {minimum: 100}) +
  plot('GPU memory temperature', gpuLines(degrees, g => g.memory_temp), {minimum: 100});
 const storage = disk +
  plot('Root disk I/O', [line('Read', 'read', bandwidth, palette[1]), line('Write', 'write', bandwidth, palette[3])]) +
  plot('Host network', [line('Received', 'nr', bandwidth, palette[1]), line('Sent', 'ns', bandwidth, palette[2])]) +
  plot('Load average', [1, 5, 15].map((minutes, i) => series(minutes + ' min', x => fmt(x, '', 2), p => p.load?.[i], palette[i]))) +
  (s.s > 0 ? plot('Swap usage', [line('Used', 'su', vitalsCapacity, palette[2])], {minimum: s.s, marker: s.s}) : '');
 const sensorBlock = sensorTable(reading.temps, degrees) + sensorTable(reading.fans, x => fmt(x, ' RPM', 0));
 const dockerCharts = containerChart('Docker CPU', 'CPU', 'cpu', percent) +
  containerChart('Docker memory', 'Used', 'memory', vitalsCapacity, 1024) +
  containerChart('Docker receive', 'Receive', 'received', bandwidth, 1e6) +
  containerChart('Docker send', 'Send', 'sent', bandwidth, 1e6);
 const allContainers = (containerPoints.at(-1)?.containers || []).slice().sort((a, b) =>
  ((b.cpu ?? -1) - (a.cpu ?? -1)) || String(a.name).localeCompare(String(b.name)));
 const cQuery = containerQuery.trim().toLowerCase();
 const containerHealth = h => h === 'healthy' ? 'Healthy' : h === 'unhealthy' ? 'Unhealthy' : h === 'starting' ? 'Starting' : 'None';
 const containerNet = c => { const v = [c.received, c.sent].filter(Number.isFinite); return v.length ? bandwidth(v.reduce((a, b) => a + b, 0) / 1e6) : '—'; };
 const rowMatches = c => !cQuery || (String(c.name) + ' ' + String(c.image || '')).toLowerCase().includes(cQuery);
 const containersTable = allContainers.length ? `<article class="vital-chart vital-containers" id="vitalContainers">
  <div class="ct-head"><div class="ct-title"><h3>${icon('docker', 14)}All Containers</h3><p class="sub">Click on a container to view more information.</p></div>
  <input id="containerQuery" type="text" placeholder="Filter…" aria-label="Filter containers" value="${esc(containerQuery)}"></div>
  <div class="cscroll"><table><thead><tr><th scope="col">Name</th><th scope="col" class="num">CPU</th><th scope="col" class="num">Memory</th><th scope="col" class="num">Net</th><th scope="col">Health</th><th scope="col">Image</th><th scope="col">Status</th><th scope="col" class="num">Updated</th></tr></thead>
  <tbody>${allContainers.map(c => `<tr data-container-row="${esc(c.name)}" data-search="${esc((String(c.name) + ' ' + String(c.image || '')).toLowerCase())}" aria-selected="${selected === c.name}"${rowMatches(c) ? '' : ' hidden'}>
   <th scope="row">${esc(c.name)}</th><td class="num">${percent(c.cpu)}</td><td class="num">${Number.isFinite(c.memory) ? vitalsCapacity(c.memory / 1024) : '—'}</td><td class="num">${containerNet(c)}</td>
   <td>${containerHealth(c.health)}</td><td class="cimg" title="${esc(c.image || '')}">${esc(c.image || '—')}</td><td class="cstatus" title="${esc(c.status || '')}">${esc(c.status || '—')}</td><td class="num">${timeText(containerPoints.at(-1)?.time ?? reading.updated)}</td></tr>`).join('')}
   <tr class="c-empty"${allContainers.some(rowMatches) ? ' hidden' : ''}><td colspan="8">No containers match this filter.</td></tr></tbody></table></div></article>` : '';
 const dockerMessages = {disabled: 'Docker collection is disabled in the agent. Review the agent configuration.',
  failed: "Docker collection failed. Check Docker and the agent user's access.",
  starting: 'Waiting for the first Docker reading.'};
 const dockerNotice = (Object.hasOwn(dockerMessages, reading.dockerStatus) ? dockerMessages[reading.dockerStatus] : '') ||
  (reading.dockerStatus === 'ok' && Array.isArray(reading.containers) && !reading.containers.length
   ? 'No running containers reported in the latest sample.' : '');
 const metadataNotice = reading.dockerMetadataStatus === 'failed'
  ? 'Docker container metadata could not be collected. Check Docker and the agent user\'s access.' : '';
 const docker = (dockerNotice ? empty(dockerNotice) : '') + (metadataNotice ? empty(metadataNotice) : '') + dockerCharts + containersTable;
 const section = (title, content, action = '', fallback = 'No readings in this range.') => `<section class="vital-section">
  <div class="row"><h2>${title}</h2>${action}</div>${content || empty(fallback)}</section>`;
 const grid = content => content ? `<div class="vital-charts">${content}</div>` : '';
 return `<div class="row vital-period"><small>${live ? 'Live · last 60 seconds' : 'Last hour · 1-minute samples'}</small>
  <div class="feedModes" role="group" aria-label="Chart time range"><button data-range="60" aria-pressed="${live}" ${!ticks.length || preview ? 'disabled' : ''}>Live</button>
  <button data-range="3600" aria-pressed="${!live}">1 hour</button></div></div>` +
  section('System', grid(system)) + section('Graphics', gpuTable(reading) + grid(graphics), gpuSelect) +
  section('Storage and network', grid(storage)) +
  section('Sensors', sensorBlock ? `<div class="probes vital-sensors">${sensorBlock}</div>` : '', '', 'No sensors reporting.') +
  section('Docker', docker, containerSelect, 'No container metrics in this range.');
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
const HOST_LIVE_WINDOW = 45;
function hostRowState(row) {
 if (row.reading) {
  const age = clock() - (row.reading.updated ?? 0);
  if (age <= HOST_LIVE_WINDOW) return 'live';
  return row.error ? 'unreachable' : 'stale';
 }
 return row.error ? 'unreachable' : 'connecting';
}
function hostStatusMeta(state) {
 if (state === 'live') return ['Live', 'good'];
 if (state === 'stale') return ['Stale', 'warn'];
 if (state === 'connecting') return ['Connecting', 'warn'];
 return ['Unreachable', 'bad'];
}
function demoHostRows(selectedReading) {
 const active = typeof demoHostId !== 'undefined' ? demoHostId : 'demo-1';
 const now = Math.floor(clock());
 const gpus1 = [0, 1, 2].map(id => ({id: String(id), name: 'RTX 4090', u: 64 - 11 * id, mu: 12000, mt: 24576, p: 220 - 17 * id, temp: 66 - id}));
 const gpus2 = [
  {id: '0', name: 'RTX 3090', u: 97, mu: 9216, mt: 24576, p: 342, temp: 88, hotspot_temp: 98, memory_temp: 94},
  {id: '1', name: 'RTX 3090', u: 91, mu: 9216, mt: 24576, p: 318, temp: 84, hotspot_temp: 94, memory_temp: 90},
  {id: '2', name: 'RTX 3090', u: 88, mu: 9216, mt: 24576, p: 301, temp: 80, hotspot_temp: 90, memory_temp: 86},
  {id: '3', name: 'RTX 3090', u: 62, mu: 9216, mt: 24576, p: 205, temp: 71, hotspot_temp: 81, memory_temp: 77},
 ];
 const r1 = active === 'demo-1' ? selectedReading : {updated: now - 2, stats: {cpu: 28.2, mp: 54, dp: 35, d: 500, du: 175}, gpus: gpus1};
 const r2 = active === 'demo-2' ? selectedReading : {updated: now - 4, stats: {cpu: 71, mp: 64.2, dp: 58, d: 1000, du: 580}, gpus: gpus2};
 return [
  {id: 'demo-1', name: 'sample-host', address: '192.168.1.10:9455', selected: active === 'demo-1', reading: r1, error: ''},
  {id: 'demo-2', name: 'sample-rig-2', address: '192.168.1.11:9455', selected: active === 'demo-2', reading: r2, error: ''},
  {id: 'demo-3', name: 'sample-edge', address: '192.168.1.12:9455', selected: active === 'demo-3', reading: null, error: 'The agent did not respond.'},
 ];
}
function hostRows() {
 const selectedReading = preview ? example() : hub && latestTick ? {...hub, ...latestTick, warning: hub.warning} : hub;
 if (preview) return demoHostRows(selectedReading);
 const list = typeof hosts !== 'undefined' ? hosts : [];
 const peers = typeof fleetRows !== 'undefined' ? fleetRows : [];
 return list.map(h => {
  const addr = h.ip + ':' + h.port;
  const fallback = h.name || addr;
  if (h.id === selectedHost) {
   return {id: h.id, name: selectedReading?.name || fallback, address: addr, selected: true,
    reading: selectedReading, error: hubError || selectedReading?.warning || ''};
  }
  const peer = peers.find(r => r.id === h.id);
  return {id: h.id, name: peer?.name || fallback, address: addr, selected: false,
   reading: peer?.reading || null, error: peer?.error || ''};
 });
}
function hostPillSummary(row) {
 const r = row.reading, st = hostRowState(row);
 if (!r) return hostStatusMeta(st)[0];
 const gpus = r.gpus || (r.stats && r.stats.gpus) || [];
 if (gpus.length) {
  const temps = gpus.map(g => g.temp).filter(Number.isFinite);
  const label = gpus.length + ' GPU' + (gpus.length === 1 ? '' : 's');
  return temps.length ? label + ' · ' + Math.round(Math.max(...temps)) + '°C' : label;
 }
 const cpu = r.stats ? r.stats.cpu : null;
 return Number.isFinite(cpu) ? 'CPU ' + Math.round(cpu) + '%' : '';
}
function hostSwitcherBar() {
 const list = typeof hostRows === 'function' ? hostRows() : [];
 if (list.length <= 1) return '';
 const active = list.find(h => h.selected) || list[0];
 const [aLabel, aClass] = hostStatusMeta(hostRowState(active));
 const open = typeof hostPickerOpen !== 'undefined' && hostPickerOpen;
 const q = (typeof hostSearchQuery !== 'undefined' ? hostSearchQuery : '').trim().toLowerCase();
 const rows = list.map(h => {
  const st = hostRowState(h), [stLabel, stClass] = hostStatusMeta(st);
  const tip = h.error ? `${h.address} · ${h.error}` : `${h.address} · ${stLabel}`;
  const detail = hostPillSummary(h);
  const search = (h.name + ' ' + h.address).toLowerCase();
  const match = !q || search.includes(q);
  const check = h.selected ? '<svg class="hostOptCheck" width="13" height="13" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.4" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M20 6L9 17l-5-5"/></svg>' : '';
  return `<button type="button" class="hostOption" data-switch-host="${esc(h.id)}" data-host-search="${esc(search)}" aria-selected="${h.selected}" title="${esc(tip)}"${match ? '' : ' hidden'}><i class="dot ${stClass}"></i><span class="hostOptMeta"><b>${esc(h.name)}</b><small>${esc(h.address)}</small></span>${detail ? `<span class="hostOptDet">${esc(detail)}</span>` : ''}${check}</button>`;
 }).join('');
 const anyMatch = list.some(h => !q || (h.name + ' ' + h.address).toLowerCase().includes(q));
 return `<div class="hostPicker">
  <button type="button" class="hostPickerBtn" id="hostPickerBtn" aria-haspopup="listbox" aria-expanded="${open}" title="${esc('Switch host (' + list.length + ' saved)')}">
   <i class="dot ${aClass}"></i><span class="hostPickerName">${esc(active.name)}</span><span class="hostPickerCount">${list.length}</span>
   <svg class="hostPickerChev" width="11" height="11" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M7 15l5 5 5-5M7 9l5-5 5 5"/></svg>
  </button>
  <div class="hostPopover" id="hostPopover" role="listbox" aria-label="Switch host"${open ? '' : ' hidden'}>
   <div class="hostSearchWrap"><input id="hostSearch" type="search" placeholder="Search hosts…" aria-label="Search hosts" value="${esc(typeof hostSearchQuery !== 'undefined' ? hostSearchQuery : '')}"></div>
   <div class="hostList">${rows}<div class="hostEmpty"${anyMatch ? ' hidden' : ''}>No hosts match this filter.</div></div>
  </div>
 </div>`;
}
function drawHostsPanel() {
 const panel = $('#hostsPanel');
 if (!panel) return;
 const items = hostRows();
 if (items.length <= 1) { panel.hidden = true; panel.innerHTML = ''; return; }
 panel.hidden = false;
 const rowsHtml = items.map(row => {
  const st = hostRowState(row);
  const [stLabel, stClass] = hostStatusMeta(st);
  const r = row.reading, s = r?.stats || r?.point || {}, gpus = r?.gpus || s.gpus || [];
  const loads = gpus.map(g => g.u).filter(Number.isFinite);
  const temps = gpus.map(g => g.temp).filter(Number.isFinite);
  const powers = gpus.map(g => g.p).filter(Number.isFinite);
  const updated = r?.updated ? new Date(r.updated * 1000).toLocaleTimeString([], {hour: 'numeric', minute: '2-digit'}) : '—';
  const check = row.selected ? '<svg class="hostCheck" width="13" height="13" viewBox="0 0 24 24" fill="currentColor" aria-hidden="true"><path d="M12 2a10 10 0 1 0 10 10A10 10 0 0 0 12 2zm-1.1 14.2-3.6-3.6 1.4-1.4 2.2 2.2 4.9-4.9 1.4 1.4z"/></svg>' : '';
  return `<tr data-open-host="${esc(row.id)}" tabindex="0" aria-label="${esc(row.name + ', ' + stLabel + '. Open vitals')}">
   <td><div class="hostCell"><strong>${esc(row.name)}${check}</strong><small>${esc(row.address)}</small></div></td>
   <td><span class="tag ${stClass}" title="${esc(row.error || '')}">${esc(stLabel)}</span></td>
   <td class="n">${percent(s.cpu)}</td>
   <td class="n">${percent(s.mp)}</td>
   <td class="n">${loads.length ? percent(Math.max(...loads)) : '—'}</td>
   <td class="n">${temps.length ? degrees(Math.max(...temps)) : '—'}</td>
   <td class="n">${powers.length ? watts(powers.reduce((a, b) => a + b, 0)) : '—'}</td>
   <td class="n">${percent(s.dp)}</td>
   <td class="n upd">${esc(updated)}</td>
  </tr>`;
 }).join('');
 updateReadings(panel, `<div class="vhead"><div class="l">${icon('server', 17)}<h2>Hosts</h2><span class="host">${items.length} saved</span></div></div>
  <div class="hostsScroll"><table class="hostsTable"><thead><tr>
   <th scope="col">Host</th><th scope="col">Status</th><th scope="col" class="n">CPU</th><th scope="col" class="n">RAM</th><th scope="col" class="n">GPU</th><th scope="col" class="n">GPU temp</th><th scope="col" class="n">Power</th><th scope="col" class="n">Root disk</th><th scope="col" class="n">Updated</th>
  </tr></thead><tbody>${rowsHtml}</tbody></table></div>`);
}
async function fetchFleet() {
 if (preview || (typeof hosts !== 'undefined' && hosts.length <= 1)) {
  if (typeof fleetRows !== 'undefined') fleetRows = [];
  drawHostsPanel();
  if (typeof evaluateFleetAlerts === 'function') evaluateFleetAlerts();
  return;
 }
 try {
  const res = await fetch('/api/hub/fleet', {signal: AbortSignal.timeout(15000)});
  const info = await res.json();
  if (res.ok && Array.isArray(info.hosts)) {
   fleetRows = info.hosts;
   drawHostsPanel();
   if (typeof evaluateFleetAlerts === 'function') evaluateFleetAlerts();
  }
 } catch {}
}
function syncFleetTimer() {
 if (!preview && typeof hosts !== 'undefined' && hosts.length > 1) {
  if (!fleetTimer) {
   fetchFleet();
   fleetTimer = setInterval(() => { if (!document.hidden && !preview && hosts.length > 1) fetchFleet(); }, 15000);
  }
 } else {
  clearInterval(fleetTimer);
  fleetTimer = null;
  if (typeof fleetRows !== 'undefined') fleetRows = [];
 }
}
function updateHostAlerts() {
 const selected = hosts.find(host => host.id === selectedHost);
 const reading = preview ? example() : hub && latestTick ? {...hub, ...latestTick, warning: hub.warning} : hub;
 const point = reading ? (reading.point || reading.stats || {}) : null;
 const gpus = reading ? ((!preview && (latestTick?.gpus || latestTick?.point?.gpus)) || reading.gpus || point.gpus || []) : [];
 const temps = gpus.map(g => g.temp).filter(Number.isFinite);
 lastVitals = reading ? {host: reading.name || selected?.name || '', cpu: point.cpu, ram: point.mp, disk: point.dp,
  gpuTemp: temps.length ? Math.max(...temps) : null, gpus} : null;
 if (typeof evaluateAlerts === 'function') evaluateAlerts();
 if (typeof evaluateFleetAlerts === 'function') evaluateFleetAlerts();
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
 const host = reading?.name ?? (preview ? (demoHostId === 'demo-3' ? 'sample-edge' : demoHostId === 'demo-2' ? 'sample-rig-2' : 'Sample host') : selected?.name) ?? 'Host vitals';
 const warning = (preview && demoHostId === 'demo-3' ? 'The agent did not respond.' : '') || hubError || (status === 'Stale' ? 'Showing the last reported readings.' : reading?.warning);
 const switcherBar = typeof hostSwitcherBar === 'function' ? hostSwitcherBar() : '';
 const action = `<button data-hub="connect">${savedHost || hub ? 'Add or update host' : 'Connect host'}</button>`;
 const point = reading ? (reading.point || reading.stats || {}) : null;
 const gpus = reading ? (reading.gpus || point.gpus || []) : [];
 updateHostAlerts();
 if (mini) {
  const s = point || {};
  const loads = gpus.map(g => g.u).filter(Number.isFinite);
  const temps = gpus.map(g => g.temp).filter(Number.isFinite);
  const powers = gpus.map(g => g.p).filter(Number.isFinite);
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
      <div class="gtable"><span class="h">Device</span><span class="h n">Utilization</span><span class="h n">VRAM</span><span class="h n">Temperature</span><span class="h n">Hotspot</span><span class="h n">Memory temp</span><span class="h n" title="GPU hotspot minus core temperature">Delta</span><span class="h n">Power</span>
      ${ordered.map(g => `<span>${esc(gpuName(g))}</span><span class="n">${percent(g.u)}</span><span class="n">${g.mt && Number.isFinite(g.mu) ? fmt(g.mu / 1024) + ' / ' + vitalsCapacity(g.mt / 1024) : '—'}</span><span class="n">${degrees(g.temp)}</span><span class="n">${degrees(g.hotspot_temp)}</span><span class="n">${degrees(g.memory_temp)}</span><span class="n">${degrees(Number.isFinite(g.hotspot_temp) && Number.isFinite(g.temp) ? g.hotspot_temp - g.temp : null)}</span><span class="n">${watts(g.p)}</span>`).join('')}
      </div></div>`;
  }
  updateReadings(mini, `<div class="vhead"><div class="l">${icon('vitals', 17)}<h2>System vitals</h2>${reading ? `<span class="host">${esc(host)}</span>` : ''}</div>
    <div class="acts">${label}${reading ? '<button data-goto="vitals">View vitals</button>' : action}</div></div>
    ${warning ? `<p class="warning">${esc(warning)}</p>` : ''}
    ${reading ? `<div class="vtiles">${tiles}</div>${gpuRows}` : '<p class="hint">Connect a Linux host to see system and GPU readings.</p>'}`);
  if (typeof drawHostsPanel === 'function') drawHostsPanel();
  return;
 }
 $('#mode').innerHTML = label;
 $('#time').textContent = reading ? timeText(reading.updated) : '';
 $('#notice').innerHTML = warning ? '<div>' + esc(warning) + '</div>' : '';
 const retry = savedHost && !hub ? '<button data-hub="view">Retry</button>' : '';
 const forget = hub || savedHost ? '<button data-hub="disconnect">Forget this host</button>' : '';
 updateReadings(box, `<div class="row hubbar"><div><strong>${esc(host)}</strong>${
  hub ? `<small>${esc(hostLabel(hub.source) + ' · ' + hub.ip + ':' + hub.port)}</small>` : preview ? `<small>${esc('Sample data · ' + (demoHostId === 'demo-3' ? '192.168.1.12:9455' : demoHostId === 'demo-2' ? '192.168.1.11:9455' : '192.168.1.10:9455'))}</small>` : ''}</div>
  <div class="actions">${switcherBar}${retry}${action}${forget}</div></div>` +
  (reading ? vitalBody(reading) : '<div class="standby"><h2>Connect a host</h2><p>Connect the Vast Monitor agent to see hardware telemetry.</p><button data-hub="preview">Preview sample readings</button></div>') +
  (preview ? '<button data-hub="end">Close sample readings</button>' : ''));
 for (const [selector, value] of [['#gpuFilter', gpuFilter], ['#containerFilter', containerFilter]]) {
  const control = $(selector);
  if (control) {
   control.value = [...control.options].some(option => option.value === value) ? value : '';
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
 if (switching) { hubSwitching = true; stopFeed(); }
 if (page === 'controls') drawControls();
 hubSubmit.disabled = true;
 $('#hubProblem').textContent = '';
 try {
  const body = {};
  if (action === 'connect') {
   Object.assign(body, {source: 'agent', ip: $('#hubIP').value.trim(), port: $('#hubPort').valueAsNumber});
   if (!identifiedHost) {
    identifiedHost = await postHub('discover', body);
    $('#hostID').textContent = identifiedHost.hostID;
    $('#hostConfirm').hidden = false;
    $('#hubIP').readOnly = $('#hubPort').readOnly = true;
    hubSubmit.textContent = 'Code matches';
    return;
   }
   body.fingerprint = identifiedHost.fingerprint;
   body.password = $('#agentPass').value;
   hubSubmit.textContent = 'Connecting…';
  } else if (action === 'select') {
   body.id = id;
  }
  const result = await postHub(action, body);
  if (action !== 'view' || !result.connected || selectedHost !== result.selected) {
   clearReadings();
   if (typeof clearHostAlertState === 'function') clearHostAlertState();
  }
  hub = result.connected ? result : null;
  ctrlFetched = 0;
  hosts = result.hosts || [];
  selectedHost = result.selected || null;
  savedHost = !!result.saved;
  hubError = hub ? '' : result.warning || (result.expired ? 'Session expired. Connect again.' : '');
  if (hub || action !== 'view') preview = false;
  if (typeof syncFleetTimer === 'function') syncFleetTimer();
  updateHostAlerts();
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
  watchFeed();
  hubSubmit.disabled = false;
  if (!identifiedHost) hubSubmit.textContent = 'Connect host';
  ctrlRefreshViews();
 }
}
function resetIdentity() {
 identifiedHost = null;
 $('#hostConfirm').hidden = true;
 $('#hubIP').readOnly = $('#hubPort').readOnly = false;
}
login.onclose = () => { loginForm.reset(); resetIdentity(); };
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
 const pickerBtn = event.target.closest('#hostPickerBtn');
 if (pickerBtn) {
  hostPickerOpen = !hostPickerOpen;
  hostSearchQuery = '';
  const pop = $('#hostPopover');
  if (pop) {
   pop.hidden = !hostPickerOpen;
   pickerBtn.setAttribute('aria-expanded', String(hostPickerOpen));
   if (hostPickerOpen) {
    const input = $('#hostSearch');
    if (input) { input.value = ''; input.focus(); }
    pop.querySelectorAll('.hostOption').forEach(el => { el.hidden = false; });
    const emptyEl = pop.querySelector('.hostEmpty');
    if (emptyEl) emptyEl.hidden = true;
   }
  }
  return;
 }
 const switchHost = event.target.closest('[data-switch-host]');
 if (switchHost && !hubBusy) {
  hostPickerOpen = false;
  hostSearchQuery = '';
  const id = switchHost.dataset.switchHost;
  if (preview) {
   if (id && id !== demoHostId) { demoHostId = id; ctrlReset(); }
   ctrlRefreshViews();
  } else if (id && id !== selectedHost) {
   hubRequest('select', id);
  } else {
   ctrlRefreshViews();
  }
  return;
 }
 const openHost = event.target.closest('[data-open-host]');
 if (openHost) {
  const id = openHost.dataset.openHost;
  (async () => {
   if (preview && id) { demoHostId = id; ctrlReset(); ctrlRefreshViews(); }
   else if (!preview && id && id !== selectedHost) await hubRequest('select', id);
   location.hash = 'vitals';
  })();
  return;
 }
 const containerRow = event.target.closest('[data-container-row]');
 if (containerRow) { containerFilter = containerRow.dataset.containerRow; drawVitals(); return; }
 const action = event.target.closest('[data-hub]')?.dataset.hub;
 if (!action || hubBusy) return;
 if (action === 'connect') {
  $('#hubProblem').textContent = '';
  const current = hosts.find(h => h.id === selectedHost) || hub;
  $('#hubIP').value = current?.ip || '';
  $('#hubPort').value = current?.port || 9455;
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
 if (event.target.id === 'gpuFilter') { gpuFilter = event.target.value; drawVitals(); }
 if (event.target.id === 'containerFilter') { containerFilter = event.target.value; drawVitals(); }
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
 const hostSearch = event.target.closest?.('#hostSearch');
 if (hostSearch) {
  hostSearchQuery = hostSearch.value;
  const q = hostSearchQuery.trim().toLowerCase();
  let visible = 0;
  document.querySelectorAll('#hostPopover .hostOption').forEach(row => {
   const match = !q || (row.dataset.hostSearch || '').includes(q);
   row.hidden = !match;
   if (match) visible++;
  });
  const blank = document.querySelector('#hostPopover .hostEmpty');
  if (blank) blank.hidden = visible > 0;
  return;
 }
 const queryBox = event.target.closest?.('#containerQuery');
 if (queryBox) {
  containerQuery = queryBox.value;
  const q = containerQuery.trim().toLowerCase();
  let visible = 0;
  document.querySelectorAll('#vitalContainers tbody tr[data-container-row]').forEach(row => {
   const match = !q || row.dataset.search.includes(q);
   row.hidden = !match;
   if (match) visible++;
  });
  const blank = document.querySelector('#vitalContainers .c-empty');
  if (blank) blank.hidden = visible > 0;
  return;
 }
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
 const gpuRange = event.target.closest?.('[data-gpu-fan-range]');
 if (gpuRange) {
  const value = Number(gpuRange.value);
  ctrlFanDraft['gpu' + gpuRange.dataset.gpuFanRange] = value;
  const readout = gpuRange.closest('.ctrl-row')?.querySelector('.ctrl-val');
  if (readout) readout.textContent = Math.round(value) + ' %';
 }
});
$('#page').addEventListener('pointerdown', event => {
 if (event.target.closest?.('.ctrl-range')) ctrlDragging = true;
});
const ctrlRelease = () => { if (ctrlDragging) { ctrlDragging = false; ctrlRefreshViews(); } };
document.addEventListener('pointerup', ctrlRelease);
document.addEventListener('pointercancel', ctrlRelease);
document.addEventListener('click', event => {
 if (hostPickerOpen && !event.target.closest?.('.hostPicker')) {
  hostPickerOpen = false;
  const pop = $('#hostPopover'), btn = $('#hostPickerBtn');
  if (pop) pop.hidden = true;
  if (btn) btn.setAttribute('aria-expanded', 'false');
 }
});
document.addEventListener('keydown', event => {
 if (event.key === 'Escape' && hostPickerOpen) {
  hostPickerOpen = false;
  const pop = $('#hostPopover'), btn = $('#hostPickerBtn');
  if (pop) pop.hidden = true;
  if (btn) btn.setAttribute('aria-expanded', 'false');
 }
});
hubRequest();
setInterval(() => { if (!login.open && (hub || savedHost) && !hubBusy) hubRequest(); }, 60000);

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
