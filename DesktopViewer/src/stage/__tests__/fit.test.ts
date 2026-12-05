import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { videoContentRect } from '../../components/DesktopView'
import { FIT, videoTransform } from '../../upstream/desktopCoords'
import { createZoom, type Zoom } from '../zoom'

// Plan 04-10 (IPAD-07, CONTEXT D-06, D-17): the picture stays fitted in a stage of any size. A scriptable ResizeObserver
// stands in for WebKit's, and requestAnimationFrame is a manual queue.

class FakeResizeObserver {
  static all: FakeResizeObserver[] = []
  targets: Element[] = []
  constructor(readonly callback: ResizeObserverCallback) {
    FakeResizeObserver.all.push(this)
  }
  observe(target: Element) {
    this.targets.push(target)
  }
  unobserve() {}
  disconnect() {}
}

let frames: FrameRequestCallback[] = []
/** Runs the animation frames queued so far; returns how many ran. */
const runFrames = () => {
  const due = frames
  frames = []
  due.forEach((f) => f(performance.now()))
  return due.length
}

const size = (el: HTMLElement, sizes: Record<string, number>) => {
  for (const [k, v] of Object.entries(sizes)) Object.defineProperty(el, k, { value: v, configurable: true })
}
/** The stage changes size: each observer of it reports once (as WebKit does after layout). */
const resize = (el: HTMLElement, w: number, h: number) => {
  size(el, { clientWidth: w, clientHeight: h })
  for (const o of FakeResizeObserver.all)
    if (o.targets.includes(el)) o.callback([] as ResizeObserverEntry[], o as unknown as ResizeObserver)
}

beforeEach(() => {
  vi.useFakeTimers()
  FakeResizeObserver.all = []
  frames = []
  vi.stubGlobal('ResizeObserver', FakeResizeObserver)
  vi.spyOn(window, 'requestAnimationFrame').mockImplementation((f) => frames.push(f))
})

afterEach(() => {
  window.porttyBridge?.receive(cmd('suspend'))
  vi.useRealTimers()
  vi.unstubAllGlobals()
  vi.restoreAllMocks()
})

describe('fit: the zoom module on a resizing stage', () => {
  let video: HTMLVideoElement
  let posts: { scale: number; fit: boolean }[]
  let zoom: Zoom

  beforeEach(() => {
    document.body.innerHTML = ''
    video = document.body.appendChild(document.createElement('video'))
    size(video, { clientWidth: 1024, clientHeight: 768, videoWidth: 1600, videoHeight: 1000 })
    posts = []
    zoom = createZoom(video, (scale, fit) => posts.push({ scale, fit }), window)
  })

  it('observes the stage element itself, so any size change re-fits without a fit() call', () => {
    expect(FakeResizeObserver.all.flatMap((o) => o.targets)).toEqual([video])
  })

  it('at 1x, a resize from 1024x768 to 500x900 re-fits the letterboxed picture and posts no zoom event', () => {
    resize(video, 500, 900)
    runFrames()
    expect(zoom.state).toEqual(FIT)
    expect(video.style.transform).toBe('')
    // Aspect-fit and centred: black bars above and below in the tall stage.
    expect(zoom.rect1x()).toEqual(videoContentRect(500, 900, 1600, 1000))
    expect(zoom.rect1x()).toEqual({ x: 0, y: (900 - 312.5) / 2, width: 500, height: 312.5 })
    expect(zoom.toStage(0.5, 0.5)).toEqual({ x: 250, y: 450 })
    expect(posts).toEqual([])
    expect(video.style.transition).toBe('')
  })

  /** 2.5x around the stage's bottom-right corner: the pan is at its far limit, (-1536, -1152) on 1024 x 768. */
  const zoomTo2_5 = () => {
    zoom.pinch(2.5, 1024, 768)
    zoom.pinchEnd()
    expect(zoom.state).toEqual({ scale: 2.5, tx: -1536, ty: -1152 })
    posts = []
  }

  it('at 2.5x, a resize keeps the zoom and clamps the pan so the picture still covers the stage', () => {
    zoomTo2_5()
    resize(video, 500, 900)
    runFrames()
    // x may pan at most 500 - 2.5 * 500 = -750; y's -1152 is inside 900 - 2.5 * 900 = -1350.
    expect(zoom.state).toEqual({ scale: 2.5, tx: -750, ty: -1152 })
    expect(video.style.transform).toBe(videoTransform({ scale: 2.5, tx: -750, ty: -1152 }))
    expect(posts).toEqual([])
    expect(video.style.transition).toBe('')
  })

  it('an orientation flip while zoomed keeps the zoom and clamps the pan (no return to 1x)', () => {
    zoomTo2_5()
    resize(video, 768, 1024)
    runFrames()
    expect(zoom.state).toEqual({ scale: 2.5, tx: 768 - 2.5 * 768, ty: -1152 })
    expect(posts).toEqual([])
  })

  it('three resizes within one animation frame produce one fit update, from the last size', () => {
    zoomTo2_5()
    resize(video, 900, 700)
    resize(video, 800, 700)
    resize(video, 500, 900)
    expect(frames).toHaveLength(1)
    expect(zoom.state).toEqual({ scale: 2.5, tx: -1536, ty: -1152 })
    expect(runFrames()).toBe(1)
    expect(zoom.state).toEqual({ scale: 2.5, tx: -750, ty: -1152 })
    // The next change asks for a new frame.
    resize(video, 1024, 768)
    expect(frames).toHaveLength(1)
  })

  it('Fit to Screen after a resize returns to 1x with the Phase 3 animation', () => {
    zoomTo2_5()
    resize(video, 500, 900)
    runFrames()
    zoom.fit()
    expect(zoom.state).toEqual(FIT)
    expect(video.style.transform).toBe('')
    expect(video.style.transition).toContain('200ms')
    expect(posts).toEqual([{ scale: 1, fit: true }])
    vi.advanceTimersByTime(200)
    expect(video.style.transition).toBe('')
  })

  it('under Reduce Motion, Fit to Screen after a resize is instant', () => {
    vi.stubGlobal('matchMedia', (q: string) => ({ matches: q === '(prefers-reduced-motion: reduce)' }))
    zoomTo2_5()
    resize(video, 500, 900)
    runFrames()
    zoom.fit()
    expect(zoom.state).toEqual(FIT)
    expect(video.style.transition).toBe('')
    expect(posts).toEqual([{ scale: 1, fit: true }])
  })
})

