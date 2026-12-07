/**
 * Trackpad touch on the stage (CONTEXT D-15, D-17, RESEARCH Pattern 4).
 *
 * attachPointerTrackpad feeds the forked createTrackpad state machine from Pointer Events, fingers only: WebKit's touch
 * events cannot tell an Apple Pencil from a finger (RESEARCH Finding 7), while a pointer event carries its type. Pen
 * and mouse pointers are ignored here. createTrackpadInput turns the machine's intents into the Mac's input messages
 * exactly as the Mac's iPhone viewer (DesktopPhoneLayer.tsx) does: relative moves, and clicks at the pointer position the
 * Mac last reported. Everything is encoded here and goes out on the client's data channel; no pointer input crosses the
 * native bridge (RESEARCH Pattern 3).
 */
import type { DesktopClient, DesktopCursorMsg } from '../upstream/desktopClient'
import { MIN_ZOOM, normalizedDelta, scrollDelta } from '../upstream/desktopCoords'
import { createPhoneInput, type PhoneInput } from '../upstream/desktopPhoneInput'
import {
  createTrackpad,
  TRACKPAD,
  type TouchLike,
  type TouchPoint,
  type TrackpadClock,
  type TrackpadIntent,
} from '../upstream/touchTrackpad'
import { BLOCKED_NOTICE_MS } from './chrome'
import { createAbsoluteInput, type AbsoluteInput } from './penDirect'
import type { Zoom } from './zoom'

/** The upstream intents, plus a two-finger tap (at the fingers' midpoint): upstream emits nothing for one, the UI-SPEC
 * makes it a right click. */
export type FingerIntent = TrackpadIntent | { kind: 'twoFingerTap'; at: number; x: number; y: number }

export const realClock: TrackpadClock = {
  now: () => performance.now(),
  setTimeout: (fn, ms) => setTimeout(fn, ms),
  clearTimeout: (id) => clearTimeout(id as ReturnType<typeof setTimeout>),
}

/** Listens on `el` for finger pointers and drives createTrackpad with the TouchLike snapshots it expects. A finger that
 * lands while `skip()` (a Pencil is touching) is ignored. Nothing detaches it: the page lives exactly as long as its web
 * view, and ViewerWebHost.tearDown() loads a blank page. */
