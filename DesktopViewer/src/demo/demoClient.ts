/**
 * Demo Mode's desktop client (CONTEXT D-09): the forked DesktopClient interface over a local sink, so the stage, the
 * gesture engine, the key paths and chrome run unchanged. The picture is demoSurface's canvas, streamed into the
 * stage's one video with captureStream. Nothing here touches the bridge transport: no signalling, no peer connection.
 */
import type {
  DesktopClient,
  DesktopEvents,
  DesktopSurfaceMsg,
  DesktopSurfacesMsg,
  SurfaceKind,
} from '../upstream/desktopClient'
import { DEMO_H, DEMO_TEXT_MAX, DEMO_TITLE, DEMO_W, drawDemo, type DemoScene } from './demoSurface'

export interface DemoDeps {
  canvas: () => HTMLCanvasElement
  now: () => Date
  setInterval: (fn: () => void, ms: number) => unknown
  clearInterval: (id: unknown) => void
}

export interface DemoState {
  pointer: { x: number; y: number }
  clicks: number
  text: string
  locked: boolean
  display: number
  surface: { kind: SurfaceKind; id: number }
}

export interface DemoClient extends DesktopClient {
  /** What the canvas shows, for tests (pixels are not compared). */
  demoState(): DemoState
  /** Native's demoUnlock: any password was accepted on the native sheet; none reaches the page. */
  unlock(): void
}

export const DEMO_SURFACES: DesktopSurfacesMsg = {
  displays: [
    { id: 1, name: 'Display 1', w: DEMO_W, h: DEMO_H, main: true },
    { id: 2, name: 'Display 2', w: DEMO_W, h: DEMO_H, main: false },
  ],
  windows: [{ id: 1, app: 'Sample', title: DEMO_TITLE, name: DEMO_TITLE }],
}

const defaultDeps = (): DemoDeps => ({
  canvas: () => document.createElement('canvas'),
  now: () => new Date(),
  setInterval: (fn, ms) => setInterval(fn, ms),
  clearInterval: (id) => clearInterval(id as ReturnType<typeof setInterval>),
})

const clamp01 = (v: number) => Math.min(Math.max(v, 0), 1)
const num = (v: unknown) => (typeof v === 'number' && Number.isFinite(v) ? v : null)

