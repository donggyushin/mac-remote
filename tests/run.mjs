// 맥을 실제로 움직이지 않고(--dry-run) 서버와 아이폰 화면을 시험한다. 묶음마다 앱을 따로 띄워 동시에 돌린다.
//   node tests/run.mjs <MacRemote 실행 파일> [화면을 저장할 폴더]
import { spawn } from 'node:child_process';
import { mkdtempSync, readFileSync, writeFileSync, rmSync, statSync, mkdirSync } from 'node:fs';
import { connect as tcp } from 'node:net';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';

const [binary, shots] = process.argv.slice(2).map(path => resolve(path));
const web = resolve(import.meta.dirname, '../web');
const KEY = 'test-key-0123456789';
const LINKS = [{ name: '유튜브', url: 'https://www.youtube.com' }, { name: '나쁜 주소', url: 'file:///etc/hosts' }, { name: '넷플릭스', url: 'https://www.netflix.com' }];
const sleep = ms => new Promise(done => setTimeout(done, ms));
const temp = () => mkdtempSync(join(tmpdir(), 'mac-remote-'));
const erase = dir => rmSync(dir, { recursive: true, force: true, maxRetries: 10, retryDelay: 200 });
async function until(test, ms = 3000) {
  for (const end = Date.now() + ms; Date.now() < end; await sleep(15)) { const value = await test(); if (value) return value; }
  return false;
}

let failed = 0, passed = 0, nextPort = 18642;

async function group(title, body) {
  const dir = temp(), settings = join(dir, 'settings.json'), port = nextPort++, host = `127.0.0.1:${port}`;
  const out = [`\n[${title}]`], apps = [], began = Date.now();
  const t = {
    dir, settings, port, host, lines: [],
    check(name, ok, detail = '') {
      ok ? passed += 1 : failed += 1;
      out.push(`${ok ? '  ok ' : 'FAIL '} ${name}${ok ? '' : `  → ${typeof detail === 'string' ? detail : JSON.stringify(detail)}`}`);
    },
    save: file => writeFileSync(settings, typeof file === 'string' ? file : JSON.stringify({ port, key: KEY, links: LINKS, ...file })),
    async launch() {
      const app = spawn(binary, ['--dry-run', '--settings', settings, '--web', web]);
      let rest = '';
      app.stdout.on('data', data => { const all = (rest + data).split('\n'); rest = all.pop(); t.lines.push(...all); });
      app.stderr.on('data', data => out.push(`      ${data}`));
      apps.push(app);
      t.app = app;
      t.lines = [];
      return until(() => t.lines.some(line => /^ready|못했습니다/.test(line)), 9000);
    },
    async quit() { t.app.kill(); await until(() => t.app.exitCode !== null || t.app.signalCode, 2000); },
    /** `act` 를 한 뒤 맥이 한 일. `count` 줄이 모일 때까지 기다린다. */
    async did(act, count = 1, ms = 1500) {
      t.lines = [];
      await act();
      await until(() => t.lines.length >= count, ms);
      await sleep(30);
      return t.lines.slice();
    },
    status: async path => (await fetch(`http://${host}${path}`)).status,
    upgrade: (key, extra = '') => `GET /ws?k=${key} HTTP/1.1\r\nHost: ${host}\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n`
      + `Sec-WebSocket-Version: 13\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n${extra}\r\n`,
    /** 있는 그대로 보내고, 끊기거나 `wait` 가 지날 때까지 받은 것. */
    raw: (bytes, wait = 400) => new Promise(done => {
      const socket = tcp(port, '127.0.0.1', () => socket.write(bytes));
      let got = Buffer.alloc(0), closed = false;
      const end = () => { socket.destroy(); done({ got, closed, text: got.toString('latin1') }); };
      socket.on('data', data => { got = Buffer.concat([got, data]); });
      socket.on('close', () => { closed = true; end(); });
      socket.on('error', end);
      setTimeout(end, wait);
    }),
    async phone() {
      const socket = new WebSocket(`ws://${host}/ws?k=${KEY}`), got = [];
      socket.onmessage = event => got.push(JSON.parse(event.data));
      await new Promise((done, fail) => { socket.onopen = done; socket.onerror = fail; });
      await until(() => got.length);
      return { got, socket, close: () => socket.close(), send: message => socket.send(typeof message === 'string' ? message : JSON.stringify(message)) };
    },
  };
  try {
    t.save({});
    t.check('켜진다', await t.launch() && t.lines.includes(`ready ${port}`), t.lines);
    await body(t);
  } catch (error) {
    failed += 1;
    out.push(`FAIL  시험이 멈췄습니다 → ${error.stack}`, `      ${t.lines.slice(-5)}`);
  } finally {
    for (const app of apps) app.kill();
    erase(dir);
    console.log(out.join('\n') + `\n      (${((Date.now() - began) / 1000).toFixed(1)}초)`);
  }
}

