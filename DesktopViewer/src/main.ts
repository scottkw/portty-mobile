/**
 * The bundled desktop viewer: one muted video on a black stage, fed by the forked Mac client, which reaches
 * the Mac only through the native bridge. The client keeps the Mac viewer's reconnect machine; native only answers
 * check and beforeRedial, and sends wake, suspend and resume.
 */
import { createDesktopClient, type DesktopCaps, type DesktopClient } from './upstream/desktopClient'
import { createDemoClient, type DemoClient } from './demo/demoClient'
import { LOCAL_NETWORK_MS, realClock, watchLocalNetwork } from './upstream/peerDesktop'
import { attachMouseRouter, createStage } from './stage/stage'
import { createChrome } from './stage/chrome'
import {
  attachPointerTrackpad,
  createTrackpadInput,
  laptopStageIntent,
  realClock as fingerClock,
} from './stage/pointerTrackpad'
import { attachPenDirect, type TouchMode } from './stage/penDirect'
import { createZoom } from './stage/zoom'
import { createLaptopLayout } from './stage/laptopLayout'
import { attachKeyCommands, createKeyInput } from './stage/keyInput'
import { attachUnlock, unlockEvent } from './stage/unlock'
import { createMouseInput } from './stage/mouseInput'
import { attachHardwareKeys } from './stage/hardwareKeys'
import { zoomedRect } from './upstream/desktopCoords'
import {
  askBeforeRedial,
  askCheck,
  bridgeTransport,
  createInbox,
  helloShortcuts,
  type HostShortcuts,
  nativePost,
  type PageMessage,
} from './bridge/bridge'

const post = nativePost(window)
const fire = (m: PageMessage) => void post(m).catch(() => {})
const inbox = createInbox()
window.porttyBridge = { receive: inbox.receive }

const stage = createStage(document, (on) => fire({ t: 'event', e: 'picture', d: { on } }))

// DEBUG dry input (-uitest-dry-input): set only by a testMode command after a debug init. No input frame, unlock or
// paste then leaves the page; each reports a name-free summary to native instead (run rule 3, RESEARCH Q5).
let debug = false
let dry = false
const chrome = createChrome(
  document,
  stage.video,
  fire,
  () => client,
  () => dry,
)

let pc: RTCPeerConnection | null = null
// The transport generation runs across clients, so a stopped client's late messages never match the current one.
let n = 0
let client: DesktopClient | null = null
// Set once by native's init: own account, a guest link, or Demo Mode's local sample desktop. Null until then, so no
// client starts before native says which.
let mode: 'own' | 'guest' | 'demo' | null = null
// The current client in Demo Mode (the same object as `client`), for native's demoUnlock.
let demo: DemoClient | null = null
let stopWatch = () => {}
// The current client is streaming: only then does touch send input (paused, with no ripple, while reconnecting).
let live = false

// Desktop Options > Touch, sent by native after every ready and hello; the page starts in trackpad mode.
let touchMode: TouchMode = 'trackpad'

/** A frame's name-free summary for the dry-input probe: never text content. */
function summary(m: { t?: unknown; b?: unknown; d?: unknown; code?: unknown; s?: unknown }): string {
  const ud = m.d ? 'd' : 'u'
  if (m.t === 'btn') return `btn:${m.b}:${ud}`
  if (m.t === 'key') return `key:${m.code}:${ud}`
  if (m.t === 'text') return `text:${typeof m.s === 'string' ? m.s.length : 0}`
  return String(m.t)
}
/** The page's one input send: touch, Pencil, keys and mouse all reach it behind their own live and allowInput gate. */
const send = (msg: object, droppable?: boolean): boolean => {
  if (!dry) return client?.sendInput(msg, droppable) ?? false
  fire({ t: 'event', e: 'inputProbe', d: { s: summary(msg) } })
  // The Mac answers a relative move with its pointer; dry input answers for it (the middle of the picture), so a trackpad
  // tap reaches the click encoder with nothing sent.
  if ((msg as { t?: unknown }).t === 'rmove') {
    const e = client?.currentEpoch() ?? 1
    queueMicrotask(() => touch.cursor({ x: 0.5, y: 0.5, e }))
  }
  // As if sent, so the encoders keep their normal held-button state.
  return true
}
// Fake Macs never stream, so dry input also stands in for a picture (streaming, epoch 1, the whole stage as the picture):
// UI rows reach the encoders with nothing sent.
const streaming = () => live || dry

