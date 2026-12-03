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

const ptr = (type: string, id: number, x: number, y: number, pointerType = 'touch') =>
  video.dispatchEvent(
    new PointerEvent(type, { pointerId: id, pointerType, clientX: x, clientY: y, bubbles: true, cancelable: true }),
  )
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

  it('a pen pointer (and a mouse) produces nothing here', async () => {
    await loadPage()
    ptr('pointerdown', 7, 100, 100, 'pen')
    ptr('pointermove', 7, 150, 150, 'pen')
    ptr('pointerup', 7, 150, 150, 'pen')
    ptr('pointerdown', 8, 100, 100, 'mouse')
    ptr('pointerup', 8, 100, 100, 'mouse')
    vi.advanceTimersByTime(1000)
    expect(client.wire).toEqual([])
    expect(ripples()).toBe(0)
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

  it('a stage point maps to the picture through the zoomed rect, so a zoomed click lands on the right Mac point', async () => {
    const { createZoom } = await import('../zoom')
    const v = document.createElement('video')
    for (const [k, val] of Object.entries({ clientWidth: 400, clientHeight: 400, videoWidth: 400, videoHeight: 400 }))
      Object.defineProperty(v, k, { value: val })
    const z = createZoom(v, () => {}, window)
    expect(z.toPicture(200, 200)).toEqual({ x: 0.5, y: 0.5 })
    z.pinch(2, 200, 200)
    expect(z.toPicture(200, 200)).toEqual({ x: 0.5, y: 0.5 })
    expect(z.toPicture(0, 0)).toEqual({ x: 0.25, y: 0.25 })
    expect(z.toStage(0.25, 0.25)).toEqual({ x: 0, y: 0 })
  })
})
