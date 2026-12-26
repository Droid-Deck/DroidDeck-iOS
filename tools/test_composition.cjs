// SPDX-License-Identifier: GPL-3.0-only
// node tools/test_composition.cjs from a trusted checkout. Virtual time only.
'use strict';
const assert = require('node:assert/strict');
const file = require('node:fs').readFileSync('app/steam-play.js', 'utf8');
const match = file.match(/(  \/\/ A running game[\s\S]*?)  \/\/ Only Windows games/);
assert(match);

function play(requests) {
  let clock = 0, updates = 0, resumed = 0;
  const state = {};
  const sent = [], timers = [], calls = [], screen = {};
  const store = { OnGameRunStateChanged() { updates++; } };
  let keys; const page = {VirtualKeyboardManager:{IsShowingVirtualKeyboard:{Subscribe(f){keys=f;}}},BrowserWindow:{SteamClient:{Window:screen}}};
  page.MenuStore = { CloseSideMenus(){ resumed++; } };
  store.NavigateToRunningApp = () => resumed++;
  store.WindowStore = {GamepadUIMainWindowInstance:page};
  const log = { debug(msg) { sent.push([clock, msg.startsWith('keyboard ') ? msg : Number(msg.split(' ')[1])]); } };
  function compose(...args) { assert.equal(this, screen); calls.push(args); return 42; }
  function schedule(fn, delay = 0) { timers.push({fn, at: clock + delay}); }
  screen.SetComposition = compose;
  let check;
  require('node:vm').runInNewContext(match[1], {
    window:{SteamUIStore:store},state,console:log,setTimeout:schedule,setInterval(fn){check=fn;}
  });
  check();
  function until(end) {
    while (timers.length) {
      timers.sort((a,b) => a.at - b.at);
      if (timers[0].at > end) break;
      const next = timers.shift();
      clock = next.at;
      next.fn();
    }
    clock = end;
  }
  for (const [t,s] of requests) {
    until(t);
    if(s==='detach'){store.WindowStore.GamepadUIMainWindowInstance=null;keys(true);continue;}
    if(s==='replace'){page.BrowserWindow.SteamClient.Window={};keys(false);continue;}
    if(s==='late'){store.WindowStore.GamepadUIMainWindowInstance=null;screen.SetComposition(2,'x');continue;}
    if(typeof s==='boolean'){keys(s);continue;}
    assert.equal(screen.SetComposition(s, 'x'), 42);
  }
  until(Infinity);
  state.resume();
  if (resumed !== (store.WindowStore.GamepadUIMainWindowInstance === page &&
                   page.BrowserWindow.SteamClient.Window === screen ? 2 : 0)) sent.push("stale resume");
  const forwarded = requests.filter(([,s]) => typeof s === "number" || s === "late").map(([,s]) => [s === "late" ? 2 : s, "x"]);
  requests=requests.filter(x=>typeof x[1]==="number");
  if (updates !== requests.length) sent.push('stale update');
  assert.deepEqual(calls, forwarded);
  return sent;
}

const cases=[
 [[[0,"late"]],[]],
 [[[0,2],[20,0],[60,2]],[[20,0],[140,2]]],
 [[[0,2],[20,0],[60,2],[120,0]],[[20,0],[120,0]]],
 [[[0,2]],[[80,2]]],
 [[[0,2],[15,'detach']],[]],
 [[[0,2],[15,'replace']],[]],
 [[[0,4],[10,true],[100,false]],[[10,'keyboard 1'],[80,4],[100,'keyboard 0']]],
 [Array.from({length:100},(_,i)=>[i,2]),[[80,2],[160,2]]],
 [[[0,1],[1,3],[90,0]],[[0,1],[81,3],[90,0]]]
];
// Steam may replace a page without replacing its native window object.
function bindAgain() {
  let poll, calls = 0, resumed = 0, scans = 0;
  const timers = [], sent = [], keys = [], state = {};
  const screen = { SetComposition(){ calls++; return 42; } };
  const store = { WindowStore:{}, OnGameRunStateChanged(){}, NavigateToRunningApp(){ resumed++; },
    ScopeRunningApps(){ scans++; }, m_runningAppIDs:[], SetRunningApp(){}, MainRunningApp:{appid:5,display_status:4} };
  require('node:vm').runInNewContext(match[1], {
    window:{SteamUIStore:store},state,console:{debug(m){sent.push(m);}},
    setInterval(f){poll=f;}, setTimeout(f){timers.push(f);}
  });
  function replace() {
    store.WindowStore.GamepadUIMainWindowInstance = {
      VirtualKeyboardManager:{IsShowingVirtualKeyboard:{Subscribe(f){keys.push(f);}}},
      BrowserWindow:{SteamClient:{Window:screen}}, MenuStore:{CloseSideMenus(){}}
    };
    poll(); poll();
  }
  replace();
  const oldResume = state.resume;
  screen.SetComposition(3);
  replace();
  oldResume();
  keys[0](true); keys[1]?.(false);
  assert.equal(screen.SetComposition(2),42);
  timers.forEach(fn=>fn());
  store.ScopeRunningApps();
  store.SetRunningApp(5);
  store.WindowStore.GamepadUIMainWindowInstance = null;
  poll();
  state.resume(); // Controls.m calls this unconditionally on Back to Game
  console.log('sameWindow', JSON.stringify(sent), 'subscriptions',keys.length,'calls',calls,'resume',resumed,'scope',scans);
  return JSON.stringify(sent)==='["keyboard 0","composition 2"]' && keys.length===2 && calls===2 && resumed===1 && scans===1;
}
let failures=bindAgain()?0:1;
for(const [events,expected] of cases){
  const got=play(events);
  if(JSON.stringify(got)!==JSON.stringify(expected))failures++;
  console.log('messages',got.length,'expected',expected.length,'first',JSON.stringify(got.slice(0,3)));
}
console.log('cases',cases.length+1,'failures',failures);
process.exitCode=failures?1:0;