// The page with a scripted client in place of the forked one: every frame it would put on the wire lands in `wire`.
interface FakeClient {
  handlers: Map<string, Set<(v: unknown) => void>>
  emit(e: string, v: unknown): void
  wire: string[]
}
const made = vi.hoisted(() => [] as FakeClient[])
vi.mock('../../upstream/desktopClient', () => ({
  createDesktopClient: () => {
    const handlers = new Map<string, Set<(v: unknown) => void>>()
    const c: FakeClient = { handlers, emit: (e, v) => handlers.get(e)?.forEach((h) => h(v)), wire: [] }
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
        c.wire.push('unlock')
        return true
      },
      pasteToMac: async () => ({ outcome: 'ok' }),
      currentEpoch: () => 1,
    }
  },
}))

class FakePC extends EventTarget {
  iceConnectionState = 'new'
  close() {}
}

const cmd = (c: string, extra: object = {}) => JSON.stringify({ v: 1, t: 'cmd', c, ...extra })

describe('fit: the page on a resizing stage', () => {
  let raw: string[]
  let client: FakeClient
  let video: HTMLVideoElement
  let receive: (json: string) => void
  /** Everything the page posted to native other than these routine events. */
  const events = (e: string) =>
    raw
      .map((s) => JSON.parse(s) as { t: string; e?: string; d?: unknown })
      .filter((m) => m.t === 'event' && m.e === e)
      .map((m) => m.d)

  async function loadPage() {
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
    size(video, { clientWidth: 1024, clientHeight: 768, videoWidth: 1600, videoHeight: 1000 })
    client = made[0]
    client.emit('rights', { control: true, clipboard: true, surface: true })
    client.emit('caps', { audio: false, unlock: true })
    client.emit('status', { kind: 'streaming' })
    receive(cmd('mode', { mode: 'control' }))
    client.emit('surface', { e: 1, kind: 'display', id: 1, name: 'Main Display', w: 1600, h: 1000, reason: '' })
    client.emit('input', { open: true })
  }

  it('resizeSendsNothing: no resize, at 1x or zoomed, puts a frame on the wire or posts a zoom event', async () => {
    await loadPage()
    expect(FakeResizeObserver.all.flatMap((o) => o.targets)).toContain(video)
    const storm = () => {
      for (const [w, h] of [
        [500, 900],
        [1366, 1024],
        [700, 700],
        [1024, 768],
      ]) {
        resize(video, w, h)
        runFrames()
        vi.advanceTimersByTime(20)
      }
    }
    client.wire.length = 0
    raw.length = 0
    storm()
    expect(client.wire).toEqual([])
    expect(events('zoom')).toEqual([])

    // Zoomed with the native trackpad pinch, which itself never reaches the Mac.
    receive(cmd('zoomGesture', { phase: 'began', scale: 1, x: 512, y: 384 }))
    receive(cmd('zoomGesture', { phase: 'changed', scale: 2.5, x: 512, y: 384 }))
    receive(cmd('zoomGesture', { phase: 'ended', scale: 2.5, x: 512, y: 384 }))
    vi.advanceTimersByTime(1000)
    client.wire.length = 0
    raw.length = 0
    storm()
    expect(client.wire).toEqual([])
    expect(events('zoom')).toEqual([])
    expect(video.style.transform).not.toBe(videoTransform(FIT))
  })
})
