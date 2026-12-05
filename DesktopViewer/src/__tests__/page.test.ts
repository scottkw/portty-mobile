import { readFileSync } from 'node:fs'
import { resolve } from 'node:path'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import type * as Upstream from '../upstream/desktopClient'

type Wrapped = Upstream.DesktopClient & {
  start: ReturnType<typeof vi.fn>
  stop: ReturnType<typeof vi.fn>
  wake: ReturnType<typeof vi.fn>
  on: ReturnType<typeof vi.fn>
}

// Every client main.ts makes, still the real upstream client, with spies on the calls the page makes.
const made = vi.hoisted(() => [] as Wrapped[])
vi.mock('../upstream/desktopClient', async (importOriginal) => {
  const real = await importOriginal<typeof Upstream>()
  return {
    ...real,
    createDesktopClient: (opts: Upstream.DesktopClientOptions) => {
      const c = real.createDesktopClient(opts)
      const w = { ...c, start: vi.fn(c.start), stop: vi.fn(c.stop), wake: vi.fn(c.wake), on: vi.fn(c.on) } as Wrapped
      made.push(w)
      return w
    },
  }
})

// Every peer connection the page makes; an EventTarget, because the media-path watcher listens on it.
const pcs = vi.hoisted(() => [] as { iceConnectionState: string; dispatchEvent(e: Event): boolean }[])
class FakePC extends EventTarget {
  constructor() {
    super()
    pcs.push(this)
  }
  signalingState = 'have-local-offer'
  iceConnectionState = 'new'
  ontrack: unknown = null
  onconnectionstatechange: unknown = null
  onicegatheringstatechange: unknown = null
  iceGatheringState = 'complete'
  connectionState = 'new'
  localDescription: { type: string; sdp: string } | null = null
  createDataChannel() {
    return { readyState: 'connecting' }
  }
  addTransceiver() {}
  async createOffer() {
    return { type: 'offer', sdp: 'v=0\r\nfake-offer\r\n' }
  }
  async setLocalDescription(d: { type: string; sdp: string }) {
    this.localDescription = d
  }
  async setRemoteDescription() {}
  getReceivers() {
    return []
  }
  close() {}
}

const cmd = (c: string, extra: object = {}) => JSON.stringify({ v: 1, t: 'cmd', c, ...extra })
const signal = (k: string, n: number, extra: object = {}) => JSON.stringify({ v: 1, t: 'signal', k, n, ...extra })

// The Mac's hello as v2.0.1 sends it (vendored fixture).
const helloServer = JSON.stringify(
  readFileSync(
    resolve(import.meta.dirname, '../../../PorttyKit/Tests/PorttyKitTests/Fixtures/mac-v2.0.1/signal-v1.jsonl'),
    'utf8',
  )
    .split('\n')
    .filter((l) => l.trim() !== '')
    .map((l) => JSON.parse(l) as { name: string; wire: object })
    .find((f) => f.name === 'hello-server')!.wire,
)

let raw: string[]
const msgs = () => raw.map((s) => JSON.parse(s) as Record<string, unknown>)
const ofType = (t: string) => msgs().filter((m) => m.t === t)

/** A fresh page with a fake native that answers check with retry and beforeRedial with go, after native's init. */
async function loadPage(mode: 'own' | 'guest' = 'own') {
  vi.resetModules()
  made.length = 0
  pcs.length = 0
  raw = []
  vi.stubGlobal('RTCPeerConnection', FakePC)
  window.webkit = {
    messageHandlers: {
      portty: {
        postMessage: async (s: string) => {
          raw.push(s)
          const t = (JSON.parse(s) as { t: string }).t
          return t === 'check' ? 'retry' : t === 'beforeRedial' ? 'go' : undefined
        },
      },
    },
  }
  await import('../main')
  // Native answers ready with init; no client exists before it.
  expect(made.length).toBe(0)
  window.porttyBridge!.receive(cmd('init', { debug: false, mode }))
  return window.porttyBridge!.receive
}

