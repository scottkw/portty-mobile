import { readFileSync } from 'node:fs'
import { resolve } from 'node:path'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { FIT, videoTransform, zoomAround } from '../../upstream/desktopCoords'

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

const ptr = (type: string, id: number, x: number, y: number, pointerType = 'touch', buttons = 0) =>
  video.dispatchEvent(
    new PointerEvent(type, {
      pointerId: id,
      pointerType,
      buttons,
      clientX: x,
      clientY: y,
      bubbles: true,
      cancelable: true,
    }),
  )
/** The Pencil (pointerId 7): the tip is buttons 1 while it touches; hover moves are buttons 0. */
const pen = (type: string, x: number, y: number, buttons = type === 'pointerup' ? 0 : 1) =>
  ptr(type, 7, x, y, 'pen', buttons)
const tap = (x = 200, y = 150, id = 1) => {
  ptr('pointerdown', id, x, y)
  vi.advanceTimersByTime(50)
  ptr('pointerup', id, x, y)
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

beforeEach(() => {
  vi.useFakeTimers()
})

afterEach(() => {
  window.porttyBridge?.receive(cmd('suspend'))
  vi.useRealTimers()
  vi.unstubAllGlobals()
  vi.restoreAllMocks()
})

describe('touch: trackpad input', () => {
  it('a one-finger drag yields relative move frames, the rmove encoding of the vectors', async () => {
    await loadPage()
    ptr('pointerdown', 1, 100, 100)
    vi.advanceTimersByTime(100)
    // Past the 8 px tap slop: the first move carries the whole 20 px.
    ptr('pointermove', 1, 120, 100)
    vi.advanceTimersByTime(100)
    // Slow (well under 200 px/s): gain 1, so 4 px and -8 px of a 400 px picture.
    ptr('pointermove', 1, 124, 92)
    ptr('pointerup', 1, 124, 92)
    expect(client.wire).toEqual([JSON.stringify({ t: 'rmove', dx: 0.05, dy: 0, e: 1 }), vector('rmove')])
  })

  it('a tap clicks at the Mac pointer after the double-tap window: btn down and up as the vectors encode them', async () => {
    await loadPage()
    at(950)
    ptr('pointerdown', 1, 30, 300)
    at(1000)
    ptr('pointerup', 1, 30, 300)
    // A single tap waits out the 300 ms double-tap window (upstream), then clicks where the Mac's pointer is.
    expect(client.wire).toEqual([])
    vi.advanceTimersByTime(300)
    expect(client.wire).toEqual([vector('btn-left-down'), vector('btn-left-up', { ts: 1000 })])
  })

  it('every click shows one ripple at the Mac pointer, gone after 150 ms', async () => {
    await loadPage()
    tap(30, 300)
    vi.advanceTimersByTime(300)
    const el = document.querySelector<HTMLElement>('.ripple')!
    // The pointer (0.5, 0.25) on the 400 x 400 picture, not the touch point.
    expect([el.style.left, el.style.top]).toEqual(['200px', '100px'])
    vi.advanceTimersByTime(150)
    expect(ripples()).toBe(0)
  })

  it('press and hold (500 ms) right-clicks at the pointer, as btn-right-down encodes it', async () => {
    await loadPage()
    client.emit('cursor', { x: 0.75, y: 0.5, e: 1 })
    at(1500)
    ptr('pointerdown', 1, 50, 50)
    at(2000)
    expect(client.wire).toEqual([vector('btn-right-down'), vector('btn-right-down', { d: false })])
    expect(ripples()).toBe(1)
    ptr('pointerup', 1, 50, 50)
    expect(client.wire.length).toBe(2)
  })

  it('a double tap double-clicks; tap then drag presses, moves and releases', async () => {
    await loadPage()
    tap()
    vi.advanceTimersByTime(100)
    tap()
    const kinds = () => client.wire.map((s) => JSON.parse(s) as { t: string; d?: boolean; b?: number })
    expect(kinds().map((m) => [m.t, m.d])).toEqual([
      ['btn', true],
      ['btn', false],
      ['btn', true],
      ['btn', false],
    ])
    client.wire.length = 0
    vi.advanceTimersByTime(1000)

    tap()
    vi.advanceTimersByTime(100)
    ptr('pointerdown', 1, 200, 150)
    ptr('pointermove', 1, 230, 150)
    ptr('pointerup', 1, 230, 150)
    expect(kinds().map((m) => m.t)).toEqual(['btn', 'rmove', 'btn'])
    expect([kinds()[0].d, kinds()[2].d]).toEqual([true, false])
  })

  it('a two-finger drag scrolls; a two-finger tap right-clicks; a two-finger double-tap does not', async () => {
    await loadPage()
    ptr('pointerdown', 1, 100, 100)
    ptr('pointerdown', 2, 200, 100)
    vi.advanceTimersByTime(50)
    ptr('pointermove', 1, 100, 80)
    ptr('pointermove', 2, 200, 80)
    ptr('pointerup', 1, 100, 80)
    ptr('pointerup', 2, 200, 80)
    const sent = () => client.wire.map((s) => JSON.parse(s) as { t: string; b?: number; d?: boolean })
    expect(sent().map((m) => m.t)).toContain('wheel')
    expect(sent().some((m) => m.t === 'btn')).toBe(false)
    client.wire.length = 0
    vi.advanceTimersByTime(1000)

    const twoTap = () => {
      ptr('pointerdown', 1, 100, 100)
      ptr('pointerdown', 2, 200, 100)
      vi.advanceTimersByTime(50)
      ptr('pointerup', 1, 100, 100)
      ptr('pointerup', 2, 200, 100)
    }
    twoTap()
    expect(client.wire).toEqual([])
    vi.advanceTimersByTime(300)
    expect(sent().map((m) => [m.t, m.b, m.d])).toEqual([
      ['btn', 2, true],
      ['btn', 2, false],
    ])
    client.wire.length = 0
    vi.advanceTimersByTime(1000)

    // Two two-finger taps within 300 ms are Fit (local), never a right click.
    twoTap()
    vi.advanceTimersByTime(200)
    twoTap()
    vi.advanceTimersByTime(1000)
    expect(client.wire).toEqual([])
  })

  it('a mouse never drives the trackpad: it clicks where it points, not at the Mac pointer', async () => {
    await loadPage()
    ptr('pointerdown', 8, 100, 100, 'mouse', 1)
    ptr('pointerup', 8, 100, 100, 'mouse')
    vi.advanceTimersByTime(1000)
    const frames = client.wire.map((s) => JSON.parse(s) as { t: string; x?: number; y?: number })
    expect(frames.map((f) => [f.t, f.x, f.y])).toEqual([
      ['btn', 0.25, 0.25],
      ['btn', 0.25, 0.25],
    ])
  })
})

describe('touch: the input gate', () => {
  it('View Only sends nothing and posts one inputBlocked per 10 s', async () => {
    await loadPage({ mode: 'view' })
    const before = events('inputBlocked').length
    tap()
    vi.advanceTimersByTime(400)
    tap()
    ptr('pointerdown', 1, 100, 100)
    ptr('pointermove', 1, 150, 100)
    ptr('pointerup', 1, 150, 100)
    vi.advanceTimersByTime(1000)
    expect(client.wire).toEqual([])
    expect(ripples()).toBe(0)
    expect(events('inputBlocked').slice(before)).toEqual([{ reason: 'viewOnly' }])
  })

  it('a locked Mac sends nothing and posts the locked inputBlocked once per 10 s', async () => {
    await loadPage()
    client.emit('state', { state: 'streaming', viewers: 1, locked: true })
    tap()
    vi.advanceTimersByTime(400)
    tap()
    vi.advanceTimersByTime(400)
    expect(client.wire).toEqual([])
    expect(events('inputBlocked')).toEqual([{ reason: 'locked' }])
    vi.advanceTimersByTime(10_000)
    tap()
    vi.advanceTimersByTime(400)
    expect(events('inputBlocked')).toEqual([{ reason: 'locked' }, { reason: 'locked' }])

    // Unlocked: clicks go again.
    client.emit('state', { state: 'streaming', viewers: 1, locked: false })
    tap()
    vi.advanceTimersByTime(400)
    expect(client.wire.length).toBe(2)

    // A new lock says so on its first blocked tap, even inside the 10 s; the locked state alone counts as locked too.
    client.emit('state', { state: 'locked', viewers: 1, locked: false })
    tap()
    vi.advanceTimersByTime(400)
    expect(client.wire.length).toBe(2)
    expect(events('inputBlocked').length).toBe(3)
  })

  it('reconnecting pauses input with no frame, no ripple and no notice', async () => {
    await loadPage()
    client.emit('status', { kind: 'reconnecting' })
    tap()
    ptr('pointerdown', 1, 100, 100)
    ptr('pointermove', 1, 150, 100)
    ptr('pointerup', 1, 150, 100)
    vi.advanceTimersByTime(1000)
    expect(client.wire).toEqual([])
    expect(ripples()).toBe(0)
    expect(events('inputBlocked')).toEqual([])
  })

  it('View Only coming on under a held drag lets go of the button', async () => {
    await loadPage()
    tap()
    vi.advanceTimersByTime(100)
    ptr('pointerdown', 1, 200, 150)
    ptr('pointermove', 1, 230, 150)
    expect(JSON.parse(client.wire[0])).toMatchObject({ t: 'btn', d: true })
    client.wire.length = 0
    receive(cmd('mode', { mode: 'view' }))
    expect(client.wire).toEqual([JSON.stringify({ t: 'release' })])
    ptr('pointermove', 1, 260, 150)
    ptr('pointerup', 1, 260, 150)
    expect(client.wire.length).toBe(1)
  })

  it('a tap before the first pointer report asks for one and clicks when it comes; in View Only it asks nothing', async () => {
    await loadPage({ mode: 'view' })
    // A new surface forgets the pointer; in View Only nothing is asked of the Mac.
    client.epoch = 2
    client.emit('surface', { e: 2, kind: 'display', id: 1, name: 'Main Display', w: 400, h: 400, reason: '' })
    expect(client.wire).toEqual([])

    receive(cmd('mode', { mode: 'control' }))
    tap()
    vi.advanceTimersByTime(300)
    expect(client.wire).toEqual([JSON.stringify({ t: 'rmove', dx: 0, dy: 0, e: 2 })])
    client.emit('cursor', { x: 0.1, y: 0.2, e: 2 })
    expect(client.wire.slice(1).map((s) => JSON.parse(s).t)).toEqual(['btn', 'btn'])
  })
})

describe('touch: direct mode', () => {
  // The pinch below moves finger 1 (1.5x around (175, 200)), then finger 2 (2x around the centre), as zoomAround steps.
  const at2x = zoomAround(zoomAround(FIT, 1.5, 175, 200, 400, 400), 2, 200, 200, 400, 400)
  const pinch2x = () => {
    ptr('pointerdown', 1, 150, 200)
    ptr('pointerdown', 2, 250, 200)
    ptr('pointermove', 1, 100, 200)
    ptr('pointermove', 2, 300, 200)
    ptr('pointerup', 1, 0, 0)
    ptr('pointerup', 2, 0, 0)
  }
  const sent = () => client.wire.map((s) => JSON.parse(s) as Record<string, unknown>)
  const direct = async (mode = 'control') => {
    await loadPage({ mode })
    receive(cmd('touchMode', { mode: 'direct' }))
    client.wire.length = 0
  }

  it('a tap clicks at once where the finger landed, and shows the ripple there', async () => {
    await direct()
    at(950)
    ptr('pointerdown', 1, 100, 300)
    at(1000)
    ptr('pointerup', 1, 101, 300)
    expect(client.wire).toEqual([
      vector('btn-left-down', { x: 0.25, y: 0.75, ts: 1000 }),
      vector('btn-left-up', { x: 0.25, y: 0.75, ts: 1000 }),
    ])
    const el = document.querySelector<HTMLElement>('.ripple')!
    expect([el.style.left, el.style.top]).toEqual(['100px', '300px'])
    // No trackpad click at the Mac pointer follows the double-tap window.
    vi.advanceTimersByTime(1000)
    expect(client.wire.length).toBe(2)
    // Two taps are two clicks, each with its own time: the Mac makes them a double-click.
    tap(100, 300)
    expect(sent().map((m) => [m.t, m.d])).toEqual([
      ['btn', true],
      ['btn', false],
      ['btn', true],
      ['btn', false],
    ])
  })

  it('a one-finger drag presses where it landed, moves absolutely with the heartbeat, and releases', async () => {
    await direct()
    ptr('pointerdown', 1, 100, 100)
    // Inside the 8 px tap slop: nothing yet.
    ptr('pointermove', 1, 104, 100)
    expect(client.wire).toEqual([])
    ptr('pointermove', 1, 120, 100)
    expect(sent()).toMatchObject([
      { t: 'btn', b: 0, d: true, x: 0.25, y: 0.25 },
      { t: 'move', x: 0.3, y: 0.25, e: 1 },
    ])
    client.wire.length = 0
    vi.advanceTimersByTime(1000)
    expect(client.wire).toEqual([vector('hb')])
    ptr('pointermove', 1, 140, 120)
    ptr('pointerup', 1, 140, 120)
    expect(sent().slice(1)).toMatchObject([
      { t: 'move', x: 0.35, y: 0.3 },
      { t: 'btn', b: 0, d: false, x: 0.35, y: 0.3 },
    ])
    client.wire.length = 0
    vi.advanceTimersByTime(2000)
    expect(client.wire).toEqual([])
    expect(ripples()).toBe(0)
  })

  it('press and hold right-clicks at the point, once', async () => {
    await direct()
    ptr('pointerdown', 1, 50, 50)
    vi.advanceTimersByTime(500)
    expect(sent()).toMatchObject([
      { t: 'btn', b: 2, d: true, x: 0.125, y: 0.125 },
      { t: 'btn', b: 2, d: false, x: 0.125, y: 0.125 },
    ])
    expect(ripples()).toBe(1)
    ptr('pointerup', 1, 50, 50)
    expect(client.wire.length).toBe(2)
  })

  it('a two-finger tap right-clicks at the midpoint; a two-finger drag scrolls at 1x', async () => {
    await direct()
    ptr('pointerdown', 1, 100, 100)
    ptr('pointerdown', 2, 200, 100)
    vi.advanceTimersByTime(50)
    ptr('pointerup', 1, 100, 100)
    ptr('pointerup', 2, 200, 100)
    expect(client.wire).toEqual([])
    vi.advanceTimersByTime(300)
    expect(sent()).toMatchObject([
      { t: 'btn', b: 2, d: true, x: 0.375, y: 0.25 },
      { t: 'btn', b: 2, d: false, x: 0.375, y: 0.25 },
    ])
    client.wire.length = 0
    vi.advanceTimersByTime(1000)

    ptr('pointerdown', 1, 100, 100)
    ptr('pointerdown', 2, 200, 100)
    ptr('pointermove', 1, 100, 80)
    ptr('pointermove', 2, 200, 80)
    ptr('pointerup', 1, 100, 80)
    ptr('pointerup', 2, 200, 80)
    expect(sent().map((m) => m.t)).toContain('wheel')
    expect(sent().some((m) => m.t === 'btn' || m.t === 'move')).toBe(false)
  })

  it('zoomed, a two-finger drag pans the picture with the fingers and sends nothing, even in View Only', async () => {
    await direct('view')
    pinch2x()
    expect(video.style.transform).toBe(videoTransform(at2x))
    vi.advanceTimersByTime(1000)
    ptr('pointerdown', 1, 100, 100)
    ptr('pointerdown', 2, 200, 100)
    // Both fingers in small steps, so the pair reads as a drag rather than a pinch.
    for (let k = 1; k <= 10; k++) {
      ptr('pointermove', 1, 100 + 3 * k, 100 + 2 * k)
      ptr('pointermove', 2, 200 + 3 * k, 100 + 2 * k)
    }
    ptr('pointerup', 1, 130, 120)
    ptr('pointerup', 2, 230, 120)
    const panned = videoTransform({ scale: 2, tx: at2x.tx + 30, ty: at2x.ty + 20 })
    expect(video.style.transform).toBe(panned)
    expect(client.wire).toEqual([])
    expect(events('inputBlocked')).toEqual([])
    // The Mac pointer report does not pan a direct-mode view.
    client.emit('cursor', { x: 0.99, y: 0.5, e: 1 })
    expect(video.style.transform).toBe(panned)
  })

  it('a zoomed tap clicks the picture point under the finger', async () => {
    await direct()
    pinch2x()
    vi.advanceTimersByTime(1000)
    client.wire.length = 0
    // Stage (0, 0) is picture point (-tx, -ty) / 800 on the 800 px zoomed picture.
    tap(0, 0)
    expect(sent()[0]).toMatchObject({ t: 'btn', x: -at2x.tx / 800, y: -at2x.ty / 800 })
  })

  it('View Only and reconnecting drop direct input; the View Only notice shows', async () => {
    await direct('view')
    tap(100, 100)
    ptr('pointerdown', 1, 100, 100)
    ptr('pointermove', 1, 150, 100)
    ptr('pointerup', 1, 150, 100)
    vi.advanceTimersByTime(1000)
    expect(client.wire).toEqual([])
    expect(ripples()).toBe(0)
    expect(events('inputBlocked')).toEqual([{ reason: 'viewOnly' }])

    receive(cmd('mode', { mode: 'control' }))
    client.emit('status', { kind: 'reconnecting' })
    tap(100, 100)
    vi.advanceTimersByTime(1000)
    expect(client.wire).toEqual([])
  })

  it('back in trackpad mode a tap clicks at the Mac pointer again; an unknown mode changes nothing', async () => {
    await direct()
    receive(cmd('touchMode', { mode: 'sideways' }))
    tap(100, 300)
    expect(sent()[0]).toMatchObject({ x: 0.25, y: 0.75 })
    vi.advanceTimersByTime(1000)
    client.wire.length = 0
    receive(cmd('touchMode', { mode: 'trackpad' }))
    tap(100, 300)
    expect(client.wire).toEqual([])
    vi.advanceTimersByTime(300)
    expect(sent()[0]).toMatchObject({ t: 'btn', x: 0.5, y: 0.25 })
  })
})

describe('touch: Apple Pencil', () => {
  const sent = () => client.wire.map((s) => JSON.parse(s) as Record<string, unknown>)

  for (const mode of ['trackpad', 'direct'] as const) {
    it(`in ${mode} mode the tip presses where it lands, drags with the heartbeat and releases on lift`, async () => {
      await loadPage()
      receive(cmd('touchMode', { mode }))
      client.wire.length = 0
      at(1000)
      pen('pointerdown', 100, 300)
      expect(client.wire).toEqual([vector('btn-left-down', { x: 0.25, y: 0.75, ts: 1000 })])
      const el = document.querySelector<HTMLElement>('.ripple')!
      expect([el.style.left, el.style.top]).toEqual(['100px', '300px'])
      pen('pointermove', 120, 300)
      expect(client.wire[1]).toBe(JSON.stringify({ t: 'move', x: 0.3, y: 0.75, e: 1 }))
      vi.advanceTimersByTime(1000)
      expect(client.wire[2]).toBe(vector('hb'))
      pen('pointerup', 140, 320)
      expect(sent()[3]).toMatchObject({ t: 'btn', b: 0, d: false, x: 0.35, y: 0.8 })
      client.wire.length = 0
      vi.advanceTimersByTime(2000)
      expect(client.wire).toEqual([])
    })
  }

  it('hover (pen moves with no buttons) sends only droppable moves, never a click', async () => {
    await loadPage()
    pen('pointermove', 200, 100, 0)
    pen('pointermove', 100, 200, 0)
    expect(client.wire).toEqual([vector('move'), JSON.stringify({ t: 'move', x: 0.25, y: 0.5, e: 1 })])
    expect(ripples()).toBe(0)
  })

  it('fingers are ignored while the pen touches, and work again after it lifts', async () => {
    await loadPage()
    pen('pointerdown', 100, 100)
    client.wire.length = 0
    ptr('pointerdown', 1, 200, 200)
    ptr('pointermove', 1, 240, 200)
    ptr('pointerup', 1, 240, 200)
    tap(300, 300, 2)
    vi.advanceTimersByTime(1000)
    expect(sent().map((m) => m.t)).toEqual(['hb'])
    pen('pointerup', 100, 100)
    client.wire.length = 0
    tap(300, 300, 3)
    vi.advanceTimersByTime(300)
    expect(sent().map((m) => m.t)).toEqual(['btn', 'btn'])
  })

  it('a pen down in View Only sends nothing and shows the notice; a cancelled stroke lets go of the button', async () => {
    await loadPage({ mode: 'view' })
    pen('pointerdown', 100, 100)
    pen('pointermove', 150, 100)
    pen('pointerup', 150, 100)
    expect(client.wire).toEqual([])
    expect(events('inputBlocked')).toEqual([{ reason: 'viewOnly' }])

    receive(cmd('mode', { mode: 'control' }))
    pen('pointerdown', 100, 100)
    client.wire.length = 0
    pen('pointercancel', 0, 0, 0)
    expect(sent()).toMatchObject([{ t: 'btn', b: 0, d: false, x: 0.25, y: 0.25 }])
  })
})

describe('zoom', () => {
  // pinchTo(200) moves finger 1 first (scale 1.5 around (175, 200)), then finger 2 (scale 2 around the centre); each
  // step keeps its own centre fixed (zoomAround).
  const at2x = zoomAround(zoomAround(FIT, 1.5, 175, 200, 400, 400), 2, 200, 200, 400, 400)
  const zooms = () => events('zoom') as { scale: number; fit: boolean }[]
  /** Two fingers 100 px apart around (cx, cy), spread to `spread` px apart, still down. */
  const pinchTo = (spread: number, cx = 200, cy = 200) => {
    ptr('pointerdown', 1, cx - 50, cy)
    ptr('pointerdown', 2, cx + 50, cy)
    ptr('pointermove', 1, cx - spread / 2, cy)
    ptr('pointermove', 2, cx + spread / 2, cy)
  }
  const lift = () => {
    ptr('pointerup', 1, 0, 0)
    ptr('pointerup', 2, 0, 0)
  }
  const twoTap = () => {
    ptr('pointerdown', 1, 100, 100)
    ptr('pointerdown', 2, 200, 100)
    vi.advanceTimersByTime(50)
    ptr('pointerup', 1, 100, 100)
    ptr('pointerup', 2, 200, 100)
  }

  it('a pinch zooms anchored at its centre, clamped to 1x..5x, sends nothing to the Mac and works in View Only', async () => {
    await loadPage({ mode: 'view' })
    pinchTo(200)
    expect(video.style.transform).toBe(videoTransform(at2x))
    expect(zooms().at(-1)).toEqual({ scale: 2, fit: false })
    pinchTo(700)
    lift()
    expect(zooms().at(-1)).toEqual({ scale: 5, fit: false })
    expect(client.wire).toEqual([])
    expect(events('inputBlocked')).toEqual([])

    pinchTo(20)
    lift()
    expect(zooms().at(-1)).toEqual({ scale: 1, fit: false })
    expect(video.style.transform).toBe('')
  })

  it('moves and scrolls are divided by the zoom; a click ripples where the Mac pointer is drawn', async () => {
    await loadPage()
    pinchTo(200)
    lift()
    vi.advanceTimersByTime(1000)
    client.wire.length = 0
    ptr('pointerdown', 1, 100, 100)
    vi.advanceTimersByTime(100)
    ptr('pointermove', 1, 120, 100)
    ptr('pointerup', 1, 120, 100)
    expect(client.wire).toEqual([JSON.stringify({ t: 'rmove', dx: 0.025, dy: 0, e: 1 })])
    client.wire.length = 0

    // The pointer (0.6, 0.5) is at stage (240, 200) at 1x, drawn where the zoom puts that point.
    client.emit('cursor', { x: 0.6, y: 0.5, e: 1 })
    vi.advanceTimersByTime(1000)
    tap()
    vi.advanceTimersByTime(300)
    const el = document.querySelector<HTMLElement>('.ripple')!
    expect([el.style.left, el.style.top]).toEqual([`${2 * 240 + at2x.tx}px`, `${2 * 200 + at2x.ty}px`])
  })

  it('zoomed in trackpad mode, the view pans to keep the Mac pointer 32 px inside the edge', async () => {
    await loadPage()
    pinchTo(200)
    lift()
    // (0.95, 0.5) is stage x 380 at 1x, drawn at 560 at 2x: the view pans so it sits at 368.
    client.emit('cursor', { x: 0.95, y: 0.5, e: 1 })
    expect(video.style.transform).toBe('translate(-392px, -200px) scale(2)')
    expect(zooms().at(-1)).toEqual({ scale: 2, fit: false })
  })

  it('a two-finger double-tap and the fit command animate to Fit over 200 ms and post zoom fit', async () => {
    await loadPage()
    pinchTo(300)
    lift()
    vi.advanceTimersByTime(1000)
    twoTap()
    vi.advanceTimersByTime(200)
    twoTap()
    expect(zooms().at(-1)).toEqual({ scale: 1, fit: true })
    expect(video.style.transform).toBe('')
    expect(video.style.transition).toContain('200ms')
    vi.advanceTimersByTime(200)
    expect(video.style.transition).toBe('')

    pinchTo(300)
    lift()
    receive(cmd('fit'))
    expect(zooms().at(-1)).toEqual({ scale: 1, fit: true })
    expect(video.style.transform).toBe('')
  })

  it('under Reduce Motion the fit is instant', async () => {
    vi.stubGlobal('matchMedia', (q: string) => ({ matches: q === '(prefers-reduced-motion: reduce)' }))
    await loadPage()
    vi.stubGlobal('matchMedia', (q: string) => ({ matches: q === '(prefers-reduced-motion: reduce)' }))
    pinchTo(300)
    lift()
    receive(cmd('fit'))
    expect(video.style.transform).toBe('')
    expect(video.style.transition).toBe('')
  })

  it('picture fractions map to the stage point through the zoomed rect', async () => {
    const { createZoom } = await import('../zoom')
    const v = document.createElement('video')
    for (const [k, val] of Object.entries({ clientWidth: 400, clientHeight: 400, videoWidth: 400, videoHeight: 400 }))
      Object.defineProperty(v, k, { value: val })
    const z = createZoom(v, () => {}, window)
    z.pinch(2, 200, 200)
    expect(z.toStage(0.25, 0.25)).toEqual({ x: 0, y: 0 })
  })
})