// Fingers and Pencil on the stage become the Mac's input, encoded here and sent on the client's data channel.
const zoom = createZoom(stage.video, (scale, fit) => fire({ t: 'event', e: 'zoom', d: { scale, fit } }), window)
const touch = createTrackpadInput({
  zoom,
  client: () => client,
  send,
  live: streaming,
  allowInput: (notify) => chrome.allowInput(notify),
  ripple: stage.ripple,
  // Laptop layout leaves the stored Touch choice alone and applies it again when it ends.
  direct: () => touchMode === 'direct' && !laptop.on,
  win: window,
  doc: document,
})
// Laptop mode's pad below the fold (Phase 6 D-14): the same trackpad input, through the same gate.
const laptop = createLaptopLayout({
  video: stage.video,
  onIntent: touch.onIntent,
  release: () => touch.release(),
  clock: fingerClock,
  win: window,
  doc: document,
})
const pen = attachPenDirect(stage.video, touch.abs, () => touchMode === 'direct' && !laptop.on, fingerClock)
// In laptop layout the stage only zooms and pans; a tap there says to use the pad.
const laptopStage = laptopStageIntent(zoom, touch.onIntent, () => fire({ t: 'event', e: 'stageTap', d: {} }))
attachPointerTrackpad(stage.video, (i) => (laptop.on ? laptopStage(i) : touch.onIntent(i)), fingerClock, pen.penDown)
// A mouse or trackpad pointer: always absolute, through the Mac viewer's own encoder (CONTEXT D-16). The one instance
// also carries the hardware-key path's target (plan 04-11).
const mouse = createMouseInput(stage.video, {
  send,
  getRect: () => {
    const r = zoomedRect(zoom.rect1x(), zoom.state)
    return dry && r.width <= 0 ? { x: 0, y: 0, width: stage.video.clientWidth, height: stage.video.clientHeight } : r
  },
  getEpoch: () => client?.currentEpoch() ?? (dry ? 1 : null),
  live: streaming,
  allowInput: (notify) => chrome.allowInput(notify),
  ripple: stage.ripple,
  onAbsolute: () => touch.absolute(),
  win: window,
  doc: document,
})
attachMouseRouter(stage.video, mouse)
// Native's soft keyboard, key row and Send Keys: encoded here, behind the same gate as touch.
const keys = createKeyInput({ pi: touch.pi, live: streaming, allowInput: (notify) => chrome.allowInput(notify) })
/** View Only, a lock or a lost stream under a held button lets go of it. */
const gateChanged = () => {
  const allowed = chrome.allowInput(false)
  if (!streaming() || !allowed) touch.release()
  mouse.gate(streaming(), allowed)
}

