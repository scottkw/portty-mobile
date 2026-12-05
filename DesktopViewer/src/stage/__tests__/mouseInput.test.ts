import { readFileSync } from 'node:fs'
import { resolve } from 'node:path'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { FIT, videoTransform, zoomAround } from '../../upstream/desktopCoords'
import { attachMouseRouter } from '../stage'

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

/** Advances the fake clock to an absolute performance.now() value. */
const at = (ms: number) => vi.advanceTimersByTime(ms - performance.now())
const frame = () => vi.advanceTimersByTime(20)

const ptr = (type: string, x: number, y: number, pointerType = 'mouse', button = 0, buttons = 0, id = 8) =>
  video.dispatchEvent(
    new PointerEvent(type, { pointerId: id, pointerType, button, buttons, clientX: x, clientY: y, bubbles: true }),
  )
const wheel = (init: WheelEventInit) =>
  video.dispatchEvent(new WheelEvent('wheel', { clientX: 200, clientY: 100, bubbles: true, cancelable: true, ...init }))
const ripples = () => document.querySelectorAll('.ripple').length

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

describe('mouseInput: hover through the upstream encoder', () => {
  it('a mouse pointermove inside the picture yields one move frame, the move vector', async () => {
    await loadPage()
    ptr('pointermove', 200, 100)
    frame()
    expect(client.wire).toEqual([vector('move')])
  })

  it('the router sends only mouse pointers and wheel to the mouse path; touch and pen never reach it', () => {
    document.body.innerHTML = ''
    const el = document.body.appendChild(document.createElement('div'))
    const got: string[] = []
    attachMouseRouter(el, {
      routePointer: (e) => got.push(`${e.type}:${e.pointerType}`),
      routeWheel: () => got.push('wheel'),
    })
    for (const pointerType of ['touch', 'pen', 'mouse'])
      for (const type of ['pointerdown', 'pointermove', 'pointerup'])
        el.dispatchEvent(new PointerEvent(type, { pointerType, bubbles: true }))
    el.dispatchEvent(new WheelEvent('wheel', { deltaY: 1, bubbles: true }))
    // A press WebKit targets at <html> is routed too; nothing is routed once the stage has left the document.
    document.documentElement.dispatchEvent(new PointerEvent('pointerdown', { pointerType: 'mouse', bubbles: true }))
    el.remove()
    el.dispatchEvent(new PointerEvent('pointerdown', { pointerType: 'mouse', bubbles: true }))
    expect(got).toEqual(['pointerdown:mouse', 'pointermove:mouse', 'pointerup:mouse', 'wheel', 'pointerdown:mouse'])
  })

  it('with control off (View Only) nothing is sent', async () => {
    await loadPage({ mode: 'view' })
    ptr('pointermove', 200, 100)
    frame()
    ptr('pointerdown', 200, 100, 'mouse', 0, 1)
    ptr('pointerup', 200, 100)
    wheel({ deltaY: 3 })
    expect(client.wire).toEqual([])
  })

  it('the web view never takes the keyboard: the key target is never in the document', async () => {
    await loadPage()
    ptr('pointerdown', 200, 100, 'mouse', 0, 1)
    ptr('pointerup', 200, 100)
    expect(document.querySelector('textarea, input')).toBeNull()
    expect(document.activeElement).toBe(document.body)
  })
})

