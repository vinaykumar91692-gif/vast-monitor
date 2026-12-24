const {test} = require('node:test');
const assert = require('node:assert/strict');
const vm = require('node:vm');
const fs = require('node:fs');
const path = require('node:path');
const vitals = fs.readFileSync(path.join(__dirname, 'vitals.js'), 'utf8');
const app = fs.readFileSync(path.join(__dirname, 'app.js'), 'utf8');

function fixture() {
 const ctx = vm.createContext({console, Date, Math, Number, Map, Set, document: {hidden:false},
  $: () => null, esc: x => String(x ?? ''), empty: x => x, icon: () => '', preview: true, ticks: [], chartRange: 3600,
  gpuFilter: '', containerFilter: '', containerQuery: '', palette: ['red'], clock: () => 1000,
  settings: {enabled:true, gpuTemp:85, gpuHotspot:100, gpuMemoryTemp:100, cpu:95, ram:95, disk:95, cooldownHours:6},
  rows: [], page:'settings', lastVitals: null, notified: {}, notifyPrimed: true, window: {Notification: true},
  Notification: class { static permission = 'granted'; constructor(title, opts) { ctx.messages.push(opts.body); } }, messages: []});
 vm.runInContext('if (!Array.prototype.toSorted) Array.prototype.toSorted = function(fn){return [...this].sort(fn)};', ctx);
 vm.runInContext(vitals.slice(vitals.indexOf('const fmt ='), vitals.indexOf('const hostLabel =')) + '\n' +
  vitals.slice(vitals.indexOf('const gpuOrder ='), vitals.indexOf('/* GPU power')) + '\n' +
  vitals.slice(vitals.indexOf('function series('), vitals.indexOf('function ctrlReset')) + '\n' +
  vitals.slice(vitals.indexOf('function vitalBody('), vitals.indexOf('function updateReadings')), ctx);
 vm.runInContext(app.slice(app.indexOf('function thermalAlerts()'), app.indexOf('function alertsPage()')) + '\n' + app.slice(app.indexOf('function evaluateAlerts()'), app.indexOf("document.addEventListener('click', () => { if ('Notification'")), ctx);
 return ctx;
}

test('readings and charts show optional deep temperatures and core delta', () => {
 const c = fixture();
 const html = vm.runInContext(`vitalBody({updated:1000, stats:{}, gpus:[{id:'0',name:'GPU',temp:70,hotspot_temp:90,memory_temp:98},{id:'1',name:'GPU'}],history:[{time:1000,gpus:[{id:'0',name:'GPU',temp:70,hotspot_temp:90,memory_temp:98}]}]})`, c);
 for (const text of ['Hotspot','Memory temp','Delta','90.0 °C','98.0 °C','20.0 °C','GPU hotspot','GPU memory temperature','—']) assert.ok(html.includes(text), text);
});

test('both GPU table Delta headers explain the temperature difference', () => {
 const c = fixture();
 const reading = {updated:1000, stats:{}, gpus:[{id:'0',name:'GPU',temp:70,hotspot_temp:90}]};
 c.reading = reading;
 const vitalsHtml = vm.runInContext('gpuTable(reading)', c);
 Object.assign(c, {watchFeed:()=>{}, ctrlDragging:false, hosts:[], selectedHost:null, preview:false,
  hub:reading, latestTick:null, hubError:'', savedHost:false, liveFresh:()=>true, icon:()=>'', updateReadings:(_, html)=>{c.miniHtml = html;}});
 c.$ = selector => selector === '#miniVitals' ? {} : null;
 vm.runInContext(vitals.slice(vitals.indexOf('function updateHostAlerts('), vitals.indexOf('async function postHub(')), c);
 vm.runInContext('drawVitals()', c);
 for (const html of [vitalsHtml, c.miniHtml]) assert.match(html, /title="GPU hotspot minus core temperature"[^>]*>Delta</);
});

