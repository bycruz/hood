// Runs a web app in a headless Chrome and writes what it prints to a file, until it prints "done".
//   node browser.mjs <app directory> <output file>
// Chrome is found where it is installed by itself, or named by the environment variable CHROME. It draws with
// SwiftShader, so that no GPU is needed.
import { spawn } from 'node:child_process';
import fs from 'node:fs';
import http from 'node:http';
import os from 'node:os';
import path from 'node:path';

const [directory, output] = process.argv.slice(2).map((name) => path.resolve(name));
const TIMEOUT = 120_000;

const TYPES = { '.html': 'text/html', '.js': 'text/javascript', '.mjs': 'text/javascript', '.wasm': 'application/wasm' };
const server = http.createServer((request, response) => {
  let file = path.join(directory, decodeURIComponent(new URL(request.url, 'http://localhost').pathname));
  if (file.endsWith(path.sep)) file += 'index.html';
  if (!file.startsWith(directory) || !fs.existsSync(file)) { response.writeHead(404); return response.end(); }
  response.writeHead(200, { 'Content-Type': TYPES[path.extname(file)] ?? 'application/octet-stream' });
  fs.createReadStream(file).pipe(response);
});

function findChrome() {
  const { env, platform } = process;
  const windows = [env.PROGRAMFILES, env['PROGRAMFILES(X86)'], env.LOCALAPPDATA].filter(Boolean);
  const candidates = {
    win32: windows.flatMap((root) => [`${root}\\Google\\Chrome\\Application\\chrome.exe`, `${root}\\Microsoft\\Edge\\Application\\msedge.exe`]),
    darwin: ['/Applications/Google Chrome.app/Contents/MacOS/Google Chrome', '/Applications/Chromium.app/Contents/MacOS/Chromium',
      '/Applications/Microsoft Edge.app/Contents/MacOS/Microsoft Edge'],
  }[platform] ?? (env.PATH ?? '').split(':').flatMap((root) => ['google-chrome', 'chromium', 'chromium-browser'].map((name) => path.join(root, name)));
  return env.CHROME || candidates.find((file) => fs.existsSync(file));
}

const chrome = findChrome();
if (!chrome) { console.error('no Chrome was found; name one with the environment variable CHROME'); process.exit(2); }

await new Promise((done) => server.listen(0, '127.0.0.1', done));
const profile = fs.mkdtempSync(path.join(os.tmpdir(), 'hood-tests-'));
const browser = spawn(chrome, ['--headless=new', '--no-sandbox', '--no-first-run', '--remote-debugging-port=0', `--user-data-dir=${profile}`,
  '--enable-unsafe-webgpu', '--use-webgpu-adapter=swiftshader', '--enable-features=Vulkan', '--use-vulkan=swiftshader', '--use-angle=swiftshader',
  'about:blank'], { stdio: ['ignore', 'ignore', 'pipe'] });

const lines = [];
let socket;
function finish(code) {
  fs.writeFileSync(output, lines.join('\n') + '\n');
  browser.once('exit', () => {
    try { fs.rmSync(profile, { recursive: true, force: true, maxRetries: 5 }); } catch { /* Chrome may still hold it on Windows. */ }
    process.exit(code);
  });
  // Asked to close it takes its other processes with it, which it may not when it is killed.
  if (socket) send('Browser.close'); else browser.kill();
  setTimeout(() => browser.kill('SIGKILL'), 5000).unref();
}
setTimeout(() => { lines.push('error timed out'); finish(1); }, TIMEOUT);

const address = await new Promise((done, failed) => {
  let text = '';
  browser.stderr.on('data', (part) => {
    text += part;
    const found = text.match(/DevTools listening on (ws:\S+)/);
    if (found) done(found[1]);
  });
  browser.once('exit', () => failed(new Error('Chrome did not start: ' + text)));
});
socket = new WebSocket(address);
await new Promise((done) => socket.addEventListener('open', done));

let last = 0;
const waiting = new Map();
const send = (method, params = {}, sessionId) => new Promise((done) => {
  waiting.set(++last, done);
  socket.send(JSON.stringify({ id: last, method, params, sessionId }));
});
socket.addEventListener('message', ({ data }) => {
  const { id, result, method, params } = JSON.parse(data);
  if (id) { waiting.get(id)(result); return waiting.delete(id); }
  if (method === 'Runtime.exceptionThrown') lines.push('error ' + (params.exceptionDetails.exception?.description ?? params.exceptionDetails.text));
  if (method !== 'Runtime.consoleAPICalled') return;
  for (const line of params.args.map((arg) => arg.value ?? arg.description ?? '').join(' ').split('\n')) lines.push(line);
  if (lines.includes('done')) finish(0);
});

const { targetId } = await send('Target.createTarget', { url: 'about:blank' });
const { sessionId } = await send('Target.attachToTarget', { targetId, flatten: true });
await send('Runtime.enable', {}, sessionId);
await send('Page.navigate', { url: `http://127.0.0.1:${server.address().port}/` }, sessionId);
// The page of a program which ended with an error says so.
setInterval(async () => {
  const { result } = await send('Runtime.evaluate', { expression: 'document.getElementById("error")?.textContent ?? ""' }, sessionId);
  if (result?.value) { lines.push('error ' + result.value); finish(1); }
}, 250);
