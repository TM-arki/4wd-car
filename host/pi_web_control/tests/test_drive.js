const {test} = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const {joystickAxis, normalizeTank} = require('../static/drive.js');

test('straight driving and pivot directions', () => {
  for (const speed of [-1, -0.5, -0.1, 0, 0.1, 0.5, 1]) {
    const result = normalizeTank(speed, 0);
    assert.ok(Math.abs(result.left - speed) < 1e-12);
    assert.ok(Math.abs(result.right - speed) < 1e-12);
  }
  assert.equal(normalizeTank(0, 1).left, 1);
  assert.equal(normalizeTank(0, 1).right, -1);
});

test('normal forward and reverse turns preserve direction and yaw', () => {
  for (let speed of [-1, -0.5, -0.25, 0.25, 0.5, 1]) {
    for (let turn = -1; turn <= 1; turn += 0.1) {
      const {left, right} = normalizeTank(speed, turn);
      assert.ok(left * speed >= -1e-12 && right * speed >= -1e-12);
      assert.ok((left - right) * turn >= -1e-12);
      assert.ok(Math.max(Math.abs(left), Math.abs(right)) <= Math.abs(speed) + 1e-12);
    }
  }
});

test('deadzone and pivot transition are continuous', () => {
  assert.equal(joystickAxis(0.079), 0);
  assert.ok(joystickAxis(0.081) < 0.002);
  assert.equal(joystickAxis(1), 1);
  assert.equal(joystickAxis(-1), -1);
  for (let speed = -1; speed < 1; speed += 0.001) {
    const a = normalizeTank(speed, 0.7);
    const b = normalizeTank(speed + 0.001, 0.7);
    assert.ok(Math.abs(a.left - b.left) < 0.01);
    assert.ok(Math.abs(a.right - b.right) < 0.01);
  }
});

test('hiding the page clears the drive heartbeat before sending STOP', () => {
  const elements = new Map();
  const listeners = new Map();
  const timers = new Map();
  const requests = [];
  const element = id => {
    if (!elements.has(id)) elements.set(id, {
      value:'0.15', style:{}, classList:{remove() {}, add() {}},
      addEventListener() {}, removeAttribute() {},
    });
    return elements.get(id);
  };
  const context = vm.createContext({
    document:{
      hidden:true, visibilityState:'hidden', getElementById:element,
      querySelectorAll:() => [],
      addEventListener:(name, fn) => {
        if (!listeners.has(name)) listeners.set(name, []);
        listeners.get(name).push(fn);
      },
    },
    window:{addEventListener() {}}, navigator:{},
    fetch:(url) => {
      requests.push(url);
      return Promise.resolve({ok:true, json:async () => ({ports:[]})});
    },
    setInterval:fn => { const id = timers.size + 1; timers.set(id, fn); return id; },
    clearInterval:id => timers.delete(id),
    normalizeTank, joystickAxis,
  });
  const html = fs.readFileSync(path.join(__dirname, '../templates/index.html'), 'utf8');
  const script = html.match(/<script>\s*([\s\S]*?)<\/script>/)[1];
  vm.runInContext(script, context);
  vm.runInContext('startDrive({left:0.5, right:0.5, throttle:0.5, turn:0})', context);
  assert.equal(requests.filter(url => url === '/api/tank').length, 1);
  for (const listener of listeners.get('visibilitychange')) listener();
  assert.equal(vm.runInContext('driveActive', context), false);
  assert.equal(vm.runInContext('desiredPayload', context), null);
  assert.equal(vm.runInContext('driveHeartbeat', context), null);
  assert.ok(requests.includes('/api/stop'));
  assert.equal(timers.size, 2); // Only camera status and state polling remain.
});
