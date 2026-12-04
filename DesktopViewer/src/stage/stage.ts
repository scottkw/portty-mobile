/**
 * The stage: one muted, inline video on the black page (index.html sizes it and fits it with object-fit: contain).
 * It reports the first decoded frame of each stream once, and starts playback when iOS allows it.
 */
export interface Stage {
  readonly video: HTMLVideoElement
  /** Plays `stream`; `refused` runs when iOS refuses to start it. */
  show(stream: MediaStream, refused: () => void): void
  /** Starts playback of the current stream; `refused` runs when iOS refuses. */
  play(refused: () => void): void
  /** Reports a lost picture (the next loadeddata reports it back). */
  lose(): void
  /** The tap ripple centred on a stage point (index.html styles .ripple, and its opacity-only Reduce Motion form). */
  ripple(x: number, y: number): void
}

/** How long one ripple lives: its 150 ms grow and fade (UI-SPEC Color, tap ripple). */
export const RIPPLE_MS = 150

export function createStage(doc: Document, onPicture: (on: boolean) => void): Stage {
  const video = doc.createElement('video')
  // Safari's autoplay policy reads the attributes, not only the properties.
  for (const a of ['muted', 'autoplay', 'playsinline']) video.setAttribute(a, '')
  video.muted = true
  doc.body.appendChild(video)

  let picture = false
  const setPicture = (on: boolean) => {
    if (on === picture) return
    picture = on
    onPicture(on)
  }
  // loadeddata: the first frame of this stream is decoded.
  video.addEventListener('loadeddata', () => setPicture(true))

  // iOS may refuse to start even muted video without a user gesture (Low Power Mode does): the element then stays empty,
  // with no loadeddata, while frames decode. Native answers needsPlay with a play command, which WebKit runs as a gesture.
  const play = (refused: () => void) => {
    try {
      void Promise.resolve(video.play()).catch(refused)
    } catch {
      refused()
    }
  }

  return {
    video,
    show(stream, refused) {
      if (video.srcObject !== stream) video.srcObject = stream
      play(refused)
    },
    play,
    lose: () => setPicture(false),
    ripple(x, y) {
      const el = doc.createElement('div')
      el.className = 'ripple'
      el.setAttribute('aria-hidden', 'true')
      el.style.left = `${x}px`
      el.style.top = `${y}px`
      doc.body.appendChild(el)
      setTimeout(() => el.remove(), RIPPLE_MS)
    },
  }
}

/** Where the stage's pointer input goes: mouse pointers and wheel to the mouse path (touch and pen have their own). */
export interface MouseRoute {
  routePointer(e: PointerEvent): void
  routeWheel(e: WheelEvent): void
}

/** The stage's pointer router: pointerType mouse events and every wheel go to `mouse`; the touch and Pencil adapters
 * listen on the stage for their own pointer types. It listens on the stage's document, because WebKit may target a mouse
 * press at <html> rather than the video under it, and only while the stage is in that document. The page's own context
 * menu is always prevented. */
export function attachMouseRouter(stage: HTMLElement, mouse: MouseRoute): void {
  const doc = stage.ownerDocument
  const route = (e: PointerEvent) => {
    if (e.pointerType === 'mouse' && stage.isConnected) mouse.routePointer(e)
  }
  for (const type of ['pointerdown', 'pointermove', 'pointerup', 'pointercancel'])
    doc.addEventListener(type, route as EventListener)
  doc.addEventListener(
    'wheel',
    (e) => {
      if (stage.isConnected) mouse.routeWheel(e)
    },
    { passive: false },
  )
  doc.addEventListener('contextmenu', (e) => e.preventDefault())
}
