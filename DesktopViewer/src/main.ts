/**
 * The bundled desktop viewer: one muted video on a black stage, fed by the forked Mac client, which reaches
 * the Mac only through the native bridge. The client keeps the Mac viewer's reconnect machine; native only answers
 * check and beforeRedial, and sends wake, suspend and resume.
 */
import { createDesktopClient, type DesktopClient } from './upstream/desktopClient'
import { LOCAL_NETWORK_MS, realClock, watchLocalNetwork } from './upstream/peerDesktop'
import { createStage } from './stage/stage'
import { createChrome } from './stage/chrome'
import { attachPointerTrackpad, createTrackpadInput, realClock as fingerClock } from './stage/pointerTrackpad'
import { attachPenDirect, type TouchMode } from './stage/penDirect'
import { createZoom } from './stage/zoom'
import { attachKeyCommands, createKeyInput } from './stage/keyInput'
import { attachUnlock, unlockEvent } from './stage/unlock'
import { askBeforeRedial, askCheck, bridgeTransport, createInbox, nativePost, type PageMessage } from './bridge/bridge'

const post = nativePost(window)
const fire = (m: PageMessage) => void post(m).catch(() => {})
const inbox = createInbox()
window.porttyBridge = { receive: inbox.receive }

const stage = createStage(document, (on) => fire({ t: 'event', e: 'picture', d: { on } }))
const chrome = createChrome(document, stage.video, fire, () => client)

let pc: RTCPeerConnection | null = null
// The transport generation runs across clients, so a stopped client's late messages never match the current one.
let n = 0
let client: DesktopClient | null = null
let stopWatch = () => {}
// The current client is streaming: only then does touch send input (paused, with no ripple, while reconnecting).
let live = false

// Desktop Options > Touch, sent by native after every ready and hello; the page starts in trackpad mode.
let touchMode: TouchMode = 'trackpad'

// Fingers and Pencil on the stage become the Mac's input, encoded here and sent on the client's data channel.
const zoom = createZoom(stage.video, (scale, fit) => fire({ t: 'event', e: 'zoom', d: { scale, fit } }), window)
const touch = createTrackpadInput({
  zoom,
  client: () => client,
  live: () => live,
  allowInput: (notify) => chrome.allowInput(notify),
  ripple: stage.ripple,
  direct: () => touchMode === 'direct',
  win: window,
  doc: document,
})
const pen = attachPenDirect(stage.video, touch.abs, () => touchMode === 'direct', fingerClock)
attachPointerTrackpad(stage.video, touch.onIntent, fingerClock, pen.penDown)
// Native's soft keyboard, key row and Send Keys: encoded here, behind the same gate as touch.
const keys = createKeyInput({ pi: touch.pi, live: () => live, allowInput: (notify) => chrome.allowInput(notify) })
/** View Only, a lock or a lost stream under a held button lets go of it. */
const gateChanged = () => {
  if (!live || !chrome.allowInput(false)) touch.release()
}

/** A new client: stop() is final, so every resume builds one (RESEARCH Pattern 6). The client owns redial and wake. */
function startClient() {
  // Every connection starts muted and in View Only, until native answers its hello with the mode (CONTEXT D-18, D-20).
  chrome.remute()
  chrome.setMode('view')
  chrome.setLocked(false)
  live = false
  gateChanged()
  const c = createDesktopClient({
    transport: () => bridgeTransport(post, ++n, inbox),
    check: () => askCheck(post),
    beforeRedial: () => askBeforeRedial(post),
    guest: false,
    // Kept so the debug probe can read this connection's stats. Each one is watched for a blocked media path
    // (the Mac app's ICE heuristic: answer applied, ICE still new after 10 s or failed before checking).
    createPeerConnection: () => {
      stopWatch()
      // Muted before this connection's first play.
      chrome.remute()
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
    if (s.kind === 'connecting' || s.kind === 'reconnecting') chrome.remute()
    live = s.kind === 'streaming'
    gateChanged()
    fire({ t: 'event', e: 'status', d: { s: s.kind } })
  })
  // The hello's rights, then its caps (same hello, in this order): native gets both as one rights event.
  let rights = { control: false, clipboard: false, surface: false }
  c.on('rights', (r) => {
    if (c === client) rights = r
  })
  c.on('caps', (caps) => {
    if (c !== client) return
    chrome.setAudio(caps.audio)
    fire({ t: 'event', e: 'rights', d: { ...rights, unlock: caps.unlock, audio: caps.audio } })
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
  c.on('lease', (l) => {
    if (c === client)
      fire({ t: 'event', e: 'control', d: { heldAtMac: l.state === 'physical' || l.state === 'owner' } })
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
inbox.onCommand('pasteToMac', (m) => chrome.pasteToMac(m.text))
attachKeyCommands(inbox, keys)
// Native's Unlock This Mac sheet: the password goes out once on the data channel, then its bytes are zeroed.
attachUnlock(inbox, () => client, fire)
// Native's foreground and network signals; the page keeps its own visibilitychange, pageshow and online sources.
inbox.onCommand('wake', () => client?.wake('external'))
// Background: stop the client, which closes the peer connection, so the Mac's encoder stops.
inbox.onCommand('suspend', () => {
  client?.stop()
  client = null
  live = false
  gateChanged()
  stopWatch()
  stage.lose()
})
inbox.onCommand('resume', () => {
  if (!client) startClient()
})

let probeTimer: ReturnType<typeof setInterval> | null = null
inbox.onCommand('init', (m) => {
  if (m.debug !== true || probeTimer !== null) return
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

fire({ t: 'ready' })
startClient()
