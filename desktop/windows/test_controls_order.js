// Run with: node --test desktop/windows/test_controls_order.js
const {test} = require('node:test');
const assert = require('node:assert/strict');
const vm = require('node:vm');
const fs = require('node:fs');
const path = require('node:path');

const source = fs.readFileSync(path.join(__dirname, 'vitals.js'), 'utf8');
// Use the real Controls functions without booting the account and chart UI.
const controls = source.slice(source.indexOf('let ctrlPower ='), source.indexOf('\nfunction stopFeed')) + '\n'
    + source.slice(source.indexOf('function ctrlReset'), source.indexOf('\nfunction ctrlPowerCard'));

function fixture() {
    const pending = [];
    const state = vm.createContext({
        preview: false, hubBusy: false, hubSwitching: false, hub: {source: 'agent', ip: '192.0.2.10', port: 9455}, $: () => null,
        esc: value => String(value ?? '').replace(/[&<>"']/g, c => ({'&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;'}[c])),
        postHub(action, body) {
            return new Promise((resolve, reject) => pending.push({action, body, resolve, reject}));
        },
    });
    vm.runInContext(controls, state);
    return {pending, run: expression => vm.runInContext(expression, state), state};
}

for (const [action, body, stateExpression] of [
    ['power', '{index: 1, watts: 310}', 'ctrlPower.gpus[0].limit'],
    ['fans', '{gpu: 1, mode: "manual", percent: 70}', 'ctrlFans.fans[0].percent'],
]) {
    test(`a late refresh cannot overwrite a confirmed ${action} change`, async () => {
        const {run, pending} = fixture();
        const poll = run('ctrlLoad(true)');
        const change = run(`ctrlSend('${action}', ${body})`);
        const expected = action === 'power' ? 310 : 70;
        pending[2].resolve(action === 'power' ? {gpus: [{limit: expected}]} : {fans: [{percent: expected}]});
        await change;
        pending[0].resolve({gpus: [{limit: 280}]});
        pending[1].resolve({fans: [{percent: 50}]});
        await poll;
        assert.equal(run(stateExpression), expected);
    });
}

test('a failed refresh cannot discard loaded rows or a pending power draft', async () => {
    const {run, pending} = fixture();
    run('ctrlPower = ctrlSamplePower(); ctrlFans = ctrlSampleFans(); ctrlPowerDraft[1] = 310;');
    const poll = run('ctrlLoad(true)');
    pending[0].reject(new Error('Unavailable'));
    pending[1].resolve({fans: []});
    await poll;
    assert.equal(run('ctrlPower.gpus[1].limit'), 285);
    assert.equal(run('ctrlFans.fans.length'), 7);
    assert.equal(run('ctrlPowerDraft[1]'), 310);
    assert.equal(run('ctrlRefreshError'), 'Unavailable');
});

test('a host switch blocks writes and a settled host is sent with a write', async () => {
    const {run, pending} = fixture();
    run('hubBusy = true; hubSwitching = true');
    const blocked = run('ctrlSend("power", {index: 1, watts: 310})');
    assert.equal(pending.length, 0, 'no control request may be sent during a switch');
    await blocked;
    run('hubBusy = false; hubSwitching = false');
    const change = run('ctrlSend("power", {index: 1, watts: 310})');
    assert.equal(pending[0].body.expected_host.ip, '192.0.2.10');
    pending[0].resolve({gpus: [{limit: 310}]});
    await change;
});

test('a background view poll does not block or drop a control write', async () => {
    const {run, pending} = fixture();
    run('hubBusy = true; hubSwitching = false'); // 60 s host view request is in flight
    const change = run('ctrlSend("fans", {gpu: 1, mode: "manual", percent: 70})');
    assert.equal(pending.length, 1, 'a view poll must not guard control writes');
    pending[0].resolve({fans: [{percent: 70}]});
    await change;
    assert.equal(run('ctrlBusyKey'), '');
    assert.equal(run('ctrlFans.fans[0].percent'), 70);
});

test('a rejected power write keeps the draft available to retry', async () => {
    const {run, pending} = fixture();
    run('ctrlPower = ctrlSamplePower(); ctrlPowerDraft[1] = 310;');
    const change = run('ctrlSend("power", {index: 1, watts: 310})');
    assert.equal(run('ctrlBusyKey'), 'p1');
    pending[0].reject(new Error('GPU 1 still reports 285 W.'));
    await change;
    assert.equal(run('ctrlPower.gpus[1].limit'), 285);
    assert.equal(run('ctrlPowerDraft[1]'), 310);
    assert.equal(run('ctrlError'), 'GPU 1 still reports 285 W.');
});

test('the fan picker labels Automatic with the detected type and disables taken roles', () => {
    const {run} = fixture();
    run("ctrlFans = {exclusive_fan_roles: true, fans: ["
        + "{id: 'hwmon6/pwm1', kind: 'pwm', title: 'CPU fan', role: 'cpu', role_saved: null, role_auto: 'cpu'},"
        + "{id: 'hwmon6/pwm2', kind: 'pwm', title: 'Fan 2', role: null, role_saved: null, role_auto: null}]};");
    const own = run('ctrlRolePicker(ctrlFans.fans[0], false)');
    assert.match(own, /<option value="" selected>Automatic \(CPU fan\)<\/option>/);
    assert.match(own, /<option value="cpu">CPU fan<\/option>/);
    const other = run('ctrlRolePicker(ctrlFans.fans[1], false)');
    assert.match(other, /<option value="" selected>Automatic<\/option>/);
    assert.match(other, /<option value="cpu" disabled>CPU fan \(in use\)<\/option>/);
    assert.match(run('ctrlRolePicker(ctrlFans.fans[1], true)'), /<select[^>]* disabled>/);
});

test('a reply from a previous host cannot reset the new host controls', async () => {
    const {run, pending} = fixture();
    const old = run('ctrlSend("power", {index: 1, watts: 310})');
    run('ctrlReset(); hub = {source: "agent"}; ctrlPower = {gpus: [{limit: 200}]};');
    pending[0].resolve({gpus: [{limit: 310}]});
    await old;
    assert.equal(run('ctrlPower.gpus[0].limit'), 200);
});