/** A new client: stop() is final, so every resume builds one (RESEARCH Pattern 6). The client owns redial and wake. */
function startClient() {
  // Every connection starts muted and in View Only, until native answers its hello with the mode (CONTEXT D-18, D-20).
  chrome.mute()
  chrome.setMode('view')
  chrome.setLocked(false)
  live = false
  gateChanged()
  // This connection's latest hello's shortcut map; each hello replaces it, so one without the field forwards none.
  let shortcuts: HostShortcuts | undefined
  // This connection's latest rights, and its hello's caps (null from each hello until its caps come).
  let rights = { control: false, clipboard: false, surface: false }
  let caps: DesktopCaps | null = null
  // Demo Mode: a local sink and a drawn canvas behind the same interface; it posts nothing of the signal family.
  demo = mode === 'demo' ? createDemoClient() : null
  const c: DesktopClient =
    demo ??
    createDesktopClient({
      // src/upstream stays byte-identical, so the hello's shortcuts are read off the raw frame before the client sees it.
      transport: () => {
        const t = bridgeTransport(post, ++n, inbox)
        return {
          ...t,
          onMessage: (cb) =>
            t.onMessage((m) => {
              if ((m as { type?: unknown } | null)?.type === 'hello') {
                shortcuts = helloShortcuts(m)
                caps = null
              }
              cb(m)
            }),
        }
      },
      check: () => askCheck(post),
      beforeRedial: () => askBeforeRedial(post),
      guest: mode === 'guest',
      // Kept so the debug probe can read this connection's stats. Each one is watched for a blocked media path
      // (the Mac app's ICE heuristic: answer applied, ICE still new after 10 s or failed before checking).
      createPeerConnection: () => {
        stopWatch()
        // Muted before this connection's first play.
        chrome.mute()
        const p = (pc = new RTCPeerConnection({ iceServers: [] }))
        const localNetwork = (blocked: boolean) => {
          if (c === client) fire({ t: 'event', e: 'localNetwork', d: { blocked } })
        }
        stopWatch = watchLocalNetwork(p, {
          clock: realClock,
          timeoutMs: LOCAL_NETWORK_MS,
          onBlocked: () => localNetwork(true),
          onClear: () => localNetwork(false),
        })
        return p
      },
    })
  client = c
  c.on('track', (stream) => {
    if (c !== client) return
    stage.show(stream, () => fire({ t: 'event', e: 'needsPlay', d: {} }))
  })
  c.on('status', (s) => {
    if (c !== client) return
    if (s.kind !== 'streaming') stage.lose()
    if (s.kind === 'connecting' || s.kind === 'reconnecting') chrome.mute()
    live = s.kind === 'streaming'
    gateChanged()
    // A guest's fixed ending carries its reason (the client never retries it).
    fire({ t: 'event', e: 'status', d: s.kind === 'guest_final' ? { s: s.kind, reason: s.reason } : { s: s.kind } })
  })
  const fireRights = () => {
    if (!caps) return
    fire({
      t: 'event',
      e: 'rights',
      d: { ...rights, unlock: caps.unlock, audio: caps.audio, ...(shortcuts ? { shortcuts } : {}) },
    })
  }
  // The hello's rights, then its caps (same hello, in this order): native gets both as one rights event. A guest's
  // later rights messages (the host granting or taking control and clipboard) each post one too (RESEARCH Pitfall 5).
  c.on('rights', (r) => {
    if (c !== client) return
    rights = r
    if (mode === 'guest') fireRights()
  })
  c.on('caps', (cs) => {
    if (c !== client) return
    caps = cs
    chrome.setAudio(cs.audio)
    fireRights()
  })
  // What the Mac now shows, and a refused pick, for the Show menu.
  c.on('surface', ({ e, kind, id, name, reason }) => {
    if (c !== client) return
    touch.surface(e)
    fire({ t: 'event', e: 'surface', d: { kind, id, name, reason } })
  })
  // The Mac's pointer reports and the input channel, for clicks at the Mac pointer.
  c.on('cursor', (m) => {
    if (c === client) touch.cursor(m)
  })
  c.on('input', ({ open }) => {
    if (c === client) touch.inputChannel(open)
  })
  c.on('selectFailed', () => {
    if (c === client) fire({ t: 'event', e: 'selectFailed', d: {} })
  })
  // The Mac's state message (already reduced to its enum by the client), for native's stage cards.
  c.on('state', (m) => {
    if (c !== client) return
    // As the Mac viewer reads it: the locked flag, or the locked state.
    const locked = m.locked === true || m.state === 'locked'
    chrome.setLocked(locked)
    gateChanged()
    fire({ t: 'event', e: 'state', d: { s: m.state, locked } })
  })
  // The Mac's unlock progress for native's Unlock This Mac sheet (own-account viewers only).
  c.on('unlock', (u) => {
    if (c === client) fire(unlockEvent(u))
  })
  // The Mac put this viewer below its quality floor, or took it off again.
  c.on('quality', (q) => {
    if (c === client) fire({ t: 'event', e: 'quality', d: { slow: q.slow } })
  })
  // Someone at the Mac holds the input lease (the Mac's iPhone viewer counts physical and owner).
  // A guest also gets the lease itself (the holder's name, cleaned upstream, only for another guest).
  c.on('lease', (l) => {
    if (c !== client) return
    fire({ t: 'event', e: 'control', d: { heldAtMac: l.state === 'physical' || l.state === 'owner' } })
    if (mode === 'guest') fire({ t: 'event', e: 'lease', d: { state: l.state, name: l.name } })
  })
  // A guest connection's place at the Mac's Admit prompt.
  c.on('admission', (a) => {
    if (c === client) fire({ t: 'event', e: 'admission', d: { state: a.state } })
  })
  c.start()
}

