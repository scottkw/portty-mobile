/**
 * Mouse and trackpad on the stage (CONTEXT D-16): pointerType mouse events and wheel go through the forked Mac viewer's
 * createDesktopInput, unchanged, so its pointer rules apply (buttons, release, heartbeat, wheel units, letterbox). An
 * indirect pointer is always absolute, whatever the Touch setting says.
 *
 * The upstream module listens on a proxy target that receives only copies of the mouse events routed here, and on a
 * textarea that is never attached to the document, so its focus() does nothing and the web view never becomes a keyboard
 * responder (CONTEXT D-14). WebKit's own button-2 events are dropped: the native pointer layer sends the one right click
 * (secondaryClick), because WebKit also shows its own menu for it (RESEARCH Q2).
 */
import { createDesktopInput, type InputMsg, type ReleaseReason } from '../upstream/desktopInput'
import type { VideoRect } from '../components/DesktopView'

export interface MouseInputDeps {
  /** The page's gated send (dry-input aware). */
  send(msg: InputMsg, droppable?: boolean): boolean
  /** The picture's rect in stage pixels as it is drawn now (zoom included). */
  getRect(): VideoRect
  /** The client's surface epoch, or null before the first surface. */
  getEpoch(): number | null
  /** The current client is streaming; otherwise input is dropped with no notice. */
  live(): boolean
  /** The page's gate: false in View Only or while the Mac is locked, posting that notice when `notify`. */
  allowInput(notify: boolean): boolean
  /** The tap ripple at a stage point. */
  ripple(x: number, y: number): void
  /** A frame went out: the trackpad's follow-the-pointer pan stops (the pointer is absolute). */
  onAbsolute(): void
  win: Window
  doc: Document
}

export interface MouseInput {
  /** A pointerType mouse event on the stage. */
  routePointer(e: PointerEvent): void
  /** A wheel event on the stage. */
  routeWheel(e: WheelEvent): void
  /** The native layer's secondary click at a stage point: btn 2 down and up there. */
  secondaryClick(x: number, y: number): void
  /** The page's gate changed: mirrored into the upstream setControl and setPaused. */
  gate(live: boolean, allowed: boolean): void
  /** Lets go of anything held (the upstream instance's releaseAll). */
  releaseAll(reason: ReleaseReason): void
  held(): number
  /** The detached textarea the upstream key listeners sit on (plan 04-11's key dispatch target). */
  readonly keyTarget: HTMLTextAreaElement
}

const POINTER_TYPES = ['pointerdown', 'pointermove', 'pointerup', 'pointercancel']

export function createMouseInput(stage: HTMLElement, deps: MouseInputDeps): MouseInput {
  const { doc } = deps
  // The stage (the video) is fixed at the page's top-left and the zoom transforms it, so its client box would move with
  // the zoom; the upstream locate() needs the untransformed origin, which is the viewport's.
  const proxy = doc.createElement('div')
  proxy.getBoundingClientRect = () => ({ x: 0, y: 0, left: 0, top: 0, width: 0, height: 0 }) as DOMRect
  Object.defineProperty(proxy, 'clientHeight', { get: () => stage.clientHeight })
  const keyTarget = doc.createElement('textarea')

  let quiet = false
  const send = (msg: InputMsg, droppable?: boolean) => {
    if (quiet) return true
    deps.onAbsolute()
    // Every press sent shows the ripple where it lands (UI-SPEC Visible feedback).
    if (msg.t === 'btn' && msg.d) {
      const r = deps.getRect()
      deps.ripple(r.x + msg.x * r.width, r.y + msg.y * r.height)
    }
    return deps.send(msg, droppable)
  }
  const input = createDesktopInput(proxy, keyTarget, {
    send,
    getRect: deps.getRect,
    getEpoch: deps.getEpoch,
    win: deps.win,
    doc,
    storage: null,
  })

  let control = false
  let paused = false
  // A copy: an event being dispatched cannot be dispatched again.
  const forward = (e: PointerEvent | WheelEvent) =>
    proxy.dispatchEvent(
      e instanceof WheelEvent
        ? new WheelEvent(e.type, { ...wheelInit(e), cancelable: true })
        : new PointerEvent(e.type, { ...pointerInit(e), cancelable: true }),
    )
  /** A press or a scroll in View Only or on a locked Mac shows why it did nothing; not streaming drops it silently. */
  const open = () => deps.live() && deps.allowInput(true)

  return {
    routePointer(e) {
      if (e.pointerType !== 'mouse' || !POINTER_TYPES.includes(e.type)) return
      // The native layer sends the right click once; WebKit's own button 2 would be a second one.
      if ((e.type === 'pointerdown' || e.type === 'pointerup') && e.button === 2) return
      if (e.type === 'pointerdown' && !open()) return
      forward(e)
    },
    routeWheel(e) {
      // Nothing scrolls or zooms the viewer page itself.
      e.preventDefault()
      if (e.ctrlKey || !open()) return
      forward(e)
    },
    secondaryClick(x, y) {
      if (!open()) return
      const at = { pointerId: 1, pointerType: 'mouse', clientX: x, clientY: y }
      proxy.dispatchEvent(new PointerEvent('pointerdown', { ...at, button: 2, buttons: 2 }))
      proxy.dispatchEvent(new PointerEvent('pointerup', { ...at, button: 2, buttons: 0 }))
    },
    gate(live, allowed) {
      if (allowed !== control) {
        control = allowed
        // setControl(false) always sends a release: it goes out only when the mouse held something (touch sends its own).
        quiet = !allowed && input.held() === 0
        input.setControl(allowed)
        quiet = false
      }
      if (live === !paused) return
      paused = !live
      input.setPaused(paused)
      // A lost stream under a held button lets go of it.
      if (paused && input.held() > 0) input.releaseAll('disconnect')
    },
    releaseAll: (reason) => input.releaseAll(reason),
    held: () => input.held(),
    keyTarget,
  }
}

const pointerInit = (e: PointerEvent): PointerEventInit => ({
  pointerId: e.pointerId,
  pointerType: e.pointerType,
  button: e.button,
  buttons: e.buttons,
  clientX: e.clientX,
  clientY: e.clientY,
  ctrlKey: e.ctrlKey,
  shiftKey: e.shiftKey,
  altKey: e.altKey,
  metaKey: e.metaKey,
})

const wheelInit = (e: WheelEvent): WheelEventInit => ({
  deltaX: e.deltaX,
  deltaY: e.deltaY,
  deltaMode: e.deltaMode,
  clientX: e.clientX,
  clientY: e.clientY,
  ctrlKey: e.ctrlKey,
})
