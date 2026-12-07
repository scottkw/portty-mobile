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

function parseRect(v: unknown): Rect | null {
  if (typeof v !== 'object' || v === null) return null
  const { x, y, w, h } = v as Record<string, unknown>
  if (typeof x !== 'number' || typeof y !== 'number' || typeof w !== 'number' || typeof h !== 'number') return null
  return { x, y, w, h }
}

export function createLaptopLayout(deps: LaptopDeps): LaptopLayout {
  const { video, doc, clock } = deps
  let on = false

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
      if (m.on === false) return off()
      if (m.on !== true) return
      const stage = parseRect(m.stage)
      const p = parseRect(m.pad)
      if (!stage || !p) return
      place(video, stage)
      place(pad, p)
      if (!pad.isConnected) doc.body.appendChild(pad)
      if (!on) deps.release()
      on = true
    },
  }
}