describe('mouseInput: dry input', () => {
  it('dryInputSendsNothing: mouse, touch, pen and key frames go to the probe and none reaches the channel', async () => {
    await loadPage()
    dryOn()
    ptr('pointermove', 200, 100)
    frame()
    ptr('pointerdown', 200, 100, 'mouse', 0, 1)
    ptr('pointerup', 200, 100)
    // Touch: a one-finger drag (relative moves). Pen: the tip lands and lifts.
    ptr('pointerdown', 100, 100, 'touch', 0, 1, 1)
    vi.advanceTimersByTime(100)
    ptr('pointermove', 140, 100, 'touch', 0, 1, 1)
    ptr('pointerup', 140, 100, 'touch', 0, 0, 1)
    ptr('pointerdown', 50, 50, 'pen', 0, 1, 7)
    ptr('pointerup', 50, 50, 'pen', 0, 0, 7)
    receive(cmd('key', { code: 'KeyA' }))
    receive(cmd('text', { s: 'secret words' }))
    expect(client.wire).toEqual([])
    const p = probes()
    for (const s of ['move', 'btn:0:d', 'btn:0:u', 'rmove', 'key:KeyA:d', 'key:KeyA:u', 'text:12'])
      expect(p).toContain(s)
    // Never text content.
    expect(raw.some((s) => s.includes('secret'))).toBe(false)
  })

  it('dry input blocks paste: no paste reaches the client, the probe says paste and the paste fails', async () => {
    await loadPage()
    dryOn()
    receive(cmd('pasteToMac', { text: 'hello' }))
    await vi.advanceTimersByTimeAsync(0)
    expect(client.pastes).toBe(0)
    expect(probes()).toEqual(['paste'])
    expect(events('clip')).toEqual([{ op: 'paste', outcome: 'failed' }])
  })

  it('testMode before a debug init (or with debug false) is ignored: frames go out as usual', async () => {
    await loadPage()
    receive(cmd('testMode', { dryInput: true }))
    receive(cmd('init', { debug: false }))
    receive(cmd('testMode', { dryInput: true }))
    ptr('pointermove', 200, 100)
    frame()
    expect(client.wire).toEqual([vector('move')])
    expect(probes()).toEqual([])
  })

  it('a fake Mac never streams: dry input stands in for the picture so the encoders still run, sending nothing', async () => {
    await loadPage()
    client.emit('status', { kind: 'connecting' })
    Object.defineProperty(video, 'videoWidth', { value: 0, configurable: true })
    dryOn()
    ptr('pointermove', 200, 100)
    frame()
    expect(probes()).toEqual(['move'])
    expect(client.wire).toEqual([])
  })
})

