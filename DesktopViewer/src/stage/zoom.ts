/**
 * Local zoom of the stage (CONTEXT D-17): a CSS transform on the video, built only from the forked desktopCoords math
 * (zoomAround clamps every scale to MIN_ZOOM 1x .. MAX_ZOOM 5x) and the trackpad's pinch and resetZoom intents. Zoom never reaches the Mac. Every change posts zoom {scale, fit} for
 * native's HUD and Fit to Screen subtitle, at most once per tenth of a scale step while pinching.
 */
import {
  FIT,
  MIN_ZOOM,
  panBy,
  panToKeepPointer,
  pointerToStage,
  videoTransform,
  zoomAround,
  zoomedRect,
  type ZoomState,
} from '../upstream/desktopCoords'
import { videoContentRect, type VideoRect } from '../components/DesktopView'

/** Fit animates over this long, instant under Reduce Motion (UI-SPEC Motion). */
export const FIT_MS = 200

export interface Zoom {
  readonly state: ZoomState
  /** A pinch step: `scale` is relative to the zoom when this pinch began; (cx, cy) the centre in stage pixels. */
  pinch(scale: number, cx: number, cy: number): void
  pinchEnd(): void
  /** Moves a zoomed picture with the fingers by stage pixels, clamped to the stage (direct touch's two-finger pan). */
  pan(dx: number, dy: number): void
  /** The two-finger double-tap and Fit to Screen. */
  fit(): void
  /** While zoomed, pans so the Mac pointer (picture fractions) stays inside the stage edge (trackpad mode). */
  follow(nx: number, ny: number): void
  /** The letterbox rect at 1x. */
  rect1x(): VideoRect
  /** A stage point to picture fractions (0..1, a letterbox point clamped to the edge), through the rect as zoomed and
   * panned on screen (desktop zoomedRect). */
  toPicture(x: number, y: number): { x: number; y: number }
  /** Picture fractions to the stage point where they are drawn now. */
  toStage(nx: number, ny: number): { x: number; y: number }
}

/** The stage is the video element itself: fixed at the page's top-left corner, its layout size untouched by the zoom. */
export function createZoom(video: HTMLVideoElement, post: (scale: number, fit: boolean) => void, win: Window): Zoom {
  let z: ZoomState = FIT
  let pinchBase: number | null = null // the zoom when the current pinch began
  let posted = ''
  let fitTimer: ReturnType<typeof setTimeout> | null = null

  const stageW = () => video.clientWidth
  const stageH = () => video.clientHeight
  const rect1x = () => videoContentRect(video.clientWidth, video.clientHeight, video.videoWidth, video.videoHeight)
  const reducedMotion = () => win.matchMedia?.('(prefers-reduced-motion: reduce)').matches === true

  function apply(next: ZoomState, fit = false, force = false) {
    z = next
    video.style.transformOrigin = '0 0'
    video.style.transform = videoTransform(next)
    // The HUD shows one decimal: post when that, or fit, changes (pinch moves arrive at the display's rate).
    const key = `${Math.round(next.scale * 10)}:${fit}`
    if (key === posted && !force) return
    posted = key
    post(next.scale, fit)
  }

  // The coordinates change under a zoom when the device turns, so it goes back to 1x (upstream DesktopPhoneLayer).
  const portrait = () => win.innerHeight >= win.innerWidth
  let wasPortrait = portrait()
  win.addEventListener('resize', () => {
    const now = portrait()
    if (now !== wasPortrait && z.scale > MIN_ZOOM) apply(FIT, true)
    wasPortrait = now
  })

  return {
    get state() {
      return z
    },
    pinch(scale, cx, cy) {
      if (pinchBase === null) {
        pinchBase = z.scale
        video.style.willChange = 'transform'
      }
      apply(zoomAround(z, pinchBase * scale, cx, cy, stageW(), stageH()))
    },
    pinchEnd() {
      pinchBase = null
      video.style.willChange = ''
      // The gesture ended: native's HUD counts its 1 s from here.
      apply(z, false, true)
    },
    pan(dx, dy) {
      // panBy moves the view (a scroll); the picture follows the fingers, so the other way.
      const next = panBy(z, -dx, -dy, stageW(), stageH())
      if (next.tx !== z.tx || next.ty !== z.ty) apply(next)
    },
    fit() {
      pinchBase = null
      video.style.willChange = ''
      if (fitTimer !== null) clearTimeout(fitTimer)
      fitTimer = null
      if (!reducedMotion() && z.scale > MIN_ZOOM) {
        video.style.transition = `transform ${FIT_MS}ms ease-out`
        fitTimer = setTimeout(() => {
          fitTimer = null
          video.style.transition = ''
        }, FIT_MS)
      }
      apply(FIT, true, true)
    },
    follow(nx, ny) {
      if (z.scale <= MIN_ZOOM) return
      const p = pointerToStage(nx, ny, rect1x())
      const next = panToKeepPointer(z, p.x, p.y, stageW(), stageH())
      if (next !== z) apply(next)
    },
    rect1x,
    toPicture(x, y) {
      const r = zoomedRect(rect1x(), z)
      if (r.width <= 0 || r.height <= 0) return { x: 0, y: 0 }
      const unit = (v: number) => Math.min(1, Math.max(0, v))
      return { x: unit((x - r.x) / r.width), y: unit((y - r.y) / r.height) }
    },
    toStage: (nx, ny) => pointerToStage(nx, ny, zoomedRect(rect1x(), z)),
  }
}