export function createDemoClient(deps: DemoDeps = defaultDeps()): DemoClient {
  const listeners = new Map<keyof DesktopEvents, Set<(v: never) => void>>()
  const emit = <K extends keyof DesktopEvents>(event: K, v: DesktopEvents[K]) =>
    listeners.get(event)?.forEach((cb) => (cb as (v: DesktopEvents[K]) => void)(v))

  const state: DemoState = {
    pointer: { x: 0.5, y: 0.5 },
    clicks: 0,
    text: '',
    locked: false,
    display: 1,
    surface: { kind: 'display', id: 1 },
  }
  let epoch = 1
  let started = false
  let stopped = false
  let ctx: CanvasRenderingContext2D | null = null
  let stream: MediaStream | null = null
  let timer: unknown = null
  const pressed = new Set<number>()
  const held = new Set<string>()

  const draw = () => {
    if (!ctx || stopped) return
    const scene: DemoScene = {
      display: state.display,
      windowOnly: state.surface.kind === 'window',
      pointer: state.pointer,
      clicks: state.clicks,
      text: state.text,
      locked: state.locked,
      now: deps.now(),
    }
    drawDemo(ctx, scene)
  }

  const surfaceMsg = (): DesktopSurfaceMsg => {
    const { kind, id } = state.surface
    const name = kind === 'window' ? DEMO_TITLE : (DEMO_SURFACES.displays.find((d) => d.id === id)?.name ?? 'Display 1')
    return { e: epoch, kind, id, name, w: DEMO_W, h: DEMO_H, reason: '' }
  }

  const type = (s: string) => {
    state.text = Array.from(state.text + s)
      .slice(-DEMO_TEXT_MAX)
      .join('')
  }

  const lock = () => {
    state.locked = true
    pressed.clear()
    held.clear()
    emit('state', { state: 'locked', viewers: 1, locked: true })
  }

  // The Mac's answers arrive later than the send, never inside it (the trackpad layer adds its waiter after asking).
  const later = (fn: () => void) => queueMicrotask(() => !stopped && fn())

  function key(m: { code?: unknown; d?: unknown; k?: unknown }) {
    if (typeof m.code !== 'string') return
    if (m.d !== true) return void held.delete(m.code)
    held.add(m.code)
    const ctrl = held.has('ControlLeft') || held.has('ControlRight')
    const meta = held.has('MetaLeft') || held.has('MetaRight')
    if (m.code === 'KeyQ' && ctrl && meta) return lock()
    if (m.code === 'Backspace') state.text = Array.from(state.text).slice(0, -1).join('')
    else if (m.code === 'Enter' || m.code === 'NumpadEnter') type('\n')
    else if (typeof m.k === 'string' && Array.from(m.k).length === 1 && !ctrl && !meta) type(m.k)
  }

  function input(m: Record<string, unknown>) {
    switch (m.t) {
      case 'move': {
        const x = num(m.x)
        const y = num(m.y)
        if (x !== null && y !== null) state.pointer = { x: clamp01(x), y: clamp01(y) }
        return
      }
      case 'rmove': {
        const dx = num(m.dx) ?? 0
        const dy = num(m.dy) ?? 0
        state.pointer = { x: clamp01(state.pointer.x + dx), y: clamp01(state.pointer.y + dy) }
        const { x, y } = state.pointer
        const e = epoch
        later(() => emit('cursor', { x, y, e }))
        return
      }
      case 'btn': {
        const b = num(m.b) ?? 0
        const x = num(m.x)
        const y = num(m.y)
        if (x !== null && y !== null) state.pointer = { x: clamp01(x), y: clamp01(y) }
        if (state.locked) return
        if (m.d === true) pressed.add(b)
        else if (pressed.delete(b)) state.clicks++
        return
      }
      case 'key':
        if (!state.locked) key(m)
        return
      case 'text':
        if (!state.locked && typeof m.s === 'string') type(m.s)
        return
      case 'release':
        pressed.clear()
        held.clear()
        return
    }
  }

  return {
    start() {
      if (started || stopped) return
      started = true
      const canvas = deps.canvas()
      canvas.width = DEMO_W
      canvas.height = DEMO_H
      ctx = canvas.getContext('2d')
      draw()
      stream = canvas.captureStream?.(30) ?? null
      timer = deps.setInterval(draw, 1000)
      emit('status', { kind: 'streaming' })
      emit('rights', { control: true, clipboard: true, surface: true })
      emit('caps', { audio: false, unlock: true })
      emit('surface', surfaceMsg())
      emit('input', { open: true })
      emit('state', { state: 'streaming', viewers: 1, locked: false })
      if (stream) emit('track', stream)
    },
    stop() {
      stopped = true
      if (timer !== null) deps.clearInterval(timer)
      timer = null
      stream?.getTracks().forEach((t) => t.stop())
      stream = null
    },
    wake() {},
    send() {},
    sendInput(msg) {
      if (!started || stopped) return false
      input(msg as Record<string, unknown>)
      draw()
      return true
    },
    // The page's unlock command is off in demo mode; nothing typed ever reaches this client.
    sendUnlock: () => false,
    currentEpoch: () => (started ? epoch : null),
    requestSurfaces: () => Promise.resolve(DEMO_SURFACES),
    selectSurface(kind, id) {
      const ok =
        kind === 'window'
          ? DEMO_SURFACES.windows.some((w) => w.id === id)
          : DEMO_SURFACES.displays.some((d) => d.id === id)
      if (!ok) return later(() => emit('selectFailed', { code: 'not_found' }))
      state.surface = { kind, id }
      if (kind === 'display') state.display = id
      epoch++
      draw()
      later(() => emit('surface', surfaceMsg()))
    },
    // Native shows the demo clipboard note instead of sending these.
    copyFromMac: () => Promise.resolve({ outcome: 'forbidden' }),
    pasteToMac: () => Promise.resolve({ outcome: 'forbidden' }),
    on(event, cb) {
      let set = listeners.get(event)
      if (!set) listeners.set(event, (set = new Set()))
      set.add(cb as (v: never) => void)
      return () => set.delete(cb as (v: never) => void)
    },
    demoState: () => ({ ...state, pointer: { ...state.pointer }, surface: { ...state.surface } }),
    unlock() {
      if (!state.locked || stopped) return
      state.locked = false
      emit('unlock', { state: 'unlocked', failures: 0, waitMs: 0, reason: '', byPortty: true })
      emit('state', { state: 'streaming', viewers: 1, locked: false })
      draw()
    },
  }
}