describe('mouseInput: buttons, drags, right click and wheel', () => {
  it('a click gives btn 0 down then up at the point, as the vectors encode them, with one ripple', async () => {
    await loadPage()
    at(1000)
    ptr('pointerdown', 200, 100, 'mouse', 0, 1)
    at(1080)
    ptr('pointerup', 200, 100)
    expect(client.wire).toEqual([vector('btn-left-down'), vector('btn-left-up')])
    const el = document.querySelector<HTMLElement>('.ripple')!
    expect([el.style.left, el.style.top]).toEqual(['200px', '100px'])
    expect(ripples()).toBe(1)
  })

  it('press, move, release gives btn 0 down, move frames with the heartbeat, btn 0 up', async () => {
    await loadPage()
    ptr('pointerdown', 100, 100, 'mouse', 0, 1)
    ptr('pointermove', 200, 100, 'mouse', 0, 1)
    frame()
    vi.advanceTimersByTime(1000)
    ptr('pointerup', 200, 100)
    const kinds = client.wire.map((s) => {
      const m = JSON.parse(s) as { t: string; d?: boolean }
      return m.t === 'btn' ? `btn:${m.d ? 'd' : 'u'}` : m.t
    })
    expect(kinds[0]).toBe('btn:d')
    expect(kinds).toContain('move')
    expect(kinds).toContain('hb')
    expect(kinds.at(-1)).toBe('btn:u')
  })

  it('a press on the letterbox sends nothing', async () => {
    // A 400 x 200 picture on the 400 x 400 stage: the picture is y 100..300.
    await loadPage({ videoHeight: 200 })
    ptr('pointerdown', 200, 50, 'mouse', 0, 1)
    ptr('pointerup', 200, 50)
    expect(client.wire).toEqual([])
    expect(ripples()).toBe(0)
  })

  it("WebKit's own button 2 is dropped; the native secondaryClick sends btn 2 down and up once, with the ripple", async () => {
    await loadPage()
    ptr('pointerdown', 300, 200, 'mouse', 2, 2)
    ptr('pointerup', 300, 200, 'mouse', 2, 0)
    video.dispatchEvent(new MouseEvent('contextmenu', { bubbles: true }))
    expect(client.wire).toEqual([])
    at(2000)
    receive(cmd('secondaryClick', { x: 300, y: 200 }))
    expect(client.wire).toEqual([vector('btn-right-down'), vector('btn-right-down', { d: false })])
    expect(ripples()).toBe(1)
  })

  it('the stage prevents the context menu', async () => {
    await loadPage()
    const e = new MouseEvent('contextmenu', { bubbles: true, cancelable: true })
    video.dispatchEvent(e)
    expect(e.defaultPrevented).toBe(true)
  })

  it('secondaryClick with control off sends nothing and posts inputBlocked; a malformed one is ignored', async () => {
    await loadPage({ mode: 'view' })
    receive(cmd('secondaryClick', { x: 300, y: 200 }))
    expect(client.wire).toEqual([])
    expect(events('inputBlocked')).toEqual([{ reason: 'viewOnly' }])
    receive(cmd('mode', { mode: 'control' }))
    receive(cmd('secondaryClick', { x: 'a', y: 200 }))
    receive(cmd('secondaryClick', { x: Infinity, y: 200 }))
    expect(client.wire).toEqual([])
  })

  it('a wheel gives one wheel frame, lines times 16, clamped to 2400; a ctrlKey wheel sends nothing', async () => {
    await loadPage()
    const e = new WheelEvent('wheel', {
      deltaY: 7.5,
      deltaMode: 1,
      clientX: 200,
      clientY: 100,
      cancelable: true,
      bubbles: true,
    })
    video.dispatchEvent(e)
    expect(e.defaultPrevented).toBe(true)
    expect(client.wire).toEqual([vector('wheel')])
    client.wire.length = 0
    wheel({ deltaX: -9000, deltaY: 5000 })
    expect(client.wire).toEqual([JSON.stringify({ t: 'wheel', dx: -2400, dy: 2400, e: 1 })])
    client.wire.length = 0
    wheel({ deltaY: 3, ctrlKey: true })
    expect(client.wire).toEqual([])
  })

  it('a wheel or a click with control off sends nothing and posts inputBlocked', async () => {
    await loadPage({ mode: 'view' })
    wheel({ deltaY: 3 })
    expect(events('inputBlocked')).toEqual([{ reason: 'viewOnly' }])
    ptr('pointerdown', 200, 100, 'mouse', 0, 1)
    expect(client.wire).toEqual([])
  })

  it('zoomGesture zooms anchored at its point with the zoom HUD event, even in View Only, and sends nothing', async () => {
    await loadPage({ mode: 'view' })
    receive(cmd('zoomGesture', { phase: 'began', scale: 1, x: 100, y: 200 }))
    receive(cmd('zoomGesture', { phase: 'changed', scale: 2, x: 100, y: 200 }))
    expect(video.style.transform).toBe(videoTransform(zoomAround(FIT, 2, 100, 200, 400, 400)))
    receive(cmd('zoomGesture', { phase: 'ended', scale: 2, x: 100, y: 200 }))
    expect((events('zoom') as { scale: number }[]).at(-1)).toEqual({ scale: 2, fit: false })
    receive(cmd('zoomGesture', { phase: 'changed', scale: NaN, x: 100, y: 200 }))
    expect(client.wire).toEqual([])
    expect(events('inputBlocked')).toEqual([])
  })

  it('zoomed, a click lands on the picture point under the pointer', async () => {
    await loadPage()
    receive(cmd('zoomGesture', { phase: 'began', scale: 2, x: 0, y: 0 }))
    receive(cmd('zoomGesture', { phase: 'ended', scale: 2, x: 0, y: 0 }))
    ptr('pointerdown', 200, 100, 'mouse', 0, 1)
    const m = JSON.parse(client.wire[0]) as { x: number; y: number }
    expect([m.x, m.y]).toEqual([0.25, 0.125])
  })

  it('View Only coming on under a held button lets go of it', async () => {
    await loadPage()
    ptr('pointerdown', 200, 100, 'mouse', 0, 1)
    client.wire.length = 0
    receive(cmd('mode', { mode: 'view' }))
    expect(client.wire).toEqual([vector('release')])
  })
})
