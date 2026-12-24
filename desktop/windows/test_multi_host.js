const {test} = require('node:test');
const assert = require('node:assert/strict');
const vm = require('node:vm');
const fs = require('node:fs');
const path = require('node:path');

const motion = fs.readFileSync(path.join(__dirname, 'motion.js'), 'utf8');
const app = fs.readFileSync(path.join(__dirname, 'app.js'), 'utf8');
const vitals = fs.readFileSync(path.join(__dirname, 'vitals.js'), 'utf8');

test('classic scripts share one lexical scope without duplicate declarations', () => {
 assert.doesNotThrow(() => new vm.Script(motion + '\n' + app + '\n' + vitals));
});

function buildContext(opts = {}) {
 const hostsPanel = {hidden: true, innerHTML: ''};
 let badge = '';
 const navAlerts = {
  querySelector: () => badge ? {remove: () => { badge = ''; }} : null,
  insertAdjacentHTML: (_w, html) => { badge = html; },
 };
 const messages = [];
 const c = vm.createContext({
  console, Date, Math, Number, Array, Object, Set, Map, JSON, String, Boolean,
  document: {hidden: false},
  $: sel => sel === '#hostsPanel' ? hostsPanel : sel === 'nav a[href="#alerts"]' ? navAlerts : null,
  esc: x => String(x ?? ''),
  empty: x => x,
  icon: () => '',
  preview: opts.preview ?? false,
  ticks: [],
  chartRange: 3600,
  gpuFilter: '',
  containerFilter: '',
  containerQuery: '',
  palette: ['#a', '#b', '#c'],
  hosts: opts.hosts ?? [],
  selectedHost: opts.selectedHost ?? null,
  hub: opts.hub ?? null,
  latestTick: null,
  hubError: opts.hubError ?? '',
  savedHost: false,
  ctrlDragging: false,
  fleetRows: opts.fleetRows ?? [],
  fleetTimer: null,
  settings: {enabled: true, gpuTemp: 85, gpuHotspot: 100, gpuMemoryTemp: 100, cpu: 95, ram: 95, disk: 95, cooldownHours: 6},
  issues: [],
  rows: [],
  page: 'overview',
  lastVitals: null,
  notified: {},
  notifyPrimed: true,
  window: {Notification: true},
  Notification: class { static permission = 'granted'; constructor(_t, o) { messages.push(o.body); } },
  updateReadings: (el, html) => { el.innerHTML = html; },
  hostsPanel,
  messages,
  getBadge: () => badge,
 });
 vm.runInContext('if (!Array.prototype.toSorted) Array.prototype.toSorted = function(fn){return [...this].sort(fn)};', c);
 vm.runInContext(
  vitals.slice(vitals.indexOf('const fmt ='), vitals.indexOf('const hostLabel =')).replace('const clock = () => Date.now() / 1000;', `const clock = () => ${opts.now ?? 2000};`) + '\n' +
  vitals.slice(vitals.indexOf('function example('), vitals.indexOf('function series(')) + '\n' +
  vitals.slice(vitals.indexOf('const HOST_LIVE_WINDOW ='), vitals.indexOf('function updateHostAlerts(')),
  c
 );
 vm.runInContext(
  app.slice(app.indexOf('function thermalAlerts()'), app.indexOf('/* ---------- Machines')) + '\n' +
  app.slice(app.indexOf('let fleetNotifyPrimed = false;'), app.indexOf("document.addEventListener('click', () => { if ('Notification'")),
  c
 );
 vm.runInContext(motion.slice(motion.indexOf('function updateAlertBadge()'), motion.indexOf('function revealPlot()')), c);
 return c;
}

test('demo mode exposes 3 hosts on Overview and GPU at 88°C on Alerts + badge', () => {
 const c = buildContext({preview: true, now: 1735045200});
 vm.runInContext(`
  const s = example();
  drawHostsPanel();
  updateAlertBadge();
 `, c);
 assert.equal(c.hostsPanel.hidden, false);
 assert.ok(c.hostsPanel.innerHTML.includes('3 saved'));
 assert.ok(c.hostsPanel.innerHTML.includes('sample-host'));
 assert.ok(c.hostsPanel.innerHTML.includes('sample-rig-2'));
 assert.ok(c.hostsPanel.innerHTML.includes('sample-edge'));
 assert.ok(c.hostsPanel.innerHTML.includes('1166 W'));
 assert.ok(c.hostsPanel.innerHTML.includes('Unreachable'));

 const alertsHtml = vm.runInContext('alertsPage()', c);
 assert.match(alertsHtml, /sample-rig-2.*GPU at 88°C/);
 assert.match(c.getBadge(), />1<\/b>/);
});

test('hostRowState distinguishes Live, Stale, Unreachable, and Connecting', () => {
 const c = buildContext({now: 1000});
 assert.equal(vm.runInContext("hostRowState({reading:{updated:970}, error:''})", c), 'live');
 assert.equal(vm.runInContext("hostRowState({reading:{updated:900}, error:''})", c), 'stale');
 assert.equal(vm.runInContext("hostRowState({reading:{updated:900}, error:'timeout'})", c), 'unreachable');
 assert.equal(vm.runInContext("hostRowState({reading:null, error:'down'})", c), 'unreachable');
 assert.equal(vm.runInContext("hostRowState({reading:null, error:''})", c), 'connecting');
});

test('fleet notifications prime silently, ignore stale hosts, and re-alert only after clearing', () => {
 const c = buildContext({
  now: 1000,
  hosts: [
   {id: 'a', name: 'A', ip: '10.0.0.1', port: 9455},
   {id: 'b', name: 'B', ip: '10.0.0.2', port: 9455},
  ],
  selectedHost: 'a',
  hub: {name: 'A', updated: 998, stats: {cpu: 10}, gpus: []},
  fleetRows: [{id: 'b', name: 'B', ip: '10.0.0.2', port: 9455, reading: {updated: 995, stats: {cpu: 97}, gpus: []}, error: ''}],
 });
 vm.runInContext('evaluateFleetAlerts()', c);
 assert.equal(c.messages.length, 0, 'first poll primes silently');

 // Stale host does not fire notifications.
 vm.runInContext('fleetRows[0].reading.updated = 900; evaluateFleetAlerts()', c);
 assert.equal(c.messages.length, 0);

 // Fresh host recovering and firing again notifies once.
 vm.runInContext('fleetRows[0].reading = {updated: 999, stats: {cpu: 98}, gpus: []}; evaluateFleetAlerts()', c);
 assert.equal(c.messages.length, 1);
 assert.equal(c.messages[0], 'B: CPU at 98%');

 // Repeated tick within cooldown does not duplicate.
 vm.runInContext('evaluateFleetAlerts()', c);
 assert.equal(c.messages.length, 1);
});

test('Hosts panel stays hidden when only one host is saved', () => {
 const c = buildContext({
  now: 1000,
  hosts: [{id: 'a', name: 'A', ip: '10.0.0.1', port: 9455}],
  selectedHost: 'a',
  hub: {name: 'A', updated: 998, stats: {cpu: 10}, gpus: []},
 });
 vm.runInContext('drawHostsPanel()', c);
 assert.equal(c.hostsPanel.hidden, true);
 assert.equal(c.hostsPanel.innerHTML, '');
});