afterEach(() => {
  // No client from one test may redial into the next.
  window.porttyBridge?.receive(cmd('suspend'))
  vi.unstubAllGlobals()
  vi.restoreAllMocks()
})

describe('page lifecycle commands', () => {
  it('suspend stops the client; resume makes a second one and never restarts the stopped one', async () => {
    const receive = await loadPage()
    expect(made.length).toBe(1)
    expect(ofType('signal.open')).toEqual([{ v: 1, t: 'signal.open', n: 1 }])

    receive(cmd('suspend'))
    expect(made[0].stop).toHaveBeenCalledTimes(1)
    // Stopping closes the signalling (and the peer connection with it).
    expect(ofType('signal.close')).toEqual([{ v: 1, t: 'signal.close', n: 1, code: 1000 }])

    receive(cmd('resume'))
    expect(made.length).toBe(2)
    expect(made[1]).not.toBe(made[0])
    expect(made[0].start).toHaveBeenCalledTimes(1)
    expect(made[1].start).toHaveBeenCalledTimes(1)
    expect(ofType('signal.open').at(-1)).toEqual({ v: 1, t: 'signal.open', n: 2 })

    // A resume while a client runs makes nothing.
    receive(cmd('resume'))
    expect(made.length).toBe(2)
  })

  it("forwards the Mac's state as a state event, and nothing from a stopped client", async () => {
    const receive = await loadPage()
    const onState = made[0].on.mock.calls.find(([e]) => e === 'state')![1] as (m: Upstream.DesktopStateMsg) => void
    onState({ state: 'display_asleep', viewers: 1, locked: false })
    const states = () => ofType('event').filter((m) => m.e === 'state')
    expect(states()).toEqual([{ v: 1, t: 'event', e: 'state', d: { s: 'display_asleep', locked: false } }])
    // The locked flag on any state counts, as the Mac viewer reads it.
    onState({ state: 'streaming', viewers: 1, locked: true })
    expect(states()[1].d).toEqual({ s: 'streaming', locked: true })

    receive(cmd('suspend'))
    onState({ state: 'streaming', viewers: 1, locked: false })
    expect(states().length).toBe(2)
  })

  it('forwards quality, the lease holder and a blocked media path, and nothing from a stopped client', async () => {
    const receive = await loadPage()
    const handler = <T>(e: string) => made[0].on.mock.calls.find(([n]) => n === e)![1] as (v: T) => void
    handler<{ slow: boolean }>('quality')({ slow: true })
    handler<Upstream.DesktopLeaseMsg>('lease')({ state: 'physical', name: '' })
    handler<Upstream.DesktopLeaseMsg>('lease')({ state: 'free', name: '' })

    // After the Mac's hello the page makes a peer connection; ICE failing before it ever checked is a blocked path.
    receive(signal('opened', 1))
    receive(signal('frame', 1, { text: helloServer }))
    await vi.waitFor(() => expect(pcs.length).toBeGreaterThan(0))
    const pc = pcs.at(-1)!
    pc.iceConnectionState = 'failed'
    pc.dispatchEvent(new Event('iceconnectionstatechange'))

    const events = () => ofType('event').filter((m) => ['quality', 'control', 'localNetwork'].includes(m.e as string))
    expect(events().map((m) => [m.e, m.d])).toEqual([
      ['quality', { slow: true }],
      ['control', { heldAtMac: true }],
      ['control', { heldAtMac: false }],
      ['localNetwork', { blocked: true }],
    ])

    receive(cmd('suspend'))
    handler<{ slow: boolean }>('quality')({ slow: false })
    expect(events().length).toBe(4)
  })

  it("wake forwards 'external' to the running client", async () => {
    const receive = await loadPage()
    receive(cmd('wake', { reason: 'external' }))
    expect(made[0].wake).toHaveBeenCalledWith('external')
  })

  it('posts status changes in order, and nothing from a stopped client', async () => {
    const receive = await loadPage()
    const onStatus = made[0].on.mock.calls.find(([e]) => e === 'status')![1] as (s: Upstream.ClientStatus) => void
    for (const kind of ['reconnecting', 'unreachable', 'streaming', 'reconnecting'] as const) onStatus({ kind })
    const statuses = () =>
      ofType('event')
        .filter((m) => m.e === 'status')
        .map((m) => (m.d as { s: string }).s)
    expect(statuses()).toEqual(['reconnecting', 'unreachable', 'streaming', 'reconnecting'])

    receive(cmd('suspend'))
    onStatus({ kind: 'streaming' })
    expect(statuses().length).toBe(4)
  })
})

