const {test} = require('node:test');
const assert = require('node:assert/strict');
const vm = require('node:vm');
const fs = require('node:fs');
const path = require('node:path');
const source = fs.readFileSync(path.join(__dirname, 'vitals.js'), 'utf8');

test('Docker notices distinguish unavailable and empty samples without trusting raw text', () => {
 const ctx = vm.createContext({console, Date, Math, Number, Map, Set, document:{hidden:false},
  $:()=>null, esc:x=>String(x ?? ''), icon:()=>'', preview:true, ticks:[], chartRange:3600,
  gpuFilter:'', containerFilter:'', containerQuery:'', palette:['red'], clock:()=>1000});
 vm.runInContext('if (!Array.prototype.toSorted) Array.prototype.toSorted = function(fn){return [...this].sort(fn)};', ctx);
 vm.runInContext(source.slice(source.indexOf('const fmt ='), source.indexOf('const hostLabel =')) + '\n' +
  source.slice(source.indexOf('const gpuOrder ='), source.indexOf('/* GPU power')) + '\n' +
  source.slice(source.indexOf('function series('), source.indexOf('function ctrlReset')) + '\n' +
  source.slice(source.indexOf('function vitalBody('), source.indexOf('function updateReadings')), ctx);
 for (const [status, expected] of [['disabled','collection is disabled'], ['failed','collection failed'],
  ['starting','Waiting for the first Docker reading'], ['ok','No running containers']]) {
  ctx.reading = {updated:1000, stats:{}, gpus:[], containers:[], history:[], dockerStatus:status};
  assert.ok(vm.runInContext('vitalBody(reading)', ctx).includes(expected), status);
 }
 ctx.reading.dockerStatus = 'ok';
 ctx.reading.dockerMetadataStatus = 'failed';
 assert.ok(vm.runInContext('vitalBody(reading)', ctx).includes('Docker container metadata could not be collected'));
 ctx.reading.dockerMetadataStatus = '<secret>';
 assert.ok(!vm.runInContext('vitalBody(reading)', ctx).includes('<secret>'));
 ctx.reading.dockerStatus = '<secret>';
 assert.ok(!vm.runInContext('vitalBody(reading)', ctx).includes('<secret>'));
});
