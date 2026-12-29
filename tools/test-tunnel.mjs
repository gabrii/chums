// bin/chums-tunnel against a stand-in for tailscale, in a temporary home: the hub is private unless --public is given,
// even when tailscaled remembers Funnel from before, and it serves nothing at all if Funnel can't be turned off.
//   node tools/test-tunnel.mjs
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import { spawnSync } from 'node:child_process'

const TUNNEL = path.join(import.meta.dirname, '../bin/chums-tunnel')
const HOST = 'chums-hub.example.ts.net'
let failed = 0
const ok = (c, what) => { console.log(c ? 'PASS' : 'FAIL', what); if (!c) failed++ }

// What tailscaled keeps, in a file: serve and funnel write it, reset clears it. STUCK: Funnel stays on after a reset.
const STAND_IN = `#!/usr/bin/env node
const fs = require('fs'), f = process.env.FAKE_STATE, a = process.argv.slice(2).filter(x => !x.startsWith('--socket'))
const read = () => JSON.parse(fs.readFileSync(f, 'utf8')), write = s => fs.writeFileSync(f, JSON.stringify(s))
if (process.argv[1].endsWith('tailscaled')) { fs.writeFileSync(f + '.pid', String(process.pid)); setTimeout(() => {}, 30_000); return }
fs.appendFileSync(f + '.log', a.join(' ') + '\\n')
if (process.env.DOWN && (a[0] === 'status' || a[0] === 'up')) process.exit(1)
if (process.env.SIGN_IN && a[0] === 'status') process.exit(1)
if (process.env.SIGN_IN && a[0] === 'up') { process.kill(process.ppid, 'SIGINT'); process.exit(130) }      // Ctrl-C at the link
const web = p => ({ TCP: { 443: { HTTPS: true } }, Web: { '${HOST}:443': { Handlers: { '/': { Proxy: 'http://127.0.0.1:' + p } } } } })
const open = { AllowFunnel: { '${HOST}:443': true } }
if (a[0] === 'status') console.log(JSON.stringify({ BackendState: 'Running', Self: { DNSName: '${HOST}.' } }))
else if (a[1] === 'reset') write(process.env.STUCK ? open : {})
else if (a[1] === 'status') console.log(process.env.GARBLED ? 'not json' : JSON.stringify(read()))
else if (a[0] === 'serve') write({ ...read(), ...web(a.at(-1)) })
else if (a[0] === 'funnel') write({ ...web(a.at(-1)), ...open })
`
function tunnel(args, { before = {}, env = {}, app = false } = {}) {
  const home = fs.mkdtempSync(path.join(os.tmpdir(), 'chums-tunnel-')), bin = path.join(home, 'bin'), state = path.join(home, 'state.json')
  try {
    fs.mkdirSync(bin); fs.mkdirSync(path.join(home, '.chums'))
    // app: the Tailscale app's command comes first on PATH, and tailscaled is a link to where Homebrew keeps both
    const kept = app ? path.join(home, 'Cellar') : bin
    fs.mkdirSync(kept, { recursive: true })
    for (const c of ['tailscale', 'tailscaled']) fs.writeFileSync(path.join(kept, c), STAND_IN, { mode: 0o755 })
    if (app) {
      fs.symlinkSync(path.join(kept, 'tailscaled'), path.join(bin, 'tailscaled'))
      fs.writeFileSync(path.join(bin, 'tailscale'), '#!/bin/sh\necho "connect: operation not permitted" >&2; exit 1\n', { mode: 0o755 })
    }
    fs.writeFileSync(state, JSON.stringify(before))
    const config = path.join(home, '.chums/config.json')
    fs.writeFileSync(config, JSON.stringify({ publicPort: 7999, watchToken: 'kept' }), { mode: 0o600 })
    const r = spawnSync(TUNNEL, args, { encoding: 'utf8', timeout: 20_000,
      env: { ...process.env, HOME: home, PATH: `${bin}:${path.dirname(process.execPath)}:/usr/bin:/bin`, FAKE_STATE: state, ...env } })
    const serves = JSON.parse(fs.readFileSync(state, 'utf8'))
    // the tailscaled it started, if it did: still running?
    const pid = fs.existsSync(state + '.pid') ? Number(fs.readFileSync(state + '.pid', 'utf8')) : null
    let left = false
    if (pid) try {
      for (let i = 0; i < 20; i++) { process.kill(pid, 0); spawnSync('sleep', ['0.1']) }        // up to 2 s to be gone
      left = true; process.kill(pid)
    } catch {}
    return { started: !!pid, left, code: r.status, out: r.stdout + r.stderr, serves, config: JSON.parse(fs.readFileSync(config, 'utf8')), mode: fs.statSync(config).mode & 0o777,
      ran: fs.existsSync(state + '.log') ? fs.readFileSync(state + '.log', 'utf8') : '',
      open: Object.values(serves.AllowFunnel ?? {}).some(Boolean), proxy: serves.Web?.[`${HOST}:443`]?.Handlers['/'].Proxy }
  } finally { fs.rmSync(home, { recursive: true, force: true }) }
}
const FUNNELED = { AllowFunnel: { [`${HOST}:443`]: true }, Web: { [`${HOST}:443`]: { Handlers: { '/': { Proxy: 'http://127.0.0.1:7999' } } } } }

const fresh = tunnel([])
ok(fresh.code === 0 && !fresh.open && fresh.proxy === 'http://127.0.0.1:7999', `with no option the hub is served privately (${fresh.code === 0 ? fresh.proxy : fresh.out})`)
ok(!/^funnel/m.test(fresh.ran), 'and Funnel is never called')
ok(fresh.config.publicURL === `https://${HOST}` && fresh.config.watchToken === 'kept' && fresh.mode === 0o600, 'the address is stored, the rest of config.json and its mode are kept')

const app = tunnel([], { app: true })
ok(app.code === 0 && !app.open && app.proxy === 'http://127.0.0.1:7999', `with the Tailscale app's command on PATH, it uses the one installed with tailscaled (${app.code === 0 ? 'served' : app.out.trim().split('\n').at(-1)})`)

const was = tunnel([], { before: FUNNELED })
ok(was.code === 0 && !was.open && was.proxy === 'http://127.0.0.1:7999', 'Funnel remembered from before is turned off')

const stuck = tunnel([], { before: FUNNELED, env: { STUCK: '1' } })
ok(stuck.code !== 0 && !stuck.proxy && !stuck.config.publicURL, 'if Funnel stays on, it stops with an error and serves nothing')
const garbled = tunnel([], { env: { GARBLED: '1' } })
ok(garbled.code !== 0 && !garbled.proxy, 'so does an answer it can\'t read')

const down = tunnel([], { before: FUNNELED, env: { DOWN: '1' } })
ok(down.code !== 0 && down.started && !down.left, 'a tailscaled it started and can\'t set up is stopped again, so Funnel doesn\'t come back with it')

const stopped = tunnel([], { before: FUNNELED, env: { SIGN_IN: '1' } })
ok(stopped.code !== 0 && stopped.started && !stopped.left, 'and so it is after Ctrl-C at the sign-in link')

const pub = tunnel(['--public'])
ok(pub.code === 0 && pub.open && pub.proxy === 'http://127.0.0.1:7999' && /on the internet/.test(pub.out), '--public puts it on the internet, and says so')
const typo = tunnel(['--pubilc'], { before: FUNNELED })
ok(typo.code !== 0 && typo.ran === '', 'an option it doesn\'t know changes nothing')

console.log(failed ? `${failed} FAILED` : 'all passed')
process.exit(failed ? 1 : 0)
