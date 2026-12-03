/**
 * Direct touch and Apple Pencil as an absolute pointer (CONTEXT D-15, D-16, RESEARCH Pattern 5).
 *
 * createAbsoluteInput sends the Mac's absolute messages for a stage point: btn carries its own position, so a click is
 * btn down and up at the point and a drag is down, droppable moves, up (desktopInput's frozen move and btn encoders,
 * through createPhoneInput so a held button keeps its heartbeat). Points go through the zoomed rect, as the Mac's
 * desktop viewer does; a press or click in the letterbox is ignored there too.
 *
 * attachPenDirect listens for Pointer Events on the stage: a pen (pointerType 'pen', the only way WebKit tells a Pencil
 * from a finger) in both touch modes, and one finger in direct touch mode. Two-finger gestures stay with the trackpad
 * adapter in both modes; a second finger ends a one-finger direct gesture. While a pen touches, fingers are ignored.
 */
import type { DesktopClient } from '../upstream/desktopClient'
import { zoomedRect } from '../upstream/desktopCoords'
import { encodeMove } from '../upstream/desktopInput'
import type { PhoneInput } from '../upstream/desktopPhoneInput'
import { TRACKPAD, type TrackpadClock } from '../upstream/touchTrackpad'
import type { Zoom } from './zoom'

export type TouchMode = 'trackpad' | 'direct'

export interface AbsoluteInput {
  /** Left button down at a stage point: a direct drag starts, the Pencil tip lands. */
  down(x: number, y: number, ts: number): void
  /** A drag move with the button held, or a hover move with none held. */
  move(x: number, y: number): void
  up(x: number, y: number, ts: number): void
  /** A complete click at a stage point: a direct tap or right-click. */
  click(x: number, y: number, button: number, ts: number): void
}

export interface AbsoluteInputDeps {
  pi: PhoneInput
  zoom: Zoom
  client(): DesktopClient | null
  live(): boolean
  allowInput(notify: boolean): boolean
  ripple(x: number, y: number): void
  /** Something absolute was sent: the trackpad's follow-the-pointer pan stops until the next relative move. */
  onAbsolute(): void
}

export function createAbsoluteInput(deps: AbsoluteInputDeps): AbsoluteInput {
  const { pi, zoom, client } = deps
  let dropped = false // a gesture whose press was refused: its moves go nowhere

  /** Picture fractions (clamped) for a stage point, and whether it is on the picture rather than the letterbox. */
  const locate = (x: number, y: number) => {
    const r = zoomedRect(zoom.rect1x(), zoom.state)
    if (r.width <= 0 || r.height <= 0) return null
    const nx = (x - r.x) / r.width
    const ny = (y - r.y) / r.height
    const unit = (v: number) => Math.min(1, Math.max(0, v))
    return { x: unit(nx), y: unit(ny), inside: nx >= 0 && nx <= 1 && ny >= 0 && ny <= 1 }
  }
  // Not streaming drops silently; View Only or a locked Mac drops with its notice when `notify`.
  const open = (notify: boolean) => deps.live() && deps.allowInput(notify)

  return {
    down(x, y, ts) {
      const p = locate(x, y)
      dropped = !p?.inside || !open(true)
      if (dropped || !p) return
      deps.onAbsolute()
      pi.press(p.x, p.y, 0, ts)
      deps.ripple(x, y)
    },
    move(x, y) {
      if (dropped) return
      const p = locate(x, y)
      // A hover off the picture says nothing; a held drag keeps going at the edge, clamped (upstream).
      if (!p || (pi.held() === 0 && !p.inside) || !open(false)) return
      const e = client()?.currentEpoch() ?? null
      if (e === null) return
      deps.onAbsolute()
      client()?.sendInput(encodeMove(p.x, p.y, e), true)
    },
    up(x, y, ts) {
      dropped = false
      if (pi.held() === 0) return
      const p = locate(x, y)
      if (p) pi.release(p.x, p.y, 0, ts)
      else pi.releaseAll()
    },
    click(x, y, button, ts) {
      const p = locate(x, y)
      if (!p?.inside || !open(true)) return
      deps.onAbsolute()
      pi.click(p.x, p.y, button, ts)
      deps.ripple(x, y)
    },
  }
}

/** One finger in direct mode: touching (not decided yet), dragging (button held), or done (the long press fired). */
interface Finger {
  id: number
  x0: number
  y0: number
  x: number
  y: number
  t0: number
  state: 'touching' | 'dragging' | 'done'
  timer: unknown
}