describe('guest mode', () => {
  // The share server's lines as v2.0.1 sends them (vendored fixture).
  const guestWire = (name: string) =>
    JSON.stringify(
      readFileSync(
        resolve(
          import.meta.dirname,
          '../../../PorttyKit/Tests/PorttyKitTests/Fixtures/mac-v2.0.1/signal-guest-v1.jsonl',
        ),
        'utf8',
      )
        .split('\n')
        .filter((l) => l.trim() !== '')
        .map((l) => JSON.parse(l) as { name: string; wire: object })
        .find((f) => f.name === name)!.wire,
    )

  it('forwards waiting at Admit and sends no offer before admission; a second init makes no second client', async () => {
    const receive = await loadPage('guest')
    expect(made.length).toBe(1)
    receive(signal('opened', 1))
    await vi.waitFor(() => expect(ofType('signal.send').length).toBe(1))
    receive(signal('frame', 1, { text: guestWire('hello-guest') }))
    receive(signal('frame', 1, { text: guestWire('admission-waiting') }))
    await vi.waitFor(() => expect(ofType('event').some((m) => m.e === 'admission')).toBe(true))
    expect(ofType('event').find((m) => m.e === 'admission')).toEqual({
      v: 1,
      t: 'event',
      e: 'admission',
      d: { state: 'waiting' },
    })
    // Only the viewer's hello went out: no peer connection, no offer.
    expect(ofType('signal.send').map((m) => (JSON.parse(m.frame as string) as { type: string }).type)).toEqual([
      'hello',
    ])
    expect(pcs.length).toBe(0)

    receive(cmd('init', { debug: false, mode: 'own' }))
    expect(made.length).toBe(1)
  })
})

describe('noNetwork', () => {
  const spies = {
    fetch: vi.fn(),
    xhrOpen: vi.fn(),
    webSocket: vi.fn(),
    eventSource: vi.fn(),
    sendBeacon: vi.fn(),
  }

  beforeEach(() => {
    for (const s of Object.values(spies)) s.mockClear()
  })

  it('makes no request of its own through connect, close, check, beforeRedial, suspend and resume', async () => {
    const stubs = () => {
      vi.stubGlobal('fetch', spies.fetch)
      vi.stubGlobal('WebSocket', spies.webSocket)
      vi.stubGlobal('EventSource', spies.eventSource)
      vi.spyOn(XMLHttpRequest.prototype, 'open').mockImplementation(spies.xhrOpen)
      Object.defineProperty(navigator, 'sendBeacon', { value: spies.sendBeacon, configurable: true })
    }
    stubs()
    const receive = await loadPage()

    // A refused open (close before hello): the client asks check, then redials through beforeRedial.
    receive(signal('close', 1, { code: 1006 }))
    await vi.waitFor(() => expect(ofType('check').length).toBe(1))
    await vi.waitFor(() => expect(ofType('beforeRedial').length).toBe(1), { timeout: 3000 })
    await vi.waitFor(() => expect(ofType('signal.open').at(-1)).toEqual({ v: 1, t: 'signal.open', n: 2 }))

    // A full opening exchange, relayed frames both ways.
    receive(signal('opened', 2))
    await vi.waitFor(() => expect(ofType('signal.send').length).toBe(1))
    receive(signal('frame', 2, { text: helloServer }))
    await vi.waitFor(() => expect(ofType('signal.send').length).toBe(2))

    // A close after hello: straight to a redial.
    receive(signal('close', 2, { code: 1006 }))
    await vi.waitFor(() => expect(ofType('beforeRedial').length).toBe(2), { timeout: 3000 })
    await vi.waitFor(() => expect(ofType('signal.open').at(-1)).toEqual({ v: 1, t: 'signal.open', n: 3 }))

    receive(cmd('wake', { reason: 'external' }))
    receive(cmd('suspend'))
    receive(cmd('resume'))
    await vi.waitFor(() => expect(ofType('signal.open').at(-1)?.n).toBeGreaterThan(3))

    for (const [name, spy] of Object.entries(spies)) expect(spy, name).not.toHaveBeenCalled()
  })
})

