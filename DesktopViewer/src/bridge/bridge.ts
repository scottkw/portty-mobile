/**
 * Bridge contract v1 between the bundled viewer page and the native app. Every message is a JSON string.
 *
 * Page to native, window.webkit.messageHandlers.portty.postMessage(string), which returns native's reply:
 *   {v:1,t:"ready"}  {v:1,t:"signal.open",n}  {v:1,t:"signal.send",n,frame}  {v:1,t:"signal.close",n,code}
 *   {v:1,t:"check"} (reply: a CheckVerdict)  {v:1,t:"beforeRedial"} (reply: "go" or "stop")
 *   {v:1,t:"event",e,d}: status {s,reason?} (reason only with guest_final), picture {on}, needsPlay {} (play() was refused), state {s,locked} (the Mac's
 *   state, and whether it is locked: the locked flag or the locked state),
 *   quality {slow}, control {heldAtMac} (someone at the Mac holds the input lease), localNetwork {blocked} (the media
 *   path looks blocked, or cleared), sound {on,refused,unavailable} (unmute played, was refused, or there is no
 *   sound to play), rights {control,clipboard,surface,unlock,audio,shortcuts?} (each hello's rights and caps; shortcuts
 *   is the Mac's reported shortcut map, absent when the hello has none; a guest also gets one per later rights message),
 *   surface {kind,id,name,reason} (what the Mac shows), surfaces {displays,windows} (each [{id,name}]), surfacesFailed {},
 *   selectFailed {}, inputBlocked {reason:"viewOnly"|"locked"} (input dropped in View Only or on a locked Mac, each
 *   reason at most once per 10 s),
 *   clip {op:"copy"|"paste",outcome,text?} (a clipboard transfer's outcome: copied, sent, empty, hidden, approval,
 *   tooLarge or failed; text only with copied), zoom {scale,fit} (the stage's local zoom, 1 to 5, and whether a fit
 *   set it; at most once per tenth of a step while pinching),
 *   unlock {state,failures,waitMs,reason,byPortty} (the Mac's unlock progress, enums and integers only; state error also
 *   when the page could not send the unlock message),
 *   probe {secure,rtc,h264,frames} (only after init with debug),
 *   admission {state:"waiting"|"admitted"} (guest only: the connection's place at the Mac's Admit prompt),
 *   lease {state,name} (guest only: who holds the input lease; name only for other),
 *   stageTap {} (laptop layout: a tap on the stage, which only zooms and pans; at most once per 10 s),
 *   inputProbe {s} (DEBUG dry input only: a name-free frame summary: move, rmove, btn:{b}:d|u, wheel, key:{code}:d|u,
 *   hb, release, text:{length}, unlock, paste; never text content)
 * Native to page, window.porttyBridge.receive(json):
 *   {v:1,t:"signal",k:"opened"|"frame"|"close",n,text?,code?}  {v:1,t:"cmd",c:"play"}
 *   {v:1,t:"cmd",c:"init",debug,mode:"own"|"guest"|"demo"} (the first init picks the mode and starts the first client;
 *   demo is a local sample desktop that posts nothing of the signal family)
 *   {v:1,t:"cmd",c:"wake",reason:"external"}  {v:1,t:"cmd",c:"suspend"}  {v:1,t:"cmd",c:"resume"}
 *   {v:1,t:"cmd",c:"unmute"}  {v:1,t:"cmd",c:"mute"}  {v:1,t:"cmd",c:"mode",mode:"view"|"control"}
 *   {v:1,t:"cmd",c:"surfaces"}  {v:1,t:"cmd",c:"select",kind:"display"|"window",id}
 *   {v:1,t:"cmd",c:"copyFromMac"}  {v:1,t:"cmd",c:"pasteToMac",text}  {v:1,t:"cmd",c:"fit"}
 *   {v:1,t:"cmd",c:"touchMode",mode:"trackpad"|"direct"}
 *   {v:1,t:"cmd",c:"laptopLayout",on,stage?,pad?,fold?} (Phase 6 laptop mode: each rect {x,y,w,h} in page pixels; the
 *   stage keeps zoom and pan only and the pad below the fold is the trackpad; an invalid rect leaves the layout as it was)
 *   {v:1,t:"cmd",c:"text",s,mods?}  {v:1,t:"cmd",c:"key",code,mods?}  {v:1,t:"cmd",c:"chord",codes} (the soft keyboard,
 *   key row and Send Keys; mods are the armed "ControlLeft"|"AltLeft"|"MetaLeft", codes are KeyboardEvent codes)
 *   {v:1,t:"cmd",c:"unlock",password} (the Unlock This Mac sheet: sent once on the data channel as 0x01 + UTF-8, never
 *   stored, logged or echoed; the page zeroes the bytes)
 *   {v:1,t:"cmd",c:"demoUnlock"} (demo mode only, no payload: unlocks the sample lock screen; the page's unlock command
 *   is a no-op in demo mode)
 *   {v:1,t:"cmd",c:"testMode",dryInput} (honoured only after a debug init: no input, unlock or paste leaves the page)
 *   {v:1,t:"cmd",c:"secondaryClick",x,y} (the native pointer layer's right click at a stage point)
 *   {v:1,t:"cmd",c:"keyEvent",code,key,down,repeat,shift,ctrl,alt,meta,caps} (a hardware key down or up from native's
 *   capture responder: a KeyboardEvent code and key, never logged)
 *   {v:1,t:"cmd",c:"releaseKeys",reason} (key capture ended: reason chord, blur, hidden, disconnect, lock, view-only or
 *   menu; the page sends RELEASE and stops the heartbeat)
 *   {v:1,t:"cmd",c:"keyBlocked"} (a hardware key native dropped in View Only or on a locked Mac: the page's notice)
 *   {v:1,t:"cmd",c:"zoomGesture",phase:"began"|"changed"|"ended",scale,x,y} (a trackpad pinch: scale relative to its
 *   start, anchored at the stage point; never gated by View Only)
 *
 * `frame` and `text` are protocol JSON relayed untouched. No message carries a capability, a URL or console
 * output: the page never learns where the Mac is (CONTEXT D-06, D-23). `n` is the transport generation;
 * signal messages for any other generation are dropped.
 */