// ── 크롬을 아이폰처럼 ──
const profile = temp();
const chrome = spawn('/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',
  ['--headless=new', '--remote-debugging-port=0', `--user-data-dir=${profile}`, '--no-first-run', '--disable-gpu', 'about:blank']);
let chromeLog = '';
chrome.stderr.on('data', data => { chromeLog += data; });
const devtools = (async () => {
  const url = await until(() => chromeLog.match(/DevTools listening on (ws:\S+)/)?.[1], 15000);
  const socket = new WebSocket(url), waiting = new Map(), listeners = new Map();
  await new Promise(done => { socket.onopen = done; });
  socket.onmessage = ({ data }) => {
    const message = JSON.parse(data);
    if (!message.id) return listeners.get(message.sessionId)?.(message);
    const { done, fail } = waiting.get(message.id);
    message.error ? fail(new Error(message.error.message)) : done(message.result);
  };
  let id = 0;
  const call = (method, params = {}, sessionId) => new Promise((done, fail) => {
    waiting.set(++id, { done, fail });
    socket.send(JSON.stringify({ id, method, params, sessionId }));
  });
  return { call, listeners };
})();

async function iphone(t, width = 390, height = 844) {
  const { call, listeners } = await devtools, problems = [];
  const { targetId } = await call('Target.createTarget', { url: 'about:blank', newWindow: true });
  const { sessionId } = await call('Target.attachToTarget', { targetId, flatten: true });
  listeners.set(sessionId, ({ method, params }) => {
    if (method === 'Runtime.exceptionThrown') problems.push(params.exceptionDetails.exception?.description);
    if (method === 'Log.entryAdded' && params.entry.level === 'error') problems.push(params.entry.text);
  });
  const page = (method, params) => call(method, params, sessionId);
  await Promise.all(['Page', 'Runtime', 'Log'].map(domain => page(`${domain}.enable`)));
  const run = async code => (await page('Runtime.evaluate', { expression: code, awaitPromise: true, returnByValue: true })).result.value;
  const touch = (type, points = []) => page('Input.dispatchTouchEvent', { type, touchPoints: points.map(([x, y], id) => ({ x, y, id })) });
  const b = {
    page, run, touch, problems,
    /** `safe` 는 카메라 자리와 아래쪽 막대처럼 단추를 두면 안 되는 둘레. */
    size: (width, height, safe = {}) => Promise.all([
      page('Emulation.setDeviceMetricsOverride', { width, height, deviceScaleFactor: 2, mobile: true }),
      page('Emulation.setSafeAreaInsetsOverride', { insets: { top: 0, left: 0, bottom: 0, right: 0, ...safe } }),
      page('Emulation.setTouchEmulationEnabled', { enabled: true, maxTouchPoints: 5 })]),
    middle: selector => run(`(() => { const r = document.querySelector(${JSON.stringify(selector)}).getBoundingClientRect(); return [r.x + r.width / 2, r.y + r.height / 2]; })()`),
    async tap(selector, hold = 40) {
      const at = await b.middle(selector);
      await touch('touchStart', [at]);
      await sleep(hold);
      await touch('touchEnd');
    },
    on: ms => until(() => run(`document.body.classList.contains('on')`), ms),
    /** 화면을 벗어났거나, 글자가 넘치거나, 누르기에 작은 단추. */
    misfits: () => run(`(() => { const out = []; for (const e of document.querySelectorAll('button, #pad')) { const r = e.getBoundingClientRect(); if (!r.width || e.closest('#links')) continue; if (r.top < 0 || r.left < 0 || r.right > innerWidth + .5 || r.bottom > innerHeight + .5 || e.scrollWidth > e.clientWidth + 1 || r.height < 40) out.push([e.textContent.trim() || e.ariaLabel, r.x | 0, r.y | 0, r.width | 0, r.height | 0]); } return out; })()`),
    async shot(name) {
      if (!shots) return;
      mkdirSync(shots, { recursive: true });
      await sleep(250);
      writeFileSync(join(shots, `${name}.png`), Buffer.from((await page('Page.captureScreenshot', { format: 'png' })).data, 'base64'));
    },
  };
  await b.size(width, height);
  await page('Page.navigate', { url: `http://${t.host}/?k=${KEY}` });
  t.check('화면이 맥에 붙는다', await b.on(6000), problems);
  return b;
}

