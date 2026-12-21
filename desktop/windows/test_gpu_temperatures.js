const {test} = require('node:test');
const assert = require('node:assert/strict');
const vm = require('node:vm');
const fs = require('node:fs');
const path = require('node:path');
const vitals = fs.readFileSync(path.join(__dirname, 'vitals.js'), 'utf8');
const app = fs.readFileSync(path.join(__dirname, 'app.js'), 'utf8');

function fixture() {
 const ctx = vm.createContext({console, Date, Math, Number, Map, Set, document: {hidden:false},
  $: () => null, esc: x => String(x ?? ''), empty: x => x, preview: true, ticks: [], chartRange: 3600,
  gpuFilter: '', containerFilter: '', palette: ['red'], clock: () => 1000,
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