export interface PenDirect {
  /** A pen is touching the stage: finger pointers are ignored meanwhile (WebKit's palm rejection does the same). */
  penDown(): boolean
  detach(): void
}

/** Pencil in both modes, and one finger while `direct()` (Desktop Options > Touch > Direct Touch). */
export function attachPenDirect(
  el: HTMLElement,
  abs: AbsoluteInput,
  direct: () => boolean,
  clock: TrackpadClock,
): PenDirect {
  let pen: { id: number; x: number; y: number } | null = null // the touching pen and its last point
  const fingers = new Set<number>()
  let finger: Finger | null = null

  /** Ends the one-finger gesture without a click: a second finger, a pen or a cancel took over. */
  const dropFinger = () => {
    if (!finger) return
    clock.clearTimeout(finger.timer)
    if (finger.state === 'dragging') abs.up(finger.x, finger.y, clock.now())
    finger = null
  }

  const onDown = (e: PointerEvent) => {
    if (e.pointerType === 'pen') {
      e.preventDefault()
      dropFinger()
      pen = { id: e.pointerId, x: e.clientX, y: e.clientY }
      abs.down(e.clientX, e.clientY, clock.now())
      return
    }
    if (e.pointerType !== 'touch' || pen !== null) return
    fingers.add(e.pointerId)
    if (fingers.size !== 1 || !direct()) return dropFinger()
    e.preventDefault()
    const f: Finger = {
      id: e.pointerId,
      x0: e.clientX,
      y0: e.clientY,
      x: e.clientX,
      y: e.clientY,
      t0: clock.now(),
      state: 'touching',
      timer: null,
    }
    // Press and hold right-clicks where the finger rests (the trackpad's long-press time).
    f.timer = clock.setTimeout(() => {
      if (finger !== f || f.state !== 'touching') return
      f.state = 'done'
      abs.click(f.x0, f.y0, 2, clock.now())
    }, TRACKPAD.longPressMs)
    finger = f
  }

  const onMove = (e: PointerEvent) => {
    if (e.pointerType === 'pen') {
      if (pen?.id === e.pointerId) {
        pen.x = e.clientX
        pen.y = e.clientY
        abs.move(e.clientX, e.clientY)
      } else if (pen === null && e.buttons === 0) {
        // Hover arrives only on hardware and WebKit builds that deliver it: its arrival is the feature check.
        abs.move(e.clientX, e.clientY)
      }
      return
    }
    if (!finger || e.pointerId !== finger.id) return
    finger.x = e.clientX
    finger.y = e.clientY
    if (finger.state === 'touching') {
      if (Math.hypot(e.clientX - finger.x0, e.clientY - finger.y0) <= TRACKPAD.tapMovePx) return
      // Past the tap slop: the button goes down where the finger landed and the drag follows it.
      clock.clearTimeout(finger.timer)
      finger.state = 'dragging'
      abs.down(finger.x0, finger.y0, clock.now())
    }
    if (finger.state === 'dragging') abs.move(e.clientX, e.clientY)
  }

  const onUp = (e: PointerEvent) => {
    if (e.pointerType === 'pen') {
      if (pen?.id !== e.pointerId) return
      pen = null
      abs.up(e.clientX, e.clientY, clock.now())
      return
    }
    fingers.delete(e.pointerId)
    if (!finger || e.pointerId !== finger.id) return
    const f = finger
    finger = null
    clock.clearTimeout(f.timer)
    const now = clock.now()
    // A tap clicks at once where it landed; two taps in a row reach the Mac as a double-click (their own times).
    if (f.state === 'touching' && now - f.t0 <= TRACKPAD.tapMs) abs.click(f.x0, f.y0, 0, now)
    else if (f.state === 'dragging') abs.up(e.clientX, e.clientY, now)
  }

  const onCancel = (e: PointerEvent) => {
    if (e.pointerType === 'pen') {
      if (pen?.id !== e.pointerId) return
      // A cancel's point is not the stroke's: let go where the pen last was.
      const { x, y } = pen
      pen = null
      abs.up(x, y, clock.now())
      return
    }
    fingers.clear()
    dropFinger()
  }

  el.addEventListener('pointerdown', onDown)
  el.addEventListener('pointermove', onMove)
  el.addEventListener('pointerup', onUp)
  el.addEventListener('pointercancel', onCancel)
  return {
    penDown: () => pen !== null,
    detach() {
      dropFinger()
      el.removeEventListener('pointerdown', onDown)
      el.removeEventListener('pointermove', onMove)
      el.removeEventListener('pointerup', onUp)
      el.removeEventListener('pointercancel', onCancel)
    },
  }
}