export function attachPointerTrackpad(
  el: HTMLElement,
  onIntent: (i: FingerIntent) => void,
  clock: TrackpadClock = realClock,
  skip: () => boolean = () => false,
): void {
  const down = new Map<number, TouchPoint>()

  // The two-finger tap uses upstream's own test (distance change and centroid travel within tapMovePx, first lift within
  // tapMs) and waits out the double-tap window, so a two-finger double-tap stays Fit and nothing else.
  let two: { d0: number; cx: number; cy: number; t0: number; maxDist: number; maxTravel: number } | null = null
  let tapTimer: unknown = null
  let heldTap: { at: number; x: number; y: number } | null = null // a tap whose window a second gesture interrupted
  let pendingTap: { at: number; x: number; y: number } | null = null
  let reset = false
  const clearTap = () => {
    if (tapTimer !== null) clock.clearTimeout(tapTimer)
    tapTimer = null
  }
  const flushHeld = () => {
    if (heldTap === null) return
    const t = heldTap
    heldTap = null
    onIntent({ kind: 'twoFingerTap', ...t })
  }

  const pad = createTrackpad((i) => {
    if (i.kind === 'resetZoom') {
      reset = true
      heldTap = null
    } else if (i.kind === 'pinch' || i.kind === 'scroll') {
      flushHeld()
    }
    onIntent(i)
  }, clock)

  const point = (e: PointerEvent): TouchPoint => ({ identifier: e.pointerId, clientX: e.clientX, clientY: e.clientY })
  const snapshot = (changed: TouchPoint): TouchLike => ({ touches: [...down.values()], changedTouches: [changed] })
  const centre = (a: TouchPoint, b: TouchPoint) => ({ x: (a.clientX + b.clientX) / 2, y: (a.clientY + b.clientY) / 2 })
  const dist = (a: TouchPoint, b: TouchPoint) => Math.hypot(a.clientX - b.clientX, a.clientY - b.clientY)

  const onDown = (e: PointerEvent) => {
    if (e.pointerType !== 'touch' || skip()) return
    e.preventDefault()
    const p = point(e)
    down.set(p.identifier, p)
    if (down.size === 2) {
      if (tapTimer !== null) {
        clearTap()
        heldTap = pendingTap
      }
      reset = false
      const [a, b] = down.values()
      const c = centre(a, b)
      two = { d0: dist(a, b), cx: c.x, cy: c.y, t0: clock.now(), maxDist: 0, maxTravel: 0 }
    } else if (down.size > 2) {
      two = null
    }
    pad.start(snapshot(p))
  }
  const onMove = (e: PointerEvent) => {
    if (!down.has(e.pointerId)) return
    const p = point(e)
    down.set(p.identifier, p)
    if (two && down.size === 2) {
      const [a, b] = down.values()
      const d = dist(a, b)
      if (two.d0 === 0) {
        if (d > 0) two.d0 = d
      } else {
        const c = centre(a, b)
        two.maxDist = Math.max(two.maxDist, Math.abs(d - two.d0))
        two.maxTravel = Math.max(two.maxTravel, Math.hypot(c.x - two.cx, c.y - two.cy))
      }
    }
    pad.move(snapshot(p))
  }
  const onUp = (e: PointerEvent) => {
    if (!down.has(e.pointerId)) return
    const p = point(e)
    down.delete(p.identifier)
    pad.end(snapshot(p))
    if (!two) return
    const t = two
    two = null
    if (!reset) flushHeld()
    heldTap = null
    const now = clock.now()
    if (reset || t.maxDist > TRACKPAD.tapMovePx || t.maxTravel > TRACKPAD.tapMovePx || now - t.t0 > TRACKPAD.tapMs)
      return
    const tap = (pendingTap = { at: now, x: t.cx, y: t.cy })
    tapTimer = clock.setTimeout(() => {
      tapTimer = null
      onIntent({ kind: 'twoFingerTap', ...tap })
    }, TRACKPAD.doubleTapMs)
  }
  const onCancel = (e: PointerEvent) => {
    if (!down.has(e.pointerId)) return
    down.clear()
    two = null
    heldTap = null
    clearTap()
    pad.cancel()
  }

  el.addEventListener('pointerdown', onDown)
  el.addEventListener('pointermove', onMove)
  el.addEventListener('pointerup', onUp)
  el.addEventListener('pointercancel', onCancel)
}

/** The stage's fingers in laptop layout (Phase 6 D-14, one input surface): zoom and pan only, never Mac input. A
 * pointer-style gesture posts stageTap so native can point at the pad, at most once per 10 s, the page throttle chrome.ts
 * uses for inputBlocked. */
export function laptopStageIntent(zoom: Zoom, onIntent: (i: FingerIntent) => void, stageTap: () => void) {
  let tappedAt = -Infinity
  return (i: FingerIntent) => {
    switch (i.kind) {
      case 'pinch':
      case 'pinchEnd':
      case 'resetZoom':
        // Local zoom, handled before any gate.
        return onIntent(i)
      case 'move':
      case 'dragMove':
      case 'scroll':
        if (zoom.state.scale > MIN_ZOOM) zoom.pan(i.dx, i.dy)
        return
      case 'tap':
      case 'doubleTap':
      case 'longPress':
      case 'twoFingerTap':
        if (Date.now() - tappedAt < BLOCKED_NOTICE_MS) return
        tappedAt = Date.now()
        return stageTap()
    }
  }
}

/** A tap before the Mac's first pointer report waits this long for it, then is dropped (upstream CURSOR_WAIT_MS). */
const CURSOR_WAIT_MS = 500

