/**
 * Phase 21-03 (DVWR-03) — pixel-to-picture math for the iPhone trackpad mode.
 *
 * Pure functions: no React, no timers, no network. The gesture engine (touchTrackpad.ts)
 * produces finger-pixel intents; this file turns them into normalized pointer deltas and
 * into the local zoom transform. Zoom is a CSS transform on the <video> and never reaches
 * the Mac.
 */

// Type-only on purpose: the letterbox math stays the one videoContentRect in DesktopView, and this
// module keeps no runtime dependency on React.
import type { VideoRect } from '../components/DesktopView'

export interface ZoomState {
  scale: number
  tx: number
  ty: number
}

export const MIN_ZOOM = 1
export const MAX_ZOOM = 5

/** The unzoomed view. Treat as immutable: every function here returns a new state. */
export const FIT: ZoomState = { scale: MIN_ZOOM, tx: 0, ty: 0 }

export function clampZoom(s: number): number {
  return Math.min(MAX_ZOOM, Math.max(MIN_ZOOM, s))
}

/**
 * Finger pixels to a fraction of the picture at 1x. Dividing by the zoom is what makes
 * precision rise as the user zooms in. pictureWidth1x/Height1x come from videoContentRect;
 * that rect is all zeros until the video size is known, and a zero size must not produce
 * an Infinity that goes on the wire, so it yields no movement.
 */
export function normalizedDelta(
  dxPx: number,
  dyPx: number,
  zoom: number,
  pictureWidth1x: number,
  pictureHeight1x: number,
): { ndx: number; ndy: number } {
  if (zoom <= 0 || pictureWidth1x <= 0 || pictureHeight1x <= 0) return { ndx: 0, ndy: 0 }
  return { ndx: dxPx / (zoom * pictureWidth1x), ndy: dyPx / (zoom * pictureHeight1x) }
}

export const PAN_MARGIN_PX = 32

// Natural scrolling: the content moves with the fingers, so fingers moving up (negative dy)
// is a positive wheel delta. This is the only place the sign appears; the device row (research
// A10) decides whether to flip it.
export const SCROLL_SIGN = -1

/** Finger pixels to wheel pixels for the Mac, divided by the zoom (the picture is magnified). */
export function scrollDelta(dxPx: number, dyPx: number, zoom: number): { dx: number; dy: number } {
  return { dx: (SCROLL_SIGN * dxPx) / zoom, dy: (SCROLL_SIGN * dyPx) / zoom }
}

// The zoomed element must keep covering the stage, so each offset lies between stage-minus-scaled
// size and zero. At 1x that range is a single point, so the offset is exactly zero.
function clampOffset(t: number, scale: number, stage: number): number {
  return Math.min(0, Math.max(stage - scale * stage, t))
}

/**
 * Zoom to an absolute scale (clamped 1x to 5x) keeping the stage point (cx, cy) fixed on screen.
 * (cx, cy) is in stage pixels, relative to the stage's top-left corner.
 */
export function zoomAround(z: ZoomState, scale: number, cx: number, cy: number, stageW: number, stageH: number): ZoomState {
  const s = clampZoom(scale)
  const k = s / z.scale
  return {
    scale: s,
    tx: clampOffset(cx - k * (cx - z.tx), s, stageW),
    ty: clampOffset(cy - k * (cy - z.ty), s, stageH),
  }
}

function keepInside(t: number, scale: number, p: number, stage: number): number {
  const screen = scale * p + t
  if (screen > stage - PAN_MARGIN_PX) return clampOffset(stage - PAN_MARGIN_PX - scale * p, scale, stage)
  if (screen < PAN_MARGIN_PX) return clampOffset(PAN_MARGIN_PX - scale * p, scale, stage)
  return t
}

/**
 * While zoomed, move the view so the pointer (px, py: stage pixels at 1x) stays at least
 * PAN_MARGIN_PX inside the stage edge. A no-op at 1x, and when the pointer is already inside.
 */
export function panToKeepPointer(z: ZoomState, px: number, py: number, stageW: number, stageH: number): ZoomState {
  if (z.scale <= MIN_ZOOM) return z
  const tx = keepInside(z.tx, z.scale, px, stageW)
  const ty = keepInside(z.ty, z.scale, py, stageH)
  return tx === z.tx && ty === z.ty ? z : { scale: z.scale, tx, ty }
}

/** The CSS transform for the <video> (transform-origin 0 0). Empty at 1x: Phase 19's sharpness rule. */
export function videoTransform(z: ZoomState): string {
  return z.scale <= MIN_ZOOM ? '' : `translate(${z.tx}px, ${z.ty}px) scale(${z.scale})`
}

/** A pointer position in the picture (0..1 each way) to stage pixels at 1x, given the letterbox rect. */
export function pointerToStage(nx: number, ny: number, rect: VideoRect): { x: number; y: number } {
  return { x: rect.x + nx * rect.width, y: rect.y + ny * rect.height }
}

/**
 * Desktop-browser zoom (v2.0): the letterbox rect as it lands on screen under the zoom transform.
 * desktopInput normalises pointers against this, so clicks stay on target at any zoom and pan.
 */
export function zoomedRect(rect: VideoRect, z: ZoomState): VideoRect {
  return { x: z.tx + z.scale * rect.x, y: z.ty + z.scale * rect.y, width: z.scale * rect.width, height: z.scale * rect.height }
}

/** Move a zoomed view by (dx, dy) stage pixels, clamped so the picture never leaves the stage. */
export function panBy(z: ZoomState, dx: number, dy: number, stageW: number, stageH: number): ZoomState {
  return { scale: z.scale, tx: clampOffset(z.tx - dx, z.scale, stageW), ty: clampOffset(z.ty - dy, z.scale, stageH) }
}

/** The zoom at which one video pixel is one CSS pixel; 1 (Fit) while either size is unknown. */
export function actualSizeScale(rect: VideoRect, videoWidth: number): number {
  return rect.width > 0 && videoWidth > 0 ? videoWidth / rect.width : MIN_ZOOM
}

export const EDGE_BAND_PX = 24
export const EDGE_BAND_FRACTION = 0.08
export const EDGE_PAN_MAX_PX_S = 1200

/**
 * Edge auto-pan in Control (as macOS Screen Sharing): the pan speed in stage px/s for a pointer at stage (px, py).
 * The band is the visible picture's edge, 24 px or 8% of its smaller side, whichever is smaller; the speed rises to
 * EDGE_PAN_MAX_PX_S at the very edge. Zero at Fit and outside the visible picture; panBy does the clamping.
 */
export function edgePanVelocity(px: number, py: number, z: ZoomState, rect: VideoRect, stageW: number, stageH: number): { vx: number; vy: number } {
  if (z.scale <= MIN_ZOOM) return { vx: 0, vy: 0 }
  const r = zoomedRect(rect, z)
  const left = Math.max(0, r.x)
  const top = Math.max(0, r.y)
  const right = Math.min(stageW, r.x + r.width)
  const bottom = Math.min(stageH, r.y + r.height)
  if (px < left || px > right || py < top || py > bottom) return { vx: 0, vy: 0 }
  const band = Math.min(EDGE_BAND_PX, EDGE_BAND_FRACTION * Math.min(right - left, bottom - top))
  const speed = (d: number) => (d < band ? EDGE_PAN_MAX_PX_S * (1 - d / band) : 0)
  return { vx: speed(right - px) - speed(px - left), vy: speed(bottom - py) - speed(py - top) }
}