describe('stage', () => {
  it('is a muted, inline video on the page that reports each picture change once', async () => {
    const { createStage } = await import('../stage/stage')
    const pictures: boolean[] = []
    const stage = createStage(document, (on) => pictures.push(on))
    expect(stage.video.isConnected).toBe(true)
    expect(stage.video.muted).toBe(true)
    for (const a of ['muted', 'autoplay', 'playsinline']) expect(stage.video.hasAttribute(a)).toBe(true)

    stage.video.dispatchEvent(new Event('loadeddata'))
    stage.video.dispatchEvent(new Event('loadeddata'))
    stage.lose()
    stage.lose()
    expect(pictures).toEqual([true, false])
  })
})

describe("the hello's shortcuts", () => {
  // HOST-SHORTCUTS-SPEC: the Ctrl+Cmd+Arrow Mac from the Phase 3 device check.
  const remapped = {
    spaceLeft: { keys: ['ControlLeft', 'MetaLeft', 'ArrowLeft'], enabled: true },
    spaceRight: { keys: ['ControlLeft', 'MetaLeft', 'ArrowRight'], enabled: true },
  }
  const withShortcuts = (shortcuts: unknown) => JSON.stringify({ ...(JSON.parse(helloServer) as object), shortcuts })
  const rightsAfter = async (hello: string) => {
    window.porttyBridge?.receive(cmd('suspend')) // a page from earlier in the same test must not redial
    const receive = await loadPage()
    receive(signal('opened', 1))
    receive(signal('frame', 1, { text: hello }))
    await vi.waitFor(() => expect(ofType('event').some((m) => m.e === 'rights')).toBe(true))
    return ofType('event').find((m) => m.e === 'rights')!.d as Record<string, unknown>
  }

  it("forwards the hello's shortcuts with the rights event", async () => {
    const d = await rightsAfter(withShortcuts(remapped))
    expect(d.shortcuts).toEqual(remapped)
    expect(d.control).toBe(true)
  })

  it('forwards no shortcuts for a v2.0.1 hello', async () => {
    const d = await rightsAfter(helloServer)
    expect('shortcuts' in d).toBe(false)
    expect(d).toEqual({ control: true, clipboard: true, surface: true, unlock: false, audio: false })
  })

  it('drops malformed shortcut entries', async () => {
    const d = await rightsAfter(
      withShortcuts({
        ...remapped,
        missionControl: { keys: ['ControlLeft', 'ArrowUp'], enabled: 'yes' },
        spotlight: { keys: ['A', 'B', 'C', 'D', 'E', 'F', 'G'], enabled: true },
      }),
    )
    expect(d.shortcuts).toEqual(remapped)
    // Nothing usable left: no shortcuts at all, and the rights still go through.
    const bad = await rightsAfter(withShortcuts({ spotlight: { keys: [1], enabled: true } }))
    expect('shortcuts' in bad).toBe(false)
    expect(bad.control).toBe(true)
  })
})
