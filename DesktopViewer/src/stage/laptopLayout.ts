/**
 * Laptop layout (Phase 6 D-12, D-14, RESEARCH Pattern 5). Native frames the one web view across the stage, the fold band
 * and the pad, and sends their rects in the laptopLayout command. The stage (the video) moves to its rect, and zoom.ts's
 * ResizeObserver re-fits the picture, so nothing here calls fit() and nothing reaches the Mac. One pad element below the
 * fold drives the same trackpad engine and input gate as the stage. The fold band and the margins are bare page: black
 * and inert.
 */
import type { TrackpadClock } from '../upstream/touchTrackpad'
import { attachPointerTrackpad, type FingerIntent } from './pointerTrackpad'

export interface Rect {
  x: number
  y: number
  w: number
  h: number
}

/** The pad keeps its pressed fill at least this long (UI-SPEC Feedback). */
export const PAD_PRESSED_MS = 100

export interface LaptopLayout {
  readonly on: boolean
  /** The laptopLayout command: {on: true, stage, pad, fold} or {on: false}. */
  apply(m: Record<string, unknown>): void
}

export interface LaptopDeps {
  video: HTMLVideoElement
  /** The trackpad input the stage feeds: the pad's intents go here, through the same gate, ripple and encoders. */
  onIntent(i: FingerIntent): void
  /** Lets go of anything held when the layout switches. */
  release(): void
  clock: TrackpadClock
  win: Window
  doc: Document
}

const PAD =
  'position:fixed;box-sizing:border-box;border-radius:16px;background:#1C1C1E;display:flex;align-items:center;justify-content:center;color:rgba(235,235,245,0.6);font:13px -apple-system,system-ui,sans-serif;touch-action:none;-webkit-user-select:none;user-select:none'

const place = (el: HTMLElement, r: Rect) => {
  el.style.left = `${r.x}px`
  el.style.top = `${r.y}px`
  el.style.width = `${r.w}px`
  el.style.height = `${r.h}px`
}

/** Native's rounding may land a rect this far past the viewport edge. */
const SLACK = 1

/**
 * A native rect (RESEARCH Security V5): finite numbers, a non-negative size, inside the viewport; null otherwise. The
 * origin gets the same slack as the far edge (a fold may start up to 1 point outside the window) and is clamped to 0.
 */
function parseRect(v: unknown, vw: number, vh: number): Rect | null {
  if (typeof v !== 'object' || v === null) return null
  const { x, y, w, h } = v as Record<string, unknown>
  const n = [x, y, w, h]
  if (!n.every((k): k is number => typeof k === 'number' && Number.isFinite(k))) return null
  const r = { x: Math.max(0, n[0]), y: Math.max(0, n[1]), w: n[2], h: n[3] }
  if (n[0] < -SLACK || n[1] < -SLACK || r.w < 0 || r.h < 0) return null
  return r.x + r.w <= vw + SLACK && r.y + r.h <= vh + SLACK ? r : null
}

const inside = (r: Rect, x: number, y: number) => x >= r.x && x <= r.x + r.w && y >= r.y && y <= r.y + r.h

export function createLaptopLayout(deps: LaptopDeps): LaptopLayout {
  const { video, doc, clock, win } = deps
  let on = false
  let fold: Rect | null = null
  // The last command: the web view may grow after native sent it, so a resize tries it again.
  let last: Record<string, unknown> | null = null

  // Registered before the stage's touch and Pencil adapters, so it runs first: in laptop layout the Pencil is ignored
  // (relative pointer only), and a finger that starts in the fold band reaches nothing.
  const guard = (e: PointerEvent) => {
    if (!on) return
    const foldTouch =
      e.type === 'pointerdown' && e.pointerType === 'touch' && fold && inside(fold, e.clientX, e.clientY)
    if (e.pointerType !== 'pen' && !foldTouch) return
    e.preventDefault()
    e.stopImmediatePropagation()
  }
  for (const type of ['pointerdown', 'pointermove', 'pointerup', 'pointercancel'])
    video.addEventListener(type, guard as EventListener)

  // One pad for the page's life, attached once; layout changes only move it in and out of the page.
  const pad = doc.createElement('div')
  pad.style.cssText = PAD
  pad.textContent = 'Trackpad'
  // Native draws the one accessibility element (laptop.pad), so VoiceOver does not announce the pad twice.
  pad.setAttribute('aria-hidden', 'true')
  // No pinch on the pad (D-14): zoom belongs to the stage.
  attachPointerTrackpad(
    pad,
    (i) => {
      if (i.kind !== 'pinch' && i.kind !== 'pinchEnd' && i.kind !== 'resetZoom') deps.onIntent(i)
    },
    clock,
  )

  // Pressed fill while a finger is down, for at least PAD_PRESSED_MS.
  const fingers = new Set<number>()
  let pressedAt = 0
  let unpress: unknown = null
  pad.addEventListener('pointerdown', (e) => {
    if (e.pointerType !== 'touch') return
    fingers.add(e.pointerId)
    if (unpress !== null) clock.clearTimeout(unpress)
    unpress = null
    if (fingers.size === 1) pressedAt = clock.now()
    pad.style.background = '#2C2C2E'
  })
  const lift = (e: PointerEvent) => {
    if (!fingers.delete(e.pointerId) || fingers.size > 0) return
    unpress = clock.setTimeout(
      () => {
        unpress = null
        pad.style.background = '#1C1C1E'
      },
      Math.max(0, PAD_PRESSED_MS - (clock.now() - pressedAt)),
    )
  }
  pad.addEventListener('pointerup', lift)
  pad.addEventListener('pointercancel', lift)
  win.addEventListener('resize', () => {
    if (last) apply(last)
  })

  function off() {
    if (!on) return
    on = false
    // A finger still on the pad ends as a cancel, so the engine holds nothing stale.
    for (const id of [...fingers])
      pad.dispatchEvent(new PointerEvent('pointercancel', { pointerId: id, pointerType: 'touch' }))
    pad.remove()
    for (const k of ['left', 'top', 'width', 'height'] as const) video.style[k] = ''
    deps.release()
  }

  return {
    get on() {
      return on
    },
    apply(m) {
      last = m
      apply(m)
    },
  }

  function apply(m: Record<string, unknown>) {
    if (m.on === false) return off()
    if (m.on !== true) return
    // An invalid command changes nothing: the previous layout stays.
    const [stage, p, f] = [m.stage, m.pad, m.fold].map((r) => parseRect(r, win.innerWidth, win.innerHeight))
    if (!stage || !p || !f) return
    // shortcut: ripples and pinch centres use page coordinates, right while native puts the stage at the page's top
    // left (it always does); offset them by stage.x/y if that ever changes.
    fold = f
    place(video, stage)
    place(pad, p)
    if (!pad.isConnected) doc.body.appendChild(pad)
    if (!on) deps.release()
    on = true
  }
}