export interface TrackpadInputDeps {
  /** The stage's zoom: pinch and two-finger double-tap drive it, and every coordinate goes through it. */
  zoom: Zoom
  client(): DesktopClient | null
  /** The page's one input send (dry-input aware); every frame from touch, Pencil and keys goes through it. */
  send(msg: object, droppable?: boolean): boolean
  /** The current client is streaming; otherwise input is paused with no ripple and no notice. */
  live(): boolean
  /** The page's gate: false in View Only or while the Mac is locked, posting that notice when `notify`. */
  allowInput(notify: boolean): boolean
  /** The tap ripple at a stage point. */
  ripple(x: number, y: number): void
  /** Direct touch mode: one finger belongs to penDirect, and a zoomed two-finger drag pans instead of scrolling. */
  direct(): boolean
  win: Window
  doc: Document
}

export interface TrackpadInput {
  onIntent(i: FingerIntent): void
  /** The Mac's pointer report (the client's cursor event). */
  cursor(c: DesktopCursorMsg): void
  /** The input data channel opened or closed. */
  inputChannel(open: boolean): void
  /** The surface epoch changed or was repeated. */
  surface(epoch: number): void
  /** Lets go of a held button: View Only, a lock or a lost connection came on under a drag. */
  release(): void
  /** Absolute input (direct touch, Pencil) on the same held-button and heartbeat state. */
  abs: AbsoluteInput
  /** The phone input itself, for native's keys (keyInput.ts) on the same release state. */
  pi: PhoneInput
  /** Something absolute (a mouse) was sent: the view stops following the Mac pointer until the next relative move. */
  absolute(): void
}

// What one finger does: penDirect's own in direct mode.
const ONE_FINGER = new Set<FingerIntent['kind']>([
  'move',
  'tap',
  'doubleTap',
  'longPress',
  'dragStart',
  'dragMove',
  'dragEnd',
])

