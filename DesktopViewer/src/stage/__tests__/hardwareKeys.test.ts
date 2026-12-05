import { readFileSync } from 'node:fs'
import { resolve } from 'node:path'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'

// The page with a scripted client in place of the forked one. Its sendInput is the fake data channel: every frame the
// page would put on the wire lands in `wire`; its sendUnlock and pasteToMac are counted.
interface FakeClient {
  handlers: Map<string, Set<(v: unknown) => void>>
  emit(e: string, v: unknown): void
  wire: string[]
  unlocks: number
  pastes: number
}
const made = vi.hoisted(() => [] as FakeClient[])
vi.mock('../../upstream/desktopClient', () => ({
  createDesktopClient: () => {
    const handlers = new Map<string, Set<(v: unknown) => void>>()
    const c: FakeClient = {
      handlers,
      emit: (e, v) => handlers.get(e)?.forEach((h) => h(v)),
      wire: [],
      unlocks: 0,
      pastes: 0,
    }
    made.push(c)
    return {
      start: () => {},
      stop: () => {},
      wake: () => {},
      on: (e: string, cb: (v: unknown) => void) => {
        if (!handlers.has(e)) handlers.set(e, new Set())
        handlers.get(e)!.add(cb)
        return () => handlers.get(e)?.delete(cb)
      },
      sendInput: (msg: object) => {
        c.wire.push(JSON.stringify(msg))
        return true
      },
      sendUnlock: () => {
        c.unlocks++
        return true
      },
      pasteToMac: async () => {
        c.pastes++
        return { outcome: 'ok' }
      },
      currentEpoch: () => 1,
    }
  },
}))

class FakePC extends EventTarget {
  iceConnectionState = 'new'
  close() {}
}

/** The frozen input vectors (vendored byte-identical from the Mac's v2.0.1 testdata), by name. */
const vectors = new Map(
  readFileSync(
    resolve(__dirname, '../../../../PorttyKit/Tests/PorttyKitTests/Fixtures/mac-v2.0.1/input-v1.jsonl'),
    'utf8',
  )
    .trim()
    .split('\n')
    .map((line) => JSON.parse(line) as { name: string; wire: Record<string, unknown> })
    .map((v) => [v.name, v.wire]),
)
const vector = (name: string, patch: Record<string, unknown> = {}) =>
  JSON.stringify({ ...vectors.get(name)!, ...patch })

const cmd = (c: string, extra: object = {}) => JSON.stringify({ v: 1, t: 'cmd', c, ...extra })
let raw: string[]
const events = (e: string) =>
  raw
    .map((s) => JSON.parse(s) as { t: string; e?: string; d?: unknown })
    .filter((m) => m.t === 'event' && m.e === e)
    .map((m) => m.d)
const probes = () => (events('inputProbe') as { s: string }[]).map((d) => d.s)

let video: HTMLVideoElement
let client: FakeClient
let receive: (json: string) => void

/**
 * A fresh page on a 400 x 400 stage showing a 400 x `videoHeight` picture, streaming, in `mode`, on surface epoch 1.
 */
async function loadPage({ mode = 'control', videoHeight = 400 } = {}) {
  vi.resetModules()
  made.length = 0
  raw = []
  document.body.innerHTML = ''
  vi.stubGlobal('RTCPeerConnection', FakePC)
  window.webkit = {
    messageHandlers: {
      portty: {
        postMessage: async (s: string) => {
          raw.push(s)
        },
      },
    },
  }
  await import('../../main')
  // Native answers ready with init, which starts the first client.
  window.porttyBridge!.receive(JSON.stringify({ v: 1, t: 'cmd', c: 'init', debug: false, mode: 'own' }))
  receive = window.porttyBridge!.receive
  video = document.querySelector('video')!
  for (const [k, v] of Object.entries({ clientWidth: 400, clientHeight: 400, videoWidth: 400, videoHeight }))
    Object.defineProperty(video, k, { value: v, configurable: true })
  client = made[0]
  client.emit('rights', { control: true, clipboard: true, surface: true })
  client.emit('caps', { audio: false, unlock: true })
  client.emit('status', { kind: 'streaming' })
  receive(cmd('mode', { mode }))
  client.emit('surface', { e: 1, kind: 'display', id: 1, name: 'Main Display', w: 400, h: 400, reason: '' })
  client.emit('input', { open: true })
  client.wire.length = 0
}

/** Dry input as native turns it on: a debug init, then testMode. */
const dryOn = () => {
  receive(cmd('init', { debug: true }))
  receive(cmd('testMode', { dryInput: true }))
}

beforeEach(() => {
  vi.useFakeTimers()
})

afterEach(() => {
  window.porttyBridge?.receive(cmd('suspend'))
  vi.useRealTimers()
  vi.unstubAllGlobals()
  vi.restoreAllMocks()
})

/** A hardware key from native, as the capture responder sends it. */
const key = (code: string, k: string, down: boolean, extra: object = {}) =>
  receive(
    cmd('keyEvent', {
      code,
      key: k,
      down,
      repeat: false,
      shift: false,
      ctrl: false,
      alt: false,
      meta: false,
      caps: false,
      ...extra,
    }),
  )
/** Wire frames without their timestamp. */
const noTs = (frames: string[]) =>
  frames.map((s) => {
    const m = JSON.parse(s) as Record<string, unknown>
    delete m.ts
    return m
  })