import type {
  CheckVerdict,
  ClientStatus,
  DesktopState,
  GuestCloseReason,
  LeaseState,
  SignalTransport,
  SurfaceKind,
  SurfaceReason,
  UnlockReason,
  UnlockStateName,
} from '../upstream/desktopClient'

export interface Probe {
  secure: boolean
  rtc: boolean
  h264: boolean
  frames: number
}

/** The Mac's optional hello `shortcuts` (HOST-SHORTCUTS-SPEC): action name to W3C codes, modifiers first. */
export type HostShortcuts = Record<string, { keys: string[]; enabled: boolean }>

const NAME = /^[A-Za-z0-9]{1,40}$/
const CODE = /^[A-Za-z0-9]{1,32}$/

/** A hello's shortcut map, validated (T-04-31): bad entries are dropped, at most 64 kept; undefined when none is left. */
export function helloShortcuts(msg: unknown): HostShortcuts | undefined {
  if (typeof msg !== 'object' || msg === null) return undefined
  const { type, shortcuts } = msg as { type?: unknown; shortcuts?: unknown }
  if (type !== 'hello' || typeof shortcuts !== 'object' || shortcuts === null || Array.isArray(shortcuts))
    return undefined
  const out: HostShortcuts = {}
  let count = 0
  for (const [name, entry] of Object.entries(shortcuts)) {
    if (count === 64) break
    if (!NAME.test(name) || typeof entry !== 'object' || entry === null) continue
    const { keys, enabled } = entry as { keys?: unknown; enabled?: unknown }
    if (typeof enabled !== 'boolean' || !Array.isArray(keys) || keys.length > 6) continue
    if (!keys.every((k) => typeof k === 'string' && CODE.test(k))) continue
    out[name] = { keys: keys as string[], enabled }
    count++
  }
  return count ? out : undefined
}

export type PageMessage =
  | { t: 'ready' }
  | { t: 'signal.open'; n: number }
  | { t: 'signal.send'; n: number; frame: string }
  | { t: 'signal.close'; n: number; code: number }
  | { t: 'check' }
  | { t: 'beforeRedial' }
  | { t: 'event'; e: 'status'; d: { s: ClientStatus['kind']; reason?: GuestCloseReason } }
  | { t: 'event'; e: 'picture'; d: { on: boolean } }
  | { t: 'event'; e: 'needsPlay'; d: Record<string, never> }
  | { t: 'event'; e: 'stageTap'; d: Record<string, never> }
  | { t: 'event'; e: 'state'; d: { s: DesktopState; locked: boolean } }
  | { t: 'event'; e: 'quality'; d: { slow: boolean } }
  | { t: 'event'; e: 'control'; d: { heldAtMac: boolean } }
  | { t: 'event'; e: 'localNetwork'; d: { blocked: boolean } }
  | { t: 'event'; e: 'sound'; d: { on: boolean; refused: boolean; unavailable: boolean } }
  | {
      t: 'event'
      e: 'rights'
      d: {
        control: boolean
        clipboard: boolean
        surface: boolean
        unlock: boolean
        audio: boolean
        shortcuts?: HostShortcuts
      }
    }
  | { t: 'event'; e: 'surface'; d: { kind: SurfaceKind; id: number; name: string; reason: SurfaceReason } }
  | {
      t: 'event'
      e: 'surfaces'
      d: { displays: { id: number; name: string }[]; windows: { id: number; name: string }[] }
    }
  | { t: 'event'; e: 'surfacesFailed'; d: Record<string, never> }
  | { t: 'event'; e: 'selectFailed'; d: Record<string, never> }
  | { t: 'event'; e: 'inputBlocked'; d: { reason: 'viewOnly' | 'locked' } }
  | { t: 'event'; e: 'clip'; d: { op: 'copy' | 'paste'; outcome: string; text?: string } }
  | { t: 'event'; e: 'zoom'; d: { scale: number; fit: boolean } }
  | {
      t: 'event'
      e: 'unlock'
      d: { state: UnlockStateName; failures: number; waitMs: number; reason: UnlockReason; byPortty: boolean }
    }
  | { t: 'event'; e: 'probe'; d: Probe }
  | { t: 'event'; e: 'inputProbe'; d: { s: string } }
  | { t: 'event'; e: 'admission'; d: { state: 'waiting' | 'admitted' } }
  | { t: 'event'; e: 'lease'; d: { state: LeaseState; name: string } }