inbox.onCommand('play', () => stage.play(() => {}))
inbox.onCommand('unmute', () => chrome.unmute())
inbox.onCommand('mute', () => chrome.mute())
inbox.onCommand('mode', (m) => {
  chrome.setMode(m.mode)
  gateChanged()
})
inbox.onCommand('surfaces', () => chrome.surfaces())
inbox.onCommand('select', (m) => chrome.select(m.kind, m.id))
inbox.onCommand('copyFromMac', () => chrome.copyFromMac())
// Desktop Options > Fit to Screen.
inbox.onCommand('fit', () => zoom.fit())
// Desktop Options > Touch. A switch lets go of anything the other mode held.
inbox.onCommand('touchMode', (m) => {
  if (m.mode !== 'trackpad' && m.mode !== 'direct') return
  touchMode = m.mode
  touch.release()
})
// Laptop mode (Phase 6): native's stage, pad and fold rects, or off.
inbox.onCommand('laptopLayout', (m) => laptop.apply(m))
inbox.onCommand('pasteToMac', (m) => chrome.pasteToMac(m.text))
attachKeyCommands(inbox, keys)
// Hardware keys from native's capture responder, into the mouse path's upstream instance (one held state, one heartbeat).
attachHardwareKeys(inbox, {
  target: mouse.keyTarget,
  live: streaming,
  allowInput: (notify) => chrome.allowInput(notify),
  releaseAll: (reason) => mouse.releaseAll(reason),
})
// Native's Unlock This Mac sheet: the password goes out once on the data channel, then its bytes are zeroed.
attachUnlock(
  inbox,
  () => client,
  fire,
  () => dry,
  () => mode === 'demo',
)
// Demo Mode's unlock: native's sheet accepted any password and kept it; this command carries none (CONTEXT D-09).
inbox.onCommand('demoUnlock', () => {
  if (mode === 'demo') demo?.unlock()
})
/** A native stage point: both numbers finite, clamped to the stage; null otherwise. */
const stagePoint = (x: unknown, y: unknown) => {
  if (typeof x !== 'number' || typeof y !== 'number' || !Number.isFinite(x) || !Number.isFinite(y)) return null
  const clamp = (v: number, max: number) => Math.min(Math.max(v, 0), max)
  return { x: clamp(x, stage.video.clientWidth), y: clamp(y, stage.video.clientHeight) }
}
// The native pointer layer: a secondary click (WebKit's own is dropped, so it is sent once) and a trackpad pinch, which
// drives the same local zoom as a touch pinch and so works in View Only (CONTEXT D-16, D-17).
inbox.onCommand('secondaryClick', (m) => {
  const p = stagePoint(m.x, m.y)
  if (p) mouse.secondaryClick(p.x, p.y)
})
inbox.onCommand('zoomGesture', (m) => {
  const p = stagePoint(m.x, m.y)
  if (!p || typeof m.scale !== 'number' || !Number.isFinite(m.scale) || m.scale <= 0) return
  if (m.phase === 'began' || m.phase === 'changed') zoom.pinch(m.scale, p.x, p.y)
  else if (m.phase === 'ended') zoom.pinchEnd()
})
// Native's foreground and network signals; the page keeps its own visibilitychange, pageshow and online sources.
inbox.onCommand('wake', () => client?.wake('external'))
// Background: stop the client, which closes the peer connection, so the Mac's encoder stops.
inbox.onCommand('suspend', () => {
  client?.stop()
  client = null
  demo = null
  live = false
  gateChanged()
  stopWatch()
  stage.lose()
})
inbox.onCommand('resume', () => {
  if (!client && mode !== null) startClient()
})

let probeTimer: ReturnType<typeof setInterval> | null = null
inbox.onCommand('init', (m) => {
  // The first init picks the mode and starts the first client; a suspend native sends right after it stops that client.
  if (mode === null) {
    mode = m.mode === 'guest' || m.mode === 'demo' ? m.mode : 'own'
    startClient()
  }
  if (m.debug !== true || probeTimer !== null) return
  debug = true
  const h264 =
    typeof RTCRtpReceiver !== 'undefined' &&
    !!RTCRtpReceiver.getCapabilities?.('video')?.codecs.some((c) => c.mimeType.toLowerCase() === 'video/h264')
  probeTimer = setInterval(async () => {
    let frames = 0
    try {
      ;(await pc?.getStats())?.forEach((s) => {
        if (s.type === 'inbound-rtp' && s.kind === 'video') frames = s.framesDecoded ?? 0
      })
    } catch {
      // closed connection: report zero frames
    }
    fire({
      t: 'event',
      e: 'probe',
      d: { secure: window.isSecureContext, rtc: typeof RTCPeerConnection === 'function', h264, frames },
    })
  }, 1000)
})

// DEBUG only: honoured after a debug init, never before (a Release build's native never sends debug true).
inbox.onCommand('testMode', (m) => {
  if (!debug || m.dryInput !== true) return
  dry = true
  gateChanged()
})

fire({ t: 'ready' })