export function createTrackpadInput(deps: TrackpadInputDeps): TrackpadInput {
  const { zoom, client, win } = deps
  const pi = createPhoneInput({
    sendInput: deps.send,
    epoch: () => client()?.currentEpoch() ?? null,
    now: () => performance.now(),
    setInterval: (fn, ms) => win.setInterval(fn, ms),
    clearInterval: (id) => win.clearInterval(id as number),
    win,
    doc: deps.doc,
  })

  let cursor: DesktopCursorMsg | null = null
  let inputOpen = false
  let lastEpoch: number | null = null
  let dragDropped = false // a drag whose start had no pointer report to press at: its moves go nowhere
  let followPointer = true // false after absolute input: the view stays where the user put it until a relative move
  const waiters = new Set<{ run: (c: DesktopCursorMsg) => void; timer: number }>()

  const open = () => deps.live() && deps.allowInput(false)
  // The Mac's last report, only while it is for the surface the Mac shows now.
  const cursorNow = () => (cursor !== null && cursor.e === client()?.currentEpoch() ? cursor : null)
  // A zero move shows nothing; the Mac answers every relative move with where its pointer is. Never sent while closed.
  const requestCursor = () => {
    if (open()) pi.rmove(0, 0)
  }

  function withCursor(run: (c: DesktopCursorMsg) => void) {
    const c = cursorNow()
    if (c) return run(c)
    requestCursor()
    const w = { run, timer: win.setTimeout(() => waiters.delete(w), CURSOR_WAIT_MS) }
    waiters.add(w)
  }

  /** Every click sent shows the ripple at the Mac pointer (UI-SPEC Visible feedback). */
  function click(c: DesktopCursorMsg, button: number, at: number | [number, number]) {
    // The gate may have closed while the click waited for a pointer report.
    if (!open()) return
    if (Array.isArray(at)) pi.doubleClick(c.x, c.y, at)
    else pi.click(c.x, c.y, button, at)
    ripple(c)
  }
  const ripple = (c: DesktopCursorMsg) => {
    const p = zoom.toStage(c.x, c.y)
    deps.ripple(p.x, p.y)
  }

  function endDrag(at: number) {
    if (dragDropped) {
      dragDropped = false
      return
    }
    if (pi.held() === 0) return
    const c = cursorNow()
    if (c) pi.release(c.x, c.y, 0, at)
    else pi.releaseAll()
  }

  const abs = createAbsoluteInput({
    pi,
    zoom,
    client,
    send: deps.send,
    live: deps.live,
    allowInput: deps.allowInput,
    ripple: deps.ripple,
    onAbsolute: () => (followPointer = false),
  })

  function onIntent(i: FingerIntent) {
    // Zoom is local: it works in View Only, on a locked Mac and while reconnecting.
    if (i.kind === 'pinch') return zoom.pinch(i.scale, i.cx, i.cy)
    if (i.kind === 'pinchEnd') return zoom.pinchEnd()
    if (i.kind === 'resetZoom') return zoom.fit()
    if (deps.direct()) {
      if (ONE_FINGER.has(i.kind)) return
      // Zoomed, a two-finger drag pans the picture (UI-SPEC U-08), locally like zoom; at 1x it scrolls as below.
      if (i.kind === 'scroll' && zoom.state.scale > MIN_ZOOM) return zoom.pan(i.dx, i.dy)
      if (i.kind === 'twoFingerTap') return abs.click(i.x, i.y, 2, i.at)
    }
    // A button held by a drag is always let go of, whatever the state has become since.
    if (i.kind === 'dragEnd') return endDrag(i.at)
    if (!deps.live()) return
    // A pointer move alone says nothing; a click or a scroll in View Only or on a locked Mac shows why it did nothing.
    if (!deps.allowInput(i.kind !== 'move' && i.kind !== 'dragMove')) return
    switch (i.kind) {
      case 'move':
      case 'dragMove': {
        if (i.kind === 'dragMove' && dragDropped) return
        followPointer = true
        const r = zoom.rect1x()
        const d = normalizedDelta(i.dx, i.dy, zoom.state.scale, r.width, r.height)
        if (d.ndx !== 0 || d.ndy !== 0) pi.rmove(d.ndx, d.ndy)
        return
      }
      case 'tap':
      case 'doubleTap':
        return withCursor((c) => click(c, 0, i.at))
      case 'longPress':
      case 'twoFingerTap':
        return withCursor((c) => click(c, 2, i.at))
      case 'dragStart': {
        const c = cursorNow()
        dragDropped = c === null
        if (!c) return requestCursor()
        pi.press(c.x, c.y, 0, i.at)
        ripple(c)
        return
      }
      case 'scroll': {
        const d = scrollDelta(i.dx, i.dy, zoom.state.scale)
        pi.wheel(d.dx, d.dy)
        return
      }
    }
  }

  return {
    onIntent,
    cursor(c) {
      cursor = c
      if (cursorNow() === null) return
      for (const w of [...waiters]) {
        win.clearTimeout(w.timer)
        waiters.delete(w)
        w.run(c)
      }
      // While zoomed the view follows the Mac's pointer so it stays 32 px inside the edge (trackpad fingers only).
      if (followPointer && !deps.direct()) zoom.follow(c.x, c.y)
    },
    inputChannel(isOpen) {
      inputOpen = isOpen
      if (isOpen) return requestCursor()
      // A closed channel strands whatever was held; the next report is for a new connection.
      cursor = null
      pi.releaseAll()
    },
    surface(epoch) {
      if (lastEpoch !== null && epoch !== lastEpoch) {
        cursor = null
        if (pi.held() > 0) pi.releaseAll()
      }
      lastEpoch = epoch
      if (inputOpen) requestCursor()
    },
    release() {
      if (pi.held() > 0) pi.releaseAll()
    },
    abs,
    pi,
    absolute: () => {
      followPointer = false
    },
  }
}