/** Sends one message to native and resolves with native's reply. */
export type Post = (m: PageMessage) => Promise<unknown>

declare global {
  interface Window {
    webkit?: { messageHandlers: { portty: { postMessage(message: string): Promise<unknown> } } }
    porttyBridge?: { receive(json: string): void }
  }
}

export function nativePost(win: Window): Post {
  return (m) => {
    const handler = win.webkit?.messageHandlers.portty
    if (!handler) return Promise.reject(new Error('no native bridge'))
    return handler.postMessage(JSON.stringify({ v: 1, ...m }))
  }
}

interface SignalHandlers {
  opened(): void
  frame(text: string): void
  close(code: number): void
}

export interface Inbox {
  /** Makes `n` the current generation; signal messages for any other n are dropped from now on. */
  attach(n: number, h: SignalHandlers): void
  /** Native's entry point (window.porttyBridge.receive). Malformed messages are dropped. */
  receive(json: string): void
  /** Native's command `c`, called synchronously inside receive (so a play command runs inside native's gesture). */
  onCommand(c: string, cb: (m: Record<string, unknown>) => void): void
}

export function createInbox(): Inbox {
  let current = 0
  let handlers: SignalHandlers | null = null
  const commands = new Map<string, (m: Record<string, unknown>) => void>()
  return {
    attach(n, h) {
      current = n
      handlers = h
    },
    receive(json) {
      let m: Record<string, unknown>
      try {
        m = JSON.parse(json)
      } catch {
        return
      }
      if (typeof m !== 'object' || m === null || m.v !== 1) return
      // Synchronous inside receive: native's call is the user gesture iOS wants before it starts video.
      if (m.t === 'cmd') {
        if (typeof m.c === 'string') commands.get(m.c)?.(m)
        return
      }
      if (m.t !== 'signal' || m.n !== current || !handlers) return
      if (m.k === 'opened') handlers.opened()
      else if (m.k === 'frame' && typeof m.text === 'string') handlers.frame(m.text)
      else if (m.k === 'close' && Number.isInteger(m.code)) handlers.close(m.code as number)
    },
    onCommand(c, cb) {
      commands.set(c, cb)
    },
  }
}

/** The upstream SignalTransport over the native bridge, for generation n. */
export function bridgeTransport(post: Post, n: number, inbox: Inbox): SignalTransport {
  let onOpen = () => {}
  let onMessage: (msg: unknown) => void = () => {}
  let onClose: (code: number) => void = () => {}
  // Native may not answer (no reply handler yet): a lost post must not become an unhandled rejection.
  const fire = (m: PageMessage) => void post(m).catch(() => {})
  inbox.attach(n, {
    opened: () => onOpen(),
    frame: (text) => {
      let msg: unknown
      try {
        msg = JSON.parse(text)
      } catch {
        return // protocol v1 is JSON text frames only (as webSocketTransport): drop
      }
      onMessage(msg)
    },
    close: (code) => onClose(code),
  })
  fire({ t: 'signal.open', n })
  return {
    send: (msg) => fire({ t: 'signal.send', n, frame: JSON.stringify(msg) }),
    close: (code) => fire({ t: 'signal.close', n, code: code ?? 1000 }),
    onOpen: (cb) => {
      onOpen = cb
    },
    onMessage: (cb) => {
      onMessage = cb
    },
    onClose: (cb) => {
      onClose = cb
    },
  }
}

const VERDICTS: ReadonlySet<string> = new Set<CheckVerdict>(['ok', 'token', 'off', 'other_account', 'retry'])

/** Native answers the check from the last refused open; anything else is a retry. */
export async function askCheck(post: Post): Promise<CheckVerdict> {
  const r = await post({ t: 'check' })
  return typeof r === 'string' && VERDICTS.has(r) ? (r as CheckVerdict) : 'retry'
}

export async function askBeforeRedial(post: Post): Promise<void | 'stop'> {
  return (await post({ t: 'beforeRedial' })) === 'stop' ? 'stop' : undefined
}
