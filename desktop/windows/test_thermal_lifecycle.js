const {test} = require('node:test');
const assert = require('node:assert/strict');
const vm = require('node:vm');
const fs = require('node:fs');
const path = require('node:path');
const vitals = fs.readFileSync(path.join(__dirname, 'vitals.js'), 'utf8');
const app = fs.readFileSync(path.join(__dirname, 'app.js'), 'utf8');

test('hidden settings page keeps one feed and evaluates host samples without vitals DOM', () => {
 const clients = [], messages = [];
 const c = vm.createContext({console, Date, Math, Number, JSON, document:{hidden:true}, page:'settings',
  hub:{name:'Host A',gpus:[]}, hubSwitching:false, preview:false, stream:null, retryAt:0, streamStarted:0, latestTick:null, ticks:[],
  lastVitals:null, hosts:[], selectedHost:null, ctrlDragging:false, $:()=>null,
  EventSource: class { constructor(){clients.push(this)} close(){this.closed=true} },
  evaluateAlerts:()=>messages.push(c.lastVitals)});
 vm.runInContext(vitals.slice(vitals.indexOf('function stopFeed()'), vitals.indexOf("document.addEventListener('visibilitychange'")), c);
 vm.runInContext(vitals.slice(vitals.indexOf('function updateHostAlerts('), vitals.indexOf('async function postHub(')), c);
 for (const page of ['overview','machines','vitals','controls','earnings','alerts','settings']) {
  c.page = page;
  vm.runInContext('watchFeed()', c);
 }
 assert.equal(clients.length, 1);
 clients[0].onmessage({data:JSON.stringify({updated:1000,point:{time:1000,gpus:[{id:'1',hotspot_temp:110}]}})});
 assert.equal(messages.at(-1).gpus[0].hotspot_temp, 110);
});

test('active per-GPU thermal alerts appear on Alerts page even when notifications are disabled', () => {
 const c = vm.createContext({Number, Math, settings:{enabled:false,gpuHotspot:100,gpuMemoryTemp:100},
  lastVitals:{host:'Rig',gpus:[{id:'A',hotspot_temp:101,memory_temp:102},{id:'B',hotspot_temp:103}]},
  issues:[], rows:[], icon:()=>'', esc:x=>String(x)});
 vm.runInContext(app.slice(app.indexOf('function thermalAlerts()'), app.indexOf('/* ---------- Machines')), c);
 const html = vm.runInContext('alertsPage()', c);
 assert.match(html, /GPU A.*hotspot/);
 assert.match(html, /GPU A.*memory/);
 assert.match(html, /GPU B.*hotspot/);
});

test('badge follows thermal conditions and clears on recovery', () => {
 let badge = '';
 const el = {querySelector:()=> badge ? {remove:()=>{badge=''}} : null, insertAdjacentHTML:(_where, html)=>{badge=html}};
 const c = vm.createContext({Number, settings:{gpuHotspot:100,gpuMemoryTemp:100},
  lastVitals:{host:'Rig',gpus:[{id:'0',hotspot_temp:105},{id:'1',memory_temp:101}]}, issues:[{}], $:()=>el});
 vm.runInContext(app.slice(app.indexOf('function thermalAlerts()'), app.indexOf('function alertsPage()')), c);
 const motion = fs.readFileSync(path.join(__dirname, 'motion.js'), 'utf8');
 vm.runInContext(motion.slice(motion.indexOf('function updateAlertBadge()'), motion.indexOf('function revealPlot()')), c);
 vm.runInContext('updateAlertBadge()', c); assert.match(badge, />3<\/b>/);
 vm.runInContext('lastVitals=null; updateAlertBadge()', c); assert.match(badge, />1<\/b>/);
});

test('host switch closes old stream, ignores late samples, and starts exactly one new stream', async () => {
 const clients = [], reports = [], elements = {'#hubProblem':{textContent:''}};
 let resolve;
 const c = vm.createContext({console, Date, Math, Number, JSON, TypeError, document:{hidden:true}, page:'settings',
  hub:{name:'A'}, hubBusy:false, hubSwitching:false, hubError:'', preview:false, stream:null, retryAt:0, streamStarted:0,
  latestTick:null, ticks:[], hosts:[], selectedHost:'a', savedHost:true, ctrlDragging:false, chartRange:60, identifiedHost:null,
  lastVitals:null, hubSubmit:{}, login:{close(){}}, $:s=>elements[s] || null, ctrlReset:()=>{}, ctrlRefreshViews:()=>{},
  clearHostAlertState:()=>{}, evaluateAlerts:()=>reports.push(c.lastVitals),
  EventSource:class {constructor(){clients.push(this)} close(){this.closed=true}},
  postHub:()=>new Promise(r=>resolve=r)});
 vm.runInContext(vitals.slice(vitals.indexOf('function stopFeed()'), vitals.indexOf("document.addEventListener('visibilitychange'")) + '\n' +
  vitals.slice(vitals.indexOf('function updateHostAlerts('), vitals.indexOf('async function postHub(')) + '\n' +
  vitals.slice(vitals.indexOf('async function hubRequest('), vitals.indexOf('function resetIdentity(')), c);
 vm.runInContext('watchFeed()', c);
 const pending = vm.runInContext("hubRequest('select','b')", c);
 assert.equal(clients[0].closed, true);
 clients[0].onmessage({data:JSON.stringify({updated:1000,point:{time:1000,gpus:[{id:'old',hotspot_temp:120}]}})});
 assert.equal(reports.length, 0);
 resolve({connected:true,selected:'b',name:'B',gpus:[{id:'new',memory_temp:110}],hosts:[]});
 await pending;
 assert.equal(clients.length, 2);
 assert.equal(c.lastVitals.gpus[0].id, 'new');
 vm.runInContext('watchFeed()', c); assert.equal(clients.length, 2);
 vm.runInContext('hub=null; watchFeed()', c);
 assert.equal(clients[1].closed, true, 'disconnect closes the active feed');
});