await Promise.all([
  group('열쇠 · WebSocket', async t => {
    const { check, status, raw, upgrade, host } = t;
    check('열쇠가 없으면 403', await status('/') === 403);
    check('틀린 열쇠면 403', await status('/?k=test-key-0123456780') === 403);
    check('맞으면 화면이 나온다', await status(`/?k=${KEY}`) === 200);
    check('열쇠 없이 아이콘은 나온다', await status('/icon.png') === 200);
    check('없는 주소는 404', await status(`/settings.json?k=${KEY}`) === 404);
    check('폴더 밖의 파일은 못 읽는다', (await raw(`GET /../Sources/main.swift?k=${KEY} HTTP/1.1\r\n\r\n`)).text.startsWith('HTTP/1.1 404'));
    const html = await (await fetch(`http://${host}/?k=${KEY}`)).text(), denied = await (await fetch(`http://${host}/`)).text();
    check('화면에 열쇠가 채워진다', !html.includes('{{KEY}}') && html.includes(`const KEY = '${KEY}'`));
    check('막힌 화면에 열쇠가 새지 않는다', !denied.includes(KEY) && denied.includes('QR'));
    const manifest = await (await fetch(`http://${host}/manifest.webmanifest?k=${KEY}`)).json();
    check('홈 화면 아이콘은 열쇠가 든 주소를 연다', manifest.start_url === `/?k=${KEY}` && manifest.display === 'standalone', manifest);
    check('정해진 답(RFC 6455 예제)', (await raw(upgrade(KEY))).text.includes('Sec-WebSocket-Accept: s3pPLMBiTxaQ9kYGzzhZRbK+xOo='));
    check('틀린 열쇠면 막는다', (await raw(upgrade('wrong'))).text.startsWith('HTTP/1.1 403'));
    check('다른 사이트의 화면은 막는다', (await raw(upgrade(KEY, 'Origin: http://evil.example\r\n'))).text.startsWith('HTTP/1.1 403'));
    check('같은 화면이면 받는다', (await raw(upgrade(KEY, `Origin: http://${host}\r\n`))).text.startsWith('HTTP/1.1 101'));
    for (const [name, bytes, code] of [
      ['가리지 않은 프레임은 끊는다', [0x81, 0x02, 0x7b, 0x7d], 1002],
      ['나눠 보낸 프레임은 끊는다', [0x01, 0x80, 1, 2, 3, 4], 1002],
      ['8KB 가 넘으면 끊는다', [0x81, 0xfe, 0xff, 0xff], 1009],
      ['아주 길다고 하면 끊는다', [0x81, 0xff, 0, 0, 0, 0, 0xff, 0xff, 0xff, 0xff], 1009],
    ]) {
      const { got, closed } = await raw(Buffer.concat([Buffer.from(upgrade(KEY)), Buffer.from(bytes)]), 1500);
      check(name, closed && got.subarray(-4).equals(Buffer.from([0x88, 2, code >> 8, code & 255])), [closed, got.subarray(-8).toString('hex')]);
    }
  }),

  group('명령', async t => {
    const { check, did } = t, one = await t.phone(), state = one.got[0];
    check('붙자마자 상태를 받는다', state.t === 'state' && state.volume === 50 && state.links.length === 3 && state.mac && state.screens >= 1, state);
    const says = async (message, want, count = 1) => {
      const got = (await did(() => one.send(message), count)).join('|');
      check(typeof message === 'string' ? message : JSON.stringify(message), want instanceof RegExp ? want.test(got) : got === want, got);
    };
    await says({ t: 'play' }, 'play');
    await says({ t: 'key', k: 'left' }, 'key left');
    await says({ t: 'key', k: 'full' }, 'key full');
    await says({ t: 'key', k: 'back' }, 'key back');
    await says({ t: 'click' }, 'click 1');
    await says({ t: 'click' }, 'click 2');
    await says({ t: 'move', x: 12.5, y: -3 }, /^move 12\.5 -3\.0 -> -?\d+ -?\d+$/);
    await says({ t: 'scroll', x: 0, y: -40 }, 'scroll 0 -40');
    await says({ t: 'volume', d: 1 }, 'volume 55');
    check('바뀐 음량을 바로 알려 준다', await until(() => one.got.at(-1).volume === 55, 500), one.got.at(-1));
    await says({ t: 'mute' }, 'mute true');
    await says({ t: 'volume', d: -1 }, 'volume 50');
    await says({ t: 'type', s: '흑백요리사 👨‍👩‍👧 abc\n\u0007', enter: true }, 'type 흑백요리사 👨‍👩‍👧 abc|key enter', 2);
    await says({ t: 'open', i: 2 }, 'open https://www.netflix.com');
    one.send({ t: 'ping' });
    check('ping 에 답한다', await until(() => one.got.at(-1).t === 'pong', 500));
    for (const message of [{ t: 'open', i: 1 }, { t: 'open', i: 99 }, { t: 'open', i: -1 }, { t: 'key', k: 'rm' }, { t: 'type', s: '\n' }, { t: 'nope' }, {}, '[]', 'x', '{"t":"move","x":"a","y":null}']) {
      const got = await did(() => one.send(message), 1, 60);
      check(`무시한다: ${JSON.stringify(message)}`, got.every(line => line.startsWith('move 0.0 0.0')), got);
    }
    await says('{"t":"move","x":1e300,"y":-1e300}', /^move 3000\.0 -3000\.0/);
    check('그래도 살아 있다', t.app.exitCode === null && await t.status(`/check?k=${KEY}`) === 200);
  }),

  group('여러 대 · 말없이 끊김 · 껐다 켜기', async t => {
    const { check } = t, one = await t.phone(), two = await t.phone(), began = Date.now();
    check('두 대가 붙는다', await until(() => t.lines.includes('phones 2'), 1000), t.lines);
    one.socket.onclose = () => { one.gone = Date.now() - began; };
    const beat = setInterval(() => two.send({ t: 'ping' }), 1000);
    check('8초 동안 말이 없으면 끊는다', await until(() => one.gone, 11000) && one.gone > 6500, one.gone);
    clearInterval(beat);
    check('말하던 쪽은 남는다', await until(() => t.lines.at(-1) === 'phones 1', 1000) && two.socket.readyState === 1, t.lines);
    await t.quit();
    const again = Date.now();
    check('쓰던 중에 껐다 켜도 4초 안에 다시 열린다', await t.launch() && t.lines.includes(`ready ${t.port}`) && Date.now() - again < 4000, [t.lines, Date.now() - again]);
  }),

  group('설정 파일', async t => {
    const { check, status } = t, one = await t.phone();
    t.save({ links: [{ name: '왓챠', url: 'https://watcha.com' }] });
    check('바로가기가 바로 바뀐다', await until(() => one.got.findLast(m => m.t === 'state')?.links[0] === '왓챠', 2500));
    t.save('{ 오타');
    await sleep(20);
    check('오타가 있으면 앞서 읽은 값을 쓴다', await status(`/?k=${KEY}`) === 200);
    for (const key of ['short', '0123456789"><script>']) {
      t.save({ key });
      await sleep(20);
      check(`약하거나 이상한 열쇠는 쓰지 않는다: ${key}`, await status(`/?k=${encodeURIComponent(key)}`) === 403 && await status(`/?k=${KEY}`) === 200);
    }
    await t.quit();
    rmSync(t.settings);
    await t.launch();     // 기본 포트를 쓴다. 이미 쓰고 있으면 열지 못했다고 말한다
    const fresh = JSON.parse(readFileSync(t.settings));
    check('처음 켜면 설정 파일을 만든다', fresh.port === 8642 && /^[\w-]{22}$/.test(fresh.key) && fresh.links.length === 6, { ...fresh, key: fresh.key.length });
    check('설정 파일은 본인만 읽는다', (statSync(t.settings).mode & 0o777) === 0o600, (statSync(t.settings).mode & 0o777).toString(8));
  }),

  group('아이폰 화면: 누르기', async t => {
    const { check, did } = t, b = await iphone(t), [x, y] = await b.middle('#pad');
    check('모든 단추가 들어오고 누를 만큼 크다', (await b.misfits()).length === 0, await b.misfits());
    await b.shot('1-main');
    check('재생', (await did(() => b.tap('.play .hot'))).join() === 'play', t.lines);
    check('전체 화면', (await did(() => b.tap('.more button:nth-child(2)'))).join() === 'key full', t.lines);
    check('바로가기', (await did(() => b.tap('#links button:nth-child(3)'))).join() === 'open https://www.netflix.com', t.lines);
    await did(() => b.tap('.play button:last-child'));
    await sleep(300);
    check('짧게 누르면 한 번만', t.lines.join() === 'key right', t.lines);
    const held = (await did(() => b.tap('.play button:last-child', 1000), 4)).length;
    await sleep(400);
    check('누르고 있으면 되풀이하고, 떼면 멈춘다', held >= 4 && held <= 6 && t.lines.length === held, [held, t.lines.length]);
    check('음량', (await did(() => b.tap('.volume button:last-child'))).join() === 'volume 55' && await until(() => b.run(`document.querySelector('#percent').textContent === '55'`), 500), t.lines);
    await did(() => b.tap('#level'));
    check('음소거 표시', await until(() => b.run(`document.querySelector('#percent').textContent === '음소거'`), 500));
    check('톡 누르면 클릭', (await did(async () => { await b.touch('touchStart', [[x, y]]); await sleep(50); await b.touch('touchMove', [[x + 2, y + 1]]); await b.touch('touchEnd'); })).join() === 'click 1', t.lines);
    check('오래 누르면 클릭하지 않는다', (await did(async () => { await b.touch('touchStart', [[x, y]]); await sleep(450); await b.touch('touchEnd'); }, 1, 300)).length === 0, t.lines);

    const drag = async (fingers, dx, dy, steps = 12) => {
      const at = i => Array.from({ length: fingers }, (_, f) => [x - 40 * f + dx * i / steps, y + dy * i / steps]);
      await b.touch('touchStart', at(0));
      for (let i = 1; i <= steps; i++) { await b.touch('touchMove', at(i)); await sleep(16); }
      await b.touch('touchEnd');
    };
    const sum = (kind, got) => got.filter(line => line.startsWith(kind)).map(line => line.split(' ').slice(1, 3).map(Number)).reduce((a, n) => [a[0] + n[0], a[1] + n[1]], [0, 0]);
    const slid = await did(() => drag(1, 100, -40), 3), moved = sum('move', slid);
    check('밀면 포인터가 움직이고 클릭은 안 한다', moved[0] > 100 && moved[1] < -40 && slid.every(line => line.startsWith('move')), slid);
    const rolled = await did(() => drag(2, 0, -90), 3), scrolled = sum('scroll', rolled);
    check('두 손가락은 스크롤만', Math.abs(scrolled[0]) < 3 && scrolled[1] < -150 && rolled.every(line => line.startsWith('scroll')), rolled);

    await b.tap('#keyboard');
    await sleep(100);
    await b.page('Input.insertText', { text: '흑백요리사' });
    check('글자 칸이 16px 이상이라 아이폰이 화면을 확대하지 않는다', await b.run(`parseFloat(getComputedStyle(document.querySelector('#text')).fontSize) >= 16`));
    check('단추 글자가 정한 크기와 굵기로 나온다', await b.run(`[...document.querySelectorAll('.more button')].every(e => { const s = getComputedStyle(e); return s.fontSize === '13px' && s.fontWeight === '600'; })`));
    check('글자 입력 화면도 다 들어온다', (await b.misfits()).length === 0, await b.misfits());
    await b.shot('2-typing');
    check('글자 넣고 Enter', (await did(() => b.tap('#typing .hot'), 2)).join('|') === 'type 흑백요리사|key enter', t.lines);
    check('보낸 뒤에는 비운다', await b.run(`document.querySelector('#text').value === ''`));
    await b.tap('#close');
    check('닫으면 트랙패드로 돌아온다', await b.run(`!document.querySelector('#pad').hidden && document.querySelector('#typing').hidden`));
    check('화면에 난 오류가 없다', b.problems.length === 0, b.problems);
  }),

  group('아이폰 화면: 크기', async t => {
    const b = await iphone(t);
    const upright = { top: 59, bottom: 34 }, sideways = { left: 59, right: 59, bottom: 21 };
    for (const [name, width, height, safe] of [['3-small', 375, 548], ['4-landscape', 852, 393, sideways], ['5-landscape-small', 667, 331], ['6-max', 440, 956, upright], ['7-home-screen', 393, 852, upright], ['8-mini', 320, 568]]) {
      for (const typing of [false, true]) {
        await b.size(width, height, safe);
        await b.run(`typing(${typing})`);
        await sleep(100);
        t.check(`${width}×${height}${typing ? ' 글자 입력' : ''}`, (await b.misfits()).length === 0, await b.misfits());
        await b.shot(typing ? `${name}-typing` : name);
      }
    }
  }),

  group('아이폰 화면: 끊겼을 때', async t => {
    const b = await iphone(t), notice = () => b.run(`document.querySelector('#notice').hidden ? '' : document.querySelector('#notice').textContent`);
    await t.quit();
    t.check('맥이 꺼지면 알려 준다', await until(async () => (await notice()).includes('연결하지 못했습니다'), 9000), await notice());
    await b.shot('9-lost');
    await t.launch();
    t.check('다시 켜면 저절로 붙는다', await b.on(6000) && await notice() === '', await notice());
    t.save({ key: 'another-key-0123456' });
    await t.quit();
    await t.launch();
    t.check('열쇠가 바뀌면 QR 을 다시 비추라고 한다', await until(async () => (await notice()).includes('열쇠가 바뀌었습니다'), 15000), await notice());
  }),
]);

chrome.kill();
await until(() => chrome.exitCode !== null || chrome.signalCode, 3000);
erase(profile);
console.log(failed ? `\n통과 ${passed} · 실패 ${failed}` : `\n${passed}가지 모두 통과`);
process.exit(failed ? 1 : 0);