test('Overview GPU table keeps cells on one line and scrolls horizontally', () => {
 const css = fs.readFileSync(path.join(__dirname, 'style.css'), 'utf8');
 assert.match(css, /\.gtable\s*\{[^}]*overflow-x\s*:\s*auto/);
 assert.match(css, /\.gtable(?:\s*>\s*span|\s*\{)[^{]*\{?[^}]*white-space\s*:\s*nowrap/);
});

test('per-GPU thermal alerts are independent, stable on reorder, and ignore old switches', () => {
 const c = fixture();
 vm.runInContext(`settings.gpuHotspotEnabled=false; settings.gpuMemoryTempEnabled=false;
  lastVitals={host:'Fixture', gpus:[{id:'0',hotspot_temp:101,memory_temp:102},{id:'amd-0000:03:00.0',hotspot_temp:103}, {id:'2'}]}; evaluateAlerts()`, c);
 assert.equal(c.messages.length, 3);
 assert.match(c.messages[0], /GPU 0.*hotspot/i);
 assert.match(c.messages[1], /GPU 0.*memory/i);
 assert.match(c.messages[2], /GPU amd-0000:03:00.0.*hotspot/i);
 vm.runInContext(`lastVitals.gpus.reverse(); evaluateAlerts()`, c);
 assert.equal(c.messages.length, 3, 'reordering does not repeat alerts');
 vm.runInContext(`lastVitals.gpus.find(g=>g.id==='0').hotspot_temp=null; evaluateAlerts(); lastVitals.gpus.find(g=>g.id==='0').hotspot_temp=104; evaluateAlerts()`, c);
 assert.equal(c.messages.length, 4, 'only recovered sensor re-alerts');
 assert.match(c.messages[3], /GPU 0.*hotspot/i);
});

test('drawVitals forwards current GPU identities and readings to alerts', () => {
 const c = fixture();
 Object.assign(c, {watchFeed: () => {}, ctrlDragging:false, hosts:[], selectedHost:null, preview:false,
  hub:{name:'Fixture', stats:{cpu:10}, gpus:[{id:'0', name:'NVIDIA', hotspot_temp:101},{id:'amd-0000:03:00.0', name:'AMD', memory_temp:102}]},
  latestTick:null, hubError:'', savedHost:false, liveFresh:()=>true, icon:()=>'', updateReadings:()=>{}});
 c.$ = selector => selector === '#miniVitals' ? {} : null;
 vm.runInContext(vitals.slice(vitals.indexOf('function updateHostAlerts('), vitals.indexOf('async function postHub(')), c);
 vm.runInContext('drawVitals()', c);
 assert.equal(c.messages.length, 2);
 assert.match(c.messages[0], /GPU 0.*hotspot/);
 assert.match(c.messages[1], /GPU amd-0000:03:00.0.*memory/);
});

test('vitals combines cache with RAM and retains the All Containers table', () => {
 const c = fixture();
 const points = [0, 1, 2].map(i => ({time: 900 + i, cpu: 30, mp: 40, m: 64, mu: 25, mc: 17,
  d: 500, du: 205, dp: 41, nr: 2.4, ns: 0.18, read: 0.8, write: 0.3, load: [0.6, 0.5, 0.4],
  s: 8, su: 0.4, gpus: [{id: '0', name: 'RTX 4090', u: 80, temp: 66, hotspot_temp: 78, memory_temp: 74, mu: 12000, mt: 24576, p: 300}],
  temps: {'CPU package': 55, 'Motherboard': 36}, fans: {'CPU fan': 1150},
  containers: [{name: 'jupyter', cpu: 12.4, memory: 1600, received: 900000, sent: 40000,
   image: 'jupyter/tensorflow-notebook:latest', status: 'Up 3 hours', health: 'healthy'}]}));
 const reading = {updated: 902, stats: points[2], gpus: points[2].gpus, temps: points[2].temps,
  fans: points[2].fans, containers: points[2].containers, history: points};
 c.reading = reading;
 const html = vm.runInContext('vitalBody(reading)', c);
 for (const text of ['Cache / Buffers', 'Docker CPU', 'Docker memory', 'Docker receive', 'Docker send',
  'All Containers', 'Click on a container to view more information.', 'Filter…', 'Name', 'CPU', 'Memory', 'Net',
  'Health', 'Image', 'Status', 'Updated', 'jupyter/tensorflow-notebook:latest', 'Up 3 hours', 'Healthy', '1.6 GiB', '940.0 KB/s'])
  assert.ok(html.includes(text), text);
 assert.ok(!html.includes('Docker network I/O'));
 assert.ok(!html.includes('Containers reporting'));
 const ramStart = html.indexOf('<h3>RAM usage</h3>');
 const ramCard = html.slice(ramStart, html.indexOf('</article>', ramStart));
 assert.ok(ramCard.includes('<span>Used</span>') && ramCard.includes('Cache / Buffers'), 'RAM chart includes both series');
 assert.equal(html.includes('<h3>Cache / Buffers</h3>'), false, 'no extra card pushes Graphics down');
 assert.ok(html.includes('vital-sensors') && html.includes('CPU package') && html.includes('CPU fan'));
});

test('settings expose only native-parity thermal thresholds', () => {
 const c = fixture();
 c.themesHtml = () => '';
 vm.runInContext(app.slice(app.indexOf('function settingsPage()'), app.indexOf('function versionNewer(')), c);
 const html = vm.runInContext('settingsPage()', c);
 assert.match(html, /Alert when a reported GPU hotspot reaches this temperature\./);
 assert.match(html, /Alert when a reported GPU memory sensor reaches this temperature\./);
 for (const key of ['gpuHotspot','gpuMemoryTemp']) assert.match(html, new RegExp(`data-set="${key}" min="50" max="150"`));
 assert.doesNotMatch(html, /data-toggle="gpu(?:Hotspot|MemoryTemp)Enabled"/);
});