const vectorNoTs = (name: string) => noTs([vector(name)])[0]

describe('hardwareKeys: keyEvent through the upstream encoder', () => {
  it('KeyA down then up gives the key-a-down and key-a-up vectors (timestamps aside)', async () => {
    await loadPage()
    key('KeyA', 'a', true)
    key('KeyA', 'a', false)
    expect(noTs(client.wire)).toEqual([vectorNoTs('key-a-down'), vectorNoTs('key-a-up')])
  })

  it('MetaLeft down gives the key-meta-down vector (m 8)', async () => {
    await loadPage()
    key('MetaLeft', 'Meta', true, { meta: true })
    expect(noTs(client.wire)).toEqual([vectorNoTs('key-meta-down')])
  })

  it('with control off (View Only) nothing is sent, and the View Only notice is posted', async () => {
    await loadPage({ mode: 'view' })
    key('KeyA', 'a', true)
    key('KeyA', 'a', false)
    expect(client.wire).toEqual([])
    expect(events('inputBlocked')).toEqual([{ reason: 'viewOnly' }])
  })

  it('a malformed keyEvent is dropped', async () => {
    await loadPage()
    key('Key A', 'a', true)
    key('KeyA', 'x'.repeat(33), true)
    receive(cmd('keyEvent', { key: 'a', down: true }))
    expect(client.wire).toEqual([])
  })

  it('in dry mode the probe shows key:KeyA:d and key:KeyA:u and nothing reaches the channel', async () => {
    await loadPage()
    dryOn()
    key('KeyA', 'a', true)
    key('KeyA', 'a', false)
    expect(probes()).toEqual(['key:KeyA:d', 'key:KeyA:u'])
    expect(client.wire).toEqual([])
  })

  it('the web view never takes the keyboard: nothing focusable is in the document after keys', async () => {
    await loadPage()
    key('KeyA', 'a', true)
    key('KeyA', 'a', false)
    expect(document.querySelector('textarea, input')).toBeNull()
    expect(document.activeElement).toBe(document.body)
  })
})

describe('hardwareKeys: held keys, repeat, Cmd chords and release', () => {
  const kinds = () => client.wire.map((s) => (JSON.parse(s) as { t: string }).t)

  it('a held key gives hb every 1000 ms until its up', async () => {
    await loadPage()
    key('KeyA', 'a', true)
    vi.advanceTimersByTime(3000)
    expect(kinds()).toEqual(['key', 'hb', 'hb', 'hb'])
    key('KeyA', 'a', false)
    vi.advanceTimersByTime(3000)
    expect(kinds()).toEqual(['key', 'hb', 'hb', 'hb', 'key'])
  })

  it('releaseKeys gives RELEASE and stops the heartbeat; a later up of the held key sends nothing', async () => {
    await loadPage()
    key('ShiftLeft', 'Shift', true, { shift: true })
    key('KeyA', 'A', true, { shift: true })
    client.wire.length = 0
    receive(cmd('releaseKeys', { reason: 'chord' }))
    expect(client.wire).toEqual([vector('release')])
    vi.advanceTimersByTime(3000)
    key('KeyA', 'a', false)
    key('ShiftLeft', 'Shift', false)
    expect(client.wire).toEqual([vector('release')])
  })

  it('releaseKeys with an unknown reason is dropped', async () => {
    await loadPage()
    receive(cmd('releaseKeys', { reason: 'whenever' }))
    receive(cmd('releaseKeys', {}))
    expect(client.wire).toEqual([])
  })

  it('every upstream reason native sends is accepted', async () => {
    await loadPage()
    for (const reason of ['chord', 'blur', 'hidden', 'disconnect', 'lock', 'view-only', 'menu'])
      receive(cmd('releaseKeys', { reason }))
    expect(kinds()).toEqual(Array(7).fill('release'))
  })

  it('keyEvent with repeat true gives r true, like the key-repeat vector', async () => {
    await loadPage()
    key('ArrowDown', 'ArrowDown', true)
    key('ArrowDown', 'ArrowDown', true, { repeat: true })
    expect(noTs(client.wire.slice(1))).toEqual([vectorNoTs('key-repeat')])
  })

  it('Cmd+C with MetaLeft held gives KeyC down then up at once (a tap), and only MetaLeft stays held', async () => {
    await loadPage()
    key('MetaLeft', 'Meta', true, { meta: true })
    key('KeyC', 'c', true, { meta: true })
    const frames = client.wire.map((s) => JSON.parse(s) as { code: string; d: boolean; m: number })
    expect(frames.map((f) => [f.code, f.d, f.m])).toEqual([
      ['MetaLeft', true, 8],
      ['KeyC', true, 8],
      ['KeyC', false, 8],
    ])
    key('KeyC', 'c', false, { meta: true })
    key('MetaLeft', 'Meta', false)
    expect(client.wire.length).toBe(4)
    expect((JSON.parse(client.wire[3]) as { code: string; d: boolean }).d).toBe(false)
  })
})

describe('hardwareKeys: keys native dropped', () => {
  it('keyBlocked in View Only posts the View Only notice once and sends nothing', async () => {
    await loadPage({ mode: 'view' })
    receive(cmd('keyBlocked'))
    receive(cmd('keyBlocked'))
    expect(events('inputBlocked')).toEqual([{ reason: 'viewOnly' }])
    expect(client.wire).toEqual([])
  })
})
