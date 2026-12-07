import { readFileSync } from 'node:fs'
import { resolve } from 'node:path'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'

// The page with a scripted client in place of the forked one. Its sendInput is the fake data channel: every frame the
// page would put on the wire lands in `wire`, as the JSON text the real client sends.
interface FakeClient {
  handlers: Map<string, Set<(v: unknown) => void>>
  emit(e: string, v: unknown): void
  wire: string[]
  epoch: number | null
  channelOpen: boolean
}
const made = vi.hoisted(() => [] as FakeClient[])
vi.mock('../../upstream/desktopClient', () => ({
  createDesktopClient: () => {
    const handlers = new Map<string, Set<(v: unknown) => void>>()
    const c: FakeClient = {
      handlers,
      emit: (e, v) => handlers.get(e)?.forEach((h) => h(v)),
      wire: [],
      epoch: 1,
      channelOpen: true,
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
        if (!c.channelOpen) return false
        c.wire.push(JSON.stringify(msg))
        return true
      },
      currentEpoch: () => c.epoch,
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

let video: HTMLVideoElement
let client: FakeClient
let receive: (json: string) => void

/** Advances the fake clock to an absolute performance.now() value. */
const at = (ms: number) => vi.advanceTimersByTime(ms - performance.now())

/** A pointer event on `el` (the stage unless given). */
const ptr = (type: string, id: number, x: number, y: number, el: HTMLElement = video, pointerType = 'touch') =>
  el.dispatchEvent(
    new PointerEvent(type, { pointerId: id, pointerType, clientX: x, clientY: y, bubbles: true, cancelable: true }),
  )
const tap = (x: number, y: number, el: HTMLElement = video, id = 1) => {
  ptr('pointerdown', id, x, y, el)
  vi.advanceTimersByTime(50)
  ptr('pointerup', id, x, y, el)
}
const ripples = () => document.querySelectorAll('.ripple').length

/**
 * A fresh page on a 400 x 400 stage showing a 400 x 400 picture (so a stage pixel is 1/400 of the picture), streaming,
 * in Control, with the input channel open and the Mac's pointer at (0.5, 0.25) on surface epoch 1.
 */
async function loadPage({ mode = 'control' } = {}) {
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
  for (const [k, v] of Object.entries({ clientWidth: 400, clientHeight: 400, videoWidth: 400, videoHeight: 400 }))
    Object.defineProperty(video, k, { value: v, configurable: true })
  client = made[0]
  client.emit('rights', { control: true, clipboard: true, surface: true })
  client.emit('caps', { audio: false, unlock: false })
  client.emit('status', { kind: 'streaming' })
  receive(cmd('mode', { mode }))
  client.emit('surface', { e: 1, kind: 'display', id: 1, name: 'Main Display', w: 400, h: 400, reason: '' })
  client.emit('input', { open: true })
  client.emit('cursor', { x: 0.5, y: 0.25, e: 1 })
  client.wire.length = 0
}

// Inside jsdom's 1024 x 768 viewport: the stage on top, the fold band, then the pad.
const STAGE = { x: 0, y: 0, w: 400, h: 400 }
const FOLD = { x: 0, y: 401, w: 400, h: 40 }
const PAD = { x: 8, y: 450, w: 384, h: 200 }
const laptopOn = (patch: Record<string, unknown> = {}) =>
  receive(cmd('laptopLayout', { on: true, stage: STAGE, pad: PAD, fold: FOLD, ...patch }))
const pad = () => [...document.querySelectorAll<HTMLElement>('div')].find((d) => d.textContent === 'Trackpad') ?? null
const sent = () => client.wire.map((s) => JSON.parse(s) as { t: string; b?: number; d?: boolean })

beforeEach(() => {
  vi.useFakeTimers()
})

afterEach(() => {
  window.porttyBridge?.receive(cmd('suspend'))
  vi.useRealTimers()
  vi.unstubAllGlobals()
  vi.restoreAllMocks()
})

describe('laptop layout: the pad', () => {
  it('padTapClicks: a one-finger tap on the pad clicks at the Mac pointer exactly as the Phase 3 trackpad tap', async () => {
    await loadPage()
    laptopOn()
    const el = pad()!
    expect(el.getAttribute('aria-hidden')).toBe('true')
    expect([el.style.left, el.style.top, el.style.width, el.style.height]).toEqual(['8px', '450px', '384px', '200px'])
    at(950)
    ptr('pointerdown', 1, 200, 550, el)
    at(1000)
    ptr('pointerup', 1, 200, 550, el)
    vi.advanceTimersByTime(300)
    expect(client.wire).toEqual([vector('btn-left-down'), vector('btn-left-up', { ts: 1000 })])
    expect(ripples()).toBe(1)
  })

  it('padDragMoves: a one-finger drag moves the pointer; a two-finger drag scrolls; the pad steps to its pressed fill', async () => {
    await loadPage()
    laptopOn()
    const el = pad()!
    ptr('pointerdown', 1, 100, 500, el)
    expect(el.style.background).toBe('rgb(44, 44, 46)')
    vi.advanceTimersByTime(100)
    ptr('pointermove', 1, 120, 500, el)
    ptr('pointerup', 1, 120, 500, el)
    expect(sent().map((m) => m.t)).toEqual(['rmove'])
    // Down for 100 ms already: the fill steps back at once.
    vi.advanceTimersByTime(0)
    expect(el.style.background).toBe('rgb(28, 28, 30)')
    client.wire.length = 0
    vi.advanceTimersByTime(1000)

    ptr('pointerdown', 1, 100, 500, el)
    ptr('pointerdown', 2, 200, 500, el)
    vi.advanceTimersByTime(50)
    ptr('pointermove', 1, 100, 480, el)
    ptr('pointermove', 2, 200, 480, el)
    ptr('pointerup', 1, 100, 480, el)
    ptr('pointerup', 2, 200, 480, el)
    expect(sent().map((m) => m.t)).toContain('wheel')
    expect(sent().some((m) => m.t === 'btn')).toBe(false)
  })

  it('directModeNotApplied: with direct touch stored, the pad still behaves as a trackpad; off restores direct', async () => {
    await loadPage()
    receive(cmd('touchMode', { mode: 'direct' }))
    laptopOn()
    tap(30, 500, pad()!)
    vi.advanceTimersByTime(300)
    // At the Mac pointer (0.5, 0.25), not where the finger landed.
    expect(sent().map((m) => [m.t, m.b, m.d])).toEqual([
      ['btn', 0, true],
      ['btn', 0, false],
    ])
    client.wire.length = 0
    vi.advanceTimersByTime(1000)
    receive(cmd('laptopLayout', { on: false }))
    // Direct mode again: a stage tap clicks at once where the finger landed.
    tap(100, 100)
    const clicks = client.wire
      .map((s) => JSON.parse(s) as { t: string; x?: number; y?: number })
      .filter((m) => m.t === 'btn')
    expect(clicks.length).toBe(2)
    expect([clicks[0].x, clicks[0].y]).toEqual([0.25, 0.25])
  })

  it('viewOnlyBlocksPad: in View Only a pad tap sends nothing and posts one inputBlocked', async () => {
    await loadPage({ mode: 'view' })
    const before = events('inputBlocked').length
    laptopOn()
    tap(200, 550, pad()!)
    vi.advanceTimersByTime(400)
    expect(client.wire).toEqual([])
    expect(events('inputBlocked').slice(before)).toEqual([{ reason: 'viewOnly' }])
  })
})

describe('laptop layout: the stage', () => {
  it('stageTapSendsNothing: a one-finger tap on the stage sends no frame and posts one stageTap', async () => {
    await loadPage()
    laptopOn()
    tap(200, 200)
    vi.advanceTimersByTime(400)
    expect(client.wire).toEqual([])
    expect(ripples()).toBe(0)
    expect(events('stageTap')).toEqual([{}])
    // Press and hold and a drag send nothing either.
    ptr('pointerdown', 1, 100, 100)
    vi.advanceTimersByTime(600)
    ptr('pointermove', 1, 150, 100)
    ptr('pointerup', 1, 150, 100)
    vi.advanceTimersByTime(400)
    expect(client.wire).toEqual([])
  })

  it('stageTapThrottled: stageTap posts at most once per 10 s', async () => {
    await loadPage()
    laptopOn()
    tap(200, 200)
    vi.advanceTimersByTime(400)
    tap(200, 200)
    vi.advanceTimersByTime(400)
    expect(events('stageTap').length).toBe(1)
    vi.advanceTimersByTime(10_000)
    tap(200, 200)
    vi.advanceTimersByTime(400)
    expect(events('stageTap').length).toBe(2)
  })

  it('stagePinchStillZooms: a pinch on the stage zooms and sends nothing', async () => {
    await loadPage()
    laptopOn()
    ptr('pointerdown', 1, 150, 200)
    ptr('pointerdown', 2, 250, 200)
    ptr('pointermove', 1, 100, 200)
    ptr('pointermove', 2, 300, 200)
    ptr('pointerup', 1, 0, 0)
    ptr('pointerup', 2, 0, 0)
    const zooms = events('zoom') as { scale: number }[]
    expect(zooms.at(-1)?.scale).toBe(2)
    expect(client.wire).toEqual([])
    expect(events('stageTap')).toEqual([])
  })

  it('foldTouchIgnored: a touch that starts in the fold band does nothing and posts no stageTap', async () => {
    await loadPage()
    laptopOn()
    tap(200, 420)
    vi.advanceTimersByTime(400)
    expect(client.wire).toEqual([])
    expect(events('stageTap')).toEqual([])
  })

  it('a Pencil on the stage is ignored in laptop layout (relative pointer only)', async () => {
    await loadPage()
    laptopOn()
    ptr('pointerdown', 7, 100, 100, video, 'pen')
    ptr('pointerup', 7, 100, 100, video, 'pen')
    vi.advanceTimersByTime(400)
    expect(client.wire).toEqual([])
  })
})

describe('laptop layout: commands', () => {
  it('invalidLayoutIgnored: NaN, negative or out-of-viewport rects leave the previous layout', async () => {
    await loadPage()
    laptopOn()
    const el = pad()!
    const placed = () => [el.style.left, el.style.top, el.style.width, el.style.height, video.style.left]
    for (const patch of [
      { fold: 'x' },
      { stage: null },
      { pad: { ...PAD, w: Number.NaN } },
      { pad: { ...PAD, x: 20, h: -1 } },
      { pad: { ...PAD, x: 20 }, stage: { ...STAGE, x: -5 } },
      { pad: { ...PAD, x: 20, y: 700 } },
      { pad: { ...PAD, x: 20 }, fold: { ...FOLD, w: Number.POSITIVE_INFINITY } },
    ]) {
      laptopOn(patch)
      expect(placed(), JSON.stringify(patch)).toEqual(['8px', '450px', '384px', '200px', '0px'])
    }
    expect(el.isConnected).toBe(true)
    expect(video.style.height).toBe('400px')
  })

  it('edgeFoldAccepted: a fold starting up to 1 point outside the window applies, clamped to 0 (WR-03)', async () => {
    await loadPage()
    laptopOn({ fold: { ...FOLD, x: -0.5 }, pad: { ...PAD, x: 12 } })
    const el = pad()!
    expect(el.isConnected).toBe(true)
    expect(el.style.left).toBe('12px')
  })

  it('offRestores: off removes the pad and a stage tap clicks again (trackpad mode)', async () => {
    await loadPage()
    laptopOn()
    receive(cmd('laptopLayout', { on: false }))
    expect(pad()).toBeNull()
    expect(video.style.height).toBe('')
    tap(200, 200)
    vi.advanceTimersByTime(300)
    expect(sent().map((m) => [m.t, m.d])).toEqual([
      ['btn', true],
      ['btn', false],
    ])
    expect(events('stageTap')).toEqual([])
  })
})
